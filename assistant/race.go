package main

import (
	"context"
	"errors"
	"net/http"
	"sync"
	"time"
)

const raceWindow = 3

// Each lesson owns one school request ID. Only its current poll or its
// terminal report may be running at any time.
type raceLesson struct {
	lesson     *Lesson
	initial    bool
	requestID  string
	missingAck bool
	saved      chan error
	polls      int
	nextPoll   time.Time
	result     map[string]any
	err        error
}

// Match each actual submission to one unique, approved preference. JSON numbers
// in the request DTO are decoded as float64, unlike the typed Lesson.ID field.
func validRaceChoices(lessons []Lesson) bool {
	if len(lessons) < 2 || len(lessons) > 10 {
		return false
	}
	seen := make(map[int]bool, len(lessons))
	for _, lesson := range lessons {
		id := lesson.ID
		assoc := lesson.Request["lessonAssoc"]
		if id <= 0 || seen[id] || (assoc != id && assoc != float64(id)) {
			return false
		}
		seen[id] = true
	}
	return true
}

func (s *School) readDuring(ctx context.Context) schoolSender {
	return func(req *http.Request) (int, []byte, error) {
		return s.enrollmentRequest(req.WithContext(ctx))
	}
}

func (s *School) runRace(parent context.Context) {
	plan := s.plan
	if plan.firstPass() && !validRaceChoices(plan.Lessons) {
		s.worker.finish(plan.ID, "failed", nil, "并行志愿重复或提交参数不匹配，请重新保存计划", "")
		return
	}
	ctx, cancel := context.WithTimeout(parent, timeUntil(plan.EndAt))
	defer cancel()
	// Keep the lease alive even during a long Retry-After. No heartbeat
	// round-trip should delay the opening submission.
	earlyBeat := timeUntil(plan.StartAt) > time.Second
	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		if earlyBeat && !s.heartbeat() {
			cancel()
			return
		}
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if !s.heartbeat() {
					cancel()
					return
				}
			}
		}
	}()
	if s.authToken == "" && ctx.Err() == nil {
		if _, err := s.token(ctx); err != nil {
			if ctx.Err() == context.Canceled && parent.Err() == nil {
				return
			}
			outcome := "race_done"
			if errors.Is(err, errAuthentication) && len(plan.PendingRequests) == 0 && len(plan.SelectedLessonIDs) == 0 {
				outcome = "failed"
			}
			s.worker.finish(plan.ID, outcome, nil, "获取选课令牌失败："+shortText(err.Error(), 400), "")
			return
		}
	}
	message, turnFull, uncertain := s.raceRound(ctx)
	if ctx.Err() == context.Canceled && parent.Err() == nil {
		return
	}
	cancel()
	s.worker.postFinish(plan.ID, map[string]any{
		"outcome": "race_done", "message": shortText(message, 500), "turn_full": turnFull,
		"uncertain_submission": uncertain,
	})
}

func (s *School) raceRound(ctx context.Context) (message string, turnFull, uncertain bool) {
	plan := s.plan
	if ctx.Err() != nil {
		return "本地助手已暂停或选课批次已结束", false, false
	}
	// Stop only queued submissions upon success. Accepted requests still
	// need their own result and must survive cancellation of the other bids.
	addCtx, stopAdding := context.WithCancel(ctx)
	defer stopAdding()
	known := s.knownSelected()
	if len(known) > 0 {
		stopAdding()
	}
	requests := make(map[int]string)
	for id, req := range plan.PendingRequests {
		requests[id] = req
	}
	reconcile := func(selected map[int]bool) {
		if plan.turnFull(selected) {
			stopAdding()
			turnFull = true
			message = "本批次已选满，请核对教务系统"
		}
		for _, lesson := range plan.Lessons {
			if selected[lesson.ID] && !known[lesson.ID] {
				stopAdding()
				known[lesson.ID] = true
				s.worker.finish(plan.ID, "success", &lesson.ID, "已选中 "+lesson.Name, requests[lesson.ID])
			}
		}
	}
	resume := plan.Attempts > 1 || len(plan.PendingRequests) > 0 || len(known) > 0
	if delay := min(timeUntil(plan.StartAt), timeUntil(s.adjustedOpening())); resume || delay > 300*time.Millisecond {
		// A fresh plan already checked enrollment at save time. Preflight
		// opportunistically, without letting a slow read block the opening.
		checkCtx := ctx
		if !resume {
			var cancel context.CancelFunc
			checkCtx, cancel = context.WithTimeout(ctx, delay-100*time.Millisecond)
			defer cancel()
		}
		selected, err := s.selectedWith(s.readDuring(checkCtx))
		if err == nil {
			s.acceptWarmupSample()
		} else if resume || errors.Is(err, errAuthentication) {
			stopAdding()
			message = "核对已选课程失败：" + err.Error()
		}
		reconcile(selected)
	}

	s.finishWarmup()
	if delay := timeUntil(plan.StartAt); delay > 0 {
		select {
		case <-ctx.Done():
			return "本地助手已暂停", turnFull, false
		case <-time.After(delay):
		}
	}

	var polls, fresh, retries []*raceLesson
	initial := plan.firstPass() && !resume && addCtx.Err() == nil
	for i := range plan.Lessons {
		lesson := &plan.Lessons[i]
		if known[lesson.ID] {
			continue
		}
		item := &raceLesson{lesson: lesson, initial: initial, requestID: plan.PendingRequests[lesson.ID]}
		if item.requestID != "" {
			polls = append(polls, item)
		} else {
			fresh = append(fresh, item)
		}
	}
	done := make(chan *raceLesson, len(plan.Lessons))
	var reports sync.WaitGroup
	active, polling := 0, 0
	for {
		for len(polls)+len(fresh)+len(retries) > 0 {
			limits := s.limits(time.Now(), true)
			window := min(limits.window, limits.concurrent)
			if initial && (len(fresh) > 0 || len(polls) > 0) {
				window = len(plan.Lessons)
			}
			if active >= window {
				break
			}
			var item *raceLesson
			var started chan struct{}
			switch {
			// Check accepted requests promptly, but keep one slot for
			// untried preferences even if every result GET stalls.
			case len(polls) > 0 && (len(fresh) == 0 || polling < window-1):
				item, polls = polls[0], polls[1:]
				polling++
			case len(fresh) > 0:
				item, fresh = fresh[0], fresh[1:]
				if addCtx.Err() != nil {
					continue
				}
				if initial {
					started = make(chan struct{})
				} else if s.throttle(addCtx, true) != nil {
					continue
				}
			default:
				item, retries = retries[0], retries[1:]
				polling++
			}
			active++
			go func() {
				s.raceStep(ctx, addCtx, item, started)
				if successValue(item.result["success"]) || errors.Is(item.err, errAuthentication) {
					stopAdding()
				}
				done <- item
			}()
			if started != nil {
				<-started
			}
		}
		if active == 0 {
			break
		}
		item := <-done
		active--
		if item.polls == 0 && item.err == nil {
			requests[item.lesson.ID] = item.requestID
			polls = append(polls, item)
			continue
		}
		uncertain = uncertain || item.missingAck
		if successValue(item.result["success"]) {
			known[item.lesson.ID] = true
		} else if item.result != nil {
			delete(requests, item.lesson.ID)
		}
		if item.polls > 0 {
			polling--
		}
		if item.err == nil && item.result == nil && item.saved != nil && item.polls == 1 && addCtx.Err() == nil {
			// One extra poll for fresh requests, after untried preferences.
			// Resume older requests only once before reconciling again.
			item.nextPoll = time.Now().Add(time.Duration(s.worker.config.PollMilliseconds) * time.Millisecond)
			retries = append(retries, item)
			continue
		}
		if item.err != nil && !errors.Is(item.err, context.Canceled) {
			message = item.lesson.Name + "：" + item.err.Error()
		}
		reports.Add(1)
		go func() {
			defer reports.Done()
			s.reportRaceLesson(item)
		}()
	}
	reports.Wait()
	// A timed-out POST may have enrolled the student alongside the confirmed
	// winner. Check once without delaying success indefinitely.
	if uncertain && len(known) > 0 && (plan.LimitCount == nil || *plan.LimitCount != 1) {
		checkCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		defer cancel()
		if selected, err := s.selectedWith(s.readDuring(checkCtx)); err == nil {
			reconcile(selected)
		}
	}
	return message, turnFull, uncertain
}

func (s *School) raceStep(ctx, addCtx context.Context, item *raceLesson, started chan struct{}) {
	if item.requestID == "" {
		send := s.sendReserved
		if item.initial {
			dispatched := sync.OnceFunc(func() { close(started) })
			defer dispatched() // Invalid request or cancellation before transport.
			send = s.firstRequest(addCtx, dispatched)
		}
		// After dispatch keep reading even if the plan wins elsewhere:
		// cancellation at this point could lose an accepted request ID.
		item.err = addCtx.Err()
		if item.err == nil {
			item.requestID, item.err = s.submitWith(item.lesson, send)
			if item.err != nil && !errors.Is(item.err, errAuthentication) && !errors.Is(item.err, errNotSent) {
				var e *schoolError
				item.missingAck = !errors.As(item.err, &e) || (e.status >= 300 && e.status < 400) ||
					e.status >= 500 || e.status == 408 || e.status == 425 || e.status == 429
			}
		}
		if !item.initial {
			s.release()
		}
		if item.err != nil {
			return
		}
		item.saved = make(chan error, 1)
		go func() {
			item.saved <- s.pending(item.lesson.ID, item.requestID, "add")
		}()
		return
	}
	item.polls++
	if delay := time.Until(item.nextPoll); delay > 0 {
		select {
		case <-ctx.Done():
			item.err = ctx.Err()
			return
		case <-time.After(delay):
		}
	}
	send := s.readDuring(ctx)
	if item.initial && item.polls == 1 {
		send = s.firstRequest(ctx, nil)
	}
	item.result, item.err = s.pollResult(item.requestID, "add", send)
}

func (s *School) reportRaceLesson(item *raceLesson) {
	planID, lesson, req := s.plan.ID, item.lesson, item.requestID
	if req == "" {
		if !errors.Is(item.err, context.Canceled) {
			s.event(&lesson.ID, "submit", "retryable", item.err.Error(), "")
		}
		return
	}
	if item.saved != nil {
		if err := <-item.saved; err != nil && !errors.Is(err, errSent) && item.result == nil {
			if retryErr := s.pending(lesson.ID, req, "add"); retryErr != nil {
				s.worker.log.Printf("计划 %d 保存请求编号失败：%v", planID, retryErr)
			}
		}
	}
	switch {
	case item.result == nil:
		s.event(&lesson.ID, "poll", "retry", "学校处理结果待确认，将继续核对", req)
	case successValue(item.result["success"]):
		s.worker.log.Printf("计划 %d 选课成功：%s", planID, lesson.Name)
		s.worker.finish(planID, "success", &lesson.ID, "已选中 "+lesson.Name, req)
	default:
		if err := s.worker.rpc("pending/clear", map[string]any{"plan_id": planID, "lesson_id": lesson.ID, "request_id": req}, nil); err != nil {
			s.worker.log.Printf("计划 %d 清除请求编号失败：%v", planID, err)
		}
		s.event(&lesson.ID, "result", "rejected", messageValue(item.result), req)
	}
}
