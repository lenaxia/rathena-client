package session

import (
	"bytes"
	"math/rand"
	"testing"
)

// buildPropertyStream constructs a byte stream of exactly three
// well-formed frames (no unknown IDs, no faults) whose concatenation is
// the entire stream. Every byte therefore belongs to exactly one frame,
// so the framing property "concat(dispatched frames) == stream" is the
// byte-conservation property (TLC: Framing.Conservation with zero
// discards).
func buildPropertyStream(t *testing.T) []byte {
	t.Helper()

	const varID = uint16(0x1234)
	const fixedID = uint16(0x1235)
	const varTotal = 9000 // header + payload, well above any session buffer
	const fixedLen = 24

	fill := func(b []byte, salt byte) {
		for i := range b {
			b[i] = byte(i*7) + salt
		}
	}

	fixedFrame := func(salt byte) []byte {
		f := make([]byte, fixedLen)
		var fid uint16 = fixedID
		f[0] = byte(fid)
		f[1] = byte(fid >> 8)
		fill(f[2:], salt)
		return f
	}

	varFrame := func() []byte {
		var vid uint16 = varID
		var vt uint16 = varTotal
		f := make([]byte, varTotal)
		f[0] = byte(vid)
		f[1] = byte(vid >> 8)
		f[2] = byte(vt)
		f[3] = byte(vt >> 8)
		fill(f[4:], 0x42)
		return f
	}

	stream := bytes.Join([][]byte{
		fixedFrame(0x11),
		varFrame(),
		fixedFrame(0x33),
	}, nil)
	return stream
}

// TestFeedPropertyNoByteLossAcrossChunkings is the Go mirror of the TLA+
// invariant Framing.NoSilentLoss/Conservation: for any chunking of a
// well-formed stream — random sizes, 1-byte boundaries mid-header — Feed()
// must dispatch frames whose concatenation is exactly the stream.
func TestFeedPropertyNoByteLossAcrossChunkings(t *testing.T) {
	for seed := int64(1); seed <= 16; seed++ {
		t.Run("seed/"+string(rune('0'+seed/10))+string(rune('0'+seed%10)), func(t *testing.T) {
			stream := buildPropertyStream(t)

			s := NewLoginSession(20180307)
			s.setLength(0x1234, -1)
			s.setLength(0x1235, 24)

			var frames [][]byte
			s.SetTraceFunc(func(ev TraceEvent) {
				if w, ok := ev.(WireInbound); ok {
					frames = append(frames, w.Frame)
				}
			})

			rng := rand.New(rand.NewSource(seed))
			for off := 0; off < len(stream); {
				n := 1 + rng.Intn(7000) // 1-byte boundaries included
				if off+n > len(stream) {
					n = len(stream) - off
				}
				if err := s.Feed(stream[off : off+n]); err != nil {
					t.Fatalf("seed %d: Feed error at offset %d: %v", seed, off, err)
				}
				off += n
			}

			// All bytes dispatched: nothing may remain buffered.
			if got := len(s.core.recvBuf); got != 0 {
				t.Fatalf("seed %d: %d unconsumed bytes left in buffer", seed, got)
			}

			// Byte conservation: dispatched frames reconstruct the stream.
			got := bytes.Join(frames, nil)
			if !bytes.Equal(got, stream) {
				t.Fatalf("seed %d: byte conservation violated: dispatched %d bytes of %d, "+
					"%d frames (want 3)", seed, len(got), len(stream), len(frames))
			}
			if len(frames) != 3 {
				t.Fatalf("seed %d: dispatched %d frames, want 3", seed, len(frames))
			}
		})
	}
}
