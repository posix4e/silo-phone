# `SiloBeeperHttp.lean` & `SiloBeeper.lean` v3 — Accounts, Start-Chat & Public HTTPS Tunnel Wiring Spec

Zero-proxy Pure-Lean 4 Beeper Client API v5.0.0 client supporting:
1. Existing LAN Wi-Fi 7 endpoints (`GET /v1/chats?limit=6`, `GET /v1/chats/{localChatID}/messages`, `POST /v1/chats/{chatID}/messages`).
2. **NEW v3**: `GET /v1/accounts` (raw array `[{...}]` or `{"items":[...]}`) + `POST /v1/chats/start` (auto-detecting `phoneNumber` / `email` / `username`, JSON-escaped, optional `messageText`).
3. **NEW v3**: Plain HTTP/1.0 payload-only builders (`silo_beeper_http_raw_*`) with dynamic `Host: <hostname[:port]>` so `@integrator` sends identical requests either over LAN TCP or encrypted inside `SiloTls13.lean` TLS 1.3 application records to `<beeper.domain>:443` / `*.trycloudflare.com:443`.
4. **NEW v3**: `+ NEW` button on Inbox (`view == 0`, `btn = 7`) and **Screen 2** (`view == 2`, New Conversation) strictly inside Phone Shell (`x ∈ [0, 1344)`, `y ∈ [276, 2732)`).

- **Owned files updated**: `drivers/beeper/SiloBeeperHttp.lean`, `drivers/beeper/SiloBeeper.lean`, `drivers/beeper/beeper_direct_setup.py`, `drivers/beeper/BEEPER_HTTP_NOTES.md`
- **New C externs**: **0** (reuses existing `el2_fb_fill_rect`, `el2_fb_draw_char`, `el2_beeper_slot_meta`, `el2_beeper_slot_char`, `el2_beeper_rx_read8`, `el2_net_rx_read8`, `el2_net_tx_read8`, `el2_net_tx_write8`, `el2_record_secret_wipe`).
- **Build (`build_pixel.sh`)**: Already compiles `SiloBeeper.lean` and `SiloBeeperHttp.lean` — zero `build_pixel.sh` edits needed for Beeper v3!
- **Arena HTTP buffer (already mandated by v2 — NOT `.bss`!)**:
  ```c
  #define g_beeper_http_acc  ((uint8_t *)(uintptr_t)(g_arena_base + 0x04E20000ULL))
  #define BEEPER_HTTP_ACC_CAP (128u * 1024u) /* 0x84E20000..0x84E3FFFF */
  ```
  (TLS 1.3 scratch lives right after it at `0x84E40000..0x84E4FFFF`, owned by `SiloTls13.lean`.)

---

## 1. Locked Vault Slot Assignments (`0..15`, Zero `SiloSecretStore.lean` Changes)

| Slot | Label | Contents | Max Bytes | Owner |
| --- | --- | --- | --- | --- |
| `0` | `beeper_token` | Beeper Bearer token bytes `0..47` | 48 B | Beeper (unchanged) |
| `1` | `beeper_host` | LAN IPv4 `a.b.c.d:port` (failover primary) | 48 B | Beeper (unchanged) |
| `2/3, 8/9, 10/11, 12/13` | `wifi_ssid*` / `wifi_psk*` | Saved Wi-Fi profiles `0..3` | 48 B ea | Wi-Fi (unchanged) |
| `4` | `cam_cfg` | `rot=R ev=E grid=G sens=S` | 48 B | Camera (unchanged) |
| `5` | `sip_host` | SIP server `host[:port]` | 48 B | SIP (unchanged) |
| **`6`** | **`beeper_pub`** | Public HTTPS hostname (omits `:443` when default) or `host:port` | **48 B** | **Beeper v3 (NEW)** |
| **`7`** | **`beeper_pin`** | Raw 32-byte SHA-256 **leaf SPKI** pin (`SiloTls13` `pinMode=0`) | **32 B** | **Beeper v3 (NEW)** |
| `14` | `beeper_token2` | Beeper Bearer token bytes `48..95` (deleted if `<= 48 B`) | 48 B | Beeper (unchanged) |
| `15` | `sip_auth` | SIP Digest credentials (`user:password`) | 48 B | `@phone-sip` |

Update `vault_default_slot_label()` in `pixel_main.c` slots `6` (`"beeper_pub"`), `7` (`"beeper_pin"`), and `15` (`"sip_auth"`).

---

## 2. Exact C Prototypes (`pixel_main.c`)

### `SiloBeeperHttp.lean` (20 Exports — All 11 v2 Exports Preserved ABI-Identical)

```c
/* --- Existing v2 exports (11, ABI unchanged) --- */
extern uint64_t     silo_beeper_http_build_get_chats(
    uint32_t srcMacHi16, uint32_t srcMacLo32, uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack, uint32_t tokenLen);

extern uint64_t     silo_beeper_http_build_get_messages(
    uint32_t srcMacHi16, uint32_t srcMacLo32, uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack, uint32_t tokenLen, uint32_t chatIdLen);

extern uint64_t     silo_beeper_http_build_post_msg(
    uint32_t srcMacHi16, uint32_t srcMacLo32, uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack, uint32_t tokenLen, uint32_t chatIdLen, uint32_t msgLen);

extern lean_obj_res silo_beeper_http_zeroize_tx(uint32_t startOff, uint32_t len);
extern uint32_t     silo_beeper_http_parse_status(uint32_t bufLen);
extern uint32_t     silo_beeper_http_classify_status(uint32_t status);
extern uint64_t     silo_beeper_http_find_json_str(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint64_t     silo_beeper_http_find_json_uint(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint32_t     silo_beeper_http_scan_depth(uint32_t bufLen, uint32_t startOff, uint32_t endOff, uint32_t initState);
extern uint64_t     silo_beeper_http_find_json_str_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);
extern uint64_t     silo_beeper_http_find_json_uint_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);

/* --- NEW v3 LAN Eth/IP/TCP builders (2) --- */
/* GET /v1/accounts HTTP/1.0 (worst-case 277 B <= 512 B; token at g_net_rx_buf[0..95]) */
extern uint64_t     silo_beeper_http_build_get_accounts(
    uint32_t srcMacHi16, uint32_t srcMacLo32, uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack, uint32_t tokenLen);

/* POST /v1/chats/start HTTP/1.0 (worst-case 676 B <= 1024 B single Ethernet MTU)
 * g_net_rx_buf: [0..95]=token(0..96B), [160..207]=msg(0..48B, opt), [256..303]=accountID(1..48B), [304..351]=recipient(1..48B) */
extern uint64_t     silo_beeper_http_build_post_start_chat(
    uint32_t srcMacHi16, uint32_t srcMacLo32, uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t acctIdLen, uint32_t recipLen, uint32_t msgLen);

/* --- NEW v3 plain HTTP/1.0 payload-only builders with dynamic Host (5, written to g_net_tx_buf[0..httpLen-1]) --- */
/* Stage dynamic Host header value (1..48 B from Vault slot 6) at g_net_rx_buf[208..255].
 * Returns HTTP byte length (<= 1024), or 0 on invalid bounds. Wipe with silo_beeper_http_zeroize_tx(0, n). */
extern uint32_t     silo_beeper_http_raw_get_chats(uint32_t tokenLen, uint32_t hostLen);
extern uint32_t     silo_beeper_http_raw_get_accounts(uint32_t tokenLen, uint32_t hostLen);
extern uint32_t     silo_beeper_http_raw_get_messages(uint32_t tokenLen, uint32_t chatIdLen, uint32_t hostLen);
extern uint32_t     silo_beeper_http_raw_post_msg(uint32_t tokenLen, uint32_t chatIdLen, uint32_t msgLen, uint32_t hostLen);
extern uint32_t     silo_beeper_http_raw_post_start_chat(uint32_t tokenLen, uint32_t acctIdLen, uint32_t recipLen, uint32_t msgLen, uint32_t hostLen);

/* --- NEW v3 recipient classifier & JSON accounts parser (2) --- */
/* Reads g_net_rx_buf[304..304+recipLen-1]; returns 0=phoneNumber, 1=email, 2=username, 0xFF=bad len */
extern uint32_t     silo_beeper_http_classify_recipient(uint32_t recipLen);

/* Parses up to min(maxAccts, 6) accounts from g_net_rx_buf[startOff..bufLen-1] (raw JSON array OR {"items":[...]}).
 * Writes fixed 128 B NUL-terminated records to g_net_tx_buf[0..count*128-1]:
 *   [0..47]=accountID, [48..71]=network, [72..103]=displayName,
 *   [104]=acctIdLen, [105]=netLen, [106]=dispLen, [107]=netBadgeId (0..8), [108..127]=0.
 * Returns count (0..6). For responses > 1600 B, use find_json_str_depth sliding windows with tags 3/2/10/11/12/13/14. */
extern uint32_t     silo_beeper_http_parse_accounts(uint32_t bufLen, uint32_t startOff, uint32_t maxAccts);
```

### `SiloBeeper.lean` (24 Exports — All 23 v2 Exports Preserved ABI-Identical)

```c
/* Updated view=0 (+NEW=7) & new view=2 (New Conversation: 0=<BACK, 1=START, 2..7=acct0..5, 8=recipient, 9=msg, 10=START CHAT) */
extern uint32_t     silo_beeper_v2_hit_test(uint32_t view, uint32_t kbdOpen, uint32_t x, uint32_t y);
extern lean_obj_res silo_beeper_draw_inbox_v2(uint32_t uiFlags, uint32_t selectedSlot, uint32_t pressedBtn, uint32_t totalUnread);
extern lean_obj_res silo_beeper_draw_thread_v2(uint32_t selectedSlot, uint32_t uiFlags, uint32_t pressedBtn, uint32_t kbdOpen, uint32_t draftLen);

/* NEW Screen 2 renderer (strictly inside y=276..2732; btns 0..9 strictly above kbd y=1732) */
extern lean_obj_res silo_beeper_draw_new_chat_v3(
    uint32_t acctSel, uint32_t focusField, uint32_t uiFlags,
    uint32_t pressedBtn, uint32_t kbdOpen, uint32_t recipLen, uint32_t draftLen);
```

### `g_net_rx_buf[1600]` Non-Overlapping Staging Map (Kernel-Proved)

| Offset Range | Max Size | Field |
| --- | --- | --- |
| `0..95` | `96 B` | Bearer token (Vault slots `0 + 14`) |
| `96..143` | `48 B` | URL-encoded `localChatID` / `chatID` |
| `160..207` | `48 B` | Message body (`1..48 B` reply, `0..48 B` optional `messageText` in `/v1/chats/start`) |
| `208..255` | `48 B` | Dynamic HTTP `Host:` value (`beeper_pub`, Vault slot `6`) |
| `256..303` | `48 B` | `accountID` for `POST /v1/chats/start` |
| `304..351` | `48 B` | Recipient (`phoneNumber` / `email` / `username`) for `POST /v1/chats/start` |

Always wipe `g_net_rx_buf[0..352]` after `build_*`/`raw_*`, and call `silo_beeper_http_zeroize_tx(...)` immediately after transmitting (or encrypting into TLS 1.3 record).

### Extended JSON String Key Tags (`0..15`)

- `0="id"`, `1="title"`, `2="network"`, `3="accountID"`, `4="text"`, `5="body"`, `6="lastActivity"`, `7="localChatID"`, `8="senderName"`, `9="timestamp"`
- **NEW v3**: `10="service"`, `11="fullName"`, `12="displayName"`, `13="username"`, `14="type"`, `15="chatID"`
- UInt/Bool tags (unchanged): `0="unreadCount"`, `1="unreadMentionsCount"`, `2="isSender"` (`true`→`1`, `false`→`0`).

---

## 3. `el2_beeper_slot_meta` / `el2_beeper_slot_char` Extension (0 New Externs)

Add Screen 2 account state and input buffers in `pixel_main.c`:

```c
typedef struct {
    uint8_t present, network, acct_id_len, label_len;
    char    account_id[48];
    char    label[24];
} beeper_acct_t;

static beeper_acct_t g_beeper_accts[6];
static uint32_t      g_beeper_acct_sel   = 0u;
static uint32_t      g_beeper_new_focus  = 0u; /* 0=recipient, 1=first message */
static char          g_beeper_new_recip[49];
static uint32_t      g_beeper_new_recip_len = 0u;
static char          g_beeper_new_msg[49];
static uint32_t      g_beeper_new_msg_len   = 0u;
```

- `el2_beeper_slot_meta(slot)`:
  - `0..5`: Inbox thread `0..5` (unchanged)
  - `8..13`: Thread message `0..5` (unchanged)
  - **`16..21`**: Account `slot - 16`: `(1ULL << 40) | (uint64_t)(a->network & 0xFFu)` if `a->present`, else `0`.
- `el2_beeper_slot_char(slot, field, idx)`:
  - `field == 0`: Inbox title (`idx < 24`)
  - `field == 1`: Inbox preview (`idx < 80`)
  - `field == 2`: Thread message sender (`idx < 24`)
  - `field == 3`: Thread message text (`idx < 96`)
  - **`field == 4`**: Account `slot` (`0..5`) display label (`idx < 24`)
  - **`field == 5`**: New-chat recipient buffer (`slot == 0, idx < 48`)
  - **`field == 6`**: New-chat first-message buffer (`slot == 0, idx < 48`)

---

## 4. `@integrator` Wiring Spec

### A. Transport Selection (LAN-First with Seamless Public HTTPS Cloudflare Tunnel Failover)

1. Try LAN direct TCP (`Vault slot 1` `beeper_host`, `build_get_chats` / `build_get_accounts` / `build_get_messages` / `build_post_msg` / `build_post_start_chat`) when Wi-Fi is up and slot `1` is populated.
2. If LAN is absent/unreachable (e.g. away on LTE or Wi-Fi off-LAN) AND **Vault slot `6` (`beeper_pub`) + Vault slot `7` (`beeper_pin`, 32 B)** are populated:
   - Parse `host` and `port` (default `443`) from slot `6`.
   - Resolve `host` -> IPv4 via `silo_wifinet_build_dns_query_rx` (`SiloWifiNet.lean`, staging ASCII hostname in `g_net_rx_buf[0..hostLen-1]`; on LTE `rmnet`, transmit raw IPv4 starting at `tx_buf[14]`).
   - Open TCP to `ip:port` and perform `SiloTls13` handshake with SNI=`host`, `pinMode=0` (leaf SPKI SHA-256), and 32 B pin from slot `7`.
   - Build request with `silo_beeper_http_raw_*` (staging `host[:port]` in `g_net_rx_buf[208..255]`, `token` in `[0..95]`, etc.), encrypt `g_net_tx_buf[0..httpLen-1]` inside TLS 1.3 application record(s), wipe `g_net_rx_buf` + `g_net_tx_buf` immediately, decrypt response into `g_beeper_http_acc` (128 KiB Arena), and parse with the exact same `parse_status` / `find_json_*_depth` / `parse_accounts` parsers!
   - **NEVER** skip TLS pin verification; **NEVER** log tokens, Vault PINs, or message bodies.

### B. `active_app == 1u` Three-Screen UI & Touch Routing

- **Redraw**:
  - `g_beeper_view == 0u`: `silo_beeper_draw_inbox_v2(uif, g_beeper_sel_slot, g_beeper_pressed, g_beeper_total_unread)`
  - `g_beeper_view == 1u`: `silo_beeper_draw_thread_v2(...)` (unchanged + QWERTY when `kbd_open`)
  - `g_beeper_view == 2u`: `silo_beeper_draw_new_chat_v3(g_beeper_acct_sel, g_beeper_new_focus, uif, g_beeper_pressed, kbd_open, g_beeper_new_recip_len, g_beeper_new_msg_len)` (when `kbd_open`, draw QWERTY at `y=1860..2716` and active bar at `y=1732..1844`)
- **Touch** (`silo_beeper_v2_hit_test(g_beeper_view, kbd_open, tx, ty)`):
  - `view == 0`: `0..5` open thread, `6` (`SYNC`) sync chats, **`7` (`+ NEW`)** → set `g_beeper_view = 2u; kbd_open = 0u;`, fetch `GET /v1/accounts` (populate `g_beeper_accts[0..5]`), redraw.
  - `view == 1`: unchanged (`0=<BACK`, `1=REFRESH`, `2=COMPOSE`, `3=SEND`).
  - `view == 2`:
    - `0` (`< BACK`): `kbd_open = 0u; g_beeper_view = 0u;`.
    - `1` (`START`) or `10` (`START CHAT`, when `kbd_open == 0`): if `g_beeper_accts[g_beeper_acct_sel].present && g_beeper_new_recip_len > 0u`, call `POST /v1/chats/start` (read returned `"id"` tag `0` or `"chatID"` tag `15`), refresh chats (`sync`), open the new thread in `view == 1`, and wipe `g_beeper_new_recip`/`g_beeper_new_msg`!
    - `2..7` (account pill `i = btn - 2`): if `g_beeper_accts[i].present`, set `g_beeper_acct_sel = i`.
    - `8` (recipient input): `g_beeper_new_focus = 0u; kbd_open = 1u; prev_key = 0xFFu;`.
    - `9` (first-message input): `g_beeper_new_focus = 1u; kbd_open = 1u; prev_key = 0xFFu;`.
    - Note: buttons `0..9` all end at `y <= 1320 < 1732`, so switching accounts/fields or tapping `< BACK` / `START` works live while QWERTY is open!

### C. Provisioning Commands (`beeper_direct_setup.py`)

```bash
# Offline self-test (12/12, includes live TLS loopback cross-check vs openssl):
python3 drivers/beeper/beeper_direct_setup.py --self-test

# LAN setup (100% backward-compatible):
python3 drivers/beeper/beeper_direct_setup.py --oauth --host <MAC_LAN_IP> --port 23373 --pin <VAULT_PIN> --no-proxy

# Named Cloudflare Tunnel setup instructions + pin sealing into Vault slots 6 & 7:
python3 drivers/beeper/beeper_direct_setup.py --cloudflared --public-host <beeper.your-domain.tld>
python3 drivers/beeper/beeper_direct_setup.py --public-host <beeper.your-domain.tld> --fetch-pin --pin <VAULT_PIN> --no-sync

# Quick Tunnel fallback (starts cloudflared, parses *.trycloudflare.com, fetches SPKI pin, seals slots 6 & 7):
python3 drivers/beeper/beeper_direct_setup.py --cloudflared --port 23373 --pin <VAULT_PIN> --no-sync

# Revert to LAN-only (deletes Vault slots 6 & 7):
python3 drivers/beeper/beeper_direct_setup.py --clear-public --pin <VAULT_PIN> --no-sync
```

---

## 5. Offline Verification Log (`/tmp/silo_beeper_v3/`)

- **Lean → C (`lean4-stack-v4`)**: 0 errors; all kernel `decide` theorems passed (incl. `beeper_http_v3_accounts_start_and_bounds_exact`, updated `beeper_http_json_sample_layout_exact`, `v2_inbox_*` `Fin 8`, `v3_newchat_*` `Fin 11`, `v3_newchat_kbd_clearance_exact`).
- **AArch64 Freestanding Link (`clang -Os` + `build/ld.lld -pie -nostdlib --no-dynamic-linker --gc-sections`)**:
  - `SiloBeeperHttp.elf`: **28,480 B**, **20/20** exports, **0 undefined**, **0 forbidden runtime/mul/div/heap syms**.
  - `SiloBeeper.elf`: **66,192 B**, **24/24** exports, **0 undefined**, **0 forbidden runtime/mul/div/heap syms**.
- **Host `.dylib` Functional Tests (`-Wl,-dead_strip -Wl,-exported_symbols_list`)**: **5/5 PASS**
  - `[PASS 1]` `GET /v1/accounts` LAN frame (`271 B` / worst `277 B`, IPv4+TCP csum `0`, `97 B` rejected).
  - `[PASS 2]` `POST /v1/chats/start` LAN frames (`phoneNumber` / `email` / `username`, optional `messageText`, worst-case `673 B <= 1024 B`, `json.loads` valid, IPv4+TCP csum `0`, bounds rejected).
  - `[PASS 3]` All 5 `silo_beeper_http_raw_*` dynamic-`Host` HTTP/1.0 builders + `zeroize_tx` clean.
  - `[PASS 4]` `silo_beeper_http_parse_accounts` (raw array + `{"items":[...]}`, key-order independent, field priority `network > service > type` & `fullName > displayName > username`, empty-string guard, JSON unescape, `local-*` badge inference, clamp to `6`).
  - `[PASS 5]` `drawInboxV2` (`+ NEW`) + `drawNewChatV3` (`kbd=0/1`, `foc=0/1`, empty/phone/email/user/48-char msg): **0 OOB rects/glyphs, 0 keyboard overlaps** + stride-4 full `1344×2992` hit-test sweep **100% exact**.
- **`python3 drivers/beeper/beeper_direct_setup.py --self-test`**: **12/12 PASS** (incl. public FQDN validation, ASN.1 DER SPKI extractor, `SVL1` slots `6`/`7` framing, live TLS loopback cross-checked against `openssl` SPKI & leaf DER SHA-256, `cloudflared` URL parser, hex pin validation).
