import LeanNative.Erase
import WinnowApp.View
import WinnowApp.Update
import Winnow.Keys.BIP39
import Winnow.Keys.BIP32
import Winnow.Keys.BIP86
import Winnow.Crypto.Bech32
import Winnow.Crypto.Sha2

/-! Standalone EL1 Winnow Wallet guest application (`SILOEL1F`) on Silo EL2.
    Strictly defaults to Bitcoin Signet / Testnet (`coinType = 1`, `tb` Bech32m HRP,
    `forcedNetwork := some .signet`); NEVER defaults to mainnet. -/

namespace WinnowEl1
open WinnowApp LeanNative Winnow Winnow.Keys

@[extern "winnow_hvc_time_ms"]         opaque hvcTimeMs         : BaseIO UInt64
@[extern "winnow_hvc_rng_bytes"]       opaque hvcRngBytes       (n : UInt32) : BaseIO ByteArray
@[extern "winnow_hvc_kv_get"]          opaque hvcKvGet          (key : @& String) : BaseIO ByteArray
@[extern "winnow_hvc_kv_put"]          opaque hvcKvPut          (key : @& String) (val : @& ByteArray) : BaseIO UInt8
@[extern "winnow_hvc_kv_del"]          opaque hvcKvDel          (key : @& String) : BaseIO UInt8
@[extern "winnow_hvc_net_status"]      opaque hvcNetStatus      : BaseIO UInt32
@[extern "winnow_hvc_signet_get"]      opaque hvcSignetGet      (path : @& String) : BaseIO String
@[extern "winnow_hvc_request_exit_silo"] opaque hvcRequestExitSilo : BaseIO Unit
@[extern "winnow_hvc_log"]               opaque hvcLog             (s : @& String) : BaseIO Unit

structure WinnowState where
  model        : Model
  mnemonic     : Option String := none
  recvIdx      : Nat := 0
  tipHeight    : Nat := 0
  balanceSats  : Nat := 0
  utxoCount    : Nat := 0
  clipboard    : String := ""
  kbdPath      : Option (List Nat) := none
  kbdText      : String := ""
  kbdDigits    : Bool := false
  deriving Inhabited

private def kvKeyMnemonic : String := "signet_mnemonic"
private def kvKeyRecvIdx  : String := "signet_recv_idx"

private def signetSettings : Settings :=
  { network := .signet
    appearance := .dark
    signet := { explorer := .mempool }
    bluetoothIntroShown := true
    hardwareCardDismissed := true
    multipartyCardDismissed := true }

private def initialModel : Model :=
  { active := true
    stage := .onboarding
    forcedNetwork := some .signet
    settings := signetSettings
    cloud := { available := [], busy := false, issue := none } }

private def deriveSignetTaprootAddress (mnemonic : String) (idx : Nat) : Except String String := do
  if let .error e := BIP39.validate mnemonic then
    throw s!"BIP39 error: {e.name}"
  let seed := BIP39.seed mnemonic ""
  let master ← match HDKey.ofSeed seed with
    | .ok k => pure k
    | .error _ => throw "BIP32 master key error"
  -- Strict Signet/Testnet coin type = 1 (m/86'/1'/0')
  let acct ← match BIP86.accountKey master (coinType := 1) (account := 0) with
    | .ok k => pure k
    | .error _ => throw "BIP86 account key error"
  let extKey ← match acct.derived s!"0/{idx}" with
    | .ok k => pure k
    | .error _ => throw "BIP86 derive path error"
  let internalKey := BIP86.xonlyPublicKey extKey
  let tweaked ← match BIP86.tweakedOutputKey internalKey with
    | .ok q => pure q
    | .error _ => throw "TapTweak key error"
  -- Strict Signet/Testnet HRP = "tb", witness version 1 (Taproot Bech32m)
  match SegwitAddress.encode "tb" 1 tweaked with
  | .ok addr => pure addr
  | .error e => throw s!"Bech32m error: {e.name}"

private def parseNatField? (json key : String) : Option Nat := Id.run do
  let needle := "\"" ++ key ++ "\":"
  let parts := json.splitOn needle
  match parts with
  | _ :: rest :: _ =>
    let trimmed := rest.trimAsciiStart.copy
    let digits := String.ofList (trimmed.toList.takeWhile Char.isDigit)
    if digits.isEmpty then none else digits.toNat?
  | _ => none

private def readStoredMnemonic : BaseIO (Option String) := do
  let ba ← hvcKvGet kvKeyMnemonic
  if ba.size == 0 then return none
  match String.fromUTF8? ba with
  | some s =>
    let t := s.trimAscii.copy
    if t.isEmpty then return none
    match BIP39.validate t with
    | .ok () => return some t
    | .error _ => return none
  | none => return none

private def readStoredRecvIdx : BaseIO Nat := do
  let ba ← hvcKvGet kvKeyRecvIdx
  if ba.size == 0 then return 0
  match String.fromUTF8? ba with
  | some s => return s.trimAscii.copy.toNat?.getD 0
  | none => return 0

private def signetSummary (st : WinnowState) : BaseIO (Status × SyncPhase) := do
  let netSt ← hvcNetStatus
  let dhcpUp := (netSt &&& 2) != 0
  let mut tip := st.tipHeight
  let mut bal := st.balanceSats
  let mut txCnt := st.utxoCount
  let mut peers := 0
  let mut errMsg : Option String :=
    if dhcpUp then none else some "Signet offline — connect Wi-Fi in Silo Settings"
  let mut phase : SyncPhase := if dhcpUp then .synced else .peerDiscoveryFailed
  if dhcpUp then
    let tipBody ← hvcSignetGet "/signet/api/blocks/tip/height"
    match tipBody.trimAscii.copy.toNat? with
    | some h =>
      tip := h
      peers := 1
    | none =>
      errMsg := some "Signet Esplora idle (provision SPKI pin or local Esplora in KV)"
      phase := .peerDiscoveryFailed
    if let some mn := st.mnemonic then
      if let .ok addr := deriveSignetTaprootAddress mn st.recvIdx then
        let addrJson ← hvcSignetGet ("/signet/api/address/" ++ addr)
        if !addrJson.isEmpty then
          let funded := (parseNatField? addrJson "funded_txo_sum").getD 0
          let spent := (parseNatField? addrJson "spent_txo_sum").getD 0
          let cnt := (parseNatField? addrJson "tx_count").getD 0
          bal := if funded >= spent then funded - spent else 0
          txCnt := cnt
          peers := 1
          errMsg := none
          phase := .synced
  let status : Status :=
    { balance := Int.ofNat bal
      utxoCount := txCnt
      peerCount := peers
      tipHeight := tip
      nextScanHeight := tip
      syncing := false
      lastSyncError := errMsg
      lastCheckedAgo := if peers > 0 then some "just now" else none }
  return (status, phase)

private def isSpaceSep (s : String) : List String :=
  (s.splitOn " ").filter (fun w => !w.isEmpty)

partial def runCmds (st : WinnowState) : List Cmd → BaseIO WinnowState
  | [] => return st
  | c :: rest => do
    match c with
    | .openURL url =>
      if url == "silo://exit" then
        hvcRequestExitSilo
      runCmds st rest
    | .saveSettings s =>
      let s' := { s with network := .signet }
      runCmds { st with model := { st.model with settings := s' } } rest
    | .openWallet g _net _isBoot =>
      let (status, phase) ← signetSummary st
      let summary : WalletSummary := { id := "signet-0", slot := "", active := true, name := "Signet Vault" }
      match st.mnemonic with
      | some _ =>
        let (m1, cs1) := WinnowApp.step (.host (.walletPlace g "" [summary])) st.model
        let (m2, cs2) := WinnowApp.step (.host (.booted g (.opened "signet-0"))) m1
        let (m3, cs3) := WinnowApp.step (.host (.snapshot g status phase true)) m2
        runCmds { st with model := m3 } (cs1 ++ cs2 ++ cs3 ++ rest)
      | none =>
        let (m1, cs1) := WinnowApp.step (.host (.booted g .missing)) st.model
        runCmds { st with model := m1 } (cs1 ++ rest)
    | .createWallet g _net =>
      let ent ← hvcRngBytes 16
      match BIP39.mnemonic ent with
      | .error e =>
        let (m1, cs1) := WinnowApp.step (.host (.failed g (.wallet .create) false s!"Entropy error: {e.name}")) st.model
        runCmds { st with model := m1 } (cs1 ++ rest)
      | .ok words =>
        match deriveSignetTaprootAddress words 0 with
        | .error err =>
          let (m1, cs1) := WinnowApp.step (.host (.failed g (.wallet .create) false err)) st.model
          runCmds { st with model := m1 } (cs1 ++ rest)
        | .ok _addr =>
          let _ ← hvcKvPut kvKeyMnemonic words.toUTF8
          let _ ← hvcKvPut kvKeyRecvIdx "0".toUTF8
          let st1 := { st with mnemonic := some words, recvIdx := 0, balanceSats := 0, utxoCount := 0 }
          let summary : WalletSummary := { id := "signet-0", slot := "", active := true, name := "Signet Vault" }
          let (m1, cs1) := WinnowApp.step (.host (.walletPlace g "" [summary])) st1.model
          let (m2, cs2) := WinnowApp.step (.host (.created g "signet-0")) m1
          runCmds { st1 with model := m2 } (cs1 ++ cs2 ++ rest)
    | .importWallet g _net txt =>
      let clean := " ".intercalate (isSpaceSep txt.trimAscii.copy)
      match BIP39.validate clean with
      | .ok () =>
        match deriveSignetTaprootAddress clean 0 with
        | .error err =>
          let (m1, cs1) := WinnowApp.step (.host (.failed g (.wallet .importWallet) false err)) st.model
          runCmds { st with model := m1 } (cs1 ++ rest)
        | .ok addr =>
          let _ ← hvcKvPut kvKeyMnemonic clean.toUTF8
          let _ ← hvcKvPut kvKeyRecvIdx "0".toUTF8
          let st1 := { st with mnemonic := some clean, recvIdx := 0 }
          let summary : WalletSummary := { id := "signet-0", slot := "", active := true, name := "Signet Vault" }
          let (m1, cs1) := WinnowApp.step (.host (.walletPlace g "" [summary])) st1.model
          let (m2, cs2) := WinnowApp.step (.host (.imported g "signet-0" s!"Signet BIP86 (tb1p)\n{addr}")) m1
          runCmds { st1 with model := m2 } (cs1 ++ cs2 ++ rest)
      | .error e =>
        let (m1, cs1) := WinnowApp.step (.host (.failed g (.wallet .importWallet) false s!"Enter 12/24 BIP39 Signet words ({e.name})")) st.model
        runCmds { st with model := m1 } (cs1 ++ rest)
    | .receiveAddress g fresh =>
      let newIdx := if fresh then st.recvIdx + 1 else st.recvIdx
      if fresh then
        let _ ← hvcKvPut kvKeyRecvIdx (toString newIdx).toUTF8
      let st1 := { st with recvIdx := newIdx }
      match st1.mnemonic with
      | some mn =>
        match deriveSignetTaprootAddress mn newIdx with
        | .ok addr =>
          let (m1, cs1) := WinnowApp.step (.host (.receiveAddress g addr)) st1.model
          runCmds { st1 with model := m1 } (cs1 ++ rest)
        | .error err =>
          let (m1, cs1) := WinnowApp.step (.host (.failed g (.payment .receive) false err)) st1.model
          runCmds { st1 with model := m1 } (cs1 ++ rest)
      | none =>
        let (m1, cs1) := WinnowApp.step (.host (.failed g (.payment .receive) false "No Signet wallet open")) st1.model
        runCmds { st1 with model := m1 } (cs1 ++ rest)
    | .revealPhrase g epoch =>
      let words := match st.mnemonic with
        | some mn => isSpaceSep mn
        | none => []
      let (m1, cs1) := WinnowApp.step (.host (.revealed g epoch words)) st.model
      runCmds { st with model := m1 } (cs1 ++ rest)
    | .deleteWallet g =>
      let _ ← hvcKvDel kvKeyMnemonic
      let _ ← hvcKvDel kvKeyRecvIdx
      let st1 := { st with mnemonic := none, recvIdx := 0, balanceSats := 0, utxoCount := 0 }
      let (m1, cs1) := WinnowApp.step (.host (.deleted g)) st1.model
      runCmds { st1 with model := m1 } (cs1 ++ rest)
    | .refresh g | .syncNow g | .retryPeers g | .startNetworking g _ | .reconnect g _ =>
      let (status, phase) ← signetSummary st
      let st1 := { st with tipHeight := status.tipHeight, balanceSats := status.balance.toNat, utxoCount := status.utxoCount }
      let (m1, cs1) := WinnowApp.step (.host (.snapshot g status phase true)) st1.model
      runCmds { st1 with model := m1 } (cs1 ++ rest)
    | .copy text _ =>
      runCmds { st with clipboard := text } rest
    | .paste target =>
      let (m1, cs1) := WinnowApp.step (.host (.pasted target st.clipboard)) st.model
      runCmds { st with model := m1 } (cs1 ++ rest)
    | _ =>
      runCmds st rest

@[export ln_uk_init_state]
def initState : BaseIO WinnowState := do
  let mn ← readStoredMnemonic
  let idx ← readStoredRecvIdx
  let st0 : WinnowState := { model := initialModel, mnemonic := mn, recvIdx := idx }
  let (m1, cs1) := WinnowApp.step (.host (.settingsLoaded signetSettings)) st0.model
  runCmds { st0 with model := m1 } cs1

private def hasToolbar : List (Html Msg) → Bool
  | [] => false
  | .toolbar _ :: _ => true
  | _ :: xs => hasToolbar xs

private def kbdBtn (lbl cmd : String) : Html Msg :=
  .button lbl .secondary (some (.setExpanded ("__kbd:" ++ cmd) false))

private def kbdSection (st : WinnowState) : Html Msg :=
  let rowKeys :=
    if st.kbdDigits then
      [["1","2","3","4","5"],["6","7","8","9","0"],[".","-","SPC","BKSP","DONE"]]
    else
      [["a","b","c","d","e","f"],["g","h","i","j","k","l"],
       ["m","n","o","p","q","r"],["s","t","u","v","w","x"],
       ["y","z","123","SPC","BKSP","DONE"]]
  let rows : List (Html Msg) := rowKeys.map fun ks =>
    .row (ks.map fun k => kbdBtn k k)
  .section "Keyboard" (s!"Typing: {st.kbdText}") rows

private partial def attachKbdToList (kbd : Html Msg) : List (Html Msg) → List (Html Msg) × Bool
  | [] => ([], false)
  | c :: cs =>
    match attachKbdToList kbd cs with
    | (cs', true) => (c :: cs', true)
    | (_, false) =>
      match c with
      | .sheet t d scs lt sz =>
        let (scs', ok) := attachKbdToList kbd scs
        if ok then (.sheet t d scs' lt sz :: cs, true) else (.sheet t d (scs ++ [kbd]) lt sz :: cs, true)
      | .list items => (.list (items ++ [kbd]) :: cs, true)
      | other => (other :: cs, false)

private def attachKbdToChildren (cs : List (Html Msg)) (st : WinnowState) : List (Html Msg) :=
  if st.kbdPath.isNone then cs
  else
    let kbd := kbdSection st
    let (cs', ok) := attachKbdToList kbd cs
    if ok then cs' else cs ++ [kbd]

private def addExitButton (cs : List (Html Msg)) : List (Html Msg) :=
  let exitBtn : Html Msg := .button "Back to Silo" .plain (some (.openURL "silo://exit"))
  if hasToolbar cs then
    cs.map fun
      | .toolbar bs => .toolbar (bs ++ [exitBtn])
      | other => other
  else
    [.toolbar [exitBtn]] ++ cs

private def injectBackToSilo (st : WinnowState) (v : Html Msg) : Html Msg :=
  match v with
  | .screen title back cs onRefresh largeTitle depth =>
    let cs1 := attachKbdToChildren cs st
    match back with
    | none => .screen (if title == "Winnow" then "Winnow (Signet)" else title) none (addExitButton cs1) onRefresh largeTitle depth
    | some _ => .screen title back cs1 onRefresh largeTitle depth
  | other => other

@[export ln_uk_view_wire]
def viewWire (st : WinnowState) : Html Msg × Wire :=
  let v := injectBackToSilo st (WinnowApp.view st.model)
  (v, v.toWire)

@[export ln_uk_open_kbd]
def openKbd (st : WinnowState) (path : List Nat) (curVal : String) : WinnowState :=
  { st with kbdPath := some path, kbdText := curVal }

@[export ln_uk_dispatch]
def dispatch (v : Html Msg) (path : List Nat) (ev : LeanNative.Event) : Option Msg :=
  v.dispatch path ev

private def applyKbdCmd (st : WinnowState) (cmd : String) (v : Html Msg) : BaseIO WinnowState := do
  if cmd == "DONE" then
    return { st with kbdPath := none }
  if cmd == "123" then
    return { st with kbdDigits := !st.kbdDigits }
  let nextText :=
    if cmd == "BKSP" then String.ofList st.kbdText.toList.dropLast
    else if cmd == "SPC" then st.kbdText ++ " "
    else if cmd == "CLR" then ""
    else st.kbdText ++ cmd
  let st1 := { st with kbdText := nextText }
  match st.kbdPath with
  | none => return st1
  | some path =>
    match v.dispatch path (.input nextText) with
    | some appMsg =>
      let (m1, cs) := WinnowApp.step appMsg st1.model
      runCmds { st1 with model := m1 } cs
    | none => return st1

@[export ln_uk_step_state]
def stepState (st : WinnowState) (v : Html Msg) (msg : Msg) : BaseIO WinnowState := do
  match msg with
  | .setExpanded key false =>
    if key.startsWith "__kbd:" then
      let cmd := (key.drop 6).toString
      return (← applyKbdCmd st cmd v)
  | _ => pure ()
  let (m1, cs) := WinnowApp.step msg st.model
  -- Enforce Signet/Testnet invariant: never allow accidental mainnet default
  let m2 := if m1.forcedNetwork.isNone then { m1 with forcedNetwork := some .signet } else m1
  runCmds { st with model := m2 } cs

@[export ln_uk_sync_state]
def syncState (st : WinnowState) : BaseIO WinnowState := do
  let (m1, cs) := WinnowApp.step .syncNow st.model
  runCmds { st with model := m1 } cs

@[export ln_uk_boot_self_test]
def bootSelfTest : BaseIO UInt64 := do
  -- 1. Exercise EL2 CSPRNG HVC 11 (must succeed)
  let rng ← hvcRngBytes 16
  let tRng := rng.size == 16
  -- 2. Exercise BIP39 standard test vector (16 zero bytes) + BIP86 Signet (coinType=1, hrp="tb")
  let zero16 : ByteArray := ByteArray.mk (Array.replicate 16 0)
  let tDerive ← match BIP39.mnemonic zero16 with
    | .error e =>
      hvcLog s!"[WINNOW/ERR] mnemonic: {e.name}\n"
      pure false
    | .ok words =>
      match deriveSignetTaprootAddress words 0 with
      | .ok addr =>
        hvcLog s!"[WINNOW/TEST] signet_addr={addr}\n"
        pure (addr.startsWith "tb1p")
      | .error err =>
        hvcLog s!"[WINNOW/ERR] derive: {err}\n"
        pure false
  -- 3. Exercise View -> Wire rendering with Back to Silo injection
  let st ← initState
  let (_, wire) := viewWire st
  let tWire := match wire with | .screen .. => true | _ => false
  let mut passed : UInt64 := 0
  if tRng then passed := passed ||| 1
  if tDerive then passed := passed ||| 2
  if tWire then passed := passed ||| 4
  return passed

end WinnowEl1
