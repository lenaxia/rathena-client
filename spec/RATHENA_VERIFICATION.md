# rAthena Adherence Verification for TLA+ Models

**Date:** 2026-12-22
**rAthena:** upstream `master`, shallow clone at `/workspace/rathena`
**Scope:** every assumption the TLA+ models in `spec/` encode, checked directly
against rAthena source. All citations are `rathena <file>:<line>` on this clone.

Method: every row below was verified by reading the cited source lines in the
clone (grep/sed extracts captured in worklog 0098). Nothing is cited from
memory; line numbers are from the cloned master checkout.

---

## Result summary

| Verdict | Count | Meaning |
|---|---|---|
| V1–V27 | 27 | Claim verified — models encode rathena behavior exactly |
| F1–F3  | 3   | Discrepancy found — rathena truth ≠ rathena-client behavior |
| A1     | 1   | Prior assumption now *verified safe* (paging order) |
| A2     | 1   | Prior assumption now *verified FALSE* (ban-then-close) |

---

## V. Verified claims (models adhere to rAthena)

### Obfuscation (`spec/ObfuscationKeys.tla`)

| # | Claim encoded in model | rAthena evidence |
|---|---|---|
| V1 | First C→S packet (connection attempt) is XORed with `((k0·k1+k2) >> 16) & 0x7FFF` | `src/map/clif.cpp:25721` — `cmd = (cmd ^ ((((clif_cryptKey[0] * clif_cryptKey[1]) + clif_cryptKey[2]) >> 16) & 0x7FFF));` |
| V2 | Session rolling key initialized to `(((k0·k1+k2) mod 2^32)·k1+k2) mod 2^32` when the map session is created on `CZ_ENTER` | `src/map/clif.cpp:10724` (in `clif_parse_WantToConnection`) |
| V3 | Subsequent packets XORed with `(cryptKey >> 16) & 0x7FFF`; key advances via `cryptKey = (cryptKey·k1+k2) mod 2^32` **only after a packet that passed all validity checks** | `src/map/clif.cpp:25715` (decrypt), `25783` (update, inside post-validation path) |
| V4 | Obfuscation applies to the map-server C→S direction only | cryptKey/obfuscation logic exists only in `src/map/clif.cpp`; `grep -rn OBFUSC src/login src/char` → empty |
| V5 | Key sequence is: `key(1)=(step1>>16)&0x7FFF`, `key(n)=((S(n))>>16)&0x7FFF` with `S(2)=step1·k1+k2`, `S(n+1)=S(n)·k1+k2`, all mod 2^32, `step1=k0·k1+k2` | Composition of V1–V3; matches `map.go:88-111` bit-for-bit |

### Framing (`spec/Framing.tla`)

| # | Claim encoded in model | rAthena evidence |
|---|---|---|
| V6 | Packet ID is the first 2 bytes (LE) | `src/map/clif.cpp:25706` — `cmd = RFIFOW(fd, 0);` |
| V7 | Table length `-1` → variable: read total length from bytes `[2:4]`; wait if fewer than 4 bytes buffered | `src/map/clif.cpp:25751-25756` |
| V8 | Variable length invalid if `< 4` → session killed | `src/map/clif.cpp:25757-25764` (`packet_len < 4 || packet_len > 32768` → `set_eof`) |
| V9 | Server caps variable length at **32768** — the client library accepts up to 65535 (asymmetry, see F2) | same line as V8 |
| V10 | Unknown ID (`packet_db[cmd].len == 0`) → server-side disconnect; on the *client* the matching policy is buffer-clear (OpenKore semantics, `session.go:263-285`) | `src/map/clif.cpp:25725-25747` |
| V11 | Server keeps buffering when an incomplete frame arrives; dispatches exactly `packet_len` bytes once available | `src/map/clif.cpp:25766-25775` |
| V12 | Lengths are hardcoded integer literals in `clif_packetdb.hpp` (root cause of the `lengths_map_overrides.go` drift risk) | `src/map/clif_packetdb.hpp:101` — `packet(0x00fd,27);` (stale: real struct is 30 B) |
| V13 | Bit layouts of WBUFPOS/RBUFPOS/WBUFPOS2/RBUFPOS2 are exactly `pkg/packing` | `src/map/clif.cpp:173-249` |

### Login phase (`spec/ConnectionFSM.tla`, Login part)

| # | Claim | rAthena evidence |
|---|---|---|
| V14 | `CA_LOGIN` = 0x64, 55 B (2+4+24+24+1; `NAME_LENGTH = 23+1`) | `src/common/packets.hpp:119-126`; `src/common/mmo.hpp:154` |
| V15 | `AC_ACCEPT_LOGIN` = 0x69 (pv < 20170315) / 0x0AC4 (pv ≥); header 47 B (+17 B token = 64 B; `WEB_AUTH_TOKEN_LENGTH = 16+1`); sub-entry 32 B (+128 B unknown = 160 B) | `src/common/packets.hpp:185-232`; `src/common/mmo.hpp:121` |
| V16 | Accept-login field order: `login_id1, AID, login_id2, last_ip, last_login[26], sex` — matches `parseLoginAccept` offsets `[4:8],[8:12],[12:16],[46]` | `src/common/packets.hpp:198-231`; `pkg/session/fsm_parse.go:63-66` |
| V17 | Char-server list `ip` is `htonl`'d (big-endian on wire); `port` is LE | `src/login/loginclif.cpp:137-138` |
| V18 | `AC_REFUSE_LOGIN` = 0x6A (23 B, `uint8 error + char[20]`) for pv < 20120000; 0x83E (26 B, `uint32 error + char[20]`) after | `src/common/packets.hpp:236-249` |
| V19 | `SC_NOTIFY_BAN` = 0x81, 3 B, sent by login, char, and map servers | `src/common/packets.hpp:323-327`; `src/login/loginclif.cpp:32-37`; `src/char/char_clif.cpp:513-520` |

### Char phase (`spec/ConnectionFSM.tla`, Char part)

| # | Claim | rAthena evidence |
|---|---|---|
| V20 | `CH_ENTER` = 0x65, **17 B**, parsed with offsets AID@2, login_id1@6, login_id2@10, sex@16 | `src/char/char_clif.cpp:821-836` (`chclif_parse_reqtoconnect`: `RFIFOREST(fd) < 17` gate) |
| V21 | Server echoes the raw 4-byte AID **immediately** after processing 0x65, before any framed packet | `src/char/char_clif.cpp:849-853` (`WFIFOL(fd,0) = account_id; WFIFOSET(fd,4)`) |
| V22 | pv ≥ 20130000 char-list burst order: `0x82D` → `0x6B` → `0x9A0`; pv < 20130000: `0x6B` only | `src/char/char_clif.cpp:477-486` (`chclif_mmo_char_send`) |
| V23 | `HC_ACCEPT_ENTER2` = 0x82D; `HC_ACCEPT_ENTER` = 0x6B; `HC_CHARLIST_NOTIFY` = 0x9A0 with `total = max(char_slots/3, 1)` | `src/common/packets.hpp:530, 263, 636`; `src/char/char_clif.cpp:393-400` |
| V24 | `HC_ACK_CHARINFO_PER_PAGE` (0x99D) pages are **strictly request-driven**: the only call site of `chclif_mmo_send099d` is `chclif_parse_req_charlist` (one page per 0x9A1) | `src/char/char_clif.cpp:893-898` (call-site grep: line 896 only) |
| V25 | Gravity quirk: when a page carries exactly 3 characters, the page is sent **twice** (second copy header-only) | `src/char/char_clif.cpp:468-474` |
| V26 | `CH_CHARLIST_REQ` = 0x9A1, 2 B; `CH_SELECT_CHAR` = 0x66, 3 B | `src/common/packets.hpp:641, 128-132` |
| V27 | `HC_REFUSE_ENTER` = 0x6C, 3 B | `src/char/char_clif.cpp:1586-1592` |
| V28 | 0x99D gains ID **0xB72** at `MAIN ≥ 20201007 ∥ RE ≥ 20211103` (handled: `lengths_char.go:92`, `receive_dispatch.go:419`) | `src/common/packets.hpp:608-626` |

### Map phase (`spec/ConnectionFSM.tla`, Map part)

| # | Claim | rAthena evidence |
|---|---|---|
| V29 | `CZ_ENTER` = 0x0436: 19 B (sex@18) normally; 23 B (sex@22) iff `PACKETVER_RE_NUM ≥ 20211103 ∥ PACKETVER_MAIN_NUM ≥ 20220330` | `src/map/clif_shuffle.hpp:4744-4747` |
| V30 | Map server sends `ZC_AID` 0x283 (6 B) immediately on 0x0436 (pv ≥ 20070521); raw 4-byte AID before that | `src/map/clif.cpp:10729-10740` |
| V31 | `ZC_ACCEPT_ENTER`: 0x73 (11 B) < 20080102; 0x2EB (13 B) for < 20141022 ∨ ≥ 20160330; 0x0A18 (14 B) otherwise — exactly `zcAcceptEnterID` | `src/map/packets.hpp:550-582` |
| V32 | `ZC_REFUSE_ENTER` = 0x74, 3 B | `src/map/packets.hpp:585-590` |
| V33 | `CZ_NOTIFY_ACTORINIT` = 0x7D, 2 B; `CZ_REQUEST_TIME` = 0x7E / 0x360, 6 B | `src/map/clif_packetdb.hpp:32-33`; `src/map/clif_shuffle.hpp:4730`; `src/map/clif.cpp:11199-11200` |
| V34 | ZC_ACCEPT_ENTER is sent by `clif_authok` — i.e. after the async chrif auth round-trip, so 0x283 always precedes it | `src/map/clif.cpp:750-757` |

### Server-side races (documentation, not modeled)

| # | Claim | rAthena evidence |
|---|---|---|
| V35 | `connect_new` cleared in `clif_parse_LoadEndAck` early-return path (the race the `MapLoadDelay` knob works around) | `src/map/clif.cpp:10754-10756` region |

---

## F. Discrepancies (rathena truth ≠ rathena-client)

### F1 — HC_NOTIFY_ZONESVR legacy ID is 0x71, not 0x0081 (**action item**)

rAthena master, `src/common/packets.hpp:313-320`:

```cpp
#else
struct PACKET_HC_NOTIFY_ZONESVR{ int16 packetType; uint32 CID;
    char mapname[MAP_NAME_LENGTH_EXT]; uint32 ip; uint16 port; }
DEFINE_PACKET_HEADER(HC_NOTIFY_ZONESVR, 0x71);   // pv < 20170315
#endif
```

The client FSM instead registers `0x0081` as legacy ZONESVR and forces
`lengths[0x0081] = 28` (`fsm.go:527-529`, handler `fsm.go:545-578`), with HLD §4/§20
documenting a size-based "disambiguation" against `SC_NOTIFY_BAN`. Verified consequences:

1. **Handshake hang on legacy packetvers:** against rathena master at pv < 20170315 the
   FSM never matches the ZONESVR ID (0x71) → stuck until `StepTimeout`. Unaffected at
   pv ≥ 20170315 (0x0AC5, verified at `packets.hpp:303-311`).
2. **BAN misframing:** with `lengths[0x0081] = 28`, a genuine 3-byte `SC_NOTIFY_BAN`
   followed by any further packet is framed as 28 bytes — the comment at `fsm.go:523-526`
   justifies this with *"SC_NOTIFY_BAN is always followed by connection close"*. Verified
   FALSE on master: after `chclif_send_auth_result(...)` the parse functions `return 1`
   and the dispatch loop **continues** (`char_clif.cpp:1706-1749` — `if (next == 0)
   return 0;` only aborts on incomplete frames; no `set_eof` follows the
   `chclif_send_auth_result` call sites at lines 1019/1070/1156/1173/1185).
3. **The collision is self-inflicted:** with the correct IDs (ZONESVR=0x71, BAN=0x81)
   there is no shared ID at all and the entire §20 disambiguation is unnecessary.

**Model treatment:** `ConnectionFSM.tla` takes `LegacyZonesvrId` as a constant. The
`ConnectionFSM_Legacy.cfg` run uses the rathena-correct `0x0071`; the
`ConnectionFSM_GoLegacyBug.cfg` run uses `0x0081` and TLC demonstrates the hang
(liveness violation). Fix for the Go code is filed in worklog 0098.

### F2 — Variable-length cap asymmetry (benign)

Server rejects embedded length > 32768 (`clif.cpp:25757-25764`); the Go client accepts
up to 65535 (`session.go:258`, embedded length read as uint16). The client would frame a
frame the server would never send. Benign for correctness against rathena; noted for the
record. Not modeled (the model's VarLen constant sits below both bounds).

### F3 — Go-internal framing truncation (proven 2026-12-22, prior session)

`session.go:244` (`append` reallocates `recvBuf` beyond `cap(buf)`) + `session.go:316`
(`copy(c.buf, c.recvBuf)` keeps first `len(buf)` bytes) silently drops buffered bytes
whenever the unconsumed tail exceeds the initial buffer capacity (login/char: 4096).
Reproduced empirically (worklog 0098). `Framing.tla` models both behaviors via the
`Truncating` constant: `FALSE` proves byte conservation of the intended machine;
`TRUE` yields the TLC counterexample that documents the bug. This is a Go memory-model
artifact, not a protocol deviation — rAthena's own buffering (session/socket layer) does
not have this shape.

---

## A. Prior assumptions — resolution

| Assumption | Origin | Resolution |
|---|---|---|
| A1: "0x09A0 notify always precedes pages" (the FSM could hang if pages arrived first) | `fsm.go:690-700` gating | **Verified safe** — pages are strictly request-driven (V24); rathena never sends 0x99D unsolicited. The Go gating (`got09A0 ∧ pagesRecv ≥ charsExpected`) is consistent. |
| A2: "SC_NOTIFY_BAN is always followed by connection close" | `fsm.go:523-526` | **Verified FALSE** on master (see F1.2). Moot after the F1 fix (distinct IDs 0x71 vs 0x81), but the current Go code relies on it on the legacy path. |

---

## How the models map to this evidence

| Model | Encodes | Verified by |
|---|---|---|
| `spec/Framing.tla` | V6–V13 + F3 (both variants) | TLC runs `Framing_Correct.cfg` (invariants hold), `Framing_BugDemo.cfg` (counterexample = F3) |
| `spec/ObfuscationKeys.tla` | V1–V5 | TLC runs `ObfuscationKeys_Correct.cfg` (alignment holds), `ObfuscationKeys_CurrentGo.cfg` (counterexample = Send-failure key desync) |
| `spec/ConnectionFSM.tla` | V14–V34, A1, F1 | TLC runs `ConnectionFSM_Modern.cfg`, `ConnectionFSM_Legacy.cfg` (liveness + safety hold), `ConnectionFSM_GoLegacyBug.cfg` (liveness violation = F1.1) |
