package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptrace"
	"time"
)

var errNotSent = errors.New("已暂停或超出选课时间，请求未发出")

// A claim carries a server timestamp sampled between sending the request and
// receiving the reply. Keep synchronized clocks unchanged. For clear clock skew,
// use receipt as the conservative local reference so we never open early.
func (p *Plan) alignSchedule(serverTime float64, sent, received time.Time) {
	if serverTime <= 0 || p.StartAt <= 0 {
		return
	}
	sample := epochTime(serverTime)
	if !sample.Before(sent) && !sample.After(received) {
		return
	}
	offset := received.Sub(sample).Seconds()
	p.publishedAt = p.StartAt
	p.StartAt += offset
	p.EndAt += offset
}

func (p *Plan) firstPass() bool {
	return p.Attempts == 1 && p.StartAt > 0 && p.StartAt < p.EndAt &&
		p.PendingRequestID == "" && len(p.PendingRequests) == 0 && len(p.SelectedLessonIDs) == 0 &&
		!p.Monitoring && p.RecoveryLessonID == nil
}

// Only for a distinct choice's initial submission and its first result lookup.
// These finite operations never wait for the retry queue or for each other.
func (s *School) firstRequest(ctx context.Context, dispatched func()) schoolSender {
	return func(req *http.Request) (int, []byte, error) {
		for {
			if err := ctx.Err(); err != nil {
				return 0, nil, errors.Join(errNotSent, err)
			}
			s.worker.rateMu.Lock()
			wait := time.Until(s.worker.cooldownUntil)
			s.worker.rateMu.Unlock()
			if remaining := timeUntil(s.plan.EndAt); remaining <= 0 || wait >= remaining {
				return 0, nil, errNotSent
			}
			if wait <= 0 {
				break
			}
			select {
			case <-ctx.Done():
				return 0, nil, errors.Join(errNotSent, ctx.Err())
			case <-time.After(wait):
			}
		}
		if dispatched != nil {
			// Let the next preference enter the transport as soon as this
			// one starts acquiring a connection, before DNS, TLS or a reply.
			trace := &httptrace.ClientTrace{GetConn: func(string) { dispatched() }}
			req = req.WithContext(httptrace.WithClientTrace(req.Context(), trace))
		}
		// Once submitted, keep reading the ACK even if a different choice wins.
		if req.Method == http.MethodGet {
			req = req.WithContext(ctx)
		}
		return s.sendReserved(req)
	}
}

type schoolLimits struct {
	rate, concurrent, window int
}

func (cfg Config) baseLimits() schoolLimits {
	limits := schoolLimits{rate: cfg.RequestsPerSecond, concurrent: cfg.Workers, window: raceWindow}
	if limits.concurrent <= 0 || limits.concurrent > 6 {
		limits.concurrent = 6
	}
	if limits.rate <= 0 || limits.rate > 12 {
		limits.rate = 12
	}
	return limits
}

// Only the published opening time starts a burst. Reclaims, retries and
// manual runs all keep the original deadline.
func (s *School) limits(now time.Time, enrollment bool) schoolLimits {
	limits := s.worker.config.baseLimits()
	if enrollment && s.plan != nil {
		elapsed := now.Sub(epochTime(s.plan.StartAt))
		if elapsed >= 0 && elapsed < 5*time.Second {
			limits.rate *= 2
			limits.concurrent *= 2
			limits.window *= 2
		}
	}
	return limits
}

// Re-evaluate limits after every wait, including Retry-After. At the end of
// the burst, drain already-sent requests before granting more slots.
func (s *School) throttle(ctx context.Context, enrollment bool) error {
	w := s.worker
	for ctx.Err() == nil {
		w.rateMu.Lock()
		now := time.Now()
		limits := s.limits(now, enrollment)
		if w.activeHTTP >= limits.concurrent || (s.plan != nil && s.plan.Mode == "race" && s.activeHTTP >= limits.window) {
			if w.released == nil {
				w.released = make(chan struct{})
			}
			released := w.released
			w.rateMu.Unlock()
			select {
			case <-ctx.Done():
			case <-released:
			}
			continue
		}
		start := w.lastCall.Add(time.Second / time.Duration(limits.rate))
		if w.cooldownUntil.After(start) {
			start = w.cooldownUntil
		}
		if delay := start.Sub(now); delay > 0 {
			w.rateMu.Unlock()
			select {
			case <-ctx.Done():
			case <-time.After(delay):
			}
			continue
		}
		w.lastCall = now
		w.activeHTTP++
		s.activeHTTP++
		w.rateMu.Unlock()
		return nil
	}
	return ctx.Err()
}

func (s *School) release() {
	w := s.worker
	w.rateMu.Lock()
	w.activeHTTP--
	s.activeHTTP--
	if w.released != nil {
		close(w.released)
		w.released = nil
	}
	w.rateMu.Unlock()
}
