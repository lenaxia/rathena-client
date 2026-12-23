package session

import (
	"context"
	"net"
	"testing"
	"time"

	"github.com/lenaxia/rathena-client/pkg/events"
)

// TestDiagReplayAgainstServeFixture drives the RAW FSM (no goKore
// connector) against the RUNNING serve-fixture over real TCP, using
// the patched localhost fixture. Isolates FSM-vs-serving from
// goKore-connector behavior.
func TestDiagReplayAgainstServeFixture(t *testing.T) {
	_ = mustLoadFixture(t, testFixturePath("auth_20200401_localhost.fixture")) // sanity: fixture parses

	server := ServerConfig{
		LoginAddr:   "127.0.0.1:6900",
		Packetver:   20200401,
		StepTimeout: 10 * time.Second,
	}
	creds := Credentials{Username: "gk_4253c740_0000", Password: "Melon.77", CharSlot: 0}

	readyCh := make(chan struct{}, 1)
	f := New(server, creds, func(ctx context.Context, addr string) (net.Conn, error) {
		return net.Dial("tcp", addr)
	}).
		OnCharServerList(func(_ []CharServerInfo) int { return 0 }).
		OnCharList(func(_ []events.CharacterInfoEntry) uint8 { return 0 }).
		OnReady(func(_ *MapSession, _ net.Conn, _ ReadyInfo) { readyCh <- struct{}{} }).
		OnFailed(func(fi FailInfo) {
			t.Logf("OnFailed: phase=%s err=%v", fi.Phase, fi.Err)
		})

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := f.Connect(ctx); err != nil {
		t.Fatalf("raw FSM over TCP vs serve-fixture: %v", err)
	}
	select {
	case <-readyCh:
		t.Log("RAW FSM over TCP: OnReady reached — the FSM and serving path are fine; goKore's connector layer is the remaining variable")
	case <-ctx.Done():
		t.Fatal("RAW FSM over TCP: OnReady NOT reached — the FSM itself stalls over TCP against serve-fixture")
	}
}
