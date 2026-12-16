import SiloHal
import SiloConsole
import SiloStage2

/-! Pure Lean 4 Silo Kexec Handoff (`SILOKX01`), BCM4390 L2 MsgBuf Data Plane,
    and Authenticated `SDV1` UDP/5111 Wi-Fi Dev Server. -/

namespace SiloEl2Core

namespace WifiKexec

def kexecKernelPa  : UInt64 := 0x87000000
def kexecKernelMax : UInt64 := 0x00180000
def kexecEl1Pa     : UInt64 := 0x87200000
def kexecEl1Max    : UInt64 := 0x00200000
def kexecHandoffPa : UInt64 := 0x87400000
def kexecHandoffSz : Nat    := 712
def kexecMagic     : UInt64 := 0x3130584B4F4C4953 -- "SILOKX01" LE

def wifiDmaBase    : UInt64 := 0x84000000
def rxPostRingPa   : UInt64 := wifiDmaBase + 0x60000
def rxCmplRingPa   : UInt64 := wifiDmaBase + 0x64000
def rxPool256Pa    : UInt64 := wifiDmaBase + 0x80000
def txFlowRing0Pa  : UInt64 := wifiDmaBase + 0x32000
def txDataPoolPa   : UInt64 := wifiDmaBase + 0x34000

def pcie1Cfg0Base  : UInt64 := 0x60FFE000

def sdv1Port       : UInt16 := 5111
def sdv1Magic      : UInt32 := 0x31564453 -- "SDV1" LE
def el1FbMagic     : UInt64 := 0x46314C454F4C4953 -- "SILOEL1F" LE
def l2MaxFrame     : Nat    := 1536

-- Handoff byte offsets (`sizeof(struct silo_kexec_handoff) == 712`)
private def hoKexecCnt   : UInt64 := 16
private def hoEl1Staged  : UInt64 := 20
private def hoDevKey     : UInt64 := 24
private def hoEl1Len     : UInt64 := 32
private def hoEl1Hash    : UInt64 := 40
private def hoPcie2Core  : UInt64 := 96
private def hoBooted     : UInt64 := 128
private def hoH2dWidxTcm : UInt64 := 136
private def hoD2hWidxTcm : UInt64 := 140
private def hoD2hRidxTcm : UInt64 := 144
private def hoDmaIdx     : UInt64 := 148
private def hoIdx2b      : UInt64 := 152
private def hoRev7       : UInt64 := 156
private def hoRxOffset   : UInt64 := 176
private def hoMac        : UInt64 := 180
private def hoRxpostWidx : UInt64 := 192
private def hoD2hTxRidx  : UInt64 := 194
private def hoD2hRxRidx  : UInt64 := 196
private def hoFlowWidx0  : UInt64 := 198
private def hoTxSlot     : UInt64 := 212
private def hoDhcpIp     : UInt64 := 216
private def hoDhcpMask   : UInt64 := 220
private def hoGwIp       : UInt64 := 224
private def hoDnsIp      : UInt64 := 228
private def hoMyMacHi    : UInt64 := 232
private def hoMyMacLo    : UInt64 := 236
private def hoGwMacHi    : UInt64 := 240
private def hoGwMacLo    : UInt64 := 244
private def hoChecksum   : UInt64 := 704

-- Shared L2 / Ctrl offsets (`ln_unikernel_abi.h`)
private def ctrlOff    : UInt64 := 0x00800
private def l2RxOff    : UInt64 := 0x08000
private def l2TxOff    : UInt64 := 0x18000
private def l2Slots    : UInt32 := 31 -- LN_UK_L2_RING_SLOTS - 1

structure WdevState where
  fdtPa       : UInt64
  runtimeBase : UInt64
  active      : Bool := false
  kexecCount  : UInt32 := 0
  devKey      : UInt64 := 0
  pcie2Core   : UInt64 := 0
  booted      : Bool := false
  dmaIdx      : Bool := true
  idx2b       : Bool := false
  rev7        : Bool := true
  dmaRxOffset : UInt32 := 0
  rxpostWidx  : UInt16 := 0
  d2hTxRidx   : UInt16 := 0
  d2hRxRidx   : UInt16 := 0
  flowWidx0   : UInt16 := 0
  txSlot      : UInt32 := 0
  dhcpIp      : UInt32 := 0
  dhcpMask    : UInt32 := 0
  gwIp        : UInt32 := 0
  dnsIp       : UInt32 := 0
  myMacHi     : UInt32 := 0
  myMacLo     : UInt32 := 0
  gwMacHi     : UInt32 := 0
  gwMacLo     : UInt32 := 0
  stageActive : Bool := false
  stageTarget : UInt32 := 0
  stageTotLen : UInt32 := 0
  stageMaxOff : UInt32 := 0
  stageExpHash : UInt64 := 0
  el1Ready    : Bool := false
  el1Len      : UInt32 := 0
  el1Hash     : UInt64 := 0
  kernReady   : Bool := false
  kernLen     : UInt32 := 0
  kernHash    : UInt64 := 0
  pendActive  : Bool := false
  pendCmd     : UInt8 := 0
  pendSeq     : UInt32 := 0
  pendArg0    : UInt32 := 0
  pendArg1    : UInt32 := 0
  pendPeerIp  : UInt32 := 0
  pendPort    : UInt16 := 0
  pendMacHi   : UInt32 := 0
  pendMacLo   : UInt32 := 0
  rawHandoff  : ByteArray := ByteArray.emptyWithCapacity 0
  h2dWidxTcm  : UInt32 := 0
  d2hWidxTcm  : UInt32 := 0
  d2hRidxTcm  : UInt32 := 0

-- ============================================================================
-- Pure Lean 4 MD5 + SDV1 HMAC-MD5 Auth64 (RFC 1321 + HMAC over FNV-1a64)
-- ============================================================================

private def md5Shifts : Array UInt32 := #[
  7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
  5,  9, 14, 20, 5,  9, 14, 20, 5,  9, 14, 20, 5,  9, 14, 20,
  4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
  6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
]

private def md5K : Array UInt32 := #[
  0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee, 0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
  0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be, 0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
  0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa, 0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
  0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed, 0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
  0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c, 0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
  0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05, 0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
  0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039, 0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
  0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1, 0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
]

private def rotl32 (x s : UInt32) : UInt32 :=
  (x <<< s) ||| (x >>> (32 - s))

def md5 (msg : ByteArray) : ByteArray := Id.run do
  let bitLen : UInt64 := msg.size.toUInt64 * 8
  let mut padded := msg.push 0x80
  while padded.size % 64 != 56 do
    padded := padded.push 0
  padded := Hal.baPushLe64 padded bitLen

  let mut a0 : UInt32 := 0x67452301
  let mut b0 : UInt32 := 0xefcdab89
  let mut c0 : UInt32 := 0x98badcfe
  let mut d0 : UInt32 := 0x10325476

  let blocks := padded.size / 64
  for blk in [:blocks] do
    let off := blk * 64
    let mut a := a0
    let mut b := b0
    let mut c := c0
    let mut d := d0
    for i in [:64] do
      let (f, g) :=
        if i < 16 then ((b &&& c) ||| ((~~~b) &&& d), i)
        else if i < 32 then ((d &&& b) ||| ((~~~d) &&& c), (5 * i + 1) % 16)
        else if i < 48 then (b ^^^ c ^^^ d, (3 * i + 5) % 16)
        else (c ^^^ (b ||| (~~~d)), (7 * i) % 16)
      let w := Hal.baRd32Le padded (off + g * 4)
      let tmp := a + f + md5K.getD i 0 + w
      a := d
      d := c
      c := b
      b := b + rotl32 tmp (md5Shifts.getD i 0)
    a0 := a0 + a
    b0 := b0 + b
    c0 := c0 + c
    d0 := d0 + d

  let out := ByteArray.emptyWithCapacity 16
  let out := Hal.baPushLe32 out a0
  let out := Hal.baPushLe32 out b0
  let out := Hal.baPushLe32 out c0
  Hal.baPushLe32 out d0

def wdevAuth64 (key : UInt64) (hdr20 pay : ByteArray) : UInt64 := Id.run do
  let ph := Hal.fnv1a64Bytes pay pay.size
  let mut inner := ByteArray.emptyWithCapacity 92
  for i in [:64] do
    let kb : UInt8 := if i < 8 then ((key >>> (i.toUInt64 * 8)) &&& 0xFF).toUInt8 else 0
    inner := inner.push (kb ^^^ 0x36)
  for i in [:20] do
    inner := inner.push (hdr20.get! i)
  inner := Hal.baPushLe64 inner ph
  let innerHash := md5 inner

  let mut outer := ByteArray.emptyWithCapacity 80
  for i in [:64] do
    let kb : UInt8 := if i < 8 then ((key >>> (i.toUInt64 * 8)) &&& 0xFF).toUInt8 else 0
    outer := outer.push (kb ^^^ 0x5C)
  for i in [:16] do
    outer := outer.push (innerHash.get! i)
  let outerHash := md5 outer
  return Hal.baRd64Le outerHash 0

def selfTestAuth64 (scratchBase : UInt64) : BaseIO Bool := do
  let mut hdr := ByteArray.emptyWithCapacity 20
  hdr := Hal.baPushLe32 hdr sdv1Magic
  hdr := (hdr.push 1).push 0
  hdr := Hal.baPushLe32 (ByteArray.emptyWithCapacity 0) 0 -- unused
  -- Rebuild exact 20B test header: magic(4), cmd=1, flags=0, paylen=4(LE16), seq=1(LE32), arg0=0, arg1=0
  let mut h20 := ByteArray.emptyWithCapacity 20
  h20 := Hal.baPushLe32 h20 sdv1Magic
  h20 := (h20.push 1).push 0
  h20 := (h20.push 4).push 0
  h20 := Hal.baPushLe32 h20 1
  h20 := Hal.baPushLe32 h20 0
  h20 := Hal.baPushLe32 h20 0
  let a0 := wdevAuth64 0x0123456789ABCDEF h20 "PING".toUTF8
  let ok := a0 == 0x0CA53BBF92F5BF30
  Console.puts scratchBase "QEMU WiFiDev/Kexec : "
  Console.puts scratchBase (if ok then "PASS auth=" else "FAIL auth=")
  Console.putHex64 scratchBase a0
  Console.println scratchBase ""
  return ok

-- ============================================================================
-- Kexec Handoff Restore / Capture (`SILOKX01` @ 0x87400000)
-- ============================================================================

def syncCtrlNet (sharedBase : UInt64) (w : WdevState) : BaseIO Unit := do
  if sharedBase == 0 then return ()
  let c := sharedBase + ctrlOff
  Hal.wr64 c 0x4C4E554B30303031
  Hal.wr8 (c + 28) ((w.myMacHi >>> 8) &&& 0xFF).toUInt8
  Hal.wr8 (c + 29) (w.myMacHi &&& 0xFF).toUInt8
  Hal.wr8 (c + 30) ((w.myMacLo >>> 24) &&& 0xFF).toUInt8
  Hal.wr8 (c + 31) ((w.myMacLo >>> 16) &&& 0xFF).toUInt8
  Hal.wr8 (c + 32) ((w.myMacLo >>> 8) &&& 0xFF).toUInt8
  Hal.wr8 (c + 33) (w.myMacLo &&& 0xFF).toUInt8
  Hal.wr8 (c + 34) (if w.booted && w.dhcpIp != 0 then 1 else 0)
  Hal.wr32 (c + 36) w.dhcpIp
  Hal.wr32 (c + 40) w.gwIp
  Hal.wr32 (c + 44) w.dhcpMask
  Hal.wr32 (c + 48) w.dnsIp
  Hal.dcacheCivac c 512

def tryRestoreHandoff (wRef : IO.Ref WdevState) (stRef : IO.Ref Stage2.TrapState) : BaseIO Bool := do
  Hal.dcacheCivac kexecHandoffPa 4096
  let magic ← Hal.rd64LeMem kexecHandoffPa
  let ver ← Hal.rd32LeMem (kexecHandoffPa + 8)
  let sz ← Hal.rd32LeMem (kexecHandoffPa + 12)
  if magic != kexecMagic || ver != 1 || sz.toNat != kexecHandoffSz then
    return false
  let csum ← Hal.fnv1a64Mem kexecHandoffPa 704
  let expCsum ← Hal.rd64LeMem (kexecHandoffPa + hoChecksum)
  if csum != expCsum then
    return false

  let raw ← Hal.readBytes kexecHandoffPa kexecHandoffSz.toUInt32
  let w ← wRef.get
  let booted := (← Hal.rd32LeMem (kexecHandoffPa + hoBooted)) != 0
  let w' : WdevState := { w with
    active      := booted
    kexecCount  := ← Hal.rd32LeMem (kexecHandoffPa + hoKexecCnt)
    devKey      := ← Hal.rd64LeMem (kexecHandoffPa + hoDevKey)
    pcie2Core   := ← Hal.rd64LeMem (kexecHandoffPa + hoPcie2Core)
    booted      := booted
    h2dWidxTcm  := ← Hal.rd32LeMem (kexecHandoffPa + hoH2dWidxTcm)
    d2hWidxTcm  := ← Hal.rd32LeMem (kexecHandoffPa + hoD2hWidxTcm)
    d2hRidxTcm  := ← Hal.rd32LeMem (kexecHandoffPa + hoD2hRidxTcm)
    dmaIdx      := (← Hal.rd32LeMem (kexecHandoffPa + hoDmaIdx)) != 0
    idx2b       := (← Hal.rd32LeMem (kexecHandoffPa + hoIdx2b)) != 0
    rev7        := (← Hal.rd32LeMem (kexecHandoffPa + hoRev7)) != 0
    dmaRxOffset := ← Hal.rd32LeMem (kexecHandoffPa + hoRxOffset)
    rxpostWidx  := ← Hal.rd16LeMem (kexecHandoffPa + hoRxpostWidx)
    d2hTxRidx   := ← Hal.rd16LeMem (kexecHandoffPa + hoD2hTxRidx)
    d2hRxRidx   := ← Hal.rd16LeMem (kexecHandoffPa + hoD2hRxRidx)
    flowWidx0   := ← Hal.rd16LeMem (kexecHandoffPa + hoFlowWidx0)
    txSlot      := ← Hal.rd32LeMem (kexecHandoffPa + hoTxSlot)
    dhcpIp      := ← Hal.rd32LeMem (kexecHandoffPa + hoDhcpIp)
    dhcpMask    := ← Hal.rd32LeMem (kexecHandoffPa + hoDhcpMask)
    gwIp        := ← Hal.rd32LeMem (kexecHandoffPa + hoGwIp)
    dnsIp       := ← Hal.rd32LeMem (kexecHandoffPa + hoDnsIp)
    myMacHi     := ← Hal.rd32LeMem (kexecHandoffPa + hoMyMacHi)
    myMacLo     := ← Hal.rd32LeMem (kexecHandoffPa + hoMyMacLo)
    gwMacHi     := ← Hal.rd32LeMem (kexecHandoffPa + hoGwMacHi)
    gwMacLo     := ← Hal.rd32LeMem (kexecHandoffPa + hoGwMacLo)
    rawHandoff  := raw
  }
  Hal.memzero kexecHandoffPa kexecHandoffSz.toUInt64
  Hal.dcacheCivac kexecHandoffPa 4096
  wRef.set w'
  let st ← stRef.get
  syncCtrlNet st.sharedBase w'
  return true

private def saveHandoffForKexec (w : WdevState) (useEl1 : Bool) : BaseIO Unit := do
  if w.rawHandoff.size == kexecHandoffSz then
    Hal.writeBytes kexecHandoffPa w.rawHandoff 0 kexecHandoffSz.toUInt32
  else
    Hal.memzero kexecHandoffPa kexecHandoffSz.toUInt64
  Hal.wr64LeMem kexecHandoffPa kexecMagic
  Hal.wr32LeMem (kexecHandoffPa + 8) 1
  Hal.wr32LeMem (kexecHandoffPa + 12) kexecHandoffSz.toUInt32
  Hal.wr32LeMem (kexecHandoffPa + hoKexecCnt) (w.kexecCount + 1)
  Hal.wr32LeMem (kexecHandoffPa + hoEl1Staged) (if useEl1 then 1 else 0)
  Hal.wr64LeMem (kexecHandoffPa + hoDevKey) w.devKey
  Hal.wr64LeMem (kexecHandoffPa + hoEl1Len) (if useEl1 then w.el1Len.toUInt64 else 0)
  Hal.wr64LeMem (kexecHandoffPa + hoEl1Hash) (if useEl1 then w.el1Hash else 0)
  Hal.wr16LeMem (kexecHandoffPa + hoRxpostWidx) w.rxpostWidx
  Hal.wr16LeMem (kexecHandoffPa + hoD2hTxRidx) w.d2hTxRidx
  Hal.wr16LeMem (kexecHandoffPa + hoD2hRxRidx) w.d2hRxRidx
  Hal.wr16LeMem (kexecHandoffPa + hoFlowWidx0) w.flowWidx0
  Hal.wr32LeMem (kexecHandoffPa + hoTxSlot) w.txSlot
  let csum ← Hal.fnv1a64Mem kexecHandoffPa 704
  Hal.wr64LeMem (kexecHandoffPa + hoChecksum) csum
  Hal.dcacheCivac kexecHandoffPa 4096

-- ============================================================================
-- Pure Lean 4 BCM4390 MsgBuf TX / RX Engine
-- ============================================================================

private def msgbufRingBase (ringId : UInt64) : UInt64 :=
  if ringId == 0 then wifiDmaBase + 0x00000
  else if ringId == 1 then wifiDmaBase + 0x01000
  else if ringId == 2 then wifiDmaBase + 0x02000
  else if ringId == 3 then wifiDmaBase + 0x03000
  else if ringId == 4 then wifiDmaBase + 0x04000
  else if ringId == 5 then wifiDmaBase + 0x05000
  else if ringId == 6 then wifiDmaBase + 0x05400
  else if ringId == 7 then wifiDmaBase + 0x05800
  else if ringId == 8 then wifiDmaBase + 0x05C00
  else 0

private def bcmDoorbell (pcie2Core ringIdx : UInt64) (widx : UInt16) : BaseIO Unit := do
  let pcie2B := pcie2Core &&& 0xFFFFF000
  if pcie2B == 0 then return ()
  let b0 := (← Hal.rd32 (pcie1Cfg0Base + 0x10)).toUInt64 &&& 0xFFFFFFF0
  if b0 == 0 then return ()
  Hal.wr32 (pcie1Cfg0Base + 0x80) pcie2B.toUInt32
  let _ ← Hal.rd32 (pcie1Cfg0Base + 0x80)
  let word : UInt32 := (0xFF000000 : UInt32) ||| ((ringIdx.toUInt32 &&& 0xFF) <<< 16) ||| widx.toUInt32
  Hal.wr32 (b0 + 0x0140) word

private def bcmGetBar2Base : BaseIO UInt64 := do
  return (← Hal.rd32 (pcie1Cfg0Base + 0x18)).toUInt64 &&& 0xFFFFFFF0

private def bcmEnsureBar1Win (bpAddr : UInt32) : BaseIO Unit := do
  let wantWin : UInt32 := bpAddr &&& (0xFFC00000 : UInt32)
  let curWin : UInt32 := (← Hal.rd32 (pcie1Cfg0Base + 0x84)) &&& (0xFFC00000 : UInt32)
  if curWin != wantWin then
    Hal.wr32 (pcie1Cfg0Base + 0x84) wantWin
    let _ ← Hal.rd32 (pcie1Cfg0Base + 0x84)

private def bcmRamRead32 (bpAddr : UInt32) : BaseIO UInt32 := do
  let a64 := bpAddr.toUInt64
  if (a64 &&& 3) != 0 || a64 >= 0x01000000 then return 0xFFFFFFFF
  let b2 ← bcmGetBar2Base
  if b2 == 0 then return 0xFFFFFFFF
  bcmEnsureBar1Win bpAddr
  Hal.rd32 (b2 + (a64 &&& 0x003FFFFC))

private def bcmRamWrite32 (bpAddr val : UInt32) : BaseIO Unit := do
  let a64 := bpAddr.toUInt64
  if (a64 &&& 3) != 0 || a64 >= 0x01000000 then return ()
  let b2 ← bcmGetBar2Base
  if b2 == 0 then return ()
  bcmEnsureBar1Win bpAddr
  Hal.wr32 (b2 + (a64 &&& 0x003FFFFC)) val

private def tcmWriteU16Idx (idx2b : Bool) (baseBp ringIdx : UInt32) (val : UInt16) : BaseIO Unit := do
  if idx2b then
    let byteOff := ringIdx * 2
    let wordBp := baseBp + (byteOff &&& (0xFFFFFFFC : UInt32))
    let cur ← bcmRamRead32 wordBp
    let next : UInt32 :=
      if (byteOff &&& 2) != 0 then (cur &&& (0x0000FFFF : UInt32)) ||| (val.toUInt32 <<< 16)
      else (cur &&& (0xFFFF0000 : UInt32)) ||| val.toUInt32
    bcmRamWrite32 wordBp next
  else
    bcmRamWrite32 (baseBp + ringIdx * 4) val.toUInt32

private def tcmReadU16Idx (idx2b : Bool) (baseBp ringIdx : UInt32) : BaseIO UInt16 := do
  if idx2b then
    let byteOff := ringIdx * 2
    let cur ← bcmRamRead32 (baseBp + (byteOff &&& (0xFFFFFFFC : UInt32)))
    let w : UInt32 := if (byteOff &&& 2) != 0 then (cur >>> 16) else (cur &&& (0xFFFF : UInt32))
    return w.toUInt16
  else
    return ((← bcmRamRead32 (baseBp + ringIdx * 4)) &&& (0xFFFF : UInt32)).toUInt16

private def writeH2dWidx (w : WdevState) (ringId : UInt64) (v : UInt16) : BaseIO Unit := do
  if w.dmaIdx then
    let pa := msgbufRingBase 5
    if w.idx2b then Hal.wr16LeMem (pa + ringId * 2) v
    else Hal.wr32LeMem (pa + ringId * 4) v.toUInt32
    Hal.dcacheCivac pa 64
  else if w.h2dWidxTcm != 0 then
    tcmWriteU16Idx w.idx2b w.h2dWidxTcm ringId.toUInt32 v

private def readD2hWidx (w : WdevState) (ringId : UInt64) : BaseIO UInt16 := do
  if w.dmaIdx then
    let pa := msgbufRingBase 7
    Hal.dcacheCivac pa 64
    if w.idx2b then Hal.rd16LeMem (pa + ringId * 2)
    else return (← Hal.rd32LeMem (pa + ringId * 4)).toUInt16
  else if w.d2hWidxTcm != 0 then
    tcmReadU16Idx w.idx2b w.d2hWidxTcm ringId.toUInt32
  else
    return 0

private def writeD2hRidx (w : WdevState) (ringId : UInt64) (v : UInt16) : BaseIO Unit := do
  if w.dmaIdx then
    let pa := msgbufRingBase 8
    if w.idx2b then Hal.wr16LeMem (pa + ringId * 2) v
    else Hal.wr32LeMem (pa + ringId * 4) v.toUInt32
    Hal.dcacheCivac pa 64
  else if w.d2hRidxTcm != 0 then
    tcmWriteU16Idx w.idx2b w.d2hRidxTcm ringId.toUInt32 v

def drainTxCmpl (wRef : IO.Ref WdevState) : BaseIO UInt32 := do
  let w ← wRef.get
  let mut ridx := w.d2hTxRidx
  let widx ← readD2hWidx w 1
  let mut cnt : UInt32 := 0
  for _ in [:64] do
    if ridx == widx then break
    ridx := (ridx + 1) &&& 63
    writeD2hRidx w 1 ridx
    cnt := cnt + 1
  if cnt > 0 then
    wRef.set { w with d2hTxRidx := ridx }
  return cnt

def txEthFrame (wRef : IO.Ref WdevState) (eth : ByteArray) : BaseIO Bool := do
  if eth.size < 14 || eth.size > 1518 then return false
  let w ← wRef.get
  let slot := w.txSlot &&& 63
  let dataPa := txDataPoolPa + slot.toUInt64 * 2048
  Hal.writeBytes dataPa eth 0 eth.size.toUInt32
  Hal.dcacheCivac dataPa ((eth.size.toUInt64 + 63) &&& (~~~(63 : UInt64)))

  let descPa := txFlowRing0Pa + (w.flowWidx0.toUInt64 &&& 63) * 48
  Hal.memzero descPa 48
  Hal.wr8 descPa 0x0F -- MSG_TYPE_TX_POST
  Hal.wr32LeMem (descPa + 4) (0x0300 + slot)
  Hal.writeBytes (descPa + 8) eth 0 14
  Hal.wr8 (descPa + 0x16) 0x01 -- FRAME_802_3
  Hal.wr8 (descPa + 0x17) 1    -- seg_cnt
  Hal.wr64LeMem (descPa + 0x20) (dataPa + 14)
  Hal.wr16LeMem (descPa + 0x2A) (eth.size.toUInt16 - 14)
  Hal.dcacheCivac descPa 64

  let nw := (w.flowWidx0 + 1) &&& 63
  wRef.set { w with txSlot := (slot + 1) &&& 63, flowWidx0 := nw }
  writeH2dWidx w 2 nw
  bcmDoorbell w.pcie2Core 2 nw
  return true

private def postOneRx (wRef : IO.Ref WdevState) (slot : UInt32) : BaseIO Unit := do
  let w ← wRef.get
  let s := slot &&& 255
  let bufPa := rxPool256Pa + s.toUInt64 * 2048
  let dst := rxPostRingPa + (w.rxpostWidx.toUInt64 &&& 511) * 32
  Hal.memzero dst 32
  Hal.wr8 dst 0x11 -- MSG_TYPE_RXBUF_POST
  Hal.wr32LeMem (dst + 4) (0x0200 + s)
  Hal.wr16LeMem (dst + 0x0A) 2048
  Hal.wr64LeMem (dst + 0x18) bufPa
  Hal.dcacheCivac dst 64
  let nw := (w.rxpostWidx + 1) &&& 511
  wRef.set { w with rxpostWidx := nw }
  writeH2dWidx w 1 nw
  bcmDoorbell w.pcie2Core 1 nw

def pollRxEth (wRef : IO.Ref WdevState) : BaseIO (Option ByteArray) := do
  let w ← wRef.get
  let widx ← readD2hWidx w 2
  if widx == w.d2hRxRidx then return none
  let itemSz : UInt64 := if w.rev7 then 40 else 32
  let cplPa := rxCmplRingPa + (w.d2hRxRidx.toUInt64 &&& 511) * itemSz
  Hal.dcacheCivac cplPa 64
  let nr := (w.d2hRxRidx + 1) &&& 511
  wRef.set { w with d2hRxRidx := nr }
  writeD2hRidx w 2 nr

  let mt ← Hal.rd8 cplPa
  if mt != 0x12 then return none -- MSG_TYPE_RX_CMPLT
  let pktId ← Hal.rd32LeMem (cplPa + 4)
  let dataLen ← Hal.rd16LeMem (cplPa + 0x0E)
  let mut dataOff ← Hal.rd16LeMem (cplPa + 0x10)
  if dataOff == 0 then dataOff := w.dmaRxOffset.toUInt16
  if pktId < 0x0200 || pktId >= 0x0300 then return none
  let slot := pktId - 0x0200
  let out ←
    if dataLen > 0 && dataOff.toNat + dataLen.toNat <= 2048 then
      let bufPa := rxPool256Pa + slot.toUInt64 * 2048
      Hal.dcacheCivac bufPa 2048
      let take := if dataLen.toNat <= l2MaxFrame then dataLen else l2MaxFrame.toUInt16
      let bytes ← Hal.readBytes (bufPa + dataOff.toUInt64) take.toUInt32
      pure (some bytes)
    else
      pure none
  postOneRx wRef slot
  return out

-- ============================================================================
-- Shared EL1 L2 Ring Push/Pop (`ln_spsc_l2_rx` / `ln_spsc_l2_tx`)
-- ============================================================================

private def l2PopTx (sharedBase : UInt64) : BaseIO (Option ByteArray) := do
  if sharedBase == 0 then return none
  let r := sharedBase + l2TxOff
  let t ← Hal.rd32 (r + 64) -- tail
  Hal.dmb
  let h ← Hal.rd32 r        -- head
  if h == t then return none
  let idx := (t % l2Slots).toUInt64
  let slotPa := r + 2048 + idx * 2048
  let len ← Hal.rd16 slotPa
  let take := if len.toNat <= l2MaxFrame then len else l2MaxFrame.toUInt16
  let bytes ← Hal.readBytes (slotPa + 64) take.toUInt32
  Hal.dmb
  Hal.wr32 (r + 64) (t + 1)
  Hal.dmb
  return some bytes

private def l2PushRx (sharedBase : UInt64) (frame : ByteArray) : BaseIO Unit := do
  if sharedBase == 0 || frame.size == 0 || frame.size > l2MaxFrame then return ()
  let r := sharedBase + l2RxOff
  let h ← Hal.rd32 r        -- head
  Hal.dmb
  let t ← Hal.rd32 (r + 64) -- tail
  if (h - t) >= l2Slots then
    let drops ← Hal.rd32 (r + 132)
    Hal.wr32 (r + 132) (drops + 1)
    return ()
  let idx := (h % l2Slots).toUInt64
  let slotPa := r + 2048 + idx * 2048
  Hal.wr16 slotPa frame.size.toUInt16
  Hal.wr16 (slotPa + 2) 0
  Hal.writeBytes (slotPa + 64) frame 0 frame.size.toUInt32
  Hal.dmb
  Hal.wr32 r (h + 1)
  Hal.dmb

-- ============================================================================
-- SDV1 UDP/5111 Protocol Reply & Dispatch
-- ============================================================================

private def sendSdv1Reply (wRef : IO.Ref WdevState)
    (peerIp : UInt32) (peerPort : UInt16) (pmhi pmlo : UInt32)
    (cmd flags : UInt8) (seq arg0 arg1 : UInt32) (pay : ByteArray) : BaseIO Unit := do
  let w ← wRef.get
  if w.dhcpIp == 0 || peerIp == 0 || pay.size > 1024 then return ()
  let (dhi, dlo) :=
    if (pmhi ||| pmlo) == 0 then (w.gwMacHi, w.gwMacLo) else (pmhi, pmlo)
  if (dhi ||| dlo) == 0 then return ()

  let mut h20 := ByteArray.emptyWithCapacity 20
  h20 := Hal.baPushLe32 h20 sdv1Magic
  h20 := (h20.push cmd).push flags
  h20 := (h20.push pay.size.toUInt8).push ((pay.size >>> 8).toUInt8)
  h20 := Hal.baPushLe32 h20 seq
  h20 := Hal.baPushLe32 h20 arg0
  h20 := Hal.baPushLe32 h20 arg1
  let auth64 := wdevAuth64 w.devKey h20 pay

  let udpLen : UInt16 := (8 + 28 + pay.size).toUInt16
  let ipLen : UInt16 := 20 + udpLen
  let mut eth := ByteArray.emptyWithCapacity (14 + ipLen.toNat)
  eth := (eth.push ((dhi >>> 8) &&& 0xFF).toUInt8).push (dhi &&& 0xFF).toUInt8
  eth := Hal.baPushBe32 eth dlo
  eth := (eth.push ((w.myMacHi >>> 8) &&& 0xFF).toUInt8).push (w.myMacHi &&& 0xFF).toUInt8
  eth := Hal.baPushBe32 eth w.myMacLo
  eth := Hal.baPushBe16 eth 0x0800

  let ipStart := eth.size
  eth := (eth.push 0x45).push 0x00
  eth := Hal.baPushBe16 eth ipLen
  eth := Hal.baPushBe16 eth (seq &&& 0xFFFF).toUInt16
  eth := Hal.baPushBe16 eth 0x4000
  eth := (eth.push 64).push 17
  eth := Hal.baPushBe16 eth 0
  eth := Hal.baPushBe32 eth w.dhcpIp
  eth := Hal.baPushBe32 eth peerIp
  let mut csum : UInt32 := 0
  for i in [:10] do
    csum := csum + (Hal.baRd16Be eth (ipStart + i * 2)).toUInt32
  for _ in [:4] do
    let hi := csum >>> 16
    if hi == 0 then break
    csum := (csum &&& 0xFFFF) + hi
  let ipCsum := (~~~csum.toUInt16)
  eth := (eth.set! (ipStart + 10) ((ipCsum >>> 8).toUInt8)).set! (ipStart + 11) (ipCsum.toUInt8)

  eth := Hal.baPushBe16 eth sdv1Port
  eth := Hal.baPushBe16 eth peerPort
  eth := Hal.baPushBe16 eth udpLen
  eth := Hal.baPushBe16 eth 0
  for i in [:20] do eth := eth.push (h20.get! i)
  eth := Hal.baPushLe64 eth auth64
  for i in [:pay.size] do eth := eth.push (pay.get! i)
  let _ ← txEthFrame wRef eth

private def tryHandleSdv1 (wRef : IO.Ref WdevState) (stRef : IO.Ref Stage2.TrapState) (eth : ByteArray) : BaseIO Bool := do
  let w ← wRef.get
  if w.devKey == 0 || eth.size < 70 then return false
  if eth.get! 12 != 0x08 || eth.get! 13 != 0x00 || eth.get! 23 != 17 then return false
  let ihl := ((eth.get! 14) &&& 0x0F).toNat * 4
  if ihl < 20 || 14 + ihl + 36 > eth.size then return false
  let udpOff := 14 + ihl
  let sport := Hal.baRd16Be eth udpOff
  let dport := Hal.baRd16Be eth (udpOff + 2)
  let ulen := (Hal.baRd16Be eth (udpOff + 4)).toNat
  if dport != sdv1Port || ulen < 36 || 14 + ihl + ulen > eth.size then return false

  let sdOff := udpOff + 8
  let magic := Hal.baRd32Le eth sdOff
  let cmd := eth.get! (sdOff + 4)
  let flags := eth.get! (sdOff + 5)
  let payLen := (Hal.baRd16Le eth (sdOff + 6)).toNat
  let seq := Hal.baRd32Le eth (sdOff + 8)
  let arg0 := Hal.baRd32Le eth (sdOff + 12)
  let arg1 := Hal.baRd32Le eth (sdOff + 16)
  let gotAuth := Hal.baRd64Le eth (sdOff + 20)
  if magic != sdv1Magic || flags != 0 || payLen > 1024 || ulen != 8 + 28 + payLen then return false

  let mut h20 := ByteArray.emptyWithCapacity 20
  for i in [:20] do h20 := h20.push (eth.get! (sdOff + i))
  let mut pay := ByteArray.emptyWithCapacity payLen
  for i in [:payLen] do pay := pay.push (eth.get! (sdOff + 28 + i))
  let expAuth := wdevAuth64 w.devKey h20 pay
  if (gotAuth ^^^ expAuth) != 0 then return false

  let peerIp := Hal.baRd32Be eth 26
  let pmhi := (Hal.baRd16Be eth 6).toUInt32
  let pmlo := Hal.baRd32Be eth 8
  let st ← stRef.get

  if cmd == 0x01 then -- PING
    let blen ← Console.bootLogLen st.scratchBase
    let msg := "OK board=stallion kexec=" ++ Nat.repr w.kexecCount.toNat ++
      " faults=" ++ Nat.repr st.faultTotal.toNat ++
      " el1=0 nodes=0 fb=0x0000000000000000 loglen=" ++ Nat.repr blen.toNat ++ " key=1\n"
    sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 1 seq w.kexecCount blen msg.toUTF8
    return true

  if cmd == 0x02 then -- LOG_READ
    let tot ← Console.bootLogLen st.scratchBase
    let off := if arg0 < tot then arg0 else tot
    let mut n := tot - off
    if arg1 < n then n := arg1
    if n > 1024 then n := 1024
    let bytes ← Hal.readBytes (st.scratchBase + Console.bootLogOff + off.toUInt64) n
    sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 1 seq tot n bytes
    return true

  if cmd == 0x03 then -- FAULTS
    let msg := "FAULTS total=" ++ Nat.repr st.faultTotal.toNat ++
      " guard=0 lastSubsys=CORE lastOp=0 s2mpuHsi1Flt=0x0000000000000000\n"
    sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 1 seq st.faultTotal.toUInt32 0 msg.toUTF8
    return true

  if cmd == 0x10 then -- STAGE_BEGIN
    let maxSz := if arg0 == 0 then kexecEl1Max.toUInt32 else kexecKernelMax.toUInt32
    if (arg0 != 0 && arg0 != 1) || arg1 < 64 || arg1 > maxSz || payLen != 8 then
      sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 2 seq arg0 arg1 "ERR STAGE_BEGIN bad args\n".toUTF8
      return true
    let expH := Hal.baRd64Le pay 0
    let w1 :=
      if arg0 == 0 then { w with stageActive := true, stageTarget := arg0, stageTotLen := arg1, stageMaxOff := 0, stageExpHash := expH, el1Ready := false, el1Len := 0, el1Hash := 0 }
      else { w with stageActive := true, stageTarget := arg0, stageTotLen := arg1, stageMaxOff := 0, stageExpHash := expH, kernReady := false, kernLen := 0, kernHash := 0 }
    wRef.set w1
    sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 1 seq arg0 arg1 "OK STAGE_BEGIN\n".toUTF8
    return true

  if cmd == 0x11 then -- STAGE_CHUNK
    if !w.stageActive || w.stageTarget != arg0 || arg1 > w.stageTotLen || payLen.toUInt32 > w.stageTotLen - arg1 then
      sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 2 seq arg0 arg1 "ERR STAGE_CHUNK bounds\n".toUTF8
      return true
    let basePa := if arg0 == 0 then kexecEl1Pa else kexecKernelPa
    Hal.writeBytes (basePa + arg1.toUInt64) pay 0 payLen.toUInt32
    let endOff := arg1 + payLen.toUInt32
    let mut w1 := { w with stageMaxOff := if endOff > w.stageMaxOff then endOff else w.stageMaxOff }
    if endOff == w.stageTotLen then
      let gotH ← Hal.fnv1a64Mem basePa w.stageTotLen.toNat
      if gotH == w.stageExpHash then
        w1 :=
          if arg0 == 0 then { w1 with el1Ready := true, el1Len := w.stageTotLen, el1Hash := gotH }
          else { w1 with kernReady := true, kernLen := w.stageTotLen, kernHash := gotH }
    wRef.set w1
    sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 1 seq arg1 payLen.toUInt32 "OK".toUTF8
    return true

  if cmd == 0x12 || cmd == 0x13 then -- Defer COMMIT_EL1 / KEXEC outside fast poll
    wRef.set { w with pendActive := true, pendCmd := cmd, pendSeq := seq, pendArg0 := arg0, pendArg1 := arg1, pendPeerIp := peerIp, pendPort := sport, pendMacHi := pmhi, pendMacLo := pmlo }
    return true

  sendSdv1Reply wRef peerIp sport pmhi pmlo cmd 2 seq cmd.toUInt32 0 "ERR unsupported cmd\n".toUTF8
  return true

private def maybeReplyArp (wRef : IO.Ref WdevState) (eth : ByteArray) : BaseIO Unit := do
  if eth.size < 42 then return ()
  if eth.get! 12 != 0x08 || eth.get! 13 != 0x06 then return ()
  if Hal.baRd16Be eth 20 != 1 then return ()
  let w ← wRef.get
  if w.dhcpIp == 0 then return ()
  if Hal.baRd32Be eth 38 != w.dhcpIp then return ()
  let mut rep := ByteArray.emptyWithCapacity 42
  for i in [22:28] do rep := rep.push (eth.get! i)
  rep := (rep.push ((w.myMacHi >>> 8) &&& 0xFF).toUInt8).push (w.myMacHi &&& 0xFF).toUInt8
  rep := Hal.baPushBe32 rep w.myMacLo
  rep := Hal.baPushBe16 rep 0x0806
  rep := Hal.baPushBe16 rep 1
  rep := Hal.baPushBe16 rep 0x0800
  rep := (rep.push 6).push 4
  rep := Hal.baPushBe16 rep 2
  rep := (rep.push ((w.myMacHi >>> 8) &&& 0xFF).toUInt8).push (w.myMacHi &&& 0xFF).toUInt8
  rep := Hal.baPushBe32 rep w.myMacLo
  rep := Hal.baPushBe32 rep w.dhcpIp
  for i in [22:28] do rep := rep.push (eth.get! i)
  for i in [28:32] do rep := rep.push (eth.get! i)
  let _ ← txEthFrame wRef rep

def pumpL2Once (wRef : IO.Ref WdevState) (stRef : IO.Ref Stage2.TrapState) (pumpRx : Bool) : BaseIO Unit := do
  let w ← wRef.get
  if !w.active || !w.booted then return ()
  let st ← stRef.get
  if st.sharedBase == 0 then return ()
  let mut sent : Nat := 0
  for _ in [:16] do
    match ← l2PopTx st.sharedBase with
    | none => break
    | some frame =>
      let _ ← txEthFrame wRef frame
      sent := sent + 1
  if sent > 0 then
    let _ ← drainTxCmpl wRef
  if pumpRx then
    for _ in [:8] do
      match ← pollRxEth wRef with
      | none => break
      | some eth =>
        maybeReplyArp wRef eth
        if !(← tryHandleSdv1 wRef stRef eth) then
          if eth.size >= 42 then
            l2PushRx st.sharedBase eth

partial def runWifiDevLoop (wRef : IO.Ref WdevState) (stRef : IO.Ref Stage2.TrapState) : BaseIO Unit := do
  let w0 ← wRef.get
  if !w0.active || !w0.booted then return ()
  let _ ← drainTxCmpl wRef
  for _ in [:12] do
    match ← pollRxEth wRef with
    | none => break
    | some eth =>
      maybeReplyArp wRef eth
      let _ ← tryHandleSdv1 wRef stRef eth
  let w ← wRef.get
  if w.pendActive then
    wRef.set { w with pendActive := false }
    let st ← stRef.get
    if w.pendCmd == 0x12 then -- COMMIT_EL1
      let imgH ← Hal.fnv1a64Mem kexecEl1Pa w.el1Len.toNat
      let magic ← Hal.rd64LeMem kexecEl1Pa
      let plen ← Hal.rd64LeMem (kexecEl1Pa + 8)
      let ehash ← Hal.rd64LeMem (kexecEl1Pa + 16)
      let okHdr := w.el1Ready && w.el1Len > 64 && w.el1Len.toUInt64 <= kexecEl1Max &&
        imgH == w.el1Hash && magic == el1FbMagic && plen > 0 && (64 + plen) == w.el1Len.toUInt64
      if !okHdr then
        sendSdv1Reply wRef w.pendPeerIp w.pendPort w.pendMacHi w.pendMacLo w.pendCmd 2 w.pendSeq w.el1Len 0 "EL1 MIRAGE: ERR bad_hdr\n".toUTF8
      else
        let payH ← Hal.fnv1a64Mem (kexecEl1Pa + 64) plen.toNat
        if payH != ehash then
          sendSdv1Reply wRef w.pendPeerIp w.pendPort w.pendMacHi w.pendMacLo w.pendCmd 2 w.pendSeq w.el1Len 0 "EL1 MIRAGE: ERR hash\n".toUTF8
        else
          Hal.memmove st.guestBase (kexecEl1Pa + 64) plen
          Stage2.resetSharedAndSentinel st.sharedBase st.guestBase
          syncCtrlNet st.sharedBase w
          Console.clearEl1Capture st.scratchBase
          Hal.dcacheCivac st.guestBase plen
          Hal.icIallu
          let t0 ← Hal.timeMs
          let rc ← Hal.callEl1 st.guestBase (st.guestBase + 0x00300000) 0 st.sharedBase st.guestBase (st.guestBase + Stage2.guestSize)
          let t1 ← Hal.timeMs
          if rc == 0xFFFFFFFFFFFFFFFF then
            sendSdv1Reply wRef w.pendPeerIp w.pendPort w.pendMacHi w.pendMacLo w.pendCmd 2 w.pendSeq w.el1Len 0 "EL1 MIRAGE: ERR trap\n".toUTF8
          else
            let cap ← Console.readEl1Capture st.scratchBase
            let mut reply := ("EL1 MIRAGE: OK payload=" ++ Nat.repr plen.toNat ++
              " rc=" ++ Nat.repr rc.toNat ++ " ms=" ++ Nat.repr (t1 - t0).toNat ++ "\n").toUTF8
            let maxCap := if reply.size < 999 then 999 - reply.size else 0
            let takeCap := if cap.size < maxCap then cap.size else maxCap
            for i in [:takeCap] do reply := reply.push (cap.get! i)
            if reply.size > 0 && reply.get! (reply.size - 1) != 10 then reply := reply.push 10
            sendSdv1Reply wRef w.pendPeerIp w.pendPort w.pendMacHi w.pendMacLo w.pendCmd 1 w.pendSeq w.el1Len 0 reply
    else if w.pendCmd == 0x13 then -- KEXEC
      let useEl1 := (w.pendArg0 &&& 1) != 0
      let kh ← Hal.fnv1a64Mem kexecKernelPa w.kernLen.toNat
      let armMagic ← Hal.rd32LeMem (kexecKernelPa + 0x38)
      let okKern := w.kernReady && w.kernLen >= 64 && kh == w.kernHash && armMagic == 0x644D5241 && w.fdtPa != 0 && w.runtimeBase != 0
      let okEl1 ←
        if !useEl1 then pure true
        else do
          let eh ← Hal.fnv1a64Mem kexecEl1Pa w.el1Len.toNat
          pure (w.el1Ready && w.el1Len > 64 && eh == w.el1Hash)
      if !okKern || !okEl1 then
        sendSdv1Reply wRef w.pendPeerIp w.pendPort w.pendMacHi w.pendMacLo w.pendCmd 2 w.pendSeq w.kexecCount 0 "ERR KEXEC validation\n".toUTF8
      else
        let nextK := w.kexecCount + 1
        let msg := "OK KEXEC next=" ++ Nat.repr nextK.toNat ++ "\n"
        sendSdv1Reply wRef w.pendPeerIp w.pendPort w.pendMacHi w.pendMacLo w.pendCmd 1 w.pendSeq nextK w.kernLen msg.toUTF8
        let _ ← drainTxCmpl wRef
        Hal.delayMs 50
        let wFinal ← wRef.get
        saveHandoffForKexec wFinal useEl1
        Hal.dcacheCivac wifiDmaBase 0x00200000
        if useEl1 then Hal.dcacheCivac kexecEl1Pa ((wFinal.el1Len.toUInt64 + 63) &&& (~~~(63 : UInt64)))
        Hal.kexecJump kexecKernelPa wFinal.runtimeBase ((wFinal.kernLen.toUInt64 + 7) &&& (~~~(7 : UInt64))) wFinal.fdtPa 0x00200000
  runWifiDevLoop wRef stRef

end WifiKexec

end SiloEl2Core
