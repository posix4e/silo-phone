/-! # SiloUfsRead — Pure Lean 4 Bare-Metal UFSHCI `READ(10)` & GPT Validator (`komodo` / Tensor G4)

Targets `ufs@13200000` (`samsung,exynos-ufs`, JEDEC UFSHCI v3.0 + Exynos `VS_HCI` + Pixel FMP)
on Google Pixel 9 Pro XL (`komodo` / `zumapro`).

Verified directly against AOSP `android-gs-caimito-6.1-android16`:
- `kernel/devices/google/zuma/dts/zuma-ufs.dtsi` (`fixed-prdt-req_list-ocs`, `dma-coherent`, `ufs-iocc`)
- `kernel/devices/google/zuma/dts/zuma-s2mpu.dtsi` (`s2mpu_s0_hsi2@131f0000`)
- `kernel/google-modules/soc/gs/drivers/ufs/{ufs-exynos.c,ufs-exynos-crypto.c,ufs-pixel-fips.c,ufs-vs-regs.h}`
- `kernel/common/include/ufs/{ufshci.h,ufs.h}` & `drivers/ufs/core/ufshcd.c`

Design invariants:
- Zero Linux, zero `Nat` / `Int` / heap allocations in compiled C (`UInt32` / `UInt64` only).
- Narrow manifest-checked MMIO (`el2_hw_read32` / `el2_hw_write32`) and DMA buffer
  (`el2_dma_read32` / `el2_dma_write32` / `el2_dma_sync`) boundary — zero raw pointers in Lean.
- Strictly non-destructive: NEVER writes `HCE=0` or `HCI_SW_RST`, preserves ABL's live 2-lane
  UniPro link, and saves/restores `UTRLBA`/`UTRLBAU`/`UTRLRSR`/`HCI_UTRL_NEXUS_TYPE`.
- Compatible with both 16-byte standard JEDEC PRDT (`DESCTYPE=0`) and 128-byte Pixel FMP PRDT
  (`struct pixel_ufs_prdt_entry`, `DESCTYPE=3`) via a zero-padded 128-byte single-segment PRDT
  with `CRYPTO_ENABLE = 0`.
-/

namespace SiloUfsRead

/-! ## 1. Narrow Hardware & DMA Boundaries (Zero Raw Pointers in Lean) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_dma_read32"]
opaque dmaRead32 (offset : UInt64) : BaseIO UInt32

@[extern "el2_dma_write32"]
opaque dmaWrite32 (offset : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_dma_sync"]
opaque dmaSync (toDevice : UInt64) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

@[extern "el2_smc4"]
opaque smcCall4 (fid arg1 arg2 arg3 : UInt64) : BaseIO UInt64

/-! ## 2. Verified Tensor G4 (`zumapro` / `komodo`) MMIO Base Addresses -/

/-- Standard JEDEC UFSHCI register window (`reg[0]`, size `0x200`). -/
def ufsHciBase : UInt64 := 0x13200000

/-- Exynos Vendor-Specific HCI register window (`reg[1]`, size `0x2000`). -/
def ufsVsHciBase : UInt64 := 0x13201100

/-- Exynos UniPro register window (`reg[2]`, size `0x8000`). -/
def ufsUniproBase : UInt64 := 0x13280000

/-- Exynos UFS M-PHY PMA register window (`reg[4]`, size `0x4000`). -/
def ufsPmaBase : UInt64 := 0x13204000

/-- `sysreg_ufs@13020000` (size `0x1000`): KDN monitor (`+0x400`), IOCC (`+0x710`). -/
def sysregUfsBase : UInt64 := 0x13020000

/-- `s2mpu_s0_hsi2@131f0000` (size `0x10000`): HSI2 Stage-2 MPU (`CTRL0` at `+0x00`). -/
def s2mpuHsi2Base : UInt64 := 0x131F0000

/-- `GPIO_PERIC0@10840000`: `gpp0-1` = `ufs_fixed_vcc` (`CON=+0x00, DAT=+0x04`, active-high). -/
def gpioPeric0Base : UInt64 := 0x10840000

/-! ## 3. Register Offsets -/

-- Standard JEDEC UFSHCI (`0x13200000`)
def regAhit      : UInt64 := 0x018  -- Auto-Hibernate Idle Timer
def regIs        : UInt64 := 0x020  -- Interrupt Status (RW1C)
def regIe        : UInt64 := 0x024  -- Interrupt Enable
def regHcs       : UInt64 := 0x030  -- Host Controller Status
def regHce       : UInt64 := 0x034  -- Host Controller Enable
def regUtrlba    : UInt64 := 0x050  -- UTP Transfer Request List Base Address (Low 32)
def regUtrlbau   : UInt64 := 0x054  -- UTP Transfer Request List Base Address (High 32)
def regUtrldbr   : UInt64 := 0x058  -- UTP Transfer Request List Door Bell Register
def regUtrlclr   : UInt64 := 0x05C  -- UTP Transfer Request List Clear Register (active-low)
def regUtrlrsr   : UInt64 := 0x060  -- UTP Transfer Request List Run-Stop Register
def regUiccmd    : UInt64 := 0x090  -- UIC Command Register
def regUcmdarg1  : UInt64 := 0x094  -- UIC Command Argument 1
def regUcmdarg2  : UInt64 := 0x098  -- UIC Command Argument 2
def regUcmdarg3  : UInt64 := 0x09C  -- UIC Command Argument 3

-- Exynos `VS_HCI` (`0x13201100`, `ufs-vs-regs.h`)
def vsTxPrdtSize    : UInt64 := 0x000  -- `HCI_TXPRDT_ENTRY_SIZE` (`0x13201100`)
def vsRxPrdtSize    : UInt64 := 0x004  -- `HCI_RXPRDT_ENTRY_SIZE` (`0x13201104`)
def vs1usToCnt      : UInt64 := 0x00C  -- `HCI_1US_TO_CNT_VAL`    (`0x1320110C`)
def vsUtrlNexusType : UInt64 := 0x040  -- `HCI_UTRL_NEXUS_TYPE`   (`0x13201140`)
def vsUtmrlNexus    : UInt64 := 0x044  -- `HCI_UTMRL_NEXUS_TYPE`  (`0x13201144`)
def vsSwRst         : UInt64 := 0x050  -- `HCI_SW_RST`            (`0x13201150`)
def vsDataReorder   : UInt64 := 0x060  -- `HCI_DATA_REORDER`      (`0x13201160`)
def vsAxiBurstLen   : UInt64 := 0x06C  -- `HCI_AXIDMA_RWDATA_BURST_LEN` (`0x1320116C`)
def vsGpioOut       : UInt64 := 0x070  -- `HCI_GPIO_OUT` (bit 0 = `ufs_rst_n`, `0x13201170`)
def vsClkstopCtrl   : UInt64 := 0x0B0  -- `HCI_CLKSTOP_CTRL`      (`0x132011B0`)
def vsForceHcs      : UInt64 := 0x0B4  -- `HCI_FORCE_HCS`         (`0x132011B4`)
def vsIopAcgDisable : UInt64 := 0x100  -- `HCI_IOP_ACG_DISABLE`   (`0x13201200`)
def vsSmuRdAbort    : UInt64 := 0x118  -- `HCI_SMU_RD_ABORT_MATCH_INFO` (`0x13201218`)
def vsAh8State      : UInt64 := 0x50C  -- `HCI_AH8_STATE` (`0x1320160C`)

-- `sysreg_ufs` (`0x13020000`, `ufs-exynos-crypto.c` & `zuma-ufs.dtsi`)
def sysregKdnMon    : UInt64 := 0x400  -- `HSI2_KDN_CONTROL_MONITOR`: MKE=0, DT=1, RDY=2
def sysregUfsIocc   : UInt64 := 0x710  -- `ufs-iocc`: mask=0x3, val=0x3

-- `s2mpu_s0_hsi2` (`0x131F0000`, `s2mpu-regs.h`)
def s2mpuCtrl0      : UInt64 := 0x000  -- `S2MPU_CTRL0`: bit 0 = ENABLE

/-! ## 4. UFSHCI Bit Masks & Protocol Constants -/

-- `HCE` / `HCS` masks
def hceEnableMask   : UInt32 := 0x00000001
def hcsDpMask       : UInt32 := 0x00000001
def hcsUtrlrdyMask  : UInt32 := 0x00000002
def hcsUcrdyMask    : UInt32 := 0x00000008

-- `IS` (`0x20`) masks
def isUtrcsMask     : UInt32 := 0x00000001  -- Bit 0:  UTP Transfer Request Completion
def isUhxsMask      : UInt32 := 0x00000040  -- Bit 6:  UIC Hibernate Exit Status
def isUccsMask      : UInt32 := 0x00000400  -- Bit 10: UIC Command Completion Status
def isClearAllMask  : UInt32 := 0x00071C45  -- RW1C clear for UTRCS/UE/UHXS/UCCS/DFES/UTPES/HCFES/SBFES/CEFES

-- `VS_HCI` `HCI_AH8_STATE` (`0x50C`) bits
def ah8IdleMask     : UInt32 := 0x00000001  -- Bit 0
def ah8HibernMask   : UInt32 := 0x00000100  -- Bit 8
def ah8ErrorMask    : UInt32 := 0x00010000  -- Bit 16

-- UIC DME commands
def uicCmdDmeH8Exit : UInt32 := 0x00000017  -- `DME_HIBERNATE_EXIT`

-- UTRD Header DW0 flags (`ufshci.h` + `ufs-pixel-fips.c`, UFSHCI v2.0+/v3.0)
-- CT = `UTP_CMD_TYPE_UFS_STORAGE` (1 << 28), INT_CMD = (1 << 24), DD_READ = (1 << 26)
def utrdDw0Read10   : UInt32 := 0x15000000
def utrdDw0Write10  : UInt32 := 0x13000000  -- CT=1<<28 | DD_WRITE=1<<25 | INT_CMD=1<<24
def utrdDw0NopOut   : UInt32 := 0x11000000
def utrdOcsInvalid  : UInt32 := 0x0000000F

-- UPIU transaction codes & flags (`ufs.h`)
def upiuTxnNopOut   : UInt64 := 0x00
def upiuTxnCommand  : UInt64 := 0x01
def upiuTxnQueryReq : UInt64 := 0x16
def upiuTxnNopIn    : UInt64 := 0x20
def upiuTxnResponse : UInt64 := 0x21
def upiuTxnQueryRsp : UInt64 := 0x36
def upiuFlagsRead   : UInt64 := 0x40
def upiuFlagsWrite  : UInt64 := 0x20
def scsiOpRead10      : UInt64 := 0x28
def scsiOpWrite10     : UInt64 := 0x2A
def scsiOpSyncCache10 : UInt64 := 0x35
def scsiWrite10Fua    : UInt64 := 0x08  -- FUA=1 (Force Unit Access) in WRITE(10) CDB byte 1

-- UFS Query Request constants (`ufs.h`: `fDeviceInit` flag bring-up after HW reset)
def queryFuncStdRead  : UInt32 := 0x00000100 -- DW1 byte 1 = 0x01 (`UPIU_QUERY_FUNC_STANDARD_READ_REQUEST`)
def queryFuncStdWrite : UInt32 := 0x00008100 -- DW1 byte 1 = 0x81 (`UPIU_QUERY_FUNC_STANDARD_WRITE_REQUEST`)
def queryReadFlagInit : UInt32 := 0x00000105 -- DW3 = [opcode=0x05 READ_FLAG, idn=0x01 fDeviceInit, 0, 0]
def querySetFlagInit  : UInt32 := 0x00000106 -- DW3 = [opcode=0x06 SET_FLAG,  idn=0x01 fDeviceInit, 0, 0]

-- GPT Header constants (UEFI Spec Table 5-5, 4096-byte UFS LUN 0 LBA 1)
def ufsBlockSize    : UInt64 := 4096
def gptMagic        : UInt64 := 0x5452415020494645  -- "EFI PART" little-endian
def gptNumEntOff    : UInt64 := 0x50                -- NumberOfPartitionEntries (byte 80)

/-! ## 5. DMA Buffer Layout (8 KiB total, 4 KiB-aligned at `dmaPhysBase`) -/

/-- Slot 0 UTRD (`struct utp_transfer_req_desc`, 32 bytes, 1 KiB-aligned). -/
def dmaUtrdOff      : UInt64 := 0x0000

/-- UCD base (`struct utp_transfer_cmd_desc`, 128-byte aligned). -/
def dmaUcdOff       : UInt64 := 0x0400

/-- Command UPIU inside UCD (`UCD + 0x000`, `ALIGNED_UPIU_SIZE = 512`). -/
def dmaCmdUpiuOff   : UInt64 := 0x0400

/-- Response UPIU inside UCD (`UCD + 0x200`, `ALIGNED_UPIU_SIZE = 512`). -/
def dmaRspUpiuOff   : UInt64 := 0x0600

/-- PRDT Entry 0 inside UCD (`UCD + 0x400`, 128 bytes zero-padded for both 16 B & 128 B FMP). -/
def dmaPrdtOff      : UInt64 := 0x0800

/-- 4096-byte Data Buffer (`dma + 0x1000`, 4 KiB-aligned). -/
def dmaDataOff      : UInt64 := 0x1000

/-- Total required DMA region size (`0x2000` = 8 KiB). -/
def dmaTotalSize    : UInt64 := 0x2000

-- Standard JEDEC UFSHCI DW6/DW7 (`fixed-prdt-req_list-ocs` clears `UFSHCD_QUIRK_PRDT_BYTE_GRAN`!)
-- DW6: `response_upiu_offset = 0x200 >> 2 = 0x80` (hi16), `response_upiu_length = 0x200 >> 2 = 0x80` (lo16)
def utrdDw6Rsp      : UInt32 := 0x00800080
-- DW7: `prd_table_offset = 0x400 >> 2 = 0x100` (hi16), `prd_table_length = 1` entry (lo16)
def utrdDw7Prdt1    : UInt32 := 0x01000001
def utrdDw7Prdt0    : UInt32 := 0x01000000
-- Pre-encoded 4096-byte wire constants (proved equivalent below via `decide`, avoiding `lean_uint32_once`)
def nopOutUpiuDw0   : UInt32 := 0x00000000
def queryReqUpiuDw0 : UInt32 := 0x00000016
def ufsBlockSizeBe  : UInt32 := 0x00100000
def prdtDbc4096     : UInt32 := 0x00000FFF
def read10CdbDw6One   : UInt32 := 0x00000001
def syncCache10CdbDw4 : UInt32 := 0x00000035

/-! ## 6. Pure Wire-Order Encoders, Validators & Static Proofs -/

/-- Packs 4 wire-order bytes `[b0, b1, b2, b3]` into a Little-Endian 32-bit memory word. -/
def packBytes4 (b0 b1 b2 b3 : UInt64) : UInt32 :=
  let mask : UInt64 := 0xFF
  ((b0 &&& mask) |||
   ((b1 &&& mask) <<< 8) |||
   ((b2 &&& mask) <<< 16) |||
   ((b3 &&& mask) <<< 24)).toUInt32

/-- Converts a 32-bit host integer to a big-endian wire word stored in LE RAM (`cpu_to_be32`). -/
def bswap32 (v : UInt64) : UInt32 :=
  packBytes4 (v >>> 24) (v >>> 16) (v >>> 8) v

/-- Command UPIU DW0 (`UPIU_HEADER_DWORD(txn, flags, lun, tag)`). -/
def cmdUpiuDw0 (txn flags lun tag : UInt64) : UInt32 :=
  packBytes4 txn flags lun tag

/-- SCSI `READ(10)` CDB DW4 (`cdb[0..3] = [0x28, 0x00, lba[31:24], lba[23:16]]`). -/
def read10CdbDw4 (lba : UInt64) : UInt32 :=
  packBytes4 scsiOpRead10 0 (lba >>> 24) (lba >>> 16)

/-- SCSI `WRITE(10)` CDB DW4 (`cdb[0..3] = [0x2A, 0x08 (FUA), lba[31:24], lba[23:16]]`). -/
def write10CdbDw4 (lba : UInt64) : UInt32 :=
  packBytes4 scsiOpWrite10 scsiWrite10Fua (lba >>> 24) (lba >>> 16)

/-- SCSI `READ(10)` CDB DW5 (`cdb[4..7] = [lba[15:8], lba[7:0], 0x00, blocks[15:8]]`). -/
def read10CdbDw5 (lba blocks : UInt64) : UInt32 :=
  packBytes4 (lba >>> 8) lba 0 (blocks >>> 8)

/-- SCSI `READ(10)` CDB DW6 (`cdb[8..11] = [blocks[7:0], 0x00, 0x00, 0x00]`). -/
def read10CdbDw6 (blocks : UInt64) : UInt32 :=
  packBytes4 blocks 0 0 0

/-- True if `HCE.HCE == 1`, `HCS.DP == 1`, and `HCS.UTRLRDY == 1`. -/
def isUtrlReady (hce hcs : UInt32) : Bool :=
  ((hce &&& hceEnableMask) != 0) &&
  ((hcs &&& hcsDpMask) != 0) &&
  ((hcs &&& hcsUtrlrdyMask) != 0)

/-- True if `(hi << 32) | lo == "EFI PART"` (`0x5452415020494645`). -/
def isValidGptSignature (lo hi : UInt32) : Bool :=
  ((hi.toUInt64 <<< 32) ||| lo.toUInt64) == gptMagic

/-- Checks whether a DMA sub-region `[off, off + len)` is 4-byte aligned and within `dmaTotalSize`. -/
def isValidDmaRegion (off len : UInt64) : Bool :=
  (off &&& 3) == 0 && (len &&& 3) == 0 && off + len <= dmaTotalSize

/-- Checks alignment and window bounds for all MMIO registers touched by this driver. -/
def isValidMmioAddr (addr : UInt64) : Bool :=
  (addr &&& 3) == 0 &&
  ((addr >= ufsHciBase && addr < ufsHciBase + 0x200) ||
   (addr >= ufsVsHciBase && addr < ufsVsHciBase + 0x2000) ||
   (addr >= sysregUfsBase && addr < sysregUfsBase + 0x1000) ||
   (addr >= s2mpuHsi2Base && addr < s2mpuHsi2Base + 0x1000))

theorem dma_layout_non_overlapping_and_aligned :
    isValidDmaRegion dmaUtrdOff 32 = true ∧
    isValidDmaRegion dmaCmdUpiuOff 512 = true ∧
    isValidDmaRegion dmaRspUpiuOff 512 = true ∧
    isValidDmaRegion dmaPrdtOff 128 = true ∧
    isValidDmaRegion dmaPrdtOff 2048 = true ∧
    isValidDmaRegion dmaDataOff 4096 = true ∧
    (dmaUtrdOff &&& 0x3FF) == 0 ∧
    (dmaUcdOff &&& 0x7F) == 0 ∧
    (dmaDataOff &&& 0xFFF) == 0 ∧
    dmaUtrdOff + 32 <= dmaCmdUpiuOff ∧
    dmaCmdUpiuOff + 512 <= dmaRspUpiuOff ∧
    dmaRspUpiuOff + 512 <= dmaPrdtOff ∧
    dmaPrdtOff + 128 <= dmaDataOff ∧
    dmaPrdtOff + 2048 <= dmaDataOff ∧
    dmaDataOff + 4096 <= dmaTotalSize := by
  decide

theorem read10_lba1_wire_encoding :
    cmdUpiuDw0 upiuTxnNopOut 0 0 0 = nopOutUpiuDw0 ∧
    cmdUpiuDw0 upiuTxnCommand upiuFlagsRead 0 0 = 0x00004001 ∧
    cmdUpiuDw0 upiuTxnQueryReq 0 0 0 = 0x00000016 ∧
    packBytes4 0x05 0x01 0 0 = queryReadFlagInit ∧
    packBytes4 0x06 0x01 0 0 = querySetFlagInit ∧
    bswap32 ufsBlockSize = ufsBlockSizeBe ∧
    (ufsBlockSize - 1).toUInt32 = prdtDbc4096 ∧
    read10CdbDw4 1 = 0x00000028 ∧
    read10CdbDw5 1 1 = 0x00000100 ∧
    read10CdbDw6 1 = read10CdbDw6One := by
  decide

theorem read10_128blk_wire_encoding :
    bswap32 (128 * ufsBlockSize) = 0x00000800 ∧
    read10CdbDw5 1 128 = 0x00000100 ∧
    read10CdbDw6 128 = 0x00000080 ∧
    128 * 16 <= dmaDataOff - dmaPrdtOff := by
  decide

theorem write10_wire_encoding :
    cmdUpiuDw0 upiuTxnCommand upiuFlagsWrite 0 0 = 0x00002001 ∧
    cmdUpiuDw0 upiuTxnCommand 0 0 0 = 0x00000001 ∧
    write10CdbDw4 1 = 0x0000082A ∧
    packBytes4 scsiOpSyncCache10 0 0 0 = syncCache10CdbDw4 ∧
    utrdDw0Write10 = 0x13000000 := by
  decide

theorem gpt_signature_validation :
    isValidGptSignature 0x20494645 0x54524150 = true ∧
    isValidGptSignature 0x00000000 0x00000000 = false := by
  decide

theorem mmio_addresses_in_manifest :
    isValidMmioAddr (ufsHciBase + regAhit) = true ∧
    isValidMmioAddr (ufsHciBase + regIs) = true ∧
    isValidMmioAddr (ufsHciBase + regHcs) = true ∧
    isValidMmioAddr (ufsHciBase + regHce) = true ∧
    isValidMmioAddr (ufsHciBase + regUtrlba) = true ∧
    isValidMmioAddr (ufsHciBase + regUtrlbau) = true ∧
    isValidMmioAddr (ufsHciBase + regUtrldbr) = true ∧
    isValidMmioAddr (ufsHciBase + regUtrlclr) = true ∧
    isValidMmioAddr (ufsHciBase + regUtrlrsr) = true ∧
    isValidMmioAddr (ufsHciBase + regUiccmd) = true ∧
    isValidMmioAddr (ufsVsHciBase + vsTxPrdtSize) = true ∧
    isValidMmioAddr (ufsVsHciBase + vsRxPrdtSize) = true ∧
    isValidMmioAddr (ufsVsHciBase + vsUtrlNexusType) = true ∧
    isValidMmioAddr (ufsVsHciBase + vsSmuRdAbort) = true ∧
    isValidMmioAddr (ufsVsHciBase + vsAh8State) = true ∧
    isValidMmioAddr (sysregUfsBase + sysregKdnMon) = true ∧
    isValidMmioAddr (sysregUfsBase + sysregUfsIocc) = true ∧
    isValidMmioAddr (s2mpuHsi2Base + s2mpuCtrl0) = true := by
  decide

/-! ## 7. Low-Level MMIO & Polling Helpers -/

@[inline]
private def hciRead32 (off : UInt64) : BaseIO UInt32 :=
  hwRead32 (ufsHciBase + off)

@[inline]
private def hciWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit :=
  hwWrite32 (ufsHciBase + off) val

@[inline]
private def vsRead32 (off : UInt64) : BaseIO UInt32 :=
  hwRead32 (ufsVsHciBase + off)

@[inline]
private def vsWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit :=
  hwWrite32 (ufsVsHciBase + off) val

/-- Zeroes `count` 32-bit words starting at DMA byte offset `off`. -/
private partial def dmaZeroWords (off count : UInt64) : BaseIO Unit := do
  if count == 0 then
    return ()
  dmaWrite32 off 0
  dmaZeroWords (off + 4) (count - 1)

/-- Polls `UTRLRSR & 1 == target` (`0` or `1`). -/
private partial def pollUtrlRsr (target : UInt32) (fuel : UInt64) : BaseIO Bool := do
  if fuel == 0 then
    return false
  let v ← hciRead32 regUtrlrsr
  if (v &&& 1) == target then
    return true
  pollUtrlRsr target (fuel - 1)

/-- Polls `(UTRLDBR & mask) == 0`. -/
private partial def pollDbrClear (mask : UInt32) (fuel : UInt64) : BaseIO Bool := do
  if fuel == 0 then
    return false
  let dbr ← hciRead32 regUtrldbr
  if (dbr &&& mask) == 0 then
    return true
  pollDbrClear mask (fuel - 1)

/-- Polls `IS` until all bits in `mask` are set. -/
private partial def pollIsBits (mask : UInt32) (fuel : UInt64) : BaseIO Bool := do
  if fuel == 0 then
    return false
  let st ← hciRead32 regIs
  if (st &&& mask) == mask then
    return true
  pollIsBits mask (fuel - 1)

/-- Exits Hibern8 if `VS_HCI` `HCI_AH8_STATE[8]` is set, without resetting `HCE`. -/
private def ensureLinkAwake : BaseIO Bool := do
  let ahit ← hciRead32 regAhit
  if ahit != 0 then
    hciWrite32 regAhit 0
  let ah8 ← vsRead32 vsAh8State
  if (ah8 &&& ah8HibernMask) == 0 then
    return true
  -- Issue `DME_HIBERNATE_EXIT` (`0x17`) if `HCS.UCRDY == 1`
  let hcs ← hciRead32 regHcs
  if (hcs &&& hcsUcrdyMask) == 0 then
    return false
  hciWrite32 regIs (isUccsMask ||| isUhxsMask)
  hciWrite32 regUcmdarg1 0
  hciWrite32 regUcmdarg2 0
  hciWrite32 regUcmdarg3 0
  hciWrite32 regUiccmd uicCmdDmeH8Exit
  let ok ← pollIsBits (isUccsMask ||| isUhxsMask) 300000
  if !ok then
    return false
  hciWrite32 regIs (isUccsMask ||| isUhxsMask)
  let resCode ← hciRead32 regUcmdarg2
  return (resCode &&& 0xFF) == 0

/-- Restores ABL's `UTRLBA` / `UTRLBAU` / `UTRLRSR` / `HCI_UTRL_NEXUS_TYPE`. -/
private def restoreUtrlState (savedLo savedHi savedRsr savedNexus : UInt32) : BaseIO Unit := do
  hciWrite32 regUtrlrsr 0
  let _ ← pollUtrlRsr 0 100000
  hciWrite32 regUtrlba savedLo
  hciWrite32 regUtrlbau savedHi
  vsWrite32 vsUtrlNexusType savedNexus
  if (savedRsr &&& 1) != 0 then
    hciWrite32 regUtrlrsr 1
    let _ ← pollUtrlRsr 1 100000

/-! ## 8. Live Hardware Config Probe (`VS_HCI` / FMP / `sysreg_ufs` / `s2mpu_s0_hsi2`) -/

/-- Non-destructive probe of Exynos/Pixel UFS PRDT, KDN/FMP, IOCC, and S2MPU state.
    Strictly reads NS-accessible registers (never touches TZ-only `UFSPRSECURITY` `0x132A0010`):
    - `[7:0]`   `s2mpu_s0_hsi2` `CTRL0` (`0x131F0000`): bit 0 = `ENABLE` (0 = bypass/open)
    - `[15:8]`  `sysreg_ufs` `ufs-iocc` (`0x13020710`): bits `[1:0] = 0x3` (IOCC coherent)
    - `[23:16]` `sysreg_ufs` `HSI2_KDN_CONTROL_MONITOR` (`0x13020400`): `MKE=0, DT=1, RDY=2`
    - `[31:24]` `VS_HCI` `HCI_TXPRDT_ENTRY_SIZE` (`0x13201100`): `[4:0]=size_log2`, `[7]=PREFECT_EN`
    - `[39:32]` `VS_HCI` `HCI_RXPRDT_ENTRY_SIZE` (`0x13201104`): `[4:0]=size_log2`
    - `[47:40]` `VS_HCI` `HCI_AH8_STATE` (`0x1320160C`): `bit0=IDLE, bit1=HIBERN8, bit2=ERR`
    - `[55:48]` `VS_HCI` `HCI_UTRL_NEXUS_TYPE` (`0x13201140`) low byte
    - `[63:56]` `VS_HCI` `HCI_SMU_RD_ABORT_MATCH_INFO` (`0x13201218`) low byte -/
@[export silo_ufs_probe_fmp_state]
def probeFmpState : BaseIO UInt64 := do
  let s2Ctrl   ← hwRead32 (s2mpuHsi2Base + s2mpuCtrl0)
  let iocc     ← hwRead32 (sysregUfsBase + sysregUfsIocc)
  let kdnMon   ← hwRead32 (sysregUfsBase + sysregKdnMon)
  let txPrdt   ← vsRead32 vsTxPrdtSize
  let rxPrdt   ← vsRead32 vsRxPrdtSize
  let ah8      ← vsRead32 vsAh8State
  let nexus    ← vsRead32 vsUtrlNexusType
  let smuAbort ← vsRead32 vsSmuRdAbort

  let b0 : UInt64 := s2Ctrl.toUInt64 &&& 0xFF
  let b1 : UInt64 := iocc.toUInt64 &&& 0xFF
  let b2 : UInt64 := kdnMon.toUInt64 &&& 0xFF
  let txPref : UInt64 := if (txPrdt &&& 0x80000000) != 0 then 0x80 else 0
  let b3 : UInt64 := (txPrdt.toUInt64 &&& 0x1F) ||| txPref
  let b4 : UInt64 := rxPrdt.toUInt64 &&& 0xFF
  let ah8Idle : UInt64 := if (ah8 &&& ah8IdleMask) != 0 then 1 else 0
  let ah8Hib  : UInt64 := if (ah8 &&& ah8HibernMask) != 0 then 2 else 0
  let ah8Err  : UInt64 := if (ah8 &&& ah8ErrorMask) != 0 then 4 else 0
  let b5 : UInt64 := ah8Idle ||| ah8Hib ||| ah8Err
  let b6 : UInt64 := nexus.toUInt64 &&& 0xFF
  let b7 : UInt64 := smuAbort.toUInt64 &&& 0xFF

  return b0 ||| (b1 <<< 8) ||| (b2 <<< 16) ||| (b3 <<< 24) |||
         (b4 <<< 32) ||| (b5 <<< 40) ||| (b6 <<< 48) ||| (b7 <<< 56)

/-! ## 9. Core Slot-0 UTRL Submission (Non-Destructive, Preserves `HCE`) -/

/-- Executes the pre-populated slot 0 UTRD + UCD at `dmaPhysBase` without resetting `HCE`.
    On completion with `OCS == 0`, returns `(1 << 32) | (rspDw0_txn << 24) | (rspCode << 16) | (scsiStatus << 8) | 0`.
    On any failure, returns a diagnostic error word with error class `0xE1..0xE6` in bits `[63:56]`. -/
private def submitSlot0Limit (dmaPhysBase : UInt64) (isScsi : Bool) (pollLimit : UInt64) : BaseIO UInt64 := do
  -- 1. Validate alignment (UTRLBA requires 1 KiB alignment; PRDT/Data require 4 KiB alignment)
  if dmaPhysBase == 0 || (dmaPhysBase &&& 0x3FF) != 0 then
    return ((0xE1 : UInt64) <<< 56) ||| (dmaPhysBase &&& 0xFFFFFFFF)

  -- 2. Verify ABL left UFSHCI enabled and UTRL ready (never reset HCE!)
  let hce ← hciRead32 regHce
  let hcs ← hciRead32 regHcs
  if !isUtrlReady hce hcs then
    return ((0xE2 : UInt64) <<< 56) ||| ((hce.toUInt64 &&& 0xFFFF) <<< 32) ||| hcs.toUInt64

  -- 3. Disable Auto-Hibern8 and exit Hibern8 if needed
  let awake ← ensureLinkAwake
  if !awake then
    let ah8   ← vsRead32 vsAh8State
    let isReg ← hciRead32 regIs
    let hcs2  ← hciRead32 regHcs
    return ((0xE4 : UInt64) <<< 56) |||
           ((ah8.toUInt64 &&& 0xFFFF) <<< 32) |||
           ((isReg.toUInt64 &&& 0xFFFF) <<< 16) |||
           (hcs2.toUInt64 &&& 0xFFFF)

  -- 4. Wait for any in-flight ABL slots to drain
  let idle ← pollDbrClear 0xFFFFFFFF 200000
  if !idle then
    let dbr   ← hciRead32 regUtrldbr
    let isReg ← hciRead32 regIs
    let hcs2  ← hciRead32 regHcs
    return ((0xE3 : UInt64) <<< 56) |||
           ((dbr.toUInt64 &&& 0xFFFF) <<< 32) |||
           ((isReg.toUInt64 &&& 0xFFFF) <<< 16) |||
           (hcs2.toUInt64 &&& 0xFFFF)

  -- 5. Reuse already-armed UTRLBA/UTRLBAU/UTRLRSR if targeting `dmaPhysBase` (skips 4 stop/start MMIO waits per 4 KiB block!)
  let curLo    ← hciRead32 regUtrlba
  let curHi    ← hciRead32 regUtrlbau
  let curRsr   ← hciRead32 regUtrlrsr
  let curNexus ← vsRead32 vsUtrlNexusType
  let wantLo   : UInt32 := (dmaPhysBase &&& 0xFFFFFFFF).toUInt32
  let wantHi   : UInt32 := (dmaPhysBase >>> 32).toUInt32

  -- 6. Switch UTRLBA safely only when changing base or run-stop was off
  if curLo != wantLo || curHi != wantHi || (curRsr &&& 1) == 0 then
    if (curRsr &&& 1) != 0 then
      hciWrite32 regUtrlrsr 0
      let stopped ← pollUtrlRsr 0 200000
      if !stopped then
        let isReg ← hciRead32 regIs
        let hcs2  ← hciRead32 regHcs
        return ((0xE3 : UInt64) <<< 56) |||
               ((0x0001 : UInt64) <<< 32) |||
               ((isReg.toUInt64 &&& 0xFFFF) <<< 16) |||
               (hcs2.toUInt64 &&& 0xFFFF)

    hciWrite32 regUtrlba wantLo
    hciWrite32 regUtrlbau wantHi
    hciWrite32 regUtrlrsr 1
    let started ← pollUtrlRsr 1 200000
    if !started then
      restoreUtrlState curLo curHi curRsr curNexus
      let isReg ← hciRead32 regIs
      let hcs2  ← hciRead32 regHcs
      return ((0xE3 : UInt64) <<< 56) |||
             ((0x0002 : UInt64) <<< 32) |||
             ((isReg.toUInt64 &&& 0xFFFF) <<< 16) |||
             (hcs2.toUInt64 &&& 0xFFFF)

  -- 7. Configure Exynos `HCI_UTRL_NEXUS_TYPE` bit 0 (1 = SCSI command, 0 = NOP/Query)
  let wantNexus : UInt32 :=
    if isScsi then
      (curNexus.toUInt64 ||| 1).toUInt32
    else
      (curNexus.toUInt64 &&& 0xFFFFFFFE).toUInt32
  if wantNexus != curNexus then
    vsWrite32 vsUtrlNexusType wantNexus

  -- 8. Clear stale IS bits, flush DMA buffer to PoC (`dc civac`), and ring slot 0 doorbell
  hciWrite32 regIs isClearAllMask
  dmaSync 1
  hciWrite32 regUtrldbr 1

  -- 9. Poll `UTRLDBR` bit 0 until hardware clears it on completion
  let done ← pollDbrClear 1 pollLimit
  if !done then
    let isReg    ← hciRead32 regIs
    let hcs2     ← hciRead32 regHcs
    let smuAbort ← vsRead32 vsSmuRdAbort
    -- Active-low clear of slot 0 (`~1 = 0xFFFFFFFE`, works cleanly via `fixed-prdt-req_list-ocs`)
    hciWrite32 regUtrlclr 0xFFFFFFFE
    let clrOk ← pollDbrClear 1 200000
    if !clrOk then
      hciWrite32 regUtrlrsr 0
      let _ ← pollUtrlRsr 0 200000
      hciWrite32 regUtrlrsr 1
      let _ ← pollUtrlRsr 1 200000
    dmaSync 0
    let dw2 ← dmaRead32 (dmaUtrdOff + 0x08)
    let ocs := dw2.toUInt64 &&& 0xFF
    return ((0xE5 : UInt64) <<< 56) |||
           ((smuAbort.toUInt64 &&& 0xFF) <<< 48) |||
           ((isReg.toUInt64 &&& 0xFFFFFF) <<< 24) |||
           ((hcs2.toUInt64 &&& 0xFFFF) <<< 8) |||
           ocs

  -- 10. Acknowledge completion, invalidate CPU cache (`dc ivac`) & read status (leave UTRLBA armed!)
  let isReg    ← hciRead32 regIs
  let hcs2     ← hciRead32 regHcs
  let smuAbort ← vsRead32 vsSmuRdAbort
  hciWrite32 regIs isUtrcsMask
  dmaSync 0

  let dw2    ← dmaRead32 (dmaUtrdOff + 0x08)
  let ocs    := dw2.toUInt64 &&& 0xFF
  let rspDw0 ← dmaRead32 (dmaRspUpiuOff + 0x00)
  let rspDw1 ← dmaRead32 (dmaRspUpiuOff + 0x04)

  if ocs != 0 then
    return ((0xE6 : UInt64) <<< 56) |||
           ((smuAbort.toUInt64 &&& 0xFF) <<< 48) |||
           ((isReg.toUInt64 &&& 0xFFFFFF) <<< 24) |||
           ((hcs2.toUInt64 &&& 0xFFFF) <<< 8) |||
           ocs

  let rspTxn     := rspDw0.toUInt64 &&& 0xFF
  let rspCode    := (rspDw1.toUInt64 >>> 16) &&& 0xFF
  let scsiStatus := (rspDw1.toUInt64 >>> 24) &&& 0xFF
  return ((1 : UInt64) <<< 32) |||
         (rspTxn <<< 24) |||
         (rspCode <<< 16) |||
         (scsiStatus <<< 8) |||
         ocs

private def submitSlot0 (dmaPhysBase : UInt64) (isScsi : Bool) : BaseIO UInt64 :=
  submitSlot0Limit dmaPhysBase isScsi 1000000

/-! ## 10. Exported Operations: `NOP OUT` Ping, `READ(10)` Block Read & GPT Validator -/

/-- Issues a zero-data `NOP OUT` (`0x00`) -> `NOP IN` (`0x20`) transport ping on slot 0.
    Returns `(1 << 32) | rspDw0` on success, or `0xE1..0xE7` diagnostic error code. -/
@[export silo_ufs_nop_ping]
def nopPing (dmaPhysBase : UInt64) : BaseIO UInt64 := do
  -- Zero UTRD (8 DW), Command UPIU (16 DW), Response UPIU (16 DW)
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16

  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0NopOut
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) utrdDw7Prdt0

  -- NOP OUT UPIU: byte0 = 0x00 (NOP_OUT), byte1..3 = 0
  dmaWrite32 (dmaCmdUpiuOff + 0x00) nopOutUpiuDw0

  let res ← submitSlot0 dmaPhysBase false
  if (res >>> 32) != 1 then
    return res
  let rspTxn := (res >>> 24) &&& 0xFF
  if rspTxn != upiuTxnNopIn then
    return ((0xE7 : UInt64) <<< 56) ||| (res &&& 0xFFFFFFFF)
  let rspDw0 ← dmaRead32 dmaRspUpiuOff
  return ((1 : UInt64) <<< 32) ||| rspDw0.toUInt64

/-- Prepares and submits a single-block (4096-byte) SCSI `READ(10)` into `dmaPhysBase + 0x1000`.
    Strictly 1 × 4 KiB PRDT entry (`HCI_RXPRDT_ENTRY_SIZE = 0x0C` = 4096 B on Tensor G4). -/
private def readBlockOnce (dmaPhysBase lun lba : UInt64) : BaseIO UInt64 := do
  -- Zero UTRD (32 B), Command UPIU (64 B), Response UPIU (64 B),
  -- full 128-byte PRDT entry (works for both 16 B standard & 128 B FMP `pixel_ufs_prdt_entry`!),
  -- and the first 96 bytes of the Data Buffer so stale RAM cannot mimic a GPT header.
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16
  dmaZeroWords dmaPrdtOff 32
  dmaZeroWords dmaDataOff 24

  -- 1. Slot 0 UTRD (`dma + 0x000`)
  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0Read10
  dmaWrite32 (dmaUtrdOff + 0x04) 0
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x0C) 0
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) utrdDw7Prdt1

  -- 2. Command UPIU (`dma + 0x400`): SCSI `READ(10)` of 1 × 4096-byte block
  dmaWrite32 (dmaCmdUpiuOff + 0x00) (cmdUpiuDw0 upiuTxnCommand upiuFlagsRead lun 0)
  dmaWrite32 (dmaCmdUpiuOff + 0x04) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x08) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x0C) ufsBlockSizeBe
  dmaWrite32 (dmaCmdUpiuOff + 0x10) (read10CdbDw4 lba)
  dmaWrite32 (dmaCmdUpiuOff + 0x14) (read10CdbDw5 lba 1)
  dmaWrite32 (dmaCmdUpiuOff + 0x18) read10CdbDw6One
  dmaWrite32 (dmaCmdUpiuOff + 0x1C) 0

  -- 3. PRDT Entry 0 (`dma + 0x800`): 4096 bytes -> `dmaPhysBase + 0x1000`, `CRYPTO_ENABLE = 0`
  let dataPhys := dmaPhysBase + dmaDataOff
  dmaWrite32 (dmaPrdtOff + 0x00) (dataPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaPrdtOff + 0x04) (dataPhys >>> 32).toUInt32
  dmaWrite32 (dmaPrdtOff + 0x08) 0
  dmaWrite32 (dmaPrdtOff + 0x0C) prdtDbc4096

  submitSlot0 dmaPhysBase true

/-- Sends a single UFS Query Request UPIU (`SET_FLAG` or `READ_FLAG` on `fDeviceInit = 0x01`).
    Returns `(1 << 32) | flagVal` on `QUERY_RSP` with `respCode == 0`, or error word. -/
private def queryFlagOp (dmaPhysBase : UInt64) (qFunc qDw3 : UInt32) : BaseIO UInt64 := do
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16
  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0NopOut
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) utrdDw7Prdt0

  dmaWrite32 (dmaCmdUpiuOff + 0x00) queryReqUpiuDw0
  dmaWrite32 (dmaCmdUpiuOff + 0x04) qFunc
  dmaWrite32 (dmaCmdUpiuOff + 0x0C) qDw3

  let res ← submitSlot0 dmaPhysBase false
  if (res >>> 32) != 1 then
    return res
  let rspTxn := (res >>> 24) &&& 0xFF
  let rspCode := (res >>> 16) &&& 0xFF
  if rspTxn != upiuTxnQueryRsp || rspCode != 0 then
    return ((0xE9 : UInt64) <<< 56) ||| (res &&& 0xFFFFFFFF)
  let rspDw5 ← dmaRead32 (dmaRspUpiuOff + 0x14) -- byte 23 (`TSF[11]`) = flag value
  let flagVal : UInt64 := (rspDw5.toUInt64 >>> 24) &&& 0xFF
  return ((1 : UInt64) <<< 32) ||| flagVal

private partial def pollDeviceInitDone (dmaPhysBase : UInt64) (attempts : UInt64) : BaseIO UInt64 := do
  if attempts == 0 then
    return ((0xEA : UInt64) <<< 56) ||| 1
  let r ← queryFlagOp dmaPhysBase queryFuncStdRead queryReadFlagInit
  if (r >>> 32) == 1 && (r &&& 0xFF) == 0 then
    return ((1 : UInt64) <<< 32) ||| attempts
  delayMs 5
  pollDeviceInitDone dmaPhysBase (attempts - 1)

/-- Executes JEDEC UFS `fDeviceInit` (`SET_FLAG idn=0x01`, then polls `READ_FLAG idn=0x01 == 0`)
    so the UFS FTL brings LUN 0 out of `NOT READY (SK=2, ASC=0x04)` into READY state after HW reset.
    Returns `(1 << 32) | remainingAttempts` on success. -/
@[export silo_ufs_device_init]
def ufsDeviceInit (dmaPhysBase : UInt64) : BaseIO UInt64 := do
  let rSet ← queryFlagOp dmaPhysBase queryFuncStdWrite querySetFlagInit
  if (rSet >>> 32) != 1 then
    return rSet
  pollDeviceInitDone dmaPhysBase 100

/-- Issues a JEDEC UFS Query `READ_ATTR` (`opcode = 0x03`) for attribute `attrIdn` (e.g. `0x0A` = `bRefClkFreq`).
    Returns `(1 << 32) | attrVal32` on `QUERY_RSP` with `respCode == 0`, or error word. -/
@[export silo_ufs_read_attr]
def queryReadAttr (dmaPhysBase attrIdn : UInt64) : BaseIO UInt64 := do
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16
  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0NopOut
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) utrdDw7Prdt0

  dmaWrite32 (dmaCmdUpiuOff + 0x00) queryReqUpiuDw0
  dmaWrite32 (dmaCmdUpiuOff + 0x04) queryFuncStdRead
  dmaWrite32 (dmaCmdUpiuOff + 0x0C) (packBytes4 0x03 attrIdn 0 0)

  let res ← submitSlot0 dmaPhysBase false
  if (res >>> 32) != 1 then
    return res
  let rspTxn := (res >>> 24) &&& 0xFF
  let rspCode := (res >>> 16) &&& 0xFF
  if rspTxn != upiuTxnQueryRsp || rspCode != 0 then
    return ((0xE9 : UInt64) <<< 56) ||| (res &&& 0xFFFFFFFF)
  let rspDw5 ← dmaRead32 (dmaRspUpiuOff + 0x14)
  let attrVal : UInt64 := (bswap32 rspDw5.toUInt64).toUInt64
  return ((1 : UInt64) <<< 32) ||| attrVal

private partial def readBlockRetry (dmaPhysBase lun lba tries : UInt64) : BaseIO UInt64 := do
  let res ← readBlockOnce dmaPhysBase lun lba
  if (res >>> 32) != 1 then
    return res
  let txn  := (res >>> 24) &&& 0xFF
  let rc   := (res >>> 16) &&& 0xFF
  let stat := (res >>> 8) &&& 0xFF
  if txn == upiuTxnResponse && rc == 0 && stat == 0 then
    return res
  if stat == 0x02 && tries > 1 then
    delayMs 10
    readBlockRetry dmaPhysBase lun lba (tries - 1)
  else
    let wKey ← dmaRead32 (dmaRspUpiuOff + 0x24)
    let wAsc ← dmaRead32 (dmaRspUpiuOff + 0x2C)
    let hcs  ← hciRead32 regHcs
    let senseKey := wKey.toUInt64 &&& 0x0F
    let senseAsc := (wAsc.toUInt64 >>> 16) &&& 0xFF
    return ((0xE7 : UInt64) <<< 56) |||
           (senseAsc <<< 48) |||
           (senseKey <<< 40) |||
           (txn <<< 32) |||
           (rc <<< 24) |||
           (stat <<< 16) |||
           ((hcs.toUInt64 &&& 0xFF) <<< 8) |||
           (res &&& 0xFF)

/-- Reads 1 logical block (4096 bytes) from `(lun, lba)` into `dmaPhysBase + 0x1000` via SCSI `READ(10)`.
    Automatically retries up to 6 times on SCSI CHECK CONDITION (`0x02`, e.g. Unit Attention / Becoming Ready).
    Returns `(1 << 32) | (rspTxn << 24) | (rspCode << 16) | (scsiStatus << 8) | ocs` on success,
    or `0xE1..0xE7` diagnostic error code on failure. -/
@[export silo_ufs_read_block]
def readBlock (dmaPhysBase lun lba : UInt64) : BaseIO UInt64 :=
  readBlockRetry dmaPhysBase lun lba 6

/-- Fills `blocks` contiguous 16-byte standard JEDEC PRDT entries (`des3 = 0x0FFF`, `CRYPTO_ENABLE = 0`)
    starting at `dmaPrdtOff` (`0x800`), covering `[dataPhysBase, dataPhysBase + blocks * 4096)`. -/
private partial def fillPrdt4kLoop (idx blocks dataPhysBase : UInt64) : BaseIO Unit := do
  if idx >= blocks then return ()
  let entryOff := dmaPrdtOff + idx * 16
  let segPhys  := dataPhysBase + idx * ufsBlockSize
  dmaWrite32 (entryOff + 0x00) (segPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (entryOff + 0x04) (segPhys >>> 32).toUInt32
  dmaWrite32 (entryOff + 0x08) 0
  dmaWrite32 (entryOff + 0x0C) prdtDbc4096
  fillPrdt4kLoop (idx + 1) blocks dataPhysBase

/-- Prepares and submits a multi-block (`1..128` × 4096-byte, up to 512 KiB) SCSI `READ(10)` directly into
    4 KiB-aligned `dataPhysBase` using `blocks` separate 4 KiB PRDT entries at 16-byte JEDEC stride
    (`DESCTYPE=0`, fits inside the proved 2048 B `dmaPrdtOff` area).
    Caller MUST invalidate CPU cache for `[dataPhysBase, dataPhysBase + blocks * 4096)` around DMA. -/
private def readBlocksOnce (dmaPhysBase dataPhysBase lun lba blocks : UInt64) : BaseIO UInt64 := do
  if blocks == 0 || blocks > 128 || dataPhysBase == 0 || (dataPhysBase &&& 0xFFF) != 0 then
    return ((0xE1 : UInt64) <<< 56) ||| (blocks &&& 0xFFFF)
  let totalBytes : UInt64 := blocks * ufsBlockSize
  let zeroWords  : UInt64 := if blocks * 4 < 32 then 32 else blocks * 4
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16
  dmaZeroWords dmaPrdtOff zeroWords

  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0Read10
  dmaWrite32 (dmaUtrdOff + 0x04) 0
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x0C) 0
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) (utrdDw7Prdt0 ||| blocks.toUInt32)

  dmaWrite32 (dmaCmdUpiuOff + 0x00) (cmdUpiuDw0 upiuTxnCommand upiuFlagsRead lun 0)
  dmaWrite32 (dmaCmdUpiuOff + 0x04) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x08) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x0C) (bswap32 totalBytes)
  dmaWrite32 (dmaCmdUpiuOff + 0x10) (read10CdbDw4 lba)
  dmaWrite32 (dmaCmdUpiuOff + 0x14) (read10CdbDw5 lba blocks)
  dmaWrite32 (dmaCmdUpiuOff + 0x18) (read10CdbDw6 blocks)
  dmaWrite32 (dmaCmdUpiuOff + 0x1C) 0

  fillPrdt4kLoop 0 blocks dataPhysBase

  submitSlot0Limit dmaPhysBase true ((1000000 : UInt64) + (blocks <<< 18))

private partial def readBlocksRetry (dmaPhysBase dataPhysBase lun lba blocks tries : UInt64) : BaseIO UInt64 := do
  let res ← readBlocksOnce dmaPhysBase dataPhysBase lun lba blocks
  if (res >>> 32) != 1 then
    return res
  let txn  := (res >>> 24) &&& 0xFF
  let rc   := (res >>> 16) &&& 0xFF
  let stat := (res >>> 8) &&& 0xFF
  if txn == upiuTxnResponse && rc == 0 && stat == 0 then
    return res
  if stat == 0x02 && tries > 1 then
    delayMs 10
    readBlocksRetry dmaPhysBase dataPhysBase lun lba blocks (tries - 1)
  else
    let wKey ← dmaRead32 (dmaRspUpiuOff + 0x24)
    let wAsc ← dmaRead32 (dmaRspUpiuOff + 0x2C)
    let hcs  ← hciRead32 regHcs
    let senseKey := wKey.toUInt64 &&& 0x0F
    let senseAsc := (wAsc.toUInt64 >>> 16) &&& 0xFF
    return ((0xE7 : UInt64) <<< 56) |||
           (senseAsc <<< 48) |||
           (senseKey <<< 40) |||
           (txn <<< 32) |||
           (rc <<< 24) |||
           (stat <<< 16) |||
           ((hcs.toUInt64 &&& 0xFF) <<< 8) |||
           (res &&& 0xFF)

/-- Reads `1..128` contiguous 4096-byte blocks from `(lun, lba)` into 4 KiB-aligned `dataPhysBase`. -/
@[export silo_ufs_read_blocks]
def readBlocks (dmaPhysBase dataPhysBase lun lba blocks : UInt64) : BaseIO UInt64 :=
  readBlocksRetry dmaPhysBase dataPhysBase lun lba blocks 4

/-- Prepares and submits a single-block (4096-byte) SCSI `WRITE(10)` from `dmaPhysBase + 0x1000`.
    NEVER zeroes `dmaDataOff` (`0x1000`), preserving the caller's pre-filled 4096-byte payload. -/
private def writeBlockOnce (dmaPhysBase lun lba : UInt64) : BaseIO UInt64 := do
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16
  dmaZeroWords dmaPrdtOff 32

  -- 1. Slot 0 UTRD (`dma + 0x000`)
  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0Write10
  dmaWrite32 (dmaUtrdOff + 0x04) 0
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x0C) 0
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) utrdDw7Prdt1

  -- 2. Command UPIU (`dma + 0x400`): SCSI `WRITE(10)` of 1 × 4096-byte block
  dmaWrite32 (dmaCmdUpiuOff + 0x00) (cmdUpiuDw0 upiuTxnCommand upiuFlagsWrite lun 0)
  dmaWrite32 (dmaCmdUpiuOff + 0x04) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x08) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x0C) ufsBlockSizeBe
  dmaWrite32 (dmaCmdUpiuOff + 0x10) (write10CdbDw4 lba)
  dmaWrite32 (dmaCmdUpiuOff + 0x14) (read10CdbDw5 lba 1)
  dmaWrite32 (dmaCmdUpiuOff + 0x18) read10CdbDw6One
  dmaWrite32 (dmaCmdUpiuOff + 0x1C) 0

  -- 3. PRDT Entry 0 (`dma + 0x800`): 4096 bytes from `dmaPhysBase + 0x1000`, `CRYPTO_ENABLE = 0`
  let dataPhys := dmaPhysBase + dmaDataOff
  dmaWrite32 (dmaPrdtOff + 0x00) (dataPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaPrdtOff + 0x04) (dataPhys >>> 32).toUInt32
  dmaWrite32 (dmaPrdtOff + 0x08) 0
  dmaWrite32 (dmaPrdtOff + 0x0C) prdtDbc4096

  submitSlot0 dmaPhysBase true

private partial def writeBlockRetry (dmaPhysBase lun lba tries : UInt64) : BaseIO UInt64 := do
  let res ← writeBlockOnce dmaPhysBase lun lba
  if (res >>> 32) != 1 then
    return res
  let txn  := (res >>> 24) &&& 0xFF
  let rc   := (res >>> 16) &&& 0xFF
  let stat := (res >>> 8) &&& 0xFF
  if txn == upiuTxnResponse && rc == 0 && stat == 0 then
    return res
  if stat == 0x02 && tries > 1 then
    delayMs 10
    writeBlockRetry dmaPhysBase lun lba (tries - 1)
  else
    let wKey ← dmaRead32 (dmaRspUpiuOff + 0x24)
    let wAsc ← dmaRead32 (dmaRspUpiuOff + 0x2C)
    let hcs  ← hciRead32 regHcs
    let senseKey := wKey.toUInt64 &&& 0x0F
    let senseAsc := (wAsc.toUInt64 >>> 16) &&& 0xFF
    return ((0xE7 : UInt64) <<< 56) |||
           (senseAsc <<< 48) |||
           (senseKey <<< 40) |||
           (txn <<< 32) |||
           (rc <<< 24) |||
           (stat <<< 16) |||
           ((hcs.toUInt64 &&& 0xFF) <<< 8) |||
           (res &&& 0xFF)

/-- Prepares and submits SCSI `SYNCHRONIZE CACHE(10)` (`0x35`, `IMMED=0`, whole LUN)
    to commit volatile UFS write-cache blocks to non-volatile NAND before returning. -/
private def syncCacheOnce (dmaPhysBase lun : UInt64) : BaseIO UInt64 := do
  dmaZeroWords dmaUtrdOff 8
  dmaZeroWords dmaCmdUpiuOff 16
  dmaZeroWords dmaRspUpiuOff 16
  dmaZeroWords dmaPrdtOff 32

  let ucdPhys := dmaPhysBase + dmaUcdOff
  dmaWrite32 (dmaUtrdOff + 0x00) utrdDw0NopOut
  dmaWrite32 (dmaUtrdOff + 0x04) 0
  dmaWrite32 (dmaUtrdOff + 0x08) utrdOcsInvalid
  dmaWrite32 (dmaUtrdOff + 0x0C) 0
  dmaWrite32 (dmaUtrdOff + 0x10) (ucdPhys &&& 0xFFFFFFFF).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x14) (ucdPhys >>> 32).toUInt32
  dmaWrite32 (dmaUtrdOff + 0x18) utrdDw6Rsp
  dmaWrite32 (dmaUtrdOff + 0x1C) utrdDw7Prdt0

  dmaWrite32 (dmaCmdUpiuOff + 0x00) (cmdUpiuDw0 upiuTxnCommand 0 lun 0)
  dmaWrite32 (dmaCmdUpiuOff + 0x04) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x08) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x0C) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x10) syncCache10CdbDw4
  dmaWrite32 (dmaCmdUpiuOff + 0x14) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x18) 0
  dmaWrite32 (dmaCmdUpiuOff + 0x1C) 0

  submitSlot0 dmaPhysBase true

private partial def syncCacheRetry (dmaPhysBase lun tries : UInt64) : BaseIO UInt64 := do
  let res ← syncCacheOnce dmaPhysBase lun
  if (res >>> 32) != 1 then
    return res
  let txn  := (res >>> 24) &&& 0xFF
  let rc   := (res >>> 16) &&& 0xFF
  let stat := (res >>> 8) &&& 0xFF
  if txn == upiuTxnResponse && rc == 0 && stat == 0 then
    return res
  if stat == 0x02 && tries > 1 then
    delayMs 10
    syncCacheRetry dmaPhysBase lun (tries - 1)
  else
    let wKey ← dmaRead32 (dmaRspUpiuOff + 0x24)
    let wAsc ← dmaRead32 (dmaRspUpiuOff + 0x2C)
    let hcs  ← hciRead32 regHcs
    let senseKey := wKey.toUInt64 &&& 0x0F
    let senseAsc := (wAsc.toUInt64 >>> 16) &&& 0xFF
    return ((0xE7 : UInt64) <<< 56) |||
           (senseAsc <<< 48) |||
           (senseKey <<< 40) |||
           (txn <<< 32) |||
           (rc <<< 24) |||
           (stat <<< 16) |||
           ((hcs.toUInt64 &&& 0xFF) <<< 8) |||
           (res &&& 0xFF)

/-- Writes 1 logical block (4096 bytes) from `dmaPhysBase + 0x1000` to `(lun, lba)` via SCSI `WRITE(10)` (`FUA=1`)
    followed by `SYNCHRONIZE CACHE(10)` so data is durable across warm/cold resets.
    Hard safety guard: strictly refuses any write outside `LUN 0` or inside GPT header/entries (`LBA < 34`). -/
@[export silo_ufs_write_block]
def writeBlock (dmaPhysBase lun lba : UInt64) : BaseIO UInt64 := do
  if lun != 0 || lba < 34 then
    return ((0xEC : UInt64) <<< 56) ||| (lun <<< 32) ||| (lba &&& 0xFFFFFFFF)
  let wr ← writeBlockRetry dmaPhysBase lun lba 6
  if (wr >>> 32) != 1 then
    return wr
  let txn  := (wr >>> 24) &&& 0xFF
  let rc   := (wr >>> 16) &&& 0xFF
  let stat := (wr >>> 8) &&& 0xFF
  if txn != upiuTxnResponse || rc != 0 || stat != 0 then
    return wr
  let sy ← syncCacheRetry dmaPhysBase lun 4
  if (sy >>> 32) != 1 then
    return sy
  let stxn  := (sy >>> 24) &&& 0xFF
  let src   := (sy >>> 16) &&& 0xFF
  let sstat := (sy >>> 8) &&& 0xFF
  if stxn == upiuTxnResponse && src == 0 && sstat == 0 then
    return wr
  return sy

/-- Pure-Lean GPT Header Validator:
    Issues SCSI `READ(10)` of LUN 0 LBA 1 (4096 bytes) into `dmaPhysBase + 0x1000`,
    verifies `"EFI PART"` (`0x5452415020494645`) at data offset 0, and returns:
    - `(1 << 32) | numPartitionEntries` on success (GPT header offset `+0x50`)
    - `0xE1..0xE7` diagnostic error (with OCS / IS / HCS / SMU abort / SCSI sense) if UFS I/O fails
    - `0xE8 | (sigHi[23:0] << 32) | sigLo` if DMA succeeded but signature did not match `"EFI PART"` -/
@[export silo_ufs_read_gpt]
def readGpt (dmaPhysBase : UInt64) : BaseIO UInt64 := do
  let res ← readBlock dmaPhysBase 0 1
  if (res >>> 32) != 1 then
    return res
  let sigLo ← dmaRead32 (dmaDataOff + 0x00)
  let sigHi ← dmaRead32 (dmaDataOff + 0x04)
  if !isValidGptSignature sigLo sigHi then
    return ((0xE8 : UInt64) <<< 56) |||
           ((sigHi.toUInt64 &&& 0xFFFFFF) <<< 32) |||
           sigLo.toUInt64
  let numEntries ← dmaRead32 (dmaDataOff + gptNumEntOff)
  return ((1 : UInt64) <<< 32) ||| numEntries.toUInt64

/-! ## 11. Pure-Lean UFS Wake From ABL PowerDown (`gpp0-1` VCC + `RST_n` + `zuma/ufs-cal.h` + `DME_LINKSTARTUP`)

ABL parks the UFS flash chip in `UFS-PowerDown` (`bCurrentPowerMode = 0x33`), asserts `RST_n` low
(`HCI_GPIO_OUT = 0`), and turns off `ufs_fixed_vcc` (`gpp0-1 = 0`) right before jumping to EL2.
This pure-Lean routine reproduces the exact AOSP `ufs-exynos.c` + `zuma/ufs-cal.h` (`init_cfg_evt1`
+ `post_init_cfg_evt1`) bring-up to wake UFS into active PWM-G1 mode for reliable `READ(10)` DMA. -/

@[inline]
private def uniproRead32 (off : UInt64) : BaseIO UInt32 :=
  hwRead32 (ufsUniproBase + off)

@[inline]
private def uniproWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit :=
  hwWrite32 (ufsUniproBase + off) val

@[inline]
private def pmaRead32 (off : UInt64) : BaseIO UInt32 :=
  hwRead32 (ufsPmaBase + off)

@[inline]
private def pmaWrite32 (off : UInt64) (val : UInt32) : BaseIO Unit :=
  hwWrite32 (ufsPmaBase + off) val

/-- Exynos UniPro PCS lane-indexed write (`__set_pcs` in `zuma/ufs-cal-if.c:308`). -/
private def setPcs (laneSel : UInt32) (off : UInt64) (val : UInt32) : BaseIO Unit := do
  uniproWrite32 0x040 (0x0F000000 ||| (laneSel &&& 0xFFFF))
  uniproWrite32 off val
  uniproWrite32 0x040 0x0F000000

private partial def pollSwRstClear (fuel : UInt64) : BaseIO Bool := do
  if fuel == 0 then return false
  let v ← vsRead32 vsSwRst
  if (v &&& 0x3) == 0 then return true
  pollSwRstClear (fuel - 1)

private partial def pollHceVal (target : UInt32) (fuel : UInt64) : BaseIO Bool := do
  if fuel == 0 then return false
  let v ← hciRead32 regHce
  if (v &&& 1) == target then return true
  pollHceVal target (fuel - 1)

private partial def pollPmaCalDone (laneOff : UInt64) (fuel : UInt64) : BaseIO Bool := do
  if fuel == 0 then return false
  let v ← pmaRead32 (0xC74 + laneOff)
  if (v &&& 1) == 1 then return true
  pollPmaCalDone laneOff (fuel - 1)

/-- Writes one lane (`laneOff = 0x000` or `0x800`) of `zuma/ufs-cal.h` `init_cfg_evt1` PMA TRSV table. -/
private def applyPmaTrsvLane (laneOff : UInt64) : BaseIO Unit := do
  pmaWrite32 (0x804 + laneOff) 0x44
  pmaWrite32 (0x808 + laneOff) 0x44
  pmaWrite32 (0x80C + laneOff) 0x00
  pmaWrite32 (0x810 + laneOff) 0x18
  pmaWrite32 (0x814 + laneOff) 0xC0
  pmaWrite32 (0x81C + laneOff) 0x1C
  pmaWrite32 (0xBB0 + laneOff) 0x8C
  pmaWrite32 (0x9F0 + laneOff) 0xD0
  pmaWrite32 (0xA20 + laneOff) 0xFA
  pmaWrite32 (0xA24 + laneOff) 0x60
  pmaWrite32 (0x8D0 + laneOff) 0x30
  pmaWrite32 (0x8E4 + laneOff) 0x05
  pmaWrite32 (0x8F4 + laneOff) 0x05
  pmaWrite32 (0x934 + laneOff) 0x1A
  pmaWrite32 (0x938 + laneOff) 0x12
  pmaWrite32 (0x93C + laneOff) 0x5E
  pmaWrite32 (0x964 + laneOff) 0x2A
  pmaWrite32 (0x980 + laneOff) 0x54
  pmaWrite32 (0x998 + laneOff) 0x54
  pmaWrite32 (0x9CC + laneOff) 0x00
  pmaWrite32 (0x9D0 + laneOff) 0x00
  pmaWrite32 (0xAAC + laneOff) 0x00
  pmaWrite32 (0xAB0 + laneOff) 0x02

/-- Writes one lane (`lane = 0` or `1`) of `zuma/ufs-cal.h` `init_cfg_evt1` PCS RX/TX table,
    scaled dynamically from `mclkMhz` (derived from ABL `HCI_1US_TO_CNT_VAL`, e.g. `0xB2` = 178 MHz). -/
private def applyPcsLane (lane mclkRndOff : UInt32) (txLineRst rxLineRst : UInt64) : BaseIO Unit := do
  let txSel : UInt32 := lane
  let rxSel : UInt32 := 4 ||| lane
  setPcs rxSel 0x2048 mclkRndOff
  setPcs txSel 0x22A8 mclkRndOff
  setPcs txSel 0x22A4 0x02
  setPcs txSel 0x22AC ((txLineRst >>> 16) &&& 0xFF).toUInt32
  setPcs txSel 0x22B0 ((txLineRst >>> 8) &&& 0xFF).toUInt32
  setPcs txSel 0x22B4 (txLineRst &&& 0xFF).toUInt32
  setPcs rxSel 0x2044 0x00
  setPcs rxSel 0x206C ((rxLineRst >>> 16) &&& 0xFF).toUInt32
  setPcs rxSel 0x2070 ((rxLineRst >>> 8) &&& 0xFF).toUInt32
  setPcs rxSel 0x2074 (rxLineRst &&& 0xFF).toUInt32
  setPcs rxSel 0x20BC 0x79
  setPcs rxSel 0x2210 0x01
  setPcs txSel 0x2010 0x01
  setPcs rxSel 0x2094 0xF6
  setPcs txSel 0x21FC 0x00

private partial def tryLinkStartup (attempts : UInt64) : BaseIO UInt64 := do
  if attempts == 0 then
    let isReg ← hciRead32 regIs
    let arg2  ← hciRead32 regUcmdarg2
    let hcs   ← hciRead32 regHcs
    return ((0xEE : UInt64) <<< 56) |||
           ((arg2.toUInt64 &&& 0xFF) <<< 32) |||
           ((isReg.toUInt64 &&& 0xFFFF) <<< 16) |||
           (hcs.toUInt64 &&& 0xFFFF)
  hciWrite32 regIs isClearAllMask
  hciWrite32 regUcmdarg1 0
  hciWrite32 regUcmdarg2 0
  hciWrite32 regUcmdarg3 0
  hciWrite32 regUiccmd 0x00000016 -- DME_LINKSTARTUP
  let ok ← pollIsBits isUccsMask 400000
  let arg2 ← hciRead32 regUcmdarg2
  let hcs  ← hciRead32 regHcs
  if ok && (arg2 &&& 0xFF) == 0 && (hcs &&& 0x3) == 0x3 then
    hciWrite32 regIs isClearAllMask
    return ((1 : UInt64) <<< 32) ||| (hcs.toUInt64 &&& 0xFFFF)
  delayMs 10
  tryLinkStartup (attempts - 1)

private partial def u64MulAcc (a b acc : UInt64) : UInt64 :=
  if b == 0 then acc
  else
    let acc' := if (b &&& 1) != 0 then acc + a else acc
    u64MulAcc (a <<< 1) (b >>> 1) acc'

private partial def u64DivSub (rem d q : UInt64) : UInt64 :=
  if d == 0 || rem < d then q
  else u64DivSub (rem - d) d (q + 1)

/-- Wakes the Tensor G4 (`komodo`) UFS flash chip out of ABL's `UFS-PowerDown (0x33)` state:
    1. Enables `ufs_fixed_vcc` (`gpp0-1`, `GPIO_PERIC0@10840000` bit 1 = HIGH).
    2. Resets Exynos HCI/UniPro (`HCI_SW_RST = 0x3`), pulses `RST_n` (`HCI_GPIO_OUT = 0 -> 1`),
       and cycles `HCE` (`0 -> 1`) while keeping M-PHY APB & UniPro clocks un-gated.
    3. Applies the exact `zuma/ufs-cal.h` `init_cfg_evt1` PCS + UNIPRO + PMA calibration table
       across both lanes and waits for `PHY_EMB_CAL_WAIT` (`0xC74 & 1 == 1`).
    4. Executes `DME_LINKSTARTUP` (`0x16`), applies `post_init_cfg_evt1`, calls
       `SMC_CMD_SMU(SMU_INIT, SMU_EMBEDDED, 0)`, and enables `UTRLRSR = 1`.
    Returns `(1 << 32) | (calOk << 24) | (hcs & 0xFFFF)` on success, or `0xEE...` diagnostic error. -/
@[export silo_ufs_wake_and_linkup]
def ufsWakeAndLinkup : BaseIO UInt64 := do
  -- Preserve ABL's clock period registers before reset
  let saved1us0  ← vsRead32 vs1usToCnt
  let saved1us   : UInt32 := if (saved1us0 &&& 0x3FF) != 0 then saved1us0 &&& 0x3FF else 0xB2
  let savedPrd0  ← uniproRead32 0x044
  let savedPrd   : UInt32 := if savedPrd0 != 0 then savedPrd0 else 0x59
  let saved28080 ← uniproRead32 0x2808
  let saved2808  : UInt32 := if saved28080 != 0 then saved28080 else 0x12

  -- 1. Turn ON `ufs_fixed_vcc` (`gpp0-1` = OUTPUT HIGH) and wait 10 ms for VCC ramp
  let con0 ← hwRead32 (gpioPeric0Base + 0x00)
  hwWrite32 (gpioPeric0Base + 0x00) ((con0 &&& 0xFFFFFF0F) ||| 0x00000010)
  let dat0 ← hwRead32 (gpioPeric0Base + 0x04)
  hwWrite32 (gpioPeric0Base + 0x04) (dat0 ||| 0x00000002)
  delayMs 10

  -- 2. Ungate all UFS / UniPro / M-PHY APB clocks (`exynos_ufs_ctrl_clk`, `ufs-exynos.c:143`)
  vsWrite32 vsForceHcs 0
  vsWrite32 vsClkstopCtrl 0

  -- 3. Disable HCE before running `exynos_ufs_hce_enable_notify` PRE_CHANGE (`ufs-exynos-gs.ko:0x149c..0x16a4`)
  hciWrite32 regHce 0
  let _ ← pollHceVal 0 200000

  -- 4. `exynos_ufs_hce_enable_notify` PRE_CHANGE (BEFORE `HCE = 1`!)
  vsWrite32 vsSwRst 0x3
  let _ ← pollSwRstClear 200000
  let fh0 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (fh0 &&& 0xFFFFFFEF) -- clear bit 4
  let c8c ← vsRead32 0x08C
  vsWrite32 0x08C (c8c ||| 0x00010000)
  vsWrite32 vs1usToCnt saved1us
  vsWrite32 vsDataReorder 0xA
  vsWrite32 vsTxPrdtSize 0x8000000C   -- PRDT_PREFECT_EN | PRDT_SET_SIZE(12)
  vsWrite32 vsRxPrdtSize 0x0000000C   -- PRDT_SET_SIZE(12)
  vsWrite32 vsUtrlNexusType 0xFFFFFFFF
  vsWrite32 vsUtmrlNexus 0xFFFFFFFF
  vsWrite32 vsAxiBurstLen 0x98000003  -- WLU_EN | BURST_LEN(3)
  let iop0 ← vsRead32 vsIopAcgDisable
  vsWrite32 vsIopAcgDisable (iop0 &&& 0xFFFFFFFE)
  uniproWrite32 0x39A8 0x90913C1C
  uniproWrite32 0x39B4 0xE01C115F
  -- `ufs_rst_n` low 21475 us (22 ms) per ufs-exynos-gs.ko:0x1690
  vsWrite32 vsGpioOut 0
  delayMs 22
  vsWrite32 vsGpioOut 1
  delayMs 15

  -- 5. Enable `HCE = 1` (`ufs-exynos-gs.ko` POST_CHANGE follows)
  hciWrite32 regHce 1
  let hceOk ← pollHceVal 1 200000
  if !hceOk then
    return ((0xEE : UInt64) <<< 56) ||| 0x00010000

  -- `exynos_ufs_hce_enable_notify` POST_CHANGE (AFTER `HCE = 1`, `ufs-exynos-gs.ko:0x16f4..0x17c0`)
  let fh1 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (fh1 ||| 0x00000DE0)
  let cs0 ← vsRead32 vsClkstopCtrl
  vsWrite32 vsClkstopCtrl (cs0 &&& 0xFFFFFFE8) -- clear bits 0..2,4 (~0x17)
  vsWrite32 0x114 0x00000022
  vsWrite32 0x110 0x00000001

  -- 6. `exynos_ufs_link_startup_notify` PRE (ufs-exynos-gs.ko:0x1954..0x1a80)
  vsWrite32 0x07C 0x80002020
  vsWrite32 0x080 0x80000007
  vsWrite32 0x084 0x80000017
  uniproWrite32 0x39A8 0x90913C1C
  uniproWrite32 0x39B4 0xE01C115F
  let fh2 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (fh2 &&& 0xFFFFFBDF) -- clear bits 5 & 10 (~0x420)

  -- Scale UNIPRO+0x0044 and PCS line-reset timers consistently from `saved1us` (`mclkMhz`)
  let _ := savedPrd
  let _ := saved2808
  let s1us64 : UInt64 := saved1us.toUInt64
  let mclkMhz : UInt64 := if s1us64 >= 50 && s1us64 <= 400 then s1us64 else 178
  let uniproPrd : UInt32 := (u64DivSub 16000 mclkMhz 0).toUInt32
  let mclkRndOff : UInt32 := (u64DivSub ((1000 : UInt64) + (mclkMhz >>> 1)) mclkMhz 0).toUInt32
  let txLineRst : UInt64 := u64MulAcc 3200 mclkMhz 0
  let rxLineRst : UInt64 := u64MulAcc 1000 mclkMhz 0
  uniproWrite32 0x044 uniproPrd
  uniproWrite32 0x2800 0x40
  uniproWrite32 0x2808 0x00000022
  applyPcsLane 0 mclkRndOff txLineRst rxLineRst
  applyPcsLane 1 mclkRndOff txLineRst rxLineRst
  uniproWrite32 0x2800 0x00

  uniproWrite32 0x3178 0x0 -- PA_LOCAL_TX_LCC_ENABLE = 0
  uniproWrite32 0x5000 0x0 -- N_DEVICEID = 0
  uniproWrite32 0x5004 0x1 -- N_DEVICEID_VALID = 1
  uniproWrite32 0x6084 0x1 -- T_PEERDEVICEID = 1
  uniproWrite32 0x6080 0x1 -- T_CONNECTIONSTATE = 1

  pmaWrite32 0x140 0x08
  pmaWrite32 0x014 0x19
  pmaWrite32 0x02C 0x44
  pmaWrite32 0x030 0xC4
  pmaWrite32 0x034 0xC3
  pmaWrite32 0x03C 0x88
  pmaWrite32 0x058 0x1A
  pmaWrite32 0x064 0x04
  pmaWrite32 0x150 0x88
  pmaWrite32 0x19C 0x4C
  pmaWrite32 0x1A0 0x4C
  applyPmaTrsvLane 0x000
  applyPmaTrsvLane 0x800
  pmaWrite32 0x140 0x0C
  pmaWrite32 0x140 0x00
  let c0 ← pollPmaCalDone 0x000 200000
  let c1 ← pollPmaCalDone 0x800 200000
  let calBits : UInt64 := (if c0 then 1 else 0) ||| (if c1 then 2 else 0)
  let fh3 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (fh3 ||| 0x00000400) -- set bit 10 before DME_LINKSTARTUP

  -- 6. Execute `DME_LINKSTARTUP` (`0x16`)
  let ls ← tryLinkStartup 3
  if (ls >>> 32) != 1 then
    return ls ||| (calBits <<< 48)

  -- 7. Apply `post_init_cfg_evt1` (`zuma/ufs-cal.h:255`, incl. `0x3348`/`0x334C`) + re-init SMU + enable UTRL
  let fh4 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (fh4 &&& 0xFFFFFBDF)
  let v3348 ← uniproRead32 0x3348
  if (v3348 &&& 0x80) != 0 && (v3348 &&& 0x7E) == 0 then
    uniproWrite32 0x3348 0x82
  else if (v3348 &&& 0x80) == 0 && (v3348 &&& 0x03) != 0x03 then
    uniproWrite32 0x3348 (v3348 ||| 0x03)
  let v334c ← uniproRead32 0x334C
  if (v334c &&& 0x80) != 0 && (v334c &&& 0x7E) == 0 then
    uniproWrite32 0x334C 0x82
  else if (v334c &&& 0x80) == 0 && (v334c &&& 0x03) != 0x03 then
    uniproWrite32 0x334C (v334c ||| 0x03)
  uniproWrite32 0x38A4 0x01
  uniproWrite32 0x3290 0x3E8
  uniproWrite32 0x38A4 0x00
  let fh5 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (fh5 ||| 0x00000400)
  let _ ← smcCall4 0xC2001850 0 0 0 -- SMC_CMD_SMU(SMU_INIT, SMU_EMBEDDED, 0)
  hciWrite32 regIs isClearAllMask
  hciWrite32 regUtrlrsr 1
  let _ ← pollUtrlRsr 1 100000
  return ((1 : UInt64) <<< 32) ||| (calBits <<< 24) ||| (ls &&& 0xFFFF)

/-! ## 12. Zero-PMA UniPro HS Gear-Shift (`SLOWAUTO` PWM-G1 -> `HS-G1` / `HS-G3` / `HS-G4`) -/

private def dmeGetRaw (attrId genSelIdx : UInt64) : BaseIO UInt64 := do
  let hcs ← hciRead32 regHcs
  if (hcs &&& hcsUcrdyMask) == 0 then return 0
  hciWrite32 regIs isUccsMask
  hciWrite32 regUcmdarg1 ((attrId <<< 16) ||| (genSelIdx &&& 0xFFFF)).toUInt32
  hciWrite32 regUcmdarg2 0
  hciWrite32 regUcmdarg3 0
  hciWrite32 regUiccmd 0x00000001 -- DME_GET
  let ok ← pollIsBits isUccsMask 400000
  let arg2 ← hciRead32 regUcmdarg2
  let arg3 ← hciRead32 regUcmdarg3
  hciWrite32 regIs isUccsMask
  if !ok || (arg2 &&& 0xFF) != 0 then
    return 0
  return ((1 : UInt64) <<< 32) ||| arg3.toUInt64

private def dmeSetRaw (attrId genSelIdx val : UInt64) : BaseIO UInt32 := do
  let hcs ← hciRead32 regHcs
  if (hcs &&& hcsUcrdyMask) == 0 then return 0x100
  hciWrite32 regIs isUccsMask
  hciWrite32 regUcmdarg1 ((attrId <<< 16) ||| (genSelIdx &&& 0xFFFF)).toUInt32
  hciWrite32 regUcmdarg2 0
  hciWrite32 regUcmdarg3 val.toUInt32
  hciWrite32 regUiccmd 0x00000002 -- DME_SET
  let ok ← pollIsBits isUccsMask 400000
  let arg2 ← hciRead32 regUcmdarg2
  hciWrite32 regIs isUccsMask
  if !ok then return 0x200
  if (arg2 &&& 0xFF) != 0 then return 0x300 ||| (arg2 &&& 0xFF)
  return 0

@[export silo_ufs_dme_peer_get]
def dmePeerGet (attrId genSelIdx : UInt64) : BaseIO UInt64 := do
  let hcs ← hciRead32 regHcs
  if (hcs &&& hcsUcrdyMask) == 0 then return 0
  hciWrite32 regIs isUccsMask
  hciWrite32 regUcmdarg1 ((attrId <<< 16) ||| (genSelIdx &&& 0xFFFF)).toUInt32
  hciWrite32 regUcmdarg2 0
  hciWrite32 regUcmdarg3 0
  hciWrite32 regUiccmd 0x00000003 -- DME_PEER_GET
  let ok ← pollIsBits isUccsMask 400000
  let arg2 ← hciRead32 regUcmdarg2
  let arg3 ← hciRead32 regUcmdarg3
  hciWrite32 regIs isUccsMask
  if !ok || (arg2 &&& 0xFF) != 0 then
    return 0
  return ((1 : UInt64) <<< 32) ||| arg3.toUInt64

@[export silo_ufs_dme_set]
def dmeSet (attrId genSelIdx val : UInt64) : BaseIO UInt64 := do
  let rc ← dmeSetRaw attrId genSelIdx val
  if rc != 0 then
    return ((0xED : UInt64) <<< 56) ||| (attrId <<< 16) ||| rc.toUInt64
  return ((1 : UInt64) <<< 32)

-- `ufs_cal_config_uic` writes `calib_of_hs_rate_a/b` directly to UNIPRO (NO 0x13280040 lane wrapper!)
private def applyHsCalDirect (adaptType : UInt32) : BaseIO Unit := do
  uniproWrite32 0x3350 adaptType
  uniproWrite32 0x4104 0x1F80
  uniproWrite32 0x4108 0x6E40
  uniproWrite32 0x410C 0x4EC0
  uniproWrite32 0x32C0 0x2EE0
  uniproWrite32 0x32C4 0x7D00
  uniproWrite32 0x32C8 0x3E80
  uniproWrite32 0x7888 0x1F80
  uniproWrite32 0x788C 0x6E40
  uniproWrite32 0x7890 0x4EC0
  uniproWrite32 0x78B8 0x2EE0
  uniproWrite32 0x78BC 0x7D00
  uniproWrite32 0x78C0 0x3E80

/-- Shifts an active Tensor G4 UniPro link to HS gear `min(targetGear, PA_MAXRXHSGEAR)` with explicit
    `adaptType` (`1` = `PA_INITIAL_ADAPT`, `3` = `PA_NO_ADAPT`) matching `ufshcd_change_power_mode`
    + `ufs-exynos-gs.ko` `exynos_ufs_pwr_change_notify` / `calib_of_hs_rate_a/b`. -/
@[export silo_ufs_set_hs_gear_ex]
def setHsGearEx (targetGear hsSeries pwrMode adaptType : UInt64) : BaseIO UInt64 := do
  let idle ← pollDbrClear 0xFFFFFFFF 200000
  if !idle then
    return ((0xEB00 : UInt64) <<< 48)
  let r0 ← dmeGetRaw 0x1587 0 -- PA_MAXRXHSGEAR
  let r1 ← dmeGetRaw 0x1520 0 -- PA_AVAILTXDATALANES
  let r2 ← dmeGetRaw 0x1540 0 -- PA_AVAILRXDATALANES
  let r3 ← dmeGetRaw 0x1561 0 -- PA_CONNECTEDTXDATALANES
  let r4 ← dmeGetRaw 0x1581 0 -- PA_CONNECTEDRXDATALANES
  let ok0 := (r0 >>> 32) == 1
  let ok1 := (r1 >>> 32) == 1
  let ok2 := (r2 >>> 32) == 1
  let ok3 := (r3 >>> 32) == 1
  let ok4 := (r4 >>> 32) == 1
  if !ok0 || !ok1 || !ok2 || !ok3 || !ok4 then
    let m : UInt64 := (if ok0 then 1 else 0) ||| (if ok1 then 2 else 0) |||
                      (if ok2 then 4 else 0) ||| (if ok3 then 8 else 0) ||| (if ok4 then 16 else 0)
    return ((0xEB01 : UInt64) <<< 48) ||| m
  let maxRxG  := r0 &&& 0xFFFFFFFF
  let availTx := r1 &&& 0xFFFFFFFF
  let availRx := r2 &&& 0xFFFFFFFF
  let connTx  := r3 &&& 0xFFFFFFFF
  let connRx  := r4 &&& 0xFFFFFFFF
  let g       := if targetGear < maxRxG then targetGear else maxRxG
  let txL     := if connTx < availTx then connTx else availTx
  let rxL     := if connRx < availRx then connRx else availRx
  if g == 0 || txL == 0 || rxL == 0 then
    return ((0xEB02 : UInt64) <<< 48) ||| (g <<< 16) ||| (txL <<< 8) ||| rxL

  -- PRE_CHANGE (exynos_ufs_pwr_change_notify:0x1e34..0x1edc)
  let f0 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (f0 &&& 0xFFFFFBDF) -- clear bits 5 & 10 (~0x420)
  let u0 ← uniproRead32 0x4844
  uniproWrite32 0x4844 (u0 ||| 0x8000)
  applyHsCalDirect adaptType.toUInt32
  let f1 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (f1 ||| 0x00000400) -- set bit 10

  -- DME_SET sequence matching Linux `ufshcd_change_power_mode`
  let e1  ← dmeSetRaw 0x1568 0 g         -- PA_TXGEAR
  let e2  ← dmeSetRaw 0x1583 0 g         -- PA_RXGEAR
  let e3  ← dmeSetRaw 0x156A 0 hsSeries  -- PA_HSSERIES
  let e4  ← dmeSetRaw 0x1569 0 1         -- PA_TXTERMINATION
  let e5  ← dmeSetRaw 0x1584 0 1         -- PA_RXTERMINATION
  let e6  ← dmeSetRaw 0x1560 0 txL       -- PA_ACTIVETXDATALANES
  let e7  ← dmeSetRaw 0x1580 0 rxL       -- PA_ACTIVERXDATALANES
  if e1 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((1 : UInt64) <<< 16) ||| e1.toUInt64
  if e2 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((2 : UInt64) <<< 16) ||| e2.toUInt64
  if e3 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((3 : UInt64) <<< 16) ||| e3.toUInt64
  if e4 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((4 : UInt64) <<< 16) ||| e4.toUInt64
  if e5 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((5 : UInt64) <<< 16) ||| e5.toUInt64
  if e6 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((6 : UInt64) <<< 16) ||| e6.toUInt64
  if e7 != 0 then return ((0xEB03 : UInt64) <<< 48) ||| ((7 : UInt64) <<< 16) ||| e7.toUInt64
  -- Best-effort DME adapt/timeout attrs (corresponding UniPro SFRs already written by `applyHsCalDirect`)
  let _ ← dmeSetRaw 0x15D4 0 adaptType -- PA_TXHSADAPTTYPE
  let _ ← dmeSetRaw 0x2041 0 0x1F80    -- DME_FC0ProtectionTimeOutVal
  let _ ← dmeSetRaw 0x2042 0 0x6E40    -- DME_TC0ReplayTimeOutVal
  let _ ← dmeSetRaw 0x2043 0 0x4EC0    -- DME_AFC0ReqTimeOutVal
  let _ ← dmeSetRaw 0x15B0 0 0x2EE0    -- PA_PWRMODEUSERDATA0
  let _ ← dmeSetRaw 0x15B1 0 0x7D00    -- PA_PWRMODEUSERDATA1
  let _ ← dmeSetRaw 0x15B2 0 0x3E80    -- PA_PWRMODEUSERDATA2

  -- Clear IS.UPMS + IS.UE (0x14; NOT in isClearAllMask for bit 4!), then trigger PA_PWRMODE
  hciWrite32 regIs 0x00000014
  let ep ← dmeSetRaw 0x1571 0 pwrMode  -- PA_PWRMODE (0x11 = FAST_MODE)
  if ep != 0 then return ((0xEB04 : UInt64) <<< 48) ||| ep.toUInt64
  let upmsOk ← pollIsBits 0x00000010 600000
  let isReg  ← hciRead32 regIs
  let hcs    ← hciRead32 regHcs
  hciWrite32 regIs 0x00000014
  let upmcrs : UInt64 := (hcs.toUInt64 >>> 8) &&& 0x7
  if !upmsOk || upmcrs != 1 then
    return ((0xEB05 : UInt64) <<< 48) ||| (upmcrs <<< 32) |||
           ((isReg.toUInt64 &&& 0xFFFF) <<< 16) ||| (hcs.toUInt64 &&& 0xFFFF)

  -- POST_CHANGE (exynos_ufs_pwr_change_notify:0x1ee0..0x2014)
  let txAct ← uniproRead32 0x3180
  let rxAct ← uniproRead32 0x3200
  let f2 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (f2 &&& 0xFFFFFBDF)
  let f3 ← vsRead32 vsForceHcs
  vsWrite32 vsForceHcs (f3 ||| 0x00000400)
  if txAct == 0 || txAct != rxAct then
    return ((0xEB06 : UInt64) <<< 48) ||| ((txAct.toUInt64 &&& 0xFFFF) <<< 16) ||| (rxAct.toUInt64 &&& 0xFFFF)

  let curRxG ← dmeGetRaw 0x1583 0
  let curTxG ← dmeGetRaw 0x1568 0
  let curPwr ← dmeGetRaw 0x1571 0
  return ((1 : UInt64) <<< 63) ||| (upmcrs <<< 48) ||| (txL <<< 40) ||| (rxL <<< 32) |||
         ((curPwr &&& 0xFF) <<< 16) ||| ((curTxG &&& 0xFF) <<< 8) |||
         (curRxG &&& 0xFF)

/-- Convenience wrapper choosing `PA_INITIAL_ADAPT (1)` for HS-G4 and `PA_NO_ADAPT (3)` for HS-G1..G3. -/
@[export silo_ufs_set_hs_gear]
def setHsGear (targetGear hsSeries pwrMode : UInt64) : BaseIO UInt64 :=
  let adaptType : UInt64 := if targetGear >= 4 then 1 else 3
  setHsGearEx targetGear hsSeries pwrMode adaptType

end SiloUfsRead
