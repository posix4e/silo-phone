import LeanNative.Journey.Trace

/-! # QemuJourney.Main: Journey v2 Unikernel System Journey for QEMU EL2 Silo

Runs `./build.sh` (with `SILO_SKIP_QEMU=0` and a python3 timeout guard), captures the full
ARM64 EL2/EL1 UART transcript, checks all 6 live security tests plus summary/PSCI shutdown
and zero unexpected exceptions, validates non-vacuity via `RunTrace.validate`, and writes
`trace.json` and `trace.md`. -/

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

private def buildTrace (t0 tDone : Nat) (rc : UInt32) (uart : String) : RunTrace :=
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

  -- Phase 5: shutdown-summary
  let guestPassed := extractNatAfter? uart "Lean HVC(BLOB_VM_DONE): guest reported "
  let p5 := ({ tag := "shutdown-summary", startMs := relDone } : PhaseBuilder)
    |>.check "guest-tests-passed" "6"
      (guestPassed.map toString |>.getD "missing")
      (guestPassed == some 6) relDone
    |>.check "all-checks-psci-off" "ALL CHECKS PASSED -> PSCI SYSTEM_OFF"
      (toString (hasSubstr uart "ALL CHECKS PASSED -> PSCI SYSTEM_OFF"))
      (hasSubstr uart "ALL CHECKS PASSED -> PSCI SYSTEM_OFF") relDone
    |>.finish relDone

  let phases := #[p1, p2, p3, p4, p5]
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
  let tDone ← IO.monoMsNow

  let baseTrace := QemuJourney.Main.buildTrace t0 tDone rc uart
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
  IO.println "-------------------"
  IO.print mdStr
  IO.println s!"qemu-journey: wrote {outDir / "trace.json"} and {outDir / "trace.md"}"

  if let some e := validationErr? then
    IO.eprintln s!"ERROR: RunTrace.validate failed: {e}"
    return 1
  if !trace.passed then
    IO.eprintln s!"ERROR: qemu-journey FAILED: {trace.failure.getD "unknown failure"}"
    return 1
  IO.println "qemu-journey: ALL 6 QEMU EL2/EL1 CHECKS PASSED & RunTrace.validate OK"
  return 0
