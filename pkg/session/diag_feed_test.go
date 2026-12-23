package session

import (
	"fmt"
	"testing"
)

// TestDiagFeedCharPhase feeds the patched fixture's char phase through
// CharSession.Feed with debug handlers — pinpoints where the framer
// stalls (frame-level, before any TCP involvement).
func TestDiagFeedCharPhase(t *testing.T) {
	fix := mustLoadFixture(t, testFixturePath("auth_20200401_localhost.fixture"))

	cs := NewCharSession(fix.packetver)
	var done bool
	var mapAddr string
	logs := []string{}
	reg := func(id uint16, name string, h func([]byte)) {
		cs.core.registerHandler(id, func(data []byte, _ uint32) {
			logs = append(logs, name)
			h(data)
		})
	}
	reg(0x082D, "082D", func([]byte) {})
	reg(0x006B, "06B", func([]byte) {})
	reg(0x09A0, "09A0", func([]byte) {})
	reg(0x099D, "099D", func([]byte) {})
	reg(0x0AC5, "0AC5", func(data []byte) {
		done = true
		mapAddr = fmt.Sprintf("% X", data[:minInt(20, len(data))])
	})
	reg(0x0071, "0071", func([]byte) {})
	reg(0x006C, "006C", func([]byte) {})
	reg(0x0081, "0081", func([]byte) {})

	if err := cs.Feed(fix.char); err != nil {
		t.Logf("Feed ERROR: %v", err)
	}
	for _, l := range logs {
		t.Logf("handler fired: %s", l)
	}
	t.Logf("done=%v mapAddr=%s (0AC5 fired=%v)", done, mapAddr, len(logs) > 0 && logs[len(logs)-1] == "0AC5")
}

func minInt(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func TestDiagZonesvrID(t *testing.T) {
	fix := mustLoadFixture(t, testFixturePath("auth_20200401_localhost.fixture"))
	charData := fix.char
	target := []byte("gef_fild07.gat")
	idx, n := 0, 0
	for {
		i := indexOf(charData[idx:], target)
		if i < 0 {
			break
		}
		at := idx + i
		n++
		lo := at - 8
		if lo < 0 {
			lo = 0
		}
		t.Logf("occurrence %d @char+%d: preceding bytes = % X", n, at, charData[lo:at])
		idx = at + 1
	}
	t.Logf("total occurrences: %d", n)
}

func indexOf(hay []byte, needle []byte) int {
	for i := 0; i+len(needle) <= len(hay); i++ {
		ok := true
		for j := range needle {
			if hay[i+j] != needle[j] {
				ok = false
				break
			}
		}
		if ok {
			return i
		}
	}
	return -1
}
