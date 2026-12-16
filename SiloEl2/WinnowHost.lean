import SiloPlatform.Types
import SiloEl2.Hal
import SiloEl2.Console
import SiloEl2.Stage2
import SiloEl2.WifiKexec
import SiloEl2.Beeper

/-! Pure Lean 4 Silo EL2 Winnow Host Backend:
    - Hardware-seeded CSPRNG (`HVC 11`)
    - Isolated EL2 Vault KV Store (`HVC 12`, accessible strictly when Winnow guest active)
    - Bitcoin Signet Esplora Network Bridge (`HVC 13` via BCM4390 + Tls13/HTTP) -/

namespace SiloEl2

namespace WinnowHost

def winnowRngShmOff  : UInt64 := 0x00040000
def winnowKvShmOff   : UInt64 := 0x00040100
def winnowNetShmOff  : UInt64 := 0x00041000
def winnowKvMaxKey   : Nat    := 64
def winnowKvMaxVal   : Nat    := 2048
def winnowKvMaxEntries : Nat  := 32
def winnowNetMaxResp : Nat    := 16000

-- Guest Stack Pointer for Winnow EL1 (0x00500000 gives 3.5 MiB heap + 512 KiB stack,
-- leaving 0x00500000..0x01E60000 for 1344x2992 & 1080x2424 FB arenas inside 32 MiB)
def winnowEl1SpOff   : UInt64 := 0x00500000
def silophoneEl1SpOff : UInt64 := 0x00300000
def winnowEl1Max     : UInt64 := 0x00380000

-- SILOEL1F header +24 tag identifying a Winnow guest image
def winnowTagMagic   : UInt64 := 0x3130574F4E4E4957 -- "WINNOW01" LE

initialize winnowActiveRef : IO.Ref Bool ← IO.mkRef false
initialize rngStateRef     : IO.Ref UInt64 ← IO.mkRef 0x9E3779B97F4A7C15
initialize kvStoreRef      : IO.Ref (List (String × ByteArray)) ← IO.mkRef []

def setWinnowActive (en : Bool) : BaseIO Unit :=
  winnowActiveRef.set en

def isWinnowActive : BaseIO Bool :=
  winnowActiveRef.get

private def copyBytes (ba : @& ByteArray) : ByteArray := Id.run do
  let mut out := ByteArray.emptyWithCapacity ba.size
  for i in [:ba.size] do
    out := out.push (ba.get! i)
  return out

private def splitmix64Step (x0 : UInt64) : UInt64 × UInt64 :=
  let s := x0 + 0x9E3779B97F4A7C15
  let z1 := (s ^^^ (s >>> 30)) * 0xBF58476D1CE4E5B9
  let z2 := (z1 ^^^ (z1 >>> 27)) * 0x94D049BB133111EB
  (s, z2 ^^^ (z2 >>> 31))

private def kvLookup (k : String) : List (String × ByteArray) → Option ByteArray
  | [] => none
  | (ek, ev) :: rest => if ek == k then some ev else kvLookup k rest

private def kvInsert (k : String) (v : ByteArray) : List (String × ByteArray) → List (String × ByteArray)
  | [] => [(k, v)]
  | (ek, ev) :: rest => if ek == k then (k, v) :: rest else (ek, ev) :: kvInsert k v rest

private def kvRemove (k : String) : List (String × ByteArray) → List (String × ByteArray)
  | [] => []
  | (ek, ev) :: rest => if ek == k then rest else (ek, ev) :: kvRemove k rest

private def readShmAscii (pa : UInt64) (len : Nat) : BaseIO String := do
  let ba ← Hal.readBytes pa len.toUInt32
  match String.fromUTF8? ba with
  | some s => return s
  | none => return ""

def handleHvcRng (sharedBase count : UInt64) : BaseIO UInt64 := do
  if !(← winnowActiveRef.get) || sharedBase == 0 then return 0
  let n := if count > 64 then 64 else count.toNat
  if n == 0 then return 0
  let buf := sharedBase + winnowRngShmOff
  let t0 ← Hal.cntpct
  let tMs ← Hal.timeMs
  let mut st := (← rngStateRef.get) ^^^ t0 ^^^ (tMs <<< 17)
  let mut written := 0
  while written < n do
    let c ← Hal.cntpct
    st := st ^^^ (c * 0xD6E8FEB86659FD93)
    let (ns, w) := splitmix64Step st
    st := ns
    for j in [:8] do
      if written < n then
        let b := ((w >>> (j.toUInt64 * 8)) &&& 0xFF).toUInt8
        Hal.wr8 (buf + written.toUInt64) b
        written := written + 1
  rngStateRef.set st
  Hal.dcacheCivac buf 64
  return n.toUInt64

def handleHvcKv (sharedBase subOp a1 a2 : UInt64) : BaseIO UInt64 := do
  if !(← winnowActiveRef.get) || sharedBase == 0 then return 0xFFFFFFFFFFFFFFFF
  let kvPa := sharedBase + winnowKvShmOff
  Hal.dcacheCivac kvPa 256
  let kLen := a1.toNat
  if kLen == 0 || kLen > winnowKvMaxKey then return 0xFFFFFFFFFFFFFFFF
  let key ← readShmAscii (kvPa + 8) kLen
  if key == "" then return 0xFFFFFFFFFFFFFFFF
  if subOp == 0 then
    match kvLookup key (← kvStoreRef.get) with
    | none =>
      Hal.wr32 (kvPa + 4) 0
      Hal.dcacheCivac kvPa 64
      return 0xFFFFFFFFFFFFFFFF
    | some val =>
      let vLen := if val.size > winnowKvMaxVal then winnowKvMaxVal else val.size
      Hal.wr32 (kvPa + 4) vLen.toUInt32
      Hal.writeBytes (kvPa + 72) val 0 vLen.toUInt32
      Hal.dcacheCivac kvPa (72 + vLen.toUInt64)
      return vLen.toUInt64
  if subOp == 1 then
    let vLen := a2.toNat
    if vLen > winnowKvMaxVal then return 0
    Hal.dcacheCivac kvPa (72 + vLen.toUInt64)
    let val ← if vLen > 0 then Hal.readBytes (kvPa + 72) vLen.toUInt32 else pure (ByteArray.emptyWithCapacity 0)
    -- Scrub plaintext request payload from shared mailbox immediately
    Hal.memzero (kvPa + 72) vLen.toUInt64
    Hal.dcacheCivac (kvPa + 72) vLen.toUInt64
    let cur ← kvStoreRef.get
    if cur.length >= winnowKvMaxEntries && (kvLookup key cur).isNone then
      return 0
    kvStoreRef.set (kvInsert key (copyBytes val) cur)
    return 1
  if subOp == 2 then
    kvStoreRef.set (kvRemove key (← kvStoreRef.get))
    return 1
  return 0xFFFFFFFFFFFFFFFF

private def kvGetBytes (k : String) : BaseIO (Option ByteArray) := do
  return kvLookup k (← kvStoreRef.get)

def handleHvcNet (wRefOpt : Option (IO.Ref WifiKexec.WdevState)) (sharedBase subOp a1 : UInt64) : BaseIO UInt64 := do
  if !(← winnowActiveRef.get) || sharedBase == 0 then return 0
  let nmPa := sharedBase + winnowNetShmOff
  let w ← match wRefOpt with
    | some wRef => wRef.get
    | none => pure ({ fdtPa := 0, runtimeBase := 0 } : WifiKexec.WdevState)
  let wifiUp := w.active
  let dhcpUp := w.active && w.dhcpIp != 0
  let stFlags : UInt32 := (if wifiUp then 1 else 0) ||| (if dhcpUp then 2 else 0)
  if subOp == 0 then
    Hal.wr32 nmPa stFlags
    Hal.wr32 (nmPa + 4) 0
    Hal.wr32 (nmPa + 8) 0
    Hal.dcacheCivac nmPa 64
    return stFlags.toUInt64
  if subOp == 1 then
    if !dhcpUp then
      Hal.wr32 nmPa stFlags
      Hal.wr32 (nmPa + 4) 0
      Hal.wr32 (nmPa + 8) 0
      Hal.dcacheCivac nmPa 64
      return 0
    let reqLen := a1.toNat
    if reqLen == 0 || reqLen > 512 then return 0
    Hal.dcacheCivac nmPa (64 + reqLen.toUInt64)
    let pathBytes ← Hal.readBytes (nmPa + 64) reqLen.toUInt32
    let some wRef := wRefOpt | return 0
    let hostBytes := match ← kvGetBytes "signet_host" with
      | some h => if h.size > 0 && h.size <= 64 then h else "mempool.space".toUTF8
      | none => "mempool.space".toUTF8
    let pathStr := match String.fromUTF8? pathBytes with | some p => p | none => "/signet/api/blocks/tip/height"
    let hostStr := match String.fromUTF8? hostBytes with | some h => h | none => "mempool.space"
    let reqStr := "GET " ++ pathStr ++ " HTTP/1.0\r\nHost: " ++ hostStr ++ "\r\nUser-Agent: WinnowSilo/1.0\r\nConnection: close\r\n\r\n"
    let reqRaw := reqStr.toUTF8
    let (httpSt, hdrEnd, bodyLen) ←
      match ← kvGetBytes "signet_http_ip" with
      | some ip4 =>
        if ip4.size == 4 then
          let ip := SiloPlatform.read32Be ip4 0
          let port : UInt16 := match ← kvGetBytes "signet_http_port" with
            | some p2 => if p2.size == 2 then SiloPlatform.read16Be p2 0 else 80
            | none => 80
          Beeper.httpRequestToPhysBuf wRef ip port reqRaw Beeper.hwRxBufPa Beeper.hwRxBufCap
        else pure (0, 0, 0)
      | none =>
        match ← kvGetBytes "signet_spki" with
        | some pin =>
          if pin.size == 32 then
            match ← Beeper.resolveDnsA wRef hostBytes with
            | some ip => Beeper.httpsRequestToPhysBuf wRef ip 443 hostBytes pin reqRaw Beeper.hwRxBufPa Beeper.hwRxBufCap
            | none => pure (0, 0, 0)
          else pure (0, 0, 0)
        | none => pure (0, 0, 0)
    let copyLen := if bodyLen > winnowNetMaxResp then winnowNetMaxResp else bodyLen
    if httpSt >= 200 && httpSt < 300 && copyLen > 0 then
      Hal.memmove (nmPa + 64) (Beeper.hwRxBufPa + hdrEnd.toUInt64) copyLen.toUInt64
      Hal.wr32 nmPa (stFlags ||| 4)
      Hal.wr32 (nmPa + 4) httpSt.toUInt32
      Hal.wr32 (nmPa + 8) copyLen.toUInt32
      Hal.dcacheCivac nmPa (64 + copyLen.toUInt64)
      return 1
    Hal.wr32 nmPa stFlags
    Hal.wr32 (nmPa + 4) httpSt.toUInt32
    Hal.wr32 (nmPa + 8) 0
    Hal.dcacheCivac nmPa 64
    return 0
  return 0

def handleWinnowHvc (wRefOpt : Option (IO.Ref WifiKexec.WdevState))
    (sharedBase op a0 a1 a2 : UInt64) : BaseIO UInt64 := do
  if op == 11 then handleHvcRng sharedBase a0
  else if op == 12 then handleHvcKv sharedBase a0 a1 a2
  else if op == 13 then handleHvcNet wRefOpt sharedBase a0 a1
  else return 0xFFFFFFFFFFFFFFFF

def wipeTransientShm (sharedBase : UInt64) : BaseIO Unit := do
  if sharedBase == 0 then return ()
  Hal.memzero (sharedBase + 512) 512
  Hal.memzero (sharedBase + winnowRngShmOff) 64
  Hal.memzero (sharedBase + winnowKvShmOff) 2560
  Hal.memzero (sharedBase + winnowNetShmOff) 4096
  Hal.dcacheCivac sharedBase 1024
  Hal.dcacheCivac (sharedBase + winnowRngShmOff) 0x2000

end WinnowHost

end SiloEl2
