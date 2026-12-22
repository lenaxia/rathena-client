# 0099 — 2026-12-22 — F3 fix: feed() silent truncation on buffer reallocation

## Summary

Fixed the framing-engine byte-loss bug proven empirically (prior session) and
reproduced as a TLC counterexample (`spec/Framing_BugDemo.cfg` violating
`Framing.NoSilentLoss`). Fixed test-first per repo TDD rule.

## Root cause

`pkg/session/session.go` — `sessionCore.feed()`:

1. `c.recvBuf = append(c.recvBuf, data...)` may reallocate the backing array
   when the accumulated tail plus the new chunk exceeds `cap(buf)`.
2. `c.buf` kept referencing the old array.
3. The copy-to-front at the end of `feed()` (`n := copy(c.buf, c.recvBuf)`)
   truncates to `len(buf)`, silently discarding every buffered byte beyond
   the initial capacity — for Login/Char sessions (4096-byte buffers) any
   variable-length frame larger than 4096 bytes (e.g. AC_ACCEPT_LOGIN
   0x0AC4 with many char servers, HC_ACCEPT_ENTER 0x006B char lists,
   0x099D paged char info) delivered across multiple reads.

## Fix (session.go:243-248)

```go
c.recvBuf = append(c.recvBuf, data...)
if cap(c.recvBuf) > cap(c.buf) {
    c.buf = c.recvBuf[:cap(c.recvBuf)]
}
```

`append` grows capacity strictly when it reallocates, so the capacity
comparison detects exactly the reallocation case; rebasing `buf` onto the
new backing array restores the invariant `recvBuf ⊆ buf` (the TLA+ property
`Framing.BufIsSrcSlice`). No new allocations — the `append` had already
allocated; rebasing is a slice-header update. Verified: 0 allocs/op retained
on all Feed benchmarks.

## TDD evidence

RED (before fix) — `TestFeedPropertyNoByteLossAcrossChunkings`, 16 seeded
random-chunking runs over a 9,052-byte stream (fixed 24B frame + variable
9,000B frame + fixed 24B frame, LoginSession buffer 4096):

```
--- FAIL: TestFeedPropertyNoByteLossAcrossChunkings/seed/01
    session_property_test.go:92: seed 1: 4096 unconsumed bytes left in buffer
(… all 16 seeds failed identically)
```

GREEN (after fix): 16/16 seeds pass; dispatched-frame concatenation equals
the stream exactly; zero unconsumed bytes; 3 frames dispatched.

## Validation (repo gate, README-LLM §Testing)

- `go build ./...` clean
- `go test ./...` all packages ok
- `go test -race ./pkg/session/` ok
- `go test -bench=. -benchmem -run=NONE ./pkg/session/`: Feed benchmarks
  15-21 ns/op, **0 allocs/op** (gate preserved)
- `grep -rEn "^\s*go " pkg/` (non-test): empty — zero-goroutine invariant intact

## Cross-references

- TLA+ model: `spec/Framing.tla` — `Truncating=TRUE` config documents the
  bug, `Truncating=FALSE` proves the fixed machine; the property test is the
  Go mirror of `Framing.Conservation`/`NoSilentLoss`.
- rAthena adherence: `spec/RATHENA_VERIFICATION.md` F3.
- Coverage map: `/workspace/tla_plus/README.md` (F3 marked FIXED; note: this
  is a Go memory-model fix — rAthena's own buffering never had this shape).
