/* Freestanding EL1 MirageOS Network Stack
 * Owns ARP / UDP / TCP / DNS / TLS 1.3 / Beeper / SIP inside Stage-2 EL1 isolation.
 */
#include <stdint.h>
#include <stddef.h>
#include "el1_net_stack.h"

void * memcpy(void * dst, const void * src, size_t n);
void * memset(void * dst, int c, size_t n);

/* Compiled LeanNative SiloPhone.Unikernel builders */
extern lean_object * ln_uk_mk_msg(lean_object * sender, lean_object * body, uint8_t outgoing);
extern lean_object * ln_uk_mk_thread(lean_object * id, lean_object * name, uint32_t unread, lean_object * messages);
extern lean_object * ln_uk_apply_beeper(lean_object * m, lean_object * syncStatus, uint32_t unreadTotal, lean_object * threads);

/* Compiled Lean drivers (wifi/SiloWifiNet, net/SiloTls13, beeper, phone) */
extern lean_object * initialize_drivers_wifi_SiloWifiNet(uint8_t builtin);
extern lean_object * initialize_drivers_net_SiloTls13(uint8_t builtin);
extern lean_object * initialize_drivers_beeper_SiloBeeperHttp(uint8_t builtin);
extern lean_object * initialize_drivers_beeper_SiloBeeper(uint8_t builtin);
extern lean_object * initialize_drivers_phone_SiloSipPhone(uint8_t builtin);

extern uint64_t silo_wifinet_build_arp_req(uint32_t smhi, uint32_t smlo, uint32_t srcIp, uint32_t dstIp);
extern uint64_t silo_wifinet_build_arp_reply(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp);
extern uint64_t silo_wifinet_parse_arp(uint32_t rxLen, uint32_t expectedIp);
extern uint64_t silo_wifinet_build_dns_query_rx(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dnsIp, uint32_t txId, uint32_t hostLen);
extern uint64_t silo_wifinet_parse_dns_reply(uint32_t ethLen, uint32_t expectedTxId);
extern uint64_t silo_wifinet_build_tcp_syn(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t srcPort, uint32_t dstPort, uint32_t iss);
extern uint64_t silo_wifinet_build_tcp_ack(uint32_t isFin, uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t srcPort, uint32_t dstPort, uint32_t seqNum, uint32_t ackNum);
extern uint64_t silo_wifinet_parse_tcp_seg(uint32_t ethLen, uint32_t expectedSrcIp, uint32_t expectedSrcPort, uint32_t expectedDstPort);

extern uint64_t silo_tls13_init(uint32_t pinMode);
extern uint64_t silo_tls13_set_pin_rx(void);
extern uint64_t silo_tls13_build_client_hello_rx(uint32_t sniLen);
extern uint64_t silo_tls13_feed_rx(uint32_t chunkLen);
extern uint64_t silo_tls13_read_tx_chunk(uint32_t off, uint32_t maxLen);
extern uint64_t silo_tls13_read_pt_chunk(uint32_t maxLen);
extern uint64_t silo_tls13_encrypt_appdata_rx(uint32_t ptLen);
extern uint64_t silo_tls13_wipe(void);
extern uint64_t silo_tls13_last_error(void);

extern uint64_t silo_beeper_http_build_get_chats(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t sport, uint32_t seq, uint32_t ack, uint32_t tokLen);
extern uint64_t silo_beeper_http_build_get_messages(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t sport, uint32_t seq, uint32_t ack, uint32_t tokLen, uint32_t cidLen);
extern uint64_t silo_beeper_http_build_post_msg(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t sport, uint32_t seq, uint32_t ack, uint32_t tokLen, uint32_t cidLen, uint32_t msgLen);
extern lean_obj_res silo_beeper_http_zeroize_tx(uint32_t startOff, uint32_t len);
extern uint32_t silo_beeper_http_parse_status(uint32_t bufLen);
extern uint32_t silo_beeper_http_classify_status(uint32_t status);
extern uint32_t silo_beeper_http_scan_depth(uint32_t bufLen, uint32_t startOff, uint32_t endOff, uint32_t initState);
extern uint64_t silo_beeper_http_find_json_str_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);
extern uint64_t silo_beeper_http_find_json_uint_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);
extern uint32_t silo_beeper_http_raw_get_chats(uint32_t tokLen, uint32_t hostLen);
extern uint32_t silo_beeper_http_raw_get_messages(uint32_t tokLen, uint32_t cidLen, uint32_t hostLen);
extern uint32_t silo_beeper_http_raw_post_msg(uint32_t tokLen, uint32_t cidLen, uint32_t msgLen, uint32_t hostLen);

extern uint64_t silo_beeper_validate_frame(uint32_t frameLen);
extern uint64_t silo_beeper_encode_text_reply(uint32_t slot, uint32_t textLen, uint32_t seq);
extern uint64_t silo_beeper_build_udp_sbp1(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t sbpLen);
extern uint64_t silo_beeper_unwrap_udp_sbp1(uint32_t ethLen);

extern uint64_t silo_sip_build_invite_port(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_invite_auth(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t callId, uint32_t cseq, uint64_t lens64);
extern uint64_t silo_sip_build_ack_or_bye_port(uint32_t isBye, uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_register(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t callId, uint32_t cseq, uint32_t expires, uint64_t lens64);
extern uint64_t silo_sip_build_incoming_reply(uint32_t code, uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t toTag16);
extern uint64_t silo_sip_build_incoming_bye(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t toTag16, uint32_t cseq32);
extern uint64_t silo_sip_parse_response(uint32_t ethLen, uint32_t expectedCallId);
extern uint64_t silo_sip_parse_auth_challenge(uint32_t ethLen);
extern uint64_t silo_sip_parse_incoming(uint32_t ethLen);
extern uint64_t silo_sip_build_rtp_pcmu(uint32_t smhi, uint32_t smlo, uint32_t dmhi, uint32_t dmlo, uint32_t srcIp, uint32_t dstIp, uint32_t dstPort, uint32_t seq, uint32_t ts, uint32_t ssrc, uint32_t toneCode);
extern uint64_t silo_sip_parse_rtp_pcmu(uint32_t ethLen, uint32_t expectedDstPort);
extern uint32_t silo_sip_md5(uint32_t inLen);

/* ============================================================================
 * EL1-Local Buffer Callbacks for Pure-Lean Network Drivers (ZERO MMIO)
 * ============================================================================ */

static uint8_t g_el1_net_rx_buf[1600];
static uint8_t g_el1_net_tx_buf[1600];
static uint8_t g_el1_beeper_rx_buf[64];
static uint8_t g_el1_tls_arena[65536];
static uint8_t g_el1_http_acc[65536];

#define EL1_TLS_ARENA_BASE  0x84E40000ULL
#define EL1_TLS_ARENA_SIZE  0x00010000ULL

uint32_t el2_net_rx_read8(uint32_t idx) {
    return (idx < 1600u) ? (uint32_t)g_el1_net_rx_buf[idx] : 0u;
}
uint32_t el2_net_tx_read8(uint32_t idx) {
    return (idx < 1600u) ? (uint32_t)g_el1_net_tx_buf[idx] : 0u;
}
lean_obj_res el2_net_tx_write8(uint32_t idx, uint32_t val) {
    if (idx < 1600u) g_el1_net_tx_buf[idx] = (uint8_t)(val & 0xFFu);
    return lean_box(0);
}
uint32_t el2_beeper_rx_read8(uint32_t idx) {
    return (idx < 64u) ? (uint32_t)g_el1_beeper_rx_buf[idx] : 0u;
}
uint32_t el2_hw_read32(uint64_t addr) {
    if (addr >= EL1_TLS_ARENA_BASE && addr + 4ULL <= EL1_TLS_ARENA_BASE + EL1_TLS_ARENA_SIZE) {
        size_t off = (size_t)(addr - EL1_TLS_ARENA_BASE) & ~3u;
        uint32_t v = 0u;
        memcpy(&v, g_el1_tls_arena + off, 4u);
        return v;
    }
    return 0u;
}
lean_obj_res el2_hw_write32(uint64_t addr, uint32_t val) {
    if (addr >= EL1_TLS_ARENA_BASE && addr + 4ULL <= EL1_TLS_ARENA_BASE + EL1_TLS_ARENA_SIZE) {
        size_t off = (size_t)(addr - EL1_TLS_ARENA_BASE) & ~3u;
        memcpy(g_el1_tls_arena + off, &val, 4u);
    }
    return lean_box(0);
}

static uint64_t el1_hvc4(uint64_t op, uint64_t a0, uint64_t a1, uint64_t a2) {
    register uint64_t x0 __asm__("x0") = op;
    register uint64_t x1 __asm__("x1") = a0;
    register uint64_t x2 __asm__("x2") = a1;
    register uint64_t x3 __asm__("x3") = a2;
    __asm__ __volatile__("hvc #0" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3) : "memory");
    return x0;
}

static void el1_zero_vol(volatile uint8_t * p, size_t n) {
    for (size_t i = 0u; i < n; i++) p[i] = 0u;
}

static uint64_t el1_cntpct(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(v));
    return v;
}

static uint64_t el1_cntfrq(void) {
    uint64_t f = 0ULL;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(f));
    return f ? f : 24576000ULL;
}

static void el1_busy_wait_ms(uint32_t ms) {
    uint64_t frq = el1_cntfrq();
    uint64_t target = el1_cntpct() + ((uint64_t)ms * frq) / 1000ULL;
    while (el1_cntpct() < target) {
        __asm__ __volatile__("" ::: "memory");
    }
}

/* ============================================================================
 * EL1 Private Network, Beeper, & SIP State (Isolated from EL2)
 * ============================================================================ */

struct el1_b_msg {
    uint8_t present;
    uint8_t outgoing;
    char    sender[24];
    char    text[96];
};

struct el1_b_slot {
    uint8_t present;
    uint8_t unread;
    char    id[49];
    char    sender[24];
    char    preview[80];
};

static struct el1_b_slot g_b_slots[6];
static struct el1_b_msg  g_b_msgs[6];
static uint32_t         g_b_active_slot = 0u;
static uint32_t         g_b_unread_total = 0u;
static char             g_b_sync_status[48];
static char             g_net_status[48];
static uint32_t         g_net_gen = 1u;

static uint32_t         g_b_proxy_ip = 0u;
static uint32_t         g_b_direct_ip = 0u, g_b_direct_port = 0u;
static char             g_b_pub_host[49];
static uint32_t         g_b_pub_hlen = 0u, g_b_pub_port = 443u;
static uint8_t          g_b_pin[32];
static uint32_t         g_b_pin_ok = 0u;
static uint32_t         g_b_tx_seq = 1u;
static uint32_t         g_tcp_ephem = 0u;
static uint16_t         g_dns_txid = 1u;
static uint32_t         g_gw_mhi = 0u, g_gw_mlo = 0u;

/* SIP / RTP call state in EL1 */
static uint32_t         g_sip_server_ip = 0u, g_sip_server_port = 5060u;
static uint32_t         g_sip_server_mhi = 0u, g_sip_server_mlo = 0u;
static char             g_sip_user[32], g_sip_dom[48], g_sip_pass[48];
static uint32_t         g_sip_ulen = 0u, g_sip_dlen = 0u, g_sip_plen = 0u;
static uint32_t         g_sip_reg_ok = 0u;
static uint32_t         g_call_state = 0u; /* 0=idle, 1=dialing, 2=ringing, 3=inCall, 5=incoming */
static uint32_t         g_call_elapsed = 0u, g_call_rtp_pkts = 0u, g_call_vu = 0u, g_call_flags = 0u;
static uint32_t         g_call_id = 100u, g_call_cseq = 1u, g_call_rtp_port = 0u;
static uint16_t         g_rtp_seq = 1u;
static uint32_t         g_rtp_ts = 0u, g_rtp_ssrc = 0x511010A0u;
static uint64_t         g_call_since_cnt = 0ULL, g_call_sec_cnt = 0ULL, g_call_rtp_cnt = 0ULL;
static char             g_call_dial[20];
static uint32_t         g_call_dial_len = 0u;
static char             g_inc_caller[32];
static uint32_t         g_sip_inc_active = 0u, g_sip_inc_ip = 0u, g_sip_inc_port = 0u, g_sip_inc_mhi = 0u, g_sip_inc_mlo = 0u, g_sip_inc_tag = 0u;
static uint8_t          g_sip_inc_ctx[400];
static uint32_t         g_dtmf_tone = 0u;
static uint64_t         g_dtmf_until = 0ULL;

static void copy_str_lim(char * dst, uint32_t cap, const char * src) {
    uint32_t i = 0u;
    if (cap == 0u) return;
    while (src && src[i] != '\0' && i + 1u < cap) {
        uint8_t c = (uint8_t)src[i];
        dst[i] = (c >= 0x20u && c <= 0x7Eu) ? (char)c : ' ';
        i++;
    }
    dst[i] = '\0';
}

/* Fetch a single scoped secret via `LN_UK_HVC_KEYCHAIN_GET` (`0x0103`), immediately zeroing SHM */
static uint32_t kc_read_slot(uintptr_t sh_base, uint32_t slot, uint8_t * out, uint32_t cap) {
    struct ln_uk_ctrl * c = ln_uk_get_ctrl(sh_base);
    c->keychain_slot = slot;
    c->keychain_len = 0u;
    ln_uk_dmb();
    uint64_t r = el1_hvc4(LN_UK_HVC_KEYCHAIN_GET, (uint64_t)slot, 0x4B435244ULL, 0ULL);
    if (r == 0xFFFFFFFFFFFFFFFFULL) {
        el1_zero_vol(c->keychain_buf, sizeof(c->keychain_buf));
        return 0u;
    }
    ln_uk_dmb();
    uint32_t len = (uint32_t)r;
    if (len > 96u) len = 96u;
    uint32_t take = (len > cap) ? cap : len;
    for (uint32_t i = 0u; i < take; i++) out[i] = c->keychain_buf[i];
    el1_zero_vol(c->keychain_buf, sizeof(c->keychain_buf));
    c->keychain_len = 0u;
    ln_uk_dmb();
    return take;
}

static uint32_t kc_read_beeper_token(uintptr_t sh_base, uint8_t out[96]) {
    uint32_t n0 = kc_read_slot(sh_base, LN_UK_KC_BEEPER_TOK0, out, 48u);
    if (n0 == 48u) {
        uint32_t n1 = kc_read_slot(sh_base, LN_UK_KC_BEEPER_TOK1, out + 48u, 48u);
        return 48u + n1;
    }
    return n0;
}

static int parse_ipv4_port(const uint8_t * s, uint32_t len, uint32_t def_port,
                           uint32_t * ip_out, uint32_t * port_out) {
    if (!s || len == 0u || len > 48u) return 0;
    uint32_t oct[4] = {0, 0, 0, 0};
    uint32_t oi = 0u, cur = 0u, digs = 0u, i = 0u;
    while (i < len) {
        uint8_t c = s[i];
        if (c >= '0' && c <= '9') {
            cur = cur * 10u + (uint32_t)(c - '0');
            if (cur > 255u) return 0;
            digs++;
        } else if (c == '.' && oi < 3u && digs > 0u) {
            oct[oi++] = cur; cur = 0u; digs = 0u;
        } else if (c == ':' && oi == 3u && digs > 0u) {
            oct[oi] = cur; i++; break;
        } else {
            return 0;
        }
        i++;
    }
    if (oi != 3u || digs == 0u) return 0;
    if (i == len) oct[3] = cur;
    uint32_t port = def_port;
    if (i < len) {
        uint32_t p = 0u, pd = 0u;
        while (i < len && s[i] >= '0' && s[i] <= '9') {
            p = p * 10u + (uint32_t)(s[i] - '0');
            if (p > 65535u) return 0;
            pd++; i++;
        }
        if (pd == 0u || i != len || p == 0u) return 0;
        port = p;
    }
    *ip_out = (oct[0] << 24) | (oct[1] << 16) | (oct[2] << 8) | oct[3];
    if (port_out) *port_out = port;
    return 1;
}

static int parse_host_port(const uint8_t * s, uint32_t len, uint32_t def_port,
                           char * host, uint32_t host_cap, uint32_t * hlen_out, uint32_t * port_out) {
    if (!s || len == 0u || len >= host_cap) return 0;
    uint32_t colon = len;
    for (uint32_t i = 0u; i < len; i++) {
        uint8_t c = s[i];
        if (c == ':') { if (colon != len) return 0; colon = i; }
    }
    if (colon == 0u) return 0;
    uint32_t port = def_port;
    if (colon + 1u < len) {
        uint32_t p = 0u;
        for (uint32_t i = colon + 1u; i < len; i++) {
            if (s[i] < '0' || s[i] > '9') return 0;
            p = p * 10u + (uint32_t)(s[i] - '0');
        }
        if (p == 0u || p > 65535u) return 0;
        port = p;
    }
    for (uint32_t i = 0u; i < colon; i++) host[i] = (char)s[i];
    host[colon] = '\0';
    *hlen_out = colon;
    *port_out = port;
    return 1;
}

static void l2_tx_send(uintptr_t sh_base, const uint8_t * frame, uint16_t len) {
    struct ln_uk_l2_ring * tx = ln_uk_get_l2_tx(sh_base);
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(sh_base);
    if (ln_uk_l2_push(tx, frame, len) == 0) {
        ctrl->el1_l2_tx_cnt++;
        if (ctrl->cpu_mode == LN_UK_CPU_STANDARD) {
            (void)el1_hvc4(LN_UK_HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
        }
    }
}

static void l2_get_my_mac(const struct ln_uk_ctrl * ctrl, uint32_t * smhi, uint32_t * smlo) {
    *smhi = ((uint32_t)ctrl->net_mac[0] << 8) | (uint32_t)ctrl->net_mac[1];
    *smlo = ((uint32_t)ctrl->net_mac[2] << 24) | ((uint32_t)ctrl->net_mac[3] << 16) |
            ((uint32_t)ctrl->net_mac[4] << 8) | (uint32_t)ctrl->net_mac[5];
}

static void handle_arp_packet(uintptr_t sh_base, const struct ln_uk_ctrl * ctrl, const uint8_t * eth, uint32_t rlen) {
    if (rlen < 42u || rlen > 512u || eth[12] != 0x08u || eth[13] != 0x06u) return;
    if (ctrl->net_ip_be == 0u) return;
    for (uint32_t i = 0u; i < rlen; i++) g_el1_net_rx_buf[i] = eth[i];
    uint64_t arq = silo_wifinet_parse_arp(rlen, ctrl->net_ip_be);
    if (((arq >> 60) & 0xFu) == 1u) {
        uint32_t phi = (uint32_t)((arq >> 32) & 0xFFFFULL);
        uint32_t plo = (uint32_t)(arq & 0xFFFFFFFFULL);
        uint32_t pip = ((uint32_t)eth[28] << 24) | ((uint32_t)eth[29] << 16) |
                       ((uint32_t)eth[30] << 8)  | (uint32_t)eth[31];
        uint32_t smhi = 0u, smlo = 0u;
        l2_get_my_mac(ctrl, &smhi, &smlo);
        if (silo_wifinet_build_arp_reply(smhi, smlo, phi, plo, ctrl->net_ip_be, pip) == 42ULL) {
            l2_tx_send(sh_base, g_el1_net_tx_buf, 42u);
        }
    }
}

static int l2_resolve_mac(uintptr_t sh_base, uint32_t dst_ip, uint32_t * mhi_out, uint32_t * mlo_out) {
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(sh_base);
    if (!ctrl->net_link_up || ctrl->net_ip_be == 0u) return 0;
    if ((dst_ip & ctrl->net_mask_be) != (ctrl->net_ip_be & ctrl->net_mask_be)) {
        if ((g_gw_mhi | g_gw_mlo) != 0u) { *mhi_out = g_gw_mhi; *mlo_out = g_gw_mlo; return 1; }
        dst_ip = ctrl->net_gw_be;
        if (dst_ip == 0u) return 0;
    }
    uint32_t smhi = 0u, smlo = 0u;
    l2_get_my_mac(ctrl, &smhi, &smlo);
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(sh_base);
    uint8_t eth[LN_UK_L2_MAX_FRAME];
    for (int att = 0; att < 3; att++) {
        if (silo_wifinet_build_arp_req(smhi, smlo, ctrl->net_ip_be, dst_ip) == 42ULL) {
            l2_tx_send(sh_base, g_el1_net_tx_buf, 42u);
        }
        for (int w = 0; w < 60; w++) {
            uint16_t rlen = 0u;
            while (ln_uk_l2_pop(rx, eth, LN_UK_L2_MAX_FRAME, &rlen)) {
                ctrl->el1_l2_rx_cnt++;
                if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
                    for (uint32_t i = 0u; i < rlen; i++) g_el1_net_rx_buf[i] = eth[i];
                    uint64_t ar = silo_wifinet_parse_arp(rlen, dst_ip);
                    if (((ar >> 60) & 0xFu) == 2u) {
                        uint32_t hi = (uint32_t)((ar >> 32) & 0xFFFFULL);
                        uint32_t lo = (uint32_t)(ar & 0xFFFFFFFFULL);
                        if (dst_ip == ctrl->net_gw_be) { g_gw_mhi = hi; g_gw_mlo = lo; }
                        *mhi_out = hi; *mlo_out = lo;
                        return 1;
                    }
                    handle_arp_packet(sh_base, ctrl, eth, rlen);
                }
            }
            if (ctrl->cpu_mode == LN_UK_CPU_STANDARD) (void)el1_hvc4(LN_UK_HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
            el1_busy_wait_ms(5u);
        }
    }
    return 0;
}

static int l2_dns_resolve(uintptr_t sh_base, const char * host, uint32_t hlen, uint32_t * ip_out) {
    uint32_t nip = 0u, np = 0u;
    if (parse_ipv4_port((const uint8_t *)host, hlen, 0u, &nip, &np) && nip != 0u) {
        *ip_out = nip; return 1;
    }
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(sh_base);
    uint32_t dns_ip = ctrl->net_dns_be ? ctrl->net_dns_be : 0x01010101u;
    uint32_t dmhi = 0u, dmlo = 0u;
    if (!l2_resolve_mac(sh_base, dns_ip, &dmhi, &dmlo)) return 0;
    uint32_t smhi = 0u, smlo = 0u;
    l2_get_my_mac(ctrl, &smhi, &smlo);
    g_dns_txid = (uint16_t)(g_dns_txid + 1u);
    for (uint32_t i = 0u; i < hlen && i < 253u; i++) g_el1_net_rx_buf[i] = (uint8_t)host[i];
    uint64_t qlen = silo_wifinet_build_dns_query_rx(smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dns_ip, g_dns_txid, hlen);
    if (qlen < 61ULL || qlen > 512ULL) return 0;
    l2_tx_send(sh_base, g_el1_net_tx_buf, (uint16_t)qlen);
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(sh_base);
    uint8_t eth[LN_UK_L2_MAX_FRAME];
    for (int w = 0; w < 200; w++) {
        uint16_t rlen = 0u;
        while (ln_uk_l2_pop(rx, eth, LN_UK_L2_MAX_FRAME, &rlen)) {
            ctrl->el1_l2_rx_cnt++;
            if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
                handle_arp_packet(sh_base, ctrl, eth, rlen);
                continue;
            }
            if (rlen >= 50u) {
                for (uint32_t i = 0u; i < rlen && i < 1536u; i++) g_el1_net_rx_buf[i] = eth[i];
                uint64_t dr = silo_wifinet_parse_dns_reply(rlen, g_dns_txid);
                if ((dr >> 32) != 0ULL) {
                    uint32_t rip = (uint32_t)(dr & 0xFFFFFFFFULL);
                    if (rip != 0u) { *ip_out = rip; return 1; }
                }
            }
        }
        if (ctrl->cpu_mode == LN_UK_CPU_STANDARD) (void)el1_hvc4(LN_UK_HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
        el1_busy_wait_ms(8u);
    }
    return 0;
}

static uint16_t inet_csum_fold(uint32_t sum) {
    while (sum >> 16) sum = (sum & 0xFFFFu) + (sum >> 16);
    return (uint16_t)(~sum & 0xFFFFu);
}

static int l2_tcp_send_data(uintptr_t sh_base, uint32_t smhi, uint32_t smlo,
                            uint32_t dmhi, uint32_t dmlo, uint32_t src_ip, uint32_t dst_ip,
                            uint32_t sport, uint32_t dport, uint32_t cseq, uint32_t sseq,
                            const uint8_t * pay, uint32_t pay_len) {
    uint32_t off = 0u;
    while (off < pay_len) {
        uint32_t chunk = pay_len - off;
        if (chunk > 1400u) chunk = 1400u;
        uint8_t frm[1518];
        uint32_t tot_ip = 40u + chunk;
        frm[0] = (uint8_t)(dmhi >> 8); frm[1] = (uint8_t)dmhi;
        frm[2] = (uint8_t)(dmlo >> 24); frm[3] = (uint8_t)(dmlo >> 16);
        frm[4] = (uint8_t)(dmlo >> 8);  frm[5] = (uint8_t)dmlo;
        frm[6] = (uint8_t)(smhi >> 8); frm[7] = (uint8_t)smhi;
        frm[8] = (uint8_t)(smlo >> 24); frm[9] = (uint8_t)(smlo >> 16);
        frm[10] = (uint8_t)(smlo >> 8); frm[11] = (uint8_t)smlo;
        frm[12] = 0x08u; frm[13] = 0x00u;
        frm[14] = 0x45u; frm[15] = 0x00u;
        frm[16] = (uint8_t)(tot_ip >> 8); frm[17] = (uint8_t)tot_ip;
        frm[18] = (uint8_t)(cseq >> 8); frm[19] = (uint8_t)cseq;
        frm[20] = 0x40u; frm[21] = 0x00u;
        frm[22] = 64u;   frm[23] = 6u;
        frm[24] = 0u;    frm[25] = 0u;
        frm[26] = (uint8_t)(src_ip >> 24); frm[27] = (uint8_t)(src_ip >> 16);
        frm[28] = (uint8_t)(src_ip >> 8);  frm[29] = (uint8_t)src_ip;
        frm[30] = (uint8_t)(dst_ip >> 24); frm[31] = (uint8_t)(dst_ip >> 16);
        frm[32] = (uint8_t)(dst_ip >> 8);  frm[33] = (uint8_t)dst_ip;
        uint32_t ip_sum = 0u;
        for (uint32_t i = 14u; i < 34u; i += 2u) ip_sum += ((uint32_t)frm[i] << 8) | frm[i + 1u];
        uint16_t ip_cs = inet_csum_fold(ip_sum);
        frm[24] = (uint8_t)(ip_cs >> 8); frm[25] = (uint8_t)ip_cs;
        frm[34] = (uint8_t)(sport >> 8); frm[35] = (uint8_t)sport;
        frm[36] = (uint8_t)(dport >> 8); frm[37] = (uint8_t)dport;
        frm[38] = (uint8_t)(cseq >> 24); frm[39] = (uint8_t)(cseq >> 16);
        frm[40] = (uint8_t)(cseq >> 8);  frm[41] = (uint8_t)cseq;
        frm[42] = (uint8_t)(sseq >> 24); frm[43] = (uint8_t)(sseq >> 16);
        frm[44] = (uint8_t)(sseq >> 8);  frm[45] = (uint8_t)sseq;
        frm[46] = 0x50u; frm[47] = 0x18u;
        frm[48] = 0xFFu; frm[49] = 0xF0u;
        frm[50] = 0u; frm[51] = 0u; frm[52] = 0u; frm[53] = 0u;
        for (uint32_t i = 0u; i < chunk; i++) frm[54u + i] = pay[off + i];
        uint32_t tcp_len = 20u + chunk;
        uint32_t ts = (src_ip >> 16) + (src_ip & 0xFFFFu) + (dst_ip >> 16) + (dst_ip & 0xFFFFu) + 6u + tcp_len;
        for (uint32_t i = 0u; i + 1u < tcp_len; i += 2u) ts += ((uint32_t)frm[34u + i] << 8) | frm[34u + i + 1u];
        if (tcp_len & 1u) ts += ((uint32_t)frm[34u + tcp_len - 1u] << 8);
        uint16_t tcp_cs = inet_csum_fold(ts);
        frm[50] = (uint8_t)(tcp_cs >> 8); frm[51] = (uint8_t)tcp_cs;
        l2_tx_send(sh_base, frm, (uint16_t)(54u + chunk));
        el1_zero_vol(frm + 54u, chunk);
        cseq += chunk;
        off += chunk;
    }
    return 1;
}

static int l2_tcp_connect(uintptr_t sh_base, uint32_t dst_ip, uint32_t dport,
                          uint32_t dmhi, uint32_t dmlo,
                          uint32_t * sport_out, uint32_t * cseq_out, uint32_t * sseq_out) {
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(sh_base);
    uint32_t smhi = 0u, smlo = 0u;
    l2_get_my_mac(ctrl, &smhi, &smlo);
    uint32_t sport = 51400u + (g_tcp_ephem++ & 0x0FFFu);
    uint32_t cseq = 0x51100001u ^ (uint32_t)el1_cntpct();
    if (silo_wifinet_build_tcp_syn(smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq) != 54ULL) return 0;
    l2_tx_send(sh_base, g_el1_net_tx_buf, 54u);
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(sh_base);
    uint8_t eth[LN_UK_L2_MAX_FRAME];
    for (int w = 0; w < 240; w++) {
        uint16_t rlen = 0u;
        while (ln_uk_l2_pop(rx, eth, LN_UK_L2_MAX_FRAME, &rlen)) {
            ctrl->el1_l2_rx_cnt++;
            if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
                handle_arp_packet(sh_base, ctrl, eth, rlen);
                continue;
            }
            if (rlen >= 54u) {
                for (uint32_t i = 0u; i < rlen && i < 1536u; i++) g_el1_net_rx_buf[i] = eth[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, dst_ip, dport, sport);
                if (seg >> 63) {
                    uint32_t flags = (uint32_t)((seg >> 52) & 0xFFu);
                    if ((flags & 0x12u) == 0x12u) {
                        uint32_t sseq = (uint32_t)(seg & 0xFFFFFFFFULL) + 1u;
                        cseq += 1u;
                        if (silo_wifinet_build_tcp_ack(0u, smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq) == 54ULL) {
                            l2_tx_send(sh_base, g_el1_net_tx_buf, 54u);
                        }
                        *sport_out = sport; *cseq_out = cseq; *sseq_out = sseq;
                        return 1;
                    }
                    if (flags & 0x04u) return 0;
                }
            }
        }
        if (ctrl->cpu_mode == LN_UK_CPU_STANDARD) (void)el1_hvc4(LN_UK_HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
        el1_busy_wait_ms(8u);
    }
    return 0;
}

static uint32_t l2_tcp_recv_all(uintptr_t sh_base, uint32_t dmhi, uint32_t dmlo,
                                uint32_t dst_ip, uint32_t dport, uint32_t sport,
                                uint32_t cseq, uint32_t sseq) {
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(sh_base);
    uint32_t smhi = 0u, smlo = 0u;
    l2_get_my_mac(ctrl, &smhi, &smlo);
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(sh_base);
    uint8_t eth[LN_UK_L2_MAX_FRAME];
    uint32_t acc = 0u;
    int idle = 0;
    for (int w = 0; w < 400 && acc < sizeof(g_el1_http_acc); w++) {
        uint16_t rlen = 0u;
        int got_any = 0;
        while (ln_uk_l2_pop(rx, eth, LN_UK_L2_MAX_FRAME, &rlen)) {
            got_any = 1;
            ctrl->el1_l2_rx_cnt++;
            if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
                handle_arp_packet(sh_base, ctrl, eth, rlen);
                continue;
            }
            if (rlen >= 54u) {
                uint32_t stage = (rlen <= 512u) ? rlen : 64u;
                for (uint32_t i = 0u; i < stage; i++) g_el1_net_rx_buf[i] = eth[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, dst_ip, dport, sport);
                if (seg >> 63) {
                    uint32_t flags = (uint32_t)((seg >> 52) & 0xFFu);
                    uint32_t plen  = (uint32_t)((seg >> 40) & 0xFFFu);
                    uint32_t poff  = (uint32_t)((seg >> 32) & 0xFFu);
                    uint32_t seq   = (uint32_t)(seg & 0xFFFFFFFFULL);
                    int in_order = (seq == sseq);
                    if (in_order && plen > 0u && poff + plen <= rlen) {
                        uint32_t take = plen;
                        if (acc + take > sizeof(g_el1_http_acc)) take = (uint32_t)sizeof(g_el1_http_acc) - acc;
                        memcpy(g_el1_http_acc + acc, eth + poff, take);
                        acc += take;
                        sseq += plen;
                        idle = 0;
                    }
                    int got_fin = (flags & 0x01u) != 0u;
                    if (in_order && got_fin) sseq += 1u;
                    if (plen > 0u || got_fin) {
                        if (silo_wifinet_build_tcp_ack((in_order && got_fin) ? 1u : 0u,
                            smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq) == 54ULL) {
                            l2_tx_send(sh_base, g_el1_net_tx_buf, 54u);
                        }
                    }
                    if ((in_order && got_fin) || (flags & 0x04u)) return acc;
                }
            }
        }
        if (!got_any) {
            if (acc > 0u && ++idle >= 80) break;
            if (ctrl->cpu_mode == LN_UK_CPU_STANDARD) (void)el1_hvc4(LN_UK_HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
            el1_busy_wait_ms(8u);
        }
    }
    return acc;
}

static uint32_t l2_tls_exchange(uintptr_t sh_base, const uint8_t * http_req, uint32_t http_len) {
    if (!g_b_pub_hlen || !g_b_pin_ok || http_len == 0u || http_len > 1400u) return 0u;
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(sh_base);
    uint32_t dst_ip = 0u;
    if (!l2_dns_resolve(sh_base, g_b_pub_host, g_b_pub_hlen, &dst_ip)) return 0u;
    uint32_t dmhi = 0u, dmlo = 0u;
    if (!l2_resolve_mac(sh_base, dst_ip, &dmhi, &dmlo)) return 0u;
    uint32_t sport = 0u, cseq = 0u, sseq = 0u;
    uint32_t dport = g_b_pub_port ? g_b_pub_port : 443u;
    if (!l2_tcp_connect(sh_base, dst_ip, dport, dmhi, dmlo, &sport, &cseq, &sseq)) return 0u;

    uint32_t smhi = 0u, smlo = 0u;
    l2_get_my_mac(ctrl, &smhi, &smlo);
    (void)silo_tls13_init(0u);
    for (uint32_t i = 0u; i < 32u; i++) g_el1_net_rx_buf[i] = g_b_pin[i];
    if (silo_tls13_set_pin_rx() == 0ULL) { (void)silo_tls13_wipe(); return 0u; }
    el1_zero_vol(g_el1_net_rx_buf, 32u);

    uint64_t mix = el1_cntpct() * 0x9E3779B97F4A7C15ULL;
    for (uint32_t i = 0u; i < 192u; i++) g_el1_net_rx_buf[i] = 0u;
    for (uint32_t i = 0u; i < g_b_pub_hlen; i++) g_el1_net_rx_buf[i] = (uint8_t)g_b_pub_host[i];
    for (uint32_t blk = 0u; blk < 4u; blk++) {
        uint64_t w = mix ^ (uint64_t)(blk + 1u);
        for (uint32_t k = 0u; k < 8u; k++) g_el1_net_rx_buf[128u + blk * 16u + k] = (uint8_t)((w >> (k * 8u)) & 0xFFu);
    }
    uint32_t ch_len = (uint32_t)silo_tls13_build_client_hello_rx(g_b_pub_hlen);
    el1_zero_vol(g_el1_net_rx_buf, 192u);
    if (ch_len == 0u) { (void)silo_tls13_wipe(); return 0u; }

    uint32_t off = 0u;
    while (off < ch_len) {
        uint32_t want = (ch_len - off > 1400u) ? 1400u : (ch_len - off);
        uint32_t got = (uint32_t)silo_tls13_read_tx_chunk(off, want);
        if (got == 0u) break;
        l2_tcp_send_data(sh_base, smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq, g_el1_net_tx_buf, got);
        (void)silo_beeper_http_zeroize_tx(0u, got);
        cseq += got;
        off += got;
    }

    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(sh_base);
    uint8_t eth[LN_UK_L2_MAX_FRAME];
    uint32_t acc = 0u;
    int sent_req = 0, closed = 0, idle = 0;
    for (int w = 0; w < 600 && !closed; w++) {
        uint16_t rlen = 0u;
        int got_any = 0;
        while (ln_uk_l2_pop(rx, eth, LN_UK_L2_MAX_FRAME, &rlen)) {
            got_any = 1;
            ctrl->el1_l2_rx_cnt++;
            if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) { handle_arp_packet(sh_base, ctrl, eth, rlen); continue; }
            if (rlen < 54u) continue;
            for (uint32_t i = 0u; i < rlen && i < 1536u; i++) g_el1_net_rx_buf[i] = eth[i];
            uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, dst_ip, dport, sport);
            if ((seg >> 63) == 0ULL) continue;
            uint32_t flags = (uint32_t)((seg >> 52) & 0xFFu);
            uint32_t plen  = (uint32_t)((seg >> 40) & 0xFFFu);
            uint32_t poff  = (uint32_t)((seg >> 32) & 0xFFu);
            uint32_t seq   = (uint32_t)(seg & 0xFFFFFFFFULL);
            int in_order = (seq == sseq);
            int got_fin = (flags & 0x01u) != 0u;
            if (in_order && plen > 0u && poff + plen <= rlen) {
                sseq += plen; idle = 0;
                if (silo_wifinet_build_tcp_ack(0u, smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq) == 54ULL) {
                    l2_tx_send(sh_base, g_el1_net_tx_buf, 54u);
                }
                uint32_t pos = 0u;
                while (pos < plen) {
                    uint32_t take = (plen - pos > 1500u) ? 1500u : (plen - pos);
                    for (uint32_t i = 0u; i < take; i++) g_el1_net_rx_buf[i] = eth[poff + pos + i];
                    uint64_t fr = silo_tls13_feed_rx(take);
                    if ((fr >> 63) == 0ULL) { closed = 1; break; }
                    uint32_t st = (uint32_t)((fr >> 56) & 0xFu);
                    uint32_t tx_pend = (uint32_t)((fr >> 32) & 0xFFFFu);
                    uint32_t pt_av = (uint32_t)((fr >> 16) & 0xFFFFu);
                    uint32_t cons = (uint32_t)(fr & 0xFFFFu);
                    uint32_t toff = 0u;
                    while (toff < tx_pend) {
                        uint32_t tw = (tx_pend - toff > 1400u) ? 1400u : (tx_pend - toff);
                        uint32_t tg = (uint32_t)silo_tls13_read_tx_chunk(toff, tw);
                        if (tg == 0u) break;
                        l2_tcp_send_data(sh_base, smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq, g_el1_net_tx_buf, tg);
                        (void)silo_beeper_http_zeroize_tx(0u, tg);
                        cseq += tg; toff += tg;
                    }
                    while (pt_av > 0u) {
                        uint32_t pw = (pt_av > 1500u) ? 1500u : pt_av;
                        uint32_t pg = (uint32_t)silo_tls13_read_pt_chunk(pw);
                        if (pg == 0u) break;
                        uint32_t cp = (acc + pg > sizeof(g_el1_http_acc)) ? ((uint32_t)sizeof(g_el1_http_acc) - acc) : pg;
                        memcpy(g_el1_http_acc + acc, g_el1_net_tx_buf, cp);
                        acc += cp;
                        (void)silo_beeper_http_zeroize_tx(0u, pg);
                        pt_av -= pg;
                    }
                    if (st == 6u && !sent_req) {
                        for (uint32_t i = 0u; i < http_len; i++) g_el1_net_rx_buf[i] = http_req[i];
                        uint32_t rsz = (uint32_t)silo_tls13_encrypt_appdata_rx(http_len);
                        el1_zero_vol(g_el1_net_rx_buf, http_len);
                        if (rsz > 0u) {
                            l2_tcp_send_data(sh_base, smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq, g_el1_net_tx_buf, rsz);
                            (void)silo_beeper_http_zeroize_tx(0u, rsz);
                            cseq += rsz; sent_req = 1;
                        } else { closed = 1; break; }
                    }
                    if (st == 7u) { closed = 1; break; }
                    if (cons == 0u) break;
                    pos += cons;
                }
            }
            if (in_order && got_fin && !closed) {
                sseq += 1u;
                if (silo_wifinet_build_tcp_ack(1u, smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, dst_ip, sport, dport, cseq, sseq) == 54ULL) {
                    l2_tx_send(sh_base, g_el1_net_tx_buf, 54u);
                }
                closed = 1;
            }
        }
        if (!got_any) {
            if (acc > 0u && ++idle >= 80) break;
            if (ctrl->cpu_mode == LN_UK_CPU_STANDARD) (void)el1_hvc4(LN_UK_HVC_NET_KICK, 0ULL, 0ULL, 0ULL);
            el1_busy_wait_ms(8u);
        }
    }
    (void)silo_tls13_wipe();
    return acc;
}

static uint32_t http_find_body_off(uint32_t acc_len) {
    for (uint32_t i = 0u; i + 3u < acc_len; i++) {
        if (g_el1_http_acc[i] == '\r' && g_el1_http_acc[i + 1u] == '\n' &&
            g_el1_http_acc[i + 2u] == '\r' && g_el1_http_acc[i + 3u] == '\n') {
            return i + 4u;
        }
    }
    return acc_len;
}

static uint32_t url_encode_cid(const uint8_t * in, uint32_t len, uint8_t * out, uint32_t cap) {
    static const char hx[] = "0123456789ABCDEF";
    uint32_t o = 0u;
    for (uint32_t i = 0u; i < len && o < cap; i++) {
        uint8_t c = in[i];
        int ok = ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
                  c == '-' || c == '_' || c == '.' || c == '~');
        if (ok) out[o++] = c;
        else if (o + 3u <= cap) { out[o++] = '%'; out[o++] = (uint8_t)hx[c >> 4]; out[o++] = (uint8_t)hx[c & 0xFu]; }
        else break;
    }
    return o;
}

static void beeper_load_vault_hosts(uintptr_t sh_base) {
    uint8_t tmp[52];
    uint32_t hn = kc_read_slot(sh_base, LN_UK_KC_BEEPER_HOST, tmp, 48u);
    if (hn > 0u) {
        uint32_t ip = 0u, pt = 23373u;
        if (parse_ipv4_port(tmp, hn, 23373u, &ip, &pt)) {
            g_b_direct_ip = ip; g_b_direct_port = pt; g_b_proxy_ip = ip;
        }
        el1_zero_vol(tmp, sizeof(tmp));
    }
    uint32_t pn = kc_read_slot(sh_base, LN_UK_KC_BEEPER_PUBHOST, tmp, 48u);
    if (pn > 0u) {
        (void)parse_host_port(tmp, pn, 443u, g_b_pub_host, sizeof(g_b_pub_host), &g_b_pub_hlen, &g_b_pub_port);
        el1_zero_vol(tmp, sizeof(tmp));
    }
    uint32_t kn = kc_read_slot(sh_base, LN_UK_KC_BEEPER_PIN, tmp, 32u);
    if (kn == 32u) {
        memcpy(g_b_pin, tmp, 32u);
        g_b_pin_ok = 1u;
    } else {
        g_b_pin_ok = 0u;
    }
    el1_zero_vol(tmp, sizeof(tmp));
}

/* ============================================================================
 * Public EL1 Network / Beeper / SIP API
 * ============================================================================ */

void el1_net_init(uintptr_t shared_base) {
    (void)shared_base;
    memset(g_el1_net_rx_buf, 0, sizeof(g_el1_net_rx_buf));
    memset(g_el1_net_tx_buf, 0, sizeof(g_el1_net_tx_buf));
    memset(g_el1_beeper_rx_buf, 0, sizeof(g_el1_beeper_rx_buf));
    memset(g_el1_tls_arena, 0, sizeof(g_el1_tls_arena));
    memset(g_b_slots, 0, sizeof(g_b_slots));
    memset(g_b_msgs, 0, sizeof(g_b_msgs));
    copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Tap Sync Beeper");
    copy_str_lim(g_net_status, sizeof(g_net_status), "EL1 MirageOS Ready");
    (void)initialize_drivers_wifi_SiloWifiNet(1u);
    (void)initialize_drivers_net_SiloTls13(1u);
    (void)initialize_drivers_beeper_SiloBeeperHttp(1u);
    (void)initialize_drivers_beeper_SiloBeeper(1u);
    (void)initialize_drivers_phone_SiloSipPhone(1u);
}

int el1_net_selftest_l2_loopback(uintptr_t shared_base) {
    /* Verify EL1 SPSC L2 RX/TX + SiloWifiNet ARP responder end-to-end */
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(shared_base);
    uint8_t saved_mac[6];
    for (int i = 0; i < 6; i++) saved_mac[i] = ctrl->net_mac[i];
    uint32_t saved_ip   = ctrl->net_ip_be;
    uint32_t saved_mode = ctrl->cpu_mode;
    uint32_t saved_txc  = ctrl->el1_l2_tx_cnt;

    /* Suppress HVC NET_KICK during local ring self-test so live kexec Wi-Fi doesn't drain tx */
    ctrl->cpu_mode = LN_UK_CPU_LOCKDOWN;
    ctrl->net_mac[0] = 0x02u; ctrl->net_mac[1] = 0x10u; ctrl->net_mac[2] = 0xAAu;
    ctrl->net_mac[3] = 0xBBu; ctrl->net_mac[4] = 0xCCu; ctrl->net_mac[5] = 0x01u;
    ctrl->net_ip_be = 0x0A000002u; /* 10.0.0.2 */

    /* Build ARP who-has 10.0.0.2 from 10.0.0.1 into RX ring */
    uint64_t rlen = silo_wifinet_build_arp_req(0x0210u, 0xAABBCC99u, 0x0A000001u, 0x0A000002u);
    int ok = 0;
    if (rlen == 42ULL) {
        struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(shared_base);
        struct ln_uk_l2_ring * tx = ln_uk_get_l2_tx(shared_base);
        (void)ln_uk_l2_push(rx, g_el1_net_tx_buf, 42u);
        uint8_t tmp[64];
        uint16_t plen = 0u;
        if (ln_uk_l2_pop(rx, tmp, sizeof(tmp), &plen) && plen == 42u) {
            handle_arp_packet(shared_base, ctrl, tmp, plen);
            if (ln_uk_l2_pop(tx, tmp, sizeof(tmp), &plen) && plen == 42u &&
                tmp[12] == 0x08u && tmp[13] == 0x06u && tmp[21] == 2u) {
                ok = 1;
            }
        }
    }
    for (int i = 0; i < 6; i++) ctrl->net_mac[i] = saved_mac[i];
    ctrl->net_ip_be     = saved_ip;
    ctrl->cpu_mode      = saved_mode;
    ctrl->el1_l2_tx_cnt = saved_txc;
    return ok;
}

static void handle_sbp1_frame(const uint8_t * sbp, uint32_t slen, int * out_dirty) {
    if (slen < 8u || slen > 64u) return;
    for (uint32_t i = 0u; i < slen; i++) g_el1_beeper_rx_buf[i] = sbp[i];
    uint64_t vr = silo_beeper_validate_frame(slen);
    if ((vr >> 63) == 0ULL) return;
    uint32_t mtype = (uint32_t)(vr & 0xFFULL);
    if (mtype == 1u) {
        uint32_t slot = (uint32_t)((vr >> 40) & 0x7ULL);
        if (slot < 6u) {
            g_b_slots[slot].present = 1u;
            g_b_slots[slot].unread = g_el1_beeper_rx_buf[10];
            copy_str_lim(g_b_slots[slot].sender, 24u, (const char *)(g_el1_beeper_rx_buf + 14u));
            copy_str_lim(g_b_slots[slot].preview, 40u, (const char *)(g_el1_beeper_rx_buf + 30u));
            copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Proxy Sync OK");
            g_net_gen++;
            if (out_dirty) *out_dirty = 1;
        }
    } else if (mtype == 2u) {
        g_b_unread_total = g_el1_beeper_rx_buf[8];
        g_net_gen++;
        if (out_dirty) *out_dirty = 1;
    }
}

void el1_net_poll_rx(uintptr_t shared_base, int * out_ui_dirty) {
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(shared_base);
    struct ln_uk_l2_ring * rx = ln_uk_get_l2_rx(shared_base);
    uint8_t eth[LN_UK_L2_MAX_FRAME];
    uint16_t rlen = 0u;
    while (ln_uk_l2_pop(rx, eth, LN_UK_L2_MAX_FRAME, &rlen)) {
        ctrl->el1_l2_rx_cnt++;
        if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
            handle_arp_packet(shared_base, ctrl, eth, rlen);
            continue;
        }
        if (rlen < 42u || eth[12] != 0x08u || eth[13] != 0x00u) continue;
        if (eth[23] == 17u) { /* UDP */
            uint16_t dport = (uint16_t)(((uint16_t)eth[36] << 8) | eth[37]);
            if (dport == 5110u && rlen >= 50u && rlen <= 512u) {
                for (uint32_t i = 0u; i < rlen; i++) g_el1_net_rx_buf[i] = eth[i];
                uint64_t r = silo_beeper_unwrap_udp_sbp1(rlen);
                if (r >> 63) {
                    uint32_t sl = (uint32_t)((r >> 32) & 0xFFFFu);
                    if (sl <= 64u) handle_sbp1_frame(g_el1_net_tx_buf, sl, out_ui_dirty);
                }
            } else if (dport == 5060u && rlen >= 60u && rlen <= 1480u) {
                for (uint32_t i = 0u; i < rlen; i++) g_el1_net_rx_buf[i] = eth[i];
                if (g_call_state == 1u || g_call_state == 2u) {
                    uint64_t pr = silo_sip_parse_response(rlen, g_call_id);
                    if (pr >> 63) {
                        uint32_t code = (uint32_t)(pr & 0xFFFFu);
                        if (code == 180u || code == 183u) { g_call_state = 2u; g_net_gen++; if (out_ui_dirty) *out_ui_dirty = 1; }
                        else if (code == 200u) { g_call_state = 3u; g_call_sec_cnt = el1_cntpct(); g_net_gen++; if (out_ui_dirty) *out_ui_dirty = 1; }
                        else if (code >= 400u) { g_call_state = 0u; g_net_gen++; if (out_ui_dirty) *out_ui_dirty = 1; }
                    }
                } else if (g_call_state == 0u) {
                    uint64_t ir = silo_sip_parse_incoming(rlen);
                    if (ir >> 63) {
                        g_call_state = 5u;
                        g_sip_inc_active = 1u;
                        g_sip_inc_ip = ((uint32_t)eth[26] << 24) | ((uint32_t)eth[27] << 16) | ((uint32_t)eth[28] << 8) | eth[29];
                        g_sip_inc_port = ((uint32_t)eth[34] << 8) | eth[35];
                        g_sip_inc_mhi = ((uint32_t)eth[6] << 8) | eth[7];
                        g_sip_inc_mlo = ((uint32_t)eth[8] << 24) | ((uint32_t)eth[9] << 16) | ((uint32_t)eth[10] << 8) | eth[11];
                        g_sip_inc_tag = (uint32_t)(ir & 0xFFFFu);
                        memcpy(g_sip_inc_ctx, g_el1_net_tx_buf, 400u);
                        copy_str_lim(g_inc_caller, sizeof(g_inc_caller), "SIP Caller");
                        g_net_gen++;
                        if (out_ui_dirty) *out_ui_dirty = 1;
                    }
                }
            } else if (g_call_state == 3u && g_call_rtp_port != 0u && dport == g_call_rtp_port && rlen >= 100u && rlen <= 512u) {
                for (uint32_t i = 0u; i < rlen; i++) g_el1_net_rx_buf[i] = eth[i];
                if (silo_sip_parse_rtp_pcmu(rlen, g_call_rtp_port) >> 63) {
                    g_call_rtp_pkts++;
                    g_call_vu = 11u;
                }
            }
        }
    }

    if (g_call_state == 3u) {
        uint64_t now = el1_cntpct(), frq = el1_cntfrq();
        uint64_t rtp_step = frq / 50ULL;
        uint32_t peer_ip   = g_sip_inc_active ? g_sip_inc_ip   : g_sip_server_ip;
        uint32_t peer_mhi  = g_sip_inc_active ? g_sip_inc_mhi  : g_sip_server_mhi;
        uint32_t peer_mlo  = g_sip_inc_active ? g_sip_inc_mlo  : g_sip_server_mlo;
        if (peer_ip != 0u && g_call_rtp_port != 0u && rtp_step > 0ULL &&
            (g_call_rtp_cnt == 0ULL || (now - g_call_rtp_cnt) >= rtp_step)) {
            g_call_rtp_cnt = now;
            uint32_t smhi = 0u, smlo = 0u;
            l2_get_my_mac(ctrl, &smhi, &smlo);
            uint32_t tone = ((g_call_flags & 1u) || g_dtmf_tone == 0u) ? 3u : g_dtmf_tone;
            uint64_t rl = silo_sip_build_rtp_pcmu(
                smhi, smlo, peer_mhi, peer_mlo, ctrl->net_ip_be, peer_ip, g_call_rtp_port,
                g_rtp_seq++, g_rtp_ts, g_rtp_ssrc, tone);
            g_rtp_ts += 160u;
            if (rl == 214ULL) l2_tx_send(shared_base, g_el1_net_tx_buf, 214u);
        }
        if (now - g_call_sec_cnt >= frq) {
            g_call_sec_cnt += frq;
            g_call_elapsed++;
            g_call_vu = (g_call_flags & 1u) ? 0u : ((g_call_elapsed & 1u) ? 12u : 9u);
            ctrl->el1_sip_state = g_call_state;
            g_net_gen++;
            if (out_ui_dirty) *out_ui_dirty = 1;
        }
        if (g_dtmf_tone != 0u && now >= g_dtmf_until) g_dtmf_tone = 0u;
    }
    ctrl->el1_sip_state = g_call_state;
    ctrl->el1_beeper_unread = g_b_unread_total;
}

static void beeper_json_copy_ascii(const uint8_t * src, uint32_t len, char * dst, uint32_t cap) {
    uint32_t o = 0u;
    if (cap == 0u) return;
    for (uint32_t i = 0u; i < len && o + 1u < cap; i++) {
        uint8_t c = src[i];
        if (c == '\\' && i + 1u < len) {
            uint8_t n = src[++i];
            if (n == 'n' || n == 'r' || n == 't') c = ' ';
            else if (n == '"' || n == '\\' || n == '/') c = n;
            else c = ' ';
        } else if (c < 0x20u || c > 0x7Eu) {
            c = ' ';
        }
        dst[o++] = (char)c;
    }
    dst[o] = '\0';
}

static void beeper_parse_chats_json(uint32_t acc_len) {
    uint32_t body_off = http_find_body_off(acc_len);
    uint32_t win_base = body_off, cur = 0u, win_state = 0u, parsed = 0u, tot_unr = 0u;
    memset(g_b_slots, 0, sizeof(g_b_slots));
    while (parsed < 6u && win_base < acc_len) {
        uint32_t win_len = acc_len - win_base;
        if (win_len > 1536u) win_len = 1536u;
        for (uint32_t i = 0u; i < win_len; i++) g_el1_net_rx_buf[i] = g_el1_http_acc[win_base + i];
        uint32_t min_d = (parsed == 0u) ? 0u : 2u;
        uint64_t r_id = silo_beeper_http_find_json_str_depth(win_len, 0u, cur, win_state, (min_d << 16) | 3u);
        if ((r_id >> 63) == 0ULL) {
            if (win_base + win_len >= acc_len) break;
            uint32_t step = (win_len > 1024u) ? 1024u : win_len;
            if (cur > step) step = cur;
            win_state = silo_beeper_http_scan_depth(win_len, cur, step, win_state);
            win_base += step; cur = 0u;
            continue;
        }
        uint32_t id_off = (uint32_t)((r_id >> 32) & 0xFFFFu);
        uint32_t id_len = (uint32_t)((r_id >> 48) & 0x7FFFu);
        uint32_t pos = (uint32_t)(r_id & 0xFFFFFFFFULL);
        char id_buf[49];
        uint32_t id_cl = (id_len > 48u) ? 48u : id_len;
        for (uint32_t i = 0u; i < id_cl; i++) id_buf[i] = (char)g_el1_net_rx_buf[id_off + i];
        id_buf[id_cl] = '\0';

        win_state = silo_beeper_http_scan_depth(win_len, cur, pos, win_state);
        if (pos > 256u && win_base + win_len < acc_len) {
            win_base += pos; cur = 0u;
            win_len = acc_len - win_base;
            if (win_len > 1536u) win_len = 1536u;
            for (uint32_t i = 0u; i < win_len; i++) g_el1_net_rx_buf[i] = g_el1_http_acc[win_base + i];
        } else {
            cur = pos;
        }
        uint64_t r_loc = silo_beeper_http_find_json_str_depth(win_len, 7u, cur, win_state, (3u << 16) | 3u);
        uint64_t r_tit = silo_beeper_http_find_json_str_depth(win_len, 1u, cur, win_state, (3u << 16) | 3u);
        uint64_t r_unr = silo_beeper_http_find_json_uint_depth(win_len, 0u, cur, win_state, (3u << 16) | 3u);
        uint64_t r_txt = silo_beeper_http_find_json_str_depth(win_len, 4u, cur, win_state, (3u << 16) | 4u);
        if ((r_txt >> 63) == 0ULL) r_txt = silo_beeper_http_find_json_str_depth(win_len, 5u, cur, win_state, (3u << 16) | 4u);

        struct el1_b_slot * s = &g_b_slots[parsed];
        s->present = 1u;
        uint32_t ucnt = (r_unr >> 63) ? (uint32_t)((r_unr >> 32) & 0x7FFFFFFFu) : 0u;
        s->unread = (ucnt > 255u) ? 255u : (uint8_t)ucnt;
        tot_unr += s->unread;
        if (r_tit >> 63) {
            beeper_json_copy_ascii(&g_el1_net_rx_buf[(r_tit >> 32) & 0xFFFFu],
                                   (uint32_t)((r_tit >> 48) & 0x7FFFu), s->sender, sizeof(s->sender));
        } else {
            copy_str_lim(s->sender, sizeof(s->sender), "Chat");
        }
        if (r_txt >> 63) {
            beeper_json_copy_ascii(&g_el1_net_rx_buf[(r_txt >> 32) & 0xFFFFu],
                                   (uint32_t)((r_txt >> 48) & 0x7FFFu), s->preview, sizeof(s->preview));
        }
        uint32_t loc_len = (r_loc >> 63) ? (uint32_t)((r_loc >> 48) & 0x7FFFu) : 0u;
        if (loc_len >= 1u && loc_len <= 48u) {
            uint32_t loff = (uint32_t)((r_loc >> 32) & 0xFFFFu);
            for (uint32_t i = 0u; i < loc_len; i++) s->id[i] = (char)g_el1_net_rx_buf[loff + i];
            s->id[loc_len] = '\0';
        } else {
            for (uint32_t i = 0u; i < id_cl; i++) s->id[i] = id_buf[i];
            s->id[id_cl] = '\0';
        }
        parsed++;
    }
    g_b_unread_total = tot_unr;
    if (parsed > 0u) {
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Beeper Synced");
    } else {
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Beeper Empty");
    }
}

static uint32_t beeper_parse_messages_json(uint32_t acc_len) {
    uint32_t body_off = http_find_body_off(acc_len);
    uint32_t win_base = body_off, cur = 0u, win_state = 0u, kept = 0u, seen = 0u;
    int is_desc = 1;
    char ts_first[24], ts_cur[24];
    memset(ts_first, 0, sizeof(ts_first));
    memset(ts_cur, 0, sizeof(ts_cur));
    memset(g_b_msgs, 0, sizeof(g_b_msgs));
    while (seen < 24u && win_base < acc_len) {
        if (seen == 6u && is_desc) break;
        uint32_t win_len = acc_len - win_base;
        if (win_len > 1536u) win_len = 1536u;
        for (uint32_t i = 0u; i < win_len; i++) g_el1_net_rx_buf[i] = g_el1_http_acc[win_base + i];
        uint32_t min_d = (seen == 0u) ? 0u : 2u;
        uint64_t r_id = silo_beeper_http_find_json_str_depth(win_len, 0u, cur, win_state, (min_d << 16) | 3u);
        if ((r_id >> 63) == 0ULL) {
            if (win_base + win_len >= acc_len) break;
            uint32_t step = (win_len > 1024u) ? 1024u : win_len;
            if (cur > step) step = cur;
            win_state = silo_beeper_http_scan_depth(win_len, cur, step, win_state);
            win_base += step; cur = 0u;
            continue;
        }
        uint32_t pos = (uint32_t)(r_id & 0xFFFFFFFFULL);
        win_state = silo_beeper_http_scan_depth(win_len, cur, pos, win_state);
        if (pos > 256u && win_base + win_len < acc_len) {
            win_base += pos; cur = 0u;
            win_len = acc_len - win_base;
            if (win_len > 1536u) win_len = 1536u;
            for (uint32_t i = 0u; i < win_len; i++) g_el1_net_rx_buf[i] = g_el1_http_acc[win_base + i];
        } else {
            cur = pos;
        }
        uint64_t r_snd = silo_beeper_http_find_json_str_depth(win_len, 8u, cur, win_state, (3u << 16) | 3u);
        uint64_t r_ts  = silo_beeper_http_find_json_str_depth(win_len, 9u, cur, win_state, (3u << 16) | 3u);
        uint64_t r_txt = silo_beeper_http_find_json_str_depth(win_len, 4u, cur, win_state, (3u << 16) | 3u);
        uint64_t r_iss = silo_beeper_http_find_json_uint_depth(win_len, 2u, cur, win_state, (3u << 16) | 3u);
        if (r_ts >> 63) {
            uint32_t toff = (uint32_t)((r_ts >> 32) & 0xFFFFu);
            uint32_t tlen = (uint32_t)((r_ts >> 48) & 0x7FFFu);
            if (tlen > 23u) tlen = 23u;
            for (uint32_t i = 0u; i < 24u; i++) ts_cur[i] = (i < tlen) ? (char)g_el1_net_rx_buf[toff + i] : 0;
            if (seen == 0u) memcpy(ts_first, ts_cur, 24u);
            else if (seen == 1u) {
                int cmp = 0;
                for (uint32_t i = 0u; i < 23u; i++) {
                    if (ts_first[i] != ts_cur[i]) { cmp = ((uint8_t)ts_first[i] > (uint8_t)ts_cur[i]) ? 1 : -1; break; }
                }
                if (cmp < 0) is_desc = 0;
            }
        }
        uint32_t dst_idx = kept;
        if (kept < 6u) kept++;
        else {
            for (uint32_t i = 0u; i < 5u; i++) g_b_msgs[i] = g_b_msgs[i + 1u];
            dst_idx = 5u;
        }
        struct el1_b_msg * m = &g_b_msgs[dst_idx];
        m->present = 1u;
        m->outgoing = (r_iss >> 63) ? (uint8_t)(((r_iss >> 32) & 0x7FFFFFFFu) ? 1u : 0u) : 0u;
        if (r_snd >> 63) {
            beeper_json_copy_ascii(&g_el1_net_rx_buf[(r_snd >> 32) & 0xFFFFu],
                                   (uint32_t)((r_snd >> 48) & 0x7FFFu), m->sender, sizeof(m->sender));
        } else {
            copy_str_lim(m->sender, sizeof(m->sender), m->outgoing ? "You" : "Peer");
        }
        if (r_txt >> 63) {
            beeper_json_copy_ascii(&g_el1_net_rx_buf[(r_txt >> 32) & 0xFFFFu],
                                   (uint32_t)((r_txt >> 48) & 0x7FFFu), m->text, sizeof(m->text));
        }
        seen++;
    }
    if (is_desc && kept > 1u) {
        for (uint32_t i = 0u; i < kept / 2u; i++) {
            struct el1_b_msg tmp = g_b_msgs[i];
            g_b_msgs[i] = g_b_msgs[kept - 1u - i];
            g_b_msgs[kept - 1u - i] = tmp;
        }
    }
    return kept;
}

void el1_beeper_action_sync(uintptr_t shared_base) {
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(shared_base);
    if (!ctrl->net_link_up || ctrl->net_ip_be == 0u) {
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "No Wi-Fi Link");
        g_net_gen++;
        return;
    }
    beeper_load_vault_hosts(shared_base);
    if (g_b_direct_ip == 0u && g_b_pub_hlen == 0u) {
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Set Vault Beeper Host");
        g_net_gen++;
        return;
    }

    uint8_t tok[96];
    memset(tok, 0, sizeof(tok));
    uint32_t tok_len = kc_read_beeper_token(shared_base, tok);
    uint32_t acc = 0u;

    if (g_b_direct_ip != 0u && g_b_direct_port != 0u) {
        uint32_t dmhi = 0u, dmlo = 0u;
        if (l2_resolve_mac(shared_base, g_b_direct_ip, &dmhi, &dmlo)) {
            uint32_t smhi = 0u, smlo = 0u;
            l2_get_my_mac(ctrl, &smhi, &smlo);
            uint32_t sport = 0u, cseq = 0u, sseq = 0u;
            if (l2_tcp_connect(shared_base, g_b_direct_ip, g_b_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) {
                for (uint32_t i = 0u; i < tok_len; i++) g_el1_net_rx_buf[i] = tok[i];
                uint64_t rlen = silo_beeper_http_build_get_chats(
                    smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, g_b_direct_ip, g_b_direct_port,
                    sport, cseq, sseq, tok_len);
                el1_zero_vol(g_el1_net_rx_buf, 96u);
                if (rlen >= 54ULL && rlen <= 512ULL) {
                    l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)rlen);
                    (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)rlen - 54u);
                    cseq += (uint32_t)rlen - 54u;
                    acc = l2_tcp_recv_all(shared_base, dmhi, dmlo, g_b_direct_ip, g_b_direct_port, sport, cseq, sseq);
                } else {
                    (void)silo_beeper_http_zeroize_tx(0u, 512u);
                }
            }
        }
    }

    if (acc == 0u && g_b_pub_hlen > 0u && g_b_pin_ok) {
        for (uint32_t i = 0u; i < tok_len; i++) g_el1_net_rx_buf[i] = tok[i];
        for (uint32_t i = 0u; i < g_b_pub_hlen; i++) g_el1_net_rx_buf[208u + i] = (uint8_t)g_b_pub_host[i];
        uint32_t raw_len = silo_beeper_http_raw_get_chats(tok_len, g_b_pub_hlen);
        el1_zero_vol(g_el1_net_rx_buf, 260u);
        if (raw_len > 0u && raw_len <= 1024u) {
            uint8_t req[1024];
            for (uint32_t i = 0u; i < raw_len; i++) req[i] = g_el1_net_tx_buf[i];
            (void)silo_beeper_http_zeroize_tx(0u, raw_len);
            acc = l2_tls_exchange(shared_base, req, raw_len);
            el1_zero_vol(req, raw_len);
        }
    }

    if (acc == 0u && g_b_proxy_ip != 0u) {
        uint32_t pmhi = 0u, pmlo = 0u;
        if (l2_resolve_mac(shared_base, g_b_proxy_ip, &pmhi, &pmlo)) {
            uint32_t smhi = 0u, smlo = 0u;
            l2_get_my_mac(ctrl, &smhi, &smlo);
            /* Send 8-byte SBP1 sync ping frame ("SBP1" v1, type=0x03 PING) */
            g_el1_net_rx_buf[0] = 'S'; g_el1_net_rx_buf[1] = 'B'; g_el1_net_rx_buf[2] = 'P'; g_el1_net_rx_buf[3] = '1';
            g_el1_net_rx_buf[4] = 1u;  g_el1_net_rx_buf[5] = 3u;  g_el1_net_rx_buf[6] = 0u;  g_el1_net_rx_buf[7] = 0u;
            uint64_t ulen = silo_beeper_build_udp_sbp1(smhi, smlo, pmhi, pmlo, ctrl->net_ip_be, g_b_proxy_ip, 5110u, 8u);
            if (ulen >= 50ULL && ulen <= 128ULL) {
                l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)ulen);
            }
        }
    }

    el1_zero_vol(tok, sizeof(tok));
    if (acc > 16u) {
        uint32_t hdr_len = (acc < 1536u) ? acc : 1536u;
        for (uint32_t i = 0u; i < hdr_len; i++) g_el1_net_rx_buf[i] = g_el1_http_acc[i];
        uint32_t status = silo_beeper_http_parse_status(hdr_len);
        uint32_t scls = silo_beeper_http_classify_status(status);
        if (status == 200u) {
            beeper_parse_chats_json(acc);
        } else if (scls == 1u) {
            copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Auth Denied (401/403)");
        } else {
            copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "HTTP Error");
        }
    } else {
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Beeper Offline");
    }
    g_net_gen++;
}

void el1_beeper_action_fetch_thread(uintptr_t shared_base, uint32_t slot) {
    if (slot >= 6u || !g_b_slots[slot].present) return;
    g_b_active_slot = slot;
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(shared_base);
    if (!ctrl->net_link_up || ctrl->net_ip_be == 0u) { g_net_gen++; return; }
    beeper_load_vault_hosts(shared_base);

    uint32_t raw_cid_len = 0u;
    while (raw_cid_len < 48u && g_b_slots[slot].id[raw_cid_len] != '\0') raw_cid_len++;
    if (raw_cid_len == 0u) { g_net_gen++; return; }

    uint8_t enc_cid[64];
    uint32_t cid_len = url_encode_cid((const uint8_t *)g_b_slots[slot].id, raw_cid_len, enc_cid, sizeof(enc_cid));
    uint8_t tok[96];
    memset(tok, 0, sizeof(tok));
    uint32_t tok_len = kc_read_beeper_token(shared_base, tok);
    uint32_t acc = 0u;

    if (g_b_direct_ip != 0u && g_b_direct_port != 0u) {
        uint32_t dmhi = 0u, dmlo = 0u;
        if (l2_resolve_mac(shared_base, g_b_direct_ip, &dmhi, &dmlo)) {
            uint32_t smhi = 0u, smlo = 0u;
            l2_get_my_mac(ctrl, &smhi, &smlo);
            uint32_t sport = 0u, cseq = 0u, sseq = 0u;
            if (l2_tcp_connect(shared_base, g_b_direct_ip, g_b_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) {
                for (uint32_t i = 0u; i < tok_len; i++) g_el1_net_rx_buf[i] = tok[i];
                for (uint32_t i = 0u; i < cid_len; i++) g_el1_net_rx_buf[96u + i] = enc_cid[i];
                uint64_t rlen = silo_beeper_http_build_get_messages(
                    smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, g_b_direct_ip, g_b_direct_port,
                    sport, cseq, sseq, tok_len, cid_len);
                el1_zero_vol(g_el1_net_rx_buf, 160u);
                if (rlen >= 54ULL && rlen <= 512ULL) {
                    l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)rlen);
                    (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)rlen - 54u);
                    cseq += (uint32_t)rlen - 54u;
                    acc = l2_tcp_recv_all(shared_base, dmhi, dmlo, g_b_direct_ip, g_b_direct_port, sport, cseq, sseq);
                } else {
                    (void)silo_beeper_http_zeroize_tx(0u, 512u);
                }
            }
        }
    }

    if (acc == 0u && g_b_pub_hlen > 0u && g_b_pin_ok) {
        for (uint32_t i = 0u; i < tok_len; i++) g_el1_net_rx_buf[i] = tok[i];
        for (uint32_t i = 0u; i < cid_len; i++) g_el1_net_rx_buf[96u + i] = enc_cid[i];
        for (uint32_t i = 0u; i < g_b_pub_hlen; i++) g_el1_net_rx_buf[208u + i] = (uint8_t)g_b_pub_host[i];
        uint32_t raw_len = silo_beeper_http_raw_get_messages(tok_len, cid_len, g_b_pub_hlen);
        el1_zero_vol(g_el1_net_rx_buf, 260u);
        if (raw_len > 0u && raw_len <= 1024u) {
            uint8_t req[1024];
            for (uint32_t i = 0u; i < raw_len; i++) req[i] = g_el1_net_tx_buf[i];
            (void)silo_beeper_http_zeroize_tx(0u, raw_len);
            acc = l2_tls_exchange(shared_base, req, raw_len);
            el1_zero_vol(req, raw_len);
        }
    }

    el1_zero_vol(tok, sizeof(tok));
    if (acc > 16u) {
        uint32_t hdr_len = (acc < 1536u) ? acc : 1536u;
        for (uint32_t i = 0u; i < hdr_len; i++) g_el1_net_rx_buf[i] = g_el1_http_acc[i];
        if (silo_beeper_http_parse_status(hdr_len) == 200u) {
            (void)beeper_parse_messages_json(acc);
        }
    }
    g_net_gen++;
}

void el1_beeper_action_send_reply(uintptr_t shared_base, uint32_t slot, const char * text, uint32_t len) {
    if (slot >= 6u || !text || len == 0u) return;
    if (len > 44u) len = 44u;
    g_b_active_slot = slot;
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(shared_base);
    if (!ctrl->net_link_up || ctrl->net_ip_be == 0u) return;
    beeper_load_vault_hosts(shared_base);

    uint32_t raw_cid_len = 0u;
    while (raw_cid_len < 48u && g_b_slots[slot].id[raw_cid_len] != '\0') raw_cid_len++;
    uint8_t enc_cid[64];
    uint32_t cid_len = url_encode_cid((const uint8_t *)g_b_slots[slot].id, raw_cid_len, enc_cid, sizeof(enc_cid));

    uint8_t tok[96];
    memset(tok, 0, sizeof(tok));
    uint32_t tok_len = kc_read_beeper_token(shared_base, tok);
    int sent_ok = 0;

    if (cid_len > 0u && g_b_direct_ip != 0u && g_b_direct_port != 0u) {
        uint32_t dmhi = 0u, dmlo = 0u;
        if (l2_resolve_mac(shared_base, g_b_direct_ip, &dmhi, &dmlo)) {
            uint32_t smhi = 0u, smlo = 0u;
            l2_get_my_mac(ctrl, &smhi, &smlo);
            uint32_t sport = 0u, cseq = 0u, sseq = 0u;
            if (l2_tcp_connect(shared_base, g_b_direct_ip, g_b_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) {
                for (uint32_t i = 0u; i < tok_len; i++) g_el1_net_rx_buf[i] = tok[i];
                for (uint32_t i = 0u; i < cid_len; i++) g_el1_net_rx_buf[96u + i] = enc_cid[i];
                for (uint32_t i = 0u; i < len; i++)     g_el1_net_rx_buf[160u + i] = (uint8_t)text[i];
                uint64_t flen = silo_beeper_http_build_post_msg(
                    smhi, smlo, dmhi, dmlo, ctrl->net_ip_be, g_b_direct_ip, g_b_direct_port,
                    sport, cseq, sseq, tok_len, cid_len, len);
                el1_zero_vol(g_el1_net_rx_buf, 224u);
                if (flen >= 54ULL && flen <= 512ULL) {
                    l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)flen);
                    (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)flen - 54u);
                    cseq += (uint32_t)flen - 54u;
                    (void)l2_tcp_recv_all(shared_base, dmhi, dmlo, g_b_direct_ip, g_b_direct_port, sport, cseq, sseq);
                    sent_ok = 1;
                } else {
                    (void)silo_beeper_http_zeroize_tx(0u, 512u);
                }
            }
        }
    }

    if (!sent_ok && cid_len > 0u && g_b_pub_hlen > 0u && g_b_pin_ok) {
        for (uint32_t i = 0u; i < tok_len; i++) g_el1_net_rx_buf[i] = tok[i];
        for (uint32_t i = 0u; i < cid_len; i++) g_el1_net_rx_buf[96u + i] = enc_cid[i];
        for (uint32_t i = 0u; i < len; i++)     g_el1_net_rx_buf[160u + i] = (uint8_t)text[i];
        for (uint32_t i = 0u; i < g_b_pub_hlen; i++) g_el1_net_rx_buf[208u + i] = (uint8_t)g_b_pub_host[i];
        uint32_t raw_len = silo_beeper_http_raw_post_msg(tok_len, cid_len, len, g_b_pub_hlen);
        el1_zero_vol(g_el1_net_rx_buf, 260u);
        if (raw_len > 0u && raw_len <= 1024u) {
            uint8_t req[1024];
            for (uint32_t i = 0u; i < raw_len; i++) req[i] = g_el1_net_tx_buf[i];
            (void)silo_beeper_http_zeroize_tx(0u, raw_len);
            if (l2_tls_exchange(shared_base, req, raw_len) > 0u) sent_ok = 1;
            el1_zero_vol(req, raw_len);
        }
    }

    if (!sent_ok && g_b_proxy_ip != 0u) {
        uint32_t pmhi = 0u, pmlo = 0u;
        if (l2_resolve_mac(shared_base, g_b_proxy_ip, &pmhi, &pmlo)) {
            for (uint32_t i = 0u; i < len; i++) g_el1_net_rx_buf[i] = (uint8_t)text[i];
            uint64_t slen = silo_beeper_encode_text_reply(slot, len, g_b_tx_seq++);
            if (slen > 0ULL && slen <= 64ULL) {
                uint8_t sbp[64];
                for (uint32_t i = 0u; i < (uint32_t)slen; i++) sbp[i] = g_el1_net_tx_buf[i];
                for (uint32_t i = 0u; i < (uint32_t)slen; i++) g_el1_net_rx_buf[i] = sbp[i];
                uint32_t smhi = 0u, smlo = 0u;
                l2_get_my_mac(ctrl, &smhi, &smlo);
                uint64_t ulen = silo_beeper_build_udp_sbp1(smhi, smlo, pmhi, pmlo, ctrl->net_ip_be, g_b_proxy_ip, 5110u, (uint32_t)slen);
                if (ulen >= 50ULL && ulen <= 256ULL) {
                    l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)ulen);
                    sent_ok = 1;
                }
            }
        }
    }

    el1_zero_vol(tok, sizeof(tok));
    if (sent_ok) {
        /* Local optimistic echo in g_b_msgs */
        uint32_t empty_idx = 6u;
        for (uint32_t i = 0u; i < 6u; i++) {
            if (!g_b_msgs[i].present) { empty_idx = i; break; }
        }
        if (empty_idx == 6u) {
            for (uint32_t i = 0u; i < 5u; i++) g_b_msgs[i] = g_b_msgs[i + 1u];
            empty_idx = 5u;
        }
        g_b_msgs[empty_idx].present = 1u;
        g_b_msgs[empty_idx].outgoing = 1u;
        copy_str_lim(g_b_msgs[empty_idx].sender, sizeof(g_b_msgs[empty_idx].sender), "You");
        uint32_t cl = (len < sizeof(g_b_msgs[empty_idx].text) - 1u) ? len : (uint32_t)sizeof(g_b_msgs[empty_idx].text) - 1u;
        for (uint32_t i = 0u; i < cl; i++) g_b_msgs[empty_idx].text[i] = text[i];
        g_b_msgs[empty_idx].text[cl] = '\0';
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Reply Sent");
    } else {
        copy_str_lim(g_b_sync_status, sizeof(g_b_sync_status), "Reply Failed");
    }
    g_net_gen++;
}

static void sip_load_vault(uintptr_t sh_base) {
    uint8_t tmp[64];
    uint32_t hn = kc_read_slot(sh_base, LN_UK_KC_SIP_HOST, tmp, 48u);
    if (hn > 0u) {
        uint32_t ip = 0u, pt = 5060u;
        if (parse_ipv4_port(tmp, hn, 5060u, &ip, &pt) && ip != 0u) {
            g_sip_server_ip = ip; g_sip_server_port = pt; g_sip_dlen = 0u;
        } else if (parse_host_port(tmp, hn, 5060u, g_sip_dom, sizeof(g_sip_dom), &g_sip_dlen, &pt)) {
            g_sip_server_ip = 0u; g_sip_server_port = pt;
        }
        el1_zero_vol(tmp, sizeof(tmp));
    }
    uint32_t an = kc_read_slot(sh_base, LN_UK_KC_SIP_AUTH, tmp, 48u);
    g_sip_ulen = 0u; g_sip_plen = 0u;
    el1_zero_vol((volatile uint8_t *)g_sip_pass, sizeof(g_sip_pass));
    if (an > 0u) {
        uint32_t sep = an;
        for (uint32_t i = 0u; i < an; i++) if (tmp[i] == ':') { sep = i; break; }
        if (sep > 0u && sep < 32u && sep + 1u < an) {
            uint32_t plen = an - (sep + 1u);
            if (plen < sizeof(g_sip_pass)) {
                for (uint32_t i = 0u; i < sep; i++) g_sip_user[i] = (char)tmp[i];
                g_sip_user[sep] = '\0'; g_sip_ulen = sep;
                for (uint32_t i = 0u; i < plen; i++) g_sip_pass[i] = (char)tmp[sep + 1u + i];
                g_sip_pass[plen] = '\0'; g_sip_plen = plen;
            }
        }
        el1_zero_vol(tmp, sizeof(tmp));
    }
}

static uint64_t sip_stage_auth_rx(const char * num, uint32_t nlen,
                                  const uint8_t * realm, uint32_t rlen,
                                  const uint8_t * nonce, uint32_t nclen,
                                  uint32_t is_proxy, uint32_t inc_auth) {
    if (nlen > 32u)  nlen = 32u;
    if (rlen > 64u)  rlen = 64u;
    if (nclen > 64u) nclen = 64u;
    el1_zero_vol(g_el1_net_rx_buf, 304u);
    for (uint32_t i = 0u; i < nlen; i++)       g_el1_net_rx_buf[i]        = (uint8_t)num[i];
    for (uint32_t i = 0u; i < g_sip_ulen; i++) g_el1_net_rx_buf[32u + i]  = (uint8_t)g_sip_user[i];
    for (uint32_t i = 0u; i < g_sip_dlen; i++) g_el1_net_rx_buf[64u + i]  = (uint8_t)g_sip_dom[i];
    for (uint32_t i = 0u; i < g_sip_plen; i++) g_el1_net_rx_buf[128u + i] = (uint8_t)g_sip_pass[i];
    for (uint32_t i = 0u; i < rlen; i++)       g_el1_net_rx_buf[176u + i] = realm[i];
    for (uint32_t i = 0u; i < nclen; i++)      g_el1_net_rx_buf[240u + i] = nonce[i];
    return ((uint64_t)nlen) | ((uint64_t)g_sip_ulen << 8) | ((uint64_t)g_sip_dlen << 16) |
           ((uint64_t)g_sip_plen << 24) | ((uint64_t)rlen << 32) | ((uint64_t)nclen << 40) |
           ((uint64_t)(is_proxy & 1u) << 48) | ((uint64_t)(inc_auth & 1u) << 49);
}

void el1_sip_action(uintptr_t shared_base, uint32_t action_id, uint32_t action_arg, const char * dial_ascii) {
    struct ln_uk_ctrl * ctrl = ln_uk_get_ctrl(shared_base);
    uint32_t smhi = 0u, smlo = 0u;
    l2_get_my_mac(ctrl, &smhi, &smlo);

    if (action_id == 10u) {
        if (!ctrl->net_link_up || ctrl->net_ip_be == 0u || !dial_ascii || dial_ascii[0] == '\0') {
            copy_str_lim(g_net_status, sizeof(g_net_status), "SIP: Need Wi-Fi & Number");
            g_net_gen++;
            return;
        }
        copy_str_lim(g_call_dial, sizeof(g_call_dial), dial_ascii);
        g_call_dial_len = 0u;
        while (g_call_dial_len < 19u && g_call_dial[g_call_dial_len] != '\0') g_call_dial_len++;

        sip_load_vault(shared_base);
        if (g_sip_server_ip == 0u && g_sip_dlen > 0u) {
            uint32_t rip = 0u;
            if (l2_dns_resolve(shared_base, g_sip_dom, g_sip_dlen, &rip)) {
                g_sip_server_ip = rip; g_sip_server_mhi = 0u; g_sip_server_mlo = 0u;
            }
        }
        if (g_sip_server_ip == 0u) {
            copy_str_lim(g_net_status, sizeof(g_net_status), "SIP: Set Vault Slot 5");
            g_net_gen++;
            return;
        }
        if ((g_sip_server_mhi | g_sip_server_mlo) == 0u) {
            if (!l2_resolve_mac(shared_base, g_sip_server_ip, &g_sip_server_mhi, &g_sip_server_mlo)) {
                copy_str_lim(g_net_status, sizeof(g_net_status), "SIP: ARP Failed");
                g_net_gen++;
                return;
            }
        }
        uint32_t dport = g_sip_server_port ? g_sip_server_port : 5060u;
        g_call_state = 1u;
        g_call_elapsed = 0u; g_call_rtp_pkts = 0u; g_call_vu = 2u; g_call_flags = 0u;
        g_call_since_cnt = el1_cntpct(); g_call_sec_cnt = g_call_since_cnt;
        g_call_cseq = 1u; g_call_id++;
        g_call_rtp_port = 5062u;
        uint64_t ilen = 0ULL;
        if (g_sip_ulen > 0u || g_sip_dlen > 0u) {
            uint64_t lens = sip_stage_auth_rx(g_call_dial, g_call_dial_len,
                                              (const uint8_t *)"", 0u, (const uint8_t *)"", 0u, 0u, 0u);
            ilen = silo_sip_build_invite_auth(
                smhi, smlo, g_sip_server_mhi, g_sip_server_mlo, ctrl->net_ip_be,
                g_sip_server_ip, dport, g_call_id, g_call_cseq, lens);
            el1_zero_vol(g_el1_net_rx_buf + 128u, 48u);
        } else {
            for (uint32_t i = 0u; i < g_call_dial_len; i++) g_el1_net_rx_buf[i] = (uint8_t)g_call_dial[i];
            ilen = silo_sip_build_invite_port(
                smhi, smlo, g_sip_server_mhi, g_sip_server_mlo, ctrl->net_ip_be,
                g_sip_server_ip, dport, g_call_id, g_call_cseq, g_call_dial_len);
        }
        if (ilen >= 100ULL && ilen <= 1420ULL) {
            l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)ilen);
            copy_str_lim(g_net_status, sizeof(g_net_status), "SIP: INVITE Sent");
        }
    } else if (action_id == 19u && g_call_state == 5u && g_sip_inc_active) {
        memcpy(g_el1_net_tx_buf + 1024u, g_sip_inc_ctx, 400u);
        uint64_t rl = silo_sip_build_incoming_reply(
            200u, smhi, smlo, g_sip_inc_mhi, g_sip_inc_mlo, ctrl->net_ip_be,
            g_sip_inc_ip, g_sip_inc_port, g_sip_inc_tag);
        if (rl >= 60ULL && rl <= 1024ULL) l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)rl);
        g_call_state = 3u;
        g_call_sec_cnt = el1_cntpct();
        copy_str_lim(g_net_status, sizeof(g_net_status), "SIP: Call Active");
    } else if (action_id == 20u && g_call_state == 5u && g_sip_inc_active) {
        memcpy(g_el1_net_tx_buf + 1024u, g_sip_inc_ctx, 400u);
        uint64_t rl = silo_sip_build_incoming_reply(
            603u, smhi, smlo, g_sip_inc_mhi, g_sip_inc_mlo, ctrl->net_ip_be,
            g_sip_inc_ip, g_sip_inc_port, g_sip_inc_tag);
        if (rl >= 60ULL && rl <= 1024ULL) l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)rl);
        g_call_state = 0u; g_sip_inc_active = 0u;
    } else if (action_id == 21u) {
        uint32_t pip = g_sip_inc_active ? g_sip_inc_ip : g_sip_server_ip;
        uint32_t pport = g_sip_inc_active ? g_sip_inc_port : (g_sip_server_port ? g_sip_server_port : 5060u);
        uint32_t pmhi = g_sip_inc_active ? g_sip_inc_mhi : g_sip_server_mhi;
        uint32_t pmlo = g_sip_inc_active ? g_sip_inc_mlo : g_sip_server_mlo;
        if (pip != 0u) {
            uint64_t bl = 0ULL;
            if (g_sip_inc_active) {
                memcpy(g_el1_net_tx_buf + 1024u, g_sip_inc_ctx, 400u);
                bl = silo_sip_build_incoming_bye(
                    smhi, smlo, pmhi, pmlo, ctrl->net_ip_be, pip, pport, g_sip_inc_tag, 0u);
            } else {
                for (uint32_t i = 0u; i < g_call_dial_len; i++) g_el1_net_rx_buf[i] = (uint8_t)g_call_dial[i];
                bl = silo_sip_build_ack_or_bye_port(
                    1u, smhi, smlo, pmhi, pmlo, ctrl->net_ip_be, pip, pport, g_call_id, g_call_cseq + 1u, g_call_dial_len);
            }
            if (bl >= 80ULL && bl <= 1024ULL) l2_tx_send(shared_base, g_el1_net_tx_buf, (uint16_t)bl);
        }
        g_call_state = 0u; g_call_flags = 0u; g_sip_inc_active = 0u; g_dtmf_tone = 0u;
    } else if (action_id == 22u) {
        g_call_flags ^= 1u;
    } else if (action_id == 23u) {
        g_call_flags ^= 2u;
    } else if (action_id == 24u) {
        g_dtmf_tone = action_arg;
        g_dtmf_until = el1_cntpct() + (el1_cntfrq() / 4ULL);
    }
    ctrl->el1_sip_state = g_call_state;
    g_net_gen++;
}

uint32_t     el1_net_get_call_state(void)     { return g_call_state; }
uint32_t     el1_net_get_call_elapsed(void)   { return g_call_elapsed; }
uint32_t     el1_net_get_call_rtp_pkts(void)  { return g_call_rtp_pkts; }
uint32_t     el1_net_get_call_vu(void)        { return g_call_vu; }
uint32_t     el1_net_get_call_flags(void)     { return g_call_flags; }
uint32_t     el1_net_get_sip_registered(void) { return g_sip_reg_ok; }
uint32_t     el1_net_get_beeper_unread(void)  { return g_b_unread_total; }
const char * el1_net_get_incoming_caller(void){ return g_inc_caller; }
const char * el1_net_get_net_status(void)     { return g_net_status; }
uint32_t     el1_net_get_generation(void)     { return g_net_gen; }

lean_object * el1_net_apply_beeper_snapshot(lean_object * model) {
    lean_object * threads = lean_box(0); /* List.nil */
    for (int i = 5; i >= 0; i--) {
        if (!g_b_slots[i].present) continue;
        lean_object * msgs = lean_box(0);
        if ((uint32_t)i == g_b_active_slot) {
            for (int j = 5; j >= 0; j--) {
                if (!g_b_msgs[j].present) continue;
                lean_object * mo = ln_uk_mk_msg(
                    lean_mk_string(g_b_msgs[j].sender[0] ? g_b_msgs[j].sender : "Peer"),
                    lean_mk_string(g_b_msgs[j].text),
                    g_b_msgs[j].outgoing);
                lean_object * c = lean_alloc_ctor(1, 2, 0);
                lean_ctor_set(c, 0, mo);
                lean_ctor_set(c, 1, msgs);
                msgs = c;
            }
        }
        if (lean_is_scalar(msgs) && g_b_slots[i].preview[0] != '\0') {
            lean_object * mo = ln_uk_mk_msg(
                lean_mk_string(g_b_slots[i].sender[0] ? g_b_slots[i].sender : "Peer"),
                lean_mk_string(g_b_slots[i].preview),
                0u);
            lean_object * c = lean_alloc_ctor(1, 2, 0);
            lean_ctor_set(c, 0, mo);
            lean_ctor_set(c, 1, msgs);
            msgs = c;
        }
        lean_object * th = ln_uk_mk_thread(
            lean_mk_string(g_b_slots[i].id),
            lean_mk_string(g_b_slots[i].sender[0] ? g_b_slots[i].sender : "Chat"),
            (uint32_t)g_b_slots[i].unread,
            msgs);
        lean_object * tc = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(tc, 0, th);
        lean_ctor_set(tc, 1, threads);
        threads = tc;
    }
    return ln_uk_apply_beeper(
        model,
        lean_mk_string(g_b_sync_status[0] ? g_b_sync_status : "Tap Sync Beeper"),
        g_b_unread_total,
        threads);
}
