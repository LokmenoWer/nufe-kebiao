package main

import (
	"context"
	"io"
	"log"
	"net/http"
	"strings"
	"testing"
	"time"
)

const clockEntry = "https://jwxt.nufe.edu.cn/student/for-std/course-select"

func clockResponse(date time.Time) *http.Response {
	r, _ := http.NewRequest(http.MethodGet, clockEntry, nil)
	return &http.Response{Request: r, StatusCode: 200, Header: http.Header{"Date": {date.UTC().Format(http.TimeFormat)}}}
}

func TestOpeningUsesConservativeSchoolTime(t *testing.T) {
	base := time.Unix(1800000000, 0)
	sent, received := base.Add(250*time.Millisecond), base.Add(500*time.Millisecond)
	for _, tc := range []struct {
		name  string
		dates []int
		want  float64
	}{
		{"already aligned", []int{0}, 100},
		{"school ahead", []int{3}, 97.5},
		{"school behind", []int{-3}, 103.5},
		{"intersection", []int{2, 3}, 97.5},
		{"contradiction", []int{3, -2}, 100},
		{"excessive", []int{11}, 100},
		{"past end", []int{-5}, 100},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := &School{plan: &Plan{StartAt: 100, EndAt: 105}, warmup: &openingClock{}}
			for _, d := range tc.dates {
				s.warmup.observe(clockResponse(base.Add(time.Duration(d)*time.Second)), sent, received)
			}
			if got := s.adjustedOpening(); got != tc.want {
				t.Errorf("opening=%v want=%v", got, tc.want)
			}
		})
	}
}

func TestOpeningRejectsUnreliableDates(t *testing.T) {
	base := time.Unix(1800000000, 0)
	for name, change := range map[string]func(*http.Response){
		"cached":    func(r *http.Response) { r.Header.Set("Age", "1") },
		"cache hit": func(r *http.Response) { r.Header.Set("X-Cache", "HIT") },
		"invalid":   func(r *http.Response) { r.Header.Set("Date", "bad") },
		"missing":   func(r *http.Response) { r.Header.Del("Date") },
		"duplicate": func(r *http.Response) { r.Header.Add("Date", r.Header.Get("Date")) },
		"redirect":  func(r *http.Response) { r.Request.Response = &http.Response{} },
		"http":      func(r *http.Response) { r.Request.URL.Scheme = "http" },
		"host":      func(r *http.Response) { r.Request.URL.Host = "authserver.nufe.edu.cn" },
		"path":      func(r *http.Response) { r.Request.URL.Path = "/student/login" },
		"post":      func(r *http.Response) { r.Request.Method = http.MethodPost },
		"error":     func(r *http.Response) { r.StatusCode = 503 },
	} {
		resp := clockResponse(base)
		change(resp)
		var c openingClock
		c.observe(resp, base, base)
		if c.sampled {
			t.Errorf("used %s date", name)
		}
	}
	var c openingClock
	c.observe(clockResponse(base), base, base.Add(2*time.Second))
	if c.sampled {
		t.Error("used slow response")
	}
}

func TestSchoolClockAccountsForClaimShiftAndSurvivesReclaim(t *testing.T) {
	local := time.Now().Truncate(time.Second)
	remote := local.Add(-40 * time.Second)
	claim := float64(remote.Unix())
	p := Plan{ID: 7, Attempts: 1, StartAt: claim + 15, EndAt: claim + 60}
	w := &Worker{log: log.New(io.Discard, "", 0)}
	s := &School{worker: w, plan: &p}
	p.alignSchedule(claim, local, local)
	s.prepareOpening()
	s.warmup.observe(clockResponse(remote.Add(3*time.Second)), local, local.Add(500*time.Millisecond))
	s.finishWarmup()
	want := float64(local.Unix()) + 12.5
	if p.StartAt != want || p.EndAt != float64(local.Unix())+60 || s.warmup != nil {
		t.Fatalf("aligned schedule: start=%v end=%v", p.StartAt, p.EndAt)
	}
	retry := &School{worker: w, plan: &Plan{ID: 7, Attempts: 2, StartAt: claim + 15, EndAt: claim + 60}}
	retry.plan.alignSchedule(claim, local, local.Add(100*time.Millisecond))
	retry.prepareOpening()
	if retry.plan.StartAt != want || retry.warmup != nil ||
		retry.limits(epochTime(want), true).rate != 24 || retry.limits(epochTime(want+5), true).rate != 12 {
		t.Fatal("reclaim restarted the opening window")
	}
}

func TestLateFirstClaimStillWaitsForSlowerSchool(t *testing.T) {
	now := time.Now().Truncate(time.Second)
	for _, tc := range []struct {
		lead, attempt int
		shouldWait    bool
	}{
		{-2, 1, true},
		{-2, 2, false},
		{-11, 1, false},
		{22, 1, false},
	} {
		at := float64(now.Unix() + int64(tc.lead))
		s := &School{worker: &Worker{log: log.New(io.Discard, "", 0)}, plan: &Plan{Attempts: tc.attempt, StartAt: at, EndAt: at + 60}}
		s.prepareOpening()
		want := at
		if tc.shouldWait {
			want += 4
		}
		if s.warmup != nil {
			s.warmup.observe(clockResponse(now.Add(-4*time.Second)), now, now)
		}
		s.finishWarmup()
		if s.plan.StartAt != want {
			t.Errorf("lead=%d attempt=%d got=%v want=%v", tc.lead, tc.attempt, s.plan.StartAt, want)
		}
	}
}

func TestScheduledWarmupUsesExistingSchoolReads(t *testing.T) {
	for _, mode := range []string{"single", "multiple", "race"} {
		t.Run(mode, func(t *testing.T) {
			start := float64(time.Now().Unix() + 5)
			worker := &Worker{log: log.New(io.Discard, "", 0), config: Config{Server: "https://example.test"}}
			worker.http = &http.Client{Transport: observeDispatch(func(r *http.Request) (*http.Response, error) {
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"continue":false}`))}, nil
			})}
			plan := &Plan{Mode: mode, Attempts: 1, StartAt: start, EndAt: start + 60, StudentID: 1, TurnID: 2,
				Lessons: []Lesson{{ID: 1, Request: map[string]any{"lessonAssoc": 1}}, {ID: 2, Request: map[string]any{"lessonAssoc": 2}}}}
			s := &School{worker: worker, plan: plan, client: &http.Client{}}
			s.entry = clockEntry
			s.base = "https://jwxt.nufe.edu.cn/course-selection-api/api/v1/student/course-select"
			var calls int
			s.client.Transport = observeDispatch(func(r *http.Request) (*http.Response, error) {
				calls++
				resp := clockResponse(time.Now().Add(8 * time.Second))
				body := `{"data":[{"id":1}]}`
				if r.URL.String() == clockEntry {
					body = "course-selection/?token=a." + strings.Repeat("x", 100) + ".b"
					if mode == "race" {
						resp.Header.Del("Date") // Only selected-lessons supplies a usable sample.
					}
				} else if r.URL.String() != s.base+"/selected-lessons/2/1" {
					t.Errorf("unexpected request: %s", r.URL)
				}
				resp.Request, resp.Body = r, io.NopCloser(strings.NewReader(body))
				return resp, nil
			})
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			s.run(ctx)
			if ctx.Err() != nil || calls != 2 || s.plan.StartAt > start-6 || s.plan.StartAt < start-8 {
				t.Fatalf("clock adjustment=%v, calls=%d, context=%v", s.plan.StartAt-start, calls, ctx.Err())
			}
		})
	}
}
