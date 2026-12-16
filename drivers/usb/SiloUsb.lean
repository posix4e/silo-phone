/-! # SiloUsb — Pure Lean 4 Bare-Metal Synopsys DWC3 High-Speed USB-C Device Gadget (`komodo` / Tensor G4)

Targets `usb@11210000` (`samsung,exynos9-dwusb`, Synopsys DWC_usb3 / DWC_usb31) on Google Pixel 9 Pro XL
(`komodo` / `zumapro`).

Exposes a USB 2.0 High-Speed Vendor-Specific Bulk Console:
  - `idVendor  = 0x18D1` (Google)
  - `idProduct = 0x5110` (Silo EL2)
  - Product    = `"Silo EL2 Console"`, Manufacturer = `"Silo OS"`, Serial = `"KOMODO-EL2"`
  - Interface 0: Vendor Class `0xFF`, SubClass `0x42`, Protocol `0x01`
    * `EP1 OUT (0x01)`: Bulk, 512 B MPS (HS) / 64 B MPS (FS) — Host Mac -> Silo EL2
    * `EP1 IN  (0x81)`: Bulk, 512 B MPS (HS) / 64 B MPS (FS) — Silo EL2 -> Host Mac

Design invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C (`UInt32` / `UInt64` only).
  - Manifest-checked MMIO boundary (`el2_hw_read32` / `el2_hw_write32`), matching `SiloEl2.lean`.
  - Bounds-checked DMA boundary (`el2_usb_dma_read32` / `el2_usb_dma_write32` / `el2_usb_dma_sync`),
    zero raw pointers in Lean.
  - Preserves ABL's initialized `pd_hsi0`, `usbdrd_phy0`, `max77759tcpc@0x25`, and `eusb-repeater@0x3E`:
    ONLY pulses `DCTL.CSFTRST` (Device Soft Reset) and NEVER asserts `GCTL.CORESOFTRST`.
-/

namespace SiloUsb

/-! ## 1. Narrow Hardware & DMA Boundaries (Zero Raw Pointers in Lean) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

/-- Bounds-checked 32-bit little-endian read from the 16 KiB USB DMA arena (`off < 0x4000`, 4 B aligned). -/
@[extern "el2_usb_dma_read32"]
opaque dmaRead32 (off : UInt64) : BaseIO UInt32

/-- Bounds-checked 32-bit little-endian write to the 16 KiB USB DMA arena (`off < 0x4000`, 4 B aligned). -/
@[extern "el2_usb_dma_write32"]
opaque dmaWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit

/-- Cache maintenance on `[off, off + len)` within the 16 KiB USB DMA arena:
    - `dir = 0`: clean (`dc cvac` + `dsb sy`, CPU -> DWC3 DMA)
    - `dir = 1`: clean+invalidate (`dc civac` + `dsb sy`, DWC3 DMA -> CPU) -/
@[extern "el2_usb_dma_sync"]
opaque dmaSync (off : UInt64) (len : UInt64) (dir : UInt64) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

@[extern "el2_smc4"]
opaque smcCall4 (x0 x1 x2 x3 : UInt64) : BaseIO UInt64

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) DWC3 MMIO Map (`0x11210000`) -/

def dwc3Base : UInt64 := 0x11210000

-- Exynos USBDRD BLKCON (`usbdrd_phy0` reg[0] @ `0x11100000`, `exynos-usb-blkcon-sfr.h`)
-- Pixel 9 Pro XL sets `is_not_vbus_pad = <1>`, so `USBCON_REG_UTMI_CTRL[1:0]` (`force_bvalid | force_vbusvalid`)
-- IS the hardware pull-up/VBUS gate (`exynos_usbcon_dp_pullup_en`)!
def usbconBase     : UInt64 := 0x11100000
def usbconLinkCtrl : UInt64 := 0x11100004
def usbconClkRst   : UInt64 := 0x1110000C
def usbconUtmiCtrl : UInt64 := 0x11100010

-- Exynos eUSB2 PHY controller (`usbdrd_phy0` reg[1] @ `0x11110000`, `eusb-con-reg.h`)
def eusbRstCtrl    : UInt64 := 0x11110000
def eusbCmnCtrl    : UInt64 := 0x11110004
def eusbPllCfg0    : UInt64 := 0x11110008
def eusbPllCfg1    : UInt64 := 0x1111000C
def eusbUtmi       : UInt64 := 0x1111001C
def eusbTestSe     : UInt64 := 0x11110020
def pmuUsbPhyIsol  : UInt64 := 0x15463EB0 -- PMU_ALIVE + 0x3EB0 (bit 0 = 1 releases UTMI/eUSB2 PHY isol)
def smcCmdPrivReg  : UInt64 := 0x82000504

-- DWC3 Global Register Offsets (`0xC100..0xC4FF`)
def regGsbuscfg0   : UInt64 := 0xC100
def regGctl        : UInt64 := 0xC110
def regGsts        : UInt64 := 0xC118
def regGsnpsid     : UInt64 := 0xC120
def regGusb2phycfg : UInt64 := 0xC200
def regGusb3pipectl : UInt64 := 0xC2C0
def regGevntadrlo0 : UInt64 := 0xC400
def regGevntadrhi0 : UInt64 := 0xC404
def regGevntsiz0   : UInt64 := 0xC408
def regGevntcount0 : UInt64 := 0xC40C

-- DWC3 Device Register Offsets (`0xC700..0xC8FF`)
def regDcfg        : UInt64 := 0xC700
def regDctl        : UInt64 := 0xC704
def regDevten      : UInt64 := 0xC708
def regDsts        : UInt64 := 0xC70C
def regDalepena    : UInt64 := 0xC720

-- DWC3 Physical Endpoint Command Block Base (`DWC3_DEP_BASE(n) = 0xC800 + 0x10 * n`)
def regDepBase     : UInt64 := 0xC800
def depPar2Off     : UInt64 := 0x00
def depPar1Off     : UInt64 := 0x04
def depPar0Off     : UInt64 := 0x08
def depCmdOff      : UInt64 := 0x0C

-- DWC3 Command Opcodes & Control Bits
def depCmdSetEpCfg     : UInt64 := 0x01
def depCmdSetXferRsc   : UInt64 := 0x02
def depCmdSetStall     : UInt64 := 0x04
def depCmdClearStall   : UInt64 := 0x05
def depCmdStartXfer    : UInt64 := 0x06
def depCmdEndXfer      : UInt64 := 0x08
def depCmdStartCfg     : UInt64 := 0x09
def depCmdActBit       : UInt64 := 0x00000400 -- BIT(10) DWC3_DEPCMD_CMDACT
def depCmdHiPriForceRm : UInt64 := 0x00000800 -- BIT(11) DWC3_DEPCMD_HIPRI_FORCERM

-- DWC3 Register Bit Masks
def dctlRunStopBit     : UInt32 := 0x80000000 -- BIT(31)
def dctlCsftRstBit     : UInt32 := 0x40000000 -- BIT(30)
def dstsDevCtrlHltBit  : UInt32 := 0x00400000 -- BIT(22)
def gevntSizMaskPolled : UInt32 := 0x80001000 -- INTMASK(31) | 4096 bytes
def devtenMask         : UInt32 := 0x0000080F -- EVNTOVERFLOW(11) | ULSTCNG(3) | CONNDONE(2) | USBRST(1) | DISCONN(0)

-- DWC3 TRB Control Words (`HWO(0) | LST(1) | ISP_IMI(10) | IOC(11) | TRBCTL[9:4]`)
def trbCtrlNormal      : UInt32 := 0x00000C13 -- TRBCTL(1)
def trbCtrlSetup       : UInt32 := 0x00000C23 -- TRBCTL(2)
def trbCtrlStatus2     : UInt32 := 0x00000C33 -- TRBCTL(3)
def trbCtrlStatus3     : UInt32 := 0x00000C43 -- TRBCTL(4)
def trbCtrlData        : UInt32 := 0x00000C53 -- TRBCTL(5)

-- DWC3 Event Types
def devEvtDisconnect   : UInt64 := 0
def devEvtReset        : UInt64 := 1
def devEvtConnectDone  : UInt64 := 2
def depEvtXferComplete : UInt64 := 1
def depEvtXferNotReady : UInt64 := 3
def depEvtStatCtrlStat : UInt64 := 2 -- DEPEVT_STATUS_CONTROL_STATUS

-- USB Standard Requests & Descriptor Types
def usbReqGetStatus        : UInt64 := 0x00
def usbReqClearFeature     : UInt64 := 0x01
def usbReqSetAddress       : UInt64 := 0x05
def usbReqGetDescriptor    : UInt64 := 0x06
def usbReqGetConfiguration : UInt64 := 0x08
def usbReqSetConfiguration : UInt64 := 0x09
def usbReqSetInterface     : UInt64 := 0x0B
def usbReqSetSel           : UInt64 := 0x30
def usbReqSetIsochDelay    : UInt64 := 0x31

def usbDescDevice          : UInt64 := 0x01
def usbDescConfig          : UInt64 := 0x02
def usbDescString          : UInt64 := 0x03
def usbDescDevQual         : UInt64 := 0x06
def usbDescOtherSpeed      : UInt64 := 0x07
def usbDescBos             : UInt64 := 0x0F

/-! ## 3. 16 KiB DMA Arena Layout (`[0x0000 .. 0x3FFF]`) -/

def dmaEvtBufOff       : UInt64 := 0x0000 -- 4096 B: Event Buffer 0
def dmaEvtBufSize      : UInt64 := 0x1000
def dmaEp0TrbOff       : UInt64 := 0x1000 -- 64 B: EP0 TRB (16 B aligned)
def dmaBulkOutTrbOff   : UInt64 := 0x1040 -- 64 B: EP1 OUT Bulk TRB
def dmaBulkInTrbOff    : UInt64 := 0x1080 -- 64 B: EP1 IN Bulk TRB
def dmaSetupBufOff     : UInt64 := 0x1100 -- 64 B: 8-byte USB SETUP packet
def dmaEp0DataBufOff   : UInt64 := 0x1200 -- 512 B: EP0 descriptor / control data
def dmaBulkOutBufOff   : UInt64 := 0x1400 -- 1024 B: Bulk OUT RX buffer (512 B active)
def dmaBulkInBufOff    : UInt64 := 0x1800 -- 1024 B: Bulk IN TX buffer (512 B active)

-- Driver Control Block inside DMA arena (CPU-only metadata, zero Lean heap/globals)
def stDmaPhysLo        : UInt64 := 0x1C00
def stDmaPhysHi        : UInt64 := 0x1C04
def stEvtOffset        : UInt64 := 0x1C08
def stEp0State         : UInt64 := 0x1C0C
def stConfigured       : UInt64 := 0x1C10
def stDevAddr          : UInt64 := 0x1C14
def stSpeed            : UInt64 := 0x1C18
def stBulkInBusy       : UInt64 := 0x1C1C
def stBulkOutReady     : UInt64 := 0x1C20
def stBulkOutLen       : UInt64 := 0x1C24
def stBulkOutPos       : UInt64 := 0x1C28
def stBulkOutRscIdx    : UInt64 := 0x1C2C
def stBulkInRscIdx     : UInt64 := 0x1C30
def stEvtCount         : UInt64 := 0x1C34
def stSetupCount       : UInt64 := 0x1C38
def stLastSetupW0      : UInt64 := 0x1C3C
def stEp0InRscIdx      : UInt64 := 0x1C40
def stResetCount       : UInt64 := 0x1C44
def stBulkOutActive    : UInt64 := 0x1C48
def stBoardId          : UInt64 := 0x1C50

-- EP0 State Machine Values
def ep0StateSetup        : UInt64 := 0
def ep0StateWaitStatus2  : UInt64 := 1
def ep0StateDataIn       : UInt64 := 2
def ep0StateDataOut      : UInt64 := 3
def ep0StateWaitStatus3  : UInt64 := 4
def ep0StateStatusActive : UInt64 := 5

def bulkMaxPacketSs      : UInt64 := 1024
def bulkMaxPacketHs      : UInt64 := 512
def bulkMaxPacketFs      : UInt64 := 64

/-! ## 4. Pure Bitfield Decoders & Static Verification Proofs -/

def isValidDwc3Offset (off : UInt64) : Bool :=
  (off &&& 3) == 0 && off >= 0xC100 && off < 0xD000

def isValidDmaOffset (off : UInt64) : Bool :=
  (off &&& 3) == 0 && off < 0x4000

/-- True if a 32-bit DWC3 event word is a Device-specific event (`bit 0 == 1`, `bits[7:1] == 0`). -/
def isDeviceEvent (ev : UInt32) : Bool :=
  let v := ev.toUInt64
  (v &&& 1) == 1 && (v &&& 0xFE) == 0

/-- Device event type (`bits[11:8]`) when `isDeviceEvent ev` holds. -/
def devEventType (ev : UInt32) : UInt64 :=
  (ev.toUInt64 >>> 8) &&& 0xF

/-- True if a 32-bit DWC3 event word is a Device Endpoint event (`bit 0 == 0`). -/
def isEpEvent (ev : UInt32) : Bool :=
  (ev.toUInt64 &&& 1) == 0

/-- Physical endpoint number (`bits[5:1]`) for an endpoint event. -/
def epEventNum (ev : UInt32) : UInt64 :=
  (ev.toUInt64 >>> 1) &&& 0x1F

/-- Endpoint event type (`bits[9:6]`) for an endpoint event. -/
def epEventType (ev : UInt32) : UInt64 :=
  (ev.toUInt64 >>> 6) &&& 0xF

/-- Endpoint event status (`bits[15:12]`) for an endpoint event. -/
def epEventStatus (ev : UInt32) : UInt64 :=
  (ev.toUInt64 >>> 12) &&& 0xF

/-- Computes `DEPCFG` `param0` word. -/
@[inline]
def mkDepCfgParam0 (epType mps fifoNum action : UInt64) : UInt32 :=
  (((action &&& 3) <<< 30) |||
   ((fifoNum &&& 0x1F) <<< 17) |||
   ((mps &&& 0x7FF) <<< 3) |||
   ((epType &&& 3) <<< 1)).toUInt32

/-- Computes `DEPCFG` `param1` word (`INT_NUM = 0`). -/
@[inline]
def mkDepCfgParam1 (epNum enableXferNrdy : UInt64) : UInt32 :=
  let nrdy : UInt64 := if enableXferNrdy != 0 then 0x00000400 else 0
  (((epNum &&& 0x1F) <<< 25) ||| nrdy ||| 0x00000100).toUInt32

/-- Device Descriptor word 2 (`idVendor = 0x18D1`, `idProduct = 0x5110`). -/
def descDevW2 : UInt32 := 0x511018D1

/-- Device Descriptor word 2 for Pixel 10a (`stallion`: `idVendor = 0x18D1`, `idProduct = 0x5111`). -/
def descDevW2Stallion : UInt32 := 0x511118D1

/-- Configuration Descriptor word 0 (`bLength = 9`, `bDescType = 2`, `wTotalLength = 32`). -/
def descCfgW0 : UInt32 := 0x00200209

theorem dwc3_offsets_valid :
    isValidDwc3Offset regGsbuscfg0 = true ∧
    isValidDwc3Offset regGctl = true ∧
    isValidDwc3Offset regGsnpsid = true ∧
    isValidDwc3Offset regGevntadrlo0 = true ∧
    isValidDwc3Offset regGevntcount0 = true ∧
    isValidDwc3Offset regDcfg = true ∧
    isValidDwc3Offset regDctl = true ∧
    isValidDwc3Offset regDevten = true ∧
    isValidDwc3Offset regDsts = true ∧
    isValidDwc3Offset regDalepena = true ∧
    isValidDwc3Offset (regDepBase + 0x3C) = true := by
  decide

theorem dma_offsets_valid :
    isValidDmaOffset dmaEvtBufOff = true ∧
    isValidDmaOffset dmaEp0TrbOff = true ∧
    isValidDmaOffset dmaBulkOutTrbOff = true ∧
    isValidDmaOffset dmaBulkInTrbOff = true ∧
    isValidDmaOffset dmaSetupBufOff = true ∧
    isValidDmaOffset dmaEp0DataBufOff = true ∧
    isValidDmaOffset dmaBulkOutBufOff = true ∧
    isValidDmaOffset dmaBulkInBufOff = true ∧
    isValidDmaOffset stBulkOutActive = true := by
  decide

theorem event_decoders_correct :
    isDeviceEvent 0x00000101 = true ∧
    devEventType 0x00000101 = devEvtReset ∧
    isDeviceEvent 0x00000201 = true ∧
    devEventType 0x00000201 = devEvtConnectDone ∧
    isEpEvent 0x000020C2 = true ∧
    epEventNum 0x000020C2 = 1 ∧
    epEventType 0x000020C2 = depEvtXferNotReady ∧
    epEventStatus 0x000020C2 = depEvtStatCtrlStat := by
  decide

theorem vid_pid_and_cfg_len_correct :
    (descDevW2.toUInt64 &&& 0xFFFF) = 0x18D1 ∧
    ((descDevW2.toUInt64 >>> 16) &&& 0xFFFF) = 0x5110 ∧
    ((descCfgW0.toUInt64 >>> 16) &&& 0xFFFF) = 32 := by
  decide

theorem stallion_vid_pid_correct :
    (descDevW2Stallion.toUInt64 &&& 0xFFFF) = 0x18D1 ∧
    ((descDevW2Stallion.toUInt64 >>> 16) &&& 0xFFFF) = 0x5111 := by
  decide

/-! ## 5. Low-Level DWC3 Register, State & Command Helpers -/

@[inline]
private def usbRead32 (off : UInt64) : BaseIO UInt32 :=
  hwRead32 (dwc3Base + off)

@[inline]
private def usbWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit :=
  hwWrite32 (dwc3Base + off) val

@[inline]
private def stRead (off : UInt64) : BaseIO UInt64 := do
  let v ← dmaRead32 off
  return v.toUInt64

@[inline]
private def stWrite (off : UInt64) (val : UInt64) : BaseIO Unit :=
  dmaWrite32 off val.toUInt32

private def getDmaBase : BaseIO UInt64 := do
  let lo ← stRead stDmaPhysLo
  let hi ← stRead stDmaPhysHi
  return (hi <<< 32) ||| lo

private partial def zeroDmaWords (off : UInt64) (rem : UInt32) : BaseIO Unit := do
  if rem == 0 then return ()
  dmaWrite32 off 0
  zeroDmaWords (off + 4) (rem - 1)

private partial def pollDctlClearMs (mask : UInt32) (tries : UInt32) : BaseIO UInt64 := do
  if tries == 0 then return 0
  let v ← usbRead32 regDctl
  if (v &&& mask) == 0 then return 1
  delayMs 5
  pollDctlClearMs mask (tries - 1)

private partial def pollDstsSetMs (mask : UInt32) (tries : UInt32) : BaseIO UInt64 := do
  if tries == 0 then return 0
  let v ← usbRead32 regDsts
  if (v &&& mask) != 0 then return 1
  delayMs 2
  pollDstsSetMs mask (tries - 1)

private partial def pollDepCmdDone (cmdAddr : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let v ← hwRead32 cmdAddr
  if (v.toUInt64 &&& depCmdActBit) == 0 then
    return ((1 : UInt64) <<< 32) ||| v.toUInt64
  else
    pollDepCmdDone cmdAddr (fuel - 1)

/-- Issues a DWC3 physical endpoint command on `ep` (`0..15`) and polls until `CMDACT` clears.
    Returns `(1 <<< 32) | DEPCMD` on completion, or `0` on timeout. -/
private def sendDepCmd (ep : UInt64) (cmd : UInt64) (p0 p1 p2 : UInt32) : BaseIO UInt64 := do
  let base := dwc3Base + regDepBase + (ep <<< 4)
  hwWrite32 (base + depPar2Off) p2
  hwWrite32 (base + depPar1Off) p1
  hwWrite32 (base + depPar0Off) p0
  hwWrite32 (base + depCmdOff) (cmd ||| depCmdActBit).toUInt32
  pollDepCmdDone (base + depCmdOff) 200000

/-- Writes a single 16-byte DWC3 TRB at `trbOff` pointing to `bufOff` (relative to `dmaBase`) and cleans cache. -/
private def writeTrb (trbOff bufOff : UInt64) (size : UInt64) (ctrl : UInt32) : BaseIO Unit := do
  let dmaBase ← getDmaBase
  let bufPhys := dmaBase + bufOff
  dmaWrite32 (trbOff + 0x0) bufPhys.toUInt32
  dmaWrite32 (trbOff + 0x4) (bufPhys >>> 32).toUInt32
  dmaWrite32 (trbOff + 0x8) (size &&& 0x00FFFFFF).toUInt32
  dmaWrite32 (trbOff + 0xC) ctrl
  dmaSync trbOff 64 0

/-- Issues `DEPSTRTXFER` for `ep` pointing to the TRB at `trbOff`. Returns `XferRscIdx` (`0..127`). -/
private def startEpXfer (ep trbOff : UInt64) : BaseIO UInt64 := do
  let dmaBase ← getDmaBase
  let trbPhys := dmaBase + trbOff
  let r ← sendDepCmd ep depCmdStartXfer (trbPhys >>> 32).toUInt32 trbPhys.toUInt32 0
  return (r >>> 16) &&& 0x7F

/-- Issues `DEPENDXFER` (`HIPRI_FORCERM`) for `ep` with resource index `rscIdx`. -/
private def endEpXfer (ep rscIdx : UInt64) : BaseIO Unit := do
  if rscIdx == 0 && ep != 0 then return ()
  let cmd := depCmdEndXfer ||| depCmdHiPriForceRm ||| ((rscIdx &&& 0x7F) <<< 16)
  let _ ← sendDepCmd ep cmd 0 0 0
  return ()

/-! ## 6. EP0 & Bulk Endpoint Arming Helpers -/

/-- Arms physical EP0 OUT (`n = 0`) to receive the next 8-byte USB SETUP packet. -/
private def armEp0Setup : BaseIO Unit := do
  dmaSync dmaSetupBufOff 64 1
  writeTrb dmaEp0TrbOff dmaSetupBufOff 8 trbCtrlSetup
  let _ ← startEpXfer 0 dmaEp0TrbOff
  stWrite stEp0State ep0StateSetup

/-- Stalls EP0 OUT (`n = 0`) and immediately re-arms for the next SETUP packet (per DWC3 databook). -/
private def stallAndRestartEp0 : BaseIO Unit := do
  let _ ← sendDepCmd 0 depCmdSetStall 0 0 0
  armEp0Setup

/-- Returns current Bulk MPS (`1024` for SS/SSP, `512` for HS, `64` for FS). -/
private def currentBulkMps : BaseIO UInt64 := do
  let spd ← stRead stSpeed
  if spd >= 4 then return bulkMaxPacketSs
  else if spd == 1 then return bulkMaxPacketFs
  else return bulkMaxPacketHs

/-- Arms Bulk OUT (`EP1 OUT`, physical `n = 2`) for one Bulk packet (`1024 B` SS / `512 B` HS / `64 B` FS). -/
private def armBulkOut : BaseIO Unit := do
  let mps ← currentBulkMps
  dmaSync dmaBulkOutBufOff 1024 1
  writeTrb dmaBulkOutTrbOff dmaBulkOutBufOff mps trbCtrlNormal
  let rsc ← startEpXfer 2 dmaBulkOutTrbOff
  stWrite stBulkOutRscIdx rsc
  stWrite stBulkOutActive 1
  stWrite stBulkOutReady 0
  stWrite stBulkOutLen 0
  stWrite stBulkOutPos 0

/-- Configures Bulk OUT (`EP1 OUT`, `n=2`) and Bulk IN (`EP1 IN`, `n=3`) on `SET_CONFIGURATION(1)`. -/
private def configureBulkEndpoints : BaseIO Unit := do
  let mps ← currentBulkMps
  -- CRITICAL DWC3 rule: DEPSTARTCFG(XferRscIdx = 2) on EP0 before configuring non-EP0 endpoints!
  let _ ← sendDepCmd 0 (depCmdStartCfg ||| ((2 : UInt64) <<< 16)) 0 0 0

  -- EP1 OUT (physical EP 2): Bulk(2), MPS=512(HS)/64(FS), RxFIFO=0, EP_NUM=2, XFER_COMPLETE_EN
  let p0Out := mkDepCfgParam0 2 mps 0 0
  let p1Out := mkDepCfgParam1 2 0
  let _ ← sendDepCmd 2 depCmdSetEpCfg p0Out p1Out 0
  let _ ← sendDepCmd 2 depCmdSetXferRsc 1 0 0

  -- EP1 IN (physical EP 3): Bulk(2), MPS=512(HS)/64(FS), TxFIFO=1, EP_NUM=3, XFER_COMPLETE_EN
  let p0In := mkDepCfgParam0 2 mps 1 0
  let p1In := mkDepCfgParam1 3 0
  let _ ← sendDepCmd 3 depCmdSetEpCfg p0In p1In 0
  let _ ← sendDepCmd 3 depCmdSetXferRsc 1 0 0

  -- Enable EP0 OUT(0), EP0 IN(1), EP1 OUT(2), EP1 IN(3)
  usbWrite32 regDalepena 0x0000000F
  stWrite stConfigured 1
  stWrite stBulkInBusy 0
  stWrite stBulkInRscIdx 0
  armBulkOut

/-- Disables Bulk endpoints (called on `USBRST`, `DISCONNECT`, or `SET_CONFIGURATION(0)`). -/
private def unconfigureBulkEndpoints : BaseIO Unit := do
  let cfg ← stRead stConfigured
  if cfg != 0 then
    let outAct ← stRead stBulkOutActive
    if outAct != 0 then
      let rOut ← stRead stBulkOutRscIdx
      endEpXfer 2 rOut
    let inBusy ← stRead stBulkInBusy
    if inBusy != 0 then
      let rIn ← stRead stBulkInRscIdx
      endEpXfer 3 rIn
  usbWrite32 regDalepena 0x00000003
  stWrite stConfigured 0
  stWrite stBulkInBusy 0
  stWrite stBulkOutActive 0
  stWrite stBulkOutReady 0
  stWrite stBulkOutLen 0
  stWrite stBulkOutPos 0
  stWrite stBulkOutRscIdx 0
  stWrite stBulkInRscIdx 0

/-! ## 7. USB 2.0 Descriptors ("Silo EL2 Console", VID 0x18D1, PID 0x5110) -/

/-- Loads the requested USB descriptor into `dmaEp0DataBufOff` (`0x1200`).
    Returns the descriptor's total byte length (`0` if unsupported -> caller STALLs EP0). -/
private def loadDescriptor (descType descIdx : UInt64) : BaseIO UInt64 := do
  let spd ← stRead stSpeed
  let isSs : Bool := spd >= 4
  if descType == usbDescDevice then
    -- 18 bytes: USB 3.00 (MPS0=9 -> 512B) when SS, else USB 2.00 (MPS0=64B)
    let w0 : UInt32 := if isSs then 0x03000112 else 0x02000112
    let w1 : UInt32 := if isSs then 0x09000000 else 0x40000000
    dmaWrite32 (dmaEp0DataBufOff + 0x00) w0
    dmaWrite32 (dmaEp0DataBufOff + 0x04) w1
    let bid ← stRead stBoardId
    let devW2 : UInt32 := if bid == 1 then descDevW2Stallion else descDevW2
    dmaWrite32 (dmaEp0DataBufOff + 0x08) devW2
    dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x02010100
    dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x00000103
    return 18
  else if descType == usbDescBos then
    -- 22 bytes: BOS(5) + USB2.0 Ext Cap(7) + SuperSpeed Device Cap(10)
    -- [05 0F 16 00 | 02 07 10 02 | 02 00 00 00 | 0A 10 03 00 | 0E 00 01 0A | FF 07 00 00]
    dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x00160F05
    dmaWrite32 (dmaEp0DataBufOff + 0x04) 0x02100702
    dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x00000002
    dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x0003100A
    dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x0A01000E
    dmaWrite32 (dmaEp0DataBufOff + 0x14) 0x000007FF
    return 22
  else if descType == usbDescDevQual then
    if isSs then return 0 -- USB 3.0 devices STALL GET_DESCRIPTOR(DEVICE_QUALIFIER)
    -- 10 bytes: Device Qualifier (USB 2.00, EP0 MPS=64, 1 Config)
    dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x0200060A
    dmaWrite32 (dmaEp0DataBufOff + 0x04) 0x40000000
    dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x00000001
    return 10
  else if descType == usbDescConfig || descType == usbDescOtherSpeed then
    if isSs && descType == usbDescConfig then
      -- 44 bytes: Config(9) + Intf(9) + EP1 OUT(7, 1024B) + SSComp(6) + EP1 IN(7, 1024B) + SSComp(6)
      -- 00: 09 02 2C 00  | 04: 01 01 00 C0  | 08: 32 09 04 00  | 0C: 00 02 FF 42
      -- 10: 01 02 07 05  | 14: 01 02 00 04  | 18: 00 06 30 00  | 1C: 00 00 00 07
      -- 20: 05 81 02 00  | 24: 04 00 06 30  | 28: 00 00 00 00
      dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x002C0209
      dmaWrite32 (dmaEp0DataBufOff + 0x04) 0xC0000101
      dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x00040932
      dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x51FF0200 -- alt=0, numEPs=2, class=0xFF, subclass=0x51 (Silo, not ADB 0x42!)
      dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x05070201
      dmaWrite32 (dmaEp0DataBufOff + 0x14) 0x04000201
      dmaWrite32 (dmaEp0DataBufOff + 0x18) 0x00300600
      dmaWrite32 (dmaEp0DataBufOff + 0x1C) 0x07000000
      dmaWrite32 (dmaEp0DataBufOff + 0x20) 0x00028105
      dmaWrite32 (dmaEp0DataBufOff + 0x24) 0x30060004
      dmaWrite32 (dmaEp0DataBufOff + 0x28) 0x00000000
      return 44
    -- 32 bytes: Config(9) + Interface 0 Vendor Bulk(9) + EP1 OUT(7) + EP1 IN(7)
    let useFs : Bool :=
      if descType == usbDescConfig then spd == 1 else spd != 1
    let w0 : UInt32 := if descType == usbDescConfig then descCfgW0 else 0x00200709
    let w5 : UInt32 := if useFs then 0x00400201 else 0x02000201 -- EP1 OUT (0x01) Bulk MPS 64/512
    let w7 : UInt32 := if useFs then 0x00004002 else 0x00020002 -- EP1 IN  (0x81) Bulk MPS 64/512
    dmaWrite32 (dmaEp0DataBufOff + 0x00) w0
    dmaWrite32 (dmaEp0DataBufOff + 0x04) 0xC0000101 -- 1 intf, cfgVal=1, iCfg=0, Self-Powered
    dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x000409FA -- 500mA | Intf len=9, type=4, num=0
    dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x51FF0200 -- alt=0, numEPs=2, class=0xFF, subclass=0x51 (Silo, not ADB 0x42!)
    dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x05070201 -- proto=0x01, iIntf=2 | EP len=7, type=5
    dmaWrite32 (dmaEp0DataBufOff + 0x14) w5
    dmaWrite32 (dmaEp0DataBufOff + 0x18) 0x81050700 -- bInterval=0 | EP len=7, type=5, addr=0x81
    dmaWrite32 (dmaEp0DataBufOff + 0x1C) w7
    return 32
  else if descType == usbDescString then
    if descIdx == 0 then
      -- LangID 0x0409 (en-US), 4 bytes
      dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x04090304
      return 4
    else if descIdx == 1 then
      -- "Silo OS" (UTF-16LE), 16 bytes
      dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x00530310
      dmaWrite32 (dmaEp0DataBufOff + 0x04) 0x006C0069
      dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x0020006F
      dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x0053004F
      return 16
    else if descIdx == 2 then
      -- "Silo EL2 Console" (UTF-16LE), 34 bytes
      dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x00530322
      dmaWrite32 (dmaEp0DataBufOff + 0x04) 0x006C0069
      dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x0020006F
      dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x004C0045
      dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x00200032
      dmaWrite32 (dmaEp0DataBufOff + 0x14) 0x006F0043
      dmaWrite32 (dmaEp0DataBufOff + 0x18) 0x0073006E
      dmaWrite32 (dmaEp0DataBufOff + 0x1C) 0x006C006F
      dmaWrite32 (dmaEp0DataBufOff + 0x20) 0x00000065
      return 34
    else if descIdx == 3 then
      let bid ← stRead stBoardId
      if bid == 1 then
        -- "STALLION-EL2" (UTF-16LE), 26 bytes
        dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x0053031A
        dmaWrite32 (dmaEp0DataBufOff + 0x04) 0x00410054
        dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x004C004C
        dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x004F0049
        dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x002D004E
        dmaWrite32 (dmaEp0DataBufOff + 0x14) 0x004C0045
        dmaWrite32 (dmaEp0DataBufOff + 0x18) 0x00000032
        return 26
      else
        -- "KOMODO-EL2" (UTF-16LE), 22 bytes
        dmaWrite32 (dmaEp0DataBufOff + 0x00) 0x004B0316
        dmaWrite32 (dmaEp0DataBufOff + 0x04) 0x004D004F
        dmaWrite32 (dmaEp0DataBufOff + 0x08) 0x0044004F
        dmaWrite32 (dmaEp0DataBufOff + 0x0C) 0x002D004F
        dmaWrite32 (dmaEp0DataBufOff + 0x10) 0x004C0045
        dmaWrite32 (dmaEp0DataBufOff + 0x14) 0x00000032
        return 22
    else
      return 0
  else
    return 0

/-! ## 8. EP0 Control Transfer Handler -/

/-- Starts the EP0 IN Data phase (`CONTROL_DATA` TRB on physical EP 1) for `len` bytes at `dmaEp0DataBufOff`. -/
private def startEp0DataIn (len : UInt64) : BaseIO Unit := do
  dmaSync dmaEp0DataBufOff 64 0
  writeTrb dmaEp0TrbOff dmaEp0DataBufOff len trbCtrlData
  let rsc ← startEpXfer 1 dmaEp0TrbOff
  stWrite stEp0InRscIdx rsc
  stWrite stEp0State ep0StateDataIn

/-- Starts the EP0 OUT Data phase (`CONTROL_DATA` TRB on physical EP 0) for `len` bytes (e.g., USB 3.0 SET_SEL). -/
private def startEp0DataOut (len : UInt64) : BaseIO Unit := do
  dmaSync dmaEp0DataBufOff 64 1
  writeTrb dmaEp0TrbOff dmaEp0DataBufOff len trbCtrlData
  let _ ← startEpXfer 0 dmaEp0TrbOff
  stWrite stEp0State ep0StateDataOut

/-- Handles a completed 8-byte SETUP packet from `dmaSetupBufOff` (`0x1100`). -/
private def handleEp0Setup : BaseIO Unit := do
  dmaSync dmaSetupBufOff 64 1
  let w0u ← dmaRead32 (dmaSetupBufOff + 0x0)
  let w1u ← dmaRead32 (dmaSetupBufOff + 0x4)
  let w0 := w0u.toUInt64
  let w1 := w1u.toUInt64
  let sc ← stRead stSetupCount
  stWrite stSetupCount (sc + 1)
  stWrite stLastSetupW0 w0

  let bmReqType := w0 &&& 0xFF
  let bRequest  := (w0 >>> 8) &&& 0xFF
  let wValue    := (w0 >>> 16) &&& 0xFFFF
  let wIndex    := w1 &&& 0xFFFF
  let wLength   := (w1 >>> 16) &&& 0xFFFF
  let reqType   := (bmReqType >>> 5) &&& 0x3 -- 0 = Standard

  if reqType == 0 then
    if bRequest == usbReqSetAddress then
      let addr := wValue &&& 0x7F
      let dcfg0 ← usbRead32 regDcfg
      -- DCFG.DEVADDR is bits [9:3] (mask 0x3F8)
      let dcfg1 : UInt64 := (dcfg0.toUInt64 &&& (0xFFFFFC07 : UInt64)) ||| (addr <<< 3)
      usbWrite32 regDcfg dcfg1.toUInt32
      stWrite stDevAddr addr
      stWrite stEp0State ep0StateWaitStatus2
    else if bRequest == usbReqSetConfiguration then
      let cfgVal := wValue &&& 0xFF
      if cfgVal == 0 then
        unconfigureBulkEndpoints
        stWrite stEp0State ep0StateWaitStatus2
      else if cfgVal == 1 then
        let already ← stRead stConfigured
        if already == 0 then
          configureBulkEndpoints
        stWrite stEp0State ep0StateWaitStatus2
      else
        stallAndRestartEp0
    else if bRequest == usbReqGetDescriptor then
      let descType := (wValue >>> 8) &&& 0xFF
      let descIdx  := wValue &&& 0xFF
      let avail ← loadDescriptor descType descIdx
      if avail == 0 then
        stallAndRestartEp0
      else
        let sendLen := if avail <= wLength then avail else wLength
        startEp0DataIn sendLen
    else if bRequest == usbReqGetConfiguration then
      let cfg ← stRead stConfigured
      dmaWrite32 dmaEp0DataBufOff cfg.toUInt32
      let sendLen := if wLength >= 1 then 1 else wLength
      startEp0DataIn sendLen
    else if bRequest == usbReqGetStatus then
      -- Device status: bit 0 = Self-Powered (1); Interface/EP status: 0x0000
      let recip := bmReqType &&& 0x1F
      let stVal : UInt32 := if recip == 0 then 0x00000001 else 0x00000000
      dmaWrite32 dmaEp0DataBufOff stVal
      let sendLen := if wLength <= 2 then wLength else 2
      startEp0DataIn sendLen
    else if bRequest == usbReqSetInterface then
      if wIndex == 0 && wValue == 0 then
        stWrite stEp0State ep0StateWaitStatus2
      else
        stallAndRestartEp0
    else if bRequest == usbReqClearFeature then
      -- Clear ENDPOINT_HALT (feature 0) on EP1 OUT(0x01)/EP1 IN(0x81) if host resets pipe
      if (bmReqType &&& 0x1F) == 2 && wValue == 0 then
        if wIndex == 0x01 then
          let _ ← sendDepCmd 2 depCmdClearStall 0 0 0
          stWrite stEp0State ep0StateWaitStatus2
        else if wIndex == 0x81 then
          let _ ← sendDepCmd 3 depCmdClearStall 0 0 0
          stWrite stEp0State ep0StateWaitStatus2
        else
          stWrite stEp0State ep0StateWaitStatus2
      else
        stWrite stEp0State ep0StateWaitStatus2
    else if bRequest == usbReqSetSel then
      let rxLen := if wLength <= 64 then wLength else 6
      if rxLen > 0 then startEp0DataOut rxLen
      else stWrite stEp0State ep0StateWaitStatus2
    else if bRequest == usbReqSetIsochDelay then
      stWrite stEp0State ep0StateWaitStatus2
    else
      stallAndRestartEp0
  else
    stallAndRestartEp0

/-- Handles EP0 (`n = 0` or `n = 1`) endpoint events (`XferComplete`, `XferNotReady`). -/
private def handleEp0Event (epnum evType status : UInt64) : BaseIO Unit := do
  let st ← stRead stEp0State
  if evType == depEvtXferComplete then
    if st == ep0StateSetup && epnum == 0 then
      handleEp0Setup
    else if st == ep0StateDataIn && epnum == 1 then
      stWrite stEp0InRscIdx 0
      stWrite stEp0State ep0StateWaitStatus3
    else if st == ep0StateDataOut && epnum == 0 then
      stWrite stEp0State ep0StateWaitStatus3
    else if st == ep0StateStatusActive then
      armEp0Setup
    else
      armEp0Setup
  else if evType == depEvtXferNotReady then
    if status == depEvtStatCtrlStat then
      if st == ep0StateWaitStatus2 then
        -- 2-stage control transfer: zero-length STATUS2 TRB on EP0 IN (n=1)
        writeTrb dmaEp0TrbOff dmaSetupBufOff 0 trbCtrlStatus2
        let _ ← startEpXfer epnum dmaEp0TrbOff
        stWrite stEp0State ep0StateStatusActive
      else if st == ep0StateWaitStatus3 then
        -- 3-stage control transfer: zero-length STATUS3 TRB on status-phase EP
        writeTrb dmaEp0TrbOff dmaSetupBufOff 0 trbCtrlStatus3
        let _ ← startEpXfer epnum dmaEp0TrbOff
        stWrite stEp0State ep0StateStatusActive

/-! ## 9. Device Event & Bulk Endpoint Event Handlers -/

/-- Handles DWC3 Device-level events (`USBRST`, `CONNECT_DONE`, `DISCONNECT`). -/
private def handleDeviceEvent (evType : UInt64) : BaseIO Unit := do
  if evType == devEvtReset then
    let rc ← stRead stResetCount
    stWrite stResetCount (rc + 1)
    -- Clear DCFG.DEVADDR to 0
    let dcfg0 ← usbRead32 regDcfg
    usbWrite32 regDcfg (dcfg0 &&& 0xFFFFFC07)
    stWrite stDevAddr 0
    unconfigureBulkEndpoints
    -- If an EP0 IN data transfer was interrupted by bus reset, clean up and re-arm SETUP
    let st ← stRead stEp0State
    if st != ep0StateSetup then
      let r0 ← stRead stEp0InRscIdx
      if r0 != 0 then
        endEpXfer 1 r0
        stWrite stEp0InRscIdx 0
      armEp0Setup
  else if evType == devEvtConnectDone then
    let dsts ← usbRead32 regDsts
    let spd := dsts.toUInt64 &&& 0x7
    stWrite stSpeed spd
    let ep0Mps : UInt64 := if spd == 4 || spd == 5 then 512 else 64
    -- Update EP0 OUT (n=0) and EP0 IN (n=1) via DEPCFG(ACTION_MODIFY = 2)
    let p0 := mkDepCfgParam0 0 ep0Mps 0 2
    let _ ← sendDepCmd 0 depCmdSetEpCfg p0 (mkDepCfgParam1 0 1) 0
    let _ ← sendDepCmd 1 depCmdSetEpCfg p0 (mkDepCfgParam1 1 1) 0
  else if evType == devEvtDisconnect then
    unconfigureBulkEndpoints

/-- Handles Bulk OUT (`n = 2`) and Bulk IN (`n = 3`) endpoint events. -/
private def handleBulkEvent (epnum evType : UInt64) : BaseIO Unit := do
  if evType != depEvtXferComplete then return ()
  if epnum == 2 then
    -- Bulk OUT (EP1 OUT) received a packet: compute actual bytes from residual TRB size
    dmaSync dmaBulkOutTrbOff 64 1
    let trbSize ← dmaRead32 (dmaBulkOutTrbOff + 0x8)
    let remain := trbSize.toUInt64 &&& 0x00FFFFFF
    let mps ← currentBulkMps
    let got := if remain <= mps then mps - remain else 0
    stWrite stBulkOutActive 0
    stWrite stBulkOutRscIdx 0
    if got > 0 then
      dmaSync dmaBulkOutBufOff 1024 1
      stWrite stBulkOutLen got
      stWrite stBulkOutPos 0
      stWrite stBulkOutReady 1
    else
      -- Zero-length packet: immediately re-arm Bulk OUT
      armBulkOut
  else if epnum == 3 then
    -- Bulk IN (EP1 IN) transmit completed
    stWrite stBulkInBusy 0
    stWrite stBulkInRscIdx 0

/-- Processes one 32-bit event word from Event Buffer 0. -/
private def dispatchOneEvent (ev : UInt32) : BaseIO Unit := do
  let ec ← stRead stEvtCount
  stWrite stEvtCount (ec + 1)
  if isDeviceEvent ev then
    handleDeviceEvent (devEventType ev)
  else if isEpEvent ev then
    let epnum := epEventNum ev
    let evType := epEventType ev
    let status := epEventStatus ev
    if epnum <= 1 then
      handleEp0Event epnum evType status
    else if epnum == 2 || epnum == 3 then
      handleBulkEvent epnum evType

/-- Bounded non-blocking Event Buffer 0 drain loop (processes up to `fuel` events). -/
private partial def pollEventsLoop (fuel : UInt32) (doneCnt : UInt64) : BaseIO UInt64 := do
  if fuel == 0 then return doneCnt
  let cntReg ← usbRead32 regGevntcount0
  let cntBytes := cntReg.toUInt64 &&& 0xFFFC
  if cntBytes == 0 then return doneCnt
  let off ← stRead stEvtOffset
  -- Cache-invalidate the cacheline containing this event entry before CPU reads it
  let lineOff := off &&& 0xFFFFFFC0
  dmaSync lineOff 64 1
  let ev ← dmaRead32 (dmaEvtBufOff + off)
  let nextOff := (off + 4) &&& 0x0FFC
  stWrite stEvtOffset nextOff
  -- Acknowledge 4 bytes consumed to DWC3 hardware
  usbWrite32 regGevntcount0 4
  dispatchOneEvent ev
  pollEventsLoop (fuel - 1) (doneCnt + 1)

/-! ## 10. Exported Bare-Metal EL2 USB Gadget API -/

/-- Non-destructive DWC3 liveness probe on `usb@11210000`.
    Reads `GSNPSID` (`0x1121C120`) and `DSTS` (`0x1121C70C`) without modifying any register.
    Returns `(GSNPSID <<< 32) ||| DSTS` (expect `GSNPSID` = `0x5533xxxx` or `0x3331xxxx` when `pd_hsi0` is live). -/
@[export silo_usb_probe]
def usbProbe : BaseIO UInt64 := do
  let id ← usbRead32 regGsnpsid
  let dsts ← usbRead32 regDsts
  return (id.toUInt64 <<< 32) ||| dsts.toUInt64

/-- Initializes DWC3 (`usb@11210000`) in USB 2.0 High-Speed Device Gadget mode using a 16 KiB,
    4 KiB-aligned physical DMA arena at `dmaPhysBase`.
    - ONLY asserts `DCTL.CSFTRST` (NEVER `GCTL.CORESOFTRST`), preserving ABL's eUSB2 PHY & TCPC state.
    - Programs Event Buffer 0 (polled `INTMASK=1`), High-Speed `DCFG`, EP0 OUT/IN, initial SETUP TRB,
      and asserts `DCTL.RUN_STOP = 1`.
    - Returns `(GSNPSID <<< 32) ||| DSTS` on success, or `0x00000000_0000Exxx` error code (top 32 = 0). -/
@[export silo_usb_init]
def usbInit (dmaPhysBase : UInt64) : BaseIO UInt64 := do
  -- 1. Probe GSNPSID before touching any control register
  let gsnpsid ← usbRead32 regGsnpsid
  if gsnpsid == 0 || gsnpsid == 0xFFFFFFFF then
    return 0x0000E000

  -- 2. Zero Event Buffer 0 + TRBs + Control Block and record dmaPhysBase
  zeroDmaWords dmaEvtBufOff 1024
  zeroDmaWords dmaEp0TrbOff 48
  zeroDmaWords stDmaPhysLo 20
  stWrite stDmaPhysLo (dmaPhysBase &&& 0xFFFFFFFF)
  stWrite stDmaPhysHi (dmaPhysBase >>> 32)
  dmaSync dmaEvtBufOff dmaEvtBufSize 1

  -- 3. Release PMU USB2/eUSB2 PHY isolation (`0x15463EB0 = 1`), detach unused PIPE3 PHY
  --    (`exynos_usbcon_detach_pipe3_phy`), and run the exact AOSP `phy_exynos_eusb_enable()`
  --    sequence (`phy-exynos-eusb.c:104-340`) BEFORE `DCTL.CSFTRST` so `utmi_clk` toggles!
  let _ ← smcCall4 smcCmdPrivReg pmuUsbPhyIsol 1 1
  delayMs 1
  -- Ensure USBCON linkctrl has bus_filter_bypass=0xF, force_qact=1, dis_*_qact=0xF,
  -- and PIPE3 detached (force_pipe_en=1, force_phystatus=0, force_rxelecidle=1, link_pclk_sel=0)
  let lc0 ← hwRead32 usbconLinkCtrl
  hwWrite32 usbconLinkCtrl (((lc0 &&& 0xFFFDFFFF) ||| 0x00051FF0))
  let cr0 ← hwRead32 usbconClkRst
  hwWrite32 usbconClkRst (cr0 &&& 0xFFFFFFFC) -- link_sw_rst=0, link_pclk_sel=0 (suspend_clk)
  let utmi0 ← hwRead32 usbconUtmiCtrl
  hwWrite32 usbconUtmiCtrl (utmi0 &&& 0xFFFFFFFC) -- exynos_usbcon_dp_pullup_en(0)

  let ecmn0 ← hwRead32 eusbCmnCtrl
  let eusbWasOn : UInt64 := if (ecmn0 &&& 0x1) != 0 then 1 else 0
  if gsnpsid != 0x5533330A then
    -- Exact phy_exynos_eusb_enable() for 19.2 MHz refclk (4nm eUSB2 v0x701 on Tensor G4)
    let erst0 ← hwRead32 eusbRstCtrl
    hwWrite32 eusbRstCtrl (erst0 ||| 0x00000033) -- phy_reset=1, ovrd=1, utmi_port_reset=1, ovrd=1
    let c1 := (ecmn0 &&& 0xFFFFFF8E) ||| 0x00000402 -- rptr_mode(10)=1, ref_freq_sel[6:4]=0, retenable_n(1)=1, phy_enable(0)=0
    hwWrite32 eusbCmnCtrl c1
    let p0 ← hwRead32 eusbPllCfg0
    hwWrite32 eusbPllCfg0 ((p0 &&& 0xFFF000FF) ||| 0x00017000) -- pll_fb_div[19:8] = 368 (0x170 << 8)
    let p1 ← hwRead32 eusbPllCfg1
    hwWrite32 eusbPllCfg1 (p1 &&& 0xFFFFF0FF) -- pll_ref_div[11:8] = 0
    let tse ← hwRead32 eusbTestSe
    hwWrite32 eusbTestSe (tse &&& 0xFFFFFFBF) -- clear test_iddq (bit 6 = 0)
    delayMs 1
    let erst1 ← hwRead32 eusbRstCtrl
    hwWrite32 eusbRstCtrl (erst1 &&& 0xFFFFFFFE) -- release phy_reset (bit 0 = 0)
    delayMs 1
    hwWrite32 eusbCmnCtrl (c1 ||| 0x00000001) -- set phy_enable (bit 0 = 1)
    delayMs 5 -- 1 ms REXT cal + 28 us T4 + 2.5 ms T5 ESE1 port reset
    let erst2 ← hwRead32 eusbRstCtrl
    hwWrite32 eusbRstCtrl (erst2 &&& 0xFFFFFFCF) -- clear utmi_port_reset(4) & ovrd(5)
    delayMs 2
  let phy2 ← usbRead32 regGusb2phycfg
  usbWrite32 regGusb2phycfg (phy2 &&& 0xFFFFFEBF) -- clear ENBLSLPM(8) | SUSPHY(6)
  let phy3 ← usbRead32 regGusb3pipectl
  usbWrite32 regGusb3pipectl (phy3 &&& 0xFFFDFFFF) -- clear SUSPHY(17)
  let dctl0 ← usbRead32 regDctl
  usbWrite32 regDctl (dctl0 &&& 0x7FF7FE1F) -- clear RUN_STOP(31), KEEP_CONNECT(19), ULSTCHNGREQ[8:5]
  let _ ← pollDstsSetMs dstsDevCtrlHltBit 25
  delayMs 40

  -- 4. Pulse DCTL.CSFTRST ONLY (NEVER GCTL.CORESOFTRST!) and poll up to 200 ms (40 x 5 ms)
  let dctl1 ← usbRead32 regDctl
  usbWrite32 regDctl ((dctl1 &&& 0x7FF7FE1F) ||| dctlCsftRstBit)
  let rstOk ← pollDctlClearMs dctlCsftRstBit 40
  if rstOk == 0 then
    let dctlFail ← usbRead32 regDctl
    usbWrite32 regDctl (dctlFail &&& 0x3FF7FE1F)
    delayMs 5

  -- 5. Ensure GCTL.PRTCAPDIR[13:12] = 2 (Device mode) without perturbing PHY/clock bits
  let gctl0 ← usbRead32 regGctl
  let gctl1 := (gctl0 &&& 0xFFFFCFFF) ||| 0x00002000
  usbWrite32 regGctl gctl1

  -- 6. Enable AXI INCR4/8/16 bursts in GSBUSCFG0
  let sbus0 ← usbRead32 regGsbuscfg0
  usbWrite32 regGsbuscfg0 (sbus0 ||| 0x0000000F)

  -- 7. Drain any stale GEVNTCOUNT0, then configure Event Buffer 0 (4096 B, polled INTMASK=1)
  let staleCnt ← usbRead32 regGevntcount0
  if (staleCnt &&& 0xFFFC) != 0 then
    usbWrite32 regGevntcount0 (staleCnt &&& 0xFFFC)
  let evLo := (dmaPhysBase + dmaEvtBufOff).toUInt32
  let evHi := ((dmaPhysBase + dmaEvtBufOff) >>> 32).toUInt32
  usbWrite32 regGevntadrlo0 evLo
  usbWrite32 regGevntadrhi0 evHi
  usbWrite32 regGevntsiz0 gevntSizMaskPolled
  usbWrite32 regGevntcount0 0

  -- 8. Configure DCFG: USB 2.0 High-Speed (DEVSPD[2:0] = 0), DEVADDR[9:3] = 0, NUMP[21:17] = 4
  let dcfg0 ← usbRead32 regDcfg
  usbWrite32 regDcfg ((dcfg0 &&& 0xFFC1FC00) ||| 0x00080000)

  -- 9. Enable Device Events (DISCONN | USBRST | CONNDONE | ULSTCNG | EVNTOVERFLOW)
  usbWrite32 regDevten devtenMask

  -- 10. Initialize physical EP0 OUT (n=0) & EP0 IN (n=1)
  let rStart ← sendDepCmd 0 depCmdStartCfg 0 0 0
  if (rStart >>> 32) == 0 then return 0x0000E002

  let ep0P0 := mkDepCfgParam0 0 64 0 0
  let rCfg0 ← sendDepCmd 0 depCmdSetEpCfg ep0P0 (mkDepCfgParam1 0 1) 0
  if (rCfg0 >>> 32) == 0 then return 0x0000E003
  let rXfr0 ← sendDepCmd 0 depCmdSetXferRsc 1 0 0
  if (rXfr0 >>> 32) == 0 then return 0x0000E004

  let rCfg1 ← sendDepCmd 1 depCmdSetEpCfg ep0P0 (mkDepCfgParam1 1 1) 0
  if (rCfg1 >>> 32) == 0 then return 0x0000E005
  let rXfr1 ← sendDepCmd 1 depCmdSetXferRsc 1 0 0
  if (rXfr1 >>> 32) == 0 then return 0x0000E006

  -- 11. Enable EP0 OUT + EP0 IN and arm initial SETUP TRB
  usbWrite32 regDalepena 0x00000003
  armEp0Setup

  -- 12. Assert eUSB2 vbus_valid_ext + USBCON force_bvalid/vbusvalid + DCTL.RUN_STOP = 1
  let eutmi ← hwRead32 eusbUtmi
  hwWrite32 eusbUtmi (eutmi ||| 0x00001800) -- vbus_valid_ext_ovrd_en(12) | vbus_valid_ext(11)
  let utmi1 ← hwRead32 usbconUtmiCtrl
  hwWrite32 usbconUtmiCtrl (utmi1 ||| 0x00000003) -- force_bvalid(0) | force_vbusvalid(1)
  let dctl2 ← usbRead32 regDctl
  usbWrite32 regDctl ((dctl2 &&& 0x7FF7FE1F) ||| dctlRunStopBit)

  -- Pack diagnostic flags (bit 31 = rstOk, bit 30 = eusbWasOn) into upper unused DSTS bits
  let dsts ← usbRead32 regDsts
  let diagBits : UInt64 := (rstOk <<< 31) ||| (eusbWasOn <<< 30)
  return (gsnpsid.toUInt64 <<< 32) ||| (dsts.toUInt64 &&& 0x3FFFFFFF) ||| diagBits

@[export silo_usb_set_board]
def usbSetBoard (boardId : UInt64) : BaseIO Unit :=
  stWrite stBoardId boardId

/-- Polls DWC3 Event Buffer 0 (non-blocking, up to 16 events per call) and runs the EP0 + Bulk state machines.
    Returns `(eventsProcessed <<< 32) | ((devAddr & 0x7F) <<< 8) | (bulkInBusy <<< 2) | (bulkOutReady <<< 1) | configured`. -/
@[export silo_usb_poll]
def usbPoll : BaseIO UInt64 := do
  let n ← pollEventsLoop 16 0
  let cfg ← stRead stConfigured
  let rxRdy ← stRead stBulkOutReady
  let txBusy ← stRead stBulkInBusy
  let addr ← stRead stDevAddr
  let lo : UInt64 :=
    (cfg &&& (1 : UInt64)) |||
    ((rxRdy &&& (1 : UInt64)) <<< 1) |||
    ((txBusy &&& (1 : UInt64)) <<< 2) |||
    ((addr &&& (0x7F : UInt64)) <<< 8)
  return (n <<< 32) ||| lo

/-- Transmits `nbytes` (`1..8`; `0` or `>8` clamped to `8`) packed little-endian in `word` over Bulk IN (`EP1 IN`).
    Returns `1` if queued for USB DMA transmission, or `0` if not configured / previous TX still in flight. -/
@[export silo_usb_tx_word]
def usbTxWord (word : UInt64) (nbytes : UInt64) : BaseIO UInt64 := do
  let cfg ← stRead stConfigured
  if cfg == 0 then return 0
  let busy0 ← stRead stBulkInBusy
  if busy0 != 0 then
    -- Opportunistically drain completion events once before returning busy
    let _ ← pollEventsLoop 8 0
    let busy1 ← stRead stBulkInBusy
    if busy1 != 0 then return 0
  let len : UInt64 := if nbytes == 0 || nbytes > 8 then 8 else nbytes
  dmaWrite32 (dmaBulkInBufOff + 0x0) word.toUInt32
  dmaWrite32 (dmaBulkInBufOff + 0x4) (word >>> 32).toUInt32
  dmaSync dmaBulkInBufOff 64 0
  writeTrb dmaBulkInTrbOff dmaBulkInBufOff len trbCtrlNormal
  let rsc ← startEpXfer 3 dmaBulkInTrbOff
  stWrite stBulkInRscIdx rsc
  stWrite stBulkInBusy 1
  return 1

/-- Non-blocking read of up to 4 bytes from Bulk OUT (`EP1 OUT`), packed little-endian.
    Returns `(count <<< 32) | data32` (`count` in `1..4`) when data is available, or `0` when empty.
    Automatically re-arms Bulk OUT once the buffered packet is fully consumed. -/
@[export silo_usb_rx_word]
def usbRxWord : BaseIO UInt64 := do
  let cfg ← stRead stConfigured
  if cfg == 0 then return 0
  let rdy ← stRead stBulkOutReady
  if rdy == 0 then return 0
  let len ← stRead stBulkOutLen
  let pos ← stRead stBulkOutPos
  if pos >= len then
    armBulkOut
    return 0
  let rem := len - pos
  let wordOff := pos &&& 0xFFFFFFFC
  let byteInWord := pos &&& 3
  let takeRaw := if rem <= 4 then rem else 4
  let maxInWord := 4 - byteInWord
  let take := if takeRaw <= maxInWord then takeRaw else maxInWord
  let raw ← dmaRead32 (dmaBulkOutBufOff + wordOff)
  let shifted := raw.toUInt64 >>> (byteInWord <<< 3)
  let mask : UInt64 :=
    if take == 1 then 0x000000FF
    else if take == 2 then 0x0000FFFF
    else if take == 3 then 0x00FFFFFF
    else 0xFFFFFFFF
  let nextPos := pos + take
  if nextPos >= len then
    armBulkOut
  else
    stWrite stBulkOutPos nextPos
  return (take <<< 32) ||| (shifted &&& mask)

/-- Convenience single-byte non-blocking read from Bulk OUT (`EP1 OUT`).
    Returns `(1 <<< 8) | byte` when a byte is available, or `0` when empty. -/
@[export silo_usb_rx_byte]
def usbRxByte : BaseIO UInt64 := do
  let cfg ← stRead stConfigured
  if cfg == 0 then return 0
  let rdy ← stRead stBulkOutReady
  if rdy == 0 then return 0
  let len ← stRead stBulkOutLen
  let pos ← stRead stBulkOutPos
  if pos >= len then
    armBulkOut
    return 0
  let wordOff := pos &&& 0xFFFFFFFC
  let shift := (pos &&& 3) <<< 3
  let raw ← dmaRead32 (dmaBulkOutBufOff + wordOff)
  let b := (raw.toUInt64 >>> shift) &&& 0xFF
  let nextPos := pos + 1
  if nextPos >= len then
    armBulkOut
  else
    stWrite stBulkOutPos nextPos
  return ((1 : UInt64) <<< 8) ||| b

/-- Returns diagnostic USB Gadget state word for OLED telemetry:
    `(evtCount <<< 32) | ((setupCount & 0xFF) <<< 24) | ((resetCount & 0xFF) <<< 16) |
     ((bulkInBusy & 1) <<< 15) | ((ep0State & 0xF) <<< 11) | ((speed & 7) <<< 8) |
     ((devAddr & 0x7F) <<< 1) | (configured & 1)`. -/
@[export silo_usb_status]
def usbStatus : BaseIO UInt64 := do
  let cfg   ← stRead stConfigured
  let addr  ← stRead stDevAddr
  let spd   ← stRead stSpeed
  let ep0   ← stRead stEp0State
  let busy  ← stRead stBulkInBusy
  let rsts  ← stRead stResetCount
  let stps  ← stRead stSetupCount
  let evts  ← stRead stEvtCount
  let lo : UInt64 :=
    (cfg &&& (1 : UInt64)) |||
    ((addr &&& (0x7F : UInt64)) <<< 1) |||
    ((spd &&& (0x7 : UInt64)) <<< 8) |||
    ((ep0 &&& (0xF : UInt64)) <<< 11) |||
    ((busy &&& (1 : UInt64)) <<< 15) |||
    ((rsts &&& (0xFF : UInt64)) <<< 16) |||
    ((stps &&& (0xFF : UInt64)) <<< 24)
  return (evts <<< 32) ||| lo

/-- Diagnostic raw DWC3 register reader (`(DSTS <<< 32) | GEVNTCOUNT0`) for live OLED telemetry. -/
@[export silo_usb_regs_diag]
def usbRegsDiag : BaseIO UInt64 := do
  let dsts ← usbRead32 regDsts
  let cnt  ← usbRead32 regGevntcount0
  return (dsts.toUInt64 <<< 32) ||| cnt.toUInt64

end SiloUsb
