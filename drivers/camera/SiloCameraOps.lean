/-! # SiloCameraOps — Pure Lean 4 Zero-Allocation Camera Operations State Machine

Target: Google Pixel 9 Pro XL (`komodo`, Tensor G4 / `zumapro`)
Integrates directly with `SiloCamera.lean` (`0..5` touch buttons), `SiloCameraSensor.lean`
(`silo_cam_sensor_start_stream`), and `SiloCameraCsis.lean` (CSIS6 C-PHY 3-trio pipeline).

Packed 64-bit state word layout (zero heap allocations, zero external dependencies):
  - `bit 0`      : `lens`         (`0` = FRONT IMX858 C-PHY, `1` = REAR S5KGNK)
  - `bit 1`      : `pattern`      (`0` = LIVE, `1` = COLORBAR)
  - `bits [4:2]` : `evStep`       (`0..4` = `-2..+2 EV` gain shift; default `2` = `0 EV`)
  - `bit 5`      : `frozen`       (`0` = live viewfinder, `1` = captured preview)
  - `bit 6`      : `streamActive` (`0` = stopped, `1` = active)
  - `bit 7`      : `csisLock`     (`0` = unlocked / re-lock pending, `1` = CSIS6 locked)
  - `bits [17:8]`: `shotCount`    (`0..999`, saturates cleanly at `999`)
  - `bits [23:18]`: `actionReq`   (bitmask of hardware actions triggered by last `step`:
      * `0x01` = `ACT_RESTART_SENSOR` (re-apply `silo_cam_sensor_start_stream`)
      * `0x02` = `ACT_CAPTURE_SNAP`   (shutter captured new frame)
      * `0x04` = `ACT_RELOCK_CSIS6`   (re-arm/re-lock CSIS6 C-PHY receiver)
      * `0x08` = `ACT_EV_CHANGED`     (update debayer exposure/gain shift))

Freestanding ARM64 EL2 invariants:
  - Zero Linux, zero `Nat` / `Int` / `String` / heap allocations (`UInt32` / `UInt64` / `Bool` only).
  - Zero external C dependencies (compiles to a self-contained freestanding AArch64 object).
  - Kernel-checked `decide` proofs verifying every button transition (`0..5`), `shotCount`
    saturation at `999`, `evStep` clamping in `0..4`, and `patFlags` mapping (`0xB0` / `0xB2`).
-/

namespace SiloCameraOps

/-! ## 1. Constants, Button IDs, Field IDs & Action Flags -/

-- Lens modes
def lensFrontImx858 : UInt64 := 0
def lensRearS5kgnk  : UInt64 := 1

-- Sensor test pattern modes
def patLive         : UInt64 := 0
def patColorbar     : UInt64 := 1

-- Golden C-PHY 3-trio `patFlags` for `silo_cam_sensor_start_stream` (`SiloCameraSensor.lean`)
def patFlagsCphyLive     : UInt64 := 0xB0
def patFlagsCphyColorbar : UInt64 := 0xB2

-- EV range (`0..4` => `-2..+2 EV`, neutral = `2`)
def evMin           : UInt64 := 0
def evNeutral       : UInt64 := 2
def evMax           : UInt64 := 4

-- Saturating shot counter limit
def maxShotCount    : UInt64 := 999

-- SiloCamera 6-button control deck IDs (`0..5`)
def btnLens         : UInt64 := 0 -- Toggle FRONT IMX858 <-> REAR S5KGNK
def btnLiveBar      : UInt64 := 1 -- Toggle LIVE (`0xB0`) <-> COLORBAR (`0xB2`)
def btnEvPlus       : UInt64 := 2 -- Increase EV step (`0..4`)
def btnShutter      : UInt64 := 3 -- Capture & freeze (increment `shotCount`), or unfreeze back to live
def btnEvMinus      : UInt64 := 4 -- Decrease EV step (`0..4`)
def btnRelockCsis6  : UInt64 := 5 -- Re-lock CSIS6 receiver & resume live stream

-- Action request bitmask stored in state bits `[23:18]`
def actRestartSensor : UInt64 := 0x01
def actCaptureSnap   : UInt64 := 0x02
def actRelockCsis6   : UInt64 := 0x04
def actEvChanged     : UInt64 := 0x08

-- Field IDs for `silo_cam_ops_get_field`
def fieldLens         : UInt64 := 0
def fieldPattern      : UInt64 := 1
def fieldEvStep       : UInt64 := 2
def fieldShotCount    : UInt64 := 3
def fieldFrozen       : UInt64 := 4
def fieldPatFlags     : UInt64 := 5
def fieldStreamActive : UInt64 := 6
def fieldCsisLock     : UInt64 := 7
def fieldActionReq    : UInt64 := 8

-- Snapshot metadata header layout (64-bit word for Vault/UFS slot persistence):
--   bits [63:56] magic (`0x53` = 'S') | [55:52] version (`1`) | [51:48] flags
--   bits [47:44] sensorId (4b)        | [43:30] width (14b, 0..16383)
--   bits [29:16] height (14b, 0..16383) | [15:0] awbGainsLo16 (16b)
def snapMetaMagic      : UInt64 := 0x53
def snapMetaVersion    : UInt64 := 0x1
def snapMetaDimMax     : UInt64 := 0x3FFF
def snapFlagAwbPresent : UInt64 := 0x1
def snapFlagDimClamped : UInt64 := 0x2
def snapFlagRaw10      : UInt64 := 0x4

/-! ## 2. Pure Bitfield Pack / Unpack Helpers -/

def clampEv (ev : UInt64) : UInt64 :=
  if ev <= evMax then ev else evMax

def clampShots (shots : UInt64) : UInt64 :=
  if shots <= maxShotCount then shots else maxShotCount

/-- Packs all camera operations fields into a single zero-allocation `UInt64` word. -/
def packCamOps
    (lens pattern evStep frozen streamActive csisLock shotCount actionReq : UInt64) : UInt64 :=
  (lens &&& (1 : UInt64)) |||
  ((pattern &&& (1 : UInt64)) <<< 1) |||
  ((clampEv evStep &&& (0x7 : UInt64)) <<< 2) |||
  ((frozen &&& (1 : UInt64)) <<< 5) |||
  ((streamActive &&& (1 : UInt64)) <<< 6) |||
  ((csisLock &&& (1 : UInt64)) <<< 7) |||
  ((clampShots shotCount &&& (0x3FF : UInt64)) <<< 8) |||
  ((actionReq &&& (0x3F : UInt64)) <<< 18)

def getLens (state : UInt64) : UInt64 := state &&& 1
def getPattern (state : UInt64) : UInt64 := (state >>> 1) &&& 1
def getEvStep (state : UInt64) : UInt64 := clampEv ((state >>> 2) &&& 0x7)
def getFrozen (state : UInt64) : UInt64 := (state >>> 5) &&& 1
def getStreamActive (state : UInt64) : UInt64 := (state >>> 6) &&& 1
def getCsisLock (state : UInt64) : UInt64 := (state >>> 7) &&& 1
def getShotCount (state : UInt64) : UInt64 := clampShots ((state >>> 8) &&& 0x3FF)
def getActionReq (state : UInt64) : UInt64 := (state >>> 18) &&& 0x3F

/-- Maps `pattern` (`0=LIVE`, `1=COLORBAR`) to golden C-PHY 3-trio `patFlags` (`0xB0` / `0xB2`). -/
def getPatFlags (state : UInt64) : UInt64 :=
  if getPattern state == patLive then patFlagsCphyLive else patFlagsCphyColorbar

/-- Initial camera operations state: Front IMX858 C-PHY, LIVE (`0xB0`), `0 EV` (`evStep=2`),
    live preview (`frozen=0`), `streamActive=0`, `csisLock=0`, `shotCount=0`, `actionReq=0`. -/
@[inline]
def camOpsInitVal : UInt64 :=
  packCamOps lensFrontImx858 patLive evNeutral 0 0 0 0 0

/-! ## 3. Exported Zero-Allocation Camera State Machine API -/

/-- Returns the initial packed 64-bit camera operations state word (`uint64_t silo_cam_ops_init(void)`). -/
@[export silo_cam_ops_init]
def camOpsInit : BaseIO UInt64 :=
  return (0x0000000000000008 : UInt64)

/-- Deterministic state transition for all 6 `SiloCamera` control buttons (`0..5`):
    - `0` (`LENS`):         toggle `FRONT IMX858 <-> REAR S5KGNK`, unfreeze, request sensor+CSIS restart
    - `1` (`LIVE/BAR`):     toggle `LIVE (0xB0) <-> COLORBAR (0xB2)`, unfreeze, request sensor restart
    - `2` (`EV+`):          increment `evStep` (clamped at `4` = `+2 EV`), signal `ACT_EV_CHANGED`
    - `3` (`SHUTTER`):      if live: freeze + increment `shotCount` (saturates at `999`) + `ACT_CAPTURE_SNAP`;
                            if frozen: unfreeze back to live viewfinder
    - `4` (`EV-`):          decrement `evStep` (clamped at `0` = `-2 EV`), signal `ACT_EV_CHANGED`
    - `5` (`RE-LOCK CSIS6`): clear `csisLock` & `frozen`, request `ACT_RELOCK_CSIS6 | ACT_RESTART_SENSOR`
    - any other `btnId`:    clears `actionReq` and preserves all state fields. -/
@[export silo_cam_ops_step]
def camOpsStep (state : UInt64) (btnId : UInt32) : UInt64 :=
  let b      := btnId.toUInt64
  let lens   := getLens state
  let pat    := getPattern state
  let ev     := getEvStep state
  let frozen := getFrozen state
  let active := getStreamActive state
  let lock   := getCsisLock state
  let shots  := getShotCount state
  if b == btnLens then
    packCamOps (lens ^^^ 1) pat ev 0 1 0 shots (actRestartSensor ||| actRelockCsis6)
  else if b == btnLiveBar then
    packCamOps lens (pat ^^^ 1) ev 0 1 lock shots actRestartSensor
  else if b == btnEvPlus then
    let ev' := if ev < evMax then ev + 1 else evMax
    packCamOps lens pat ev' frozen active lock shots actEvChanged
  else if b == btnShutter then
    if frozen == 0 then
      let shots' := if shots < maxShotCount then shots + 1 else maxShotCount
      packCamOps lens pat ev 1 active lock shots' actCaptureSnap
    else
      packCamOps lens pat ev 0 1 lock shots 0
  else if b == btnEvMinus then
    let ev' := if ev > evMin then ev - 1 else evMin
    packCamOps lens pat ev' frozen active lock shots actEvChanged
  else if b == btnRelockCsis6 then
    packCamOps lens pat ev 0 1 0 shots (actRelockCsis6 ||| actRestartSensor)
  else
    packCamOps lens pat ev frozen active lock shots 0

/-- Updates hardware telemetry flags (`streamActive`, `csisLock`) after a sensor/CSIS driver call
    and clears pending `actionReq`. -/
@[export silo_cam_ops_set_status]
def camOpsSetStatus (state : UInt64) (streamActive csisLock : UInt32) : UInt64 :=
  packCamOps
    (getLens state) (getPattern state) (getEvStep state) (getFrozen state)
    (streamActive.toUInt64 &&& 1) (csisLock.toUInt64 &&& 1) (getShotCount state) 0

/-- Extracts one field from the packed camera operations state word:
    - `0`: `lens` (`0=FRONT IMX858`, `1=REAR S5KGNK`)
    - `1`: `pattern` (`0=LIVE`, `1=COLORBAR`)
    - `2`: `evStep` (`0..4`, `2 = 0 EV`)
    - `3`: `shotCount` (`0..999`)
    - `4`: `frozen` (`0=live`, `1=captured preview`)
    - `5`: `patFlags` (`0xB0` golden C-PHY live, `0xB2` golden C-PHY colorbar)
    - `6`: `streamActive` (`0/1`)
    - `7`: `csisLock` (`0/1`)
    - `8`: `actionReq` (`0..0x3F`)
    - otherwise: `0xFF`. -/
@[export silo_cam_ops_get_field]
def camOpsGetField (state : UInt64) (fieldId : UInt32) : UInt32 :=
  let f := fieldId.toUInt64
  if f == fieldLens then (getLens state).toUInt32
  else if f == fieldPattern then (getPattern state).toUInt32
  else if f == fieldEvStep then (getEvStep state).toUInt32
  else if f == fieldShotCount then (getShotCount state).toUInt32
  else if f == fieldFrozen then (getFrozen state).toUInt32
  else if f == fieldPatFlags then (getPatFlags state).toUInt32
  else if f == fieldStreamActive then (getStreamActive state).toUInt32
  else if f == fieldCsisLock then (getCsisLock state).toUInt32
  else if f == fieldActionReq then (getActionReq state).toUInt32
  else 0xFF

def packSnapMetaPure (width height sensorId awbGainsLo : UInt64) : UInt64 :=
  let clamped := width > snapMetaDimMax || height > snapMetaDimMax
  let w := if width > snapMetaDimMax then snapMetaDimMax else width
  let h := if height > snapMetaDimMax then snapMetaDimMax else height
  let flags :=
    snapFlagRaw10 |||
    (if awbGainsLo != 0 then snapFlagAwbPresent else 0) |||
    (if clamped then snapFlagDimClamped else 0)
  (snapMetaMagic <<< 56) |||
  (snapMetaVersion <<< 52) |||
  ((flags &&& 0xF) <<< 48) |||
  ((sensorId &&& 0xF) <<< 44) |||
  ((w &&& snapMetaDimMax) <<< 30) |||
  ((h &&& snapMetaDimMax) <<< 16) |||
  (awbGainsLo &&& 0xFFFF)

def snapMetaGetMagic (hdr : UInt64) : UInt64 := (hdr >>> 56) &&& 0xFF
def snapMetaGetVersion (hdr : UInt64) : UInt64 := (hdr >>> 52) &&& 0xF
def snapMetaGetFlags (hdr : UInt64) : UInt64 := (hdr >>> 48) &&& 0xF
def snapMetaGetSensorId (hdr : UInt64) : UInt64 := (hdr >>> 44) &&& 0xF
def snapMetaGetWidth (hdr : UInt64) : UInt64 := (hdr >>> 30) &&& snapMetaDimMax
def snapMetaGetHeight (hdr : UInt64) : UInt64 := (hdr >>> 16) &&& snapMetaDimMax
def snapMetaGetAwbLo16 (hdr : UInt64) : UInt64 := hdr &&& 0xFFFF

/-- Packs snapshot metadata header for encrypted Vault/UFS slot persistence:
    `[63:56]=magic(0x53) | [55:52]=ver(1) | [51:48]=flags | [47:44]=sensorId | [43:30]=width | [29:16]=height | [15:0]=awbGainsLo16`. -/
@[export silo_cam_snap_pack_meta]
def camSnapPackMeta (width height sensorId awbGainsLo : UInt32) : UInt64 :=
  packSnapMetaPure width.toUInt64 height.toUInt64 sensorId.toUInt64 awbGainsLo.toUInt64

/-! ## 4. Kernel-Checked `decide` Proofs -/

theorem cam_ops_init_defaults :
    camOpsInitVal = 0x0000000000000008 ∧
    camOpsGetField camOpsInitVal 0 = 0 ∧
    camOpsGetField camOpsInitVal 1 = 0 ∧
    camOpsGetField camOpsInitVal 2 = 2 ∧
    camOpsGetField camOpsInitVal 3 = 0 ∧
    camOpsGetField camOpsInitVal 4 = 0 ∧
    camOpsGetField camOpsInitVal 5 = 0xB0 ∧
    camOpsGetField camOpsInitVal 6 = 0 ∧
    camOpsGetField camOpsInitVal 7 = 0 ∧
    camOpsGetField camOpsInitVal 8 = 0 := by
  decide

theorem cam_ops_lens_and_pattern_transitions :
    let s1 := camOpsStep camOpsInitVal 0 -- LENS -> REAR S5KGNK
    let s2 := camOpsStep s1 0            -- LENS -> FRONT IMX858
    let s3 := camOpsStep s2 1            -- LIVE/BAR -> COLORBAR (0xB2)
    let s4 := camOpsStep s3 1            -- LIVE/BAR -> LIVE (0xB0)
    camOpsGetField s1 0 = 1 ∧
    camOpsGetField s1 8 = 0x05 ∧
    camOpsGetField s2 0 = 0 ∧
    camOpsGetField s3 1 = 1 ∧
    camOpsGetField s3 5 = 0xB2 ∧
    camOpsGetField s3 8 = 0x01 ∧
    camOpsGetField s4 1 = 0 ∧
    camOpsGetField s4 5 = 0xB0 := by
  decide

theorem cam_ops_ev_clamping :
    let s1 := camOpsStep camOpsInitVal 2 -- EV+ -> 3
    let s2 := camOpsStep s1 2            -- EV+ -> 4
    let s3 := camOpsStep s2 2            -- EV+ saturates at 4
    let d1 := camOpsStep camOpsInitVal 4 -- EV- -> 1
    let d2 := camOpsStep d1 4            -- EV- -> 0
    let d3 := camOpsStep d2 4            -- EV- saturates at 0
    camOpsGetField s1 2 = 3 ∧
    camOpsGetField s2 2 = 4 ∧
    camOpsGetField s3 2 = 4 ∧
    camOpsGetField s3 8 = 0x08 ∧
    camOpsGetField d1 2 = 1 ∧
    camOpsGetField d2 2 = 0 ∧
    camOpsGetField d3 2 = 0 := by
  decide

theorem cam_ops_shutter_capture_unfreeze_and_saturation :
    let cap1 := camOpsStep camOpsInitVal 3 -- capture #1 -> frozen=1, shots=1
    let live := camOpsStep cap1 3          -- unfreeze -> frozen=0, shots=1
    let cap2 := camOpsStep live 3          -- capture #2 -> frozen=1, shots=2
    let at999 := packCamOps 0 0 2 0 1 1 999 0
    let sat := camOpsStep at999 3          -- capture at 999 -> saturates at 999
    camOpsGetField cap1 4 = 1 ∧
    camOpsGetField cap1 3 = 1 ∧
    camOpsGetField cap1 8 = 0x02 ∧
    camOpsGetField live 4 = 0 ∧
    camOpsGetField live 3 = 1 ∧
    camOpsGetField cap2 4 = 1 ∧
    camOpsGetField cap2 3 = 2 ∧
    camOpsGetField sat 4 = 1 ∧
    camOpsGetField sat 3 = 999 := by
  decide

theorem cam_ops_relock_and_status_update :
    let locked := camOpsSetStatus camOpsInitVal 1 1
    let relock := camOpsStep locked 5
    let miss   := camOpsStep locked 0xFF
    camOpsGetField locked 6 = 1 ∧
    camOpsGetField locked 7 = 1 ∧
    camOpsGetField relock 6 = 1 ∧
    camOpsGetField relock 7 = 0 ∧
    camOpsGetField relock 8 = 0x05 ∧
    camOpsGetField miss 6 = 1 ∧
    camOpsGetField miss 7 = 1 ∧
    camOpsGetField miss 8 = 0 ∧
    camOpsGetField locked 99 = 0xFF := by
  decide

theorem cam_snap_meta_roundtrip :
    let mFront := camSnapPackMeta 1920 1080 1 0x01000120
    let mNoAwb := camSnapPackMeta 640 480 0 0
    let m50Mp  := camSnapPackMeta 8160 6144 1 0x00000200
    let mClamp := camSnapPackMeta 20000 16384 2 0x000000C0
    -- 1920x1080 front IMX858 with AWB
    snapMetaGetMagic mFront = 0x53 ∧
    snapMetaGetVersion mFront = 1 ∧
    snapMetaGetFlags mFront = 0x5 ∧ -- RAW10 | AWB_PRESENT
    snapMetaGetSensorId mFront = 1 ∧
    snapMetaGetWidth mFront = 1920 ∧
    snapMetaGetHeight mFront = 1080 ∧
    snapMetaGetAwbLo16 mFront = 0x0120 ∧
    -- 640x480 without AWB
    snapMetaGetMagic mNoAwb = 0x53 ∧
    snapMetaGetVersion mNoAwb = 1 ∧
    snapMetaGetFlags mNoAwb = 0x4 ∧ -- RAW10 only
    snapMetaGetSensorId mNoAwb = 0 ∧
    snapMetaGetWidth mNoAwb = 640 ∧
    snapMetaGetHeight mNoAwb = 480 ∧
    snapMetaGetAwbLo16 mNoAwb = 0 ∧
    -- Full 50 MP (8160x6144) fits without clamping
    snapMetaGetFlags m50Mp = 0x5 ∧
    snapMetaGetWidth m50Mp = 8160 ∧
    snapMetaGetHeight m50Mp = 6144 ∧
    snapMetaGetAwbLo16 m50Mp = 0x0200 ∧
    -- Oversized dimensions saturate at 14-bit max (16383) and set DIM_CLAMPED
    snapMetaGetFlags mClamp = 0x7 ∧
    snapMetaGetSensorId mClamp = 2 ∧
    snapMetaGetWidth mClamp = 16383 ∧
    snapMetaGetHeight mClamp = 16383 ∧
    snapMetaGetAwbLo16 mClamp = 0x00C0 := by
  decide

end SiloCameraOps
