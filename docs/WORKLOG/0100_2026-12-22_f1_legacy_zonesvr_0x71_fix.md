# 0100 — 2026-12-22 — F1: legacy HC_NOTIFY_ZONESVR is 0x0071, not 0x0081 (fixed)

## Summary

The FSM's legacy char path (PACKETVER < 20170315) listened for
HC_NOTIFY_ZONESVR on packet ID 0x0081, forcing `lengths[0x0081] = 28` and
documenting a size-based "disambiguation" against SC_NOTIFY_BAN. Verified
against rAthena master and the historical client-side packet table: the
legacy zonesvr ID is **0x0071**; 0x0081 is exclusively SC_NOTIFY_BAN (3
bytes). Fixed test-first; the "0x0081 dual-role disambiguation" never
existed in the protocol.

## Evidence trail (work order Task 3)

1. **Server side (current master, clone):**
   `common/packets.hpp:313-320` — `DEFINE_PACKET_HEADER(HC_NOTIFY_ZONESVR, 0x71)`
   for pv < 20170315 (0x0AC5 for ≥); `:323-327` — `SC_NOTIFY_BAN = 0x81`.
   The char server sends `HEADER_HC_NOTIFY_ZONESVR` (char_clif.cpp:905).
2. **Client side (historical):** rathena master no longer ships
   `db/packet_db.txt` (removed after commit f0ab8d2, 2017-07-15; verified
   via `git ls-tree HEAD` — no packet_db file in the tree). Fetched the
   cumulative client table at snapshot `ccebc42` (2014-11-09):
   - `0x0071,28` — zonesvr, ID 0x0071, 28 bytes
   - `0x0081,3` — SC_NOTIFY_BAN, ID 0x0081, 3 bytes
   - Each ID occurs **exactly once** across all client versions — 0x0081 was
     never 28 bytes at any PACKETVER.
   - Corroboration: the same table block lists `0x0064,55`, `0x0065,17`,
     `0x0069,-1`, `0x006a,23`, `0x006c,3`, `0x0073,11`, `0x0074,3`,
     `0x007d,2`, `0x007e,6` — all matching the library's other lengths,
     isolating 0x0081-as-28 as the single anomaly.
3. **In-repo provenance:** the 0x0081 claim entered at the initial import
   (be7436d, 2026-03-09) and was repeated in worklog 0080 with no
   independent grounding. No packet_db or older-rathena citation exists
   anywhere in the repo history for the 0x0081 ID.
4. **"BAN followed by close" assumption:** contradicted on master — the char
   dispatch loop continues after `chclif_send_auth_result`
   (char_clif.cpp:1706-1749); no `set_eof` follows the call sites
   (1019/1070/1156/1173/1185).

## Fix (pkg/session/fsm.go)

- Removed `charSess.core.lengths[0x0081] = 28` (the generated table's
  correct `t[0x0081] = 3` now applies — lengths_char.go:18).
- Added `charSess.core.lengths[0x0071] = 28` for pv < 20170315 (0x0071 has
  no generated entry).
- Split the dual-role handler: `0x0081` → SC_NOTIFY_BAN only; new
  `0x0071` → HC_NOTIFY_ZONESVR extraction (CID/mapname/ip/port, identical
  field logic to 0x0AC5 minus domain). 0x0AC5 path unchanged.
- HLD §4 (state machine + sequence table) corrected with citations per the
  authority-chain rule (rAthena > DB > HLD > code).

## TDD evidence

Tests updated to rAthena-faithful behavior (the old mocks reproduced the
bug — the "golden tests written from the same wrong source" trap README-LLM
Layer 3 warns about):

- `buildHCNotifyZonesvrPre` / `...PreWithMap`: packet ID → 0x0071.
- New `TestConnect_ServerNotifyBan_CharConnection`: 3-byte 0x0081 ban
  coalesced with the 0x006B char list in one segment, followed by
  CH_SELECT_CHAR (the dispatch loop continues after a ban).

RED (fix stashed):
```
fsm_test.go:644: Connect error = fsm: char feed: EOF, want ban notify error
fsm_test.go:647: OnServerNotify was not called
--- FAIL: TestConnect_ServerNotifyBan_CharConnection
--- FAIL: TestConnect_FullFlow_Pre20170315   (char feed: EOF)
--- FAIL: TestConnect_OnCharList             (char feed: EOF)
```
GREEN (fix applied): all pass; `TestConnect_ServerNotifyBan_CharConnection`
stable across 30 iterations (initial flake was a mock-goroutine
`t.Fatal` racing FSM completion — drain made best-effort).

## Validation

- `go build ./...` clean; `go test ./...` all 10 packages ok
- `go test -race -count=2 ./pkg/session/` ok
- Feed benchmarks 0 allocs/op preserved (5/5)
- Zero-goroutine invariant: empty

## Impact

goKore targets PACKETVER 20200902 (0x0AC5 path) — unaffected before and
after. This repairs legacy-path correctness only. The TLC model
`ConnectionFSM_GoLegacyBug.cfg` (0x0081 liveness-violation counterexample)
now documents the pre-fix behavior; the modern/legacy clean runs match the
post-fix client.
