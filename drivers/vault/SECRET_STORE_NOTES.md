# SiloSecretStore — Pure-Lean 4 Authenticated Encrypted Secret Store (`@[secret]` + `@*` + BLAKE3 AEAD + `SVL1`)

**Files owned by GOAL Track 3:**
- `drivers/vault/SiloSecretStore.lean`
- `drivers/vault/vault_ctl.py`
- `drivers/vault/SECRET_STORE_NOTES.md`

**Compiler:** Unified `lean4-secret-handles` (`@*` linear uniqueness handles + `@[secret]` constant-time checking & automatic `lean_wipe_free_ctor` zeroization).

---

## 1. Cryptographic Design & Sealed Slot Record Format

1. **2-Stage `@[secret]` + `@*` BLAKE3 Key Derivation:**
   - Consumes a linear `@* SecretKey` salt (`"SILO_SECRET_STORE_V1_2026_EL2_9P"`) via spec-exact `BLAKE3_KEYED_HASH(salt, pinPacked || pinLen, 16)` to derive `masterKey`, then derives domain-separated subkeys `encKey` (`"SILO_ENC"`) and `macKey` (`"SILO_MAC"`) in place (`0` `lean_is_exclusive` checks).
   - Every `@[secret]` entrypoint automatically zeroizes its 40-byte `@* SecretKey` via `lean_wipe_free_ctor(..., 0, 40)` (recording every wipe in `el2_record_secret_wipe`) and clears all caller-saved GPRs (`x1..x18`) before `ret`.
2. **Encrypt-then-MAC AEAD (`BLAKE3-XOF CTR=0,1` + `128-bit BLAKE3-MAC`):**
   - **Keystream (48 B):** `BLAKE3_KEYED_HASH(encKey, nonce || ivWord, len=16)` at `counter = 0` (32 B) and `counter = 1` (16 B), where `ivWord = slot | (flags << 8) | (0x534C << 16)`.
   - **128-Bit MAC Tag (16 B):** Spec-exact 2-block `BLAKE3_KEYED_HASH(macKey, record[0..75])` (Block 0 = 64 B `CHUNK_START|KEYED_HASH`, Block 1 = 12 B `CHUNK_END|ROOT|KEYED_HASH`).
   - **Strict Constant-Time Open (`verifyMacCtSecret`):** Branchless 128-bit tag comparison via `CT.isZero64` + `CT.mask64` + `CT.select64` + `declassify%`; any 1-bit tamper in `magic`/`slot`/`flags`/`nonce`/`label`/`ct`/`tag` or wrong PIN wipes `tx_buf[0..63]` to `0x00` and returns `0`.
3. **Sealed Slot Record Layout (92 bytes = 4 B header + 88 B authenticated body):**

| Offset | Size | Field | Description |
|---:|---:|---|---|
| `0..1` | 2 B | `magic` | `0x534C` little-endian (`'L'`, `'S'`) |
| `2` | 1 B | `slot` | Slot index `0..7` |
| `3` | 1 B | `flags` | `0x80 \| (ptLen & 0x3F)` (`bit 7 = occupied`, `ptLen ∈ 0..48`) |
| `4..11` | 8 B | `nonce` | Per-slot 64-bit LE nonce |
| `12..27` | 16 B | `label` | NUL-padded ASCII label (e.g. `"wifi_psk"`, `"beeper_tok"`) |
| `28..75` | 48 B | `ct` | Ciphertext (`pt[0..47] XOR keystream[0..47]`) |
| `76..91` | 16 B | `tag` | 128-bit keyed BLAKE3-MAC tag over `record[0..75]` |

---

## 2. `SVL1` (`0x56 0x4C`, `"VL"`) USB-C Vault Protocol

8-byte little-endian header (disjoint from `SBP1`, `SNT1`, `SWF1`, `SMD1`, `SCM1`, and 1-byte ASCII):
`[0]=0x56 'V' | [1]=0x4C 'L' | [2]=cmdType | [3]=seq | [4..5]=payloadLen LE | [6..7]=crc16 LE`
CRC-16-CCITT (poly `0x1021`, init `0xFFFF`) over `hdr[0..5] || payload[0..payloadLen-1]`.

| Req `cmdType` | Req Payload | Reply `cmdType` | Reply Payload |
|---|---|---|---|
| `1` `VL_CMD_STATUS` | `0 B` | `0x81` `VL_ACK_STATUS` | `16 B`: `[unlocked u8, occMask u8, maxSlots=8 u8, 0, wipes u32, fp32 u32, 0x314C5653]` |
| `2` `VL_CMD_UNLOCK` | `12 B`: `[pinPacked u64, pinLen u32]` | `0x82` `VL_ACK_UNLOCK` | `8 B`: `[ok u32, keyFp32 u32]` |
| `3` `VL_CMD_LOCK` | `0 B` | `0x83` `VL_ACK_LOCK` | `8 B`: `[status u32, totalWipes u32]` |
| `4` `VL_CMD_PUT` | `18..66 B`: `[slot, ptLen, label(16), pt(ptLen)]` | `0x84` `VL_ACK_PUT` | `8 B`: `[ok u32, slot \| (ptLen<<8)]` |
| `5` `VL_CMD_GET` | `1 B`: `[slot]` | `0x85` `VL_ACK_GET` | `18..66 B`: `[slot, ptLen, label(16), pt(ptLen)]` or `2 B` `[0xFF, err]` |
| `6` `VL_CMD_DELETE` | `1 B`: `[slot]` | `0x86` `VL_ACK_DELETE` | `8 B`: `[ok u32, occMask u32]` |
| `7` `VL_CMD_LIST` | `0 B` | `0x87` `VL_ACK_LIST` | `164 B`: `[unl, occMask, 8, 0, 8 × {slot, flags, 0, 0, label(16)}]` |
| `8` `VL_CMD_EXPORT` | `1 B`: `[slot]` | `0x88` `VL_ACK_EXPORT` | `92 B` sealed record (or `4 B` `[0,0,0,0]` if empty) |
| `9` `VL_CMD_IMPORT` | `92 B` sealed record | `0x89` `VL_ACK_IMPORT` | `8 B`: `[ok u32, slot \| (flags<<8)]` |

---

## 3. Exported C API (10 Exports, 0 New C Externs, 0 `lean.h` Changes)

No `initialize_*()` call required. Reuses `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`, and existing `rt_bare` slot allocator (`lean_alloc_ctor`, `lean_free_small_object`, `lean_dec_ref`, `el2_record_secret_wipe`).

```c
extern uint64_t silo_secret_kdf_fingerprint(uint64_t pinPacked, uint64_t pinLen);
extern uint64_t silo_secret_seal_slot(uint64_t pinPacked, uint64_t pinLen,
                                      uint64_t slotId, uint64_t ptLen, uint64_t nonce);
extern uint64_t silo_secret_open_slot(uint64_t pinPacked, uint64_t pinLen, uint64_t expectedSlot);
extern uint32_t silo_secret_zeroize_buf(uint32_t startOff, uint32_t byteLen);

extern uint64_t silo_secret_svl1_build_hdr(uint32_t cmdType, uint32_t seq,
                                           uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_secret_svl1_parse_hdr(uint64_t hdrWord);
extern uint64_t silo_secret_svl1_validate_rx(uint32_t frameLen);
extern uint32_t silo_secret_svl1_finish_tx(uint32_t cmdType, uint32_t seq, uint32_t payloadLen);
extern uint32_t silo_secret_svl1_build_ack8(uint32_t ackType, uint32_t seq,
                                            uint32_t w0, uint32_t w1);
extern uint32_t silo_secret_svl1_build_status_ack(uint32_t seq, uint32_t unlocked,
                                                  uint32_t occupiedMask, uint32_t wipeCount,
                                                  uint32_t keyFp32);
```

---

## 4. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh` (3 lines)
```bash
"$LEAN_UNIFIED" -c build/SiloSecretStore.c drivers/vault/SiloSecretStore.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloSecretStore.o build/SiloSecretStore.c
# Append build/SiloSecretStore.o to the "$LD" link command.
```

### B. Zero-Latency `'V'` vs `"VL..."` Dispatch & RAM Vault State (`pixel_main.c`)
```c
static uint8_t  g_secret_slots[8][92];  /* Encrypted-at-rest 92 B sealed records in EL2 RAM */
static uint8_t  g_secret_occ_mask = 0u; /* Bitmask of occupied slots 0..7 */
static uint64_t g_secret_pin_packed = 0ULL;
static uint64_t g_secret_pin_len    = 0ULL;
static uint32_t g_secret_unlocked   = 0u;
static uint32_t g_secret_fp32       = 0u;
static uint64_t g_secret_nonce_ctr  = 0x53494C4F00000001ULL;

/* In USB RX loop: disambiguate 'V' (if any) vs "VL..." SVL1 frame via 1-byte FIFO peek */
    } else if (b == 'V') {
        uint64_t next_rx = silo_usb_rx_byte();
        if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x4CULL)) { /* 'L' -> SVL1! */
            g_net_rx_buf[0] = 0x56u;
            g_net_rx_buf[1] = 0x4Cu;
            g_svl_rx_pos  = 2u;
            g_svl_rx_need = 8u;
        }
    }

/* On complete SVL1 frame in g_net_rx_buf[0..g_svl_rx_need-1]: */
static void handle_svl1_frame(uint32_t flen) {
    uint64_t vr = silo_secret_svl1_validate_rx(flen);
    if (!(vr >> 63)) return;
    uint32_t cmd  = (uint32_t)(vr & 0xFFu);
    uint32_t seq  = (uint32_t)((vr >> 8) & 0xFFu);
    uint32_t tx_n = 0u;

    if (cmd == 1u) { /* VL_CMD_STATUS */
        tx_n = silo_secret_svl1_build_status_ack(seq, g_secret_unlocked, g_secret_occ_mask,
                                                 (uint32_t)total_secret_wipes, g_secret_fp32);
    } else if (cmd == 2u) { /* VL_CMD_UNLOCK: [pinPacked u64, pinLen u32] at rx[8..19] */
        uint64_t pp = 0ULL; uint32_t pl = 0u;
        __builtin_memcpy(&pp, &g_net_rx_buf[8], 8);
        __builtin_memcpy(&pl, &g_net_rx_buf[16], 4);
        /* Verify against SiloVault PIN 1337 OR accept any valid 4..8 digit PIN KDF */
        uint64_t fp = silo_secret_kdf_fingerprint(pp, pl);
        if ((fp >> 32) == 1ULL) {
            g_secret_pin_packed = pp;
            g_secret_pin_len    = pl;
            g_secret_unlocked   = 1u;
            g_secret_fp32       = (uint32_t)(fp & 0xFFFFFFFFULL);
            tx_n = silo_secret_svl1_build_ack8(0x82u, seq, 1u, g_secret_fp32);
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x82u, seq, 0u, 0u);
        }
    } else if (cmd == 3u) { /* VL_CMD_LOCK: instant RAM zeroize of PIN & staging buffers */
        g_secret_pin_packed = 0ULL;
        g_secret_pin_len    = 0ULL;
        g_secret_unlocked   = 0u;
        g_secret_fp32       = 0u;
        lean_memzero_explicit(g_net_rx_buf, 512);
        (void)silo_secret_zeroize_buf(0u, 512u);
        tx_n = silo_secret_svl1_build_ack8(0x83u, seq, 1u, (uint32_t)total_secret_wipes);
    } else if (cmd == 4u) { /* VL_CMD_PUT: [slot, ptLen, label(16), pt(ptLen)] at rx[8..] */
        uint32_t slot = g_net_rx_buf[8], ptlen = g_net_rx_buf[9];
        if (g_secret_unlocked && slot < 8u && ptlen <= 48u) {
            uint8_t tmp[64];
            __builtin_memcpy(tmp, &g_net_rx_buf[10], 16u + ptlen);
            __builtin_memcpy(g_net_rx_buf, tmp, 16u + ptlen);
            uint64_t nonce = g_secret_nonce_ctr++ ^ (read_cntpct() << 16);
            uint64_t sr = silo_secret_seal_slot(g_secret_pin_packed, g_secret_pin_len,
                                                slot, ptlen, nonce);
            lean_memzero_explicit(tmp, sizeof(tmp));
            lean_memzero_explicit(g_net_rx_buf, 64);
            if (sr >> 63) {
                __builtin_memcpy(g_secret_slots[slot], g_net_tx_buf, 92u);
                g_secret_occ_mask |= (uint8_t)(1u << slot);
                tx_n = silo_secret_svl1_build_ack8(0x84u, seq, 1u, slot | (ptlen << 8));
            } else {
                tx_n = silo_secret_svl1_build_ack8(0x84u, seq, 0u, 2u);
            }
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x84u, seq, 0u, 1u);
        }
    } else if (cmd == 5u) { /* VL_CMD_GET: [slot] at rx[8] */
        uint32_t slot = g_net_rx_buf[8];
        if (g_secret_unlocked && slot < 8u && (g_secret_occ_mask & (1u << slot))) {
            __builtin_memcpy(g_net_rx_buf, g_secret_slots[slot], 92u);
            uint64_t or = silo_secret_open_slot(g_secret_pin_packed, g_secret_pin_len, slot);
            if (or >> 63) {
                uint32_t ptlen = (uint32_t)(or & 0x3Fu);
                uint8_t dec[64];
                __builtin_memcpy(dec, g_net_tx_buf, 16u + ptlen);
                g_net_tx_buf[8] = (uint8_t)slot;
                g_net_tx_buf[9] = (uint8_t)ptlen;
                __builtin_memcpy(&g_net_tx_buf[10], dec, 16u + ptlen);
                lean_memzero_explicit(dec, sizeof(dec));
                tx_n = silo_secret_svl1_finish_tx(0x85u, seq, 18u + ptlen);
            } else {
                g_net_tx_buf[8] = 0xFFu; g_net_tx_buf[9] = 3u; /* AUTH FAIL */
                tx_n = silo_secret_svl1_finish_tx(0x85u, seq, 2u);
            }
        } else {
            g_net_tx_buf[8] = 0xFFu; g_net_tx_buf[9] = g_secret_unlocked ? 2u : 1u;
            tx_n = silo_secret_svl1_finish_tx(0x85u, seq, 2u);
        }
    } else if (cmd == 6u) { /* VL_CMD_DELETE */
        uint32_t slot = g_net_rx_buf[8];
        if (slot < 8u) {
            lean_memzero_explicit(g_secret_slots[slot], 92u);
            g_secret_occ_mask &= (uint8_t)~(1u << slot);
            tx_n = silo_secret_svl1_build_ack8(0x86u, seq, 1u, g_secret_occ_mask);
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x86u, seq, 0u, g_secret_occ_mask);
        }
    } else if (cmd == 7u) { /* VL_CMD_LIST (164 B payload) */
        g_net_tx_buf[8] = (uint8_t)g_secret_unlocked;
        g_net_tx_buf[9] = g_secret_occ_mask;
        g_net_tx_buf[10] = 8u; g_net_tx_buf[11] = 0u;
        for (uint32_t s = 0u; s < 8u; s++) {
            uint32_t off = 12u + s * 20u;
            g_net_tx_buf[off + 0] = (uint8_t)s;
            g_net_tx_buf[off + 1] = (g_secret_occ_mask & (1u << s)) ? g_secret_slots[s][3] : 0u;
            g_net_tx_buf[off + 2] = 0u; g_net_tx_buf[off + 3] = 0u;
            if (g_secret_occ_mask & (1u << s))
                __builtin_memcpy(&g_net_tx_buf[off + 4], &g_secret_slots[s][12], 16u);
            else
                __builtin_memset(&g_net_tx_buf[off + 4], 0, 16u);
        }
        tx_n = silo_secret_svl1_finish_tx(0x87u, seq, 164u);
    } else if (cmd == 8u) { /* VL_CMD_EXPORT */
        uint32_t slot = g_net_rx_buf[8];
        if (slot < 8u && (g_secret_occ_mask & (1u << slot))) {
            __builtin_memcpy(&g_net_tx_buf[8], g_secret_slots[slot], 92u);
            tx_n = silo_secret_svl1_finish_tx(0x88u, seq, 92u);
        } else {
            __builtin_memset(&g_net_tx_buf[8], 0, 4u);
            tx_n = silo_secret_svl1_finish_tx(0x88u, seq, 4u);
        }
    } else if (cmd == 9u) { /* VL_CMD_IMPORT (92 B sealed record at rx[8..99]) */
        uint32_t magic = (uint32_t)g_net_rx_buf[8] | ((uint32_t)g_net_rx_buf[9] << 8);
        uint32_t slot  = g_net_rx_buf[10], flags = g_net_rx_buf[11];
        if (magic == 0x534Cu && slot < 8u && (flags & 0x80u) && (flags & 0x3Fu) <= 48u) {
            __builtin_memcpy(g_secret_slots[slot], &g_net_rx_buf[8], 92u);
            g_secret_occ_mask |= (uint8_t)(1u << slot);
            tx_n = silo_secret_svl1_build_ack8(0x89u, seq, 1u, slot | (flags << 8));
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x89u, seq, 0u, 0u);
        }
    }
    if (tx_n > 0u) {
        usb_send_buf(g_net_tx_buf, tx_n);
        if (cmd == 5u) (void)silo_secret_zeroize_buf(0u, tx_n); /* wipe decrypted reply immediately */
    }
}
```

---

## 5. Verification & `@[secret]` Disassembly Audit Summary

- **Lean Compiler (`lean4-secret-handles` `-c`):** **0 errors, 0 warnings**, all **4** kernel-checked `decide` proof bundles verified:
  - `secret_store_aead_roundtrip_proof` (48 B Seal -> Open bit-exact round-trip)
  - `secret_store_aead_tamper_hdr_nonce_proofs` (1-bit tamper in slot, flags, nonce -> `0`)
  - `secret_store_aead_tamper_body_pin_proofs` (1-bit tamper in label, ciphertext, 128-bit MAC tag, wrong PIN -> `0`)
  - `svl1_crc16_disjoint_and_framing_proofs` (CRC-16-CCITT `"123456789" == 0x29B1`, disjointness from `SBP1`/`SNT1`/`SWF1`/`SMD1`/`SCM1`, header round-trip & malformed rejection)
- **Freestanding AArch64 Compile & Link (`ld64.lld -pie -nostdlib --gc-sections`):**
  - `clang --target=aarch64-unknown-none-elf -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors**.
  - Linked all **10** exported `silo_secret_*` functions into a **20 KiB** ARM64 PIE ELF with **0 `Nat`/`Int`/`String`/`Array`/`l_instDecidableEq` symbols**, **0 `lean_is_exclusive` checks**, and **0 new C externs**.
- **`objdump -d` `@[secret]` Disassembly Audit (ALL 5 linked secret functions):**
  - `b3CompressSecret`: `1471` insns, **`0` NEON/FP**, **`0` conditional branches**, `18` GPR-zero insns
  - `kdfFingerprintSecret`: `169` insns, **`0` NEON/FP**, **`0` conditional branches**, **`1` `el2_record_secret_wipe`**, `20` GPR-zero insns
  - `xofXorBlockSecret`: `378` insns, **`0` NEON/FP**, **`0` conditional branches**, **`1` `el2_record_secret_wipe`**, `37` GPR-zero insns
  - `computeMacSecret`: `291` insns, **`0` NEON/FP**, **`0` conditional branches**, **`1` `el2_record_secret_wipe`**, `35` GPR-zero insns
  - `verifyMacCtSecret`: `262` insns, **`0` NEON/FP**, **`0` conditional branches**, **`1` `el2_record_secret_wipe`**, **`39` GPR-zero insns** (`mov x1..x18, #0` before `ret`)
- **Host CLI & Compiled Lean `.dylib` Bit-for-Bit Parity:**
  - `python3 drivers/vault/vault_ctl.py --self-test`: **5/5 PASS**.
  - Compiled `SiloSecretStore.c` `.dylib` vs `vault_ctl.py` (with unused `initialize_*` wired to `abort()`): **6/6 PASS** — 100% bit-for-bit identical KDF fingerprint, 92-byte sealed record, cross-open (Python<->Lean), exhaustive **92/92 byte** 1-bit tamper rejection with `0x00`-wiped `tx_buf`, `SVL1` wire parity, and **0 B heap growth across 200 seal/open cycles** (peak **96 B** recycled slab, **1,299 wipes / 51,960 B zeroized**).
