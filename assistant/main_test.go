package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func testLimit(value int) *int { return &value }

type observeDispatch func(*http.Request) (*http.Response, error)

func (f observeDispatch) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func TestInitialRoundEntersTransportInPreferenceOrder(t *testing.T) {
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			fmt.Fprintf(w, `{"data":"r%d"}`, raceLessonID(t, r))
			return
		}
		_, _ = io.WriteString(w, `{"data":{"success":false}}`)
	}, func(raceRPC) {})
	s.plan.StartAt = float64(time.Now().Unix())
	s.plan.Lessons = []Lesson{s.plan.Lessons[3], s.plan.Lessons[4], s.plan.Lessons[1], s.plan.Lessons[0]}
	var mu sync.Mutex
	var sent []int
	transport := s.client.Transport
	if transport == nil {
		transport = http.DefaultTransport
	}
	s.client.Transport = observeDispatch(func(r *http.Request) (*http.Response, error) {
		if r.Method == http.MethodPost {
			copyReq := r.Clone(r.Context())
			body, err := r.GetBody()
			if err != nil {
				return nil, err
			}
			copyReq.Body = body
			defer body.Close()
			id := raceLessonID(t, copyReq)
			mu.Lock()
			sent = append(sent, id)
			mu.Unlock()
		}
		return transport.RoundTrip(r)
	})
	s.run(context.Background())
	if !slices.Equal(sent, []int{4, 5, 2, 1}) {
		t.Fatalf("requests entered the transport out of order: %v", sent)
	}
}

func TestMessageAndResultParsing(t *testing.T) {
	value := map[string]any{"errorMessage": map[string]any{"textZh": "教学班人数已满"}}
	if got := messageValue(value); got != "教学班人数已满" {
		t.Fatalf("unexpected message: %q", got)
	}
	for _, raw := range []string{"", "null", "0", "false", `"0"`} {
		if !successfulResult(json.RawMessage(raw)) {
			t.Fatalf("result %q should be successful", raw)
		}
	}
	if successfulResult(json.RawMessage("40001")) {
		t.Fatal("business error must not be accepted")
	}
	for _, value := range []any{true, float64(1), "1", "true"} {
		if !successValue(value) {
			t.Fatalf("success value %#v was rejected", value)
		}
	}
}

func TestConfigIsPortableAndSafetyCapped(t *testing.T) {
	path := filepath.Join(t.TempDir(), "selection-helper.json")
	raw := `{"server":"https://example.com/","token":"secret","workers":100,"requests_per_second":100}`
	if err := os.WriteFile(path, []byte(raw), 0o600); err != nil {
		t.Fatal(err)
	}
	config, err := loadConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	if config.Server != "https://example.com" || config.Workers != 6 || config.RequestsPerSecond != 12 {
		t.Fatalf("unexpected config: %+v", config)
	}
	if config.RetryMilliseconds != 200 || config.PollMilliseconds != 250 {
		t.Fatalf("unexpected timing config: %+v", config)
	}
}

func TestSchoolSubmitAndPendingResult(t *testing.T) {
	var polls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "jwt" {
			t.Errorf("missing school token")
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/add-request":
			if r.Method != http.MethodPost {
				t.Errorf("unexpected method: %s", r.Method)
			}
			body, _ := io.ReadAll(r.Body)
			var payload map[string]any
			if err := json.Unmarshal(body, &payload); err != nil {
				t.Error(err)
			}
			if payload["studentAssoc"] != float64(1) || payload["courseSelectTurnAssoc"] != float64(2) {
				t.Errorf("unexpected payload: %s", body)
			}
			_, _ = w.Write([]byte(`{"result":0,"data":"request-1"}`))
		case "/add-drop-response/1/request-1":
			if polls.Add(1) == 1 {
				_, _ = w.Write([]byte(`{"result":0,"data":null}`))
			} else {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
			}
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	worker := &Worker{config: Config{RequestsPerSecond: 12, PollMilliseconds: 0}}
	school := &School{
		worker:    worker,
		plan:      &Plan{StudentID: 1, TurnID: 2},
		client:    server.Client(),
		base:      server.URL,
		authToken: "jwt",
	}
	lesson := &Lesson{ID: 3, Request: map[string]any{"lessonAssoc": 3, "scheduleGroupAssoc": 4, "virtualCost": nil}}
	requestID, err := school.submit(lesson)
	if err != nil || requestID != "request-1" {
		t.Fatalf("submit failed: %q %v", requestID, err)
	}
	result, err := school.result(requestID)
	if err != nil || !successValue(result["success"]) {
		t.Fatalf("result failed: %#v %v", result, err)
	}
	if polls.Load() != 2 {
		t.Fatalf("expected pending response to be polled twice, got %d", polls.Load())
	}
}

func TestServerRPCUsesBearerConfig(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/assistant/claim" || r.Header.Get("Authorization") != "Bearer test-token" {
			t.Errorf("unexpected request: %s %s", r.URL.Path, r.Header.Get("Authorization"))
		}
		_, _ = w.Write([]byte(`{"plan":null,"server_time":1}`))
	}))
	defer server.Close()
	worker := &Worker{config: Config{Server: server.URL, Token: "test-token"}, http: server.Client()}
	var claim Claim
	if err := worker.rpc("claim", map[string]any{}, &claim); err != nil {
		t.Fatal(err)
	}
	if claim.Plan != nil || claim.ServerTime != 1 {
		t.Fatalf("unexpected claim: %+v", claim)
	}
}

func TestSchoolRunRetriesUntilSuccess(t *testing.T) {
	var submissions atomic.Int32
	token := strings.Repeat("a", 100) + ".bbb.ccc"
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/entry":
			_, _ = w.Write([]byte(`<script>location='course-selection/?token=` + token + `'</script>`))
		case "/selected-lessons/2/1":
			_, _ = w.Write([]byte(`{"result":0,"data":[]}`))
		case "/add-request":
			submissions.Add(1)
			_, _ = w.Write([]byte(`{"result":0,"data":"request-1"}`))
		case "/add-drop-response/1/request-1":
			if submissions.Load() == 1 {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":{"textZh":"人数已满"}}}`))
			} else {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
			}
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	var mu sync.Mutex
	outcomes := []string{}
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			mu.Lock()
			outcomes = append(outcomes, input["outcome"].(string))
			mu.Unlock()
		}
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, PollMilliseconds: 0, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()), Lessons: []Lesson{{
		ID: 3, Name: "瑜伽2", Request: map[string]any{"lessonAssoc": 3, "scheduleGroupAssoc": 4, "virtualCost": nil},
	}}}
	for range 2 {
		school := &School{worker: worker, plan: plan, client: schoolServer.Client(), entry: schoolServer.URL + "/entry", base: schoolServer.URL}
		school.run(context.Background())
	}
	if submissions.Load() != 2 {
		t.Fatalf("expected two automatic submissions, got %d", submissions.Load())
	}
	mu.Lock()
	defer mu.Unlock()
	if len(outcomes) != 2 || outcomes[0] != "retry" || outcomes[1] != "success" {
		t.Fatalf("unexpected outcomes: %#v", outcomes)
	}
}

func TestSchoolRunMultipleCoursesResumesOnlyRemaining(t *testing.T) {
	var mu sync.Mutex
	submissions := []int{}
	selectedIDs := map[int]bool{}
	secondAttempts := 0
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			mu.Lock()
			rows := make([]map[string]int, 0, len(selectedIDs))
			for id := range selectedIDs {
				rows = append(rows, map[string]int{"id": id})
			}
			mu.Unlock()
			_ = json.NewEncoder(w).Encode(map[string]any{"result": 0, "data": rows})
		case "/add-request":
			var payload struct {
				Requests []struct {
					Lesson int `json:"lessonAssoc"`
				} `json:"requestMiddleDtos"`
			}
			_ = json.NewDecoder(r.Body).Decode(&payload)
			lesson := payload.Requests[0].Lesson
			mu.Lock()
			submissions = append(submissions, lesson)
			if lesson == 2 {
				secondAttempts++
			}
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"request-` + fmt.Sprint(lesson) + `"}`))
		case "/add-drop-response/1/request-1":
			mu.Lock()
			selectedIDs[1] = true
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		case "/add-drop-response/1/request-2":
			mu.Lock()
			attempt := secondAttempts
			mu.Unlock()
			if attempt == 1 {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"人数已满"}}`))
			} else {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
			}
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			continueRun := input["outcome"] == "success" && input["lesson_id"] == float64(1)
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "continue": continueRun})
			return
		}
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, PollMilliseconds: 0, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()), Mode: "multiple", Lessons: []Lesson{
		{ID: 1, Name: "瑜伽2", Request: map[string]any{"lessonAssoc": 1}},
		{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
	}}
	for range 2 {
		school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
		school.run(context.Background())
	}
	mu.Lock()
	defer mu.Unlock()
	if fmt.Sprint(submissions) != "[1 2 2]" {
		t.Fatalf("unexpected submissions: %v", submissions)
	}
	if len(plan.SelectedLessonIDs) != 2 {
		t.Fatalf("expected both courses selected: %v", plan.SelectedLessonIDs)
	}
}

func TestSchoolReportSelectedHonorsTurnLimit(t *testing.T) {
	var reports atomic.Int32
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/assistant/finish" {
			reports.Add(1)
		}
		_, _ = w.Write([]byte(`{"ok":true,"continue":false}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	for _, tc := range []struct {
		name     string
		limit    *int
		target   int
		turnIDs  []int
		selected map[int]bool
		complete bool
	}{
		{"remaining target before turn limit", testLimit(3), 1, []int{2, 3}, map[int]bool{2: true}, true},
		{"remaining target without limit", nil, 1, nil, map[int]bool{2: true}, true},
		{"missing target falls back to limit", testLimit(2), 0, nil, map[int]bool{2: true, 3: true}, true},
		{"duplicate and unrelated classes", testLimit(2), 2, []int{2, 2, 3, 4}, map[int]bool{2: true, 999: true}, false},
		{"non-preference in this turn", testLimit(2), 2, []int{4}, map[int]bool{2: true, 4: true}, true},
		{"legacy preferences", testLimit(2), 2, nil, map[int]bool{2: true, 3: true}, true},
		{"legacy unrelated class", testLimit(2), 2, nil, map[int]bool{2: true, 999: true}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			reports.Store(0)
			plan := &Plan{
				ID: 9, Mode: "multiple", LimitCount: tc.limit, TargetCount: tc.target,
				TurnLessonIDs: tc.turnIDs, SelectedLessonIDs: []int{2, 3},
				Lessons: []Lesson{{ID: 1, Name: "瑜伽2"}, {ID: 2, Name: "网球2"}, {ID: 3, Name: "游泳2"}},
			}
			school := &School{worker: worker, plan: plan}
			stop, err := school.reportSelected(tc.selected, "")
			var expectedReports int32
			if tc.complete {
				expectedReports = 1
			}
			if err != nil || stop != tc.complete || reports.Load() != expectedReports {
				t.Fatalf("stop=%v reports=%d err=%v", stop, reports.Load(), err)
			}
		})
	}
}

func TestSchoolRunMonitorsFirstChoiceAfterFallback(t *testing.T) {
	var mu sync.Mutex
	submissions := []int{}
	firstAttempts := 0
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			_, _ = w.Write([]byte(`{"result":0,"data":[]}`))
		case "/add-request":
			var payload struct {
				Requests []struct {
					Lesson int `json:"lessonAssoc"`
				} `json:"requestMiddleDtos"`
			}
			_ = json.NewDecoder(r.Body).Decode(&payload)
			lesson := payload.Requests[0].Lesson
			mu.Lock()
			submissions = append(submissions, lesson)
			if lesson == 1 {
				firstAttempts++
			}
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"request-` + fmt.Sprint(lesson) + `"}`))
		case "/add-drop-response/1/request-1":
			mu.Lock()
			attempt := firstAttempts
			mu.Unlock()
			if attempt == 1 {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"人数已满"}}`))
			} else {
				_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
			}
		case "/add-drop-response/1/request-2":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		continueRun := false
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			continueRun = input["outcome"] == "removed"
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "continue": continueRun})
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, PollMilliseconds: 0, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()), MonitorFirst: true, Lessons: []Lesson{
		{ID: 1, Name: "瑜伽2", Request: map[string]any{"lessonAssoc": 1}},
		{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
	}}
	for round := range 2 {
		if round == 1 {
			plan.SelectedLessonIDs = []int{2}
		}
		school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
		school.run(context.Background())
	}
	mu.Lock()
	defer mu.Unlock()
	if fmt.Sprint(submissions) != "[1 2 1]" {
		t.Fatalf("unexpected submissions: %v", submissions)
	}
}

func TestSchoolMonitorWaitsForFallbackDrop(t *testing.T) {
	var submissions atomic.Int32
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			_, _ = w.Write([]byte(`{"result":0,"data":[{"id":2}]}`))
		case "/std-count":
			_, _ = w.Write([]byte(`{"result":0,"data":{"1":"0-0"}}`))
		case "/drop-predicate":
			_, _ = w.Write([]byte(`{"result":0,"data":"drop-1"}`))
		case "/predicate-response/1/drop-1":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"当前不允许退课"}}`))
		case "/add-request":
			submissions.Add(1)
			_, _ = w.Write([]byte(`{"result":0,"data":"unexpected"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	outcome := ""
	message := ""
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			outcome, _ = input["outcome"].(string)
			message, _ = input["message"].(string)
		}
		_, _ = w.Write([]byte(`{"ok":true,"continue":false}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()), MonitorFirst: true, AutoDrop: true, SelectedLessonIDs: []int{2}, Lessons: []Lesson{
		{ID: 1, Name: "瑜伽2", LimitCount: testLimit(1), Request: map[string]any{"lessonAssoc": 1}},
		{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
	}}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	school.run(context.Background())
	if submissions.Load() != 0 {
		t.Fatalf("fallback must be dropped before submitting, got %d submissions", submissions.Load())
	}
	if outcome != "retry" || !strings.Contains(message, "备选仍保留") {
		t.Fatalf("unexpected finish: %q %q", outcome, message)
	}
}

func TestSchoolDropsFallbackBeforeAddingFirstChoice(t *testing.T) {
	var mu sync.Mutex
	requests := []string{}
	selectedCalls := 0
	outcomes := []string{}
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			selectedCalls++
			if selectedCalls == 1 {
				_, _ = w.Write([]byte(`{"result":0,"data":[{"id":2}]}`))
			} else {
				_, _ = w.Write([]byte(`{"result":0,"data":[]}`))
			}
		case "/std-count":
			_, _ = w.Write([]byte(`{"result":0,"data":{"1":"0-0"}}`))
		case "/drop-predicate":
			body, _ := io.ReadAll(r.Body)
			var payload map[string]any
			_ = json.Unmarshal(body, &payload)
			if _, ok := payload["lessonAssocSet"]; !ok {
				t.Errorf("drop predicate payload: %s", body)
			}
			mu.Lock()
			requests = append(requests, "predicate")
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"drop-1"}`))
		case "/predicate-response/1/drop-1":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		case "/drop-request":
			body, _ := io.ReadAll(r.Body)
			var payload map[string]any
			_ = json.Unmarshal(body, &payload)
			if _, ok := payload["lessonAssocs"]; !ok {
				t.Errorf("drop request payload: %s", body)
			}
			mu.Lock()
			requests = append(requests, "drop")
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"drop-2"}`))
		case "/add-drop-response/1/drop-2":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		case "/add-request":
			mu.Lock()
			requests = append(requests, "add")
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"add-1"}`))
		case "/add-drop-response/1/add-1":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		continueRun := false
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			outcome, _ := input["outcome"].(string)
			mu.Lock()
			outcomes = append(outcomes, outcome)
			mu.Unlock()
			continueRun = outcome == "dropped"
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "continue": continueRun})
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, PollMilliseconds: 0, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()), MonitorFirst: true, AutoDrop: true, Monitoring: true, SelectedLessonIDs: []int{2}, Lessons: []Lesson{
		{ID: 1, Name: "瑜伽2", LimitCount: testLimit(1), Request: map[string]any{"lessonAssoc": 1}},
		{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
	}}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	school.run(context.Background())
	mu.Lock()
	defer mu.Unlock()
	if fmt.Sprint(requests) != "[predicate drop add]" {
		t.Fatalf("unexpected request order: %v", requests)
	}
	if fmt.Sprint(outcomes) != "[dropped success]" {
		t.Fatalf("unexpected outcomes: %v", outcomes)
	}
	if len(plan.SelectedLessonIDs) != 1 || plan.SelectedLessonIDs[0] != 1 {
		t.Fatalf("unexpected selected courses: %v", plan.SelectedLessonIDs)
	}
}

func TestSchoolMonitorDoesNotDropWithoutVacancy(t *testing.T) {
	var writes atomic.Int32
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			_, _ = w.Write([]byte(`{"result":0,"data":[{"id":2}]}`))
		case "/std-count":
			if r.URL.Query().Get("lessonIds") != "1" {
				t.Errorf("unexpected capacity query: %s", r.URL.RawQuery)
			}
			_, _ = w.Write([]byte(`{"result":0,"data":{"1":"1-0"}}`))
		case "/drop-predicate", "/drop-request", "/add-request":
			writes.Add(1)
			_, _ = w.Write([]byte(`{"result":0,"data":"unexpected"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	outcome := ""
	message := ""
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			outcome, _ = input["outcome"].(string)
			message, _ = input["message"].(string)
		}
		_, _ = w.Write([]byte(`{"ok":true,"continue":false}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, RetryMilliseconds: 200},
		http: rpcServer.Client(), log: log.New(io.Discard, "", 0)}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()),
		MonitorFirst: true, AutoDrop: true, Monitoring: true, SelectedLessonIDs: []int{2}, Lessons: []Lesson{
			{ID: 1, Name: "瑜伽2", LimitCount: testLimit(1), Request: map[string]any{"lessonAssoc": 1}},
			{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
		}}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	school.run(context.Background())
	if writes.Load() != 0 {
		t.Fatalf("no vacancy must not trigger writes, got %d", writes.Load())
	}
	if outcome != "retry" || !strings.Contains(message, "备选保持不变") || plan.RecoveryLessonID != nil {
		t.Fatalf("unexpected monitor result: %q %q %#v", outcome, message, plan.RecoveryLessonID)
	}
}

func TestSchoolRestoresFallbackAfterFirstChoiceFails(t *testing.T) {
	var mu sync.Mutex
	requests := []string{}
	outcomes := []string{}
	selectedCalls := 0
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			selectedCalls++
			if selectedCalls == 1 {
				_, _ = w.Write([]byte(`{"result":0,"data":[{"id":2}]}`))
			} else {
				_, _ = w.Write([]byte(`{"result":0,"data":[]}`))
			}
		case "/std-count":
			_, _ = w.Write([]byte(`{"result":0,"data":{"1":"0-0"}}`))
		case "/drop-predicate":
			mu.Lock()
			requests = append(requests, "predicate")
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"drop-1"}`))
		case "/predicate-response/1/drop-1":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		case "/drop-request":
			mu.Lock()
			requests = append(requests, "drop")
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"drop-2"}`))
		case "/add-drop-response/1/drop-2":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		case "/add-request":
			var payload struct {
				Requests []struct {
					Lesson int `json:"lessonAssoc"`
				} `json:"requestMiddleDtos"`
			}
			_ = json.NewDecoder(r.Body).Decode(&payload)
			lesson := payload.Requests[0].Lesson
			mu.Lock()
			requests = append(requests, fmt.Sprintf("add-%d", lesson))
			mu.Unlock()
			_, _ = w.Write([]byte(fmt.Sprintf(`{"result":0,"data":"request-%d"}`, lesson)))
		case "/add-drop-response/1/request-1":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"人数已满"}}`))
		case "/add-drop-response/1/request-2":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		continueRun := false
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			outcome, _ := input["outcome"].(string)
			mu.Lock()
			outcomes = append(outcomes, outcome)
			mu.Unlock()
			continueRun = outcome == "dropped"
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "continue": continueRun})
	}))
	defer rpcServer.Close()
	worker := &Worker{config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, PollMilliseconds: 0, RetryMilliseconds: 200},
		http: rpcServer.Client(), log: log.New(io.Discard, "", 0)}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()),
		MonitorFirst: true, AutoDrop: true, Monitoring: true, SelectedLessonIDs: []int{2}, Lessons: []Lesson{
			{ID: 1, Name: "瑜伽2", LimitCount: testLimit(1), Request: map[string]any{"lessonAssoc": 1}},
			{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
		}}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	school.run(context.Background())
	mu.Lock()
	defer mu.Unlock()
	if fmt.Sprint(requests) != "[predicate drop add-1 add-2]" {
		t.Fatalf("unexpected request order: %v", requests)
	}
	if fmt.Sprint(outcomes) != "[dropped success]" {
		t.Fatalf("unexpected outcomes: %v", outcomes)
	}
	if len(plan.SelectedLessonIDs) != 1 || plan.SelectedLessonIDs[0] != 2 || plan.RecoveryLessonID != nil {
		t.Fatalf("fallback was not restored: selected=%v recovery=%v", plan.SelectedLessonIDs, plan.RecoveryLessonID)
	}
}

func TestSchoolRestoreResumesSavedRequest(t *testing.T) {
	var submissions atomic.Int32
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/add-request":
			submissions.Add(1)
			_, _ = w.Write([]byte(`{"result":0,"data":"unexpected"}`))
		case "/add-drop-response/1/saved-restore":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"ok":true,"continue":false}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000},
		http: rpcServer.Client(), log: log.New(io.Discard, "", 0)}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, MonitorFirst: true, AutoDrop: true, Monitoring: true,
		PendingLessonID: testLimit(2), PendingRequestID: "saved-restore", PendingOperation: "restore", RecoveryLessonID: testLimit(2),
		Lessons: []Lesson{{ID: 1, Name: "瑜伽2"}, {ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}}}}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	if err := school.restoreFallback(&plan.Lessons[1], ""); err != nil {
		t.Fatal(err)
	}
	if submissions.Load() != 0 || plan.RecoveryLessonID != nil || len(plan.SelectedLessonIDs) != 1 || plan.SelectedLessonIDs[0] != 2 {
		t.Fatalf("restore did not resume cleanly: submissions=%d plan=%+v", submissions.Load(), plan)
	}
}

func TestSchoolRestoreFailureReportsManualCheck(t *testing.T) {
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/add-request":
			_, _ = w.Write([]byte(`{"result":0,"data":"restore-request"}`))
		case "/add-drop-response/1/restore-request":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"备选人数已满"}}`))
		case "/selected-lessons/2/1":
			_, _ = w.Write([]byte(`{"result":0,"data":[]}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	outcome := ""
	message := ""
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			outcome, _ = input["outcome"].(string)
			message, _ = input["message"].(string)
		}
		_, _ = w.Write([]byte(`{"ok":true,"continue":false}`))
	}))
	defer rpcServer.Close()
	worker := &Worker{config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000},
		http: rpcServer.Client(), log: log.New(io.Discard, "", 0)}
	plan := &Plan{ID: 9, StudentID: 1, TurnID: 2, MonitorFirst: true, AutoDrop: true, Monitoring: true, RecoveryLessonID: testLimit(2),
		Lessons: []Lesson{{ID: 1, Name: "瑜伽2"}, {ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}}}}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	if err := school.restoreFallback(&plan.Lessons[1], "第一志愿人数已满"); err != nil {
		t.Fatal(err)
	}
	if outcome != "failed" || !strings.Contains(message, "恢复失败") || !strings.Contains(message, "两门都未选中") {
		t.Fatalf("unexpected restore failure: %q %q", outcome, message)
	}
	if plan.RecoveryLessonID == nil || *plan.RecoveryLessonID != 2 {
		t.Fatalf("recovery marker must be retained after failure: %+v", plan.RecoveryLessonID)
	}
}

func TestSchoolLessonLimitAndSubmitWithoutScheduleGroup(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/query-lesson/1/2":
			var payload map[string]any
			if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
				t.Error(err)
			}
			if payload["canSelect"] != float64(1) {
				t.Errorf("expected canSelect=1, got %#v", payload["canSelect"])
			}
			if payload["pageSize"] != float64(20) {
				t.Errorf("expected pageSize=20, got %#v", payload["pageSize"])
			}
			ids, ok := payload["ids"].([]any)
			if !ok || len(ids) != 1 || ids[0] != float64(3) {
				t.Errorf("expected ids=[3], got %#v", payload["ids"])
			}
			_, _ = w.Write([]byte(`{"result":0,"data":{"lessons":[{"id":3,"limitCount":45}]}}`))
		case "/add-request":
			var payload map[string]any
			if err := json.NewDecoder(r.Body).Decode(&payload); err != nil {
				t.Error(err)
			}
			dtos, ok := payload["requestMiddleDtos"].([]any)
			if !ok || len(dtos) != 1 {
				t.Fatalf("unexpected requestMiddleDtos: %#v", payload["requestMiddleDtos"])
			}
			dto := dtos[0].(map[string]any)
			if _, hasGroup := dto["scheduleGroupAssoc"]; hasGroup {
				t.Errorf("expected scheduleGroupAssoc omitted, got %#v", dto)
			}
			if dto["lessonAssoc"] != float64(3) {
				t.Errorf("expected lessonAssoc=3, got %#v", dto["lessonAssoc"])
			}
			_, _ = w.Write([]byte(`{"result":0,"data":"request-no-group"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	worker := &Worker{config: Config{RequestsPerSecond: 1000, PollMilliseconds: 0}}
	school := &School{
		worker:    worker,
		plan:      &Plan{StudentID: 1, TurnID: 2, SemesterID: 181},
		client:    server.Client(),
		base:      server.URL,
		authToken: "jwt",
	}
	lesson := &Lesson{ID: 3, Request: map[string]any{"lessonAssoc": 3, "virtualCost": nil}}
	limit, err := school.lessonLimit(lesson)
	if err != nil || limit != 45 {
		t.Fatalf("unexpected limit: %d %v", limit, err)
	}
	requestID, err := school.submit(lesson)
	if err != nil || requestID != "request-no-group" {
		t.Fatalf("submit without scheduleGroupAssoc failed: %q %v", requestID, err)
	}
}

func TestSchoolRunMultipleModeReselectsManuallyDroppedCourse(t *testing.T) {
	var mu sync.Mutex
	submissions := []int{}
	removedLessons := []int{}
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			_, _ = w.Write([]byte(`{"result":0,"data":[]}`))
		case "/add-request":
			var payload struct {
				Requests []struct {
					Lesson int `json:"lessonAssoc"`
				} `json:"requestMiddleDtos"`
			}
			_ = json.NewDecoder(r.Body).Decode(&payload)
			lesson := payload.Requests[0].Lesson
			mu.Lock()
			submissions = append(submissions, lesson)
			mu.Unlock()
			_, _ = w.Write([]byte(`{"result":0,"data":"request-` + fmt.Sprint(lesson) + `"}`))
		case "/add-drop-response/1/request-1":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"人数已满"}}`))
		case "/add-drop-response/1/request-2":
			_, _ = w.Write([]byte(`{"result":0,"data":{"success":false,"errorMessage":"人数已满"}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer schoolServer.Close()
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		continueRun := false
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			if input["outcome"] == "removed" {
				mu.Lock()
				removedLessons = append(removedLessons, int(input["lesson_id"].(float64)))
				mu.Unlock()
				continueRun = true
			}
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "continue": continueRun})
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, PollMilliseconds: 0, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	plan := &Plan{
		ID: 9, StudentID: 1, TurnID: 2, StartAt: 0, EndAt: float64(time.Now().Add(10 * time.Second).Unix()),
		Mode: "multiple", TargetCount: 2, SelectedLessonIDs: []int{1},
		Lessons: []Lesson{
			{ID: 1, Name: "瑜伽2", Request: map[string]any{"lessonAssoc": 1}},
			{ID: 2, Name: "网球2", Request: map[string]any{"lessonAssoc": 2}},
		},
	}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	school.run(context.Background())
	mu.Lock()
	defer mu.Unlock()
	if fmt.Sprint(removedLessons) != "[1]" {
		t.Fatalf("expected lesson 1 reported as removed, got %v", removedLessons)
	}
	if fmt.Sprint(submissions) != "[1 2]" {
		t.Fatalf("expected both lessons attempted after manual drop, got %v", submissions)
	}
	if len(plan.SelectedLessonIDs) != 0 {
		t.Fatalf("expected selected IDs cleared, got %v", plan.SelectedLessonIDs)
	}
}

func TestWorkerSyncNowLogsUpcomingPlansAndUpdatesSeq(t *testing.T) {
	var buf strings.Builder
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/assistant/sync" {
			t.Errorf("unexpected path: %s", r.URL.Path)
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"ok":          true,
			"sync_seq":    7,
			"server_time": 1000,
			"plans": []map[string]any{{
				"id":             12,
				"turn_name":      "体育选课",
				"status":         "scheduled",
				"start_at":       1125,
				"lesson_count":   3,
				"selected_count": 0,
			}},
		})
	}))
	defer server.Close()
	worker := &Worker{
		config:    Config{Server: server.URL, Token: "test"},
		http:      server.Client(),
		log:       log.New(&buf, "", 0),
		refreshCh: make(chan struct{}, 1),
	}
	if err := worker.syncNow(true); err != nil {
		t.Fatalf("syncNow failed: %v", err)
	}
	if worker.syncSeq.Load() != 7 {
		t.Fatalf("expected syncSeq=7, got %d", worker.syncSeq.Load())
	}
	out := buf.String()
	if !strings.Contains(out, "主动刷新") || !strings.Contains(out, "体育选课") || !strings.Contains(out, "2分5秒") {
		t.Fatalf("unexpected log output: %q", out)
	}
}

func TestSchoolRunReloadsDuringPreStartWaitWhenSyncSeqChanges(t *testing.T) {
	var submitted atomic.Int32
	schoolServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		submitted.Add(1)
		http.NotFound(w, r)
	}))
	defer schoolServer.Close()
	var finishOutcome string
	rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/assistant/heartbeat" {
			_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "sync_seq": 5})
			return
		}
		if r.URL.Path == "/assistant/finish" {
			var input map[string]any
			_ = json.NewDecoder(r.Body).Decode(&input)
			finishOutcome, _ = input["outcome"].(string)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "continue": false})
	}))
	defer rpcServer.Close()
	worker := &Worker{
		config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 1000, RetryMilliseconds: 200},
		http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
	}
	worker.syncSeq.Store(2)
	plan := &Plan{
		ID: 9, StudentID: 1, TurnID: 2,
		StartAt: float64(time.Now().Add(30 * time.Second).Unix()),
		EndAt:   float64(time.Now().Add(60 * time.Second).Unix()),
		Lessons: []Lesson{{ID: 1, Name: "瑜伽2"}},
	}
	school := &School{worker: worker, plan: plan, client: schoolServer.Client(), base: schoolServer.URL, authToken: "jwt"}
	school.run(context.Background())
	if submitted.Load() != 0 {
		t.Fatalf("expected no school submission before StartAt, got %d", submitted.Load())
	}
	if finishOutcome != "retry" {
		t.Fatalf("expected retry outcome on sync reload, got %q", finishOutcome)
	}
	if worker.syncSeq.Load() != 5 {
		t.Fatalf("expected syncSeq updated to 5, got %d", worker.syncSeq.Load())
	}
}

func TestSchoolReportSelectedCorrelatesOnlyMatchingRequest(t *testing.T) {
	for _, known := range []bool{false, true} {
		t.Run(fmt.Sprintf("alreadyKnown=%t", known), func(t *testing.T) {
			var mu sync.Mutex
			reported := map[int]string{}
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/assistant/finish" {
					var call struct {
						LessonID  int    `json:"lesson_id"`
						RequestID string `json:"request_id"`
					}
					_ = json.NewDecoder(r.Body).Decode(&call)
					mu.Lock()
					reported[call.LessonID] = call.RequestID
					mu.Unlock()
				}
				_, _ = io.WriteString(w, `{"ok":true,"continue":true}`)
			}))
			defer server.Close()
			worker := &Worker{config: Config{Server: server.URL}, http: server.Client(), log: log.New(io.Discard, "", 0)}
			plan := &Plan{ID: 1, Mode: "multiple", Lessons: []Lesson{{ID: 1}, {ID: 7}}}
			plan.PendingLessonID, plan.PendingRequestID = &plan.Lessons[0].ID, "r1"
			if known {
				plan.SelectedLessonIDs = []int{1, 7}
			}
			s := &School{worker: worker, plan: plan}
			_, err := s.reportSelected(map[int]bool{1: true, 7: true}, plan.PendingRequestID)
			mu.Lock()
			defer mu.Unlock()
			if err != nil || len(reported) != 2 || reported[1] != "r1" || reported[7] != "" {
				t.Fatalf("mismatched request IDs: %v, err=%v", reported, err)
			}
		})
	}
}

func TestServerRPCsIgnoreSchoolCooldownAndSaturation(t *testing.T) {
	paths := []string{"claim", "sync", "heartbeat", "pending", "event", "finish"}
	const batches = 3
	total := len(paths) * batches
	arrived := make(chan string, total)
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		arrived <- r.URL.Path
		<-release
		_, _ = io.WriteString(w, `{"ok":true}`)
	}))
	defer server.Close()
	client := newRPCClient()
	defer client.CloseIdleConnections()
	transport := client.Transport.(*http.Transport)
	if transport == http.DefaultTransport || transport.MaxConnsPerHost != 0 ||
		transport.MaxIdleConnsPerHost < 32 || client.Timeout != 12*time.Second {
		t.Fatal("server RPCs need a dedicated, uncapped transport with idle reuse and timeout")
	}
	w := &Worker{http: client, config: Config{Server: server.URL, Token: "test", Workers: 6, RequestsPerSecond: 1},
		activeHTTP: 12, cooldownUntil: time.Now().Add(time.Minute)}
	done := make(chan error, total)
	for range batches {
		for _, path := range paths {
			go func() { done <- w.rpc(path, map[string]any{}, nil) }()
		}
	}
	timer := time.NewTimer(time.Second)
	defer timer.Stop()
	for range total {
		select {
		case <-arrived:
		case <-timer.C:
			close(release)
			t.Fatal("control or reporting RPCs waited for school slots or one another")
		}
	}
	close(release)
	for range total {
		if err := <-done; err != nil {
			t.Error(err)
		}
	}
	if !w.lastCall.IsZero() || w.activeHTTP != 12 || !w.cooldownUntil.After(time.Now()) {
		t.Fatal("server RPCs modified school limits")
	}
}

func TestSequentialOpeningDoesNotWaitForReportingRPCs(t *testing.T) {
	posted, polled := make(chan struct{}), make(chan struct{})
	s := mockRace(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/selected-lessons/2/1":
			_, _ = io.WriteString(w, `{"data":[]}`)
		case "/add-request":
			close(posted)
			_, _ = io.WriteString(w, `{"data":"r1"}`)
		case "/add-drop-response/1/r1":
			close(polled)
			_, _ = io.WriteString(w, `{"data":{"success":true}}`)
		default:
			t.Errorf("unexpected request: %s", r.URL)
		}
	}, func(call raceRPC) {
		var ready chan struct{}
		switch call.Method {
		case "/assistant/heartbeat", "/assistant/event":
			ready = posted
		case "/assistant/pending":
			ready = polled
		default:
			return
		}
		select {
		case <-ready:
		case <-time.After(time.Second):
			t.Errorf("school request blocked on %s", call.Method)
		}
	})
	s.plan.Mode, s.plan.StartAt = "single", float64(time.Now().Unix())
	s.plan.Lessons = s.plan.Lessons[:1]
	s.run(context.Background())
	select {
	case <-polled:
	default:
		t.Fatal("result was not checked")
	}
}

func TestSequentialLeaseLossStopsSchoolRequests(t *testing.T) {
	for _, status := range []int{http.StatusUnauthorized, http.StatusForbidden, http.StatusConflict} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			var beats, schoolCalls, finishes atomic.Int32
			rpcServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/assistant/heartbeat":
					beats.Add(1)
					w.WriteHeader(status)
					return
				case "/assistant/finish":
					finishes.Add(1)
				}
				_, _ = io.WriteString(w, `{"ok":true}`)
			}))
			defer rpcServer.Close()
			school := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				schoolCalls.Add(1)
				_, _ = io.WriteString(w, `{"data":{"success":true}}`)
			}))
			defer school.Close()
			w := &Worker{
				config: Config{Server: rpcServer.URL, Token: "test", RequestsPerSecond: 12},
				http:   rpcServer.Client(), log: log.New(io.Discard, "", 0),
			}
			plan := &Plan{ID: 10, StudentID: 1, TurnID: 2, EndAt: float64(time.Now().Unix() + 60),
				Mode: "single", Lessons: []Lesson{{ID: 1}, {ID: 2}}}
			s := &School{worker: w, plan: plan, client: school.Client(), base: school.URL, authToken: "jwt"}
			ctx, cancel := context.WithTimeout(context.Background(), time.Second)
			defer cancel()
			plan.StartAt = float64(time.Now().Unix() + 10)
			s.run(ctx)
			plan.StartAt = float64(time.Now().Unix() - 10)
			s.run(ctx)
			plan.PendingLessonID, plan.PendingRequestID, plan.PendingOperation = testLimit(2), "saved", "drop_predicate"
			if outcome, err := s.dropFallback(&plan.Lessons[1]); err != nil || outcome != "stop" {
				t.Fatalf("lost lease should stop pending drop, got %q %v", outcome, err)
			}
			if beats.Load() != 3 || schoolCalls.Load() != 0 || finishes.Load() != 0 {
				t.Fatalf("beats=%d school=%d finishes=%d", beats.Load(), schoolCalls.Load(), finishes.Load())
			}
		})
	}
}

func TestTransientHeartbeatFailureKeepsLocalExecution(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadGateway)
	}))
	defer server.Close()
	w := &Worker{config: Config{Server: server.URL, Token: "test"}, http: server.Client()}
	s := &School{worker: w, plan: &Plan{ID: 4, Mode: "single"}}
	if !s.heartbeat() {
		t.Fatal("gateway failure incorrectly revoked the plan")
	}
	server.Close()
	if !s.heartbeat() {
		t.Fatal("connection failure incorrectly revoked the plan")
	}
}
