// patch-fixture rewrites the embedded server addresses in a RATF fixture
// to loopback so the serve-fixture tool can replay it locally. Patches
// every occurrence of the original char/map server IP (big- and
// little-endian forms) in the login and char phases.
package main

import (
	"encoding/binary"
	"fmt"
	"os"
)

func main() {
	path := os.Args[1]
	b, err := os.ReadFile(path)
	if err != nil {
		panic(err)
	}

	// 192.168.5.105 in both byte orders (ZC_ACCEPT_LOGIN carries the IP
	// big-endian; zonesvr historically too, but scan both to be safe).
	origBE := []byte{0xC0, 0xA8, 0x05, 0x69}
	origLE := []byte{0x69, 0x05, 0xA8, 0xC0}
	loopbackBE := []byte{0x7F, 0x00, 0x00, 0x01}

	patched := 0
	for i := 0; i+4 <= len(b); i++ {
		if i+4 <= 12 {
			continue // never touch the header
		}
		if eq(b[i:i+4], origBE) || eq(b[i:i+4], origLE) {
			copy(b[i:i+4], loopbackBE)
			patched++
		}
	}
	out := os.Args[2]
	if err := os.WriteFile(out, b, 0644); err != nil {
		panic(err)
	}
	fmt.Printf("patched %d occurrences of 192.168.5.105 -> 127.0.0.1; wrote %s (%d bytes)\n", patched, out, len(b))
}

func eq(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

var _ = binary.LittleEndian
