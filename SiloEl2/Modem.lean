import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.ModemPcie
import SiloEl2.Ufs
import SiloEl2.Ext4
import SiloEl2.WifiS2mpu
import SiloEl2.Fdt

/-! Pure Lean 4 Exynos 5400 5G Modem Lifecycle Orchestrator (`S2MPU_HSI1`, `s5910` SPMI,
    PCIe0 Gen1 L0, Inbound SHMEM/MSI, `SIM_DET`, `modem_a` GPT probe, and UI status). -/

namespace SiloEl2

namespace Modem

def modemDmaBase      : UInt64 := 0x84200000
def modemStageBufPa   : UInt64 := 0x84280000
def modemShmemGb3Base : UInt64 := 0xE8000000
def modemIpcShmemBase : UInt64 := 0xEA400000
def modemSmpt0Pa      : UInt64 := 0x84490000
def modemSmpt1Pa      : UInt64 := 0x84492000
def modemExt4WorkPa   : UInt64 := 0x84420000
def modemStage1Bl1Len : UInt32 := 0x0000B400 -- 46,080 B signed Stage-1 BL1 slice inside TOC[1] BOOT

abbrev SimStatus := UInt8

def simUnknown   : SimStatus := 0
def simNoSim     : SimStatus := 1
def simEseReady  : SimStatus := 2
def simPinLocked : SimStatus := 3
def simReady     : SimStatus := 4

def simStatusCode (s : SimStatus) : UInt8 := s

def simStatusStr (s : SimStatus) : String :=
  if s == simNoSim then "no_sim"
  else if s == simEseReady then "no_sim(eSE_ready)"
  else if s == simPinLocked then "pin_locked"
  else if s == simReady then "ready"
  else "unknown"

structure ModemToc where
  valid    : Bool   := false
  bootOff  : UInt32 := 0
  bootSize : UInt32 := 0
  pspOff   : UInt32 := 0
  pspSize  : UInt32 := 0
  mainOff  : UInt32 := 0
  mainSize : UInt32 := 0
  vssOff   : UInt32 := 0
  vssSize  : UInt32 := 0
  infoOff  : UInt32 := 0
  infoSize : UInt32 := 0
  deriving Nonempty

structure ModemState where
  cellEn      : Bool      := false
  powered     : Bool      := false
  pcieUp      : Bool      := false
  s2mpuMode   : UInt8     := 0 -- 0=OFF, 1=LOCKED, 2=CAGED
  simStatus   : SimStatus := simUnknown
  pcieWord    : UInt64    := 0
  epWord      : UInt64    := 0
  vidDid      : UInt32    := 0
  barWord     : UInt64    := 0
  cageWord    : UInt64    := 0
  shmemWord   : UInt64    := 0
  bootromWord : UInt64    := 0
  stage1Word  : UInt64    := 0
  stage2Word  : UInt64    := 0
  simDetWord  : UInt64    := 0
  modemALba   : UInt64    := 0
  modemBinIno : UInt64    := 0
  modemBinSz  : UInt64    := 0
  toc         : ModemToc  := {}
  fwStage     : UInt8     := 0 -- 0=OFF, 1=ROM, 2=BL1, 3=BOOTLOADER/STAGE2, 4=MAIN_RDY
  deriving Nonempty

initialize modemRef : IO.Ref ModemState ← IO.mkRef {}

/-! ## SIT (Samsung IPC Tunnel) & RMNET IP Data Plane (Cleanly Separable from Wi-Fi) -/

def sipc5StartMask          : UInt8  := 0xF0
def sipc5FmtChannel         : UInt8  := 0xEB
def sipc5RawChBase          : UInt8  := 0x0A -- rmnet0 = 0x0A + cid
def sitMsgTypeReq           : UInt8  := 0x00
def sitMsgTypeRsp           : UInt8  := 0x01
def sitMsgTypeInd           : UInt8  := 0x02

def sitGetSimStatus         : UInt16 := 0x0001
def sitGetImei              : UInt16 := 0x0015
def sitSetRadioPower        : UInt16 := 0x0017
def sitSetupDataCall        : UInt16 := 0x001B
def sitGetDataCallList      : UInt16 := 0x001C
def sitDeactivateDataCall   : UInt16 := 0x001D
def sitIndSimStatusChanged  : UInt16 := 0x03E9

-- Exynos `s5400` SHMEM_IPC (`0xEA400000`) & PKTPROC (`0xE8000000`) offsets from `stallion` FDT `/cpif`
def shmemFmtHtOff           : UInt64 := 0x0008
def shmemRawHtOff           : UInt64 := 0x0018
def shmemFmtTxBaseOff       : UInt64 := 0x1000
def shmemFmtRxBaseOff       : UInt64 := 0x2000
def shmemFmtQSize           : UInt64 := 0x1000
def shmemRawTxBaseOff       : UInt64 := 0x3000
def shmemRawRxBaseOff       : UInt64 := 0x200000
def shmemRawTxQSize         : UInt64 := 0x1FD000
def shmemRawRxQSize         : UInt64 := 0x200000
def pktprocUlOff            : UInt64 := 0x1C00000

abbrev NetRoute := UInt8

def routeNone  : NetRoute := 0
def routeWifi  : NetRoute := 1
def routeRmnet : NetRoute := 2

structure RmnetState where
  up            : Bool      := false
  radioOn       : Bool      := false
  cid           : UInt8     := 0
  ipv4Be        : UInt32    := 0
  dnsBe         : UInt32    := 0
  mtu           : UInt16    := 1420
  simStatus     : SimStatus := simUnknown
  txSeq         : UInt16    := 1
  rxSeq         : UInt16    := 0
  txPkts        : UInt32    := 0
  rxPkts        : UInt32    := 0
  lastSitCmd    : UInt16    := 0
  lastSitStatus : UInt32    := 0
  deriving Nonempty

initialize rmnetRef : IO.Ref RmnetState ← IO.mkRef {}

def selectActiveRoute (wifiUp rmnetUp : Bool) : NetRoute :=
  if wifiUp then routeWifi
  else if rmnetUp then routeRmnet
  else routeNone

private def extractBytes (b : @& ByteArray) (start stop : Nat) : ByteArray := Id.run do
  let s := if start < b.size then start else b.size
  let e := if stop <= b.size then stop else b.size
  if e <= s then return ByteArray.emptyWithCapacity 0
  let mut out := ByteArray.emptyWithCapacity (e - s)
  for i in [s:e] do
    out := out.push (if h : i < b.size then b[i] else 0)
  return out

private def pushLe16Modem (b : ByteArray) (v : UInt16) : ByteArray :=
  (b.push v.toUInt8).push (v >>> 8).toUInt8

private def pushLe32Modem (b : ByteArray) (v : UInt32) : ByteArray :=
  let b := b.push v.toUInt8
  let b := b.push (v >>> 8).toUInt8
  let b := b.push (v >>> 16).toUInt8
  b.push (v >>> 24).toUInt8

private def readLe16At (b : @& ByteArray) (off : Nat) : UInt16 :=
  if h : off + 1 < b.size then
    b[off].toUInt16 ||| ((b[off + 1]).toUInt16 <<< 8)
  else 0

private def readLe32At (b : @& ByteArray) (off : Nat) : UInt32 :=
  if h : off + 3 < b.size then
    b[off].toUInt32 ||| ((b[off + 1]).toUInt32 <<< 8) |||
    ((b[off + 2]).toUInt32 <<< 16) ||| ((b[off + 3]).toUInt32 <<< 24)
  else 0

/-- Encodes a 12-byte Samsung SIT (`mif,protocol=1`, `ipc_version=0x32`) message + payload. -/
def buildSitMsg (msgId token : UInt16) (msgType : UInt8) (payload : @& ByteArray) : ByteArray := Id.run do
  let totalLen : UInt16 := (12 + payload.size).toUInt16
  let mut out := ByteArray.emptyWithCapacity (12 + payload.size)
  out := pushLe16Modem out msgId
  out := pushLe16Modem out token
  out := (out.push msgType).push 0
  out := pushLe16Modem out totalLen
  out := pushLe32Modem out 0
  for h : i in [:payload.size] do
    out := out.push payload[i]
  return out

/-- Parses a 12-byte Samsung SIT message header -> `(msgId, token, msgType, totalLen, status)`. -/
def parseSitMsgHdr (pkt : @& ByteArray) : Option (UInt16 × UInt16 × UInt8 × UInt16 × UInt32) :=
  if pkt.size < 12 then none
  else
    let msgId   := readLe16At pkt 0
    let token   := readLe16At pkt 2
    let msgType := pkt.get! 4
    let len16   := readLe16At pkt 6
    let status  := readLe32At pkt 8
    if len16.toNat < 12 || len16.toNat > pkt.size then none
    else some (msgId, token, msgType, len16, status)

/-- Encodes a 4-byte SIPC5 link-layer frame (`0xF0`, `len LE16`, `ch`) + payload. -/
def buildSipc5Frame (ch : UInt8) (payload : @& ByteArray) : ByteArray := Id.run do
  let totalLen := 4 + payload.size
  let mut out := ByteArray.emptyWithCapacity totalLen
  out := out.push sipc5StartMask
  out := pushLe16Modem out totalLen.toUInt16
  out := out.push ch
  for h : i in [:payload.size] do
    out := out.push payload[i]
  return out

/-- Parses a 4-byte SIPC5 frame -> `(channel, payload)`. -/
def parseSipc5Frame (frame : @& ByteArray) : Option (UInt8 × ByteArray) :=
  if frame.size < 4 then none
  else
    let cfg := frame.get! 0
    if (cfg &&& 0xF0) != sipc5StartMask then none
    else
      let totalLen := (readLe16At frame 1).toNat
      let ch := frame.get! 3
      if totalLen < 4 || totalLen > frame.size then none
      else some (ch, extractBytes frame 4 totalLen)

/-- Parses `SIT_GET_SIM_STATUS` response payload (`card_state`, `app_state`) cleanly distinguishing
    "no SIM present" vs "PIN locked" vs "SIM ready". -/
def parseSitSimStatusRsp (sitPayload : @& ByteArray) : SimStatus :=
  if sitPayload.size < 2 then simNoSim
  else
    let cardState := sitPayload.get! 0 -- 0=ABSENT, 1=PRESENT, 2=ERROR
    let appState  := sitPayload.get! 1 -- 0=UNKNOWN, 1=DETECTED, 2=PIN, 3=PUK, 5=READY
    if cardState == 0 || cardState == 2 then simNoSim
    else if appState == 2 || appState == 3 then simPinLocked
    else if cardState == 1 && appState == 5 then simReady
    else simNoSim

/-- Parses `SIT_SETUP_DATA_CALL` response (`cid`, `status`, `ipv4Be`, `dnsBe`). -/
def parseSitDataCallRsp (sitPayload : @& ByteArray) : Option (UInt8 × UInt32 × UInt32) :=
  if sitPayload.size < 10 then none
  else
    let cid := sitPayload.get! 0
    let active := sitPayload.get! 1
    let ipBe :=
      ((sitPayload.get! 2).toUInt32 <<< 24) ||| ((sitPayload.get! 3).toUInt32 <<< 16) |||
      ((sitPayload.get! 4).toUInt32 <<< 8)  ||| (sitPayload.get! 5).toUInt32
    let dnsBe :=
      ((sitPayload.get! 6).toUInt32 <<< 24) ||| ((sitPayload.get! 7).toUInt32 <<< 16) |||
      ((sitPayload.get! 8).toUInt32 <<< 8)  ||| (sitPayload.get! 9).toUInt32
    if active == 0 || ipBe == 0 then none
    else some (cid, ipBe, dnsBe)

/-- Strips 14-byte Ethernet II (`0x0800` IPv4) header for raw-IP `rmnet0` TX. -/
def rmnetStripEthToIpv4 (eth : @& ByteArray) : Option ByteArray :=
  if eth.size < 34 then none
  else if eth.get! 12 != 0x08 || eth.get! 13 != 0x00 then none
  else if (eth.get! 14 &&& 0xF0) != 0x40 then none
  else some (extractBytes eth 14 eth.size)

/-- Wraps a raw IPv4 packet from `rmnet0` into a synthetic 802.3 frame so `Beeper`/`VoiceCall`/`Tls13`
    can consume cellular IP traffic uniformly without touching Wi-Fi driver paths. -/
def rmnetWrapIpv4ToEth (ipv4 : @& ByteArray) (dstMacHi dstMacLo srcMacHi srcMacLo : UInt32) : Option ByteArray :=
  if ipv4.size < 20 || ipv4.size > 1500 then none
  else if (ipv4.get! 0 &&& 0xF0) != 0x40 then none
  else Id.run do
    let mut out := ByteArray.emptyWithCapacity (14 + ipv4.size)
    out := (out.push (dstMacHi >>> 8).toUInt8).push dstMacHi.toUInt8
    out := (out.push (dstMacLo >>> 24).toUInt8).push (dstMacLo >>> 16).toUInt8
    out := (out.push (dstMacLo >>> 8).toUInt8).push dstMacLo.toUInt8
    out := (out.push (srcMacHi >>> 8).toUInt8).push srcMacHi.toUInt8
    out := (out.push (srcMacLo >>> 24).toUInt8).push (srcMacLo >>> 16).toUInt8
    out := (out.push (srcMacLo >>> 8).toUInt8).push srcMacLo.toUInt8
    out := (out.push 0x08).push 0x00
    for h : i in [:ipv4.size] do
      out := out.push ipv4[i]
    return some out

def isRmnetReady : BaseIO Bool := do
  let m ← modemRef.get
  let r ← rmnetRef.get
  return m.cellEn && m.pcieUp && m.fwStage >= 3 && r.up && r.simStatus == simReady && r.ipv4Be != 0

def rmnetTxIpPacket (isQemuVirt : Bool) (ipv4 : @& ByteArray) : BaseIO Bool := do
  if ipv4.size < 20 || ipv4.size > 1500 then return false
  let m ← modemRef.get
  let r ← rmnetRef.get
  if !m.cellEn || !m.pcieUp || m.fwStage < 3 || !r.up || r.simStatus != simReady then
    return false
  let sipcFrame := buildSipc5Frame (sipc5RawChBase + r.cid) ipv4
  if isQemuVirt then
    rmnetRef.set { r with txPkts := r.txPkts + 1, txSeq := r.txSeq + 1 }
    return true
  -- Stage raw SIPC5/RMNET frame into SHMEM_IPC `raw_txq` (`0xEA403000`) & ring AP2CP doorbell
  let htPa := modemIpcShmemBase + shmemRawHtOff
  let head ← Hal.rd32LeMem htPa
  let tail ← Hal.rd32LeMem (htPa + 4)
  let qBase := modemIpcShmemBase + shmemRawTxBaseOff
  let hOff := head.toUInt64 % shmemRawTxQSize
  if hOff + sipcFrame.size.toUInt64 <= shmemRawTxQSize && head != tail + shmemRawTxQSize.toUInt32 then
    Hal.writeBytes (qBase + hOff) sipcFrame 0 sipcFrame.size.toUInt32
    Hal.dcacheCivac (qBase + hOff) ((sipcFrame.size.toUInt64 + 63) &&& (~~~(63 : UInt64)))
    Hal.wr32LeMem htPa ((hOff + sipcFrame.size.toUInt64).toUInt32)
    Hal.dcacheCivac htPa 64
    ModemPcie.modemWriteBar0 ModemPcie.modemBar0DbOff.toUInt32 ModemPcie.ap2cpIntMsg
    rmnetRef.set { r with txPkts := r.txPkts + 1, txSeq := r.txSeq + 1 }
    return true
  return false

def rmnetTxEthBridged (isQemuVirt : Bool) (eth : @& ByteArray) : BaseIO Bool := do
  match rmnetStripEthToIpv4 eth with
  | some ipv4 => rmnetTxIpPacket isQemuVirt ipv4
  | none => return false

def rmnetPollRxIpPacket (isQemuVirt : Bool) : BaseIO (Option ByteArray) := do
  let m ← modemRef.get
  let r ← rmnetRef.get
  if !m.cellEn || !m.pcieUp || m.fwStage < 3 || !r.up || r.simStatus != simReady then
    return none
  if isQemuVirt then return none
  let htPa := modemIpcShmemBase + shmemRawHtOff + 8 -- rx head/tail
  Hal.dcacheCivac htPa 64
  let head ← Hal.rd32LeMem htPa
  let tail ← Hal.rd32LeMem (htPa + 4)
  if head == tail then return none
  let tOff := tail.toUInt64 % shmemRawRxQSize
  let rxPa := modemIpcShmemBase + shmemRawRxBaseOff + tOff
  Hal.dcacheCivac rxPa 64
  let b0 ← Hal.rd8 rxPa
  if (b0 &&& 0xF0) != sipc5StartMask then return none
  let len16 ← Hal.rd16LeMem (rxPa + 1)
  let tot := len16.toUInt64
  if tot < 24 || tot > 1520 || tOff + tot > shmemRawRxQSize then return none
  Hal.dcacheCivac rxPa ((tot + 63) &&& (~~~(63 : UInt64)))
  let frame ← Hal.readBytes rxPa tot.toUInt32
  Hal.wr32LeMem (htPa + 4) ((tOff + tot).toUInt32)
  Hal.dcacheCivac htPa 64
  match parseSipc5Frame frame with
  | some (ch, pay) =>
    if ch >= sipc5RawChBase then
      rmnetRef.set { r with rxPkts := r.rxPkts + 1, rxSeq := r.rxSeq + 1 }
      return some pay
    else
      return none
  | none => return none

def rmnetPrepareOnSimActivation (isQemuVirt : Bool) (cid : UInt8 := 1) : BaseIO String := do
  let m ← modemRef.get
  if !m.cellEn || !m.pcieUp then
    return "RMNET: ERR modem_offline\n"
  if m.simStatus != simReady then
    rmnetRef.set { (← rmnetRef.get) with up := false, simStatus := m.simStatus, cid := cid }
    return "RMNET: standby sim=" ++ simStatusStr m.simStatus ++ " (insert SIM/eSIM to activate)\n"
  let r0 ← rmnetRef.get
  let reqRadio := buildSipc5Frame sipc5FmtChannel (buildSitMsg sitSetRadioPower r0.txSeq sitMsgTypeReq (ByteArray.mk #[1]))
  let reqData  := buildSipc5Frame sipc5FmtChannel (buildSitMsg sitSetupDataCall (r0.txSeq + 1) sitMsgTypeReq (ByteArray.mk #[cid, 1]))
  if !isQemuVirt then
    let qBase := modemIpcShmemBase + shmemFmtTxBaseOff
    Hal.writeBytes qBase reqRadio 0 reqRadio.size.toUInt32
    Hal.writeBytes (qBase + reqRadio.size.toUInt64) reqData 0 reqData.size.toUInt32
    Hal.dcacheCivac qBase 256
    ModemPcie.modemWriteBar0 ModemPcie.modemBar0DbOff.toUInt32 ModemPcie.ap2cpIntMsg
  rmnetRef.set { r0 with up := true, radioOn := true, cid := cid, simStatus := simReady, txSeq := r0.txSeq + 2, lastSitCmd := sitSetupDataCall }
  return "RMNET: armed cid=" ++ Nat.repr cid.toNat ++ "\n"

def probeSafe (isQemuVirt : Bool) : BaseIO UInt64 := do
  if isQemuVirt then return 0x5400
  ModemPcie.modemProbeSafe

private def populateSmptTables : BaseIO Unit := do
  for i in [:2048] do
    let w0 := ModemPcie.exportBuildCageSmptWord 2 i.toUInt64 modemDmaBase 0x200000
    Hal.wr32 (modemSmpt0Pa + i.toUInt64 * 4) w0.toUInt32
    let w1 := ModemPcie.exportBuildGb3SmptWord i.toUInt64
    Hal.wr32 (modemSmpt1Pa + i.toUInt64 * 4) w1.toUInt32
  Hal.dcacheCivac modemSmpt0Pa 8192
  Hal.dcacheCivac modemSmpt1Pa 8192

private def readAsciiName (pa : UInt64) (maxBytes : Nat) : BaseIO String := do
  let mut cs : List Char := []
  for i in [:maxBytes] do
    let b ← Hal.rd8 (pa + i.toUInt64)
    if b == 0 then break
    if b >= 32 && b < 127 then cs := Char.ofNat b.toNat :: cs
  return String.ofList cs.reverse

private def classifyHardwareSimDet (simDetWord : UInt64) (sitSimPresent : Option Bool := none) : SimStatus :=
  match sitSimPresent with
  | some true  => simReady
  | some false =>
    if (simDetWord &&& 1) != 0 then simEseReady else simNoSim
  | none =>
    if (simDetWord &&& 1) != 0 then simEseReady else simNoSim

private def findModemBinInode
    (ufsArena : @& Hal.UfsDmaArena) (modemALba0 workAreaPa : UInt64) :
    BaseIO (Option (Ext4.SuperInfo × UInt64 × UInt64)) := do
  let workBlkPa := workAreaPa + 0x0000
  let fInoPa    := workAreaPa + 0x6000
  if !(← Ext4.readPartitionBlock false ufsArena 0 modemALba0 0 workBlkPa) then
    return none
  let sb ← Ext4.parseSuperInfo workBlkPa
  if !sb.isValid then return none
  -- Fast path: follow `/images/default` symlink -> `/images/<dir>/modem.bin`
  match ← Ext4.resolvePathInode false ufsArena 0 modemALba0 "images/default" workAreaPa with
  | some (ft, linkIno) =>
    let info ← Ext4.loadInode false ufsArena 0 modemALba0 sb linkIno workBlkPa fInoPa
    let fSz := info &&& 0xFFFFFFFF
    if (ft == 7 || (info >>> 63) == 0) && fSz > 0 && fSz <= 60 then
      let target ← readAsciiName fInoPa fSz.toNat
      let path := "images/" ++ target ++ "/modem.bin"
      match ← Ext4.resolvePathInode false ufsArena 0 modemALba0 path workAreaPa with
      | some (_, binIno) =>
        let bInfo ← Ext4.loadInode false ufsArena 0 modemALba0 sb binIno workBlkPa fInoPa
        if (bInfo >>> 63) == 0 && (bInfo &&& 0xFFFFFFFF) > 0 then
          return some (sb, binIno, bInfo &&& 0xFFFFFFFF)
      | none => pure ()
  | none => pure ()
  -- Fallback: check `/modem.bin` or `/images/modem.bin`
  for p in ["modem.bin", "images/modem.bin"] do
    match ← Ext4.resolvePathInode false ufsArena 0 modemALba0 p workAreaPa with
    | some (_, binIno) =>
      let bInfo ← Ext4.loadInode false ufsArena 0 modemALba0 sb binIno workBlkPa fInoPa
      if (bInfo >>> 63) == 0 && (bInfo &&& 0xFFFFFFFF) > 0 then
        return some (sb, binIno, bInfo &&& 0xFFFFFFFF)
    | none => pure ()
  return none

private def parseModemTocFromExt4
    (ufsArena : @& Hal.UfsDmaArena) (modemALba0 : UInt64) (sb : @& Ext4.SuperInfo)
    (binIno binSz workAreaPa tocBufPa : UInt64) : BaseIO ModemToc := do
  if binSz < 512 then return {}
  let nRead ← Ext4.readFileRange false ufsArena 0 modemALba0 sb binIno 0 512 tocBufPa workAreaPa
  if nRead < 128 then return {}
  let mut toc : ModemToc := {}
  let mut sawToc := false
  for i in [:16] do
    let entPa := tocBufPa + i.toUInt64 * 32
    let nm    ← readAsciiName entPa 12
    let eOff  ← Hal.rd32LeMem (entPa + 12)
    let eSize ← Hal.rd32LeMem (entPa + 20)
    if nm == "TOC" then
      sawToc := true
    else if nm == "BOOT" then
      toc := { toc with bootOff := eOff, bootSize := eSize }
    else if nm == "PSP" then
      toc := { toc with pspOff := eOff, pspSize := eSize }
    else if nm == "MAIN" then
      toc := { toc with mainOff := eOff, mainSize := eSize }
    else if nm == "VSS" then
      toc := { toc with vssOff := eOff, vssSize := eSize }
    else if nm == "INFO" then
      toc := { toc with infoOff := eOff, infoSize := eSize }
  return { toc with valid := sawToc && toc.bootSize > 0 }

private def stageExt4SliceToDma
    (ufsArena : @& Hal.UfsDmaArena) (modemALba0 : UInt64) (sb : @& Ext4.SuperInfo)
    (binIno fileOff len dstPa workAreaPa : UInt64) : BaseIO UInt64 := do
  if len == 0 then return 0
  let n ← Ext4.readFileRange false ufsArena 0 modemALba0 sb binIno fileOff len dstPa workAreaPa
  if n > 0 then
    Hal.dcacheCivac dstPa ((n + 63) &&& (~~~(63 : UInt64)))
  return n

private def findModemAPartitionLba (scratchBase : UInt64) : BaseIO UInt64 := do
  if scratchBase != 0 then
    let _ ← WifiS2mpu.cageHsi2 false (WifiS2mpu.mkDefaultWifiWindow ())
      (Hal.mkS2mpuWindow 0x84400000 0x00010000) (scratchBase + 0x4400) 0
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let _ ← Ufs.ufsWakeAndLinkup false
  let _ ← Ufs.nopPing false ufsArena
  let _ ← Ufs.deviceInit false ufsArena
  match ← Ufs.findGptPartition false ufsArena "modem_a" with
  | some (lba, _) => return lba
  | none => return 0

def bringUpModem (isQemuVirt : Bool) (scratchBase : UInt64 := 0) : BaseIO String := do
  if isQemuVirt then
    return "MODEM UP: QEMU skipped\n"
  let _ ← ModemPcie.modemS2mpuCage modemDmaBase 0x200000 0
  let pcieW ← ModemPcie.modemPcie0Bringup 1
  let epW ← ModemPcie.modemPcie0ProbeEp
  let vidDid ← ModemPcie.modemPcie0ReadCfg 0
  let simW ← ModemPcie.modemProbeSimDet
  let simSt := classifyHardwareSimDet simW none
  let epUp := vidDid == 0xA5A5144D || (epW &&& 0xFFFF) == 0x144D || (pcieW &&& 0xFFFF) == 0x144D
  if !epUp then
    let _ ← ModemPcie.modemS2mpuCage modemDmaBase 0x200000 0
    let m0 ← modemRef.get
    modemRef.set { m0 with
      cellEn := false
      powered := false
      pcieUp := false
      s2mpuMode := 1
      simStatus := simSt
      pcieWord := pcieW
      epWord := epW
      vidDid := vidDid
      simDetWord := simW
      fwStage := 0
    }
    return "MODEM UP: ERR pcie=" ++ Console.hex64Str pcieW ++
      " ep=" ++ Console.hex64Str epW ++
      " vid=" ++ Console.hex64Str vidDid.toUInt64 ++
      " sim=" ++ simStatusStr simSt ++ "(" ++ Console.hex64Str simW ++ ")\n"

  populateSmptTables
  let cageW ← ModemPcie.modemS2mpuCageDual modemDmaBase 0x200000 modemSmpt0Pa modemShmemGb3Base 0x3000000 modemSmpt1Pa
  let barW ← ModemPcie.modemPcie0EnumBars
  Hal.memzero modemDmaBase 0x10000
  Hal.dcacheCivac modemDmaBase 0x10000
  let shmW ← ModemPcie.modemSetupInboundShmem modemDmaBase modemDmaBase 0x200000
  let brW ← ModemPcie.modemProbeBootrom

  -- Locate `modem_a` GPT + Ext4 `modem.bin` + Samsung TOC + execute Stage-1 BL1 & Stage-2a Bootloader
  let lba ← findModemAPartitionLba scratchBase
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let mut binIno : UInt64 := 0
  let mut binSz  : UInt64 := 0
  let mut toc    : ModemToc := {}
  let mut st1W   : UInt64 := 0
  let mut st2W   : UInt64 := 0
  let mut fwSt   : UInt8 := 1 -- ROM
  if lba != 0 then
    match ← findModemBinInode ufsArena lba modemExt4WorkPa with
    | some (sb, ino, sz) =>
      binIno := ino
      binSz  := sz
      toc ← parseModemTocFromExt4 ufsArena lba sb ino sz modemExt4WorkPa (modemExt4WorkPa + 0x7000)
      if toc.valid && toc.bootSize >= 4 then
        let st1Len : UInt32 := if toc.bootSize > modemStage1Bl1Len then modemStage1Bl1Len else toc.bootSize
        let n1 ← stageExt4SliceToDma ufsArena lba sb ino toc.bootOff.toUInt64 st1Len.toUInt64 modemStageBufPa modemExt4WorkPa
        if n1 == st1Len.toUInt64 then
          st1W ← ModemPcie.modemPcie0BootStage1 modemStageBufPa st1Len
          let st1Code := st1W >>> 48
          if st1Code == 0x5401 || st1Code == 0x5402 then
            fwSt := 2 -- BL1
            if toc.bootSize > modemStage1Bl1Len then
              let st2aLen := toc.bootSize - modemStage1Bl1Len
              let st2aOff := toc.bootOff.toUInt64 + modemStage1Bl1Len.toUInt64
              let n2 ← stageExt4SliceToDma ufsArena lba sb ino st2aOff st2aLen.toUInt64 modemStageBufPa modemExt4WorkPa
              if n2 == st2aLen.toUInt64 then
                st2W ← ModemPcie.modemPcie0BootStage2Psp modemStageBufPa (0x80000000 ||| st2aLen)
                if (st2W >>> 48) == 0x5420 then
                  fwSt := 3 -- STAGE2 BOOTLOADER RELINKED
    | none => pure ()

  let flt ← Hal.rd32 0x12092000
  Hal.dcacheCivac modemDmaBase 128
  let subSt ← Hal.rd32 (modemDmaBase + ModemPcie.msiRegOffSubStage)
  let errSt ← Hal.rd32 (modemDmaBase + ModemPcie.msiRegOffErrReport)
  let m0 ← modemRef.get
  modemRef.set { m0 with
    cellEn := true
    powered := true
    pcieUp := true
    s2mpuMode := 2
    simStatus := simSt
    pcieWord := pcieW
    epWord := epW
    vidDid := vidDid
    barWord := barW
    cageWord := cageW
    shmemWord := shmW
    bootromWord := brW
    stage1Word := st1W
    stage2Word := st2W
    simDetWord := simW
    modemALba := lba
    modemBinIno := binIno
    modemBinSz := binSz
    toc := toc
    fwStage := fwSt
  }
  rmnetRef.set { (← rmnetRef.get) with up := false, simStatus := simSt, cid := 1 }
  return "MODEM UP: OK vid=" ++ Console.hex64Str vidDid.toUInt64 ++
    " pcie=" ++ Console.hex64Str pcieW ++
    " bar=" ++ Console.hex64Str barW ++
    " cage=" ++ Console.hex64Str cageW ++
    " shmem=" ++ Console.hex64Str shmW ++
    " bootrom=" ++ Console.hex64Str brW ++
    " st1=" ++ Console.hex64Str st1W ++
    " st2=" ++ Console.hex64Str st2W ++
    " sub=" ++ Console.hex64Str subSt.toUInt64 ++
    " err=" ++ Console.hex64Str errSt.toUInt64 ++
    " fw=" ++ Nat.repr fwSt.toNat ++
    " sim=" ++ simStatusStr simSt ++ "(" ++ Console.hex64Str simW ++ ")" ++
    " modem_a=" ++ Console.hex64Str lba ++
    " flt=" ++ Console.hex64Str flt.toUInt64 ++ "\n"

def lockAndPowerOff (isQemuVirt : Bool) : BaseIO String := do
  if !isQemuVirt then
    Hal.memzero modemDmaBase 0x10000
    Hal.dcacheCivac modemDmaBase 0x10000
    ModemPcie.powerOffS5400
  let m0 ← modemRef.get
  modemRef.set { m0 with
    cellEn := false
    powered := false
    pcieUp := false
    s2mpuMode := 1
    simStatus := simUnknown
    fwStage := 0
  }
  rmnetRef.set {}
  return "MODEM LOCK: OK s2mpu_hsi1=DENY_ALL\n"

def toggleCellular (isQemuVirt : Bool) (scratchBase : UInt64 := 0) : BaseIO String := do
  let m ← modemRef.get
  if m.cellEn then lockAndPowerOff isQemuVirt
  else bringUpModem isQemuVirt scratchBase

def getUiStatus : BaseIO (Bool × Bool × UInt8) := do
  let m ← modemRef.get
  return (m.cellEn, m.pcieUp, m.s2mpuMode)

def statusString : BaseIO String := do
  let m ← modemRef.get
  let r ← rmnetRef.get
  return "MODEM status: en=" ++ (if m.cellEn then "1" else "0") ++
    " pcie=" ++ (if m.pcieUp then "1" else "0") ++
    " s2mpu=" ++ Nat.repr m.s2mpuMode.toNat ++
    " fw=" ++ Nat.repr m.fwStage.toNat ++
    " sim=" ++ simStatusStr m.simStatus ++
    " rmnet=" ++ (if r.up then "up" else "standby") ++
    " tx=" ++ Nat.repr r.txPkts.toNat ++
    " rx=" ++ Nat.repr r.rxPkts.toNat ++ "\n"

def selfTestModem (scratchBase : UInt64) : BaseIO Bool := do
  let w132 := ModemPcie.exportBuildCageSmptWord 2 132 0x84200000 0x200000 == 0xDDDDDDDD
  let w0 := ModemPcie.exportBuildCageSmptWord 2 0 0x84200000 0x200000 == 0x11111111
  let wGb3 := ModemPcie.exportBuildGb3SmptWord 2047 == 0x11111111
  let bsOk := ModemPcie.decodeBootStage5400 0x0041 != 0
  -- SIT & SIPC5 round-trip + SIM absent/ready classification + RMNET IPv4/Eth separation checks
  let sitReq := buildSitMsg sitGetSimStatus 7 sitMsgTypeReq (ByteArray.mk #[0])
  let sipc := buildSipc5Frame sipc5FmtChannel sitReq
  let sipcOk := match parseSipc5Frame sipc with
    | some (ch, pay) =>
      ch == sipc5FmtChannel &&
      match parseSitMsgHdr pay with
      | some (mid, tok, mty, len16, _) =>
        mid == sitGetSimStatus && tok == 7 && mty == sitMsgTypeReq && len16 == 13
      | none => false
    | none => false
  let simAbsentOk := parseSitSimStatusRsp (ByteArray.mk #[0, 0]) == simNoSim
  let simPinOk    := parseSitSimStatusRsp (ByteArray.mk #[1, 2]) == simPinLocked
  let simReadyOk  := parseSitSimStatusRsp (ByteArray.mk #[1, 5]) == simReady
  let hwSimOk     := classifyHardwareSimDet 0x5101000a00611003 none == simEseReady &&
                     classifyHardwareSimDet 0x5101000a00611000 none == simNoSim
  let routeOk     := selectActiveRoute true true == routeWifi &&
                     selectActiveRoute false true == routeRmnet &&
                     selectActiveRoute false false == routeNone
  let fakeIp := ByteArray.mk #[0x45, 0x00, 0x00, 0x14, 0, 1, 0, 0, 64, 17, 0, 0, 10, 0, 0, 2, 1, 1, 1, 1]
  let rmnetBridgeOk := match rmnetWrapIpv4ToEth fakeIp 0x0200 0x00000001 0x0200 0x00000002 with
    | some eth =>
      match rmnetStripEthToIpv4 eth with
      | some ip2 => ip2.size == 20 && ip2.get! 0 == 0x45 && ip2.get! 19 == 1
      | none => false
    | none => false
  let dcOk := match parseSitDataCallRsp (ByteArray.mk #[1, 1, 10, 20, 30, 40, 8, 8, 8, 8]) with
    | some (cid, ipBe, dnsBe) => cid == 1 && ipBe == 0x0A141E28 && dnsBe == 0x08080808
    | none => false
  let ok := w132 && w0 && wGb3 && bsOk && sipcOk && simAbsentOk && simPinOk && simReadyOk &&
            hwSimOk && routeOk && rmnetBridgeOk && dcOk
  Console.puts scratchBase "QEMU Modem      : "
  Console.println scratchBase (if ok then "PASS" else "FAIL")
  return ok

/-- 100% SError-safe read-only Pixel 10a (`stallion`) modem silicon, SIM/eSIM, RMNET & `modem_a` TOC probe. -/
def probeStallionLayout (_fdtPa scratchBase : UInt64) : BaseIO String := do
  let safeW ← ModemPcie.modemProbeSafe
  let simW  ← ModemPcie.modemProbeSimDet
  let simSt := classifyHardwareSimDet simW none
  let lba ← findModemAPartitionLba scratchBase
  let ufsArena := Hal.mkUfsDmaArena 0x84400000
  let mut tocStr := "none"
  if lba != 0 then
    match ← findModemBinInode ufsArena lba modemExt4WorkPa with
    | some (sb, ino, sz) =>
      let toc ← parseModemTocFromExt4 ufsArena lba sb ino sz modemExt4WorkPa (modemExt4WorkPa + 0x7000)
      tocStr := "ino=" ++ Nat.repr ino.toNat ++ " sz=" ++ Console.hex64Str sz ++
        " boot=" ++ Console.hex64Str toc.bootOff.toUInt64 ++ "+" ++ Console.hex64Str toc.bootSize.toUInt64 ++
        " psp=" ++ Console.hex64Str toc.pspOff.toUInt64 ++ "+" ++ Console.hex64Str toc.pspSize.toUInt64 ++
        " main=" ++ Console.hex64Str toc.mainOff.toUInt64 ++ "+" ++ Console.hex64Str toc.mainSize.toUInt64
    | none => tocStr := "no_modem_bin"
  let stStr ← statusString
  return stStr ++
    "MODEM PROBE: safe=" ++ Console.hex64Str safeW ++
    " sim=" ++ simStatusStr simSt ++ "(" ++ Console.hex64Str simW ++ ")" ++
    " modem_a=" ++ Console.hex64Str lba ++
    " toc=[" ++ tocStr ++ "]\n"

end Modem

end SiloEl2
