package session

import (
	"context"
	"net"
	"os"
	"testing"
	"time"

	"github.com/lenaxia/rathena-client/pkg/events"
)

// TestDiagCharOverTCP isolates the char phase over REAL TCP:
// login+map over ScriptedServer pipes, char over TCP with a serving
// mode knob (DIAG_CHAR_MODE=oneshot|chunked). Each mode prepends the
// 4-byte AID echo rathena's char server sends after CH_ENTER.
func TestDiagCharOverTCP(t *testing.T) {
	fix := mustLoadFixture(t, testFixturePath("auth_20200401_localhost.fixture"))

	seed := seedFromName(t.Name())
	ss := newScriptedServer(fix, seed)

	mode := os.Getenv("DIAG_CHAR_MODE")
	if mode == "" {
		mode = "oneshot"
	}

	readyCh := make(chan struct{}, 1)
	dialCount := 0
	f := New(ServerConfig{
		LoginAddr:   "unused",
		Packetver:   fix.packetver,
		StepTimeout: 10 * time.Second,
	}, Credentials{Username: "botijo1", Password: "Melon.77", CharSlot: 0},
		func(ctx context.Context, addr string) (net.Conn, error) {
			dialCount++
			switch dialCount {
			case 1, 3: // login, map: ScriptedServer pipes (proven)
				return ss.Dialer()(ctx, addr)
			default: // char: REAL TCP
				ln, err := net.Listen("tcp", "127.0.0.1:6121")
				if err != nil {
					return nil, err
				}
				t.Cleanup(func() { ln.Close() })
				go func() {
					for {
						c, err := ln.Accept()
						if err != nil {
							return
						}
						go serveCharForDiag(c, fix.char, mode)
					}
				}()
				return net.Dial("tcp", "127.0.0.1:6121")
			}
		}).
		OnCharServerList(func(_ []CharServerInfo) int { return 0 }).
		OnCharList(func(_ []events.CharacterInfoEntry) uint8 { return 0 }).
		OnReady(func(_ *MapSession, _ net.Conn, _ ReadyInfo) { readyCh <- struct{}{} })

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := f.Connect(ctx); err != nil {
		t.Fatalf("char-over-TCP (%s): %v (dials=%d)", mode, err, dialCount)
	}
	select {
	case <-readyCh:
		t.Logf("RESULT (%s): OnReady reached — char phase over TCP WORKS", mode)
	case <-ctx.Done():
		t.Fatalf("RESULT (%s): OnReady NOT reached — char phase over TCP stalls", mode)
	}
}

// serveCharForDiag serves the char phase over TCP: AID echo, then the
// phase bytes (oneshot or random chunks).
func serveCharForDiag(conn net.Conn, charData []byte, mode string) {
	defer conn.Close()
	echo := []byte{0x41, 0x8A, 0x1E, 0x00} // 2000002 LE (ScriptedServer convention)
	if _, err := conn.Write(echo); err != nil {
		return
	}
	if mode == "chunked" {
		remaining := charData
		for len(remaining) > 0 {
			size := 97 // fixed odd chunk
			if size > len(remaining) {
				size = len(remaining)
			}
			if _, err := conn.Write(remaining[:size]); err != nil {
				return
			}
			remaining = remaining[size:]
		}
	} else {
		if _, err := conn.Write(charData); err != nil {
			return
		}
	}
	// Hold the connection open (the FSM's read deadline governs).
	time.Sleep(25 * time.Second)
}
