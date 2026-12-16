import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.WifiWpa
import SiloEl2.WifiKexec
import SiloEl2.SipPhone
import SiloEl2.Audio

/-! Pure Lean 4 Wi-Fi 7 SIP/RTP Voice Call Manager & CS35L41/CS40L26A Audio Bridge. -/

namespace SiloEl2

namespace VoiceCall

-- Gateway config
initialize gwIpRef    : IO.Ref UInt32 ← IO.mkRef 0
initialize gwPortRef  : IO.Ref UInt16 ← IO.mkRef 5060
initialize gwMacHiRef : IO.Ref UInt32 ← IO.mkRef 0
initialize gwMacLoRef : IO.Ref UInt32 ← IO.mkRef 0

-- SIP registration state (0=idle, 1=registering, 2=regOk, 3=regFail)
initialize regStateRef  : IO.Ref UInt8  ← IO.mkRef 0
initialize regCidRef    : IO.Ref UInt32 ← IO.mkRef 0x51100001
initialize regCseqRef   : IO.Ref UInt32 ← IO.mkRef 0
initialize lastRegMsRef : IO.Ref UInt64 ← IO.mkRef 0

-- Call state (0=Idle, 1=Dialing, 2=RingingOut, 3=Active, 4=Ended, 5=Incoming)
initialize callStateRef   : IO.Ref UInt8  ← IO.mkRef 0
initialize incActiveRef   : IO.Ref Bool   ← IO.mkRef false
initialize incToTagRef    : IO.Ref UInt32 ← IO.mkRef 1
initialize callIdRef      : IO.Ref UInt32 ← IO.mkRef 0x5110CA00
initialize callCseqRef    : IO.Ref UInt32 ← IO.mkRef 1
initialize callRtpPortRef : IO.Ref UInt32 ← IO.mkRef 5062
initialize peerIpRef      : IO.Ref UInt32 ← IO.mkRef 0
initialize peerPortRef    : IO.Ref UInt32 ← IO.mkRef 5060
initialize peerMacHiRef   : IO.Ref UInt32 ← IO.mkRef 0
initialize peerMacLoRef   : IO.Ref UInt32 ← IO.mkRef 0

-- Caller / dialed number display
initialize callerBcdRef : IO.Ref UInt64    ← IO.mkRef 0
initialize callerLenRef : IO.Ref UInt64    ← IO.mkRef 0
initialize dialAsciiRef : IO.Ref ByteArray ← IO.mkRef (ByteArray.emptyWithCapacity 0)

-- Media & timer counters
initialize callStartMsRef       : IO.Ref UInt64 ← IO.mkRef 0
initialize callElapsedRef       : IO.Ref UInt32 ← IO.mkRef 0
initialize rtpRxPktsRef         : IO.Ref UInt32 ← IO.mkRef 0
initialize rtpTxPktsRef         : IO.Ref UInt32 ← IO.mkRef 0
initialize rtpSeqRef            : IO.Ref UInt32 ← IO.mkRef 1
initialize rtpTsRef             : IO.Ref UInt32 ← IO.mkRef 0
initialize lastRtpTxMsRef       : IO.Ref UInt64 ← IO.mkRef 0
initialize lastRingMsRef        : IO.Ref UInt64 ← IO.mkRef 0
initialize lastElapsedTickMsRef : IO.Ref UInt64 ← IO.mkRef 0

-- UI / Audio flags
initialize uiDirtyRef         : IO.Ref Bool   ← IO.mkRef false
initialize autoSwitchPhoneRef : IO.Ref Bool   ← IO.mkRef false
initialize audioInitDoneRef   : IO.Ref Bool   ← IO.mkRef false
initialize audioMaskRef       : IO.Ref UInt64 ← IO.mkRef 0

private def buildArpRequestFrame (myMacHi myMacLo myIp targetIp : UInt32) : ByteArray := Id.run do
  let mut f := ByteArray.emptyWithCapacity 42
  for _ in [:6] do f := f.push 0xFF
  f := SiloPlatform.pushBe16 f myMacHi.toUInt16
  f := SiloPlatform.pushBe32 f myMacLo
  f := SiloPlatform.pushBe16 f 0x0806
  f := SiloPlatform.pushBe16 f 1
  f := SiloPlatform.pushBe16 f 0x0800
  f := (f.push 6).push 4
  f := SiloPlatform.pushBe16 f 1
  f := SiloPlatform.pushBe16 f myMacHi.toUInt16
  f := SiloPlatform.pushBe32 f myMacLo
  f := SiloPlatform.pushBe32 f myIp
  for _ in [:6] do f := f.push 0
  f := SiloPlatform.pushBe32 f targetIp
  return f

private def parseArpReplyFor (eth : @& ByteArray) (wantIp : UInt32) : Option (UInt32 × UInt32) :=
  if eth.size < 42 then none
  else if SiloPlatform.read16Be eth 12 != 0x0806 then none
  else if SiloPlatform.read16Be eth 14 != 1 || SiloPlatform.read16Be eth 16 != 0x0800 then none
  else if eth.get! 18 != 6 || eth.get! 19 != 4 then none
  else if SiloPlatform.read16Be eth 20 != 2 then none
  else if SiloPlatform.read32Be eth 28 != wantIp then none
  else some ((SiloPlatform.read16Be eth 22).toUInt32, SiloPlatform.read32Be eth 24)

private partial def arpWaitLoop
    (wRef : IO.Ref WifiKexec.WdevState) (req : @& ByteArray) (nextHop : UInt32)
    (t0 nextTx : UInt64) (rem : Nat) : BaseIO (Option (UInt32 × UInt32)) := do
  if rem == 0 then return none
  let now ← Hal.timeMs
  if now - t0 >= 450 then return none
  let nextTx' := if now >= nextTx then now + 150 else nextTx
  if now >= nextTx then
    let _ ← WifiKexec.txEthFrame wRef req
  let _ ← WifiKexec.drainTxCmpl wRef
  match ← WifiKexec.pollRxEth wRef with
  | some eth =>
    WifiKexec.maybeReplyArp wRef eth
    match parseArpReplyFor eth nextHop with
    | some (mhi, mlo) =>
      gwMacHiRef.set mhi
      gwMacLoRef.set mlo
      return some (mhi, mlo)
    | none => arpWaitLoop wRef req nextHop t0 nextTx' (rem - 1)
  | none =>
    Hal.delayMs 2
    arpWaitLoop wRef req nextHop t0 nextTx' (rem - 1)

private def resolveGwMac (wRef : IO.Ref WifiKexec.WdevState) (targetIp : UInt32) : BaseIO (Option (UInt32 × UInt32)) := do
  let mhi ← gwMacHiRef.get
  let mlo ← gwMacLoRef.get
  if mhi != 0 || mlo != 0 then return some (mhi, mlo)
  let w ← wRef.get
  if !w.active || w.dhcpIp == 0 || targetIp == 0 then return none
  let nextHop :=
    if w.dhcpMask != 0 && (targetIp &&& w.dhcpMask) == (w.dhcpIp &&& w.dhcpMask) then targetIp
    else if w.gwIp != 0 then w.gwIp
    else targetIp
  if nextHop == w.gwIp && (w.gwMacHi != 0 || w.gwMacLo != 0) then
    gwMacHiRef.set w.gwMacHi
    gwMacLoRef.set w.gwMacLo
    return some (w.gwMacHi, w.gwMacLo)
  let req := buildArpRequestFrame w.myMacHi w.myMacLo w.dhcpIp nextHop
  let t0 ← Hal.timeMs
  arpWaitLoop wRef req nextHop t0 t0 150

private def txBuiltFrame (wRef : IO.Ref WifiKexec.WdevState) (len : UInt64) : BaseIO Bool := do
  if len < 42 || len > 1518 then return false
  let frame ← SipPhone.readTxFrame len.toUInt32
  WifiKexec.txEthFrame wRef frame

private def sendIncomingReply (wRef : IO.Ref WifiKexec.WdevState) (replyCode : UInt32) : BaseIO Bool := do
  let w ← wRef.get
  if !w.active || w.dhcpIp == 0 then return false
  let txBase ← SipPhone.txBufBaseRef.get
  Hal.memmove (txBase + SipPhone.sipIncCtxOff) SipPhone.incCtxPa 400
  let pIp ← peerIpRef.get
  let pPort ← peerPortRef.get
  let dMacHi ← peerMacHiRef.get
  let dMacLo ← peerMacLoRef.get
  let tag ← incToTagRef.get
  let flen ← SipPhone.buildSipIncomingReply replyCode w.myMacHi w.myMacLo dMacHi dMacLo
    w.dhcpIp pIp (if pPort != 0 then pPort else 5060) tag
  txBuiltFrame wRef flen

private def sendIncomingBye (wRef : IO.Ref WifiKexec.WdevState) : BaseIO Bool := do
  let w ← wRef.get
  if !w.active || w.dhcpIp == 0 then return false
  let txBase ← SipPhone.txBufBaseRef.get
  Hal.memmove (txBase + SipPhone.sipIncCtxOff) SipPhone.incCtxPa 400
  let pIp ← peerIpRef.get
  let pPort ← peerPortRef.get
  let dMacHi ← peerMacHiRef.get
  let dMacLo ← peerMacLoRef.get
  let tag ← incToTagRef.get
  let curCseq ← callCseqRef.get
  let cseq := curCseq + 1
  callCseqRef.set cseq
  let flen ← SipPhone.buildSipIncomingBye w.myMacHi w.myMacLo dMacHi dMacLo
    w.dhcpIp pIp (if pPort != 0 then pPort else 5060) tag cseq
  txBuiltFrame wRef flen

def probeAudio (isStallion : Bool) : BaseIO String := do
  if isStallion then
    return "AUDIO: stallion deferred (safe no-op)\n"
  let initWord ← Audio.audioInit
  audioInitDoneRef.set true
  audioMaskRef.set initWord
  uiDirtyRef.set true
  return "AUDIO: init=" ++ Console.hex64Str initWord ++ "\n"

private def pulseRing (isStallion : Bool) : BaseIO Unit := do
  if isStallion then return ()
  if !(← audioInitDoneRef.get) then return ()
  let _ ← Audio.audioRingtone 0

private def pulseClick (isStallion : Bool) : BaseIO Unit := do
  if isStallion then return ()
  if !(← audioInitDoneRef.get) then return ()
  let _ ← Audio.audioDtmfTone 1

def pulseMsgNotif (isStallion : Bool) : BaseIO Unit := do
  if isStallion then return ()
  if !(← audioInitDoneRef.get) then return ()
  let _ ← Audio.audioRingtone 2

def sendRegister (wRef : IO.Ref WifiKexec.WdevState) : BaseIO Bool := do
  let gwIp ← gwIpRef.get
  let gwPort ← gwPortRef.get
  let w ← wRef.get
  if !w.active || w.dhcpIp == 0 || gwIp == 0 then return false
  let some (dMacHi, dMacLo) ← resolveGwMac wRef gwIp | return false
  let cid ← regCidRef.get
  let curCseq ← regCseqRef.get
  let cseq := curCseq + 1
  regCseqRef.set cseq
  let port32 : UInt32 := if gwPort == 0 then 5060 else gwPort.toUInt32
  let sipUser := (if w.isStallion then "stallion" else "komodo").toUTF8
  let rxBase ← SipPhone.rxBufBaseRef.get
  Hal.writeBytes (rxBase + 32) sipUser 0 sipUser.size.toUInt32
  let regLens : UInt64 := sipUser.size.toUInt64 <<< 8
  let flen ← SipPhone.buildSipRegister w.myMacHi w.myMacLo dMacHi dMacLo w.dhcpIp gwIp port32 cid cseq 120 regLens
  if !(← txBuiltFrame wRef flen) then return false
  if (← regStateRef.get) != 2 then
    regStateRef.set 1
  lastRegMsRef.set (← Hal.timeMs)
  return true

def provision (wRef : IO.Ref WifiKexec.WdevState) (gwIp : UInt32) (gwPort : UInt16) : BaseIO String := do
  if gwIp == 0 then return "SIP CFG: ERR bad_ip\n"
  let prevIp ← gwIpRef.get
  if prevIp != gwIp then
    gwMacHiRef.set 0
    gwMacLoRef.set 0
  gwIpRef.set gwIp
  gwPortRef.set (if gwPort == 0 then 5060 else gwPort)
  regStateRef.set 0
  uiDirtyRef.set true
  let ok ← sendRegister wRef
  let rSt ← regStateRef.get
  return "SIP CFG: ok port=" ++ Nat.repr (← gwPortRef.get).toNat ++
    " tx=" ++ (if ok then "1" else "0") ++
    " reg=" ++ Nat.repr rSt.toNat ++ "\n"

def autoProvisionFromHost (wRef : IO.Ref WifiKexec.WdevState) (hostIp : UInt32) : BaseIO Unit := do
  if (← gwIpRef.get) == 0 && hostIp != 0 then
    let _ ← provision wRef hostIp 5060

private def bcdToAsciiBytes (bcd len : UInt64) : ByteArray := Id.run do
  let n := if len.toNat > 15 then 15 else len.toNat
  let mut out := ByteArray.emptyWithCapacity n
  for i in [:n] do
    let shift : UInt64 := ((n - 1 - i) * 4).toUInt64
    let nib := (bcd >>> shift) &&& (0xF : UInt64)
    let ch : UInt8 :=
      if nib <= 9 then (0x30 + nib.toUInt8)
      else if nib == 10 then 0x2A -- '*'
      else if nib == 11 then 0x23 -- '#'
      else 0x30
    out := out.push ch
  return out

private def stageDialAsciiToRx (bs : @& ByteArray) : BaseIO UInt32 := do
  let rxBase ← SipPhone.rxBufBaseRef.get
  let n := if bs.size > 15 then 15 else bs.size
  Hal.writeBytes rxBase bs 0 n.toUInt32
  return n.toUInt32

def startOutgoingCall (wRef : IO.Ref WifiKexec.WdevState) (isStallion : Bool) (dialBcd dialLen : UInt64) : BaseIO Bool := do
  if (← callStateRef.get) != 0 && (← callStateRef.get) != 4 then return false
  let gwIp ← gwIpRef.get
  let gwPort ← gwPortRef.get
  let w ← wRef.get
  if !w.active || w.dhcpIp == 0 || gwIp == 0 || dialLen == 0 then return false
  let some (dMacHi, dMacLo) ← resolveGwMac wRef gwIp | return false
  let ascii := bcdToAsciiBytes dialBcd dialLen
  let nLen ← stageDialAsciiToRx ascii
  if nLen == 0 then return false
  let prevCid ← callIdRef.get
  let cid := prevCid + 1
  callIdRef.set cid
  callCseqRef.set 1
  dialAsciiRef.set ascii
  let port32 : UInt32 := if gwPort == 0 then 5060 else gwPort.toUInt32
  let flen ← SipPhone.buildSipInvitePort w.myMacHi w.myMacLo dMacHi dMacLo w.dhcpIp gwIp port32 cid 1 nLen
  if !(← txBuiltFrame wRef flen) then return false
  incActiveRef.set false
  peerIpRef.set gwIp
  peerPortRef.set port32
  peerMacHiRef.set dMacHi
  peerMacLoRef.set dMacLo
  callerBcdRef.set dialBcd
  callerLenRef.set dialLen
  callElapsedRef.set 0
  rtpRxPktsRef.set 0
  rtpTxPktsRef.set 0
  callStateRef.set 1
  uiDirtyRef.set true
  pulseClick isStallion
  return true

def answerIncomingCall (wRef : IO.Ref WifiKexec.WdevState) (isStallion : Bool) : BaseIO Bool := do
  if (← callStateRef.get) != 5 || !(← incActiveRef.get) then return false
  if !(← sendIncomingReply wRef 200) then return false
  let now ← Hal.timeMs
  callStateRef.set 3
  callStartMsRef.set now
  callElapsedRef.set 0
  rtpRxPktsRef.set 0
  rtpTxPktsRef.set 0
  lastRtpTxMsRef.set 0
  lastElapsedTickMsRef.set now
  uiDirtyRef.set true
  pulseClick isStallion
  return true

private def resetCallToIdle : BaseIO Unit := do
  callStateRef.set 0
  incActiveRef.set false
  callElapsedRef.set 0
  uiDirtyRef.set true

def hangupOrDecline (wRef : IO.Ref WifiKexec.WdevState) (isStallion : Bool) : BaseIO Bool := do
  let cs ← callStateRef.get
  let inc ← incActiveRef.get
  let mut sent := false
  if cs == 5 && inc then
    sent ← sendIncomingReply wRef 603
  else if cs == 3 && inc then
    sent ← sendIncomingBye wRef
  else if cs == 1 || cs == 2 || cs == 3 then
    let w ← wRef.get
    if w.active && w.dhcpIp != 0 then
      let ascii ← dialAsciiRef.get
      let nLen ← stageDialAsciiToRx ascii
      let pIp ← peerIpRef.get
      let pPort ← peerPortRef.get
      let dMacHi ← peerMacHiRef.get
      let dMacLo ← peerMacLoRef.get
      let cid ← callIdRef.get
      let curCseq ← callCseqRef.get
      let cseq := curCseq + 1
      callCseqRef.set cseq
      let flen ← SipPhone.buildSipAckOrByePort 1 w.myMacHi w.myMacLo dMacHi dMacLo
        w.dhcpIp pIp (if pPort != 0 then pPort else 5060) cid cseq nLen
      sent ← txBuiltFrame wRef flen
  resetCallToIdle
  pulseClick isStallion
  return sent

def onRxEth (wRef : IO.Ref WifiKexec.WdevState) (isStallion : Bool) (eth : @& ByteArray) : BaseIO Unit := do
  if eth.size < 42 || eth.size > 1518 then return ()
  if eth.get! 12 != 0x08 || eth.get! 13 != 0x00 then return ()
  if (eth.get! 14 &&& 0xF0) != 0x40 || (eth.get! 14 &&& 0x0F) < 5 then return ()
  if eth.get! 23 != 17 then return ()
  let ihlBytes := (eth.get! 14 &&& 0x0F).toNat * 4
  let udpOff := 14 + ihlBytes
  if eth.size < udpOff + 8 then return ()
  let dstPort := ((eth.get! (udpOff + 2)).toUInt32 <<< 8) ||| (eth.get! (udpOff + 3)).toUInt32
  if dstPort != 5060 && dstPort != 5062 then return ()

  SipPhone.loadRxFrame eth
  let srcMacHi : UInt32 := ((eth.get! 6).toUInt32 <<< 8) ||| (eth.get! 7).toUInt32
  let srcMacLo : UInt32 := ((eth.get! 8).toUInt32 <<< 24) ||| ((eth.get! 9).toUInt32 <<< 16) |||
                           ((eth.get! 10).toUInt32 <<< 8) ||| (eth.get! 11).toUInt32
  let srcIp : UInt32 := SiloPlatform.read32Be eth 26
  if srcIp != 0 && srcIp == (← gwIpRef.get) then
    gwMacHiRef.set srcMacHi
    gwMacLoRef.set srcMacLo

  if dstPort == 5062 then
    if (← callStateRef.get) == 3 then
      let rr ← SipPhone.parseRtpPcmu eth.size.toUInt32 5062
      if (rr >>> 63) != 0 then
        let prevRx ← rtpRxPktsRef.get
        let rxN := prevRx + 1
        rtpRxPktsRef.set rxN
        if rxN == 1 || (rxN % 25) == 0 then
          uiDirtyRef.set true
    return ()

  -- dstPort == 5060 (SIP)
  let rStNow ← regStateRef.get
  if rStNow == 1 || rStNow == 2 then
    let rsr ← SipPhone.parseSipResponse eth.size.toUInt32 (← regCidRef.get)
    if (rsr >>> 63) != 0 then
      let rst := ((rsr >>> 32) &&& 0xFFFF).toUInt32
      if rst == 200 then
        regStateRef.set 2
        uiDirtyRef.set true
      else if rst >= 400 then
        regStateRef.set 3
        uiDirtyRef.set true
      return ()

  let cs ← callStateRef.get
  if cs != 0 then
    let sr ← SipPhone.parseSipResponse eth.size.toUInt32 (← callIdRef.get)
    if (sr >>> 63) != 0 then
      let isBye := ((sr >>> 48) &&& 1) != 0
      let st := ((sr >>> 32) &&& 0xFFFF).toUInt32
      let rport := (sr &&& 0xFFFF).toUInt32
      if isBye || st >= 400 then
        resetCallToIdle
        pulseClick isStallion
      else if st == 180 || st == 183 then
        if cs != 2 then
          callStateRef.set 2
          uiDirtyRef.set true
      else if st == 200 then
        callRtpPortRef.set (if rport != 0 then rport else 5062)
        if cs != 3 then
          let now ← Hal.timeMs
          callStateRef.set 3
          callStartMsRef.set now
          callElapsedRef.set 0
          rtpRxPktsRef.set 0
          rtpTxPktsRef.set 0
          lastRtpTxMsRef.set 0
          lastElapsedTickMsRef.set now
          pulseClick isStallion
        let w ← wRef.get
        if w.active && w.dhcpIp != 0 then
          let ascii ← dialAsciiRef.get
          let nLen ← stageDialAsciiToRx ascii
          let pIp ← peerIpRef.get
          let pPort ← peerPortRef.get
          let dMacHi ← peerMacHiRef.get
          let dMacLo ← peerMacLoRef.get
          let flen ← SipPhone.buildSipAckOrByePort 0 w.myMacHi w.myMacLo dMacHi dMacLo
            w.dhcpIp pIp (if pPort != 0 then pPort else 5060) (← callIdRef.get) (← callCseqRef.get) nLen
          let _ ← txBuiltFrame wRef flen
        uiDirtyRef.set true
      return ()

  let inc ← SipPhone.parseSipIncoming eth.size.toUInt32
  if (inc >>> 63) == 0 then return ()
  let mk := ((inc >>> 56) &&& (0x7F : UInt64)).toUInt32
  let digLen : UInt64 := (inc >>> 48) &&& (0xFF : UInt64)
  let sdpPort := ((inc >>> 16) &&& 0xFFFF).toUInt32
  let srcPort := (inc &&& 0xFFFF).toUInt32
  let txBase ← SipPhone.txBufBaseRef.get

  if mk == 1 then -- INVITE
    let curCs ← callStateRef.get
    if curCs == 0 || curCs == 4 then
      Hal.memmove SipPhone.incCtxPa (txBase + SipPhone.sipIncCtxOff) 400
      let nextTag := ((← incToTagRef.get) + 1) &&& 0xFFFF
      incToTagRef.set (if nextTag == 0 then 1 else nextTag)
      let bcd ← Hal.rdBe64 (SipPhone.incCtxPa + 352)
      let clampedLen : UInt64 := if digLen > 15 then 15 else digLen
      let cid32 ← Hal.rdBe32 (SipPhone.incCtxPa + 388)
      callerBcdRef.set bcd
      callerLenRef.set clampedLen
      peerIpRef.set srcIp
      peerPortRef.set (if srcPort != 0 then srcPort else 5060)
      peerMacHiRef.set srcMacHi
      peerMacLoRef.set srcMacLo
      incActiveRef.set true
      callRtpPortRef.set (if sdpPort != 0 then sdpPort else 5062)
      callIdRef.set cid32
      callCseqRef.set 1
      callElapsedRef.set 0
      rtpRxPktsRef.set 0
      rtpTxPktsRef.set 0
      let now ← Hal.timeMs
      lastRingMsRef.set now
      callStateRef.set 5
      let _ ← sendIncomingReply wRef 180
      pulseRing isStallion
      uiDirtyRef.set true
      autoSwitchPhoneRef.set true
    else
      let w ← wRef.get
      if w.active && w.dhcpIp != 0 then
        let flen ← SipPhone.buildSipIncomingReply 486 w.myMacHi w.myMacLo srcMacHi srcMacLo
          w.dhcpIp srcIp (if srcPort != 0 then srcPort else 5060) (((← incToTagRef.get) + 7) &&& 0xFFFF)
        let _ ← txBuiltFrame wRef flen
      if ← incActiveRef.get then
        Hal.memmove (txBase + SipPhone.sipIncCtxOff) SipPhone.incCtxPa 400
  else if mk == 2 && (← callStateRef.get) == 5 then -- CANCEL
    let w ← wRef.get
    let tag ← incToTagRef.get
    if w.active && w.dhcpIp != 0 then
      let f200 ← SipPhone.buildSipIncomingReply 200 w.myMacHi w.myMacLo srcMacHi srcMacLo
        w.dhcpIp srcIp (if srcPort != 0 then srcPort else 5060) tag
      let _ ← txBuiltFrame wRef f200
      if ← incActiveRef.get then
        Hal.memmove (txBase + SipPhone.sipIncCtxOff) SipPhone.incCtxPa 400
      let f487 ← SipPhone.buildSipIncomingReply 487 w.myMacHi w.myMacLo srcMacHi srcMacLo
        w.dhcpIp srcIp (if srcPort != 0 then srcPort else 5060) tag
      let _ ← txBuiltFrame wRef f487
    resetCallToIdle
    pulseClick isStallion
  else if mk == 3 then -- BYE
    let w ← wRef.get
    if w.active && w.dhcpIp != 0 then
      let f200 ← SipPhone.buildSipIncomingReply 200 w.myMacHi w.myMacLo srcMacHi srcMacLo
        w.dhcpIp srcIp (if srcPort != 0 then srcPort else 5060) (← incToTagRef.get)
      let _ ← txBuiltFrame wRef f200
    resetCallToIdle
    pulseClick isStallion

def tick (wRef : IO.Ref WifiKexec.WdevState) (isStallion : Bool) : BaseIO (Bool × Bool) := do
  let w ← wRef.get
  let gwIp ← gwIpRef.get
  if w.active && w.dhcpIp != 0 && gwIp != 0 then
    let now ← Hal.timeMs
    let rSt ← regStateRef.get
    let lastReg ← lastRegMsRef.get
    let dueReg :=
      rSt == 0 ||
      (rSt != 2 && now - lastReg >= 10000) ||
      (rSt == 2 && now - lastReg >= 45000)
    if dueReg then
      let _ ← sendRegister wRef

    let cs ← callStateRef.get
    if cs == 5 then
      if now - (← lastRingMsRef.get) >= 2500 then
        lastRingMsRef.set now
        let _ ← sendIncomingReply wRef 180
        pulseRing isStallion
    else if cs == 3 then
      let lastTx ← lastRtpTxMsRef.get
      if lastTx == 0 || now - lastTx >= 20 then
        lastRtpTxMsRef.set now
        let seq ← rtpSeqRef.get
        let ts ← rtpTsRef.get
        let pIp ← peerIpRef.get
        let rPort ← callRtpPortRef.get
        let dMacHi ← peerMacHiRef.get
        let dMacLo ← peerMacLoRef.get
        let flen ← SipPhone.buildRtpPcmu w.myMacHi w.myMacLo dMacHi dMacLo w.dhcpIp pIp
          (if rPort != 0 then rPort else 5062) seq ts 0x5110C411 1
        if ← txBuiltFrame wRef flen then
          rtpSeqRef.set ((seq + 1) &&& 0xFFFF)
          rtpTsRef.set (ts + 160)
          rtpTxPktsRef.set ((← rtpTxPktsRef.get) + 1)
      if now - (← lastElapsedTickMsRef.get) >= 1000 then
        lastElapsedTickMsRef.set now
        let el := ((now - (← callStartMsRef.get)) / 1000).toUInt32
        callElapsedRef.set el
        uiDirtyRef.set true

  let dirty ← uiDirtyRef.get
  let autoSw ← autoSwitchPhoneRef.get
  if dirty then uiDirtyRef.set false
  if autoSw then autoSwitchPhoneRef.set false
  return (dirty, autoSw)

def getUiStatus : BaseIO (Bool × Bool × UInt8 × UInt32 × UInt32 × Bool × UInt64 × UInt64) := do
  let regSt ← regStateRef.get
  let cs ← callStateRef.get
  let sipOk := regSt == 2
  let inCall := cs == 1 || cs == 2 || cs == 3 || cs == 5
  let el ← callElapsedRef.get
  let rtpTot := (← rtpRxPktsRef.get) + (← rtpTxPktsRef.get)
  let aud ← audioInitDoneRef.get
  let bcd ← callerBcdRef.get
  let clen ← callerLenRef.get
  return (sipOk, inCall, cs, el, rtpTot, aud, bcd, clen)

def getCallState : BaseIO UInt8 := callStateRef.get

def statusString : BaseIO String := do
  let rSt ← regStateRef.get
  let cs ← callStateRef.get
  let rxP ← rtpRxPktsRef.get
  let txP ← rtpTxPktsRef.get
  let el ← callElapsedRef.get
  let aud ← audioInitDoneRef.get
  return "SIP STATUS: reg=" ++ Nat.repr rSt.toNat ++
    " state=" ++ Nat.repr cs.toNat ++
    " rtpRx=" ++ Nat.repr rxP.toNat ++
    " rtpTx=" ++ Nat.repr txP.toNat ++
    " elapsed=" ++ Nat.repr el.toNat ++
    " audio=" ++ (if aud then "1" else "0") ++ "\n"

end VoiceCall

end SiloEl2
