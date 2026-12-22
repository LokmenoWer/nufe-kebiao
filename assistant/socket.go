package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const rpcTimeout = 12 * time.Second

var (
	errNoSocket = errors.New("服务器未启用助手长连接")
	errSent     = errors.New("请求已发出，不自动重放")
)

type socketRequest struct {
	ID   uint64          `json:"id"`
	Path string          `json:"path"`
	Body json.RawMessage `json:"body"`
}

type socketReply struct {
	ID     uint64          `json:"id"`
	Status int             `json:"status"`
	Body   json.RawMessage `json:"body"`
}

// One writer serializes frames (and initial handshakes), never responses.
// The read pump routes out-of-order replies to their own waiting callers.
type rpcSocket struct {
	ctx      context.Context
	cancel   context.CancelFunc
	config   Config
	timeout  time.Duration
	writer   chan struct{}
	httpOnly bool
	mu       sync.Mutex
	conn     *websocket.Conn
	seq      uint64
	pending  map[uint64]chan socketReply
}

func newRPCSocket(cfg Config) *rpcSocket {
	ctx, cancel := context.WithCancel(context.Background())
	return &rpcSocket{
		ctx: ctx, cancel: cancel, config: cfg, timeout: rpcTimeout,
		writer: make(chan struct{}, 1), pending: make(map[uint64]chan socketReply),
	}
}

func (s *rpcSocket) dial(ctx context.Context) (*websocket.Conn, error) {
	u, err := url.Parse(s.config.Server)
	if err != nil {
		return nil, err
	}
	if u.Scheme == "https" {
		u.Scheme = "wss"
	} else {
		u.Scheme = "ws"
	}
	u.User, u.RawQuery, u.Fragment = nil, "", ""
	header := http.Header{"Authorization": []string{"Bearer " + s.config.Token}}
	conn, resp, err := websocket.DefaultDialer.DialContext(ctx, u.JoinPath("assistant", "ws").String(), header)
	if err == nil {
		conn.SetReadLimit(4 << 20)
		return conn, nil
	}
	if resp != nil {
		defer resp.Body.Close()
		switch resp.StatusCode {
		case 200, 400, 404, 405, 426, 501:
			// Old servers or proxies without WebSocket upgrade support.
			s.httpOnly = true
			return nil, errNoSocket
		case 401, 403:
			return nil, &rpcError{resp.StatusCode, "本地助手配对已失效，请重新下载配对包"}
		}
	}
	return nil, fmt.Errorf("连接助手服务器失败：%w", err)
}

func (s *rpcSocket) disconnect(conn *websocket.Conn) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn != conn {
		return
	}
	s.disconnectLocked()
}

func (s *rpcSocket) disconnectLocked() {
	conn := s.conn
	s.conn = nil
	_ = conn.Close()
	for id, waiter := range s.pending {
		delete(s.pending, id)
		close(waiter)
	}
}

func (s *rpcSocket) close() {
	s.cancel()
	s.mu.Lock()
	conn := s.conn
	s.mu.Unlock()
	if conn != nil {
		_ = conn.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(websocket.CloseNormalClosure, ""), time.Now().Add(time.Second))
		s.disconnect(conn)
	}
}

func (s *rpcSocket) read(conn *websocket.Conn) {
	defer s.disconnect(conn)
	for {
		var reply socketReply
		if err := conn.ReadJSON(&reply); err != nil {
			return
		}
		s.mu.Lock()
		if s.conn == conn {
			if waiter := s.pending[reply.ID]; waiter != nil {
				delete(s.pending, reply.ID)
				waiter <- reply
			}
		}
		s.mu.Unlock()
	}
}

func (s *rpcSocket) send(ctx context.Context, path string, body []byte) (uint64, chan socketReply, error) {
	select {
	case s.writer <- struct{}{}:
		defer func() { <-s.writer }()
	case <-ctx.Done():
		return 0, nil, ctx.Err()
	}
	if err := ctx.Err(); err != nil {
		return 0, nil, err
	}
	if s.httpOnly {
		return 0, nil, errNoSocket
	}
	s.mu.Lock()
	if s.conn == nil {
		s.mu.Unlock()
		conn, err := s.dial(ctx)
		if err != nil {
			return 0, nil, err
		}
		s.mu.Lock()
		if ctx.Err() != nil {
			s.mu.Unlock()
			_ = conn.Close()
			return 0, nil, ctx.Err()
		}
		s.conn = conn
		go s.read(conn)
	}
	conn := s.conn
	s.seq++
	id := s.seq
	waiter := make(chan socketReply, 1)
	s.pending[id] = waiter
	s.mu.Unlock()
	deadline, _ := ctx.Deadline()
	_ = conn.SetWriteDeadline(deadline)
	if err := conn.WriteJSON(socketRequest{id, path, body}); err != nil {
		s.disconnect(conn)
		return 0, nil, errSent
	}
	return id, waiter, nil
}

func (s *rpcSocket) call(path string, body []byte, output any) error {
	ctx, cancel := context.WithTimeout(s.ctx, s.timeout)
	defer cancel()
	id, waiter, err := s.send(ctx, path, body)
	if err != nil {
		return err
	}
	select {
	case reply, ok := <-waiter:
		if !ok {
			return errSent
		}
		if err := decodeRPC(reply.Status, reply.Body, output); err != nil {
			return fmt.Errorf("%w：%w", errSent, err)
		}
		return nil
	case <-ctx.Done():
		s.mu.Lock()
		if s.pending[id] != nil {
			delete(s.pending, id)
			if len(s.pending) == 0 && ctx.Err() == context.DeadlineExceeded {
				s.disconnectLocked()
			}
		}
		s.mu.Unlock()
		return fmt.Errorf("%w：%w", errSent, ctx.Err())
	}
}
