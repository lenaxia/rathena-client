package session

import (
	"context"
	"net"
	"testing"
	"time"

	"github.com/lenaxia/rathena-client/pkg/events"
)

// TestDiagReplayOverTCP replays the full auth fixture through a REAL TCP
// connection to the serve-fixture process (vs the in-process Dialer the
// passing replay test uses). Isolates TCP-serving from FSM behavior.
func TestDiagReplayOverTCP(t *testing.T) {
	fix := mustLoadFixture(t, testFixturePath("auth_20200401_localhost.fixture"))

	seed := seedFromName(t.Name())
	_ = newScriptedServer(fix, seed) // fixture validation (must parse)

	server := ServerConfig{
		LoginAddr:   "127.0.0.1:6900",
		Packetver:   fix.packetver,
		StepTimeout: 10 * time.Second,
	}
	creds := Credentials{
		Username: "botijo1",
		Password: "Melon.77",
		CharSlot: 0,
	}

	// Serve the fixture phases over REAL TCP on the same ports the fleet
	// uses. The ScriptedServer's Dialer is bypassed: the FSM dials TCP.
	for _, spec := range []struct {
		addr string
		data []byte
	}{
		{"127.0.0.1:6900", fix.login},
		{"127.0.0.1:6121", fix.char},
		{"127.0.0.1:5121", fix.mapPhase},
	} {
		ln, err := net.Listen("tcp", spec.addr)
		if err != nil {
			t.Fatalf("listen %s: %v", spec.addr, err)
		}
		defer ln.Close()
		go func(d []byte, l net.Listener) {
			for {
				c, err := l.Accept()
				if err != nil {
					return
				}
				go func() {
					// Char phase: the FSM reads the 4-byte AID echo first
					// (rathena chclif behavior) — mirror serve-fixture.
					if len(d) > 1000 { // char phase marker (login 224, char 866+)
						_, _ = c.Write([]byte{0x41, 0x8A, 0x1E, 0x00})
					}
					_, _ = c.Write(d)
				}()
			}
		}(spec.data, ln)
	}

	readyCh := make(chan struct{}, 1)
	f := New(server, creds, func(ctx context.Context, addr string) (net.Conn, error) {
		return net.Dial("tcp", addr) // REAL TCP dial, not the scripted dialer
	}).
		OnCharServerList(func(_ []CharServerInfo) int { return 0 }).
		OnCharList(func(_ []events.CharacterInfoEntry) uint8 { return 0 }).
		OnReady(func(_ *MapSession, _ net.Conn, _ ReadyInfo) { readyCh <- struct{}{} })

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := f.Connect(ctx); err != nil {
		t.Fatalf("TCP Connect: %v", err)
	}
	select {
	case <-readyCh:
		t.Log("TCP replay: OnReady reached — TCP serving path is FSM-compatible")
	case <-ctx.Done():
		t.Fatal("TCP replay: OnReady NOT reached within 30s — TCP serving path broken")
	}
}
