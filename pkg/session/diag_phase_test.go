package session

import (
	"context"
	"net"
	"testing"
	"time"

	"github.com/lenaxia/rathena-client/pkg/events"
)

// TestDiagPhaseIsolation isolates WHICH phase breaks over TCP:
// login+char over the ScriptedServer's pipes (proven passing), map over
// real TCP. If OnReady fires, the map phase works over TCP and the
// char phase is the suspect; if it fails, the char phase over TCP is
// broken (the FSM's own read path).
func TestDiagPhaseIsolation(t *testing.T) {
	fix := mustLoadFixture(t, testFixturePath("auth_20200401.fixture"))

	seed := seedFromName(t.Name())
	ss := newScriptedServer(fix, seed)

	// Map phase over REAL TCP.
	mapLn, err := net.Listen("tcp", "127.0.0.1:5121")
	if err != nil {
		t.Fatalf("map listen: %v", err)
	}
	defer mapLn.Close()
	go func() {
		for {
			c, err := mapLn.Accept()
			if err != nil {
				return
			}
			go func() {
				_, _ = c.Write(fix.mapPhase)
			}()
		}
	}()

	server := ServerConfig{
		LoginAddr:   "unused",
		Packetver:   fix.packetver,
		StepTimeout: 10 * time.Second,
	}
	creds := Credentials{Username: "botijo1", Password: "Melon.77", CharSlot: 0}

	readyCh := make(chan struct{}, 1)
	dialCount := 0
	f := New(server, creds, func(ctx context.Context, addr string) (net.Conn, error) {
		dialCount++
		t.Logf("dial #%d → %s", dialCount, addr)
		if dialCount <= 2 {
			// login + char phases: in-process pipes (ScriptedServer).
			return ss.Dialer()(ctx, addr)
		}
		// map phase: real TCP.
		return net.Dial("tcp", "127.0.0.1:5121")
	}).
		OnCharServerList(func(_ []CharServerInfo) int { return 0 }).
		OnCharList(func(_ []events.CharacterInfoEntry) uint8 { return 0 }).
		OnReady(func(_ *MapSession, _ net.Conn, _ ReadyInfo) { readyCh <- struct{}{} })

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := f.Connect(ctx); err != nil {
		t.Fatalf("Connect: %v (dials=%d)", err, dialCount)
	}
	select {
	case <-readyCh:
		t.Log("ISOLATION RESULT: login+char pipes and map-over-TCP all fine")
	case <-ctx.Done():
		t.Fatalf("ISOLATION RESULT: never reached OnReady (dials=%d) — the char phase over pipes is fine, map over TCP is the break", dialCount)
	}
}
