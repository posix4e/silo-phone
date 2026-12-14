# SiloSecElem — `GSA` / `Titan M2` Mailbox & `ST54L` eSE ISO 7816-4 T=1' Notes

**Source:** `drivers/security/SiloSecElem.lean`

## Hardware Map (AOSP `android-gs-caimito-6.1-android16`)

- **`GSA` (`google,gs101-gsa-v1`) NS Mailbox:** `0x16490000`
  - `MBOX_INTCR0 = 0x24`, `MBOX_INTMR0 = 0x28`, `MBOX_INTSR0 = 0x2C`, `MBOX_INTGR1 = 0x40`, `MBOX_SR(n) = 0x80 + 4*n`.
  - `Titan M2` (`gsc,ctdl_ap_irq`) = `gpa6-1` (`0x154D00A0` / `0x154D00A4` bit 1).
  - Read-only allowlist in `silo_gsa_cmd0`: `GET_CHIP_ID (3)`, `DBG_GET_BOOT_CRUMBS (5)`, `SJTAG_GET_STATUS (100)`.
- **`ST54L` eSE (`st,st54spi`) on `spi_15@0x10CE0000`:**
  - Framing: ST54L ISO 7816-4 T=1' using **1-byte XOR LRC** (live raw poll observed `21 81 00 A0`, confirming `0x21 ^ 0x81 ^ 0x00 = 0xA0`; live `RESYNC` confirmed `12 C0 00 D2` -> `21 E0 00 C1`, returning `0xc000001221e00000`). ISO/IEC 13239 CRC-16 helpers and proofs (`0x5581`/`0x9A0F`/`0xBA2D`, residual `0xF0B8`) remain intact alongside `st54l_lrc_vectors_exact` and `mix_entropy_bijective_proofs`.
  - Session & retry handling:
    - `spi15EnsureMode0` skips the SPI15 soft-reset (`chCfg = 0x20 -> 0x00`) whenever `gpp22-1` is already `FUNC_2`, `chCfg & 0x3F == 0x03`, and `modeCfg == 0`, preserving active session sync across consecutive commands.
    - `silo_ese_t1_resync`, `silo_ese_t1_get_challenge`, and `silo_ese_t1_get_cplc_ns` stay on `txNad = 0x12` whenever `0x12` receives a real ST54L reply (`rxNad == 0x21`) instead of falling through to spam `txNad = 0x21`.
    - `waitApduRspLrc` handles:
      - S-block `WTX_REQ` (`0xC3`, `len=1`, LRC-checked) -> replies `WTX_RSP` (`0xE3`) up to 4 times; unsolicited `0xE3` or other S-blocks are drained safely and reported without echoing.
      - R-block (`(pcb & 0xC0) == 0x80`, `len=0`, LRC-checked) -> retransmits the current 5-byte read-only APDU with matching `N(S) = (pcb >> 4) & 1` up to 3 times.
      - I-block `SW1=0x6C` -> re-issues with `Le=SW2` and toggled `N(S)`; `SW1=0x61` -> issues `GET RESPONSE` (`00 C0 00 00 SW2`) with toggled `N(S)` (up to 2 chaining steps).
    - `silo_ese_t1_session_probe` preps SPI15 once, sends `RESYNC` (`12 C0 00 D2`), requires `21 E0 00 C1`, waits 2 ms without re-resetting SPI, and immediately sends `GET CHALLENGE` (`N(S)=0`) on `txNad = 0x12`.
    - Error word format preserves `(sw16 & 0x7FFF) << 48 | (lrcOk << 32) | (rxNad << 24) | (pcb << 16) | len` (R-block / S-block diagnostics also record `lrcOk` in bit 32).
  - Read-only GPIOs checked before SPI access: `gpa0-1` (`ese_chip_enable`) and `gph1-5` (`esereset`). **Never toggled**, preserving active eSIM profiles.
  - Pure-Lean entropy mixer: `silo_ese_mix_entropy(trng48, salt64)` applies SplitMix64 (`splitmix64 (trng48 ^ mul64 salt64 0xD6E8FEB86659FD93)`) using branchless shift-add `mul64` (no `lean_uint64_mul` required in freestanding `lean.h`), bijective in each 64-bit argument with the other fixed (modular inverses `0x96DE1B173F119089` and `0x319642B2D24D8EC3` kernel-checked via `decide`, plus `mul64` equivalence, zero-input non-zero, and distinct-input checks).

## Exact C Extern Signatures (`pixel_main.c`)

```c
extern uint64_t silo_gsa_probe_safe(void);
extern uint64_t silo_gsa_cmd0(uint64_t cmd);
extern uint64_t silo_gsa_sr_read(uint64_t idx);
extern uint64_t silo_ese_spi_poll_raw8(void);
extern uint64_t silo_ese_t1_resync(void);
extern uint64_t silo_ese_t1_get_challenge(void);
extern uint64_t silo_ese_t1_get_cplc(void);
extern uint64_t silo_ese_t1_get_cplc_ns(uint64_t ns);
extern uint64_t silo_ese_t1_session_probe(void);
extern uint64_t silo_ese_mix_entropy(uint64_t trng48, uint64_t salt64);
```
- **Ultrasonic Fingerprint (`Qualcomm 3D Sonic Gen 2` / `QFS4008`):**
  - 40 MHz secure SPI is owned exclusively by Trusty TEE; `s_ldo22_reg` (`1.85 V`) is always-on and AP observes `qcom,ipc-gpio = gpa7-6`.
  - `pixel_main.c` probes Trusty via `SMC_FC_API_VERSION (0xBC00000B)` / `SMC_FC_GET_VERSION_STR (0xBC00000A)` under `el2_guard_enter` and monitors `gpa7-6` edges plus the physical UDFPS touch zone.

## Safety Guarantees

- Zero destructive commands, zero PIN-verify calls, zero key modifications, zero eSE resets.
- Zero heap allocations, zero `Nat`/`Int`/`String` symbols, zero new C externs.
