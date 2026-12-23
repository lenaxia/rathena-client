// fix-char-phase performs the full char-phase reconstruction for the
// scripted live run:
//   1. locates the 0x09A0 page-notify packet (id A0 09, total 3),
//   2. locates the zonesvr packet by ID + loopback pattern (C5 0A with
//      ip 127.0.0.1 and port 5121 inside the payload),
//   3. EXCISES the zero gap between them (unframeable 0x0000 bytes —
//      found 2026-12-23),
//   4. inserts 3 × 0x099D page packets (id + packetLength + one
//      147-byte CHARACTER_INFO entry, pv 20200401),
//   5. upgrades the zonesvr to the 156-byte form (128-byte domain field
//      the pv>=20170315 framer expects),
//   6. fixes the char phase length field.
package main

import (
	"encoding/binary"
	"fmt"
	"os"
)

func main() {
	in, outPath := os.Args[1], os.Args[2]
	b, err := os.ReadFile(in)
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

	// 0x09A0 page-notify (id A0 09, total 3) → pages expected.
	notifyAt := -1
	for i := 0; i+6 <= len(charData); i++ {
		if charData[i] == 0xA0 && charData[i+1] == 0x09 &&
			charData[i+2] == 0x03 && charData[i+3] == 0x00 {
			notifyAt = i
			break
		}
	}
	if notifyAt < 0 {
		panic("0x09A0 not found in char phase")
	}
	notifyEnd := notifyAt + 6

	// zonesvr: id C5 0A, loopback IP at +22, port 5121 at +26.
	zonesvrAt := -1
	for i := 0; i+28 <= len(charData); i++ {
		if charData[i] == 0xC5 && charData[i+1] == 0x0A &&
			charData[i+22] == 0x7F && charData[i+23] == 0x00 &&
			charData[i+24] == 0x00 && charData[i+25] == 0x01 &&
			charData[i+26] == 0x01 && charData[i+27] == 0x14 {
			zonesvrAt = i
			break
		}
	}
	if zonesvrAt < 0 {
		panic("zonesvr (C5 0A + loopback + 5121) not found in char phase")
	}
	if zonesvrAt <= notifyEnd {
		panic("zonesvr precedes the page notify — fixture shape unexpected")
	}

	// Build N page packets (pv 20200401 entry = 147 bytes).
	const entrySize = 147
	const total = 3
	var pages []byte
	for i := 0; i < total; i++ {
		pkt := make([]byte, 2+2+entrySize)
		binary.LittleEndian.PutUint16(pkt[0:2], 0x099D)
		binary.LittleEndian.PutUint16(pkt[2:4], uint16(4+entrySize))
		entry := make([]byte, entrySize)
		entry[0] = 0x39
		copy(pkt[4:], entry)
		pages = append(pages, pkt...)
	}

	// zonesvr upgrade: insert the 128-byte domain field after the port.
	zRel := zonesvrAt
	domainAt := zRel + 28
	zonesvr := make([]byte, 0, 156)
	zonesvr = append(zonesvr, charData[zRel:domainAt]...)
	zonesvr = append(zonesvr, make([]byte, 128)...)
	zonesvr = append(zonesvr, charData[domainAt:zRel+28]...)

	// Splice: prefix + pages + zonesvr(upgraded) + tail-after-zonesvr.
	prefix := charData[:notifyEnd]
	tail := charData[zRel+28:]
	newChar := make([]byte, 0, len(prefix)+len(pages)+len(zonesvr)+len(tail))
	newChar = append(newChar, prefix...)
	newChar = append(newChar, pages...)
	newChar = append(newChar, zonesvr...)
	newChar = append(newChar, tail...)

	fmt.Printf("char phase %d -> %d bytes (0x09A0@%d, zonesvr@%d upgraded, gap excised, 3 pages inserted)\n",
		charLen, len(newChar), notifyAt, zonesvrAt)

	out := make([]byte, 0, len(b)-charLen+len(newChar))
	out = append(out, b[:charStart]...)
	out = append(out, newChar...)
	out = append(out, b[charStart+charLen:]...)
	binary.LittleEndian.PutUint32(out[charStart-4:charStart], uint32(len(newChar)))

	if err := os.WriteFile(outPath, out, 0644); err != nil {
		panic(err)
	}
	fmt.Println("wrote", outPath)
}
