package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"sync/atomic"
	"testing"
	"time"
)

func TestOpeningLimitsUseOnlyPublishedFirstFiveSeconds(t *testing.T) {
	start := time.Unix(1800000000, 250000000)
	base, boosted := schoolLimits{12, 6, 3}, schoolLimits{24, 12, 6}
	for _, mode := range []string{"single", "multiple", "race"} {
		s := &School{worker: &Worker{config: Config{Workers: 6, RequestsPerSecond: 12}},
			plan: &Plan{Mode: mode, StartAt: 1800000000.25, Attempts: 42}}
		for _, tc := range []struct {
			elapsed    time.Duration
			enrollment bool
			want       schoolLimits
		}{
			{-time.Nanosecond, true, base},
			{0, true, boosted},
			{time.Second, false, base},
			{5*time.Second - time.Nanosecond, true, boosted},
			{5 * time.Second, true, base},
			{time.Hour, true, base},
		} {
			if got := s.limits(start.Add(tc.elapsed), tc.enrollment); got != tc.want {
				t.Errorf("%s at %s: limits=%v, want %v", mode, tc.elapsed, got, tc.want)
			}
		}
		s.worker.config.Workers, s.worker.config.RequestsPerSecond = 2, 4
		if got := s.limits(start, true); got != (schoolLimits{8, 4, 6}) || s.worker.config.Workers != 2 {
			t.Errorf("wrong custom limits or changed plan worker count: %v", got)
		}
	}
}

func TestOpeningSlotsSharedAcrossPlans(t *testing.T) {
	w := &Worker{activeHTTP: 11}
	start := float64(time.Now().Unix())
	s := &School{worker: w, plan: &Plan{Mode: "race", StartAt: start}, activeHTTP: 5}
	if err := s.throttle(context.Background(), true); err != nil {
		t.Fatal(err)
	}
	defer s.release()
	if w.activeHTTP != 12 || s.activeHTTP != 6 {
		t.Fatalf("unexpected active requests: worker=%d plan=%d", w.activeHTTP, s.activeHTTP)
	}
	other := &School{worker: w, plan: &Plan{Mode: "single", StartAt: start}}
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if err := other.throttle(ctx, true); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("other plan exceeded shared opening limit: %v", err)
	}
}

func TestOpeningExpiresWhileWaitingForSchoolCooldown(t *testing.T) {
	now := time.Now()
	w := &Worker{activeHTTP: 6, cooldownUntil: now.Add(120 * time.Millisecond)}
	s := &School{worker: w, plan: &Plan{Mode: "single", StartAt: float64(now.Add(-4950*time.Millisecond).UnixNano()) / 1e9}}
	ctx, cancel := context.WithTimeout(context.Background(), 220*time.Millisecond)
	defer cancel()
	if err := s.throttle(ctx, true); !errors.Is(err, context.DeadlineExceeded) || w.activeHTTP != 6 {
		t.Fatalf("sent after cooldown without draining: err=%v active=%d", err, w.activeHTTP)
	}
}

func TestOpeningRaceAllowsSixAndLeavesRoomForLaterChoices(t *testing.T) {
	var active, posts, polls atomic.Int32
	sixth, last := make(chan struct{}), make(chan struct{})
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if active.Add(1) > 6 {
			t.Error("race exceeded six concurrent requests")
		}
		defer active.Add(-1)
		if r.Method == http.MethodPost {
			id := raceLessonID(t, r)
			switch posts.Add(1) {
			case 6:
				close(sixth)
			case 10:
				close(last)
			}
			select {
			case <-sixth:
			case <-time.After(time.Second):
				t.Error("six opening submissions could not run together")
			}
			fmt.Fprintf(w, `{"data":"r%d"}`, id)
			return
		}
		polls.Add(1)
		select {
		case <-last:
		case <-time.After(time.Second):
			t.Error("opening GETs blocked later submissions")
		}
		_, _ = io.WriteString(w, `{"data":{"success":false}}`)
	}, func(raceRPC) {})
	s.plan.StartAt = float64(time.Now().Unix())
	for id := 6; id <= 10; id++ {
		s.plan.Lessons = append(s.plan.Lessons, Lesson{ID: id, Request: map[string]any{"lessonAssoc": id}})
	}
	s.run(context.Background())
	if posts.Load() != 10 || polls.Load() != 10 || s.worker.activeHTTP != 0 {
		t.Fatalf("posts=%d polls=%d active=%d", posts.Load(), polls.Load(), s.worker.activeHTTP)
	}
}
