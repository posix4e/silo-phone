/-! # SiloTrustyTipc — Pure Lean 4 Trusty Virtio-over-SMC & TIPC Client

Freestanding, zero-alloc, fail-closed Trusty TEE Virtio-over-SMC & TIPC client for
Google Pixel 9 Pro XL (`komodo` / Tensor G4 `zumapro`), modeled verbatim on AOSP:
  - `include/linux/trusty/smcall.h`
  - `drivers/trusty/trusty-virtio.c`
  - `drivers/trusty/trusty-ipc.c` & `ql-tipc` (`tipc_dev.c`)
  - `include/uapi/linux/virtio_ring.h`
  - `include/linux/remoteproc.h` (`resource_table`, `fw_rsc_hdr`, `fw_rsc_vdev`, `fw_rsc_vdev_vring`)

CRITICAL AOSP `smcall.h` Entity-ID Correction:
  - `SMC_ENTITY_TRUSTED_OS     = 50 (0x32)`
  - `SMC_ENTITY_SECURE_MONITOR = 60 (0x3C)`
  - `SMC_FC_GET_VERSION_STR    = SMC_FASTCALL_NR(60, 10) = 0xBC00000A` (live-verified on silicon)
  - `SMC_FC_API_VERSION        = SMC_FASTCALL_NR(60, 11) = 0xBC00000B` (live-verified on silicon)
  - `SMC_SC_RESTART_LAST       = SMC_STDCALL_NR(60, 0)   = 0x3C000000`
  - `SMC_SC_LOCKED_NOP         = SMC_STDCALL_NR(60, 1)   = 0x3C000001`
  - `SMC_SC_RESTART_FIQ        = SMC_STDCALL_NR(60, 2)   = 0x3C000002`
  - `SMC_SC_NOP                = SMC_STDCALL_NR(60, 3)   = 0x3C000003`
  - `SMC_SC_VIRTIO_GET_DESCR   = SMC_STDCALL_NR(50, 20)  = 0x32000014` (entity 50, NOT 60!)
  - `SMC_SC_VIRTIO_START       = SMC_STDCALL_NR(50, 21)  = 0x32000015` (entity 50, NOT 60!)
  - `SMC_SC_VIRTIO_STOP        = SMC_STDCALL_NR(50, 22)  = 0x32000016` (entity 50, NOT 60!)
  - `SMC_SC_VDEV_RESET         = SMC_STDCALL_NR(50, 23)  = 0x32000017` (entity 50, NOT 60!)
  - `SMC_SC_VDEV_KICK_VQ       = SMC_STDCALL_NR(50, 24)  = 0x32000018` (entity 50, NOT 60!)
  - `SMC_NC_VDEV_KICK_VQ       = SMC_STDCALL_NR(50, 25)  = 0x32000019` (API >= 3 NOP arg1)

Safety guarantees (ABSOLUTE):
  - Zero writes to `/persist`, `efs`, KeyMint RPMB, or biometric templates.
  - Zero fingerprint auth/match spoofing; zero TA payloads sent during port probes.
  - Every probe is strictly `CONN_REQ` -> inspect `CONN_RSP` -> immediate `DISC_REQ` (+ `RELEASE`),
    followed by `VDEV_RESET` + `VIRTIO_STOP` so Trusty returns to clean idle state.
  - Fail-closed SMC allowlist and denylist blocking storage/rpmb/keymint/keymaster/gatekeeper/
    persist/efs/weaver/authsecret/keystore port names on generic buffer probes.
  - Strictly validates 4 KiB-aligned EL2 shared DMA buffer within `[0x80000000, 0x100000000)`
    (ensures 32-bit `fw_rsc_vdev_vring.da` never truncates!).
  - Zero new C externs, zero `lean.h` changes, zero heap allocations, zero `Nat`/`Int`/`String`
    in runtime code or exports.
  - Note: `el2_guard_enter` is C-only (`returns_twice`); caller in `pixel_main.c` MUST wrap
    SMC-issuing exports inside `el2_guard_enter(&ctx)` and call `el2_dcache_civac_range(shm, sz)`.
-/

namespace SiloTrustyTipc

/-! ## 1. Narrow Hardware Boundary (0 new C externs, 0 `lean.h` changes) -/

@[extern "el2_smc4"]
opaque smcCall4 (fid arg1 arg2 arg3 : UInt64) : BaseIO UInt64

@[extern "el2_smc8_buf"]
opaque smcCall8Buf (regsPhys : UInt64) : BaseIO UInt64

@[extern "el2_probe_read32"]
opaque probeRead32 (addr : UInt64) : BaseIO UInt32

@[extern "el2_probe_write32"]
opaque probeWrite32 (addr : UInt64) (val : UInt32) : BaseIO UInt32

@[extern "el2_delay_ms"]
opaque delayMs (ms : UInt64) : BaseIO Unit

/-! ## 2. Verbatim AOSP Trusty SMC IDs & Error Codes (`smcall.h`) -/

abbrev okBit : UInt64 := (1 : UInt64) <<< 63
abbrev faultSentinel : UInt32 := 0xDEADFA17

abbrev smcFastcallBit : UInt64 := 0x80000000
abbrev smcEntityTrustedOs : UInt64 := 50     -- 0x32
abbrev smcEntitySecureMonitor : UInt64 := 60 -- 0x3C

abbrev smcFastcallNr (entity fn : UInt64) : UInt64 :=
  smcFastcallBit ||| ((entity &&& 0x3F) <<< 24) ||| (fn &&& 0xFFFF)

abbrev smcStdcallNr (entity fn : UInt64) : UInt64 :=
  ((entity &&& 0x3F) <<< 24) ||| (fn &&& 0xFFFF)

-- Secure Monitor (entity 60 = 0x3C)
abbrev smcFcGetVersionStr  : UInt64 := smcFastcallNr smcEntitySecureMonitor 10 -- 0xBC00000A
abbrev smcFcApiVersion     : UInt64 := smcFastcallNr smcEntitySecureMonitor 11 -- 0xBC00000B
abbrev smcScRestartLast    : UInt64 := smcStdcallNr  smcEntitySecureMonitor 0  -- 0x3C000000
abbrev smcScLockedNop      : UInt64 := smcStdcallNr  smcEntitySecureMonitor 1  -- 0x3C000001
abbrev smcScRestartFiq     : UInt64 := smcStdcallNr  smcEntitySecureMonitor 2  -- 0x3C000002
abbrev smcScNop            : UInt64 := smcStdcallNr  smcEntitySecureMonitor 3  -- 0x3C000003

-- Trusted OS Virtio (entity 50 = 0x32)
abbrev smcScVirtioGetDescr : UInt64 := smcStdcallNr  smcEntityTrustedOs 20     -- 0x32000014
abbrev smcScVirtioStart    : UInt64 := smcStdcallNr  smcEntityTrustedOs 21     -- 0x32000015
abbrev smcScVirtioStop     : UInt64 := smcStdcallNr  smcEntityTrustedOs 22     -- 0x32000016
abbrev smcScVdevReset      : UInt64 := smcStdcallNr  smcEntityTrustedOs 23     -- 0x32000017
abbrev smcScVdevKickVq     : UInt64 := smcStdcallNr  smcEntityTrustedOs 24     -- 0x32000018
abbrev smcNcVdevKickVq     : UInt64 := smcStdcallNr  smcEntityTrustedOs 25     -- 0x32000019

-- ARM FF-A v1.0 (entity 4 = SMC_ENTITY_SHARED_MEMORY, verbatim AOSP `arm_ffa.h`)
abbrev smcFcFfaError      : UInt64 := 0x84000060 -- response opcode only
abbrev smcFcFfaSuccess    : UInt64 := 0x84000061 -- response opcode only
abbrev smcFcFfaVersion    : UInt64 := 0x84000063 -- SMC_FC_FFA_VERSION
abbrev smcFcFfaFeatures   : UInt64 := 0x84000064 -- SMC_FC_FFA_FEATURES
abbrev smcFczFfaRxtxMap   : UInt64 := 0xC4000066 -- SMC_FC64_FFA_RXTX_MAP (ARM64)
abbrev smcFcFfaRxtxUnmap  : UInt64 := 0x84000067 -- SMC_FC_FFA_RXTX_UNMAP
abbrev smcFcFfaIdGet      : UInt64 := 0x84000069 -- SMC_FC_FFA_ID_GET
abbrev smcFcFfaMemShare   : UInt64 := 0x84000073 -- SMC_FC_FFA_MEM_SHARE (32-bit)
abbrev smcFcFfaMemReclaim : UInt64 := 0x84000077 -- SMC_FC_FFA_MEM_RECLAIM

abbrev ffaCurrentVersion  : UInt64 := 0x00010000 -- FF-A v1.0
abbrev ffaRemoteTrustyId  : UInt64 := 0x8000     -- Trusty S-EL1 endpoint ID
abbrev ffaMemAttrWbIs     : UInt64 := 0x2F       -- NORMAL_CACHED_WB (0x2C) | INNER_SHAREABLE (0x03)
abbrev ffaMemPermRw       : UInt64 := 0x02       -- FFA_MEM_PERM_RW (verbatim trusty-mem.c)
abbrev ffaMtdSize         : UInt64 := 80         -- 32B mtd + 16B emad + 16B comp_mrd + 16B cons_mrd
abbrev ffaCompMrdOff      : UInt64 := 48         -- offsetof(ffa_mtd, emad[1])
abbrev ffaPageSize        : UInt64 := 0x1000
abbrev ffaErrNotSupported : UInt64 := 0xFFFFFFFF -- -1
abbrev ffaErrDenied       : UInt64 := 0xFFFFFFFA -- -6

-- Trusty API version constants (`smcall.h`)
abbrev trustyApiVerRestartFiq : UInt64 := 1
abbrev trustyApiVerSmp        : UInt64 := 2
abbrev trustyApiVerSmpNop     : UInt64 := 3
abbrev trustyApiVerPhysMemObj : UInt64 := 4
abbrev trustyApiVerMemObj     : UInt64 := 5

-- Signed 32-bit `SM_ERR_*` return values (as zero-extended 32-bit words)
abbrev smErrUndefinedSmc      : UInt64 := 0xFFFFFFFF -- -1
abbrev smErrInvalidParameters : UInt64 := 0xFFFFFFFE -- -2
abbrev smErrInterrupted       : UInt64 := 0xFFFFFFFD -- -3
abbrev smErrUnexpectedRestart : UInt64 := 0xFFFFFFFC -- -4
abbrev smErrBusy              : UInt64 := 0xFFFFFFFB -- -5
abbrev smErrInternalFailure   : UInt64 := 0xFFFFFFF9 -- -7
abbrev smErrNotSupported      : UInt64 := 0xFFFFFFF8 -- -8
abbrev smErrNotAllowed        : UInt64 := 0xFFFFFFF7 -- -9
abbrev smErrFiqInterrupted    : UInt64 := 0xFFFFFFF4 -- -12
abbrev smErrNopInterrupted    : UInt64 := 0xFFFFFFF2 -- -14
abbrev smErrNopDone           : UInt64 := 0xFFFFFFF1 -- -15

-- Probe failure reason codes (returned when bit63 = 0)
abbrev errBadShm       : UInt64 := 0x01
abbrev errShmAbove4G   : UInt64 := 0x02
abbrev errShmTooSmall  : UInt64 := 0x03
abbrev errApiVerFail   : UInt64 := 0x04
abbrev errGetDescrFail : UInt64 := 0x05
abbrev errBadRscTable  : UInt64 := 0x06
abbrev errNoTipcVdev   : UInt64 := 0x07
abbrev errBadVringCfg  : UInt64 := 0x08
abbrev errVringNoFit   : UInt64 := 0x09
abbrev errStartFail    : UInt64 := 0x0A
abbrev errBadPortId    : UInt64 := 0x0B
abbrev errBadPortName  : UInt64 := 0x0C
abbrev errTxFull       : UInt64 := 0x0D
abbrev errKickFail     : UInt64 := 0x0E
abbrev errRxTimeout    : UInt64 := 0x0F
abbrev errBadConnRsp   : UInt64 := 0x10
abbrev errFaultWrite   : UInt64 := 0x11
abbrev errFfaVersion   : UInt64 := 0x12
abbrev errFfaFeatures  : UInt64 := 0x13
abbrev errFfaIdGet     : UInt64 := 0x14
abbrev errFfaRxtxMap   : UInt64 := 0x15
abbrev errFfaMemShare  : UInt64 := 0x16
abbrev errBadReqLen    : UInt64 := 0x17
abbrev errTxTimeout    : UInt64 := 0x18
abbrev errBadReply     : UInt64 := 0x19

/-! ## 3. Verbatim Remoteproc / Virtio Ring / Trusty IPC Constants -/

-- `include/linux/remoteproc.h`
abbrev rscVdev          : UInt64 := 3
abbrev virtioIdTipc     : UInt64 := 13
abbrev fwRscHdrSize     : UInt64 := 4    -- u32 type
abbrev fwRscVdevSize    : UInt64 := 24   -- id, notifyid, dfeatures, gfeatures, config_len, status/num/res[2]
abbrev fwRscVringSize   : UInt64 := 20   -- da, align, num, notifyid, reserved
abbrev rscTableHdrSize  : UInt64 := 16   -- ver, num, reserved[2]

-- Virtio device status bits (`virtio_config.h`)
abbrev virtioStatusAck      : UInt64 := 1
abbrev virtioStatusDriver   : UInt64 := 2
abbrev virtioStatusDriverOk : UInt64 := 4
abbrev virtioStatusReady    : UInt64 := 7 -- ACK | DRIVER | DRIVER_OK

-- `include/uapi/linux/virtio_ring.h`
abbrev vringDescSize    : UInt64 := 16   -- addr:u64, len:u32, flags:u16, next:u16
abbrev vringDescFNext   : UInt64 := 1
abbrev vringDescFWrite  : UInt64 := 2    -- device-writable (RX vring0)
abbrev vringAvailHdrSz  : UInt64 := 4    -- flags:u16, idx:u16
abbrev vringUsedHdrSz   : UInt64 := 4    -- flags:u16, idx:u16
abbrev vringUsedElemSz  : UInt64 := 8    -- id:u32, len:u32
abbrev vringVqRx        : UInt64 := 0    -- vqs[0] = vds->rxvq
abbrev vringVqTx        : UInt64 := 1    -- vqs[1] = vds->txvq

-- `drivers/trusty/trusty-ipc.c` & `ql-tipc`
abbrev tipcCtrlAddr      : UInt64 := 53
abbrev tipcAnyAddr       : UInt64 := 0xFFFFFFFF
abbrev tipcMinLocalAddr  : UInt64 := 1024
abbrev tipcMaxSrvNameLen : UInt64 := 256
abbrev tipcMsgHdrSize    : UInt64 := 16  -- src:u32, dst:u32, reserved:u32, len:u16, flags:u16
abbrev tipcCtrlMsgHdrSz  : UInt64 := 8   -- type:u32, body_len:u32
abbrev tipcConnRspBodySz : UInt64 := 20  -- target, status, remote, max_msg_size, max_msg_cnt
abbrev tipcDiscReqBodySz : UInt64 := 4   -- target:u32
abbrev tipcReleaseBodySz : UInt64 := 8   -- id:u64 (verbatim tipc_virtio_dev.c)

abbrev tipcCtrlGoOnline  : UInt64 := 1
abbrev tipcCtrlGoOffline : UInt64 := 2
abbrev tipcCtrlConnReq   : UInt64 := 3
abbrev tipcCtrlConnRsp   : UInt64 := 4
abbrev tipcCtrlDiscReq   : UInt64 := 5
abbrev tipcCtrlRelease   : UInt64 := 6

-- Fixed 4 KiB-aligned EL2 shared DMA buffer partition (min 0xD000 = 52 KiB, recommended 0x10000 = 64 KiB)
abbrev shmDramMin        : UInt64 := 0x80000000
abbrev shmDramMax32      : UInt64 := 0x100000000 -- strictly < 4 GiB so fw_rsc_vdev_vring.da fits u32
abbrev shmMinSize        : UInt64 := 0x0000D000  -- 52 KiB (v4 + FF-A v1.0)
abbrev shmDescrOff       : UInt64 := 0x00000000  -- 4 KiB resource_table (1 page)
abbrev shmDescrSize      : UInt64 := 0x00001000
abbrev shmVring0Off      : UInt64 := 0x00001000  -- 8 KiB RX vring (2 pages, num<=64 @ align=4096)
abbrev shmVring1Off      : UInt64 := 0x00003000  -- 8 KiB TX vring (2 pages, num<=64 @ align=4096)
abbrev shmVringRegionSz  : UInt64 := 0x00002000
abbrev shmRxBufOff       : UInt64 := 0x00005000  -- v4: 16x512B; v5: rx0(4K@0x5000) + rx1(4K@0x6000)
abbrev shmRx0Off         : UInt64 := 0x00005000  -- 4 KiB RX page 0
abbrev shmRx1Off         : UInt64 := 0x00006000  -- 4 KiB RX page 1
abbrev shmTxBufOff       : UInt64 := 0x00007000  -- v4: 16x512B; v5: tx0(4K@0x7000) + tx1(4K@0x8000)
abbrev shmTx0Off         : UInt64 := 0x00007000  -- 4 KiB TX page 0
abbrev shmTx1Off         : UInt64 := 0x00008000  -- 4 KiB TX page 1
abbrev shmSlotSize       : UInt64 := 0x00000200  -- 512 B per slot (v4)
abbrev shmMaxSlots       : UInt64 := 16
abbrev shmV5MaxVringNum  : UInt64 := 64
abbrev shmScratchOff     : UInt64 := 0x00009000  -- 4 KiB status / parsed CONN_RSP / sweep results
abbrev shmSweepOff       : UInt64 := 0x00009100  -- per-port status words (4 B each)
abbrev shmCallerOff      : UInt64 := 0x00009200  -- caller staging region [0x9200, 0xA000) (3584 B)
abbrev shmCallerEnd      : UInt64 := 0x0000A000
abbrev shmMaxHwmgrLen    : UInt64 := 1024        -- max TIPC payload len in hwmgr call
abbrev shmFfaTxOff       : UInt64 := 0x0000A000  -- 4 KiB FF-A TX buffer (1 page)
abbrev shmFfaRxOff       : UInt64 := 0x0000B000  -- 4 KiB FF-A RX buffer (1 page)
abbrev shmSmc8Off        : UInt64 := 0x0000C000  -- 64 B smc8 register frame (8 x u64)
abbrev shmFfaDiagOff     : UInt64 := 0x0000C100  -- 256 B FF-A state/diagnostic words

/-! ## 4. Pure Protocol, Layout, SMC Allowlist & Port Safety Helpers -/

def smcIdByKind (kind : UInt64) : UInt64 :=
  if kind == 0 then smcFcGetVersionStr
  else if kind == 1 then smcFcApiVersion
  else if kind == 2 then smcScRestartLast
  else if kind == 3 then smcScLockedNop
  else if kind == 4 then smcScRestartFiq
  else if kind == 5 then smcScNop
  else if kind == 6 then smcScVirtioGetDescr
  else if kind == 7 then smcScVirtioStart
  else if kind == 8 then smcScVirtioStop
  else if kind == 9 then smcScVdevReset
  else if kind == 10 then smcScVdevKickVq
  else if kind == 11 then smcNcVdevKickVq
  else 0

def isTrustySmcAllowed (fid : UInt64) : Bool :=
  fid == smcFcGetVersionStr ||
  fid == smcFcApiVersion ||
  fid == smcScRestartLast ||
  fid == smcScLockedNop ||
  fid == smcScRestartFiq ||
  fid == smcScNop ||
  fid == smcScVirtioGetDescr ||
  fid == smcScVirtioStart ||
  fid == smcScVirtioStop ||
  fid == smcScVdevReset ||
  fid == smcScVdevKickVq ||
  fid == smcFcFfaVersion ||
  fid == smcFcFfaFeatures ||
  fid == smcFczFfaRxtxMap ||
  fid == smcFcFfaRxtxUnmap ||
  fid == smcFcFfaIdGet ||
  fid == smcFcFfaMemShare ||
  fid == smcFcFfaMemReclaim

def ffaMtdWord0 (senderId : UInt64) : UInt64 :=
  (ffaMemAttrWbIs <<< 16) ||| (senderId &&& 0xFFFF)

def ffaEmadWord0 (endpointId : UInt64) : UInt64 :=
  (ffaMemPermRw <<< 16) ||| (endpointId &&& 0xFFFF)

def isPowerOfTwo (x : UInt64) : Bool :=
  x != 0 && (x &&& (x - 1)) == 0

def alignUp (x align : UInt64) : UInt64 :=
  let mask := align - 1
  (x + mask) &&& (mask ^^^ 0xFFFFFFFFFFFFFFFF)

/-- Verbatim `include/uapi/linux/virtio_ring.h` offsets for `num` descriptors and `align`. -/
def vringAvailOff (num : UInt64) : UInt64 :=
  num <<< 4 -- 16 * num

def vringUsedOff (num align : UInt64) : UInt64 :=
  -- alignUp(16*num + 4 + 2*num + 2, align)
  alignUp ((num <<< 4) + (num <<< 1) + 6) align

def vringTotalSize (num align : UInt64) : UInt64 :=
  let used := vringUsedOff num align
  -- vring_size = used + alignUp(4 + 8*num + 2, align)
  used + alignUp ((num <<< 3) + 6) align

def validateVringParams (num align : UInt64) : Bool :=
  isPowerOfTwo num && num >= 1 && num <= 256 &&
  isPowerOfTwo align && align >= 4 && align <= 4096

def packVringLayout (num align : UInt64) : UInt64 :=
  if validateVringParams num align then
    let av := vringAvailOff num
    let us := vringUsedOff num align
    let sz := vringTotalSize num align
    okBit ||| ((us &&& 0xFFFF) <<< 32) ||| ((av &&& 0xFFFF) <<< 16) ||| (sz &&& 0xFFFF)
  else 0

def validateShmBuf (phys : UInt64) (sz : UInt64) : UInt64 :=
  if (phys &&& 0xFFF) != 0 || phys < shmDramMin then errBadShm
  else if phys >= shmDramMax32 then errShmAbove4G
  else if sz < shmMinSize then errShmTooSmall
  else
    let endPa := phys + sz
    if endPa < phys || endPa > shmDramMax32 then errShmAbove4G
    else 0

def packTipcCtrlHdr (msgType bodyLen : UInt64) : UInt64 :=
  if msgType >= tipcCtrlGoOnline && msgType <= tipcCtrlRelease && bodyLen <= tipcMaxSrvNameLen then
    ((bodyLen &&& 0xFFFFFFFF) <<< 32) ||| (msgType &&& 0xFFFFFFFF)
  else 0

def tipcMsgHdrWord3 (payloadLen flags : UInt64) : UInt64 :=
  ((flags &&& 0xFFFF) <<< 16) ||| (payloadLen &&& 0xFFFF)

def isSmErr (w0 : UInt64) : Bool :=
  ((w0 &&& 0xFFFFFFFF) >>> 31) != 0

def isSmInterrupted (w0 : UInt64) : Bool :=
  let v := w0 &&& (0xFFFFFFFF : UInt64)
  v == smErrInterrupted || v == smErrFiqInterrupted

def isPortIdValid (portId : UInt64) : Bool :=
  portId <= 7

/-- Port ID 0 (`com.android.trusty.gsa.hwmgr.aoc`) is VERIFIED from Tensor GSA driver.
    Port IDs 1..7 are CANDIDATE `QFS4008` fingerprint names (unverified on komodo vendor image). -/
def isPortIdVerified (portId : UInt64) : Bool :=
  portId == 0

def portNameLen (portId : UInt64) : UInt64 :=
  if portId == 0 then 32      -- "com.android.trusty.gsa.hwmgr.aoc" (VERIFIED)
  else if portId == 1 then 30 -- "com.android.trusty.fingerprint" (CANDIDATE)
  else if portId == 2 then 41 -- "com.android.trusty.biometrics.fingerprint" (CANDIDATE)
  else if portId == 3 then 37 -- "com.google.android.trusty.fingerprint" (CANDIDATE)
  else if portId == 4 then 39 -- "com.qualcomm.qti.biometrics.fingerprint" (CANDIDATE)
  else if portId == 5 then 20 -- "com.qualcomm.qti.qbt" (CANDIDATE)
  else if portId == 6 then 22 -- "com.android.trusty.qbt" (CANDIDATE)
  else if portId == 7 then 21 -- "com.android.trusty.fp" (CANDIDATE)
  else 0

/-- Returns LE32 word `idx` (0..10) for built-in port `portId` (NUL-padded). -/
def portNameWord (portId idx : UInt64) : UInt64 :=
  if portId == 0 then -- "com.android.trusty.gsa.hwmgr.aoc" (VERIFIED, 32 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x72646e61
    else if idx == 2 then 0x2e64696f
    else if idx == 3 then 0x73757274
    else if idx == 4 then 0x672e7974
    else if idx == 5 then 0x682e6173
    else if idx == 6 then 0x72676d77
    else if idx == 7 then 0x636f612e
    else 0
  else if portId == 1 then -- "com.android.trusty.fingerprint" (CANDIDATE, 30 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x72646e61
    else if idx == 2 then 0x2e64696f
    else if idx == 3 then 0x73757274
    else if idx == 4 then 0x662e7974
    else if idx == 5 then 0x65676e69
    else if idx == 6 then 0x69727072
    else if idx == 7 then 0x0000746e
    else 0
  else if portId == 2 then -- "com.android.trusty.biometrics.fingerprint" (CANDIDATE, 41 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x72646e61
    else if idx == 2 then 0x2e64696f
    else if idx == 3 then 0x73757274
    else if idx == 4 then 0x622e7974
    else if idx == 5 then 0x656d6f69
    else if idx == 6 then 0x63697274
    else if idx == 7 then 0x69662e73
    else if idx == 8 then 0x7265676e
    else if idx == 9 then 0x6e697270
    else if idx == 10 then 0x00000074
    else 0
  else if portId == 3 then -- "com.google.android.trusty.fingerprint" (CANDIDATE, 37 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x676f6f67
    else if idx == 2 then 0x612e656c
    else if idx == 3 then 0x6f72646e
    else if idx == 4 then 0x742e6469
    else if idx == 5 then 0x74737572
    else if idx == 6 then 0x69662e79
    else if idx == 7 then 0x7265676e
    else if idx == 8 then 0x6e697270
    else if idx == 9 then 0x00000074
    else 0
  else if portId == 4 then -- "com.qualcomm.qti.biometrics.fingerprint" (CANDIDATE, 39 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x6c617571
    else if idx == 2 then 0x6d6d6f63
    else if idx == 3 then 0x6974712e
    else if idx == 4 then 0x6f69622e
    else if idx == 5 then 0x7274656d
    else if idx == 6 then 0x2e736369
    else if idx == 7 then 0x676e6966
    else if idx == 8 then 0x72707265
    else if idx == 9 then 0x00746e69
    else 0
  else if portId == 5 then -- "com.qualcomm.qti.qbt" (CANDIDATE, 20 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x6c617571
    else if idx == 2 then 0x6d6d6f63
    else if idx == 3 then 0x6974712e
    else if idx == 4 then 0x7462712e
    else 0
  else if portId == 6 then -- "com.android.trusty.qbt" (CANDIDATE, 22 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x72646e61
    else if idx == 2 then 0x2e64696f
    else if idx == 3 then 0x73757274
    else if idx == 4 then 0x712e7974
    else if idx == 5 then 0x00007462
    else 0
  else if portId == 7 then -- "com.android.trusty.fp" (CANDIDATE, 21 B)
    if idx == 0 then 0x2e6d6f63
    else if idx == 1 then 0x72646e61
    else if idx == 2 then 0x2e64696f
    else if idx == 3 then 0x73757274
    else if idx == 4 then 0x662e7974
    else if idx == 5 then 0x00000070
    else 0
  else 0

def asciiLower (c : UInt64) : UInt64 :=
  if c >= 0x41 && c <= 0x5A then c + 0x20 else c

def isPortAsciiChar (c : UInt64) : Bool :=
  (c >= 0x30 && c <= 0x39) || -- '0'..'9'
  (c >= 0x41 && c <= 0x5A) || -- 'A'..'Z'
  (c >= 0x61 && c <= 0x7A) || -- 'a'..'z'
  c == 0x2E || c == 0x5F || c == 0x2D -- '.', '_', '-'

def log2Pow2 (x : UInt64) : UInt64 :=
  if x == 4 then 2
  else if x == 8 then 3
  else if x == 16 then 4
  else if x == 32 then 5
  else if x == 64 then 6
  else if x == 128 then 7
  else if x == 256 then 8
  else if x == 512 then 9
  else if x == 1024 then 10
  else if x == 2048 then 11
  else if x == 4096 then 12
  else 0

def isForbiddenSubChar (patId pos : UInt64) : UInt64 :=
  if patId == 0 then -- "storage" (7)
    if pos == 0 then 0x73 else if pos == 1 then 0x74 else if pos == 2 then 0x6F
    else if pos == 3 then 0x72 else if pos == 4 then 0x61 else if pos == 5 then 0x67
    else if pos == 6 then 0x65 else 0
  else if patId == 1 then -- "rpmb" (4)
    if pos == 0 then 0x72 else if pos == 1 then 0x70 else if pos == 2 then 0x6D
    else if pos == 3 then 0x62 else 0
  else if patId == 2 then -- "keymint" (7)
    if pos == 0 then 0x6B else if pos == 1 then 0x65 else if pos == 2 then 0x79
    else if pos == 3 then 0x6D else if pos == 4 then 0x69 else if pos == 5 then 0x6E
    else if pos == 6 then 0x74 else 0
  else if patId == 3 then -- "keymaster" (9)
    if pos == 0 then 0x6B else if pos == 1 then 0x65 else if pos == 2 then 0x79
    else if pos == 3 then 0x6D else if pos == 4 then 0x61 else if pos == 5 then 0x73
    else if pos == 6 then 0x74 else if pos == 7 then 0x65 else if pos == 8 then 0x72
    else 0
  else if patId == 4 then -- "gatekeeper" (10)
    if pos == 0 then 0x67 else if pos == 1 then 0x61 else if pos == 2 then 0x74
    else if pos == 3 then 0x65 else if pos == 4 then 0x6B else if pos == 5 then 0x65
    else if pos == 6 then 0x65 else if pos == 7 then 0x70 else if pos == 8 then 0x65
    else if pos == 9 then 0x72 else 0
  else if patId == 5 then -- "persist" (7)
    if pos == 0 then 0x70 else if pos == 1 then 0x65 else if pos == 2 then 0x72
    else if pos == 3 then 0x73 else if pos == 4 then 0x69 else if pos == 5 then 0x73
    else if pos == 6 then 0x74 else 0
  else if patId == 6 then -- "efs" (3)
    if pos == 0 then 0x65 else if pos == 1 then 0x66 else if pos == 2 then 0x73 else 0
  else if patId == 7 then -- "weaver" (6)
    if pos == 0 then 0x77 else if pos == 1 then 0x65 else if pos == 2 then 0x61
    else if pos == 3 then 0x76 else if pos == 4 then 0x65 else if pos == 5 then 0x72 else 0
  else if patId == 8 then -- "authsecret" (10)
    if pos == 0 then 0x61 else if pos == 1 then 0x75 else if pos == 2 then 0x74
    else if pos == 3 then 0x68 else if pos == 4 then 0x73 else if pos == 5 then 0x65
    else if pos == 6 then 0x63 else if pos == 7 then 0x72 else if pos == 8 then 0x65
    else if pos == 9 then 0x74 else 0
  else if patId == 9 then -- "keystore" (8)
    if pos == 0 then 0x6B else if pos == 1 then 0x65 else if pos == 2 then 0x79
    else if pos == 3 then 0x73 else if pos == 4 then 0x74 else if pos == 5 then 0x6F
    else if pos == 6 then 0x72 else if pos == 7 then 0x65 else 0
  else 0

def forbiddenSubLen (patId : UInt64) : UInt64 :=
  if patId == 0 then 7
  else if patId == 1 then 4
  else if patId == 2 then 7
  else if patId == 3 then 9
  else if patId == 4 then 10
  else if patId == 5 then 7
  else if patId == 6 then 3
  else if patId == 7 then 6
  else if patId == 8 then 10
  else if patId == 9 then 8
  else 0

def packConnRspMeta (status remote maxMsgCnt maxMsgSize : UInt64) : UInt64 :=
  let parsedBit : UInt64 := (1 : UInt64) <<< 62
  let okConn : UInt64 := if (status &&& 0xFFFFFFFF) == 0 then okBit else 0
  let rem14 := remote &&& 0x3FFF
  let cnt8 := if maxMsgCnt > 255 then 255 else maxMsgCnt
  let _ := maxMsgSize
  okConn ||| parsedBit ||| (rem14 <<< 48) ||| (cnt8 <<< 40) ||| (status &&& 0xFFFFFFFF)

def validateHwmgrSlice (shmPhys shmSize reqOff reqLen rspOff rspCap : UInt64) : UInt64 :=
  let sErr := validateShmBuf shmPhys shmSize
  if sErr != 0 then sErr
  else if reqLen == 0 || reqLen > shmMaxHwmgrLen then errBadReqLen
  else if reqOff < shmCallerOff || reqOff + reqLen < reqOff || reqOff + reqLen > shmCallerEnd then errBadReqLen
  else if rspCap == 0 then 0
  else if rspCap > shmMaxHwmgrLen then errBadReqLen
  else if rspOff < shmCallerOff || rspOff + rspCap < rspOff || rspOff + rspCap > shmCallerEnd then errBadReqLen
  else 0

def packHwmgrReplyMeta (gotReply remote rspLen low32 : UInt64) : UInt64 :=
  let repBit : UInt64 := if gotReply != 0 then (1 : UInt64) <<< 62 else 0
  okBit ||| repBit ||| ((remote &&& 0x3FFF) <<< 48) ||| ((rspLen &&& 0xFFFF) <<< 32) ||| (low32 &&& 0xFFFFFFFF)

/-! ## 5. Fail-Closed DMA Memory & SMC Helpers -/

private def dmaRead32 (addr : UInt64) : BaseIO UInt32 :=
  probeRead32 addr

private def dmaWrite32 (addr : UInt64) (val : UInt64) : BaseIO Bool := do
  let rc ← probeWrite32 addr val.toUInt32
  return rc.toUInt64 == 0

private def dmaRead64 (addr : UInt64) : BaseIO UInt64 := do
  let lo ← dmaRead32 addr
  let hi ← dmaRead32 (addr + 4)
  return lo.toUInt64 ||| (hi.toUInt64 <<< 32)

private def dmaWrite64 (addr : UInt64) (val : UInt64) : BaseIO Bool := do
  let ok0 ← dmaWrite32 addr (val &&& 0xFFFFFFFF)
  let ok1 ← dmaWrite32 (addr + 4) (val >>> 32)
  return ok0 && ok1

private def dmaRead8 (addr : UInt64) : BaseIO UInt64 := do
  let base := addr &&& 0xFFFFFFFFFFFFFFFC
  let sh := (addr &&& 3) <<< 3
  let w ← probeRead32 base
  return (w.toUInt64 >>> sh) &&& 0xFF

private def dmaWrite16 (addr : UInt64) (val : UInt64) : BaseIO Bool := do
  let base := addr &&& 0xFFFFFFFFFFFFFFFC
  let cur ← probeRead32 base
  let cur64 := cur.toUInt64
  let nv :=
    if (addr &&& 2) == 0 then (cur64 &&& 0xFFFF0000) ||| (val &&& 0xFFFF)
    else (cur64 &&& (0x0000FFFF : UInt64)) ||| ((val &&& (0xFFFF : UInt64)) <<< 16)
  dmaWrite32 base nv

private def dmaRead16 (addr : UInt64) : BaseIO UInt64 := do
  let base := addr &&& 0xFFFFFFFFFFFFFFFC
  let w ← probeRead32 base
  if (addr &&& 2) == 0 then return w.toUInt64 &&& 0xFFFF
  else return (w.toUInt64 >>> 16) &&& 0xFFFF

private def dmaWrite8 (addr : UInt64) (val : UInt64) : BaseIO Bool := do
  let base := addr &&& 0xFFFFFFFFFFFFFFFC
  let sh := (addr &&& 3) <<< 3
  let cur ← probeRead32 base
  let mask := ((0xFF : UInt64) <<< sh) ^^^ 0xFFFFFFFF
  let nv := (cur.toUInt64 &&& mask) ||| ((val &&& 0xFF) <<< sh)
  dmaWrite32 base nv

private partial def zeroWordsLoop (addr count : UInt64) : BaseIO Bool := do
  if count == 0 then return true
  let ok ← dmaWrite32 addr 0
  if !ok then return false
  zeroWordsLoop (addr + 4) (count - 1)

private def dmaZeroRange (addr bytes : UInt64) : BaseIO Bool :=
  zeroWordsLoop addr (bytes >>> 2)

/-- Strict fail-closed SMC gate: refuses any SMC outside the verified Trusty allowlist. -/
private def guardedSmc (fid a1 a2 a3 : UInt64) : BaseIO UInt64 := do
  if !isTrustySmcAllowed fid then return smErrNotAllowed
  smcCall4 fid a1 a2 a3

private partial def trustyStdCallLoop (fid a1 a2 a3 rem : UInt64) : BaseIO UInt64 := do
  let r ← guardedSmc fid a1 a2 a3
  if !isSmInterrupted r || rem == 0 then return r
  let contFid := if (r &&& 0xFFFFFFFF) == smErrFiqInterrupted then smcScRestartFiq else smcScRestartLast
  trustyStdCallLoop contFid 0 0 0 (rem - 1)

private def trustyStdCall (fid a1 a2 a3 : UInt64) : BaseIO UInt64 :=
  trustyStdCallLoop fid a1 a2 a3 8

/-- Fail-closed 8-register SMCCC call backed by `shmPhys + shmSmc8Off`. -/
private def guardedSmc8 (shmPhys r0 r1 r2 r3 : UInt64) : BaseIO UInt64 := do
  if !isTrustySmcAllowed r0 then return smcFcFfaError
  let base := shmPhys + shmSmc8Off
  let _ ← dmaWrite64 (base + 0)  r0
  let _ ← dmaWrite64 (base + 8)  r1
  let _ ← dmaWrite64 (base + 16) r2
  let _ ← dmaWrite64 (base + 24) r3
  let _ ← dmaWrite64 (base + 32) 0
  let _ ← dmaWrite64 (base + 40) 0
  let _ ← dmaWrite64 (base + 48) 0
  let _ ← dmaWrite64 (base + 56) 0
  smcCall8Buf base

private def ffaSetDiag (shmPhys step err : UInt64) : BaseIO Unit := do
  let d := shmPhys + shmFfaDiagOff
  let _ ← dmaWrite32 (d + 0x08) step
  let _ ← dmaWrite32 (d + 0x0C) err

private def ffaUnmap (shmPhys : UInt64) : BaseIO Unit := do
  let _ ← guardedSmc8 shmPhys smcFcFfaRxtxUnmap 0 0 0

private def ffaReclaim (shmPhys handle : UInt64) : BaseIO Unit := do
  if handle != 0 then
    let _ ← guardedSmc8 shmPhys smcFcFfaMemReclaim (handle &&& 0xFFFFFFFF) (handle >>> 32) 0

/-- Initializes FF-A v1.0 RX/TX mailbox for `shmPhys + 0xA000/0xB000`.
    Returns `(0)` on success (writes `ffaVer` at `+0x00`, `localId` at `+0x04`),
    or non-zero `errFfa*` code (writes `ffaStep` at `+0x08`, `ffaErr` at `+0x0C`). -/
private def ffaInit (shmPhys : UInt64) : BaseIO UInt64 := do
  let diag := shmPhys + shmFfaDiagOff
  let smc8 := shmPhys + shmSmc8Off
  let _ ← dmaZeroRange diag 0x60
  -- 1. FFA_VERSION(1.0)
  let r0v ← guardedSmc8 shmPhys smcFcFfaVersion ffaCurrentVersion 0 0
  let _ ← dmaWrite32 (diag + 0x00) (r0v &&& 0xFFFFFFFF)
  if ((r0v >>> 16) &&& 0x7FFF) != 1 then
    ffaSetDiag shmPhys 1 r0v
    return errFfaVersion
  -- 2. FFA_FEATURES(SMC_FC_FFA_MEM_SHARE)
  let r0f ← guardedSmc8 shmPhys smcFcFfaFeatures smcFcFfaMemShare 0 0
  if (r0f &&& 0xFFFFFFFF) != smcFcFfaSuccess then
    let e2 ← dmaRead64 (smc8 + 16)
    ffaSetDiag shmPhys 2 e2
    return errFfaFeatures
  -- 3. FFA_ID_GET
  let r0i ← guardedSmc8 shmPhys smcFcFfaIdGet 0 0 0
  if (r0i &&& 0xFFFFFFFF) != smcFcFfaSuccess then
    let e3 ← dmaRead64 (smc8 + 16)
    ffaSetDiag shmPhys 3 e3
    return errFfaIdGet
  let id2 ← dmaRead64 (smc8 + 16)
  let localId := id2 &&& 0xFFFF
  let _ ← dmaWrite32 (diag + 0x04) localId
  -- 4. FFA_RXTX_MAP_64 (1 x 4 KiB tx, 1 x 4 KiB rx); retry once after UNMAP if DENIED (-6)
  let txPa := shmPhys + shmFfaTxOff
  let rxPa := shmPhys + shmFfaRxOff
  let r0m ← guardedSmc8 shmPhys smcFczFfaRxtxMap txPa rxPa 1
  if (r0m &&& 0xFFFFFFFF) == smcFcFfaSuccess then
    return 0
  let e4a ← dmaRead64 (smc8 + 16)
  if (r0m &&& 0xFFFFFFFF) == smcFcFfaError && (e4a &&& 0xFFFFFFFF) == ffaErrDenied then
    ffaUnmap shmPhys
    let r0m2 ← guardedSmc8 shmPhys smcFczFfaRxtxMap txPa rxPa 1
    if (r0m2 &&& 0xFFFFFFFF) == smcFcFfaSuccess then
      return 0
    let e4b ← dmaRead64 (smc8 + 16)
    ffaSetDiag shmPhys 4 e4b
    return errFfaRxtxMap
  ffaSetDiag shmPhys 4 e4a
  return errFfaRxtxMap

/-- Shares a contiguous 4 KiB-aligned region via `SMC_FC_FFA_MEM_SHARE` (80B v1.0 `ffa_mtd`).
    Writes the returned 64-bit FF-A handle to `shmPhys + shmFfaDiagOff + diagOff`.
    Returns `0` on success, `errFfaMemShare` on failure. -/
private def ffaShareRegion
    (shmPhys localId regionPhys pageCount diagOff : UInt64) : BaseIO UInt64 := do
  let tx := shmPhys + shmFfaTxOff
  let smc8 := shmPhys + shmSmc8Off
  let okZ ← dmaZeroRange tx ffaMtdSize
  if !okZ then
    ffaSetDiag shmPhys 5 errFaultWrite
    return errFaultWrite
  -- struct ffa_mtd (32 B at +0)
  let ok0 ← dmaWrite32 (tx + 0)  (ffaMtdWord0 localId)
  let ok1 ← dmaWrite32 (tx + 28) 1 -- emad_count = 1
  -- struct ffa_emad[0] (16 B at +32)
  let ok2 ← dmaWrite32 (tx + 32) (ffaEmadWord0 ffaRemoteTrustyId)
  let ok3 ← dmaWrite32 (tx + 36) ffaCompMrdOff
  -- struct ffa_comp_mrd (16 B at +48)
  let ok4 ← dmaWrite32 (tx + 48) pageCount
  let ok5 ← dmaWrite32 (tx + 52) 1 -- address_range_count = 1
  -- struct ffa_cons_mrd[0] (16 B at +64)
  let ok6 ← dmaWrite64 (tx + 64) regionPhys
  let ok7 ← dmaWrite32 (tx + 72) pageCount
  if !(ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7) then
    ffaSetDiag shmPhys 5 errFaultWrite
    return errFaultWrite
  let r0 ← guardedSmc8 shmPhys smcFcFfaMemShare ffaMtdSize ffaMtdSize 0
  if (r0 &&& 0xFFFFFFFF) != smcFcFfaSuccess then
    let e5 ← dmaRead64 (smc8 + 16)
    ffaSetDiag shmPhys 5 e5
    return errFfaMemShare
  let hLo ← dmaRead64 (smc8 + 16)
  let hHi ← dmaRead64 (smc8 + 24)
  let handle : UInt64 := (hLo &&& (0xFFFFFFFF : UInt64)) ||| ((hHi &&& (0xFFFFFFFF : UInt64)) <<< 32)
  let _ ← dmaWrite64 (shmPhys + shmFfaDiagOff + diagOff) handle
  return 0

private def ffaReclaimAll (shmPhys : UInt64) : BaseIO Unit := do
  let d := shmPhys + shmFfaDiagOff
  let h6 ← dmaRead64 (d + 0x40)
  let h5 ← dmaRead64 (d + 0x38)
  let h4 ← dmaRead64 (d + 0x30)
  let h3 ← dmaRead64 (d + 0x28)
  let h2 ← dmaRead64 (d + 0x20)
  let h1 ← dmaRead64 (d + 0x18)
  let h0 ← dmaRead64 (d + 0x10)
  ffaReclaim shmPhys h6
  ffaReclaim shmPhys h5
  ffaReclaim shmPhys h4
  ffaReclaim shmPhys h3
  ffaReclaim shmPhys h2
  ffaReclaim shmPhys h1
  ffaReclaim shmPhys h0
  ffaUnmap shmPhys

private partial def matchSubAt (addr nameLen patId pos pLen : UInt64) : BaseIO Bool := do
  if pos == pLen then return true
  let c ← dmaRead8 (addr + pos)
  if asciiLower c != isForbiddenSubChar patId pos then return false
  matchSubAt addr nameLen patId (pos + 1) pLen

private partial def scanPatAt (addr nameLen patId off pLen : UInt64) : BaseIO Bool := do
  if off + pLen > nameLen then return false
  let m ← matchSubAt (addr + off) nameLen patId 0 pLen
  if m then return true
  scanPatAt addr nameLen patId (off + 1) pLen

private partial def anyForbiddenPat (addr nameLen patId : UInt64) : BaseIO Bool := do
  if patId >= 10 then return false
  let pLen := forbiddenSubLen patId
  let hit ← scanPatAt addr nameLen patId 0 pLen
  if hit then return true
  anyForbiddenPat addr nameLen (patId + 1)

private partial def allPortCharsValid (addr idx nameLen : UInt64) : BaseIO Bool := do
  if idx == nameLen then return true
  let c ← dmaRead8 (addr + idx)
  if !isPortAsciiChar c then return false
  allPortCharsValid addr (idx + 1) nameLen

private def checkPortNameBufSafe (shmPhys shmSize nameOff nameLen : UInt64) : BaseIO Bool := do
  if validateShmBuf shmPhys shmSize != 0 then return false
  if nameLen == 0 || nameLen > 64 then return false
  let endOff := nameOff + nameLen
  if endOff < nameOff || endOff > shmSize then return false
  let addr := shmPhys + nameOff
  let okChars ← allPortCharsValid addr 0 nameLen
  if !okChars then return false
  let bad ← anyForbiddenPat addr nameLen 0
  return !bad

/-! ## 6. Resource-Table Parsing, Vring Setup & TIPC Control Message Codec -/

private partial def findTipcVdevLoop (shmPhys descrSz num idx : UInt64) : BaseIO UInt64 := do
  if idx >= num then return errNoTipcVdev
  let offAddr := shmPhys + shmDescrOff + rscTableHdrSize + (idx <<< 2)
  let rscOffW ← dmaRead32 offAddr
  let rscOff := rscOffW.toUInt64
  -- Require room for fw_rsc_hdr(4) + fw_rsc_vdev(24) + 2*fw_rsc_vdev_vring(40) = 68 B
  if (rscOff &&& 3) != 0 || rscOff < rscTableHdrSize + (num <<< 2) || rscOff + 68 > descrSz then
    return errBadRscTable
  let base := shmPhys + shmDescrOff + rscOff
  let rtype ← dmaRead32 base
  if rtype.toUInt64 == rscVdev then
    let vid ← dmaRead32 (base + 4)
    let vdevCfgLen ← dmaRead32 (base + 20)
    let numVrings8 ← dmaRead8 (base + 25)
    if vid.toUInt64 == virtioIdTipc && numVrings8 == 2 && rscOff + 68 + vdevCfgLen.toUInt64 <= descrSz then
      let vr0Base := base + 28
      let vr1Base := vr0Base + fwRscVringSize
      let vr0Align ← dmaRead32 (vr0Base + 4)
      let vr0Num ← dmaRead32 (vr0Base + 8)
      let vr0Notify ← dmaRead32 (vr0Base + 12)
      let vr1Align ← dmaRead32 (vr1Base + 4)
      let vr1Num ← dmaRead32 (vr1Base + 8)
      let vr1Notify ← dmaRead32 (vr1Base + 12)
      if !validateVringParams vr0Num.toUInt64 vr0Align.toUInt64 ||
         !validateVringParams vr1Num.toUInt64 vr1Align.toUInt64 then
        return errBadVringCfg
      let sz0 := vringTotalSize vr0Num.toUInt64 vr0Align.toUInt64
      let sz1 := vringTotalSize vr1Num.toUInt64 vr1Align.toUInt64
      if sz0 > shmVringRegionSz || sz1 > shmVringRegionSz || vr0Num.toUInt64 > shmV5MaxVringNum || vr1Num.toUInt64 > shmV5MaxVringNum then
        return errVringNoFit
      let alLog := log2Pow2 vr0Align.toUInt64
      -- Pack: bit63=1 | [55:48]=rxNotify | [47:40]=txNotify | [39:32]=vr0Num | [31:24]=vr1Num | [23:16]=alLog | [15:0]=rscOff
      return okBit |||
             ((vr0Notify.toUInt64 &&& 0xFF) <<< 48) |||
             ((vr1Notify.toUInt64 &&& 0xFF) <<< 40) |||
             ((vr0Num.toUInt64 &&& 0xFF) <<< 32) |||
             ((vr1Num.toUInt64 &&& 0xFF) <<< 24) |||
             ((alLog &&& 0xFF) <<< 16) |||
             (rscOff &&& 0xFFFF)
  findTipcVdevLoop shmPhys descrSz num (idx + 1)

private def parseDescrInternal (shmPhys shmSize descrSz : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  if descrSz < rscTableHdrSize + 4 || descrSz > shmDescrSize then return errBadRscTable
  let ver ← dmaRead32 (shmPhys + shmDescrOff)
  let num ← dmaRead32 (shmPhys + shmDescrOff + 4)
  if ver.toUInt64 != 1 || num.toUInt64 == 0 || num.toUInt64 > 16 then return errBadRscTable
  if rscTableHdrSize + (num.toUInt64 <<< 2) > descrSz then return errBadRscTable
  findTipcVdevLoop shmPhys descrSz num.toUInt64 0

private partial def initRxDescsLoop (ringBase bufBase num idx : UInt64) : BaseIO Bool := do
  if idx >= num then return true
  let dAddr := ringBase + (idx <<< 4)
  let slotPa := bufBase + (idx <<< 9) -- 512 B per slot
  let ok0 ← dmaWrite32 dAddr (slotPa &&& 0xFFFFFFFF)
  let ok1 ← dmaWrite32 (dAddr + 4) (slotPa >>> 32)
  let ok2 ← dmaWrite32 (dAddr + 8) shmSlotSize
  let ok3 ← dmaWrite32 (dAddr + 12) vringDescFWrite -- flags=WRITE, next=0
  let availRingElem := ringBase + vringAvailOff num + (4 : UInt64) + (idx <<< 1)
  let ok4 ← dmaWrite16 availRingElem idx
  if !(ok0 && ok1 && ok2 && ok3 && ok4) then return false
  initRxDescsLoop ringBase bufBase num (idx + 1)

private def initRingsInternal (shmPhys shmSize vr0Num vr1Num vrAlign : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  if !validateVringParams vr0Num vrAlign || !validateVringParams vr1Num vrAlign then return errBadVringCfg
  if vr0Num > shmMaxSlots || vr1Num > shmMaxSlots then return errVringNoFit
  let sz0 := vringTotalSize vr0Num vrAlign
  let sz1 := vringTotalSize vr1Num vrAlign
  if sz0 > shmVringRegionSz || sz1 > shmVringRegionSz then return errVringNoFit
  let okZ0 ← dmaZeroRange (shmPhys + shmVring0Off) (shmVringRegionSz <<< 1)
  let okZ1 ← dmaZeroRange (shmPhys + shmRxBufOff) (shmVringRegionSz <<< 1)
  if !(okZ0 && okZ1) then return errFaultWrite
  let vr0Pa := shmPhys + shmVring0Off
  let rxBufPa := shmPhys + shmRxBufOff
  let okRx ← initRxDescsLoop vr0Pa rxBufPa vr0Num 0
  let okIdx ← dmaWrite16 (vr0Pa + vringAvailOff vr0Num + 2) vr0Num
  if !(okRx && okIdx) then return errFaultWrite
  let used0 := vringUsedOff vr0Num vrAlign
  return okBit ||| (shmSlotSize <<< 32) ||| ((used0 &&& 0xFFFF) <<< 16) ||| (vr0Num &&& 0xFFFF)

private partial def writeBuiltInPortWords (dst portId idx nWords : UInt64) : BaseIO Bool := do
  if idx >= nWords then return true
  let ok ← dmaWrite32 (dst + (idx <<< 2)) (portNameWord portId idx)
  if !ok then return false
  writeBuiltInPortWords dst portId (idx + 1) nWords

private partial def copyBytesLoop (src dst idx len : UInt64) : BaseIO Bool := do
  if idx >= len then return true
  let b ← dmaRead8 (src + idx)
  let ok ← dmaWrite8 (dst + idx) b
  if !ok then return false
  copyBytesLoop src dst (idx + 1) len

private def enqueueTxSlot (shmPhys vr1Num txSlotIdx txTotalLen : UInt64) : BaseIO UInt64 := do
  let vr1Pa := shmPhys + shmVring1Off
  let dAddr := vr1Pa + (txSlotIdx <<< 4)
  let slotPa := shmPhys + shmTxBufOff + (txSlotIdx <<< 9)
  let ok0 ← dmaWrite32 dAddr (slotPa &&& 0xFFFFFFFF)
  let ok1 ← dmaWrite32 (dAddr + 4) (slotPa >>> 32)
  let ok2 ← dmaWrite32 (dAddr + 8) txTotalLen
  let ok3 ← dmaWrite32 (dAddr + 12) 0 -- flags=0 (device-readable), next=0
  let availBase := vr1Pa + vringAvailOff vr1Num
  let curIdx ← dmaRead16 (availBase + 2)
  let ringPos := curIdx &&& (vr1Num - 1)
  let ok4 ← dmaWrite16 (availBase + (4 : UInt64) + (ringPos <<< 1)) txSlotIdx
  let newIdx := (curIdx + 1) &&& (0xFFFF : UInt64)
  let ok5 ← dmaWrite16 (availBase + 2) newIdx
  if !(ok0 && ok1 && ok2 && ok3 && ok4 && ok5) then return errFaultWrite
  return okBit ||| ((txTotalLen &&& 0xFFFF) <<< 32) ||| (newIdx <<< 16)

private def writeTipcCtrlHdr (slotPa localAddr dstAddr msgType bodyLen : UInt64) : BaseIO Bool := do
  let payLen := tipcCtrlMsgHdrSz + bodyLen
  let ok0 ← dmaWrite32 slotPa localAddr
  let ok1 ← dmaWrite32 (slotPa + 4) dstAddr
  let ok2 ← dmaWrite32 (slotPa + 8) 0
  let ok3 ← dmaWrite32 (slotPa + 12) (tipcMsgHdrWord3 payLen 0)
  let ok4 ← dmaWrite32 (slotPa + 16) msgType
  let ok5 ← dmaWrite32 (slotPa + 20) bodyLen
  return ok0 && ok1 && ok2 && ok3 && ok4 && ok5

private def encodeConnReqInternal (shmPhys shmSize vr1Num localAddr portId txSlotIdx : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  if !isPortIdValid portId then return errBadPortId
  if !isPowerOfTwo vr1Num || vr1Num == 0 || vr1Num > shmMaxSlots || txSlotIdx >= vr1Num then return errTxFull
  -- Verbatim `tipc_virtio_dev.c:562`: CONN_REQ requires body_len == sizeof(tipc_conn_req_body) == 256
  let bodyLen : UInt64 := tipcMaxSrvNameLen
  let totalLen := tipcMsgHdrSize + tipcCtrlMsgHdrSz + bodyLen
  if totalLen > shmSlotSize then return errBadPortName
  let slotPa := shmPhys + shmTxBufOff + (txSlotIdx <<< 9)
  let okHdr ← writeTipcCtrlHdr slotPa localAddr tipcCtrlAddr tipcCtrlConnReq bodyLen
  let okZero ← dmaZeroRange (slotPa + 24) tipcMaxSrvNameLen
  let nWords := (portNameLen portId + 1 + 3) >>> 2
  let okName ← writeBuiltInPortWords (slotPa + 24) portId 0 nWords
  if !(okHdr && okZero && okName) then return errFaultWrite
  let q ← enqueueTxSlot shmPhys vr1Num txSlotIdx totalLen
  if (q >>> 63) == 0 then return q
  return q ||| (portId &&& 0xFF)

private def encodeConnReqBufInternal (shmPhys shmSize vr1Num localAddr nameOff nameLen txSlotIdx : UInt64) : BaseIO UInt64 := do
  let safe ← checkPortNameBufSafe shmPhys shmSize nameOff nameLen
  if !safe then return errBadPortName
  if !isPowerOfTwo vr1Num || vr1Num == 0 || vr1Num > shmMaxSlots || txSlotIdx >= vr1Num then return errTxFull
  let bodyLen : UInt64 := tipcMaxSrvNameLen
  let totalLen := tipcMsgHdrSize + tipcCtrlMsgHdrSz + bodyLen
  if totalLen > shmSlotSize then return errBadPortName
  let slotPa := shmPhys + shmTxBufOff + (txSlotIdx <<< 9)
  let okHdr ← writeTipcCtrlHdr slotPa localAddr tipcCtrlAddr tipcCtrlConnReq bodyLen
  let okZero ← dmaZeroRange (slotPa + 24) tipcMaxSrvNameLen
  let okCopy ← copyBytesLoop (shmPhys + nameOff) (slotPa + 24) 0 nameLen
  if !(okHdr && okZero && okCopy) then return errFaultWrite
  enqueueTxSlot shmPhys vr1Num txSlotIdx totalLen

private def encodeDiscReqInternal (shmPhys shmSize vr1Num localAddr remoteAddr txSlotIdx : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  if !isPowerOfTwo vr1Num || vr1Num == 0 || vr1Num > shmMaxSlots || txSlotIdx >= vr1Num then return errTxFull
  let totalLen := tipcMsgHdrSize + tipcCtrlMsgHdrSz + tipcDiscReqBodySz
  let slotPa := shmPhys + shmTxBufOff + (txSlotIdx <<< 9)
  let okHdr ← writeTipcCtrlHdr slotPa localAddr tipcCtrlAddr tipcCtrlDiscReq tipcDiscReqBodySz
  let okBody ← dmaWrite32 (slotPa + 24) remoteAddr
  if !(okHdr && okBody) then return errFaultWrite
  enqueueTxSlot shmPhys vr1Num txSlotIdx totalLen

private def encodeReleaseInternal (shmPhys shmSize vr1Num localAddr txSlotIdx : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  if !isPowerOfTwo vr1Num || vr1Num == 0 || vr1Num > shmMaxSlots || txSlotIdx >= vr1Num then return errTxFull
  let totalLen := tipcMsgHdrSize + tipcCtrlMsgHdrSz + tipcReleaseBodySz
  let slotPa := shmPhys + shmTxBufOff + (txSlotIdx <<< 9)
  let okHdr ← writeTipcCtrlHdr slotPa localAddr tipcCtrlAddr tipcCtrlRelease tipcReleaseBodySz
  let okBody ← dmaWrite64 (slotPa + 24) localAddr
  if !(okHdr && okBody) then return errFaultWrite
  enqueueTxSlot shmPhys vr1Num txSlotIdx totalLen

private def parseConnRspInternal (shmPhys shmSize rxSlotIdx rxLen expectLocal : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  if rxSlotIdx >= shmMaxSlots || rxLen < tipcMsgHdrSize + tipcCtrlMsgHdrSz || rxLen > shmSlotSize then
    return errBadConnRsp
  let slotPa := shmPhys + shmRxBufOff + (rxSlotIdx <<< 9)
  let src ← dmaRead32 slotPa
  let dst ← dmaRead32 (slotPa + 4)
  let lenFlags ← dmaRead32 (slotPa + 12)
  let payLen := lenFlags.toUInt64 &&& 0xFFFF
  -- Verbatim `tipc_virtio_dev.c:380`: send_conn_rsp sets src=TIPC_CTRL_ADDR AND dst=TIPC_CTRL_ADDR!
  if src.toUInt64 != tipcCtrlAddr || dst.toUInt64 != tipcCtrlAddr then return errBadConnRsp
  if payLen < tipcCtrlMsgHdrSz || tipcMsgHdrSize + payLen > rxLen then return errBadConnRsp
  let mtype ← dmaRead32 (slotPa + 16)
  let bodyLen ← dmaRead32 (slotPa + 20)
  if mtype.toUInt64 != tipcCtrlConnRsp then return errBadConnRsp
  if bodyLen.toUInt64 < tipcConnRspBodySz || payLen < tipcCtrlMsgHdrSz + tipcConnRspBodySz then
    return errBadConnRsp
  let target ← dmaRead32 (slotPa + 24)
  if target.toUInt64 != expectLocal then return errBadConnRsp
  let status ← dmaRead32 (slotPa + 28)
  let remote ← dmaRead32 (slotPa + 32)
  let maxMsgSz ← dmaRead32 (slotPa + 36)
  let maxMsgCnt ← dmaRead32 (slotPa + 40)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x00) status.toUInt64
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x04) remote.toUInt64
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x08) maxMsgSz.toUInt64
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x0C) maxMsgCnt.toUInt64
  return packConnRspMeta status.toUInt64 remote.toUInt64 maxMsgCnt.toUInt64 maxMsgSz.toUInt64

/-! ## 7. Guarded Virtio-over-SMC Probe Flows (Non-Destructive, Clean Teardown) -/

private def stopResetInternal (vdevId : UInt64) : BaseIO UInt64 := do
  let rErr ← trustyStdCall smcScVdevReset vdevId 0 0
  let sErr ← trustyStdCall smcScVirtioStop vdevId 0 0
  let rOk : UInt64 := if isSmErr rErr then 0 else 1
  let sOk : UInt64 := if isSmErr sErr then 0 else 1
  return (rOk <<< 63) ||| (sOk <<< 62) ||| ((rErr &&& 0xFFFF) <<< 16) ||| (sErr &&& 0xFFFF)

private def writeVringDaAndReady (shmPhys rscOff vr0Num vr1Num : UInt64) : BaseIO Bool := do
  let _ := vr0Num
  let _ := vr1Num
  let base := shmPhys + shmDescrOff + rscOff
  -- Write negotiated gfeatures = 0 and status = ACK|DRIVER|DRIVER_OK (7)
  let okG ← dmaWrite32 (base + 16) 0
  let okS ← dmaWrite8 (base + 24) virtioStatusReady
  -- Write 32-bit device addresses (`fw_rsc_vdev_vring.da`) for vring0 (RX) and vring1 (TX)
  let okD0 ← dmaWrite32 (base + 28) (shmPhys + shmVring0Off)
  let okD1 ← dmaWrite32 (base + 28 + fwRscVringSize) (shmPhys + shmVring1Off)
  return okG && okS && okD0 && okD1

private partial def pollConnRspLoop
    (shmPhys shmSize vr0UsedOff vr0Num lastUsed expectLocal rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return errRxTimeout
  let _ ← trustyStdCall smcScNop 0 0 0
  let vr0Pa := shmPhys + shmVring0Off
  let usedIdx ← dmaRead16 (vr0Pa + vr0UsedOff + 2)
  if usedIdx == lastUsed then
    delayMs 2
    pollConnRspLoop shmPhys shmSize vr0UsedOff vr0Num lastUsed expectLocal (rem - 1)
  else
    let slotPos := lastUsed &&& (vr0Num - 1)
    let elemAddr := vr0Pa + vr0UsedOff + (4 : UInt64) + (slotPos <<< 3)
    let rxId ← dmaRead32 elemAddr
    let rxLen ← dmaRead32 (elemAddr + 4)
    let nextUsed := (lastUsed + 1) &&& (0xFFFF : UInt64)
    let pr ← parseConnRspInternal shmPhys shmSize rxId.toUInt64 rxLen.toUInt64 expectLocal
    if ((pr >>> 62) &&& 1) == 1 then
      return pr
    -- Ignore non-CONN_RSP control packets (e.g., GO_ONLINE=1) and continue polling
    pollConnRspLoop shmPhys shmSize vr0UsedOff vr0Num nextUsed expectLocal (rem - 1)

private def initRingsV5 (shmPhys vr0Num vr1Num vrAlign rx0Id rx1Id : UInt64) : BaseIO UInt64 := do
  if !validateVringParams vr0Num vrAlign || !validateVringParams vr1Num vrAlign then return errBadVringCfg
  if vr0Num < 2 || vr1Num < 2 || vr0Num > shmV5MaxVringNum || vr1Num > shmV5MaxVringNum then return errVringNoFit
  let sz0 := vringTotalSize vr0Num vrAlign
  let sz1 := vringTotalSize vr1Num vrAlign
  if sz0 > shmVringRegionSz || sz1 > shmVringRegionSz then return errVringNoFit
  let okZ0 ← dmaZeroRange (shmPhys + shmVring0Off) (shmVringRegionSz <<< 1)
  let okZ1 ← dmaZeroRange (shmPhys + shmRx0Off) 0x4000
  if !(okZ0 && okZ1) then return errFaultWrite
  let vr0Pa := shmPhys + shmVring0Off
  -- Populate RX descriptors 0 and 1 with FF-A 64-bit shared_mem_ids (each 4096 B page)
  let ok0 ← dmaWrite64 (vr0Pa + 0)  rx0Id
  let ok1 ← dmaWrite32 (vr0Pa + 8)  ffaPageSize
  let ok2 ← dmaWrite32 (vr0Pa + 12) vringDescFWrite
  let ok3 ← dmaWrite64 (vr0Pa + 16) rx1Id
  let ok4 ← dmaWrite32 (vr0Pa + 24) ffaPageSize
  let ok5 ← dmaWrite32 (vr0Pa + 28) vringDescFWrite
  let avBase := vr0Pa + vringAvailOff vr0Num
  let ok6 ← dmaWrite16 (avBase + 4) 0
  let ok7 ← dmaWrite16 (avBase + 6) 1
  let ok8 ← dmaWrite16 (avBase + 2) 2 -- 2 posted RX buffers
  if !(ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && ok8) then return errFaultWrite
  let used0 := vringUsedOff vr0Num vrAlign
  return okBit ||| ((used0 &&& 0xFFFF) <<< 16) ||| (vr0Num &&& 0xFFFF)

private def enqueueTxSlotV5 (shmPhys vr1Num txSlotIdx txMemId txTotalLen : UInt64) : BaseIO UInt64 := do
  let vr1Pa := shmPhys + shmVring1Off
  let dAddr := vr1Pa + (txSlotIdx <<< 4)
  let ok0 ← dmaWrite64 dAddr txMemId
  let ok1 ← dmaWrite32 (dAddr + 8) txTotalLen
  let ok2 ← dmaWrite32 (dAddr + 12) 0
  let availBase := vr1Pa + vringAvailOff vr1Num
  let curIdx ← dmaRead16 (availBase + 2)
  let ringPos := curIdx &&& (vr1Num - 1)
  let ok3 ← dmaWrite16 (availBase + (4 : UInt64) + (ringPos <<< 1)) txSlotIdx
  let newIdx := (curIdx + 1) &&& (0xFFFF : UInt64)
  let ok4 ← dmaWrite16 (availBase + 2) newIdx
  if !(ok0 && ok1 && ok2 && ok3 && ok4) then return errFaultWrite
  return okBit ||| ((txTotalLen &&& 0xFFFF) <<< 32) ||| (newIdx <<< 16)

private def writeVringDaV5 (shmPhys rscOff vr0Id vr1Id : UInt64) : BaseIO Bool := do
  let base := shmPhys + shmDescrOff + rscOff
  let okG ← dmaWrite32 (base + 16) 0
  let okS ← dmaWrite8 (base + 24) virtioStatusReady
  -- Verbatim `trusty-virtio.c`: da = lo32(id), pa (+16) = hi32(id)
  let okD0L ← dmaWrite32 (base + 28)      (vr0Id &&& 0xFFFFFFFF)
  let okD0H ← dmaWrite32 (base + 28 + 16) (vr0Id >>> 32)
  let okD1L ← dmaWrite32 (base + 28 + fwRscVringSize)      (vr1Id &&& 0xFFFFFFFF)
  let okD1H ← dmaWrite32 (base + 28 + fwRscVringSize + 16) (vr1Id >>> 32)
  return okG && okS && okD0L && okD0H && okD1L && okD1H

private def parseConnRspAtAddr (shmPhys slotPa rxLen expectLocal : UInt64) : BaseIO UInt64 := do
  if rxLen < tipcMsgHdrSize + tipcCtrlMsgHdrSz || rxLen > ffaPageSize then
    return errBadConnRsp
  let src ← dmaRead32 slotPa
  let dst ← dmaRead32 (slotPa + 4)
  let lenFlags ← dmaRead32 (slotPa + 12)
  let payLen := lenFlags.toUInt64 &&& 0xFFFF
  -- Verbatim `tipc_virtio_dev.c:380`: send_conn_rsp sets src=TIPC_CTRL_ADDR AND dst=TIPC_CTRL_ADDR!
  if src.toUInt64 != tipcCtrlAddr || dst.toUInt64 != tipcCtrlAddr then return errBadConnRsp
  if payLen < tipcCtrlMsgHdrSz || tipcMsgHdrSize + payLen > rxLen then return errBadConnRsp
  let mtype ← dmaRead32 (slotPa + 16)
  let bodyLen ← dmaRead32 (slotPa + 20)
  if mtype.toUInt64 != tipcCtrlConnRsp then return errBadConnRsp
  if bodyLen.toUInt64 < tipcConnRspBodySz || payLen < tipcCtrlMsgHdrSz + tipcConnRspBodySz then
    return errBadConnRsp
  let target ← dmaRead32 (slotPa + 24)
  if target.toUInt64 != expectLocal then return errBadConnRsp
  let status ← dmaRead32 (slotPa + 28)
  let remote ← dmaRead32 (slotPa + 32)
  let maxMsgSz ← dmaRead32 (slotPa + 36)
  let maxMsgCnt ← dmaRead32 (slotPa + 40)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x00) status.toUInt64
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x04) remote.toUInt64
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x08) maxMsgSz.toUInt64
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x0C) maxMsgCnt.toUInt64
  return packConnRspMeta status.toUInt64 remote.toUInt64 maxMsgCnt.toUInt64 maxMsgSz.toUInt64

private def stopVirtioV5 (descrId dsz : UInt64) : BaseIO UInt64 :=
  trustyStdCall smcScVirtioStop (descrId &&& (0xFFFFFFFF : UInt64)) (descrId >>> 32) dsz

/-- Calls `SMC_SC_VIRTIO_GET_DESCR` with a one-shot `VIRTIO_STOP(0,0,0)` retry if Trusty S-EL1
    returns `SM_ERR_NOT_ALLOWED (-9)` (stale client virtio bus from a prior run). -/
private def getDescrV5WithRetry (descrId : UInt64) : BaseIO UInt64 := do
  let dLo : UInt64 := descrId &&& (0xFFFFFFFF : UInt64)
  let dHi : UInt64 := descrId >>> 32
  let dsz ← trustyStdCall smcScVirtioGetDescr dLo dHi shmDescrSize
  if (dsz &&& (0xFFFFFFFF : UInt64)) == smErrNotAllowed then
    let _ ← trustyStdCall smcScVirtioStop 0 0 0
    trustyStdCall smcScVirtioGetDescr dLo dHi shmDescrSize
  else
    return dsz

private partial def pollConnRspLoopV5
    (shmPhys vr0UsedOff vr0Num vdevNotify rxNotify lastUsed expectLocal rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return errRxTimeout
  let _ ← trustyStdCall smcScNop 0 0 0
  let vr0Pa := shmPhys + shmVring0Off
  let usedIdx ← dmaRead16 (vr0Pa + vr0UsedOff + 2)
  if usedIdx == lastUsed then
    delayMs 2
    pollConnRspLoopV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify lastUsed expectLocal (rem - 1)
  else
    let slotPos := lastUsed &&& (vr0Num - 1)
    let elemAddr := vr0Pa + vr0UsedOff + (4 : UInt64) + (slotPos <<< 3)
    let rxId ← dmaRead32 elemAddr
    let rxLen ← dmaRead32 (elemAddr + 4)
    let nextUsed := (lastUsed + 1) &&& (0xFFFF : UInt64)
    let slotPa := if rxId.toUInt64 == 0 then shmPhys + shmRx0Off else shmPhys + shmRx1Off
    let pr ← parseConnRspAtAddr shmPhys slotPa rxLen.toUInt64 expectLocal
    if ((pr >>> 62) &&& 1) == 1 then
      return pr
    -- Re-post consumed non-CONN_RSP RX slot (e.g., GO_ONLINE) and re-kick RX vq
    let avBase := vr0Pa + vringAvailOff vr0Num
    let availIdx ← dmaRead16 (avBase + 2)
    let avPos := availIdx &&& (vr0Num - 1)
    let _ ← dmaWrite16 (avBase + (4 : UInt64) + (avPos <<< 1)) rxId.toUInt64
    let _ ← dmaWrite16 (avBase + 2) ((availIdx + 1) &&& (0xFFFF : UInt64))
    let _ ← trustyStdCall smcScVdevKickVq vdevNotify rxNotify 0
    pollConnRspLoopV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify nextUsed expectLocal (rem - 1)

private def probeDescrInternal (shmPhys shmSize : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return err
  let ver ← guardedSmc smcFcApiVersion trustyApiVerMemObj 0 0
  if isSmErr ver || ver > 16 then
    return (errApiVerFail <<< 48) ||| (ver &&& 0xFFFFFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x10) ver
  let okZ ← dmaZeroRange (shmPhys + shmDescrOff) shmDescrSize
  if !okZ then return (errFaultWrite <<< 48)
  if ver >= trustyApiVerMemObj then
    let fi ← ffaInit shmPhys
    if fi != 0 then
      let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
      return ((ver &&& 0xF) <<< 56) ||| (fi <<< 48) ||| fErr.toUInt64
    let localId ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x04)
    let sh ← ffaShareRegion shmPhys localId.toUInt64 (shmPhys + shmDescrOff) 1 0x10
    if sh != 0 then
      let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
      ffaUnmap shmPhys
      return ((ver &&& 0xF) <<< 56) ||| (sh <<< 48) ||| fErr.toUInt64
    let descrId ← dmaRead64 (shmPhys + shmFfaDiagOff + 0x10)
    let dsz ← getDescrV5WithRetry descrId
    if isSmErr dsz || dsz == 0 || dsz > shmDescrSize then
      if !isSmErr dsz then
        let _ ← stopVirtioV5 descrId shmDescrSize
      ffaReclaim shmPhys descrId
      ffaUnmap shmPhys
      return ((ver &&& 0xF) <<< 56) ||| (errGetDescrFail <<< 48) ||| (dsz &&& 0xFFFFFFFF)
    let parsed ← parseDescrInternal shmPhys shmSize dsz
    -- Tear down Trusty's client virtio bus before reclaiming descr memory
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaim shmPhys descrId
    ffaUnmap shmPhys
    if (parsed >>> 63) == 0 then
      return ((ver &&& 0xF) <<< 56) ||| ((parsed &&& 0xFF) <<< 48) ||| (dsz &&& 0xFFFF)
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x14) dsz
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x18) (parsed &&& 0xFFFF)
    return okBit ||| ((1 : UInt64) <<< 62) ||| ((ver &&& 0xF) <<< 56) |||
           ((dsz &&& 0xFFF) <<< 40) ||| (parsed &&& 0xFFFFFFFFFF)
  -- Legacy v4 fallback
  let dsz ← trustyStdCall smcScVirtioGetDescr (shmPhys + shmDescrOff) 0 shmDescrSize
  if isSmErr dsz || dsz == 0 || dsz > shmDescrSize then
    return ((ver &&& 0xF) <<< 56) ||| (errGetDescrFail <<< 48) ||| (dsz &&& 0xFFFFFFFF)
  let parsed ← parseDescrInternal shmPhys shmSize dsz
  if (parsed >>> 63) == 0 then
    return ((ver &&& 0xF) <<< 56) ||| ((parsed &&& 0xFF) <<< 48) ||| (dsz &&& 0xFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x14) dsz
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x18) (parsed &&& 0xFFFF)
  return okBit ||| ((1 : UInt64) <<< 62) ||| ((ver &&& 0xF) <<< 56) |||
         ((dsz &&& 0xFFF) <<< 40) ||| (parsed &&& 0xFFFFFFFFFF)

private def probePortV5
    (shmPhys shmSize useBuf portId nameOff nameLen ver : UInt64) : BaseIO UInt64 := do
  let fi ← ffaInit shmPhys
  if fi != 0 then
    let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
    return ((ver &&& 0xF) <<< 56) ||| (fi <<< 48) ||| fErr.toUInt64
  let lidW ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x04)
  let localId := lidW.toUInt64
  -- Match AOSP `trusty-virtio.c`: share descr first, GET_DESCR, parse notifyids, then share rings/bufs
  let s0 ← ffaShareRegion shmPhys localId (shmPhys + shmDescrOff) 1 0x10
  if s0 != 0 then
    let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
    ffaUnmap shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (s0 <<< 48) ||| fErr.toUInt64
  let d := shmPhys + shmFfaDiagOff
  let descrId ← dmaRead64 (d + 0x10)
  let _ ← dmaZeroRange (shmPhys + shmDescrOff) shmDescrSize
  let dsz ← getDescrV5WithRetry descrId
  if isSmErr dsz || dsz == 0 || dsz > shmDescrSize then
    if !isSmErr dsz then
      let _ ← stopVirtioV5 descrId shmDescrSize
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errGetDescrFail <<< 48) ||| (dsz &&& 0xFFFFFFFF)
  let parsed ← parseDescrInternal shmPhys shmSize dsz
  if (parsed >>> 63) == 0 then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| ((parsed &&& 0xFF) <<< 48) ||| (dsz &&& 0xFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x14) dsz
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x18) (parsed &&& 0xFFFF)
  let rscOff := parsed &&& 0xFFFF
  let vr0Num := (parsed >>> 32) &&& 0xFF
  let vr1Num := (parsed >>> 24) &&& 0xFF
  let alLog  := (parsed >>> 16) &&& 0xFF
  let vrAlign := (1 : UInt64) <<< alLog
  -- Extract exact parsed notifyids (full u32) from `fw_rsc_vdev` and `fw_rsc_vdev_vring[0..1]`
  let rscBase := shmPhys + shmDescrOff + rscOff
  let vdevNotifyW ← dmaRead32 (rscBase + 8)
  let rxNotifyW ← dmaRead32 (rscBase + 28 + 12)
  let txNotifyW ← dmaRead32 (rscBase + 28 + fwRscVringSize + 12)
  let vdevNotify := vdevNotifyW.toUInt64
  let rxNotify := rxNotifyW.toUInt64
  let txNotify := txNotifyW.toUInt64
  let _ ← dmaWrite32 (d + 0x48) vdevNotify
  let _ ← dmaWrite32 (d + 0x4C) rxNotify
  let _ ← dmaWrite32 (d + 0x50) txNotify
  let s1 ← ffaShareRegion shmPhys localId (shmPhys + shmVring0Off) 2 0x18
  let s2 ← if s1 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmVring1Off) 2 0x20 else pure s1
  let s3 ← if s2 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmRx0Off) 1 0x28 else pure s2
  let s4 ← if s3 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmRx1Off) 1 0x30 else pure s3
  let s5 ← if s4 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmTx0Off) 1 0x38 else pure s4
  let s6 ← if s5 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmTx1Off) 1 0x40 else pure s5
  if s6 != 0 then
    let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (s6 <<< 48) ||| fErr.toUInt64
  let vr0Id   ← dmaRead64 (d + 0x18)
  let vr1Id   ← dmaRead64 (d + 0x20)
  let rx0Id   ← dmaRead64 (d + 0x28)
  let rx1Id   ← dmaRead64 (d + 0x30)
  let tx0Id   ← dmaRead64 (d + 0x38)
  let tx1Id   ← dmaRead64 (d + 0x40)
  let ir ← initRingsV5 shmPhys vr0Num vr1Num vrAlign rx0Id rx1Id
  if (ir >>> 63) == 0 then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| ((ir &&& 0xFF) <<< 48)
  let vr0UsedOff := (ir >>> 16) &&& 0xFFFF
  let okDa ← writeVringDaV5 shmPhys rscOff vr0Id vr1Id
  if !okDa then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errFaultWrite <<< 48)
  let stErr ← trustyStdCall smcScVirtioStart (descrId &&& (0xFFFFFFFF : UInt64)) (descrId >>> 32) dsz
  if isSmErr stErr then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errStartFail <<< 48) ||| (stErr &&& 0xFFFFFFFF)
  -- Kick RX vq once and drain any immediate GO_ONLINE control packet before CONN_REQ
  let _ ← trustyStdCall smcScVdevKickVq vdevNotify rxNotify 0
  let _ ← trustyStdCall smcScNop 0 0 0
  let localAddr := tipcMinLocalAddr + (if useBuf == 0 then portId else 16)
  let tx0Pa := shmPhys + shmTx0Off
  -- Verbatim `tipc_virtio_dev.c:562`: CONN_REQ requires body_len == sizeof(tipc_conn_req_body) == 256
  let bodyLen : UInt64 := tipcMaxSrvNameLen
  let totalLen := tipcMsgHdrSize + tipcCtrlMsgHdrSz + bodyLen
  let okHdr ← writeTipcCtrlHdr tx0Pa localAddr tipcCtrlAddr tipcCtrlConnReq bodyLen
  let okZero ← dmaZeroRange (tx0Pa + 24) tipcMaxSrvNameLen
  let okPay ←
    if useBuf == 0 then writeBuiltInPortWords (tx0Pa + 24) portId 0 ((portNameLen portId + 1 + 3) >>> 2)
    else copyBytesLoop (shmPhys + nameOff) (tx0Pa + 24) 0 nameLen
  if !(okHdr && okZero && okPay) then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errFaultWrite <<< 48)
  let eq ← enqueueTxSlotV5 shmPhys vr1Num 0 tx0Id totalLen
  if (eq >>> 63) == 0 then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| ((eq &&& 0xFF) <<< 48)
  let kickErr ← trustyStdCall smcScVdevKickVq vdevNotify txNotify 0
  if isSmErr kickErr then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errKickFail <<< 48) ||| (kickErr &&& 0xFFFFFFFF)
  let rsp ← pollConnRspLoopV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify 0 localAddr 32
  -- Strict non-destructive cleanup: DISC_REQ (if connected) in tx1 + VDEV_RESET + VIRTIO_STOP + reclaim
  -- Note: `tipc_virtio_dev.c:handle_ctrl_msg` handles CONN_REQ/DISC_REQ/REUSE_MSGBUF_REQ/UNMAP_REQ (no RELEASE).
  let tx1Pa := shmPhys + shmTx1Off
  if (rsp >>> 63) == 1 then
    let remoteAddr := (rsp >>> 48) &&& 0x3FFF
    let okDh ← writeTipcCtrlHdr tx1Pa localAddr tipcCtrlAddr tipcCtrlDiscReq tipcDiscReqBodySz
    let okDb ← dmaWrite32 (tx1Pa + 24) remoteAddr
    if okDh && okDb then
      let dEq ← enqueueTxSlotV5 shmPhys vr1Num 1 tx1Id (tipcMsgHdrSize + tipcCtrlMsgHdrSz + tipcDiscReqBodySz)
      if (dEq >>> 63) == 1 then
        let _ ← trustyStdCall smcScVdevKickVq vdevNotify txNotify 0
        let _ ← trustyStdCall smcScNop 0 0 0
  let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
  let _ ← stopVirtioV5 descrId dsz
  ffaReclaimAll shmPhys
  return rsp

private def writeTipcDataHdr (slotPa localAddr remoteAddr payloadLen : UInt64) : BaseIO Bool := do
  let ok0 ← dmaWrite32 slotPa localAddr
  let ok1 ← dmaWrite32 (slotPa + 4) remoteAddr
  let ok2 ← dmaWrite32 (slotPa + 8) 0
  let ok3 ← dmaWrite32 (slotPa + 12) (tipcMsgHdrWord3 payloadLen 0) -- flags=0 (shm_cnt=0)
  return ok0 && ok1 && ok2 && ok3

private def repostRxSlotV5 (shmPhys vr0UsedOff vr0Num vdevNotify rxNotify rxId : UInt64) : BaseIO Unit := do
  let _ := vr0UsedOff
  let vr0Pa := shmPhys + shmVring0Off
  let avBase := vr0Pa + vringAvailOff vr0Num
  let availIdx ← dmaRead16 (avBase + 2)
  let avPos := availIdx &&& (vr0Num - 1)
  let _ ← dmaWrite16 (avBase + (4 : UInt64) + (avPos <<< 1)) rxId
  let _ ← dmaWrite16 (avBase + 2) ((availIdx + 1) &&& (0xFFFF : UInt64))
  let _ ← trustyStdCall smcScVdevKickVq vdevNotify rxNotify 0

private partial def pollConnRspWithNextV5
    (shmPhys vr0UsedOff vr0Num vdevNotify rxNotify lastUsed expectLocal rem : UInt64) : BaseIO UInt64 := do
  if rem == 0 then return errRxTimeout
  let _ ← trustyStdCall smcScNop 0 0 0
  let vr0Pa := shmPhys + shmVring0Off
  let usedIdx ← dmaRead16 (vr0Pa + vr0UsedOff + 2)
  if usedIdx == lastUsed then
    delayMs 2
    pollConnRspWithNextV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify lastUsed expectLocal (rem - 1)
  else
    let slotPos := lastUsed &&& (vr0Num - 1)
    let elemAddr := vr0Pa + vr0UsedOff + (4 : UInt64) + (slotPos <<< 3)
    let rxId ← dmaRead32 elemAddr
    let rxLen ← dmaRead32 (elemAddr + 4)
    let nextUsed := (lastUsed + 1) &&& (0xFFFF : UInt64)
    let slotPa := if rxId.toUInt64 == 0 then shmPhys + shmRx0Off else shmPhys + shmRx1Off
    let pr ← parseConnRspAtAddr shmPhys slotPa rxLen.toUInt64 expectLocal
    repostRxSlotV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify rxId.toUInt64
    if ((pr >>> 62) &&& 1) == 1 then
      let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x2C) nextUsed
      return pr
    pollConnRspWithNextV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify nextUsed expectLocal (rem - 1)

private def readFirstLeWord (addr len : UInt64) : BaseIO UInt64 := do
  let b0 ← if len >= 1 then dmaRead8 addr else pure 0
  let b1 ← if len >= 2 then dmaRead8 (addr + 1) else pure 0
  let b2 ← if len >= 3 then dmaRead8 (addr + 2) else pure 0
  let b3 ← if len >= 4 then dmaRead8 (addr + 3) else pure 0
  return (b0 &&& (0xFF : UInt64)) ||| ((b1 &&& (0xFF : UInt64)) <<< 8) ||| ((b2 &&& (0xFF : UInt64)) <<< 16) ||| ((b3 &&& (0xFF : UInt64)) <<< 24)

private partial def pollDataRspLoopV5
    (shmPhys vr0UsedOff vr1UsedOff vr0Num vr1Num vdevNotify rxNotify lastUsed expectLocal expectRemote rspOff rspCap rem : UInt64) :
    BaseIO UInt64 := do
  if rem == 0 then
    let vr0Pa := shmPhys + shmVring0Off
    let vr1Pa := shmPhys + shmVring1Off
    let u0 ← dmaRead16 (vr0Pa + vr0UsedOff + 2)
    let u1 ← dmaRead16 (vr1Pa + vr1UsedOff + 2)
    let a1 ← dmaRead16 (vr1Pa + vringAvailOff vr1Num + 2)
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x30) u0
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x34) u1
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x44) lastUsed
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x48) a1
    return packHwmgrReplyMeta 0 expectRemote 0 errRxTimeout
  let _ ← trustyStdCall smcScNop 0 0 0
  let vr0Pa := shmPhys + shmVring0Off
  let usedIdx ← dmaRead16 (vr0Pa + vr0UsedOff + 2)
  if usedIdx == lastUsed then
    delayMs 4
    pollDataRspLoopV5 shmPhys vr0UsedOff vr1UsedOff vr0Num vr1Num vdevNotify rxNotify lastUsed expectLocal expectRemote rspOff rspCap (rem - 1)
  else
    let slotPos := lastUsed &&& (vr0Num - 1)
    let elemAddr := vr0Pa + vr0UsedOff + (4 : UInt64) + (slotPos <<< 3)
    let rxId ← dmaRead32 elemAddr
    let rxLenW ← dmaRead32 (elemAddr + 4)
    let rxLen := rxLenW.toUInt64
    let nextUsed := (lastUsed + 1) &&& (0xFFFF : UInt64)
    let slotPa := if rxId.toUInt64 == 0 then shmPhys + shmRx0Off else shmPhys + shmRx1Off
    let src ← dmaRead32 slotPa
    let dst ← dmaRead32 (slotPa + 4)
    let lenFlags ← dmaRead32 (slotPa + 12)
    let payLen := lenFlags.toUInt64 &&& 0xFFFF
    let shmCnt := (lenFlags.toUInt64 >>> 16) &&& 0xFFFF
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x38) src.toUInt64
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x3C) dst.toUInt64
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x40) lenFlags.toUInt64
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x50) rxId.toUInt64
    let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x54) rxLen
    let matched :=
      rxLen >= tipcMsgHdrSize && rxLen <= ffaPageSize &&
      (src.toUInt64 == expectRemote || src.toUInt64 == 0) &&
      dst.toUInt64 == expectLocal &&
      shmCnt == 0 && tipcMsgHdrSize + payLen <= rxLen
    if matched then
      let copyLen := if payLen > rspCap then rspCap else payLen
      let truncFlag : UInt64 := if payLen > rspCap then 1 else 0
      let okCopy ← if copyLen > 0 then copyBytesLoop (slotPa + tipcMsgHdrSize) (shmPhys + rspOff) 0 copyLen else pure true
      let word0 ← readFirstLeWord (slotPa + tipcMsgHdrSize) copyLen
      let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x1C) payLen
      let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x20) src.toUInt64
      let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x24) dst.toUInt64
      let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x28) truncFlag
      repostRxSlotV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify rxId.toUInt64
      if !okCopy then return (errFaultWrite <<< 48)
      return packHwmgrReplyMeta 1 src.toUInt64 payLen word0
    repostRxSlotV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify rxId.toUInt64
    pollDataRspLoopV5 shmPhys vr0UsedOff vr1UsedOff vr0Num vr1Num vdevNotify rxNotify nextUsed expectLocal expectRemote rspOff rspCap (rem - 1)

private partial def waitTxSlotConsumed (vr1Pa vr1UsedOff vr1Num targetSlot idx rem : UInt64) : BaseIO Bool := do
  if rem == 0 then return false
  let _ ← trustyStdCall smcScNop 0 0 0
  let usedIdx ← dmaRead16 (vr1Pa + vr1UsedOff + 2)
  if idx < usedIdx then
    let elemAddr := vr1Pa + vr1UsedOff + (4 : UInt64) + ((idx &&& (vr1Num - 1)) <<< 3)
    let id ← dmaRead32 elemAddr
    if id.toUInt64 == targetSlot then return true
    waitTxSlotConsumed vr1Pa vr1UsedOff vr1Num targetSlot (idx + 1) rem
  else
    delayMs 1
    waitTxSlotConsumed vr1Pa vr1UsedOff vr1Num targetSlot idx (rem - 1)

/-- Connects strictly to verified port 0 (`com.android.trusty.gsa.hwmgr.aoc`), sends `reqLen`
    bytes from `shm + reqOff`, optionally receives up to `rspCap` reply bytes into `shm + rspOff`,
    then cleanly sends `DISC_REQ` + `VDEV_RESET` + `VIRTIO_STOP` + FF-A reclaim.
    Caller MUST run strictly AFTER `AUTO-NET` / cold `CELL-UP` (hardware modem invariant). -/
private def callHwmgrV5 (shmPhys shmSize reqOff reqLen rspOff rspCap ver : UInt64) : BaseIO UInt64 := do
  let fi ← ffaInit shmPhys
  if fi != 0 then
    let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
    return ((ver &&& 0xF) <<< 56) ||| (fi <<< 48) ||| fErr.toUInt64
  let lidW ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x04)
  let localId := lidW.toUInt64
  let s0 ← ffaShareRegion shmPhys localId (shmPhys + shmDescrOff) 1 0x10
  if s0 != 0 then
    let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
    ffaUnmap shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (s0 <<< 48) ||| fErr.toUInt64
  let d := shmPhys + shmFfaDiagOff
  let descrId ← dmaRead64 (d + 0x10)
  let _ ← dmaZeroRange (shmPhys + shmDescrOff) shmDescrSize
  let dsz ← getDescrV5WithRetry descrId
  if isSmErr dsz || dsz == 0 || dsz > shmDescrSize then
    if !isSmErr dsz then
      let _ ← stopVirtioV5 descrId shmDescrSize
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errGetDescrFail <<< 48) ||| (dsz &&& 0xFFFFFFFF)
  let parsed ← parseDescrInternal shmPhys shmSize dsz
  if (parsed >>> 63) == 0 then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| ((parsed &&& 0xFF) <<< 48) ||| (dsz &&& 0xFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x14) dsz
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x18) (parsed &&& 0xFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x1C) 0
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x28) 0
  let rscOff := parsed &&& 0xFFFF
  let vr0Num := (parsed >>> 32) &&& 0xFF
  let vr1Num := (parsed >>> 24) &&& 0xFF
  let alLog  := (parsed >>> 16) &&& 0xFF
  let vrAlign := (1 : UInt64) <<< alLog
  if vr0Num < 2 || vr1Num < 4 then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errVringNoFit <<< 48)
  let rscBase := shmPhys + shmDescrOff + rscOff
  let vdevNotify := (← dmaRead32 (rscBase + 8)).toUInt64
  let rxNotify   := (← dmaRead32 (rscBase + 28 + 12)).toUInt64
  let txNotify   := (← dmaRead32 (rscBase + 28 + fwRscVringSize + 12)).toUInt64
  let _ ← dmaWrite32 (d + 0x48) vdevNotify
  let _ ← dmaWrite32 (d + 0x4C) rxNotify
  let _ ← dmaWrite32 (d + 0x50) txNotify
  let s1 ← ffaShareRegion shmPhys localId (shmPhys + shmVring0Off) 2 0x18
  let s2 ← if s1 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmVring1Off) 2 0x20 else pure s1
  let s3 ← if s2 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmRx0Off) 1 0x28 else pure s2
  let s4 ← if s3 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmRx1Off) 1 0x30 else pure s3
  let s5 ← if s4 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmTx0Off) 1 0x38 else pure s4
  let s6 ← if s5 == 0 then ffaShareRegion shmPhys localId (shmPhys + shmTx1Off) 1 0x40 else pure s5
  if s6 != 0 then
    let fErr ← dmaRead32 (shmPhys + shmFfaDiagOff + 0x0C)
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (s6 <<< 48) ||| fErr.toUInt64
  let vr0Id ← dmaRead64 (d + 0x18)
  let vr1Id ← dmaRead64 (d + 0x20)
  let rx0Id ← dmaRead64 (d + 0x28)
  let rx1Id ← dmaRead64 (d + 0x30)
  let tx0Id ← dmaRead64 (d + 0x38)
  let tx1Id ← dmaRead64 (d + 0x40)
  let ir ← initRingsV5 shmPhys vr0Num vr1Num vrAlign rx0Id rx1Id
  if (ir >>> 63) == 0 then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| ((ir &&& 0xFF) <<< 48)
  let vr0UsedOff := (ir >>> 16) &&& 0xFFFF
  let vr1UsedOff := vringUsedOff vr1Num vrAlign
  let okDa ← writeVringDaV5 shmPhys rscOff vr0Id vr1Id
  if !okDa then
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errFaultWrite <<< 48)
  let stErr ← trustyStdCall smcScVirtioStart (descrId &&& (0xFFFFFFFF : UInt64)) (descrId >>> 32) dsz
  if isSmErr stErr then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errStartFail <<< 48) ||| (stErr &&& 0xFFFFFFFF)
  let _ ← trustyStdCall smcScVdevKickVq vdevNotify rxNotify 0
  let _ ← trustyStdCall smcScNop 0 0 0
  let localAddr := tipcMinLocalAddr
  let tx0Pa := shmPhys + shmTx0Off
  let bodyLen : UInt64 := tipcMaxSrvNameLen
  let connTotalLen := tipcMsgHdrSize + tipcCtrlMsgHdrSz + bodyLen
  let okHdr ← writeTipcCtrlHdr tx0Pa localAddr tipcCtrlAddr tipcCtrlConnReq bodyLen
  let okZero ← dmaZeroRange (tx0Pa + 24) tipcMaxSrvNameLen
  let okName ← writeBuiltInPortWords (tx0Pa + 24) 0 0 ((portNameLen 0 + 1 + 3) >>> 2)
  if !(okHdr && okZero && okName) then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errFaultWrite <<< 48)
  let eq0 ← enqueueTxSlotV5 shmPhys vr1Num 0 tx0Id connTotalLen
  if (eq0 >>> 63) == 0 then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| ((eq0 &&& 0xFF) <<< 48)
  let k0 ← trustyStdCall smcScVdevKickVq vdevNotify txNotify 0
  if isSmErr k0 then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return ((ver &&& 0xF) <<< 56) ||| (errKickFail <<< 48) ||| (k0 &&& 0xFFFFFFFF)
  let rsp ← pollConnRspWithNextV5 shmPhys vr0UsedOff vr0Num vdevNotify rxNotify 0 localAddr 32
  if (rsp >>> 63) == 0 then
    let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
    let _ ← stopVirtioV5 descrId dsz
    ffaReclaimAll shmPhys
    return rsp
  let remoteAddr := (rsp >>> 48) &&& 0x3FFF
  let maxMsgSz := (← dmaRead32 (shmPhys + shmScratchOff + 0x08)).toUInt64
  let nextRxUsed := (← dmaRead32 (shmPhys + shmScratchOff + 0x2C)).toUInt64
  -- Copy caller payload to tx1 BEFORE writing reply into shm+rspOff (safe even if req/rsp overlap)
  let mutRes ←
    if maxMsgSz != 0 && reqLen > maxMsgSz then
      pure (((ver &&& 0xF) <<< 56) ||| (errBadReqLen <<< 48) ||| (maxMsgSz &&& 0xFFFFFFFF))
    else do
      let tx1Pa := shmPhys + shmTx1Off
      let okDh ← writeTipcDataHdr tx1Pa localAddr remoteAddr reqLen
      let okPay ← copyBytesLoop (shmPhys + reqOff) (tx1Pa + tipcMsgHdrSize) 0 reqLen
      if !(okDh && okPay) then
        pure (((ver &&& 0xF) <<< 56) ||| (errFaultWrite <<< 48))
      else do
        let eq1 ← enqueueTxSlotV5 shmPhys vr1Num 1 tx1Id (tipcMsgHdrSize + reqLen)
        if (eq1 >>> 63) == 0 then
          pure (((ver &&& 0xF) <<< 56) ||| ((eq1 &&& 0xFF) <<< 48))
        else do
          let k1 ← trustyStdCall smcScVdevKickVq vdevNotify txNotify 0
          let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x4C) (k1 &&& 0xFFFFFFFF)
          if isSmErr k1 then
            pure (((ver &&& 0xF) <<< 56) ||| (errKickFail <<< 48) ||| (k1 &&& 0xFFFFFFFF))
          else if rspCap == 0 then do
            let _ ← trustyStdCall smcScNop 0 0 0
            pure (packHwmgrReplyMeta 0 remoteAddr 0 0)
          else
            pollDataRspLoopV5 shmPhys vr0UsedOff vr1UsedOff vr0Num vr1Num vdevNotify rxNotify nextRxUsed localAddr remoteAddr rspOff rspCap 500
  -- Reuse tx0 (via vr1 slot 2) for DISC_REQ only after Trusty consumed tx0 (slot 0)
  let tx0Free ← waitTxSlotConsumed (shmPhys + shmVring1Off) vr1UsedOff vr1Num 0 0 16
  if tx0Free then
    let okDh ← writeTipcCtrlHdr tx0Pa localAddr tipcCtrlAddr tipcCtrlDiscReq tipcDiscReqBodySz
    let okDb ← dmaWrite32 (tx0Pa + 24) remoteAddr
    if okDh && okDb then
      let dEq ← enqueueTxSlotV5 shmPhys vr1Num 2 tx0Id (tipcMsgHdrSize + tipcCtrlMsgHdrSz + tipcDiscReqBodySz)
      if (dEq >>> 63) == 1 then
        let _ ← trustyStdCall smcScVdevKickVq vdevNotify txNotify 0
        let _ ← trustyStdCall smcScNop 0 0 0
  let _ ← trustyStdCall smcScVdevReset vdevNotify 0 0
  let _ ← stopVirtioV5 descrId dsz
  ffaReclaimAll shmPhys
  return mutRes

private def callHwmgrCommon (shmPhys shmSize reqOff reqLen rspOff rspCap : UInt64) : BaseIO UInt64 := do
  let err := validateHwmgrSlice shmPhys shmSize reqOff reqLen rspOff rspCap
  if err != 0 then return (err <<< 48)
  let ver ← guardedSmc smcFcApiVersion trustyApiVerMemObj 0 0
  if isSmErr ver || ver > 16 then
    return (errApiVerFail <<< 48) ||| (ver &&& 0xFFFFFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x10) ver
  if ver < trustyApiVerMemObj then
    return ((ver &&& 0xF) <<< 56) ||| (errApiVerFail <<< 48) ||| (ver &&& 0xFFFFFFFF)
  callHwmgrV5 shmPhys shmSize reqOff reqLen rspOff rspCap ver

private def probePortCommon
    (shmPhys shmSize useBuf portId nameOff nameLen : UInt64) : BaseIO UInt64 := do
  let err := validateShmBuf shmPhys shmSize
  if err != 0 then return (err <<< 48)
  if useBuf == 0 then
    if !isPortIdValid portId then return (errBadPortId <<< 48)
  else
    let safe ← checkPortNameBufSafe shmPhys shmSize nameOff nameLen
    if !safe then return (errBadPortName <<< 48)
  let ver ← guardedSmc smcFcApiVersion trustyApiVerMemObj 0 0
  if isSmErr ver || ver > 16 then
    return (errApiVerFail <<< 48) ||| (ver &&& 0xFFFFFFFF)
  let _ ← dmaWrite32 (shmPhys + shmScratchOff + 0x10) ver
  if ver >= trustyApiVerMemObj then
    let r5 ← probePortV5 shmPhys shmSize useBuf portId nameOff nameLen ver
    return r5
  let pd ← probeDescrInternal shmPhys shmSize
  if (pd >>> 63) == 0 then return pd
  let dsz ← dmaRead32 (shmPhys + shmScratchOff + 0x14)
  let rscOff := pd &&& 0xFFFF
  let vr0Num := (pd >>> 32) &&& 0xFF
  let vr1Num := (pd >>> 24) &&& 0xFF
  let alLog := (pd >>> 16) &&& 0xFF
  let vrAlign := (1 : UInt64) <<< alLog
  let ir ← initRingsInternal shmPhys shmSize vr0Num vr1Num vrAlign
  if (ir >>> 63) == 0 then return ((ir &&& 0xFF) <<< 48)
  let vr0UsedOff := (ir >>> 16) &&& 0xFFFF
  let okDa ← writeVringDaAndReady shmPhys rscOff vr0Num vr1Num
  if !okDa then return (errFaultWrite <<< 48)
  let stErr ← trustyStdCall smcScVirtioStart (shmPhys + shmDescrOff) 0 dsz.toUInt64
  if isSmErr stErr then
    let _ ← stopResetInternal 0
    return (errStartFail <<< 48) ||| (stErr &&& 0xFFFFFFFF)
  let localAddr := tipcMinLocalAddr + (if useBuf == 0 then portId else 16)
  let eq ←
    if useBuf == 0 then encodeConnReqInternal shmPhys shmSize vr1Num localAddr portId 0
    else encodeConnReqBufInternal shmPhys shmSize vr1Num localAddr nameOff nameLen 0
  if (eq >>> 63) == 0 then
    let _ ← stopResetInternal 0
    return ((eq &&& 0xFF) <<< 48)
  let kickErr ← trustyStdCall smcScVdevKickVq 0 vringVqTx 0
  if isSmErr kickErr then
    let _ ← stopResetInternal 0
    return (errKickFail <<< 48) ||| (kickErr &&& 0xFFFFFFFF)
  let rsp ← pollConnRspLoop shmPhys shmSize vr0UsedOff vr0Num 0 localAddr 8
  -- Strict non-destructive cleanup: DISC_REQ (if connected) + RELEASE + VDEV_RESET + VIRTIO_STOP
  if (rsp >>> 63) == 1 then
    let remoteAddr := (rsp >>> 48) &&& 0x3FFF
    let dOk ← encodeDiscReqInternal shmPhys shmSize vr1Num localAddr remoteAddr 1
    if (dOk >>> 63) == 1 then
      let _ ← trustyStdCall smcScVdevKickVq 0 vringVqTx 0
      let _ ← trustyStdCall smcScNop 0 0 0
  let rOk ← encodeReleaseInternal shmPhys shmSize vr1Num localAddr 2
  if (rOk >>> 63) == 1 then
    let _ ← trustyStdCall smcScVdevKickVq 0 vringVqTx 0
    let _ ← trustyStdCall smcScNop 0 0 0
  let _ ← stopResetInternal 0
  return rsp

/-! ## 8. Exported C ABI (Zero `Nat`/`Int`/`String`, Zero Heap Allocs) -/

@[export silo_trusty_smc_id]
def siloTrustySmcId (kind : UInt32) : UInt64 :=
  smcIdByKind kind.toUInt64

@[export silo_trusty_smc_allowed]
def siloTrustySmcAllowed (fid : UInt64) : UInt32 :=
  if isTrustySmcAllowed fid then 1 else 0

@[export silo_trusty_vring_layout]
def siloTrustyVringLayout (num align : UInt32) : UInt64 :=
  packVringLayout num.toUInt64 align.toUInt64

@[export silo_trusty_tipc_ctrl_word]
def siloTrustyTipcCtrlWord (msgType bodyLen : UInt32) : UInt64 :=
  packTipcCtrlHdr msgType.toUInt64 bodyLen.toUInt64

@[export silo_trusty_port_is_verified]
def siloTrustyPortIsVerified (portId : UInt32) : UInt32 :=
  if isPortIdVerified portId.toUInt64 then 1 else 0

@[export silo_trusty_port_len]
def siloTrustyPortLen (portId : UInt32) : UInt32 :=
  (portNameLen portId.toUInt64).toUInt32

@[export silo_trusty_port_name_safe]
def siloTrustyPortNameSafe (shmPhys : UInt64) (shmSize nameOff nameLen : UInt32) : BaseIO UInt32 := do
  let ok ← checkPortNameBufSafe shmPhys shmSize.toUInt64 nameOff.toUInt64 nameLen.toUInt64
  return if ok then 1 else 0

@[export silo_trusty_virtio_parse_descr]
def siloTrustyVirtioParseDescr (shmPhys : UInt64) (shmSize descrSz : UInt32) : BaseIO UInt64 :=
  parseDescrInternal shmPhys shmSize.toUInt64 descrSz.toUInt64

@[export silo_trusty_tipc_init_rings]
def siloTrustyTipcInitRings
    (shmPhys : UInt64) (shmSize vr0Num vr1Num vrAlign : UInt32) : BaseIO UInt64 :=
  initRingsInternal shmPhys shmSize.toUInt64 vr0Num.toUInt64 vr1Num.toUInt64 vrAlign.toUInt64

@[export silo_trusty_tipc_encode_conn_req]
def siloTrustyTipcEncodeConnReq
    (shmPhys : UInt64) (shmSize vr1Num localAddr portId txSlotIdx : UInt32) : BaseIO UInt64 :=
  encodeConnReqInternal shmPhys shmSize.toUInt64 vr1Num.toUInt64 localAddr.toUInt64 portId.toUInt64 txSlotIdx.toUInt64

@[export silo_trusty_tipc_encode_disc_req]
def siloTrustyTipcEncodeDiscReq
    (shmPhys : UInt64) (shmSize vr1Num localAddr remoteAddr txSlotIdx : UInt32) : BaseIO UInt64 :=
  encodeDiscReqInternal shmPhys shmSize.toUInt64 vr1Num.toUInt64 localAddr.toUInt64 remoteAddr.toUInt64 txSlotIdx.toUInt64

@[export silo_trusty_tipc_encode_release]
def siloTrustyTipcEncodeRelease
    (shmPhys : UInt64) (shmSize vr1Num localAddr txSlotIdx : UInt32) : BaseIO UInt64 :=
  encodeReleaseInternal shmPhys shmSize.toUInt64 vr1Num.toUInt64 localAddr.toUInt64 txSlotIdx.toUInt64

@[export silo_trusty_tipc_parse_conn_rsp]
def siloTrustyTipcParseConnRsp
    (shmPhys : UInt64) (shmSize rxSlotIdx rxLen expectLocal : UInt32) : BaseIO UInt64 :=
  parseConnRspInternal shmPhys shmSize.toUInt64 rxSlotIdx.toUInt64 rxLen.toUInt64 expectLocal.toUInt64

@[export silo_trusty_virtio_probe_descr]
def siloTrustyVirtioProbeDescr (shmPhys : UInt64) (shmSize : UInt32) : BaseIO UInt64 :=
  probeDescrInternal shmPhys shmSize.toUInt64

@[export silo_trusty_virtio_stop_reset]
def siloTrustyVirtioStopReset (vdevId : UInt32) : BaseIO UInt64 :=
  stopResetInternal vdevId.toUInt64

@[export silo_trusty_tipc_probe_port]
def siloTrustyTipcProbePort (shmPhys : UInt64) (shmSize portId : UInt32) : BaseIO UInt64 :=
  probePortCommon shmPhys shmSize.toUInt64 0 portId.toUInt64 0 0

@[export silo_trusty_tipc_probe_port_buf]
def siloTrustyTipcProbePortBuf
    (shmPhys : UInt64) (shmSize nameOff nameLen : UInt32) : BaseIO UInt64 :=
  probePortCommon shmPhys shmSize.toUInt64 1 0 nameOff.toUInt64 nameLen.toUInt64

private partial def sweepFpLoop
    (shmPhys shmSize portId probedMask firstConn lastRes : UInt64) : BaseIO UInt64 := do
  if portId > 7 then
    let anyBit : UInt64 := if firstConn != 0 then okBit else 0
    return anyBit ||| ((firstConn &&& 0xF) <<< 56) ||| ((probedMask &&& 0xFF) <<< 48) ||| (lastRes &&& 0xFFFFFFFFFFFF)
  let r ← probePortCommon shmPhys shmSize 0 portId 0 0
  let _ ← dmaWrite32 (shmPhys + shmSweepOff + (portId <<< 2)) (r &&& 0xFFFFFFFF)
  let newMask := probedMask ||| ((1 : UInt64) <<< portId)
  -- Fail fast if FF-A init / share / GET_DESCR / VIRTIO_START failed
  let stepErr := (r >>> 48) &&& 0xFF
  if (r >>> 63) == 0 && (r >>> 62) == 0 &&
     (stepErr == errBadShm || stepErr == errShmAbove4G || stepErr == errShmTooSmall ||
      stepErr == errApiVerFail || stepErr == errGetDescrFail || stepErr == errBadRscTable ||
      stepErr == errNoTipcVdev || stepErr == errBadVringCfg || stepErr == errVringNoFit ||
      stepErr == errStartFail || stepErr == errKickFail ||
      stepErr == errFfaVersion || stepErr == errFfaFeatures || stepErr == errFfaIdGet ||
      stepErr == errFfaRxtxMap || stepErr == errFfaMemShare) then
    return ((newMask &&& 0xFF) <<< 48) ||| (r &&& 0xFFFFFFFFFFFF)
  let fc := if firstConn == 0 && (r >>> 63) == 1 then portId else firstConn
  sweepFpLoop shmPhys shmSize (portId + 1) newMask fc r

@[export silo_trusty_tipc_probe_fp_candidates]
def siloTrustyTipcProbeFpCandidates (shmPhys : UInt64) (shmSize : UInt32) : BaseIO UInt64 :=
  sweepFpLoop shmPhys shmSize.toUInt64 1 0 0 0

/-- Bounds-checked TIPC request/reply transaction locked strictly to verified port 0
    (`com.android.trusty.gsa.hwmgr.aoc`). Request/reply slices MUST lie inside
    `[0x9200, 0xA000)` inside `shmPhys` (e.g. `g_trusty_shm` at `0x84E00000`, 64 KiB).
    Call strictly AFTER `AUTO-NET` / cold `CELL-UP` (Exynos 5400 Stage 3/5 invariant). -/
@[export silo_trusty_tipc_call_hwmgr]
def siloTrustyTipcCallHwmgr
    (shmPhys : UInt64) (shmSize reqOff reqLen rspOff rspCap : UInt32) : BaseIO UInt64 :=
  callHwmgrCommon shmPhys shmSize.toUInt64 reqOff.toUInt64 reqLen.toUInt64 rspOff.toUInt64 rspCap.toUInt64

/-! ## 9. Kernel-Checked `decide` Proof Bundles -/

/-- Exact AOSP `smcall.h` SMC IDs (verifying entity 50 vs entity 60!) and fail-closed allowlist. -/
theorem trusty_smc_ids_and_allowlist_verified :
    smcFcGetVersionStr  = 0xBC00000A ∧
    smcFcApiVersion     = 0xBC00000B ∧
    smcScRestartLast    = 0x3C000000 ∧
    smcScLockedNop      = 0x3C000001 ∧
    smcScRestartFiq     = 0x3C000002 ∧
    smcScNop            = 0x3C000003 ∧
    smcScVirtioGetDescr = 0x32000014 ∧
    smcScVirtioStart    = 0x32000015 ∧
    smcScVirtioStop     = 0x32000016 ∧
    smcScVdevReset      = 0x32000017 ∧
    smcScVdevKickVq     = 0x32000018 ∧
    smcNcVdevKickVq     = 0x32000019 ∧
    isTrustySmcAllowed smcFcApiVersion = true ∧
    isTrustySmcAllowed smcScVirtioGetDescr = true ∧
    isTrustySmcAllowed smcScVirtioStart = true ∧
    isTrustySmcAllowed smcScVirtioStop = true ∧
    isTrustySmcAllowed smcScVdevReset = true ∧
    isTrustySmcAllowed smcScVdevKickVq = true ∧
    isTrustySmcAllowed smcScNop = true ∧
    -- Entity-60 virtio mis-encodings and unrelated/PSCI SMCs MUST be rejected:
    isTrustySmcAllowed 0x3C000014 = false ∧
    isTrustySmcAllowed 0x3C000015 = false ∧
    isTrustySmcAllowed 0x84000009 = false ∧
    isTrustySmcAllowed 0x82000504 = false ∧
    -- ARM FF-A v1.0 SMCs (verbatim `arm_ffa.h`)
    smcFcFfaVersion = 0x84000063 ∧
    smcFcFfaFeatures = 0x84000064 ∧
    smcFczFfaRxtxMap = 0xC4000066 ∧
    smcFcFfaRxtxUnmap = 0x84000067 ∧
    smcFcFfaIdGet = 0x84000069 ∧
    smcFcFfaMemShare = 0x84000073 ∧
    smcFcFfaMemReclaim = 0x84000077 ∧
    isTrustySmcAllowed smcFcFfaVersion = true ∧
    isTrustySmcAllowed smcFcFfaFeatures = true ∧
    isTrustySmcAllowed smcFczFfaRxtxMap = true ∧
    isTrustySmcAllowed smcFcFfaRxtxUnmap = true ∧
    isTrustySmcAllowed smcFcFfaIdGet = true ∧
    isTrustySmcAllowed smcFcFfaMemShare = true ∧
    isTrustySmcAllowed smcFcFfaMemReclaim = true ∧
    isTrustySmcAllowed smcFcFfaError = false ∧
    isTrustySmcAllowed smcFcFfaSuccess = false ∧
    ffaMtdSize = 80 ∧ ffaCompMrdOff = 48 ∧
    ffaMtdWord0 0x0001 = 0x002F0001 ∧
    ffaEmadWord0 0x8000 = 0x00028000 := by decide

/-- Exact `virtio_ring.h` descriptor/avail/used offsets, sizes, and non-overlapping DMA partition. -/
theorem trusty_vring_offsets_and_dma_layout_verified :
    vringDescSize = 16 ∧
    vringAvailOff 16 = 256 ∧
    vringUsedOff 16 4096 = 4096 ∧
    vringTotalSize 16 4096 = 8192 ∧
    vringAvailOff 64 = 1024 ∧
    vringUsedOff 64 4096 = 4096 ∧
    vringTotalSize 64 4096 = 8192 ∧
    vringUsedOff 16 64 = 320 ∧
    vringTotalSize 16 64 = 512 ∧
    packVringLayout 16 4096 = (okBit ||| ((4096 : UInt64) <<< 32) ||| ((256 : UInt64) <<< 16) ||| 8192) ∧
    packVringLayout 15 4096 = 0 ∧
    packVringLayout 0 4096 = 0 ∧
    packVringLayout 16 3 = 0 ∧
    -- Partition non-overlap inside 52 KiB minimum buffer (v4 + FF-A v1.0)
    shmDescrOff + shmDescrSize <= shmVring0Off ∧
    shmVring0Off + shmVringRegionSz <= shmVring1Off ∧
    shmVring1Off + shmVringRegionSz <= shmRxBufOff ∧
    shmRx0Off + ffaPageSize <= shmRx1Off ∧
    shmRx1Off + ffaPageSize <= shmTx0Off ∧
    shmTx0Off + ffaPageSize <= shmTx1Off ∧
    shmTx1Off + ffaPageSize <= shmScratchOff ∧
    shmScratchOff + 0x1000 <= shmFfaTxOff ∧
    shmFfaTxOff + ffaPageSize <= shmFfaRxOff ∧
    shmFfaRxOff + ffaPageSize <= shmSmc8Off ∧
    shmSmc8Off + 0x40 <= shmFfaDiagOff ∧
    shmFfaDiagOff + 0x100 <= shmMinSize ∧
    validateShmBuf 0x90000000 0x10000 = 0 ∧
    validateShmBuf 0x90000001 0x10000 = errBadShm ∧
    validateShmBuf 0x100000000 0x10000 = errShmAbove4G ∧
    validateShmBuf 0x90000000 0x4000 = errShmTooSmall := by decide

/-- Exact `TIPC_CTRL_ADDR = 53` framing, control message codes, and `CONN_RSP` bit packing. -/
theorem trusty_tipc_ctrl_framing_verified :
    tipcCtrlAddr = 53 ∧
    tipcMsgHdrSize = 16 ∧
    tipcCtrlMsgHdrSz = 8 ∧
    tipcConnRspBodySz = 20 ∧
    tipcCtrlGoOnline = 1 ∧
    tipcCtrlGoOffline = 2 ∧
    tipcCtrlConnReq = 3 ∧
    tipcCtrlConnRsp = 4 ∧
    tipcCtrlDiscReq = 5 ∧
    tipcCtrlRelease = 6 ∧
    packTipcCtrlHdr tipcCtrlConnReq 33 = 0x0000002100000003 ∧
    packTipcCtrlHdr tipcCtrlDiscReq 4  = 0x0000000400000005 ∧
    packTipcCtrlHdr tipcCtrlRelease 4  = 0x0000000400000006 ∧
    packTipcCtrlHdr 0 4 = 0 ∧
    packTipcCtrlHdr 7 4 = 0 ∧
    packTipcCtrlHdr tipcCtrlConnReq 257 = 0 ∧
    tipcMsgHdrWord3 41 0 = 41 ∧
    packConnRspMeta 0 7 4 4096 = (okBit ||| ((1 : UInt64) <<< 62) ||| ((7 : UInt64) <<< 48) ||| ((4 : UInt64) <<< 40)) ∧
    ((packConnRspMeta 0xFFFFFFF9 0 0 0) >>> 63) = 0 ∧
    (((packConnRspMeta 0xFFFFFFF9 0 0 0) >>> 62) &&& 1) = 1 ∧
    isSmErr 0xFFFFFFFF = true ∧
    isSmErr 0 = false ∧
    isSmInterrupted smErrInterrupted = true ∧
    isSmInterrupted smErrFiqInterrupted = true := by decide

/-- Exact verified `hwmgr` port (`0`) vs candidate `QFS4008` FP ports (`1..7`) encoders. -/
theorem trusty_port_encoders_verified :
    isPortIdVerified 0 = true ∧
    isPortIdVerified 1 = false ∧
    isPortIdVerified 7 = false ∧
    portNameLen 0 = 32 ∧
    portNameLen 1 = 30 ∧
    portNameLen 2 = 41 ∧
    portNameLen 3 = 37 ∧
    portNameLen 4 = 39 ∧
    portNameLen 5 = 20 ∧
    portNameLen 6 = 22 ∧
    portNameLen 7 = 21 ∧
    portNameLen 8 = 0 ∧
    -- Verify exact LE32 words of "com.android.trusty.gsa.hwmgr.aoc"
    portNameWord 0 0 = 0x2e6d6f63 ∧
    portNameWord 0 1 = 0x72646e61 ∧
    portNameWord 0 2 = 0x2e64696f ∧
    portNameWord 0 3 = 0x73757274 ∧
    portNameWord 0 4 = 0x672e7974 ∧
    portNameWord 0 5 = 0x682e6173 ∧
    portNameWord 0 6 = 0x72676d77 ∧
    portNameWord 0 7 = 0x636f612e ∧
    -- Verify prefix/tail of QFS4008 candidate 5 ("com.qualcomm.qti.qbt")
    portNameWord 5 0 = 0x2e6d6f63 ∧
    portNameWord 5 1 = 0x6c617571 ∧
    portNameWord 5 2 = 0x6d6d6f63 ∧
    portNameWord 5 3 = 0x6974712e ∧
    portNameWord 5 4 = 0x7462712e ∧
    -- Verify ASCII safety helpers
    isPortAsciiChar 0x61 = true ∧
    isPortAsciiChar 0x2E = true ∧
    isPortAsciiChar 0x2F = false ∧ -- '/' rejected
    isPortAsciiChar 0x00 = false ∧ -- NUL rejected
    asciiLower 0x41 = 0x61 ∧
    forbiddenSubLen 0 = 7 ∧ -- "storage"
    forbiddenSubLen 1 = 4 ∧ -- "rpmb"
    forbiddenSubLen 2 = 7 ∧ -- "keymint"
    forbiddenSubLen 6 = 3 ∧
    -- hwmgr caller staging slice bounds & reply packing
    validateHwmgrSlice 0x84E00000 0x10000 0x9200 16 0x9400 64 = 0 ∧
    validateHwmgrSlice 0x84E00000 0x10000 0x9200 8 0 0 = 0 ∧
    validateHwmgrSlice 0x84E00000 0x10000 0x9000 16 0x9400 64 = errBadReqLen ∧
    validateHwmgrSlice 0x84E00000 0x10000 0x9FF8 16 0x9400 64 = errBadReqLen ∧
    validateHwmgrSlice 0x84E00000 0x10000 0x9200 0 0x9400 64 = errBadReqLen ∧
    validateHwmgrSlice 0x84E00000 0x10000 0x9200 16 0x9FF0 32 = errBadReqLen ∧
    validateHwmgrSlice 0x84E00000 0x10000 0x9200 1025 0x9400 64 = errBadReqLen ∧
    validateHwmgrSlice 0x84E00001 0x10000 0x9200 16 0x9400 64 = errBadShm ∧
    packHwmgrReplyMeta 1 1000 8 0x12345678 =
      (okBit ||| ((1 : UInt64) <<< 62) ||| ((1000 : UInt64) <<< 48) ||| ((8 : UInt64) <<< 32) ||| 0x12345678) ∧
    ((packHwmgrReplyMeta 0 1000 0 errRxTimeout) >>> 62) = 2 := by decide

end SiloTrustyTipc
