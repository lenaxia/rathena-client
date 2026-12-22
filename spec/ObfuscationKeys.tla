--------------------------- MODULE ObfuscationKeys ---------------------------
(***************************************************************************)
(* rathena-client pkg/session obfuscationState — the C->S packet-ID XOR     *)
(* obfuscation rolling key, as spoken by rAthena's map server.              *)
(*                                                                         *)
(* Verified against rAthena (see RATHENA_VERIFICATION.md V1-V5):           *)
(*                                                                         *)
(*   step1    = (k0*k1 + k2) mod 2^32                                      *)
(*   key(1)   = (step1 >> 16) & 0x7FFF        -- clif.cpp:25721            *)
(*   S        = ((step1*k1 + k2) mod 2^32)    -- clif.cpp:10724 (session   *)
(*                                            --  init on WantToConnection)*)
(*   key(n≥2) = (S >> 16) & 0x7FFF            -- clif.cpp:25715            *)
(*   S'       = (S*k1 + k2) mod 2^32          -- clif.cpp:25783, only      *)
(*                                            --  after a VALID packet     *)
(*                                                                         *)
(* The server decrypts with the same sequence, so the client's applied-key *)
(* sequence and the server's expected-key sequence must coincide for every *)
(* packet the server actually receives.                                    *)
(*                                                                         *)
(* The model adds the TCP write outcome (ok / fail), which rAthena's       *)
(* server never sees from its side:                                        *)
(*                                                                         *)
(*   RollbackOnFail = TRUE  : a failed write leaves client state unchanged *)
(*   RollbackOnFail = FALSE : Go as written — Send() runs encodePacketID   *)
(*   (which advances the key) BEFORE w.Write; a failed write therefore      *)
(*   advances the client key while the server never received the packet.   *)
(*   Invariant Alignment is then violated — the counterexample documents   *)
(*   the desync hazard (semantic.go:143-149; F-item in README).            *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
    K0,             \* clif_cryptKey[0]
    K1,             \* clif_cryptKey[1] — LCG multiplier
    K2,             \* clif_cryptKey[2] — LCG addend
    MaxSends,       \* bound on client send attempts
    RollbackOnFail  \* TRUE = fixed, FALSE = Go as written

\* TLC values are 32-bit signed ints and its arithmetic overflows beyond
\* that, so the LCG is modeled at word size 2^16 with the IDENTICAL
\* operator structure (key = middle bits of the word, advance = r*k1+k2
\* mod word). The word-width-invariant properties — the key recurrence and
\* client/server alignment under write failures — are what TLC proves.
\* Exact 32-bit key values are anchored separately by Go round-trip tests
\* against clif_obfuscation.hpp (session_test.go:259-299) and captured
\* traffic.
W    == 65536       \* model word size = 2^16
HALF == 256         \* 2^8  — key = bits [8, 15] of the word
MASK == 128         \* 2^7  — key mask (same shape as 2^15 at 32-bit)

PacketIds == {1, 2}     \* abstract packet labels (values are irrelevant:
                        \* only the applied key sequence matters)

VARIABLES
    firstSent,     \* has any send attempt been made (Go: oState.firstSent)
    rolling,       \* LCG state (Go: oState.rollingKey)
    sendCount,     \* number of send attempts
    sentKeys,      \* key applied on each attempt, in order
    recvKeys       \* keys of packets the server actually received, in order

vars == <<firstSent, rolling, sendCount, sentKeys, recvKeys>>

KeyOf(r) == ( ( r \div HALF ) % MASK )            \* middle-bits extraction

step1    == ( ( (K0 * K1 + K2) % W ) )
FirstKey == KeyOf(step1)
RollInit == ( ( step1 * K1 + K2 ) % W )           \* session cryptKey init
Adv(r)   == ( ( r * K1 + K2 ) % W )               \* key advance

RECURSIVE RollAt(_)
RollAt(n) == IF n = 1 THEN RollInit ELSE Adv(RollAt(n - 1))

\* The key the client applies to its n-th attempt under always-advance
\* semantics; equivalently, the key the server expects on its n-th
\* received packet.
SpecKey(n) == IF n = 1 THEN FirstKey ELSE KeyOf(RollAt(n - 1))

Init ==
    /\ firstSent = FALSE
    /\ rolling   = RollInit
    /\ sendCount = 0
    /\ sentKeys  = <<>>
    /\ recvKeys  = <<>>

Send(id) ==
    /\ sendCount < MaxSends
    /\ id \in PacketIds
    /\ \E ok \in BOOLEAN :
       LET key == IF ~firstSent THEN FirstKey ELSE KeyOf(rolling)
       IN
       /\ sendCount' = sendCount + 1
       /\ sentKeys'  = sentKeys \o <<key>>
       /\ IF ok
          THEN  \* packet delivered: server receives it, client advances
                /\ recvKeys' = recvKeys \o <<key>>
                /\ IF ~firstSent
                   THEN /\ firstSent' = TRUE
                        /\ rolling'   = rolling
                   ELSE /\ firstSent' = firstSent
                        /\ rolling'   = Adv(rolling)
          ELSE  \* write failed: server never receives the packet
                /\ recvKeys' = recvKeys
                /\ IF RollbackOnFail
                   THEN \* fixed: state rolls back; the retry reuses this key
                        /\ firstSent' = firstSent
                        /\ rolling'   = rolling
                   ELSE \* Go as written: encodePacketID already advanced the
                        \* key state before the failing Write (semantic.go:145)
                        /\ IF ~firstSent THEN firstSent' = TRUE
                                         ELSE firstSent' = firstSent
                        /\ IF ~firstSent THEN rolling'   = rolling
                                         ELSE rolling'   = Adv(rolling)

Next == \E id \in PacketIds : Send(id)

Spec == Init /\ [][Next]_vars

\* ---------------------------------------------------------------------------
\* Invariants

TypeOK ==
    /\ firstSent \in BOOLEAN
    /\ rolling \in Nat
    /\ sendCount \in Nat
    /\ sentKeys \in Seq(Nat)
    /\ recvKeys \in Seq(Nat)

\* THE protocol property: every packet the server received was encrypted
\* with exactly the key the server expects at that position of its own
\* sequence. Equivalent to "the server decrypts every received packet".
\* Server semantics (V1-V3): key(i) = SpecKey(i), advanced only per
\* received valid packet.
Alignment ==
    \A i \in 1 .. Len(recvKeys) : recvKeys[i] = SpecKey(i)

\* The server never received a packet that was not sent.
RecvPrefix ==
    Len(recvKeys) <= Len(sentKeys)

\* (informational) client-side always-advance sequence — holds iff no
\* write failure ever occurred; not listed in any cfg.
ClientTrace ==
    \A i \in 1 .. Len(sentKeys) : sentKeys[i] = SpecKey(i)

=============================================================================
