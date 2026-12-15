import LeanNative.Journey.Trace

/-! # QemuJourney.Main: Journey v2 Unikernel System Journey for QEMU EL2 Silo

Runs `./build.sh` (with `SILO_SKIP_QEMU=0` and a python3 timeout guard), runs the macOS host
reference oracle (`build/fb_host_ref`), captures the full ARM64 EL2/EL1 UART transcript, checks
all 8 live security, split-trust FramebufferShell parity, and Voice HVC contract tests plus
summary/PSCI shutdown and zero unexpected exceptions, validates non-vacuity via `RunTrace.validate`,
and writes `trace.json` and `trace.md`. -/

open Lean LeanNative.Journey

namespace QemuJourney.Main

private def countOccurrences (haystack needle : String) : Nat :=
  if needle.isEmpty then 0 else (haystack.splitOn needle).length - 1

private def hasSubstr (haystack needle : String) : Bool :=
  countOccurrences haystack needle > 0

/-- Extract the first unsigned decimal integer immediately following `prefix` in `text`. -/
private def extractNatAfter? (text pfx : String) : Option Nat :=
  match text.splitOn pfx with
  | _ :: rest :: _ =>
    let stripped := rest.dropWhile fun c => c == ' ' || c == '\t'
    let digits := stripped.takeWhile Char.isDigit
    if digits.isEmpty then none else digits.toNat?
  | _ => none

private def isHexChar (c : Char) : Bool :=
  c.isDigit || ('a' <= c && c <= 'f') || ('A' <= c && c <= 'F')

/-- Extract a lowercase 16-hex-digit value following `pfx` (e.g. `fb_hash=0x`). -/
private def extractHex16After? (text pfx : String) : Option String :=
  match text.splitOn pfx with
  | _ :: rest :: _ =>
    let hex := (rest.takeWhile isHexChar).toString.toLower
    if hex.length == 16 then some s!"0x{hex}" else none
  | _ => none

private def runHostRef (repoRoot : System.FilePath) : IO (UInt32 × String) := do
  let absRoot ← IO.FS.realPath repoRoot
  let out ← IO.Process.output {
    cmd := (absRoot / "build" / "fb_host_ref").toString
    cwd := some absRoot
  }
  let combined := if out.stderr.isEmpty then out.stdout else out.stdout ++ "\n" ++ out.stderr
  return (out.exitCode, combined)

private def locateRepoRoot : IO System.FilePath := do
  if ← (System.FilePath.mk "build.sh").pathExists then
    return "."
  else if ← (System.FilePath.mk "../../build.sh").pathExists then
    return "../.."
  else
    throw (IO.userError "could not locate build.sh (run from repo root or tests/qemu_journey)")

private def runBuildAndQemu (repoRoot : System.FilePath) (timeoutSec : Nat) : IO (UInt32 × String) := do
  let pyScript :=
    "import os, subprocess, sys\n" ++
    "timeout_s = float(sys.argv[1])\n" ++
    "env = os.environ.copy()\n" ++
    "env['SILO_SKIP_QEMU'] = '0'\n" ++
    "try:\n" ++
    "    p = subprocess.run(['./build.sh'], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace', timeout=timeout_s)\n" ++
    "    sys.stdout.write(p.stdout)\n" ++
    "    sys.exit(p.returncode)\n" ++
    "except subprocess.TimeoutExpired as e:\n" ++
    "    if e.stdout:\n" ++
    "        out = e.stdout.decode('utf-8', 'replace') if isinstance(e.stdout, bytes) else e.stdout\n" ++
    "        sys.stdout.write(out)\n" ++
    "    sys.stdout.write(f'\\nERROR: ./build.sh timed out after {timeout_s}s\\n')\n" ++
    "    sys.exit(124)\n"
  let out ← IO.Process.output {
    cmd := "python3"
    args := #["-c", pyScript, toString timeoutSec]
    cwd := some repoRoot
  }
  let combined := if out.stderr.isEmpty then out.stdout else out.stdout ++ "\n" ++ out.stderr
  return (out.exitCode, combined)

private structure PhaseBuilder where
  tag : String
  startMs : Nat
  events : Array TraceEvent := #[]
  allPassed : Bool := true
  firstFailure : Option String := none

private def PhaseBuilder.check (pb : PhaseBuilder) (tag expected actual : String) (ok : Bool) (atMs : Nat) : PhaseBuilder :=
  let ev := TraceEvent.oracleChecked pb.tag tag expected actual ok atMs
  let firstFailure :=
    if !ok && pb.firstFailure.isNone then
      some s!"{tag}: actual=\"{actual}\" expected=\"{expected}\""
    else pb.firstFailure
  { pb with
    events := pb.events.push ev
    allPassed := pb.allPassed && ok
    firstFailure }

private def PhaseBuilder.finish (pb : PhaseBuilder) (endMs : Nat) : PhaseRecord :=
  let startEv := TraceEvent.phaseStart pb.tag false pb.startMs
  let endEv := TraceEvent.phaseEnd pb.tag false endMs pb.allPassed pb.firstFailure
  { tag := pb.tag
    allowEmpty := false
    startMs := pb.startMs
    endMs
    passed := pb.allPassed
    failure := pb.firstFailure
    events := (#[startEv] ++ pb.events).push endEv }

private def buildTrace (t0 tDone : Nat) (rc : UInt32) (uart : String)
    (hostRc : UInt32) (hostOut : String) : RunTrace :=
  let relDone := tDone - t0

  -- Phase 1: build-and-boot
  let p1 := ({ tag := "build-and-boot", startMs := 0 } : PhaseBuilder)
    |>.check "qemu-exit-code" "0" (toString rc) (rc == 0) relDone
    |>.check "no-unexpected-exception" "0"
      (toString (countOccurrences uart "UNEXPECTED EXCEPTION"))
      (countOccurrences uart "UNEXPECTED EXCEPTION" == 0) relDone
    |>.check "el2-el1-boot" "CurrentEL=2 and CurrentEL=1"
      (s!"EL2={hasSubstr uart "CurrentEL=2"}, EL1={hasSubstr uart "CurrentEL=1"}")
      (hasSubstr uart "CurrentEL=2" && hasSubstr uart "CurrentEL=1") relDone
    |>.finish relDone

  -- Phase 2: stage2-and-smc
  let p2 := ({ tag := "stage2-and-smc", startMs := relDone } : PhaseBuilder)
    |>.check "test-1-stage2-block" "Test 1 PASS + Stage-2 fault blocked"
      (s!"pass={hasSubstr uart "Test 1 PASS"}, fault={hasSubstr uart "HARDWARE STAGE-2 FAULT BLOCKED!"}")
      (hasSubstr uart "Test 1 PASS" && hasSubstr uart "HARDWARE STAGE-2 FAULT BLOCKED!") relDone
    |>.check "test-2-smc-block" "Test 2 PASS + SMC denied"
      (s!"pass={hasSubstr uart "Test 2 PASS"}, denied={hasSubstr uart "TRAPPED SMC BLOCKED by Lean filter!"}")
      (hasSubstr uart "Test 2 PASS" && hasSubstr uart "TRAPPED SMC BLOCKED by Lean filter!") relDone
    |>.finish relDone

  -- Phase 3: ipc-and-vault
  let wipedBytes? := extractNatAfter? uart "objects, "
  let summaryWipedBytes? :=
    match uart.splitOn "@[secret] wipes executed:" with
    | _ :: rest :: _ => extractNatAfter? rest "("
    | _ => none
  let effectiveWipedBytes := summaryWipedBytes?.orElse (fun _ => wipedBytes?) |>.getD 0
  let p3 := ({ tag := "ipc-and-vault", startMs := relDone } : PhaseBuilder)
    |>.check "test-3-sms-hvc" "Test 3 PASS + valid SMS ACK"
      (s!"pass={hasSubstr uart "Test 3 PASS"}, ack={hasSubstr uart "Lean HVC(MODEM_SMS): valid SMS"}")
      (hasSubstr uart "Test 3 PASS" && hasSubstr uart "Lean HVC(MODEM_SMS): valid SMS") relDone
    |>.check "test-4-camera-hvc" "Test 4 PASS + camera frame accepted"
      (s!"pass={hasSubstr uart "Test 4 PASS"}, ack={hasSubstr uart "Lean HVC(CAMERA_FRAME): accepted"}")
      (hasSubstr uart "Test 4 PASS" && hasSubstr uart "Lean HVC(CAMERA_FRAME): accepted") relDone
    |>.check "test-5-secret-vault" "Test 5 PASS + >0 bytes wiped"
      (s!"pass={hasSubstr uart "Test 5 PASS"}, wipedBytes={effectiveWipedBytes}")
      (hasSubstr uart "Test 5 PASS" && effectiveWipedBytes > 0) relDone
    |>.finish relDone

  -- Phase 4: hvc-capability-gate
  let summaryAllowed := extractNatAfter? uart "LeanNative HVC caps allowed:"
  let summaryDenied := extractNatAfter? uart "LeanNative HVC caps denied :"
  let uartAllowedLines := countOccurrences uart "[EL2/SILO] HVC CAP ALLOWED op="
  let uartDeniedLines := countOccurrences uart "[EL2/SILO] HVC CAP DENIED (EPERM) op="
  let p4 := ({ tag := "hvc-capability-gate", startMs := relDone } : PhaseBuilder)
    |>.check "test-6-lnhvccaps-gate" "Test 6 PASS"
      (toString (hasSubstr uart "Test 6 PASS"))
      (hasSubstr uart "Test 6 PASS") relDone
    |>.check "hvc-caps-allowed-count" "summary=3, lines=3"
      (s!"summary={summaryAllowed.map toString |>.getD "missing"}, lines={uartAllowedLines}")
      (summaryAllowed == some 3 && uartAllowedLines == 3) relDone
    |>.check "hvc-caps-denied-count" "summary=3, lines=3"
      (s!"summary={summaryDenied.map toString |>.getD "missing"}, lines={uartDeniedLines}")
      (summaryDenied == some 3 && uartDeniedLines == 3) relDone
    |>.finish relDone

  -- Phase 5: el1-framebuffer-parity
  let hostFbHash? := extractHex16After? hostOut "HOST_FB_HASH=0x"
  let hostOwnerHash? := extractHex16After? hostOut "HOST_OWNER_HASH=0x"
  let el1FbHash? := extractHex16After? uart "fb_hash=0x"
  let el1OwnerHash? := extractHex16After? uart "owner_hash=0x"
  let bandDeniedCnt := extractNatAfter? uart "Split-trust band denied :"
  let fbAcceptedCnt := extractNatAfter? uart "Split-trust FB accepted :"
  let p5 := ({ tag := "el1-framebuffer-parity", startMs := relDone } : PhaseBuilder)
    |>.check "test-7-el1-fb-pass" "Test 7 PASS"
      (toString (hasSubstr uart "Test 7 PASS"))
      (hasSubstr uart "Test 7 PASS") relDone
    |>.check "split-trust-band-denied" "summary=1, uart=true"
      (s!"summary={bandDeniedCnt.map toString |>.getD "missing"}, uart={hasSubstr uart "SPLIT-TRUST FB DENIED"}")
      (bandDeniedCnt == some 1 && hasSubstr uart "SPLIT-TRUST FB DENIED") relDone
    |>.check "split-trust-fb-accepted" "summary=1, uart=true"
      (s!"summary={fbAcceptedCnt.map toString |>.getD "missing"}, uart={hasSubstr uart "SPLIT-TRUST FB ACCEPTED"}")
      (fbAcceptedCnt == some 1 && hasSubstr uart "SPLIT-TRUST FB ACCEPTED") relDone
    |>.check "host-el1-fb-hash-parity" (hostFbHash?.getD "missing")
      (s!"hostRc={hostRc}, el1={el1FbHash?.getD "missing"}")
      (hostRc == 0 && hostFbHash?.isSome && el1FbHash? == hostFbHash?) relDone
    |>.check "host-el1-owner-hash-parity" (hostOwnerHash?.getD "missing")
      (s!"hostRc={hostRc}, el1={el1OwnerHash?.getD "missing"}")
      (hostRc == 0 && hostOwnerHash?.isSome && el1OwnerHash? == hostOwnerHash?) relDone
    |>.finish relDone

  -- Phase 6: voice-hvc-contract
  let voiceDeniedCnt := extractNatAfter? uart "Voice HVC denied        :"
  let voiceAcceptedCnt := extractNatAfter? uart "Voice HVC accepted      :"
  let voiceDeniedLines := countOccurrences uart "[EL2/SILO] VOICE HVC DENIED (EPERM)"
  let p6 := ({ tag := "voice-hvc-contract", startMs := relDone } : PhaseBuilder)
    |>.check "test-8-voice-hvc-pass" "Test 8 PASS"
      (toString (hasSubstr uart "Test 8 PASS"))
      (hasSubstr uart "Test 8 PASS") relDone
    |>.check "voice-hvc-denied-count" "summary=2, lines=2"
      (s!"summary={voiceDeniedCnt.map toString |>.getD "missing"}, lines={voiceDeniedLines}")
      (voiceDeniedCnt == some 2 && voiceDeniedLines == 2) relDone
    |>.check "voice-hvc-accepted-count" "summary=1, uart=true"
      (s!"summary={voiceAcceptedCnt.map toString |>.getD "missing"}, uart={hasSubstr uart "[EL2/SILO] VOICE HVC ACCEPTED"}")
      (voiceAcceptedCnt == some 1 && hasSubstr uart "[EL2/SILO] VOICE HVC ACCEPTED") relDone
    |>.finish relDone

  -- Phase 7: shutdown-summary
  let guestPassed := extractNatAfter? uart "Lean HVC(BLOB_VM_DONE): guest reported "
  let p7 := ({ tag := "shutdown-summary", startMs := relDone } : PhaseBuilder)
    |>.check "guest-tests-passed" "8"
      (guestPassed.map toString |>.getD "missing")
      (guestPassed == some 8) relDone
    |>.check "all-checks-psci-off" "ALL CHECKS PASSED -> PSCI SYSTEM_OFF"
      (toString (hasSubstr uart "ALL CHECKS PASSED -> PSCI SYSTEM_OFF"))
      (hasSubstr uart "ALL CHECKS PASSED -> PSCI SYSTEM_OFF") relDone
    |>.finish relDone

  let phases := #[p1, p2, p3, p4, p5, p6, p7]
  let allEvents := phases.foldl (fun acc p => acc ++ p.events) #[]
  let firstFail := phases.findSome? (·.failure)
  let passed := phases.all (·.passed)
  { slug := "qemu-silo-el2-system-journey"
    passed
    startMs := 0
    endMs := relDone
    failure := firstFail
    phases
    events := allEvents }

end QemuJourney.Main

def main (args : List String) : IO UInt32 := do
  let repoRoot ← QemuJourney.Main.locateRepoRoot
  let outDir : System.FilePath :=
    match args with
    | p :: _ => p
    | [] => repoRoot / "build" / "qemu-journey"
  let timeoutSec : Nat :=
    match (← IO.getEnv "SILO_QEMU_TIMEOUT").bind String.toNat? with
    | some n => max (n + 60) 120
    | none => 120

  IO.println s!"qemu-journey: running {repoRoot}/build.sh (timeout={timeoutSec}s)..."
  let t0 ← IO.monoMsNow
  let (rc, uart) ← QemuJourney.Main.runBuildAndQemu repoRoot timeoutSec
  let (hostRc, hostOut) ←
    if rc == 0 then QemuJourney.Main.runHostRef repoRoot
    else pure (1, "skipped (build/QEMU failed)")
  let tDone ← IO.monoMsNow

  let baseTrace := QemuJourney.Main.buildTrace t0 tDone rc uart hostRc hostOut
  let (trace, validationErr?) :=
    match baseTrace.validate with
    | .ok () => (baseTrace, none)
    | .error e =>
      ({ baseTrace with passed := false, failure := baseTrace.failure.orElse (fun _ => some e) }, some e)

  IO.FS.createDirAll outDir
  let jsonStr := (tracesToJson #[trace]).pretty ++ "\n"
  let mdStr := renderMarkdown #[trace]
  IO.FS.writeFile (outDir / "trace.json") jsonStr
  IO.FS.writeFile (outDir / "trace.md") mdStr

  IO.println "--- UART OUTPUT ---"
  IO.print uart
  if !uart.endsWith "\n" then IO.println ""
  IO.println "--- HOST REFERENCE ORACLE ---"
  IO.print hostOut
  if !hostOut.endsWith "\n" then IO.println ""
  IO.println "-------------------"
  IO.print mdStr
  IO.println s!"qemu-journey: wrote {outDir / "trace.json"} and {outDir / "trace.md"}"

  if let some e := validationErr? then
    IO.eprintln s!"ERROR: RunTrace.validate failed: {e}"
    return 1
  if !trace.passed then
    IO.eprintln s!"ERROR: qemu-journey FAILED: {trace.failure.getD "unknown failure"}"
    return 1
  IO.println "qemu-journey: ALL 8 QEMU EL2/EL1 CHECKS & HOST PARITY PASSED & RunTrace.validate OK"
  return 0
