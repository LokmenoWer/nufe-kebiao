package main

import (
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

func TestAvailablePortFallsBackWhenWantedIsBusy(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	wanted := listener.Addr().(*net.TCPAddr).Port
	port := availablePort("127.0.0.1", wanted)
	if port == wanted || port == 0 {
		t.Fatalf("expected a different free port, got %d", port)
	}
	probe, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
	if err != nil {
		t.Fatal(err)
	}
	probe.Close()
}

func TestPostJSONSendsBearerWithoutLeakingItInErrors(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer device-secret" {
			t.Error("missing bearer token")
		}
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil || body["port"] != float64(17890) {
			t.Error("invalid heartbeat body")
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"active":true,"heartbeat_seconds":30}`))
	}))
	defer server.Close()
	client = server.Client()
	client.Timeout = time.Second
	var reply heartbeatReply
	if err := postJSON(server.URL, "device-secret", map[string]any{"port": 17890}, &reply); err != nil {
		t.Fatal(err)
	}
	if !reply.Active || reply.HeartbeatSecond != 30 {
		t.Fatalf("unexpected reply: %+v", reply)
	}
}

func TestStateRoundTrip(t *testing.T) {
	t.Setenv("XDG_CONFIG_HOME", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	original := &state{Pair: pairResponse{DeviceID: "device", DeviceToken: "secret", SocksPort: 17890}}
	if err := saveState(original); err != nil {
		t.Fatal(err)
	}
	loaded, err := loadState()
	if err != nil {
		t.Fatal(err)
	}
	if loaded.Pair.DeviceID != "device" || loaded.Pair.DeviceToken != "secret" {
		t.Fatalf("unexpected state: %+v", loaded)
	}
}

func TestRecoverRevokedRedeemsOnlyDeletedDevice(t *testing.T) {
	original := redeemPair
	t.Cleanup(func() { redeemPair = original })
	calls := 0
	redeemPair = func() (*state, error) {
		calls++
		return &state{Pair: pairResponse{DeviceID: "new-device"}}, nil
	}
	recovered, err := recoverRevoked(revokedReason, nil)
	if err != nil {
		t.Fatal(err)
	}
	if recovered == nil || recovered.Pair.DeviceID != "new-device" || calls != 1 {
		t.Fatalf("revoked device was not repaired: recovered=%+v calls=%d", recovered, calls)
	}
	other, err := recoverRevoked("本站已撤销本机模式", nil)
	if err != nil || other != nil || calls != 1 {
		t.Fatalf("temporary inactive state must not redeem: other=%+v err=%v calls=%d", other, err, calls)
	}
}

func TestRecoverRevokedKeepsPairFailureActionable(t *testing.T) {
	original := redeemPair
	t.Cleanup(func() { redeemPair = original })
	redeemPair = func() (*state, error) {
		return nil, errors.New("配对码已过期或已使用，请回到网站重新生成")
	}
	_, err := recoverRevoked(revokedReason, nil)
	if err == nil || !strings.Contains(err.Error(), revokedReason) ||
		!strings.Contains(err.Error(), "自动重新配对失败") || !strings.Contains(err.Error(), "重新生成") {
		t.Fatalf("unexpected recovery error: %v", err)
	}
}

func TestValidateSessionEndpointRecognizesRealSchoolReplies(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cookie") != "TWFID=session-secret" {
			t.Error("missing school session cookie")
		}
		w.Header().Set("Content-Type", "text/xml")
		if r.URL.Path == "/expired" {
			_, _ = w.Write([]byte(`<?xml version="1.0"?><Auth><Message><![CDATA[unexpected user service]]></Message><ErrorCode>20026</ErrorCode></Auth>`))
			return
		}
		_, _ = w.Write([]byte(`<?xml version="1.0"?><Resource><Rcs></Rcs><Dns data="" dnsserver="1.1.1.1"></Dns></Resource>`))
	}))
	defer server.Close()
	original := client
	client = server.Client()
	t.Cleanup(func() { client = original })
	if err := validateSessionEndpoint(server.URL+"/valid", "session-secret"); err != nil {
		t.Fatalf("valid school resource rejected: %v", err)
	}
	err := validateSessionEndpoint(server.URL+"/expired", "session-secret")
	if err == nil || !strings.Contains(err.Error(), "20026") || !strings.Contains(err.Error(), "重新登录学校 VPN") {
		t.Fatalf("school auth failure was not actionable: %v", err)
	}
}

func TestHelperProcess(t *testing.T) {
	if os.Getenv("GO_WANT_HELPER_PROCESS") != "1" {
		return
	}
	bind := ""
	for i, arg := range os.Args {
		if arg == "-socks-bind" && i+1 < len(os.Args) {
			bind = os.Args[i+1]
			break
		}
	}
	if bind == "" {
		os.Exit(2)
	}
	listener, err := net.Listen("tcp", bind)
	if err != nil {
		os.Exit(2)
	}
	defer listener.Close()
	for {
		connection, err := listener.Accept()
		if err != nil {
			return
		}
		_ = connection.Close()
	}
}

func TestRunRecoversRevokedStateAndRedeemsOnlyOnce(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Unix helper process")
	}
	var pairCalls atomic.Int32
	active := make(chan struct{}, 2)
	var server *httptest.Server
	server = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/por/rclist.csp":
			_, _ = w.Write([]byte(`<?xml version="1.0"?><Resource><Rcs></Rcs><Dns dnsserver="1.1.1.1"></Dns></Resource>`))
		case "/pair":
			pairCalls.Add(1)
			u, _ := url.Parse(server.URL)
			host, portText, _ := net.SplitHostPort(u.Host)
			port, _ := strconv.Atoi(portText)
			_ = json.NewEncoder(w).Encode(pairResponse{
				DeviceToken: "new-token", DeviceID: "new-device", TWFID: "new-twfid",
				Server: host, Port: port, KeepAliveURL: server.URL,
				SocksHost: "127.0.0.1", SocksPort: 17890, SocksUsername: "campus", SocksPassword: "secret",
				SubscriptionURL: server.URL + "/subscription", HeartbeatURL: server.URL + "/heartbeat", HeartbeatSecond: 10,
			})
		case "/heartbeat":
			if r.Header.Get("Authorization") == "Bearer new-token" {
				select {
				case active <- struct{}{}:
				default:
				}
				_, _ = w.Write([]byte(`{"active":true,"heartbeat_seconds":10}`))
				return
			}
			_, _ = w.Write([]byte(`{"active":false,"reason":"设备已撤销"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	originalClient := client
	client = server.Client()
	client.Timeout = 2 * time.Second
	t.Cleanup(func() { client = originalClient })

	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("XDG_CONFIG_HOME", filepath.Join(home, "config"))
	t.Setenv("GO_WANT_HELPER_PROCESS", "1")
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	directory := filepath.Dir(executable)
	connector := filepath.Join(directory, "zju-connect")
	script := "#!/bin/sh\nexec " + strconv.Quote(executable) + " -test.run=TestHelperProcess -- \"$@\"\n"
	if err = os.WriteFile(connector, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Remove(connector) })
	pairRaw, _ := json.Marshal(pairFile{Code: "fresh-code", Platform: "test", PairURL: server.URL + "/pair"})
	pairPath := filepath.Join(directory, "pair.json")
	if err = os.WriteFile(pairPath, pairRaw, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Remove(pairPath) })

	u, _ := url.Parse(server.URL)
	host, portText, _ := net.SplitHostPort(u.Host)
	port, _ := strconv.Atoi(portText)
	old := &state{Pair: pairResponse{
		DeviceToken: "old-token", DeviceID: "old-device", TWFID: "old-twfid",
		Server: host, Port: port, KeepAliveURL: server.URL,
		SocksHost: "127.0.0.1", SocksPort: 17890, SocksUsername: "campus", SocksPassword: "old-secret",
		HeartbeatURL: server.URL + "/heartbeat", HeartbeatSecond: 10,
	}}
	if err = installConnector(old); err != nil {
		t.Fatal(err)
	}
	if err = saveState(old); err != nil {
		t.Fatal(err)
	}

	runAndStop := func() {
		t.Helper()
		done := make(chan error, 1)
		go func() { done <- run() }()
		select {
		case <-active:
			if err := syscall.Kill(os.Getpid(), syscall.SIGTERM); err != nil {
				t.Fatal(err)
			}
		case err := <-done:
			t.Fatalf("connector exited before readiness: %v", err)
		case <-time.After(15 * time.Second):
			_ = syscall.Kill(os.Getpid(), syscall.SIGTERM)
			<-done
			t.Fatal("timed out waiting for recovered connector")
		}
		select {
		case err := <-done:
			if err != nil {
				t.Fatalf("connector shutdown failed: %v", err)
			}
		case <-time.After(5 * time.Second):
			t.Fatal("connector did not stop")
		}
	}
	runAndStop()
	runAndStop()
	if got := pairCalls.Load(); got != 1 {
		t.Fatalf("fresh pair redeemed %d times, want once", got)
	}
	stored, err := loadState()
	if err != nil {
		t.Fatal(err)
	}
	if stored.Pair.DeviceID != "new-device" || stored.PairCodeHash == "" {
		t.Fatalf("unexpected recovered state: %+v", stored)
	}
	if shouldTryPair(stored) {
		t.Fatal("the same pair package must not be redeemed on the next launch")
	}
}
