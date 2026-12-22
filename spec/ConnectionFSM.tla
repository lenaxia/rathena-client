--------------------------- MODULE ConnectionFSM ---------------------------
(***************************************************************************)
(* rathena-client ConnectionFSM — the login -> char -> map authentication  *)
(* sequencer, modeled at the packet-label level verified against rAthena.  *)
(*                                                                         *)
(* Server behaviors encoded here (see RATHENA_VERIFICATION.md):            *)
(*   AC_ACCEPT_LOGIN 0x69/0x0AC4 with tokens + server list   [V14-V17]     *)
(*   AC_REFUSE_LOGIN 0x6A/0x83E, SC_NOTIFY_BAN 0x81          [V18-V19]     *)
(*   raw 4-byte AID echo immediately after CH_ENTER          [V21]         *)
(*   char-list burst order 0x82D -> 0x6B -> 0x9A0 (pv>=2013) [V22-V23]     *)
(*   pages strictly request-driven; double-page quirk        [V24-V25]     *)
(*   HC_NOTIFY_ZONESVR 0x71 (legacy) / 0xAC5 (modern)        [V17, F1]     *)
(*   ZC_AID 0x283 before ZC_ACCEPT_ENTER                     [V30, V34]    *)
(*   ZC_ACCEPT_ENTER 0x73/0x2EB/0x0A18 variants              [V31]         *)
(*   0x74 refuse, 0x7D+tick load ack                         [V32-V33]     *)
(*                                                                         *)
(* TCP is modeled as lossless in-order delivery (the HLD's stated          *)
(* assumption); each server action is a message delivery.                  *)
(*                                                                         *)
(* LegacyZonesvrId selects the packet label the CLIENT matches for the     *)
(* legacy HC_NOTIFY_ZONESVR:                                               *)
(*   71  = rathena truth (packets.hpp:320) -> handshake completes          *)
(*   129 = Go as written (0x0081, fsm.go:527-529) -> the FSM never matches *)
(*         the server's 0x71 and the handshake hangs: TLC demonstrates     *)
(*         this as a liveness violation of EventuallySettled.              *)
(*                                                                         *)
(* Repeated Connect()/reconnect state reset is out of scope (single-       *)
(* connection behaviors; the Go reset is fsm.go:311-317).                  *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
    Paging,           \* BOOL: PACKETVER >= 20130000 (paged char list)
    ZonesvrModern,    \* BOOL: PACKETVER >= 20170315 (0xAC5 zonesvr)
    LegacyZonesvrId,  \* INT: legacy zonesvr label the client matches on
    MaxServers,       \* max char servers advertised by the login server
    MaxPages,         \* max value of HC_CHARLIST_NOTIFY.total (abstract)
    Tokens            \* abstract auth-token values (aid/sid1/sid2 tuple)

Phases == { "disconnected", "dialingLogin", "loginAuth", "dialingChar",
            "charAuth", "selectingChar", "dialingMap", "mapAuth",
            "ready", "failed" }
ActivePhases == { "dialingLogin", "loginAuth", "dialingChar", "charAuth",
                  "selectingChar", "dialingMap", "mapAuth" }
AuthWaitPhases == { "loginAuth", "charAuth", "selectingChar", "mapAuth" }
FailReasons == { "none", "dial", "refuse", "ban", "invalidIdx",
                 "timeout", "cancel" }

VARIABLES
    phase,           \* FSM state (HLD section 4 ladder)
    token,           \* auth tokens from AC_ACCEPT_LOGIN (abstract tuple)
    accepted,        \* AC_ACCEPT_LOGIN received
    nServers,        \* char servers advertised
    chosenIdx,       \* index picked by OnCharServerList (0 = invalid)
    cheSent,         \* CH_ENTER sent
    cheToken,        \* tokens written into CH_ENTER
    echoed,          \* raw 4-byte AID echo received (V21)
    got082D,         \* HC_ACCEPT_ENTER2 received
    got6B,           \* HC_ACCEPT_ENTER received
    got09A0,         \* HC_CHARLIST_NOTIFY received
    pagesExpected,   \* total from 0x9A0 (client sends one 0x9A1 per page)
    reqsSent,        \* CH_CHARLIST_REQ packets sent
    pagesDelivered,  \* pages the server has sent (<= reqsSent, V24)
    pagesRecv,       \* 0x99D frames the client has counted
    gotCharList,     \* char list complete
    slotSent,        \* CH_SELECT_CHAR sent
    auxChar,         \* block-character packet received (ignored, V22)
    zonesvrMissed,   \* client failed to match the zonesvr ID (bug demo)
    czeSent,         \* CZ_ENTER sent
    czeToken,        \* tokens written into CZ_ENTER
    gotAid,          \* ZC_AID received
    gotAcceptEnter,  \* ZC_ACCEPT_ENTER received
    loadAckSent,     \* 0x7D + tick sync sent
    readyFired,      \* OnReady callback fired
    failReason       \* why the FSM failed

vars == <<phase, token, accepted, nServers, chosenIdx, cheSent, cheToken,
          echoed, got082D, got6B, got09A0, pagesExpected, reqsSent,
          pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
          zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
          loadAckSent, readyFired, failReason>>

IdleFlags ==
    <<accepted, nServers, chosenIdx, cheSent, cheToken, echoed, got082D,
      got6B, got09A0, pagesExpected, reqsSent, pagesDelivered, pagesRecv,
      gotCharList, slotSent, auxChar, zonesvrMissed, czeSent, czeToken,
      gotAid, gotAcceptEnter, loadAckSent, readyFired, failReason>>

Init ==
    /\ phase          = "disconnected"
    /\ token          = 0
    /\ accepted       = FALSE
    /\ nServers       = 0
    /\ chosenIdx      = 0
    /\ cheSent        = FALSE
    /\ cheToken       = 0
    /\ echoed         = FALSE
    /\ got082D        = FALSE
    /\ got6B          = FALSE
    /\ got09A0        = FALSE
    /\ pagesExpected  = 0
    /\ reqsSent       = 0
    /\ pagesDelivered = 0
    /\ pagesRecv      = 0
    /\ gotCharList    = FALSE
    /\ slotSent       = FALSE
    /\ auxChar        = FALSE
    /\ zonesvrMissed  = FALSE
    /\ czeSent        = FALSE
    /\ czeToken       = 0
    /\ gotAid         = FALSE
    /\ gotAcceptEnter = FALSE
    /\ loadAckSent    = FALSE
    /\ readyFired     = FALSE
    /\ failReason     = "none"

Fail(r) ==
    /\ phase' = "failed"
    /\ failReason' = r
    /\ UNCHANGED <<token, accepted, nServers, chosenIdx, cheSent, cheToken,
                   echoed, got082D, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired>>

(* ---------------- client actions ---------------- *)

Connect ==
    /\ phase = "disconnected"
    /\ phase' = "dialingLogin"
    /\ UNCHANGED <<token, IdleFlags>>

DialOkLogin ==      \* dialer succeeded; CA_LOGIN is sent
    /\ phase = "dialingLogin"
    /\ phase' = "loginAuth"
    /\ UNCHANGED <<token, IdleFlags>>

ChooseCharServer == \* OnCharServerList picks an index; invalid -> failed
    /\ phase = "loginAuth"
    /\ accepted
    /\ chosenIdx' \in 0..MaxServers
    /\ IF chosenIdx' >= 1 /\ chosenIdx' <= nServers
       THEN /\ phase' = "dialingChar"
            /\ UNCHANGED <<failReason, token, accepted, nServers, cheSent,
                           cheToken, echoed, got082D, got6B, got09A0,
                           pagesExpected, reqsSent, pagesDelivered,
                           pagesRecv, gotCharList, slotSent, auxChar,
                           zonesvrMissed, czeSent, czeToken, gotAid,
                           gotAcceptEnter, loadAckSent, readyFired>>
       ELSE /\ phase' = "failed"
            /\ failReason' = "invalidIdx"
            /\ UNCHANGED <<token, accepted, nServers, cheSent, cheToken,
                           echoed, got082D, got6B, got09A0, pagesExpected,
                           reqsSent, pagesDelivered, pagesRecv, gotCharList,
                           slotSent, auxChar, zonesvrMissed, czeSent,
                           czeToken, gotAid, gotAcceptEnter, loadAckSent,
                           readyFired>>

DialOkChar ==       \* dialer succeeded; CH_ENTER carries the tokens
    /\ phase = "dialingChar"
    /\ phase' = "charAuth"
    /\ cheSent' = TRUE
    /\ cheToken' = token
    /\ UNCHANGED <<token, accepted, nServers, chosenIdx, echoed, got082D,
                   got6B, got09A0, pagesExpected, reqsSent, pagesDelivered,
                   pagesRecv, gotCharList, slotSent, auxChar, zonesvrMissed,
                   czeSent, czeToken, gotAid, gotAcceptEnter, loadAckSent,
                   readyFired, failReason>>

SendCharlistReqs == \* one CH_CHARLIST_REQ per expected page (fsm.go:678-684)
    /\ phase = "charAuth"
    /\ got09A0
    /\ reqsSent = 0
    /\ reqsSent' = pagesExpected
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got6B, got09A0, pagesExpected,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired, failReason>>

SelectChar ==       \* CH_SELECT_CHAR only after the list is complete
    /\ phase = "charAuth"
    /\ gotCharList
    /\ ~slotSent
    /\ slotSent' = TRUE
    /\ phase' = "selectingChar"
    /\ UNCHANGED <<token, accepted, nServers, chosenIdx, cheSent, cheToken,
                   echoed, got082D, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired, failReason>>

DialOkMap ==        \* dialer succeeded; CZ_ENTER carries the tokens
    /\ phase = "dialingMap"
    /\ phase' = "mapAuth"
    /\ czeSent' = TRUE
    /\ czeToken' = token
    /\ UNCHANGED <<token, accepted, nServers, chosenIdx, cheSent, cheToken,
                   echoed, got082D, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, gotAid, gotAcceptEnter, loadAckSent,
                   readyFired, failReason>>

SendLoadEndAck ==   \* 0x7D + tick sync; MapLoadDelay = nondet stutter before
    /\ phase = "mapAuth"
    /\ gotAcceptEnter
    /\ ~loadAckSent
    /\ loadAckSent' = TRUE
    /\ readyFired' = TRUE
    /\ phase' = "ready"
    /\ UNCHANGED <<token, accepted, nServers, chosenIdx, cheSent, cheToken,
                   echoed, got082D, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   failReason>>

(* ---------------- server actions (verified rAthena behavior) -------- *)

SndAcceptLogin ==   \* AC_ACCEPT_LOGIN: tokens + server list (V15-V17)
    /\ phase = "loginAuth"
    /\ ~accepted
    /\ accepted' = TRUE
    /\ token' \in Tokens
    /\ nServers' \in 1..MaxServers
    /\ UNCHANGED <<chosenIdx, cheSent, cheToken, echoed, got082D, got6B,
                   got09A0, pagesExpected, reqsSent, pagesDelivered,
                   pagesRecv, gotCharList, slotSent, auxChar, zonesvrMissed,
                   czeSent, czeToken, gotAid, gotAcceptEnter, loadAckSent,
                   readyFired, failReason, phase>>

EchoAID ==          \* raw 4-byte AID echo, once, right after CH_ENTER (V21)
    /\ phase = "charAuth"
    /\ cheSent
    /\ ~echoed
    /\ echoed' = TRUE
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, got082D, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired, failReason>>

Snd082D ==          \* HC_ACCEPT_ENTER2, first of the burst (V22)
    /\ Paging
    /\ phase = "charAuth"
    /\ ~got082D
    /\ got082D' = TRUE
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired, failReason>>

Snd6B ==            \* HC_ACCEPT_ENTER; pre-2013 the list is complete here
    /\ phase = "charAuth"
    /\ ~got6B
    /\ IF Paging THEN got082D ELSE TRUE
    /\ got6B' = TRUE
    /\ IF Paging THEN gotCharList' = gotCharList ELSE gotCharList' = TRUE
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got09A0, pagesExpected,
                   reqsSent, pagesDelivered, pagesRecv, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired, failReason>>

Snd09A0 ==          \* HC_CHARLIST_NOTIFY with abstract total (V23)
    /\ Paging
    /\ phase = "charAuth"
    /\ got6B
    /\ ~got09A0
    /\ got09A0' = TRUE
    /\ pagesExpected' \in 1..MaxPages
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got6B, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   zonesvrMissed, czeSent, czeToken, gotAid, gotAcceptEnter,
                   loadAckSent, readyFired, failReason>>

SndPage ==          \* HC_ACK_CHARINFO_PER_PAGE, per outstanding request
    /\ phase = "charAuth"          \* (V24: strictly request-driven; the
    /\ pagesDelivered < reqsSent   \*  V25 quirk may deliver a page twice)
    /\ pagesDelivered' = pagesDelivered + 1
    /\ \E d \in {1, 2} :
           pagesRecv' = pagesRecv + d
           /\ IF pagesRecv' >= pagesExpected
              THEN gotCharList' = TRUE
              ELSE gotCharList' = gotCharList
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got6B, got09A0, pagesExpected,
                   reqsSent, slotSent, auxChar, zonesvrMissed, czeSent,
                   czeToken, gotAid, gotAcceptEnter, loadAckSent,
                   readyFired, failReason>>

SndBlockChar ==     \* 0x829 block-character aux packet; client ignores it
    /\ phase \in {"charAuth", "selectingChar"}
    /\ got6B
    /\ ~auxChar
    /\ auxChar' = TRUE
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got6B, got09A0, pagesExpected,
                   reqsSent, pagesDelivered, pagesRecv, gotCharList,
                   slotSent, zonesvrMissed, czeSent, czeToken, gotAid,
                   gotAcceptEnter, loadAckSent, readyFired, failReason>>

SndZonesvr ==       \* HC_NOTIFY_ZONESVR 0x71/0xAC5 (V17); F1 client match
    /\ phase = "selectingChar"
    /\ slotSent
    /\ ~zonesvrMissed
    /\ IF ZonesvrModern \/ LegacyZonesvrId = 71
       THEN /\ phase' = "dialingMap"
            /\ UNCHANGED zonesvrMissed
       ELSE \* Go-legacy bug: server sent 0x71, client listens on 0x0081
            /\ zonesvrMissed' = TRUE
            /\ UNCHANGED phase
    /\ UNCHANGED <<token, accepted, nServers, chosenIdx, cheSent, cheToken,
                   echoed, got082D, got6B, got09A0, pagesExpected, reqsSent,
                   pagesDelivered, pagesRecv, gotCharList, slotSent, auxChar,
                   czeSent, czeToken, gotAid, gotAcceptEnter, loadAckSent,
                   readyFired, failReason>>

SndAid ==           \* ZC_AID 0x283, immediate on map login (V30)
    /\ phase = "mapAuth"
    /\ ~gotAid
    /\ gotAid' = TRUE
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got6B, got09A0, pagesExpected,
                   reqsSent, pagesDelivered, pagesRecv, gotCharList,
                   slotSent, auxChar, zonesvrMissed, czeSent, czeToken,
                   gotAcceptEnter, loadAckSent, readyFired, failReason>>

SndAcceptEnter ==   \* ZC_ACCEPT_ENTER, after the async auth round-trip;
    /\ phase = "mapAuth"       \* always after ZC_AID (V30, V34, V31)
    /\ gotAid
    /\ ~gotAcceptEnter
    /\ gotAcceptEnter' = TRUE
    /\ UNCHANGED <<phase, token, accepted, nServers, chosenIdx, cheSent,
                   cheToken, echoed, got082D, got6B, got09A0, pagesExpected,
                   reqsSent, pagesDelivered, pagesRecv, gotCharList,
                   slotSent, auxChar, zonesvrMissed, czeSent, czeToken,
                   gotAid, loadAckSent, readyFired, failReason>>

(* ---------------- failure actions (unfair: optional in behaviors) ---- *)

DialFailLogin ==
    /\ phase = "dialingLogin" /\ Fail("dial")

DialFailChar ==
    /\ phase = "dialingChar" /\ Fail("dial")

DialFailMap ==
    /\ phase = "dialingMap" /\ Fail("dial")

SndRefuseLogin ==   \* AC_REFUSE_LOGIN 0x6A/0x83E (V18)
    /\ phase = "loginAuth" /\ Fail("refuse")

SndBanLogin ==      \* SC_NOTIFY_BAN 0x81 on the login connection (V19)
    /\ phase = "loginAuth" /\ Fail("ban")

SndRefuseEnter ==   \* HC_REFUSE_ENTER 0x6C (V27)
    /\ phase = "selectingChar" /\ Fail("refuse")

SndBanChar ==       \* SC_NOTIFY_BAN on the char connection (V19)
    /\ phase \in {"charAuth", "selectingChar"} /\ Fail("ban")

SndRefuseEnterMap == \* ZC_REFUSE_ENTER 0x74 (V32)
    /\ phase = "mapAuth" /\ Fail("refuse")

SndBanMap ==        \* SC_NOTIFY_BAN on the map connection (V19)
    /\ phase = "mapAuth" /\ Fail("ban")

Timeout ==          \* StepTimeout expiry while waiting for the server
    /\ phase \in AuthWaitPhases /\ Fail("timeout")

Cancel ==           \* caller cancels the context (fsm.go:854-864 path)
    /\ phase \in ActivePhases /\ Fail("cancel")

Next ==
    \/ Connect
    \/ DialOkLogin
    \/ ChooseCharServer
    \/ DialOkChar
    \/ SendCharlistReqs
    \/ SelectChar
    \/ DialOkMap
    \/ SendLoadEndAck
    \/ SndAcceptLogin
    \/ EchoAID
    \/ Snd082D
    \/ Snd6B
    \/ Snd09A0
    \/ SndPage
    \/ SndBlockChar
    \/ SndZonesvr
    \/ SndAid
    \/ SndAcceptEnter
    \/ DialFailLogin
    \/ DialFailChar
    \/ DialFailMap
    \/ SndRefuseLogin
    \/ SndBanLogin
    \/ SndRefuseEnter
    \/ SndBanChar
    \/ SndRefuseEnterMap
    \/ SndBanMap
    \/ Timeout
    \/ Cancel

\* Constructive actions are weakly fair; failure actions are unfair, so
\* behaviors reach "ready" unless an (optional) failure intervenes.
Spec ==
    Init
    /\ [][Next]_vars
    /\ WF_vars(Connect)
    /\ WF_vars(DialOkLogin)
    /\ WF_vars(SndAcceptLogin)
    /\ WF_vars(ChooseCharServer)
    /\ WF_vars(DialOkChar)
    /\ WF_vars(EchoAID)
    /\ WF_vars(Snd082D)
    /\ WF_vars(Snd6B)
    /\ WF_vars(Snd09A0)
    /\ WF_vars(SendCharlistReqs)
    /\ WF_vars(SndPage)
    /\ WF_vars(SelectChar)
    /\ WF_vars(SndZonesvr)
    /\ WF_vars(DialOkMap)
    /\ WF_vars(SndAid)
    /\ WF_vars(SndAcceptEnter)
    /\ WF_vars(SendLoadEndAck)

\* ---------------------------------------------------------------------------
\* Invariants

TypeOK ==
    /\ phase \in Phases
    /\ failReason \in FailReasons
    /\ token \in Tokens \cup {0}
    /\ cheToken \in Tokens \cup {0}
    /\ czeToken \in Tokens \cup {0}
    /\ nServers \in 0..MaxServers
    /\ chosenIdx \in 0..MaxServers
    /\ pagesExpected \in 0..MaxPages
    /\ reqsSent \in 0..MaxPages
    /\ pagesDelivered \in 0..MaxPages
    /\ pagesRecv \in 0..(2 * MaxPages)
    /\ /\ accepted \in BOOLEAN
       /\ cheSent \in BOOLEAN /\ echoed \in BOOLEAN /\ got082D \in BOOLEAN
       /\ got6B \in BOOLEAN /\ got09A0 \in BOOLEAN /\ gotCharList \in BOOLEAN
       /\ slotSent \in BOOLEAN /\ auxChar \in BOOLEAN /\ zonesvrMissed \in BOOLEAN
       /\ czeSent \in BOOLEAN /\ gotAid \in BOOLEAN /\ gotAcceptEnter \in BOOLEAN
       /\ loadAckSent \in BOOLEAN /\ readyFired \in BOOLEAN

\* No packet is sent before its prerequisite was received (fsm.go guards).
NoSendBeforePrereq ==
    /\ cheSent => accepted
    /\ reqsSent > 0 => got09A0
    /\ slotSent => gotCharList
    /\ loadAckSent => gotAcceptEnter
    /\ czeSent => cheSent

\* Tokens extracted from AC_ACCEPT_LOGIN are exactly the tokens written
\* into CH_ENTER and CZ_ENTER (parseLoginAccept -> fsmEncodeGameLogin ->
\* fsmEncodeMapLogin).
TokensForwarded ==
    /\ cheSent => cheToken = token
    /\ czeSent => czeToken = token

\* Server-side burst order and request-driven paging (V22, V24).
ServerOrderChar ==
    /\ got6B => (IF Paging THEN got082D ELSE TRUE)
    /\ got09A0 => got6B
    /\ pagesDelivered <= reqsSent

\* The FSM reaches ready only through the verified map-entry sequence.
ReadyWellFormed ==
    phase = "ready" =>
        /\ readyFired
        /\ loadAckSent
        /\ gotAcceptEnter
        /\ gotAid
        /\ czeSent

\* Char-list completion matches the Go gating (fsm.go:690-700) and is
\* consistent with request-driven paging.
PagingWellFormed ==
    Paging /\ gotCharList =>
        /\ got09A0
        /\ pagesRecv >= pagesExpected

\* ---------------------------------------------------------------------------
\* Liveness

\* Under fair constructive server behavior the handshake always settles in
\* "ready" or "failed". Violated by the Go-legacy zonesvr mismatch (F1):
\* the FSM hangs in "selectingChar" forever.
EventuallySettled ==
    []<>(phase \in {"ready", "failed"})

=============================================================================
