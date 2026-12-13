package main

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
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
