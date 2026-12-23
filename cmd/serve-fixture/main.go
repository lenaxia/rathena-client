// serve-fixture — a standalone deterministic rathena replay server.
// Serves the RATF fixture bytes (login/char/map phases) over TCP so the
// real goKore fleet binary can run its full live path (dial → auth FSM →
// char select → map entry → behaviors) against a scripted server
// locally, with no homelab access. After the auth fixture's map bytes
// are consumed, the map connection is fed the movement fixture's map
// bytes on a loop so movement acks keep flowing.
//
//	serve-fixture -auth auth.fixture -movement movement.fixture
package main

import (
	"encoding/binary"
	"flag"
	"log"
	"net"
	"os"
)

type phases struct {
	packetver uint32
	phase     [3][]byte
}

func loadRATF(path string) phases {
	b, err := os.ReadFile(path)
	if err != nil {
		log.Fatalf("read %s: %v", path, err)
	}
	if len(b) < 16 || string(b[0:4]) != "RATF" {
		log.Fatalf("%s: not a RATF fixture", path)
	}
	var p phases
	p.packetver = binary.LittleEndian.Uint32(b[8:12])
	off := 12
	for i := 0; i < 3; i++ {
		l := int(binary.LittleEndian.Uint32(b[off+1 : off+5]))
		p.phase[i] = b[off+5 : off+5+l]
		off += 5 + l
	}
	return p
}

// servePhase writes the phase bytes once, then keeps the connection open
// draining C→S (the FSM's requests are consumed, never answered —
// except on the map connection, where the movement loop keeps acks
// flowing so the fleet's movement-progress tracker sees progress).
func servePhase(conn net.Conn, data []byte, loop []byte, tag string) {
	defer conn.Close()
	if tag == "char" {
		// The FSM's char phase expects the 4-byte raw account-ID echo
		// (rathena chclif behavior) BEFORE any framed packet. Without it
		// the FSM consumes the first 4 fixture bytes as the echo and
		// misframes everything after (found 2026-12-23).
		if _, err := conn.Write([]byte{0x41, 0x8A, 0x1E, 0x00}); err != nil {
			return
		}
	}
	if _, err := conn.Write(data); err != nil {
		return
	}
	log.Printf("[%s] phase bytes written (%d)", tag, len(data))
	// Log every C→S read chunk: the sizes + first packet IDs tell us
	// where the FSM is in the phase without touching its internals.
	buf := make([]byte, 65536)
	for {
		n, err := conn.Read(buf)
		if n > 0 {
			head := buf[:min(n, 6)]
			log.Printf("[%s] C→S %d bytes: % X", tag, n, head)
		}
		if err != nil {
			return
		}
		if len(loop) > 0 {
			if _, err := conn.Write(loop); err != nil {
				return
			}
		}
	}
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func serveListener(ln net.Listener, data []byte, loop []byte, tag string) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		go servePhase(conn, data, loop, tag)
	}
}

func main() {
	authPath := flag.String("auth", "pkg/session/testdata/auth_20200401_localhost.fixture", "RATF fixture: login/char/map entry")
	movePath := flag.String("movement", "pkg/session/testdata/movement_20200401.fixture", "RATF fixture: post-entry movement acks (map phase looped)")
	loginAddr := flag.String("login-addr", "127.0.0.1:6900", "login listener")
	charAddr := flag.String("char-addr", "127.0.0.1:6121", "char listener (must match the fixture's embedded address)")
	mapAddr := flag.String("map-addr", "127.0.0.1:5121", "map listener (must match the fixture's embedded address)")
	flag.Parse()

	auth := loadRATF(*authPath)
	move := loadRATF(*movePath)
	log.Printf("fixtures loaded: auth pv=%d (login %dB, char %dB, map %dB); movement map %dB",
		auth.packetver, len(auth.phase[0]), len(auth.phase[1]), len(auth.phase[2]), len(move.phase[2]))

	for _, spec := range []struct {
		addr string
		data []byte
		loop []byte
		tag  string
	}{
		{*loginAddr, auth.phase[0], nil, "login"},
		{*charAddr, auth.phase[1], nil, "char"},
		{*mapAddr, auth.phase[2], move.phase[2], "map"},
	} {
		ln, err := net.Listen("tcp", spec.addr)
		if err != nil {
			log.Fatalf("listen %s (%s): %v", spec.addr, spec.tag, err)
		}
		go serveListener(ln, spec.data, spec.loop, spec.tag)
		log.Printf("listening %s (%s phase)", spec.addr, spec.tag)
	}
	select {}
}
