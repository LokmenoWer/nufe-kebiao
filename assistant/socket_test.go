package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func socketWorker(t *testing.T, handler http.HandlerFunc) *Worker {
	t.Helper()
	server := httptest.NewServer(handler)
	t.Cleanup(server.Close)
	cfg := Config{Server: server.URL + "/base", Token: "test-pairing"}
	w := &Worker{config: cfg, socket: newRPCSocket(cfg), http: newRPCClient(), log: log.New(io.Discard, "", 0)}
	t.Cleanup(w.http.CloseIdleConnections)
	t.Cleanup(w.socket.close)
	return w
}

func serveSocket(t *testing.T, serve func(*websocket.Conn)) http.HandlerFunc {
	t.Helper()
	return func(w http.ResponseWriter, r *http.Request) {
		if r.RequestURI != "/base/assistant/ws" || r.Header.Get("Authorization") != "Bearer test-pairing" {
			t.Errorf("wrong socket URL or authentication: %s", r.RequestURI)
			w.WriteHeader(403)
			return
		}
		var upgrader websocket.Upgrader
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer conn.Close()
		_ = conn.SetReadDeadline(time.Now().Add(3 * time.Second))
		serve(conn)
	}
}

func TestSocketMultiplexesOutOfOrderDuringSchoolCooldown(t *testing.T) {
	const count = 20
	var connections atomic.Int32
	w := socketWorker(t, serveSocket(t, func(conn *websocket.Conn) {
		connections.Add(1)
		requests := make([]socketRequest, count)
		for i := range requests {
			if err := conn.ReadJSON(&requests[i]); err != nil {
				t.Error(err)
				return
			}
			if requests[i].ID == 0 || requests[i].Path != "pending/clear" {
				t.Errorf("bad frame: %+v", requests[i])
			}
		}
		for i := len(requests) - 1; i >= 0; i-- {
			if err := conn.WriteJSON(socketReply{requests[i].ID, 200, requests[i].Body}); err != nil {
				t.Error(err)
				return
			}
		}
	}))
	w.activeHTTP = 12
	w.cooldownUntil = time.Now().Add(time.Minute)
	done := make(chan error, count)
	for i := range count {
		go func() {
			var got map[string]int
			err := w.rpc("pending/clear", map[string]int{"lesson_id": i + 1}, &got)
			if err == nil && got["lesson_id"] != i+1 {
				err = fmt.Errorf("wrong result: %v", got)
			}
			done <- err
		}()
	}
	for range count {
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
	if connections.Load() != 1 {
		t.Fatalf("opened %d sockets", connections.Load())
	}
}

func TestSocketReconnectsOnlyForNextCall(t *testing.T) {
	var connections atomic.Int32
	w := socketWorker(t, serveSocket(t, func(conn *websocket.Conn) {
		var call socketRequest
		if err := conn.ReadJSON(&call); err != nil {
			t.Error(err)
			return
		}
		if connections.Add(1) == 1 {
			if call.Path != "finish" {
				t.Errorf("unexpected first call: %s", call.Path)
			}
			return // application may already have happened, no reply
		}
		if call.Path != "sync" {
			t.Errorf("replayed %s after disconnect", call.Path)
		}
		_ = conn.WriteJSON(socketReply{call.ID, 200, json.RawMessage(`{"sync_seq":5}`)})
	}))
	if w.finish(3, "race_done", nil, "", "") || connections.Load() != 1 {
		t.Fatal("finish retried a sent request")
	}
	var got SyncResponse
	if err := w.rpc("sync", map[string]any{}, &got); err != nil || got.SyncSeq != 5 || connections.Load() != 2 {
		t.Fatalf("reconnect: %v, %+v", err, got)
	}
}

func TestSocketFallbackOnlyForUnsupportedUpgrade(t *testing.T) {
	for _, status := range []int{404, 403} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			var upgrades, posts atomic.Int32
			w := socketWorker(t, func(rw http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Authorization") != "Bearer test-pairing" {
					t.Error("missing bearer token")
				}
				if r.URL.Path == "/base/assistant/ws" {
					upgrades.Add(1)
					rw.WriteHeader(status)
					return
				}
				posts.Add(1)
				_, _ = io.WriteString(rw, `{"ok":true}`)
			})
			err := w.rpc("sync", map[string]any{}, nil)
			if status == 403 {
				var resp *rpcError
				if !errors.As(err, &resp) || resp.status != 403 || posts.Load() != 0 {
					t.Fatalf("unexpected authentication fallback: %v", err)
				}
			} else if err != nil || w.rpc("claim", map[string]any{}, nil) != nil || posts.Load() != 2 || upgrades.Load() != 1 {
				t.Fatalf("fallback should reuse HTTP: %v", err)
			}
		})
	}
}

func TestSocketTimeoutAndShutdownReleaseWaiters(t *testing.T) {
	for _, shutdown := range []bool{false, true} {
		t.Run(fmt.Sprintf("close=%t", shutdown), func(t *testing.T) {
			started := make(chan struct{})
			w := socketWorker(t, serveSocket(t, func(conn *websocket.Conn) {
				var req socketRequest
				if err := conn.ReadJSON(&req); err != nil {
					t.Error(err)
					return
				}
				close(started)
				_, _, _ = conn.ReadMessage()
			}))
			w.socket.timeout = 300 * time.Millisecond
			done := make(chan error, 1)
			go func() { done <- w.rpc("claim", map[string]any{}, nil) }()
			select {
			case <-started:
			case <-time.After(time.Second):
				t.Fatal("not sent")
			}
			want := context.DeadlineExceeded
			if shutdown {
				w.socket.close()
				want = context.Canceled
			}
			select {
			case err := <-done:
				if !errors.Is(err, errSent) || (!shutdown && !errors.Is(err, want)) {
					t.Fatalf("unexpected result: %v", err)
				}
			case <-time.After(time.Second):
				t.Fatal("request was not released")
			}
			if shutdown && !errors.Is(w.rpc("sync", map[string]any{}, nil), context.Canceled) {
				t.Fatal("closed client reconnected")
			}
		})
	}
}

func TestSocketLostPlanStopsRaceBeforeOpening(t *testing.T) {
	w := socketWorker(t, serveSocket(t, func(conn *websocket.Conn) {
		var req socketRequest
		if err := conn.ReadJSON(&req); err != nil {
			t.Error(err)
			return
		}
		if req.Path != "heartbeat" {
			t.Errorf("unexpected call %s", req.Path)
		}
		_ = conn.WriteJSON(socketReply{req.ID, 409, json.RawMessage(`{"detail":"已被接管"}`)})
		_, _, _ = conn.ReadMessage()
	}))
	school := httptest.NewServer(http.HandlerFunc(func(rw http.ResponseWriter, r *http.Request) {
		if !strings.Contains(r.URL.Path, "/selected-lessons/") {
			t.Errorf("submitted after losing plan: %s", r.URL.Path)
		}
		_, _ = io.WriteString(rw, `{"data":[]}`)
	}))
	defer school.Close()
	now := float64(time.Now().Unix())
	s := &School{worker: w, client: school.Client(), base: school.URL, authToken: "jwt", plan: &Plan{ID: 1, Mode: "race", StartAt: now + 5, EndAt: now + 10, Lessons: []Lesson{{ID: 1}, {ID: 2}}}}
	start := time.Now()
	s.run(context.Background())
	if time.Since(start) > time.Second {
		t.Fatal("lost lease did not stop race")
	}
}
