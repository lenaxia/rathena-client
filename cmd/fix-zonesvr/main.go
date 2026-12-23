// fix-zonesvr-length upgrades a RATF fixture's modern 0x0AC5 zonesvr
// packet from the short (28B, pre-domain) form to the full 156B form
// the pv>=20170315 framer expects: after port, insert the 128-byte
// domain field the packets.hpp struct carries.
package main

import (
	"encoding/binary"
	"fmt"
	"os"
)

func main() {
	in, out := os.Args[1], os.Args[2]
	b, err := os.ReadFile(in)
	if err != nil {
		panic(err)
	}

	// Walk phases to the char data (login lengths sit at b[13:17] — the
	// bug that made the first scan search the login phase instead).
	off := 12
	var charStart, charLen int
	for i := 0; i < 3; i++ {
		l := int(binary.LittleEndian.Uint32(b[off+1 : off+5]))
		if i == 1 { // char phase
			charStart, charLen = off+5, l
		}
		off += 5 + l
	}
	charData := b[charStart : charStart+charLen]

	target := []byte("gef_fild07.gat")
	at := -1
	for i := 0; i+22 <= len(charData); i++ {
		if string(charData[i:i+14]) == string(target) &&
			charData[i+16] == 0x7F && charData[i+17] == 0x00 &&
			charData[i+18] == 0x00 && charData[i+19] == 0x01 &&
			charData[i+20] == 0x01 && charData[i+21] == 0x14 {
			at = i
			break
		}
	}
	if at < 0 {
		panic("short zonesvr not found in char phase")
	}
	insertAt := charStart + at + 22 // after mapname(16) + ip(4) + port(2)

	domain := make([]byte, 128)
	outBytes := make([]byte, 0, len(b)+128)
	outBytes = append(outBytes, b[:insertAt]...)
	outBytes = append(outBytes, domain...)
	outBytes = append(outBytes, b[insertAt:]...)

	newLen := charLen + 128
	binary.LittleEndian.PutUint32(outBytes[charStart-4:charStart], uint32(newLen))

	fmt.Printf("zonesvr @char+%d: char phase %d -> %d bytes (128-byte domain field inserted)\n", at, charLen, newLen)
	if err := os.WriteFile(out, outBytes, 0644); err != nil {
		panic(err)
	}
	if len(os.Args) > 3 {
		fixCharPages(out)
	}
}

// fixCharPages inserts the N missing 0x099D page packets into the zero
// gap after the 0x09A0 (total=N) notification: each page = id(2) +
// packetLength(2) + one 147-byte CHARACTER_INFO entry (pv 20200401).
func fixCharPages(path string) {
	b, err := os.ReadFile(path)
	if err != nil {
		panic(err)
	}
	off := 12
	var charStart, charLen int
	for i := 0; i < 3; i++ {
		l := int(binary.LittleEndian.Uint32(b[off+1 : off+5]))
		if i == 1 {
			charStart, charLen = off+5, l
		}
		off += 5 + l
	}
	charData := b[charStart : charStart+charLen]

	// Locate the 0x09A0 packet (id 9a 09, total 3) and its end.
	notifyAt := -1
	for i := 0; i+6 <= len(charData); i++ {
		if charData[i] == 0xA0 && charData[i+1] == 0x09 &&
			charData[i+2] == 0x03 && charData[i+3] == 0x00 {
			notifyAt = i
			break
		}
	}
	if notifyAt < 0 {
		panic("0x09A0 not found")
	}
	after := notifyAt + 6 // end of the 0x09A0 packet (id 2 + total 4)

	// One CHARACTER_INFO entry (147 bytes, zeros — the FSM tolerates).
	entry := make([]byte, 147)
	entry[0] = 0x39 // GID low byte (non-zero, cosmetic)

	// Build 3 pages: id(2) + packetLength(2 = 4+147) + entry(147).
	var pages []byte
	for i := 0; i < 3; i++ {
		pkt := make([]byte, 2+2+147)
		binary.LittleEndian.PutUint16(pkt[0:2], 0x099D)
		binary.LittleEndian.PutUint16(pkt[2:4], uint16(len(pkt)))
		copy(pkt[4:], entry)
		pages = append(pages, pkt...)
	}

	// Splice: everything up to `after` + pages + rest (the zero gap
	// between `after` and the zonesvr shrinks accordingly).
	out := make([]byte, 0, len(b)+len(pages))
	out = append(out, b[:charStart+after]...)
	out = append(out, pages...)
	out = append(out, b[charStart+after:]...)

	// The char phase length field grows by len(pages).
	newLen := charLen + len(pages)
	binary.LittleEndian.PutUint32(out[charStart-4:charStart], uint32(newLen))

	fmt.Printf("inserted 3 x 0x099D pages (%d bytes) after the 0x09A0; char phase %d -> %d\n", len(pages), charLen, newLen)
	if err := os.WriteFile(path+"_pages", out, 0644); err != nil {
		panic(err)
	}
	fmt.Println("wrote", path+"_pages")
}
