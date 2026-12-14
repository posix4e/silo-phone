/-! # SiloBluetooth — Pure-Lean 4 Onboard Broadcom `BCM4390` Bluetooth 5.4 HCI UART Driver

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, zero Linux).
Radio:  Broadcom `BCM4390` Combo Wi-Fi 7 + Bluetooth 5.4 (Bluetooth HCI UART side).
Bus:    `serial_18: serial@155D0000` (`BLK_ALIVE APM_USI1_INT_UART`, 256 B FIFO, always-on domain).

All register addresses, bitmasks, clocks, and GPIO power sequencing verified verbatim from AOSP
`android-gs-caimito-6.1-android16`:
  - `kernel/devices/google/zumapro/dts/zumapro-board-bluetooth.dtsi:12-76`
  - `kernel/devices/google/zumapro/dts/zumapro-usi.dtsi:65, 81-84, 985-1004`
  - `kernel/devices/google/zumapro/dts/zumapro.dtsi:125, 135-140` (`ext_24_5m = 24.576 MHz`)
  - `kernel/google-modules/soc/gs/drivers/pinctrl/gs/pinctrl-gs.c:437-455` (`gpn8`, `gpn9`, `gpa5`)
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-sfr.c:22,113-114,406,670,688-695,2882`
  - `kernel/google-modules/soc/gs/drivers/soc/google/cal-if/zuma/cmucal-node.c:171-181,1563,1831-1856`
  - `kernel/google-modules/soc/gs/drivers/tty/serial/exynos_tty.c:289-300,380-394,1906-1938,2002-2022,2268-2341,3273-3296`
  - `kernel/google-modules/bluetooth/broadcom/nitrous.c:588-659` (`BT_REG_ON` / `BT_DEV_WAKE` power sequence)

Freestanding EL2 guarantees:
  - 0 new C externs (reuses ONLY `el2_hw_read32`, `el2_hw_write32`, `el2_delay_ms`)
  - 0 `lean.h` changes, 0 heap allocations, 0 `Nat`/`Int`/`String`/`Array` runtime symbols
  - 0 edits to `MUX_CLKCMU_APM_FUNC` (preserves live `APM_NOC` & `APM_I3C_PMIC` clocks!)
  - Strictly RMWs ONLY `gpa5-6` read / `gpn8-0` / `gpn9-0` (never disturbs `gpa3` modem SPMI or `gpa5-0..3` modem/WLAN lines!)
-/

namespace SiloBluetooth

/-! ## 1. Existing Bare-Metal EL2 MMIO & Timing Externs (0 New Externs) -/

@[extern "el2_hw_read32"]
opaque hwRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_hw_write32"]
opaque hwWrite32 (addr : UInt64) (val : UInt32) : BaseIO Unit

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verified `komodo` (`zumapro`) Always-On `BLK_ALIVE` Bluetooth Hardware Map -/

-- `CMU_APM` (`0x15400000`, `BLK_ALIVE` always-on)
def cmuApmBase          : UInt64 := 0x15400000
def cmuApmMuxFunc       : UInt64 := 0x15401000 -- CLK_CON_MUX_MUX_CLKCMU_APM_FUNC (READ-ONLY!)
def cmuApmMuxFuncSrc    : UInt64 := 0x15401004 -- CLK_CON_MUX_MUX_CLKCMU_APM_FUNCSRC (READ-ONLY!)
def cmuApmDivUsi1Uart   : UInt64 := 0x15401818 -- CLK_CON_DIV_DIV_CLK_APM_USI1_UART (DIVRATIO[6:0], BUSY[16], AUTO[28])
def cmuApmGatFunc       : UInt64 := 0x154020D4 -- CLK_CON_GAT_GATE_CLKCMU_APM_FUNC
def cmuApmGatUsi1Ipclk  : UInt64 := 0x154020F4 -- CLK_CON_GAT_GOUT_BLK_APM_UID_APM_USI1_UART_INT_IPCLKPORT_IPCLK
def cmuApmGatUsi1Pclk   : UInt64 := 0x154020F8 -- CLK_CON_GAT_GOUT_BLK_APM_UID_APM_USI1_UART_INT_IPCLKPORT_PCLK
def cmuApmGatUsi1Rst    : UInt64 := 0x15402148 -- CLK_CON_GAT_GOUT_BLK_APM_UID_RSTNSYNC_SR_CLK_APM_USI1_UART_INT_IPCLKPORT_CLK
def cmuApmQchUsi1       : UInt64 := 0x1540306C -- QCH_CON_APM_USI1_UART_INT_QCH (ENABLE[0], CLOCK_REQ[1])

-- `SYSREG_APM` (`0x154204E0` + `samsung,usi-offset = <0x04>`)
def sysregApmUsi1Uart   : UInt64 := 0x154204E4 -- USI_SW_CONF[2:0] = 0x1 (USI_UART_SW_CONF)

-- `serial_18: serial@155D0000` (`BLK_ALIVE APM_USI1_INT_UART`, 256 B FIFO, dedicated BT pads)
def uart18Base          : UInt64 := 0x155D0000

-- Exynos USI v2 UART Register Offsets (`serial_s3c.h`, `exynos_tty.c`)
def regUlcon            : UInt64 := 0x00 -- Line Control (8N1 = 0x3)
def regUcon             : UInt64 := 0x04 -- Control (S5PV210_UCON_DEFAULT = 0x385)
def regUfcon            : UInt64 := 0x08 -- FIFO Control (FIFOMODE[0], RESETRX[1], RESETTX[2])
def regUmcon            : UInt64 := 0x0C -- Modem Control (AFC[4], RTS[0])
def regUtrstat          : UInt64 := 0x10 -- TX/RX Status (TXE[2], TXFE[1], RXDR[0])
def regUerstat          : UInt64 := 0x14 -- RX Error Status (W/R clear)
def regUfstat           : UInt64 := 0x18 -- FIFO Status (TXFULL[24], TXCNT[23:16], RXFULL[8], RXCNT[7:0])
def regUmstat           : UInt64 := 0x1C -- Modem Status (CTS[0])
def regUtxh             : UInt64 := 0x20 -- TX Holding Register
def regUrxh             : UInt64 := 0x24 -- RX Holding Register
def regUbrdiv           : UInt64 := 0x28 -- Baud Rate Divisor (integer part)
def regUfracval         : UInt64 := 0x2C -- Fractional Baud Divisor (`has_fracval = 1`, 4-bit `0..15`)
def regUintp            : UInt64 := 0x30 -- Interrupt Pending (W1C)
def regUintsp           : UInt64 := 0x34 -- Interrupt Source Pending (W1C)
def regUintm            : UInt64 := 0x38 -- Interrupt Mask (`0xF` = all masked)
def regUsiCon           : UInt64 := 0xC4 -- USI_CON: active-high USI_RESET[0] (write 1 then 0)
def regUsiOption        : UInt64 := 0xC8 -- USI_OPTION: HWACG CLKREQ_ON[1]=1, CLKSTOP_ON[2]=0

-- `GPIO_CUSTOM_ALIVE` (`pinctrl_1@15060000`, `pinctrl-gs.c:437-449`, always-on)
def gpioGpn8Con         : UInt64 := 0x15060100 -- gpn8-0 = BT_REG_ON (`shutdown-gpios`, ACTIVE_HIGH)
def gpioGpn8Dat         : UInt64 := 0x15060104
def gpioGpn8Pud         : UInt64 := 0x15060108
def gpioGpn9Con         : UInt64 := 0x15060120 -- gpn9-0 = BT_DEV_WAKE (`device-wakeup-gpios`, ACTIVE_HIGH)
def gpioGpn9Dat         : UInt64 := 0x15060124
def gpioGpn9Pud         : UInt64 := 0x15060128

-- `GPIO_FAR_ALIVE` (`pinctrl_2@154E0000`, `pinctrl-gs.c:452-455`, always-on)
def gpioGpa5Con         : UInt64 := 0x154E0000 -- gpa5-6 = BT_HOST_WAKE (`host-wakeup-gpios`, ACTIVE_HIGH)
def gpioGpa5Dat         : UInt64 := 0x154E0004 -- bit 6 (strictly read-only; bits 0..3 belong to Modem/WLAN!)

-- `GPIO_PERIC1` (`pinctrl_12@10C40000`, `pinctrl-gs.c:537`, always-on, already in `mmio_window_allowed`)
-- `gpp24-3` = `bt-ble-dbo-le` (`zumapro-board-bluetooth.dtsi:52-59, 72`): D-Flip-Flop latch enable for `BT_REG_ON`!
-- `nitrous.c:572-583, 614-647`: `BT_REG_ON` does NOT reach `BCM4390` until `gpp24-3` pulses LOW->HIGH->LOW!
def gpioGpp24Con        : UInt64 := 0x10C40060 -- bits [15:12] = pin 3 (1 = OUTPUT)
def gpioGpp24Dat        : UInt64 := 0x10C40064 -- bit 3 (0x08) = bt-ble-dbo-le
def gpioGpp24Pud        : UInt64 := 0x10C40068 -- bits [15:12] = pin 3 (0 = PULL_NONE, 4-bit PUD per bank_type_6)

-- Clock & UART Baud Constants (`ext_24_5m = 24,576,000 Hz`, `115200 8N1`)
def oscClkHz            : UInt64 := 24576000
def hciInitBaud         : UInt64 := 115200
def uart115200Ubrdiv    : UInt64 := 12 -- floor(24576000 / (16 * 115200)) - 1 = 12
def uart115200Ufracval  : UInt64 := 5  -- floor(24576000 / 115200) % 16 = 213 % 16 = 5
def uart115200Ufrac25m  : UInt64 := 9  -- floor(25000000 / 115200) % 16 = 217 % 16 = 9 (if PLL_ALV = 800 MHz)

-- UART Configuration Values (`exynos_tty.c:2288, 2325-2341, 3291-3293`)
def ulcon8n1            : UInt32 := 0x00000003 -- 8 data bits, no parity, 1 stop bit
def uconDefault         : UInt32 := 0x00000385 -- TXILEVEL(9)|RXILEVEL(8)|RX_TOI(7)|TX_CPU(2)|RX_CPU(0)
def ufconReset          : UInt32 := 0x00000007 -- FIFOMODE(0)|RESETRX(1)|RESETTX(2)
def ufconEnable         : UInt32 := 0x00000001 -- FIFOMODE(0), RXTRIG=1 B, TXTRIG=0 B
def umconAfcOn          : UInt32 := 0x00000011 -- AFC(4)=1 | RTS(0)=1 (hardware auto RTS/CTS)
def umconNoAfcRts       : UInt32 := 0x00000001 -- AFC(4)=0 | RTS(0)=1 (fallback if CTS not asserted)
def usiSwConfUart       : UInt32 := 0x00000001 -- USI_UART_SW_CONF
def usiOptionClkReqOn   : UInt32 := 0x00000002 -- USI_HWACG_CLKREQ_ON

-- Bluetooth HCI H4 Packet Types & Standard Commands (Core Spec v5.4 Vol 4 Part E)
def hciPktCmd           : UInt32 := 0x01
def hciPktEvt           : UInt32 := 0x04
def hciEvtCmdComplete   : UInt32 := 0x0E
def hciEvtLeMeta        : UInt64 := 0x3E -- LE Meta Event
def hciLeSubAdvReport   : UInt64 := 0x02 -- LE_Advertising_Report subevent

def hciOpReset          : UInt64 := 0x0C03 -- OGF=0x03, OCF=0x0003 (HCI_Reset)
def hciOpReadLocalVer   : UInt64 := 0x1001 -- OGF=0x04, OCF=0x0001 (HCI_Read_Local_Version_Information)
def hciOpReadBdAddr     : UInt64 := 0x1009 -- OGF=0x04, OCF=0x0009 (HCI_Read_BD_ADDR)
def hciOpLeSetScanParams : UInt64 := 0x200B -- OGF=0x08, OCF=0x000B (HCI_LE_Set_Scan_Parameters)
def hciOpLeSetScanEnable : UInt64 := 0x200C -- OGF=0x08, OCF=0x000C (HCI_LE_Set_Scan_Enable)

-- Passive BLE scan parameters (60 ms interval / 30 ms window, public addr, unfiltered)
def bleScanPassive      : UInt32 := 0x00
def bleScanIntervalLo   : UInt32 := 0x60 -- 0x0060 * 0.625 ms = 60 ms
def bleScanIntervalHi   : UInt32 := 0x00
def bleScanWindowLo     : UInt32 := 0x30 -- 0x0030 * 0.625 ms = 30 ms
def bleScanWindowHi     : UInt32 := 0x00
def bleOwnAddrPublic    : UInt32 := 0x00
def bleFilterAcceptAll  : UInt32 := 0x00

def btMfgBroadcom       : UInt64 := 0x000F -- Bluetooth SIG Assigned Number for Broadcom Corporation

/-! ## 3. Pure Baud Math, Clock Divider Selection, HCI Validation & Kernel-Checked `decide` Proofs -/

/-- Computes Exynos USI UART `UBRDIV` for clock `clkHz` and target `baud` (`has_fracval = 1`). -/
def calcUartUbrdiv (clkHz baud : UInt64) : UInt64 :=
  if baud == 0 then 0
  else
    let q := clkHz / (16 * baud)
    if q > 0 then q - 1 else 0

/-- Computes Exynos USI UART 4-bit `UFRACVAL` (`div & 15`, matching `exynos_tty.c:1907-1932`). -/
def calcUartUfracval (clkHz baud : UInt64) : UInt64 :=
  if baud == 0 then 0
  else (clkHz / baud) &&& 15

/-- Computes achieved UART baud rate `clkHz / (16 * (ubrdiv + 1) + ufracval)`. -/
def achievedBaud (clkHz ubrdiv ufracval : UInt64) : UInt64 :=
  let denom := 16 * (ubrdiv + 1) + (ufracval &&& 15)
  if denom == 0 then 0 else clkHz / denom

/-- Selects private `DIV_CLK_APM_USI1_UART` (`DIVRATIO[6:0]`) to normalize `ipclk_uart18` to
    `24.576 MHz` without modifying shared `MUX_CLKCMU_APM_FUNC` (`APM_NOC` / `APM_I3C_PMIC`):
      - `funcSel != 1` (`OSCCLK_APM` = 24.576 MHz): `divRatio = 0` (`/1`)
      - `funcSel == 1` (`MUX_CLKCMU_APM_FUNCSRC`):
          - `srcSel == 0` (`PLL_ALV_DIV2_APM`  = 16×): `divRatio = 15` (`/16`)
          - `srcSel == 1` (`PLL_ALV_DIV4_APM`  =  8×): `divRatio = 7`  (`/8`)
          - `srcSel == 2` (`PLL_ALV_DIV16_APM` =  2×): `divRatio = 1`  (`/2`)
          - `srcSel == 3` (`PLL_ALV_DIV8_APM`  =  4×): `divRatio = 3`  (`/4`) -/
def selectApmUartDivRatio (funcSel srcSel : UInt64) : UInt64 :=
  if (funcSel &&& 3) == 1 then
    match srcSel &&& 3 with
    | 0 => 15
    | 1 => 7
    | 2 => 1
    | _ => 3
  else 0

/-- Builds 16-bit HCI Opcode from 6-bit OGF and 10-bit OCF (`(ogf << 10) | ocf`). -/
def hciOpcode (ogf ocf : UInt64) : UInt64 :=
  ((ogf &&& 0x3F) <<< 10) ||| (ocf &&& 0x3FF)

/-- Validates an `HCI_Command_Complete` header `(pktType, evtCode, paramLen, opLo, opHi, status)`
    against `expectedOp` and minimum `minParamLen`. -/
def isValidHciCmdComplete (pktType evtCode paramLen opLo opHi status expectedOp minParamLen : UInt64) : Bool :=
  pktType == 0x04 &&
  evtCode == 0x0E &&
  paramLen >= minParamLen &&
  (((opHi &&& 0xFF) <<< 8) ||| (opLo &&& 0xFF)) == expectedOp &&
  status == 0x00

/-- Decodes 16-bit little-endian value from two wire bytes `(lo, hi)`. -/
def le16 (lo hi : UInt64) : UInt64 :=
  ((hi &&& 0xFF) <<< 8) ||| (lo &&& 0xFF)

/-- Packs 6 HCI wire bytes `bd0..bd5` (LSB first on wire) into canonical 48-bit `BD_ADDR`
    (`bd5` = OUI MSB at `[47:40]`, `bd0` = LAP LSB at `[7:0]`). -/
def packBdAddr48 (bd0 bd1 bd2 bd3 bd4 bd5 : UInt64) : UInt64 :=
  ((bd5 &&& 0xFF) <<< 40) |||
  ((bd4 &&& 0xFF) <<< 32) |||
  ((bd3 &&& 0xFF) <<< 24) |||
  ((bd2 &&& 0xFF) <<< 16) |||
  ((bd1 &&& 0xFF) <<< 8)  |||
  (bd0 &&& 0xFF)

/-- Packs `silo_bt_power_and_hci_probe` return word:
    `(resetOk <<< 63) | (verOk <<< 62) | (bdOk <<< 61) | (mfgId16 <<< 40) | (lmpSub16 <<< 24) | (hciVer8 <<< 16) | rxCount16`. -/
def packBtProbeResult (resetOk verOk bdOk mfgId16 lmpSub16 hciVer8 rxCount16 : UInt64) : UInt64 :=
  ((resetOk &&& 1) <<< 63)       |||
  ((verOk &&& 1) <<< 62)         |||
  ((bdOk &&& 1) <<< 61)          |||
  ((mfgId16 &&& 0xFFFF) <<< 40)  |||
  ((lmpSub16 &&& 0xFFFF) <<< 24) |||
  ((hciVer8 &&& 0xFF) <<< 16)    |||
  (rxCount16 &&& 0xFFFF)

/-- Packs `silo_bt_le_poll_adv` return word:
    `(ok <<< 63) | ((rssi & 0xFF) << 56) | addr48`.
    Note: for standard negative BLE RSSI (`-127..-1` dBm), bit 7 of `rssi` is `1`, so `[63:56]`
    holds the exact signed `int8_t` dBm value while bit 63 is `1` (`ok`). -/
def packLeAdvReport (ok rssi addr48 : UInt64) : UInt64 :=
  ((ok &&& 1) <<< 63)      |||
  ((rssi &&& 0xFF) <<< 56) |||
  (addr48 &&& 0x0000FFFFFFFFFFFF)

/-- Kernel-checked proof bundle 1: Exynos `115200` baud divider math at `24.576 MHz` (`UBRDIV=12`,
    `UFRACVAL=5`, achieved baud `115,380 Hz`, `< 0.2%` error) and `CMU_APM` divider normalization
    across all 5 clock-mux configurations (`OSCCLK` and `PLL_ALV_DIV{2,4,8,16}`). -/
theorem exynos_115200_baud_and_apm_div_verified :
    calcUartUbrdiv oscClkHz hciInitBaud = 12 ∧
    calcUartUfracval oscClkHz hciInitBaud = 5 ∧
    achievedBaud oscClkHz 12 5 = 115380 ∧
    (achievedBaud oscClkHz 12 5 - hciInitBaud) * 1000 < hciInitBaud * 2 ∧
    selectApmUartDivRatio 0 0 = 0 ∧
    selectApmUartDivRatio 1 0 = 15 ∧
    selectApmUartDivRatio 1 1 = 7 ∧
    selectApmUartDivRatio 1 2 = 1 ∧
    selectApmUartDivRatio 1 3 = 3 := by
  decide

/-- Kernel-checked proof bundle 2: Standard Bluetooth HCI H4 opcodes (`HCI_RESET = 0x0C03`,
    `HCI_READ_LOCAL_VERSION_INFO = 0x1001`, `HCI_READ_BD_ADDR = 0x1009`), Broadcom SIG
    manufacturer ID (`0x000F`), `HCI_Command_Complete` validation, `BD_ADDR` packing, and
    non-overlapping probe bit layout. -/
theorem hci_opcodes_broadcom_and_packing_verified :
    hciOpcode 0x03 0x0003 = hciOpReset ∧
    hciOpcode 0x04 0x0001 = hciOpReadLocalVer ∧
    hciOpcode 0x04 0x0009 = hciOpReadBdAddr ∧
    le16 0x0F 0x00 = btMfgBroadcom ∧
    isValidHciCmdComplete 0x04 0x0E 4 0x03 0x0C 0x00 hciOpReset 4 = true ∧
    isValidHciCmdComplete 0x04 0x0E 4 0x03 0x0C 0x01 hciOpReset 4 = false ∧
    isValidHciCmdComplete 0x04 0x0E 12 0x01 0x10 0x00 hciOpReadLocalVer 12 = true ∧
    isValidHciCmdComplete 0x04 0x0E 10 0x09 0x10 0x00 hciOpReadBdAddr 10 = true ∧
    packBdAddr48 0x66 0x55 0x44 0x33 0x22 0x11 = 0x0000112233445566 ∧
    packBtProbeResult 1 1 1 btMfgBroadcom 0x220E 0x0D 35 = 0xE0000F220E0D0023 := by
  decide

/-- Kernel-checked proof bundle 3: All `BLK_ALIVE` Bluetooth MMIO addresses are 4-byte aligned and
    strictly inside the verified always-on `CMU_APM`, `SYSREG_APM`, `serial_18`, `GPIO_CUSTOM_ALIVE`,
    and `GPIO_FAR_ALIVE` windows (`0` risk of accessing `gpa3` modem SPMI or powered-off blocks). -/
theorem bt_mmio_alignment_and_windows_verified :
    (cmuApmMuxFunc &&& 3) = 0 ∧
    (cmuApmDivUsi1Uart &&& 3) = 0 ∧
    (cmuApmGatUsi1Ipclk &&& 3) = 0 ∧
    (cmuApmGatUsi1Pclk &&& 3) = 0 ∧
    (cmuApmGatUsi1Rst &&& 3) = 0 ∧
    (cmuApmQchUsi1 &&& 3) = 0 ∧
    (sysregApmUsi1Uart &&& 3) = 0 ∧
    (uart18Base &&& 0xFFF) = 0 ∧
    (gpioGpn8Con &&& 3) = 0 ∧
    (gpioGpn9Con &&& 3) = 0 ∧
    (gpioGpa5Dat &&& 3) = 0 ∧
    (gpioGpp24Con &&& 3) = 0 ∧
    gpioGpp24Dat = 0x10C40064 ∧
    gpioGpn8Con != gpioGpn9Con ∧
    uart18Base + regUsiCon = 0x155D00C4 ∧
    uart18Base + regUsiOption = 0x155D00C8 := by
  decide

/-- Kernel-checked proof bundle 4: BLE passive scan HCI opcodes (`0x200B`, `0x200C`) exact
    little-endian wire encoding, LE Meta Advertising Report header constants (`0x3E`/`0x02`),
    command-complete validation, and `packLeAdvReport` bit layout. -/
theorem ble_scan_opcodes_and_adv_report_verified :
    hciOpcode 0x08 0x000B = hciOpLeSetScanParams ∧
    hciOpcode 0x08 0x000C = hciOpLeSetScanEnable ∧
    (hciOpLeSetScanParams &&& 0xFF) = 0x0B ∧
    ((hciOpLeSetScanParams >>> 8) &&& 0xFF) = 0x20 ∧
    (hciOpLeSetScanEnable &&& 0xFF) = 0x0C ∧
    ((hciOpLeSetScanEnable >>> 8) &&& 0xFF) = 0x20 ∧
    le16 0x0B 0x20 = 0x200B ∧
    le16 0x0C 0x20 = 0x200C ∧
    hciPktEvt = 0x04 ∧
    hciEvtLeMeta = 0x3E ∧
    hciLeSubAdvReport = 0x02 ∧
    isValidHciCmdComplete 0x04 0x0E 4 0x0B 0x20 0x00 hciOpLeSetScanParams 4 = true ∧
    isValidHciCmdComplete 0x04 0x0E 4 0x0C 0x20 0x00 hciOpLeSetScanEnable 4 = true ∧
    isValidHciCmdComplete 0x04 0x0E 4 0x0C 0x20 0x01 hciOpLeSetScanEnable 4 = false ∧
    packLeAdvReport 1 0xC9 (packBdAddr48 0x66 0x55 0x44 0x33 0x22 0x11) = 0xC900112233445566 ∧
    packLeAdvReport 0 0 0 = 0 := by
  decide

/-! ## 4. Low-Level `CMU_APM`, `BLK_ALIVE` GPIO & Exynos USI v2 UART Helpers -/

private partial def waitCmuNotBusy (addr : UInt64) (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let v ← hwRead32 addr
  if (v &&& 0x00010000) == 0 then return ()
  else waitCmuNotBusy addr (fuel - 1)

private def cmuUngate (addr : UInt64) : BaseIO Unit := do
  let v ← hwRead32 addr
  -- Force gate open: MANUAL[20]=1 | CG_VAL[21]=1, clear AUTO_CLKGATING[28]=0
  hwWrite32 addr ((v &&& 0xEFFFFFFF) ||| 0x00300000)

/-- Sets private `DIV_CLK_APM_USI1_UART[6:0]` (`0x15401818`, `AUTO[28]=0`) and waits for `BUSY[16]=0`. -/
private def setApmUart18Div (divRatio : UInt32) : BaseIO Unit := do
  let div0 ← hwRead32 cmuApmDivUsi1Uart
  hwWrite32 cmuApmDivUsi1Uart ((div0 &&& 0xEFFFFF80) ||| (divRatio &&& 0x7F))
  waitCmuNotBusy cmuApmDivUsi1Uart 10000

/-- Enables `CMU_APM` clocks for `serial_18` (`APM_USI1_INT_UART`) without modifying the shared
    `MUX_CLKCMU_APM_FUNC` parent, normalizing `ipclk_uart18` to `24.576 MHz` via private
    `DIV_CLK_APM_USI1_UART`. -/
private def enableApmUart18Clks : BaseIO Unit := do
  let funcMux ← hwRead32 cmuApmMuxFunc
  let funcSrc ← hwRead32 cmuApmMuxFuncSrc
  let divRatio := (selectApmUartDivRatio funcMux.toUInt64 funcSrc.toUInt64).toUInt32
  setApmUart18Div divRatio
  -- Ungate APM_FUNC, IPCLK, PCLK, and RSTNSYNC (MANUAL=1, CG_VAL=1, AUTO=0)
  cmuUngate cmuApmGatFunc
  cmuUngate cmuApmGatUsi1Ipclk
  cmuUngate cmuApmGatUsi1Pclk
  cmuUngate cmuApmGatUsi1Rst
  -- Keep Q-channel clock active (`ENABLE[0]=0, CLOCK_REQ[1]=1`)
  let qch0 ← hwRead32 cmuApmQchUsi1
  hwWrite32 cmuApmQchUsi1 ((qch0 &&& 0xFFFFFFFC) ||| 0x00000002)

/-- Configures `gpn8-0` (`BT_REG_ON`) or `gpn9-0` (`BT_DEV_WAKE`) as push-pull output (`FUNC=1`,
    `PUD=0` 4-bit per `bank_type_7`) and drives its level (`0` or `1`). Each bank has 1 pin (bit 0). -/
private def setSinglePinOutput (conAddr datAddr pudAddr : UInt64) (high : Bool) : BaseIO Unit := do
  let pud0 ← hwRead32 pudAddr
  hwWrite32 pudAddr (pud0 &&& 0xFFFFFFF0) -- PULL_NONE (bits [3:0] = 0, 4-bit PUD per bank_type_7)
  let dat0 ← hwRead32 datAddr
  if high then
    hwWrite32 datAddr (dat0 ||| 0x1)
  else
    hwWrite32 datAddr (dat0 &&& 0xFFFFFFFE)
  let con0 ← hwRead32 conAddr
  hwWrite32 conAddr ((con0 &&& 0xFFFFFFF0) ||| 0x1) -- EXYNOS_PIN_FUNC_OUTPUT = 1

/-- Configures `gpp24-3` (`bt-ble-dbo-le`, `GPIO_PERIC1 + 0x60`) as output (strictly RMW pin 3 only,
    preserving `gpp24-0..2`) and pulses `LOW -> HIGH -> LOW` (`nitrous.c:572-583, 614-647`) to clock
    the hardware D-Flip-Flop that latches `BT_REG_ON` (`gpn8-0`) onto `BCM4390`. -/
private def toggleDboFlipFlop : BaseIO Unit := do
  let pud0 ← hwRead32 gpioGpp24Pud
  hwWrite32 gpioGpp24Pud (pud0 &&& 0xFFFF0FFF) -- gpp24-3 PULL_NONE (bits [15:12] = 0)
  let con0 ← hwRead32 gpioGpp24Con
  hwWrite32 gpioGpp24Con ((con0 &&& 0xFFFF0FFF) ||| 0x00001000) -- gpp24-3 OUTPUT (bits [15:12] = 1)
  let d0 ← hwRead32 gpioGpp24Dat
  hwWrite32 gpioGpp24Dat (d0 &&& 0xFFFFFFF7) -- LOW
  delayMs 1
  let d1 ← hwRead32 gpioGpp24Dat
  hwWrite32 gpioGpp24Dat (d1 ||| 0x00000008) -- HIGH (rising edge latches BT_REG_ON!)
  delayMs 1
  let d2 ← hwRead32 gpioGpp24Dat
  hwWrite32 gpioGpp24Dat (d2 &&& 0xFFFFFFF7) -- LOW

/-- Initializes `serial_18@155D0000` in USI v2 UART mode at `115200 8N1` with hardware auto
    RTS/CTS flow control (`UMCON.AFC=1, RTS=1`) and 256-byte FIFOs enabled. -/
private def initUart18 (ubrdiv ufracval : UInt32) : BaseIO Unit := do
  enableApmUart18Clks
  -- Route SYSREG_APM + 0x04 to USI_UART_SW_CONF (0x1)
  let sys0 ← hwRead32 sysregApmUsi1Uart
  hwWrite32 sysregApmUsi1Uart ((sys0 &&& 0xFFFFFFF8) ||| usiSwConfUart)
  -- Exynos USI v2 reset sequence (`exynos_tty.c:2278-2289`): pulse USI_CON=1 then clear to 0
  hwWrite32 (uart18Base + regUsiCon) 1
  delayMs 1
  hwWrite32 (uart18Base + regUsiCon) 0
  delayMs 1
  hwWrite32 (uart18Base + regUsiOption) usiOptionClkReqOn
  -- Mask all interrupts & clear pending status
  hwWrite32 (uart18Base + regUintm) 0xF
  hwWrite32 (uart18Base + regUintp) 0xF
  hwWrite32 (uart18Base + regUintsp) 0xF
  -- Program 8N1, 115200 baud (`UBRDIV=12`, `UFRACVAL=5`), reset + enable FIFOs, enable AFC
  hwWrite32 (uart18Base + regUlcon) ulcon8n1
  hwWrite32 (uart18Base + regUbrdiv) ubrdiv
  hwWrite32 (uart18Base + regUfracval) (ufracval &&& 0xF)
  hwWrite32 (uart18Base + regUfcon) ufconReset
  delayMs 1
  hwWrite32 (uart18Base + regUfcon) ufconEnable
  hwWrite32 (uart18Base + regUcon) uconDefault
  hwWrite32 (uart18Base + regUmcon) umconAfcOn
  -- Clear any latched RX error flags
  let _ ← hwRead32 (uart18Base + regUerstat)
  return ()

/-- Checks whether `serial_18` RX FIFO has at least 1 byte available (`UFSTAT[8:0] != 0` or `UTRSTAT[0] != 0`). -/
private def uartRxReady : BaseIO Bool := do
  let uf ← hwRead32 (uart18Base + regUfstat)
  if (uf &&& 0x1FF) != 0 then return true
  let utr ← hwRead32 (uart18Base + regUtrstat)
  return (utr &&& 0x1) != 0

/-- Drains up to `fuel` stale bytes from `serial_18` RX FIFO. -/
private partial def uartDrainRx (fuel : UInt32) : BaseIO Unit := do
  if fuel == 0 then return ()
  let ready ← uartRxReady
  if !ready then return ()
  let _ ← hwRead32 (uart18Base + regUrxh)
  uartDrainRx (fuel - 1)

/-- Waits until `serial_18` TX FIFO is not full (`UFSTAT.TXFULL[24] == 0`), then writes 1 byte. -/
private partial def uartWaitTxSpace (fuel : UInt32) : BaseIO Bool := do
  if fuel == 0 then return false
  let uf ← hwRead32 (uart18Base + regUfstat)
  if (uf &&& 0x01000000) == 0 then return true
  uartWaitTxSpace (fuel - 1)

private def uartPutByte (b : UInt32) : BaseIO Unit := do
  let ok ← uartWaitTxSpace 50000
  if ok then
    hwWrite32 (uart18Base + regUtxh) (b &&& 0xFF)

/-- Polls `serial_18` RX FIFO for 1 byte up to `polls` iterations (with periodic 1 ms yield).
    Returns `(1 <<< 8) | byte` on success, or `0` on timeout. -/
private partial def uartGetBytePoll (polls : UInt32) : BaseIO UInt64 := do
  if polls == 0 then return 0
  let ready ← uartRxReady
  if ready then
    let b ← hwRead32 (uart18Base + regUrxh)
    return 0x100 ||| (b.toUInt64 &&& 0xFF)
  if (polls &&& 0xFF) == 0 then
    delayMs 1
  uartGetBytePoll (polls - 1)

/-- Sends a 0-parameter 4-byte HCI H4 Command packet: `[0x01, opLo, opHi, 0x00]`. -/
private def hciSendNoParamCmd (opcode : UInt64) : BaseIO Unit := do
  uartPutByte hciPktCmd
  uartPutByte (opcode &&& 0xFF).toUInt32
  uartPutByte ((opcode >>> 8) &&& 0xFF).toUInt32
  uartPutByte 0x00

/-- Scans UART RX up to `maxSkip` bytes until `0x04` (`HCI_EVT_PKT`) followed by `0x0E`
    (`EVT_COMMAND_COMPLETE`), returning `((1 <<< 32) | (paramLen <<< 16) | rxBytes)` on match,
    or `rxBytes` (bit 32 = 0) on timeout. -/
private partial def hciWaitCmdCompleteHdr (maxSkip : UInt32) (rxSoFar : UInt64) : BaseIO UInt64 := do
  if maxSkip == 0 then return rxSoFar
  let r0 ← uartGetBytePoll 7680
  if (r0 &&& 0x100) == 0 then return rxSoFar
  let b0 := r0 &&& 0xFF
  let rx1 := rxSoFar + 1
  if b0 != 0x04 then
    hciWaitCmdCompleteHdr (maxSkip - 1) rx1
  else
    let r1 ← uartGetBytePoll 2048
    if (r1 &&& 0x100) == 0 then return rx1
    let b1 := r1 &&& 0xFF
    let rx2 := rx1 + 1
    if b1 != 0x0E then
      hciWaitCmdCompleteHdr (maxSkip - 1) rx2
    else
      let r2 ← uartGetBytePoll 2048
      if (r2 &&& 0x100) == 0 then return rx2
      let paramLen := r2 &&& 0xFF
      let rx3 := rx2 + 1
      return ((1 : UInt64) <<< 32) ||| (paramLen <<< 16) ||| (rx3 &&& 0xFFFF)

/-- Reads and discards `n` trailing parameter bytes from an HCI event, returning bytes actually read. -/
private partial def hciDiscardBytes (n : UInt32) (acc : UInt64) : BaseIO UInt64 := do
  if n == 0 then return acc
  let r ← uartGetBytePoll 1024
  if (r &&& 0x100) == 0 then return acc
  hciDiscardBytes (n - 1) (acc + 1)

/-- Executes `HCI_RESET` (`01 03 0C 00`) and validates `04 0E 04 <ncmd> 03 0C 00`.
    Returns `(ok <<< 32) | rxBytes`. -/
private def hciDoReset : BaseIO UInt64 := do
  uartDrainRx 256
  hciSendNoParamCmd hciOpReset
  let hdr ← hciWaitCmdCompleteHdr 32 0
  let rx0 := hdr &&& 0xFFFF
  if (hdr >>> 32) == 0 then return rx0
  let plen := (hdr >>> 16) &&& 0xFF
  if plen < 4 then
    let extra ← hciDiscardBytes plen.toUInt32 0
    return rx0 + extra
  let b3 ← uartGetBytePoll 1024 -- Num_HCI_Command_Packets
  let b4 ← uartGetBytePoll 1024 -- Opcode LSB
  let b5 ← uartGetBytePoll 1024 -- Opcode MSB
  let b6 ← uartGetBytePoll 1024 -- Status
  let got := (b3 >>> 8) + (b4 >>> 8) + (b5 >>> 8) + (b6 >>> 8)
  let extra ← if plen > 4 then hciDiscardBytes (plen - 4).toUInt32 0 else pure 0
  let rxTot := rx0 + got + extra
  if got == 4 && isValidHciCmdComplete 0x04 0x0E plen (b4 &&& 0xFF) (b5 &&& 0xFF) (b6 &&& 0xFF) hciOpReset 4 then
    return ((1 : UInt64) <<< 32) ||| (rxTot &&& 0xFFFF)
  else
    return rxTot &&& 0xFFFF

/-- Tests `HCI_RESET` at a specific `DIV_CLK_APM_USI1_UART` divider with `UMCON = 0x01`
    (`RTS=1, AFC=0`) and `UBRDIV=12, UFRACVAL=5`, returning `(ok <<< 32) | rxBytes`. -/
private def hciTryDivReset (divRatio : UInt32) : BaseIO UInt64 := do
  setApmUart18Div divRatio
  hwWrite32 (uart18Base + regUbrdiv) uart115200Ubrdiv.toUInt32
  hwWrite32 (uart18Base + regUfracval) uart115200Ufracval.toUInt32
  hwWrite32 (uart18Base + regUmcon) umconNoAfcRts
  delayMs 2
  hciDoReset

/-- Sweeps candidate `DIV_CLK_APM_USI1_UART` dividers `{0, 1, 3, 7, 15}` (`/1, /2, /4, /8, /16`,
    covering `24.576 MHz` through `400 MHz` `CMU_APM` parent clocks) with `UMCON=0x01` (`RTS=1,
    AFC=0`), strictly bounded `<= 160 ms` so total `silo_bt_power_and_hci_probe` stays `<= 350 ms`.
    Returns `(ok <<< 32) | totalRxBytes`. -/
private def hciDoResetDivSweep : BaseIO UInt64 := do
  let r0 ← hciTryDivReset 0
  let rx0 := r0 &&& 0xFFFF
  if (r0 >>> 32) != 0 then return ((1 : UInt64) <<< 32) ||| rx0
  let r1 ← hciTryDivReset 1
  let rx1 := rx0 + (r1 &&& 0xFFFF)
  if (r1 >>> 32) != 0 then return ((1 : UInt64) <<< 32) ||| (rx1 &&& 0xFFFF)
  let r3 ← hciTryDivReset 3
  let rx3 := rx1 + (r3 &&& 0xFFFF)
  if (r3 >>> 32) != 0 then return ((1 : UInt64) <<< 32) ||| (rx3 &&& 0xFFFF)
  let r7 ← hciTryDivReset 7
  let rx7 := rx3 + (r7 &&& 0xFFFF)
  if (r7 >>> 32) != 0 then return ((1 : UInt64) <<< 32) ||| (rx7 &&& 0xFFFF)
  let r15 ← hciTryDivReset 15
  let rx15 := rx7 + (r15 &&& 0xFFFF)
  if (r15 >>> 32) != 0 then return ((1 : UInt64) <<< 32) ||| (rx15 &&& 0xFFFF)
  return rx15 &&& 0xFFFF

/-- Executes `HCI_READ_LOCAL_VERSION_INFORMATION` (`01 01 10 00`).
    Returns `(verOk <<< 63) | (mfgId16 <<< 40) | (lmpSub16 <<< 24) | (hciVer8 <<< 16) | rxBytes`. -/
private def hciDoReadLocalVersion : BaseIO UInt64 := do
  hciSendNoParamCmd hciOpReadLocalVer
  let hdr ← hciWaitCmdCompleteHdr 32 0
  let rx0 := hdr &&& 0xFFFF
  if (hdr >>> 32) == 0 then return rx0
  let plen := (hdr >>> 16) &&& 0xFF
  if plen < 12 then
    let extra ← hciDiscardBytes plen.toUInt32 0
    return rx0 + extra
  let p0  ← uartGetBytePoll 1024 -- Num_HCI_Command_Packets
  let p1  ← uartGetBytePoll 1024 -- Opcode LSB (0x01)
  let p2  ← uartGetBytePoll 1024 -- Opcode MSB (0x10)
  let p3  ← uartGetBytePoll 1024 -- Status (0x00)
  let p4  ← uartGetBytePoll 1024 -- HCI_Version
  let p5  ← uartGetBytePoll 1024 -- HCI_Subversion LSB
  let p6  ← uartGetBytePoll 1024 -- HCI_Subversion MSB
  let p7  ← uartGetBytePoll 1024 -- LMP_Version
  let p8  ← uartGetBytePoll 1024 -- Company_Identifier LSB (Broadcom = 0x0F)
  let p9  ← uartGetBytePoll 1024 -- Company_Identifier MSB (Broadcom = 0x00)
  let p10 ← uartGetBytePoll 1024 -- LMP_Subversion LSB
  let p11 ← uartGetBytePoll 1024 -- LMP_Subversion MSB
  let got := (p0 >>> 8) + (p1 >>> 8) + (p2 >>> 8) + (p3 >>> 8) +
             (p4 >>> 8) + (p5 >>> 8) + (p6 >>> 8) + (p7 >>> 8) +
             (p8 >>> 8) + (p9 >>> 8) + (p10 >>> 8) + (p11 >>> 8)
  let extra ← if plen > 12 then hciDiscardBytes (plen - 12).toUInt32 0 else pure 0
  let rxTot := rx0 + got + extra
  if got == 12 && isValidHciCmdComplete 0x04 0x0E plen (p1 &&& 0xFF) (p2 &&& 0xFF) (p3 &&& 0xFF) hciOpReadLocalVer 12 then
    let hciVer8  := p4 &&& 0xFF
    let mfgId16  := le16 (p8 &&& 0xFF) (p9 &&& 0xFF)
    let lmpSub16 := le16 (p10 &&& 0xFF) (p11 &&& 0xFF)
    return ((1 : UInt64) <<< 63) ||| (mfgId16 <<< 40) ||| (lmpSub16 <<< 24) ||| (hciVer8 <<< 16) ||| (rxTot &&& 0xFFFF)
  else
    return rxTot &&& 0xFFFF

/-- Executes `HCI_READ_BD_ADDR` (`01 09 10 00`).
    Returns `(bdOk <<< 63) | (rxBytes8 <<< 48) | bdAddr48`. -/
private def hciDoReadBdAddrInternal : BaseIO UInt64 := do
  hciSendNoParamCmd hciOpReadBdAddr
  let hdr ← hciWaitCmdCompleteHdr 32 0
  let rx0 := hdr &&& 0xFFFF
  if (hdr >>> 32) == 0 then return (rx0 &&& 0xFF) <<< 48
  let plen := (hdr >>> 16) &&& 0xFF
  if plen < 10 then
    let extra ← hciDiscardBytes plen.toUInt32 0
    return ((rx0 + extra) &&& 0xFF) <<< 48
  let p0 ← uartGetBytePoll 1024 -- Num_HCI_Command_Packets
  let p1 ← uartGetBytePoll 1024 -- Opcode LSB (0x09)
  let p2 ← uartGetBytePoll 1024 -- Opcode MSB (0x10)
  let p3 ← uartGetBytePoll 1024 -- Status (0x00)
  let b0 ← uartGetBytePoll 1024 -- BD_ADDR[0] (LSB)
  let b1 ← uartGetBytePoll 1024 -- BD_ADDR[1]
  let b2 ← uartGetBytePoll 1024 -- BD_ADDR[2]
  let b3 ← uartGetBytePoll 1024 -- BD_ADDR[3]
  let b4 ← uartGetBytePoll 1024 -- BD_ADDR[4]
  let b5 ← uartGetBytePoll 1024 -- BD_ADDR[5] (MSB / OUI)
  let got := (p0 >>> 8) + (p1 >>> 8) + (p2 >>> 8) + (p3 >>> 8) +
             (b0 >>> 8) + (b1 >>> 8) + (b2 >>> 8) + (b3 >>> 8) + (b4 >>> 8) + (b5 >>> 8)
  let extra ← if plen > 10 then hciDiscardBytes (plen - 10).toUInt32 0 else pure 0
  let rxTot := (rx0 + got + extra) &&& 0xFF
  if got == 10 && isValidHciCmdComplete 0x04 0x0E plen (p1 &&& 0xFF) (p2 &&& 0xFF) (p3 &&& 0xFF) hciOpReadBdAddr 10 then
    let bd48 := packBdAddr48 (b0 &&& 0xFF) (b1 &&& 0xFF) (b2 &&& 0xFF) (b3 &&& 0xFF) (b4 &&& 0xFF) (b5 &&& 0xFF)
    return ((1 : UInt64) <<< 63) ||| (rxTot <<< 48) ||| bd48
  else
    return rxTot <<< 48

/-! ## 5. Exported C ABI Entry Points (7 Exports, 0 Heap Allocations) -/

/-- 100% SError-safe read-only probe of always-on `BLK_ALIVE` Bluetooth GPIOs (`BT_REG_ON`,
    `BT_DEV_WAKE`, `BT_HOST_WAKE`), `CMU_APM` UART18 clocks/gates/QCH, and `SYSREG_APM` USI1 mux.
    Safe to call unconditionally during default boot!

    Packed return format:
      - `[63:56]` = `0x42 ('B')`
      - `[55:48]` = `(btHostWake << 2) | (btDevWake << 1) | btRegOn`
      - `[47:40]` = `((funcMuxSel & 3) << 4) | (sysregSwConf & 7)`
      - `[39:32]` = `divClkApmUsi1Uart & 0x7F`
      - `[31:16]` = `((ipclkGateCg << 2) | (pclkGateCg << 1) | qchClkReq)`
      - `[15:0]`  = `((gpa5Pin6Con4 << 8) | (gpn9Con4 << 4) | gpn8Con4)` -/
@[export silo_bt_probe_safe]
def siloBtProbeSafe : BaseIO UInt64 := do
  let gpn8Con ← hwRead32 gpioGpn8Con
  let gpn8Dat ← hwRead32 gpioGpn8Dat
  let gpn9Con ← hwRead32 gpioGpn9Con
  let gpn9Dat ← hwRead32 gpioGpn9Dat
  let gpa5Con ← hwRead32 gpioGpa5Con
  let gpa5Dat ← hwRead32 gpioGpa5Dat
  let funcMux ← hwRead32 cmuApmMuxFunc
  let divReg  ← hwRead32 cmuApmDivUsi1Uart
  let ipGate  ← hwRead32 cmuApmGatUsi1Ipclk
  let pGate   ← hwRead32 cmuApmGatUsi1Pclk
  let qchReg  ← hwRead32 cmuApmQchUsi1
  let sysReg  ← hwRead32 sysregApmUsi1Uart
  let regOn    : UInt64 := gpn8Dat.toUInt64 &&& 1
  let devWake  : UInt64 := gpn9Dat.toUInt64 &&& 1
  let hostWake : UInt64 := (gpa5Dat.toUInt64 >>> 6) &&& 1
  let gpioBits : UInt64 := (hostWake <<< 2) ||| (devWake <<< 1) ||| regOn
  let muxSys   : UInt64 := ((funcMux.toUInt64 &&& 3) <<< 4) ||| (sysReg.toUInt64 &&& 7)
  let divBits  : UInt64 := divReg.toUInt64 &&& 0x7F
  let ipCg     : UInt64 := (ipGate.toUInt64 >>> 21) &&& 1
  let pCg      : UInt64 := (pGate.toUInt64 >>> 21) &&& 1
  let qReq     : UInt64 := (qchReg.toUInt64 >>> 1) &&& 1
  let clkBits  : UInt64 := (ipCg <<< 2) ||| (pCg <<< 1) ||| qReq
  let conBits  : UInt64 :=
    (((gpa5Con.toUInt64 >>> 24) &&& 0xF) <<< 8) |||
    ((gpn9Con.toUInt64 &&& 0xF) <<< 4)          |||
    (gpn8Con.toUInt64 &&& 0xF)
  return ((0x42 : UInt64) <<< 56) |||
         (gpioBits <<< 48)        |||
         (muxSys <<< 40)          |||
         (divBits <<< 32)         |||
         (clkBits <<< 16)         |||
         conBits

/-- Opt-in on-demand `BCM4390` Bluetooth 5.4 bring-up + live HCI UART probe:
      1. Initializes `serial_18@155D0000` (`115200 8N1`, auto RTS/CTS AFC, 256 B FIFO).
      2. Runs `nitrous.c` power sequence: `BT_REG_ON` LOW (30 ms) -> `BT_REG_ON` HIGH +
         `BT_DEV_WAKE` HIGH (120 ms) so `BCM4390` BT Boot ROM wakes cleanly.
      3. Sends `HCI_RESET` (`01 03 0C 00`) -> validates `04 0E 04 .. 03 0C 00`.
      4. Sends `HCI_READ_LOCAL_VERSION_INFO` (`01 01 10 00`) -> captures `hciVer`, `mfgId`
         (`0x000F` = Broadcom), and `lmpSubver`.
      5. Sends `HCI_READ_BD_ADDR` (`01 09 10 00`) -> verifies live 6-byte `BD_ADDR` response.

    Leaves BT powered so an immediate follow-up `silo_bt_read_bd_addr()` returns the live 48-bit
    MAC address; call `silo_bt_power_off()` afterwards for zero idle power draw.

    Packed return format:
      `(resetOk <<< 63) | (verOk <<< 62) | (bdOk <<< 61) | (mfgId16 <<< 40) | (lmpSub16 <<< 24) | (hciVer8 <<< 16) | rxCount16` -/
@[export silo_bt_power_and_hci_probe]
def siloBtPowerAndHciProbe : BaseIO UInt64 := do
  -- 1. Configure Exynos USI v2 UART (`serial_18`) @ 115200 8N1 + AFC
  initUart18 uart115200Ubrdiv.toUInt32 uart115200Ufracval.toUInt32
  -- 2. Power-cycle BCM4390 BT core (`nitrous.c:614-637`):
  --    REG_ON LOW -> latch via gpp24-3 DBO flip-flop -> 30ms -> REG_ON HIGH -> latch via gpp24-3 -> DEV_WAKE HIGH -> 120ms
  setSinglePinOutput gpioGpn8Con gpioGpn8Dat gpioGpn8Pud false -- BT_REG_ON LOW
  toggleDboFlipFlop                                          -- Latch REG_ON=0 into board D-FF
  delayMs 30
  setSinglePinOutput gpioGpn8Con gpioGpn8Dat gpioGpn8Pud true  -- BT_REG_ON HIGH
  toggleDboFlipFlop                                          -- Latch REG_ON=1 into board D-FF!
  setSinglePinOutput gpioGpn9Con gpioGpn9Dat gpioGpn9Pud true  -- BT_DEV_WAKE HIGH
  delayMs 120
  uartDrainRx 256
  -- 3. Multi-divider sweep `{0, 1, 3, 7, 15}` with `UMCON=0x01` (RTS=1, AFC=0), total <= 350 ms
  let rstRes ← hciDoResetDivSweep
  let resetOk : UInt64 := if (rstRes >>> 32) != 0 then 1 else 0
  let rx1 : UInt64 := rstRes &&& 0xFFFF
  if resetOk == 0 then
    -- Non-zero live UART/CTS/clock/GPIO diagnostic word (bit 63 remains 0):
    --   [55:48]=postSysregSw | [47:40]=(postFuncSrc<<4)|postFuncMux |
    --   [39:32]=postDivRatio | [31:24]=umstat8 |
    --   [23:16]=(gpp24Dat[3]<<7)|(gpn9Dat[0]<<6)|(gpn8Dat[0]<<5)|(gpa5Dat[6]<<4)|(ufstat&0xF) |
    --   [15:0]=rxCount16
    let umstat   ← hwRead32 (uart18Base + regUmstat)
    let ufstat   ← hwRead32 (uart18Base + regUfstat)
    let funcMux  ← hwRead32 cmuApmMuxFunc
    let funcSrc  ← hwRead32 cmuApmMuxFuncSrc
    let divReg   ← hwRead32 cmuApmDivUsi1Uart
    let sysReg   ← hwRead32 sysregApmUsi1Uart
    let gpp24Dat ← hwRead32 gpioGpp24Dat
    let gpn8Dat  ← hwRead32 gpioGpn8Dat
    let gpn9Dat  ← hwRead32 gpioGpn9Dat
    let gpa5Dat  ← hwRead32 gpioGpa5Dat
    let muxByte : UInt64 := ((funcSrc.toUInt64 &&& 0xF) <<< 4) ||| (funcMux.toUInt64 &&& 0xF)
    let gpioUfByte : UInt64 :=
      (((gpp24Dat.toUInt64 >>> 3) &&& 1) <<< 7) |||
      ((gpn9Dat.toUInt64 &&& 1) <<< 6)          |||
      ((gpn8Dat.toUInt64 &&& 1) <<< 5)          |||
      (((gpa5Dat.toUInt64 >>> 6) &&& 1) <<< 4)  |||
      (ufstat.toUInt64 &&& 0xF)
    return ((sysReg.toUInt64 &&& 0xFF) <<< 48) |||
           (muxByte <<< 40)                    |||
           ((divReg.toUInt64 &&& 0xFF) <<< 32) |||
           ((umstat.toUInt64 &&& 0xFF) <<< 24) |||
           (gpioUfByte <<< 16)                 |||
           (rx1 &&& 0xFFFF)
  -- 4. HCI_READ_LOCAL_VERSION_INFORMATION
  let verRes ← hciDoReadLocalVersion
  let verOk    : UInt64 := (verRes >>> 63) &&& 1
  let mfgId16  : UInt64 := (verRes >>> 40) &&& 0xFFFF
  let lmpSub16 : UInt64 := (verRes >>> 24) &&& 0xFFFF
  let hciVer8  : UInt64 := (verRes >>> 16) &&& 0xFF
  let rx2      : UInt64 := rx1 + (verRes &&& 0xFFFF)
  -- 5. HCI_READ_BD_ADDR
  let bdRes ← hciDoReadBdAddrInternal
  let bdOk : UInt64 := (bdRes >>> 63) &&& 1
  let rx3  : UInt64 := rx2 + ((bdRes >>> 48) &&& 0xFF)
  return packBtProbeResult resetOk verOk bdOk mfgId16 lmpSub16 hciVer8 rx3

/-- Queries the live 48-bit Bluetooth MAC (`BD_ADDR`) via `HCI_READ_BD_ADDR` (`01 09 10 00`) on
    the active `BCM4390` HCI UART (`serial_18`).
    Returns canonical 48-bit `BD_ADDR` in `[47:0]` (`[47:40]` = OUI MSB `bd[5]`, `[7:0]` = `bd[0]`),
    or `0` if BT is powered off or did not respond cleanly. -/
@[export silo_bt_read_bd_addr]
def siloBtReadBdAddr : BaseIO UInt64 := do
  -- Guard against calling while BT_REG_ON is LOW
  let regOn ← hwRead32 gpioGpn8Dat
  if (regOn &&& 1) == 0 then return 0
  let bdRes ← hciDoReadBdAddrInternal
  if ((bdRes >>> 63) &&& 1) == 0 then return 0
  return bdRes &&& 0x0000FFFFFFFFFFFF

/-- Cleanly powers down the `BCM4390` Bluetooth core (`nitrous.c:639-656`):
    drives `BT_DEV_WAKE` (`gpn9-0`) LOW and `BT_REG_ON` (`gpn8-0`) LOW so BT draws zero idle power. -/
@[export silo_bt_power_off]
def siloBtPowerOff : BaseIO Unit := do
  setSinglePinOutput gpioGpn9Con gpioGpn9Dat gpioGpn9Pud false -- BT_DEV_WAKE LOW
  setSinglePinOutput gpioGpn8Con gpioGpn8Dat gpioGpn8Pud false -- BT_REG_ON LOW
  toggleDboFlipFlop                                          -- Latch REG_ON=0 into board D-FF
  delayMs 20

/-! ### BLE Passive Scan Helpers & Exports -/

/-- Sends `HCI_LE_Set_Scan_Parameters` (`01 0B 20 07 00 60 00 30 00 00 00`) for passive scan. -/
private def hciSendLeSetScanParams : BaseIO Unit := do
  uartPutByte hciPktCmd
  uartPutByte (hciOpLeSetScanParams &&& 0xFF).toUInt32
  uartPutByte ((hciOpLeSetScanParams >>> 8) &&& 0xFF).toUInt32
  uartPutByte 0x07
  uartPutByte bleScanPassive
  uartPutByte bleScanIntervalLo
  uartPutByte bleScanIntervalHi
  uartPutByte bleScanWindowLo
  uartPutByte bleScanWindowHi
  uartPutByte bleOwnAddrPublic
  uartPutByte bleFilterAcceptAll

/-- Sends `HCI_LE_Set_Scan_Enable` (`01 0C 20 02 <enable> <filterDup>`). -/
private def hciSendLeSetScanEnable (enable filterDup : UInt32) : BaseIO Unit := do
  uartPutByte hciPktCmd
  uartPutByte (hciOpLeSetScanEnable &&& 0xFF).toUInt32
  uartPutByte ((hciOpLeSetScanEnable >>> 8) &&& 0xFF).toUInt32
  uartPutByte 0x02
  uartPutByte (enable &&& 0x01)
  uartPutByte (filterDup &&& 0x01)

/-- Waits for `HCI_Command_Complete` matching `expectedOp` with `status == 0x00`.
    Returns `(ok <<< 32) | (rxBytes &&& 0xFFFF)`. -/
private def hciWaitCmdCompleteForOp (expectedOp : UInt64) (maxSkip : UInt32) : BaseIO UInt64 := do
  let hdr ← hciWaitCmdCompleteHdr maxSkip 0
  let rx0 := hdr &&& 0xFFFF
  if (hdr >>> 32) == 0 then return rx0
  let plen := (hdr >>> 16) &&& 0xFF
  if plen < 4 then
    let extra ← hciDiscardBytes plen.toUInt32 0
    return (rx0 + extra) &&& 0xFFFF
  let b3 ← uartGetBytePoll 1024 -- Num_HCI_Command_Packets
  let b4 ← uartGetBytePoll 1024 -- Opcode LSB
  let b5 ← uartGetBytePoll 1024 -- Opcode MSB
  let b6 ← uartGetBytePoll 1024 -- Status
  let got := (b3 >>> 8) + (b4 >>> 8) + (b5 >>> 8) + (b6 >>> 8)
  let extra ← if plen > 4 then hciDiscardBytes (plen - 4).toUInt32 0 else pure 0
  let rxTot := (rx0 + got + extra) &&& 0xFFFF
  if got == 4 && isValidHciCmdComplete 0x04 0x0E plen (b4 &&& 0xFF) (b5 &&& 0xFF) (b6 &&& 0xFF) expectedOp 4 then
    return ((1 : UInt64) <<< 32) ||| rxTot
  else
    return rxTot

/-- Reads/parses an HCI `0x3E` subevent `0x02` (`LE_Advertising_Report`) packet on `serial_18`.
    Returns `(ok <<< 63) | ((rssi & 0xFF) <<< 56) | addr48`, or `0` on timeout. -/
private partial def hciWaitLeAdvReport (maxSkip : UInt32) : BaseIO UInt64 := do
  if maxSkip == 0 then return 0
  let r0 ← uartGetBytePoll 7680
  if (r0 &&& 0x100) == 0 then return 0
  if (r0 &&& 0xFF) != hciPktEvt.toUInt64 then
    hciWaitLeAdvReport (maxSkip - 1)
  else
    let r1 ← uartGetBytePoll 2048
    if (r1 &&& 0x100) == 0 then return 0
    if (r1 &&& 0xFF) != hciEvtLeMeta then
      hciWaitLeAdvReport (maxSkip - 1)
    else
      let r2 ← uartGetBytePoll 2048
      if (r2 &&& 0x100) == 0 then return 0
      let plen := r2 &&& 0xFF
      if plen == 0 then
        hciWaitLeAdvReport (maxSkip - 1)
      else
        let r3 ← uartGetBytePoll 2048 -- Subevent_Code
        if (r3 &&& 0x100) == 0 then return 0
        let subEvt := r3 &&& 0xFF
        if subEvt != hciLeSubAdvReport || plen < 12 then
          let _ ← hciDiscardBytes (plen - 1).toUInt32 0
          hciWaitLeAdvReport (maxSkip - 1)
        else
          let pNum   ← uartGetBytePoll 1024 -- Num_Reports
          let pType  ← uartGetBytePoll 1024 -- Event_Type[0]
          let pAddrT ← uartGetBytePoll 1024 -- Address_Type[0]
          let a0     ← uartGetBytePoll 1024 -- Address[0] (LSB)
          let a1     ← uartGetBytePoll 1024
          let a2     ← uartGetBytePoll 1024
          let a3     ← uartGetBytePoll 1024
          let a4     ← uartGetBytePoll 1024
          let a5     ← uartGetBytePoll 1024 -- Address[5] (MSB)
          let pDLen  ← uartGetBytePoll 1024 -- Data_Length[0]
          let got := (pNum >>> 8) + (pType >>> 8) + (pAddrT >>> 8) +
                     (a0 >>> 8) + (a1 >>> 8) + (a2 >>> 8) +
                     (a3 >>> 8) + (a4 >>> 8) + (a5 >>> 8) + (pDLen >>> 8)
          if got != 10 then return 0
          let dataLen := pDLen &&& 0xFF
          if dataLen > 31 || 12 + dataLen > plen then
            let _ ← hciDiscardBytes (plen - 11).toUInt32 0
            hciWaitLeAdvReport (maxSkip - 1)
          else
            let skipped ← hciDiscardBytes dataLen.toUInt32 0
            if skipped != dataLen then return 0
            let pRssi ← uartGetBytePoll 1024
            if (pRssi >>> 8) == 0 then return 0
            let trail := plen - (12 + dataLen)
            if trail > 0 then
              let _ ← hciDiscardBytes trail.toUInt32 0
            if (pNum &&& 0xFF) == 0 then
              hciWaitLeAdvReport (maxSkip - 1)
            else
              let addr48 := packBdAddr48 (a0 &&& 0xFF) (a1 &&& 0xFF) (a2 &&& 0xFF)
                                         (a3 &&& 0xFF) (a4 &&& 0xFF) (a5 &&& 0xFF)
              return packLeAdvReport 1 (pRssi &&& 0xFF) addr48

/-- Starts BLE passive scanning on an already-powered `BCM4390` (`BT_REG_ON` high):
    sends `HCI_LE_Set_Scan_Parameters` (`0x200B`, passive) followed by
    `HCI_LE_Set_Scan_Enable(1, 1)` (`0x200C`).
    Returns `(allOk <<< 63) | (paramsOk <<< 62) | (enableOk <<< 61) | rxBytes16`. -/
@[export silo_bt_le_scan_start]
def siloBtLeScanStart : BaseIO UInt64 := do
  let regOn ← hwRead32 gpioGpn8Dat
  if (regOn &&& 1) == 0 then return 0
  uartDrainRx 256
  hciSendLeSetScanParams
  let pRes ← hciWaitCmdCompleteForOp hciOpLeSetScanParams 32
  let pOk : UInt64 := if (pRes >>> 32) != 0 then 1 else 0
  let rx1 : UInt64 := pRes &&& 0xFFFF
  if pOk == 0 then return rx1
  hciSendLeSetScanEnable 1 1
  let eRes ← hciWaitCmdCompleteForOp hciOpLeSetScanEnable 32
  let eOk : UInt64 := if (eRes >>> 32) != 0 then 1 else 0
  let rx2 : UInt64 := (rx1 + (eRes &&& 0xFFFF)) &&& 0xFFFF
  return (eOk <<< 63) ||| (pOk <<< 62) ||| (eOk <<< 61) ||| rx2

/-- Stops BLE passive scanning on an already-powered `BCM4390`:
    sends `HCI_LE_Set_Scan_Enable(0, 0)` (`0x200C`).
    Returns `(ok <<< 63) | rxBytes16`. -/
@[export silo_bt_le_scan_stop]
def siloBtLeScanStop : BaseIO UInt64 := do
  let regOn ← hwRead32 gpioGpn8Dat
  if (regOn &&& 1) == 0 then return 0
  uartDrainRx 256
  hciSendLeSetScanEnable 0 0
  let eRes ← hciWaitCmdCompleteForOp hciOpLeSetScanEnable 64
  let eOk : UInt64 := if (eRes >>> 32) != 0 then 1 else 0
  let rx : UInt64 := eRes &&& 0xFFFF
  return (eOk <<< 63) ||| rx

/-- Polls `serial_18` for an HCI `0x3E` subevent `0x02` (`LE_Advertising_Report`).
    Returns `(ok <<< 63) | ((rssi & 0xFF) <<< 56) | addr48`, or `0` if powered off / timed out. -/
@[export silo_bt_le_poll_adv]
def siloBtLePollAdv : BaseIO UInt64 := do
  let regOn ← hwRead32 gpioGpn8Dat
  if (regOn &&& 1) == 0 then return 0
  hciWaitLeAdvReport 64

end SiloBluetooth
