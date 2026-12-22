package main

import (
	"context"
	"time"
)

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
