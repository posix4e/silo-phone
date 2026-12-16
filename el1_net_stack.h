/* Freestanding EL1 MirageOS Network Stack (SiloWifiNet + SiloTls13 + SiloBeeperHttp + SiloSipPhone)
 * Runs entirely inside Stage-2 isolated EL1 over lock-free SPSC L2 Ethernet rings (`ln_uk_l2_*`)
 * and scoped per-unikernel `LN_UK_HVC_KEYCHAIN_GET` (`0x0103`). Zero MMIO, zero Wi-Fi PSK access. */
#ifndef EL1_NET_STACK_H
#define EL1_NET_STACK_H

#include <stdint.h>
#include "lean/lean.h"
#include "ln_unikernel_abi.h"

void el1_net_init(uintptr_t shared_base);
int  el1_net_selftest_l2_loopback(uintptr_t shared_base);
void el1_net_poll_rx(uintptr_t shared_base, int * out_ui_dirty);

void el1_beeper_action_sync(uintptr_t shared_base);
void el1_beeper_action_fetch_thread(uintptr_t shared_base, uint32_t slot);
void el1_beeper_action_send_reply(uintptr_t shared_base, uint32_t slot, const char * text, uint32_t len);

void el1_sip_action(uintptr_t shared_base, uint32_t action_id, uint32_t action_arg, const char * dial_ascii);

uint32_t     el1_net_get_call_state(void);
uint32_t     el1_net_get_call_elapsed(void);
uint32_t     el1_net_get_call_rtp_pkts(void);
uint32_t     el1_net_get_call_vu(void);
uint32_t     el1_net_get_call_flags(void);
uint32_t     el1_net_get_sip_registered(void);
uint32_t     el1_net_get_beeper_unread(void);
const char * el1_net_get_incoming_caller(void);
const char * el1_net_get_net_status(void);
uint32_t     el1_net_get_generation(void);

/* Build Lean `List SiloPhone.Thread` and update `Model` via `ln_uk_apply_beeper` */
lean_object * el1_net_apply_beeper_snapshot(lean_object * model);

#endif /* EL1_NET_STACK_H */
