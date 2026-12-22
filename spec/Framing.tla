--------------------------- MODULE Framing ---------------------------
(***************************************************************************)
(* rathena-client pkg/session sessionCore.feed() — the framing machine.    *)
(*                                                                         *)
(* Models the client-side tokenizer at the protocol level verified against *)
(* rAthena:                                                                *)
(*   - packet ID = first 2 bytes; length table lookup        [V6]          *)
(*   - table entry -1 = variable: total length at bytes [2:4] [V7]         *)
(*   - variable length < 4 = stream fault                  [V8]            *)
(*   - unknown ID (entry 0) = discard the entire remainder  [V10]          *)
(*   - incomplete frame = keep buffering                    [V11]          *)
(*                                                                         *)
(* The TCP stream is modeled as an unbounded byte sequence the environment *)
(* appends to in whole "segments" (well-formed packets or junk), delivered *)
(* to Feed() in nondeterministic chunks of 1..MaxChunk bytes. Arbitrary    *)
(* chunking is exactly what unit tests under-sample and TLC explores.      *)
(*                                                                         *)
(* TRUNCATING = FALSE : intended/fixed machine. Byte conservation holds.   *)
(* TRUNCATING = TRUE  : the Go implementation as written (append may       *)
(*   reallocate recvBuf past cap(buf); copy-to-front keeps the first       *)
(*   Capacity bytes). Invariant NoSilentLoss is then violated — TLC's      *)
(*   counterexample is the truncation bug proven empirically (F3 in       *)
(*   RATHENA_VERIFICATION.md, session.go:244 + session.go:316).            *)
(*                                                                         *)
(* Alphabet note: IDs are single bytes here (high byte always 0); this     *)
(* shrinks the state space without changing the framing logic, which only  *)
(* ever compares the looked-up table entry.                                *)
(***************************************************************************)
EXTENDS Naturals, Sequences

CONSTANTS
    Capacity,      \* backing-array size (Go: 4096 login/char, 65536 map)
    MaxStream,     \* total bytes the environment ever delivers
    MaxChunk,      \* max bytes per TCP read
    LenFixedA,     \* length-table entry for ID 1 (fixed-size packet)
    Truncating     \* FALSE = fixed machine, TRUE = Go as written

Segments == {
    <<1, 0, 2, 2, 2>>,      \* ID 1, fixed-size (LenFixedA = 5)
    <<2, 0, 6, 0, 9, 9>>,   \* ID 2, variable, announced total 6
    <<2, 0, 3, 0>>,         \* ID 2, variable, announced total 3 -> fault
    <<3, 0, 7>>,            \* ID 3, unknown -> buffer clear
    <<9>>                   \* junk byte
}

\* Extraction result record fields:
\*   stop  - the framing loop halted (unknown ID cleared the buffer, or
\*           an incomplete frame / too-few-bytes wait)
\*   buf   - remaining unconsumed bytes
\*   used  - bytes consumed by dispatched frames (prefix of the input)
\*   disc  - bytes discarded by the unknown-ID policy (suffix)
\*   flt   - a variable-length packet announced a total < 4
RECURSIVE Extract(_)
Extract(b) ==
    IF Len(b) < 2
        THEN [stop |-> TRUE,  buf |-> b,      used |-> 0, disc |-> 0,      flt |-> FALSE]
    ELSE IF b[1] = 1
        THEN IF Len(b) < LenFixedA
                 THEN [stop |-> TRUE,  buf |-> b, used |-> 0, disc |-> 0, flt |-> FALSE]
                 ELSE LET r == Extract(SubSeq(b, LenFixedA + 1, Len(b)))
                      IN [stop |-> FALSE, buf |-> r.buf, used |-> LenFixedA + r.used,
                          disc |-> r.disc, flt |-> r.flt]
    ELSE IF b[1] = 2
        THEN IF Len(b) < 4
                 THEN [stop |-> TRUE,  buf |-> b, used |-> 0, disc |-> 0, flt |-> FALSE]
                 ELSE LET L == b[3] + 256 * b[4]
                      IN IF L < 4
                             THEN [stop |-> TRUE, buf |-> b, used |-> 0, disc |-> 0, flt |-> TRUE]
                         ELSE IF Len(b) < L
                             THEN [stop |-> TRUE, buf |-> b, used |-> 0, disc |-> 0, flt |-> FALSE]
                         ELSE LET r == Extract(SubSeq(b, L + 1, Len(b)))
                              IN [stop |-> FALSE, buf |-> r.buf, used |-> L + r.used,
                                  disc |-> r.disc, flt |-> r.flt]
    ELSE
        \* b[1] = 3 : unknown ID. Go clears the ENTIRE remainder and stops
        \* the loop (session.go:263-285) — including bytes already buffered
        \* in front of the unknown ID.
        [stop |-> TRUE, buf |-> <<>>, used |-> 0, disc |-> Len(b), flt |-> FALSE]

Min(a, b) == IF a <= b THEN a ELSE b

\* ---------------------------------------------------------------------------
\* State:
\*   src             the full byte stream the environment has produced
\*   nextIdx         1-based index of the next byte to be delivered to Feed()
\*   buf             session receive buffer (unconsumed bytes)
\*   basePos         index in src of buf's first byte (1-based; after the
\*                   unknown-ID policy the buffer "restarts" at nextIdx)
\*   dispatchedTotal bytes consumed by dispatched frames
\*   discardedTotal  bytes dropped by the unknown-ID policy (+ post-fault
\*                   silent swallows)
\*   truncatedTotal  bytes dropped by the buggy copy-to-front (always 0
\*                   when Truncating = FALSE)
\*   faulted         sticky fault latch (Go: sessionCore.faulted)
VARIABLES src, nextIdx, buf, basePos, dispatchedTotal, discardedTotal,
          truncatedTotal, faulted, dispatchedAtFault

vars == <<src, nextIdx, buf, basePos, dispatchedTotal, discardedTotal,
          truncatedTotal, faulted, dispatchedAtFault>>

Init ==
    /\ src             = <<>>
    /\ nextIdx         = 1
    /\ buf             = <<>>
    /\ basePos         = 0
    /\ dispatchedTotal = 0
    /\ discardedTotal  = 0
    /\ truncatedTotal  = 0
    /\ faulted         = FALSE
    /\ dispatchedAtFault = 0

\* Environment: append one segment to the stream.
AppendSegment ==
    /\ Len(src) < MaxStream
    /\ \E seg \in Segments :
           src' = src \o seg
    /\ UNCHANGED <<nextIdx, buf, basePos, dispatchedTotal, discardedTotal,
                   truncatedTotal, faulted, dispatchedAtFault>>

\* TCP delivers k bytes to Feed(). k is nondeterministic (1..MaxChunk) —
\* this is the nondeterminism that chunk-sensitivity testing must explore.
Deliver(k) ==
    /\ nextIdx <= Len(src)
    /\ k <= Min(MaxChunk, Len(src) - nextIdx + 1)
    /\ IF faulted
       THEN
           (* Go: feed() returns immediately — the bytes never reach the   *)
           (* buffer. Modeled as a silent swallow, keeping conservation.   *)
           /\ nextIdx'        = nextIdx + k
           /\ discardedTotal' = discardedTotal + k
           /\ UNCHANGED <<src, buf, basePos, dispatchedTotal, truncatedTotal,
                          faulted, dispatchedAtFault>>
       ELSE
           LET chunk  == SubSeq(src, nextIdx, nextIdx + k - 1)
               full   == buf \o chunk
               r      == Extract(full)
               truncAmt == IF /\ Truncating
                              /\ Len(r.buf) > Capacity
                           THEN Len(r.buf) - Capacity
                           ELSE 0
               bufAfter == IF truncAmt > 0
                           THEN SubSeq(r.buf, 1, Capacity)
                           ELSE r.buf
           IN
               \* r.flt: variable-length packet announced < 4. Go appends the
               \* data first, then faults — buffer keeps everything, and the
               \* copy-to-front is skipped (early return).
               IF r.flt
               THEN /\ faulted'         = TRUE
                    /\ buf'             = full
                    /\ nextIdx'         = nextIdx + k
                    /\ dispatchedAtFault' = dispatchedTotal
                    /\ UNCHANGED <<src, basePos, dispatchedTotal,
                                   discardedTotal, truncatedTotal>>
               ELSE /\ faulted'         = FALSE
                    /\ buf'             = bufAfter
                    /\ nextIdx'         = nextIdx + k
                    /\ basePos'         = basePos + r.used + r.disc
                    /\ dispatchedTotal' = dispatchedTotal + r.used
                    /\ discardedTotal'  = discardedTotal + r.disc
                    /\ truncatedTotal'  = truncatedTotal + truncAmt
                    /\ dispatchedAtFault' = dispatchedAtFault
                    /\ UNCHANGED <<src>>

Next ==
    \/ AppendSegment
    \/ \E k \in 1..MaxChunk : Deliver(k)

Spec == Init /\ [][Next]_vars

\* ---------------------------------------------------------------------------
\* Invariants

TypeOK ==
    /\ src \in Seq(Nat)
    /\ nextIdx \in Nat
    /\ buf \in Seq(Nat)
    /\ basePos \in Nat
    /\ dispatchedTotal \in Nat
    /\ discardedTotal \in Nat
    /\ truncatedTotal \in Nat
    /\ faulted         \in BOOLEAN
    /\ dispatchedAtFault \in Nat

\* ---------------------------------------------------------------------------
\* Named property (blueprint R2): "no event emitted after session close".
\* Once the framing machine faults (session.go:239-241), Feed() is a silent
\* no-op — no frame is ever dispatched again.
NoEventsAfterFault ==
    faulted => dispatchedTotal = dispatchedAtFault

\* Every byte ever delivered is accounted for exactly once: dispatched,
\* buffered, explicitly discarded by policy, silently swallowed post-fault,
\* or (buggy machine only) truncated.
Conservation ==
    nextIdx - 1 = dispatchedTotal + discardedTotal + truncatedTotal + Len(buf)

\* The buffer is always a contiguous window of the source stream — no
\* reordering, no duplication, no loss. Holds iff no truncation occurred.
BufIsSrcSlice ==
    buf = SubSeq(src, basePos + 1, basePos + Len(buf))

\* The bug-demo target: the fixed machine never silently drops buffered
\* bytes. Violated when Truncating = TRUE (counterexample = F3).
NoSilentLoss ==
    truncatedTotal = 0

=============================================================================
