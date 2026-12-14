# `SiloBeeperHttp.lean` & `SiloBeeper.lean` v2 — Direct Wi-Fi 7 Two-Screen Messenger Wiring Spec

Zero-proxy Pure-Lean 4 Beeper Client API v5.0.0 client (`GET /v1/chats?limit=6`, `GET /v1/chats/{localChatID}/messages`, `POST /v1/chats/{localChatID}/messages`) + Two-Screen Messenger UI strictly inside Phone Shell (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`).

- **Files updated**: `drivers/beeper/SiloBeeper.lean`, `drivers/beeper/SiloBeeperHttp.lean`, `drivers/beeper/beeper_direct_setup.py`
- **New C externs**: **0** (reuses `el2_fb_fill_rect`, `el2_fb_draw_char`, `el2_beeper_slot_meta`, `el2_beeper_slot_char`, `el2_beeper_rx_read8`, `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`, `el2_record_secret_wipe`).
- **Build (`build_pixel.sh`)**: Already compiles `SiloBeeper.lean` and `SiloBeeperHttp.lean` — zero `build_pixel.sh` edits required!
- **Arena HTTP buffer (MANDATORY — NOT `.bss`!)**:
  ```c
  /* Right after g_trusty_shm (0x04E00000) & g_modem_udl_frame (0x04E10000) */
  #define g_beeper_http_acc  ((uint8_t *)(uintptr_t)(g_arena_base + 0x04E20000ULL))
  #define BEEPER_HTTP_ACC_CAP (128u * 1024u) /* 0x84E20000..0x84E3FFFF */
  ```
  Replaces `static uint8_t http_acc[8192];` in `pixel_main.c:10864` so real `31,248 B` `/v1/chats?limit=6` and `20,210 B` `/v1/chats/{localChatID}/messages` responses fit with ~4× headroom and add **0 B** to `boot.img` / `end_pa`!

---

## 1. Updated C Prototypes (`pixel_main.c`)

```c
/* SiloBeeperHttp.lean (11 exports; maxTokenLen raised to 96 B) */
extern uint64_t silo_beeper_http_build_get_chats(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen);

/* NEW: GET /v1/chats/<localChatID>/messages HTTP/1.0 (<= 332 B worst-case <= 512 B)
 * g_net_rx_buf staging: [0..tokenLen-1]=token (0..96 B), [96..96+chatIdLen-1]=URL-encoded ID (1..48 B) */
extern uint64_t silo_beeper_http_build_get_messages(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t chatIdLen);

/* UPDATED staging offsets in g_net_rx_buf (<= 469 B worst-case <= 512 B):
 *   [0..tokenLen-1]        Bearer token (0..96 B)
 *   [96..96+chatIdLen-1]   URL-encoded localChatID/chatID (1..48 B)
 *   [160..160+msgLen-1]    ASCII reply body (1..48 B; `"` and `\` auto-escaped) */
extern uint64_t silo_beeper_http_build_post_msg(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t chatIdLen, uint32_t msgLen);

extern lean_obj_res silo_beeper_http_zeroize_tx(uint32_t startOff, uint32_t len);
extern uint32_t     silo_beeper_http_parse_status(uint32_t bufLen);
extern uint32_t     silo_beeper_http_classify_status(uint32_t status);
extern uint64_t     silo_beeper_http_find_json_str(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint64_t     silo_beeper_http_find_json_uint(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint32_t     silo_beeper_http_scan_depth(uint32_t bufLen, uint32_t startOff, uint32_t endOff, uint32_t initState);
extern uint64_t     silo_beeper_http_find_json_str_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);
extern uint64_t     silo_beeper_http_find_json_uint_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);

/* SiloBeeper.lean v2 (all legacy exports preserved intact!) */
extern uint32_t     silo_beeper_v2_hit_test(uint32_t view, uint32_t kbdOpen, uint32_t x, uint32_t y);
extern lean_obj_res silo_beeper_draw_inbox_v2(uint32_t uiFlags, uint32_t selectedSlot, uint32_t pressedBtn, uint32_t totalUnread);
extern lean_obj_res silo_beeper_draw_thread_v2(uint32_t selectedSlot, uint32_t uiFlags, uint32_t pressedBtn, uint32_t kbdOpen, uint32_t draftLen);
```

### Updated JSON Key Tags
- **String tags** (`find_json_str` / `find_json_str_depth`):
  `0="id"`, `1="title"`, `2="network"`, `3="accountID"`, `4="text"`, `5="body"`, `6="lastActivity"`, `7="localChatID"`, **`8="senderName"`**, **`9="timestamp"`**
- **UInt / Bool tags** (`find_json_uint` / `find_json_uint_depth`; now decodes decimal uint AND JSON `true`→`1` / `false`→`0`):
  `0="unreadCount"`, `1="unreadMentionsCount"`, **`2="isSender"`**

### Breaking Staging-Offset Sites to Update in `pixel_main.c`
1. `pixel_main.c:10847` (`beeper_wifi_direct_sync`): use `secret_read_beeper_token(tok)` (96 B) and `silo_zero_volatile(g_net_rx_buf, 96u)`.
2. `pixel_main.c:11059-11072` (`beeper_wifi_direct_send_reply`): `uint8_t tok[96]`, `secret_read_beeper_token(tok)`, copy `enc_cid` to `g_net_rx_buf[96u + i]`, copy `text` to `g_net_rx_buf[160u + i]`, wipe `silo_zero_volatile(g_net_rx_buf, 224u)`.
3. `pixel_main.c:15846-15848` (QEMU self-test): copy `qcid` to `g_net_rx_buf[96u + i]` and `qmsg` to `g_net_rx_buf[160u + i]`.

---

## 2. 96 B Split-Slot Vault Token Reader (`slot 0` + `slot 14`)

`beeper_direct_setup.py` now seals bytes `0..47` into Vault slot `0` (`beeper_token`) and bytes `48..95` into Vault slot `14` (`beeper_token2`, deleted if token `<= 48 B`), only falling back to proxy if `> 96 B`.

```c
static uint32_t secret_read_beeper_token(uint8_t out[96]) {
    uint32_t n0 = secret_read_slot_plain(0u, out, 48u);
    if (n0 == 48u && (g_secret_occ_mask & (uint16_t)(1u << 14))) {
        uint32_t n1 = secret_read_slot_plain(14u, out + 48u, 48u);
        return 48u + n1;
    }
    return n0;
}
```
Always call `silo_zero_volatile(tok, sizeof(tok))` after copying into `g_net_rx_buf[0..tok_len-1]`, `silo_zero_volatile(g_net_rx_buf, 224u)` right after `build_*` returns, and `silo_beeper_http_zeroize_tx(54u, (uint32_t)flen - 54u)` right after `net_l2_tx_frame(...)`.

---

## 3. Expanded Inbox (6 Slots) & Thread Message (6 Slots) State + Externs

```c
typedef struct {
    uint8_t present, network, unread, hour, minute, flags;
    char    sender[24];   /* field=0: 24-char title (scale 4) */
    char    preview[80];  /* field=1: 80-char word-wrapped preview (2x40 @ scale 3) */
} beeper_slot_t;

typedef struct {
    uint8_t present, is_sender, network, hour, minute, flags;
    char    sender[24];   /* field=2: 24-char senderName */
    char    text[96];     /* field=3: 96-char word-wrapped text (3x32 @ scale 3) */
} beeper_msg_t;

static beeper_slot_t g_beeper_slots[6];
static beeper_msg_t  g_beeper_msgs[6];
static char          g_beeper_chat_ids[6][64];
static uint8_t       g_beeper_chat_id_len[6];
static uint32_t      g_beeper_view = 0u; /* 0=Inbox, 1=Thread */

uint64_t el2_beeper_slot_meta(uint32_t slot) {
    if (slot < 6u) {
        if (!g_beeper_slots[slot].present) return 0ULL;
        const beeper_slot_t *s = &g_beeper_slots[slot];
        return (1ULL << 40) | ((uint64_t)s->flags << 32) | ((uint64_t)s->minute << 24) |
               ((uint64_t)s->hour << 16) | ((uint64_t)s->unread << 8) | s->network;
    }
    if (slot >= 8u && slot < 14u) {
        const beeper_msg_t *m = &g_beeper_msgs[slot - 8u];
        if (!m->present) return 0ULL;
        return (1ULL << 40) | ((uint64_t)m->flags << 32) | ((uint64_t)m->minute << 24) |
               ((uint64_t)m->hour << 16) | ((uint64_t)m->network << 8) | (m->is_sender & 1u);
    }
    return 0ULL;
}

uint32_t el2_beeper_slot_char(uint32_t slot, uint32_t field, uint32_t idx) {
    if (slot >= 6u) return 0u;
    if (field == 0u && idx < 24u) return (uint8_t)g_beeper_slots[slot].sender[idx];
    if (field == 1u && idx < 80u) return (uint8_t)g_beeper_slots[slot].preview[idx];
    if (field == 2u && idx < 24u) return (uint8_t)g_beeper_msgs[slot].sender[idx];
    if (field == 3u && idx < 96u) return (uint8_t)g_beeper_msgs[slot].text[idx];
    return 0u;
}
```
> **Fix `beeper_map_network_badge` (`pixel_main.c:10507`)** — previously off by 1 vs `SiloBeeper.lean`! Exact IDs:
> `0=IMSG`, `1=WAPP`, `2=SGNL`, `3=SMS`, `4=SLCK`, `5=TGRM`, `6=MTRX`, `7=OTHR`, **`8=DSCD` (Discord)**.
> Check `c0 == 'D'` → `8u` (Discord), `'I'` → `0u`, `'W'` → `1u`, `'S'` (`'i'`→`2u`, `'l'`→`4u`, else `3u`), `'T'` → `5u`, `'M'`/`'B'` → `6u`, `'R'` → `3u`, default `7u`.

### Helper: ISO-8601 `HH:MM` Extraction (`lastActivity` / `timestamp`)
```c
static void beeper_parse_iso_hhmm(const uint8_t *s, uint32_t len, uint8_t *hr, uint8_t *mn) {
    *hr = 0u; *mn = 0u;
    for (uint32_t i = 0u; i + 6u <= len; i++) {
        if (s[i] == 'T' && s[i+1] >= '0' && s[i+1] <= '9' && s[i+2] >= '0' && s[i+2] <= '9' &&
            s[i+3] == ':' && s[i+4] >= '0' && s[i+4] <= '9' && s[i+5] >= '0' && s[i+5] <= '9') {
            uint32_t h = (uint32_t)(s[i+1] - '0') * 10u + (uint32_t)(s[i+2] - '0');
            uint32_t m = (uint32_t)(s[i+4] - '0') * 10u + (uint32_t)(s[i+5] - '0');
            if (h <= 23u && m <= 59u) { *hr = (uint8_t)h; *mn = (uint8_t)m; }
            return;
        }
    }
}
```

### Also Update `beeper_wifi_direct_sync` (`pixel_main.c:10864..11005`)
- Replace `static uint8_t http_acc[8192]` with `g_beeper_http_acc` / `BEEPER_HTTP_ACC_CAP` (128 KiB).
- Raise `while (parsed < 6u && win_base < acc_len)` (matches `GET /v1/chats?limit=6`).
- Copy `title` up to `23` chars (24 B buffer), `preview` up to `79` chars (80 B buffer), parse `lastActivity` (tag `6`, `(3u<<16)|3u`) via `beeper_parse_iso_hhmm`.
- Prefer `localChatID` (tag `7`, `1..48 B`) in `g_beeper_chat_ids[parsed]`.
- At end of `beeper_wifi_direct_sync`, update `pixel_main.c:12065` loop bound `4u` → `6u` and set `g_beeper_slots[parsed..5].present = 0u`.

---

## 4. Direct Wi-Fi Thread Fetch: `beeper_wifi_fetch_messages(uint32_t chat_slot, int log_usb)`

1. Check `net_is_wifi_ready()` / `g_beeper_direct_ip` / `g_beeper_direct_port` / `g_beeper_chat_id_len[chat_slot] > 0`.
2. Resolve ARP + TCP connect via `beeper_tcp_connect_auto(...)`.
3. Read 96 B token via `secret_read_beeper_token(tok)` → `g_net_rx_buf[0..tok_len-1]`, wipe `tok`.
4. URL-encode `g_beeper_chat_ids[chat_slot]` → `g_net_rx_buf[96u..96u+cid_len-1]`.
5. Call `silo_beeper_http_build_get_messages(..., tok_len, cid_len)`, wipe `g_net_rx_buf[0..160u]`, TX frame, call `silo_beeper_http_zeroize_tx(54u, (uint32_t)req_len - 54u)`.
6. Reassemble TCP segments into `g_beeper_http_acc` (up to `BEEPER_HTTP_ACC_CAP = 131072u`, sending ACK per segment until FIN/RST or idle).
7. Parse HTTP status (`silo_beeper_http_parse_status` == `200`).
8. Starting at `body_off` (right after `\r\n\r\n`), loop depth-aware sliding windows (`win_len <= 1536`, step `1024` or `pos`):
   - Find item `"id"` (tag `0`, `min_d = (count==0)?0:2`, `match_d = 3`).
   - Save `pos`, advance `win_state = scan_depth(...)`, re-center window if `pos > 256 && win_base + win_len < acc_len`.
   - Extract `"senderName"` (tag `8`, `(3u<<16)|3u`), `"timestamp"` (tag `9`, `(3u<<16)|3u`), `"text"` (tag `4`, `(3u<<16)|3u`), `"isSender"` (`find_json_uint_depth`, tag `2`, `(3u<<16)|3u` — handles JSON `true`/`false` AND `1`/`0`).
   - **Ordering**: Beeper Client API returns messages newest-first (or oldest-first depending on endpoint version). Collect up to 20 lightweight entries (or the first 6 if newest-first and reverse into `g_beeper_msgs[0..count-1]` so `g_beeper_msgs[count-1]` is the newest bubble right above the compose bar!).
   - Log summary ONLY (NEVER log message text or token!): `BEEPER MSGS: chat=<id_len>B STATUS=200 MSGS=<count>`.
   - Return `(int)count` (or `-status` on HTTP error, `-1..-5` on net/build errors).

---

## 5. Two-Screen `active_app == 1u` UI & Touch State Machine

- **Redraw** (inside Phone Shell `y = 276..2732`, do NOT call `beeper_draw_compose_pill`!):
  ```c
  uint32_t uif = silo_beeper_pack_ui_flags(g_beeper_flags, g_beeper_sync_status);
  if (g_beeper_view == 0u) {
      (void)silo_beeper_draw_inbox_v2(uif, g_beeper_sel_slot, g_beeper_pressed, g_beeper_total_unread);
  } else {
      (void)silo_beeper_draw_thread_v2(g_beeper_sel_slot, uif, g_beeper_pressed, kbd_open, compose_len);
      if (kbd_open) {
          beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len); /* y=1732..1844 */
          (void)silo_kbd_draw(kbd_mode, prev_key);                              /* y=1860..2716 */
      }
  }
  ```
- **Touch (`active_app == 1u`)**:
  - When `kbd_open != 0` and `ty >= 1732u`: keep existing `[X]` close (`ty <= 1844u && tx >= 1160u`) and `silo_kbd_hit_test` handler; on `0x0Du` (`SEND`), call `beeper_send_composed_reply(...)`, clear `compose_len = 0`, close `kbd_open = 0`, and call `beeper_wifi_fetch_messages(g_beeper_sel_slot, 0)`!
  - Otherwise call `uint32_t btn = silo_beeper_v2_hit_test(g_beeper_view, kbd_open, tx, ty);`:
    - **View 0 (`Inbox`)**: `0..5` (if `g_beeper_slots[btn].present`): select `g_beeper_sel_slot = btn`, clear unread, `g_beeper_view = 1u`, call `beeper_wifi_fetch_messages(btn, 0)`. `6` (`SYNC`): call `beeper_wifi_direct_sync(&ui_need_redraw, 0)`.
    - **View 1 (`Thread`)**: `0` (`< BACK`): `kbd_open = 0u; g_beeper_view = 0u;`. `1` (`REFRESH`): `beeper_wifi_fetch_messages(g_beeper_sel_slot, 0)`. `2` (Compose box): `kbd_open = 1u; prev_key = 0xFFu;`. `3` (`SEND`): if `compose_len > 0u`, send + clear + refresh thread.
- **Note**: Legacy `silo_beeper_hit_test`, `silo_beeper_btn_to_reply`, `silo_beeper_draw_inbox` remain exported so `pixel_main.c:15951` QEMU test continues compiling and passing unchanged.

---

## 6. Offline Verification Log (`/tmp/silo_beeper_v2/`)

- **Lean → C (`lean4-stack-v4`)**: 0 errors; all kernel `decide` theorems passed (incl. `v2_inbox_all_btns_in_shell`, `v2_inbox_buttons_never_overlap`, `v2_inbox_centers_and_corners_exact`, `v2_thread_all_btns_in_shell`, `v2_thread_buttons_never_overlap`, `v2_thread_centers_and_corners_exact`, `v2_thread_bubbles_in_shell_and_disjoint`, `v2_kbd_open_and_shell_boundaries_safe`, Discord `net=8` accepted & `net=9` rejected, worst-case `GET /v1/chats?limit=6` `282 B <= 512 B`, `GET /v1/chats/<48B>/messages` `332 B <= 512 B`, `POST` `469 B <= 512 B`, staging offsets `[0..95] / [96..143] / [160..207]`).
- **AArch64 Freestanding Link (`clang -Os` + `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`)**:
  - `SiloBeeperHttp.elf`: **17,360 B**, **11/11** exports, **0 undefined syms**, **0 `lean_`/runtime/div/mul syms**.
  - `SiloBeeper.elf`: **48,296 B**, **23/23** exports, **0 undefined syms**, **0 `lean_`/runtime/div/mul syms**.
- **Host `.dylib` Tests (`libbeeper_http.dylib` & `libbeeper_ui.dylib`, `-Wl,-dead_strip`)**:
  - `[PASS 1]` `GET /v1/chats?limit=6` (0/49/96 B token, worst `282 B`, 97 B rejected, IPv4+TCP csum `0`, `zeroize_tx` clean).
  - `[PASS 2]` `GET /v1/chats/{id}/messages` (worst `332 B`, invalid bounds rejected, IPv4+TCP csum `0`).
  - `[PASS 3]` `POST` worst-case (96 B token + 48 B chatID + 48 B all-`"` msg = `469 B <= 512 B`, `Content-Length: 109`, IPv4+TCP csum `0`).
  - `[PASS 4/4b]` Depth-aware sliding-window `ChatWithPreview` (`limit=6`, Discord/Signal/WhatsApp/iMessage/Slack/Matrix, 579-char escaped preview, and **34,684 B** padded payload): **6/6 exact**.
  - `[PASS 5/5b]` Depth-aware `ListMessagesResponse` (`senderName`, `timestamp`, `text`, `isSender` JSON `true`/`false` AND `1`/`0`, nested reactions/attachments, escaped quotes/braces, and **17,726 B** 20-message payload): **6/6 exact**.
  - `[PASS 6..9]` `drawInboxV2` (empty 0..7 + 6 populated chats w/ `DSCD`, 24-ch title, 80-ch word-wrap, `99+`, `E2E`, `MUTED`) & `drawThreadV2` (`kbd=0/1`, `draft=0/24`, last-3 above `y=1732`): **0 OOB rects, 0 OOB glyphs, 0 keyboard overlaps, 0 glyph overlaps** (up to 752 glyphs/screen), stride-4 full `1344×2992` hit-test scan **100% exact**.
- **`python3 drivers/beeper/beeper_direct_setup.py --self-test`**: **8/8 PASS** (incl. **49 B split-slot `slot 0 + slot 14` round-trip**, `<= 48 B` slot 14 delete, `96 B` max boundary, `> 96 B` proxy handoff).
- **Provisioning command (for `@integrator-4`)**:
  ```bash
  python3 drivers/beeper/beeper_direct_setup.py --oauth --host <MAC_LAN_IP> --port 23373 --pin 1337 --no-proxy
  ```
