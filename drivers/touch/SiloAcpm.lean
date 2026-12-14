/-! # SiloAcpm — Pure Lean 4 Exynos ACPM Mailbox + S2MPG14 PMIC Power-On Driver

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
ACPM:   `acpm_ipc` (`0x15110000` AP2APM mailbox + `0x15700000` APM SRAM, `initdata-base = 0xA000`)
PMIC:   Samsung `S2MPG14` Main PMIC (`acpm-ipc-channel = <2>`, `acpm-speedy-channel = <0>`, `I2C_ADDR_PMIC = 0x01`)
Rails:
  - `LDO4M`  (`S2MPG14_PM_L4M_CTRL  = 0x2E`): `PP3300_L4M_TS1_AVDD` (3.3 V, vsel `0x3C`, enable `BIT(7) = 0x80`)
  - `LDO25M` (`S2MPG14_PM_L25M_CTRL = 0x43`): `PP1800_L25M_TS1_DVDD` (1.8 V, vsel `0x2C`, enable `BIT(7) = 0x80`)
Clocks: `CMU_HSI0` (`0x11000000`) `USI2_HSI0` (`spi_20`) mux/div/gates/QCH + `SYSREG_HSI0 + 0x101C` (`0x1102101C`)
Reset:  `TS1_RESET_L` (`GPP1[1]` @ `0x10840020..0x10840024`)

Verified against AOSP `android-gs-caimito-6.1-android16`:
  - `kernel/google-modules/soc/gs/drivers/soc/google/acpm/acpm_ipc.c`, `acpm_ipc.h`, `acpm_mfd.c`, `fw_header/framework.h`
  - `kernel/google-modules/soc/gs/include/soc/google/acpm_mfd.h`, `acpm_ipc_ctrl.h`
  - `kernel/google-modules/soc/gs/include/linux/mfd/samsung/s2mpg14-register.h`
  - `kernel/google-modules/soc/gs/drivers/regulator/s2mpg14-regulator.c`, `drivers/mfd/s2mpg14-core.c`
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c`, `cmucal-vclklut.c`, `cal-if/ra.c`
  - `kernel/devices/google/zumapro/dts/zumapro.dtsi`, `zumapro-usi.dtsi`
  - `kernel/devices/google/zuma/dts/zuma-pmic.dtsi`
  - `kernel/devices/google/caimito/dts/zuma-caimito-common-touch.dtsi`

Freestanding ARM64 EL2 constraints:
  - Manifest-checked MMIO only via `hwRead32` / `hwWrite32` (zero raw pointers in Lean).
  - Strictly `UInt32` / `UInt64` arithmetic supported by `include/lean/lean.h` (zero `Nat`/`Int` symbols).
  - Zero heap allocation (no constructors/tuples returned at runtime).
-/

namespace SiloAcpm

/-! ## 1. Narrow Hardware Boundary (shared with `pixel_main.c`) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified Tensor G4 (`zumapro`) ACPM, S2MPG14, CMU_HSI0 & GPIO Constants -/

/-- `acpm_ipc` reg[0]: AP2APM Mailbox (`zumapro.dtsi:559`, 4 KiB). -/
def acpmMboxBase : UInt64 := 0x15110000
def mboxApIntcr  : UInt64 := 0x0024  -- AP_INTCR  (INTCR0): write (1 << ch) to clear AP pending IRQ
def mboxApIntmr  : UInt64 := 0x0028  -- AP_INTMR  (INTMR0): set bit (1 << ch) to mask IRQ (polling mode)
def mboxApIntsr  : UInt64 := 0x002C  -- AP_INTSR  (INTSR0): APM->AP raw interrupt status
def mboxApmIntgr : UInt64 := 0x0040  -- APM_INTGR (INTGR1): write (1 << ch) to ring APM doorbell

/-- `acpm_ipc` reg[1]: APM SRAM from AP view (`zumapro.dtsi:560-566`).
    Total SRAM is `0x15700000..0x15757FFF` (352 KiB); non-secure world is `0x15705000..0x15757FFF` (332 KiB). -/
def acpmSramBase    : UInt64 := 0x15700000
def acpmSramNsStart : UInt64 := 0x15705000
def acpmSramNsEnd   : UInt64 := 0x15757FFC
def acpmInitdataOff : UInt64 := 0x0000A000  -- `initdata-base = <0xA000>` -> `0x1570A000`

/-- Byte offsets inside `struct acpm_framework` (`fw_header/framework.h`, `CONFIG_GS_ACPM_MODULE`). -/
def fwOffIpcChannels : UInt64 := 0x08  -- u32 offset of `struct ipc_channel[]` from `acpmSramBase`
def fwOffIpcApMax    : UInt64 := 0x18  -- u32 number of AP IPC channels

/-- Byte offsets inside `struct ipc_channel` (`sizeof = 0x48 = 72` bytes, `fw_header/framework.h`).
    Note: `channel_info` fields are named from APM's perspective, so APM RX = AP TX and APM TX = AP RX. -/
def ipcChStride    : UInt64 := 0x48
def chOffId        : UInt64 := 0x00
def chOffTxRear    : UInt64 := 0x10  -- ch.rx_rear  (AP tx_ch.rear)
def chOffTxFront   : UInt64 := 0x14  -- ch.rx_front (AP tx_ch.front)
def chOffTxBase    : UInt64 := 0x18  -- ch.rx_base  (AP tx_ch.base)
def chOffRxRear    : UInt64 := 0x28  -- ch.tx_rear  (AP rx_ch.rear)
def chOffRxFront   : UInt64 := 0x2C  -- ch.tx_front (AP rx_ch.front)
def chOffRxBase    : UInt64 := 0x30  -- ch.tx_base  (AP rx_ch.base)
def chOffQLen      : UInt64 := 0x34  -- ch.q_len
def chOffQElemSize : UInt64 := 0x38  -- ch.q_elem_size

/-- ACPM MFD protocol constants (`include/soc/google/acpm_mfd.h`, `zuma-pmic.dtsi:30-31`). -/
def acpmMfdIpcChannel : UInt64 := 2     -- `s2mpg14mfd@0`: `acpm-ipc-channel = <2>`
def mfdFuncRead       : UInt64 := 0     -- FUNC_READ
def mfdFuncWrite      : UInt64 := 1     -- FUNC_WRITE
def mfdFuncUpdate     : UInt64 := 2     -- FUNC_UPDATE

/-- S2MPG14 Main PMIC constants (`s2mpg14-register.h`, `s2mpg14-regulator.c`). -/
def s2mpg14SpeedyCh   : UInt64 := 0     -- `acpm-speedy-channel = <0>` (`s2mpg14-core.c:53,119`)
def s2mpg14TypeTop    : UInt64 := 0x00  -- `I2C_ADDR_TOP`
def s2mpg14TypePm     : UInt64 := 0x01  -- `I2C_ADDR_PMIC`
def s2mpg14RegChipId  : UInt64 := 0x0B  -- `S2MPG14_COMMON_CHIPID` (type `0x00`)
def s2mpg14RegL4mCtrl : UInt64 := 0x2E  -- `S2MPG14_PM_L4M_CTRL`  (`PP3300_L4M_TS1_AVDD`)
def s2mpg14RegL25mCtrl : UInt64 := 0x43 -- `S2MPG14_PM_L25M_CTRL` (`PP1800_L25M_TS1_DVDD`)
def s2mpg14VselMask   : UInt64 := 0x3F  -- `n_voltages - 1` (64 steps, bits `[5:0]`)
def s2mpg14EnableMask : UInt64 := 0x80  -- `S2MPG14_REG_ENABLE_MASK_7 = BIT(7)` (both LDO4M & LDO25M)
def s2mpg14L4mVsel3v3  : UInt64 := 0x3C -- Group 5: `(3300000 - 1800000) / 25000 = 60 = 0x3C` (3.3 V)
def s2mpg14L25mVsel1v8 : UInt64 := 0x2C -- Group 4: `(1800000 - 700000)  / 25000 = 44 = 0x2C` (1.8 V)

/-- `CMU_HSI0` (`0x11000000`) clocks for `USI2_HSI0` (`spi_20`, `cal-if/zuma/cmucal-sfr.c`). -/
def cmuHsi0MuxUsi2      : UInt64 := 0x1100101C -- `CLK_CON_MUX_MUX_CLK_HSI0_USI2` (`SELECT[0]=1` -> 24.576 MHz `OSCCLK_HSI0`)
def cmuHsi0DivUsi2      : UInt64 := 0x1100181C -- `CLK_CON_DIV_DIV_CLK_HSI0_USI2` (`DIVRATIO[3:0]=0` -> /1 -> 6.144 MHz SCLK)
def cmuHsi0GatRstUsi2   : UInt64 := 0x110020BC -- `CLK_CON_GAT_CLK_BLK_HSI0_UID_RSTNSYNC_CLK_HSI0_USI2_IPCLKPORT_CLK`
def cmuHsi0GatIpclkUsi2 : UInt64 := 0x110020FC -- `CLK_CON_GAT_CLK_BLK_HSI0_UID_USI2_HSI0_IPCLKPORT_IPCLK`
def cmuHsi0GatPclkUsi2  : UInt64 := 0x11002100 -- `CLK_CON_GAT_CLK_BLK_HSI0_UID_USI2_HSI0_IPCLKPORT_PCLK`
def cmuHsi0GatUsi2      : UInt64 := 0x11002120 -- `CLK_CON_GAT_GATE_CLK_HSI0_USI2`
def cmuHsi0QchUsi2      : UInt64 := 0x110030CC -- `QCH_CON_USI2_HSI0_QCH` (`ENABLE[0]=0, CLOCK_REQ[1]=1`)

/-- `SYSREG_HSI0`, `SPI20` `USI_CON`, and `TS1_RESET_L` (`GPP1[1]`). -/
def sysregHsi0Usi2 : UInt64 := 0x1102101C -- `SYSREG_HSI0 (0x11020000) + 0x101C` (`USI_SPI_SW_CONF = 0x2`)
def spi20UsiCon    : UInt64 := 0x111D00C4 -- `spi_20 (0x111D0000) + 0xC4` (`USI_CON`, bit 0 = active-high reset)
def gpioGpp1Con    : UInt64 := 0x10840020 -- `GPIO_PERIC0 (0x10840000) + 0x20` (`TS1_RESET_L = GPP1[1]`)
def gpioGpp1Dat    : UInt64 := 0x10840024 -- `GPP1_DAT` bit 1 (active-low reset)

/-- Diagnostic error tag in upper 32 bits (`0xDEAD0000`). -/
def errTag : UInt64 := 0xDEAD000000000000

/-! ## 3. Pure ACPM MFD Packet Encoders / Decoders + Formal Proofs -/

/-- Encodes `acpm_mfd` `cmd[0]` (`acpm_mfd.h`):
    `[21:16] = seqNum (1..63)`, `[15:12] = pmicCh`, `[11:8] = slaveType`, `[7:0] = reg`. -/
def packMfdCmd0 (seqNum pmicCh slaveType reg : UInt64) : UInt64 :=
  ((seqNum &&& 0x3F) <<< 16) |||
  ((pmicCh &&& 0x0F) <<< 12) |||
  ((slaveType &&& 0x0F) <<< 8) |||
  (reg &&& 0xFF)

/-- Encodes `FUNC_READ (0)` `cmd[1]`. -/
def packMfdReadCmd1 : UInt64 := mfdFuncRead

/-- Encodes `FUNC_WRITE (1)` `cmd[1]`: `[15:8] = val`, `[7:0] = 1`. -/
def packMfdWriteCmd1 (val : UInt64) : UInt64 :=
  mfdFuncWrite ||| ((val &&& 0xFF) <<< 8)

/-- Encodes `FUNC_UPDATE (2)` `cmd[1]`: `[23:16] = mask`, `[15:8] = val`, `[7:0] = 2`. -/
def packMfdUpdateCmd1 (val mask : UInt64) : UInt64 :=
  mfdFuncUpdate ||| ((val &&& 0xFF) <<< 8) ||| ((mask &&& 0xFF) <<< 16)

/-- Extracts `DEST` byte (`[15:8]`) from `FUNC_READ` response `cmd[1]`. -/
def unpackMfdDest (respCmd1 : UInt64) : UInt64 :=
  (respCmd1 >>> 8) &&& 0xFF

/-- Extracts `RETURN` status (`[31:24]`) from `acpm_mfd` response `cmd[1]` (`0` = OK). -/
def unpackMfdRet (respCmd1 : UInt64) : UInt64 :=
  (respCmd1 >>> 24) &&& 0xFF

theorem packMfdCmd0_ldo4m :
    packMfdCmd0 1 s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl = 0x0001012E := by
  decide

theorem packMfdCmd0_ldo25m :
    packMfdCmd0 2 s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl = 0x00020143 := by
  decide

theorem packMfdUpdateCmd1_ldo4m_vsel :
    packMfdUpdateCmd1 s2mpg14L4mVsel3v3 s2mpg14VselMask = 0x003F3C02 := by
  decide

theorem packMfdUpdateCmd1_ldo25m_vsel :
    packMfdUpdateCmd1 s2mpg14L25mVsel1v8 s2mpg14VselMask = 0x003F2C02 := by
  decide

theorem packMfdUpdateCmd1_enable_bit7 :
    packMfdUpdateCmd1 s2mpg14EnableMask s2mpg14EnableMask = 0x00808002 := by
  decide

theorem unpackMfd_roundtrip :
    unpackMfdDest 0x0000BC00 = 0xBC ∧ unpackMfdRet 0x0000BC00 = 0 := by
  decide

/-! ## 4. Pure Lean 4 ACPM IPC Ring Transport (Zero Hardcoded Ring Offsets) -/

private partial def mboxSpinDelay (iters : UInt32) : BaseIO Unit := do
  if iters == 0 then return ()
  -- Side-effect-free MMIO pacing barrier on AP_INTSR (`0x1511002C`).
  let _ ← hwRead32 (acpmMboxBase + mboxApIntsr)
  mboxSpinDelay (iters - 1)

private def isValidSramAddr (addr : UInt64) : Bool :=
  addr >= acpmSramNsStart && addr <= acpmSramNsEnd && (addr &&& 3) == 0

/-- Computes `base + elemSize * idx` using only `+` (zero `mul` runtime dependency). -/
private partial def addStride (acc elemSize : UInt64) (idx : UInt32) : UInt64 :=
  if idx == 0 then acc
  else addStride (acc + elemSize) elemSize (idx - 1)

/-- Computes `(idx + 1) % qLen` without division/modulo (valid when `idx < qLen`). -/
private def ringNext (idx qLen : UInt64) : UInt64 :=
  let nxt := idx + 1
  if nxt < qLen then nxt else 0

/-- Scans `struct ipc_channel[]` in live APM SRAM (`0x1570A000`) for `targetCh`.
    Returns the physical SRAM address of the matching `struct ipc_channel`, or `0` if invalid/not found. -/
private partial def scanChannels (descAddr targetCh : UInt64) (rem : UInt32) : BaseIO UInt64 := do
  if rem == 0 then return 0
  if !(isValidSramAddr descAddr) || !(isValidSramAddr (descAddr + chOffQElemSize)) then
    return 0
  let id32 ← hwRead32 (descAddr + chOffId)
  if id32.toUInt64 == targetCh then
    return descAddr
  else
    scanChannels (descAddr + ipcChStride) targetCh (rem - 1)

private def findIpcChannelDesc (targetCh : UInt64) : BaseIO UInt64 := do
  let initdataAddr := acpmSramBase + acpmInitdataOff
  let chArrayOff32 ← hwRead32 (initdataAddr + fwOffIpcChannels)
  let ipcApMax32   ← hwRead32 (initdataAddr + fwOffIpcApMax)
  let chArrayOff   := chArrayOff32.toUInt64
  let ipcApMax     := ipcApMax32.toUInt64
  if ipcApMax == 0 || ipcApMax > 32 then
    return 0
  let firstDesc := acpmSramBase + chArrayOff
  if !(isValidSramAddr firstDesc) then
    return 0
  scanChannels firstDesc targetCh ipcApMax.toUInt32

/-- Waits until TX ring has >= 2 free slots (`__acpm_ipc_send_data`, `acpm_ipc.c:707-731`).
    Returns `1` when ready, `0` on timeout. -/
private partial def waitTxReady (txFrontAddr txRearAddr rxFrontAddr qLen : UInt64) (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let txf := (← hwRead32 txFrontAddr).toUInt64
  let txr := (← hwRead32 txRearAddr).toUInt64
  let rxf := (← hwRead32 rxFrontAddr).toUInt64
  if txf < qLen && txr < qLen && rxf < qLen then
    let nxt1 := ringNext txf qLen
    let nxt2 := ringNext nxt1 qLen
    if nxt1 != txr && nxt2 != rxf then
      return 1
  waitTxReady txFrontAddr txRearAddr rxFrontAddr qLen (fuel - 1)

/-- Pops RX entries until the response matching `seqNum` arrives (`check_response`, `acpm_ipc.c:434-481`).
    Returns `((1 : UInt64) <<< 32) ||| respCmd1` on match, or `0` if not yet arrived. -/
private partial def drainRxMatch
    (chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum : UInt64)
    (curRear rxFront : UInt64) (bound : UInt32) : BaseIO UInt64 := do
  if bound == 0 || curRear == rxFront then
    return 0
  let slot := addStride rxBaseAddr qElemSize curRear.toUInt32
  if !(isValidSramAddr slot) || !(isValidSramAddr (slot + 0x04)) then
    return 0
  let r0 := (← hwRead32 (slot + 0x00)).toUInt64
  let r1 := (← hwRead32 (slot + 0x04)).toUInt64
  let nextRear := ringNext curRear qLen
  hwWrite32 rxRearAddr nextRear.toUInt32
  hwWrite32 (acpmMboxBase + mboxApIntcr) chMask.toUInt32
  let respSeq := (r0 >>> 16) &&& 0x3F
  if respSeq == seqNum then
    return ((1 : UInt64) <<< 32) ||| r1
  else
    drainRxMatch chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum nextRear rxFront (bound - 1)

private partial def pollRxResponse
    (chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum : UInt64)
    (fuel : UInt32) : BaseIO UInt64 := do
  if fuel == 0 then return 0
  let rxFront := (← hwRead32 rxFrontAddr).toUInt64
  let rxRear  := (← hwRead32 rxRearAddr).toUInt64
  if rxFront < qLen && rxRear < qLen && rxRear != rxFront then
    let res ← drainRxMatch chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum rxRear rxFront qLen.toUInt32
    if (res >>> 32) == 1 then
      return res
  pollRxResponse chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum (fuel - 1)

/-- Executes one synchronous polled ACPM IPC transaction on `chId` (4 x `u32` packet).
    Returns `((1 : UInt64) <<< 32) ||| respCmd1` on success, or `errTag ||| (stage <<< 16) ||| detail`. -/
private def acpmIpcTransact (chId cmd0 cmd1 cmd2 cmd3 : UInt64) : BaseIO UInt64 := do
  if chId >= 16 then
    return errTag ||| 0x00010000
  let desc ← findIpcChannelDesc chId
  if desc == 0 then
    return errTag ||| 0x00020000
  let txRearAddr  := acpmSramBase + (← hwRead32 (desc + chOffTxRear)).toUInt64
  let txFrontAddr := acpmSramBase + (← hwRead32 (desc + chOffTxFront)).toUInt64
  let txBaseAddr  := acpmSramBase + (← hwRead32 (desc + chOffTxBase)).toUInt64
  let rxRearAddr  := acpmSramBase + (← hwRead32 (desc + chOffRxRear)).toUInt64
  let rxFrontAddr := acpmSramBase + (← hwRead32 (desc + chOffRxFront)).toUInt64
  let rxBaseAddr  := acpmSramBase + (← hwRead32 (desc + chOffRxBase)).toUInt64
  let qLen        := (← hwRead32 (desc + chOffQLen)).toUInt64
  let qElemSize   := (← hwRead32 (desc + chOffQElemSize)).toUInt64
  if !(isValidSramAddr txRearAddr) || !(isValidSramAddr txFrontAddr) || !(isValidSramAddr txBaseAddr) ||
     !(isValidSramAddr rxRearAddr) || !(isValidSramAddr rxFrontAddr) || !(isValidSramAddr rxBaseAddr) ||
     qLen < 3 || qLen > 64 || qElemSize < 16 || qElemSize > 64 || (qElemSize &&& 3) != 0 then
    let ql : UInt64 := qLen &&& 0xFF
    let qe : UInt64 := qElemSize &&& 0xFF
    return errTag ||| (0x00030000 : UInt64) ||| ql ||| (qe <<< 8)

  let chMask : UInt64 := (1 : UInt64) <<< chId
  -- 1. Mask channel IRQ in AP_INTMR (`0x15110028`) for pure polled mode (`acpm_ipc_set_ch_mode`).
  let mr ← hwRead32 (acpmMboxBase + mboxApIntmr)
  hwWrite32 (acpmMboxBase + mboxApIntmr) (mr ||| chMask.toUInt32)

  -- 2. Drain any stale RX entries before enqueueing (`check_response(ch, NULL)`, `acpm_ipc.c:743`).
  let staleRxFront := (← hwRead32 rxFrontAddr).toUInt64
  if staleRxFront < qLen then
    hwWrite32 rxRearAddr staleRxFront.toUInt32
  hwWrite32 (acpmMboxBase + mboxApIntcr) chMask.toUInt32

  -- 3. Wait for TX ring space.
  let txOk ← waitTxReady txFrontAddr txRearAddr rxFrontAddr qLen 100000
  if txOk == 0 then
    return errTag ||| 0x00040000

  let txFront := (← hwRead32 txFrontAddr).toUInt64
  let nextTx  := ringNext txFront qLen
  let txSlot  := addStride txBaseAddr qElemSize txFront.toUInt32
  if !(isValidSramAddr txSlot) || !(isValidSramAddr (txSlot + 0x0C)) then
    return errTag ||| 0x00050000

  -- 4. Stamp strictly non-zero `seq_num` in `1..32` (`ACPM_IPC_PROTOCOL_SEQ_NUM = 16`).
  let seqNum   : UInt64 := (txFront &&& 0x1F) + 1
  let cmd0Wire : UInt64 := (cmd0 &&& (0xFFC0FFFF : UInt64)) ||| (seqNum <<< 16)

  -- 5. Write 4-word packet to APM SRAM TX slot (`el2_hw_write32` issues `dsb sy`).
  hwWrite32 (txSlot + 0x00) cmd0Wire.toUInt32
  hwWrite32 (txSlot + 0x04) cmd1.toUInt32
  hwWrite32 (txSlot + 0x08) cmd2.toUInt32
  hwWrite32 (txSlot + 0x0C) cmd3.toUInt32

  -- 6. Publish `tx_front` and ring APM doorbell (`APM_INTGR = INTGR1 = +0x40`).
  hwWrite32 txFrontAddr nextTx.toUInt32
  hwWrite32 (acpmMboxBase + mboxApmIntgr) chMask.toUInt32

  -- 7. Poll RX ring for matching `seq_num`.
  let resp ← pollRxResponse chMask rxBaseAddr rxRearAddr rxFrontAddr qLen qElemSize seqNum 400000
  if (resp >>> 32) == 1 then
    return resp
  else
    return errTag ||| 0x00060000 ||| (seqNum &&& 0x3F)

/-! ## 5. Exported Pure Lean 4 ACPM MFD Primitives (`silo_acpm_mfd_*`) -/

/-- Reads 1 PMIC register over ACPM MFD (`exynos_acpm_read_reg`, `acpm_mfd.c:15-58`).
    - `pmicCh`: `0` = S2MPG14 (main), `1` = S2MPG15 (sub)
    - `slaveType`: `0x00` = TOP/COMMON, `0x01` = PMIC (`I2C_ADDR_PMIC`), `0x02` = RTC, ...
    - `reg`: 8-bit register address
    Returns `((1 : UInt64) <<< 32) ||| byteVal` on success, or `errTag ||| ...` on error. -/
@[export silo_acpm_mfd_read]
def acpmMfdRead (pmicCh slaveType reg : UInt64) : BaseIO UInt64 := do
  let cmd0 := packMfdCmd0 0 pmicCh slaveType reg
  let cmd1 := packMfdReadCmd1
  let resp ← acpmIpcTransact acpmMfdIpcChannel cmd0 cmd1 0 0
  if (resp >>> 32) != 1 then
    return resp
  let r1  := resp &&& 0xFFFFFFFF
  let ret := unpackMfdRet r1
  if ret != 0 then
    return errTag ||| 0x00070000 ||| ret
  return ((1 : UInt64) <<< 32) ||| unpackMfdDest r1

/-- Writes 1 PMIC register over ACPM MFD (`exynos_acpm_write_reg`, `acpm_mfd.c:120-165`).
    Returns `0` on success, or `errTag ||| ...` on error. -/
@[export silo_acpm_mfd_write]
def acpmMfdWrite (pmicCh slaveType reg val : UInt64) : BaseIO UInt64 := do
  let cmd0 := packMfdCmd0 0 pmicCh slaveType reg
  let cmd1 := packMfdWriteCmd1 val
  let resp ← acpmIpcTransact acpmMfdIpcChannel cmd0 cmd1 0 0
  if (resp >>> 32) != 1 then
    return resp
  let ret := unpackMfdRet (resp &&& 0xFFFFFFFF)
  if ret != 0 then
    return errTag ||| 0x00080000 ||| ret
  return 0

/-- Masked read-modify-write of 1 PMIC register over ACPM MFD (`exynos_acpm_update_reg`, `acpm_mfd.c:228-273`).
    Returns `0` on success, or `errTag ||| ...` on error (`ret = 1` speedy_rx fail, `2` speedy_tx fail). -/
@[export silo_acpm_mfd_update]
def acpmMfdUpdate (pmicCh slaveType reg val mask : UInt64) : BaseIO UInt64 := do
  let cmd0 := packMfdCmd0 0 pmicCh slaveType reg
  let cmd1 := packMfdUpdateCmd1 val mask
  let resp ← acpmIpcTransact acpmMfdIpcChannel cmd0 cmd1 0 0
  if (resp >>> 32) != 1 then
    return resp
  let ret := unpackMfdRet (resp &&& 0xFFFFFFFF)
  if ret != 0 then
    return errTag ||| 0x00090000 ||| ret
  return 0

/-- Non-destructive ACPM liveness probe: reads `S2MPG14_COMMON_CHIPID` (`ch=0, type=0x00, reg=0x0B`).
    Returns `((1 : UInt64) <<< 32) ||| chipId` on success, or `errTag ||| ...` on failure. -/
@[export silo_acpm_probe_chipid]
def acpmProbeChipId : BaseIO UInt64 :=
  acpmMfdRead s2mpg14SpeedyCh s2mpg14TypeTop s2mpg14RegChipId

/-! ## 5b. Read-Only `S2MPG14` PMIC RTC Reader (`ch = 0, slaveType = 0x02`)

Verified verbatim from AOSP/GrapheneOS `kernel_google-modules_soc_gs/16`:
  - `include/linux/mfd/samsung/s2mpg14-register.h`: `I2C_ADDR_RTC = 0x02`
  - `include/linux/mfd/samsung/rtc-s2mpg14.h`:
    `CTRL=0x00` (`BCD_EN=bit0`, `MODEL24=bit1`), `UPDATE=0x01` (NEVER written here!),
    `SEC=0x06`, `MIN=0x07`, `HOUR=0x08` (`HOUR_PM=bit6`), `WEEK=0x09`,
    `DAY=0x0A`, `MON=0x0B`, `YEAR=0x0C` (years since 2000).
  - Strictly **zero writes** to any PMIC RTC register (`FUNC_READ = 0` only).
    Double-reads `SEC` to detect rollover tearing.
  - Packed 64-bit return format:
    `[63] = valid (1)`, `[55:40] = year (2020..2099)`, `[39:32] = mon (1..12)`,
    `[31:24] = day (1..31)`, `[23:16] = hour (0..23)`, `[15:8] = min (0..59)`,
    `[7:0] = sec (0..59)`. Returns `0` on error, QEMU, torn read, or invalid/unset time. -/

abbrev s2mpg14TypeRtc      : UInt64 := 0x02
abbrev s2mpg14RtcCtrl      : UInt64 := 0x00
abbrev s2mpg14RtcSec       : UInt64 := 0x06
abbrev s2mpg14RtcMin       : UInt64 := 0x07
abbrev s2mpg14RtcHour      : UInt64 := 0x08
abbrev s2mpg14RtcDay       : UInt64 := 0x0A
abbrev s2mpg14RtcMon       : UInt64 := 0x0B
abbrev s2mpg14RtcYear      : UInt64 := 0x0C
abbrev s2mpg14RtcBcdEnBit  : UInt64 := 0x01
abbrev s2mpg14RtcModel24   : UInt64 := 0x02
abbrev s2mpg14RtcHourPmBit : UInt64 := 0x40
abbrev rtcValidBit63       : UInt64 := (1 : UInt64) <<< 63

/-- Converts an 8-bit BCD byte to binary without multiply (`hi*10 + lo`); returns `0xFF` on invalid digit. -/
@[inline]
private def bcdByteToBin (b : UInt64) : UInt64 :=
  let hi := (b >>> 4) &&& 0x0F
  let lo := b &&& 0x0F
  if hi <= 9 && lo <= 9 then (hi <<< 3) + (hi <<< 1) + lo else 0xFF

/-- Exact days-in-month for Gregorian years `2000..2099` (`year &&& 3 == 0` is exact in this range). -/
@[inline]
private def daysInMonth20xx (year mon : UInt64) : UInt64 :=
  if mon == 2 then (if (year &&& 3) == 0 then 29 else 28)
  else if mon == 4 || mon == 6 || mon == 9 || mon == 11 then 30
  else 31

/-- Packs validated calendar time as `(1<<63)|(year<<40)|(mon<<32)|(day<<24)|(hour<<16)|(min<<8)|sec`. -/
def packRtcTime (year mon day hour min sec : UInt64) : UInt64 :=
  if year < 2020 || year > 2099 || mon < 1 || mon > 12 ||
     day < 1 || day > daysInMonth20xx year mon ||
     hour > 23 || min > 59 || sec > 59 then
    0
  else
    rtcValidBit63 ||| (year <<< 40) ||| (mon <<< 32) ||| (day <<< 24) |||
      (hour <<< 16) ||| (min <<< 8) ||| sec

@[inline]
private def decRtcField (isBcd : Bool) (v : UInt64) : UInt64 :=
  if isBcd then bcdByteToBin v else v

/-- Decodes raw `S2MPG14` RTC registers (`CTRL`, `SEC`, `MIN`, `HOUR`, `DAY`, `MON`, `YEAR`)
    supporting both binary (AOSP `rtc-s2mpg14.c` default) and BCD modes, and 24h/12h hour formats. -/
def decodeS2mpg14Rtc (ctrl rawSec rawMin rawHour rawDay rawMon rawYear : UInt64) : UInt64 :=
  let isBcd := (ctrl &&& s2mpg14RtcBcdEnBit) != 0
  let is24h := (ctrl &&& s2mpg14RtcModel24) != 0
  let sec  := decRtcField isBcd (rawSec &&& 0x7F)
  let min  := decRtcField isBcd (rawMin &&& 0x7F)
  let hour :=
    if is24h then decRtcField isBcd (rawHour &&& 0x3F)
    else
      let h12 := decRtcField isBcd (rawHour &&& 0x1F)
      let isPm := (rawHour &&& s2mpg14RtcHourPmBit) != 0
      if h12 >= 1 && h12 <= 12 then
        if isPm then (if h12 == 12 then 12 else h12 + 12)
        else (if h12 == 12 then 0 else h12)
      else 0xFF
  let day  := decRtcField isBcd (rawDay &&& 0x3F)
  let mon  := decRtcField isBcd (rawMon &&& 0x1F)
  let yOff := decRtcField isBcd (rawYear &&& 0x7F)
  if sec == 0xFF || min == 0xFF || hour == 0xFF || day == 0xFF || mon == 0xFF || yOff == 0xFF then
    0
  else
    packRtcTime (2000 + yOff) mon day hour min sec

private def rtcReadRegOnce (reg : UInt64) : BaseIO UInt64 :=
  acpmMfdRead s2mpg14SpeedyCh s2mpg14TypeRtc reg

/-- Strictly read-only `S2MPG14` PMIC RTC read (`ch=0, slaveType=0x02`, ZERO writes to PMIC RTC).
    Returns `0` on QEMU, ACPM error, torn read after 1 retry, or unset/invalid date. -/
private partial def rtcReadAttempt (retriesLeft : UInt32) : BaseIO UInt64 := do
  let rCtrl ← rtcReadRegOnce s2mpg14RtcCtrl
  if (rCtrl >>> 32) != 1 then return 0
  let rSec1 ← rtcReadRegOnce s2mpg14RtcSec
  if (rSec1 >>> 32) != 1 then return 0
  let rMin  ← rtcReadRegOnce s2mpg14RtcMin
  if (rMin >>> 32) != 1 then return 0
  let rHour ← rtcReadRegOnce s2mpg14RtcHour
  if (rHour >>> 32) != 1 then return 0
  let rDay  ← rtcReadRegOnce s2mpg14RtcDay
  if (rDay >>> 32) != 1 then return 0
  let rMon  ← rtcReadRegOnce s2mpg14RtcMon
  if (rMon >>> 32) != 1 then return 0
  let rYear ← rtcReadRegOnce s2mpg14RtcYear
  if (rYear >>> 32) != 1 then return 0
  let rSec2 ← rtcReadRegOnce s2mpg14RtcSec
  if (rSec2 >>> 32) != 1 then return 0
  if (rSec1 &&& 0x7F) != (rSec2 &&& 0x7F) then
    if retriesLeft == 0 then return 0
    else rtcReadAttempt (retriesLeft - 1)
  else
    return decodeS2mpg14Rtc
      (rCtrl &&& 0xFF) (rSec1 &&& 0xFF) (rMin &&& 0xFF) (rHour &&& 0xFF)
      (rDay &&& 0xFF)  (rMon &&& 0xFF)  (rYear &&& 0xFF)

@[export silo_acpm_rtc_read]
def acpmRtcRead : BaseIO UInt64 :=
  rtcReadAttempt 1

theorem s2mpg14_rtc_cmd0_verified :
    packMfdCmd0 0 s2mpg14SpeedyCh s2mpg14TypeRtc s2mpg14RtcCtrl = 0x00000200 ∧
    packMfdCmd0 0 s2mpg14SpeedyCh s2mpg14TypeRtc s2mpg14RtcSec  = 0x00000206 ∧
    packMfdCmd0 0 s2mpg14SpeedyCh s2mpg14TypeRtc s2mpg14RtcYear = 0x0000020C := by
  decide

theorem s2mpg14_rtc_decode_and_bounds_verified :
    -- Binary 24h: 2026-12-14 13:15:42
    decodeS2mpg14Rtc 0x02 42 15 13 14 12 26 =
      (rtcValidBit63 ||| ((2026 : UInt64) <<< 40) ||| ((12 : UInt64) <<< 32) ||| ((14 : UInt64) <<< 24) |||
       ((13 : UInt64) <<< 16) ||| ((15 : UInt64) <<< 8) ||| (42 : UInt64)) ∧
    -- BCD 24h: exact same packed result
    decodeS2mpg14Rtc 0x03 0x42 0x15 0x13 0x14 0x12 0x26 =
      decodeS2mpg14Rtc 0x02 42 15 13 14 12 26 ∧
    -- 12h AM/PM edge cases (12 AM -> 0, 12 PM -> 12, 1 PM -> 13)
    decodeS2mpg14Rtc 0x00 0 0 12 14 12 26 =
      (rtcValidBit63 ||| ((2026 : UInt64) <<< 40) ||| ((12 : UInt64) <<< 32) ||| ((14 : UInt64) <<< 24)) ∧
    decodeS2mpg14Rtc 0x00 0 0 (0x40 ||| 12) 14 12 26 =
      (rtcValidBit63 ||| ((2026 : UInt64) <<< 40) ||| ((12 : UInt64) <<< 32) ||| ((14 : UInt64) <<< 24) ||| ((12 : UInt64) <<< 16)) ∧
    decodeS2mpg14Rtc 0x00 0 0 (0x40 ||| 1) 14 12 26 =
      (rtcValidBit63 ||| ((2026 : UInt64) <<< 40) ||| ((12 : UInt64) <<< 32) ||| ((14 : UInt64) <<< 24) ||| ((13 : UInt64) <<< 16)) ∧
    -- Leap year (2024-02-29 valid, 2025-02-29 rejected)
    (decodeS2mpg14Rtc 0x02 0 0 0 29 2 24 >>> 63) = 1 ∧
    decodeS2mpg14Rtc 0x02 0 0 0 29 2 25 = 0 ∧
    -- Unset epoch-2000 & invalid ranges rejected strictly to 0
    decodeS2mpg14Rtc 0x02 0 0 0 1 1 0 = 0 ∧
    decodeS2mpg14Rtc 0x02 0 0 0 14 0 26 = 0 ∧
    decodeS2mpg14Rtc 0x02 0 0 0 14 13 26 = 0 ∧
    decodeS2mpg14Rtc 0x02 0 0 0 32 1 26 = 0 ∧
    decodeS2mpg14Rtc 0x02 0 0 24 14 12 26 = 0 ∧
    decodeS2mpg14Rtc 0x02 0 60 12 14 12 26 = 0 ∧
    decodeS2mpg14Rtc 0x02 60 0 12 14 12 26 = 0 ∧
    -- Invalid BCD nibble rejected to 0
    decodeS2mpg14Rtc 0x03 0x1A 0 12 14 12 26 = 0 := by
  decide

/-! ## 6. `CMU_HSI0` Clock Ungate, `SYSREG_HSI0` USI2 Mux & `TS1_RESET_L` Helpers -/

private partial def waitCmuNotBusy (regAddr : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let v ← hwRead32 regAddr
  -- Bit 16 is BUSY on Exynos CMU mux/div registers (`cmucal-sfr.c:4658,5360`).
  if (v &&& 0x00010000) == 0 then return ()
  else waitCmuNotBusy regAddr (fuel - 1)

/-- Ungates an Exynos `CMU_HSI0` clock gate register (`cal-if/ra.c:412-436`):
    sets `CG_VAL` (bit 21 = 1) for manual mode and clears `ENABLE_AUTOMATIC_CLKGATING` (bit 28 = 0)
    so the clock passes unconditionally regardless of `MANUAL` (bit 20). -/
private def cmuUngate (regAddr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 regAddr
  hwWrite32 regAddr ((v &&& 0xEFFFFFFF) ||| 0x00200000)

/-- Ungates `CMU_HSI0` (`0x11000000`) clocks for `spi_20` (`USI2_HSI0`) and routes `MUX_CLK_HSI0_USI2`
    to `OSCCLK_HSI0` (24.576 MHz, `SELECT = 1`, `DIVRATIO = 0` -> 6.144 MHz SCLK, independent of `CMU_TOP`). -/
@[export silo_acpm_enable_hsi0_usi2_clks]
def enableHsi0Usi2Clks : BaseIO Unit := do
  -- 1. Select OSCCLK_HSI0 (24.576 MHz, always active) on MUX_CLK_HSI0_USI2 (`0x1100101C`).
  let mux0 ← hwRead32 cmuHsi0MuxUsi2
  hwWrite32 cmuHsi0MuxUsi2 ((mux0 &&& 0xEFFFFFFE) ||| 0x00000001)
  waitCmuNotBusy cmuHsi0MuxUsi2 10000
  -- 2. Ungate intermediate mux->div gate (`GATE_CLK_HSI0_USI2`, `0x11002120`).
  cmuUngate cmuHsi0GatUsi2
  -- 3. Set DIV_CLK_HSI0_USI2 (`0x1100181C`) DIVRATIO[3:0] = 0 (/1 -> 24.576 MHz IPCLK -> 6.144 MHz SCLK).
  let div0 ← hwRead32 cmuHsi0DivUsi2
  hwWrite32 cmuHsi0DivUsi2 (div0 &&& 0xEFFFFFF0)
  waitCmuNotBusy cmuHsi0DivUsi2 10000
  -- 4. Ungate RSTNSYNC, IPCLK, and PCLK gates for USI2_HSI0.
  cmuUngate cmuHsi0GatRstUsi2
  cmuUngate cmuHsi0GatIpclkUsi2
  cmuUngate cmuHsi0GatPclkUsi2
  -- 5. Keep USI2_HSI0 Q-channel clock requested (`ENABLE[0]=0, CLOCK_REQ[1]=1`, `ra.c:513-530`).
  let qch0 ← hwRead32 cmuHsi0QchUsi2
  hwWrite32 cmuHsi0QchUsi2 ((qch0 &&& 0xFFFFFFFC) ||| 0x00000002)

/-- Glitch-free `SYSREG_HSI0 + 0x101C` (`USI2_HSI0`) SPI mux selection (`spi-s3c64xx.c:1970-1976`). -/
private def configureUsi2SpiMux : BaseIO Unit := do
  let cur ← hwRead32 sysregHsi0Usi2
  let base := cur &&& 0xFFFFFFF8
  hwWrite32 sysregHsi0Usi2 (base ||| 0x4) -- USI_I2C_SW_CONF while releasing USI_RESET
  hwWrite32 spi20UsiCon 0                -- clear active-high USI_RESET
  hwWrite32 sysregHsi0Usi2 (base ||| 0x2) -- USI_SPI_SW_CONF

private def tsResetAssertLow : BaseIO Unit := do
  let con ← hwRead32 gpioGpp1Con
  -- Set GPP1[1] (bits [7:4]) to 0x1 (output).
  hwWrite32 gpioGpp1Con ((con &&& 0xFFFFFF0F) ||| 0x00000010)
  let dat ← hwRead32 gpioGpp1Dat
  hwWrite32 gpioGpp1Dat (dat &&& 0xFFFFFFFD) -- drive TS1_RESET_L low

private def tsResetReleaseHigh : BaseIO Unit := do
  let dat ← hwRead32 gpioGpp1Dat
  hwWrite32 gpioGpp1Dat (dat ||| 0x00000002) -- drive TS1_RESET_L high

/-! ## 7. Complete Touch Power-On & Bus Bring-Up (`silo_acpm_power_on_touch`) -/

/-- Powers on the Synaptics S3908 (`S3908TG`) touchscreen on Google Pixel 9 Pro XL (`komodo`):
    1. Holds `TS1_RESET_L` (`GPP1[1]`) low during rail ramp.
    2. Sets `S2MPG14` `LDO4M` (`0x2E`, AVDD) to 3.3 V (`vsel = 0x3C`) and enables (`BIT(7) = 0x80`).
    3. Sets `S2MPG14` `LDO25M` (`0x43`, DVDD) to 1.8 V (`vsel = 0x2C`) and enables (`BIT(7) = 0x80`).
    4. Reads back `LDO4M_CTRL` and `LDO25M_CTRL` via ACPM to confirm both latched.
    5. Ungates `CMU_HSI0` `USI2_HSI0` clocks (`OSCCLK_HSI0` 24.576 MHz -> 6.144 MHz SCLK).
    6. Configures `SYSREG_HSI0 + 0x101C` (`0x1102101C`) to `USI_SPI_SW_CONF (0x2)`.
    7. Holds `TS1_RESET_L` low >= 2 ms, releases high, and waits >= 50 ms for S3908 flash boot.

    Returns:
    - On success: `((ldo25_val &&& 0xFF) <<< 16) ||| (ldo4_val &&& 0xFF)` (expected `0x00AC00BC`).
    - On failure: `0xDEAD0000_00000000 ||| (stage <<< 16) ||| detail`. -/
@[export silo_acpm_power_on_touch]
def acpmPowerOnTouch : BaseIO UInt64 := do
  -- 1. Hold TS1_RESET_L low cleanly before powering analog/digital rails.
  tsResetAssertLow

  -- 2. Enable AVDD first (`S2MPG14 LDO4M`, 3.3 V) per `syna_spi_enable_regulator()`.
  let e1 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl s2mpg14L4mVsel3v3 s2mpg14VselMask
  if e1 != 0 then
    return errTag ||| 0x00110000 ||| (e1 &&& 0xFFFF)
  let e2 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl s2mpg14EnableMask s2mpg14EnableMask
  if e2 != 0 then
    return errTag ||| 0x00120000 ||| (e2 &&& 0xFFFF)
  mboxSpinDelay 40000 -- >= 2 ms AVDD ramp & settle

  -- 3. Enable DVDD second (`S2MPG14 LDO25M`, 1.8 V) per `syna_spi_enable_regulator()`.
  let e3 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl s2mpg14L25mVsel1v8 s2mpg14VselMask
  if e3 != 0 then
    return errTag ||| 0x00130000 ||| (e3 &&& 0xFFFF)
  let e4 ← acpmMfdUpdate s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl s2mpg14EnableMask s2mpg14EnableMask
  if e4 != 0 then
    return errTag ||| 0x00140000 ||| (e4 &&& 0xFFFF)
  mboxSpinDelay 40000 -- >= 2 ms DVDD ramp & settle

  -- 4. Read back both LDO control registers to confirm enabled state (`0xBC` and `0xAC`).
  let r4 ← acpmMfdRead s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL4mCtrl
  if (r4 >>> 32) != 1 then
    return errTag ||| 0x00150000 ||| (r4 &&& 0xFFFF)
  let r25 ← acpmMfdRead s2mpg14SpeedyCh s2mpg14TypePm s2mpg14RegL25mCtrl
  if (r25 >>> 32) != 1 then
    return errTag ||| 0x00160000 ||| (r25 &&& 0xFFFF)

  -- 5. Ungate CMU_HSI0 clocks for USI2_HSI0 (`spi_20`).
  enableHsi0Usi2Clks

  -- 6. Select SPI mode on SYSREG_HSI0 + 0x101C (`0x1102101C = 2`) and release USI_RESET.
  configureUsi2SpiMux

  -- 7. Release TS1_RESET_L high and wait >= 60 ms (`synaptics,reset-delay-ms = <50>`).
  delayMs 5
  tsResetReleaseHigh
  delayMs 60

  let ldo4Val  := r4 &&& 0xFF
  let ldo25Val := r25 &&& 0xFF
  return (ldo25Val <<< 16) ||| ldo4Val

end SiloAcpm
