# 0098 — 2026-12-22 — TLA+ models built; rAthena adherence verified

## Scope

1. Clone rathena (upstream master, shallow) and verify every assumption the
   TLA+ models encode against its source (per README-LLM rule 12: show the
   source, cite file:line).
2. Build the three TLA+ modules + configs and model-check them with TLC.

## rAthena verification

- Clone: `git clone --depth 1 https://github.com/rathena/rathena.git /workspace/rathena`
- Full evidence table: `spec/RATHENA_VERIFICATION.md` (V1–V35 verified,
  F1–F3 findings, A1–A2 assumption resolutions). Key extracts captured below.

### Verified (highlights)

- Obfuscation: first key `(k0·k1+k2)>>16 & 0x7FFF` (clif.cpp:25721), session
  key init `((k0·k1+k2)·k1+k2) mod 2^32` at WantToConnection (clif.cpp:10724),
  decrypt `(key>>16)&0x7FFF` + advance `key·k1+k2 mod 2^32` only after a valid
  packet (clif.cpp:25715, 25783). Matches `map.go:88-111` exactly.
- Framing: `-1` → embedded length at [2:4], invalid if `<4 || >32768` →
  disconnect (clif.cpp:25751-25764); unknown ID → disconnect (25725-25747).
- WBUFPOS/WBUFPOS2 bit layouts byte-identical to `pkg/packing`
  (clif.cpp:173-249).
- Login: CA_LOGIN 0x64=55B (NAME_LENGTH=24, mmo.hpp:154); AC_ACCEPT_LOGIN
  0x69/0x0AC4 split at 20170315, headers 47/64 (token 17, mmo.hpp:121),
  sub-entries 32/160; ip big-endian via htonl (loginclif.cpp:137);
  AC_REFUSE_LOGIN 0x6A=23B/0x83E=26B; SC_NOTIFY_BAN 0x81=3B.
- Char: CH_ENTER 0x65=17B with offsets 2/6/10/16 (char_clif.cpp:821-836);
  raw 4-byte AID echo immediately after (849-853); burst order
  0x82D→0x6B→0x9A0 for pv≥2013 (477-486); pages strictly per-request —
  the only call site of `chclif_mmo_send099d` is the 0x9A1 handler (893-898);
  count==3 double-page quirk (468-474); CH_SELECT_CHAR 0x66=3B;
  HC_REFUSE_ENTER 0x6C=3B; 0x99D→0xB72 at MAIN≥20201007∥RE≥20211103.
- Map: CZ_ENTER 0x0436 19B/23B per RE≥20211103∥MAIN≥20220330
  (clif_shuffle.hpp:4744-4747); ZC_AID 0x283 immediate (clif.cpp:10729-10740);
  ZC_ACCEPT_ENTER 0x73/0x2EB/0x0A18 boundaries match `zcAcceptEnterID`
  (map/packets.hpp:550-582); 0x7D=2B, tick 0x7E/0x360=6B
  (clif_packetdb.hpp:32-33, clif_shuffle.hpp:4730).
- `packet(0x00fd,27)` stale literal confirmed (clif_packetdb.hpp:101) —
  validates `lengths_map_overrides.go`.

### Findings

- **F1**: rathena defines legacy HC_NOTIFY_ZONESVR = **0x71**
  (common/packets.hpp:320); the FSM listens on 0x0081 and forces
  `lengths[0x0081]=28` (fsm.go:527-529). Also: the "SC_NOTIFY_BAN is always
  followed by connection close" assumption (fsm.go:523-526) is FALSE on
  master — the char dispatch loop continues after `chclif_send_auth_result`
  (char_clif.cpp:1706-1749). Consequences documented in
  RATHENA_VERIFICATION.md; the TLA+ model reproduces the hang.
- **F2**: server rejects variable length >32768; client accepts ≤65535
  (benign asymmetry).
- **F3**: Go-internal `feed()` truncation (proven empirically in the prior
  session, now also a TLC counterexample).
- **A1 resolved**: paging-order hazard unreachable — pages are strictly
  request-driven in rAthena.
- **A2 resolved**: ban-then-close assumption contradicted (see F1).

## TLA+ modules and TLC runs

Files (all in `spec/`): Framing.tla, ObfuscationKeys.tla, ConnectionFSM.tla,
7 cfg files, README.md, RATHENA_VERIFICATION.md.

Tooling: tla2tools.jar (2026.12.16 build), CommunityModules-deps.jar for
`-dumpTrace`/`-loadTrace` (trace pipeline documented in spec/README.md).

| Config | Expected | Actual | States | Runtime |
|---|---|---|---|---|
| Framing_Correct | clean | clean | 18,735 | 1.2 s |
| Framing_BugDemo (Truncating=TRUE) | NoSilentLoss violated | violated ✓ | 602 | 0.8 s |
| ObfuscationKeys_Correct (RollbackOnFail=TRUE) | clean | clean | 31 | 0.6 s |
| ObfuscationKeys_CurrentGo (FALSE) | Alignment violated | violated ✓ | 5 | 0.6 s |
| ConnectionFSM_Modern | clean + liveness | clean | 4,610 | 1.2 s |
| ConnectionFSM_Legacy (0x71 correct) | clean + liveness | clean | 258 | 0.8 s |
| ConnectionFSM_GoLegacyBug (0x0081) | EventuallySettled violated | violated ✓ | 378 | 0.8 s |

The three "violated" runs are intentional counterexamples that document F3,
the Send-failure desync, and F1 respectively.

Note: TLC arithmetic is 32-bit int, so ObfuscationKeys models the identical
LCG structure at word width 2^16; exact 32-bit keys remain anchored by Go
round-trip tests (session_test.go:259-299). Documented in spec/README.md.

## Cross-session coordination (goKore rebuild blueprint)

- Specs written Go-neutral (R1); named invariants with English meanings (R2);
  runtimes recorded (all < 2 s); trace dump/load pipeline documented (R2).
- Coverage map delivered at `/workspace/tla_plus/README.md` (R3) including
  unmodeled list, SemanticAction vocabulary mapping (R4), R5 extension
  targets (Arbiter, PlanStep, socialfsm, FleetSubmitter — not started),
  open questions for owner (R6).

## Discrepancies / open items

1. F1, F3, and the Send-failure desync are unfixed Go bugs — filed as open
   questions for the owner in /workspace/tla_plus/README.md §6.
2. `validation/tlc_check.sh` not yet added to CI (needs pinned jar URLs +
   renovate entry); spec/README.md documents the exact commands.
3. The trace-adapter script (Go TraceEvent JSON → TLC trace syntax) is the
   remaining gap in the conformance pipeline.

## Commands

- rathena verification: `grep`/`sed` extracts — all cited in
  spec/RATHENA_VERIFICATION.md with file:line.
- TLC: `java -jar tla2tools.jar -deadlock -config <cfg>.cfg <mod>.tla` per
  config (see table above); logs preserved in /tmp/opencode/tla/*.log.
- `go build ./... && go test ./...` re-run clean after spec additions
  (specs are non-Go artifacts; no code changes in this session).
