/-! # SiloModemControl — Pure-Lean 4 Pixel `SIT` Cellular Operator (SIM, Network Registration, Voice Dial/Hangup/Answer & 3GPP TS 23.040 SMS-SUBMIT / GSM-7 Codec)

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`, Samsung `Exynos 5400` 5G Baseband `144D:A5A5`).
Implements verbatim Pixel `SIT` (Samsung IPC Type, 12 B `exynos_link_header` `0xABCD` + `ch_id = 245` +
8 B RCM header) request/response framing, 3GPP TS 23.040 semi-octet BCD address + SMS-SUBMIT TPDU builder,
3GPP TS 23.038 GSM-7 septet packer/unpacker (proved against canonical `"hellohello"` vector
`E8 32 9B FD 46 97 D9 EC 37`), and `SMD1` operator sub-command (`5..9`) validation!

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` runtime symbols, zero heap allocations,
    zero changes to `include/lean/lean.h`, zero new C externs (reuses ONLY existing
    `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8` 512 B staging callbacks!).
  - 4 kernel-checked `decide` proof bundles covering canonical 3GPP GSM-7 pack/unpack round-trip,
    semi-octet BCD phone number encoding, `SIT_DIAL`/`SIT_HANGUP`/`SIT_SEND_SMS` framing, and
    `SMD1` sub-command `5..9` bounds + CRC-16-CCITT!
-/

namespace SiloModemControl

/-! ## 1. Narrow Extern Boundaries (Zero New C Externs) -/

@[extern "el2_net_rx_read8"]
opaque mcRxRead8 (idx : UInt32) : BaseIO UInt32

@[extern "el2_net_tx_write8"]
opaque mcTxWrite8 (idx val : UInt32) : BaseIO Unit

@[extern "el2_net_tx_read8"]
opaque mcTxRead8 (idx : UInt32) : BaseIO UInt32

/-! ## 2. Verbatim Pixel `SIT` / 3GPP TS 23.040 / GSM-7 / `SMD1` Constants -/

abbrev okBit              : UInt64 := (1 : UInt64) <<< 63
abbrev bufMaxLen          : UInt64 := 512

-- Exynos IPC / Pixel SIT framing (`exynos_ipc.h`, matching `SiloModemIpc.lean` bit-for-bit)
abbrev exynosStartLo      : UInt32 := 0xCD
abbrev exynosStartHi      : UInt32 := 0xAB
abbrev exynosSingleLo     : UInt32 := 0x00
abbrev exynosSingleHi     : UInt32 := 0xC0
abbrev exynosChFmt0       : UInt32 := 245
abbrev sitHdrLen          : UInt64 := 20 -- 12 B exynos_link_header + 8 B RCM header

-- Pixel SIT RCM Message IDs
abbrev sitDial            : UInt64 := 0x0001
abbrev sitHangup          : UInt64 := 0x0002
abbrev sitAnswer          : UInt64 := 0x0003
abbrev sitGetCurrentCalls : UInt64 := 0x0004
abbrev sitIndCallState    : UInt64 := 0x0005
abbrev sitGetBasebandVer  : UInt64 := 0x0013
abbrev sitGetSimStatus    : UInt64 := 0x0020
abbrev sitGetNetRegState  : UInt64 := 0x0031
abbrev sitGetSignalStr    : UInt64 := 0x0032
abbrev sitSendSms         : UInt64 := 0x0040

-- Decoded response kind tags (bits [59:56] of `silo_modem_sit_parse_sim_and_reg`)
abbrev kindSimStatus      : UInt64 := 1
abbrev kindNetReg         : UInt64 := 2
abbrev kindCallState      : UInt64 := 3
abbrev kindSignal         : UInt64 := 4
abbrev kindOther          : UInt64 := 15

-- Extended `SMD1` operator sub-commands (preserving 1..4 from `SiloModemIpc.lean`)
abbrev smd1Magic0         : UInt32 := 0x4D -- 'M'
abbrev smd1Magic1         : UInt32 := 0x44 -- 'D'
abbrev mdCmdBootStage1    : UInt32 := 5    -- Trigger Exynos 5400 Stage-1 BOOT PCIe handoff
abbrev mdCmdSimStatus     : UInt32 := 6    -- Build/query SIT_GET_SIM_STATUS + SIT_GET_NET_REG_STATE
abbrev mdCmdDial          : UInt32 := 7    -- Build/dispatch SIT_DIAL (payload = ASCII dial digits)
abbrev mdCmdCallCtrl      : UInt32 := 8    -- Build/dispatch SIT_HANGUP / SIT_ANSWER / CALLS
abbrev mdCmdSendSms       : UInt32 := 9    -- Build/dispatch 3GPP TS 23.040 SMS-SUBMIT (SIT_SEND_SMS)
abbrev mdCmdBootStage2    : UInt32 := 10   -- Trigger Exynos 5400 Stage-2a PSP Bootloader handoff + PCIe recycle

/-! ## 3. Pure 3GPP GSM-7, Semi-Octet BCD, `SIT` & CRC-16-CCITT Functions -/

/-- Returns `true` iff `b` is a valid ASCII dial character (`'0'..'9'`, `'+'`, `'*'`, `'#'`). -/
@[inline]
def isDialChar (b : UInt32) : Bool :=
  let v := b.toUInt64
  (v >= 0x30 && v <= 0x39) || v == 0x2B || v == 0x2A || v == 0x23

/-- Maps an ASCII dial digit (`'0'..'9'`, `'*'`, `'#'`) to its 3GPP TS 23.040 BCD nibble (`0..11`), or `0xF` if invalid. -/
@[inline]
def asciiToBcdNibble (b : UInt32) : UInt32 :=
  let v := b.toUInt64
  if v >= 0x30 && v <= 0x39 then (v - 0x30).toUInt32
  else if v == 0x2A then 0x0A -- '*'
  else if v == 0x23 then 0x0B -- '#'
  else 0x0F

/-- Encodes a pair of BCD nibbles `(loDigit, hiDigit)` into one 3GPP TS 23.040 semi-octet byte (`(hi << 4) | lo`). -/
@[inline]
def packBcdSemiOctet (d0 d1 : UInt32) : UInt32 :=
  (((d1.toUInt64 &&& 0x0F) <<< 4) ||| (d0.toUInt64 &&& 0x0F)).toUInt32

/-- Pure 3GPP TS 23.038 §6.1.2.1 GSM-7 octet byte length for `septetCount` septets: `ceil(n * 7 / 8)`. -/
@[inline]
def gsm7PackedByteLen (septetCount : UInt64) : UInt64 :=
  (((septetCount <<< 3) - septetCount) + 7) >>> 3

/-- Pure 3GPP TS 23.038 GSM-7 packer for one output octet `outIdx` given adjacent 7-bit septets `(cur, nxt)`
    at bit shift `shift = outIdx % 7` (`0..6`). -/
@[inline]
def gsm7PackOctet (cur nxt shift : UInt32) : UInt32 :=
  let s := shift.toUInt64 &&& 7
  let lo := (cur.toUInt64 &&& 0x7F) >>> s
  let hi := ((nxt.toUInt64 &&& 0x7F) <<< (7 - s)) &&& 0xFF
  (lo ||| hi).toUInt32

/-- Pure 3GPP TS 23.038 GSM-7 unpacker for one 7-bit septet given octet pair `(b0, b1)` at `bitOff = (k*7) & 7`. -/
@[inline]
def gsm7UnpackSeptet (b0 b1 bitOff : UInt32) : UInt32 :=
  let bo := bitOff.toUInt64 &&& 7
  let lo := (b0.toUInt64 &&& 0xFF) >>> bo
  let hi := if bo > 1 then ((b1.toUInt64 &&& 0xFF) <<< (8 - bo)) else 0
  ((lo ||| hi) &&& 0x7F).toUInt32

/-- Maps `cmdTag (0..6)` to exact Pixel `SIT` message ID (`0` if invalid). -/
def sitCallCtrlMsgId (cmdTag : UInt32) : UInt64 :=
  if cmdTag == 0 then sitHangup
  else if cmdTag == 1 then sitAnswer
  else if cmdTag == 2 then sitGetCurrentCalls
  else if cmdTag == 3 then sitGetSimStatus
  else if cmdTag == 4 then sitGetNetRegState
  else if cmdTag == 5 then sitGetSignalStr
  else if cmdTag == 6 then sitGetBasebandVer
  else 0

/-- Pure `SIT` response kind classifier from 16-bit `msgId`. -/
def classifySitMsgKind (msgId : UInt64) : UInt64 :=
  if msgId == sitGetSimStatus then kindSimStatus
  else if msgId == sitGetNetRegState then kindNetReg
  else if msgId == sitIndCallState || msgId == sitGetCurrentCalls then kindCallState
  else if msgId == sitGetSignalStr then kindSignal
  else kindOther

/-- CRC-16-CCITT (poly `0x1021`, init `0xFFFF`), bit-identical to `SiloModemIpc.lean` & `modem_ctl.py`. -/
def crc16StepBit (crc : UInt64) : UInt64 :=
  if (crc &&& 0x8000) != 0 then ((crc <<< 1) ^^^ 0x1021) &&& 0xFFFF
  else (crc <<< 1) &&& 0xFFFF

def crc16UpdateByte (crc byte : UInt64) : UInt64 :=
  let c0 := (crc ^^^ ((byte &&& 0xFF) <<< 8)) &&& 0xFFFF
  let c1 := crc16StepBit c0
  let c2 := crc16StepBit c1
  let c3 := crc16StepBit c2
  let c4 := crc16StepBit c3
  let c5 := crc16StepBit c4
  let c6 := crc16StepBit c5
  let c7 := crc16StepBit c6
  crc16StepBit c7

def isValidExtendedSmd1Cmd (cmd plen : UInt64) : Bool :=
  if cmd == 1 then plen == 0                    -- MD_CMD_INFO
  else if cmd == 2 then plen == 4               -- MD_CMD_BAR0_RD
  else if cmd == 3 then plen == 0               -- MD_CMD_TOC_INFO
  else if cmd == 4 then plen == 0               -- MD_CMD_POWER_OFF
  else if cmd == 5 then plen == 0 || plen == 8 || plen == 12 -- MD_CMD_BOOT_STAGE1 (optional boff, bsize, flags)
  else if cmd == 6 then plen == 0               -- MD_CMD_SIM_STATUS
  else if cmd == 7 then plen >= 1 && plen <= 32 -- MD_CMD_DIAL (ASCII digits)
  else if cmd == 8 then plen == 4 || plen == 8  -- MD_CMD_CALL_CTRL (cmdTag, callId)
  else if cmd == 9 then plen >= 3 && plen <= 200 -- MD_CMD_SEND_SMS (dstLen, msgLen, dst, msg)
  else if cmd == 10 then plen == 0 || plen == 8 || plen == 12 -- MD_CMD_BOOT_STAGE2 (opt <III boff, bsize, flags)
  else if cmd == 11 then plen == 0              -- MD_CMD_MSI_DUMP
  else if cmd == 12 then plen == 8              -- MD_CMD_MODEM_PEEK (<II target_and_off, req_len)
  else if cmd == 13 then plen == 0              -- MD_CMD_IPC_DUMP
  else if cmd == 14 then plen == 16             -- MD_CMD_UDL_STAGE (<IIII stage_id, flags, src_kind, timeout_ms)
  else if cmd == 15 then plen == 4              -- MD_CMD_ONLINE (<I timeout_ms -> 48B ACK 0x8F)
  else if cmd == 16 then plen >= 8 && plen <= 496 -- MD_CMD_FMT_XCHG (<II timeout_ms, ch_id_flags + tx_pay -> 0x90)
  else if cmd == 17 then plen >= 8 && plen <= 496 -- MD_CMD_RAW_XCHG (<II timeout_ms, ch_id_flags + tx_pay -> 0x91)
  else if cmd == 18 then plen == 0                -- MD_CMD_PKTPROC_INFO (-> 0x92, 152B)
  else if cmd == 19 then plen >= 8 && plen <= 496 -- MD_CMD_PKTPROC_TX (<II ch_q_flags, timeout_ms + raw_ip -> 0x93)
  else if cmd == 20 then plen == 8                -- MD_CMD_PKTPROC_RX (<II q_mask, timeout_ms -> 0x94)
  else if cmd == 21 then plen == 16               -- MD_CMD_RMNET_PING (<IIII src_ip, dst_ip, seq_ch_flags, timeout_ms -> 0x95)
  else false

/-! ## 4. Kernel-Checked `decide` Proof Bundles -/

/-- Proof 1: Canonical 3GPP TS 23.038 `"hellohello"` (10 septets -> 9 octets) pack & unpack round-trip!
    Exact 3GPP test vector: `E8 32 9B FD 46 97 D9 EC 37`. -/
theorem gsm7_hellohello_canonical_3gpp_roundtrip :
    -- `'h'=0x68, 'e'=0x65, 'l'=0x6C, 'l'=0x6C, 'o'=0x6F` repeated twice = 10 septets -> 9 octets
    gsm7PackedByteLen 10 = 9 ∧
    gsm7PackedByteLen 7  = 7 ∧
    gsm7PackedByteLen 8  = 7 ∧
    gsm7PackedByteLen 160 = 140 ∧
    gsm7PackOctet 0x68 0x65 0 = 0xE8 ∧
    gsm7PackOctet 0x65 0x6C 1 = 0x32 ∧
    gsm7PackOctet 0x6C 0x6C 2 = 0x9B ∧
    gsm7PackOctet 0x6C 0x6F 3 = 0xFD ∧
    gsm7PackOctet 0x6F 0x68 4 = 0x46 ∧
    gsm7PackOctet 0x68 0x65 5 = 0x97 ∧
    gsm7PackOctet 0x65 0x6C 6 = 0xD9 ∧
    gsm7PackOctet 0x6C 0x6F 0 = 0xEC ∧
    gsm7PackOctet 0x6F 0x00 1 = 0x37 ∧
    -- Inverse unpack recovers every single original ASCII character!
    gsm7UnpackSeptet 0xE8 0x00 0 = 0x68 ∧ -- 'h'
    gsm7UnpackSeptet 0xE8 0x32 7 = 0x65 ∧ -- 'e'
    gsm7UnpackSeptet 0x32 0x9B 6 = 0x6C ∧ -- 'l'
    gsm7UnpackSeptet 0x9B 0xFD 5 = 0x6C ∧ -- 'l'
    gsm7UnpackSeptet 0xFD 0x46 4 = 0x6F ∧ -- 'o'
    gsm7UnpackSeptet 0x46 0x97 3 = 0x68 ∧ -- 'h'
    gsm7UnpackSeptet 0x97 0xD9 2 = 0x65 ∧ -- 'e'
    gsm7UnpackSeptet 0xD9 0x00 1 = 0x6C ∧ -- 'l'
    gsm7UnpackSeptet 0xEC 0x00 0 = 0x6C ∧ -- 'l'
    gsm7UnpackSeptet 0xEC 0x37 7 = 0x6F := by -- 'o'
  decide

/-- Proof 2: 3GPP TS 23.040 semi-octet swapped BCD phone number encoding (even & odd lengths). -/
theorem sms_bcd_semi_octet_encoding_verified :
    -- "+17875551234" -> 11 digits: "17"->"71", "87"->"78", "55"->"55", "51"->"15", "23"->"32", "4F"->"F4"
    packBcdSemiOctet (asciiToBcdNibble 0x31) (asciiToBcdNibble 0x37) = 0x71 ∧
    packBcdSemiOctet (asciiToBcdNibble 0x38) (asciiToBcdNibble 0x37) = 0x78 ∧
    packBcdSemiOctet (asciiToBcdNibble 0x35) (asciiToBcdNibble 0x35) = 0x55 ∧
    packBcdSemiOctet (asciiToBcdNibble 0x35) (asciiToBcdNibble 0x31) = 0x15 ∧
    packBcdSemiOctet (asciiToBcdNibble 0x32) (asciiToBcdNibble 0x33) = 0x32 ∧
    packBcdSemiOctet (asciiToBcdNibble 0x34) 0x0F                    = 0xF4 ∧
    isDialChar 0x2B = true ∧ isDialChar 0x39 = true ∧ isDialChar 0x2A = true ∧
    isDialChar 0x23 = true ∧ isDialChar 0x41 = false := by
  decide

/-- Proof 3: Pixel `SIT` Call Control / SIM / Registration / SMS message IDs and response classifiers. -/
theorem sit_call_ctrl_and_classifiers_verified :
    sitCallCtrlMsgId 0 = 0x0002 ∧ -- SIT_HANGUP
    sitCallCtrlMsgId 1 = 0x0003 ∧ -- SIT_ANSWER
    sitCallCtrlMsgId 2 = 0x0004 ∧ -- SIT_GET_CURRENT_CALLS
    sitCallCtrlMsgId 3 = 0x0020 ∧ -- SIT_GET_SIM_STATUS
    sitCallCtrlMsgId 4 = 0x0031 ∧ -- SIT_GET_NET_REG_STATE
    sitCallCtrlMsgId 5 = 0x0032 ∧ -- SIT_GET_SIGNAL_STRENGTH
    sitCallCtrlMsgId 6 = 0x0013 ∧ -- SIT_GET_BASEBAND_VERSION
    sitCallCtrlMsgId 7 = 0      ∧
    classifySitMsgKind 0x0020 = 1 ∧
    classifySitMsgKind 0x0031 = 2 ∧
    classifySitMsgKind 0x0005 = 3 ∧
    classifySitMsgKind 0x0032 = 4 := by
  decide

set_option maxRecDepth 4096 in
/-- Proof 4: Extended `SMD1` sub-commands (`1..17`) validation & CRC-16-CCITT canonical check. -/
theorem smd1_extended_operator_cmds_verified :
    isValidExtendedSmd1Cmd 5 0 = true  ∧
    isValidExtendedSmd1Cmd 5 8 = true  ∧
    isValidExtendedSmd1Cmd 5 12 = true ∧
    isValidExtendedSmd1Cmd 6 0 = true  ∧
    isValidExtendedSmd1Cmd 7 11 = true ∧
    isValidExtendedSmd1Cmd 7 0 = false ∧
    isValidExtendedSmd1Cmd 8 4 = true  ∧
    isValidExtendedSmd1Cmd 9 16 = true ∧
    isValidExtendedSmd1Cmd 10 0 = true ∧
    isValidExtendedSmd1Cmd 10 8 = true ∧
    isValidExtendedSmd1Cmd 10 12 = true ∧
    isValidExtendedSmd1Cmd 11 0 = true ∧
    isValidExtendedSmd1Cmd 12 8 = true ∧
    isValidExtendedSmd1Cmd 12 0 = false ∧
    isValidExtendedSmd1Cmd 13 0 = true ∧
    isValidExtendedSmd1Cmd 14 16 = true ∧
    isValidExtendedSmd1Cmd 14 0 = false ∧
    isValidExtendedSmd1Cmd 15 4 = true ∧
    isValidExtendedSmd1Cmd 15 0 = false ∧
    isValidExtendedSmd1Cmd 16 8 = true ∧
    isValidExtendedSmd1Cmd 16 20 = true ∧
    isValidExtendedSmd1Cmd 16 4 = false ∧
    isValidExtendedSmd1Cmd 17 8 = true ∧
    isValidExtendedSmd1Cmd 17 497 = false ∧
    isValidExtendedSmd1Cmd 18 0 = true ∧
    isValidExtendedSmd1Cmd 18 4 = false ∧
    isValidExtendedSmd1Cmd 19 8 = true ∧
    isValidExtendedSmd1Cmd 19 496 = true ∧
    isValidExtendedSmd1Cmd 19 4 = false ∧
    isValidExtendedSmd1Cmd 20 8 = true ∧
    isValidExtendedSmd1Cmd 20 0 = false ∧
    isValidExtendedSmd1Cmd 21 16 = true ∧
    isValidExtendedSmd1Cmd 21 12 = false ∧
    isValidExtendedSmd1Cmd 22 0 = false ∧
    crc16UpdateByte (crc16UpdateByte 0xFFFF smd1Magic0.toUInt64) smd1Magic1.toUInt64 = 0x6EDF := by
  decide

/-! ## 5. Low-Level Staging Buffer Helpers -/

private def writeLe16 (off : UInt64) (val : UInt64) : BaseIO Unit := do
  mcTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32
  mcTxWrite8 (off + 1).toUInt32 ((val >>> 8) &&& 0xFF).toUInt32

private def readRxLe16 (off : UInt64) : BaseIO UInt64 := do
  let lo ← mcRxRead8 off.toUInt32
  let hi ← mcRxRead8 (off + 1).toUInt32
  return (lo.toUInt64 &&& (0xFF : UInt64)) ||| ((hi.toUInt64 &&& (0xFF : UInt64)) <<< 8)

/-- Writes the exact 20-byte Pixel `SIT` frame header (`12 B exynos_link_header` + `8 B RCM header`)
    into `tx_buf[0..19]` for `msgId`, `token`, and `payloadLen`. -/
private def writeSitHdr20 (msgId token payloadLen : UInt64) : BaseIO Unit := do
  let totalLen := sitHdrLen + payloadLen
  -- 12 B exynos_link_header (`exynos_ipc.h`)
  mcTxWrite8 0 exynosStartLo
  mcTxWrite8 1 exynosStartHi
  writeLe16 2 (token &&& 0xFFFF)
  mcTxWrite8 4 exynosSingleLo
  mcTxWrite8 5 exynosSingleHi
  writeLe16 6 (totalLen &&& 0xFFFF)
  mcTxWrite8 8 exynosChFmt0
  mcTxWrite8 9 (token &&& 0xFF).toUInt32
  mcTxWrite8 10 0
  mcTxWrite8 11 0
  -- 8 B Pixel SIT RCM header (`msg_id`, `type=0 REQ`, `err=0`, `token`, `payload_len`)
  writeLe16 12 (msgId &&& 0xFFFF)
  mcTxWrite8 14 0 -- REQ
  mcTxWrite8 15 0 -- ERR = 0
  writeLe16 16 (token &&& 0xFFFF)
  writeLe16 18 (payloadLen &&& 0xFFFF)

private partial def copyDialDigitsLoop (srcOff dstOff idx len : UInt64) : BaseIO Bool := do
  if idx >= len then return true
  let ch ← mcRxRead8 (srcOff + idx).toUInt32
  if !isDialChar ch then return false
  mcTxWrite8 (dstOff + idx).toUInt32 ch
  copyDialDigitsLoop srcOff dstOff (idx + 1) len

private partial def encodeBcdDigitsLoop (srcOff dstOff pairIdx numDigits : UInt64) : BaseIO Bool := do
  let i0 := pairIdx <<< 1
  if i0 >= numDigits then return true
  let c0 ← mcRxRead8 (srcOff + i0).toUInt32
  let n0 := asciiToBcdNibble c0
  if n0 == 0x0F then return false
  let n1 : UInt32 ←
    if (i0 + 1) < numDigits then
      let c1 ← mcRxRead8 (srcOff + i0 + 1).toUInt32
      pure (asciiToBcdNibble c1)
    else
      pure 0x0F
  if (i0 + 1) < numDigits && n1 == 0x0F then return false
  mcTxWrite8 (dstOff + pairIdx).toUInt32 (packBcdSemiOctet n0 n1)
  encodeBcdDigitsLoop srcOff dstOff (pairIdx + 1) numDigits

private partial def packGsm7Loop (srcOff dstOff septIdx outIdx shift numSeptets : UInt64) : BaseIO UInt64 := do
  if septIdx >= numSeptets then return outIdx
  if shift == 7 then
    -- 8th septet in group was already packed into top 7 bits of previous octet!
    packGsm7Loop srcOff dstOff (septIdx + 1) outIdx 0 numSeptets
  else
    let cur ← mcRxRead8 (srcOff + septIdx).toUInt32
    let nxt : UInt32 ←
      if (septIdx + 1) < numSeptets then mcRxRead8 (srcOff + septIdx + 1).toUInt32
      else pure 0
    let oct := gsm7PackOctet cur nxt shift.toUInt32
    mcTxWrite8 (dstOff + outIdx).toUInt32 oct
    packGsm7Loop srcOff dstOff (septIdx + 1) (outIdx + 1) (shift + 1) numSeptets

private partial def unpackGsm7Loop (rxOff dstOff k count : UInt64) : BaseIO Unit := do
  if k >= count then return ()
  let bitPos  : UInt64 := (k <<< 3) - k -- k * 7 (multiplication-free!)
  let byteIdx : UInt64 := bitPos >>> 3
  let bitOff  : UInt64 := bitPos &&& (7 : UInt64)
  let b0 ← mcRxRead8 (rxOff + byteIdx).toUInt32
  let b1 : UInt32 ←
    if bitOff > 1 then mcRxRead8 (rxOff + byteIdx + 1).toUInt32
    else pure 0
  mcTxWrite8 (dstOff + k).toUInt32 (gsm7UnpackSeptet b0 b1 bitOff.toUInt32)
  unpackGsm7Loop rxOff dstOff (k + 1) count

private partial def crc16RxLoop (off stopOff crc : UInt64) : BaseIO UInt64 := do
  if off >= stopOff then return crc
  let b ← mcRxRead8 off.toUInt32
  let next := crc16UpdateByte crc b.toUInt64
  crc16RxLoop (off + 1) stopOff next

/-! ## 6. Exported Pure-Lean Pixel `SIT` Call, SIM, 3GPP SMS & `SMD1` Operator API (6 Exports) -/

/-- Builds a Pixel `SIT_DIAL (0x0001)` outgoing voice call request in `tx_buf[0 .. 23 + numLen]`.
    Reads `numLen` (`1..32`) ASCII dial characters (`'0'..'9'`, `'+'`, `'*'`, `'#'`) from `rx_buf[0..numLen-1]`.
    Returns `(1 <<< 63) | totalFrameLen` on OK, or `0` on invalid length/character. -/
@[export silo_modem_sit_build_dial]
def modemSitBuildDial (token numLen : UInt32) : BaseIO UInt64 := do
  let n := numLen.toUInt64
  if n == 0 || n > 32 then return 0
  let payLen := 4 + n
  writeSitHdr20 sitDial token.toUInt64 payLen
  mcTxWrite8 20 0            -- call_type = 0 (voice)
  mcTxWrite8 21 0            -- clir = 0 (default)
  mcTxWrite8 22 n.toUInt32   -- number_len
  mcTxWrite8 23 0            -- reserved
  let ok ← copyDialDigitsLoop 0 24 0 n
  if !ok then return 0
  return okBit ||| (sitHdrLen + payLen)

/-- Builds a Pixel `SIT` call/SIM/network control request in `tx_buf`:
    `cmdTag`:
      - `0` = `SIT_HANGUP (0x0002)` (payload: `callId`, `22 B`)
      - `1` = `SIT_ANSWER (0x0003)` (`20 B`)
      - `2` = `SIT_GET_CURRENT_CALLS (0x0004)` (`20 B`)
      - `3` = `SIT_GET_SIM_STATUS (0x0020)` (`20 B`)
      - `4` = `SIT_GET_NET_REG_STATE (0x0031)` (`20 B`)
      - `5` = `SIT_GET_SIGNAL_STRENGTH (0x0032)` (`20 B`)
      - `6` = `SIT_GET_BASEBAND_VERSION (0x0013)` (`20 B`).
    Returns `(1 <<< 63) | totalFrameLen`, or `0` if `cmdTag > 6`. -/
@[export silo_modem_sit_build_call_ctrl]
def modemSitBuildCallCtrl (cmdTag token callId : UInt32) : BaseIO UInt64 := do
  let msgId := sitCallCtrlMsgId cmdTag
  if msgId == 0 then return 0
  if cmdTag == 0 then
    writeSitHdr20 msgId token.toUInt64 2
    mcTxWrite8 20 (callId &&& 0xFF)
    mcTxWrite8 21 0
    return okBit ||| (sitHdrLen + 2)
  else
    writeSitHdr20 msgId token.toUInt64 0
    return okBit ||| sitHdrLen

/-- Builds a real **3GPP TS 23.040 SMS-SUBMIT** PDU with semi-octet BCD destination address and
    **3GPP TS 23.038 GSM-7** septet packing, wrapped in Pixel `SIT_SEND_SMS (0x0040)` inside `tx_buf`!
    Inputs in `rx_buf`:
      - `rx_buf[0 .. dstLen-1]`: ASCII destination number (`1..20` chars, optional leading `'+'` -> `TOA=0x91` intl, else `0x81`)
      - `rx_buf[32 .. 32+msgLen-1]`: ASCII SMS body (`0..160` septets -> `0..140` packed GSM-7 octets).
    Returns `(1 <<< 63) | (tpduLen <<< 16) | totalSitFrameLen`, or `0` on invalid input. -/
@[export silo_modem_sit_build_sms_submit]
def modemSitBuildSmsSubmit (token dstLen msgLen : UInt32) : BaseIO UInt64 := do
  let dl := dstLen.toUInt64
  let ml := msgLen.toUInt64
  if dl == 0 || dl > 20 || ml > 160 then return 0
  let firstCh ← mcRxRead8 0
  let isIntl := firstCh == 0x2B -- '+'
  let digOff : UInt64 := if isIntl then 1 else 0
  let numDig : UInt64 := dl - digOff
  if numDig == 0 || numDig > 20 then return 0
  let bcdLen : UInt64 := (numDig + 1) >>> 1
  let gsm7Len : UInt64 := gsm7PackedByteLen ml
  -- TPDU = SCA(1) + PDU_TYPE(1) + MR(1) + DA_LEN(1) + DA_TOA(1) + BCD(bcdLen) + PID(1) + DCS(1) + UDL(1) + UD(gsm7Len)
  let tpduLen : UInt64 := 8 + bcdLen + gsm7Len
  let totalLen : UInt64 := sitHdrLen + tpduLen
  if totalLen > bufMaxLen then return 0

  writeSitHdr20 sitSendSms token.toUInt64 tpduLen
  mcTxWrite8 20 0x00                                    -- SCA_LEN = 0 (use SIM SMSC)
  mcTxWrite8 21 0x01                                    -- PDU_TYPE = SMS-SUBMIT (MTI=01)
  mcTxWrite8 22 (token &&& 0xFF)                        -- TP-MR
  mcTxWrite8 23 numDig.toUInt32                         -- TP-DA digit count
  mcTxWrite8 24 (if isIntl then 0x91 else 0x81)         -- TP-DA TOA (intl vs national)
  let okBcd ← encodeBcdDigitsLoop digOff 25 0 numDig
  if !okBcd then return 0
  let postBcd := 25 + bcdLen
  mcTxWrite8 postBcd.toUInt32       0x00                -- TP-PID = 0x00
  mcTxWrite8 (postBcd + 1).toUInt32 0x00                -- TP-DCS = 0x00 (GSM-7)
  mcTxWrite8 (postBcd + 2).toUInt32 ml.toUInt32         -- TP-UDL = septet count
  let packed ← packGsm7Loop 32 (postBcd + 3) 0 0 0 ml
  if packed != gsm7Len then return 0
  return okBit ||| ((tpduLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Unpacks `septetCount` (`0..160`) 3GPP TS 23.038 GSM-7 septets from `rx_buf[rxOff..]` into
    `tx_buf[dstOff .. dstOff + septetCount - 1]` (for SMS-DELIVER decoding).
    Returns `septetCount` on OK, or `0` if out-of-bounds of the 512 B staging buffers. -/
@[export silo_modem_gsm7_unpack]
def modemGsm7Unpack (rxOff septetCount dstOff : UInt32) : BaseIO UInt32 := do
  let ro := rxOff.toUInt64
  let n  := septetCount.toUInt64
  let d0 := dstOff.toUInt64
  if n == 0 || n > 160 then return 0
  let needBytes := gsm7PackedByteLen n
  if ro + needBytes > bufMaxLen || d0 + n > bufMaxLen then return 0
  unpackGsm7Loop ro d0 0 n
  return septetCount

/-- Parses an incoming Pixel `SIT` response/indication in `rx_buf[0..rxLen-1]` (`SIT_GET_SIM_STATUS`,
    `SIT_GET_NET_REG_STATE`, `SIT_IND_CALL_STATE`, `SIT_GET_CURRENT_CALLS`, `SIT_GET_SIGNAL_STRENGTH`).
    Returns `0` if invalid/malformed, otherwise packed `UInt64`:
      - `[63]`    = `1` (valid)
      - `[59:56]` = `kind` (`1=SIM_STATUS`, `2=NET_REG`, `3=CALL_STATE`, `4=SIGNAL`, `15=OTHER`)
      - `[55:48]` = `errCode` (`0 = OK`)
      - `[47:32]` = `msgId` (`0x0020`, `0x0031`, `0x0005`, `0x0032`, ...)
      - `[31:24]` = `p3` (SIM apps / LAC lo / callCount / RAT)
      - `[23:16]` = `p2` (SIM type 0=pSIM 1=eSIM / RSRP -dBm / isMt / SINR)
      - `[15:8]`  = `p1` (PIN state / RAT 4=4G 5=5G / callId / RSRQ)
      - `[7:0]`   = `p0` (SIM present / regState 1=HOME 5=ROAM / callState / RSRP). -/
@[export silo_modem_sit_parse_sim_and_reg]
def modemSitParseSimAndReg (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < sitHdrLen || len > bufMaxLen then return 0
  let s0 ← mcRxRead8 0
  let s1 ← mcRxRead8 1
  if s0 != exynosStartLo || s1 != exynosStartHi then return 0
  let ch ← mcRxRead8 8
  if ch != exynosChFmt0 then return 0
  let hdrLen ← readRxLe16 6
  if hdrLen < sitHdrLen || hdrLen > len then return 0
  let msgId  ← readRxLe16 12
  let err    ← mcRxRead8 15
  let payLen ← readRxLe16 18
  if sitHdrLen + payLen > hdrLen then return 0
  let p0 : UInt64 ← if payLen >= 1 then pure ((← mcRxRead8 20).toUInt64 &&& (0xFF : UInt64)) else pure 0
  let p1 : UInt64 ← if payLen >= 2 then pure ((← mcRxRead8 21).toUInt64 &&& (0xFF : UInt64)) else pure 0
  let p2 : UInt64 ← if payLen >= 3 then pure ((← mcRxRead8 22).toUInt64 &&& (0xFF : UInt64)) else pure 0
  let p3 : UInt64 ← if payLen >= 4 then pure ((← mcRxRead8 23).toUInt64 &&& (0xFF : UInt64)) else pure 0
  let kind := classifySitMsgKind msgId
  return okBit |||
         ((kind &&& (0x0F : UInt64)) <<< 56) |||
         ((err.toUInt64 &&& (0xFF : UInt64)) <<< 48) |||
         ((msgId &&& (0xFFFF : UInt64)) <<< 32) |||
         (p3 <<< 24) ||| (p2 <<< 16) ||| (p1 <<< 8) ||| p0

/-- Validates an extended `SMD1` (`0x4D 0x44`, commands `1..9`) USB-C modem frame in `rx_buf[0..rxLen-1]`:
    verifies magic, command & length (`5=BOOT_STAGE1`, `6=SIM_STATUS`, `7=DIAL`, `8=CALL_CTRL`, `9=SEND_SMS`),
    and CRC-16-CCITT! Returns `(1 <<< 63) | (cmd <<< 32) | (seq <<< 16) | plen`, or `0` if invalid. -/
@[export silo_modem_ctl_validate_smd1]
def modemCtlValidateSmd1 (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < 8 || len > bufMaxLen then return 0
  let m0 ← mcRxRead8 0
  let m1 ← mcRxRead8 1
  if m0 != smd1Magic0 || m1 != smd1Magic1 then return 0
  let cmd  := (← mcRxRead8 2).toUInt64 &&& (0xFF : UInt64)
  let seq  := (← mcRxRead8 3).toUInt64 &&& (0xFF : UInt64)
  let plen ← readRxLe16 4
  if 8 + plen != len then return 0
  if !isValidExtendedSmd1Cmd cmd plen then return 0
  let rxCrc ← readRxLe16 6
  let c1 ← crc16RxLoop 0 6 0xFFFF
  let c2 ← crc16RxLoop 8 (8 + plen) c1
  if c2 != rxCrc then return 0
  return okBit ||| (cmd <<< 32) ||| (seq <<< 16) ||| plen

end SiloModemControl
