# TLA+ Specifications — rathena-client

**Ground truth:** `spec/RATHENA_VERIFICATION.md` (27 verified claims V1–V27,
3 findings F1–F3, assumption resolutions — every model constant and guard
traces to a rAthena file:line on the cloned master).

**Neutrality (goKore rebuild blueprint R1):** the specs model rathena-client
as an abstract state machine — bytes in / frames out, packet-label FSM
transitions, key sequences. No goroutines, callbacks, channels, or GC
assumptions. Both the Go implementation today and a Phase-3 Rust port are
conformance-testable against the same modules without editing them. The one
implementation-specific artifact is the `Truncating = TRUE` variant of
`Framing.tla`, which exists solely to document the proven Go buffer bug (F3);
it is NOT part of the neutral conformance surface (the neutral machine is
`Truncating = FALSE`).

---

## Modules

| Module | Models | rAthena anchor |
|---|---|---|
| `Framing.tla` | `sessionCore.feed()` — length-table framing, variable-length, unknown-ID policy, fault latch, buffer | `clif.cpp:25706-25775` (V6–V13) |
| `ObfuscationKeys.tla` | C→S packet-ID XOR obfuscation rolling key, client/server key alignment | `clif.cpp:10724, 25715-25783` (V1–V5) |
| `ConnectionFSM.tla` | login→char→map auth sequencer with a faithful rAthena server model | `packets.hpp`, `char_clif.cpp`, `loginclif.cpp`, `clif.cpp` (V14–V35) |

## Invariants and liveness — named properties (blueprint R2)

### Framing.tla

| Name | Meaning |
|---|---|
| `Conservation` | every delivered byte is dispatched exactly once, still buffered, or explicitly discarded — never duplicated, reordered, or silently lost |
| `BufIsSrcSlice` | the receive buffer is always a contiguous window of the delivered stream (no reordering/duplication) |
| `NoSilentLoss` | the machine never drops buffered bytes (violated by the Go-as-written `Truncating=TRUE` variant — the F3 counterexample) |
| `NoEventsAfterFault` | after the session faults, `Feed()` emits no further events — silent no-op (blueprint: "no event emitted after session close") |
| `TypeOK` | every byte-prefix of the stream leaves the machine in a fully-defined state (blueprint: "every Feed byte-prefix leaves the FSM in a defined state") |

### ObfuscationKeys.tla

| Name | Meaning |
|---|---|
| `Alignment` | every packet the server received was encrypted with exactly the key the server expects at its position — the server decrypts everything it receives (blueprint: "send ordering per connection is preserved through encode+obfuscation") |
| `RecvPrefix` | the server never receives a packet that was not sent |
| `ClientTrace` | (reference) the client's applied-key sequence equals the verified LCG sequence `key(1)=FirstKey`, `key(n)=(S(n)>>16)&0x7FFF` — holds iff no write failure occurred |

### ConnectionFSM.tla

| Name | Meaning |
|---|---|
| `NoSendBeforePrereq` | no packet is sent before its prerequisite was received: CH_ENTER after accept-login, char-list requests after 0x9A0, CH_SELECT_CHAR after a complete list, 0x7D after ZC_ACCEPT_ENTER (blueprint: "no send before Ready", per-prerequisite form) |
| `TokensForwarded` | the tokens extracted from AC_ACCEPT_LOGIN are exactly those written into CH_ENTER and CZ_ENTER |
| `ServerOrderChar` | the server's char-list burst order (0x82D→0x6B→0x9A0) and request-driven paging hold (pages never exceed requests) |
| `ReadyWellFormed` | `OnReady` fires only through the verified map-entry sequence (CZ_ENTER → ZC_AID → ZC_ACCEPT_ENTER → 0x7D+tick) |
| `PagingWellFormed` | char-list completion implies the notify was seen and pages ≥ expected |
| `EventuallySettled` | under fair server behavior the handshake always reaches Ready or Failed (liveness; violated by the Go-legacy `0x0081` mismatch — the F1 counterexample) |

Duplicate-handler registration ("detected/impossible") is a static data
invariant, not a behavior: it is enforced by
`internal/codegen/semantics/crossvalidate_test.go:289`
(`TestSemanticDB_NoDuplicatePacketIDs`) and is listed as such in the coverage
map rather than modeled.

## Running (CI-sized — blueprint R2)

```
cd spec
java -jar tla2tools.jar -deadlock -config <CFG>.cfg <MODULE>.tla
```

`-deadlock` is required for `Framing`/`ConnectionFSM`: the bounded
environment reaches legitimate terminal states (stream exhausted / Ready /
Failed).

| Config | Expected outcome | Distinct states | Observed runtime |
|---|---|---|---|
| `Framing_Correct` | no error | 18,735 | ~1.2 s |
| `Framing_BugDemo` | `NoSilentLoss` violated (F3 counterexample) | 602 | ~0.8 s |
| `ObfuscationKeys_Correct` | no error | 31 | ~0.6 s |
| `ObfuscationKeys_CurrentGo` | `Alignment` violated (Send-failure desync) | 5 | ~0.6 s |
| `ConnectionFSM_Modern` | no error (safety + liveness) | 4,610 | ~1.2 s |
| `ConnectionFSM_Legacy` | no error | 258 | ~0.8 s |
| `ConnectionFSM_GoLegacyBug` | `EventuallySettled` violated (F1 hang) | 378 | ~0.8 s |

All seven total < 8 s single-worker — safe for CI on every PR.

### Trace pipeline (golden conformance traces)

```
# dump a positive behavior trace (simulation mode)
java -cp tla2tools.jar:CommunityModules-deps.jar tlc2.TLC \
    -deadlock -simulate -depth 25 \
    -dumpTrace tla traces/fsm_trace.tla \
    -config ConnectionFSM_Modern.cfg ConnectionFSM.tla

# check the spec ADMITS a trace (conformance — e.g. a trace captured from
# the implementation via SetTraceFunc and converted to the same format)
java -cp tla2tools.jar:CommunityModules-deps.jar tlc2.TLC \
    -deadlock -loadTrace tla traces/impl_trace.tla \
    -config ConnectionFSM_Modern.cfg ConnectionFSM.tla
```

`-dumpTrace` / `-loadTrace` require CommunityModules on the classpath.
The implementation side already emits the needed events via
`SetTraceFunc` (`WireInbound`/`WireOutbound`/`SemanticIn`/`SemanticOut`,
`session.go:21-73`) and the scripted-server fixtures
(`fsm_scriptedserver_test.go`, RATF format) replay deterministic auth
sequences — the trace bridge between Go tests and TLC needs only a
format-adapter script (listed as a follow-up in the coverage map).

## Modeling notes (honesty box)

- **TLC arithmetic is 32-bit int.** `ObfuscationKeys.tla` therefore models
  the LCG at word size 2^16 with the *identical operator structure*
  (middle-bits key extraction, `S' = S·k1 + k2 mod word`). The proven
  properties (recurrence shape, alignment under write failures) are
  word-width-invariant; exact 32-bit key values are anchored by the Go
  round-trip tests (`session_test.go:259-299`) against `clif_obfuscation.hpp`.
- **TCP is lossless in-order** in `ConnectionFSM.tla` (server actions are
  message deliveries) — the HLD's stated network assumption. Reconnection /
  backoff is out of scope (single-connection behaviors); the Go state reset
  on re-`Connect` (`fsm.go:311-317`) is unmodeled and listed in the coverage
  map.
- `MapLoadDelay` is modeled as a nondeterministic stutter before
  `SendLoadEndAck` (weak fairness forces it eventually), matching its role
  as a tunable policy knob, not logic.
- `ConnectionFSM.tla` models the client per rathena truth (legacy
  HC_NOTIFY_ZONESVR = 0x71). The Go implementation currently listens on
  0x0081 (finding F1) — the `ConnectionFSM_GoLegacyBug.cfg` run demonstrates
  the resulting hang. The Go fix is filed in worklog 0098.

## Vocabulary alignment (blueprint R4)

Auth-phase sends in the model map to the generated SemanticAction enum
(`pkg/session/actions.go`) as:

| Model packet | SemanticAction constant |
|---|---|
| CA_LOGIN 0x64 | `ActionMasterLogin` (174) |
| AC_ACCEPT_LOGIN 0x69/0x0AC4 | `ActionAcAcceptLogin` (1) |
| AC_REFUSE_LOGIN 0x6A/0x83E | `ActionAcRefuseLogin` (3) + `ActionLoginError` (167) |
| CH_ENTER 0x65 | `ActionGameLogin` (152) |
| CH_SELECT_CHAR 0x66 | `ActionSelectCharacter` (220) |
| CZ_ENTER 0x0436 | `ActionMapLogin` (172) |
| CZ_NOTIFY_ACTORINIT 0x7D | `ActionMapLoaded` (171) |
| ZC_ACCEPT_ENTER / ZC_AID / pages | `ActionActorExists` (9) family — receive-side examples |

The steady-state gameplay vocabulary (450 constants) is not behavioral in
these specs — it is a static dispatch table (see coverage map).
