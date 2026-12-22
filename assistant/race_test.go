package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"slices"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type raceRPC struct {
	Method    string
	LessonID  int    `json:"lesson_id"`
	RequestID string `json:"request_id"`
	Outcome   string `json:"outcome"`
	TurnFull  bool   `json:"turn_full"`
	Uncertain bool   `json:"uncertain_submission"`
}

func mockRace(t *testing.T, handler http.HandlerFunc, onRPC func(raceRPC)) *School {
	t.Helper()
	school := httptest.NewServer(handler)
	t.Cleanup(school.Close)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var call raceRPC
		if err := json.NewDecoder(r.Body).Decode(&call); err != nil {
			t.Error(err)
		}
		call.Method = r.URL.Path
		onRPC(call)
		_, _ = io.WriteString(w, `{"ok":true,"continue":true}`)
	}))
	t.Cleanup(server.Close)
	worker := &Worker{
		config: Config{Server: server.URL, Token: "test", RequestsPerSecond: 100, PollMilliseconds: 5},
		http:   server.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{ID: 9, Mode: "race", StudentID: 1, TurnID: 2, EndAt: float64(time.Now().Unix() + 10), Attempts: 1}
	for id := 1; id <= 5; id++ {
		plan.Lessons = append(plan.Lessons, Lesson{ID: id, Name: fmt.Sprint(id), Request: map[string]any{"lessonAssoc": id}})
	}
	s, err := worker.newSchool(Claim{Plan: plan, APIBase: school.URL})
	if err != nil {
		t.Fatal(err)
	}
	s.client.Timeout = 2 * time.Second
	s.authToken = "jwt"
	return s
}

func raceLessonID(t *testing.T, r *http.Request) int {
	t.Helper()
	if r.Method == http.MethodPost && r.URL.Path == "/add-request" {
		var body struct {
			Requests []map[string]int `json:"requestMiddleDtos"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err == nil && len(body.Requests) == 1 {
			return body.Requests[0]["lessonAssoc"]
		}
	}
	t.Errorf("unexpected race request: %s %s", r.Method, r.URL)
	return 0
}

func TestRaceLegacyQueueDrainsOutstandingSubmissions(t *testing.T) {
	var mu sync.Mutex
	var submitted, successes, pending, cleared []int
	var last raceRPC
	thirdStarted, secondWon := make(chan struct{}), make(chan struct{})
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/add-request":
			id := raceLessonID(t, r)
			mu.Lock()
			submitted = append(submitted, id)
			mu.Unlock()
			if id == 3 {
				close(thirdStarted)
			}
			// First and third POSTs stay in flight until the second has won.
			if id == 1 || id == 3 {
				select {
				case <-secondWon:
				case <-r.Context().Done():
					t.Error("other submissions were blocked or cancelled")
					return
				}
			}
			fmt.Fprintf(w, `{"data":"r%d"}`, id)
		case "/add-drop-response/1/r2":
			select {
			case <-thirdStarted:
			case <-r.Context().Done():
				t.Error("third submission was blocked")
			}
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		case "/add-drop-response/1/r1":
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		case "/add-drop-response/1/r3":
			_, _ = io.WriteString(w, `{"data":{"success":false,"message":"full"}}`)
		default:
			t.Errorf("unexpected school request: %s", r.URL)
		}
	}, func(call raceRPC) {
		mu.Lock()
		defer mu.Unlock()
		last = call
		switch call.Method {
		case "/assistant/pending":
			pending = append(pending, call.LessonID)
		case "/assistant/pending/clear":
			cleared = append(cleared, call.LessonID)
		case "/assistant/finish":
			if call.Outcome == "success" {
				successes = append(successes, call.LessonID)
				if call.LessonID == 2 {
					close(secondWon)
				}
			}
		}
	})
	s.run(context.Background())
	mu.Lock()
	defer mu.Unlock()
	slices.Sort(submitted)
	slices.Sort(pending)
	if !slices.Equal(submitted, []int{1, 2, 3}) || !slices.Equal(pending, []int{1, 2, 3}) ||
		!slices.Equal(cleared, []int{3}) || !slices.Equal(successes, []int{2, 1}) || last.Outcome != "race_done" || last.Uncertain {
		t.Fatalf("submissions=%v pending=%v cleared=%v successes=%v last=%+v", submitted, pending, cleared, successes, last)
	}
}

func TestRaceLostAcknowledgmentReconcilesOtherWinOnce(t *testing.T) {
	var checks atomic.Int32
	var mu sync.Mutex
	var last raceRPC
	wins := map[int]string{}
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/add-request":
			if raceLessonID(t, r) == 1 {
				http.Error(w, "gateway timeout", http.StatusGatewayTimeout)
				return
			}
			_, _ = io.WriteString(w, `{"data":"r2"}`)
		case "/add-drop-response/1/r2":
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		case "/selected-lessons/2/1":
			checks.Add(1)
			_, _ = io.WriteString(w, `{"data":[{"id":1},{"id":2}]}`)
		default:
			t.Errorf("unexpected request: %s", r.URL)
		}
	}, func(call raceRPC) {
		mu.Lock()
		defer mu.Unlock()
		last = call
		if call.Outcome == "success" {
			wins[call.LessonID] = call.RequestID
		}
	})
	s.plan.Lessons = s.plan.Lessons[:2]
	s.plan.StartAt = float64(time.Now().Unix())
	s.plan.LimitCount = testLimit(2)
	s.run(context.Background())
	mu.Lock()
	defer mu.Unlock()
	if checks.Load() != 1 || len(wins) != 2 || wins[1] != "" || wins[2] != "r2" ||
		last.Outcome != "race_done" || !last.TurnFull || !last.Uncertain {
		t.Fatalf("checks=%d wins=%v last=%+v", checks.Load(), wins, last)
	}
}

func TestRaceStalledQueriesLeaveRoomForLaterApplications(t *testing.T) {
	var active, submissions, polls atomic.Int32
	lastSubmitted := make(chan struct{})
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if active.Add(1) > raceWindow {
			t.Error("application and poll requests exceeded the shared window")
		}
		defer active.Add(-1)
		if r.Method == http.MethodPost {
			id := raceLessonID(t, r)
			if submissions.Add(1) == 5 {
				close(lastSubmitted)
			}
			fmt.Fprintf(w, `{"data":"r%d"}`, id)
			return
		}
		polls.Add(1)
		select {
		case <-lastSubmitted:
		case <-time.After(time.Second):
			t.Error("all application slots were blocked by pending GETs")
		}
		_, _ = io.WriteString(w, `{"data":{"success":false}}`)
	}, func(raceRPC) {})
	s.run(context.Background())
	if submissions.Load() != 5 || polls.Load() != 5 {
		t.Fatalf("applications=%d polls=%d", submissions.Load(), polls.Load())
	}
}

func TestRaceReportsFullTurnWithNonPreferenceInTurn(t *testing.T) {
	var full atomic.Bool
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/selected-lessons/2/1" {
			t.Errorf("unexpected request in full turn: %s", r.URL)
		}
		_, _ = io.WriteString(w, `{"data":[{"id":999}]}`)
	}, func(call raceRPC) {
		if call.Outcome == "race_done" {
			full.Store(call.TurnFull)
		}
	})
	s.plan.Attempts = 2
	s.plan.LimitCount = testLimit(1)
	s.plan.TurnLessonIDs = []int{999}
	s.run(context.Background())
	if !full.Load() {
		t.Fatal("confirmed full turn not reported")
	}
}

func TestRaceIgnoresEnrollmentsOutsideTurn(t *testing.T) {
	for _, turn := range [][]int{nil, {1, 2, 3}} {
		t.Run(fmt.Sprintf("turn=%v", turn), func(t *testing.T) {
			var checks, submissions, polls atomic.Int32
			var done atomic.Bool
			s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/selected-lessons/2/1":
					checks.Add(1)
					_, _ = io.WriteString(w, `{"data":[{"id":999}]}`)
				case "/add-request":
					id := raceLessonID(t, r)
					submissions.Add(1)
					fmt.Fprintf(w, `{"data":"r%d"}`, id)
				case "/add-drop-response/1/r1", "/add-drop-response/1/r2":
					polls.Add(1)
					_, _ = io.WriteString(w, `{"data":{"success":false}}`)
				default:
					t.Errorf("unexpected request: %s", r.URL)
				}
			}, func(call raceRPC) {
				if call.Outcome == "race_done" {
					done.Store(!call.TurnFull)
				}
			})
			s.plan.Attempts = 2
			s.plan.Lessons = s.plan.Lessons[:2]
			s.plan.TurnLessonIDs = turn
			s.plan.LimitCount = testLimit(1)
			s.run(context.Background())
			if !done.Load() || checks.Load() != 1 || submissions.Load() != 2 || polls.Load() != 2 {
				t.Fatalf("done=%t checks=%d submissions=%d polls=%d", done.Load(), checks.Load(), submissions.Load(), polls.Load())
			}
		})
	}
}

func TestRaceYieldsPendingPollsAndOverlapsAssistantRPC(t *testing.T) {
	var submitted, polls atomic.Int32
	var won, done atomic.Bool
	fourth := make(chan struct{})
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/add-request":
			id := raceLessonID(t, r)
			submitted.Add(1)
			if id == 4 {
				if polls.Load() >= 8 {
					t.Errorf("waited for full polling cycle before trying fourth preference")
				}
				close(fourth)
			}
			fmt.Fprintf(w, `{"data":"r%d"}`, id)
		case "/add-drop-response/1/r4":
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		default:
			polls.Add(1)
			if submitted.Load() < 4 {
				_, _ = io.WriteString(w, `{"data":null}`)
			} else {
				_, _ = io.WriteString(w, `{"data":{"success":false}}`)
			}
		}
	}, func(call raceRPC) {
		if call.Method == "/assistant/pending" && call.LessonID < 4 {
			select {
			case <-fourth:
			case <-time.After(time.Second):
				t.Error("school requests waited for RPC")
			}
		}
		if call.Outcome == "success" && call.LessonID == 4 {
			won.Store(true)
		}
		if call.Outcome == "race_done" {
			done.Store(true)
		}
	})
	s.plan.Lessons = s.plan.Lessons[:4]
	s.run(context.Background())
	if submitted.Load() != 4 || !won.Load() || !done.Load() {
		t.Fatalf("submitted=%d won=%t done=%t", submitted.Load(), won.Load(), done.Load())
	}
}

func TestRaceReconcilesAndOnlyClearsDefiniteRejections(t *testing.T) {
	var mu sync.Mutex
	var cleared, successes, polls []int
	var last raceRPC
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/selected-lessons/2/1" {
			_, _ = io.WriteString(w, `{"data":[{"id":2}]}`)
			return
		}
		var id int
		if _, err := fmt.Sscanf(r.URL.Path, "/add-drop-response/1/r%d", &id); err != nil {
			t.Errorf("unexpected application or query: %s", r.URL)
			return
		}
		mu.Lock()
		polls = append(polls, id)
		mu.Unlock()
		switch id {
		case 1:
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		case 3:
			_, _ = io.WriteString(w, `{"data":{"success":false}}`)
		case 4:
			http.Error(w, "temporary fault", 502)
		}
	}, func(call raceRPC) {
		mu.Lock()
		defer mu.Unlock()
		last = call
		if call.Method == "/assistant/pending" {
			t.Error("re-registered a pending request")
		}
		if call.Method == "/assistant/pending/clear" {
			cleared = append(cleared, call.LessonID)
		}
		if call.Outcome == "success" {
			if call.RequestID != fmt.Sprintf("r%d", call.LessonID) {
				t.Errorf("wrong result correlation: %+v", call)
			}
			successes = append(successes, call.LessonID)
		}
	})
	if err := json.Unmarshal([]byte(`{"attempts":2,"pending_requests":{"1":"r1","2":"r2","3":"r3","4":"r4"}}`), s.plan); err != nil {
		t.Fatal(err)
	}
	s.run(context.Background())
	mu.Lock()
	defer mu.Unlock()
	slices.Sort(polls)
	if !slices.Equal(cleared, []int{3}) || !slices.Equal(successes, []int{2, 1}) ||
		!slices.Equal(polls, []int{1, 3, 4}) || last.Outcome != "race_done" {
		t.Fatalf("cleared=%v successes=%v polls=%v last=%+v", cleared, successes, polls, last)
	}
}

func TestRaceDeadlineCancelsQueuedSubmissionsDuringCooldown(t *testing.T) {
	var done atomic.Bool
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("unexpected request during cooldown: %s", r.URL)
	}, func(call raceRPC) {
		if call.Outcome == "race_done" {
			done.Store(true)
		}
	})
	s.worker.cooldownUntil = time.Now().Add(time.Second)
	s.plan.EndAt = float64(time.Now().Add(30*time.Millisecond).UnixNano()) / 1e9
	s.run(context.Background())
	if !done.Load() || s.worker.activeHTTP != 0 {
		t.Fatalf("deadline leaked request slots or failed to close round")
	}
}

func TestRacePendingRequestWithoutWinnerResumesOnce(t *testing.T) {
	var polls, selected atomic.Int32
	var done atomic.Bool
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			selected.Add(1)
			_, _ = io.WriteString(w, `{"data":[]}`)
		case "/add-drop-response/1/r1", "/add-drop-response/1/r2":
			polls.Add(1)
			_, _ = io.WriteString(w, `{"data":null}`)
		default:
			t.Errorf("unexpected request: %s", r.URL)
		}
	}, func(call raceRPC) {
		if call.Method == "/assistant/pending" || call.Method == "/assistant/pending/clear" {
			t.Errorf("pending request should remain intact: %+v", call)
		}
		if call.Outcome == "race_done" {
			done.Store(true)
		}
	})
	s.plan.Attempts = 2
	s.plan.Lessons = s.plan.Lessons[:2]
	s.plan.PendingRequests = map[int]string{1: "r1", 2: "r2"}
	s.run(context.Background())
	if polls.Load() != 2 || selected.Load() != 1 || !done.Load() {
		t.Fatalf("polls=%d reconciled=%d done=%t", polls.Load(), selected.Load(), done.Load())
	}
}

func TestRaceSlowPreflightAndAccountSyncDoNotBlockOrSubmitEarly(t *testing.T) {
	var preflight, submitted atomic.Int32
	opening := time.Now().Add(450 * time.Millisecond)
	var s *School
	s = mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			preflight.Add(1)
			s.worker.observeSyncSeq(2)
			<-r.Context().Done()
		case "/add-request":
			if time.Now().Before(opening) {
				t.Error("application was sent before opening")
			}
			submitted.Add(1)
			fmt.Fprintf(w, `{"data":"r%d"}`, raceLessonID(t, r))
		case "/add-drop-response/1/r1", "/add-drop-response/1/r2":
			_, _ = io.WriteString(w, `{"data":{"success":false}}`)
		default:
			t.Errorf("unexpected request: %s", r.URL)
		}
	}, func(call raceRPC) {})
	s.plan.Lessons = s.plan.Lessons[:2]
	s.plan.StartAt = float64(opening.UnixNano()) / 1e9
	s.plan.EndAt = s.plan.StartAt + 1 // earlier than the mock HTTP timeout
	s.run(context.Background())
	if preflight.Load() != 1 || submitted.Load() != 2 {
		t.Fatalf("preflights=%d submitted=%d", preflight.Load(), submitted.Load())
	}
}

func TestRaceSchoolCooldownStopsQueuedApplications(t *testing.T) {
	var submissions atomic.Int32
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		submissions.Add(1)
		w.Header().Set("Retry-After", "3")
		http.Error(w, "busy", http.StatusTooManyRequests)
	}, func(call raceRPC) {})
	s.worker.config.RequestsPerSecond = 10
	s.plan.EndAt = float64(time.Now().Add(250*time.Millisecond).UnixNano()) / 1e9
	s.run(context.Background())
	if submissions.Load() != 1 || s.worker.activeHTTP != 0 {
		t.Fatalf("requests=%d active=%d", submissions.Load(), s.worker.activeHTTP)
	}
}

func TestRaceFirstRoundDoesNotReplayRedirectedApplications(t *testing.T) {
	for _, status := range []int{http.StatusTemporaryRedirect, http.StatusPermanentRedirect} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			var posts atomic.Int32
			s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/add-request":
					posts.Add(1)
					http.Redirect(w, r, "/unexpected-replay", status)
				default:
					t.Errorf("unexpected redirected request: %s %s", r.Method, r.URL)
				}
			}, func(raceRPC) {})
			s.plan.StartAt = float64(time.Now().Unix())
			s.plan.Lessons = s.plan.Lessons[:2]
			s.run(context.Background())
			if posts.Load() != 2 {
				t.Fatalf("expected one submission per lesson, got %d", posts.Load())
			}
		})
	}
}

func TestRaceFirstRoundRejectsInvalidChoicesBeforeDispatch(t *testing.T) {
	for _, kind := range []string{"duplicate", "mismatch", "too few", "too many"} {
		t.Run(kind, func(t *testing.T) {
			var failed atomic.Bool
			s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
				t.Errorf("sent invalid plan to school: %s", r.URL)
			}, func(call raceRPC) {
				if call.Outcome == "failed" {
					failed.Store(true)
				}
			})
			s.plan.StartAt = float64(time.Now().Unix())
			switch kind {
			case "duplicate":
				s.plan.Lessons[1] = s.plan.Lessons[0]
			case "mismatch":
				s.plan.Lessons[1].Request["lessonAssoc"] = 1
			case "too few":
				s.plan.Lessons = s.plan.Lessons[:1]
			case "too many":
				for id := 6; id <= 11; id++ {
					s.plan.Lessons = append(s.plan.Lessons, Lesson{ID: id, Request: map[string]any{"lessonAssoc": id}})
				}
			}
			s.run(context.Background())
			if !failed.Load() {
				t.Fatal("invalid plan was not rejected")
			}
		})
	}
}

func TestRaceFirstRoundHonorsExistingEnrollmentAndPending(t *testing.T) {
	for _, pending := range []bool{false, true} {
		t.Run(fmt.Sprintf("pending=%t", pending), func(t *testing.T) {
			var polls atomic.Int32
			s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/selected-lessons/2/1":
					_, _ = io.WriteString(w, `{"data":[{"id":2}]}`)
				case "/add-drop-response/1/r1":
					polls.Add(1)
					_, _ = io.WriteString(w, `{"data":{"success":false}}`)
				default:
					t.Errorf("unexpected request after success: %s", r.URL)
				}
			}, func(raceRPC) {})
			s.plan.StartAt = float64(time.Now().Unix())
			if pending {
				s.plan.PendingRequests = map[int]string{1: "r1"}
			} else {
				s.plan.SelectedLessonIDs = []int{2}
			}
			s.run(context.Background())
			if (pending && polls.Load() != 1) || (!pending && polls.Load() != 0) {
				t.Fatalf("pending=%t polls=%d", pending, polls.Load())
			}
		})
	}
}

func TestRaceFirstRoundPreflightStopsWhenTurnFull(t *testing.T) {
	var full atomic.Bool
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/selected-lessons/2/1" {
			t.Errorf("unexpected request after confirmed full turn: %s", r.URL)
		}
		_, _ = io.WriteString(w, `{"data":[{"id":999}]}`)
	}, func(call raceRPC) {
		if call.Outcome == "race_done" {
			full.Store(call.TurnFull)
		}
	})
	s.plan.StartAt = float64(time.Now().Add(600*time.Millisecond).UnixNano()) / 1e9
	s.plan.LimitCount = testLimit(1)
	s.plan.TurnLessonIDs = []int{999}
	s.run(context.Background())
	if !full.Load() {
		t.Fatal("failed to stop when preflight showed a full turn")
	}
}
