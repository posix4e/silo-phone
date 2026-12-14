# SiloSecElem — `GSA` / `Titan M2` Mailbox & `ST54L` eSE ISO 7816-4 T=1' Notes

**Source:** `drivers/security/SiloSecElem.lean`

## Hardware Map (AOSP `android-gs-caimito-6.1-android16`)

- **`GSA` (`google,gs101-gsa-v1`) NS Mailbox:** `0x16490000`
  - `MBOX_INTCR0 = 0x24`, `MBOX_INTMR0 = 0x28`, `MBOX_INTSR0 = 0x2C`, `MBOX_INTGR1 = 0x40`, `MBOX_SR(n) = 0x80 + 4*n`.
  - `Titan M2` (`gsc,ctdl_ap_irq`) = `gpa6-1` (`0x154D00A0` / `0x154D00A4` bit 1).
  - Read-only allowlist in `silo_gsa_cmd0`: `GET_CHIP_ID (3)`, `DBG_GET_BOOT_CRUMBS (5)`, `SJTAG_GET_STATUS (100)`.
- **`ST54L` eSE (`st,st54spi`) on `spi_15@0x10CE0000`:**
  - Framing: ST54L ISO 7816-4 T=1' using **1-byte XOR LRC** (live raw poll observed `21 81 00 A0`, confirming `0x21 ^ 0x81 ^ 0x00 = 0xA0`), CS-toggling wakeup poll up to 64 ms, and trying host-to-slave `NAD = 0x12` then `0x21` (e.g. `12 C0 00 D2` -> `21 E0 00 C1`). ISO/IEC 13239 CRC-16 helpers and proofs (`0x5581`/`0x9A0F`/`0xBA2D`, residual `0xF0B8`) remain intact alongside `st54l_lrc_vectors_exact`.
  - Read-only GPIOs checked before SPI access: `gpa0-1` (`ese_chip_enable`) and `gph1-5` (`esereset`). **Never toggled**, preserving active eSIM profiles.
  - Non-destructive exports: `silo_ese_t1_resync`, `silo_ese_t1_get_challenge` (`00 84 00 00 06` -> `(SW << 48) | rand48`), `silo_ese_t1_get_cplc` (`80 CA 9F 7F 00` -> `(SW << 48) | (icFab16 << 32) | (icType16 << 16) | osId16`), `silo_ese_spi_poll_raw8`.
- **Ultrasonic Fingerprint (`Qualcomm 3D Sonic Gen 2` / `QFS4008`):**
  - 40 MHz secure SPI is owned exclusively by Trusty TEE; `s_ldo22_reg` (`1.85 V`) is always-on and AP observes `qcom,ipc-gpio = gpa7-6`.
  - `pixel_main.c` probes Trusty via `SMC_FC_API_VERSION (0xBC00000B)` / `SMC_FC_GET_VERSION_STR (0xBC00000A)` under `el2_guard_enter` and monitors `gpa7-6` edges plus the physical UDFPS touch zone.

## Safety Guarantees

- Zero destructive commands, zero PIN-verify calls, zero key modifications, zero eSE resets.
- Zero heap allocations, zero `Nat`/`Int`/`String` symbols, zero new C externs.
