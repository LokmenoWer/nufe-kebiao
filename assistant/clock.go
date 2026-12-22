package main

import (
	"net/http"
	"strings"
	"time"
)

const maxClockShift = 10 * time.Second

type openingKey struct {
	planID    int
	published float64
}

// Owned by the preparation goroutine until the initial wait. Only the entry
// and optional selected-lessons GETs run in this phase.
type openingClock struct {
	key            openingKey
	localShift     time.Duration
	lower, upper   time.Duration
	sampled        bool
	response       *http.Response
	sent, received time.Time
}

func (s *School) prepareOpening() {
	p, w := s.plan, s.worker
	key := openingKey{p.ID, p.StartAt}
	if p.publishedAt > 0 {
		key.published = p.publishedAt
	}
	w.rateMu.Lock()
	defer w.rateMu.Unlock()
	// A reclaim must not wait again or restart the five-second opening window,
	// even if the school opened before the unadjusted main-server deadline.
	for k, at := range w.openings {
		if timeUntil(at) < -(maxClockShift + 5*time.Second) {
			delete(w.openings, k)
		}
	}
	if !p.firstPass() {
		if at, ok := w.openings[key]; ok {
			p.StartAt = at
		}
		return
	}
	delete(w.openings, key) // Saving a replacement plan can reuse the ID and opening.
	// The assistant can take over while the main server is still waiting
	// for a slower school clock, just after the published local deadline.
	if lead := timeUntil(p.StartAt); lead > -maxClockShift && lead <= 20*time.Second {
		s.warmup = &openingClock{key: key, localShift: epochTime(p.StartAt).Sub(epochTime(key.published))}
	}
}

// An HTTP 200 can still be a login page or a rejected selection API call.
// Only accept the sample after validating the corresponding response body.
func (s *School) acceptWarmupSample() {
	if c := s.warmup; c != nil && c.response != nil {
		c.observe(c.response, c.sent, c.received)
		c.response = nil
	}
}

func (c *openingClock) observe(resp *http.Response, sent, received time.Time) {
	r := resp.Request
	if r == nil || r.Response != nil || r.Method != http.MethodGet || r.URL == nil || r.URL.Scheme != "https" ||
		r.URL.Host != "jwxt.nufe.edu.cn" || resp.StatusCode != http.StatusOK ||
		received.Before(sent) || received.Sub(sent) > time.Second {
		return
	}
	if r.URL.Path != "/student/for-std/course-select" &&
		!strings.HasPrefix(r.URL.Path, "/course-selection-api/api/v1/student/course-select/selected-lessons/") {
		return
	}
	h := resp.Header
	if age := h.Get("Age"); (age != "" && age != "0") || strings.Contains(strings.ToLower(h.Get("X-Cache")), "hit") ||
		len(h.Values("Date")) != 1 {
		return
	}
	date, err := time.Parse(http.TimeFormat, h.Get("Date"))
	if err != nil || date.Format(http.TimeFormat) != h.Get("Date") {
		return
	}
	// HTTP Date truncates to seconds. Translate to the same clock as the
	// claim-adjusted opening, then intersect the possible skew intervals.
	date = date.Add(c.localShift)
	lower, upper := date.Sub(received), date.Add(time.Second).Sub(sent)
	if c.sampled {
		lower, upper = max(c.lower, lower), min(c.upper, upper)
	}
	c.lower, c.upper, c.sampled = lower, upper, true
}

func (s *School) adjustedOpening() float64 {
	c, at := s.warmup, s.plan.StartAt
	if c == nil || !c.sampled || c.lower >= c.upper || (c.lower <= 0 && c.upper >= 0) ||
		c.lower < -maxClockShift || c.lower > maxClockShift {
		return at
	}
	// Use the latest plausible opening to avoid sending early.
	if adjusted := at - c.lower.Seconds(); adjusted < s.plan.EndAt {
		return adjusted
	}
	return at
}

func (s *School) finishWarmup() {
	if s.warmup == nil {
		return
	}
	key, at := s.warmup.key, s.adjustedOpening()
	s.warmup = nil
	if at == s.plan.StartAt {
		return
	}
	s.worker.log.Printf("计划 %d 按教务时间调整触发时刻 %+.3f 秒", s.plan.ID, at-s.plan.StartAt)
	s.plan.StartAt = at
	w := s.worker
	w.rateMu.Lock()
	defer w.rateMu.Unlock()
	if w.openings == nil {
		w.openings = make(map[openingKey]float64)
	}
	w.openings[key] = at
}
