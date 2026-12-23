// inspect-fixture — RATF fixture forensics: dump a phase's hex, scan
// for packet-ID patterns, or walk the char phase's packet boundaries
// (modern packets embed their length at [2:4]).
package main

import (
	"encoding/binary"
	"fmt"
	"os"
)

func main() {
	path, mode := os.Args[1], os.Args[2]
	b, err := os.ReadFile(path)
	if err != nil {
		panic(err)
	}
	off := 12
	var data []byte
	for i := 0; i < 3; i++ {
		l := int(binary.LittleEndian.Uint32(b[off+1 : off+5]))
		if mode == "login" && i == 0 {
			data = b[off+5 : off+5+l]
		}
		if (mode == "char" || mode == "charwalk") && i == 1 {
			data = b[off+5 : off+5+l]
		}
		if mode == "map" && i == 2 {
			data = b[off+5 : off+5+l]
		}
		off += 5 + l
	}
	fmt.Printf("%s phase: %d bytes\n", mode, len(data))

	switch mode {
	case "dump":
		fmt.Printf("% X\n", data)
	case "scan":
		pat := []byte(os.Args[3])
		idx, found := 0, 0
		for {
			i := indexOf(data[idx:], pat)
			if i < 0 {
				break
			}
			at := idx + i
			lo, hi := at-10, at+len(pat)+14
			if lo < 0 {
				lo = 0
			}
			if hi > len(data) {
				hi = len(data)
			}
			fmt.Printf("%q @+%d: % X\n", pat, at, data[lo:hi])
			idx = at + 1
			found++
		}
		fmt.Printf("found %d occurrences of %q\n", found, pat)
	case "charwalk":
		at := 0
		for at+2 <= len(data) {
			id := binary.LittleEndian.Uint16(data[at : at+2])
			emb := 0
			if at+4 <= len(data) {
				emb = int(binary.LittleEndian.Uint16(data[at+2 : at+4]))
			}
			fmt.Printf("@%4d: id=0x%04X embedded_len=%d\n", at, id, emb)
			if emb < 2 || at+emb > len(data) {
				fmt.Printf("STOP: cannot frame at %d\nbytes: % X\n", at, safeSlice(data, at, 32))
				return
			}
			at += emb
		}
	}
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

func safeSlice(b []byte, lo, hi int) []byte {
	if hi > len(b) {
		hi = len(b)
	}
	if lo > hi {
		lo = hi
	}
	return b[lo:hi]
}
