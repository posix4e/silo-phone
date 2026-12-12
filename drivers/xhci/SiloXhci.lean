/-! # SiloXhci — Pure Lean 4 Tensor G4 (`komodo` / `zumapro`) USB-C Host `xHCI` & `max77759tcpc@0x25` Driver

Targets Google Pixel 9 Pro XL (`komodo` / Tensor G4 / `zumapro`):
  - **`max77759tcpc@0x25`** (USB-IF TCPCI + Maxim vendor extensions) on `hsi2c_6@0x108D0000`
    (`zuma-caimito-typec.dtsi`, `max777x9-tcpc.dtsi`, `tcpci_max77759_vendor_reg.h`).
  - **Synopsys DWC3 / xHCI 1.1+ Host Controller** at `usb@11210000` (`zuma-usb.dtsi`:
    `CAPLENGTH/HCIVERSION` at `+0x00`, `HCSPARAMS1` at `+0x04`, `HCCPARAMS1` at `+0x10`,
    `DBOFF` at `+0x14`, `RTSOFF` at `+0x18`, `GCTL` at `+0xC110`).
  - **External 5G Modem (Quectel RM520N-GL `2C7C:0801` / CDC-ACM AT) & UVC Camera** descriptor,
    AT-command, and UVC payload parsers + full xHCI Command/Event/Transfer Ring core.

Design invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations in compiled C (`UInt32` / `UInt64` only).
  - Manifest-checked MMIO (`el2_hw_read32` / `el2_hw_write32` / `el2_delay_ms`) and narrow
    bounds-checked 16 KiB DMA boundary (`el2_usb_dma_read32` / `el2_usb_dma_write32` / `el2_usb_dma_sync`).
  - **Device-console-safe by default:** `silo_tcpc_probe`, `silo_tcpc_read_vbus_mv`,
    `silo_xhci_probe`, and `silo_xhci_probe_offsets` are 100% read-only and NEVER disrupt the
    live USB-C `18d1:5110` Device console. Host mode (`silo_xhci_host_init` / `silo_tcpc_enable_host_vbus`)
    is strictly on-demand!
-/

namespace SiloXhci

/-! ## 1. Narrow Hardware & DMA Boundaries (Zero Raw Pointers in Lean) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-- Bounds-checked 32-bit LE read from the 16 KiB USB DMA arena (`off < 0x4000`, 4 B aligned). -/
@[extern "el2_usb_dma_read32"]
opaque dmaRead32 (off : UInt64) : BaseIO UInt32

/-- Bounds-checked 32-bit LE write to the 16 KiB USB DMA arena (`off < 0x4000`, 4 B aligned). -/
@[extern "el2_usb_dma_write32"]
opaque dmaWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit

/-- Cache maintenance on `[off, off + len)` in the 16 KiB USB DMA arena (`dir=0` clean, `dir=1` civac). -/
@[extern "el2_usb_dma_sync"]
opaque dmaSync (off : UInt64) (len : UInt64) (dir : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) HSI2C6, TCPC & xHCI Register Map -/

-- `hsi2c_6@108D0000` (shared with `max77779fg@0x36` and `max77779sp@0x60`; ABL clocks live!)
def hsi2c6Base       : UInt64 := 0x108D0000
def tcpcSlaveAddr    : UInt64 := 0x25 -- max77759tcpc@25 (`max777x9-tcpc.dtsi`)

-- Standard USB-IF TCPCI Registers (`include/linux/usb/tcpci.h`)
def tcpcRegVendorId       : UInt64 := 0x00 -- 16-bit LE (Maxim = 0x0B6A)
def tcpcRegProductId      : UInt64 := 0x02 -- 16-bit LE
def tcpcRegBcdDev         : UInt64 := 0x04 -- 16-bit LE
def tcpcRegAlert          : UInt64 := 0x10 -- 16-bit LE
def tcpcRegTcpcCtrl       : UInt64 := 0x19 -- 8-bit (bit 0 = orientation: 0=CC1, 1=CC2)
def tcpcRegRoleCtrl       : UInt64 := 0x1A -- 8-bit ([6]=DRP, [5:4]=RpVal, [3:2]=CC2, [1:0]=CC1)
def tcpcRegPowerCtrl      : UInt64 := 0x1C -- 8-bit ([0]=VCONN, [4]=AUTO_DISCH, [6]=VBUS_MON)
def tcpcRegCcStatus       : UInt64 := 0x1D -- 8-bit ([5]=TOGGLING, [4]=TERM, [3:2]=CC2, [1:0]=CC1)
def tcpcRegPowerStatus    : UInt64 := 0x1E -- 8-bit ([4]=SRC_VBUS, [2]=VBUS_PRES, [0]=SNK_VBUS)
def tcpcRegFaultStatus    : UInt64 := 0x1F -- 8-bit
def tcpcRegExtStatus      : UInt64 := 0x20 -- 8-bit ([0]=VSAFE0V)
def tcpcRegCommand        : UInt64 := 0x23 -- 8-bit command register
def tcpcRegVbusVoltage    : UInt64 := 0x70 -- 16-bit LE ([9:0] * 25 mV)

-- Standard TCPCI Commands (`TCPC_COMMAND = 0x23`)
def tcpcCmdDisableSinkVbus : UInt32 := 0x44
def tcpcCmdSinkVbus        : UInt32 := 0x55
def tcpcCmdDisableSrcVbus  : UInt32 := 0x66
def tcpcCmdSrcVbusDefault  : UInt32 := 0x77
def tcpcCmdLook4Connection : UInt32 := 0x99

-- Maxim `max77759` / `max77779` Vendor Registers (`tcpci_max77759_vendor_reg.h`)
def tcpcRegVendorExtBst   : UInt64 := 0x92 -- BIT(0) = EXT_BST_EN (5V OTG external boost)
def tcpcRegVendorUsbSw    : UInt64 := 0x93 -- 0x09 = USBSW_CONNECT, 0x00 = DISCONNECT
def tcpcRegVendorSbuSw    : UInt64 := 0x94
def tcpcUsbSwConnect      : UInt32 := 0x09

-- Synopsys DWC3 / xHCI Base (`usb@11210000`, `reg = <0x0 0x11210000 0x10000>`)
def xhciBase          : UInt64 := 0x11210000
def xhciMmioSize      : UInt64 := 0x00010000

-- xHCI Capability Register Offsets (Read-Only, safe even in Device mode!)
def xhciRegCapLength  : UInt64 := 0x0000 -- [7:0]=CAPLENGTH, [31:16]=HCIVERSION
def xhciRegHcsParams1 : UInt64 := 0x0004 -- [7:0]=MaxSlots, [18:8]=MaxIntrs, [31:24]=MaxPorts
def xhciRegHcsParams2 : UInt64 := 0x0008 -- [3:0]=IST, [7:4]=ERSTMax, [31:27]|[25:21]=Scratchpads
def xhciRegHcsParams3 : UInt64 := 0x000C
def xhciRegHccParams1 : UInt64 := 0x0010 -- [0]=AC64, [2]=CSZ, [31:16]=xECP
def xhciRegDbOff      : UInt64 := 0x0014 -- Doorbell Array Offset
def xhciRegRtsOff     : UInt64 := 0x0018 -- Runtime Registers Offset
def xhciRegHccParams2 : UInt64 := 0x001C

-- xHCI Operational Register Offsets (relative to `xhciBase + capLength`)
def xhciOpUsbCmd      : UInt64 := 0x0000 -- [0]=R/S, [1]=HCRST, [2]=INTE, [3]=HSEE
def xhciOpUsbSts      : UInt64 := 0x0004 -- [0]=HCH, [2]=HSE, [3]=EINT, [4]=PCD, [11]=CNR
def xhciOpPageSize    : UInt64 := 0x0008
def xhciOpDnCtrl      : UInt64 := 0x0014
def xhciOpCrcrLo      : UInt64 := 0x0018 -- [0]=RCS, [3]=CRR, [31:6]=RingPtrLo
def xhciOpCrcrHi      : UInt64 := 0x001C
def xhciOpDcbaapLo    : UInt64 := 0x0030 -- 64-byte aligned DCBAA base
def xhciOpDcbaapHi    : UInt64 := 0x0034
def xhciOpConfig      : UInt64 := 0x0038 -- [7:0]=MaxSlotsEn
def xhciOpPortScBase  : UInt64 := 0x0400 -- PORTSC(n) = 0x400 + n * 0x10

-- xHCI Runtime Interrupter 0 Offsets (relative to `xhciBase + rtsOff + 0x20`)
def xhciIrIman        : UInt64 := 0x0000 -- [0]=IP, [1]=IE
def xhciIrImod        : UInt64 := 0x0004
def xhciIrErstSz      : UInt64 := 0x0008 -- [15:0]=ERST Size
def xhciIrErstBaLo    : UInt64 := 0x0010
def xhciIrErstBaHi    : UInt64 := 0x0014
def xhciIrErdpLo      : UInt64 := 0x0018 -- [3]=EHB (RW1C)
def xhciIrErdpHi      : UInt64 := 0x001C

-- DWC3 Global Control (`GCTL.PRTCAPDIR[13:12]`: 1=Host, 2=Device, 3=OTG)
def dwc3RegGctl       : UInt64 := 0xC110
def dwc3RegGsnpsid    : UInt64 := 0xC120

/-! ## 3. 16 KiB xHCI DMA Arena Layout (`0x0000 .. 0x3FFF`, all 64-byte aligned) -/

def dmaSize           : UInt64 := 0x4000
def dmaDcbaaOff       : UInt64 := 0x0000 -- 256 B  (32 slots * 8 B)
def dmaCmdRingOff     : UInt64 := 0x0100 -- 1024 B (64 TRBs * 16 B)
def dmaErstOff        : UInt64 := 0x0500 -- 64 B   (1 ERST entry = 16 B)
def dmaEvtRingOff     : UInt64 := 0x0600 -- 1024 B (64 TRBs * 16 B)
def dmaEp0RingOff     : UInt64 := 0x0A00 -- 512 B  (32 TRBs * 16 B)
def dmaBulkOutRingOff : UInt64 := 0x0C00 -- 512 B  (32 TRBs * 16 B)
def dmaBulkInRingOff  : UInt64 := 0x0E00 -- 512 B  (32 TRBs * 16 B)
def dmaInCtxOff       : UInt64 := 0x1000 -- 2048 B (Input Context, supports CSZ=0/1)
def dmaDevCtxOff      : UInt64 := 0x1800 -- 2048 B (Output Device Context Slot 1)
def dmaScratchOff     : UInt64 := 0x2000 -- 4096 B (4 KiB Scratchpad Page 0)
def dmaCtrlBufOff     : UInt64 := 0x3000 -- 2048 B (Descriptor / UVC Probe-Commit Buffer)
def dmaAtTxBufOff     : UInt64 := 0x3800 -- 512 B  (Quectel AT Command TX Buffer)
def dmaAtRxBufOff     : UInt64 := 0x3A00 -- 512 B  (Quectel AT Response RX Buffer)
def dmaCtrlBlockOff   : UInt64 := 0x3C00 -- 1024 B (CPU-only Driver State)

def cmdRingSize       : UInt64 := 64 -- 63 command TRBs + 1 Link TRB at index 63
def evtRingSize       : UInt64 := 64
def xferRingSize      : UInt64 := 32 -- 31 transfer TRBs + 1 Link TRB at index 31

-- CPU-only Control Block Field Offsets (relative to `dmaCtrlBlockOff = 0x3C00`)
def cbPhysLo          : UInt64 := dmaCtrlBlockOff + 0x00
def cbPhysHi          : UInt64 := dmaCtrlBlockOff + 0x04
def cbOpBaseOff       : UInt64 := dmaCtrlBlockOff + 0x08
def cbRtBaseOff       : UInt64 := dmaCtrlBlockOff + 0x0C
def cbDbBaseOff       : UInt64 := dmaCtrlBlockOff + 0x10
def cbCmdEnq          : UInt64 := dmaCtrlBlockOff + 0x14
def cbCmdCycle        : UInt64 := dmaCtrlBlockOff + 0x18
def cbEvtDeq          : UInt64 := dmaCtrlBlockOff + 0x1C
def cbEvtCycle        : UInt64 := dmaCtrlBlockOff + 0x20
def cbBulkOutEnq      : UInt64 := dmaCtrlBlockOff + 0x24
def cbBulkOutCycle    : UInt64 := dmaCtrlBlockOff + 0x28
def cbBulkInEnq       : UInt64 := dmaCtrlBlockOff + 0x2C
def cbBulkInCycle     : UInt64 := dmaCtrlBlockOff + 0x30
def cbHostReady       : UInt64 := dmaCtrlBlockOff + 0x34

/-! ## 4. Pure xHCI TRB, Slot/Endpoint Context, and Modem/UVC Protocol Builders -/

-- xHCI TRB Type Codes (Spec 1.2 Table 6-91)
def trbNormal         : UInt64 := 1
def trbSetupStage     : UInt64 := 2
def trbDataStage      : UInt64 := 3
def trbStatusStage    : UInt64 := 4
def trbIsoch          : UInt64 := 5
def trbLink           : UInt64 := 6
def trbNoOp           : UInt64 := 8
def trbEnableSlot     : UInt64 := 9
def trbDisableSlot    : UInt64 := 10
def trbAddressDevice  : UInt64 := 11
def trbConfigureEp    : UInt64 := 12
def trbResetEp        : UInt64 := 14
def trbNoOpCmd        : UInt64 := 23
def trbTransferEvent  : UInt64 := 32
def trbCmdCompletion  : UInt64 := 33
def trbPortStatusChg  : UInt64 := 34

-- xHCI Completion Codes (Table 6-90)
def ccSuccess         : UInt64 := 1
def ccStallError      : UInt64 := 6
def ccShortPacket     : UInt64 := 13

-- xHCI Endpoint Types (Table 6-9) & USB Speeds
def epTypeIsochOut    : UInt64 := 1
def epTypeBulkOut     : UInt64 := 2
def epTypeIntrOut     : UInt64 := 3
def epTypeControl     : UInt64 := 4
def epTypeIsochIn     : UInt64 := 5
def epTypeBulkIn      : UInt64 := 6
def epTypeIntrIn      : UInt64 := 7

def speedFull         : UInt64 := 1
def speedLow          : UInt64 := 2
def speedHigh         : UInt64 := 3
def speedSuper        : UInt64 := 4

/-- Builds generic xHCI TRB DW3 (`Control` word):
    - `[0]`     = Cycle bit (`cycle & 1`)
    - `[5]`     = IOC (Interrupt On Completion, `ioc & 1`)
    - `[15:10]` = TRB Type (`trbType & 0x3F`)
    - `[31:16]` = Extra upper flags (e.g. Slot ID `[31:24]`, TRT `[17:16]`, DIR `[16]`, BSR `[9]`). -/
@[inline]
def trbBuildDw3 (trbType cycle ioc extraFlags : UInt64) : UInt32 :=
  (((trbType &&& 0x3F) <<< 10) ||| ((ioc &&& 1) <<< 5) ||| (cycle &&& 1) ||| extraFlags).toUInt32

/-- Builds xHCI Link TRB DW3 (`TRB Type = 6`, `TC = bit 1` Toggle Cycle, `cycle = bit 0`). -/
@[inline]
def trbBuildLinkDw3 (cycle toggleCycle : UInt64) : UInt32 :=
  trbBuildDw3 trbLink cycle 0 ((toggleCycle &&& 1) <<< 1)

/-- Builds xHCI Setup Stage TRB DW0 (`bmRequestType | (bRequest << 8) | (wValue << 16)`). -/
@[inline]
def trbBuildSetupDw0 (bmReqType bReq wValue : UInt64) : UInt32 :=
  let b0 : UInt64 := bmReqType &&& (0xFF : UInt64)
  let b1 : UInt64 := (bReq &&& (0xFF : UInt64)) <<< 8
  let b2 : UInt64 := (wValue &&& (0xFFFF : UInt64)) <<< 16
  (b0 ||| b1 ||| b2).toUInt32

/-- Builds xHCI Setup Stage TRB DW1 (`wIndex | (wLength << 16)`). -/
@[inline]
def trbBuildSetupDw1 (wIndex wLength : UInt64) : UInt32 :=
  let b0 : UInt64 := wIndex &&& (0xFFFF : UInt64)
  let b1 : UInt64 := (wLength &&& (0xFFFF : UInt64)) <<< 16
  (b0 ||| b1).toUInt32

/-- Builds xHCI Setup Stage TRB DW2 (`TRB Transfer Length = 8`). -/
def trbBuildSetupDw2 : UInt32 := 8

/-- Builds xHCI Setup Stage TRB DW3 (`IDT = bit 6`, `TRT = [17:16]`: `0=NoData`, `2=OUT`, `3=IN`). -/
@[inline]
def trbBuildSetupDw3 (cycle trt : UInt64) : UInt32 :=
  trbBuildDw3 trbSetupStage cycle 0 (((trt &&& 3) <<< 16) ||| ((1 : UInt64) <<< 6))

/-- Builds xHCI Data Stage TRB DW3 (`DIR = bit 16`: `0=OUT`, `1=IN`). -/
@[inline]
def trbBuildDataDw3 (cycle dirIn ioc : UInt64) : UInt32 :=
  trbBuildDw3 trbDataStage cycle ioc ((dirIn &&& 1) <<< 16)

/-- Builds xHCI Status Stage TRB DW3 (`DIR = bit 16`: opposite of data stage, `IOC = 1`). -/
@[inline]
def trbBuildStatusDw3 (cycle dirIn : UInt64) : UInt32 :=
  trbBuildDw3 trbStatusStage cycle 1 ((dirIn &&& 1) <<< 16)

/-- Builds xHCI Normal Bulk Transfer TRB DW3 (`ISP = bit 2`, `IOC = bit 5`, `cycle = bit 0`). -/
@[inline]
def trbBuildNormalDw3 (cycle ioc isp : UInt64) : UInt32 :=
  trbBuildDw3 trbNormal cycle ioc ((isp &&& 1) <<< 2)

/-- Builds xHCI Address Device Command TRB DW3 (`Slot ID = [31:24]`, `BSR = bit 9`). -/
@[inline]
def trbBuildAddressDevDw3 (cycle slotId bsr : UInt64) : UInt32 :=
  trbBuildDw3 trbAddressDevice cycle 0 (((slotId &&& 0xFF) <<< 24) ||| ((bsr &&& 1) <<< 9))

/-- Builds xHCI Configure Endpoint Command TRB DW3 (`Slot ID = [31:24]`). -/
@[inline]
def trbBuildConfigureEpDw3 (cycle slotId : UInt64) : UInt32 :=
  trbBuildDw3 trbConfigureEp cycle 0 ((slotId &&& 0xFF) <<< 24)

-- Pure Event TRB Bitfield Extractors
@[inline] def trbExtractCycle (dw3 : UInt32) : UInt64 := dw3.toUInt64 &&& 1
@[inline] def trbExtractType (dw3 : UInt32) : UInt64 := (dw3.toUInt64 >>> 10) &&& 0x3F
@[inline] def trbExtractEpId (dw3 : UInt32) : UInt64 := (dw3.toUInt64 >>> 16) &&& 0x1F
@[inline] def trbExtractSlotId (dw3 : UInt32) : UInt64 := (dw3.toUInt64 >>> 24) &&& 0xFF
@[inline] def trbExtractCompCode (dw2 : UInt32) : UInt64 := (dw2.toUInt64 >>> 24) &&& 0xFF
@[inline] def trbExtractXferLen (dw2 : UInt32) : UInt64 := dw2.toUInt64 &&& 0x00FFFFFF

-- Pure Slot & Endpoint Context Builders (xHCI §6.2.2 / §6.2.3)
@[inline]
def buildSlotCtxDw0 (routeString speed ctxEntries : UInt64) : UInt32 :=
  (((ctxEntries &&& 0x1F) <<< 27) ||| ((speed &&& 0xF) <<< 20) ||| (routeString &&& 0xFFFFF)).toUInt32

@[inline]
def buildSlotCtxDw1 (rootHubPortNum : UInt64) : UInt32 :=
  ((rootHubPortNum &&& 0xFF) <<< 16).toUInt32

@[inline]
def buildEpCtxDw1 (epType mps maxBurst cerr : UInt64) : UInt32 :=
  (((mps &&& 0xFFFF) <<< 16) ||| ((maxBurst &&& 0xFF) <<< 8) |||
   ((epType &&& 0x7) <<< 3) ||| ((cerr &&& 0x3) <<< 1)).toUInt32

/-- Default EP0 Max Packet Size for xHCI Port Speed ID (`PSIV`). -/
def ep0MpsForSpeed (speed : UInt64) : UInt64 :=
  if speed == speedSuper then 512
  else if speed == speedLow then 8
  else 64

/-- Maps a USB `bEndpointAddress` (`epNum | (dirIn << 7)`) to xHCI Device Context Index (`DCI ∈ 1..31`):
    - `0x00` (EP0) -> `1`
    - `0x01` (EP1 OUT) -> `2`, `0x81` (EP1 IN) -> `3`
    - `0x02` (EP2 OUT) -> `4`, `0x82` (EP2 IN) -> `5`, etc. -/
def epAddrToDci (epAddr : UInt64) : UInt64 :=
  let epNum := epAddr &&& 0xF
  if epNum == 0 then 1
  else (epNum <<< 1) + ((epAddr >>> 7) &&& 1)

/-! ### External 5G Modem (Quectel RM520N-GL / CDC-ACM) & UVC Camera Classifiers -/

def usbVidQuectel    : UInt64 := 0x2C7C
def usbPidRm520nGl   : UInt64 := 0x0801
def usbPidRm500q     : UInt64 := 0x0800

def usbClassCdc      : UInt64 := 0x02
def usbClassCdcData  : UInt64 := 0x0A
def usbClassVideo    : UInt64 := 0x0E
def usbClassMiscIad  : UInt64 := 0xEF
def usbClassVendor   : UInt64 := 0xFF

def devKindUnknown   : UInt64 := 0
def devKindQuectel5G : UInt64 := 1
def devKindCdcAcm    : UInt64 := 2
def devKindUvcCam    : UInt64 := 3

/-- Classifies an enumerated USB device from `(idVendor, idProduct, bDeviceClass)`. -/
def classifyUsbDevice (vid pid devClass : UInt64) : UInt64 :=
  if vid == usbVidQuectel && (pid == usbPidRm520nGl || pid == usbPidRm500q || pid >= 0x0100) then
    devKindQuectel5G
  else if devClass == usbClassCdc then
    devKindCdcAcm
  else if devClass == usbClassVideo || devClass == usbClassMiscIad then
    devKindUvcCam
  else
    devKindUnknown

def ifKindUnknown    : UInt64 := 0
def ifKindCdcControl : UInt64 := 1
def ifKindCdcData    : UInt64 := 2
def ifKindQuectelAt  : UInt64 := 3
def ifKindUvcControl : UInt64 := 4
def ifKindUvcStream  : UInt64 := 5

/-- Classifies a USB interface descriptor `(bInterfaceClass, bInterfaceSubClass, bInterfaceProtocol)`. -/
def classifyUsbInterface (ifClass ifSubClass ifProto : UInt64) : UInt64 :=
  if ifClass == usbClassCdc && ifSubClass == 0x02 then ifKindCdcControl
  else if ifClass == usbClassCdcData then ifKindCdcData
  else if ifClass == usbClassVendor && (ifSubClass == 0xFF || ifSubClass == 0x00) && (ifProto == 0x00 || ifProto == 0x30 || ifProto == 0xFF) then
    ifKindQuectelAt
  else if ifClass == usbClassVideo && ifSubClass == 0x01 then ifKindUvcControl
  else if ifClass == usbClassVideo && ifSubClass == 0x02 then ifKindUvcStream
  else ifKindUnknown

/-- Parses a USB Endpoint Descriptor triple `(bEndpointAddress, bmAttributes, wMaxPacketSize)` into:
    `(dci <<< 40) | (dirIn <<< 32) | (xferType <<< 24) | (epNum <<< 16) | (mps & 0xFFFF)`. -/
def parseEndpointDesc (epAddr bmAttr wMaxPkt : UInt64) : UInt64 :=
  let dci      := epAddrToDci epAddr
  let dirIn    := (epAddr >>> 7) &&& 1
  let epNum    := epAddr &&& 0xF
  let xferType := bmAttr &&& 0x3
  let mps      := wMaxPkt &&& 0x7FF -- bits [10:0] per USB 2.0/3.0
  (dci <<< 40) ||| (dirIn <<< 32) ||| (xferType <<< 24) ||| (epNum <<< 16) ||| mps

-- Quectel RM520N-GL / CDC-ACM AT Command Little-Endian Words
def atCmdPingWord : UInt64 := 0x000000000A0D5441 -- "AT\r\n" (4 bytes)
def atCmdCsqWord  : UInt64 := 0x0A0D5153432B5441 -- "AT+CSQ\r\n" (8 bytes)
def atCmdAtiWord  : UInt64 := 0x0000000A0D495441 -- "ATI\r\n" (5 bytes)

/-- True iff the first 8-byte little-endian word of an AT response starts with `"OK\r\n"`
    (`0x0A0D4B4F`) or `"\r\nOK\r\n"` (`0x0A0D4B4F0A0D`). -/
def atResponseIsOk (w0 : UInt64) : Bool :=
  (w0 &&& 0xFFFFFFFF) == 0x0A0D4B4F ||
  (w0 &&& 0xFFFFFFFFFFFF) == 0x0A0D4B4F0A0D

/-- True iff the first 8-byte little-endian word of an AT response starts with `"ERROR"`
    (`0x524F525245`) or `"\r\nERROR"` (`0x524F5252450A0D`). -/
def atResponseIsError (w0 : UInt64) : Bool :=
  (w0 &&& 0xFFFFFFFFFF) == 0x524F525245 ||
  (w0 &&& 0xFFFFFFFFFFFFFF) == 0x524F5252450A0D

-- UVC 1.1 / 1.5 Control Requests (`VS_PROBE_CONTROL = 0x01`, `VS_COMMIT_CONTROL = 0x02`)
def uvcVsProbeControl  : UInt64 := 0x01
def uvcVsCommitControl : UInt64 := 0x02
def uvcReqSetCur       : UInt64 := 0x01
def uvcReqGetCur       : UInt64 := 0x81

/-- Builds the 64-bit USB SETUP packet for UVC `GET_CUR` (`bmRequestType=0xA1`, `bRequest=0x81`). -/
def uvcBuildGetCurSetup (cs vsIface wLength : UInt64) : UInt64 :=
  let lo := (trbBuildSetupDw0 0xA1 uvcReqGetCur ((cs &&& 0xFF) <<< 8)).toUInt64
  let hi := (trbBuildSetupDw1 (vsIface &&& 0xFF) wLength).toUInt64
  (hi <<< 32) ||| lo

/-- Builds the 64-bit USB SETUP packet for UVC `SET_CUR` (`bmRequestType=0x21`, `bRequest=0x01`). -/
def uvcBuildSetCurSetup (cs vsIface wLength : UInt64) : UInt64 :=
  let lo := (trbBuildSetupDw0 0x21 uvcReqSetCur ((cs &&& 0xFF) <<< 8)).toUInt64
  let hi := (trbBuildSetupDw1 (vsIface &&& 0xFF) wLength).toUInt64
  (hi <<< 32) ||| lo

/-- Parses a UVC Payload Header's first two bytes (`bHeaderLength`, `bmHeaderInfo`):
    Returns `0` if invalid (`bHeaderLength < 2` or `ERR` bit 6 set), else
    `(1 <<< 16) | ((eof & 1) <<< 9) | ((fid & 1) <<< 8) | (hdrLen & 0xFF)`. -/
def uvcParsePayloadHeader (hdrLen bmInfo : UInt64) : UInt64 :=
  let len := hdrLen &&& 0xFF
  let info := bmInfo &&& 0xFF
  if len < 2 || (info &&& 0x40) != 0 then 0
  else
    let fid := info &&& 1
    let eof := (info >>> 1) &&& 1
    ((1 : UInt64) <<< 16) ||| (eof <<< 9) ||| (fid <<< 8) ||| len

/-! ## 5. Kernel-Checked `decide` Proofs (TRBs, DMA Layout, TCPC, Modem & UVC) -/

def isValidXhciOff (off : UInt64) : Bool :=
  (off &&& 3) == 0 && off < xhciMmioSize

def isAligned64 (off : UInt64) : Bool :=
  (off &&& 63) == 0

theorem tcpc_and_xhci_offsets_valid :
    (tcpcSlaveAddr <<< 10) = 0x9400 ∧
    isValidXhciOff xhciRegCapLength = true ∧
    isValidXhciOff xhciRegHcsParams1 = true ∧
    isValidXhciOff xhciRegHccParams1 = true ∧
    isValidXhciOff xhciRegDbOff = true ∧
    isValidXhciOff xhciRegRtsOff = true ∧
    isValidXhciOff dwc3RegGctl = true ∧
    isValidXhciOff dwc3RegGsnpsid = true := by
  decide

theorem xhci_dma_layout_aligned_and_disjoint :
    isAligned64 dmaDcbaaOff = true ∧
    isAligned64 dmaCmdRingOff = true ∧
    isAligned64 dmaErstOff = true ∧
    isAligned64 dmaEvtRingOff = true ∧
    isAligned64 dmaEp0RingOff = true ∧
    isAligned64 dmaBulkOutRingOff = true ∧
    isAligned64 dmaBulkInRingOff = true ∧
    isAligned64 dmaInCtxOff = true ∧
    isAligned64 dmaDevCtxOff = true ∧
    (dmaScratchOff &&& 0xFFF) = 0 ∧
    isAligned64 dmaCtrlBufOff = true ∧
    isAligned64 dmaAtTxBufOff = true ∧
    isAligned64 dmaAtRxBufOff = true ∧
    isAligned64 dmaCtrlBlockOff = true ∧
    dmaDcbaaOff + 256 ≤ dmaCmdRingOff ∧
    dmaCmdRingOff + 1024 ≤ dmaErstOff ∧
    dmaErstOff + 64 ≤ dmaEvtRingOff ∧
    dmaEvtRingOff + 1024 ≤ dmaEp0RingOff ∧
    dmaEp0RingOff + 512 ≤ dmaBulkOutRingOff ∧
    dmaBulkOutRingOff + 512 ≤ dmaBulkInRingOff ∧
    dmaBulkInRingOff + 512 ≤ dmaInCtxOff ∧
    dmaInCtxOff + 2048 ≤ dmaDevCtxOff ∧
    dmaDevCtxOff + 2048 ≤ dmaScratchOff ∧
    dmaScratchOff + 4096 ≤ dmaCtrlBufOff ∧
    dmaCtrlBufOff + 2048 ≤ dmaAtTxBufOff ∧
    dmaAtTxBufOff + 512 ≤ dmaAtRxBufOff ∧
    dmaAtRxBufOff + 512 ≤ dmaCtrlBlockOff ∧
    dmaCtrlBlockOff + 1024 = dmaSize := by
  decide

theorem xhci_trb_bitfields_exact :
    -- Link TRB: type=6 (6<<10=0x1800), TC=1 (bit 1), cycle=1 (bit 0) -> 0x1803
    trbBuildLinkDw3 1 1 = 0x00001803 ∧
    -- Enable Slot Cmd: type=9 (0x2400), cycle=1 -> 0x2401
    trbBuildDw3 trbEnableSlot 1 0 0 = 0x00002401 ∧
    -- No-Op Cmd: type=23 (0x5C00), cycle=1 -> 0x5C01
    trbBuildDw3 trbNoOpCmd 1 0 0 = 0x00005C01 ∧
    -- Address Device Cmd: slot=1, BSR=0, cycle=1 -> 0x01002C01
    trbBuildAddressDevDw3 1 1 0 = 0x01002C01 ∧
    -- Configure Endpoint Cmd: slot=1, cycle=1 -> 0x01003001
    trbBuildConfigureEpDw3 1 1 = 0x01003001 ∧
    -- Setup Stage (GET_DESCRIPTOR Device, IN TRT=3, IDT=1, cycle=1) -> 0x00030841
    trbBuildSetupDw0 0x80 0x06 0x0100 = 0x01000680 ∧
    trbBuildSetupDw1 0x0000 18 = 0x00120000 ∧
    trbBuildSetupDw3 1 3 = 0x00030841 ∧
    -- Data Stage IN with IOC=1, cycle=1 -> 0x00010C21
    trbBuildDataDw3 1 1 1 = 0x00010C21 ∧
    -- Status Stage OUT with IOC=1, cycle=1 -> 0x00001021
    trbBuildStatusDw3 1 0 = 0x00001021 ∧
    -- Normal Bulk TRB with ISP=1, IOC=1, cycle=1 -> 0x00000425
    trbBuildNormalDw3 1 1 1 = 0x00000425 ∧
    -- Event TRB extractor roundtrip (Command Completion=33, Slot=3, EP=0, CC=1 Success)
    trbExtractType 0x03008401 = trbCmdCompletion ∧
    trbExtractCycle 0x03008401 = 1 ∧
    trbExtractSlotId 0x03008401 = 3 ∧
    trbExtractCompCode 0x01000000 = ccSuccess ∧
    trbExtractXferLen 0x0D000040 = 64 ∧
    trbExtractCompCode 0x0D000040 = ccShortPacket := by
  decide

theorem xhci_slot_ep_context_and_dci_exact :
    buildSlotCtxDw0 0 speedSuper 1 = 0x08400000 ∧
    buildSlotCtxDw1 2 = 0x00020000 ∧
    buildEpCtxDw1 epTypeControl 64 0 3 = 0x00400026 ∧
    buildEpCtxDw1 epTypeBulkIn 512 0 3 = 0x02000036 ∧
    buildEpCtxDw1 epTypeBulkOut 512 0 3 = 0x02000016 ∧
    ep0MpsForSpeed speedSuper = 512 ∧
    ep0MpsForSpeed speedHigh = 64 ∧
    ep0MpsForSpeed speedLow = 8 ∧
    epAddrToDci 0x00 = 1 ∧
    epAddrToDci 0x01 = 2 ∧
    epAddrToDci 0x81 = 3 ∧
    epAddrToDci 0x02 = 4 ∧
    epAddrToDci 0x82 = 5 := by
  decide

theorem quectel_and_uvc_classifiers_exact :
    -- Quectel RM520N-GL 5G modem
    classifyUsbDevice usbVidQuectel usbPidRm520nGl 0xEF = devKindQuectel5G ∧
    classifyUsbInterface 0xFF 0xFF 0x30 = ifKindQuectelAt ∧
    classifyUsbInterface 0x02 0x02 0x01 = ifKindCdcControl ∧
    classifyUsbInterface 0x0A 0x00 0x00 = ifKindCdcData ∧
    -- UVC camera
    classifyUsbDevice 0x046D 0x082D 0xEF = devKindUvcCam ∧
    classifyUsbInterface 0x0E 0x01 0x00 = ifKindUvcControl ∧
    classifyUsbInterface 0x0E 0x02 0x00 = ifKindUvcStream ∧
    -- Endpoint descriptor parsing (EP2 IN Bulk 512 B -> DCI 5, dirIn=1, type=2, ep=2, mps=512)
    parseEndpointDesc 0x82 0x02 512 = 0x0000050102020200 ∧
    -- AT command response detection
    atResponseIsOk 0x00000A0D4B4F0A0D = true ∧
    atResponseIsOk 0x000000000A0D4B4F = true ∧
    atResponseIsOk 0x000000524F525245 = false ∧
    atResponseIsError 0x000000524F525245 = true ∧
    -- UVC Probe GET_CUR (CS=1, iface=1, len=26) & payload header parse
    uvcBuildGetCurSetup uvcVsProbeControl 1 26 = 0x001A0001010081A1 ∧
    uvcBuildSetCurSetup uvcVsCommitControl 1 26 = 0x001A000102000121 ∧
    uvcParsePayloadHeader 12 0x03 = 0x0001030C ∧
    uvcParsePayloadHeader 12 0x43 = 0 ∧
    uvcParsePayloadHeader 1 0x00 = 0 := by
  decide

/-! ## 6. Pure-Lean Exynos `hsi2c_6@0x108D0000` Transport for `max77759tcpc@0x25` -/

private partial def hsi2c6PollTransDone (fuel : UInt32) : BaseIO UInt32 := do
  if fuel == 0 then return 0
  let st ← hwRead32 (hsi2c6Base + 0x24) -- HSI2C_INT_STATUS
  if (st &&& 0x0F80) != 0 then
    hwWrite32 (hsi2c6Base + 0x24) st
    return st
  else
    hsi2c6PollTransDone (fuel - 1)

private partial def hsi2c6PollRxByte (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let fs ← hwRead32 (hsi2c6Base + 0x30) -- HSI2C_FIFO_STATUS
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let b ← hwRead32 (hsi2c6Base + 0x38) -- HSI2C_RX_DATA
    return ((1 : UInt64) <<< 8) ||| (b.toUInt64 &&& 0xFF)
  else
    hsi2c6PollRxByte (fuel - 1)

private partial def hsi2c6DrainRxFifo (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let fs ← hwRead32 (hsi2c6Base + 0x30)
  if (fs.toUInt64 &&& ((1 : UInt64) <<< 24)) == 0 then
    let _ ← hwRead32 (hsi2c6Base + 0x38)
    hsi2c6DrainRxFifo (fuel - 1)
  else
    return ()

/-- Reads `nBytes` (`1` or `2` little-endian bytes) from `max77759tcpc@0x25` on `hsi2c_6@0x108D0000`,
    matching the exact live-verified sequence in `SiloEl2.lean` without resetting ABL's clock dividers.
    Returns `(1 <<< 32) | val` on success, or error code (top 32 bits = 0) on failure. -/
private def tcpcReadReg (reg : UInt64) (nBytes : UInt64) : BaseIO UInt64 := do
  let st0 ← hwRead32 (hsi2c6Base + 0x24)
  hwWrite32 (hsi2c6Base + 0x24) st0
  hsi2c6DrainRxFifo 32

  -- Phase 1: Write 1-byte register index (no STOP -> repeated START)
  hwWrite32 (hsi2c6Base + 0x70) ((tcpcSlaveAddr <<< 10).toUInt32) -- SLV_ADDR_MAS(0x25)
  hwWrite32 (hsi2c6Base + 0x04) 0x00010013 -- RXFIFO_EN | TXFIFO_EN | trig=1
  let ctl0 ← hwRead32 (hsi2c6Base + 0x00)
  let ctlTx := (ctl0 &&& 0xFFFFFF3F) ||| 0x00000089 -- TXCHON | MASTER | FUNC_I2C
  hwWrite32 (hsi2c6Base + 0x00) ctlTx
  let conf0 ← hwRead32 (hsi2c6Base + 0x40)
  hwWrite32 (hsi2c6Base + 0x40) (conf0 ||| 0x80000000) -- AUTO_MODE
  hwWrite32 (hsi2c6Base + 0x20) 0x0FC3 -- INT_ENABLE (required to latch INT_STATUS!)
  hwWrite32 (hsi2c6Base + 0x44) (0x80000000 ||| 1) -- MASTER_RUN | len=1 (no STOP)
  hwWrite32 (hsi2c6Base + 0x34) (reg.toUInt32 &&& 0xFF)

  let stTx ← hsi2c6PollTransDone 200000
  if (stTx &&& 0x0080) == 0 then
    let ts ← hwRead32 (hsi2c6Base + 0x50)
    hwWrite32 (hsi2c6Base + 0x20) 0
    return (0x10000000 : UInt64) ||| ((ts.toUInt64 &&& 0xFFFF) <<< 16) ||| (stTx.toUInt64 &&& 0xFFFF)

  -- Phase 2: Read 1 or 2 bytes with STOP_AFTER_TRANS
  let len : UInt32 := if nBytes == 2 then 2 else 1
  let ctlRx := (ctl0 &&& 0xFFFFFF3F) ||| 0x00000049 -- RXCHON | MASTER | FUNC_I2C
  hwWrite32 (hsi2c6Base + 0x00) ctlRx
  hwWrite32 (hsi2c6Base + 0x44) (0x80030000 ||| len) -- MASTER_RUN | STOP | READ | len

  let r0 ← hsi2c6PollRxByte 200000
  if nBytes == 2 then
    let r1 ← hsi2c6PollRxByte 200000
    let _ ← hsi2c6PollTransDone 200000
    hwWrite32 (hsi2c6Base + 0x20) 0
    if (r0 >>> 8) == 1 && (r1 >>> 8) == 1 then
      let val16 : UInt64 := ((r1 &&& 0xFF) <<< 8) ||| (r0 &&& 0xFF)
      return ((1 : UInt64) <<< 32) ||| val16
    else
      let ts ← hwRead32 (hsi2c6Base + 0x50)
      return (0x20000000 : UInt64) ||| (ts.toUInt64 &&& 0xFFFF)
  else
    let _ ← hsi2c6PollTransDone 200000
    hwWrite32 (hsi2c6Base + 0x20) 0
    if (r0 >>> 8) == 1 then
      return ((1 : UInt64) <<< 32) ||| (r0 &&& 0xFF)
    else
      let ts ← hwRead32 (hsi2c6Base + 0x50)
      return (0x20000000 : UInt64) ||| (ts.toUInt64 &&& 0xFFFF)

/-- Writes 1 byte to `max77759tcpc@0x25` on `hsi2c_6@0x108D0000`. Returns `1` on OK, `0` on err. -/
private def tcpcWriteReg8 (reg : UInt64) (val : UInt32) : BaseIO UInt64 := do
  let st0 ← hwRead32 (hsi2c6Base + 0x24)
  hwWrite32 (hsi2c6Base + 0x24) st0
  hsi2c6DrainRxFifo 32

  hwWrite32 (hsi2c6Base + 0x70) ((tcpcSlaveAddr <<< 10).toUInt32)
  hwWrite32 (hsi2c6Base + 0x04) 0x00010013
  let ctl0 ← hwRead32 (hsi2c6Base + 0x00)
  hwWrite32 (hsi2c6Base + 0x00) ((ctl0 &&& 0xFFFFFF3F) ||| 0x00000089)
  let conf0 ← hwRead32 (hsi2c6Base + 0x40)
  hwWrite32 (hsi2c6Base + 0x40) (conf0 ||| 0x80000000)
  hwWrite32 (hsi2c6Base + 0x20) 0x0FC3
  hwWrite32 (hsi2c6Base + 0x44) (0x80020000 ||| 2) -- MASTER_RUN | STOP | len=2
  hwWrite32 (hsi2c6Base + 0x34) (reg.toUInt32 &&& 0xFF)
  hwWrite32 (hsi2c6Base + 0x34) (val &&& 0xFF)

  let st ← hsi2c6PollTransDone 200000
  hwWrite32 (hsi2c6Base + 0x20) 0
  if (st &&& 0x0080) != 0 then return 1 else return 0

/-! ## 7. Exported Non-Destructive Probes (100% Device-Console-Safe!) -/

/-- Non-destructive `max77759tcpc@0x25` probe over `hsi2c_6@0x108D0000`.
    Reads `VENDOR_ID` (`0x00`), `PRODUCT_ID` (`0x02`), `CC_STATUS` (`0x1D`), `POWER_STATUS` (`0x1E`).
    Returns packed `UInt64`:
      - On success:
        * `[63:48]` = `0x0001` (valid flag)
        * `[47:40]` = `POWER_STATUS` (`0x1E`)
        * `[39:32]` = `CC_STATUS` (`0x1D`)
        * `[31:16]` = `PRODUCT_ID` (`0x02`)
        * `[15:0]`  = `VENDOR_ID` (`0x00`, Maxim = `0x0B6A`)
      - On error: `[63:48] == 0`, low 32 bits carry the HSI2C error word. -/
@[export silo_tcpc_probe]
def tcpcProbe : BaseIO UInt64 := do
  let rVid ← tcpcReadReg tcpcRegVendorId 2
  if (rVid >>> 32) == 0 then return (rVid &&& 0xFFFFFFFF)
  let rPid ← tcpcReadReg tcpcRegProductId 2
  if (rPid >>> 32) == 0 then return (rPid &&& 0xFFFFFFFF)
  let rCc  ← tcpcReadReg tcpcRegCcStatus 1
  if (rCc >>> 32) == 0 then return (rCc &&& 0xFFFFFFFF)
  let rPwr ← tcpcReadReg tcpcRegPowerStatus 1
  if (rPwr >>> 32) == 0 then return (rPwr &&& 0xFFFFFFFF)
  let vid := rVid &&& 0xFFFF
  let pid := rPid &&& 0xFFFF
  let cc  := rCc &&& 0xFF
  let pwr := rPwr &&& 0xFF
  return ((1 : UInt64) <<< 48) ||| (pwr <<< 40) ||| (cc <<< 32) ||| (pid <<< 16) ||| vid

/-- Non-destructive `TCPC_VBUS_VOLTAGE` (`0x70`) reader on `max77759tcpc@0x25`.
    Returns `(1 <<< 32) | vbus_mV` (`(raw & 0x3FF) * 25 mV`), or error word (top 32 = 0). -/
@[export silo_tcpc_read_vbus_mv]
def tcpcReadVbusMv : BaseIO UInt64 := do
  let r ← tcpcReadReg tcpcRegVbusVoltage 2
  if (r >>> 32) == 0 then return (r &&& 0xFFFFFFFF)
  let steps := r &&& 0x3FF
  -- steps * 25 = (steps << 4) + (steps << 3) + steps (zero mul helper needed!)
  let mv := (steps <<< 4) + (steps <<< 3) + steps
  return ((1 : UInt64) <<< 32) ||| mv

/-- On-demand Type-C Host VBUS enable on `max77759tcpc@0x25` (NEVER call during normal Device boot!).
    Switches CC1/CC2 to Rp 1.5A source, disables Sink VBUS, connects D+/D- switch (`USBSW_CONNECT`),
    enables 5V external boost (`EXT_BST_EN`), and issues `TCPC_CMD_SRC_VBUS_DEFAULT`.
    Returns `1` on full I2C success, `0` on any I2C write failure. -/
@[export silo_tcpc_enable_host_vbus]
def tcpcEnableHostVbus : BaseIO UInt64 := do
  -- ROLE_CTRL: DRP=0, RP_VAL=1.5A (1 << 4 = 0x10), CC2=Rp (1 << 2 = 0x04), CC1=Rp (1) -> 0x15
  let ok1 ← tcpcWriteReg8 tcpcRegRoleCtrl 0x15
  if ok1 == 0 then return 0
  let ok2 ← tcpcWriteReg8 tcpcRegCommand tcpcCmdDisableSinkVbus
  if ok2 == 0 then return 0
  delayMs 5
  let ok3 ← tcpcWriteReg8 tcpcRegVendorUsbSw tcpcUsbSwConnect
  if ok3 == 0 then return 0
  let ok4 ← tcpcWriteReg8 tcpcRegVendorExtBst 0x01
  if ok4 == 0 then return 0
  delayMs 10
  let ok5 ← tcpcWriteReg8 tcpcRegCommand tcpcCmdSrcVbusDefault
  if ok5 == 0 then return 0
  return 1

/-- Non-destructive xHCI capability probe on `usb@11210000` (`0x11210000..0x1121001C`).
    Reads ONLY read-only capability registers `CAPLENGTH/HCIVERSION`, `HCSPARAMS1`, `HCCPARAMS1`.
    100% safe to call while the USB-C Device console (`18d1:5110`) is active!
    Returns packed `UInt64`:
      - `[63:48]` = `HCIVERSION` (e.g. `0x0110` for xHCI 1.1)
      - `[47:40]` = `CAPLENGTH` (e.g. `0x20`)
      - `[39:32]` = `MaxPorts` (`HCSPARAMS1[31:24]`)
      - `[31:24]` = `MaxSlots` (`HCSPARAMS1[7:0]`)
      - `[23:16]` = `HCCPARAMS1[7:0]` (bit 0 = AC64, bit 2 = CSZ)
      - `[15:0]`  = `xECP` (`HCCPARAMS1[31:16]`, extended caps offset in dwords). -/
@[export silo_xhci_probe]
def xhciProbe : BaseIO UInt64 := do
  let cap0 ← hwRead32 (xhciBase + xhciRegCapLength)
  let hcs1 ← hwRead32 (xhciBase + xhciRegHcsParams1)
  let hcc1 ← hwRead32 (xhciBase + xhciRegHccParams1)
  let hciVer   := (cap0.toUInt64 >>> 16) &&& 0xFFFF
  let capLen   := cap0.toUInt64 &&& 0xFF
  let maxPorts := (hcs1.toUInt64 >>> 24) &&& 0xFF
  let maxSlots := hcs1.toUInt64 &&& 0xFF
  let hccLo    := hcc1.toUInt64 &&& 0xFF
  let xecp     := (hcc1.toUInt64 >>> 16) &&& 0xFFFF
  return (hciVer <<< 48) ||| (capLen <<< 40) ||| (maxPorts <<< 32) |||
         (maxSlots <<< 24) ||| (hccLo <<< 16) ||| xecp

/-- Non-destructive read of xHCI `RTSOFF` (`+0x18`) and `DBOFF` (`+0x14`).
    Returns `(RTSOFF <<< 32) ||| DBOFF`. -/
@[export silo_xhci_probe_offsets]
def xhciProbeOffsets : BaseIO UInt64 := do
  let db  ← hwRead32 (xhciBase + xhciRegDbOff)
  let rts ← hwRead32 (xhciBase + xhciRegRtsOff)
  return (rts.toUInt64 <<< 32) ||| db.toUInt64

/-! ## 8. On-Demand xHCI Host Controller Bring-Up, Ring Engine & AT/Modem Submit -/

private partial def zeroDmaWords (off endOff : UInt64) : BaseIO Unit := do
  if off >= endOff then return ()
  dmaWrite32 off 0
  zeroDmaWords (off + 4) endOff

private partial def pollRegMaskEq (addr : UInt64) (mask want : UInt32) (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then return false
  let v ← hwRead32 addr
  if (v &&& mask) == want then return true
  else pollRegMaskEq addr mask want (fuel - 1)

private def writeTrb (ringOff idx : UInt64) (dw0 dw1 dw2 dw3 : UInt32) : BaseIO Unit := do
  let base := ringOff + (idx <<< 4)
  dmaWrite32 (base + 0) dw0
  dmaWrite32 (base + 4) dw1
  dmaWrite32 (base + 8) dw2
  dmaWrite32 (base + 12) dw3

private def initRingLink (ringOff numTrbs dmaPhysBase : UInt64) : BaseIO Unit := do
  let ringPhys := dmaPhysBase + ringOff
  let lo := (ringPhys &&& 0xFFFFFFFF).toUInt32
  let hi := ((ringPhys >>> 32) &&& 0xFFFFFFFF).toUInt32
  -- Place Link TRB at final slot (`numTrbs - 1`) with Toggle Cycle = 1, Cycle = 0 (flipped on wrap)
  writeTrb ringOff (numTrbs - 1) lo hi 0 (trbBuildLinkDw3 0 1)

/-- Polls xHCI Event Ring 0 for one ready event matching `evtCycle`.
    If ready, advances dequeue pointer + writes `ERDP` (`EHB = 1`) and returns:
      `(1 <<< 63) | (trbType <<< 48) | (compCode <<< 32) | (slotId <<< 16) | epId`.
    Returns `0` if no new event is ready. -/
@[export silo_xhci_poll_event]
def xhciPollEvent : BaseIO UInt64 := do
  let ready ← dmaRead32 cbHostReady
  if ready == 0 then return 0
  let deqIdx := (← dmaRead32 cbEvtDeq).toUInt64
  let cyc    := (← dmaRead32 cbEvtCycle).toUInt64
  let trbOff := dmaEvtRingOff + (deqIdx <<< 4)
  dmaSync trbOff 16 1 -- civac from xHCI DMA -> CPU
  let dw2 ← dmaRead32 (trbOff + 8)
  let dw3 ← dmaRead32 (trbOff + 12)
  if trbExtractCycle dw3 != cyc then
    return 0
  let tType := trbExtractType dw3
  let cc    := trbExtractCompCode dw2
  let slot  := trbExtractSlotId dw3
  let epId  := trbExtractEpId dw3
  -- Advance Event Ring dequeue pointer
  let nextIdx := deqIdx + 1
  let (newIdx, newCyc) :=
    if nextIdx >= evtRingSize then (0, cyc ^^^ 1) else (nextIdx, cyc)
  dmaWrite32 cbEvtDeq newIdx.toUInt32
  dmaWrite32 cbEvtCycle newCyc.toUInt32
  -- Write ERDP (Runtime Base + 0x20 + 0x18) with EHB (bit 3) = 1
  let rtOff  := (← dmaRead32 cbRtBaseOff).toUInt64
  let physLo := (← dmaRead32 cbPhysLo).toUInt64
  let physHi := (← dmaRead32 cbPhysHi).toUInt64
  let erdpPhys := ((physHi <<< 32) ||| physLo) + dmaEvtRingOff + (newIdx <<< 4)
  let ir0 := xhciBase + rtOff + 0x20
  hwWrite32 (ir0 + xhciIrErdpLo) (((erdpPhys &&& 0xFFFFFFFF) ||| 0x8).toUInt32)
  hwWrite32 (ir0 + xhciIrErdpHi) (((erdpPhys >>> 32) &&& 0xFFFFFFFF).toUInt32)
  return ((1 : UInt64) <<< 63) ||| (tType <<< 48) ||| (cc <<< 32) ||| (slot <<< 16) ||| epId

private partial def waitCmdEvent (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let ev ← xhciPollEvent
  if (ev >>> 63) == 1 then
    let tType := (ev >>> 48) &&& 0x3F
    if tType == trbCmdCompletion then return ev
  waitCmdEvent (fuel - 1)

/-- Enqueues one xHCI Command TRB onto the Command Ring (`0x0100`), cleans D-cache, and rings `DB[0]`. -/
private def submitCmdTrb (dw0 dw1 dw2 dw3 : UInt32) : BaseIO Unit := do
  let enq := (← dmaRead32 cbCmdEnq).toUInt64
  let cyc := (← dmaRead32 cbCmdCycle).toUInt64
  writeTrb dmaCmdRingOff enq dw0 dw1 dw2 dw3
  let nextEnq := enq + 1
  if nextEnq >= cmdRingSize - 1 then
    -- Flip cycle bit on Link TRB (index 63) so xHCI wraps cleanly
    let linkOff := dmaCmdRingOff + ((cmdRingSize - 1) <<< 4)
    dmaWrite32 (linkOff + 12) (trbBuildLinkDw3 cyc 1)
    dmaWrite32 cbCmdEnq 0
    dmaWrite32 cbCmdCycle (cyc ^^^ 1).toUInt32
  else
    dmaWrite32 cbCmdEnq nextEnq.toUInt32
  dmaSync dmaCmdRingOff 1024 0
  let dbOff := (← dmaRead32 cbDbBaseOff).toUInt64
  hwWrite32 (xhciBase + dbOff) 0 -- Ring Host Controller Command Doorbell (DB[0] = 0)

/-- On-demand xHCI Host Controller initialization on `usb@11210000` (DO NOT call during Device-mode boot!).
    Switches `GCTL.PRTCAPDIR` to Host (`1`), resets xHCI, initializes DCBAA / Command Ring /
    Event Ring / ERST in the 16 KiB DMA arena, starts `USBCMD.R/S=1`, and verifies the ring with
    a live `NO_OP_CMD` completion event.
    Returns `(1 <<< 32) | (maxPorts <<< 16) | maxSlots` on success, or error code (`1..7`) on fail. -/
@[export silo_xhci_host_init]
def xhciHostInit (dmaPhysBase : UInt64) : BaseIO UInt64 := do
  let cap0 ← hwRead32 (xhciBase + xhciRegCapLength)
  let capLen := cap0.toUInt64 &&& 0xFF
  let hciVer := (cap0.toUInt64 >>> 16) &&& 0xFFFF
  if capLen < 0x20 || hciVer < 0x0100 then return 1

  let hcs1 ← hwRead32 (xhciBase + xhciRegHcsParams1)
  let maxPorts := (hcs1.toUInt64 >>> 24) &&& 0xFF
  let maxSlots := hcs1.toUInt64 &&& 0xFF
  let dbOff  := ((← hwRead32 (xhciBase + xhciRegDbOff)).toUInt64) &&& 0xFFFFFFFC
  let rtsOff := ((← hwRead32 (xhciBase + xhciRegRtsOff)).toUInt64) &&& 0xFFFFFFE0
  let opBase := xhciBase + capLen

  -- 1. Switch Synopsys DWC3 GCTL.PRTCAPDIR[13:12] = 1 (Host mode)
  let gctl ← hwRead32 (xhciBase + dwc3RegGctl)
  hwWrite32 (xhciBase + dwc3RegGctl) ((gctl &&& 0xFFFFCFFF) ||| 0x00001000)

  -- 2. Stop xHCI (R/S = 0) and wait for HCH = 1
  let cmd0 ← hwRead32 (opBase + xhciOpUsbCmd)
  hwWrite32 (opBase + xhciOpUsbCmd) (cmd0 &&& 0xFFFFFFFE)
  let hchOk ← pollRegMaskEq (opBase + xhciOpUsbSts) 0x00000001 0x00000001 200000
  if !hchOk then return 2

  -- 3. Assert HCRST (bit 1) and wait for HCRST=0 and CNR (bit 11)=0
  hwWrite32 (opBase + xhciOpUsbCmd) 0x00000002
  let rstOk ← pollRegMaskEq (opBase + xhciOpUsbCmd) 0x00000002 0x00000000 200000
  if !rstOk then return 3
  let cnrOk ← pollRegMaskEq (opBase + xhciOpUsbSts) 0x00000800 0x00000000 200000
  if !cnrOk then return 4

  -- 4. Zero entire 16 KiB DMA arena and record control block metadata
  zeroDmaWords 0 dmaSize
  dmaWrite32 cbPhysLo (dmaPhysBase &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 cbPhysHi ((dmaPhysBase >>> 32) &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 cbOpBaseOff capLen.toUInt32
  dmaWrite32 cbRtBaseOff rtsOff.toUInt32
  dmaWrite32 cbDbBaseOff dbOff.toUInt32
  dmaWrite32 cbCmdEnq 0
  dmaWrite32 cbCmdCycle 1
  dmaWrite32 cbEvtDeq 0
  dmaWrite32 cbEvtCycle 1
  dmaWrite32 cbBulkOutEnq 0
  dmaWrite32 cbBulkOutCycle 1
  dmaWrite32 cbBulkInEnq 0
  dmaWrite32 cbBulkInCycle 1

  -- 5. Initialize Link TRBs on Command Ring, EP0 Ring, Bulk OUT Ring, Bulk IN Ring
  initRingLink dmaCmdRingOff cmdRingSize dmaPhysBase
  initRingLink dmaEp0RingOff xferRingSize dmaPhysBase
  initRingLink dmaBulkOutRingOff xferRingSize dmaPhysBase
  initRingLink dmaBulkInRingOff xferRingSize dmaPhysBase

  -- 6. Populate ERST[0] pointing to Event Ring (0x0600, 64 TRBs)
  let evtPhys := dmaPhysBase + dmaEvtRingOff
  dmaWrite32 (dmaErstOff + 0) (evtPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaErstOff + 4) ((evtPhys >>> 32) &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaErstOff + 8) evtRingSize.toUInt32
  dmaWrite32 (dmaErstOff + 12) 0
  dmaSync 0 dmaSize 0

  -- 7. Program CONFIG (MaxSlotsEn <= 8), DCBAAP, CRCR, ERSTSZ, ERDP, ERSTBA
  let slotsEn : UInt64 := if maxSlots > 8 then 8 else maxSlots
  hwWrite32 (opBase + xhciOpConfig) slotsEn.toUInt32

  let dcbaaPhys := dmaPhysBase + dmaDcbaaOff
  hwWrite32 (opBase + xhciOpDcbaapLo) (dcbaaPhys &&& 0xFFFFFFFF).toUInt32
  hwWrite32 (opBase + xhciOpDcbaapHi) ((dcbaaPhys >>> 32) &&& 0xFFFFFFFF).toUInt32

  let cmdPhys := dmaPhysBase + dmaCmdRingOff
  hwWrite32 (opBase + xhciOpCrcrLo) (((cmdPhys &&& 0xFFFFFFC0) ||| 1).toUInt32) -- RCS=1
  hwWrite32 (opBase + xhciOpCrcrHi) ((cmdPhys >>> 32) &&& 0xFFFFFFFF).toUInt32

  let ir0 := xhciBase + rtsOff + 0x20
  let erstPhys := dmaPhysBase + dmaErstOff
  hwWrite32 (ir0 + xhciIrIman) 0 -- polled mode (IE=0)
  hwWrite32 (ir0 + xhciIrImod) 0
  hwWrite32 (ir0 + xhciIrErstSz) 1
  hwWrite32 (ir0 + xhciIrErdpLo) (evtPhys &&& 0xFFFFFFFF).toUInt32
  hwWrite32 (ir0 + xhciIrErdpHi) ((evtPhys >>> 32) &&& 0xFFFFFFFF).toUInt32
  hwWrite32 (ir0 + xhciIrErstBaLo) (erstPhys &&& 0xFFFFFFFF).toUInt32
  hwWrite32 (ir0 + xhciIrErstBaHi) ((erstPhys >>> 32) &&& 0xFFFFFFFF).toUInt32

  -- 8. Start xHCI (USBCMD.R/S = 1) and wait for HCH = 0
  hwWrite32 (opBase + xhciOpUsbCmd) 0x00000001
  let runOk ← pollRegMaskEq (opBase + xhciOpUsbSts) 0x00000001 0x00000000 200000
  if !runOk then return 5

  dmaWrite32 cbHostReady 1

  -- 9. Self-test Command + Event Ring with NO_OP_CMD (TRB type 23)
  submitCmdTrb 0 0 0 (trbBuildDw3 trbNoOpCmd 1 0 0)
  let ev ← waitCmdEvent 200000
  if (ev >>> 63) == 0 then return 6
  let cc := (ev >>> 32) &&& 0xFF
  if cc != ccSuccess then return 7

  return ((1 : UInt64) <<< 32) ||| (maxPorts <<< 16) ||| maxSlots

/-- Reads `PORTSC(portIdx)` (`0`-based root-hub port index) when xHCI is initialized.
    Returns `(portSpeed <<< 32) | portsc`. -/
@[export silo_xhci_port_status]
def xhciPortStatus (portIdx : UInt64) : BaseIO UInt64 := do
  let capLen := (← hwRead32 (xhciBase + xhciRegCapLength)).toUInt64 &&& 0xFF
  let pOff   := capLen + xhciOpPortScBase + ((portIdx &&& 0xF) <<< 4)
  let portsc ← hwRead32 (xhciBase + pOff)
  let speed  := (portsc.toUInt64 >>> 10) &&& 0xF -- PORTSC[13:10]
  return (speed <<< 32) ||| portsc.toUInt64

/-- Issues `ENABLE_SLOT` Command TRB (`TRB type 9`) and polls Event Ring for completion.
    Returns `(compCode <<< 32) | slotId` (`compCode == 1` on success). -/
@[export silo_xhci_cmd_enable_slot]
def xhciCmdEnableSlot : BaseIO UInt64 := do
  let ready ← dmaRead32 cbHostReady
  if ready == 0 then return 0
  let cyc := (← dmaRead32 cbCmdCycle).toUInt64
  submitCmdTrb 0 0 0 (trbBuildDw3 trbEnableSlot cyc 0 0)
  let ev ← waitCmdEvent 200000
  if (ev >>> 63) == 0 then return 0
  let cc   := (ev >>> 32) &&& 0xFF
  let slot := (ev >>> 16) &&& 0xFF
  return (cc <<< 32) ||| slot

/-- Enqueues an up-to-8-byte AT command (`cmdWord`, `lenBytes ∈ 1..8`, e.g. `"AT\r\n"` or `"AT+CSQ\r\n"`)
    onto the Bulk OUT Transfer Ring (`0x0C00`) and rings `DB[slotId] = dci` for a Quectel RM520N-GL /
    CDC-ACM modem. Returns `1` if submitted, `0` if Host not initialized or invalid args. -/
@[export silo_xhci_submit_bulk_at]
def xhciSubmitBulkAt (slotId dci cmdWord lenBytes : UInt64) : BaseIO UInt64 := do
  let ready ← dmaRead32 cbHostReady
  if ready == 0 || slotId == 0 || slotId > 8 || dci < 2 || lenBytes == 0 || lenBytes > 8 then
    return 0
  -- Stage AT payload into AT TX buffer (`0x3800`)
  dmaWrite32 (dmaAtTxBufOff + 0) (cmdWord &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaAtTxBufOff + 4) ((cmdWord >>> 32) &&& 0xFFFFFFFF).toUInt32
  dmaSync dmaAtTxBufOff 64 0

  let physLo := (← dmaRead32 cbPhysLo).toUInt64
  let physHi := (← dmaRead32 cbPhysHi).toUInt64
  let bufPhys := ((physHi <<< 32) ||| physLo) + dmaAtTxBufOff
  let enq := (← dmaRead32 cbBulkOutEnq).toUInt64
  let cyc := (← dmaRead32 cbBulkOutCycle).toUInt64

  writeTrb dmaBulkOutRingOff enq
    (bufPhys &&& 0xFFFFFFFF).toUInt32
    ((bufPhys >>> 32) &&& 0xFFFFFFFF).toUInt32
    (lenBytes &&& 0x1FFFF).toUInt32
    (trbBuildNormalDw3 cyc 1 0)

  let nextEnq := enq + 1
  if nextEnq >= xferRingSize - 1 then
    let linkOff := dmaBulkOutRingOff + ((xferRingSize - 1) <<< 4)
    dmaWrite32 (linkOff + 12) (trbBuildLinkDw3 cyc 1)
    dmaWrite32 cbBulkOutEnq 0
    dmaWrite32 cbBulkOutCycle (cyc ^^^ 1).toUInt32
  else
    dmaWrite32 cbBulkOutEnq nextEnq.toUInt32

  dmaSync dmaBulkOutRingOff 512 0
  let dbOff := (← dmaRead32 cbDbBaseOff).toUInt64
  hwWrite32 (xhciBase + dbOff + (slotId <<< 2)) (dci &&& 0xFF).toUInt32
  return 1

/-- Pure exported helpers for C diagnostic / self-test harnesses. -/
@[export silo_xhci_classify_device]
def exportClassifyDevice (vid pid devClass : UInt64) : UInt64 :=
  classifyUsbDevice vid pid devClass

@[export silo_xhci_classify_interface]
def exportClassifyInterface (ifClass ifSubClass ifProto : UInt64) : UInt64 :=
  classifyUsbInterface ifClass ifSubClass ifProto

@[export silo_xhci_parse_uvc_hdr]
def exportParseUvcHdr (hdrLen bmInfo : UInt64) : UInt64 :=
  uvcParsePayloadHeader hdrLen bmInfo

end SiloXhci
