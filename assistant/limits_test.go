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

func TestClaimClockSkewCannotMoveOpeningEarlier(t *testing.T) {
	sent, received := time.Unix(950, 0), time.Unix(952, 0)
	for _, tc := range []struct{ server, wantStart float64 }{
		{0, 1000},   // Missing timestamp, use the original schedule.
		{951, 1000}, // Sample within the RPC round trip.
		{900, 1052}, // Local clock ahead. Still wait 100s after receipt.
		{980, 972},  // Local clock behind. Still wait 20s after receipt.
	} {
		plan := Plan{StartAt: 1000, EndAt: 1100}
		plan.alignSchedule(tc.server, sent, received)
		if plan.StartAt != tc.wantStart || plan.EndAt != tc.wantStart+100 {
			t.Errorf("server=%v start=%v end=%v", tc.server, plan.StartAt, plan.EndAt)
		}
	}
}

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

func TestOpeningRaceRetryAllowsSixAndLeavesRoomForLaterChoices(t *testing.T) {
	var active, posts, polls atomic.Int32
	sixth, last := make(chan struct{}), make(chan struct{})
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/selected-lessons/2/1" {
			_, _ = io.WriteString(w, `{"data":[]}`)
			return
		}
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
	s.plan.Attempts = 2
	for id := 6; id <= 10; id++ {
		s.plan.Lessons = append(s.plan.Lessons, Lesson{ID: id, Request: map[string]any{"lessonAssoc": id}})
	}
	s.run(context.Background())
	if posts.Load() != 10 || polls.Load() != 10 || s.worker.activeHTTP != 0 {
		t.Fatalf("posts=%d polls=%d active=%d", posts.Load(), polls.Load(), s.worker.activeHTTP)
	}
}

func TestRaceFirstRoundDoesNotQueueBehindOtherPlans(t *testing.T) {
	for _, age := range []time.Duration{0, time.Minute} {
		t.Run(age.String(), func(t *testing.T) {
			const n = 10
			var posted, polled [n + 1]atomic.Int32
			var posts, polls, wins atomic.Int32
			allPosted, allPolled := make(chan struct{}), make(chan struct{})
			// Neither endpoint replies until every distinct preference has arrived.
			// The network can reorder requests regardless of preference order.
			barrier := func(ctx context.Context, arrivals *atomic.Int32, ready chan struct{}) {
				if arrivals.Add(1) == n {
					close(ready)
				}
				select {
				case <-ready:
				case <-ctx.Done():
					t.Error("other preferences blocked on an earlier response")
				}
			}
			s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method == http.MethodPost {
					id := raceLessonID(t, r)
					if id < 1 || id > n || posted[id].Add(1) != 1 {
						t.Errorf("invalid or repeated lesson %d", id)
						return
					}
					barrier(r.Context(), &posts, allPosted)
					fmt.Fprintf(w, `{"data":"r%d"}`, id)
					return
				}
				var id int
				if _, err := fmt.Sscanf(r.URL.Path, "/add-drop-response/1/r%d", &id); err != nil ||
					id < 1 || id > n || polled[id].Add(1) != 1 {
					t.Errorf("unexpected query %s", r.URL)
					return
				}
				barrier(r.Context(), &polls, allPolled)
				fmt.Fprintf(w, `{"data":{"success":%t}}`, id == 7)
			}, func(call raceRPC) {
				if call.Outcome == "success" {
					if call.LessonID != 7 || call.RequestID != "r7" {
						t.Errorf("mismatched winner: %+v", call)
					}
					wins.Add(1)
				}
			})
			s.plan.StartAt = float64(time.Now().Add(-age).UnixNano()) / 1e9
			s.plan.Lessons = nil
			for id := 1; id <= n; id++ {
				// Generic request DTO numbers arrive as float64 in a JSON claim.
				s.plan.Lessons = append(s.plan.Lessons, Lesson{ID: id, Request: map[string]any{"lessonAssoc": float64(id)}})
			}
			s.worker.config.RequestsPerSecond = 1
			s.worker.config.Workers = 1
			last := time.Now()
			s.worker.lastCall = last
			s.worker.activeHTTP = 12
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			s.run(ctx)
			if s.worker.lastCall != last {
				t.Error("initial submissions or result reads consumed the retry budget")
			}
			if posts.Load() != n || polls.Load() != n || wins.Load() != 1 || s.worker.activeHTTP != 12 || s.activeHTTP != 0 {
				t.Fatalf("posts=%d polls=%d wins=%d worker=%d plan=%d",
					posts.Load(), polls.Load(), wins.Load(), s.worker.activeHTTP, s.activeHTTP)
			}
		})
	}
}

func TestRaceFollowUpPollUsesRetryBudget(t *testing.T) {
	var polls [3]atomic.Int32
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			fmt.Fprintf(w, `{"data":"r%d"}`, raceLessonID(t, r))
			return
		}
		var id int
		if _, err := fmt.Sscanf(r.URL.Path, "/add-drop-response/1/r%d", &id); err != nil || id < 1 || id > 2 {
			t.Errorf("unexpected query %s", r.URL)
			return
		}
		if polls[id].Add(1) == 1 {
			_, _ = io.WriteString(w, `{"data":null}`)
			return
		}
		_, _ = io.WriteString(w, `{"data":{"success":false}}`)
	}, func(raceRPC) {})
	s.plan.StartAt = float64(time.Now().Unix())
	s.plan.Lessons = s.plan.Lessons[:2]
	s.run(context.Background())
	if polls[1].Load() != 2 || polls[2].Load() != 2 || s.worker.lastCall.IsZero() {
		t.Fatalf("polls=%d,%d last paced request=%v", polls[1].Load(), polls[2].Load(), s.worker.lastCall)
	}
}

func TestSingleInitialSubmissionAndResultSkipRetryBudget(t *testing.T) {
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/add-request":
			fmt.Fprintf(w, `{"data":"r%d"}`, raceLessonID(t, r))
		case "/add-drop-response/1/r1":
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		default:
			t.Errorf("unexpected request %s", r.URL)
		}
	}, func(raceRPC) {})
	s.plan.Mode = "single"
	s.plan.StartAt = float64(time.Now().Unix())
	id, result, err := s.submitAndPoll(context.Background(), &s.plan.Lessons[0], s.plan.firstPass())
	if err != nil || id != "r1" || !successValue(result["success"]) || !s.worker.lastCall.IsZero() {
		t.Fatalf("id=%s result=%v err=%v last paced request=%v", id, result, err, s.worker.lastCall)
	}
}

func TestRaceFirstRoundRespectsSchoolPauseUntilExpiry(t *testing.T) {
	for _, status := range []int{http.StatusTooManyRequests, http.StatusServiceUnavailable} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
				t.Errorf("sent during school pause: %s", r.URL)
			}, func(call raceRPC) {
				if call.Uncertain {
					t.Error("a request stopped before dispatch cannot have lost an acknowledgment")
				}
			})
			s.plan.StartAt = float64(time.Now().Unix())
			s.plan.EndAt = float64(time.Now().Add(200*time.Millisecond).UnixNano()) / 1e9
			s.worker.observeResponse(&http.Response{StatusCode: status, Header: http.Header{"Retry-After": {"60"}}})
			s.run(context.Background())
			if s.worker.activeHTTP != 0 || s.activeHTTP != 0 {
				t.Fatal("leaked HTTP slots")
			}
		})
	}
}
