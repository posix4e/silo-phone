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
abbrev smd1RxBufMaxLen    : UInt64 := 1416

-- Exynos IPC / Pixel SIT framing (`exynos_ipc.h`, matching `SiloModemIpc.lean` bit-for-bit)
abbrev exynosStartLo      : UInt32 := 0xCD
abbrev exynosStartHi      : UInt32 := 0xAB
abbrev exynosSingleLo     : UInt32 := 0x00
abbrev exynosSingleHi     : UInt32 := 0xC0
abbrev exynosChFmt0       : UInt32 := 245
abbrev exynosChFmt1       : UInt32 := 246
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

-- Live-verified Exynos 5400 SIT RIL init parity (12 B RCM REQ header + payload)
abbrev sitRcmReqHdrLen        : UInt64 := 12 -- `<BBHHIBB`
abbrev sitHdr24Len            : UInt64 := 24 -- 12 B exynos_link_header + 12 B RCM REQ header
abbrev sitSetPsService        : UInt64 := 0x0710
abbrev sitSetRadioPower       : UInt64 := 0x0800
abbrev sitSetScreenState      : UInt64 := 0x0902
abbrev sitIndNitzTime         : UInt64 := 0x0905 -- SIT_IND_NITZ_TIME_RECEIVED (8 B RCM IND, pay off 20)
abbrev sitSetUnsolFilter      : UInt64 := 0x0928
abbrev sitSetModemsConfig     : UInt64 := 0x093F
abbrev sitSetApSystemTime     : UInt64 := 0x0949
abbrev sitGetNitzTime         : UInt64 := 0x0955 -- ProtocolNetworkBuilder::BuildGetNitzTime (12 B RCM RESP, pay off 24)
abbrev sitNitzMinPayLen       : UInt64 := 17     -- ProtocolNitzData fixed header (`0x11` bytes before optional u64 age)
abbrev sitSetupDataCall       : UInt64 := 0x0600
abbrev sitGetDataCallList     : UInt64 := 0x0602
abbrev sitSetIaApn            : UInt64 := 0x0603
abbrev sitGetPsRegState       : UInt64 := 0x0701
abbrev sitSetPrefData         : UInt64 := 0x0740
abbrev sitSetAllowedNtw       : UInt64 := 0x074F
abbrev sitSetUiccSub          : UInt64 := 0x0249
abbrev sitSetMobileData       : UInt64 := 0x0625
abbrev sitSetDevInfo          : UInt64 := 0x0922
abbrev sitOemSetCarrierCfg    : UInt64 := 0x4600
abbrev sitOemSetSgcVal        : UInt64 := 0x4605
abbrev sitUiccSubPayLen       : UInt64 := 1   -- `<B (1 if enable else 0)`
abbrev sitMobileDataPayLen    : UInt64 := 2   -- `<BB (mobile_data, roaming_data)`
abbrev sitDevInfoPayLen       : UInt64 := 43  -- `"CellInfo=5,CellIdentity=5,SignalStrength=5\0"`
abbrev sitSgcValPayLen        : UInt64 := 2   -- `"01"`
abbrev sitCarrierCfgPayLen    : UInt64 := 520 -- us_tmo_fi manifest (path + SHA-1)
abbrev sitSetupDataPayLen     : UInt64 := 234 -- ProtocolPsBuilder::BuildSetupDataCall
abbrev sitIaApnPayLen         : UInt64 := 239 -- ProtocolPsBuilder::BuildSetInitialAttachApn
abbrev sitPrefDataPayLen      : UInt64 := 1   -- `<B modem_id`
abbrev sitAllowedNtwPayLen    : UInt64 := 4   -- `<I bitmap`
abbrev sitScreenStatePayLen   : UInt64 := 4   -- `<I (1 if on else 0)`
abbrev sitModemsConfigPayLen  : UInt64 := 1   -- `<B (0 if 1 modem else 1)`
abbrev sitUnsolFilterPayLen   : UInt64 := 4   -- `<I mask`
abbrev sitApSystemTimePayLen  : UInt64 := 6   -- `<6B (year-1900, mon-1, mday, hour, min, sec)`
abbrev sitRadioPowerPayLen    : UInt64 := 6   -- `<IBB (2 if on else 1, 0, 0)`
abbrev sitPsServicePayLen     : UInt64 := 1   -- `<B (1 if allow else 0)`
abbrev sitUnsolFilterNoSig    : UInt32 := 0x1E -- suppresses 0x0906 signal flood
abbrev sitAllowedNtwLteOnly   : UInt32 := 0x00000080 -- LTE-only bitmap (live-verified REG_HOME on 310260)
abbrev sitAllowedNtwLteNr     : UInt32 := 0x000403FE -- NR+LTE bitmap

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

/-- Pure `SIT` 12-byte RCM REQ total length (`12 + payloadLen`). -/
@[inline]
def sitRcmReqLen (payLen : UInt64) : UInt64 :=
  sitRcmReqHdrLen + payLen

/-- Pure `SIT` Exynos-framed 24-byte-header request total length (`24 + payloadLen`). -/
@[inline]
def sitReqFrameLen (payLen : UInt64) : UInt64 :=
  sitHdr24Len + payLen

/-- Pure `SIT_SET_RADIO_POWER (0x0800)` power state byte (`2 = ON`, `1 = OFF`). -/
@[inline]
def sitRadioPowerState (on : UInt32) : UInt64 :=
  if on.toUInt64 != 0 then 2 else 1

/-- Pure `SIT_SET_PS_SERVICE (0x0710)` allow byte (`1 = ALLOW`, `0 = DISALLOW`). -/
@[inline]
def sitPsServiceByte (allow : UInt32) : UInt32 :=
  if allow.toUInt64 != 0 then 1 else 0

/-- Pure `SIT_SET_MODEMS_CONFIG (0x093F)` payload byte (`0 = 1 modem`, `1 = DSDS`). -/
@[inline]
def sitModemsConfigByte (numModems : UInt32) : UInt32 :=
  if numModems.toUInt64 == 1 then 0 else 1

/-- Pure `SIT_SET_INITIAL_ATTACH_APN (0x0603)` `proto_rat` byte (`0x16` for Non-IP, `0x0E` for LTE). -/
@[inline]
def sitIaProtoRat (pdpType roamPdpType : UInt32) : UInt32 :=
  if pdpType.toUInt64 == 5 || roamPdpType.toUInt64 == 5 then 0x16 else 0x0E

/-- Valid NITZ timezone quarter-hours (`int8_t` two's-complement byte in `[-56, +56]`, i.e. UTC-14..+14). -/
@[inline]
def isValidNitzTzQtr (tzQtr : UInt64) : Bool :=
  let t := tzQtr &&& 0xFF
  t <= 56 || t >= 200

/-- Strict calendar bounds check for `ProtocolNitzData` (`0x0905` / `0x0955`).
    `year2` is 2-digit year (`0..99` -> `2000..2099`), `mon` is `1..12`, `day` respects month length,
    `hour` is `0..23`, `min`/`sec` are `0..59`, `tzQtr` is `[-56,+56]`, `dstAdj` is `0..2`. -/
def isValidNitzCalendar (year2 mon day hour min sec tzQtr dstAdj : UInt64) : Bool :=
  let maxDay : UInt64 :=
    if mon == 2 then 29
    else if mon == 4 || mon == 6 || mon == 9 || mon == 11 then 30
    else 31
  year2 <= 99 &&
  mon >= 1 && mon <= 12 &&
  day >= 1 && day <= maxDay &&
  hour <= 23 &&
  min <= 59 &&
  sec <= 59 &&
  isValidNitzTzQtr tzQtr &&
  dstAdj <= 2

/-- Packs decoded `ProtocolNitzData` fields into a single collision-free `UInt64`:
    `[63]=1 | [62:56]=year2 | [55:52]=mon | [51:47]=day | [46:42]=hour | [41:36]=min |
     [35:30]=sec | [29:22]=tzQtr(i8) | [21:20]=dstAdj | [19]=dstValid | [18:16]=dow |
     [15:8]=chId(245/246) | [7:0]=mmInfo`. -/
def packNitzResult (year2 mon day hour min sec tzQtr dstAdj dstValid dow chId mmInfo : UInt64) : UInt64 :=
  okBit |||
  ((year2 &&& 0x7F) <<< 56) |||
  ((mon &&& 0x0F) <<< 52) |||
  ((day &&& 0x1F) <<< 47) |||
  ((hour &&& 0x1F) <<< 42) |||
  ((min &&& 0x3F) <<< 36) |||
  ((sec &&& 0x3F) <<< 30) |||
  ((tzQtr &&& 0xFF) <<< 22) |||
  ((dstAdj &&& 0x03) <<< 20) |||
  ((if dstValid != 0 then (1 : UInt64) else 0) <<< 19) |||
  ((dow &&& 0x07) <<< 16) |||
  ((chId &&& 0xFF) <<< 8) |||
  (mmInfo &&& 0xFF)

/-- Packs active IPv6 / dual-stack `SIT_SETUP_DATA_CALL (0x0600)` RESP metadata into `UInt64`
    (with 16 B IPv6 written to `tx_buf[0..15]` and 16 B `dns_v6[0]` to `tx_buf[16..31]`):
    `[63]=1 | [62:56]=cid | [55:48]=rawActive | [47:40]=pdpType | [39:32]=dnsType | [31:0]=ipv4Be`. -/
def packSetupDataV6Result (cid rawActive pdpType dnsType ipv4Be : UInt64) : UInt64 :=
  okBit |||
  ((cid &&& 0x7F) <<< 56) |||
  ((rawActive &&& 0xFF) <<< 48) |||
  ((pdpType &&& 0xFF) <<< 40) |||
  ((dnsType &&& 0xFF) <<< 32) |||
  (ipv4Be &&& 0xFFFFFFFF)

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
  else if cmd == 16 then plen >= 8 && plen <= 1400 -- MD_CMD_FMT_XCHG (<II timeout_ms, ch_id_flags + tx_pay -> 0x90)
  else if cmd == 17 then plen >= 8 && plen <= 1400 -- MD_CMD_RAW_XCHG (<II timeout_ms, ch_id_flags + tx_pay -> 0x91)
  else if cmd == 18 then plen == 0                -- MD_CMD_PKTPROC_INFO (-> 0x92, 152B)
  else if cmd == 19 then plen >= 8 && plen <= 1400 -- MD_CMD_PKTPROC_TX (<II ch_q_flags, timeout_ms + raw_ip -> 0x93)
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
    isValidExtendedSmd1Cmd 16 540 = true ∧
    isValidExtendedSmd1Cmd 16 4 = false ∧
    isValidExtendedSmd1Cmd 17 8 = true ∧
    isValidExtendedSmd1Cmd 17 1401 = false ∧
    isValidExtendedSmd1Cmd 18 0 = true ∧
    isValidExtendedSmd1Cmd 18 4 = false ∧
    isValidExtendedSmd1Cmd 19 8 = true ∧
    isValidExtendedSmd1Cmd 19 496 = true ∧
    isValidExtendedSmd1Cmd 19 1400 = true ∧
    isValidExtendedSmd1Cmd 19 4 = false ∧
    isValidExtendedSmd1Cmd 20 8 = true ∧
    isValidExtendedSmd1Cmd 20 0 = false ∧
    isValidExtendedSmd1Cmd 21 16 = true ∧
    isValidExtendedSmd1Cmd 21 12 = false ∧
    isValidExtendedSmd1Cmd 22 0 = false ∧
    crc16UpdateByte (crc16UpdateByte 0xFFFF smd1Magic0.toUInt64) smd1Magic1.toUInt64 = 0x6EDF := by
  decide

/-- Proof 5: Verified Exynos 5400 RIL init SIT message IDs (`0x0928`, `0x0949`, `0x0800`, `0x0710`),
    12 B RCM lengths (`16`, `18`, `18`, `13`), total frame lengths (`28`, `30`, `30`, `25`),
    and payload state encodings. -/
theorem sit_ril_init_encoders_verified :
    sitSetUnsolFilter = 0x0928 ∧
    sitRcmReqLen sitUnsolFilterPayLen = 16 ∧
    sitReqFrameLen sitUnsolFilterPayLen = 28 ∧
    sitSetApSystemTime = 0x0949 ∧
    sitRcmReqLen sitApSystemTimePayLen = 18 ∧
    sitReqFrameLen sitApSystemTimePayLen = 30 ∧
    sitSetRadioPower = 0x0800 ∧
    sitRcmReqLen sitRadioPowerPayLen = 18 ∧
    sitReqFrameLen sitRadioPowerPayLen = 30 ∧
    sitSetPsService = 0x0710 ∧
    sitRcmReqLen sitPsServicePayLen = 13 ∧
    sitReqFrameLen sitPsServicePayLen = 25 ∧
    sitUnsolFilterNoSig = 0x1E ∧
    sitRadioPowerState 1 = 2 ∧
    sitRadioPowerState 0 = 1 ∧
    sitPsServiceByte 1 = 1 ∧
    sitPsServiceByte 0 = 0 := by
  decide

/-- Proof 6: Live-verified Google Fi LTE cellular data SIT message IDs, 12 B RCM lengths,
    total frame lengths, LTE-only bitmap, modems config, and initial attach `proto_rat`. -/
theorem sit_cellular_data_encoders_verified :
    exynosChFmt1 = 246 ∧
    sitSetModemsConfig = 0x093F ∧
    sitRcmReqLen sitModemsConfigPayLen = 13 ∧
    sitReqFrameLen sitModemsConfigPayLen = 25 ∧
    sitSetScreenState = 0x0902 ∧
    sitRcmReqLen sitScreenStatePayLen = 16 ∧
    sitReqFrameLen sitScreenStatePayLen = 28 ∧
    sitSetPrefData = 0x0740 ∧
    sitRcmReqLen sitPrefDataPayLen = 13 ∧
    sitReqFrameLen sitPrefDataPayLen = 25 ∧
    sitSetAllowedNtw = 0x074F ∧
    sitRcmReqLen sitAllowedNtwPayLen = 16 ∧
    sitReqFrameLen sitAllowedNtwPayLen = 28 ∧
    sitGetPsRegState = 0x0701 ∧
    sitGetDataCallList = 0x0602 ∧
    sitRcmReqLen 0 = 12 ∧
    sitReqFrameLen 0 = 24 ∧
    sitSetIaApn = 0x0603 ∧
    sitRcmReqLen sitIaApnPayLen = 251 ∧
    sitReqFrameLen sitIaApnPayLen = 263 ∧
    sitSetupDataCall = 0x0600 ∧
    sitRcmReqLen sitSetupDataPayLen = 246 ∧
    sitReqFrameLen sitSetupDataPayLen = 258 ∧
    sitAllowedNtwLteOnly = 0x80 ∧
    sitModemsConfigByte 1 = 0 ∧
    sitModemsConfigByte 2 = 1 ∧
    sitIaProtoRat 1 1 = 0x0E ∧
    sitIaProtoRat 5 1 = 0x16 ∧
    sitSetUiccSub = 0x0249 ∧
    sitRcmReqLen sitUiccSubPayLen = 13 ∧
    sitReqFrameLen sitUiccSubPayLen = 25 ∧
    sitSetMobileData = 0x0625 ∧
    sitRcmReqLen sitMobileDataPayLen = 14 ∧
    sitReqFrameLen sitMobileDataPayLen = 26 ∧
    sitSetDevInfo = 0x0922 ∧
    sitRcmReqLen sitDevInfoPayLen = 55 ∧
    sitReqFrameLen sitDevInfoPayLen = 67 ∧
    sitOemSetSgcVal = 0x4605 ∧
    sitRcmReqLen sitSgcValPayLen = 14 ∧
    sitReqFrameLen sitSgcValPayLen = 26 ∧
    sitOemSetCarrierCfg = 0x4600 ∧
    sitRcmReqLen sitCarrierCfgPayLen = 532 ∧
    sitReqFrameLen sitCarrierCfgPayLen = 544 := by
  decide

/-- Proof 7: Verified `ProtocolNitzData` (`0x0905` / `0x0955`) calendar validation, bit-packing
    (zero overlap across all 13 fields including negative UTC offset `-16`=`0xF0`), NR+LTE RAT bitmap,
    and dual-stack `SIT_SETUP_DATA_CALL` v6 result packing. -/
theorem sit_nitz_and_dualstack_setup_data_verified :
    let nitz := packNitzResult 26 12 14 17 15 30 0xF0 2 1 7 246 0x5A
    let v6   := packSetupDataV6Result 17 1 3 3 0x19270414
    sitIndNitzTime = 0x0905 ∧
    sitGetNitzTime = 0x0955 ∧
    sitNitzMinPayLen = 17 ∧
    sitAllowedNtwLteOnly = 0x00000080 ∧
    sitAllowedNtwLteNr = 0x000403FE ∧
    isValidNitzCalendar 26 12 14 17 15 30 0xF0 0 = true ∧
    isValidNitzCalendar 26 2 29 0 0 0 0 0 = true ∧
    isValidNitzCalendar 26 1 1 23 59 59 56 2 = true ∧
    isValidNitzCalendar 26 1 1 0 0 0 200 1 = true ∧
    isValidNitzCalendar 100 12 14 12 0 0 0 0 = false ∧
    isValidNitzCalendar 26 0 14 12 0 0 0 0 = false ∧
    isValidNitzCalendar 26 13 14 12 0 0 0 0 = false ∧
    isValidNitzCalendar 26 12 0 12 0 0 0 0 = false ∧
    isValidNitzCalendar 26 2 30 12 0 0 0 0 = false ∧
    isValidNitzCalendar 26 4 31 12 0 0 0 0 = false ∧
    isValidNitzCalendar 26 12 14 24 0 0 0 0 = false ∧
    isValidNitzCalendar 26 12 14 12 60 0 0 0 = false ∧
    isValidNitzCalendar 26 12 14 12 0 60 0 0 = false ∧
    isValidNitzCalendar 26 12 14 12 0 0 60 0 = false ∧
    isValidNitzCalendar 26 12 14 12 0 0 199 0 = false ∧
    isValidNitzCalendar 26 12 14 12 0 0 0 3 = false ∧
    (nitz &&& okBit) != 0 ∧
    ((nitz >>> 56) &&& 0x7F) = 26 ∧
    ((nitz >>> 52) &&& 0x0F) = 12 ∧
    ((nitz >>> 47) &&& 0x1F) = 14 ∧
    ((nitz >>> 42) &&& 0x1F) = 17 ∧
    ((nitz >>> 36) &&& 0x3F) = 15 ∧
    ((nitz >>> 30) &&& 0x3F) = 30 ∧
    ((nitz >>> 22) &&& 0xFF) = 0xF0 ∧
    ((nitz >>> 20) &&& 0x03) = 2 ∧
    ((nitz >>> 19) &&& 0x01) = 1 ∧
    ((nitz >>> 16) &&& 0x07) = 7 ∧
    ((nitz >>> 8) &&& 0xFF) = 246 ∧
    (nitz &&& 0xFF) = 0x5A ∧
    (v6 &&& okBit) != 0 ∧
    ((v6 >>> 56) &&& 0x7F) = 17 ∧
    ((v6 >>> 48) &&& 0xFF) = 1 ∧
    ((v6 >>> 40) &&& 0xFF) = 3 ∧
    ((v6 >>> 32) &&& 0xFF) = 3 ∧
    (v6 &&& 0xFFFFFFFF) = 0x19270414 := by
  decide

/-! ## 5. Low-Level Staging Buffer Helpers -/

private def writeLe16 (off : UInt64) (val : UInt64) : BaseIO Unit := do
  mcTxWrite8 off.toUInt32 (val &&& 0xFF).toUInt32
  mcTxWrite8 (off + 1).toUInt32 ((val >>> 8) &&& 0xFF).toUInt32

private def writeLe32 (off : UInt64) (val : UInt64) : BaseIO Unit := do
  writeLe16 off (val &&& 0xFFFF)
  writeLe16 (off + 2) ((val >>> 16) &&& 0xFFFF)

/-- Writes the live-verified 24-byte Exynos 5400 Pixel `SIT` REQ header
    (`12 B exynos_link_header` at `[0..11]` + `12 B RCM REQ <BBHHIBB` at `[12..23]`)
    into `tx_buf[0..23]`, matching `build_sit_req_24b` in `modem_ctl.py` bit-for-bit. -/
private def writeSitReqHdr24 (msgId token payLen : UInt64) : BaseIO Unit := do
  let rcmLen   := sitRcmReqLen payLen
  let totalLen := sitReqFrameLen payLen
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
  -- 12 B Exynos 5400 RCM REQ header (`<BBHHIBB`: type=0, res=0, msg_id, rcm_len, token32, err=0, res=0)
  mcTxWrite8 12 0
  mcTxWrite8 13 0
  writeLe16 14 (msgId &&& 0xFFFF)
  writeLe16 16 (rcmLen &&& 0xFFFF)
  writeLe32 18 (token &&& 0xFFFFFFFF)
  mcTxWrite8 22 0
  mcTxWrite8 23 0

private def readRxLe16 (off : UInt64) : BaseIO UInt64 := do
  let lo ← mcRxRead8 off.toUInt32
  let hi ← mcRxRead8 (off + 1).toUInt32
  return (lo.toUInt64 &&& (0xFF : UInt64)) ||| ((hi.toUInt64 &&& (0xFF : UInt64)) <<< 8)

private def readRxBe32 (off : UInt64) : BaseIO UInt64 := do
  let b0 ← mcRxRead8 off.toUInt32
  let b1 ← mcRxRead8 (off + 1).toUInt32
  let b2 ← mcRxRead8 (off + 2).toUInt32
  let b3 ← mcRxRead8 (off + 3).toUInt32
  return ((b0.toUInt64 &&& 0xFF) <<< 24) |||
         ((b1.toUInt64 &&& 0xFF) <<< 16) |||
         ((b2.toUInt64 &&& 0xFF) <<< 8)  |||
         (b3.toUInt64 &&& 0xFF)

private partial def zeroTxRangeLoop (off stopOff : UInt64) : BaseIO Unit := do
  if off >= stopOff then return ()
  mcTxWrite8 off.toUInt32 0
  zeroTxRangeLoop (off + 1) stopOff

private partial def copyRxApnLoop (dstOff idx len : UInt64) : BaseIO Unit := do
  if idx >= len then return ()
  let b ← mcRxRead8 idx.toUInt32
  mcTxWrite8 (dstOff + idx).toUInt32 (b.toUInt64 &&& 0xFF).toUInt32
  copyRxApnLoop dstOff (idx + 1) len

private partial def copyRxToTxLoop (srcOff dstOff idx len : UInt64) : BaseIO Unit := do
  if idx >= len then return ()
  let b ← mcRxRead8 (srcOff + idx).toUInt32
  mcTxWrite8 (dstOff + idx).toUInt32 (b.toUInt64 &&& 0xFF).toUInt32
  copyRxToTxLoop srcOff dstOff (idx + 1) len

private partial def anyRxNonZeroLoop (off stopOff : UInt64) : BaseIO Bool := do
  if off >= stopOff then return false
  let b ← mcRxRead8 off.toUInt32
  if (b.toUInt64 &&& 0xFF) != 0 then return true
  anyRxNonZeroLoop (off + 1) stopOff

/-- Writes APN bytes into `tx_buf[dstOff..]`: defaults to `"h2g2"` if `apnLen == 0`,
    else copies `min(apnLen, 64)` bytes from `rx_buf[0..]`. -/
private def writeApnAt (dstOff apnLen : UInt64) : BaseIO Unit := do
  if apnLen == 0 then
    mcTxWrite8 dstOff.toUInt32       0x68 -- 'h'
    mcTxWrite8 (dstOff + 1).toUInt32 0x32 -- '2'
    mcTxWrite8 (dstOff + 2).toUInt32 0x67 -- 'g'
    mcTxWrite8 (dstOff + 3).toUInt32 0x32 -- '2'
  else
    let take := if apnLen > 64 then 64 else apnLen
    copyRxApnLoop dstOff 0 take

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
  if len < 8 || len > smd1RxBufMaxLen then return 0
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

/-! ## 7. Exported Zero-Alloc Exynos 5400 SIT RIL Init Parity Encoders (4 Exports) -/

/-- Builds a live-verified `SIT_SET_UNSOL_RESPONSE_FILTER (0x0928)` frame in `tx_buf[0..27]`:
    12 B `exynos_link_header` (`[0..11]`) + 12 B RCM REQ (`[12..23]`, `rcm_len=16`) + `<I mask` (`[24..27]`).
    Pass `mask = 0x1E` to suppress the `0x0906` signal flood.
    Returns `(1 <<< 63) | (16 <<< 16) | 28`. -/
@[export silo_modem_build_unsol_filter]
def modemBuildUnsolFilter (token mask : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitUnsolFilterPayLen
  let totalLen := sitReqFrameLen sitUnsolFilterPayLen
  writeSitReqHdr24 sitSetUnsolFilter token.toUInt64 sitUnsolFilterPayLen
  writeLe32 24 mask.toUInt64
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds a live-verified `SIT_SET_AP_SYSTEM_TIME (0x0949)` frame in `tx_buf[0..29]`:
    12 B `exynos_link_header` (`[0..11]`) + 12 B RCM REQ (`[12..23]`, `rcm_len=18`) +
    `<6B (year-1900, mon-1, mday, hour, min, sec)` (`[24..29]`).
    Returns `(1 <<< 63) | (18 <<< 16) | 30`. -/
@[export silo_modem_build_ap_time]
def modemBuildApTime (token yOff mon0 mday hour min sec : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitApSystemTimePayLen
  let totalLen := sitReqFrameLen sitApSystemTimePayLen
  writeSitReqHdr24 sitSetApSystemTime token.toUInt64 sitApSystemTimePayLen
  mcTxWrite8 24 (yOff &&& 0xFF)
  mcTxWrite8 25 (mon0 &&& 0xFF)
  mcTxWrite8 26 (mday &&& 0xFF)
  mcTxWrite8 27 (hour &&& 0xFF)
  mcTxWrite8 28 (min &&& 0xFF)
  mcTxWrite8 29 (sec &&& 0xFF)
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds a live-verified `SIT_SET_RADIO_POWER (0x0800)` frame in `tx_buf[0..29]`:
    12 B `exynos_link_header` (`[0..11]`) + 12 B RCM REQ (`[12..23]`, `rcm_len=18`) +
    `<IBB (2 if on != 0 else 1, 0, 0)` (`[24..29]`).
    Returns `(1 <<< 63) | (18 <<< 16) | 30`. -/
@[export silo_modem_build_radio_power]
def modemBuildRadioPower (token on : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitRadioPowerPayLen
  let totalLen := sitReqFrameLen sitRadioPowerPayLen
  writeSitReqHdr24 sitSetRadioPower token.toUInt64 sitRadioPowerPayLen
  writeLe32 24 (sitRadioPowerState on)
  mcTxWrite8 28 0
  mcTxWrite8 29 0
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds a live-verified `SIT_SET_PS_SERVICE (0x0710)` frame in `tx_buf[0..24]`:
    12 B `exynos_link_header` (`[0..11]`) + 12 B RCM REQ (`[12..23]`, `rcm_len=13`) +
    `<B (1 if allow != 0 else 0)` (`[24]`).
    Returns `(1 <<< 63) | (13 <<< 16) | 25`. -/
@[export silo_modem_build_ps_service]
def modemBuildPsService (token allow : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitPsServicePayLen
  let totalLen := sitReqFrameLen sitPsServicePayLen
  writeSitReqHdr24 sitSetPsService token.toUInt64 sitPsServicePayLen
  mcTxWrite8 24 (sitPsServiceByte allow)
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-! ## 8. Exported Zero-Alloc Google Fi LTE Cellular Data Encoders & Parsers (9 Exports) -/

/-- Builds `SIT_SET_MODEMS_CONFIG (0x093F)` in `tx_buf[0..24]` (`rcm=13`, `tot=25`). -/
@[export silo_modem_build_modems_config]
def modemBuildModemsConfig (token numModems : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitModemsConfigPayLen
  let totalLen := sitReqFrameLen sitModemsConfigPayLen
  writeSitReqHdr24 sitSetModemsConfig token.toUInt64 sitModemsConfigPayLen
  mcTxWrite8 24 (sitModemsConfigByte numModems)
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SET_SCREEN_STATE (0x0902)` in `tx_buf[0..27]` (`rcm=16`, `tot=28`). -/
@[export silo_modem_build_screen_state]
def modemBuildScreenState (token on : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitScreenStatePayLen
  let totalLen := sitReqFrameLen sitScreenStatePayLen
  writeSitReqHdr24 sitSetScreenState token.toUInt64 sitScreenStatePayLen
  writeLe32 24 (if on.toUInt64 != 0 then 1 else 0)
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SET_PREFERRED_DATA_MODEM (0x0740)` in `tx_buf[0..24]` (`rcm=13`, `tot=25`). -/
@[export silo_modem_build_pref_data]
def modemBuildPrefData (token modemId : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitPrefDataPayLen
  let totalLen := sitReqFrameLen sitPrefDataPayLen
  writeSitReqHdr24 sitSetPrefData token.toUInt64 sitPrefDataPayLen
  mcTxWrite8 24 (modemId.toUInt64 &&& 0xFF).toUInt32
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SET_ALLOWED_NETWORK_TYPE_BITMAP (0x074F)` in `tx_buf[0..27]` (`rcm=16`, `tot=28`). -/
@[export silo_modem_build_allowed_ntw]
def modemBuildAllowedNtw (token bitmap : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitAllowedNtwPayLen
  let totalLen := sitReqFrameLen sitAllowedNtwPayLen
  writeSitReqHdr24 sitSetAllowedNtw token.toUInt64 sitAllowedNtwPayLen
  writeLe32 24 bitmap.toUInt64
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds a 0-payload 24-byte Exynos 5400 SIT request (`0x0701`, `0x0602`, etc.) in `tx_buf[0..23]`. -/
@[export silo_modem_build_simple_req]
def modemBuildSimpleReq (msgId token : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen 0
  let totalLen := sitReqFrameLen 0
  writeSitReqHdr24 (msgId.toUInt64 &&& 0xFFFF) token.toUInt64 0
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SET_INITIAL_ATTACH_APN (0x0603)` (`239 B` payload, `rcm=251`, `tot=263`) in `tx_buf[0..262]`.
    Uses default `"h2g2"` if `apnLen == 0`, else reads `min(apnLen, 64)` ASCII bytes from `rx_buf[0..]`. -/
@[export silo_modem_build_ia_apn]
def modemBuildIaApn (token cid pdpType roamPdpType apnLen : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitIaApnPayLen
  let totalLen := sitReqFrameLen sitIaApnPayLen
  writeSitReqHdr24 sitSetIaApn token.toUInt64 sitIaApnPayLen
  zeroTxRangeLoop 24 totalLen
  mcTxWrite8 24 (cid.toUInt64 &&& 0xFF).toUInt32
  mcTxWrite8 25 (sitIaProtoRat pdpType roamPdpType)
  mcTxWrite8 27 0 -- apn_type = 0
  writeApnAt 28 apnLen.toUInt64
  mcTxWrite8 230 (pdpType.toUInt64 &&& 0xFF).toUInt32     -- payload +206
  mcTxWrite8 260 (roamPdpType.toUInt64 &&& 0xFF).toUInt32 -- payload +236
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SETUP_DATA_CALL (0x0600)` (`234 B` payload, `rcm=246`, `tot=258`) in `tx_buf[0..257]`.
    Pass `apnType = 1` (`DEFAULT`) so Exynos 5400 activates the PDP call instead of staying `DORMANT`. -/
@[export silo_modem_build_setup_data]
def modemBuildSetupData (token cid rat pdpType apnType apnLen : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitSetupDataPayLen
  let totalLen := sitReqFrameLen sitSetupDataPayLen
  writeSitReqHdr24 sitSetupDataCall token.toUInt64 sitSetupDataPayLen
  zeroTxRangeLoop 24 totalLen
  mcTxWrite8 24 (cid.toUInt64 &&& 0xFF).toUInt32
  mcTxWrite8 25 (rat.toUInt64 &&& 0xFF).toUInt32
  mcTxWrite8 27 (apnType.toUInt64 &&& 0xFF).toUInt32
  writeApnAt 28 apnLen.toUInt64
  mcTxWrite8 230 (pdpType.toUInt64 &&& 0xFF).toUInt32 -- payload +206
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Parses `SIT_GET_PS_REG_STATE (0x0701)` RESP in `rx_buf[0..rxLen-1]`.
    Returns `(1<<63) | (err<<48) | (rawReg<<32) | (rejCause<<24) | (sitRat<<16) | tacLo16`, or `0`. -/
@[export silo_modem_parse_ps_reg]
def modemParsePsReg (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < 28 || len > smd1RxBufMaxLen then return 0
  let s0 ← mcRxRead8 0
  let s1 ← mcRxRead8 1
  if s0 != exynosStartLo || s1 != exynosStartHi then return 0
  let rtype ← mcRxRead8 12
  if rtype != 1 then return 0
  let mid ← readRxLe16 14
  if mid != sitGetPsRegState then return 0
  let err := (← mcRxRead8 22).toUInt64 &&& 0xFF
  let rawReg := (← mcRxRead8 24).toUInt64 &&& 0xFF
  let rejCause := (← mcRxRead8 25).toUInt64 &&& 0xFF
  let sitRat := (← mcRxRead8 27).toUInt64 &&& 0xFF
  let tacLo16 : UInt64 ← if len >= 41 then readRxLe16 37 else pure 0
  return okBit |||
         (err <<< 48) |||
         (rawReg <<< 32) |||
         (rejCause <<< 24) |||
         (sitRat <<< 16) |||
         (tacLo16 &&& 0xFFFF)

/-- Parses `SIT_SETUP_DATA_CALL (0x0600)` RESP (`sit_pdp_data_call_item` at offset `+24`) in `rx_buf[0..rxLen-1]`.
    Returns `(1<<63) | ((cid&0x7F)<<56) | (rawActive<<48) | (pdpType<<40) | ipv4Be` on active IPv4 success,
    or `(status<<32) | (rawActive<<16) | (pdpType<<8) | err` (bit 63 = 0) on failure. -/
@[export silo_modem_parse_setup_data_v4]
def modemParseSetupDataV4 (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < 91 || len > smd1RxBufMaxLen then return 0
  let s0 ← mcRxRead8 0
  let s1 ← mcRxRead8 1
  if s0 != exynosStartLo || s1 != exynosStartHi then return 0
  let rtype ← mcRxRead8 12
  if rtype != 1 then return 0
  let mid ← readRxLe16 14
  if mid != sitSetupDataCall then return 0
  let err := (← mcRxRead8 22).toUInt64 &&& 0xFF
  let status ← readRxLe16 24
  let cid := (← mcRxRead8 26).toUInt64 &&& 0xFF
  let rawActive := (← mcRxRead8 27).toUInt64 &&& 0xFF
  let pdpType := (← mcRxRead8 28).toUInt64 &&& 0xFF
  let ipBe ← readRxBe32 29
  if err == 0 && status == 0 && (pdpType == 1 || pdpType == 3) && ipBe != 0 then
    return okBit |||
           ((cid &&& 0x7F) <<< 56) |||
           (rawActive <<< 48) |||
           (pdpType <<< 40) |||
           (ipBe &&& 0xFFFFFFFF)
  else
    return ((status &&& 0xFFFF) <<< 32) |||
           (rawActive <<< 16) |||
           (pdpType <<< 8) |||
           err

/-- Parses IPv6 / dual-stack `SIT_SETUP_DATA_CALL (0x0600)` RESP (`sit_pdp_data_call_item` at `+24`)
    in `rx_buf[0..rxLen-1]`. On active IPv6 (`pdpType=2`) or dual-stack (`pdpType=3`) with non-zero IPv6:
      - writes 16 B IPv6 address (`rx[33..48]`) to `tx_buf[0..15]`
      - writes 16 B `dns_v6[0]` (`rx[54..69]`) to `tx_buf[16..31]` when `dnsType` is `2` or `3` (else zeros)
      - returns `okBit | ((cid&0x7F)<<56) | (rawActive<<48) | (pdpType<<40) | (dnsType<<32) | ipv4Be`
        (`ipv4Be` is non-zero only for `pdpType=3`).
    On failure (bit 63 = 0), returns `(status<<32) | (rawActive<<16) | (pdpType<<8) | err`, or `0` if malformed. -/
@[export silo_modem_parse_setup_data_v6]
def modemParseSetupDataV6 (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < 91 || len > smd1RxBufMaxLen then return 0
  let s0 ← mcRxRead8 0
  let s1 ← mcRxRead8 1
  if s0 != exynosStartLo || s1 != exynosStartHi then return 0
  let rtype ← mcRxRead8 12
  if rtype != 1 then return 0
  let mid ← readRxLe16 14
  if mid != sitSetupDataCall then return 0
  let err := (← mcRxRead8 22).toUInt64 &&& 0xFF
  let status ← readRxLe16 24
  let cid := (← mcRxRead8 26).toUInt64 &&& 0xFF
  let rawActive := (← mcRxRead8 27).toUInt64 &&& 0xFF
  let pdpType := (← mcRxRead8 28).toUInt64 &&& 0xFF
  let dnsType := (← mcRxRead8 49).toUInt64 &&& 0xFF
  let v6NonZero ← anyRxNonZeroLoop 33 49
  if err == 0 && status == 0 && (pdpType == 2 || pdpType == 3) && v6NonZero then
    copyRxToTxLoop 33 0 0 16
    if dnsType == 2 || dnsType == 3 then
      copyRxToTxLoop 54 16 0 16
    else
      zeroTxRangeLoop 16 32
    let ipv4Be : UInt64 ← if pdpType == 3 then readRxBe32 29 else pure 0
    return packSetupDataV6Result cid rawActive pdpType dnsType ipv4Be
  else
    return ((status &&& 0xFFFF) <<< 32) |||
           (rawActive <<< 16) |||
           (pdpType <<< 8) |||
           err

/-- Decodes `SIT_IND_NITZ_TIME_RECEIVED (0x0905)` (`RCM_TYPE_IND`, 8 B RCM hdr, payload at `+20`)
    or `SIT_GET_NITZ_TIME (0x0955)` (`RCM_TYPE_RESP`, 12 B RCM hdr, `err==0`, payload at `+24`)
    matching `ProtocolNitzData` in `vendor.radio.protocol.sit.stream.so` verbatim:
      `+0=dstValid, +1=year2(0..99), +2=month(1..12), +3=day(1..31), +4=hour(0..23),`
      `+5=min(0..59), +6=sec(0..59), +7=tzQtr(i8 15-min steps), +8=dstAdj(0..2), +9=dow, +10=mmInfo`.
    Strictly validates framing, channel (`245`/`246`), RCM length, calendar bounds, timezone, and DST.
    Returns `0` on invalid/truncated input, or packed `UInt64`:
      `[63]=1 | [62:56]=year2 | [55:52]=mon | [51:47]=day | [46:42]=hour | [41:36]=min |`
      `[35:30]=sec | [29:22]=tzQtr(i8) | [21:20]=dstAdj | [19]=dstValid | [18:16]=dow |`
      `[15:8]=chId | [7:0]=mmInfo`.
    UTC date/time (`year = 2000 + year2`, `0x0949 yOff = 100 + year2`); local = UTC + `(int8_t)tzQtr * 15m`. -/
@[export silo_modem_parse_nitz_time]
def modemParseNitzTime (rxLen : UInt32) : BaseIO UInt64 := do
  let len := rxLen.toUInt64
  if len < 37 || len > smd1RxBufMaxLen then return 0
  let s0 ← mcRxRead8 0
  let s1 ← mcRxRead8 1
  if s0 != exynosStartLo || s1 != exynosStartHi then return 0
  let hdrLen ← readRxLe16 6
  if hdrLen < 37 || hdrLen > len then return 0
  let ch ← mcRxRead8 8
  if ch != exynosChFmt0 && ch != exynosChFmt1 then return 0
  let rtype ← mcRxRead8 12
  let mid ← readRxLe16 14
  let rcmLen ← readRxLe16 16
  let payOff : UInt64 ←
    if rtype == 2 && mid == sitIndNitzTime then
      if rcmLen < 8 + sitNitzMinPayLen || 12 + rcmLen > hdrLen then return 0
      pure 20
    else if rtype == 1 && mid == sitGetNitzTime then
      if rcmLen < 12 + sitNitzMinPayLen || 12 + rcmLen > hdrLen then return 0
      let err := (← mcRxRead8 22).toUInt64 &&& 0xFF
      if err != 0 then return 0
      pure 24
    else
      return 0
  let dstValid := (← mcRxRead8 payOff.toUInt32).toUInt64 &&& 0xFF
  let year2    := (← mcRxRead8 (payOff + 1).toUInt32).toUInt64 &&& 0xFF
  let mon      := (← mcRxRead8 (payOff + 2).toUInt32).toUInt64 &&& 0xFF
  let day      := (← mcRxRead8 (payOff + 3).toUInt32).toUInt64 &&& 0xFF
  let hour     := (← mcRxRead8 (payOff + 4).toUInt32).toUInt64 &&& 0xFF
  let min      := (← mcRxRead8 (payOff + 5).toUInt32).toUInt64 &&& 0xFF
  let sec      := (← mcRxRead8 (payOff + 6).toUInt32).toUInt64 &&& 0xFF
  let tzQtr    := (← mcRxRead8 (payOff + 7).toUInt32).toUInt64 &&& 0xFF
  let dstAdj   := (← mcRxRead8 (payOff + 8).toUInt32).toUInt64 &&& 0xFF
  let dow      := (← mcRxRead8 (payOff + 9).toUInt32).toUInt64 &&& 0xFF
  let mmInfo   := (← mcRxRead8 (payOff + 10).toUInt32).toUInt64 &&& 0xFF
  if !isValidNitzCalendar year2 mon day hour min sec tzQtr dstAdj then return 0
  return packNitzResult year2 mon day hour min sec tzQtr dstAdj dstValid dow ch.toUInt64 mmInfo

/-! ## 9. Exported Zero-Alloc Carrier Config & UICC Handshake Encoders (5 Exports) -/

/-- Builds `SIT_SET_UICC_SUBSCRIPTION (0x0249)` in `tx_buf[0..24]` (`rcm=13`, `tot=25`). -/
@[export silo_modem_build_uicc_sub]
def modemBuildUiccSub (token enable : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitUiccSubPayLen
  let totalLen := sitReqFrameLen sitUiccSubPayLen
  writeSitReqHdr24 sitSetUiccSub token.toUInt64 sitUiccSubPayLen
  mcTxWrite8 24 (if enable.toUInt64 != 0 then 1 else 0)
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SET_MOBILE_DATA_STATE (0x0625)` in `tx_buf[0..25]` (`rcm=14`, `tot=26`). -/
@[export silo_modem_build_mobile_data]
def modemBuildMobileData (token mobileOn roamOn : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitMobileDataPayLen
  let totalLen := sitReqFrameLen sitMobileDataPayLen
  writeSitReqHdr24 sitSetMobileData token.toUInt64 sitMobileDataPayLen
  mcTxWrite8 24 (if mobileOn.toUInt64 != 0 then 1 else 0)
  mcTxWrite8 25 (if roamOn.toUInt64 != 0 then 1 else 0)
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_SET_DEV_INFO (0x0922)` in `tx_buf[0..66]` (`rcm=55`, `tot=67`):
    `"CellInfo=5,CellIdentity=5,SignalStrength=5\0"`. -/
@[export silo_modem_build_dev_info]
def modemBuildDevInfo (token : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitDevInfoPayLen
  let totalLen := sitReqFrameLen sitDevInfoPayLen
  writeSitReqHdr24 sitSetDevInfo token.toUInt64 sitDevInfoPayLen
  -- "CellInfo=5," (24..34)
  mcTxWrite8 24 0x43; mcTxWrite8 25 0x65; mcTxWrite8 26 0x6C; mcTxWrite8 27 0x6C
  mcTxWrite8 28 0x49; mcTxWrite8 29 0x6E; mcTxWrite8 30 0x66; mcTxWrite8 31 0x6F
  mcTxWrite8 32 0x3D; mcTxWrite8 33 0x35; mcTxWrite8 34 0x2C
  -- "CellIdentity=5," (35..49)
  mcTxWrite8 35 0x43; mcTxWrite8 36 0x65; mcTxWrite8 37 0x6C; mcTxWrite8 38 0x6C
  mcTxWrite8 39 0x49; mcTxWrite8 40 0x64; mcTxWrite8 41 0x65; mcTxWrite8 42 0x6E
  mcTxWrite8 43 0x74; mcTxWrite8 44 0x69; mcTxWrite8 45 0x74; mcTxWrite8 46 0x79
  mcTxWrite8 47 0x3D; mcTxWrite8 48 0x35; mcTxWrite8 49 0x2C
  -- "SignalStrength=5\0" (50..66)
  mcTxWrite8 50 0x53; mcTxWrite8 51 0x69; mcTxWrite8 52 0x67; mcTxWrite8 53 0x6E
  mcTxWrite8 54 0x61; mcTxWrite8 55 0x6C; mcTxWrite8 56 0x53; mcTxWrite8 57 0x74
  mcTxWrite8 58 0x72; mcTxWrite8 59 0x65; mcTxWrite8 60 0x6E; mcTxWrite8 61 0x67
  mcTxWrite8 62 0x74; mcTxWrite8 63 0x68; mcTxWrite8 64 0x3D; mcTxWrite8 65 0x35
  mcTxWrite8 66 0x00
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_OEM_SET_SGC_VAL (0x4605)` in `tx_buf[0..25]` (`rcm=14`, `tot=26`): `"01"`. -/
@[export silo_modem_build_sgc_val]
def modemBuildSgcVal (token : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitSgcValPayLen
  let totalLen := sitReqFrameLen sitSgcValPayLen
  writeSitReqHdr24 sitOemSetSgcVal token.toUInt64 sitSgcValPayLen
  mcTxWrite8 24 0x30
  mcTxWrite8 25 0x31
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

/-- Builds `SIT_OEM_SET_CARRIER_CONFIG_MANIFEST (0x4600)` for `us_tmo_fi`
    in `tx_buf[0..543]` (`rcm=532`, `tot=544`). -/
@[export silo_modem_build_carrier_manifest_fi]
def modemBuildCarrierManifestFi (token : UInt32) : BaseIO UInt64 := do
  let rcmLen   := sitRcmReqLen sitCarrierCfgPayLen
  let totalLen := sitReqFrameLen sitCarrierCfgPayLen
  writeSitReqHdr24 sitOemSetCarrierCfg token.toUInt64 sitCarrierCfgPayLen
  zeroTxRangeLoop 24 totalLen
  writeLe32 24 30
  -- "/vendor/" (28..35)
  mcTxWrite8 28 0x2F; mcTxWrite8 29 0x76; mcTxWrite8 30 0x65; mcTxWrite8 31 0x6E
  mcTxWrite8 32 0x64; mcTxWrite8 33 0x6F; mcTxWrite8 34 0x72; mcTxWrite8 35 0x2F
  -- "firmware/" (36..44)
  mcTxWrite8 36 0x66; mcTxWrite8 37 0x69; mcTxWrite8 38 0x72; mcTxWrite8 39 0x6D
  mcTxWrite8 40 0x77; mcTxWrite8 41 0x61; mcTxWrite8 42 0x72; mcTxWrite8 43 0x65
  mcTxWrite8 44 0x2F
  -- "carrierconfig" (45..57)
  mcTxWrite8 45 0x63; mcTxWrite8 46 0x61; mcTxWrite8 47 0x72; mcTxWrite8 48 0x72
  mcTxWrite8 49 0x69; mcTxWrite8 50 0x65; mcTxWrite8 51 0x72; mcTxWrite8 52 0x63
  mcTxWrite8 53 0x6F; mcTxWrite8 54 0x6E; mcTxWrite8 55 0x66; mcTxWrite8 56 0x69
  mcTxWrite8 57 0x67
  writeLe32 284 20
  -- 20-byte SHA-1: b4 19 49 48 d0 c3 e1 ae d4 8c 91 c2 69 1f 83 f7 5b 5f de 8d (288..307)
  mcTxWrite8 288 0xB4; mcTxWrite8 289 0x19; mcTxWrite8 290 0x49; mcTxWrite8 291 0x48
  mcTxWrite8 292 0xD0; mcTxWrite8 293 0xC3; mcTxWrite8 294 0xE1; mcTxWrite8 295 0xAE
  mcTxWrite8 296 0xD4; mcTxWrite8 297 0x8C; mcTxWrite8 298 0x91; mcTxWrite8 299 0xC2
  mcTxWrite8 300 0x69; mcTxWrite8 301 0x1F; mcTxWrite8 302 0x83; mcTxWrite8 303 0xF7
  mcTxWrite8 304 0x5B; mcTxWrite8 305 0x5F; mcTxWrite8 306 0xDE; mcTxWrite8 307 0x8D
  return okBit ||| ((rcmLen &&& 0xFFFF) <<< 16) ||| (totalLen &&& 0xFFFF)

end SiloModemControl
