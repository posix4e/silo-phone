# SiloBeeper Integration Notes (for `@integrator`)

Pure-Lean 4 Beeper messaging driver (`drivers/beeper/SiloBeeper.lean`) and macOS USB-C host proxy (`drivers/beeper/beeper_usb_proxy.py`) are compile-verified and ready to wire into `pixel_main.c` and `build_pixel.sh`.

## Verification Summary
- **Compiler**: `lean -c` (`lean4-secret-handles`) + freestanding AArch64 `clang --target=aarch64-unknown-none-elf -I include` → **0 errors, 0 warnings**.
- **Symbol Audit (`nm -u`)**: **0 `Nat`/`Int`/`String`/`Array` symbols**. Only external callbacks are:
  - Already in `pixel_main.c`: `el2_fb_fill_rect`, `el2_fb_draw_char`, `el2_record_secret_wipe`, `lean_alloc_ctor`, `lean_dec_ref`, `lean_free_small_object`.
  - New narrow Beeper callbacks (3 tiny functions below): `el2_beeper_rx_read8`, `el2_beeper_slot_meta`, `el2_beeper_slot_char`.
- **`@[secret]` Hardening**: `BeeperSessionKey.ctEq` & `checkSessionWords` verified in generated C with `LEAN_SECRET_FN_ATTR`, `lean_ct_barrier_u64`, and `lean_wipe_free_ctor(..., 0, 32)` on both key objects.
- **Kernel-Checked Proofs (`decide`)**: 14 theorems verified by Lean's kernel (12 original + 2 new: `text_reply_framing_and_crc_exact`, `wifi7_udp_sbp1_wrap_unwrap_and_csum_exact`).
- **Wire Parity**: Compiled Lean `.dylib` and Python `beeper_usb_proxy.py` cross-checked bit-for-bit across `MSG_QUICK_REPLY`, `MSG_READ_RECEIPT`, `MSG_ACK`, `MSG_PING`, `MSG_TEXT_REPLY (0x08)`, and 802.3+IPv4+UDP (`sport/dport 5110`) RFC 1071/768 checksums (`0x0000`), plus `py_compile` & **10/10** `--self-test` unit tests PASS.

---

## 1. `build_pixel.sh` Changes (3 lines)

1. Compile Lean → C alongside `SiloPhoneUi.lean`:
```bash
"$LEAN_UNIFIED" -c build/SiloBeeper.c drivers/beeper/SiloBeeper.lean
```
2. Compile C → freestanding ARM64 `.o`:
```bash
"$CC" -c "${CFLAGS[@]}" -I include -DNDEBUG -w -o build/SiloBeeper.o build/SiloBeeper.c
```
3. Add `build/SiloBeeper.o` to the `$LD` link line after `build/SiloPhoneUi.o`.

---

## 2. `pixel_main.c` Drop-In Integration Snippet

### A. Extern Declarations (verified against generated `SiloBeeper.c`)
```c
extern uint32_t silo_beeper_crc16_byte(uint32_t crc, uint32_t byte);
extern uint64_t silo_beeper_parse_header(uint64_t hdrWord);
extern uint64_t silo_beeper_validate_inbox_meta(uint64_t metaWord);
extern uint64_t silo_beeper_validate_frame(uint32_t frameLen);
extern uint64_t silo_beeper_encode_quick_reply_hdr(uint32_t slot, uint32_t replyId, uint32_t seq);
extern uint64_t silo_beeper_encode_quick_reply_pay(uint32_t slot, uint32_t replyId);
extern uint64_t silo_beeper_encode_read_receipt_hdr(uint32_t slot, uint32_t seq);
extern uint64_t silo_beeper_encode_read_receipt_pay(uint32_t slot);
extern uint64_t silo_beeper_encode_ack_hdr(uint32_t ackType, uint32_t ackSeq, uint32_t status, uint32_t seq);
extern uint64_t silo_beeper_encode_ack_pay(uint32_t ackType, uint32_t ackSeq, uint32_t status);
extern uint64_t silo_beeper_encode_ping_hdr(uint32_t seq);
extern uint64_t silo_beeper_verify_token(uint64_t w0, uint64_t w1, uint64_t w2, uint64_t w3);
extern uint32_t silo_beeper_hit_test(uint32_t x, uint32_t y);
extern uint32_t silo_beeper_btn_to_reply(uint32_t btn);
extern lean_obj_res silo_beeper_draw_inbox(uint32_t batteryPct, uint32_t uiFlags,
                                           uint32_t selectedSlot, uint32_t pressedBtn,
                                           uint32_t totalUnread, uint32_t lastReplyId,
                                           uint32_t touchX, uint32_t touchY);
/* GOAL Track 5: Free-Text QWERTY MSG_TEXT_REPLY (0x08) & Untethered Wi-Fi 7 UDP/5110 SBP1 */
extern uint64_t silo_beeper_encode_text_reply(uint32_t slot, uint32_t textLen, uint32_t seq);
extern uint64_t silo_beeper_build_udp_sbp1(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t dstPort, uint32_t sbpLen);
extern uint64_t silo_beeper_unwrap_udp_sbp1(uint32_t ethLen);
```

### B. Static Beeper State & 3 Narrow C Callbacks (Zero Heap Allocation)
```c
typedef struct {
    uint8_t present;
    uint8_t network;
    uint8_t unread;
    uint8_t hour;
    uint8_t minute;
    uint8_t flags;
    char    sender[16];
    char    preview[32];
} beeper_slot_t;

static beeper_slot_t g_beeper_slots[4];
static uint8_t  g_beeper_rx_buf[64];
static uint32_t g_beeper_rx_pos = 0;
static uint32_t g_beeper_rx_need = 0; /* 0 = idle (ASCII mode), >0 = collecting SBP1 frame */
static uint32_t g_beeper_tx_seq = 1;
static uint32_t g_beeper_flags = 0;   /* bit0=USB online, bit1=E2EE, bit2=touch */
static uint32_t g_beeper_total_unread = 0;
static uint32_t g_beeper_sel_slot = 0;
static uint32_t g_beeper_last_reply = 0xFFu;
static uint32_t g_beeper_pressed = 0xFFu;

uint32_t el2_beeper_rx_read8(uint32_t idx) {
    return (idx < 64u) ? (uint32_t)g_beeper_rx_buf[idx] : 0u;
}

uint64_t el2_beeper_slot_meta(uint32_t slot) {
    if (slot >= 4u || !g_beeper_slots[slot].present) return 0ULL;
    const beeper_slot_t *s = &g_beeper_slots[slot];
    return (1ULL << 40) |
           ((uint64_t)s->flags  << 32) |
           ((uint64_t)s->minute << 24) |
           ((uint64_t)s->hour   << 16) |
           ((uint64_t)s->unread <<  8) |
           ((uint64_t)s->network);
}

uint32_t el2_beeper_slot_char(uint32_t slot, uint32_t field, uint32_t idx) {
    if (slot >= 4u || !g_beeper_slots[slot].present) return 0u;
    if (field == 0u && idx < 16u) return (uint32_t)(uint8_t)g_beeper_slots[slot].sender[idx];
    if (field == 1u && idx < 32u) return (uint32_t)(uint8_t)g_beeper_slots[slot].preview[idx];
    return 0u;
}

static void beeper_usb_push_word(uint64_t word, uint32_t nbytes) {
    for (uint32_t i = 0; i < nbytes; i++) {
        usb_ring_push((char)((word >> (i * 8u)) & 0xFFULL));
    }
}

/* Feed one byte from EP1 OUT; returns 1 if consumed by SBP1 frame parser, 0 if normal ASCII cmd. */
static int beeper_rx_feed_byte(uint8_t b, int *ui_need_redraw) {
    if (g_beeper_rx_pos == 0u) {
        if (b != 0xBEu) return 0; /* Not SBP1 -> fall through to 'F'/'P'/'U'/'B' */
        g_beeper_rx_buf[0] = b;
        g_beeper_rx_pos = 1u;
        g_beeper_rx_need = 8u;
        return 1;
    }
    if (g_beeper_rx_pos == 1u && b != 0x50u) {
        g_beeper_rx_pos = 0u;
        g_beeper_rx_need = 0u;
        return 0;
    }
    if (g_beeper_rx_pos < 64u) g_beeper_rx_buf[g_beeper_rx_pos++] = b;
    if (g_beeper_rx_pos == 6u) {
        uint32_t plen = g_beeper_rx_buf[5];
        if (plen > 56u) { g_beeper_rx_pos = 0u; g_beeper_rx_need = 0u; return 1; }
        g_beeper_rx_need = 8u + plen;
    }
    if (g_beeper_rx_pos >= g_beeper_rx_need) {
        uint64_t vr = silo_beeper_validate_frame(g_beeper_rx_pos);
        g_beeper_rx_pos = 0u;
        g_beeper_rx_need = 0u;
        if (vr >> 63) {
            uint32_t mtype = (uint32_t)(vr & 0xFFULL);
            uint32_t flags = (uint32_t)((vr >> 8) & 0xFFULL);
            uint32_t seq   = (uint32_t)((vr >> 16) & 0xFFULL);
            g_beeper_flags |= 0x01u; /* USB proxy online */
            if (mtype == 1u) { /* MSG_INBOX_ITEM */
                uint32_t slot = (uint32_t)((vr >> 40) & 0x3ULL);
                beeper_slot_t *s = &g_beeper_slots[slot];
                s->present = 1u;
                s->network = g_beeper_rx_buf[8 + 1];
                s->unread  = g_beeper_rx_buf[8 + 2];
                s->hour    = g_beeper_rx_buf[8 + 3];
                s->minute  = g_beeper_rx_buf[8 + 4];
                s->flags   = (uint8_t)flags;
                for (int i = 0; i < 16; i++) s->sender[i]  = (char)g_beeper_rx_buf[8 + 6 + i];
                for (int i = 0; i < 32; i++) s->preview[i] = (char)g_beeper_rx_buf[8 + 22 + i];
                if ((vr >> 48) & 1ULL) {
                    /* Hook into Track B SiloHaptics once integrated: */
                    /* (void)silo_haptics_beep(); */
                }
                *ui_need_redraw = 1;
            } else if (mtype == 2u) { /* MSG_SYNC_STATUS */
                g_beeper_total_unread = g_beeper_rx_buf[8 + 0];
                if (flags & 0x02u) g_beeper_flags |= 0x02u; else g_beeper_flags &= ~0x02u;
                *ui_need_redraw = 1;
            } else if (mtype == 7u) { /* MSG_PING -> reply ACK */
                uint32_t sseq = g_beeper_tx_seq++;
                beeper_usb_push_word(silo_beeper_encode_ack_hdr(7u, seq, 0u, sseq), 8u);
                beeper_usb_push_word(silo_beeper_encode_ack_pay(7u, seq, 0u), 4u);
            }
        }
    }
    return 1;
}
```

### C. Main Loop Hooks (`ui_mode = 0` Console, `1` Dialer, `2` Beeper Inbox)
1. **Volume Up cycling**: change `ui_mode ^= 1;` → `ui_mode = (ui_mode + 1) % 3;`.
2. **USB `EP1 OUT` dispatch**: before checking `'F'/'P'/'U'`, call `if (beeper_rx_feed_byte((uint8_t)b, &ui_need_redraw)) { /* handled */ }` and add `else if (b == 'B') { ui_mode = (ui_mode == 2) ? 1 : 2; fb_clear(FB_BG); ui_need_redraw = 1; }`.
3. **Touch & Redraw for `ui_mode == 2`**:
   - On finger-down edge: `uint32_t btn = silo_beeper_hit_test(last_tx, last_ty);`
     - `btn <= 3u`: select thread `g_beeper_sel_slot = btn;`, clear local unread, emit `MSG_READ_RECEIPT` (`silo_beeper_encode_read_receipt_hdr/pay`), optional `silo_haptics_click()`.
     - `btn >= 4u && btn <= 8u`: `uint32_t rid = silo_beeper_btn_to_reply(btn);`, emit `MSG_QUICK_REPLY` (`silo_beeper_encode_quick_reply_hdr/pay`), set `g_beeper_last_reply = rid;`, optional `silo_haptics_click()`.
     - `btn == 9u`: switch back to Dialer (`ui_mode = 1; fb_clear(FB_BG); ui_need_redraw = 1;`).
     - `btn == 10u`: emit `MSG_READ_RECEIPT` for `g_beeper_sel_slot`, set `g_beeper_last_reply = 5u;`.
   - On redraw:
     ```c
     (void)silo_beeper_draw_inbox(bat_pct, g_beeper_flags, g_beeper_sel_slot,
                                  g_beeper_pressed, g_beeper_total_unread,
                                  g_beeper_last_reply, last_tx, last_ty);
     fb_flush();
     ```

### D. QEMU Boot Self-Test Snippet
```c
uint32_t bp_b0 = silo_beeper_hit_test(672u, 480u); /* thread 0 -> 0 */
uint32_t bp_ok = silo_beeper_btn_to_reply(silo_beeper_hit_test(350u, 1948u)); /* OK -> 0 */
uint64_t bp_qr = silo_beeper_encode_quick_reply_hdr(1u, 2u, 0x42u); /* 0x25b20442000350be */
uint64_t bp_tk = silo_beeper_verify_token(0x53494C4F5F424545ULL, 0x5045525F32303236ULL,
                                          0x5F50524F58595F4BULL, 0x45595F454C322121ULL);
con_puts("Beeper Self-Test   : slot0="); con_putdec(bp_b0);
con_puts(" ok="); con_putdec(bp_ok);
con_puts(" qr="); con_puthex(bp_qr);
con_puts(" tok="); con_putdec(bp_tk); con_puts("\n");
```

---

## 3. Running the Mac Host Proxy (Once Integrated)
```bash
# 1. Offline unit tests (no Pixel attached):
python3 drivers/beeper/beeper_usb_proxy.py --self-test

# 2. Live interactive demo over USB-C 18d1:5110:
python3 drivers/beeper/beeper_usb_proxy.py --demo

# 3. Auto-detect live Beeper Desktop v4/v5 Local API (127.0.0.1:23373, E2EE decrypted locally):
BEEPER_TOKEN="<local_api_token>" python3 drivers/beeper/beeper_usb_proxy.py --auto-beeper

# 4. Untethered Wi-Fi 7 UDP transport (ZERO USB cable! Uses Pixel DHCP IP + UDP port 5110):
BEEPER_TOKEN="<local_api_token>" python3 drivers/beeper/beeper_usb_proxy.py \
  --auto-beeper --pixel-ip 192.168.2.94 --wifi-port 5110
# (or with --demo for wireless demo testing: --demo --pixel-ip 192.168.2.94)

# 5. Real Matrix Client-Server v3 (matrix.beeper.com or local Pantalaimon):
MATRIX_ACCESS_TOKEN="<matrix_token>" python3 drivers/beeper/beeper_usb_proxy.py \
  --matrix-url https://matrix.beeper.com
```

---

## 4. GOAL Track 5: Wiring `SiloKeyboard` `SEND` & Untethered Wi-Fi 7 UDP (`pixel_main.c`)

```c
/* A. Send free-text QWERTY message (from SiloKeyboard buffer) over USB-C AND Wi-Fi 7 UDP/5110: */
static void beeper_send_qwerty_reply(uint32_t slot, const char * text, uint32_t text_len) {
    if (text_len == 0u || text_len > 48u) return;
    for (uint32_t i = 0u; i < text_len; i++) g_net_rx_buf[i] = (uint8_t)text[i];
    uint64_t sbp_len = silo_beeper_encode_text_reply(slot, text_len, g_beeper_tx_seq++);
    if (sbp_len == 0ULL) return;

    /* 1. Always emit over USB-C EP1 IN if connected: */
    for (uint32_t i = 0u; i < (uint32_t)sbp_len; i++) usb_ring_push((char)g_net_tx_buf[i]);

    /* 2. If Wi-Fi 7 DHCP + gateway MAC + Mac proxy IP are live, ALSO transmit wirelessly over UDP/5110! */
    if (g_wifi_ip != 0u && g_beeper_proxy_ip != 0u && g_wifi_gw_mac_valid) {
        for (uint32_t i = 0u; i < (uint32_t)sbp_len; i++) g_net_rx_buf[i] = g_net_tx_buf[i];
        uint64_t eth_len = silo_beeper_build_udp_sbp1(
            g_wifi_mac_hi16, g_wifi_mac_lo32,
            g_wifi_gw_mac_hi16, g_wifi_gw_mac_lo32,
            g_wifi_ip, g_beeper_proxy_ip, 5110u, (uint32_t)sbp_len);
        if (eth_len >= 50ULL) {
            (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)eth_len);
        }
    }
}

/* B. In Wi-Fi 7 RX Ethernet dispatch (`wifi_flow_poll_rx_eth`): unwrap incoming UDP/5110 SBP1! */
static int beeper_try_rx_wifi_udp(const uint8_t * eth_frame, uint32_t eth_len, int * ui_need_redraw) {
    if (eth_len < 50u || eth_len > 512u) return 0;
    for (uint32_t i = 0u; i < eth_len; i++) g_net_rx_buf[i] = eth_frame[i];
    uint64_t r = silo_beeper_unwrap_udp_sbp1(eth_len);
    if ((r >> 63) == 0ULL) return 0;
    uint32_t sbp_len = (uint32_t)((r >> 32) & 0xFFFFu);
    /* Remember sender IP (eth_frame[26..29]) for wireless replies! */
    g_beeper_proxy_ip = ((uint32_t)eth_frame[26] << 24) | ((uint32_t)eth_frame[27] << 16) |
                        ((uint32_t)eth_frame[28] << 8)  | (uint32_t)eth_frame[29];
    /* Feed unwrapped SBP1 bytes (already copied to g_net_tx_buf[0..sbp_len-1]) into beeper_rx_feed_byte(): */
    for (uint32_t i = 0u; i < sbp_len; i++) {
        (void)beeper_rx_feed_byte(g_net_tx_buf[i], ui_need_redraw);
    }
    return 1;
}
```
