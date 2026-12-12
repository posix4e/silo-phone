# SiloVault — Encrypted UFS Vault (`@[secret]` + `@*` + Pure-Lean BLAKE3) Integration & Audit Notes

**Files owned by Track 4:**
- `drivers/vault/SiloVault.lean`
- `drivers/vault/VAULT_NOTES.md`

**Compiler:** Unified `lean4-secret-handles` (`lean`, branch `secret-v1-handles`, commit `880510e3`), combining `uniqueness-v2-handles` (`@*` linear uniqueness) + `secret-v1` (`@[secret]` constant-time & automatic zeroization) + ARM64 `lean.h`.

---

## 1. Architecture & Unified `lean4-secret-handles` Guarantees

`SiloVault.lean` exercises **both** halves of the unified `lean4-secret-handles` compiler in bare-metal AArch64 EL2:

1. **Spec-Exact Pure-Lean BLAKE3 (`blake3Compress`, `silo_vault_blake3_64`, `silo_vault_hash_ufs_dma`):**
   - Full 7-round BLAKE3 compression (`IV = 0x6A09E667..0x5BE0CD19`, exact `G` rotations `16/12/8/7`, exact `MSG_PERMUTATION = [2,6,3,10,7,0,4,13,1,11,12,5,9,14,15,8]`) over `UInt64` masked 32-bit lanes.
   - Exact **4-chunk (4096-byte) BLAKE3 Merkle tree** (`chunks 0..3` -> `parent01`, `parent23` -> `root`) reading real UFS blocks directly from `g_ufs_dma_buf[0x1000..0x1FFF]` via the bounds-checked `el2_dma_read32` boundary (e.g., Pixel 9 Pro XL's real LUN 0 LBA 1 GPT block right after `silo_ufs_read_gpt`).
   - `@*` linear uniqueness on `cv : @* Hash256` enables in-place destructive reuse across all 16 blocks of each chunk (**0 `lean_is_exclusive` runtime checks**; only **336 B** total across all 67 compressions of a 4096-byte sector!).
2. **Linear `@*` + `@[secret]` Vault Unlock Engine (`silo_vault_unlock_pin`, `silo_vault_status`, `silo_vault_pin_step`):**
   - `@[secret] structure VaultCap` (linear `@*` KDF salt/key capability) and `@[secret] structure PinKey` (linear `@*` 256-bit derived key).
   - `mintVaultCap ()` -> `derivePinKey cap pinPacked pinLen` (branchless 7-round `@[secret]` BLAKE3 `KEYED_HASH`, reusing `cap`'s 32 B slot in place for `PinKey` via `@*`) -> `verifyAndWipePinKeys derived expected` (constant-time `CT.isZero64` + `CT.mask64` + `CT.select64` + `declassify%`).
   - Every secret object is automatically zeroized with `lean_wipe_free_ctor(..., 0, 32)` on return (**2 wipes / 64 B** per PIN attempt, recorded in `el2_record_secret_wipe` / `total_secret_wipes`), and every `@[secret]` function carries `LEAN_SECRET_FN_ATTR` (`zero_call_used_regs("used"), target("+nofp+nosimd")`).
   - Default touchscreen demo PIN: **`1337`** (`pinPacked = 0x1337`, `pinLen = 4`) -> returns `0x000000016e915c3f` (`unlocked = 1`, `keyFp32 = 0x6e915c3f`). Any wrong PIN or invalid length (`< 4` or `> 8`) returns strictly `0` (leaking **0 key bits**).
3. **Pure-Lean Vault App OLED UI (`silo_vault_draw`, `silo_vault_hit_test`):**
   - Strictly contained inside Track 1's Phone Shell content region **`y ∈ [276, 2732)`**, `x ∈ [0, 1344)` (leaves top status bar `y = 170..268` and bottom app dock `y = 2740..2956` completely untouched).
   - Displays Lock/Unlock status badge, `FP:0xXXXXXXXX`, live `@[secret]` wipe counter (`WIPES:NNN ZEROIZED`), live 64-bit UFS GPT BLAKE3 hash (`B3: XXXXXXXXXXXXXXXX`), 8 non-echoing PIN entry dots, 3×4 PIN keypad (`0..9`, `CLR`=10, `DEL`=11), and 3 action buttons (`VERIFY`=12, `LOCK`=13, `HASH-GPT`=14).

---

## 2. Exported C API (Zero New C Externs & Zero `lean.h` Changes)

`SiloVault.lean` reuses **only** existing narrow externs already in `pixel_main.c`:
- `el2_dma_read32(uint64_t offset)`
- `el2_fb_fill_rect(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t color)`
- `el2_fb_draw_char(uint32_t x, uint32_t y, uint32_t ch, uint32_t scale, uint32_t fg, uint32_t bg)`
- `lean_alloc_ctor`, `lean_free_small_object`, `lean_dec_ref`, `el2_record_secret_wipe`

**No `initialize_*()` call is required** (all 67 constants are `abbrev`-inlined into literals).

```c
/* Pure-Lean BLAKE3 (single <=64B block and 4096B UFS DMA 4-chunk Merkle tree) */
extern uint64_t silo_vault_blake3_64(
    uint64_t w0, uint64_t w1, uint64_t w2, uint64_t w3,
    uint64_t w4, uint64_t w5, uint64_t w6, uint64_t w7,
    uint64_t len, uint64_t wordIdx);
extern uint64_t silo_vault_hash_ufs_dma(uint64_t dmaOffset);                 /* pass 0x1000ULL */
extern uint64_t silo_vault_hash_ufs_dma_word(uint64_t dmaOffset, uint64_t wordIdx); /* 0..3 */

/* Linear @* + @[secret] PIN Unlock & Telemetry */
extern uint64_t silo_vault_unlock_pin(uint64_t pinPacked, uint64_t pinLen);  /* (ok<<32)|fp32 */
extern uint64_t silo_vault_status(uint64_t unlocked, uint64_t pinLen, uint64_t wipeCount);
extern uint64_t silo_vault_pin_step(uint64_t packedState, uint32_t key);     /* [35:32]=len, [31:0]=BCD */

/* Pure-Lean Vault App OLED UI (fits Phone Shell y = 276..2732) */
extern uint32_t silo_vault_hit_test(uint32_t x, uint32_t y);                 /* 0..14 or 0xFF */
extern lean_obj_res silo_vault_draw(
    uint32_t unlocked, uint32_t pinLen, uint32_t keyFp32,
    uint64_t gptHash64, uint32_t wipeCount, uint32_t pressedKey);
```

---

## 3. Drop-In Integration Guide for `@integrator`

### A. `build_pixel.sh`

Add alongside the other pure-Lean drivers:
```bash
"$LEAN_UNIFIED" -c build/SiloVault.c drivers/vault/SiloVault.lean
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloVault.o build/SiloVault.c
# Append build/SiloVault.o to the "$LD" link command.
```

### B. Boot-Time Self-Test & Live UFS GPT BLAKE3 Hash (`pixel_main.c`)

Right after `silo_ufs_read_gpt(...)` (when LUN 0 LBA 1 GPT is live in `g_ufs_dma_buf[0x1000..0x1FFF]`):
```c
/* Pure-Lean BLAKE3 empty vector + live 4096-byte UFS GPT Merkle hash + @[secret]+@* PIN check */
uint64_t b3_empty = silo_vault_blake3_64(0,0,0,0,0,0,0,0, 0, 0); /* 0xa6a1f9f5b94913af */
uint64_t gpt_b3_0 = (!g_hw.is_qemu_virt) ? silo_vault_hash_ufs_dma(0x1000ULL) : b3_empty;
uint64_t v_bad    = silo_vault_unlock_pin(0x0000ULL, 4ULL);      /* 0 (locked, +64 B wiped) */
uint64_t v_ok     = silo_vault_unlock_pin(0x1337ULL, 4ULL);      /* 0x1_6e915c3f (+64 B wiped) */
con_puts("Vault BLAKE3 / PIN : B3="); con_puthex64(gpt_b3_0);
con_puts(" pinOK="); con_puthex64(v_ok);
con_puts(" pinBad="); con_puthex64(v_bad);
con_puts(" wipes="); con_putdec(total_secret_wipes);
con_puts("\n");
```

### C. Phone Shell `VAULT` Tab Touch Handler (`pixel_main.c`)

```c
static uint64_t g_vault_pin_state = 0;   /* [35:32]=len (0..8), [31:0]=8 BCD digits */
static uint32_t g_vault_unlocked  = 0;
static uint32_t g_vault_fp32      = 0;
static uint64_t g_vault_gpt_b3    = 0;   /* cached from boot or refreshed on HASH-GPT */

/* On touch down inside Vault tab (y in [276, 2732)): */
uint32_t vk = silo_vault_hit_test(tx, ty);
if (vk != 0xFFu) {
    /* Optional tactile click: silo_haptics_click(); */
    if (vk <= 11u) {
        g_vault_pin_state = silo_vault_pin_step(g_vault_pin_state, vk);
    } else if (vk == 12u) { /* VERIFY */
        uint64_t res = silo_vault_unlock_pin(
            g_vault_pin_state & 0xFFFFFFFFULL,
            (g_vault_pin_state >> 32) & 0xFULL);
        g_vault_unlocked = (uint32_t)(res >> 32);
        g_vault_fp32     = (uint32_t)(res & 0xFFFFFFFFULL);
        g_vault_pin_state = 0; /* clear entered PIN buffer after attempt */
    } else if (vk == 13u) { /* LOCK */
        g_vault_unlocked = 0;
        g_vault_fp32     = 0;
        g_vault_pin_state = 0;
    } else if (vk == 14u) { /* HASH-GPT */
        g_vault_gpt_b3 = silo_vault_hash_ufs_dma(0x1000ULL);
    }
    silo_vault_draw(g_vault_unlocked,
                    (uint32_t)((g_vault_pin_state >> 32) & 0xFULL),
                    g_vault_fp32, g_vault_gpt_b3,
                    (uint32_t)total_secret_wipes, vk);
    fb_flush();
}
```

---

## 4. Verification, Symbol & Disassembly Audit

### A. Kernel-Checked `decide` Proofs (All Verified by `lean4-secret-handles`)
- `blake3_empty_vector_w0..w3`: `""` -> `af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262` (exact 256-bit official BLAKE3 vector).
- `blake3_64byte_vector_w0..w3`: `[0x00..0x3f]` -> `4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98`.
- `blake3_keyed_empty_vector`: `KEYED_HASH("whats the Elvish word for friend", "")` -> `92b2b75604ed3c76...4ed60d26`.
- `blake3_4096byte_merkle_vector`: 4096-byte 4-chunk Merkle tree (`byte[i] = i % 251`) -> `015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969`.
- `vault_unlock_correct_pin_1337` & `vault_unlock_wrong_pin_zero_leak`: PIN `1337` unlocks (`0x000000016e915c3f`); wrong PINs (`0000`, `1338`) and wrong lengths (`3`, `5`, `9`) return strictly `0`.
- `vault_pin_step_enter_1337_and_backspace`: entering `1,3,3,7,9,DEL` matches `0x00000004_00001337` and unlocks the Vault.
- `all_vault_button_centers_hit_exact_key`, `all_vault_button_corners_hit_exact_key`, `vault_buttons_never_overlap` (`∀ i j : Fin 15`), `all_vault_buttons_in_shell_bounds` (`y ∈ [276, 2732]`), `shell_chrome_and_gaps_miss`.

### B. Freestanding AArch64 Symbol & Link Audit
- Compiled with `lean -c` and freestanding AArch64 `clang --target=aarch64-unknown-none-elf -I include -DNDEBUG -Werror=implicit-function-declaration`: **0 warnings, 0 errors**.
- `nm -u SiloVault.o`: **0 `Nat`/`Int`/`String` symbols, 0 closures, 0 `LEAN_SCALAR_PTR_LITERAL`s** (only `el2_dma_read32`, `el2_fb_fill_rect`, `el2_fb_draw_char`, `el2_record_secret_wipe`, `lean_alloc_ctor`, `lean_dec_ref`, `lean_free_small_object`, plus GC-dropped `initialize_*`).
- `ld64.lld -pie -nostdlib --no-dynamic-linker --gc-sections`: links cleanly into a **29 KiB** standalone AArch64 ELF.

### C. `@[secret]` Zeroization & Constant-Time Disassembly Audit
Inspected `objdump -d SiloVault.o` on all 5 `@[secret]` functions (`mintVaultCap`, `derivePinKey`, `expectedPinKey`, `verifyAndWipePinKeys`, `unlockPinSecret`):
- **`LEAN_SECRET_FN_ATTR` verified:** **0 NEON/FP instructions** (`v*`/`q*`/`d*`/`s*`) across all 5 functions (`target("+nofp+nosimd")`), and all 18 caller-saved GPRs (`x1..x18`) explicitly cleared (`mov x1, #0x0` .. `mov x18, #0x0`) immediately before `ret` (`zero_call_used_regs("used")`).
- **Branchless constant-time compare verified:** `verifyAndWipePinKeys` compiles to `eor`/`orr` accumulation -> `cmp x8, #0x0` -> `bfxil` -> `cset w8, eq` -> `neg x8, x8` -> `and x0, x8, x9` (zero secret-dependent branches).
- **Volatile heap zeroization verified:** emits `lean_wipe_free_ctor(derived, 0, 32)` + `lean_wipe_free_ctor(expected, 0, 32)` (`strb wzr` across all 32 payload bytes + `el2_record_secret_wipe(32)`).
- **Live C execution smoke test (with assertions enabled):**
  - `BLAKE3 4096B UFS DMA OK: 27a5573f01945001 69e9293216d2588f (heap delta=336 B across 67 compressions!)`
  - `@[secret]+@* PIN unlock OK: valid=0x000000016e915c3f bad=0x0 wipes=4 (128 B zeroed in RAM)` (asserted every wiped payload byte in `lean_heap` is literally `0x00`)
  - `Vault OLED UI OK: 118 rects, 310 chars (100% within y in [276, 2732])`
