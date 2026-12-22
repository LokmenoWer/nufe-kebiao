package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const version = "1.6.3"
const resultPolls = 8

var assistantFeatures = []string{"multiple", "preference_limit", "monitor_first", "auto_drop", "seat_swap", "active_sync", "race", "parallel_first", "turn_limit_scope"}

var errAuthentication = errors.New("学校登录态已失效，请在网页重新登录后下载新配对包")

type Config struct {
	Server            string `json:"server"`
	Token             string `json:"token"`
	Workers           int    `json:"workers"`
	RequestsPerSecond int    `json:"requests_per_second"`
	RetryMilliseconds int    `json:"retry_milliseconds"`
	PollMilliseconds  int    `json:"poll_milliseconds"`
}

type Cookie struct {
	Name    string `json:"name"`
	Value   string `json:"value"`
	Domain  string `json:"domain"`
	Path    string `json:"path"`
	Secure  bool   `json:"secure"`
	Expires int64  `json:"expires"`
}

type Lesson struct {
	ID         int            `json:"id"`
	Name       string         `json:"name"`
	LimitCount *int           `json:"limit_count"`
	Request    map[string]any `json:"request"`
}

type Plan struct {
	publishedAt       float64        // original opening before claim clock alignment
	ID                int            `json:"id"`
	StudentID         int            `json:"student_id"`
	TurnID            int            `json:"turn_id"`
	TurnLessonIDs     []int          `json:"turn_lesson_ids,omitempty"`
	SemesterID        int            `json:"semester_id"`
	StartAt           float64        `json:"start_at"`
	EndAt             float64        `json:"end_at"`
	Attempts          int            `json:"attempts"`
	PendingLessonID   *int           `json:"pending_lesson_id"`
	PendingRequestID  string         `json:"pending_request_id"`
	PendingRequests   map[int]string `json:"pending_requests"`
	PendingOperation  string         `json:"pending_operation"`
	Monitoring        bool           `json:"monitoring"`
	RecoveryLessonID  *int           `json:"recovery_lesson_id"`
	SelectedLessonIDs []int          `json:"selected_lesson_ids"`
	Mode              string         `json:"mode"`
	LimitCount        *int           `json:"limit_count"`
	TargetCount       int            `json:"target_count"`
	MonitorFirst      bool           `json:"monitor_first"`
	AutoDrop          bool           `json:"auto_drop"`
	Lessons           []Lesson       `json:"lessons"`
}

type UpcomingPlan struct {
	ID            int     `json:"id"`
	TurnName      string  `json:"turn_name"`
	Status        string  `json:"status"`
	Mode          string  `json:"mode"`
	MonitorFirst  bool    `json:"monitor_first"`
	StartAt       float64 `json:"start_at"`
	EndAt         float64 `json:"end_at"`
	LessonCount   int     `json:"lesson_count"`
	SelectedCount int     `json:"selected_count"`
}

type SyncResponse struct {
	OK         bool           `json:"ok"`
	SyncSeq    int64          `json:"sync_seq"`
	Plans      []UpcomingPlan `json:"plans"`
	ServerTime float64        `json:"server_time"`
}

type Claim struct {
	Plan       *Plan          `json:"plan"`
	Cookies    []Cookie       `json:"cookies"`
	EntryURL   string         `json:"entry_url"`
	APIBase    string         `json:"api_base"`
	ServerTime float64        `json:"server_time"`
	SyncSeq    int64          `json:"sync_seq"`
	Upcoming   []UpcomingPlan `json:"upcoming"`
}

type Worker struct {
	config        Config
	http          *http.Client
	socket        *rpcSocket
	log           *log.Logger
	rateMu        sync.Mutex
	lastCall      time.Time
	activeHTTP    int
	released      chan struct{}
	cooldownUntil time.Time
	openings      map[openingKey]float64 // protected by rateMu
	refreshCh     chan struct{}
	syncSeq       atomic.Int64
	summaryMu     sync.Mutex
	lastSummary   string
}

type School struct {
	worker     *Worker
	plan       *Plan
	client     *http.Client
	entry      string
	base       string
	authToken  string
	lastBeat   time.Time
	activeHTTP int // protected by worker.rateMu
	warmup     *openingClock
}

type schoolError struct {
	status  int
	message string
}

func (e *schoolError) Error() string { return e.message }

func newRPCClient() *http.Client {
	// Server communication has its own connection pool and never consumes
	// school request slots. Idle reuse is independent of active concurrency.
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.MaxConnsPerHost = 0
	transport.MaxIdleConnsPerHost = 32
	return &http.Client{Transport: transport, Timeout: rpcTimeout}
}

func main() {
	configPath := flag.String("config", "", "配对配置文件路径")
	showVersion := flag.Bool("version", false, "显示版本")
	flag.Parse()
	if *showVersion {
		fmt.Printf("南财课表本地抢课助手 %s (%s/%s)\n", version, runtime.GOOS, runtime.GOARCH)
		return
	}
	executable, err := os.Executable()
	if err != nil {
		log.Fatal(err)
	}
	directory := filepath.Dir(executable)
	if *configPath == "" {
		*configPath = filepath.Join(directory, "selection-helper.json")
	}
	logFile, err := os.OpenFile(filepath.Join(directory, "selection-helper.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		log.Fatal(err)
	}
	defer logFile.Close()
	logger := log.New(io.MultiWriter(os.Stdout, logFile), "", log.LstdFlags)
	logger.Printf("南财课表本地抢课助手 %s 已启动（按 r + 回车可随时主动刷新方案，按 Ctrl+C 退出）", version)
	config, err := loadConfig(*configPath)
	if err != nil {
		logger.Fatal(err)
	}
	worker := &Worker{
		config:    config,
		http:      newRPCClient(),
		socket:    newRPCSocket(config),
		log:       logger,
		refreshCh: make(chan struct{}, 1),
	}
	defer worker.socket.close()
	defer worker.http.CloseIdleConnections()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	worker.startRefreshInput(ctx)
	worker.run(ctx)
	logger.Print("助手已退出")
}

func loadConfig(path string) (Config, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return Config{}, fmt.Errorf("无法读取配对配置 %s：%w；请重新下载并完整解压配对包", path, err)
	}
	var config Config
	if err := json.Unmarshal(raw, &config); err != nil {
		return Config{}, fmt.Errorf("配对配置格式不正确：%w", err)
	}
	config.Server = strings.TrimRight(strings.TrimSpace(config.Server), "/")
	parsed, err := url.Parse(config.Server)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "https" && parsed.Scheme != "http") {
		return Config{}, errors.New("配对配置中的服务器地址不正确")
	}
	if parsed.Scheme == "http" && parsed.Hostname() != "localhost" && parsed.Hostname() != "127.0.0.1" && parsed.Hostname() != "::1" {
		return Config{}, errors.New("远程服务器必须使用 HTTPS，以保护配对令牌和学校会话")
	}
	if config.Token == "" {
		return Config{}, errors.New("配对配置缺少访问令牌")
	}
	limits := config.baseLimits()
	config.Workers, config.RequestsPerSecond = limits.concurrent, limits.rate
	if config.RetryMilliseconds < 200 {
		config.RetryMilliseconds = 200
	}
	if config.PollMilliseconds < 250 {
		config.PollMilliseconds = 250
	}
	return config, nil
}

func (w *Worker) observeSyncSeq(seq int64) bool {
	for {
		current := w.syncSeq.Load()
		if seq <= current {
			return false
		}
		if w.syncSeq.CompareAndSwap(current, seq) {
			return true
		}
	}
}

func (w *Worker) startRefreshInput(ctx context.Context) {
	if w.refreshCh == nil {
		return
	}
	go func() {
		scanner := bufio.NewScanner(os.Stdin)
		for scanner.Scan() {
			if ctx.Err() != nil {
				return
			}
			line := strings.ToLower(strings.TrimSpace(scanner.Text()))
			if line == "" || line == "r" || line == "refresh" || line == "sync" {
				select {
				case w.refreshCh <- struct{}{}:
				default:
				}
			}
		}
	}()
}

func formatCountdown(seconds float64) string {
	total := int(seconds)
	if total <= 0 {
		return "已开放"
	}
	if total >= 3600 {
		return fmt.Sprintf("还有 %d小时%d分 开放", total/3600, (total%3600)/60)
	}
	if total >= 60 {
		return fmt.Sprintf("还有 %d分%d秒 开放", total/60, total%60)
	}
	return fmt.Sprintf("还有 %d秒 开放", total)
}

func planStatusLabel(status string) string {
	switch status {
	case "scheduled":
		return "待开放"
	case "running":
		return "执行中"
	case "monitoring":
		return "监控第一志愿"
	default:
		return status
	}
}

func (w *Worker) formatSummary(plans []UpcomingPlan, serverTime float64) string {
	if len(plans) == 0 {
		return "当前没有待执行或监控中的抢课计划"
	}
	parts := make([]string, 0, len(plans))
	for _, p := range plans {
		name := p.TurnName
		if name == "" {
			name = fmt.Sprintf("计划 #%d", p.ID)
		}
		state := planStatusLabel(p.Status)
		if p.Status == "scheduled" && serverTime > 0 && p.StartAt > serverTime {
			state = formatCountdown(p.StartAt - serverTime)
		}
		parts = append(parts, fmt.Sprintf("%s（%s，%d 门志愿，已选 %d）", name, state, p.LessonCount, p.SelectedCount))
	}
	return fmt.Sprintf("共 %d 个计划：%s", len(plans), strings.Join(parts, "；"))
}

func (w *Worker) logSummary(source string, plans []UpcomingPlan, serverTime float64, force bool) {
	summary := w.formatSummary(plans, serverTime)
	w.summaryMu.Lock()
	unchanged := summary == w.lastSummary
	w.lastSummary = summary
	w.summaryMu.Unlock()
	if !force && unchanged {
		return
	}
	w.rateMu.Lock()
	coolLeft := time.Until(w.cooldownUntil)
	w.rateMu.Unlock()
	extra := ""
	if coolLeft > 0 {
		extra = fmt.Sprintf("（限流冷却剩余 %.0f 秒）", coolLeft.Seconds())
	}
	if w.log != nil {
		w.log.Printf("%s：%s%s", source, summary, extra)
	}
}

func (w *Worker) syncNow(forceLog bool) error {
	var resp SyncResponse
	if err := w.rpc("sync", map[string]any{"features": assistantFeatures}, &resp); err != nil {
		return err
	}
	w.observeSyncSeq(resp.SyncSeq)
	w.logSummary("主动刷新", resp.Plans, resp.ServerTime, forceLog)
	return nil
}

func (w *Worker) run(ctx context.Context) {
	// Claim already syncs features and returns the upcoming plans.
	active := 0
	done := make(chan struct{})
	for {
		for active < w.config.Workers && ctx.Err() == nil {
			var claim Claim
			sent := time.Now()
			err := w.rpc("claim", map[string]any{"features": assistantFeatures}, &claim)
			received := time.Now()
			if err != nil {
				w.log.Printf("领取计划失败：%v", err)
				time.Sleep(time.Second)
				continue
			}
			advanced := w.observeSyncSeq(claim.SyncSeq)
			if claim.Upcoming != nil || advanced {
				source := "方案更新"
				if advanced {
					source = "同步最新方案"
				}
				w.logSummary(source, claim.Upcoming, claim.ServerTime, advanced)
			}
			if claim.Plan == nil {
				break
			}
			active++
			plan := claim.Plan
			plan.alignSchedule(claim.ServerTime, sent, received)
			school, err := w.newSchool(claim)
			if err != nil {
				w.log.Printf("计划 %d 初始化失败：%v", plan.ID, err)
				w.finish(plan.ID, "failed", nil, "本地助手初始化失败", "")
				active--
				continue
			}
			w.log.Printf("计划 %d 开始执行，第 %d 轮", plan.ID, plan.Attempts)
			go func() {
				defer func() { done <- struct{}{} }()
				school.run(ctx)
			}()
		}
		if ctx.Err() != nil {
			for active > 0 {
				<-done
				active--
			}
			return
		}
		if active == 0 {
			select {
			case <-ctx.Done():
			case <-w.refreshCh:
				if err := w.syncNow(true); err != nil {
					w.log.Printf("主动刷新失败：%v", err)
				}
			case <-time.After(time.Second):
			}
			continue
		}
		select {
		case <-done:
			active--
		case <-ctx.Done():
		case <-w.refreshCh:
			if err := w.syncNow(true); err != nil {
				w.log.Printf("主动刷新失败：%v", err)
			}
		case <-time.After(300 * time.Millisecond):
		}
	}
}

func (w *Worker) rpc(path string, input any, output any) error {
	raw, err := json.Marshal(input)
	if err != nil {
		return err
	}
	if w.socket != nil {
		if err := w.socket.call(path, raw, output); !errors.Is(err, errNoSocket) {
			return err
		}
	}
	req, err := http.NewRequest(http.MethodPost, w.config.Server+"/assistant/"+path, bytes.NewReader(raw))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+w.config.Token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	response, err := w.http.Do(req)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 4<<20))
	if err != nil {
		return err
	}
	return decodeRPC(response.StatusCode, body, output)
}

type rpcError struct {
	status  int
	message string
}

func (e *rpcError) Error() string { return fmt.Sprintf("服务器返回 %d：%s", e.status, e.message) }

func decodeRPC(status int, body []byte, output any) error {
	if status < 200 || status >= 300 {
		return &rpcError{status, responseMessage(body)}
	}
	if output == nil || len(body) == 0 {
		return nil
	}
	return json.Unmarshal(body, output)
}

func responseMessage(body []byte) string {
	var value any
	if json.Unmarshal(body, &value) == nil {
		if text := messageValue(value); text != "" {
			return text
		}
	}
	return shortText(string(body), 300)
}

func (w *Worker) finish(planID int, outcome string, lessonID *int, message, requestID string) bool {
	input := map[string]any{"outcome": outcome, "message": message}
	if lessonID != nil {
		input["lesson_id"] = *lessonID
	}
	if requestID != "" {
		input["request_id"] = requestID
	}
	return w.postFinish(planID, input)
}

func (w *Worker) postFinish(planID int, input map[string]any) bool {
	input["plan_id"] = planID
	for attempt := 0; ; attempt++ {
		var result struct {
			Continue bool `json:"continue"`
		}
		if err := w.rpc("finish", input, &result); err == nil {
			return result.Continue
		} else if errors.Is(err, errSent) {
			w.log.Printf("计划 %d 状态上报异常：%v", planID, err)
			return false
		} else {
			w.log.Printf("计划 %d 状态上报失败，将重试：%v", planID, err)
		}
		time.Sleep(time.Second)
		if attempt >= 30 {
			return false
		}
	}
}

func (w *Worker) newSchool(claim Claim) (*School, error) {
	jar, err := cookiejar.New(nil)
	if err != nil {
		return nil, err
	}
	for _, cookie := range claim.Cookies {
		domain := strings.TrimPrefix(cookie.Domain, ".")
		if domain == "" {
			domain = "jwxt.nufe.edu.cn"
		}
		cookieURL := &url.URL{Scheme: "https", Host: domain, Path: "/"}
		path := cookie.Path
		if path == "" {
			path = "/"
		}
		httpCookie := &http.Cookie{Name: cookie.Name, Value: cookie.Value, Domain: cookie.Domain, Path: path, Secure: cookie.Secure}
		if cookie.Expires > 0 {
			httpCookie.Expires = time.Unix(cookie.Expires, 0)
		}
		jar.SetCookies(cookieURL, []*http.Cookie{httpCookie})
	}
	return &School{
		worker: w,
		plan:   claim.Plan,
		client: &http.Client{Timeout: 8 * time.Second, Jar: jar},
		entry:  claim.EntryURL,
		base:   strings.TrimRight(claim.APIBase, "/"),
	}, nil
}

type schoolSender func(*http.Request) (int, []byte, error)

func (s *School) request(req *http.Request) (int, []byte, error) {
	return s.pacedRequest(req, false)
}

func (s *School) enrollmentRequest(req *http.Request) (int, []byte, error) {
	return s.pacedRequest(req, true)
}

func (s *School) pacedRequest(req *http.Request, enrollment bool) (int, []byte, error) {
	if err := s.throttle(req.Context(), enrollment); err != nil {
		return 0, nil, err
	}
	defer s.release()
	return s.sendReserved(req)
}

func (s *School) sendReserved(req *http.Request) (int, []byte, error) {
	client := s.client
	if req.Method == http.MethodPost && strings.HasSuffix(req.URL.Path, "/add-request") {
		// Never replay an enrollment POST at a redirect target, including 307/308.
		one := *client
		one.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
		client = &one
	}
	var sent time.Time
	if s.warmup != nil {
		sent = time.Now()
	}
	response, err := client.Do(req)
	if err != nil {
		return 0, nil, err
	}
	defer response.Body.Close()
	s.worker.observeResponse(response)
	body, err := io.ReadAll(io.LimitReader(response.Body, 8<<20))
	if c := s.warmup; c != nil && err == nil {
		c.response, c.sent, c.received = response, sent, time.Now()
	}
	return response.StatusCode, body, err
}

func (w *Worker) observeResponse(response *http.Response) {
	if response.StatusCode != http.StatusTooManyRequests && response.StatusCode != http.StatusServiceUnavailable {
		return
	}
	pause := 30 * time.Second
	if value := response.Header.Get("Retry-After"); value != "" {
		if parsed, err := time.ParseDuration(value + "s"); err == nil && parsed > 0 {
			pause = parsed
		} else if parsedAt, err := http.ParseTime(value); err == nil {
			pause = time.Until(parsedAt)
		}
	}
	if pause > 10*time.Minute {
		pause = 10 * time.Minute
	}
	w.rateMu.Lock()
	if until := time.Now().Add(pause); until.After(w.cooldownUntil) {
		w.cooldownUntil = until
	}
	w.rateMu.Unlock()
}

func (s *School) token(ctx context.Context) (string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.entry, nil)
	if err != nil {
		return "", err
	}
	status, body, err := s.request(req)
	if err != nil {
		return "", err
	}
	if status == 401 || status == 403 {
		return "", errAuthentication
	}
	if status < 200 || status >= 400 {
		return "", fmt.Errorf("选课入口返回 HTTP %d", status)
	}
	pattern := regexp.MustCompile(`course-selection/\?token=([^'"<> ]+)`)
	match := pattern.FindSubmatch(body)
	if len(match) != 2 {
		return "", errAuthentication
	}
	token, err := url.QueryUnescape(string(match[1]))
	if err != nil || len(token) < 100 || len(token) > 4096 || strings.Count(token, ".") != 2 {
		return "", errors.New("学校选课令牌格式异常")
	}
	s.authToken = token
	s.acceptWarmupSample()
	return token, nil
}

func (s *School) api(method, path string, payload any) (json.RawMessage, error) {
	return s.apiWith(method, path, payload, s.request)
}

func (s *School) apiWith(method, path string, payload any, send schoolSender) (json.RawMessage, error) {
	var reader io.Reader
	if payload != nil {
		raw, err := json.Marshal(payload)
		if err != nil {
			return nil, err
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, s.base+path, reader)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", s.authToken)
	req.Header.Set("Accept", "application/json")
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	status, body, err := send(req)
	if err != nil {
		return nil, err
	}
	if status == 401 || status == 403 {
		return nil, errAuthentication
	}
	if status >= 300 {
		return nil, &schoolError{status: status, message: fmt.Sprintf("学校选课接口返回 %d：%s", status, responseMessage(body))}
	}
	var envelope map[string]json.RawMessage
	if err := json.Unmarshal(body, &envelope); err != nil {
		return nil, errors.New("学校选课接口返回了非 JSON 内容")
	}
	if raw, ok := envelope["result"]; ok && !successfulResult(raw) {
		var value any
		_ = json.Unmarshal(body, &value)
		message := messageValue(value)
		if message == "" {
			message = "学校选课系统拒绝了请求"
		}
		return nil, &schoolError{status: status, message: message}
	}
	return envelope["data"], nil
}

func successfulResult(raw json.RawMessage) bool {
	text := strings.TrimSpace(string(raw))
	return len(text) == 0 || text == "null" || text == "0" || text == "false" || text == `"0"`
}

func (s *School) selected() (map[int]bool, error) {
	return s.selectedWith(s.enrollmentRequest)
}

func (s *School) selectedWith(send schoolSender) (map[int]bool, error) {
	data, err := s.apiWith(http.MethodGet, fmt.Sprintf("/selected-lessons/%d/%d", s.plan.TurnID, s.plan.StudentID), nil, send)
	if err != nil {
		return nil, err
	}
	var rows []struct {
		ID int `json:"id"`
	}
	if len(data) == 0 || string(data) == "null" {
		return map[int]bool{}, nil
	}
	if err := json.Unmarshal(data, &rows); err != nil {
		return nil, errors.New("已选课程格式异常")
	}
	selected := make(map[int]bool, len(rows))
	for _, row := range rows {
		selected[row.ID] = true
	}
	return selected, nil
}

// The school may return enrollments from the entire semester. Count only
// known classes in this turn, including preferences on older or partial plans.
func (p *Plan) turnFull(selected map[int]bool) bool {
	if p.LimitCount == nil || *p.LimitCount <= 0 || len(selected) < *p.LimitCount {
		return false
	}
	matched := make(map[int]bool, len(selected))
	for _, lesson := range p.Lessons {
		if selected[lesson.ID] {
			matched[lesson.ID] = true
		}
	}
	for _, id := range p.TurnLessonIDs {
		if selected[id] {
			matched[id] = true
		}
	}
	return len(matched) >= *p.LimitCount
}

func (s *School) knownSelected() map[int]bool {
	selected := make(map[int]bool, len(s.plan.SelectedLessonIDs))
	for _, id := range s.plan.SelectedLessonIDs {
		selected[id] = true
	}
	return selected
}

func (s *School) monitoring() bool {
	return s.plan.Mode != "multiple" && s.plan.MonitorFirst && len(s.plan.Lessons) > 0 &&
		(s.plan.Monitoring || len(s.plan.SelectedLessonIDs) > 0) && !s.knownSelected()[s.plan.Lessons[0].ID]
}

func (s *School) activeLessons(selected map[int]bool) []Lesson {
	if s.monitoring() {
		return s.plan.Lessons[:1]
	}
	lessons := make([]Lesson, 0, len(s.plan.Lessons))
	for _, lesson := range s.plan.Lessons {
		if s.plan.Mode != "multiple" || !selected[lesson.ID] {
			lessons = append(lessons, lesson)
		}
	}
	return lessons
}

func (s *School) markSelected(lessonID int) {
	if !s.knownSelected()[lessonID] {
		s.plan.SelectedLessonIDs = append(s.plan.SelectedLessonIDs, lessonID)
	}
	if s.plan.PendingLessonID != nil && *s.plan.PendingLessonID == lessonID {
		s.plan.PendingLessonID = nil
		s.plan.PendingRequestID = ""
		s.plan.PendingOperation = ""
	}
}

func (s *School) markDropped(lessonID int, trackRecovery bool) {
	selected := s.plan.SelectedLessonIDs[:0]
	for _, id := range s.plan.SelectedLessonIDs {
		if id != lessonID {
			selected = append(selected, id)
		}
	}
	s.plan.SelectedLessonIDs = selected
	if s.plan.Mode != "multiple" && s.plan.MonitorFirst {
		s.plan.Monitoring = true
	}
	if trackRecovery {
		id := lessonID
		s.plan.RecoveryLessonID = &id
	}
	if s.plan.PendingLessonID != nil && *s.plan.PendingLessonID == lessonID {
		s.plan.PendingLessonID = nil
		s.plan.PendingRequestID = ""
		s.plan.PendingOperation = ""
	}
}

func (s *School) reportSelected(selected map[int]bool, requestID string) (bool, error) {
	requestLessonID := s.plan.PendingLessonID
	if s.plan.PendingOperation == "drop" || s.plan.PendingOperation == "drop_predicate" {
		requestLessonID = nil
	}
	return s.reportSelectedFor(selected, requestLessonID, requestID)
}

func (s *School) reportSelectedFor(selected map[int]bool, requestLessonID *int, requestID string) (bool, error) {
	report := func(lesson *Lesson) bool {
		// Reconciliation may find a different preference that the student
		// enrolled in separately while the original request was pending.
		id := ""
		if requestLessonID != nil && lesson.ID == *requestLessonID {
			id = requestID
		}
		return s.worker.finish(s.plan.ID, "success", &lesson.ID, "已选中 "+lesson.Name, id)
	}
	known := s.knownSelected()
	reported := false
	for i := range s.plan.Lessons {
		lesson := &s.plan.Lessons[i]
		if !selected[lesson.ID] || known[lesson.ID] {
			continue
		}
		s.worker.log.Printf("计划 %d 已核对选中 %s", s.plan.ID, lesson.Name)
		s.markSelected(lesson.ID)
		known[lesson.ID] = true
		reported = true
		if !report(lesson) {
			return true, nil
		}
	}
	complete := false
	if s.plan.Mode == "multiple" {
		// The server already deducted prior enrollments from the plan target.
		target := s.plan.TargetCount
		if target <= 0 && s.plan.LimitCount != nil && *s.plan.LimitCount > 0 {
			target = *s.plan.LimitCount
		}
		if target <= 0 {
			target = len(s.plan.Lessons)
		}
		planSelectedCount := 0
		for _, lesson := range s.plan.Lessons {
			if selected[lesson.ID] {
				planSelectedCount++
			}
		}
		complete = len(s.plan.Lessons) > 0 && (planSelectedCount >= target || s.plan.turnFull(selected))
	} else {
		for _, lesson := range s.plan.Lessons {
			if selected[lesson.ID] && (lesson.ID == s.plan.Lessons[0].ID || !s.plan.MonitorFirst) {
				complete = true
			}
		}
	}
	if complete && !reported && len(s.plan.Lessons) > 0 {
		for i := range s.plan.Lessons {
			lesson := &s.plan.Lessons[i]
			if selected[lesson.ID] && !report(lesson) {
				return true, nil
			}
		}
	}
	return false, nil
}

func (s *School) submit(lesson *Lesson) (string, error) {
	return s.submitWith(lesson, s.enrollmentRequest)
}

func (s *School) submitWith(lesson *Lesson, send schoolSender) (string, error) {
	data, err := s.apiWith(http.MethodPost, "/add-request", map[string]any{
		"studentAssoc":          s.plan.StudentID,
		"courseSelectTurnAssoc": s.plan.TurnID,
		"requestMiddleDtos":     []map[string]any{lesson.Request},
		"coursePackAssoc":       nil,
	}, send)
	if err != nil {
		return "", err
	}
	var text string
	if json.Unmarshal(data, &text) == nil && strings.TrimSpace(text) != "" {
		return text, nil
	}
	var number json.Number
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	if err := decoder.Decode(&number); err == nil && number.String() != "" {
		return number.String(), nil
	}
	return "", errors.New("学校没有返回选课请求编号")
}

func (s *School) submitDrop(lesson *Lesson, predicate bool) (string, error) {
	path := "/drop-request"
	payload := map[string]any{
		"studentAssoc": s.plan.StudentID, "courseSelectTurnAssoc": s.plan.TurnID,
		"lessonAssocs": []int{lesson.ID}, "coursePackAssoc": nil,
	}
	if predicate {
		path = "/drop-predicate"
		payload = map[string]any{
			"studentAssoc": s.plan.StudentID, "courseSelectTurnAssoc": s.plan.TurnID,
			"lessonAssocSet": []int{lesson.ID},
		}
	}
	data, err := s.api(http.MethodPost, path, payload)
	if err != nil {
		return "", err
	}
	var text string
	if json.Unmarshal(data, &text) == nil && strings.TrimSpace(text) != "" {
		return text, nil
	}
	var number json.Number
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	if err := decoder.Decode(&number); err == nil && number.String() != "" {
		return number.String(), nil
	}
	return "", errors.New("学校没有返回退课请求编号")
}

func (s *School) lessonLimit(lesson *Lesson) (int, error) {
	if lesson.LimitCount != nil && *lesson.LimitCount > 0 {
		return *lesson.LimitCount, nil
	}
	data, err := s.api(http.MethodPost, fmt.Sprintf("/query-lesson/%d/%d", s.plan.StudentID, s.plan.TurnID), map[string]any{
		"turnId": s.plan.TurnID, "studentId": s.plan.StudentID, "semesterId": s.plan.SemesterID,
		"pageNo": 1, "pageSize": 20, "canSelect": 1, "ids": []int{lesson.ID},
	})
	if err != nil {
		return 0, err
	}
	var result struct {
		Lessons []struct {
			ID         int  `json:"id"`
			LimitCount *int `json:"limitCount"`
		} `json:"lessons"`
	}
	if err := json.Unmarshal(data, &result); err != nil {
		return 0, errors.New("第一志愿容量数据格式异常")
	}
	for _, item := range result.Lessons {
		if item.ID == lesson.ID && item.LimitCount != nil && *item.LimitCount > 0 {
			limit := *item.LimitCount
			lesson.LimitCount = &limit
			return limit, nil
		}
	}
	return 0, nil
}

func takenCount(raw json.RawMessage) (int, bool) {
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	var value any
	if decoder.Decode(&value) != nil {
		return 0, false
	}
	var text string
	switch typed := value.(type) {
	case json.Number:
		text = typed.String()
	case string:
		text = strings.SplitN(strings.TrimSpace(typed), "-", 2)[0]
	default:
		return 0, false
	}
	var taken int
	if _, err := fmt.Sscanf(text, "%d", &taken); err != nil || taken < 0 || fmt.Sprint(taken) != text {
		return 0, false
	}
	return taken, true
}

func (s *School) hasVacancy(lesson *Lesson) (bool, error) {
	limit, err := s.lessonLimit(lesson)
	if err != nil || limit == 0 {
		return false, err
	}
	data, err := s.api(http.MethodGet, fmt.Sprintf("/std-count?lessonIds=%d", lesson.ID), nil)
	if err != nil {
		return false, err
	}
	var counts map[string]json.RawMessage
	if json.Unmarshal(data, &counts) != nil {
		return false, nil
	}
	taken, ok := takenCount(counts[fmt.Sprint(lesson.ID)])
	return ok && taken < limit, nil
}

func (s *School) result(requestID string) (map[string]any, error) {
	return s.resultOperation(requestID, "add")
}

func (s *School) resultOperation(requestID, operation string) (map[string]any, error) {
	return s.queryResult(requestID, operation, nil)
}

func (s *School) queryResult(requestID, operation string, first schoolSender) (map[string]any, error) {
	send := s.request
	if operation == "add" {
		send = s.enrollmentRequest
	}
	for attempt := 0; attempt < resultPolls; attempt++ {
		poll := send
		if attempt == 0 && first != nil {
			poll = first
		}
		result, err := s.pollResult(requestID, operation, poll)
		if err != nil || result != nil {
			return result, err
		}
		if attempt+1 < resultPolls {
			time.Sleep(time.Duration(s.worker.config.PollMilliseconds) * time.Millisecond)
		}
	}
	return nil, errors.New("学校处理超时，请求结果仍待确认")
}

func (s *School) pollResult(requestID, operation string, send schoolSender) (map[string]any, error) {
	endpoint := "add-drop-response"
	if operation == "drop_predicate" {
		endpoint = "predicate-response"
	}
	data, err := s.apiWith(http.MethodGet, fmt.Sprintf("/%s/%d/%s", endpoint, s.plan.StudentID, url.PathEscape(requestID)), nil, send)
	if err != nil {
		return nil, err
	}
	if len(data) != 0 && string(data) != "null" && string(data) != "{}" {
		var result map[string]any
		if err := json.Unmarshal(data, &result); err != nil {
			return nil, errors.New("学校选课结果格式异常")
		}
		if result["success"] != nil || messageValue(result) != "" {
			return result, nil
		}
	}
	return nil, nil
}

func (s *School) heartbeat() bool {
	// A lease lasts several minutes. Keep a slow server round-trip off
	// the opening path for sequential plans, too.
	if s.plan.Mode != "race" {
		if delay := timeUntil(s.plan.StartAt); delay <= time.Second && delay > -5*time.Second {
			return true
		}
	}
	if time.Since(s.lastBeat) < 5*time.Second {
		return true
	}
	var resp struct {
		SyncSeq int64 `json:"sync_seq"`
	}
	if err := s.worker.rpc("heartbeat", map[string]any{"plan_id": s.plan.ID}, &resp); err == nil {
		s.lastBeat = time.Now()
		if resp.SyncSeq > 0 {
			s.worker.observeSyncSeq(resp.SyncSeq)
		}
	} else {
		var server *rpcError
		if errors.As(err, &server) && (server.status == 401 || server.status == 403 || server.status == 409) {
			return false
		}
	}
	return true
}

func (s *School) event(lessonID *int, stage, outcome, message, requestID string) {
	input := map[string]any{"plan_id": s.plan.ID, "stage": stage, "outcome": outcome, "message": shortText(message, 500)}
	if lessonID != nil {
		input["lesson_id"] = *lessonID
	}
	if requestID != "" {
		input["request_id"] = requestID
	}
	if err := s.worker.rpc("event", input, nil); err != nil {
		s.worker.log.Printf("计划 %d 事件上报失败：%v", s.plan.ID, err)
	}
}

func (s *School) pending(lessonID int, requestID, operation string) error {
	return s.worker.rpc("pending", map[string]any{
		"plan_id": s.plan.ID, "lesson_id": lessonID, "request_id": requestID, "operation": operation,
	}, nil)
}

func (s *School) clearPending() {
	_ = s.worker.rpc("pending/clear", map[string]any{"plan_id": s.plan.ID}, nil)
}

func (s *School) dropFallback(lesson *Lesson) (string, error) {
	plan := s.plan
	operation := ""
	requestID := ""
	if plan.PendingLessonID != nil && *plan.PendingLessonID == lesson.ID {
		operation = plan.PendingOperation
		requestID = plan.PendingRequestID
	}
	if operation != "" && operation != "drop_predicate" && operation != "drop" {
		s.clearPending()
		plan.PendingLessonID = nil
		plan.PendingRequestID = ""
		plan.PendingOperation = ""
		operation = ""
	}
	if operation == "" {
		operation = "drop_predicate"
		s.event(&lesson.ID, "drop", "started", "提交退课意向", "")
		var err error
		requestID, err = s.submitDrop(lesson, true)
		if err != nil {
			return "", err
		}
		if err := s.pending(lesson.ID, requestID, operation); err != nil {
			return "", err
		}
		s.event(&lesson.ID, "drop", "accepted", "退课意向已受理", requestID)
	} else {
		s.event(&lesson.ID, "drop", "resume", "继续查询上次退课请求", requestID)
	}
	for {
		if !s.heartbeat() {
			return "stop", nil
		}
		result, err := s.resultOperation(requestID, operation)
		if err != nil {
			return "", err
		}
		if !successValue(result["success"]) {
			message := messageValue(result)
			if message == "" {
				message = "学校未返回退课结果"
			}
			s.clearPending()
			plan.PendingLessonID = nil
			plan.PendingRequestID = ""
			plan.PendingOperation = ""
			s.event(&lesson.ID, "drop", "rejected", message, requestID)
			return message, nil
		}
		if operation == "drop" {
			if !s.worker.finish(plan.ID, "dropped", &lesson.ID, "已退掉 "+lesson.Name, requestID) {
				return "stop", nil
			}
			s.markDropped(lesson.ID, true)
			return "done", nil
		}
		s.event(&lesson.ID, "drop", "accepted", "退课意向已确认，提交正式退课", requestID)
		operation = "drop"
		requestID, err = s.submitDrop(lesson, false)
		if err != nil {
			return "", err
		}
		if err := s.pending(lesson.ID, requestID, operation); err != nil {
			return "", err
		}
		s.event(&lesson.ID, "drop", "accepted", "正式退课已受理", requestID)
	}
}

func (s *School) finishRestore(lesson *Lesson, requestID string) {
	s.worker.finish(s.plan.ID, "success", &lesson.ID, "已恢复备选 "+lesson.Name, requestID)
	s.markSelected(lesson.ID)
	s.plan.RecoveryLessonID = nil
	s.plan.Monitoring = true
}

func (s *School) restoreFallback(lesson *Lesson, firstError string) error {
	plan := s.plan
	requestID := ""
	if plan.PendingLessonID != nil && *plan.PendingLessonID == lesson.ID && plan.PendingOperation == "restore" {
		requestID = plan.PendingRequestID
		s.event(&lesson.ID, "restore", "resume", "继续查询备选恢复请求", requestID)
	} else {
		if plan.PendingOperation != "" {
			s.clearPending()
			plan.PendingLessonID = nil
			plan.PendingRequestID = ""
			plan.PendingOperation = ""
		}
		s.event(&lesson.ID, "restore", "started", "第一志愿未选中，恢复备选", "")
		var err error
		requestID, err = s.submitWith(lesson, s.request)
		if err != nil {
			return err
		}
		if err := s.pending(lesson.ID, requestID, "restore"); err != nil {
			return err
		}
		plan.PendingLessonID = &lesson.ID
		plan.PendingRequestID = requestID
		plan.PendingOperation = "restore"
		s.event(&lesson.ID, "restore", "accepted", "备选恢复请求已受理", requestID)
	}
	result, err := s.resultOperation(requestID, "restore")
	if err != nil {
		return err
	}
	if successValue(result["success"]) {
		s.event(&lesson.ID, "restore", "success", "备选已恢复，继续监控第一志愿", requestID)
		s.finishRestore(lesson, requestID)
		return nil
	}
	message := messageValue(result)
	if message == "" {
		message = "学校未返回选课结果"
	}
	s.clearPending()
	plan.PendingLessonID = nil
	plan.PendingRequestID = ""
	plan.PendingOperation = ""
	s.event(&lesson.ID, "restore", "rejected", message, requestID)
	selected, err := s.selectedWith(s.request)
	if err != nil {
		return err
	}
	if selected[lesson.ID] {
		s.finishRestore(lesson, requestID)
		return nil
	}
	if len(plan.Lessons) > 0 && selected[plan.Lessons[0].ID] {
		first := &plan.Lessons[0]
		s.worker.finish(plan.ID, "success", &first.ID, "已选中 "+first.Name, "")
		return nil
	}
	detail := ""
	if firstError != "" {
		detail = "第一志愿未选中（" + shortText(firstError, 180) + "）；"
	}
	s.worker.finish(plan.ID, "failed", nil, detail+"备选 "+lesson.Name+" 恢复失败："+shortText(message, 240)+"。当前可能两门都未选中，请立即到学校选课系统核对并手动处理", requestID)
	return nil
}

func (s *School) recoveryLesson() *Lesson {
	if s.plan.RecoveryLessonID == nil {
		return nil
	}
	for index := 1; index < len(s.plan.Lessons); index++ {
		if s.plan.Lessons[index].ID == *s.plan.RecoveryLessonID {
			return &s.plan.Lessons[index]
		}
	}
	return nil
}

// Overlap event delivery with the school POST and registration with its
// result GET. Join before clearing pending state or finishing the plan.
func (s *School) submitAndPoll(ctx context.Context, lesson *Lesson, initial bool) (string, map[string]any, error) {
	started := make(chan struct{})
	go func() {
		defer close(started)
		s.event(&lesson.ID, "submit", "started", "提交选课请求", "")
	}()
	submit := s.enrollmentRequest
	var poll schoolSender
	if initial {
		submit = s.firstRequest(ctx, nil)
		poll = submit
	}
	id, err := s.submitWith(lesson, submit)
	if err != nil {
		<-started
		return "", nil, err
	}
	reported := make(chan struct{})
	go func() {
		defer close(reported)
		if err := s.pending(lesson.ID, id, "add"); err != nil {
			s.worker.log.Printf("计划 %d 保存请求编号失败：%v", s.plan.ID, err)
		}
		<-started
		s.event(&lesson.ID, "submit", "accepted", "学校已受理，等待处理结果", id)
	}()
	result, err := s.queryResult(id, "add", poll)
	<-reported
	return id, result, err
}

func (s *School) run(ctx context.Context) {
	plan := s.plan
	s.prepareOpening()
	if plan.Mode == "race" {
		s.runRace(ctx)
		return
	}
	startSeq := s.worker.syncSeq.Load()
	for {
		if float64(time.Now().Unix()) >= plan.EndAt {
			s.worker.finish(plan.ID, "failed", nil, "选课批次已结束，未能选中全部目标", "")
			return
		}
		if ctx.Err() != nil {
			s.worker.finish(plan.ID, "retry", nil, "本地助手已暂停，将等待继续执行", "")
			return
		}
		if s.authToken == "" {
			if _, err := s.token(ctx); err != nil {
				if errors.Is(err, errAuthentication) {
					s.worker.finish(plan.ID, "failed", nil, errAuthentication.Error(), "")
					return
				}
				s.worker.log.Printf("计划 %d 获取选课令牌失败：%v", plan.ID, err)
				time.Sleep(time.Duration(s.worker.config.RetryMilliseconds) * time.Millisecond)
				continue
			}
		}
		s.finishWarmup()
		if delay := timeUntil(plan.StartAt); delay > 0 {
			if !s.heartbeat() {
				return
			}
			if s.worker.syncSeq.Load() != startSeq && plan.PendingRequestID == "" {
				s.worker.log.Printf("计划 %d 检测到方案已更新，重新同步最新计划", plan.ID)
				s.worker.finish(plan.ID, "retry", nil, "已触发重新同步，将重新领取最新计划", "")
				return
			}
			time.Sleep(minDuration(delay, 200*time.Millisecond))
			continue
		}
		if !s.heartbeat() {
			return
		}
		selected, reconcileErr := s.selected()
		schoolSelected := selected
		selected = make(map[int]bool, len(schoolSelected))
		for id := range schoolSelected {
			selected[id] = true
		}
		var fallback *Lesson
		if reconcileErr == nil && len(plan.Lessons) > 1 {
			for index := 1; index < len(plan.Lessons); index++ {
				if schoolSelected[plan.Lessons[index].ID] {
					fallback = &plan.Lessons[index]
					break
				}
			}
		}
		if reconcileErr == nil {
			for index := range plan.Lessons {
				lesson := &plan.Lessons[index]
				pendingDrop := plan.PendingLessonID != nil && *plan.PendingLessonID == lesson.ID &&
					(plan.PendingOperation == "drop_predicate" || plan.PendingOperation == "drop")
				if s.knownSelected()[lesson.ID] && !schoolSelected[lesson.ID] && !pendingDrop {
					if !s.worker.finish(plan.ID, "removed", &lesson.ID, lesson.Name+" 已在教务系统中退选", "") {
						return
					}
					s.markDropped(lesson.ID, false)
				}
			}
			stop, err := s.reportSelected(selected, plan.PendingRequestID)
			if err != nil {
				reconcileErr = err
			} else if stop {
				return
			}
		}
		if reconcileErr != nil {
			if errors.Is(reconcileErr, errAuthentication) {
				s.authToken = ""
			}
			s.worker.log.Printf("计划 %d 已选课程核对失败：%v", plan.ID, reconcileErr)
			time.Sleep(time.Duration(s.worker.config.RetryMilliseconds) * time.Millisecond)
			continue
		}
		if s.monitoring() && plan.AutoDrop && plan.RecoveryLessonID != nil {
			pendingFirst := plan.PendingLessonID != nil && len(plan.Lessons) > 0 &&
				*plan.PendingLessonID == plan.Lessons[0].ID && plan.PendingOperation == "add" && plan.PendingRequestID != ""
			if !pendingFirst {
				recovery := s.recoveryLesson()
				if recovery == nil {
					s.worker.finish(plan.ID, "failed", nil, "备选恢复信息异常，请到学校选课系统核对", "")
					return
				}
				if err := s.restoreFallback(recovery, ""); err != nil {
					if errors.Is(err, errAuthentication) {
						s.authToken = ""
					}
					s.worker.finish(plan.ID, "retry", nil, "备选恢复结果待确认："+shortText(err.Error(), 300), plan.PendingRequestID)
				}
				return
			}
		}
		if s.monitoring() {
			if fallback != nil && !plan.AutoDrop {
				s.worker.finish(plan.ID, "retry", nil, "旧监控计划不会自动退课；请取消后重新设置并明确授权自动退备选", "")
				return
			}
			toDrop := fallback
			resumingDrop := false
			if plan.PendingLessonID != nil && plan.PendingRequestID != "" &&
				(plan.PendingOperation == "drop_predicate" || plan.PendingOperation == "drop") {
				for index := 1; index < len(plan.Lessons); index++ {
					if plan.Lessons[index].ID == *plan.PendingLessonID {
						toDrop = &plan.Lessons[index]
						resumingDrop = true
						break
					}
				}
			}
			if toDrop != nil && !resumingDrop {
				vacant, err := s.hasVacancy(&plan.Lessons[0])
				if err != nil {
					if errors.Is(err, errAuthentication) {
						s.authToken = ""
					}
					s.worker.finish(plan.ID, "retry", nil, "第一志愿空位查询失败，备选保持不变："+shortText(err.Error(), 300), "")
					return
				}
				if !vacant {
					s.worker.finish(plan.ID, "retry", nil, "第一志愿暂无空位或空位数据暂不可读，备选保持不变", "")
					return
				}
				s.event(&plan.Lessons[0].ID, "poll", "accepted", "检测到第一志愿空位，准备退备选", "")
			}
			if toDrop != nil {
				outcome, err := s.dropFallback(toDrop)
				if err != nil {
					if errors.Is(err, errAuthentication) {
						s.authToken = ""
					}
					s.worker.finish(plan.ID, "retry", nil, "退课请求结果待确认："+shortText(err.Error(), 300), plan.PendingRequestID)
					return
				}
				if outcome == "stop" {
					return
				}
				if outcome != "done" {
					s.worker.finish(plan.ID, "retry", nil, "备选退课失败："+shortText(outcome, 300)+"；备选仍保留，将继续监控第一志愿", "")
					return
				}
				selected, err = s.selectedWith(s.request)
				if err != nil || selected[toDrop.ID] {
					s.worker.finish(plan.ID, "retry", nil, "等待教务系统确认备选已退选", plan.PendingRequestID)
					return
				}
			}
		}
		lessons := s.activeLessons(selected)
		initial := plan.firstPass()
		requestID := plan.PendingRequestID
		if plan.PendingLessonID != nil && requestID != "" {
			for index := range lessons {
				if lessons[index].ID == *plan.PendingLessonID {
					pendingLesson := lessons[index]
					lessons = append(lessons[:index], lessons[index+1:]...)
					lessons = append([]Lesson{pendingLesson}, lessons...)
					break
				}
			}
			s.event(plan.PendingLessonID, "poll", "resume", "继续查询上次未确认的请求", requestID)
		} else {
			requestID = ""
		}
		uncertain := false
		messages := make([]string, 0)
		for index := range lessons {
			lesson := &lessons[index]
			if plan.Mode == "multiple" && s.knownSelected()[lesson.ID] {
				continue
			}
			currentID := ""
			if plan.PendingLessonID != nil && *plan.PendingLessonID == lesson.ID {
				currentID = requestID
			}
			definite := false
			for attempt := 0; attempt < 3 && !definite; attempt++ {
				if ctx.Err() != nil {
					s.worker.finish(plan.ID, "retry", nil, "本地助手已暂停，将等待继续执行", currentID)
					return
				}
				if !s.heartbeat() {
					return
				}
				var result map[string]any
				var err error
				if currentID == "" {
					currentID, result, err = s.submitAndPoll(ctx, lesson, initial && attempt == 0)
				} else {
					result, err = s.result(currentID)
				}
				if err == nil && result != nil {
					if successValue(result["success"]) {
						s.worker.log.Printf("计划 %d 选课成功：%s", plan.ID, lesson.Name)
						s.markSelected(lesson.ID)
						selected[lesson.ID] = true
						if !s.worker.finish(plan.ID, "success", &lesson.ID, "已选中 "+lesson.Name, currentID) {
							return
						}
						currentID = ""
						definite = true
						break
					}
					message := messageValue(result)
					if message == "" {
						message = "学校未返回选课结果"
					}
					s.clearPending()
					plan.PendingLessonID = nil
					plan.PendingRequestID = ""
					plan.PendingOperation = ""
					s.event(&lesson.ID, "result", "rejected", message, currentID)
					if plan.AutoDrop && len(plan.Lessons) > 0 && lesson.ID == plan.Lessons[0].ID && plan.RecoveryLessonID != nil {
						recovery := s.recoveryLesson()
						if recovery == nil {
							s.worker.finish(plan.ID, "failed", nil, "备选恢复信息异常，请到学校选课系统核对", "")
							return
						}
						if err := s.restoreFallback(recovery, message); err != nil {
							if errors.Is(err, errAuthentication) {
								s.authToken = ""
							}
							s.worker.finish(plan.ID, "retry", nil, "第一志愿未选中，备选恢复结果待确认："+shortText(err.Error(), 300), plan.PendingRequestID)
						}
						return
					}
					messages = append(messages, lesson.Name+"："+shortText(message, 300))
					definite = true
					break
				}
				if errors.Is(err, errAuthentication) {
					s.authToken = ""
					if _, tokenErr := s.token(ctx); tokenErr != nil {
						if errors.Is(tokenErr, errAuthentication) {
							s.worker.finish(plan.ID, "failed", nil, tokenErr.Error(), currentID)
							return
						}
					}
				}
				reconciled, selectedErr := s.selected()
				if selectedErr == nil {
					stop, reportErr := s.reportSelectedFor(reconciled, &lesson.ID, currentID)
					if reportErr == nil && stop {
						return
					}
					if reconciled[lesson.ID] {
						currentID = ""
						definite = true
						break
					}
				}
				if attempt == 2 {
					s.worker.log.Printf("计划 %d 课程 %s 结果待确认：%v", plan.ID, lesson.Name, err)
					uncertain = true
				}
				time.Sleep(time.Duration(s.worker.config.RetryMilliseconds) * time.Millisecond)
			}
			if uncertain {
				break
			}
		}
		message := strings.Join(messages, "；")
		if uncertain {
			message = "学校网络或处理结果待确认，将持续续查"
		}
		if message == "" {
			message = "目标课程暂未选中"
		}
		message += "；本地助手将持续重试"
		s.worker.finish(plan.ID, "retry", nil, shortText(message, 500), requestID)
		return
	}
}

func successValue(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	case float64:
		return typed == 1
	case string:
		return typed == "1" || strings.EqualFold(typed, "true")
	default:
		return false
	}
}

func messageValue(value any) string {
	switch typed := value.(type) {
	case string:
		return strings.TrimSpace(typed)
	case []any:
		parts := make([]string, 0, len(typed))
		for _, item := range typed {
			if text := messageValue(item); text != "" {
				parts = append(parts, text)
			}
		}
		return strings.Join(parts, "；")
	case map[string]any:
		for _, key := range []string{"errorMessage", "errMsg", "errorMsg", "message", "msg", "error", "errors", "detail", "textZh", "text", "textEn", "reason"} {
			if text := messageValue(typed[key]); text != "" {
				return text
			}
		}
	case map[string]json.RawMessage:
		for _, key := range []string{"message", "errorMessage", "msg", "detail"} {
			if raw, ok := typed[key]; ok {
				var decoded any
				if json.Unmarshal(raw, &decoded) == nil {
					if text := messageValue(decoded); text != "" {
						return text
					}
				}
			}
		}
	}
	return ""
}

func shortText(value string, limit int) string {
	value = strings.Join(strings.Fields(value), " ")
	runes := []rune(value)
	if len(runes) > limit {
		return string(runes[:limit])
	}
	return value
}

func epochTime(timestamp float64) time.Time {
	seconds := int64(timestamp)
	nanoseconds := int64((timestamp - float64(seconds)) * float64(time.Second))
	return time.Unix(seconds, nanoseconds)
}

func timeUntil(timestamp float64) time.Duration {
	return time.Until(epochTime(timestamp))
}

func minDuration(left, right time.Duration) time.Duration {
	if left < right {
		return left
	}
	return right
}
