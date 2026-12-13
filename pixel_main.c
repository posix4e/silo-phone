#include <stddef.h>
#include <stdint.h>
#include <lean/lean.h>
#include "font8x8.h"
#include "fdt.h"

#ifndef SILO_DEBUG_CRASH_GUARD
#define SILO_DEBUG_CRASH_GUARD 1
#endif

#define SILO_SECRET_CANARY  0xDEADBEEFCAFE5110ULL
#define SHARED_REGION_SIZE  0x00200000ULL

/* Lean 4 exported functions from SiloEl2.lean + drivers/ */
extern uint64_t silo_wdt_tame(void);
extern uint64_t silo_fg_read16(uint64_t reg);
extern uint64_t silo_stage2_policy(uint64_t blockIdx);
extern uint64_t silo_filter_smc(uint64_t fid);
extern uint64_t silo_verify_pin(uint64_t w0, uint64_t w1, uint64_t w2, uint64_t w3);
extern uint64_t silo_handle_hvc(uint64_t op, uint64_t arg0, uint64_t arg1, uint64_t arg2);
extern uint64_t silo_gpio_read_buttons(void);
extern uint64_t silo_reboot_to_fastboot(void);
extern uint64_t silo_ufs_probe_caps(void);
extern uint64_t silo_ufs_probe_status(void);
extern uint64_t silo_ufs_probe_utrl_base(void);
extern uint64_t silo_ufs_dme_get(uint64_t attrId, uint64_t genSelIdx);
extern uint64_t silo_ufs_probe_fmp_state(void);
extern uint64_t silo_ufs_wake_and_linkup(void);
extern uint64_t silo_ufs_nop_ping(uint64_t dmaPhysBase);
extern uint64_t silo_ufs_device_init(uint64_t dmaPhysBase);
extern uint64_t silo_ufs_read_block(uint64_t dmaPhysBase, uint64_t lun, uint64_t lba);
extern uint64_t silo_ufs_read_gpt(uint64_t dmaPhysBase);
extern uint64_t silo_touch_init(void);
extern uint64_t silo_touch_cfg_enable(uint64_t proto);
extern uint64_t silo_touch_peek_raw(void);
extern uint64_t silo_touch_attn_active(void);
extern uint64_t silo_touch_poll(void);
extern uint64_t silo_touch_poll_v2(uint64_t seqBit);
extern uint64_t silo_acpm_probe_chipid(void);
extern uint64_t silo_acpm_power_on_touch(void);
extern uint64_t silo_usb_probe(void);
extern uint64_t silo_usb_init(uint64_t dmaPhysBase);
extern uint64_t silo_usb_poll(void);
extern uint64_t silo_usb_tx_word(uint64_t word, uint64_t nbytes);
extern uint64_t silo_usb_rx_byte(void);
extern uint64_t silo_usb_status(void);
extern uint64_t silo_usb_regs_diag(void);
extern uint64_t silo_s2mpu_probe(uint64_t base);
extern uint64_t silo_s2mpu_probe_status(uint64_t base);
extern uint64_t silo_s2mpu_build_smpt_word(uint64_t gb, uint64_t wordIdx, uint64_t gran,
                                           uint64_t arenaBase, uint64_t defaultProt);
extern uint64_t silo_s2mpu_lockdown_deny_all(uint64_t base);
extern uint64_t silo_s2mpu_read_fault_pa(uint64_t base, uint64_t vid);
extern uint64_t silo_s2mpu_read_fault_info(uint64_t base, uint64_t vid);
extern lean_obj_res silo_s2mpu_clear_fault(uint64_t base, uint64_t vidMask);
/* Pure-Lean 4 Phone Dialer & Touch-Test UI (drivers/ui/SiloPhoneUi.lean) */
extern uint32_t silo_ui_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_ui_dial_state_buf(uint64_t state);
extern uint32_t silo_ui_dial_state_len(uint64_t state);
extern uint64_t silo_ui_dial_step(uint64_t state, uint32_t key);
extern lean_obj_res silo_ui_draw_dialer(uint32_t batteryPct, uint32_t flags,
                                        uint64_t dialBuf, uint32_t dialLen,
                                        uint32_t pressedKey,
                                        uint32_t touchX, uint32_t touchY);
/* Pure-Lean 4 CS40L26A Haptics & Beeper (drivers/haptics/SiloHaptics.lean) */
extern uint64_t silo_haptics_probe(void);
extern uint64_t silo_haptics_init(void);
extern uint64_t silo_haptics_click(void);
extern uint64_t silo_haptics_beep(void);
/* Pure-Lean 4 Beeper Messaging Protocol & Inbox UI (drivers/beeper/SiloBeeper.lean) */
extern uint64_t silo_beeper_validate_frame(uint32_t frameLen);
extern uint64_t silo_beeper_encode_quick_reply_hdr(uint32_t slot, uint32_t replyId, uint32_t seq);
extern uint64_t silo_beeper_encode_quick_reply_pay(uint32_t slot, uint32_t replyId);
extern uint64_t silo_beeper_encode_read_receipt_hdr(uint32_t slot, uint32_t seq);
extern uint64_t silo_beeper_encode_read_receipt_pay(uint32_t slot);
extern uint64_t silo_beeper_encode_ack_hdr(uint32_t ackType, uint32_t ackSeq, uint32_t status, uint32_t seq);
extern uint64_t silo_beeper_encode_ack_pay(uint32_t ackType, uint32_t ackSeq, uint32_t status);
extern uint64_t silo_beeper_verify_token(uint64_t w0, uint64_t w1, uint64_t w2, uint64_t w3);
extern uint32_t silo_beeper_hit_test(uint32_t x, uint32_t y);
extern uint32_t silo_beeper_btn_to_reply(uint32_t btn);
extern lean_obj_res silo_beeper_draw_inbox(uint32_t batteryPct, uint32_t uiFlags,
                                           uint32_t selectedSlot, uint32_t pressedBtn,
                                           uint32_t totalUnread, uint32_t lastReplyId,
                                           uint32_t touchX, uint32_t touchY);
extern uint64_t silo_beeper_encode_text_reply(uint32_t slot, uint32_t textLen, uint32_t seq);
extern uint64_t silo_beeper_build_udp_sbp1(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t dstPort, uint32_t sbpLen);
extern uint64_t silo_beeper_unwrap_udp_sbp1(uint32_t ethLen);
/* Pure-Lean 4 USB-C Host xHCI + max77759tcpc@0x25 (drivers/xhci/SiloXhci.lean) */
extern uint64_t silo_tcpc_probe(void);
extern uint64_t silo_tcpc_read_vbus_mv(void);
extern uint64_t silo_xhci_probe(void);
extern uint64_t silo_xhci_probe_offsets(void);
extern uint64_t silo_xhci_classify_device(uint64_t vid, uint64_t pid, uint64_t devClass);
extern uint64_t silo_xhci_classify_interface(uint64_t ifClass, uint64_t ifSubClass, uint64_t ifProto);
/* Pure-Lean 4 Phone Dialer single-key dirty-rect export (SiloPhoneUi.lean) */
extern lean_obj_res silo_ui_draw_key(uint32_t keyCode, uint32_t pressed);
/* Pure-Lean 4 Unified Phone Shell & QWERTY Keyboard (drivers/ui/SiloShell.lean, SiloKeyboard.lean) */
extern uint32_t silo_shell_dock_hit_test(uint32_t x, uint32_t y);
extern lean_obj_res silo_shell_draw_status_bar(uint32_t batteryPct, uint32_t flags,
                                               uint32_t unreadCount, uint32_t uptimeSec);
extern lean_obj_res silo_shell_draw_dock(uint32_t activeApp, uint32_t pressedApp,
                                         uint32_t unreadCount);
extern lean_obj_res silo_shell_draw_chrome(uint32_t activeApp, uint32_t pressedApp,
                                           uint32_t batteryPct, uint32_t flags,
                                           uint32_t unreadCount, uint32_t uptimeSec);
extern lean_obj_res silo_shell_draw_app_bg(void);
extern uint32_t silo_kbd_hit_test(uint32_t x, uint32_t y, uint32_t mode);
extern uint64_t silo_kbd_key_bounds(uint32_t code, uint32_t mode);
extern lean_obj_res silo_kbd_draw_key(uint32_t code, uint32_t mode, uint32_t pressed);
extern lean_obj_res silo_kbd_draw(uint32_t mode, uint32_t pressedCode);
/* Pure-Lean 4 Dual CS35L41 Audio & DTMF Driver (drivers/audio/SiloAudio.lean) */
extern uint64_t silo_audio_probe(void);
extern uint64_t silo_audio_init(void);
extern uint64_t silo_audio_probe_stereo_diag(void);
extern uint64_t silo_audio_dtmf_freqs(uint64_t key);
extern uint64_t silo_audio_dtmf_tone(uint64_t key);
extern uint64_t silo_audio_ringtone(uint64_t pattern);
/* Pure-Lean 4 Onboard DMIC Rails, SError-Safe AoC Probe & Audio DSP (drivers/audio/SiloMic.lean) */
extern uint64_t silo_mic_probe_rails(void);
extern uint64_t silo_mic_enable_rails(uint32_t enable);
extern uint64_t silo_aoc_power_probe(void);
extern uint64_t silo_aoc_patch_header(uint64_t ipcPhysBase, uint32_t boardId, uint32_t boardRev,
                                      uint32_t carveoutAddr, uint32_t carveoutSize);
extern uint64_t silo_aoc_boot_from_dram(uint64_t dramBase, uint32_t ipcOff);
extern uint64_t silo_mic_read_pcm_frame(uint64_t ringPhys, uint32_t numSamples);
extern uint64_t silo_mic_capture_vu(uint64_t ringPhys, uint32_t numSamples);
extern uint64_t silo_mic_cic_decimate_word(uint32_t pdmWord32, uint64_t prevState);
extern uint32_t silo_mic_pcm_vu_level(uint32_t peakAbs);
extern uint32_t silo_mic_pcm16_to_ulaw(uint32_t pcm16);
extern uint64_t silo_mic_validate_smc1(uint32_t rxLen);
/* Pure-Lean 4 Broadcom BCM4390 Bluetooth 5.4 HCI UART (drivers/bt/SiloBluetooth.lean) */
extern uint64_t silo_bt_probe_safe(void);
extern uint64_t silo_bt_power_and_hci_probe(void);
extern uint64_t silo_bt_read_bd_addr(void);
extern lean_obj_res silo_bt_power_off(void);
/* Pure-Lean 4 ST21NFC NCI 2.0 + ST54L eSE + QFS4008 Ultrasonic FP (drivers/nfc/SiloNfcFp.lean) */
extern uint64_t silo_nfc_probe_safe(void);
extern uint64_t silo_nfc_probe_nci(void);
extern uint64_t silo_ese_probe_safe(void);
extern uint64_t silo_fp_probe_safe(void);
/* Pure-Lean 4 Companion & Sensor Chips: MAX77779, RA9530 WLC, QM35 UWB, pd_aoc (drivers/sensors/SiloSensors.lean) */
extern uint64_t silo_sensors_read_max77779_full(void);
extern uint64_t silo_sensors_probe_max77779_chips(void);
extern uint64_t silo_sensors_probe_wlc(void);
extern uint64_t silo_sensors_probe_uwb(void);
extern uint64_t silo_sensors_probe_aoc_pd(void);
extern uint64_t silo_sensors_i2c_bus_probe(uint32_t busSel, uint32_t slaveAddr7,
                                           uint32_t regAddr, uint32_t regWidth16);
extern uint64_t silo_sensors_scan_hsi2c6_mask(void);
extern uint64_t silo_sensors_scale_telemetry(uint32_t vcellRaw, uint32_t currRaw,
                                             uint32_t tempRaw, uint32_t socRaw);
/* Pure-Lean 4 Motherboard 14-Chip Matrix OLED Dashboard (drivers/ui/SiloHwDash.lean) */
extern uint32_t silo_hwdash_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_hwdash_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_hwdash_draw_btn(uint32_t btnId, uint32_t pressed);
extern lean_obj_res silo_hwdash_draw(uint32_t onlineMask, uint32_t audioMask,
                                     uint64_t btWord, uint64_t nfcWord,
                                     uint64_t compWord,
                                     uint32_t battMv, uint32_t battMaSigned,
                                     uint32_t tempDeciC, uint32_t pressedBtn);
/* Pure-Lean 4 Camera Bring-Up & Viewfinder UI (drivers/camera/SiloCamera.lean) */
extern uint64_t silo_camera_probe_domains(void);
extern uint64_t silo_camera_probe_sensor_id(uint64_t busBase, uint64_t slaveAddr, uint64_t reg16);
extern uint64_t silo_camera_probe_slg51002(void);
extern uint32_t silo_camera_hit_test(uint32_t x, uint32_t y);
extern lean_obj_res silo_camera_draw_shutter(uint64_t pressed);
extern lean_obj_res silo_camera_draw_viewfinder(uint64_t camMode, uint64_t domainMask,
                                                uint64_t sensorId, uint64_t uvcReady,
                                                uint64_t shotCount, uint64_t flags);
/* Pure-Lean 4 Encrypted UFS Vault (@[secret] + @* + BLAKE3) (drivers/vault/SiloVault.lean) */
extern uint64_t silo_vault_blake3_64(uint64_t w0, uint64_t w1, uint64_t w2, uint64_t w3,
                                     uint64_t w4, uint64_t w5, uint64_t w6, uint64_t w7,
                                     uint64_t len, uint64_t wordIdx);
extern uint64_t silo_vault_hash_ufs_dma(uint64_t dmaOffset);
extern uint64_t silo_vault_unlock_pin(uint64_t pinPacked, uint64_t pinLen);
extern uint64_t silo_vault_status(uint64_t unlocked, uint64_t pinLen, uint64_t wipeCount);
extern uint64_t silo_vault_pin_step(uint64_t packedState, uint32_t key);
extern uint32_t silo_vault_hit_test(uint32_t x, uint32_t y);
extern lean_obj_res silo_vault_draw(uint32_t unlocked, uint32_t pinLen, uint32_t keyFp32,
                                    uint64_t gptHash64, uint32_t wipeCount, uint32_t pressedKey);
/* Pure-Lean 4 Networking Stack (SNT1 IPv4/ICMP/UDP/TCP + PCIe Probe) (drivers/net/SiloNet.lean) */
extern uint32_t silo_net_crc16_byte(uint32_t crc, uint32_t byte);
extern uint32_t silo_net_ipv4_checksum(uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3, uint32_t w4);
extern uint64_t silo_net_build_udp_hdr(uint32_t srcPort, uint32_t dstPort, uint32_t udpLen, uint32_t checksum);
extern uint64_t silo_net_probe_pcie_pds(void);
extern uint32_t silo_net_pcie_elbi_safe(uint64_t probeWord, uint32_t ch);
extern uint64_t silo_net_handle_snt1_frame(uint32_t frameLen);
extern uint64_t silo_net_build_dns_query(uint32_t txId, uint32_t hostTag);
extern uint64_t silo_net_parse_dns_reply(uint32_t frameLen, uint32_t expectedTxId);
extern uint64_t silo_net_build_tcp_syn(uint32_t dstIp, uint32_t dstPort, uint32_t srcPort, uint32_t iss);
extern uint64_t silo_net_handle_tcp_rx(uint32_t frameLen, uint32_t expectedDstIp, uint32_t localPort,
                                       uint32_t expectedAck, uint32_t state);
extern uint32_t silo_net_http_req_len(uint32_t hostTag);
extern uint64_t silo_net_http_payload_span(uint32_t frameLen);
/* Pure-Lean 4 Wi-Fi 7 BCM4390 PCIe1 + Backplane/EROM/TCM (drivers/wifi/SiloWifiPcie.lean) */
extern uint64_t silo_wifi_probe_safe(void);
extern uint64_t silo_wifi_pcie1_powerup(void);
extern uint32_t silo_wifi_pcie1_read_cfg(uint32_t regOff);
extern uint64_t silo_wifi_pcie1_enum_bars(void);
extern uint32_t silo_wifi_bcm_read_bar0(uint32_t winAddr, uint32_t regOff);
extern lean_obj_res silo_wifi_bcm_write_bar0(uint32_t winAddr, uint32_t regOff, uint32_t val);
extern uint64_t silo_wifi_bcm_probe_backplane(void);
extern uint64_t silo_wifi_bcm_probe_erom(void);
extern uint32_t silo_wifi_bcm_tcm_read32(uint32_t off);
extern uint32_t silo_wifi_bcm_tcm_write32(uint32_t off, uint32_t val);
extern uint64_t silo_wifi_bcm_arm_halt_reset(uint32_t armWrapBase, uint32_t halt);
/* Track W6: BOOKER NCI (CID_TYPE=6) Core Discovery + TCM Probe + Firmware Boot Handshake */
extern uint64_t silo_wifi_bcm_find_core_base(uint32_t coreId);
extern uint64_t silo_wifi_bcm_tcm_probe(void);
extern uint64_t silo_wifi_bcm_arm_boot_and_wait(uint32_t armWrapBase, uint32_t tcmSize, uint32_t timeoutMs);
extern lean_obj_res silo_wifi_bcm_ring_h2d_doorbell(uint32_t pcie2Base, uint32_t val);
/* Track WF-A: BCM4390 B1 SysMem + PCI_BAR1_WIN (0x84) + NVRAM + FWPKG + SBoot rTLV Boot */
extern uint64_t silo_wifi_bcm_sysmem_size(void);
extern uint64_t silo_wifi_bcm_sysmem_probe_raw(void);
extern uint32_t silo_wifi_bcm_set_bar2_win(uint32_t bpWin);
extern uint32_t silo_wifi_bcm_ram_read32(uint32_t bpAddr);
extern uint32_t silo_wifi_bcm_ram_write32(uint32_t bpAddr, uint32_t val);
extern uint32_t silo_wifi_bcm_nvram_token(uint32_t nvramBytes);
extern uint64_t silo_wifi_bcm_nvram_step(uint32_t state, uint32_t byte);
extern uint32_t silo_wifi_bcm_fwpkg_check_hdr(uint32_t magic0, uint32_t magic1, uint32_t ver, uint32_t pkgLen, uint32_t fileSize);
extern uint32_t silo_wifi_bcm_write_rng_rtlv(uint32_t ramTop);
extern uint64_t silo_wifi_bcm_write_sboot_tail(uint32_t fwAddr, uint32_t fwLen, uint32_t sigAddr, uint32_t sigLen, uint32_t ramTop);
/* Pure-Lean 4 S2MPU_HSI2 Shared UFS + Wi-Fi 7 Sandbox (drivers/wifi/SiloWifiS2mpu.lean) */
extern uint64_t silo_wifi_s2mpu_probe(void);
extern uint64_t silo_wifi_s2mpu_build_smpt_word(uint64_t gb, uint64_t wordIdx,
                                                uint64_t wifiBase, uint64_t wifiSize,
                                                uint64_t ufsBase, uint64_t ufsSize);
extern uint64_t silo_wifi_s2mpu_cage_with_smpt(uint64_t wifiDmaBase, uint64_t wifiDmaSize,
                                               uint64_t ufsDmaBase, uint64_t ufsDmaSize,
                                               uint64_t smptPa, uint32_t enable);
/* Pure-Lean 4 Broadcom MsgBuf + 802.11 EScan + WPA2-PSK + SWF1 Codec (drivers/wifi/SiloWifiMsgBuf.lean) */
extern uint64_t silo_wifi_parse_shared_hdr(uint32_t flags, uint32_t trapAddr, uint32_t ringInfoAddr);
extern uint64_t silo_wifi_build_ioctl_req(uint32_t cmd, uint32_t reqId, uint32_t transId,
                                          uint32_t bufLen, uint32_t dmaAddrLo, uint32_t dmaAddrHi);
extern uint64_t silo_wifi_parse_escan_bss(uint32_t rxOff, uint32_t rxLen);
extern uint64_t silo_wifi_swf1_build_hdr(uint32_t cmdType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_wifi_swf1_validate_rx(uint32_t frameLen);
extern uint32_t silo_wifi_swf1_rx_arg0(uint32_t frameLen);
extern uint32_t silo_wifi_swf1_rx_arg1(uint32_t frameLen);
extern uint64_t silo_wifi_swf1_build_info_ack(uint32_t seq, uint64_t pcieWord, uint64_t barWord,
                                              uint64_t eromWord, uint64_t s2mpuWord,
                                              uint32_t chipId, uint32_t caps);
extern uint64_t silo_wifi_swf1_build_ack12(uint32_t ackType, uint32_t seq,
                                           uint32_t w0, uint32_t w1, uint32_t w2);
extern uint64_t silo_wifi_msgbuf_ring_base(uint64_t dmaBase, uint32_t ringId);
extern uint64_t silo_wifi_msgbuf_build_ring_mem(uint64_t dmaBase, uint32_t ringId, uint32_t rev7);
extern uint64_t silo_wifi_parse_ring_info(uint32_t ringInfoLen);
extern uint64_t silo_wifi_build_ioctl_getvar(uint32_t varTag, uint32_t reqId, uint32_t transId,
                                             uint64_t ioctlBufPhys);
extern uint64_t silo_wifi_build_ioctl_resp_post(uint32_t msgType, uint32_t reqId, uint32_t bufLen,
                                                uint64_t bufPhys);
extern uint64_t silo_wifi_parse_ioctl_resp(uint32_t respLen);
extern uint64_t silo_wifi_build_wsec_pmk(uint32_t pskRxOff, uint32_t pskLen, uint32_t reqId,
                                         uint32_t transId, uint64_t ioctlBufPhys);
extern uint64_t silo_wifi_build_set_ssid(uint32_t ssidRxOff, uint32_t ssidLen, uint32_t reqId,
                                         uint32_t transId, uint64_t ioctlBufPhys);
extern uint64_t silo_wifi_zeroize_tx_range(uint32_t startOff, uint32_t len);
extern uint64_t silo_wifi_swf1_parse_join_req(uint32_t frameLen);
/* Pure-Lean 4 Broadcom BCM4390 IPC v9 MsgBuf Data Plane (drivers/wifi/SiloWifiFlow.lean) */
extern uint64_t silo_wifi_flow_build_rxbuf_post(uint32_t pktId, uint32_t bufLen, uint64_t bufPhys);
extern uint64_t silo_wifi_flow_build_create_req(uint32_t reqId, uint32_t flowId, uint32_t maxItems,
                                                uint32_t daHi16, uint32_t daLo32,
                                                uint32_t saHi16, uint32_t saLo32,
                                                uint64_t ringPhys);
extern uint64_t silo_wifi_flow_parse_create_cmplt(uint32_t respLen);
extern uint64_t silo_wifi_flow_build_tx_post(uint32_t pktId, uint32_t ethLen, uint64_t dataPhys);
extern uint64_t silo_wifi_flow_parse_rx_cmplt(uint32_t cmpltLen);
extern uint64_t silo_wifi_flow_parse_tx_cmplt(uint32_t cmpltLen);
extern uint32_t silo_wifi_flow_doorbell_word(uint32_t ringIdx, uint32_t wIdx);
extern uint64_t silo_wifi_flow_dma_region(uint64_t dmaBase, uint32_t regionId);
/* Pure-Lean 4 802.3 Ethernet II + ARP + RFC 2131 DHCP + ICMP Ping (drivers/wifi/SiloWifiNet.lean) */
extern uint64_t silo_wifinet_build_arp_req(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t srcIp, uint32_t dstIp);
extern uint64_t silo_wifinet_build_arp_reply(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                             uint32_t dstMacHi16, uint32_t dstMacLo32,
                                             uint32_t srcIp, uint32_t dstIp);
extern uint64_t silo_wifinet_parse_arp(uint32_t rxLen, uint32_t expectedIp);
extern uint64_t silo_wifinet_build_dhcp(uint32_t msgType, uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t xid, uint32_t reqIp, uint32_t srvIp);
extern uint64_t silo_wifinet_parse_dhcp(uint32_t rxLen, uint32_t expectedXid);
extern uint64_t silo_wifinet_dhcp_opt_ip(uint32_t rxLen, uint32_t optCode);
extern uint64_t silo_wifinet_build_icmp_ping(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                             uint32_t dstMacHi16, uint32_t dstMacLo32,
                                             uint32_t srcIp, uint32_t dstIp, uint32_t seq);
extern uint64_t silo_wifinet_parse_icmp_reply(uint32_t rxLen, uint32_t expectedDstIp,
                                              uint32_t expectedSeq);
extern uint64_t silo_wifinet_eth_wrap_ipv4(uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t ipLen);
extern uint64_t silo_wifinet_build_dns_query(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                             uint32_t dstMacHi16, uint32_t dstMacLo32,
                                             uint32_t srcIp, uint32_t dnsIp,
                                             uint32_t txId, uint32_t hostTag);
extern uint64_t silo_wifinet_parse_dns_reply(uint32_t ethLen, uint32_t expectedTxId);
extern uint64_t silo_wifinet_build_tcp_syn(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t srcPort, uint32_t dstPort, uint32_t iss);
extern uint64_t silo_wifinet_handle_tcp_rx(uint32_t ethLen,
                                           uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t localPort, uint32_t expectedAck,
                                           uint32_t state, uint32_t hostTag);
/* Track B-DIRECT-B: Multi-Segment Wi-Fi 7 TCP Stream ACK & MSS-1440 Segment Parser */
extern uint64_t silo_wifinet_build_tcp_ack(uint32_t isFin,
                                           uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp,
                                           uint32_t srcPort, uint32_t dstPort,
                                           uint32_t seq, uint32_t ack);
extern uint64_t silo_wifinet_parse_tcp_seg(uint32_t ethLen, uint32_t expectedSrcIp,
                                           uint32_t expectedSrcPort, uint32_t expectedDstPort);
/* Track B-DIRECT-A: Direct Zero-Proxy Wi-Fi 7 Beeper Client API v5.0.0 HTTP/1.0 + JSON (40th driver!) */
extern uint64_t silo_beeper_http_build_get_chats(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen);
extern uint64_t silo_beeper_http_build_post_msg(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t chatIdLen, uint32_t msgLen);
extern lean_obj_res silo_beeper_http_zeroize_tx(uint32_t startOff, uint32_t len);
extern uint32_t silo_beeper_http_parse_status(uint32_t bufLen);
extern uint64_t silo_beeper_http_find_json_str(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint64_t silo_beeper_http_find_json_uint(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
/* Pure-Lean 4 Read-Only UFS GPT + Android super LP Scanner (drivers/io/SiloUfsScan.lean) */
extern uint64_t silo_ufs_gpt_find_part(uint64_t dmaOff, uint32_t numEntries, uint32_t targetTag);
extern uint64_t silo_ufs_gpt_entry_last_lba(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_ufs_lp_parse_geometry(uint64_t dmaOff);
extern uint64_t silo_ufs_lp_find_vendor(uint64_t dmaOff, uint32_t targetTag);
extern uint64_t silo_ufs_lp_sector_to_lba(uint64_t superFirstLba, uint64_t sector512);
extern uint64_t silo_ufs_lp_slot_lba(uint64_t superFirstLba, uint32_t metaMaxSize, uint32_t slotIdx);
extern uint32_t silo_ufs_probe_fs_magic(uint64_t dmaOff);
/* Pure-Lean 4 Read-Only ext4 Reader for vendor_a Wi-Fi Firmware (drivers/io/SiloExt4.lean) */
extern uint64_t silo_ext4_parse_super(uint64_t dmaOff);
extern uint64_t silo_ext4_gdt_inode_table(uint64_t dmaOff, uint32_t groupIdx, uint32_t descSize);
extern uint64_t silo_ext4_inode_info(uint64_t dmaOff, uint32_t inoOffsetBytes);
extern uint64_t silo_ext4_inode_extent(uint64_t dmaOff, uint32_t inoOffsetBytes, uint32_t extIdx);
extern uint64_t silo_ext4_extent_block_header(uint64_t dmaOff);
extern uint64_t silo_ext4_extent_block_entry(uint64_t dmaOff, uint32_t extIdx);
extern uint32_t silo_ext4_extent_unpack_len(uint64_t ext);
extern uint32_t silo_ext4_extent_unpack_lblock(uint64_t ext);
extern uint32_t silo_ext4_extent_unpack_pblock(uint64_t ext);
extern uint32_t silo_ext4_extent_is_unwritten(uint64_t ext);
extern uint64_t silo_ext4_extent_byte_offset(uint64_t ext, uint32_t blockInExtent);
extern uint32_t silo_ext4_extent_block_is_leaf(uint64_t hdr);
extern uint32_t silo_ext4_check_fw_magic(uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3);
extern uint64_t silo_ext4_dir_find_tag(uint64_t dmaOff, uint32_t nameTag);
extern uint64_t silo_ext4_dir_find_prefix(uint64_t dmaOff, uint32_t pfx4, uint32_t skipMatches);
extern uint64_t silo_ext4_dir_entry_at(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_ext4_find_bytes4(uint64_t dmaOff, uint32_t pat4, uint32_t startOff);
/* Pure-Lean 4 Real Camera Sensor Power-On & Chip-ID Reader (drivers/camera/SiloCameraHw.lean) */
extern uint64_t silo_cam_hw_acpm_enable_rails(void);
extern uint64_t silo_cam_hw_slg51002_init(void);
extern uint64_t silo_cam_hw_read_sensor16(uint64_t hsi2cBase, uint32_t addr7, uint32_t reg16);
extern uint64_t silo_cam_hw_probe_sensors(void);
extern uint64_t silo_cam_hw_i2c_scan(uint64_t busBase);
extern lean_obj_res silo_cam_hw_power_off(void);
/* Pure-Lean 4 Tensor G4 pd_ispfe + MIPI DCPHY + CSIS v8.0 + S2MPU Camera Cage (drivers/camera/SiloCameraCsis.lean) */
extern uint64_t silo_cam_csis_power_on(void);
extern uint32_t silo_cam_csis_power_off(void);
extern uint64_t silo_cam_csis_build_smpt_word(uint64_t gb, uint64_t wordIdx,
                                              uint64_t dmaBasePhys, uint64_t dmaSizeBytes);
extern uint64_t silo_cam_csis_s2mpu_cage(uint64_t dmaBasePhys, uint64_t dmaSizeBytes,
                                         uint64_t smptPa, uint32_t allow);
extern uint64_t silo_cam_csis_init(uint32_t sensorSel, uint32_t width, uint32_t height,
                                   uint64_t dstPhys);
extern uint64_t silo_cam_csis_poll_frame(uint32_t csisIdx);
extern uint64_t silo_cam_csis_scan_activity(void);
extern uint32_t silo_cam_csis_read_reg(uint64_t addr);
extern uint64_t silo_cam_csis_wdma_arm(uint32_t csisIdx, uint32_t width, uint32_t height,
                                       uint64_t dstPhys);
extern uint64_t silo_cam_csis_wdma_status(uint32_t csisIdx);
extern uint64_t silo_cam_csis_scan_all9(uint32_t startPort);
extern uint64_t silo_cam_csis_diag_port(uint32_t csisIdx);
extern uint64_t silo_cam_csis_dump_ctrl(uint32_t csisIdx);
extern uint64_t silo_cam_csis_cphy_set_settle(uint32_t csisIdx, uint32_t hsSettle, uint32_t calMode);
extern uint32_t silo_cam_csis_write_reg(uint32_t addr, uint32_t val);
extern uint64_t silo_cam_csis_find_nonzero_range(uint32_t startAddr, uint32_t countWords);
/* Pure-Lean 4 Sony IMX858 & Samsung S5KGNK MCLK + Streaming + SCM1 Codec (drivers/camera/SiloCameraSensor.lean) */
extern uint64_t silo_cam_sensor_enable_mclk(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_probe_info(uint32_t sensorSel);
extern uint64_t silo_cam_sensor_start_stream(uint32_t sensorSel, uint32_t testPattern);
extern uint32_t silo_cam_sensor_stop_stream(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_pattern(uint32_t sensorSel, uint32_t patMode);
extern uint64_t silo_cam_sensor_read_reg(uint32_t sensorSel, uint32_t reg16, uint32_t widthBytes);
extern uint32_t silo_cam_sensor_write_reg(uint32_t sensorSel, uint32_t reg16, uint32_t val16, uint32_t widthBytes);
extern uint64_t silo_cam_sensor_dump_mipi_regs(uint32_t sensorSel);
extern uint32_t silo_cam_sensor_set_cphy_timing(uint32_t sensorSel, uint32_t autoMode,
                                                uint32_t t3Prebegin, uint32_t t3Prepare);
extern uint64_t silo_cam_scm1_build_hdr(uint32_t cmdType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_cam_scm1_parse_hdr(uint64_t hdrWord);
extern uint64_t silo_cam_scm1_validate_rx(uint32_t frameLen);
extern uint32_t silo_cam_scm1_rx_arg0(uint32_t frameLen);
extern uint32_t silo_cam_scm1_rx_arg1(uint32_t frameLen);
extern uint64_t silo_cam_scm1_build_ack48(uint32_t ackType, uint32_t seq,
                                          uint64_t w0, uint64_t w1, uint64_t w2,
                                          uint64_t w3, uint64_t w4, uint64_t w5);
extern uint64_t silo_cam_scm1_build_ack8(uint32_t ackType, uint32_t seq, uint32_t w0, uint32_t w1);
extern uint64_t silo_cam_scm1_finalize_dump(uint32_t seq, uint32_t off, uint32_t chunkLen, uint32_t flags);
/* Pure-Lean 4 Real-Time RAW10 Bayer Demosaic & Live OLED Viewfinder HUD (drivers/camera/SiloCameraDebayer.lean) */
extern uint64_t silo_cam_raw10_unpack4(uint32_t w0, uint32_t b4);
extern uint32_t silo_cam_bayer2x2_to_argb(uint32_t p00, uint32_t p01, uint32_t p10, uint32_t p11,
                                          uint32_t bayerOrder, uint32_t gainShift);
extern uint32_t silo_cam_compute_frame_luma(uint64_t sumLuma, uint32_t sampleCount);
extern uint32_t silo_cam_raw10_row_offset(uint32_t y, uint32_t width);
extern uint32_t silo_cam_detect_nonzero_frame(uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3,
                                              uint32_t w4, uint32_t w5, uint32_t w6, uint32_t w7);
extern uint32_t silo_cam_render_live_preview(uint32_t srcW, uint32_t srcH, uint32_t dstX, uint32_t dstY,
                                             uint32_t dstW, uint32_t dstH, uint32_t bayerOrder,
                                             uint32_t gainShift, uint32_t frameCnt);
extern lean_obj_res silo_cam_render_hud(uint32_t pmicId24, uint32_t rearId16, uint32_t frontId16,
                                        uint32_t csisStat, uint32_t frameCnt, uint32_t aeWord,
                                        uint32_t modeFlags);
/* Pure-Lean 4 Exynos 5400 5G Modem PCIe0 + s5910 SPMI + BAR0/BAR2 + Boot ROM + S2MPU v9 Cage (drivers/modem/SiloModemPcie.lean) */
extern uint64_t silo_modem_probe_safe(void);
extern uint64_t silo_modem_build_cage_smpt_word(uint64_t gb, uint64_t wordIdx,
                                                uint64_t dmaBasePhys, uint64_t dmaSizeBytes);
extern uint64_t silo_modem_s2mpu_cage_with_smpt(uint64_t dmaBasePhys, uint64_t dmaSizeBytes,
                                                uint64_t smptPa, uint32_t allow);
extern uint64_t silo_modem_s2mpu_cage_dual(uint64_t dmaBase0, uint64_t dmaSize0, uint64_t smptPa0,
                                           uint64_t dmaBase1, uint64_t dmaSize1, uint64_t smptPa1);
extern uint64_t silo_modem_s2mpu_cage(uint64_t dmaBasePhys, uint64_t dmaSizeBytes, uint32_t allow);
extern uint64_t silo_modem_power_on_s5400(void);
extern lean_obj_res silo_modem_power_off_s5400(void);
extern uint64_t silo_modem_pcie0_bringup(uint32_t pulseCpOn);
extern uint64_t silo_modem_pcie0_probe_ep(void);
extern uint32_t silo_modem_pcie0_read_cfg(uint32_t regOff);
extern uint64_t silo_modem_pcie0_enum_bars(void);
extern uint32_t silo_modem_read_bar0(uint32_t off);
extern lean_obj_res silo_modem_write_bar0(uint32_t off, uint32_t val);
extern uint64_t silo_modem_probe_bootrom(void);
extern uint64_t silo_modem_probe_sim_det(void);
extern uint64_t silo_modem_setup_inbound_shmem(uint64_t shmemPhys, uint64_t pciBase, uint64_t sizeBytes);
/* Pure-Lean 4 Read-Only UFS modem_a GPT & Samsung TOC Scanner (drivers/modem/SiloModemToc.lean) */
extern uint64_t silo_modem_gpt_find_modem(uint64_t dmaOff, uint32_t numEntries, uint32_t targetTag);
extern uint64_t silo_modem_gpt_entry_last_lba(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_modem_toc_validate(uint64_t dmaOff);
extern uint64_t silo_modem_toc_find_section(uint64_t dmaOff, uint32_t secTag);
extern uint64_t silo_modem_toc_entry_boff(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_modem_toc_entry_m_offset(uint64_t dmaOff, uint32_t entryIdx);
extern uint64_t silo_modem_toc_entry_size(uint64_t dmaOff, uint32_t entryIdx);
extern uint32_t silo_modem_toc_entry_crc(uint64_t dmaOff, uint32_t entryIdx);
extern uint32_t silo_modem_toc_entry_name_word(uint64_t dmaOff, uint32_t entryIdx, uint32_t wordIdx);
/* Pure-Lean 4 Exynos 5400 Boot Stage / SBD SHMEM / SIPCv5 & SIT / SMD1 USB Codec (drivers/modem/SiloModemIpc.lean) */
extern uint64_t silo_modem_ipc_decode_boot_stage(uint32_t raw);
extern uint64_t silo_modem_ipc_sbd_layout(uint64_t shmemBase, uint32_t regionId);
extern uint64_t silo_modem_ipc_build_sbd_rb_desc(uint32_t chId, uint32_t dir, uint32_t linkId,
                                                 uint32_t slots, uint32_t buffSize);
extern uint64_t silo_modem_ipc_build_boot_stage1_hdr(uint64_t imgPhys, uint32_t imgSize, uint32_t bootCmd);
extern uint64_t silo_modem_ipc_build_sit_req(uint32_t msgId, uint32_t token);
extern uint64_t silo_modem_ipc_build_sipc5_hdr(uint32_t chId, uint32_t frameLen);
extern uint64_t silo_modem_ipc_parse_sit_resp(uint32_t rxLen);
extern uint64_t silo_modem_smd1_build_hdr(uint32_t cmdType, uint32_t seq, uint32_t payloadLen, uint32_t crc16);
extern uint64_t silo_modem_smd1_parse_hdr(uint64_t hdrWord);
extern uint64_t silo_modem_smd1_validate_rx(uint32_t frameLen);
extern uint32_t silo_modem_smd1_rx_arg0(uint32_t frameLen);
extern uint64_t silo_modem_smd1_build_info_ack(uint32_t seq, uint64_t spmiSim, uint64_t pcieWord,
                                               uint64_t bar0Word, uint64_t bar2Word,
                                               uint64_t bootErrWord, uint64_t s2mpuWord,
                                               uint64_t tocSummary);
extern uint64_t silo_modem_smd1_build_ack8(uint32_t ackType, uint32_t seq, uint32_t w0, uint32_t w1);
extern uint64_t silo_modem_smd1_toc_ack_begin(uint32_t tocCount, uint32_t validFlags);
extern uint64_t silo_modem_smd1_toc_ack_push(uint32_t slotIdx, uint32_t tag, uint32_t bOff,
                                             uint32_t mOff, uint32_t size, uint32_t crc);
extern uint64_t silo_modem_smd1_toc_ack_finish(uint32_t seq, uint32_t numEntries);
/* Pure-Lean 4 Exynos 5400 Stage-1 BOOT CRC-32 Verifier & Staging Prep (drivers/modem/SiloModemBoot.lean) */
extern uint32_t silo_modem_boot_crc32_word(uint32_t crcIn, uint32_t wordLE, uint32_t nBytes);
extern uint32_t silo_modem_boot_crc32_dma(uint32_t crcIn, uint64_t dmaOff, uint32_t byteLen);
extern uint32_t silo_modem_boot_crc32_match(uint32_t rawSeedFF, uint32_t rawSeed0, uint32_t expectedCrc);
extern uint32_t silo_modem_boot_stage1_check(uint32_t bootSize, uint64_t stage1Phys,
                                             uint64_t cageBase, uint64_t cageSize);
extern uint64_t silo_modem_boot_stage1_desc(uint32_t bootSize, uint64_t stage1Phys, uint32_t bootCmd);
extern uint32_t silo_modem_boot_classify_boot_hdr(uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3);
extern uint32_t silo_modem_udl_pad8(uint32_t len);
extern uint64_t silo_modem_udl_cmd_pair(uint32_t opKind, uint32_t stageId, uint32_t isBoot);
extern uint32_t silo_modem_udl_circ_space(uint32_t qsize, uint32_t head, uint32_t tail);
extern uint32_t silo_modem_udl_circ_usage(uint32_t qsize, uint32_t head, uint32_t tail);
extern uint32_t silo_modem_udl_circ_advance(uint32_t qsize, uint32_t ptr, uint32_t delta);
extern uint64_t silo_modem_pcie0_boot_stage1(uint64_t stage1Phys, uint32_t stage1Size);
extern uint64_t silo_modem_pcie0_boot_stage2_psp(uint64_t pspPhys, uint32_t pspSize);
/* Pure-Lean 4 Pixel SIT Modem Operator & 3GPP SMS-SUBMIT / GSM-7 (drivers/modem/SiloModemControl.lean) */
extern uint64_t silo_modem_sit_build_dial(uint32_t token, uint32_t numLen);
extern uint64_t silo_modem_sit_build_call_ctrl(uint32_t cmdTag, uint32_t token, uint32_t callId);
extern uint64_t silo_modem_sit_build_sms_submit(uint32_t token, uint32_t dstLen, uint32_t msgLen);
extern uint32_t silo_modem_gsm7_unpack(uint32_t rxOff, uint32_t septetCount, uint32_t dstOff);
extern uint64_t silo_modem_sit_parse_sim_and_reg(uint32_t rxLen);
extern uint64_t silo_modem_ctl_validate_smd1(uint32_t rxLen);
/* Pure-Lean 4 Authenticated Encrypted Secret Store (@[secret] + @* + BLAKE3 AEAD + SVL1, drivers/vault/SiloSecretStore.lean) */
extern uint64_t silo_secret_kdf_fingerprint(uint64_t pinPacked, uint64_t pinLen);
extern uint64_t silo_secret_seal_slot(uint64_t pinPacked, uint64_t pinLen,
                                      uint64_t slotId, uint64_t ptLen, uint64_t nonce);
extern uint64_t silo_secret_open_slot(uint64_t pinPacked, uint64_t pinLen, uint64_t expectedSlot);
extern uint32_t silo_secret_zeroize_buf(uint32_t startOff, uint32_t byteLen);
extern uint64_t silo_secret_svl1_validate_rx(uint32_t frameLen);
extern uint32_t silo_secret_svl1_finish_tx(uint32_t cmdType, uint32_t seq, uint32_t payloadLen);
extern uint32_t silo_secret_svl1_build_ack8(uint32_t ackType, uint32_t seq, uint32_t w0, uint32_t w1);
extern uint32_t silo_secret_svl1_build_status_ack(uint32_t seq, uint32_t unlocked,
                                                  uint32_t occupiedMask, uint32_t wipeCount,
                                                  uint32_t keyFp32);
/* Pure-Lean 4 RFC 3261 SIP + SDP + RFC 3550 RTP PCMU VoIP Phone (drivers/phone/SiloSipPhone.lean) */
extern uint32_t silo_sip_ulaw_encode(uint32_t pcm16);
extern uint32_t silo_sip_ulaw_decode(uint32_t ulaw);
extern uint32_t silo_sip_synth_pcm_sample(uint32_t phase, uint32_t freqStep);
extern uint64_t silo_sip_build_invite(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                      uint32_t dstMacHi16, uint32_t dstMacLo32,
                                      uint32_t srcIp, uint32_t dstIp,
                                      uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_ack_or_bye(uint32_t isBye,
                                          uint32_t srcMacHi16, uint32_t srcMacLo32,
                                          uint32_t dstMacHi16, uint32_t dstMacLo32,
                                          uint32_t srcIp, uint32_t dstIp,
                                          uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_parse_response(uint32_t ethLen, uint32_t expectedCallId);
extern uint64_t silo_sip_build_rtp_pcmu(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t dstMacHi16, uint32_t dstMacLo32,
                                        uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                        uint32_t seq, uint32_t ts, uint32_t ssrc, uint32_t toneCode);
extern uint64_t silo_sip_parse_rtp_pcmu(uint32_t ethLen, uint32_t expectedDstPort);
/* Pure-Lean 4 Camera Operations State Machine & Live In-Call OLED UI */
extern uint64_t silo_cam_ops_init(void);
extern uint64_t silo_cam_ops_step(uint64_t state, uint32_t btnId);
extern uint64_t silo_cam_ops_set_status(uint64_t state, uint32_t streamActive, uint32_t csisLock);
extern uint32_t silo_cam_ops_get_field(uint64_t state, uint32_t fieldId);
extern uint32_t silo_call_ui_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_call_ui_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_call_ui_draw_btn(uint32_t btnId, uint32_t pressed, uint32_t active);
extern lean_obj_res silo_call_ui_draw(uint32_t callState, uint32_t routeMode,
                                      uint64_t dialBuf, uint32_t dialLen,
                                      uint32_t elapsedSec, uint32_t rtpPkts,
                                      uint32_t vuLevel, uint32_t flags,
                                      uint32_t pressedBtn);
/* Pure-Lean 4 Radio & Net Dashboard UI (drivers/ui/SiloRadioUi.lean) */
extern uint32_t silo_radio_hit_test(uint32_t x, uint32_t y);
extern uint64_t silo_radio_btn_bounds(uint32_t btnId);
extern lean_obj_res silo_radio_draw_btn(uint32_t btnId, uint32_t pressed);
extern lean_obj_res silo_radio_draw(uint32_t netIp, uint32_t httpStatus, uint32_t netPkts,
                                    uint64_t wifiWord, uint64_t modemWord,
                                    uint32_t s2mpuMode, uint32_t pressedBtn);

/* Assembly helpers from pixel_boot.S */
extern uint64_t el2_enable_dit(void);
extern void el2_enable_mmu_caches(uint64_t l1_phys, uint64_t tcr_el2);
extern void el2_dcache_clean_range(uint64_t start, uint64_t size);
extern void el2_dcache_civac_range(uint64_t start, uint64_t size);
extern void el2_install_stage2(uint64_t l1_phys, uint64_t vtcr);
extern void el2_enter_el1(uint64_t entry, uint64_t sp_el1, uint64_t arg0, uint64_t arg1);
extern void el2_psci_system_off(void);
extern uint64_t el2_smc4_raw(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3);
extern uint32_t el2_probe_read32(uint64_t addr);
extern uint32_t el2_probe_write32(uint64_t addr, uint32_t val);
struct el2_guard_ctx {
    uint64_t x19_to_x28[10];
    uint64_t fp;
    uint64_t lr;
    uint64_t sp;
    uint64_t daif;
    uint64_t trapped;
    uint64_t vec_kind;
    uint64_t esr;
    uint64_t elr;
    uint64_t far;
    uint64_t spsr;
    uint64_t fault_lr;
    uint64_t fault_sp;
};
_Static_assert(sizeof(struct el2_guard_ctx) == 176u, "el2_guard_ctx size mismatch");
_Static_assert(offsetof(struct el2_guard_ctx, sp) == 96u, "sp offset mismatch");
_Static_assert(offsetof(struct el2_guard_ctx, trapped) == 112u, "trapped offset mismatch");
_Static_assert(offsetof(struct el2_guard_ctx, fault_sp) == 168u, "fault_sp offset mismatch");
extern int el2_guard_enter(struct el2_guard_ctx * ctx) __attribute__((returns_twice));
extern void el2_guard_leave(struct el2_guard_ctx * ctx);
extern uint64_t el2_guard_is_active(void);
extern void el2_debug_trigger_udf(void);
void el2_panic_ext(uint64_t esr, uint64_t elr, uint64_t far,
                   uint64_t lr, uint64_t sp, uint64_t vec_kind);
static void silo_fault_record(uint32_t vec_kind, uint32_t subsys, uint32_t op,
                              uint64_t esr, uint64_t elr, uint64_t far,
                              uint64_t lr, uint64_t sp, uint64_t aux);
static int el2_guard_exec_u64(uint32_t subsys, uint32_t op,
                              uint64_t (*fn)(uint64_t, uint32_t),
                              uint64_t a0, uint32_t a1, uint64_t * out);
static int      g_usb_online      = 0;
static volatile uint64_t g_guard_mmio_addr = 0ULL;
static uint32_t g_el2_safe_probe  = 0u;
lean_obj_res el2_delay_ms(uint64_t ms);

extern const uint8_t _blob_vm_start[];
extern const uint8_t _blob_vm_end[];

static struct hw_info g_hw;
static uint64_t g_arena_base = 0;
static uint64_t g_secret_addr = 0;
static uint64_t g_shared_base = 0;
static uint64_t g_guest_base = 0;
static volatile uint64_t g_silo_secret_canary __attribute__((aligned(4096))) = 0;
static uint32_t g_s2mpu_smpt_64k[2048] __attribute__((aligned(8192)));
static uint32_t g_modem_smpt_64k[2048] __attribute__((aligned(8192)));
static uint32_t g_modem_ipc_smpt_64k[2048] __attribute__((aligned(8192)));
static uint32_t g_wifi_smpt_64k[2048]  __attribute__((aligned(8192)));
static uint32_t g_cam_smpt_64k[2048]   __attribute__((aligned(8192)));
static uint64_t g_el2_mmu_l1[512] __attribute__((aligned(4096)));

static uint32_t g_qemu_pcie0_phy    = 0u;
static uint32_t g_qemu_pcie1_phy    = 0u;
static uint32_t g_qemu_ispfe_status = 0u;

uint64_t el2_smc4(uint64_t fid, uint64_t a1, uint64_t a2, uint64_t a3) {
    if (g_hw.is_qemu_virt) {
        if (fid == 0x82000504ULL) {
            if (a1 == 0x15463EC4ULL) {
                g_qemu_pcie0_phy = (g_qemu_pcie0_phy & ~(uint32_t)a2) | ((uint32_t)a3 & (uint32_t)a2);
                return 0ULL;
            }
            if (a1 == 0x15463EC8ULL) {
                g_qemu_pcie1_phy = (g_qemu_pcie1_phy & ~(uint32_t)a2) | ((uint32_t)a3 & (uint32_t)a2);
                return 0ULL;
            }
            if (a1 == 0x15462480ULL) {
                g_qemu_ispfe_status = (a3 & 1ULL) ? 0xFu : 0u;
                return 0ULL;
            }
        }
        return 0ULL;
    }
    return el2_smc4_raw(fid, a1, a2, a3);
}

static void init_el2_mmu_caches(void) {
    /* 1 GiB identity blocks across 0..512 GiB:
     * L1[0] (0x0000_0000..0x3FFF_FFFF): Device-nGnRnE (Tensor G4 MMIO + QEMU PL011)
     * L1[1] (0x4000_0000..0x7FFF_FFFF): Normal RAM on QEMU virt; Device-nGnRnE (PCIe0/1 CFG0) on Pixel!
     * L1[2..15] (0x8000_0000..0x3_FFFF_FFFF): Normal WB-WA Inner Shareable (Pixel RAM + OLED FB) */
    for (uint64_t i = 0; i < 512; i++) g_el2_mmu_l1[i] = 0;
    g_el2_mmu_l1[0] = 0x0040000000000401ULL; /* AttrIdx=0 (Device-nGnRnE), AF=1, XN=1, Block */
    for (uint64_t i = 1; i < 16; i++) {
        g_el2_mmu_l1[i] = (i << 30) | 0x0000000000000705ULL; /* AttrIdx=1 (WB-WA), SH=IS, AF=1, Block */
    }
    if (!g_hw.is_qemu_virt) {
        /* Tensor G4 DRAM starts at 0x8000_0000; 0x4000_0000..0x7FFF_FFFF is PCIe0/1 outbound CFG0/MMIO */
        g_el2_mmu_l1[1] = 0x40000000ULL | 0x0040000000000401ULL; /* AttrIdx=0 Device-nGnRnE, AF=1, XN=1 */
    }
    uint64_t mmfr0 = 0;
    __asm__ __volatile__("mrs %0, id_aa64mmfr0_el1" : "=r"(mmfr0));
    uint64_t pa_range = mmfr0 & 0x7ULL;
    if (pa_range > 5) pa_range = 5;
    /* TCR_EL2 (E2H=0): T0SZ=25 (39b VA), IRGN0=WBWA, ORGN0=WBWA, SH0=IS, TG0=4K, PS=pa_range, RES1(31,23) */
    uint64_t tcr = 0x80803519ULL | (pa_range << 16);
    el2_enable_mmu_caches((uint64_t)(uintptr_t)g_el2_mmu_l1, tcr);
}

/* ============================================================================
 * Dual Console: PL011 UART (QEMU) + 2x Scaled OLED Framebuffer (Pixel 9 Pro XL)
 * Placed cleanly below the punch-hole camera (y >= 170) with 78-col width.
 * ============================================================================ */
#define FB_SCALE     2u
#define FB_MARGIN_X  40u
#define FB_MARGIN_Y  200u
#define FB_BG        0xFF0A101Du
#define FB_GREEN     0xFF00FF9Cu
#define FB_AMBER     0xFFFFD166u
#define FB_RED       0xFFFF5C5Cu
#define FB_WHITE     0xFFE6EDF3u
#define FB_CYAN      0xFF5CE1E6u

static uint32_t g_fb_x = FB_MARGIN_X;
static uint32_t g_fb_y = FB_MARGIN_Y;
static uint32_t g_fb_fg = FB_WHITE;
static uint32_t g_fb_max_y = 0; /* 0 = full fb_height; set to 2720 in Shell SYS tab */

static void fb_putpixel(uint32_t x, uint32_t y, uint32_t argb) {
    if (!g_hw.fb_base || x >= g_hw.fb_width || y >= g_hw.fb_height) return;
    volatile uint32_t * row = (volatile uint32_t *)(uintptr_t)(g_hw.fb_base + (uint64_t)y * g_hw.fb_stride);
    row[x] = argb;
}

static void fb_fill_rect(uint32_t x0, uint32_t y0, uint32_t w, uint32_t h, uint32_t argb) {
    if (!g_hw.fb_base || w == 0 || h == 0) return;
    if (x0 >= g_hw.fb_width || y0 >= g_hw.fb_height) return;
    uint32_t x1 = x0 + w; if (x1 > g_hw.fb_width) x1 = g_hw.fb_width;
    uint32_t y1 = y0 + h; if (y1 > g_hw.fb_height) y1 = g_hw.fb_height;
    uint64_t pair = ((uint64_t)argb << 32) | (uint64_t)argb;
    for (uint32_t y = y0; y < y1; y++) {
        uint32_t * row = (uint32_t *)(uintptr_t)(g_hw.fb_base + (uint64_t)y * g_hw.fb_stride);
        uint32_t x = x0;
        if ((x & 1u) && x < x1) { row[x++] = argb; }
        uint64_t * row64 = (uint64_t *)(uintptr_t)&row[x];
        uint32_t pairs = (x1 - x) >> 1;
        for (uint32_t p = 0; p < pairs; p++) row64[p] = pair;
        x += pairs << 1;
        if (x < x1) row[x] = argb;
    }
}

static void fb_clear(uint32_t argb) {
    if (!g_hw.fb_base) return;
    fb_fill_rect(0, 0, g_hw.fb_width, g_hw.fb_height, argb);
    /* Emerald top accent bar cleanly below punch-hole camera */
    if (g_hw.fb_width > 2u * FB_MARGIN_X) {
        fb_fill_rect(FB_MARGIN_X, 156u, g_hw.fb_width - 2u * FB_MARGIN_X, 20u, FB_GREEN);
    }
    g_fb_x = FB_MARGIN_X;
    g_fb_y = FB_MARGIN_Y;
}

/* Narrow framebuffer externs called by SiloPhoneUi.lean */
lean_obj_res el2_fb_fill_rect(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t color) {
    fb_fill_rect(x, y, w, h, color);
    return lean_box(0);
}

lean_obj_res el2_fb_draw_char(uint32_t x, uint32_t y, uint32_t ch,
                              uint32_t scale, uint32_t fg, uint32_t bg) {
    if (!g_hw.fb_base || scale == 0) return lean_box(0);
    uint8_t idx = (ch >= 32u && ch <= 126u) ? (uint8_t)(ch - 32u) : 0u;
    for (uint32_t row = 0; row < 8u; row++) {
        uint8_t bits = font8x8[idx][row];
        for (uint32_t col = 0; col < 8u; col++) {
            uint32_t color = (bits & (0x80u >> col)) ? fg : bg;
            for (uint32_t sy = 0; sy < scale; sy++) {
                uint32_t py = y + row * scale + sy;
                if (py >= g_hw.fb_height) continue;
                uint32_t * dst = (uint32_t *)(uintptr_t)(
                    g_hw.fb_base + (uint64_t)py * g_hw.fb_stride);
                for (uint32_t sx = 0; sx < scale; sx++) {
                    uint32_t px = x + col * scale + sx;
                    if (px < g_hw.fb_width) dst[px] = color;
                }
            }
        }
    }
    return lean_box(0);
}

static uint32_t g_dpp_ch_found = 0xFFFFFFFFu;
static uint32_t g_dpp_in_ctrl = 0;

static void decon_trigger_update(void) {
    /* Exact cal_9865/decon_reg.c decon_reg_update_req_and_unmask sequence on DECON0 (0x19470000) */
    if (!g_hw.decon_base) return;
    volatile uint32_t * trig = (volatile uint32_t *)(uintptr_t)(g_hw.decon_base + 0x0030ULL);
    volatile uint32_t * shd  = (volatile uint32_t *)(uintptr_t)(g_hw.decon_base + 0x0050ULL);

    /* 1. Request global + window shadow register update */
    *shd = (1u << 31) | 0x3FFFu;
    __asm__ __volatile__("dsb sy" ::: "memory");

    /* 2. Unmask HW trigger: CLEAR HW_TRIG_MASK_DECON (bit 4), SET HW_TRIG_EN (bit 0) */
    uint32_t tc = *trig;
    tc = (tc & ~(1u << 4)) | (1u << 0);
    *trig = tc;
    __asm__ __volatile__("dsb sy" ::: "memory");

    /* 3. Poll briefly (~16ms = 1 frame via CNTPCT_EL0) for HW TE trigger to clear SHD_REG_UP_REQ */
    uint64_t freq = 0, t0 = 0, now = 0;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(freq));
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(t0));
    uint64_t limit = (freq > 0) ? (freq / 60ULL) : 400000ULL;
    do {
        if (*shd == 0) return;
        __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
    } while (now - t0 < limit);

    /* 4. Fallback: pulse SW trigger (SW_TRIG_EN | SW_TRIG_DET_EN, clear HW_TRIG_EN) */
    tc = (*trig & ~(1u << 0)) | (1u << 8) | (1u << 1);
    *trig = tc;
    __asm__ __volatile__("dsb sy" ::: "memory");
}

static void fb_flush(void) {
    if (!g_hw.fb_base) return;
    uint64_t bytes = (uint64_t)g_hw.fb_height * g_hw.fb_stride;
    if (g_hw.fb_size && bytes > g_hw.fb_size) bytes = g_hw.fb_size;
    el2_dcache_clean_range(g_hw.fb_base, bytes);
    decon_trigger_update();
}

static void fb_flush_rows(uint32_t y0, uint32_t h) {
    if (!g_hw.fb_base || y0 >= g_hw.fb_height || h == 0) return;
    if (y0 + h > g_hw.fb_height) h = g_hw.fb_height - y0;
    uint64_t start = g_hw.fb_base + (uint64_t)y0 * g_hw.fb_stride;
    uint64_t bytes = (uint64_t)h * g_hw.fb_stride;
    el2_dcache_clean_range(start, bytes);
    decon_trigger_update();
}

/* Scan Tensor DPUF0 (0x1990_0000..0x1990_6000) and DPUF1 (0x19D0_0000..0x19D0_6000)
 * using exact cal_9865/regs-dpp.h offsets (RDMA_BASEADDR_P0=0x40, RDMA_IMG_SIZE=0x1C, etc.). */
static void probe_tensor_splash_dpp(void) {
    static const uint64_t bases[2] = { 0x19900000ULL, 0x19D00000ULL };
    for (int b = 0; b < 2; b++) {
        for (uint32_t ch = 0; ch < 7; ch++) {
            uint64_t dpp = bases[b] + ((uint64_t)ch << 12);
            uint32_t addr = *(volatile uint32_t *)(uintptr_t)(dpp + 0x0040ULL);
            uint32_t img  = *(volatile uint32_t *)(uintptr_t)(dpp + 0x001CULL);
            uint32_t w    = img & 0xFFFFu;
            uint32_t h    = img >> 16;
            if (addr >= 0x80000000u && w >= 320 && w <= 4096 && h >= 320 && h <= 4096) {
                uint32_t src_w  = *(volatile uint32_t *)(uintptr_t)(dpp + 0x0010ULL) & 0xFFFFFFu;
                uint32_t stride = *(volatile uint32_t *)(uintptr_t)(dpp + 0x0050ULL);
                g_dpp_ch_found = (uint32_t)(b * 16 + ch);
                g_dpp_in_ctrl  = *(volatile uint32_t *)(uintptr_t)(dpp + 0x0008ULL);
                g_hw.dpp0_base = dpp;
                g_hw.fb_base   = (uint64_t)addr;
                g_hw.fb_width  = w;
                g_hw.fb_height = h;
                if (stride & (1u << 31)) {
                    g_hw.fb_stride = stride & 0xFFFFFFu;
                } else {
                    g_hw.fb_stride = (src_w >= w ? src_w : w) * 4u;
                }
                g_hw.fb_size = (uint64_t)g_hw.fb_height * g_hw.fb_stride;
                return;
            }
        }
    }
    /* Fallback to Tensor ABL default splash address */
    g_hw.fb_base   = 0xFAC00000ULL;
    g_hw.fb_width  = 1344;
    g_hw.fb_height = 2992;
    g_hw.fb_stride = 1344 * 4;
    g_hw.fb_size   = (uint64_t)g_hw.fb_height * g_hw.fb_stride;
}

static void fb_putc(char c) {
    if (!g_hw.fb_base) return;
    if (c == '\r') return;
    if (c == '\n') {
        g_fb_x = FB_MARGIN_X;
        g_fb_y += (8u * FB_SCALE) + 6u;
        return;
    }
    if (g_fb_x + (8u * FB_SCALE) + FB_MARGIN_X > g_hw.fb_width) {
        g_fb_x = FB_MARGIN_X;
        g_fb_y += (8u * FB_SCALE) + 6u;
    }
    uint32_t max_y = (g_fb_max_y > 0 && g_fb_max_y < g_hw.fb_height) ? g_fb_max_y : g_hw.fb_height;
    if (g_fb_y + (8u * FB_SCALE) >= max_y) return;

    uint8_t idx = (c >= 32 && c <= 126) ? (uint8_t)(c - 32) : 0;
    for (uint32_t row = 0; row < 8; row++) {
        uint8_t bits = font8x8[idx][row];
        for (uint32_t col = 0; col < 8; col++) {
            uint32_t color = (bits & (0x80u >> col)) ? g_fb_fg : FB_BG;
            for (uint32_t sy = 0; sy < FB_SCALE; sy++) {
                for (uint32_t sx = 0; sx < FB_SCALE; sx++) {
                    fb_putpixel(g_fb_x + col * FB_SCALE + sx, g_fb_y + row * FB_SCALE + sy, color);
                }
            }
        }
    }
    g_fb_x += 8u * FB_SCALE;
}

static void uart_putc(char c) {
    if (!g_hw.uart_pl011_base) return;
    volatile uint32_t * dr = (volatile uint32_t *)(uintptr_t)(g_hw.uart_pl011_base + 0x00);
    volatile uint32_t * fr = (volatile uint32_t *)(uintptr_t)(g_hw.uart_pl011_base + 0x18);
    while (*fr & (1u << 5)) {}
    *dr = (uint32_t)(uint8_t)c;
}

/* USB-C Bulk IN console ring buffer + boot log replay buffer */
#define USB_TX_RING_SIZE 8192u
static char g_usb_tx_ring[USB_TX_RING_SIZE];
static uint32_t g_usb_tx_head = 0;
static uint32_t g_usb_tx_tail = 0;
static char g_boot_log[USB_TX_RING_SIZE];
static uint32_t g_boot_log_len = 0;
static int g_capture_boot_log = 1;
static int g_con_to_usb = 1;

static void usb_ring_push(char c) {
    uint32_t next = (g_usb_tx_head + 1u) & (USB_TX_RING_SIZE - 1u);
    if (next == g_usb_tx_tail) {
        g_usb_tx_tail = (g_usb_tx_tail + 1u) & (USB_TX_RING_SIZE - 1u); /* drop oldest */
    }
    g_usb_tx_ring[g_usb_tx_head] = c;
    g_usb_tx_head = next;
}

static void usb_ring_replay_boot_log(void) {
    g_usb_tx_head = 0;
    g_usb_tx_tail = 0;
    for (uint32_t i = 0; i < g_boot_log_len; i++) {
        usb_ring_push(g_boot_log[i]);
    }
    usb_ring_push('\n');
    usb_ring_push('<'); usb_ring_push('E'); usb_ring_push('O'); usb_ring_push('F'); usb_ring_push('>'); usb_ring_push('\n');
}

static void usb_tx_drain_chunk(void) {
    if (g_usb_tx_head == g_usb_tx_tail) return;
    uint64_t word = 0;
    uint64_t n = 0;
    uint32_t t = g_usb_tx_tail;
    while (t != g_usb_tx_head && n < 8ULL) {
        word |= ((uint64_t)(uint8_t)g_usb_tx_ring[t]) << (n * 8ULL);
        t = (t + 1u) & (USB_TX_RING_SIZE - 1u);
        n++;
    }
    if (n > 0 && silo_usb_tx_word(word, n) != 0) {
        g_usb_tx_tail = t;
    }
}

/* ============================================================================
 * Static Beeper Messaging State & Narrow Callbacks (SiloBeeper.lean)
 * ============================================================================ */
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
static uint32_t g_beeper_rx_need = 0;
static uint32_t g_beeper_tx_seq = 1;
static uint32_t g_beeper_flags = 0;
static uint32_t g_beeper_total_unread = 0;
static uint32_t g_beeper_sel_slot = 0;
static uint32_t g_beeper_last_reply = 0xFFu;
static uint32_t g_beeper_pressed = 0xFFu;
static uint32_t g_beeper_rx_from_wifi = 0u;
static void beeper_wifi_send_sbp1(const uint8_t * sbp, uint32_t sbp_len);
static int      g_hapt_online = 0;

uint32_t el2_beeper_rx_read8(uint32_t idx) {
    return (idx < 64u) ? (uint32_t)g_beeper_rx_buf[idx] : 0u;
}

uint64_t el2_beeper_slot_meta(uint32_t slot) {
    if (slot >= 4u || !g_beeper_slots[slot].present) return 0ULL;
    const beeper_slot_t * s = &g_beeper_slots[slot];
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
static int beeper_rx_feed_byte(uint8_t b, int * ui_need_redraw) {
    if (g_beeper_rx_pos == 0u) {
        if (b != 0xBEu) return 0; /* Not SBP1 -> fall through to 'F'/'P'/'U'/'B'/'H' */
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
                beeper_slot_t * s = &g_beeper_slots[slot];
                s->present = 1u;
                s->network = g_beeper_rx_buf[8 + 1];
                s->unread  = g_beeper_rx_buf[8 + 2];
                s->hour    = g_beeper_rx_buf[8 + 3];
                s->minute  = g_beeper_rx_buf[8 + 4];
                s->flags   = (uint8_t)flags;
                for (int i = 0; i < 16; i++) s->sender[i]  = (char)g_beeper_rx_buf[8 + 6 + i];
                for (int i = 0; i < 32; i++) s->preview[i] = (char)g_beeper_rx_buf[8 + 22 + i];
                if (((vr >> 48) & 1ULL) && g_hapt_online && !g_hw.is_qemu_virt) {
                    (void)silo_haptics_beep();
                }
                *ui_need_redraw = 1;
            } else if (mtype == 2u) { /* MSG_SYNC_STATUS */
                g_beeper_total_unread = g_beeper_rx_buf[8 + 0];
                if (flags & 0x02u) g_beeper_flags |= 0x02u; else g_beeper_flags &= ~0x02u;
                *ui_need_redraw = 1;
            } else if (mtype == 7u) { /* MSG_PING -> reply ACK over USB-C (and Wi-Fi 7 UDP/5110 if wireless!) */
                uint32_t sseq = g_beeper_tx_seq++;
                uint64_t ah = silo_beeper_encode_ack_hdr(7u, seq, 0u, sseq);
                uint64_t ap = silo_beeper_encode_ack_pay(7u, seq, 0u);
                beeper_usb_push_word(ah, 8u);
                beeper_usb_push_word(ap, 4u);
                if (g_beeper_rx_from_wifi) {
                    uint8_t ack12[12];
                    for (uint32_t i = 0u; i < 8u; i++) ack12[i] = (uint8_t)((ah >> (i * 8u)) & 0xFFULL);
                    for (uint32_t i = 0u; i < 4u; i++) ack12[8u + i] = (uint8_t)((ap >> (i * 8u)) & 0xFFULL);
                    beeper_wifi_send_sbp1(ack12, 12u);
                }
            }
        }
    }
    return 1;
}

/* ============================================================================
 * Beeper QWERTY Compose Bar & SBP1 MSG_COMPOSE_REPLY (type = 4) TX Helper
 * ============================================================================ */
static void fb_draw_str_scaled(uint32_t x, uint32_t y, const char * s, uint32_t scale,
                               uint32_t fg, uint32_t bg) {
    uint32_t cx = x;
    while (*s) {
        (void)el2_fb_draw_char(cx, y, (uint32_t)(uint8_t)(*s++), scale, fg, bg);
        cx += 8u * scale;
    }
}

static void beeper_draw_compose_pill(void) {
    /* Overlay a clear clickable "[ QWERTY COMPOSE ]" trigger pill on right side of status strip */
    fb_fill_rect(860u, 1676u, 420u, 100u, 0xFF0D2E38u);
    fb_fill_rect(860u, 1676u, 420u, 3u, FB_CYAN);
    fb_fill_rect(860u, 1773u, 420u, 3u, FB_CYAN);
    fb_fill_rect(860u, 1676u, 3u, 100u, FB_CYAN);
    fb_fill_rect(1277u, 1676u, 3u, 100u, FB_CYAN);
    fb_draw_str_scaled(892u, 1714u, "QWERTY COMPOSE", 3u, FB_CYAN, 0xFF0D2E38u);
}

static void beeper_draw_compose_bar(uint32_t slot, const char * buf, uint32_t len) {
    /* Input bar sits cleanly at y = 1732..1844 between inbox cards (<=1628) and QWERTY (1860..2716) */
    fb_fill_rect(48u, 1732u, 1248u, 112u, 0xFF10192Bu);
    fb_fill_rect(48u, 1732u, 1248u, 3u, FB_CYAN);
    fb_fill_rect(48u, 1841u, 1248u, 3u, FB_CYAN);
    fb_fill_rect(48u, 1732u, 3u, 112u, FB_CYAN);
    fb_fill_rect(1293u, 1732u, 3u, 112u, FB_CYAN);
    /* Close [X] button on the right (x = 1170..1286) */
    fb_fill_rect(1170u, 1744u, 116u, 88u, 0xFF381218u);
    fb_draw_str_scaled(1212u, 1772u, "X", 4u, FB_RED, 0xFF381218u);
    /* Slot prefix + composed text + cursor */
    char hdr[8] = { 'S', (char)('0' + (slot & 3u)), '>', ' ', 0, 0, 0, 0 };
    fb_draw_str_scaled(68u, 1776u, hdr, 3u, FB_GREEN, 0xFF10192Bu);
    uint32_t start = (len > 36u) ? (len - 36u) : 0u;
    uint32_t cx = 164u;
    for (uint32_t i = start; i < len && cx + 24u < 1156u; i++) {
        (void)el2_fb_draw_char(cx, 1776u, (uint32_t)(uint8_t)buf[i], 3u, FB_WHITE, 0xFF10192Bu);
        cx += 24u;
    }
    if (cx + 16u < 1156u) {
        fb_fill_rect(cx, 1774u, 14u, 28u, FB_GREEN);
    }
}

/* Forward declaration — implemented below after Wi-Fi 7 & SVL1 buffers */
static void beeper_send_composed_reply(uint32_t slot, const char * text, uint32_t len);

/* ============================================================================
 * Pure-Lean Networking Stack (SNT1 0x53 0x4E + Active DNS/TCP/HTTP Client)
 * ============================================================================ */
static uint8_t  g_net_rx_buf[1600];
static uint8_t  g_net_tx_buf[1600];
static uint32_t g_net_rx_pos  = 0;
static uint32_t g_net_rx_need = 0;
static uint32_t g_net_rx_pkts = 0;
static uint32_t g_net_tx_pkts = 0;

/* Track 2A Active DNS + TCP/HTTP Client State (feeds SiloRadioUi Card 1) */
static uint32_t g_net_fetch_stage   = 0; /* 0=IDLE, 1=WAIT_DNS, 2=SYN_SENT, 3=ESTABLISHED, 4=FIN_WAIT */
static uint32_t g_net_host_tag      = 0; /* 0=example.com, 1=api.ipify.org, 2=cloudflare.com */
static uint32_t g_net_dns_txid      = 0x5110u;
static uint32_t g_net_resolved_ip   = 0; /* Big-endian IPv4 */
static uint32_t g_net_local_port    = 51100u;
static uint32_t g_net_local_iss     = 0x10203040u;
static uint32_t g_net_http_status   = 0; /* 200, 301, 404 */
static char     g_net_http_preview[49];

static void usb_push_str(const char * s) {
    while (*s) usb_ring_push(*s++);
}

static void usb_push_hex64(uint64_t v) {
    static const char hex[] = "0123456789abcdef";
    usb_ring_push('0'); usb_ring_push('x');
    for (int i = 60; i >= 0; i -= 4) usb_ring_push(hex[(v >> i) & 0xFULL]);
}

static void usb_push_dec(uint64_t v) {
    char buf[24];
    int i = 0;
    if (v == 0ULL) { usb_ring_push('0'); return; }
    while (v > 0ULL && i < 23) { buf[i++] = (char)('0' + (v % 10ULL)); v /= 10ULL; }
    while (i > 0) usb_ring_push(buf[--i]);
}

static void usb_push_ipv4(uint32_t ip) {
    usb_push_dec((ip >> 24) & 0xFFu); usb_ring_push('.');
    usb_push_dec((ip >> 16) & 0xFFu); usb_ring_push('.');
    usb_push_dec((ip >> 8)  & 0xFFu); usb_ring_push('.');
    usb_push_dec(ip & 0xFFu);
}

static void usb_push_mac6(uint32_t hi16, uint32_t lo32) {
    static const char hx[] = "0123456789abcdef";
    uint8_t b[6] = {
        (uint8_t)((hi16 >> 8) & 0xFFu), (uint8_t)(hi16 & 0xFFu),
        (uint8_t)((lo32 >> 24) & 0xFFu), (uint8_t)((lo32 >> 16) & 0xFFu),
        (uint8_t)((lo32 >> 8) & 0xFFu),  (uint8_t)(lo32 & 0xFFu)
    };
    for (uint32_t i = 0u; i < 6u; i++) {
        if (i > 0u) usb_ring_push(':');
        usb_ring_push(hx[b[i] >> 4]);
        usb_ring_push(hx[b[i] & 0xFu]);
    }
}

uint32_t el2_net_rx_read8(uint32_t idx) {
    return (idx < 1600u) ? (uint32_t)g_net_rx_buf[idx] : 0u;
}
uint32_t el2_net_tx_read8(uint32_t idx) {
    return (idx < 1600u) ? (uint32_t)g_net_tx_buf[idx] : 0u;
}
lean_obj_res el2_net_tx_write8(uint32_t idx, uint32_t val) {
    if (idx < 1600u) g_net_tx_buf[idx] = (uint8_t)(val & 0xFFu);
    return lean_box(0);
}

static void net_tx_push_buf(uint32_t tx_len) {
    if (tx_len > 512u) tx_len = 512u;
    for (uint32_t i = 0; i < tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    g_net_tx_pkts++;
}

/* Triggered by USB ASCII command 'W' OR Track 2C SiloRadioUi button 0 ('FETCH WEB') */
static void net_start_web_fetch(uint32_t host_tag) {
    g_net_host_tag    = host_tag % 3u;
    g_net_dns_txid    = (g_net_dns_txid + 1u) & 0xFFFFu;
    g_net_local_port  = 51100u + (g_net_dns_txid & 0xFFu);
    g_net_local_iss  += 0x10001u;
    g_net_resolved_ip = 0u;
    g_net_http_status = 0u;
    g_net_http_preview[0] = '\0';
    uint32_t tx_len = (uint32_t)silo_net_build_dns_query(g_net_dns_txid, g_net_host_tag);
    if (tx_len >= 8u && tx_len <= 512u) {
        g_net_fetch_stage = 1u; /* WAIT_DNS */
        net_tx_push_buf(tx_len);
    }
}

/* Feed one byte from EP1 OUT; returns 1 if consumed by SNT1 multiplexer, 0 otherwise. */
static int net_rx_feed_byte(uint8_t b, int * ui_need_redraw) {
    if (g_net_rx_pos == 0u) {
        if (b != 0x53u) return 0; /* Not 'S' -> fall through to ASCII cmds */
        g_net_rx_buf[0] = b;
        g_net_rx_pos = 1u;
        g_net_rx_need = 8u;
        return 1;
    }
    if (g_net_rx_pos == 1u && b != 0x4Eu) {
        g_net_rx_pos = 0u;
        g_net_rx_need = 0u;
        return 0; /* Stray 'S' not followed by 'N' */
    }
    if (g_net_rx_pos < 512u) g_net_rx_buf[g_net_rx_pos++] = b;
    if (g_net_rx_pos == 6u) {
        uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
        if (plen > 504u) { g_net_rx_pos = 0u; g_net_rx_need = 0u; return 1; }
        g_net_rx_need = 8u + plen;
    }
    if (g_net_rx_pos >= g_net_rx_need) {
        uint32_t flen = g_net_rx_pos;
        g_net_rx_pos = 0u;
        g_net_rx_need = 0u;

        /* 1. Active DNS Reply? */
        if (g_net_fetch_stage == 1u) {
            uint64_t dns = silo_net_parse_dns_reply(flen, g_net_dns_txid);
            if (dns >> 32) {
                g_net_resolved_ip = (uint32_t)(dns & 0xFFFFFFFFULL);
                g_net_rx_pkts++;
                uint32_t syn_len = (uint32_t)silo_net_build_tcp_syn(
                    g_net_resolved_ip, 80u, g_net_local_port, g_net_local_iss);
                if (syn_len >= 8u && syn_len <= 512u) {
                    g_net_fetch_stage = 2u; /* SYN_SENT */
                    net_tx_push_buf(syn_len);
                }
                if (ui_need_redraw) *ui_need_redraw = 1;
                return 1;
            }
        }
        /* 2. Active TCP Client Reply (SYN_SENT=1, ESTABLISHED=2, FIN_WAIT=3)? */
        if (g_net_fetch_stage >= 2u && g_net_fetch_stage <= 4u) {
            uint32_t tcp_st = (g_net_fetch_stage - 1u) | (g_net_host_tag << 8);
            uint64_t tr = silo_net_handle_tcp_rx(flen, g_net_resolved_ip, g_net_local_port,
                                                 g_net_local_iss + 1u, tcp_st);
            if (tr >> 63) {
                uint32_t next_st = (uint32_t)((tr >> 56) & 0xFULL);
                uint32_t hstat   = (uint32_t)((tr >> 44) & 0xFFFULL);
                uint32_t tx_len  = (uint32_t)((tr >> 32) & 0xFFFULL);
                g_net_rx_pkts++;
                if (hstat != 0u) {
                    g_net_http_status = hstat;
                    uint64_t span = silo_net_http_payload_span(flen);
                    uint32_t poff = (uint32_t)(span & 0xFFFFFFFFULL);
                    uint32_t plen = (uint32_t)(span >> 32);
                    uint32_t n = (plen < 48u) ? plen : 48u;
                    for (uint32_t i = 0; i < n && (poff + i) < 512u; i++) {
                        uint8_t c = g_net_rx_buf[poff + i];
                        g_net_http_preview[i] = (c >= 0x20u && c <= 0x7Eu) ? (char)c : ' ';
                    }
                    g_net_http_preview[n] = '\0';
                }
                if (tx_len >= 8u && tx_len <= 512u) net_tx_push_buf(tx_len);
                g_net_fetch_stage = (next_st >= 4u) ? 0u : (next_st + 1u);
                if (ui_need_redraw) *ui_need_redraw = 1;
                return 1;
            }
        }
        /* 3. Passive SNT1 server (HELLO_REQ, ICMP Ping, UDP Echo, TCP Probe) */
        uint64_t r = silo_net_handle_snt1_frame(flen);
        if (r >> 63) {
            uint32_t tx_len = (uint32_t)((r >> 32) & 0xFFFFULL);
            g_net_rx_pkts++;
            net_tx_push_buf(tx_len);
        }
    }
    return 1;
}

/* ============================================================================
 * SWF1 (0x57 0x46 "WF") USB-C Wi-Fi Inspector/Loader State & Handler
 * ============================================================================ */
static uint64_t g_wifi_pcie_word  = 0ULL;
static uint64_t g_wifi_bar_word   = 0ULL;
static uint64_t g_wifi_erom_word  = 0ULL;
static uint64_t g_wifi_s2mpu_word = 0ULL;
static uint64_t g_wifi_tcm_word   = 0ULL;
static uint64_t g_wifi_arm_core   = 0ULL;
static uint64_t g_wifi_pcie2_core = 0ULL;
static uint64_t g_wifi_d11_core   = 0ULL;
static uint64_t g_wifi_sysmem_core = 0ULL;
static uint32_t g_wifi_chip_id    = 0u;
static uint32_t g_wifi_caps       = 0u;
static uint32_t g_swf_rx_pos      = 0u;
static uint32_t g_swf_rx_need     = 0u;

/* Track WF-C: Live BCM4390 PCIE_SHARED_VERSION_7 Host DMA 5-Ring & IOCTL State
 * Placed at 0x84000000 (2 MiB aligned, guaranteed Non-Secure primary DRAM, disjoint from EL2 & FDT) */
#define WIFI_DMA_BASE 0x84000000ULL
static uint32_t g_wifi_booted          = 0u;
static uint32_t g_wifi_ringmem_ptr     = 0u;
static uint32_t g_wifi_h2d_widx_tcm    = 0u;
static uint32_t g_wifi_d2h_widx_tcm    = 0u;
static uint32_t g_wifi_d2h_ridx_tcm    = 0u;
static uint32_t g_wifi_dma_idx         = 0u;
static uint32_t g_wifi_idx_2b          = 0u;
static uint32_t g_wifi_rev7            = 1u;
static uint16_t g_wifi_h2d_ctrl_widx   = 0u;
static uint16_t g_wifi_d2h_ctrl_ridx   = 0u;
static uint32_t g_wifi_req_id          = 1u;
static uint32_t g_wifi_trans_id        = 1u;
static uint32_t g_wifi_is_up           = 0u;
static uint32_t g_wifi_dma_rxoffset    = 0u;
static uint32_t g_wifi_scan_ev_cnt     = 0u;
static uint32_t g_wifi_scan_ev69_cnt   = 0u;
static uint32_t g_wifi_scan_last_ver   = 0u;
static uint32_t g_wifi_scan_last_blen  = 0u;
static uint32_t g_wifi_evm_len         = 0u;
static int32_t  g_wifi_evm_st          = 0;
/* Track W7: Broadcom IPC v9 MsgBuf Data Plane (RX Post Ring 1 + TX Flowrings 2/3 + DHCP/ARP/Ping) */
static uint8_t  g_wifi_mac[6]          = { 0 };
static uint8_t  g_wifi_bssid[6]        = { 0 };
static uint16_t g_wifi_rxpost_widx     = 0u;
static uint16_t g_wifi_d2h_tx_ridx     = 0u;
static uint16_t g_wifi_d2h_rx_ridx     = 0u;
static uint16_t g_wifi_flow_widx[2]    = { 0u, 0u };
static uint32_t g_wifi_flow_created[2] = { 0u, 0u };
static uint32_t g_wifi_tx_slot         = 0u;
static uint32_t g_wifi_dhcp_ip         = 0u;
static uint32_t g_wifi_dhcp_mask       = 0xFFFFFF00u;
static uint32_t g_wifi_gw_ip           = 0u;
static uint32_t g_wifi_dns_ip          = 0u;
static uint32_t g_wifi_my_mac_hi       = 0u;
static uint32_t g_wifi_my_mac_lo       = 0u;
static uint32_t g_wifi_gw_mac_hi       = 0u;
static uint32_t g_wifi_gw_mac_lo       = 0u;
static uint32_t g_beeper_proxy_ip      = 0u;
static uint32_t g_beeper_proxy_mac_hi  = 0u;
static uint32_t g_beeper_proxy_mac_lo  = 0u;
static uint32_t g_sip_server_ip        = 0u;
static uint32_t g_sip_server_mac_hi    = 0u;
static uint32_t g_sip_server_mac_lo    = 0u;
static uint32_t g_wifi_join_ev[8]      = { 0 };
static uint32_t g_wifi_join_ev_cnt     = 0u;
static uint32_t g_wifi_cons_addr       = 0u;
static uint32_t g_wifi_ram_base        = 0u;
static uint32_t g_wifi_ram_end         = 0u;
static uint32_t g_wifi_last_tx_st      = 0u;
static uint32_t g_wifi_max_rxbufs      = 0u;
#define WIFI_RXPOST_RING_PA   (WIFI_DMA_BASE + 0x60000ULL) /* 512 x 32 B = 16 KiB */
#define WIFI_RXCMPL_RING_PA   (WIFI_DMA_BASE + 0x64000ULL) /* 512 x 40 B = 20 KiB */
#define WIFI_RXPOOL_256_PA    (WIFI_DMA_BASE + 0x80000ULL) /* 256 x 2048 B = 512 KiB */

static uint16_t wifi_swf1_crc16(const uint8_t * hdr6, const uint8_t * pay, uint32_t plen) {
    uint16_t crc = 0xFFFFu;
    for (uint32_t i = 0u; i < 6u; i++) {
        crc ^= (uint16_t)hdr6[i] << 8;
        for (int b = 0; b < 8; b++) crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
    }
    for (uint32_t i = 0u; i < plen; i++) {
        crc ^= (uint16_t)pay[i] << 8;
        for (int b = 0; b < 8; b++) crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
    }
    return crc;
}

static void wifi_tcm_write_u16_idx(uint32_t base_bp, uint32_t ring_idx, uint16_t val) {
    if (g_wifi_idx_2b) {
        uint32_t byte_off = ring_idx * 2u;
        uint32_t word_bp  = base_bp + (byte_off & ~3u);
        uint32_t cur = silo_wifi_bcm_ram_read32(word_bp);
        if (byte_off & 2u) cur = (cur & 0x0000FFFFu) | ((uint32_t)val << 16);
        else               cur = (cur & 0xFFFF0000u) | (uint32_t)val;
        (void)silo_wifi_bcm_ram_write32(word_bp, cur);
    } else {
        (void)silo_wifi_bcm_ram_write32(base_bp + ring_idx * 4u, (uint32_t)val);
    }
}

static uint16_t wifi_tcm_read_u16_idx(uint32_t base_bp, uint32_t ring_idx) {
    if (g_wifi_idx_2b) {
        uint32_t byte_off = ring_idx * 2u;
        uint32_t cur = silo_wifi_bcm_ram_read32(base_bp + (byte_off & ~3u));
        return (byte_off & 2u) ? (uint16_t)(cur >> 16) : (uint16_t)(cur & 0xFFFFu);
    }
    return (uint16_t)(silo_wifi_bcm_ram_read32(base_bp + ring_idx * 4u) & 0xFFFFu);
}

static void wifi_write_h2d_widx(uint32_t ring_id, uint16_t val) {
    if (g_wifi_dma_idx) {
        uint64_t pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 5u);
        if (g_wifi_idx_2b) {
            volatile uint16_t * arr = (volatile uint16_t *)(uintptr_t)pa;
            arr[ring_id] = val;
        } else {
            volatile uint32_t * arr = (volatile uint32_t *)(uintptr_t)pa;
            arr[ring_id] = (uint32_t)val;
        }
        el2_dcache_civac_range(pa, 64ULL);
    } else if (g_wifi_h2d_widx_tcm != 0u) {
        wifi_tcm_write_u16_idx(g_wifi_h2d_widx_tcm, ring_id, val);
    }
}

static uint16_t wifi_read_d2h_widx(uint32_t ring_id) {
    if (g_wifi_dma_idx) {
        uint64_t pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 7u);
        el2_dcache_civac_range(pa, 64ULL);
        if (g_wifi_idx_2b) {
            volatile uint16_t * arr = (volatile uint16_t *)(uintptr_t)pa;
            return arr[ring_id];
        } else {
            volatile uint32_t * arr = (volatile uint32_t *)(uintptr_t)pa;
            return (uint16_t)(arr[ring_id] & 0xFFFFu);
        }
    }
    return g_wifi_d2h_widx_tcm ? wifi_tcm_read_u16_idx(g_wifi_d2h_widx_tcm, ring_id) : 0u;
}

static void wifi_write_d2h_ridx(uint32_t ring_id, uint16_t val) {
    if (g_wifi_dma_idx) {
        uint64_t pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 8u);
        if (g_wifi_idx_2b) {
            volatile uint16_t * arr = (volatile uint16_t *)(uintptr_t)pa;
            arr[ring_id] = val;
        } else {
            volatile uint32_t * arr = (volatile uint32_t *)(uintptr_t)pa;
            arr[ring_id] = (uint32_t)val;
        }
        el2_dcache_civac_range(pa, 64ULL);
    } else if (g_wifi_d2h_ridx_tcm != 0u) {
        wifi_tcm_write_u16_idx(g_wifi_d2h_ridx_tcm, ring_id, val);
    }
}

static void wifi_ring_ctrl_submit(const uint8_t * desc_bytes, uint32_t desc_len) {
    uint64_t ring0_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 0u);
    uint32_t item_sz  = g_wifi_rev7 ? 40u : 32u;
    uint32_t slot     = (uint32_t)(g_wifi_h2d_ctrl_widx & 63u);
    uint8_t * dst     = (uint8_t *)(uintptr_t)(ring0_pa + (uint64_t)slot * item_sz);
    uint32_t copy_n   = (desc_len < item_sz) ? desc_len : item_sz;
    for (uint32_t i = 0u; i < item_sz; i++) dst[i] = (i < copy_n) ? desc_bytes[i] : 0u;
    el2_dcache_civac_range((uint64_t)(uintptr_t)dst, 64ULL);
    g_wifi_h2d_ctrl_widx = (uint16_t)((g_wifi_h2d_ctrl_widx + 1u) & 63u);
    wifi_write_h2d_widx(0u, g_wifi_h2d_ctrl_widx);
    uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
    if (pcie2_b != 0u) {
        uint32_t db_val = 0xFF000000u | (uint32_t)g_wifi_h2d_ctrl_widx; /* DHD_WRPTR_UPDATE_H2D_DB_MAGIC(ring0) */
        (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0140u, db_val);       /* hosttodev0doorbell0 */
    }
}

static uint32_t wifi_next_ctrl_pktid(void) {
    uint32_t id = g_wifi_req_id++;
    if (g_wifi_req_id >= 240u) g_wifi_req_id = 1u;
    return id;
}

static void wifi_post_ioctl_resp_buf(void) {
    uint64_t resp_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 11u);
    uint64_t r = silo_wifi_build_ioctl_resp_post(0x0Bu, wifi_next_ctrl_pktid(), 8192u, resp_pa);
    if (r >> 63) wifi_ring_ctrl_submit(g_net_tx_buf, (uint32_t)((r >> 32) & 0xFFFFu));
}

static void wifi_post_event_buf(uint32_t slot_idx) {
    /* BCM4390 audits ctrl pktids < PKTID_MAX_MAP_SZ_CTRLRING (1024): use 256..271 for event pool! */
    uint64_t ev_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 12u) + (uint64_t)(slot_idx & 15u) * 2048ULL;
    uint64_t r = silo_wifi_build_ioctl_resp_post(0x0Du, 0x0100u + (slot_idx & 15u), 2048u, ev_pa);
    if (r >> 63) wifi_ring_ctrl_submit(g_net_tx_buf, (uint32_t)((r >> 32) & 0xFFFFu));
}

extern uint32_t el2_hw_read32(uint64_t addr);
extern lean_obj_res el2_hw_write32(uint64_t addr, uint32_t val);
extern void * memset(void * dst, int c, size_t n);

/* Initializes BCM4390 PCIE_SHARED_VERSION_7 Host DMA 5-ring layout at 0x90200000.
 * Returns 1 on success, 0 on failure. */
static int wifi_msgbuf_init_rings(uint32_t shared_addr) {
    if (g_hw.is_qemu_virt || shared_addr == 0u) return 0;
    uint32_t flags      = silo_wifi_bcm_ram_read32(shared_addr + 0x00u);
    uint32_t trap_addr  = silo_wifi_bcm_ram_read32(shared_addr + 0x04u);
    uint32_t rinfo_ptr  = silo_wifi_bcm_ram_read32(shared_addr + 0x30u);

    uint64_t sh_ok = silo_wifi_parse_shared_hdr(flags, trap_addr, rinfo_ptr);
    if (!(sh_ok >> 63)) return 0;

    g_wifi_rev7    = ((flags & 0xFFu) >= 7u) ? 1u : 0u;
    g_wifi_dma_idx = ((flags & (1u << 16)) != 0u) ? 1u : 0u;
    g_wifi_idx_2b  = ((flags & (1u << 20)) != 0u) ? 1u : 0u;
    g_wifi_dma_rxoffset = silo_wifi_bcm_ram_read32(shared_addr + 0x24u);
    if (g_wifi_dma_rxoffset > 512u) g_wifi_dma_rxoffset = 0u;
    g_wifi_max_rxbufs = (silo_wifi_bcm_ram_read32(shared_addr + 0x20u) >> 16) & 0xFFFFu;

    /* 1. Zero 1 MiB Host DMA cage [WIFI_DMA_BASE, +0x100000) (Ctrl + Flowrings + 512-slot RX rings + 256-buf RX Pool) */
    uint8_t * dma_ptr = (uint8_t *)(uintptr_t)WIFI_DMA_BASE;
    for (uint32_t i = 0u; i < 0x100000u; i++) dma_ptr[i] = 0u;
    el2_dcache_civac_range(WIFI_DMA_BASE, 0x100000ULL);
    g_wifi_rxpost_widx = 0u;
    g_wifi_d2h_tx_ridx = 0u;
    g_wifi_d2h_rx_ridx = 0u;
    g_wifi_flow_widx[0] = 0u; g_wifi_flow_widx[1] = 0u;
    g_wifi_flow_created[0] = 0u; g_wifi_flow_created[1] = 0u;
    g_wifi_tx_slot = 0u;

    /* 2. Read 76-byte ring_info_t from TCM into g_net_rx_buf[0..75] and parse via SiloWifiMsgBuf */
    for (uint32_t w = 0u; w < 19u; w++) {
        uint32_t v = silo_wifi_bcm_ram_read32(rinfo_ptr + w * 4u);
        g_net_rx_buf[w * 4u + 0u] = (uint8_t)(v & 0xFFu);
        g_net_rx_buf[w * 4u + 1u] = (uint8_t)((v >> 8) & 0xFFu);
        g_net_rx_buf[w * 4u + 2u] = (uint8_t)((v >> 16) & 0xFFu);
        g_net_rx_buf[w * 4u + 3u] = (uint8_t)((v >> 24) & 0xFFu);
    }
    uint64_t ri = silo_wifi_parse_ring_info(76u);
    if (!(ri >> 63)) return 0;
    g_wifi_ringmem_ptr  = (uint32_t)(ri & 0xFFFFFFFFu);
    g_wifi_h2d_widx_tcm = silo_wifi_bcm_ram_read32(rinfo_ptr + 0x04u);
    g_wifi_d2h_widx_tcm = silo_wifi_bcm_ram_read32(rinfo_ptr + 0x0Cu);
    g_wifi_d2h_ridx_tcm = silo_wifi_bcm_ram_read32(rinfo_ptr + 0x10u);

    /* 2b. Ensure DWC PCIe1 RC DBI/DBI2 BAR0/BAR1/ROM masks & Memory Base/Limit allow upstream EP DMA to 0x90200000! */
    (void)el2_hw_write32(0x134008BCULL, 0x00000001u); /* DBI_RO_WR_EN */
    (void)el2_hw_write32(0x13500010ULL, 0x00000000u); /* DBI2 RC BAR0_MASK = 0 (disable RC BAR0!) */
    (void)el2_hw_write32(0x13500014ULL, 0x00000000u); /* DBI2 RC BAR1_MASK = 0 */
    (void)el2_hw_write32(0x13500030ULL, 0x00000000u); /* DBI2 RC ROM_BAR_MASK = 0 */
    (void)el2_hw_write32(0x13400010ULL, 0x00000000u); /* RC BAR0 = 0 */
    (void)el2_hw_write32(0x13400014ULL, 0x00000000u); /* RC BAR1 = 0 */
    (void)el2_hw_write32(0x13400020ULL, 0x60FF6000u); /* MEM_BASE=0x60000000, MEM_LIMIT=0x60FFFFFF */
    (void)el2_hw_write32(0x13400024ULL, 0x0000FFF0u); /* PREF_MEM disabled (base > limit) */
    (void)el2_hw_write32(0x13400004ULL, 0x00000107u); /* PCI_COMMAND: IO | MEM | BUS_MASTER | SERR */
    (void)el2_hw_write32(0x134008BCULL, 0x00000000u);

    /* 2c. Write host_cap (active_ipc_version | HOSTRDY | NO_OOB_DW | PKT_TXSTATUS | UR_FW_NO_TRAP) BEFORE rings & HOSTRDY! */
    uint32_t host_cap = (flags & 0xFFu) | 0x00000400u | 0x00001000u | 0x00400000u | 0x00800000u;
    (void)silo_wifi_bcm_ram_write32(shared_addr + 0x54u, host_cap);
    (void)silo_wifi_bcm_ram_write32(shared_addr + 0x58u, 0u);
    (void)silo_wifi_bcm_ram_write32(shared_addr + 0x5Cu, 0u);

    /* 3. Program Host DMA index array pointers (+0x14..+0x33 in ring_info_t) */
    for (uint32_t k = 0u; k < 4u; k++) {
        uint64_t ipa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 5u + k);
        (void)silo_wifi_bcm_ram_write32(rinfo_ptr + 0x14u + k * 8u, (uint32_t)(ipa & 0xFFFFFFFFULL));
        (void)silo_wifi_bcm_ram_write32(rinfo_ptr + 0x18u + k * 8u, (uint32_t)(ipa >> 32));
    }

    /* 4. Program 5 common ring_mem_t descriptors at ringmem_ptr + r * 16 (preserve fw word 0 idx/type!)
     *    Ring 1 (H2D_RXPOST) & Ring 4 (D2H_RX_COMPLETE) use 512 slots so BCM4390 D11 RX FIFO never underflows! */
    for (uint32_t r = 0u; r < 5u; r++) {
        uint64_t rm = silo_wifi_msgbuf_build_ring_mem(WIFI_DMA_BASE, r, g_wifi_rev7);
        if (!(rm >> 63)) return 0;
        if (r == 1u || r == 4u) {
            uint32_t item_len = (r == 1u) ? 32u : (g_wifi_rev7 ? 40u : 32u);
            uint64_t rpa      = (r == 1u) ? WIFI_RXPOST_RING_PA : WIFI_RXCMPL_RING_PA;
            (void)silo_wifi_bcm_ram_write32(g_wifi_ringmem_ptr + r * 16u + 4u,  512u | (item_len << 16));
            (void)silo_wifi_bcm_ram_write32(g_wifi_ringmem_ptr + r * 16u + 8u,  (uint32_t)(rpa & 0xFFFFFFFFULL));
            (void)silo_wifi_bcm_ram_write32(g_wifi_ringmem_ptr + r * 16u + 12u, (uint32_t)(rpa >> 32));
        } else {
            for (uint32_t w = 1u; w < 4u; w++) {
                uint32_t word = (uint32_t)g_net_tx_buf[w * 4u + 0u]
                              | ((uint32_t)g_net_tx_buf[w * 4u + 1u] << 8)
                              | ((uint32_t)g_net_tx_buf[w * 4u + 2u] << 16)
                              | ((uint32_t)g_net_tx_buf[w * 4u + 3u] << 24);
                (void)silo_wifi_bcm_ram_write32(g_wifi_ringmem_ptr + r * 16u + w * 4u, word);
            }
        }
    }

    /* 5. Program host_dma_scratch_buffer (4 KiB @ ringId=9) */
    uint64_t scr_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 9u);
    (void)silo_wifi_bcm_ram_write32(shared_addr + 0x38u, (uint32_t)(scr_pa & 0xFFFFFFFFULL));
    (void)silo_wifi_bcm_ram_write32(shared_addr + 0x3Cu, (uint32_t)(scr_pa >> 32));
    (void)silo_wifi_bcm_ram_write32(shared_addr + 0x34u, 4096u);

    g_wifi_h2d_ctrl_widx = 0u;
    g_wifi_d2h_ctrl_ridx = 0u;
    g_wifi_is_up = 0u;
    g_wifi_booted = 1u;

    /* 6. Signal Host Ready via hosttodev0doorbell1 (0x0144 = 0x12345678, NO 0xA68 AER!) */
    uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
    if (pcie2_b != 0u) {
        (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0144u, 0x12345678u); /* hosttodev0doorbell1 (HOSTRDY) */
    }
    (void)el2_delay_ms(50ULL);
    wifi_post_ioctl_resp_buf();
    for (uint32_t e = 0u; e < 8u; e++) wifi_post_event_buf(e);
    return 1;
}

/* Submits an IOCTL whose descriptor (40B) + payload (payLen) are already in g_net_tx_buf,
 * polls D2H_CTRL_COMPLETE up to timeout_ms, copies response payload into out_buf, returns status (0=OK). */
static int wifi_msgbuf_submit_and_wait(uint32_t desc_len, uint32_t pay_len, uint32_t want_trans_id,
                                       uint32_t timeout_ms, uint8_t * out_buf, uint32_t out_cap,
                                       uint32_t * out_resp_len, int32_t * out_fw_status) {
    uint64_t req_pa  = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
    uint64_t resp_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 11u);
    uint8_t * req_p  = (uint8_t *)(uintptr_t)req_pa;
    uint32_t cp_len  = (pay_len <= 472u) ? pay_len : 472u;
    for (uint32_t i = 0u; i < cp_len; i++) req_p[i] = g_net_tx_buf[40u + i];
    el2_dcache_civac_range(req_pa, (uint64_t)((cp_len + 63u) & ~63u));

    /* Ensure an IOCTL response buffer is posted */
    uint8_t saved_desc[40];
    for (uint32_t i = 0u; i < 40u; i++) saved_desc[i] = (i < desc_len) ? g_net_tx_buf[i] : 0u;
    wifi_post_ioctl_resp_buf();
    wifi_ring_ctrl_submit(saved_desc, desc_len);

    uint64_t ring2_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
    for (uint32_t ms = 0u; ms < timeout_ms; ms++) {
        uint16_t widx = wifi_read_d2h_widx(0u);
        while (g_wifi_d2h_ctrl_ridx != widx) {
            uint32_t slot = (uint32_t)(g_wifi_d2h_ctrl_ridx & 63u);
            uint64_t cpa  = ring2_pa + (uint64_t)slot * 24ULL;
            el2_dcache_civac_range(cpa, 64ULL);
            const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
            for (uint32_t i = 0u; i < 24u; i++) g_net_rx_buf[i] = cp[i];
            g_wifi_d2h_ctrl_ridx = (uint16_t)((g_wifi_d2h_ctrl_ridx + 1u) & 63u);
            wifi_write_d2h_ridx(0u, g_wifi_d2h_ctrl_ridx);

            uint64_t pr = silo_wifi_parse_ioctl_resp(24u);
            if (pr == 0ULL) continue;
            uint32_t mtype = (uint32_t)((pr >> 48) & 0xFFu);
            int16_t  fst   = (int16_t)((pr >> 32) & 0xFFFFu);
            uint32_t tid   = (uint32_t)((pr >> 16) & 0xFFFFu);
            uint32_t rlen  = (uint32_t)(pr & 0xFFFFu);
            if (mtype == 0x0Eu) {
                uint32_t req_id = (uint32_t)cp[4] | ((uint32_t)cp[5] << 8)
                                | ((uint32_t)cp[6] << 16) | ((uint32_t)cp[7] << 24);
                if (req_id >= 0x0100u && req_id < 0x0110u) {
                    uint32_t es = req_id - 0x0100u;
                    uint64_t epa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 12u) + (uint64_t)es * 2048ULL;
                    el2_dcache_civac_range(epa, 256ULL);
                    const uint8_t * ep = (const uint8_t *)(uintptr_t)epa;
                    uint32_t rxo = g_wifi_dma_rxoffset;
                    if (!(ep[rxo + 12u] == 0x88u && ep[rxo + 13u] == 0x6Cu) &&
                        ep[12u] == 0x88u && ep[13u] == 0x6Cu) rxo = 0u;
                    const uint8_t * pkt = ep + rxo;
                    if (pkt[12] == 0x88u && pkt[13] == 0x6Cu) {
                        uint32_t et = ((uint32_t)pkt[28] << 24) | ((uint32_t)pkt[29] << 16)
                                    | ((uint32_t)pkt[30] << 8)  | (uint32_t)pkt[31];
                        uint32_t st = ((uint32_t)pkt[32] << 24) | ((uint32_t)pkt[33] << 16)
                                    | ((uint32_t)pkt[34] << 8)  | (uint32_t)pkt[35];
                        uint32_t rn = ((uint32_t)pkt[36] << 24) | ((uint32_t)pkt[37] << 16)
                                    | ((uint32_t)pkt[38] << 8)  | (uint32_t)pkt[39];
                        if (et != 69u) {
                            g_wifi_join_ev[g_wifi_join_ev_cnt & 7u] =
                                ((et & 0xFFu) << 24) | ((st & 0xFFu) << 16) | (rn & 0xFFFFu);
                            g_wifi_join_ev_cnt++;
                        }
                    }
                    wifi_post_event_buf(es);
                }
                continue;
            }
            if (mtype == 0x0Cu && (tid == (want_trans_id & 0xFFFFu) || want_trans_id == 0u)) {
                if (out_fw_status) *out_fw_status = (int32_t)fst;
                if (out_resp_len)  *out_resp_len  = rlen;
                if (out_buf && out_cap > 0u && rlen > 0u) {
                    el2_dcache_civac_range(resp_pa, 8192ULL);
                    uint32_t n = (rlen < out_cap) ? rlen : out_cap;
                    const uint8_t * rp = (const uint8_t *)(uintptr_t)resp_pa;
                    for (uint32_t i = 0u; i < n; i++) out_buf[i] = rp[i];
                }
                return (fst == 0) ? 1 : -1;
            }
        }
        (void)el2_delay_ms(1ULL);
    }
    return 0;
}

static int wifi_msgbuf_ioctl_raw(uint32_t cmd, const uint8_t * pay, uint32_t pay_len, uint32_t out_len,
                                 uint32_t timeout_ms, uint8_t * out_buf, uint32_t out_cap,
                                 uint32_t * out_resp_len, int32_t * out_fw_status) {
    uint64_t req_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
    uint32_t tid    = g_wifi_trans_id++;
    uint32_t in_len = pay_len;
    if (out_len < in_len) out_len = in_len;
    /* Build 40-byte MSG_TYPE_IOCTLPTR_REQ (0x09) directly via verified SiloWifiMsgBuf layout */
    uint32_t rid = wifi_next_ctrl_pktid();
    uint8_t desc[40];
    memset(desc, 0, sizeof(desc));
    desc[0] = 0x09u; /* MSG_TYPE_IOCTLPTR_REQ */
    desc[4] = (uint8_t)(rid & 0xFFu); desc[5] = (uint8_t)((rid >> 8) & 0xFFu);
    desc[6] = (uint8_t)((rid >> 16) & 0xFFu); desc[7] = (uint8_t)((rid >> 24) & 0xFFu);
    desc[8]  = (uint8_t)(cmd & 0xFFu); desc[9]  = (uint8_t)((cmd >> 8) & 0xFFu);
    desc[10] = (uint8_t)((cmd >> 16) & 0xFFu); desc[11] = (uint8_t)((cmd >> 24) & 0xFFu);
    desc[12] = (uint8_t)(tid & 0xFFu); desc[13] = (uint8_t)((tid >> 8) & 0xFFu);
    desc[14] = (uint8_t)(in_len & 0xFFu); desc[15] = (uint8_t)((in_len >> 8) & 0xFFu);
    desc[16] = (uint8_t)(out_len & 0xFFu); desc[17] = (uint8_t)((out_len >> 8) & 0xFFu);
    for (uint32_t i = 0u; i < 8u; i++) desc[24u + i] = (uint8_t)((req_pa >> (i * 8u)) & 0xFFu);
    for (uint32_t i = 0u; i < 40u; i++) g_net_tx_buf[i] = desc[i];
    if (pay && pay_len > 0u && pay_len <= 472u) {
        for (uint32_t i = 0u; i < pay_len; i++) g_net_tx_buf[40u + i] = pay[i];
    }
    return wifi_msgbuf_submit_and_wait(40u, pay_len, tid, timeout_ms, out_buf, out_cap, out_resp_len, out_fw_status);
}

/* Large-payload IOCTL helper (up to 3840 B directly in IOCTL_REQ_BUF 0x84007000, used for clmload!) */
static int wifi_msgbuf_ioctl_large(uint32_t cmd, const uint8_t * pay, uint32_t pay_len,
                                   uint32_t timeout_ms, int32_t * out_fw_status) {
    if (pay_len > 3840u) return 0;
    uint64_t req_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
    uint8_t * req_p = (uint8_t *)(uintptr_t)req_pa;
    for (uint32_t i = 0u; i < pay_len; i++) req_p[i] = pay[i];
    el2_dcache_civac_range(req_pa, (uint64_t)((pay_len + 63u) & ~63u));
    uint32_t tid = g_wifi_trans_id++;
    uint32_t rid = wifi_next_ctrl_pktid();
    uint8_t desc[40];
    memset(desc, 0, sizeof(desc));
    desc[0] = 0x09u;
    desc[4] = (uint8_t)(rid & 0xFFu); desc[5] = (uint8_t)((rid >> 8) & 0xFFu);
    desc[6] = (uint8_t)((rid >> 16) & 0xFFu); desc[7] = (uint8_t)((rid >> 24) & 0xFFu);
    desc[8] = (uint8_t)(cmd & 0xFFu); desc[9] = (uint8_t)((cmd >> 8) & 0xFFu);
    desc[10] = (uint8_t)((cmd >> 16) & 0xFFu); desc[11] = (uint8_t)((cmd >> 24) & 0xFFu);
    desc[12] = (uint8_t)(tid & 0xFFu); desc[13] = (uint8_t)((tid >> 8) & 0xFFu);
    desc[14] = (uint8_t)(pay_len & 0xFFu); desc[15] = (uint8_t)((pay_len >> 8) & 0xFFu);
    desc[16] = (uint8_t)(pay_len & 0xFFu); desc[17] = (uint8_t)((pay_len >> 8) & 0xFFu);
    for (uint32_t i = 0u; i < 8u; i++) desc[24u + i] = (uint8_t)((req_pa >> (i * 8u)) & 0xFFu);
    wifi_post_ioctl_resp_buf();
    wifi_ring_ctrl_submit(desc, 40u);
    uint64_t ring2_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
    for (uint32_t ms = 0u; ms < timeout_ms; ms++) {
        uint16_t widx = wifi_read_d2h_widx(0u);
        while (g_wifi_d2h_ctrl_ridx != widx) {
            uint32_t slot = (uint32_t)(g_wifi_d2h_ctrl_ridx & 63u);
            uint64_t cpa  = ring2_pa + (uint64_t)slot * 24ULL;
            el2_dcache_civac_range(cpa, 64ULL);
            const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
            for (uint32_t i = 0u; i < 24u; i++) g_net_rx_buf[i] = cp[i];
            g_wifi_d2h_ctrl_ridx = (uint16_t)((g_wifi_d2h_ctrl_ridx + 1u) & 63u);
            wifi_write_d2h_ridx(0u, g_wifi_d2h_ctrl_ridx);
            uint64_t pr = silo_wifi_parse_ioctl_resp(24u);
            if (pr == 0ULL) continue;
            uint32_t mtype = (uint32_t)((pr >> 48) & 0xFFu);
            int16_t  fst   = (int16_t)((pr >> 32) & 0xFFFFu);
            uint32_t rtid  = (uint32_t)((pr >> 16) & 0xFFFFu);
            if (mtype == 0x0Cu && rtid == (tid & 0xFFFFu)) {
                if (out_fw_status) *out_fw_status = (int32_t)fst;
                return (fst == 0) ? 1 : -1;
            }
        }
        (void)el2_delay_ms(1ULL);
    }
    return 0;
}

static void wifi_enable_radio_events(void) {
    uint32_t rlen = 0u;
    int32_t fw_st = 0;
    /* 1. Disable MPC (Minimum Power Consumption) BEFORE WLC_UP so radio stays awake! */
    uint8_t mpc[8] = { 'm', 'p', 'c', 0, 0, 0, 0, 0 };
    (void)wifi_msgbuf_ioctl_raw(263u, mpc, 8u, 8u, 400u, 0, 0u, &rlen, &fw_st);
    /* 2. Disable powersave (WLC_SET_PM = 86, val = 0 = PM_OFF) */
    uint8_t pm0[4] = { 0, 0, 0, 0 };
    (void)wifi_msgbuf_ioctl_raw(86u, pm0, 4u, 4u, 400u, 0, 0u, &rlen, &fw_st);
    /* 3. Set regulatory country ("US", rev=-1 -> default US channels) & bring interface UP (WLC_UP = 2)! */
    uint8_t ctry[20] = { 'c','o','u','n','t','r','y',0, 'U','S',0,0, 0xFF,0xFF,0xFF,0xFF, 'U','S',0,0 };
    (void)wifi_msgbuf_ioctl_raw(263u, ctry, 20u, 20u, 400u, 0, 0u, &rlen, &fw_st);
    if (wifi_msgbuf_ioctl_raw(2u, pm0, 4u, 4u, 800u, 0, 0u, &rlen, &fw_st) == 1) g_wifi_is_up = 1u;
    /* 3b. Disable roaming (roam_off=1) so BCM4390 stays locked on the associated AP */
    uint8_t roff[13] = { 'r','o','a','m','_','o','f','f',0, 1,0,0,0 };
    (void)wifi_msgbuf_ioctl_raw(263u, roff, 13u, 13u, 400u, 0, 0u, &rlen, &fw_st);
    /* 4. Read exact BCM4390 WL_EVENTING_MASK_LEN via WLC_GET_VAR "event_msgs", OR in our event bits, and write back! */
    static const char nm[11] = "event_msgs";
    static const uint32_t bits[10] = { 0u, 1u, 3u, 5u, 6u, 7u, 16u, 26u, 46u, 69u };
    uint8_t cur_mask[64];
    memset(cur_mask, 0, sizeof(cur_mask));
    uint32_t mlen = 0u;
    int32_t mst = -1;
    uint8_t evg[12];
    for (uint32_t i = 0u; i < 11u; i++) evg[i] = (uint8_t)nm[i];
    if (wifi_msgbuf_ioctl_raw(262u, evg, 11u, 64u, 400u, cur_mask, 64u, &mlen, &mst) == 1 && mlen >= 16u && mlen <= 48u) {
        g_wifi_evm_len = mlen;
    } else {
        mlen = 27u; /* BCM4390 WLC_E_LAST=215 -> (215+7)/8 = 27 B */
        g_wifi_evm_len = mlen;
    }
    for (uint32_t i = 0u; i < 10u; i++) {
        uint32_t bi = bits[i] >> 3;
        if (bi < mlen) cur_mask[bi] |= (uint8_t)(1u << (bits[i] & 7u));
    }
    uint8_t evm[64];
    memset(evm, 0, sizeof(evm));
    for (uint32_t i = 0u; i < 11u; i++) evm[i] = (uint8_t)nm[i];
    for (uint32_t i = 0u; i < mlen; i++) evm[11u + i] = cur_mask[i];
    int ev_rc = wifi_msgbuf_ioctl_raw(263u, evm, 11u + mlen, 11u + mlen, 400u, 0, 0u, &rlen, &fw_st);
    g_wifi_evm_st = fw_st;
    if (ev_rc != 1 && mlen != 27u) {
        mlen = 27u;
        for (uint32_t i = 0u; i < 11u; i++) evm[i] = (uint8_t)nm[i];
        for (uint32_t i = 0u; i < mlen; i++) evm[11u + i] = cur_mask[i];
        (void)wifi_msgbuf_ioctl_raw(263u, evm, 11u + mlen, 11u + mlen, 400u, 0, 0u, &rlen, &fw_st);
        g_wifi_evm_st = fw_st;
    }
}

static int wifi_msgbuf_ioctl_var(uint32_t var_tag, uint32_t timeout_ms,
                                 uint8_t * out_buf, uint32_t out_cap,
                                 uint32_t * out_resp_len, int32_t * out_fw_status) {
    uint64_t req_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
    uint32_t tid    = g_wifi_trans_id++;
    uint64_t b      = silo_wifi_build_ioctl_getvar(var_tag, wifi_next_ctrl_pktid(), tid, req_pa);
    if (!(b >> 63)) return 0;
    uint32_t desc_len = (uint32_t)((b >> 16) & 0xFFFFu);
    uint32_t pay_len  = (uint32_t)(b & 0xFFFFu);
    return wifi_msgbuf_submit_and_wait(desc_len, pay_len, tid, timeout_ms, out_buf, out_cap, out_resp_len, out_fw_status);
}

static uint64_t wifi_powerup_and_discover(void) {
    g_wifi_pcie_word  = silo_wifi_pcie1_powerup();
    g_wifi_s2mpu_word = silo_wifi_s2mpu_probe();
    if ((g_wifi_pcie_word >> 56) == 0x07ULL) {
        g_wifi_bar_word    = silo_wifi_pcie1_enum_bars();
        uint64_t bp        = silo_wifi_bcm_probe_backplane();
        g_wifi_chip_id     = (uint32_t)(bp & 0xFFFFFFFFULL);
        g_wifi_caps        = silo_wifi_bcm_read_bar0(0x18000000u, 0x04u);
        g_wifi_erom_word   = silo_wifi_bcm_probe_erom();
        g_wifi_arm_core    = silo_wifi_bcm_find_core_base(0x847u);
        if (g_wifi_arm_core == 0ULL) g_wifi_arm_core = silo_wifi_bcm_find_core_base(0x83Eu);
        g_wifi_pcie2_core  = silo_wifi_bcm_find_core_base(0x83Cu);
        g_wifi_d11_core    = silo_wifi_bcm_find_core_base(0x812u);
        g_wifi_sysmem_core = silo_wifi_bcm_find_core_base(0x849u);
        g_wifi_tcm_word    = silo_wifi_bcm_tcm_probe();
    }
    return g_wifi_pcie_word;
}

static void wifi_swf1_handle_complete(uint32_t flen) {
    uint64_t vr = silo_wifi_swf1_validate_rx(flen);
    if (!(vr >> 63)) return;
    uint32_t cmd  = (uint32_t)(vr & 0xFFULL);
    uint32_t seq  = (uint32_t)((vr >> 8) & 0xFFULL);
    uint32_t arg0 = silo_wifi_swf1_rx_arg0(flen);
    uint32_t arg1 = silo_wifi_swf1_rx_arg1(flen);
    uint32_t tx_len = 0u;

    if (cmd == 1u) { /* WF_INFO_REQ */
        g_wifi_s2mpu_word = silo_wifi_s2mpu_probe();
        tx_len = (uint32_t)silo_wifi_swf1_build_info_ack(
            seq, g_wifi_pcie_word, g_wifi_bar_word, g_wifi_erom_word,
            g_wifi_s2mpu_word, g_wifi_chip_id, g_wifi_caps);
    } else if (cmd == 2u) { /* WF_BAR0_RD: arg0=winAddr, arg1=regOff */
        uint32_t val = silo_wifi_bcm_read_bar0(arg0, arg1);
        tx_len = (uint32_t)silo_wifi_swf1_build_ack12(0x82u, seq, arg0, arg1, val);
    } else if (cmd == 3u) { /* WF_TCM_WRITE: arg0=tcmOff, arg1=chunkLen|(flags<<16) */
        uint32_t clen = arg1 & 0xFFFFu;
        if (clen <= 480u && 16u + clen <= flen) {
            for (uint32_t i = 0u; i < clen; i += 4u) {
                uint32_t w = (uint32_t)g_net_rx_buf[16u + i]
                           | ((i + 1u < clen ? (uint32_t)g_net_rx_buf[16u + i + 1u] : 0u) << 8)
                           | ((i + 2u < clen ? (uint32_t)g_net_rx_buf[16u + i + 2u] : 0u) << 16)
                           | ((i + 3u < clen ? (uint32_t)g_net_rx_buf[16u + i + 3u] : 0u) << 24);
                (void)silo_wifi_bcm_ram_write32(arg0 + i, w);
            }
            tx_len = (uint32_t)silo_wifi_swf1_build_ack12(0x83u, seq, arg0, clen, 0u);
        }
    } else if (cmd == 4u) { /* WF_ARM_BOOT: arg0=armResetVec, arg1=nvramOff */
        uint32_t arm_wrap = (uint32_t)(((g_wifi_erom_word >> 20) & 0xFFFFFULL) << 12);
        uint32_t st = (uint32_t)(silo_wifi_bcm_arm_halt_reset(arm_wrap, 0u) & 0xFFFFFFFFULL);
        tx_len = (uint32_t)silo_wifi_swf1_build_ack12(0x84u, seq, st, arg1, 0u);
    } else if (cmd == 5u) { /* WF_CMD_SCAN_REQ: live BCM4390 802.11 escan */
        uint8_t scan_pay[496];
        uint8_t seen_bssid[16][6];
        uint32_t pos = 4u;
        uint8_t ap_cnt = 0u;
        uint8_t status = 1u; /* 1=not booted */
        uint16_t flags = 0u;
        if (g_wifi_booted) {
            int32_t fw_st = 0;
            uint32_t rlen = 0u;
            if (!g_wifi_is_up) {
                if (wifi_msgbuf_ioctl_var(3u, 800u, 0, 0u, &rlen, &fw_st) == 1) g_wifi_is_up = 1u;
            }
            wifi_enable_radio_events();
            int es_rc = wifi_msgbuf_ioctl_var(2u, 800u, 0, 0u, &rlen, &fw_st);
            if (es_rc != 1) {
                /* Try BCM4390 Wi-Fi 7 wl_escan_params_v3_t (ver=3, len=72) and v4_t (ver=4, len=76) */
                for (uint32_t ver = 3u; ver <= 4u && es_rc != 1; ver++) {
                    uint8_t evx[104];
                    memset(evx, 0, sizeof(evx));
                    evx[0]='e'; evx[1]='s'; evx[2]='c'; evx[3]='a'; evx[4]='n'; evx[5]=0;
                    evx[6] = (uint8_t)ver; /* ESCAN_REQ_VERSION_V3 / V4 */
                    evx[10] = 1u;          /* WL_SCAN_ACTION_START */
                    evx[12] = 0x55u;       /* sync_id */
                    evx[14] = (uint8_t)ver;
                    uint32_t plen = (ver == 3u) ? 72u : 76u;
                    evx[16] = (uint8_t)plen;
                    for (uint32_t k = 0u; k < 6u; k++) evx[54u + k] = 0xFFu; /* bssid */
                    evx[60] = 2u; /* DOT11_BSSTYPE_ANY */
                    uint32_t t_off = (ver == 3u) ? 66u : 70u; /* nprobes/active/passive/home = -1 */
                    for (uint32_t k = 0u; k < 16u; k++) evx[t_off + k] = 0xFFu;
                    uint32_t tot = 14u + plen;
                    es_rc = wifi_msgbuf_ioctl_raw(263u, evx, tot, tot, 800u, 0, 0u, &rlen, &fw_st);
                }
            }
            if (es_rc != 1) {
                /* Fallback 2: classic WLC_SCAN (50) with full 80-byte wl_scan_params_v4_t + WLC_SCAN_RESULTS (51) */
                uint8_t sp1[84];
                memset(sp1, 0, sizeof(sp1));
                sp1[0] = 4u; sp1[2] = 80u; /* version=4, length=80 */
                for (uint32_t k = 0u; k < 6u; k++) sp1[40u + k] = 0xFFu; /* bssid */
                sp1[46] = 2u; /* DOT11_BSSTYPE_ANY */
                for (uint32_t k = 56u; k < 72u; k++) sp1[k] = 0xFFu; /* nprobes/active/passive/home = -1 */
                int sc_rc = wifi_msgbuf_ioctl_raw(50u, sp1, 80u, 80u, 800u, 0, 0u, &rlen, &fw_st);
                if (sc_rc == 1) {
                    (void)el2_delay_ms(1800ULL);
                    uint32_t sr_len = 0u;
                    int32_t sr_st = 0;
                    uint8_t sr_hdr[12] = { 0 };
                    sr_hdr[0] = 0x00u; sr_hdr[1] = 0x20u; /* buflen = 8192 */
                    if (wifi_msgbuf_ioctl_raw(51u, sr_hdr, 12u, 8192u, 1000u, 0, 0u, &sr_len, &sr_st) == 1 && sr_len >= 12u) {
                        uint64_t resp_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 11u);
                        el2_dcache_civac_range(resp_pa, 8192ULL);
                        const uint8_t * rp = (const uint8_t *)(uintptr_t)resp_pa;
                        uint32_t cnt = (uint32_t)rp[8] | ((uint32_t)rp[9] << 8) | ((uint32_t)rp[10] << 16) | ((uint32_t)rp[11] << 24);
                        uint32_t off = 12u;
                        for (uint32_t idx = 0u; idx < cnt && ap_cnt < 14u && off + 0x7Cu <= sr_len; idx++) {
                            uint32_t blen = (uint32_t)rp[off + 4u] | ((uint32_t)rp[off + 5u] << 8)
                                          | ((uint32_t)rp[off + 6u] << 16) | ((uint32_t)rp[off + 7u] << 24);
                            if (blen < 0x7Cu || off + blen > sr_len) break;
                            uint32_t cplen = (blen <= 512u) ? blen : 512u;
                            for (uint32_t i = 0u; i < cplen; i++) g_net_rx_buf[i] = rp[off + i];
                            uint64_t bss = silo_wifi_parse_escan_bss(0u, cplen);
                            if (bss >> 63) {
                                uint8_t slen = (uint8_t)((bss >> 48) & 0x3Fu);
                                uint8_t ch   = (uint8_t)((bss >> 40) & 0xFFu);
                                uint8_t rssi = (uint8_t)((bss >> 32) & 0xFFu);
                                uint8_t rsn  = (uint8_t)((bss >> 24) & 0xFFu);
                                uint32_t soff = (uint32_t)(bss & 0xFFFFFFu);
                                if (slen <= 32u && soff + slen <= 512u && pos + 10u + slen <= 496u) {
                                    scan_pay[pos++] = slen; scan_pay[pos++] = ch;
                                    scan_pay[pos++] = rssi; scan_pay[pos++] = rsn;
                                    for (uint32_t k = 0u; k < 6u; k++) scan_pay[pos++] = g_net_rx_buf[8u + k];
                                    for (uint32_t k = 0u; k < slen; k++) scan_pay[pos++] = g_net_rx_buf[soff + k];
                                    ap_cnt++;
                                }
                            }
                            off += (blen + 3u) & ~3u;
                        }
                        status = 0u;
                        fw_st = sr_st;
                    }
                }
            }
            flags  = (uint16_t)(int16_t)fw_st;
            if (es_rc == 1) status = 0u;
            else if (status != 0u) status = 2u;
            if (es_rc == 1) {
                /* Poll D2H_CTRL_COMPLETE for MSG_TYPE_WL_EVENT (0x0E) carrying wl_escan_result_t */
                uint64_t ring2_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
                uint64_t ev_base  = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 12u);
                g_wifi_scan_ev_cnt = 0u; g_wifi_scan_ev69_cnt = 0u;
                g_wifi_scan_last_ver = 0u; g_wifi_scan_last_blen = 0u;
                for (uint32_t ms = 0u; ms < 3500u && ap_cnt < 14u; ms++) {
                    uint16_t widx = wifi_read_d2h_widx(0u);
                    while (g_wifi_d2h_ctrl_ridx != widx) {
                        uint32_t slot = (uint32_t)(g_wifi_d2h_ctrl_ridx & 63u);
                        uint64_t cpa  = ring2_pa + (uint64_t)slot * 24ULL;
                        el2_dcache_civac_range(cpa, 64ULL);
                        const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
                        for (uint32_t i = 0u; i < 24u; i++) g_net_rx_buf[i] = cp[i];
                        g_wifi_d2h_ctrl_ridx = (uint16_t)((g_wifi_d2h_ctrl_ridx + 1u) & 63u);
                        wifi_write_d2h_ridx(0u, g_wifi_d2h_ctrl_ridx);
                        uint64_t pr = silo_wifi_parse_ioctl_resp(24u);
                        if (pr == 0ULL) continue;
                        uint32_t mtype  = (uint32_t)((pr >> 48) & 0xFFu);
                        uint32_t ev_len = (uint32_t)(pr & 0xFFFFu);
                        uint32_t req_id = (uint32_t)cp[4] | ((uint32_t)cp[5] << 8)
                                        | ((uint32_t)cp[6] << 16) | ((uint32_t)cp[7] << 24);
                        if (mtype == 0x0Eu && req_id >= 0x0100u && req_id < 0x0110u) {
                            g_wifi_scan_ev_cnt++;
                            uint32_t ev_slot = req_id - 0x0100u;
                            uint64_t epa = ev_base + (uint64_t)ev_slot * 2048ULL;
                            el2_dcache_civac_range(epa, 2048ULL);
                            const uint8_t * ep = (const uint8_t *)(uintptr_t)epa;
                            /* Apply BCM4390 dma_rxoffset (dhd_prot_event_process: PKTPULL rx_dataoffset), verify 0x886C */
                            uint32_t rxo = g_wifi_dma_rxoffset;
                            if (rxo + 84u <= 2048u && !(ep[rxo + 12u] == 0x88u && ep[rxo + 13u] == 0x6Cu)) {
                                if (ep[12u] == 0x88u && ep[13u] == 0x6Cu) rxo = 0u;
                            }
                            const uint8_t * pkt = ep + rxo;
                            uint32_t avail = (rxo < 2048u) ? (2048u - rxo) : 0u;
                            if (ev_len > avail) ev_len = avail;
                            /* bcm_event_t: 14B eth + 10B bcmeth_hdr + 48B wl_event_msg_t = 72B, then wl_escan_result_v2_t (12B hdr + wl_bss_info_t[]) */
                            uint32_t ev_type = (avail >= 36u) ? (((uint32_t)pkt[28] << 24) | ((uint32_t)pkt[29] << 16)
                                                              | ((uint32_t)pkt[30] << 8) | (uint32_t)pkt[31]) : 0u;
                            uint32_t ev_stat = (avail >= 36u) ? (((uint32_t)pkt[32] << 24) | ((uint32_t)pkt[33] << 16)
                                                              | ((uint32_t)pkt[34] << 8) | (uint32_t)pkt[35]) : 0u;
                            if (ev_type == 69u && ev_len > 84u) {
                                g_wifi_scan_ev69_cnt++;
                                uint32_t bss_cnt = (uint32_t)pkt[82] | ((uint32_t)pkt[83] << 8);
                                if (bss_cnt == 0u) bss_cnt = 1u;
                                uint32_t boff = 84u;
                                for (uint32_t bi = 0u; bi < bss_cnt && ap_cnt < 14u && boff + 0x7Cu <= ev_len; bi++) {
                                    uint32_t bver = (uint32_t)pkt[boff + 0u] | ((uint32_t)pkt[boff + 1u] << 8)
                                                  | ((uint32_t)pkt[boff + 2u] << 16) | ((uint32_t)pkt[boff + 3u] << 24);
                                    uint32_t blen = (uint32_t)pkt[boff + 4u] | ((uint32_t)pkt[boff + 5u] << 8)
                                                  | ((uint32_t)pkt[boff + 6u] << 16) | ((uint32_t)pkt[boff + 7u] << 24);
                                    g_wifi_scan_last_ver = bver;
                                    g_wifi_scan_last_blen = blen;
                                    uint32_t rem = ev_len - boff;
                                    uint32_t rec_eff = (blen >= 0x7Cu && blen <= rem) ? blen : rem;
                                    uint32_t cplen = (rec_eff <= 512u) ? rec_eff : 512u;
                                    for (uint32_t i = 0u; i < cplen; i++) g_net_rx_buf[i] = pkt[boff + i];
                                    uint64_t bss = silo_wifi_parse_escan_bss(0u, cplen);
                                    if (bss >> 63) {
                                        uint8_t slen = (uint8_t)((bss >> 48) & 0x3Fu);
                                        uint8_t ch   = (uint8_t)((bss >> 40) & 0xFFu);
                                        uint8_t rssi = (uint8_t)((bss >> 32) & 0xFFu);
                                        uint8_t rsn  = (uint8_t)((bss >> 24) & 0xFFu);
                                        uint32_t soff = (uint32_t)(bss & 0xFFFFFFu);
                                        /* For Wi-Fi 6/7 beacons > 512 B, also check full IEs in pkt for RSN/WPA3-SAE */
                                        if (rec_eff > 512u && rsn == 0u) {
                                            uint32_t ie_off = (uint32_t)pkt[boff + 0x74u] | ((uint32_t)pkt[boff + 0x75u] << 8);
                                            uint32_t ie_len = (uint32_t)pkt[boff + 0x78u] | ((uint32_t)pkt[boff + 0x79u] << 8)
                                                            | ((uint32_t)pkt[boff + 0x7Au] << 16) | ((uint32_t)pkt[boff + 0x7Bu] << 24);
                                            uint32_t ipos = boff + ie_off;
                                            uint32_t iend = ipos + ie_len;
                                            if (iend > boff + rec_eff) iend = boff + rec_eff;
                                            while (ipos + 2u <= iend) {
                                                uint8_t tag = pkt[ipos], tlen = pkt[ipos + 1u];
                                                if (ipos + 2u + tlen > iend) break;
                                                if (tag == 0x30u) {
                                                    rsn |= 1u;
                                                    for (uint32_t q = ipos + 2u; q + 4u <= ipos + 2u + tlen; q++) {
                                                        if (pkt[q]==0x00u && pkt[q+1]==0x0Fu && pkt[q+2]==0xACu && pkt[q+3]==0x08u) rsn |= 2u;
                                                    }
                                                }
                                                ipos += 2u + (uint32_t)tlen;
                                            }
                                        }
                                        int dup = 0;
                                        for (uint32_t d = 0u; d < ap_cnt; d++) {
                                            int eq = 1;
                                            for (uint32_t k = 0u; k < 6u; k++) if (seen_bssid[d][k] != g_net_rx_buf[8u + k]) { eq = 0; break; }
                                            if (eq) { dup = 1; break; }
                                        }
                                        if (!dup && slen <= 32u && soff + slen <= 512u && pos + 10u + slen <= 496u) {
                                            for (uint32_t k = 0u; k < 6u; k++) seen_bssid[ap_cnt][k] = g_net_rx_buf[8u + k];
                                            scan_pay[pos++] = slen;
                                            scan_pay[pos++] = ch;
                                            scan_pay[pos++] = rssi;
                                            scan_pay[pos++] = rsn;
                                            for (uint32_t k = 0u; k < 6u; k++) scan_pay[pos++] = g_net_rx_buf[8u + k];
                                            for (uint32_t k = 0u; k < slen; k++) scan_pay[pos++] = g_net_rx_buf[soff + k];
                                            ap_cnt++;
                                        }
                                    }
                                    if (blen < 0x7Cu) break;
                                    boff += (blen + 3u) & ~3u;
                                }
                            }
                            wifi_post_event_buf(ev_slot);
                            if (ev_type == 69u && ev_stat == 0u) ms = 3500u; /* WLC_E_STATUS_SUCCESS: scan complete! */
                        }
                    }
                    (void)el2_delay_ms(1ULL);
                }
            }
        }
        scan_pay[0] = status;
        scan_pay[1] = ap_cnt;
        scan_pay[2] = (uint8_t)(flags & 0xFFu);
        scan_pay[3] = (uint8_t)(flags >> 8);
        uint8_t hdr6[6] = { 0x57u, 0x46u, 0x85u, (uint8_t)seq, (uint8_t)(pos & 0xFFu), (uint8_t)(pos >> 8) };
        uint16_t crc = wifi_swf1_crc16(hdr6, scan_pay, pos);
        uint64_t hw = silo_wifi_swf1_build_hdr(0x85u, seq, pos, (uint32_t)crc);
        for (uint32_t i = 0u; i < 8u; i++) g_net_tx_buf[i] = (uint8_t)((hw >> (i * 8u)) & 0xFFu);
        for (uint32_t i = 0u; i < pos; i++) g_net_tx_buf[8u + i] = scan_pay[i];
        tx_len = 8u + pos;
    } else if (cmd == 6u) { /* WF_CMD_JOIN_REQ: dynamic runtime WPA2-PSK join + immediate PMK zeroize */
        uint32_t step_mask = 0u, status = 1u, link_st = 0u;
        int32_t fw_err = 0;
        uint64_t jr = silo_wifi_swf1_parse_join_req(flen);
        if (g_wifi_booted && (jr >> 63)) {
            uint32_t psk_off  = (uint32_t)((jr >> 40) & 0xFFFFu);
            uint32_t psk_len  = (uint32_t)((jr >> 32) & 0xFFu);
            uint32_t ssid_off = (uint32_t)((jr >> 16) & 0xFFFFu);
            uint32_t ssid_len = (uint32_t)(jr & 0xFFFFu);
            /* Copy dynamic SSID & PSK to temporary local stack buffers before IOCTLs overwrite g_net_rx_buf */
            uint8_t tmp_ssid[32], tmp_psk[64];
            for (uint32_t i = 0u; i < ssid_len && i < 32u; i++) tmp_ssid[i] = g_net_rx_buf[ssid_off + i];
            for (uint32_t i = 0u; i < psk_len  && i < 64u; i++) tmp_psk[i]  = g_net_rx_buf[psk_off + i];
            for (uint32_t i = 0u; i < psk_len  && (psk_off + i) < 512u; i++) g_net_rx_buf[psk_off + i] = 0u;

            uint32_t rlen = 0u;
            if (!g_wifi_is_up) {
                if (wifi_msgbuf_ioctl_var(3u, 800u, 0, 0u, &rlen, &fw_err) == 1) g_wifi_is_up = 1u;
            }
            wifi_enable_radio_events();
            if (wifi_msgbuf_ioctl_var(5u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x02u; /* infra */
            if (wifi_msgbuf_ioctl_var(6u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x04u; /* auth */
            if (psk_len > 0u) {
                if (wifi_msgbuf_ioctl_var(4u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x01u; /* sup_wpa=1 */
                uint8_t mfp0[8] = { 'm','f','p',0, 0,0,0,0 };
                (void)wifi_msgbuf_ioctl_raw(263u, mfp0, 8u, 8u, 400u, 0, 0u, &rlen, &fw_err);
                uint8_t eapv[20] = { 's','u','p','_','w','p','a','2','_','e','a','p','v','e','r',0, 0xFF,0xFF,0xFF,0xFF };
                (void)wifi_msgbuf_ioctl_raw(263u, eapv, 20u, 20u, 400u, 0, 0u, &rlen, &fw_err);
                uint8_t eapr[17] = { 'e','a','p','_','r','e','s','t','r','i','c','t',0, 0,0,0,0 };
                (void)wifi_msgbuf_ioctl_raw(263u, eapr, 17u, 17u, 400u, 0, 0u, &rlen, &fw_err);
                if (wifi_msgbuf_ioctl_var(7u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x08u; /* wsec AES */
                if (wifi_msgbuf_ioctl_var(8u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x10u; /* WPA2_PSK */
                for (uint32_t i = 0u; i < psk_len && i < 64u; i++) g_net_rx_buf[i] = tmp_psk[i];
                uint64_t req_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
                uint32_t tid = g_wifi_trans_id++;
                uint64_t pb = silo_wifi_build_wsec_pmk(0u, psk_len, wifi_next_ctrl_pktid(), tid, req_pa);
                if (pb >> 63) {
                    int rc = wifi_msgbuf_submit_and_wait((uint32_t)((pb >> 16) & 0xFFFFu), (uint32_t)(pb & 0xFFFFu),
                                                         tid, 800u, 0, 0u, &rlen, &fw_err);
                    if (rc == 1) step_mask |= 0x20u;
                }
                /* IMMEDIATE ZEROIZATION of PMK in Lean tx_buf, rx_buf, stack, AND DMA RAM! */
                (void)silo_wifi_zeroize_tx_range(40u, 264u);
                for (uint32_t i = 0u; i < 64u; i++) { tmp_psk[i] = 0u; g_net_rx_buf[i] = 0u; }
                volatile uint8_t * dma_req = (volatile uint8_t *)(uintptr_t)req_pa;
                for (uint32_t i = 0u; i < 264u; i++) dma_req[i] = 0u;
                el2_dcache_civac_range(req_pa, 512ULL);
                step_mask |= 0x40u; /* pmk_zeroized */
            } else {
                /* Open network: explicitly clear sup_wpa, mfp, eap_restrict, wsec, and wpa_auth! */
                uint8_t sup0[12] = { 's','u','p','_','w','p','a',0, 0,0,0,0 };
                uint8_t mfp0[8]  = { 'm','f','p',0, 0,0,0,0 };
                uint8_t eapr[17] = { 'e','a','p','_','r','e','s','t','r','i','c','t',0, 0,0,0,0 };
                uint8_t z4[4]    = { 0, 0, 0, 0 };
                (void)wifi_msgbuf_ioctl_raw(263u, sup0, 12u, 12u, 400u, 0, 0u, &rlen, &fw_err);
                (void)wifi_msgbuf_ioctl_raw(263u, mfp0, 8u, 8u, 400u, 0, 0u, &rlen, &fw_err);
                (void)wifi_msgbuf_ioctl_raw(263u, eapr, 17u, 17u, 400u, 0, 0u, &rlen, &fw_err);
                (void)wifi_msgbuf_ioctl_raw(134u, z4, 4u, 4u, 400u, 0, 0u, &rlen, &fw_err); /* WLC_SET_WSEC=0 */
                (void)wifi_msgbuf_ioctl_raw(165u, z4, 4u, 4u, 400u, 0, 0u, &rlen, &fw_err); /* WLC_SET_WPA_AUTH=0 */
                step_mask |= 0x01u;
            }
            g_wifi_join_ev_cnt = 0u;
            g_wifi_flow_created[0] = 0u;
            g_wifi_flow_created[1] = 0u;
            /* Re-assert WLC_UP right before WLC_SET_SSID so radio is guaranteed UP */
            uint8_t up0[4] = { 0, 0, 0, 0 };
            (void)wifi_msgbuf_ioctl_raw(2u, up0, 4u, 4u, 800u, 0, 0u, &rlen, &fw_err);
            for (uint32_t i = 0u; i < ssid_len && i < 32u; i++) g_net_rx_buf[i] = tmp_ssid[i];
            uint64_t req_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
            uint32_t tid = g_wifi_trans_id++;
            uint64_t sb = silo_wifi_build_set_ssid(0u, ssid_len, wifi_next_ctrl_pktid(), tid, req_pa);
            if (sb >> 63) {
                int rc = wifi_msgbuf_submit_and_wait((uint32_t)((sb >> 16) & 0xFFFFu), (uint32_t)(sb & 0xFFFFu),
                                                     tid, 1200u, 0, 0u, &rlen, &fw_err);
                if (rc == 1) {
                    step_mask |= 0x80u; status = 0u; link_st = 1u;
                    /* Poll up to 6.5s for on-chip association (2.4+5+6 GHz scan takes ~4.5s), recording WLC_E_* + WLC_GET_BSSID (23) */
                    uint64_t r2_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
                    uint64_t ev_ba = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 12u);
                    for (uint32_t tries = 0u; tries < 26u && link_st == 1u; tries++) {
                        for (uint32_t sub = 0u; sub < 25u; sub++) {
                            uint16_t wi = wifi_read_d2h_widx(0u);
                            while (g_wifi_d2h_ctrl_ridx != wi) {
                                uint64_t cpa = r2_pa + (uint64_t)(g_wifi_d2h_ctrl_ridx & 63u) * 24ULL;
                                el2_dcache_civac_range(cpa, 64ULL);
                                const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
                                g_wifi_d2h_ctrl_ridx = (uint16_t)((g_wifi_d2h_ctrl_ridx + 1u) & 63u);
                                wifi_write_d2h_ridx(0u, g_wifi_d2h_ctrl_ridx);
                                if (cp[0] == 0x0Eu) {
                                    uint32_t rid = (uint32_t)cp[4] | ((uint32_t)cp[5] << 8)
                                                 | ((uint32_t)cp[6] << 16) | ((uint32_t)cp[7] << 24);
                                    if (rid >= 0x0100u && rid < 0x0110u) {
                                        uint32_t es = rid - 0x0100u;
                                        uint64_t epa = ev_ba + (uint64_t)es * 2048ULL;
                                        el2_dcache_civac_range(epa, 256ULL);
                                        const uint8_t * ep = (const uint8_t *)(uintptr_t)epa;
                                        uint32_t rxo = g_wifi_dma_rxoffset;
                                        if (!(ep[rxo + 12u] == 0x88u && ep[rxo + 13u] == 0x6Cu) &&
                                            ep[12u] == 0x88u && ep[13u] == 0x6Cu) rxo = 0u;
                                        const uint8_t * pkt = ep + rxo;
                                        uint32_t et = ((uint32_t)pkt[28] << 24) | ((uint32_t)pkt[29] << 16)
                                                    | ((uint32_t)pkt[30] << 8)  | (uint32_t)pkt[31];
                                        uint32_t st = ((uint32_t)pkt[32] << 24) | ((uint32_t)pkt[33] << 16)
                                                    | ((uint32_t)pkt[34] << 8)  | (uint32_t)pkt[35];
                                        uint32_t rn = ((uint32_t)pkt[36] << 24) | ((uint32_t)pkt[37] << 16)
                                                    | ((uint32_t)pkt[38] << 8)  | (uint32_t)pkt[39];
                                        g_wifi_join_ev[g_wifi_join_ev_cnt & 7u] =
                                            ((et & 0xFFu) << 24) | ((st & 0xFFu) << 16) | (rn & 0xFFFFu);
                                        g_wifi_join_ev_cnt++;
                                        wifi_post_event_buf(es);
                                    }
                                }
                            }
                            (void)el2_delay_ms(10ULL);
                        }
                        uint8_t bssid_out[16];
                        memset(bssid_out, 0, sizeof(bssid_out));
                        int32_t bst = 0;
                        uint32_t blen = 0u;
                        if (wifi_msgbuf_ioctl_raw(23u, 0, 0u, 6u, 300u, bssid_out, 16u, &blen, &bst) == 1 && blen >= 6u) {
                            uint32_t nz = 0u;
                            for (uint32_t k = 0u; k < 6u; k++) nz |= bssid_out[k];
                            if (nz != 0u) {
                                for (uint32_t k = 0u; k < 6u; k++) g_wifi_bssid[k] = bssid_out[k];
                                link_st = 2u; /* Associated to real AP BSSID! */
                            }
                        }
                    }
                } else {
                    status = 2u;
                }
            }
        }
        uint32_t jw0 = (step_mask & 0xFFFFu) | ((status & 0xFFFFu) << 16);
        uint32_t jw1 = (link_st & 0xFFFFu) | (((uint32_t)(uint16_t)fw_err) << 16);
        uint8_t jpay[8];
        for (uint32_t i = 0u; i < 4u; i++) {
            jpay[i]      = (uint8_t)((jw0 >> (i * 8u)) & 0xFFu);
            jpay[4u + i] = (uint8_t)((jw1 >> (i * 8u)) & 0xFFu);
        }
        uint8_t jhdr6[6] = { 0x57u, 0x46u, 0x86u, (uint8_t)seq, 8u, 0u };
        uint16_t jcrc = wifi_swf1_crc16(jhdr6, jpay, 8u);
        uint64_t jhw  = silo_wifi_swf1_build_hdr(0x86u, seq, 8u, (uint32_t)jcrc);
        for (uint32_t i = 0u; i < 8u; i++) g_net_tx_buf[i] = (uint8_t)((jhw >> (i * 8u)) & 0xFFu);
        for (uint32_t i = 0u; i < 8u; i++) g_net_tx_buf[8u + i] = jpay[i];
        tx_len = 16u;
    }
    if (tx_len >= 8u && tx_len <= 512u) {
        for (uint32_t i = 0u; i < tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    }
}

/* ============================================================================
 * Track W7: Pure-Lean BCM4390 IPC v9 Data Plane + 802.3/ARP/DHCP/ICMP Ping
 * ============================================================================ */
static void wifi_flow_post_one_rx(uint32_t slot) {
    uint32_t s      = slot & 255u;
    uint64_t buf_pa = WIFI_RXPOOL_256_PA + (uint64_t)s * 2048ULL;
    if (silo_wifi_flow_build_rxbuf_post(0x0200u + s, 2048u, buf_pa) == 32ULL) {
        uint8_t * dst = (uint8_t *)(uintptr_t)(WIFI_RXPOST_RING_PA + (uint64_t)(g_wifi_rxpost_widx & 511u) * 32ULL);
        for (uint32_t b = 0u; b < 32u; b++) dst[b] = g_net_tx_buf[b];
        el2_dcache_civac_range((uint64_t)(uintptr_t)dst, 64ULL);
        g_wifi_rxpost_widx = (uint16_t)((g_wifi_rxpost_widx + 1u) & 511u);
        wifi_write_h2d_widx(1u, g_wifi_rxpost_widx);
        uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
        if (pcie2_b != 0u) {
            (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0140u,
                                           silo_wifi_flow_doorbell_word(1u, g_wifi_rxpost_widx));
        }
    }
}

static void wifi_flow_post_rx_pool(uint32_t count) {
    for (uint32_t i = 0u; i < count && i < 256u; i++) {
        uint64_t buf_pa = WIFI_RXPOOL_256_PA + (uint64_t)i * 2048ULL;
        if (silo_wifi_flow_build_rxbuf_post(0x0200u + i, 2048u, buf_pa) == 32ULL) {
            uint8_t * dst = (uint8_t *)(uintptr_t)(WIFI_RXPOST_RING_PA + (uint64_t)(g_wifi_rxpost_widx & 511u) * 32ULL);
            for (uint32_t b = 0u; b < 32u; b++) dst[b] = g_net_tx_buf[b];
            el2_dcache_civac_range((uint64_t)(uintptr_t)dst, 64ULL);
            g_wifi_rxpost_widx = (uint16_t)((g_wifi_rxpost_widx + 1u) & 511u);
        }
    }
    wifi_write_h2d_widx(1u, g_wifi_rxpost_widx);
    uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
    if (pcie2_b != 0u) {
        (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0140u,
                                       silo_wifi_flow_doorbell_word(1u, g_wifi_rxpost_widx));
    }
}

static void wifi_flow_drain_ctrl_events(void) {
    uint64_t ring2_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
    uint16_t widx = wifi_read_d2h_widx(0u);
    while (g_wifi_d2h_ctrl_ridx != widx) {
        uint32_t slot = (uint32_t)(g_wifi_d2h_ctrl_ridx & 63u);
        uint64_t cpa  = ring2_pa + (uint64_t)slot * 24ULL;
        el2_dcache_civac_range(cpa, 64ULL);
        const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
        uint8_t mtype = cp[0];
        uint32_t req_id = (uint32_t)cp[4] | ((uint32_t)cp[5] << 8)
                        | ((uint32_t)cp[6] << 16) | ((uint32_t)cp[7] << 24);
        g_wifi_d2h_ctrl_ridx = (uint16_t)((g_wifi_d2h_ctrl_ridx + 1u) & 63u);
        wifi_write_d2h_ridx(0u, g_wifi_d2h_ctrl_ridx);
        if (mtype == 0x0Eu && req_id >= 0x0100u && req_id < 0x0110u) {
            wifi_post_event_buf(req_id - 0x0100u);
        }
    }
}

static int wifi_flow_create_tx_ring(uint32_t flow_id, uint32_t da_hi16, uint32_t da_lo32,
                                    uint32_t sa_hi16, uint32_t sa_lo32, int32_t * out_st) {
    if (flow_id < 2u || flow_id > 3u) return -2;
    uint32_t fidx = flow_id - 2u;
    uint64_t ring_pa = silo_wifi_flow_dma_region(WIFI_DMA_BASE, fidx);
    uint8_t * rp = (uint8_t *)(uintptr_t)ring_pa;
    for (uint32_t i = 0u; i < 4096u; i++) rp[i] = 0u;
    el2_dcache_civac_range(ring_pa, 4096ULL);
    g_wifi_flow_widx[fidx] = 0u;
    wifi_write_h2d_widx(flow_id, 0u);

    uint32_t req_id = wifi_next_ctrl_pktid();
    if (silo_wifi_flow_build_create_req(req_id, flow_id, 64u, da_hi16, da_lo32,
                                        sa_hi16, sa_lo32, ring_pa) != 40ULL) return -3;
    wifi_ring_ctrl_submit(g_net_tx_buf, 40u);

    uint64_t ring2_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
    for (uint32_t ms = 0u; ms < 1000u; ms++) {
        uint16_t widx = wifi_read_d2h_widx(0u);
        while (g_wifi_d2h_ctrl_ridx != widx) {
            uint32_t slot = (uint32_t)(g_wifi_d2h_ctrl_ridx & 63u);
            uint64_t cpa  = ring2_pa + (uint64_t)slot * 24ULL;
            el2_dcache_civac_range(cpa, 64ULL);
            const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
            for (uint32_t i = 0u; i < 24u; i++) g_net_rx_buf[i] = cp[i];
            g_wifi_d2h_ctrl_ridx = (uint16_t)((g_wifi_d2h_ctrl_ridx + 1u) & 63u);
            wifi_write_d2h_ridx(0u, g_wifi_d2h_ctrl_ridx);
            if (cp[0] == 0x0Eu) {
                uint32_t erid = (uint32_t)cp[4] | ((uint32_t)cp[5] << 8)
                              | ((uint32_t)cp[6] << 16) | ((uint32_t)cp[7] << 24);
                if (erid >= 0x0100u && erid < 0x0110u) wifi_post_event_buf(erid - 0x0100u);
                continue;
            }
            if (cp[0] == 0x04u) {
                uint64_t pr = silo_wifi_flow_parse_create_cmplt(24u);
                if (pr >> 63) {
                    int16_t st = (int16_t)((pr >> 40) & 0xFFFFu);
                    if (out_st) *out_st = (int32_t)st;
                    if (st == 0) { g_wifi_flow_created[fidx] = 1u; return 1; }
                    return -1;
                }
            }
        }
        (void)el2_delay_ms(1ULL);
    }
    if (out_st) *out_st = -110;
    return 0;
}

static uint32_t wifi_flow_drain_tx_cmpl(void) {
    uint64_t ring3_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 3u);
    uint32_t cnt = 0u;
    uint16_t widx = wifi_read_d2h_widx(1u);
    while (g_wifi_d2h_tx_ridx != widx) {
        uint64_t cpa = ring3_pa + (uint64_t)(g_wifi_d2h_tx_ridx & 63u) * 24ULL;
        el2_dcache_civac_range(cpa, 64ULL);
        const uint8_t * cp = (const uint8_t *)(uintptr_t)cpa;
        for (uint32_t i = 0u; i < 24u; i++) g_net_rx_buf[i] = cp[i];
        g_wifi_d2h_tx_ridx = (uint16_t)((g_wifi_d2h_tx_ridx + 1u) & 63u);
        wifi_write_d2h_ridx(1u, g_wifi_d2h_tx_ridx);
        uint64_t tr = silo_wifi_flow_parse_tx_cmplt(24u);
        if (tr >> 63) {
            g_wifi_last_tx_st = (uint32_t)((tr >> 40) & 0xFFFFu);
            cnt++;
        }
    }
    return cnt;
}

static uint16_t wifi_read_h2d_ridx(uint32_t ring_id) {
    if (g_wifi_dma_idx) {
        uint64_t pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 6u);
        el2_dcache_civac_range(pa, 64ULL);
        if (g_wifi_idx_2b) return ((volatile uint16_t *)(uintptr_t)pa)[ring_id];
        return (uint16_t)(((volatile uint32_t *)(uintptr_t)pa)[ring_id] & 0xFFFFu);
    }
    return 0u;
}

static void wifi_dump_fw_cons_tail(uint32_t max_chars) {
    if (g_wifi_cons_addr < g_wifi_ram_base || g_wifi_cons_addr + 20u >= g_wifi_ram_end) return;
    uint32_t log_buf = silo_wifi_bcm_ram_read32(g_wifi_cons_addr + 8u);
    uint32_t log_sz  = silo_wifi_bcm_ram_read32(g_wifi_cons_addr + 12u);
    uint32_t log_idx = silo_wifi_bcm_ram_read32(g_wifi_cons_addr + 16u);
    if (log_buf < g_wifi_ram_base || log_buf >= g_wifi_ram_end || log_sz < 64u || log_sz > 65536u) return;
    usb_push_str("FW_CONS: ");
    uint32_t n = (log_idx > 0u && log_idx < max_chars) ? log_idx : max_chars;
    uint32_t start = (log_idx > n) ? (log_idx - n) : 0u;
    for (uint32_t o = (start & ~3u); o < start + n && (log_buf + o) < g_wifi_ram_end; o += 4u) {
        uint32_t cw = silo_wifi_bcm_ram_read32(log_buf + o);
        for (uint32_t k = 0u; k < 4u; k++) {
            uint8_t ch = (uint8_t)((cw >> (k * 8u)) & 0xFFu);
            if (ch >= 0x20u && ch <= 0x7Eu) usb_ring_push((char)ch);
            else if (ch == '\n') usb_ring_push(' ');
        }
    }
    usb_push_str("\n");
}

static int wifi_flow_tx_eth_frame(uint32_t flow_id, const uint8_t * eth_frame, uint32_t eth_len) {
    if (flow_id < 2u || flow_id > 3u || eth_len < 14u || eth_len > 1518u) return -1;
    uint32_t fidx = flow_id - 2u;
    uint32_t slot = g_wifi_tx_slot & 63u;
    g_wifi_tx_slot = (g_wifi_tx_slot + 1u) & 63u;
    uint64_t data_pa = silo_wifi_flow_dma_region(WIFI_DMA_BASE, 2u) + (uint64_t)slot * 2048ULL;
    uint8_t * dst_buf = (uint8_t *)(uintptr_t)data_pa;
    for (uint32_t i = 0u; i < eth_len; i++) dst_buf[i] = eth_frame[i];
    el2_dcache_civac_range(data_pa, (uint64_t)((eth_len + 63u) & ~63u));

    for (uint32_t i = 0u; i < 14u; i++) g_net_rx_buf[i] = eth_frame[i];
    if (silo_wifi_flow_build_tx_post(0x0300u + slot, eth_len, data_pa) != 48ULL) return -1;

    uint64_t ring_pa = silo_wifi_flow_dma_region(WIFI_DMA_BASE, fidx);
    uint16_t widx = g_wifi_flow_widx[fidx];
    uint8_t * desc = (uint8_t *)(uintptr_t)(ring_pa + (uint64_t)(widx & 63u) * 48ULL);
    for (uint32_t i = 0u; i < 48u; i++) desc[i] = g_net_tx_buf[i];
    el2_dcache_civac_range((uint64_t)(uintptr_t)desc, 64ULL);

    widx = (uint16_t)((widx + 1u) & 63u);
    g_wifi_flow_widx[fidx] = widx;
    wifi_write_h2d_widx(flow_id, widx);
    uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
    if (pcie2_b != 0u) {
        (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0140u,
                                       silo_wifi_flow_doorbell_word(flow_id, widx));
    }
    g_net_tx_pkts++;
    return 0;
}

/* ============================================================================
 * Debug-Only EL2 Crash Guard Fault Registry & Upstream Reporter
 * ============================================================================ */
typedef struct {
    uint64_t seq;
    uint64_t esr;
    uint64_t elr;
    uint64_t far;
    uint64_t lr;
    uint64_t sp;
    uint64_t aux;
    uint32_t vec_kind; /* 1=SYNC, 2=SERROR, 3=HWERR, 4=FATAL */
    uint32_t subsys;   /* 1=CORE,2=SELF_TEST,3=MODEM,4=WIFI,5=CAM,6=NFC,7=AUDIO,8=S2MPU,9=USB */
    uint32_t op;
    uint32_t valid;
} SiloFaultRecord;

static SiloFaultRecord g_fault_ring[16];
static uint32_t g_fault_total  = 0u;
static uint32_t g_guard_subsys = 1u;
static uint32_t g_guard_op     = 0u;

static const char * fault_kind_name(uint32_t k) {
    if (k == 1u) return "SYNC";
    if (k == 2u) return "SERROR";
    if (k == 3u) return "HWERR";
    if (k == 4u) return "FATAL";
    return "UNK";
}

static const char * fault_subsys_name(uint32_t s) {
    if (s == 1u) return "CORE";
    if (s == 2u) return "SELF_TEST";
    if (s == 3u) return "MODEM";
    if (s == 4u) return "WIFI";
    if (s == 5u) return "CAM";
    if (s == 6u) return "NFC";
    if (s == 7u) return "AUDIO";
    if (s == 8u) return "S2MPU";
    if (s == 9u) return "USB";
    return "UNK";
}

static uint32_t trap_fmt_str(char * b, uint32_t pos, uint32_t cap, const char * s) {
    while (*s && pos + 1u < cap) b[pos++] = *s++;
    return pos;
}

static uint32_t trap_fmt_dec(char * b, uint32_t pos, uint32_t cap, uint64_t v) {
    char tmp[24];
    uint32_t n = 0u;
    if (v == 0ULL) {
        if (pos + 1u < cap) b[pos++] = '0';
        return pos;
    }
    while (v > 0ULL && n < 23u) {
        tmp[n++] = (char)('0' + (v % 10ULL));
        v /= 10ULL;
    }
    while (n > 0u && pos + 1u < cap) b[pos++] = tmp[--n];
    return pos;
}

static uint32_t trap_fmt_hex64(char * b, uint32_t pos, uint32_t cap, uint64_t v) {
    static const char hx[] = "0123456789abcdef";
    pos = trap_fmt_str(b, pos, cap, "0x");
    for (int i = 60; i >= 0 && pos + 1u < cap; i -= 4) b[pos++] = hx[(v >> i) & 0xFULL];
    return pos;
}

static uint32_t trap_fmt_hex8(char * b, uint32_t pos, uint32_t cap, uint32_t v) {
    static const char hx[] = "0123456789abcdef";
    pos = trap_fmt_str(b, pos, cap, "0x");
    if (pos + 2u < cap) {
        b[pos++] = hx[(v >> 4) & 0xFu];
        b[pos++] = hx[v & 0xFu];
    }
    return pos;
}

static uint32_t format_trap_line(char * buf, uint32_t cap, const SiloFaultRecord * r, int fatal_tag) {
    uint32_t p = 0u;
    p = trap_fmt_str(buf, p, cap, fatal_tag ? "[FATAL_TRAP] seq=" : "[TRAP] seq=");
    p = trap_fmt_dec(buf, p, cap, r->seq);
    p = trap_fmt_str(buf, p, cap, " kind=");   p = trap_fmt_str(buf, p, cap, fault_kind_name(r->vec_kind));
    p = trap_fmt_str(buf, p, cap, " subsys="); p = trap_fmt_str(buf, p, cap, fault_subsys_name(r->subsys));
    p = trap_fmt_str(buf, p, cap, " op=");     p = trap_fmt_dec(buf, p, cap, (uint64_t)r->op);
    p = trap_fmt_str(buf, p, cap, " ec=");     p = trap_fmt_hex8(buf, p, cap, (uint32_t)((r->esr >> 26) & 0x3FULL));
    p = trap_fmt_str(buf, p, cap, " esr=");    p = trap_fmt_hex64(buf, p, cap, r->esr);
    p = trap_fmt_str(buf, p, cap, " elr=");    p = trap_fmt_hex64(buf, p, cap, r->elr);
    p = trap_fmt_str(buf, p, cap, " far=");    p = trap_fmt_hex64(buf, p, cap, r->far);
    p = trap_fmt_str(buf, p, cap, " lr=");     p = trap_fmt_hex64(buf, p, cap, r->lr);
    p = trap_fmt_str(buf, p, cap, " sp=");     p = trap_fmt_hex64(buf, p, cap, r->sp);
    p = trap_fmt_str(buf, p, cap, " aux=");    p = trap_fmt_hex64(buf, p, cap, r->aux);
    if (p + 1u < cap) buf[p++] = '\n';
    buf[p] = '\0';
    return p;
}

static void wifi_debug_send_udp_line(const char * line, uint32_t len) {
    if (g_hw.is_qemu_virt || !g_wifi_booted || !g_wifi_flow_created[0]) return;
    if (g_wifi_dhcp_ip == 0u || g_beeper_proxy_ip == 0u) return;
    uint32_t dmhi = (g_beeper_proxy_mac_hi | g_beeper_proxy_mac_lo) ? g_beeper_proxy_mac_hi : g_wifi_gw_mac_hi;
    uint32_t dmlo = (g_beeper_proxy_mac_hi | g_beeper_proxy_mac_lo) ? g_beeper_proxy_mac_lo : g_wifi_gw_mac_lo;
    if ((dmhi | dmlo) == 0u) return;

    uint32_t plen = (len > 420u) ? 420u : len;
    uint8_t pkt[512];
    pkt[0]  = (uint8_t)((dmhi >> 8) & 0xFFu);
    pkt[1]  = (uint8_t)(dmhi & 0xFFu);
    pkt[2]  = (uint8_t)((dmlo >> 24) & 0xFFu);
    pkt[3]  = (uint8_t)((dmlo >> 16) & 0xFFu);
    pkt[4]  = (uint8_t)((dmlo >> 8) & 0xFFu);
    pkt[5]  = (uint8_t)(dmlo & 0xFFu);
    pkt[6]  = (uint8_t)((g_wifi_my_mac_hi >> 8) & 0xFFu);
    pkt[7]  = (uint8_t)(g_wifi_my_mac_hi & 0xFFu);
    pkt[8]  = (uint8_t)((g_wifi_my_mac_lo >> 24) & 0xFFu);
    pkt[9]  = (uint8_t)((g_wifi_my_mac_lo >> 16) & 0xFFu);
    pkt[10] = (uint8_t)((g_wifi_my_mac_lo >> 8) & 0xFFu);
    pkt[11] = (uint8_t)(g_wifi_my_mac_lo & 0xFFu);
    pkt[12] = 0x08u; pkt[13] = 0x00u;

    uint32_t tot_len = 28u + plen;
    pkt[14] = 0x45u; pkt[15] = 0x00u;
    pkt[16] = (uint8_t)(tot_len >> 8); pkt[17] = (uint8_t)(tot_len & 0xFFu);
    pkt[18] = (uint8_t)((g_fault_total >> 8) & 0xFFu);
    pkt[19] = (uint8_t)(g_fault_total & 0xFFu);
    pkt[20] = 0x40u; pkt[21] = 0x00u;
    pkt[22] = 64u;   pkt[23] = 17u;
    pkt[24] = 0u;    pkt[25] = 0u;
    pkt[26] = (uint8_t)((g_wifi_dhcp_ip >> 24) & 0xFFu);
    pkt[27] = (uint8_t)((g_wifi_dhcp_ip >> 16) & 0xFFu);
    pkt[28] = (uint8_t)((g_wifi_dhcp_ip >> 8) & 0xFFu);
    pkt[29] = (uint8_t)(g_wifi_dhcp_ip & 0xFFu);
    pkt[30] = (uint8_t)((g_beeper_proxy_ip >> 24) & 0xFFu);
    pkt[31] = (uint8_t)((g_beeper_proxy_ip >> 16) & 0xFFu);
    pkt[32] = (uint8_t)((g_beeper_proxy_ip >> 8) & 0xFFu);
    pkt[33] = (uint8_t)(g_beeper_proxy_ip & 0xFFu);

    uint32_t csum = 0u;
    for (uint32_t i = 14u; i < 34u; i += 2u) {
        csum += ((uint32_t)pkt[i] << 8) | (uint32_t)pkt[i + 1u];
    }
    while (csum >> 16) csum = (csum & 0xFFFFu) + (csum >> 16);
    csum = (~csum) & 0xFFFFu;
    pkt[24] = (uint8_t)(csum >> 8);
    pkt[25] = (uint8_t)(csum & 0xFFu);

    uint32_t udp_len = 8u + plen;
    pkt[34] = 0x13u; pkt[35] = 0xF7u; /* 5111 */
    pkt[36] = 0x13u; pkt[37] = 0xF7u; /* 5111 */
    pkt[38] = (uint8_t)(udp_len >> 8); pkt[39] = (uint8_t)(udp_len & 0xFFu);
    pkt[40] = 0u; pkt[41] = 0u;
    for (uint32_t i = 0u; i < plen; i++) pkt[42u + i] = (uint8_t)line[i];
    (void)wifi_flow_tx_eth_frame(2u, pkt, 42u + plen);
}

static void silo_fault_record(uint32_t vec_kind, uint32_t subsys, uint32_t op,
                              uint64_t esr, uint64_t elr, uint64_t far,
                              uint64_t lr, uint64_t sp, uint64_t aux)
{
    uint32_t idx = g_fault_total & 15u;
    g_fault_total++;
    SiloFaultRecord * r = &g_fault_ring[idx];
    r->seq      = (uint64_t)g_fault_total;
    r->vec_kind = vec_kind;
    r->subsys   = subsys;
    r->op       = op;
    r->esr      = esr;
    r->elr      = elr;
    r->far      = far;
    r->lr       = lr;
    r->sp       = sp;
    r->aux      = aux;
    r->valid    = 1u;

    char line[320];
    uint32_t len = format_trap_line(line, sizeof(line), r, vec_kind == 4u);
    usb_push_str(line);
    if (g_usb_online && !g_hw.is_qemu_virt) {
        (void)silo_usb_poll();
        usb_tx_drain_chunk();
    }
    wifi_debug_send_udp_line(line, len);
}

static void silo_fault_dump_usb(void) {
    uint32_t s2h1 = g_hw.is_qemu_virt ? 0u : el2_hw_read32(0x12092000ULL);
    usb_push_str("FAULTS total="); usb_push_dec((uint64_t)g_fault_total);
    usb_push_str(" guard="); usb_push_dec((uint64_t)SILO_DEBUG_CRASH_GUARD);
    usb_push_str(" lastSubsys="); usb_push_str(fault_subsys_name(g_guard_subsys));
    usb_push_str(" lastOp="); usb_push_dec((uint64_t)g_guard_op);
    usb_push_str(" s2mpuHsi1Flt="); usb_push_hex64((uint64_t)s2h1);
    usb_push_str("\n");

    uint32_t count = (g_fault_total < 16u) ? g_fault_total : 16u;
    uint32_t oldest = (g_fault_total >= 16u) ? (g_fault_total - 16u) : 0u;
    char line[320];
    for (uint32_t k = 0u; k < count; k++) {
        const SiloFaultRecord * r = &g_fault_ring[(oldest + k) & 15u];
        if (!r->valid) continue;
        (void)format_trap_line(line, sizeof(line), r, r->vec_kind == 4u);
        usb_push_str(line);
    }
}

static int __attribute__((noinline)) el2_guard_exec_u64(
    uint32_t subsys, uint32_t op,
    uint64_t (*fn)(uint64_t, uint32_t),
    uint64_t a0, uint32_t a1, uint64_t * out)
{
#if SILO_DEBUG_CRASH_GUARD
    struct el2_guard_ctx ctx;
    g_guard_subsys    = subsys;
    g_guard_op        = op;
    g_guard_mmio_addr = 0ULL;
    if (el2_guard_enter(&ctx) != 0) {
        uint64_t maddr = g_guard_mmio_addr;
        g_guard_mmio_addr = 0ULL;
        uint32_t vk  = maddr ? 3u : (uint32_t)ctx.vec_kind;
        uint64_t far = maddr ? maddr : ctx.far;
        uint64_t aux = maddr ? maddr : a0;
        silo_fault_record(vk, subsys, op, ctx.esr, ctx.elr, far,
                          ctx.fault_lr, ctx.fault_sp, aux);
        if (out) *out = 0ULL;
        return -1;
    }
    uint64_t res = fn(a0, a1);
    el2_guard_leave(&ctx);
    if (out) *out = res;
    return 0;
#else
    (void)subsys;
    (void)op;
    if (out) *out = fn(a0, a1);
    return 0;
#endif
}

static uint32_t wifi_flow_poll_rx_eth(uint8_t * out_eth, uint32_t out_cap) {
    uint16_t widx = wifi_read_d2h_widx(2u);
    if (widx == g_wifi_d2h_rx_ridx) return 0u;

    uint32_t item_sz = g_wifi_rev7 ? 40u : 32u;
    uint64_t cpl_pa  = WIFI_RXCMPL_RING_PA + (uint64_t)(g_wifi_d2h_rx_ridx & 511u) * item_sz;
    el2_dcache_civac_range(cpl_pa, 64ULL);
    const uint8_t * cpl = (const uint8_t *)(uintptr_t)cpl_pa;
    for (uint32_t i = 0u; i < item_sz; i++) g_net_rx_buf[i] = cpl[i];

    g_wifi_d2h_rx_ridx = (uint16_t)((g_wifi_d2h_rx_ridx + 1u) & 511u);
    wifi_write_d2h_ridx(2u, g_wifi_d2h_rx_ridx);

    uint64_t parsed = silo_wifi_flow_parse_rx_cmplt(item_sz);
    if ((parsed >> 63) == 0ULL) return 0u;
    uint32_t pkt_id   = (uint32_t)(parsed & 0xFFFFFFu);
    uint32_t data_len = (uint32_t)((parsed >> 24) & 0xFFFFu);
    uint32_t data_off = (uint32_t)((parsed >> 40) & 0xFFFFu);
    if (data_off == 0u) data_off = g_wifi_dma_rxoffset;
    if (pkt_id < 0x0200u || pkt_id >= 0x0300u) return 0u;

    uint32_t slot = pkt_id - 0x0200u;
    uint32_t copy_n = 0u;
    if (data_len > 0u && data_off + data_len <= 2048u) {
        uint64_t buf_pa = WIFI_RXPOOL_256_PA + (uint64_t)slot * 2048ULL;
        el2_dcache_civac_range(buf_pa, 2048ULL);
        const uint8_t * frame = (const uint8_t *)(uintptr_t)(buf_pa + data_off);
        copy_n = (data_len <= out_cap) ? data_len : out_cap;
        for (uint32_t i = 0u; i < copy_n; i++) out_eth[i] = frame[i];
        g_net_rx_pkts++;
    }
    wifi_flow_post_one_rx(slot);
    return copy_n;
}

static uint32_t le32_read(const uint8_t * p);

static void wifi_run_dhcp_and_ping(void) {
    if (!g_wifi_booted) {
        usb_push_str("WIFI DATA ERR: BCM4390 not booted (run 'f' first)\n");
        return;
    }
    wifi_flow_drain_ctrl_events();
    /* Ensure local MAC is populated */
    uint32_t mac_nz = g_wifi_mac[0] | g_wifi_mac[1] | g_wifi_mac[2] | g_wifi_mac[3] | g_wifi_mac[4] | g_wifi_mac[5];
    if (mac_nz == 0u) {
        uint8_t mb[32]; uint32_t ml = 0u; int32_t mst = 0;
        if (wifi_msgbuf_ioctl_var(1u, 600u, mb, 32u, &ml, &mst) == 1 && ml >= 6u) {
            for (uint32_t i = 0u; i < 6u; i++) g_wifi_mac[i] = mb[i];
        }
    }
    uint32_t my_mac_hi = ((uint32_t)g_wifi_mac[0] << 8) | (uint32_t)g_wifi_mac[1];
    uint32_t my_mac_lo = ((uint32_t)g_wifi_mac[2] << 24) | ((uint32_t)g_wifi_mac[3] << 16)
                       | ((uint32_t)g_wifi_mac[4] << 8)  | (uint32_t)g_wifi_mac[5];

    /* Check live AP BSSID via WLC_GET_BSSID (23) */
    uint32_t bssid_ok = 0u;
    for (uint32_t tr = 0u; tr < 8u && !bssid_ok; tr++) {
        uint8_t bb[16]; memset(bb, 0, sizeof(bb));
        uint32_t bl = 0u; int32_t bst = 0;
        if (wifi_msgbuf_ioctl_raw(23u, 0, 0u, 6u, 400u, bb, 16u, &bl, &bst) == 1 && bl >= 6u) {
            uint32_t nz = bb[0] | bb[1] | bb[2] | bb[3] | bb[4] | bb[5];
            if (nz != 0u) {
                for (uint32_t i = 0u; i < 6u; i++) g_wifi_bssid[i] = bb[i];
                bssid_ok = 1u;
            }
        }
        if (!bssid_ok) (void)el2_delay_ms(200ULL);
    }
    uint32_t bssid_hi = ((uint32_t)g_wifi_bssid[0] << 8) | (uint32_t)g_wifi_bssid[1];
    uint32_t bssid_lo = ((uint32_t)g_wifi_bssid[2] << 24) | ((uint32_t)g_wifi_bssid[3] << 16)
                      | ((uint32_t)g_wifi_bssid[4] << 8)  | (uint32_t)g_wifi_bssid[5];

    if (!bssid_ok) {
        usb_push_str("WIFI DATA: MAC="); usb_push_mac6(my_mac_hi, my_mac_lo);
        usb_push_str(" BSSID=unassoc");
        if (g_wifi_join_ev_cnt > 0u) {
            usb_push_str(" JEV("); usb_push_dec((uint64_t)g_wifi_join_ev_cnt); usb_push_str(")=");
            uint32_t n = (g_wifi_join_ev_cnt < 4u) ? g_wifi_join_ev_cnt : 4u;
            for (uint32_t k = 0u; k < n; k++) {
                if (k > 0u) usb_ring_push(',');
                usb_push_hex64((uint64_t)g_wifi_join_ev[(g_wifi_join_ev_cnt - n + k) & 7u]);
            }
        }
        usb_push_str("\n");
        wifi_dump_fw_cons_tail(220u);
        return;
    }

    /* Ensure ARP/ND offloads & eap_restrict are OFF and allmulti=1 so all LAN/DHCP/ARP frames reach host Ring 4! */
    {
        uint32_t rl = 0u; int32_t st = 0;
        uint8_t aol[12] = { 'a','r','p','_','o','l',0, 0,0,0,0,0 };
        (void)wifi_msgbuf_ioctl_raw(263u, aol, 11u, 11u, 300u, 0, 0u, &rl, &st);
        uint8_t am1[13] = { 'a','l','l','m','u','l','t','i',0, 1,0,0,0 };
        (void)wifi_msgbuf_ioctl_raw(263u, am1, 13u, 13u, 300u, 0, 0u, &rl, &st);
        uint8_t er0[17] = { 'e','a','p','_','r','e','s','t','r','i','c','t',0, 0,0,0,0 };
        (void)wifi_msgbuf_ioctl_raw(263u, er0, 17u, 17u, 300u, 0, 0u, &rl, &st);
        uint8_t pr1[4] = { 1, 0, 0, 0 }; /* WLC_SET_PROMISC (10) = 1 */
        (void)wifi_msgbuf_ioctl_raw(10u, pr1, 4u, 4u, 300u, 0, 0u, &rl, &st);
    }
    /* 1. Post 256 RX buffers on 512-slot Ring 1 (H2D_RXPOST) so D11 RX FIFO is 100% fed! */
    if (g_wifi_rxpost_widx == 0u) wifi_flow_post_rx_pool(256u);

    /* 2. Create STA TX Flowring 0 (flow_ring_id = 2) with da = AP_BSSID (Broadcom STA mode single-flowring rule!) */
    int32_t fl2_st = 0;
    int fl2_rc = g_wifi_flow_created[0] ? 1
               : wifi_flow_create_tx_ring(2u, bssid_hi, bssid_lo, my_mac_hi, my_mac_lo, &fl2_st);

    usb_push_str("WIFI DATA: MAC="); usb_push_mac6(my_mac_hi, my_mac_lo);
    usb_push_str(" BSSID="); usb_push_mac6(bssid_hi, bssid_lo);
    usb_push_str(" FLOW2="); usb_push_dec((uint64_t)(fl2_rc == 1 ? 1u : 0u));
    usb_push_str("(st="); usb_push_hex64((uint64_t)(uint32_t)fl2_st); usb_push_str(")");
    if (g_wifi_join_ev_cnt > 0u) {
        usb_push_str(" JEV("); usb_push_dec((uint64_t)g_wifi_join_ev_cnt); usb_push_str(")=");
        uint32_t n = (g_wifi_join_ev_cnt < 4u) ? g_wifi_join_ev_cnt : 4u;
        for (uint32_t k = 0u; k < n; k++) {
            if (k > 0u) usb_ring_push(',');
            usb_push_hex64((uint64_t)g_wifi_join_ev[(g_wifi_join_ev_cnt - n + k) & 7u]);
        }
    }
    usb_push_str("\n");
    if (fl2_rc != 1) return;

    /* 3. Pure-Lean RFC 2131 DHCP Client: DISCOVER -> OFFER -> REQUEST -> ACK */
    static uint8_t eth_rx[1600];
    static uint8_t eth_tx[512];
    uint32_t xid = 0x5110BEEFu + (uint32_t)(g_wifi_tx_slot & 0xFFu);
    uint32_t dhcp_stage = 0u; /* 0=DISCOVER, 1=REQUEST, 2=BOUND */
    uint32_t offer_ip = 0u, srv_ip = 0u, my_ip = 0u, gw_ip = 0u, dns_ip = 0u, mask_ip = 0u;
    uint32_t rx_frames = 0u, tx_cmpls = 0u, last_etype = 0u;

    for (uint32_t ms = 0u; ms < 6000u && dhcp_stage < 2u; ms++) {
        if ((dhcp_stage == 0u && (ms == 0u || ms == 1500u || ms == 3000u)) ||
            (dhcp_stage == 1u && (ms == 0u || (ms % 1200u) == 0u))) {
            uint64_t dlen = (dhcp_stage == 0u)
                ? silo_wifinet_build_dhcp(1u, my_mac_hi, my_mac_lo, xid, 0u, 0u)
                : silo_wifinet_build_dhcp(3u, my_mac_hi, my_mac_lo, xid, offer_ip, srv_ip);
            if (dlen >= 300ULL && dlen <= 512ULL) {
                for (uint32_t i = 0u; i < (uint32_t)dlen; i++) eth_tx[i] = g_net_tx_buf[i];
                /* On attempt 0 & 1 (and DHCPREQUEST), clear BOOTP BROADCAST flag (0x8000 -> 0x0000) so APs with
                 * Guest Broadcast Filtering deliver unicast DHCPOFFER/DHCPACK directly to our MAC! (RFC 768: UDP csum 0 = optional for IPv4) */
                if (ms < 2500u || dhcp_stage == 1u) {
                    eth_tx[52] = 0u; eth_tx[53] = 0u;
                    eth_tx[40] = 0u; eth_tx[41] = 0u;
                }
                (void)wifi_flow_tx_eth_frame(2u, eth_tx, (uint32_t)dlen);
            }
        }
        tx_cmpls += wifi_flow_drain_tx_cmpl();
        wifi_flow_drain_ctrl_events();
        uint32_t rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        while (rlen >= 14u) {
            rx_frames++;
            last_etype = ((uint32_t)eth_rx[12] << 8) | (uint32_t)eth_rx[13];
            uint32_t clen = (rlen <= 1600u) ? rlen : 1600u;
            for (uint32_t i = 0u; i < clen; i++) g_net_rx_buf[i] = eth_rx[i];
            uint64_t dr = silo_wifinet_parse_dhcp(clen, xid);
            if (dr >> 63) {
                uint32_t mtype = (uint32_t)((dr >> 56) & 0x7Fu);
                uint32_t yip   = (uint32_t)(dr & 0xFFFFFFFFULL);
                if (mtype == 2u && dhcp_stage == 0u) {
                    offer_ip = yip;
                    uint64_t sv = silo_wifinet_dhcp_opt_ip(clen, 54u);
                    srv_ip = (sv >> 63) ? (uint32_t)(sv & 0xFFFFFFFFULL) : 0u;
                    dhcp_stage = 1u;
                    uint64_t rql = silo_wifinet_build_dhcp(3u, my_mac_hi, my_mac_lo, xid, offer_ip, srv_ip);
                    if (rql >= 300ULL && rql <= 512ULL) {
                        for (uint32_t i = 0u; i < (uint32_t)rql; i++) eth_tx[i] = g_net_tx_buf[i];
                        eth_tx[52] = 0u; eth_tx[53] = 0u;
                        eth_tx[40] = 0u; eth_tx[41] = 0u;
                        (void)wifi_flow_tx_eth_frame(2u, eth_tx, (uint32_t)rql);
                    }
                } else if (mtype == 5u) {
                    my_ip = yip;
                    uint64_t o_gw  = silo_wifinet_dhcp_opt_ip(clen, 3u);
                    uint64_t o_dns = silo_wifinet_dhcp_opt_ip(clen, 6u);
                    uint64_t o_msk = silo_wifinet_dhcp_opt_ip(clen, 1u);
                    if (o_gw  >> 63) gw_ip   = (uint32_t)(o_gw  & 0xFFFFFFFFULL);
                    if (o_dns >> 63) dns_ip  = (uint32_t)(o_dns & 0xFFFFFFFFULL);
                    if (o_msk >> 63) mask_ip = (uint32_t)(o_msk & 0xFFFFFFFFULL);
                    dhcp_stage = 2u;
                }
            }
            rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        }
        (void)el2_delay_ms(1ULL);
    }

    usb_push_str("WIFI DHCP: stage="); usb_push_dec((uint64_t)dhcp_stage);
    usb_push_str(" rx="); usb_push_dec((uint64_t)rx_frames);
    usb_push_str(" txc="); usb_push_dec((uint64_t)tx_cmpls);
    usb_push_str(" txSt="); usb_push_hex64((uint64_t)g_wifi_last_tx_st);
    usb_push_str(" r1r="); usb_push_dec((uint64_t)wifi_read_h2d_ridx(1u));
    usb_push_str(" r4w="); usb_push_dec((uint64_t)wifi_read_d2h_widx(2u));
    usb_push_str(" etype="); usb_push_hex64((uint64_t)last_etype);
    if (dhcp_stage == 2u) {
        g_wifi_dhcp_ip = my_ip; g_wifi_dhcp_mask = mask_ip ? mask_ip : 0xFFFFFF00u;
        g_wifi_gw_ip = gw_ip; g_wifi_dns_ip = dns_ip;
        g_wifi_my_mac_hi = my_mac_hi; g_wifi_my_mac_lo = my_mac_lo;
        g_net_resolved_ip = my_ip;
        usb_push_str(" IP="); usb_push_ipv4(my_ip);
        usb_push_str(" MASK="); usb_push_ipv4(mask_ip);
        usb_push_str(" GW="); usb_push_ipv4(gw_ip);
        usb_push_str(" DNS="); usb_push_ipv4(dns_ip);
    }
    usb_push_str("\n");
    if (dhcp_stage != 2u || gw_ip == 0u) {
        /* Print Ring 3 raw TX completion + WLC_GET_VAR "counters" (txframe/txerror/rxframe/rxbyte) + FW_CONS */
        uint64_t r3_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 3u);
        el2_dcache_civac_range(r3_pa, 64ULL);
        const volatile uint64_t * r3q = (const volatile uint64_t *)(uintptr_t)r3_pa;
        usb_push_str("TXC0="); usb_push_hex64(r3q[0]); usb_push_str(" "); usb_push_hex64(r3q[1]);
        usb_push_str(" r2w="); usb_push_dec((uint64_t)wifi_read_d2h_widx(0u));
        usb_push_str(" r3w="); usb_push_dec((uint64_t)wifi_read_d2h_widx(1u));
        usb_push_str(" r4w="); usb_push_dec((uint64_t)wifi_read_d2h_widx(2u));
        usb_push_str(" h2r="); usb_push_dec((uint64_t)wifi_read_h2d_ridx(2u));
        uint8_t creq[12] = { 'c','o','u','n','t','e','r','s',0, 0,0,0 };
        uint32_t cl = 0u; int32_t cst = 0;
        static uint8_t cout[2048];
        memset(cout, 0, sizeof(cout));
        if (wifi_msgbuf_ioctl_raw(262u, creq, 9u, 2048u, 500u, cout, 2048u, &cl, &cst) == 1 && cl >= 120u) {
            /* Walk wl_cnt_info_t (ver:u16, datalen:u16) XTLV list for WL_CNT_XTLV_WLC (0x0100) */
            uint32_t xoff = 4u;
            while (xoff + 4u <= cl) {
                uint32_t xid  = (uint32_t)cout[xoff] | ((uint32_t)cout[xoff + 1u] << 8);
                uint32_t xlen = (uint32_t)cout[xoff + 2u] | ((uint32_t)cout[xoff + 3u] << 8);
                if (xid == 0x0100u && xoff + 4u + 160u <= cl) {
                    const uint8_t * w = cout + xoff + 4u;
                    usb_push_str(" maxRx="); usb_push_dec((uint64_t)g_wifi_max_rxbufs);
                    usb_push_str(" wlc_nz:");
                    uint32_t nw = xlen >> 2;
                    if (nw > 48u) nw = 48u;
                    for (uint32_t k = 0u; k < nw; k++) {
                        uint32_t v = le32_read(w + k * 4u);
                        if (v != 0u) {
                            usb_ring_push(' '); usb_push_dec((uint64_t)k);
                            usb_ring_push('='); usb_push_dec((uint64_t)v);
                        }
                    }
                    if ((xlen >> 2) > 211u) {
                        usb_push_str(" nobuf(frag/cmpl/haddr/data)=");
                        usb_push_dec((uint64_t)le32_read(w + 198u * 4u)); usb_ring_push('/');
                        usb_push_dec((uint64_t)le32_read(w + 199u * 4u)); usb_ring_push('/');
                        usb_push_dec((uint64_t)le32_read(w + 200u * 4u)); usb_ring_push('/');
                        usb_push_dec((uint64_t)le32_read(w + 211u * 4u));
                    }
                    break;
                }
                xoff += (4u + xlen + 3u) & ~3u;
                if (xlen == 0u) break;
            }
        }
        uint64_t r4_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 4u);
        uint64_t rx0_pa = silo_wifi_flow_dma_region(WIFI_DMA_BASE, 3u);
        el2_dcache_civac_range(r4_pa, 64ULL);
        el2_dcache_civac_range(rx0_pa, 128ULL);
        usb_push_str(" r4q0="); usb_push_hex64(*(const volatile uint64_t *)(uintptr_t)r4_pa);
        usb_push_str(" rx0="); usb_push_hex64(*(const volatile uint64_t *)(uintptr_t)(rx0_pa + g_wifi_dma_rxoffset));
        usb_push_str(" rxo="); usb_push_dec((uint64_t)g_wifi_dma_rxoffset);
        usb_push_str(" d2h3="); usb_push_dec((uint64_t)wifi_read_d2h_widx(3u));
        usb_push_str(" d2h4="); usb_push_dec((uint64_t)wifi_read_d2h_widx(4u));
        usb_push_str("\n");
        wifi_dump_fw_cons_tail(220u);
        return;
    }

    /* 4. Pure-Lean ARP Resolve for Router Gateway MAC */
    uint32_t gw_mac_ok = 0u, gw_mhi = 0u, gw_mlo = 0u;
    for (uint32_t ms = 0u; ms < 2500u && !gw_mac_ok; ms++) {
        if (ms == 0u || ms == 800u || ms == 1600u) {
            uint64_t alen = silo_wifinet_build_arp_req(my_mac_hi, my_mac_lo, my_ip, gw_ip);
            if (alen >= 42ULL && alen <= 64ULL) {
                for (uint32_t i = 0u; i < (uint32_t)alen; i++) eth_tx[i] = g_net_tx_buf[i];
                (void)wifi_flow_tx_eth_frame(2u, eth_tx, (uint32_t)alen);
            }
        }
        tx_cmpls += wifi_flow_drain_tx_cmpl();
        uint32_t rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        while (rlen >= 42u) {
            uint32_t clen = (rlen <= 1600u) ? rlen : 1600u;
            for (uint32_t i = 0u; i < clen; i++) g_net_rx_buf[i] = eth_rx[i];
            uint64_t ar = silo_wifinet_parse_arp(clen, gw_ip);
            if (((ar >> 60) & 0xFu) == 2u) {
                gw_mhi = (uint32_t)((ar >> 32) & 0xFFFFULL);
                gw_mlo = (uint32_t)(ar & 0xFFFFFFFFULL);
                gw_mac_ok = 1u;
                break;
            }
            uint64_t arq = silo_wifinet_parse_arp(clen, my_ip);
            if (((arq >> 60) & 0xFu) == 1u) {
                uint32_t phi = (uint32_t)((arq >> 32) & 0xFFFFULL);
                uint32_t plo = (uint32_t)(arq & 0xFFFFFFFFULL);
                uint32_t pip = ((uint32_t)eth_rx[28] << 24) | ((uint32_t)eth_rx[29] << 16)
                             | ((uint32_t)eth_rx[30] << 8)  | (uint32_t)eth_rx[31];
                if (silo_wifinet_build_arp_reply(my_mac_hi, my_mac_lo, phi, plo, my_ip, pip) == 42ULL) {
                    for (uint32_t i = 0u; i < 42u; i++) eth_tx[i] = g_net_tx_buf[i];
                    (void)wifi_flow_tx_eth_frame(2u, eth_tx, 42u);
                }
            }
            rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        }
        (void)el2_delay_ms(1ULL);
    }
    if (gw_mac_ok) { g_wifi_gw_mac_hi = gw_mhi; g_wifi_gw_mac_lo = gw_mlo; }
    else if (bssid_ok) { gw_mhi = bssid_hi; gw_mlo = bssid_lo; gw_mac_ok = 1u; }

    /* In Broadcom infra STA mode (infra=1), Flowring 2 (da = AP_BSSID) handles BOTH broadcast & unicast! */
    uint32_t uni_flow = 2u;
    usb_push_str("WIFI ARP: GW_MAC=");
    if (gw_mac_ok) usb_push_mac6(gw_mhi, gw_mlo); else usb_push_str("none");
    usb_push_str("\n");
    if (!gw_mac_ok) return;

    /* 5. Pure-Lean Over-The-Air ICMP Ping to Router GW AND 1.1.1.1 (Cloudflare)! */
    uint32_t targets[2] = { gw_ip, 0x01010101u };
    const char * labels[2] = { "PING_GW", "PING_1.1.1.1" };
    uint64_t freq = 24576000ULL;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
    if (freq == 0ULL) freq = 24576000ULL;

    for (uint32_t t = 0u; t < 2u; t++) {
        uint32_t seq = t + 1u;
        uint32_t ok = 0u, ttl = 0u, rtt_ms = 0u, rep_ip = 0u;
        uint64_t t0 = 0ULL;
        for (uint32_t ms = 0u; ms < 2500u && !ok; ms++) {
            if (ms == 0u || ms == 1000u) {
                uint64_t plen = silo_wifinet_build_icmp_ping(my_mac_hi, my_mac_lo, gw_mhi, gw_mlo, my_ip, targets[t], seq);
                if (plen >= 52ULL && plen <= 128ULL) {
                    for (uint32_t i = 0u; i < (uint32_t)plen; i++) eth_tx[i] = g_net_tx_buf[i];
                    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
                    (void)wifi_flow_tx_eth_frame(uni_flow, eth_tx, (uint32_t)plen);
                }
            }
            (void)wifi_flow_drain_tx_cmpl();
            uint32_t rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
            while (rlen >= 42u) {
                uint32_t clen = (rlen <= 1600u) ? rlen : 1600u;
                for (uint32_t i = 0u; i < clen; i++) g_net_rx_buf[i] = eth_rx[i];
                uint64_t pr = silo_wifinet_parse_icmp_reply(clen, my_ip, seq);
                if (pr >> 63) {
                    uint64_t t1 = 0ULL;
                    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t1));
                    rtt_ms = (uint32_t)(((t1 - t0) * 1000ULL) / freq);
                    ttl    = (uint32_t)((pr >> 32) & 0xFFULL);
                    rep_ip = (uint32_t)(pr & 0xFFFFFFFFULL);
                    ok = 1u;
                    break;
                }
                /* Also answer ARP Requests for my_ip during ping */
                uint64_t arq = silo_wifinet_parse_arp(clen, my_ip);
                if (((arq >> 60) & 0xFu) == 1u) {
                    uint32_t phi = (uint32_t)((arq >> 32) & 0xFFFFULL);
                    uint32_t plo = (uint32_t)(arq & 0xFFFFFFFFULL);
                    uint32_t pip = ((uint32_t)eth_rx[28] << 24) | ((uint32_t)eth_rx[29] << 16)
                                 | ((uint32_t)eth_rx[30] << 8)  | (uint32_t)eth_rx[31];
                    if (silo_wifinet_build_arp_reply(my_mac_hi, my_mac_lo, phi, plo, my_ip, pip) == 42ULL) {
                        for (uint32_t i = 0u; i < 42u; i++) eth_tx[i] = g_net_tx_buf[i];
                        (void)wifi_flow_tx_eth_frame(2u, eth_tx, 42u);
                    }
                }
                rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
            }
            (void)el2_delay_ms(1ULL);
        }
        usb_push_str(labels[t]); usb_push_str(": ");
        if (ok) {
            usb_push_str("OK from="); usb_push_ipv4(rep_ip);
            usb_push_str(" ttl="); usb_push_dec((uint64_t)ttl);
            usb_push_str(" rtt="); usb_push_dec((uint64_t)rtt_ms); usb_push_str("ms\n");
        } else {
            usb_push_str("TIMEOUT\n");
        }
    }

    /* 6. Pure-Lean Untethered Wi-Fi 7 RFC 1035 DNS (example.com) + Active TCP/HTTP/1.0 GET (ZERO USB NAT!) */
    uint32_t dns_srv = dns_ip ? dns_ip : 0x01010101u;
    uint32_t dns_txid = 0x5110u;
    uint32_t web_ip = 0u, dns_rtt_ms = 0u;
    uint64_t dns_t0 = 0ULL;
    for (uint32_t ms = 0u; ms < 3500u && !web_ip; ms++) {
        if (ms == 0u || ms == 1000u || ms == 2000u) {
            uint32_t q_srv = (ms >= 2000u) ? 0x01010101u : dns_srv;
            uint64_t qlen = silo_wifinet_build_dns_query(my_mac_hi, my_mac_lo, gw_mhi, gw_mlo,
                                                         my_ip, q_srv, dns_txid, 0u);
            if (qlen >= 60ULL && qlen <= 512ULL) {
                for (uint32_t i = 0u; i < (uint32_t)qlen; i++) eth_tx[i] = g_net_tx_buf[i];
                __asm__ volatile("mrs %0, cntpct_el0" : "=r"(dns_t0));
                (void)wifi_flow_tx_eth_frame(uni_flow, eth_tx, (uint32_t)qlen);
                g_net_tx_pkts++;
            }
        }
        (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        while (rlen >= 42u) {
            uint32_t clen = (rlen <= 1600u) ? rlen : 1600u;
            for (uint32_t i = 0u; i < clen; i++) g_net_rx_buf[i] = eth_rx[i];
            uint64_t dr = silo_wifinet_parse_dns_reply(clen, dns_txid);
            if (dr >> 63) {
                uint64_t t1 = 0ULL;
                __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t1));
                dns_rtt_ms = (uint32_t)(((t1 - dns_t0) * 1000ULL) / freq);
                web_ip = (uint32_t)(dr & 0xFFFFFFFFULL);
                g_net_rx_pkts++;
                break;
            }
            uint64_t arq = silo_wifinet_parse_arp(clen, my_ip);
            if (((arq >> 60) & 0xFu) == 1u) {
                uint32_t phi = (uint32_t)((arq >> 32) & 0xFFFFULL);
                uint32_t plo = (uint32_t)(arq & 0xFFFFFFFFULL);
                uint32_t pip = ((uint32_t)eth_rx[28] << 24) | ((uint32_t)eth_rx[29] << 16)
                             | ((uint32_t)eth_rx[30] << 8)  | (uint32_t)eth_rx[31];
                if (silo_wifinet_build_arp_reply(my_mac_hi, my_mac_lo, phi, plo, my_ip, pip) == 42ULL) {
                    for (uint32_t i = 0u; i < 42u; i++) eth_tx[i] = g_net_tx_buf[i];
                    (void)wifi_flow_tx_eth_frame(2u, eth_tx, 42u);
                }
            }
            rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        }
        (void)el2_delay_ms(1ULL);
    }
    usb_push_str("WIFI DNS(example.com): ");
    if (web_ip) {
        usb_push_str("OK IP="); usb_push_ipv4(web_ip);
        usb_push_str(" rtt="); usb_push_dec((uint64_t)dns_rtt_ms); usb_push_str("ms\n");
    } else {
        usb_push_str("TIMEOUT\n");
        return;
    }

    uint32_t lport = 53051u + (uint32_t)(g_wifi_tx_slot & 0xFFu);
    uint32_t iss   = 0x51100001u + ((uint32_t)(g_wifi_tx_slot & 0xFFu) << 12);
    uint32_t tcp_st = 1u; /* SYN_SENT */
    uint32_t exp_ack = iss + 1u;
    uint32_t http_st = 0u, http_rtt_ms = 0u, body_len = 0u;
    char http_snip[128];
    uint64_t http_t0 = 0ULL;
    for (uint32_t ms = 0u; ms < 5000u && tcp_st < 4u; ms++) {
        if ((tcp_st == 1u) && (ms == 0u || ms == 1500u)) {
            uint64_t slen = silo_wifinet_build_tcp_syn(my_mac_hi, my_mac_lo, gw_mhi, gw_mlo,
                                                       my_ip, web_ip, lport, 80u, iss);
            if (slen >= 54ULL && slen <= 512ULL) {
                for (uint32_t i = 0u; i < (uint32_t)slen; i++) eth_tx[i] = g_net_tx_buf[i];
                if (ms == 0u) __asm__ volatile("mrs %0, cntpct_el0" : "=r"(http_t0));
                (void)wifi_flow_tx_eth_frame(uni_flow, eth_tx, (uint32_t)slen);
                g_net_tx_pkts++;
            }
        }
        (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        while (rlen >= 54u) {
            uint32_t clen = (rlen <= 1600u) ? rlen : 1600u;
            for (uint32_t i = 0u; i < clen; i++) g_net_rx_buf[i] = eth_rx[i];
            uint64_t tr = silo_wifinet_handle_tcp_rx(clen, my_mac_hi, my_mac_lo, gw_mhi, gw_mlo,
                                                     my_ip, web_ip, lport, exp_ack, tcp_st, 0u);
            if (tr >> 63) {
                uint32_t nst  = (uint32_t)((tr >> 56) & 0x7Fu);
                uint32_t hcod = (uint32_t)((tr >> 44) & 0xFFFu);
                uint32_t tlen = (uint32_t)((tr >> 32) & 0xFFFu);
                g_net_rx_pkts++;
                if (tlen >= 54u && tlen <= 512u) {
                    for (uint32_t i = 0u; i < tlen; i++) eth_tx[i] = g_net_tx_buf[i];
                    (void)wifi_flow_tx_eth_frame(uni_flow, eth_tx, tlen);
                    g_net_tx_pkts++;
                }
                if (tcp_st == 1u && nst == 2u && tlen > 54u) exp_ack += (tlen - 54u);
                if (hcod != 0u && http_st == 0u) {
                    uint64_t t1 = 0ULL;
                    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t1));
                    http_rtt_ms = (uint32_t)(((t1 - http_t0) * 1000ULL) / freq);
                    http_st = hcod;
                    uint32_t ihl = ((uint32_t)(eth_rx[14] & 0x0Fu)) * 4u;
                    uint32_t tdo = ((uint32_t)(eth_rx[14u + ihl + 12u] >> 4)) * 4u;
                    uint32_t poff = 14u + ihl + tdo;
                    if (poff < clen) {
                        uint32_t avail = clen - poff;
                        if (avail > 110u) avail = 110u;
                        for (uint32_t k = 0u; k < avail; k++) {
                            uint8_t ch = eth_rx[poff + k];
                            http_snip[k] = (ch >= 0x20u && ch <= 0x7Eu) ? (char)ch : ' ';
                        }
                        http_snip[avail] = '\0';
                        body_len = avail;
                    }
                }
                tcp_st = nst;
                if (http_st != 0u && tcp_st >= 3u) break;
            }
            rlen = wifi_flow_poll_rx_eth(eth_rx, sizeof(eth_rx));
        }
        if (http_st != 0u && tcp_st >= 3u) break;
        (void)el2_delay_ms(1ULL);
    }
    if (http_st != 0u) g_net_http_status = http_st;
    usb_push_str("WIFI HTTP(example.com): ");
    if (http_st != 0u) {
        usb_push_str("OK STATUS="); usb_push_dec((uint64_t)http_st);
        usb_push_str(" state="); usb_push_dec((uint64_t)tcp_st);
        usb_push_str(" rtt="); usb_push_dec((uint64_t)http_rtt_ms); usb_push_str("ms");
        if (body_len > 0u) { usb_push_str(" HDR=\""); usb_push_str(http_snip); usb_push_str("\""); }
        usb_push_str("\n");
    } else {
        usb_push_str("TIMEOUT state="); usb_push_dec((uint64_t)tcp_st); usb_push_str("\n");
    }
}

static void con_putc(char c) {
    if (c == '\n') uart_putc('\r');
    uart_putc(c);
    fb_putc(c);
    if (g_capture_boot_log && g_boot_log_len < USB_TX_RING_SIZE - 1u) {
        g_boot_log[g_boot_log_len++] = c;
    }
    if (g_con_to_usb) {
        usb_ring_push(c);
    }
}

static void con_puts(const char * s) {
    while (*s) con_putc(*s++);
}

static void con_puts_col(uint32_t color, const char * s) {
    uint32_t prev = g_fb_fg;
    g_fb_fg = color;
    con_puts(s);
    g_fb_fg = prev;
}

static void con_puthex(uint64_t v) {
    static const char hex[] = "0123456789abcdef";
    con_puts("0x");
    for (int i = 60; i >= 0; i -= 4) {
        con_putc(hex[(v >> i) & 0xf]);
    }
}

static void con_putdec(uint64_t v) {
    char buf[24];
    int i = 0;
    if (v == 0) { con_putc('0'); return; }
    while (v > 0) {
        buf[i++] = (char)('0' + (v % 10));
        v /= 10;
    }
    while (i > 0) con_putc(buf[--i]);
}

/* ============================================================================
 * Minimal Freestanding Lean 4 Runtime (for @[secret] + @* objects)
 * ============================================================================ */
static uint8_t lean_heap[65536] __attribute__((aligned(16)));
static size_t lean_heap_pos = 0;
#define LEAN_FREE_SLOTS 64u
static lean_object * g_lean_free_ptrs[LEAN_FREE_SLOTS];
static uint16_t      g_lean_free_szs[LEAN_FREE_SLOTS];
static uint32_t      g_lean_free_cnt = 0;
static size_t total_secret_bytes_wiped = 0;
static size_t total_secret_wipes = 0;

void * memcpy(void * dst, const void * src, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    const uint8_t * s = (const uint8_t *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}

void * memset(void * dst, int c, size_t n) {
    uint8_t * d = (uint8_t *)dst;
    for (size_t i = 0; i < n; i++) d[i] = (uint8_t)c;
    return dst;
}

lean_object * lean_alloc_ctor(unsigned tag, unsigned num_objs, unsigned scalar_sz) {
    size_t sz = sizeof(lean_ctor_object) + sizeof(void *) * (size_t)num_objs + (size_t)scalar_sz;
    sz = (sz + 15u) & ~(size_t)15u;
    /* Recycle an exact-size freed slot first (side-table keeps wiped @[secret] RAM strictly 0x00!) */
    for (uint32_t i = 0; i < g_lean_free_cnt; i++) {
        if ((size_t)g_lean_free_szs[i] == sz) {
            lean_object * o = g_lean_free_ptrs[i];
            g_lean_free_cnt--;
            g_lean_free_ptrs[i] = g_lean_free_ptrs[g_lean_free_cnt];
            g_lean_free_szs[i]  = g_lean_free_szs[g_lean_free_cnt];
            o->m_rc = 1;
            o->m_cs_sz = (uint16_t)sz;
            o->m_other = (uint8_t)num_objs;
            o->m_tag = (uint8_t)tag;
            return o;
        }
    }
    if (lean_heap_pos + sz > sizeof(lean_heap)) {
        con_puts_col(FB_RED, "[EL2/SILO] FATAL: Lean heap exhausted\n");
        fb_flush();
        for (;;) __asm__ __volatile__("wfe");
    }
    lean_object * o = (lean_object *)&lean_heap[lean_heap_pos];
    lean_heap_pos += sz;
    o->m_rc = 1;
    o->m_cs_sz = (uint16_t)sz;
    o->m_other = (uint8_t)num_objs;
    o->m_tag = (uint8_t)tag;
    return o;
}

void lean_free_small_object(lean_object * o) {
    if (!o || o->m_cs_sz == 0) return;
    if (g_lean_free_cnt < LEAN_FREE_SLOTS) {
        g_lean_free_ptrs[g_lean_free_cnt] = o;
        g_lean_free_szs[g_lean_free_cnt]  = (uint16_t)o->m_cs_sz;
        g_lean_free_cnt++;
    }
}
void lean_dec_ref(lean_object * o) {
    if (o && o->m_rc > 0) {
        o->m_rc--;
        if (o->m_rc == 0) lean_free_small_object(o);
    }
}

void el2_record_secret_wipe(size_t bytes) {
    total_secret_bytes_wiped += bytes;
    total_secret_wipes += 1;
}

/* ============================================================================
 * Manifest-Checked MMIO Window Boundary (Kernel/Hw.lean discipline)
 * Lean drivers can ONLY touch declared Tensor G4 WDT & HSI2C windows.
 * ============================================================================ */
static int mmio_window_allowed(uint64_t addr) {
    if ((addr & 3ULL) != 0) return 0;
    /* watchdog_cl0@10060000, watchdog_cl1@10070000, hsi2c@108D0000 */
    if (addr >= 0x10060000ULL && addr <= 0x10060FFCULL) return 1;
    if (addr >= 0x10070000ULL && addr <= 0x10070FFCULL) return 1;
    if (addr >= 0x108D0000ULL && addr <= 0x108D0FFCULL) return 1;
    /* pinctrl_0 GPIO_ALIVE (Power/VolUp/VolDown) & PMU SYSIP_DAT0 */
    if (addr >= 0x154D0000ULL && addr <= 0x154D0FFCULL) return 1;
    if (addr == 0x15460810ULL) return 1;
    /* ufs@13200000: HCI (0x13200000..0x132001FC), VS_HCI (0x13201100..0x132030FC), PHY PMA (0x13204000..0x13207FFC), UNIPRO (0x13280000..0x13287FFC) */
    if (addr >= 0x13200000ULL && addr <= 0x13207FFCULL) return 1;
    if (addr >= 0x13280000ULL && addr <= 0x13287FFCULL) return 1;
    /* sysreg_ufs@13020000 (KDN monitor +0x400, ufs-iocc +0x710) */
    if (addr >= 0x13020000ULL && addr <= 0x13020FFCULL) return 1;
    /* Tensor G4 S2MPU v9 blocks (64 KiB each, zuma-s2mpu.dtsi) */
    if (addr >= 0x11070000ULL && addr <= 0x1107FFFCULL) return 1; /* s2mpu_s0_hsi0 (USB-C) */
    if (addr >= 0x12090000ULL && addr <= 0x1209FFFCULL) return 1; /* s2mpu_s0_hsi1 (5G Modem) */
    if (addr >= 0x131F0000ULL && addr <= 0x131FFFFCULL) return 1; /* s2mpu_s0_hsi2 (UFS/Wi-Fi) */
    if (addr >= 0x19870000ULL && addr <= 0x1987FFFCULL) return 1; /* s2mpu_s0_dpuf0 (Display) */
    if (addr >= 0x1C140000ULL && addr <= 0x1C14FFFCULL) return 1; /* s2mpu_s0_ispfe (Camera) */
    /* spi_20@111D0000 Synaptics S3908 touchscreen */
    if (addr >= 0x111D0000ULL && addr <= 0x111D0FFCULL) return 1;
    /* acpm_ipc AP2APM mailbox & non-secure APM SRAM (zumapro.dtsi) */
    if (addr >= 0x15110000ULL && addr <= 0x15110FFCULL) return 1;
    if (addr >= 0x15705000ULL && addr <= 0x15757FFCULL) return 1;
    /* CMU_HSI0 (USI2 clocks), SYSREG_HSI0 (USI2 mux), GPIO_PERIC0 (TS1_RESET_L), GPIO_CUSTOM_ALIVE (TS1_INT_L) */
    if (addr >= 0x11000000ULL && addr <= 0x11003FFCULL) return 1;
    if (addr >= 0x11021000ULL && addr <= 0x11021FFCULL) return 1;
    if (addr >= 0x10840000ULL && addr <= 0x10840FFCULL) return 1;
    if (addr >= 0x15060000ULL && addr <= 0x15060FFCULL) return 1;
    /* usb@11210000 xHCI (0x0000..0x1FFC), Synopsys DWC3 (0xC100..0xCFFC) & usbdrd_phy0 BLKCON/EUSBCON (0x1110/0x1111) */
    if (addr >= 0x11210000ULL && addr <= 0x11211FFCULL) return 1;
    if (addr >= 0x1121C000ULL && addr <= 0x1121CFFCULL) return 1;
    if (addr >= 0x11100000ULL && addr <= 0x111001FCULL) return 1;
    if (addr >= 0x11110000ULL && addr <= 0x111101FCULL) return 1;
    /* CS40L26A Haptics: CMU_PERIC1, sysreg_peric1, GPIO_PERIC1, hsi2c_9@10C90000, GPIO_HSI1 */
    if (addr >= 0x10C00000ULL && addr <= 0x10C03FFCULL) return 1;
    if (addr >= 0x10C21000ULL && addr <= 0x10C21FFCULL) return 1;
    if (addr >= 0x10C40000ULL && addr <= 0x10C40FFCULL) return 1;
    if (addr >= 0x10C90000ULL && addr <= 0x10C90FFCULL) return 1;
    if (addr >= 0x12040000ULL && addr <= 0x12040FFCULL) return 1;
    /* spi_19@111C0000: Dual CS35L41 stereo speaker amps (BLK_HSI0 USI1_HSI0, SiloAudio.lean) */
    if (addr >= 0x111C0000ULL && addr <= 0x111C0FFCULL) return 1;
    /* Camera PMU_ALIVE status, pd_ispfe power ctrl & MIPI CSIS PHY isolation (always-on) */
    if (addr == 0x15461F04ULL || addr == 0x15462004ULL ||
        addr == 0x15462104ULL || addr == 0x15462184ULL ||
        addr == 0x15462204ULL || addr == 0x15462484ULL ||
        addr == 0x15462480ULL || addr == 0x15463EBCULL) return 1;
    /* BLK_ISPFE (ONLY accessed while pd_ispfe ON + EL3 TZPC 0x1C010204 restored!) */
    if (addr >= 0x1C000000ULL && addr <= 0x1C003FFCULL) return 1; /* CMU_ISPFE */
    if (addr >= 0x1C020000ULL && addr <= 0x1C02FFFCULL) return 1; /* SYSREG_ISPFE */
    if (addr >= 0x1C040000ULL && addr <= 0x1C0FFFFCULL) return 1; /* CSIS0..CSIS11 links */
    if (addr >= 0x1C101000ULL && addr <= 0x1C103FFCULL) return 1; /* MIPI DCPHY bias & csis0..8 */
    if (addr >= 0x1C180000ULL && addr <= 0x1C18FFFCULL) return 1; /* s2mpu_s1_ispfe */
    if (addr >= 0x1C1C0000ULL && addr <= 0x1C1CFFFCULL) return 1; /* s2mpu_s2_ispfe */
    /* Read-only SYSMMU_S0/S1/S2_ISPFE status windows (SiloCameraCsis isSafeIspfeWriteAddr refuses writes!) */
    if (addr >= 0x1C110000ULL && addr <= 0x1C110FFCULL) return 1;
    if (addr >= 0x1C118000ULL && addr <= 0x1C1180FCULL) return 1;
    if (addr >= 0x1C150000ULL && addr <= 0x1C150FFCULL) return 1;
    if (addr >= 0x1C158000ULL && addr <= 0x1C1580FCULL) return 1;
    if (addr >= 0x1C190000ULL && addr <= 0x1C190FFCULL) return 1;
    if (addr >= 0x1C198000ULL && addr <= 0x1C1980FCULL) return 1;
    if (addr >= 0x1C300000ULL && addr <= 0x1C395FFCULL) return 1; /* ISPFE Top + CSIS_CORE + FC + LMP + PDMA */
    if (addr >= 0x84200000ULL && addr <= 0x84200FFCULL) return 1; /* Modem SHMEM msi_reg_type (Stage-1 BOOT!) */
    /* CMU_PERIC0 (USI4/USI5 clock gate status) & Camera hsi2c_3/4/5 + SYSREG_PERIC0 + CMU_TOP CIS_CLK (always-on!) */
    if (addr >= 0x10800000ULL && addr <= 0x10803FFCULL) return 1;
    if (addr >= 0x10821000ULL && addr <= 0x10821FFCULL) return 1;
    if (addr >= 0x108A0000ULL && addr <= 0x108A0FFCULL) return 1;
    if (addr >= 0x108B0000ULL && addr <= 0x108B0FFCULL) return 1;
    if (addr >= 0x108C0000ULL && addr <= 0x108C0FFCULL) return 1;
    if (addr >= 0x26041000ULL && addr <= 0x26043FFCULL) return 1;
    /* PMU_ALIVE read-only HSI0/HSI1 PD status & PCIe 0/1 PHY isolation status (SiloNet.lean) */
    if (addr == 0x15462A84ULL || addr == 0x15462B04ULL ||
        addr == 0x15463EC4ULL || addr == 0x15463EC8ULL) return 1;
    /* Wi-Fi 7 BCM4390 (BLK_HSI2 / PCIE1, SiloWifiPcie.lean): CMU_HSI2, SYSREG_HSI2, GPIO_HSI2, opt-in PCIE1 */
    if (addr >= 0x13000000ULL && addr <= 0x13003FFCULL) return 1;
    if (addr >= 0x13020000ULL && addr <= 0x13021FFCULL) return 1;
    if (addr >= 0x13040000ULL && addr <= 0x13040FFCULL) return 1;
    if (addr >= 0x13120000ULL && addr <= 0x13162FFCULL) return 1;
    if (addr >= 0x131C0000ULL && addr <= 0x131C0FFCULL) return 1; /* SYSMMU_HSI2 status check */
    if (addr >= 0x13400000ULL && addr <= 0x13400FFCULL) return 1;
    if (addr >= 0x13500000ULL && addr <= 0x13500FFCULL) return 1; /* PCIE1 DBI2 (BAR masks) */
    if (addr >= 0x13700000ULL && addr <= 0x13700FFCULL) return 1;
    if (addr >= 0x60000000ULL && addr <= 0x60FBFFFCULL) return 1; /* PCIe1 BAR0 + BAR2 TCM outbound MEM */
    if (addr >= 0x60FFE000ULL && addr <= 0x60FFFFFCULL) return 1;
    /* 5G Modem Exynos 5400 (BLK_HSI1 / PCIE0, SiloModemPcie.lean): GPIO_FAR_ALIVE, CMU/SYSREG_HSI1, opt-in PCIE0 */
    if (addr >= 0x154E0000ULL && addr <= 0x154E0FFCULL) return 1;
    if (addr >= 0x12000000ULL && addr <= 0x12003FFCULL) return 1;
    if (addr >= 0x12020000ULL && addr <= 0x12021FFCULL) return 1;
    if (addr >= 0x12100000ULL && addr <= 0x12142FFCULL) return 1;
    if (addr >= 0x12400000ULL && addr <= 0x12400FFCULL) return 1; /* PCIE0 DBI + MSI */
    if (addr >= 0x12500000ULL && addr <= 0x12500FFCULL) return 1; /* PCIE0 DBI2 BAR masks */
    if (addr >= 0x12700000ULL && addr <= 0x127005FCULL) return 1; /* PCIE0 iATU OB0/IB0/OB1/OB2 */
    if (addr >= 0x40000000ULL && addr <= 0x40FBFFFCULL) return 1; /* PCIE0 BAR0/BAR2 outbound MEM */
    if (addr >= 0x40FFE000ULL && addr <= 0x40FFEFFCULL) return 1; /* PCIE0 CFG0 */
    /* Wave 17 Onboard Chips: BT 5.4 serial_18 (BLK_ALIVE), ST21NFC/ST54L, RA9530 WLC, QM35 UWB, pd_aoc */
    if (addr >= 0x15400000ULL && addr <= 0x15403FFCULL) return 1; /* CMU_APM (always-on BT UART div/gates/QCH) */
    if (addr >= 0x15420000ULL && addr <= 0x15420FFCULL) return 1; /* SYSREG_APM (serial_18 USI_SW_CONF) */
    if (addr >= 0x155D0000ULL && addr <= 0x155D0FFCULL) return 1; /* serial_18 (BCM4390 BT 5.4 HCI UART) */
    if (addr == 0x15463E84ULL) return 1;                          /* PMU_ALIVE ST21NFC pmu_clk_pad */
    if (addr >= 0x10CE0000ULL && addr <= 0x10CE0FFCULL) return 1; /* spi_15 (ST54L eSE, BLK_PERIC1) */
    if (addr >= 0x10CA0000ULL && addr <= 0x10CA0FFCULL) return 1; /* hsi2c_10 (RA9530 WLC + m24c08 EEPROM) */
    if (addr >= 0x111B0000ULL && addr <= 0x111B0FFCULL) return 1; /* spi_18 (Qorvo QM35 UWB, pd_hsi0-guarded) */
    if (addr == 0x15462280ULL || addr == 0x15462284ULL) return 1; /* PMU_ALIVE pd_aoc CFG/STATUS (read-only) */
    /* Microphone / AoC Safe Probe (SiloMic.lean): BLK_ALIVE aoc_req, aoc_reserve DRAM, guarded PCU rev */
    if (addr >= 0x154B0000ULL && addr <= 0x154B0FFCULL) return 1; /* BLK_ALIVE aoc_req */
    if (addr >= 0x94000000ULL && addr <= 0x96FFFFFCULL) return 1; /* aoc_reserve 48 MiB DRAM carveout */
    if (addr == 0x1840F000ULL) return 1;                          /* AOC_PCU_REVISION (strictly el2_probe_read32 when pd_aoc ON) */
    return 0;
}

/* ============================================================================
 * Bounds-Checked 8 KiB DMA Arena for Pure-Lean UFS READ(10) (SiloUfsRead.lean)
 * ============================================================================ */
#define UFS_DMA_BUF_SIZE 0x2000ULL
static uint8_t g_ufs_dma_buf[UFS_DMA_BUF_SIZE] __attribute__((aligned(4096)));

uint32_t el2_dma_read32(uint64_t offset) {
    if ((offset & 3ULL) != 0 || offset + 4ULL > UFS_DMA_BUF_SIZE) return 0;
    uint32_t v = *(volatile uint32_t *)(uintptr_t)(&g_ufs_dma_buf[offset]);
    __asm__ __volatile__("dmb ish" ::: "memory");
    return v;
}

lean_obj_res el2_dma_write32(uint64_t offset, uint32_t val) {
    if ((offset & 3ULL) != 0 || offset + 4ULL > UFS_DMA_BUF_SIZE) return lean_box(0);
    *(volatile uint32_t *)(uintptr_t)(&g_ufs_dma_buf[offset]) = val;
    __asm__ __volatile__("dmb ish" ::: "memory");
    return lean_box(0);
}

lean_obj_res el2_dma_sync(uint64_t toDevice) {
    uint64_t start = (uint64_t)(uintptr_t)g_ufs_dma_buf;
    uint64_t end   = start + UFS_DMA_BUF_SIZE;
    __asm__ __volatile__("dsb sy" ::: "memory");
    if (toDevice) {
        for (uint64_t p = start & ~63ULL; p < end; p += 64ULL) {
            __asm__ __volatile__("dc civac, %0" :: "r"(p) : "memory");
        }
    } else {
        for (uint64_t p = start & ~63ULL; p < end; p += 64ULL) {
            __asm__ __volatile__("dc ivac, %0" :: "r"(p) : "memory");
        }
    }
    __asm__ __volatile__("dsb sy" ::: "memory");
    return lean_box(0);
}

/* ============================================================================
 * Bounds-Checked 16 KiB DMA Arena for Pure-Lean DWC3 USB Gadget (SiloUsb.lean)
 * ============================================================================ */
#define USB_DMA_ARENA_SIZE 0x4000ULL
static uint8_t g_usb_dma_arena[USB_DMA_ARENA_SIZE] __attribute__((aligned(4096)));

uint32_t el2_usb_dma_read32(uint64_t off) {
    if ((off & 3ULL) != 0 || off + 4ULL > USB_DMA_ARENA_SIZE) return 0;
    uint32_t v = *(volatile uint32_t *)(uintptr_t)(&g_usb_dma_arena[off]);
    __asm__ __volatile__("dmb ish" ::: "memory");
    return v;
}

lean_obj_res el2_usb_dma_write32(uint64_t off, uint32_t val) {
    if ((off & 3ULL) != 0 || off + 4ULL > USB_DMA_ARENA_SIZE) return lean_box(0);
    *(volatile uint32_t *)(uintptr_t)(&g_usb_dma_arena[off]) = val;
    __asm__ __volatile__("dmb ish" ::: "memory");
    return lean_box(0);
}

lean_obj_res el2_usb_dma_sync(uint64_t off, uint64_t len, uint64_t dir) {
    if (off >= USB_DMA_ARENA_SIZE || len == 0) return lean_box(0);
    if (len > USB_DMA_ARENA_SIZE - off) len = USB_DMA_ARENA_SIZE - off;
    uint64_t start = (uint64_t)(uintptr_t)&g_usb_dma_arena[off];
    if (dir == 0) {
        el2_dcache_clean_range(start, len);
    } else {
        el2_dcache_civac_range(start, len);
    }
    return lean_box(0);
}

static uint32_t g_qemu_spi19_rx_rdy = 0;
static uint32_t g_qemu_bar0_reg     = 0x60000004u;
static uint32_t g_qemu_mbar0_reg    = 0xFFFF0004u;
static uint32_t g_qemu_bar2_reg     = 0x60400004u;
static uint32_t g_qemu_bar0_win     = 0x18000000u;

static const char * fs_magic_name(uint32_t m) {
    switch (m) {
    case 1u: return "EROFS";
    case 2u: return "ext4";
    case 3u: return "F2FS";
    case 4u: return "AVB0";
    default: return "UNKNOWN";
    }
}

/* ============================================================================
 * 100% Read-Only Pure-Lean ext4 Walker for Pixel vendor_a Wi-Fi Firmware
 * ============================================================================ */
typedef struct {
    uint32_t valid;
    uint32_t lun;
    uint64_t part_lba;
    uint32_t desc_sz;
    uint32_t ino_sz;
    uint32_t ino_per_grp;
} ext4_ctx_t;

static ext4_ctx_t g_vendor_ext4;
static uint32_t   g_wifi_fw_ino     = 0u;
static uint32_t   g_wifi_fw_size    = 0u;
static uint32_t   g_wifi_cal_ino    = 0u;
static uint32_t   g_wifi_cal_size   = 0u;
static uint32_t   g_wifi_clm_ino    = 0u;
static uint32_t   g_wifi_clm_size   = 0u;
static uint32_t   g_vendor_cbd_ino  = 0u;
static uint32_t   g_vendor_cbd_size = 0u;

static int ext4_read_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t blk) {
    return (silo_ufs_read_block(ufs_dma_phys, fs->lun, fs->part_lba + blk) >> 32) == 1ULL;
}

static int ext4_load_inode(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                           uint32_t ino, uint32_t * out_ino_off) {
    if (ino == 0u || fs->ino_per_grp == 0u || fs->desc_sz == 0u) return 0;
    uint32_t idx     = ino - 1u;
    uint32_t grp     = idx / fs->ino_per_grp;
    uint32_t local   = idx % fs->ino_per_grp;
    uint32_t per_blk = 4096u / fs->desc_sz;
    if (per_blk == 0u) return 0;
    uint32_t gdt_blk = 1u + (grp / per_blk);
    uint32_t gdt_grp = grp % per_blk;
    if (!ext4_read_blk(fs, ufs_dma_phys, gdt_blk)) return 0;
    uint64_t itbl_blk = silo_ext4_gdt_inode_table(0x1000ULL, gdt_grp, fs->desc_sz);
    if (!itbl_blk) return 0;
    uint64_t byte_off = (uint64_t)local * (uint64_t)fs->ino_sz;
    if (!ext4_read_blk(fs, ufs_dma_phys, itbl_blk + (byte_off >> 12))) return 0;
    *out_ino_off = (uint32_t)(byte_off & 0xFFFu);
    return 1;
}

static uint32_t ext4_dir_lookup_tag(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                    uint32_t dir_ino, uint32_t nameTag) {
    uint32_t ino_off = 0u;
    if (!ext4_load_inode(fs, ufs_dma_phys, dir_ino, &ino_off)) return 0u;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (depth != 0u || nent == 0u) return 0u;
    uint64_t exts[4];
    if (nent > 4u) nent = 4u;
    for (uint32_t i = 0u; i < nent; i++) exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);
    for (uint32_t i = 0u; i < nent; i++) {
        uint32_t elen   = (uint32_t)((exts[i] >> 48) & 0x7FFFu);
        uint32_t estart = (uint32_t)(exts[i] & 0xFFFFFFFFu);
        if (elen > 32u) elen = 32u;
        for (uint32_t b = 0u; b < elen; b++) {
            if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)estart + b)) continue;
            uint64_t hit = silo_ext4_dir_find_tag(0x1000ULL, nameTag);
            if (hit >> 63) return (uint32_t)(hit & 0xFFFFFFFFu);
        }
    }
    return 0u;
}

static void ext4_inspect_and_record_file(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                         const char * dir_label, const char * name,
                                         uint32_t nlen, uint32_t fino) {
    uint32_t ioff = 0u;
    if (!ext4_load_inode(fs, ufs_dma_phys, fino, &ioff)) return;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ioff);
    uint32_t isdir = (uint32_t)(info >> 63);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t fsz   = (uint32_t)(info & 0xFFFFFFFFULL);
    uint64_t ext0  = (depth == 0u || depth == 1u) ? silo_ext4_inode_extent(0x1000ULL, ioff, 0u) : 0ULL;
    uint64_t lba0  = fs->part_lba + (ext0 & 0xFFFFFFFFULL);
    if (depth == 1u && ext0 != 0ULL) {
        if (ext4_read_blk(fs, ufs_dma_phys, ext0 & 0xFFFFFFFFULL)) {
            uint64_t e0 = silo_ext4_extent_block_entry(0x1000ULL, 0u);
            lba0 = fs->part_lba + (e0 & 0xFFFFFFFFULL);
        }
    }
    con_puts("  ext4 "); con_puts(dir_label); con_puts("/");
    for (uint32_t c = 0u; c < nlen; c++) con_putc(name[c]);
    con_puts(" ino="); con_putdec(fino);
    con_puts(" sz="); con_putdec(fsz);
    con_puts(" d="); con_putdec(depth);
    con_puts(" lba="); con_puthex(lba0); con_puts("\n");

    int is_b1_suffix = (nlen >= 8u &&
        name[nlen - 8u] == '_' && name[nlen - 7u] == '4' && name[nlen - 6u] == '3' &&
        name[nlen - 5u] == '9' && name[nlen - 4u] == '0' && name[nlen - 3u] == '_' &&
        name[nlen - 2u] == 'b' && name[nlen - 1u] == '1');
    if (!isdir && fsz >= 131072u && fsz <= 0x00380000u) {
        int is_fw_bin = (nlen >= 13u && name[0] == 'f' && name[1] == 'w' && name[2] == '_' &&
                         name[9] == '.' && name[10] == 'b' && name[11] == 'i' && name[12] == 'n');
        int ends_bin  = (nlen >= 4u && name[nlen - 4u] == '.' && name[nlen - 3u] == 'b' &&
                         name[nlen - 2u] == 'i' && name[nlen - 1u] == 'n');
        if (is_fw_bin && is_b1_suffix) {
            g_wifi_fw_ino = fino; g_wifi_fw_size = fsz; /* exact BCM4390 rev 5 (B1) match! */
        } else if (ends_bin && g_wifi_fw_ino == 0u) {
            g_wifi_fw_ino = fino; g_wifi_fw_size = fsz;
        }
    }
    if (!isdir && fsz >= 64u && fsz <= 65536u) {
        int is_cal = (nlen >= 10u && name[0] == 'b' && name[1] == 'c' && name[2] == 'm' &&
                      name[6] == '.' && name[7] == 'c' && name[8] == 'a' && name[9] == 'l');
        int ends_cal = (nlen >= 4u &&
            ((name[nlen - 4u] == '.' && name[nlen - 3u] == 'c' && name[nlen - 2u] == 'a' && name[nlen - 1u] == 'l') ||
             (name[nlen - 4u] == '.' && name[nlen - 3u] == 't' && name[nlen - 2u] == 'x' && name[nlen - 1u] == 't')));
        if (is_cal && is_b1_suffix) {
            g_wifi_cal_ino = fino; g_wifi_cal_size = fsz; /* exact BCM4390 rev 5 (B1) NVRAM! */
        } else if (ends_cal && g_wifi_cal_ino == 0u) {
            g_wifi_cal_ino = fino; g_wifi_cal_size = fsz;
        }
    }
    if (!isdir && fsz >= 1024u && fsz <= 262144u) {
        int is_clm = (nlen >= 15u && name[0] == 'b' && name[6] == '_' &&
                      name[7] == 'c' && name[8] == 'l' && name[9] == 'm');
        if (is_clm && is_b1_suffix) {
            g_wifi_clm_ino = fino; g_wifi_clm_size = fsz;
        } else if (is_clm && g_wifi_clm_ino == 0u) {
            g_wifi_clm_ino = fino; g_wifi_clm_size = fsz;
        }
    }
}

static void ext4_scan_dir_prefixes(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                   uint32_t dir_ino, const char * dir_label) {
    static const uint32_t pfxs[6] = {
        0x625f7766u, /* "fw_b" */
        0x646d6362u, /* "bcmd" */
        0x5f6d6c63u, /* "clm_" */
        0x6172766eu, /* "nvra" */
        0x30393334u, /* "4390" */
        0x69666977u, /* "wifi" */
    };
    uint32_t ino_off = 0u;
    if (!ext4_load_inode(fs, ufs_dma_phys, dir_ino, &ino_off)) return;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (depth != 0u || nent == 0u) return;
    uint64_t exts[4];
    if (nent > 4u) nent = 4u;
    for (uint32_t i = 0u; i < nent; i++) exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);
    uint32_t total_hits = 0u;
    for (uint32_t i = 0u; i < nent && total_hits < 24u; i++) {
        uint32_t elen   = (uint32_t)((exts[i] >> 48) & 0x7FFFu);
        uint32_t estart = (uint32_t)(exts[i] & 0xFFFFFFFFu);
        if (elen > 16u) elen = 16u;
        for (uint32_t b = 0u; b < elen && total_hits < 24u; b++) {
            for (uint32_t p = 0u; p < 6u && total_hits < 24u; p++) {
                for (uint32_t s = 0u; s < 16u && total_hits < 24u; s++) {
                    if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)estart + b)) break;
                    uint64_t h = silo_ext4_dir_find_prefix(0x1000ULL, pfxs[p], s);
                    if (!(h >> 63)) break;
                    uint32_t nlen = (uint32_t)((h >> 56) & 0x7Fu);
                    uint32_t noff = (uint32_t)((h >> 40) & 0xFFFFu);
                    uint32_t fino = (uint32_t)(h & 0xFFFFFFFFu);
                    char nbuf[64];
                    if (nlen > 63u) nlen = 63u;
                    for (uint32_t c = 0u; c < nlen && (noff + c) < 4096u; c++) {
                        nbuf[c] = (char)g_ufs_dma_buf[0x1000u + noff + c];
                    }
                    nbuf[nlen] = '\0';
                    ext4_inspect_and_record_file(fs, ufs_dma_phys, dir_label, nbuf, nlen, fino);
                    total_hits++;
                }
            }
        }
    }
}

static void ensure_vendor_cbd_ino(uint64_t ufs_dma_phys);

static void probe_ext4_wifi_fw(uint32_t lun, uint64_t vendor_lba, uint64_t ufs_dma_phys) {
    if ((silo_ufs_read_block(ufs_dma_phys, lun, vendor_lba) >> 32) != 1ULL) return;
    uint64_t sb = silo_ext4_parse_super(0x1000ULL);
    if (!(sb >> 63)) {
        con_puts_col(FB_AMBER, "UFS ext4 vendor_a  : SUPER INVALID\n");
        return;
    }
    g_vendor_ext4.valid       = 1u;
    g_vendor_ext4.lun         = lun;
    g_vendor_ext4.part_lba    = vendor_lba;
    g_vendor_ext4.desc_sz     = (uint32_t)((sb >> 48) & 0x7FFFu);
    g_vendor_ext4.ino_sz      = (uint32_t)((sb >> 32) & 0xFFFFu);
    g_vendor_ext4.ino_per_grp = (uint32_t)(sb & 0xFFFFFFFFu);
    con_puts("UFS ext4 vendor_a  : SUPER OK desc="); con_putdec(g_vendor_ext4.desc_sz);
    con_puts(" inoSz="); con_putdec(g_vendor_ext4.ino_sz);
    con_puts(" inoGrp="); con_putdec(g_vendor_ext4.ino_per_grp); con_puts("\n");

    uint32_t fw_dir   = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, 2u, 0u); /* /firmware */
    uint32_t etc_dir  = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, 2u, 1u); /* /etc */
    uint32_t wifi_dir = etc_dir ? ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, etc_dir, 2u) : 0u; /* /etc/wifi */
    uint32_t etc_cam  = etc_dir ? ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, etc_dir, 15u) : 0u; /* /etc/camera */
    uint32_t lib64_d  = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, 2u, 16u); /* /lib64 */
    uint32_t lib_cam  = lib64_d ? ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, lib64_d, 15u) : 0u; /* /lib64/camera */
    uint32_t lib_hw   = lib64_d ? ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, lib64_d, 24u) : 0u; /* /lib64/hw */
    con_puts("UFS vendor_a cam   : /lib64="); con_putdec(lib64_d);
    con_puts(" /etc/cam="); con_putdec(etc_cam);
    con_puts(" /lib64/cam="); con_putdec(lib_cam);
    con_puts(" /lib64/hw="); con_putdec(lib_hw); con_puts("\n");
    {
        const uint32_t dirs[4] = { 2u, etc_cam ? etc_cam : etc_dir, lib_cam ? lib_cam : lib_hw, fw_dir };
        const char * labels[4] = { "vendor/", etc_cam ? "etc/camera" : "etc", lib_cam ? "lib64/camera" : "lib64/hw", "firmware" };
        for (uint32_t d = 0u; d < 4u; d++) {
            if (!dirs[d]) continue;
            uint32_t dio = 0u;
            if (!ext4_load_inode(&g_vendor_ext4, ufs_dma_phys, dirs[d], &dio)) continue;
            uint64_t di = silo_ext4_inode_info(0x1000ULL, dio);
            uint32_t dn = (uint32_t)((di >> 48) & 0xFFu);
            if (((di >> 56) & 0x7Fu) != 0u || dn == 0u) continue;
            uint64_t e0 = silo_ext4_inode_extent(0x1000ULL, dio, 0u);
            uint32_t b0 = (uint32_t)(e0 & 0xFFFFFFFFu);
            if (!ext4_read_blk(&g_vendor_ext4, ufs_dma_phys, (uint64_t)b0)) continue;
            con_puts("  "); con_puts(labels[d]); con_puts(": ");
            uint32_t shown = 0u;
            for (uint32_t idx = 0u; idx < 48u && shown < 12u; idx++) {
                uint64_t ent = silo_ext4_dir_entry_at(0x1000ULL, idx);
                if (!(ent >> 63)) break;
                uint32_t noff = (uint32_t)((ent >> 32) & 0xFFFFu);
                uint32_t nlen = (uint32_t)((ent >> 48) & 0xFFu);
                if (nlen == 0u || noff + nlen > 4096u) continue;
                const char * nm = (const char *)&g_ufs_dma_buf[0x1000u + noff];
                if ((nlen == 1u && nm[0] == '.') || (nlen == 2u && nm[0] == '.' && nm[1] == '.')) continue;
                if (shown > 0u) con_puts(", ");
                for (uint32_t c = 0u; c < nlen && c < 36u; c++) con_putc(nm[c]);
                shown++;
            }
            con_puts("\n");
        }
    }
    con_puts("UFS ext4 dirs      : /firmware="); con_putdec(fw_dir);
    con_puts(" /etc="); con_putdec(etc_dir);
    con_puts(" /etc/wifi="); con_putdec(wifi_dir); con_puts("\n");
    if (fw_dir) {
        ext4_scan_dir_prefixes(&g_vendor_ext4, ufs_dma_phys, fw_dir, "firmware");
        uint32_t sub_wifi = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, fw_dir, 2u); /* /firmware/wifi */
        if (sub_wifi) ext4_scan_dir_prefixes(&g_vendor_ext4, ufs_dma_phys, sub_wifi, "firmware/wifi");
        uint32_t sub_bcmd = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, fw_dir, 7u); /* /firmware/bcmdhd */
        if (sub_bcmd) ext4_scan_dir_prefixes(&g_vendor_ext4, ufs_dma_phys, sub_bcmd, "firmware/bcmdhd");
    }
    if (wifi_dir) {
        ext4_scan_dir_prefixes(&g_vendor_ext4, ufs_dma_phys, wifi_dir, "etc/wifi");
    }
    ensure_vendor_cbd_ino(ufs_dma_phys);
}

static uint64_t g_ext4_idx[340];
static uint64_t g_ext4_leaves[340];
static uint8_t  g_wifi_raw_cal_buf[32768];
static uint8_t  g_wifi_nvram_buf[32768];
static uint8_t  g_wifi_sig_buf[16384];

typedef struct {
    uint32_t cursor;
    uint32_t data_bytes;
    uint32_t zero_bytes;
    uint32_t read_errs;
    uint32_t hdr[4];
} ext4_stream_info_t;

static void ext4_bcm_zero_range(uint32_t dst_bp_base, uint32_t from, uint32_t to) {
    uint32_t a_from = from & ~3u;
    uint32_t a_to   = (to + 3u) & ~3u;
    for (uint32_t off = a_from; off < a_to; off += 4u) {
        (void)silo_wifi_bcm_ram_write32(dst_bp_base + off, 0u);
    }
}

static int ext4_stream_leaf_extent(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                   uint64_t ext, uint32_t fsz, uint32_t dst_bp_base,
                                   ext4_stream_info_t * st) {
    uint32_t elen = silo_ext4_extent_unpack_len(ext);
    uint32_t pblk = silo_ext4_extent_unpack_pblock(ext);
    uint32_t unwr = silo_ext4_extent_is_unwritten(ext);
    uint64_t start_off = silo_ext4_extent_byte_offset(ext, 0u);
    if (start_off >= fsz) return 1;

    /* Zero-fill any sparse hole preceding this extent */
    if ((uint32_t)start_off > st->cursor) {
        uint32_t hole_end = ((uint32_t)start_off < fsz) ? (uint32_t)start_off : fsz;
        ext4_bcm_zero_range(dst_bp_base, st->cursor, hole_end);
        st->zero_bytes += (hole_end - st->cursor);
        st->cursor = hole_end;
    }

    for (uint32_t b = 0u; b < elen; b++) {
        uint64_t boff64 = silo_ext4_extent_byte_offset(ext, b);
        if (boff64 >= fsz) break;
        uint32_t boff  = (uint32_t)boff64;
        uint32_t chunk = (fsz - boff < 4096u) ? (fsz - boff) : 4096u;
        uint32_t words = (chunk + 3u) >> 2;
        if (unwr != 0u) {
            ext4_bcm_zero_range(dst_bp_base, boff, boff + chunk);
            st->zero_bytes += chunk;
        } else {
            if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)pblk + b)) {
                st->read_errs++;
                return 0;
            }
            for (uint32_t w = 0u; w < words; w++) {
                uint32_t v = el2_dma_read32(0x1000ULL + (uint64_t)w * 4ULL);
                if (boff == 0u && w < 4u) st->hdr[w] = v;
                (void)silo_wifi_bcm_ram_write32(dst_bp_base + boff + w * 4u, v);
            }
            st->data_bytes += chunk;
        }
        if (boff + chunk > st->cursor) st->cursor = boff + chunk;
    }
    return 1;
}

static int ext4_stream_leaf_block(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                  uint32_t leaf_blk, uint32_t fsz, uint32_t dst_bp_base,
                                  ext4_stream_info_t * st) {
    if (!ext4_read_blk(fs, ufs_dma_phys, leaf_blk)) { st->read_errs++; return 0; }
    uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
    if (!silo_ext4_extent_block_is_leaf(eh)) return 0;
    uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
    if (le_cnt > 340u) le_cnt = 340u;
    for (uint32_t j = 0u; j < le_cnt; j++) {
        g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
    }
    for (uint32_t j = 0u; j < le_cnt; j++) {
        if (!ext4_stream_leaf_extent(fs, ufs_dma_phys, g_ext4_leaves[j], fsz, dst_bp_base, st)) {
            return 0;
        }
    }
    return 1;
}

/* Streams bytes [0 .. max_bytes) of an ext4 file into BCM4390 dongle RAM at dst_bp_base (depths 0/1/2, sparse-exact). */
static uint32_t ext4_stream_file_to_bcm_ram(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                            uint32_t ino, uint32_t max_bytes, uint32_t dst_bp_base,
                                            ext4_stream_info_t * out_st) {
    ext4_stream_info_t st;
    memset(&st, 0, sizeof(st));
    uint32_t ino_off = 0u;
    if (!fs->valid || !ext4_load_inode(fs, ufs_dma_phys, ino, &ino_off)) return 0u;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    uint32_t fsz   = (uint32_t)(info & 0xFFFFFFFFULL);
    if (fsz > max_bytes) fsz = max_bytes;
    if (nent == 0u || fsz == 0u) return 0u;

    uint64_t top_exts[4];
    if (nent > 4u) nent = 4u;
    for (uint32_t i = 0u; i < nent; i++) top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) {
            if (!ext4_stream_leaf_extent(fs, ufs_dma_phys, top_exts[i], fsz, dst_bp_base, &st)) break;
        }
    } else if (depth == 1u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_stream_leaf_block(fs, ufs_dma_phys, leaf_blk, fsz, dst_bp_base, &st)) break;
        }
    } else if (depth == 2u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t idx_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(fs, ufs_dma_phys, idx_blk)) { st.read_errs++; break; }
            uint64_t ih = silo_ext4_extent_block_header(0x1000ULL);
            if (!(ih >> 63) || ((ih >> 32) & 0xFFFFu) != 1u) break;
            uint32_t icnt = (uint32_t)(ih & 0xFFFFu);
            if (icnt > 340u) icnt = 340u;
            for (uint32_t k = 0u; k < icnt; k++) g_ext4_idx[k] = silo_ext4_extent_block_entry(0x1000ULL, k);
            for (uint32_t k = 0u; k < icnt; k++) {
                uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(g_ext4_idx[k]);
                if (!ext4_stream_leaf_block(fs, ufs_dma_phys, leaf_blk, fsz, dst_bp_base, &st)) goto done;
            }
        }
    }
done:
    if (st.read_errs == 0u && st.cursor < fsz) {
        ext4_bcm_zero_range(dst_bp_base, st.cursor, fsz);
        st.zero_bytes += (fsz - st.cursor);
        st.cursor = fsz;
    }
    if (out_st) *out_st = st;
    return st.cursor;
}

static void ext4_copy_from_leaf_extent(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t ext,
                                       uint32_t req_off, uint32_t req_len, uint8_t * out_buf) {
    if (silo_ext4_extent_is_unwritten(ext)) return;
    uint32_t elen = silo_ext4_extent_unpack_len(ext);
    uint32_t pblk = silo_ext4_extent_unpack_pblock(ext);
    uint64_t estart = silo_ext4_extent_byte_offset(ext, 0u);
    uint64_t eend   = estart + (uint64_t)elen * 4096ULL;
    uint64_t rstart = (uint64_t)req_off;
    uint64_t rend   = rstart + (uint64_t)req_len;
    if (eend <= rstart || estart >= rend) return;
    uint32_t b_start = (rstart > estart) ? (uint32_t)((rstart - estart) >> 12) : 0u;
    for (uint32_t b = b_start; b < elen; b++) {
        uint64_t bstart = estart + (uint64_t)b * 4096ULL;
        uint64_t bend   = bstart + 4096ULL;
        if (bend <= rstart) continue;
        if (bstart >= rend) break;
        if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)pblk + b)) return;
        uint64_t cstart = (bstart > rstart) ? bstart : rstart;
        uint64_t cend   = (bend < rend) ? bend : rend;
        uint32_t src_in_blk = (uint32_t)(cstart - bstart);
        uint32_t dst_in_out = (uint32_t)(cstart - rstart);
        uint32_t n = (uint32_t)(cend - cstart);
        for (uint32_t i = 0u; i < n; i++) out_buf[dst_in_out + i] = g_ufs_dma_buf[0x1000u + src_in_blk + i];
    }
}

/* Random-access byte-range reader for arbitrary ext4 file offsets (depths 0/1/2, sparse holes -> 0). */
static uint32_t ext4_read_file_bytes(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                     uint32_t ino, uint32_t req_off, uint8_t * out_buf, uint32_t req_len) {
    uint32_t ino_off = 0u;
    if (!fs->valid || req_len == 0u || !ext4_load_inode(fs, ufs_dma_phys, ino, &ino_off)) return 0u;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    uint32_t fsz   = (uint32_t)(info & 0xFFFFFFFFULL);
    if (req_off >= fsz || nent == 0u) return 0u;
    if (req_len > fsz - req_off) req_len = fsz - req_off;
    memset(out_buf, 0, req_len);

    uint64_t top_exts[4];
    if (nent > 4u) nent = 4u;
    for (uint32_t i = 0u; i < nent; i++) top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) {
            ext4_copy_from_leaf_extent(fs, ufs_dma_phys, top_exts[i], req_off, req_len, out_buf);
        }
    } else if (depth == 1u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(fs, ufs_dma_phys, leaf_blk)) break;
            uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
            if (!silo_ext4_extent_block_is_leaf(eh)) continue;
            uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
            if (le_cnt > 340u) le_cnt = 340u;
            for (uint32_t j = 0u; j < le_cnt; j++) g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
            for (uint32_t j = 0u; j < le_cnt; j++) {
                ext4_copy_from_leaf_extent(fs, ufs_dma_phys, g_ext4_leaves[j], req_off, req_len, out_buf);
            }
        }
    } else if (depth == 2u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t idx_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(fs, ufs_dma_phys, idx_blk)) break;
            uint64_t ih = silo_ext4_extent_block_header(0x1000ULL);
            if (!(ih >> 63) || ((ih >> 32) & 0xFFFFu) != 1u) continue;
            uint32_t icnt = (uint32_t)(ih & 0xFFFFu);
            if (icnt > 340u) icnt = 340u;
            for (uint32_t k = 0u; k < icnt; k++) g_ext4_idx[k] = silo_ext4_extent_block_entry(0x1000ULL, k);
            for (uint32_t k = 0u; k < icnt; k++) {
                uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(g_ext4_idx[k]);
                if (!ext4_read_blk(fs, ufs_dma_phys, leaf_blk)) break;
                uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
                if (!silo_ext4_extent_block_is_leaf(eh)) continue;
                uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
                if (le_cnt > 340u) le_cnt = 340u;
                for (uint32_t j = 0u; j < le_cnt; j++) g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
                for (uint32_t j = 0u; j < le_cnt; j++) {
                    ext4_copy_from_leaf_extent(fs, ufs_dma_phys, g_ext4_leaves[j], req_off, req_len, out_buf);
                }
            }
        }
    }
    return req_len;
}

static uint32_t le32_read(const uint8_t * p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/* 100% Read-Only UFS 4.0 LUN 0..5 GPT + Android super LP Metadata Scanner (SiloUfsScan.lean) */
static void probe_ufs_super_wifi_fw(uint64_t ufs_dma_phys) {
    uint64_t super_lun = 0, super_lba = 0, super_last = 0;
    uint64_t persist_lba = 0, efs_lba = 0;

    for (uint32_t lun = 0u; lun < 6u; lun++) {
        uint64_t r = silo_ufs_read_block(ufs_dma_phys, lun, 1ULL);
        if ((r >> 32) != 1ULL) continue;
        if (el2_dma_read32(0x1000ULL) != 0x20494645u ||
            el2_dma_read32(0x1004ULL) != 0x54524150u) continue; /* "EFI PART" */
        uint32_t num_ent = el2_dma_read32(0x1050ULL);
        uint32_t blk_cnt = (num_ent + 31u) / 32u;
        if (blk_cnt > 4u) blk_cnt = 4u;

        for (uint32_t b = 0u; b < blk_cnt; b++) {
            if ((silo_ufs_read_block(ufs_dma_phys, lun, 2ULL + b) >> 32) != 1ULL) break;
            uint32_t rem = (num_ent > b * 32u) ? (num_ent - b * 32u) : 0u;
            if (!super_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 0u); /* "super" */
                if (f >> 63) {
                    super_lun  = lun;
                    super_lba  = f & 0x00FFFFFFFFFFFFFFULL;
                    super_last = silo_ufs_gpt_entry_last_lba(0x1000ULL, (uint32_t)((f >> 56) & 0x7Fu));
                }
            }
            if (!persist_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 2u); /* "persist" */
                if (f >> 63) persist_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
            if (!efs_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 3u); /* "efs" */
                if (f >> 63) efs_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
        }
    }

    con_puts("UFS GPT Scan       : super=LUN"); con_putdec(super_lun);
    con_puts("@"); con_puthex(super_lba);
    con_puts(".."); con_puthex(super_last);
    con_puts(" persist="); con_puthex(persist_lba);
    con_puts(" efs="); con_puthex(efs_lba);
    con_puts("\n");
    if (!super_lba) return;

    if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, super_lba + 1ULL) >> 32) != 1ULL) return;
    uint64_t geo = silo_ufs_lp_parse_geometry(0x1000ULL);
    if (!(geo >> 63)) {
        con_puts_col(FB_AMBER, "UFS super LP Geo   : INVALID\n");
        return;
    }
    uint32_t slots   = (uint32_t)((geo >> 48) & 0x7FFFu);
    uint32_t max_sz  = (uint32_t)((geo >> 16) & 0xFFFFFFFFu);
    uint64_t hdr_lba = silo_ufs_lp_slot_lba(super_lba, max_sz, 0u);
    con_puts("UFS super LP Geo   : OK slots="); con_putdec(slots);
    con_puts(" maxSz="); con_putdec(max_sz);
    con_puts(" slot0="); con_puthex(hdr_lba);
    con_puts("\n");

    if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, hdr_lba) >> 32) != 1ULL) return;
    uint64_t va = silo_ufs_lp_find_vendor(0x1000ULL, 0u); /* vendor_a */
    uint64_t vd = silo_ufs_lp_find_vendor(0x1000ULL, 1u); /* vendor_dlkm_a */
    uint64_t va_lba_found = 0ULL;
    uint32_t va_fs_found  = 0u;
    if (va >> 63) {
        uint64_t va_sec = va & 0xFFFFFFFFULL;
        uint64_t va_cnt = (va >> 32) & 0x7FFFFFFFULL;
        uint64_t va_lba = silo_ufs_lp_sector_to_lba(super_lba, va_sec);
        uint32_t fs = 0u;
        if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, va_lba) >> 32) == 1ULL) {
            fs = silo_ufs_probe_fs_magic(0x1000ULL);
        }
        va_lba_found = va_lba;
        va_fs_found  = fs;
        con_puts_col(FB_GREEN, "UFS LP vendor_a    : LBA="); con_puthex(va_lba);
        con_puts(" sec512="); con_putdec(va_cnt);
        con_puts(" FS="); con_puts(fs_magic_name(fs));
        con_puts("\n");
    }
    if (vd >> 63) {
        uint64_t vd_sec = vd & 0xFFFFFFFFULL;
        uint64_t vd_cnt = (vd >> 32) & 0x7FFFFFFFULL;
        uint64_t vd_lba = silo_ufs_lp_sector_to_lba(super_lba, vd_sec);
        uint32_t fs = 0u;
        if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, vd_lba) >> 32) == 1ULL) {
            fs = silo_ufs_probe_fs_magic(0x1000ULL);
        }
        con_puts_col(FB_GREEN, "UFS LP vendor_dlkm : LBA="); con_puthex(vd_lba);
        con_puts(" sec512="); con_putdec(vd_cnt);
        con_puts(" FS="); con_puts(fs_magic_name(fs));
        con_puts("\n");
    }
    if (va_lba_found && va_fs_found == 2u) {
        probe_ext4_wifi_fw((uint32_t)super_lun, va_lba_found, ufs_dma_phys);
    }
}

/* ============================================================================
 * Wave 8: Exynos 5400 5G Modem Telemetry, UFS modem_a TOC & SMD1 USB-C Handler
 * ============================================================================ */
#define MODEM_DMA_BASE     0x84200000ULL /* 2 MiB aligned, strictly disjoint from EL2/Wi-Fi/FB */
#define MODEM_IPC_BASE     0xEA400000ULL /* 12 MiB `cp_rmem` (`SHMEM_IPC`) in GB 3, disjoint from OLED FB */
#define MODEM_IPC_SIZE     0x00C00000ULL
#define MODEM_RAW_TXQ_HEAD (MODEM_IPC_BASE + 0x18ULL)
#define MODEM_RAW_TXQ_TAIL (MODEM_IPC_BASE + 0x1CULL)
#define MODEM_RAW_RXQ_HEAD (MODEM_IPC_BASE + 0x20ULL)
#define MODEM_RAW_RXQ_TAIL (MODEM_IPC_BASE + 0x24ULL)
#define MODEM_RAW_TXQ_BUFF (MODEM_IPC_BASE + 0x3000ULL)
#define MODEM_RAW_TXQ_SIZE 0x1FD000u
#define MODEM_RAW_RXQ_BUFF (MODEM_IPC_BASE + 0x200000ULL)
#define MODEM_RAW_RXQ_SIZE 0x200000u

typedef struct {
    uint32_t tag;
    uint32_t b_off;
    uint32_t m_off;
    uint32_t size;
    uint32_t crc;
    char     name[13];
} ModemTocEntryCache;

static uint32_t           g_modem_a_lun       = 0u;
static uint64_t           g_modem_a_lba       = 0ULL;
static uint64_t           g_modem_a_last      = 0ULL;
static uint64_t           g_modem_b_lba       = 0ULL;
static uint64_t           g_modem_efs_lba     = 0ULL;
static uint64_t           g_modem_udata_lba   = 0ULL;
static uint32_t           g_modem_toc_valid   = 0u;
static uint32_t           g_modem_toc_count   = 0u;
static uint64_t           g_modem_toc_summary = 0ULL;
static ModemTocEntryCache g_modem_toc_entries[16];

static uint64_t           g_modem_sim_word     = 0ULL;
static uint64_t           g_modem_pcie_word    = 0ULL;
static uint64_t           g_modem_s2mpu_word   = 0ULL;
static uint64_t           g_modem_bar_word     = 0ULL;
static uint64_t           g_modem_shmem_word   = 0ULL;
static uint64_t           g_modem_bootrom_word = 0ULL;
static uint32_t           g_modem_msi_boot_st  = 0u;
static uint32_t           g_modem_msi_err_rep  = 0u;
static uint32_t           g_modem_msi_cafe     = 0u;
static uint32_t           g_modem_msi_otp      = 0u;
static uint32_t           g_smd_rx_pos         = 0u;
static uint32_t           g_smd_rx_need        = 0u;
static uint8_t            g_modem_udl_frame[0xC040u] __attribute__((aligned(64)));
static uint16_t           g_modem_udl_frame_seq = 0u;
static uint8_t            g_modem_udl_ch_seq    = 0u;

static uint64_t g_modem_toc_dma_off = 0x1000ULL;

/* Walk an ext4 directory (inode `dir_ino`), printing entries and checking every regular file's
 * first block for Samsung "TOC\0" (`silo_modem_toc_validate`). Returns non-zero `tv` if found! */
static ext4_ctx_t g_modem_ext4;
static uint32_t   g_modem_bin_ino = 0u;

typedef struct {
    uint32_t req_off;
    uint32_t req_len;
    uint32_t raw_ff;
    uint32_t raw_00;
    uint32_t bytes_hashed;
    uint32_t hdr[4];
    uint32_t got_hdr;
} modem_boot_crc_st_t;

static void ext4_crc_leaf_extent(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t ext,
                                 modem_boot_crc_st_t * st) {
    if (silo_ext4_extent_is_unwritten(ext)) return;
    uint32_t elen = silo_ext4_extent_unpack_len(ext);
    uint32_t pblk = silo_ext4_extent_unpack_pblock(ext);
    uint64_t estart = silo_ext4_extent_byte_offset(ext, 0u);
    uint64_t eend   = estart + (uint64_t)elen * 4096ULL;
    uint64_t rstart = (uint64_t)st->req_off;
    uint64_t rend   = rstart + (uint64_t)st->req_len;
    if (eend <= rstart || estart >= rend) return;
    uint32_t b_start = (rstart > estart) ? (uint32_t)((rstart - estart) >> 12) : 0u;
    for (uint32_t b = b_start; b < elen; b++) {
        uint64_t bstart = estart + (uint64_t)b * 4096ULL;
        uint64_t bend   = bstart + 4096ULL;
        if (bend <= rstart) continue;
        if (bstart >= rend) break;
        if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)pblk + b)) return;
        uint64_t cstart = (bstart > rstart) ? bstart : rstart;
        uint64_t cend   = (bend < rend) ? bend : rend;
        uint32_t inblk  = (uint32_t)(cstart - bstart);
        uint32_t chunk  = (uint32_t)(cend - cstart);
        if (!st->got_hdr && chunk >= 16u) {
            for (uint32_t i = 0u; i < 4u; i++) {
                st->hdr[i] = el2_dma_read32(0x1000ULL + (uint64_t)inblk + (uint64_t)i * 4ULL);
            }
            st->got_hdr = 1u;
        }
        st->raw_ff = silo_modem_boot_crc32_dma(st->raw_ff, 0x1000ULL + (uint64_t)inblk, chunk);
        st->raw_00 = silo_modem_boot_crc32_dma(st->raw_00, 0x1000ULL + (uint64_t)inblk, chunk);
        st->bytes_hashed += chunk;
    }
}

static void verify_modem_toc1_boot_ufs(uint64_t ufs_dma_phys, uint32_t boff, uint32_t bsize, uint32_t expected_crc) {
    if (!g_modem_ext4.valid || !g_modem_bin_ino || bsize == 0u) return;
    uint32_t ino_off = 0u;
    if (!ext4_load_inode(&g_modem_ext4, ufs_dma_phys, g_modem_bin_ino, &ino_off)) return;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (nent == 0u) return;
    if (nent > 4u) nent = 4u;
    uint64_t top_exts[4];
    for (uint32_t i = 0u; i < nent; i++) top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    modem_boot_crc_st_t st;
    st.req_off = boff; st.req_len = bsize;
    st.raw_ff = 0xFFFFFFFFu; st.raw_00 = 0u;
    st.bytes_hashed = 0u; st.got_hdr = 0u;
    st.hdr[0] = st.hdr[1] = st.hdr[2] = st.hdr[3] = 0u;

    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) ext4_crc_leaf_extent(&g_modem_ext4, ufs_dma_phys, top_exts[i], &st);
    } else if (depth == 1u) {
        for (uint32_t i = 0u; i < nent && st.bytes_hashed < bsize; i++) {
            uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(&g_modem_ext4, ufs_dma_phys, leaf_blk)) break;
            uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
            if (!silo_ext4_extent_block_is_leaf(eh)) continue;
            uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
            if (le_cnt > 340u) le_cnt = 340u;
            for (uint32_t j = 0u; j < le_cnt; j++) g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
            for (uint32_t j = 0u; j < le_cnt && st.bytes_hashed < bsize; j++) {
                ext4_crc_leaf_extent(&g_modem_ext4, ufs_dma_phys, g_ext4_leaves[j], &st);
            }
        }
    } else if (depth == 2u) {
        for (uint32_t i = 0u; i < nent && st.bytes_hashed < bsize; i++) {
            uint32_t idx_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(&g_modem_ext4, ufs_dma_phys, idx_blk)) break;
            uint64_t ih = silo_ext4_extent_block_header(0x1000ULL);
            if (!(ih >> 63) || ((ih >> 32) & 0xFFFFu) != 1u) continue;
            uint32_t icnt = (uint32_t)(ih & 0xFFFFu);
            if (icnt > 340u) icnt = 340u;
            for (uint32_t k = 0u; k < icnt; k++) g_ext4_idx[k] = silo_ext4_extent_block_entry(0x1000ULL, k);
            for (uint32_t k = 0u; k < icnt && st.bytes_hashed < bsize; k++) {
                uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(g_ext4_idx[k]);
                if (!ext4_read_blk(&g_modem_ext4, ufs_dma_phys, leaf_blk)) break;
                uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
                if (!silo_ext4_extent_block_is_leaf(eh)) continue;
                uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
                if (le_cnt > 340u) le_cnt = 340u;
                for (uint32_t j = 0u; j < le_cnt; j++) g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
                for (uint32_t j = 0u; j < le_cnt && st.bytes_hashed < bsize; j++) {
                    ext4_crc_leaf_extent(&g_modem_ext4, ufs_dma_phys, g_ext4_leaves[j], &st);
                }
            }
        }
    }

    uint32_t crc_ieee = st.raw_ff ^ 0xFFFFFFFFu;
    uint32_t crc_kind = silo_modem_boot_crc32_match(st.raw_ff, st.raw_00, expected_crc);
    uint32_t hdr_cls  = silo_modem_boot_classify_boot_hdr(st.hdr[0], st.hdr[1], st.hdr[2], st.hdr[3]);
    uint32_t safe     = silo_modem_boot_stage1_check(bsize, 0x84280000ULL, MODEM_DMA_BASE, 0x200000ULL);
    uint64_t desc     = silo_modem_boot_stage1_desc(bsize, 0x84280000ULL, 1u);
    con_puts_col(crc_kind ? FB_GREEN : FB_CYAN, "UFS modem_a BOOT   : bytes=");
    con_putdec(st.bytes_hashed); con_puts("/"); con_putdec(bsize);
    con_puts(" ieee="); con_puthex((uint64_t)crc_ieee);
    con_puts(" seed0="); con_puthex((uint64_t)st.raw_00);
    con_puts(" toc="); con_puthex((uint64_t)expected_crc);
    con_puts(" match="); con_putdec(crc_kind);
    con_puts(" cls="); con_putdec(hdr_cls);
    con_puts(" safe="); con_putdec(safe);
    con_puts(" desc="); con_puthex(desc); con_puts("\n");
    con_puts("  BOOT hdr[0..3]   : ");
    con_puthex((uint64_t)st.hdr[0]); con_puts(" ");
    con_puthex((uint64_t)st.hdr[1]); con_puts(" ");
    con_puthex((uint64_t)st.hdr[2]); con_puts(" ");
    con_puthex((uint64_t)st.hdr[3]); con_puts("\n");
}

static uint64_t modem_ext4_scan_dir_for_toc(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                            uint32_t dir_ino, int depth_left) {
    uint32_t ino_off = 0u;
    if (!ext4_load_inode(fs, ufs_dma_phys, dir_ino, &ino_off)) return 0ULL;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (depth != 0u || nent == 0u) return 0ULL;
    uint64_t exts[4];
    if (nent > 4u) nent = 4u;
    for (uint32_t i = 0u; i < nent; i++) exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    uint32_t sub_inos[24];
    uint32_t sub_ft[24];
    char     sub_names[24][32];
    uint32_t sub_cnt = 0u;

    for (uint32_t i = 0u; i < nent; i++) {
        uint32_t elen   = (uint32_t)((exts[i] >> 48) & 0x7FFFu);
        uint32_t estart = (uint32_t)(exts[i] & 0xFFFFFFFFu);
        if (elen > 8u) elen = 8u;
        for (uint32_t b = 0u; b < elen; b++) {
            if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)estart + b)) break;
            uint32_t pos = 0u;
            while (pos + 8u <= 4096u) {
                uint32_t fino = le32_read(&g_ufs_dma_buf[0x1000u + pos]);
                uint32_t rlen = (uint32_t)g_ufs_dma_buf[0x1000u + pos + 4u]
                              | ((uint32_t)g_ufs_dma_buf[0x1000u + pos + 5u] << 8);
                uint32_t nlen = g_ufs_dma_buf[0x1000u + pos + 6u];
                uint32_t ft   = g_ufs_dma_buf[0x1000u + pos + 7u];
                if (rlen < 8u || pos + rlen > 4096u) break;
                if (fino != 0u && nlen > 0u && pos + 8u + nlen <= 4096u) {
                    const char * nm = (const char *)&g_ufs_dma_buf[0x1000u + pos + 8u];
                    int is_dot = (nlen == 1u && nm[0] == '.') ||
                                 (nlen == 2u && nm[0] == '.' && nm[1] == '.');
                    int is_rf  = (nlen >= 7u && nm[0] == 'R' && nm[1] == 'F' && nm[2] == '_' && nm[3] == 'C');
                    int is_lf  = (nlen == 10u && nm[0] == 'l' && nm[1] == 'o' && nm[2] == 's' && nm[3] == 't');
                    if (!is_dot && !is_rf && !is_lf && sub_cnt < 24u) {
                        uint32_t cp = (nlen < 31u) ? nlen : 31u;
                        for (uint32_t c = 0u; c < cp; c++) sub_names[sub_cnt][c] = nm[c];
                        sub_names[sub_cnt][cp] = '\0';
                        sub_inos[sub_cnt] = fino;
                        sub_ft[sub_cnt]   = ft;
                        sub_cnt++;
                    }
                }
                pos += rlen;
            }
        }
    }

    uint64_t found_tv = 0ULL;
    for (uint32_t k = 0u; k < sub_cnt; k++) {
        uint32_t fio = 0u;
        if (!ext4_load_inode(fs, ufs_dma_phys, sub_inos[k], &fio)) continue;
        uint64_t fi  = silo_ext4_inode_info(0x1000ULL, fio);
        uint64_t fsz = fi & 0xFFFFFFFFULL;
        int is_dir   = ((fi >> 63) != 0ULL) || (sub_ft[k] == 2u);
        uint32_t fd  = (uint32_t)((fi >> 56) & 0x7Fu);
        uint32_t fn  = (uint32_t)((fi >> 48) & 0xFFu);
        uint32_t blk0 = 0u;
        if (!is_dir && fn > 0u) {
            uint64_t e0 = silo_ext4_inode_extent(0x1000ULL, fio, 0u);
            blk0 = (uint32_t)(e0 & 0xFFFFFFFFu);
            uint32_t dcur = fd;
            while (dcur > 0u && blk0 != 0u) {
                if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)blk0)) { blk0 = 0u; break; }
                uint64_t ne = silo_ext4_extent_block_entry(0x1000ULL, 0u);
                blk0 = (uint32_t)(ne & 0xFFFFFFFFu);
                dcur--;
            }
        }
        con_puts("  modem_a/"); con_puts(sub_names[k]);
        if (is_dir) { con_puts("/ ino="); con_putdec(sub_inos[k]); con_puts("\n"); }
        else {
            con_puts(" ino="); con_putdec(sub_inos[k]);
            con_puts(" sz="); con_putdec(fsz);
            con_puts(" blk="); con_puthex((uint64_t)blk0); con_puts("\n");
        }
        if (!found_tv && !is_dir && blk0 != 0u && fsz >= 512ULL) {
            if (ext4_read_blk(fs, ufs_dma_phys, (uint64_t)blk0)) {
                uint64_t tv = silo_modem_toc_validate(0x1000ULL);
                if (tv >> 63) {
                    g_modem_toc_dma_off = 0x1000ULL;
                    g_modem_bin_ino     = sub_inos[k];
                    found_tv = tv;
                }
            }
        }
        if (!found_tv && is_dir && depth_left > 0) {
            uint64_t tv = modem_ext4_scan_dir_for_toc(fs, ufs_dma_phys, sub_inos[k], depth_left - 1);
            if (tv >> 63) found_tv = tv;
        }
    }
    return found_tv;
}

static void probe_ufs_modem_toc(uint64_t ufs_dma_phys) {
    g_modem_a_lun       = 0u;
    g_modem_a_lba       = 0ULL;
    g_modem_a_last      = 0ULL;
    g_modem_b_lba       = 0ULL;
    g_modem_efs_lba     = 0ULL;
    g_modem_udata_lba   = 0ULL;
    g_modem_toc_valid   = 0u;
    g_modem_toc_count   = 0u;
    g_modem_toc_summary = 0ULL;
    g_modem_toc_dma_off = 0x1000ULL;

    /* 1. 100% Read-Only scan of LUN 0..5 GPTs (LBA 1 header + up to 4 entry blocks) */
    for (uint32_t lun = 0u; lun < 6u; lun++) {
        if ((silo_ufs_read_block(ufs_dma_phys, lun, 1ULL) >> 32) != 1ULL) continue;
        if (el2_dma_read32(0x1000ULL) != 0x20494645u ||
            el2_dma_read32(0x1004ULL) != 0x54524150u) continue; /* "EFI PART" */
        uint32_t num_ent = el2_dma_read32(0x1050ULL);
        uint32_t blk_cnt = (num_ent + 31u) / 32u;
        if (blk_cnt > 4u) blk_cnt = 4u;
        for (uint32_t b = 0u; b < blk_cnt; b++) {
            if ((silo_ufs_read_block(ufs_dma_phys, lun, 2ULL + b) >> 32) != 1ULL) break;
            uint32_t rem = (num_ent > b * 32u) ? (num_ent - b * 32u) : 0u;
            if (!g_modem_a_lba) {
                uint64_t f = silo_modem_gpt_find_modem(0x1000ULL, rem, 0u); /* "modem_a" */
                if (f >> 63) {
                    g_modem_a_lun  = lun;
                    g_modem_a_lba  = f & 0x00FFFFFFFFFFFFFFULL;
                    g_modem_a_last = silo_modem_gpt_entry_last_lba(0x1000ULL, (uint32_t)((f >> 56) & 0x7Fu));
                }
            }
            if (!g_modem_b_lba) {
                uint64_t f = silo_modem_gpt_find_modem(0x1000ULL, rem, 1u); /* "modem_b" */
                if (f >> 63) g_modem_b_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
            if (!g_modem_udata_lba) {
                uint64_t f = silo_modem_gpt_find_modem(0x1000ULL, rem, 2u); /* "modem_userdata" */
                if (f >> 63) g_modem_udata_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
            if (!g_modem_efs_lba) {
                uint64_t f = silo_modem_gpt_find_modem(0x1000ULL, rem, 3u); /* "efs" */
                if (f >> 63) g_modem_efs_lba = f & 0x00FFFFFFFFFFFFFFULL;
            }
        }
    }

    con_puts_col(FB_CYAN, "UFS Modem GPT      : modem_a=LUN");
    con_putdec(g_modem_a_lun); con_puts("@"); con_puthex(g_modem_a_lba);
    con_puts(".."); con_puthex(g_modem_a_last);
    con_puts(" b="); con_puthex(g_modem_b_lba);
    con_puts(" efs="); con_puthex(g_modem_efs_lba);
    con_puts(" udata="); con_puthex(g_modem_udata_lba);
    con_puts("\n");
    if (!g_modem_a_lba) return;

    /* 2. Read LBA 0 of modem_a; handle raw TOC, ext4-wrapped modem.bin, or offset TOC container */
    if ((silo_ufs_read_block(ufs_dma_phys, g_modem_a_lun, g_modem_a_lba) >> 32) != 1ULL) return;
    uint64_t tv = silo_modem_toc_validate(0x1000ULL);
    if (!(tv >> 63)) {
        uint32_t fs_id = silo_ufs_probe_fs_magic(0x1000ULL);
        con_puts("UFS modem_a Hdr    : FS="); con_puts(fs_magic_name(fs_id));
        con_puts(" tag=\"");
        for (uint32_t c = 0u; c < 24u; c++) {
            char ch = (char)g_ufs_dma_buf[0x1000u + c];
            if (ch < 32 || ch > 126) break;
            con_putc(ch);
        }
        con_puts("\" w0="); con_puthex((uint64_t)el2_dma_read32(0x1000ULL));
        con_puts(" w1="); con_puthex((uint64_t)el2_dma_read32(0x1004ULL)); con_puts("\n");

        if (fs_id == 2u) { /* ext4 container (/modem.bin or /image/modem.bin) */
            uint64_t sb = silo_ext4_parse_super(0x1000ULL);
            if (sb >> 63) {
                ext4_ctx_t mfs;
                mfs.valid       = 1u;
                mfs.lun         = g_modem_a_lun;
                mfs.part_lba    = g_modem_a_lba;
                mfs.desc_sz     = (uint32_t)((sb >> 48) & 0x7FFFu);
                mfs.ino_sz      = (uint32_t)((sb >> 32) & 0xFFFFu);
                mfs.ino_per_grp = (uint32_t)(sb & 0xFFFFFFFFu);
                g_modem_ext4    = mfs;
                g_modem_bin_ino = 0u;
                con_puts("UFS modem_a ext4   : SUPER OK desc="); con_putdec(mfs.desc_sz);
                con_puts(" inoSz="); con_putdec(mfs.ino_sz);
                con_puts(" inoGrp="); con_putdec(mfs.ino_per_grp); con_puts("\n");
                tv = modem_ext4_scan_dir_for_toc(&mfs, ufs_dma_phys, 2u, 2);
            } else {
                con_puts("UFS modem_a ext4   : SUPER blkSz=");
                con_putdec(1024u << el2_dma_read32(0x1418ULL)); con_puts("\n");
            }
        } else {
            /* Scan LBA 0..15 at 512B boundaries for embedded Samsung "TOC\0" header */
            for (uint64_t lb = 0ULL; lb < 16ULL && !(tv >> 63); lb++) {
                if (lb > 0ULL && (silo_ufs_read_block(ufs_dma_phys, g_modem_a_lun, g_modem_a_lba + lb) >> 32) != 1ULL) break;
                for (uint64_t off = 0ULL; off <= 0xE00ULL; off += 0x200ULL) {
                    if (el2_dma_read32(0x1000ULL + off) == 0x00434F54u) {
                        uint64_t cand = silo_modem_toc_validate(0x1000ULL + off);
                        if (cand >> 63) {
                            tv = cand;
                            g_modem_toc_dma_off = 0x1000ULL + off;
                            con_puts_col(FB_GREEN, "UFS modem_a Offset : TOC found at +LBA ");
                            con_putdec(lb); con_puts(" off="); con_puthex(off); con_puts("\n");
                            break;
                        }
                    }
                }
            }
        }
    }

    g_modem_toc_summary = tv;
    if (!(tv >> 63)) {
        con_puts_col(FB_AMBER, "UFS modem_a TOC    : NOT FOUND\n");
        return;
    }
    uint32_t cnt = (uint32_t)((tv >> 48) & 0x7FFFu);
    if (cnt > 16u) cnt = 16u;
    g_modem_toc_valid = 1u;
    g_modem_toc_count = cnt;

    /* Map known section tags 0..7 to their entry index */
    uint32_t tag_for_idx[16];
    for (uint32_t i = 0u; i < 16u; i++) tag_for_idx[i] = 0x10u + i;
    for (uint32_t t = 0u; t < 8u; t++) {
        uint64_t sf = silo_modem_toc_find_section(g_modem_toc_dma_off, t);
        if (sf >> 63) {
            uint32_t eidx = (uint32_t)((sf >> 56) & 0x7Fu);
            if (eidx < 16u) tag_for_idx[eidx] = t;
        }
    }

    con_puts_col(FB_GREEN, "UFS modem_a TOC    : VALID entries=");
    con_putdec(cnt); con_puts(" toc0Sz="); con_puthex(tv & 0xFFFFFFFFULL); con_puts("\n");

    for (uint32_t i = 0u; i < cnt; i++) {
        uint32_t nw[3] = {
            silo_modem_toc_entry_name_word(g_modem_toc_dma_off, i, 0u),
            silo_modem_toc_entry_name_word(g_modem_toc_dma_off, i, 1u),
            silo_modem_toc_entry_name_word(g_modem_toc_dma_off, i, 2u),
        };
        const char * nm = (const char *)nw;
        ModemTocEntryCache * e = &g_modem_toc_entries[i];
        e->tag   = tag_for_idx[i];
        e->b_off = (uint32_t)silo_modem_toc_entry_boff(g_modem_toc_dma_off, i);
        e->m_off = (uint32_t)silo_modem_toc_entry_m_offset(g_modem_toc_dma_off, i);
        e->size  = (uint32_t)silo_modem_toc_entry_size(g_modem_toc_dma_off, i);
        e->crc   = silo_modem_toc_entry_crc(g_modem_toc_dma_off, i);
        uint32_t nlen = 0u;
        for (uint32_t c = 0u; c < 12u && nm[c] >= 32 && nm[c] <= 126; c++) e->name[nlen++] = nm[c];
        e->name[nlen] = '\0';

        con_puts("  TOC["); con_putdec(i); con_puts("] "); con_puts(e->name);
        con_puts(" boff="); con_puthex((uint64_t)e->b_off);
        con_puts(" moff="); con_puthex((uint64_t)e->m_off);
        con_puts(" sz=");   con_puthex((uint64_t)e->size);
        con_puts(" crc=");  con_puthex((uint64_t)e->crc);
        con_puts("\n");
    }
    /* Stream & verify TOC[1] BOOT CRC-32 + header class + Stage-1 0x84280000 cage descriptor */
    for (uint32_t i = 0u; i < cnt; i++) {
        if (g_modem_toc_entries[i].tag == 1u || (i == 1u && g_modem_toc_entries[i].size > 0u)) {
            verify_modem_toc1_boot_ufs(ufs_dma_phys, g_modem_toc_entries[i].b_off,
                                       g_modem_toc_entries[i].size, g_modem_toc_entries[i].crc);
            break;
        }
    }
}

static void modem_refresh_msi_dram(void) {
    if (g_hw.is_qemu_virt || ((g_modem_shmem_word >> 56) != 0x55ULL)) return;
    el2_dcache_civac_range(MODEM_DMA_BASE, 4096ULL);
    volatile uint32_t * msi = (volatile uint32_t *)(uintptr_t)MODEM_DMA_BASE;
    g_modem_msi_err_rep = msi[0x08u / 4u];
    g_modem_msi_boot_st = msi[0x10u / 4u];
    g_modem_msi_otp     = msi[0x20u / 4u];
    g_modem_msi_cafe    = msi[0x30u / 4u];
}

static void modem_init_shmem_ipc(void) {
    g_modem_udl_frame_seq = 0u;
    g_modem_udl_ch_seq    = 0u;
    if (g_hw.is_qemu_virt) return;
    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    for (uint32_t i = 0u; i < 4096u; i++) ipc[i] = 0u; /* 16 KiB: header, legacy H/T, cmsg, start */
    ipc[0x0000u / 4u] = 0x0000BDBDu; /* SHM_BOOT_MAGIC */
    ipc[0x0004u / 4u] = 1u;          /* mem_access = 1 */
    ipc[0x0064u / 4u] = 0x00400000u; /* srinfo_offset */
    ipc[0x0070u / 4u] = 0x000000A0u; /* capability_offset */
    ipc[0x0808u / 4u] = (1u << 5) | (1u << 14); /* ap2cp_united_status: PDA_ACTIVE=1 | ds_det=1 */
    el2_dcache_clean_range(MODEM_IPC_BASE, 0x4000ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
}

static void modem_wake_and_probe(uint32_t pulse, uint32_t * s2mpu_mode_out, uint64_t * modem_word_out) {
    /* 1. Zero SHMEM header page [0x84200000..+4096) & initialize SHMEM_IPC before modem DMA */
    g_modem_msi_boot_st = 0u;
    g_modem_msi_err_rep = 0u;
    g_modem_msi_cafe    = 0u;
    g_modem_msi_otp     = 0u;
    if (!g_hw.is_qemu_virt) {
        volatile uint32_t * shm = (volatile uint32_t *)(uintptr_t)MODEM_DMA_BASE;
        for (uint32_t i = 0u; i < 1024u; i++) shm[i] = 0u;
        el2_dcache_clean_range(MODEM_DMA_BASE, 4096ULL);
        modem_init_shmem_ipc();
        (void)silo_s2mpu_clear_fault(0x12090000ULL, 0xFFULL);
    }

    /* 2. Power on Exynos 5400 + train PCIe0 Gen1 x1 S_L0 (S2MPU_HSI1 stays DENY ALL during link training!) */
    g_modem_pcie_word = silo_modem_pcie0_bringup(pulse);
    if (modem_word_out) *modem_word_out = g_modem_pcie_word;
    uint64_t mep  = silo_modem_pcie0_probe_ep();
    uint32_t mcfg = silo_modem_pcie0_read_cfg(0x00u);

    g_modem_bar_word     = 0ULL;
    g_modem_shmem_word   = 0ULL;
    g_modem_bootrom_word = 0ULL;
    uint32_t db0 = 0u, diag0 = 0u;
    if (((g_modem_pcie_word >> 56) & 0xFFu) == 0x06u) {
        /* 3. Enumerate BAR0/BAR2, clear DBI2 masks, enable MEM|BM, program iATU OB1/OB2 */
        g_modem_bar_word   = silo_modem_pcie0_enum_bars();
        /* 4. Arm Dual-GB 64K SMPT S2MPU_HSI1 cage:
         *    - GB 2 [0x84200000, 0x84400000) SHMEM_MSI + staging (2 MiB)
         *    - GB 3 [0xEA400000, 0xEB000000) SHMEM_IPC (12 MiB, disjoint from OLED FB 0xFA000000) */
        for (uint64_t w = 0; w < 2048ULL; w++) {
            g_modem_smpt_64k[w] = (uint32_t)silo_modem_build_cage_smpt_word(
                MODEM_DMA_BASE >> 30, w, MODEM_DMA_BASE, 0x00200000ULL);
            g_modem_ipc_smpt_64k[w] = (uint32_t)silo_modem_build_cage_smpt_word(
                MODEM_IPC_BASE >> 30, w, MODEM_IPC_BASE, MODEM_IPC_SIZE);
        }
        el2_dcache_clean_range((uint64_t)(uintptr_t)g_modem_smpt_64k, sizeof(g_modem_smpt_64k));
        el2_dcache_clean_range((uint64_t)(uintptr_t)g_modem_ipc_smpt_64k, sizeof(g_modem_ipc_smpt_64k));
        g_modem_s2mpu_word = silo_modem_s2mpu_cage_dual(
            MODEM_DMA_BASE, 0x00200000ULL, (uint64_t)(uintptr_t)g_modem_smpt_64k,
            MODEM_IPC_BASE, MODEM_IPC_SIZE, (uint64_t)(uintptr_t)g_modem_ipc_smpt_64k);
        if (s2mpu_mode_out) *s2mpu_mode_out = (g_modem_s2mpu_word >> 32) ? 1u : 0u;
        /* 5. Arm RC/EP MSI + 1:1 inbound DMA into S2MPU-caged 0x84200000 */
        g_modem_shmem_word = silo_modem_setup_inbound_shmem(MODEM_DMA_BASE, MODEM_DMA_BASE, 0x00200000ULL);
        /* 6. Probe live Boot ROM doorbell/diag/MSI & SIM/eSIM GPIOs */
        g_modem_bootrom_word = silo_modem_probe_bootrom();
        g_modem_sim_word     = silo_modem_probe_sim_det();
        (void)el2_delay_ms(20ULL);
        modem_refresh_msi_dram();
        db0   = silo_modem_read_bar0(0x0000u);
        diag0 = silo_modem_read_bar0(0x9200u);
    } else {
        g_modem_sim_word = silo_modem_probe_sim_det();
    }

    usb_push_str(pulse ? "MODEM PCIE0(1): " : "MODEM PCIE0(0): ");
    usb_push_hex64(g_modem_pcie_word);
    usb_push_str(" CAGE=");  usb_push_hex64(g_modem_s2mpu_word);
    usb_push_str(" EP=");    usb_push_hex64(mep);
    usb_push_str(" CFG=");   usb_push_hex64((uint64_t)mcfg);
    usb_push_str(" BAR=");   usb_push_hex64(g_modem_bar_word);
    usb_push_str(" SHMEM="); usb_push_hex64(g_modem_shmem_word);
    usb_push_str(" BR=");    usb_push_hex64(g_modem_bootrom_word);
    usb_push_str(" DB0=");   usb_push_hex64((uint64_t)db0);
    usb_push_str(" DIAG0="); usb_push_hex64((uint64_t)diag0);
    usb_push_str(" BS=");    usb_push_hex64((uint64_t)g_modem_msi_boot_st);
    usb_push_str(" ERR=");   usb_push_hex64((uint64_t)g_modem_msi_err_rep);
    usb_push_str(" CAFE=");  usb_push_hex64((uint64_t)g_modem_msi_cafe);
    usb_push_str(" OTP=");   usb_push_hex64((uint64_t)g_modem_msi_otp);
    usb_push_str(" SIM=");   usb_push_hex64(g_modem_sim_word);
    usb_push_str("\n");
}

static int ext4_name_eq(const char * a, uint32_t alen, const char * b, uint32_t blen) {
    if (alen != blen) return 0;
    for (uint32_t i = 0u; i < alen; i++) {
        if (a[i] != b[i]) return 0;
    }
    return 1;
}

static uint32_t ext4_dir_find_in_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t blk,
                                     const char * target_name, uint32_t target_len) {
    if (!ext4_read_blk(fs, ufs_dma_phys, blk)) return 0u;
    for (uint32_t idx = 0u; idx < 512u; idx++) {
        uint64_t ent = silo_ext4_dir_entry_at(0x1000ULL, idx);
        if (!(ent >> 63)) break;
        uint32_t noff = (uint32_t)((ent >> 32) & 0xFFFFu);
        uint32_t nlen = (uint32_t)((ent >> 48) & 0xFFu);
        if (noff + nlen > 4096u) continue;
        if (ext4_name_eq((const char *)&g_ufs_dma_buf[0x1000u + noff], nlen, target_name, target_len)) {
            return (uint32_t)(ent & 0xFFFFFFFFu);
        }
    }
    return 0u;
}

static uint32_t ext4_dir_find_name(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t dir_ino,
                                   const char * target_name, uint32_t target_len) {
    uint32_t ino_off = 0u;
    if (!fs->valid || !ext4_load_inode(fs, ufs_dma_phys, dir_ino, &ino_off)) return 0u;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (nent == 0u) return 0u;
    if (nent > 4u) nent = 4u;
    uint64_t top_exts[4];
    for (uint32_t i = 0u; i < nent; i++) top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t elen = silo_ext4_extent_unpack_len(top_exts[i]);
            uint32_t pblk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (elen > 64u) elen = 64u;
            for (uint32_t b = 0u; b < elen; b++) {
                uint32_t hit = ext4_dir_find_in_blk(fs, ufs_dma_phys, (uint64_t)pblk + b, target_name, target_len);
                if (hit != 0u) return hit;
            }
        }
    } else if (depth == 1u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t leaf_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(fs, ufs_dma_phys, (uint64_t)leaf_blk)) break;
            uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
            if (!silo_ext4_extent_block_is_leaf(eh)) continue;
            uint32_t le_cnt = (uint32_t)(eh & 0xFFFFu);
            if (le_cnt > 340u) le_cnt = 340u;
            for (uint32_t j = 0u; j < le_cnt; j++) g_ext4_leaves[j] = silo_ext4_extent_block_entry(0x1000ULL, j);
            for (uint32_t j = 0u; j < le_cnt; j++) {
                uint32_t elen = silo_ext4_extent_unpack_len(g_ext4_leaves[j]);
                uint32_t pblk = silo_ext4_extent_unpack_pblock(g_ext4_leaves[j]);
                if (elen > 64u) elen = 64u;
                for (uint32_t b = 0u; b < elen; b++) {
                    uint32_t hit = ext4_dir_find_in_blk(fs, ufs_dma_phys, (uint64_t)pblk + b, target_name, target_len);
                    if (hit != 0u) return hit;
                }
            }
        }
    }
    return 0u;
}

static void ext4_query_inode_meta(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t ino,
                                  uint32_t * fsz_out, uint32_t * depth_nent_out) {
    uint32_t ino_off = 0u;
    if (!fs->valid || ino == 0u || !ext4_load_inode(fs, ufs_dma_phys, ino, &ino_off)) {
        if (fsz_out) *fsz_out = 0u;
        if (depth_nent_out) *depth_nent_out = 0u;
        return;
    }
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (fsz_out) *fsz_out = (uint32_t)(info & 0xFFFFFFFFULL);
    if (depth_nent_out) *depth_nent_out = (depth << 16) | (nent & 0xFFFFu);
}

static void ensure_vendor_cbd_ino(uint64_t ufs_dma_phys) {
    static uint32_t s_cbd_probed = 0u;
    if (!g_vendor_ext4.valid || g_vendor_cbd_ino != 0u || s_cbd_probed) return;
    s_cbd_probed = 1u;
    uint32_t bin_dir = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, 2u, 17u); /* /bin */
    if (!bin_dir) bin_dir = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, 2u, "bin", 3u);
    if (!bin_dir) {
        con_puts_col(FB_AMBER, "UFS vendor_a /bin  : NOT FOUND\n");
        return;
    }
    uint32_t ino = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, bin_dir, "cbd", 3u);
    if (!ino) {
        uint32_t hw_dir = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, bin_dir, 24u);
        if (!hw_dir) hw_dir = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, bin_dir, "hw", 2u);
        if (hw_dir) ino = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, hw_dir, "cbd", 3u);
    }
    if (ino != 0u) {
        g_vendor_cbd_ino = ino;
        ext4_query_inode_meta(&g_vendor_ext4, ufs_dma_phys, ino, &g_vendor_cbd_size, NULL);
        con_puts("UFS vendor_a cbd   : ino="); con_putdec(g_vendor_cbd_ino);
        con_puts(" sz="); con_putdec(g_vendor_cbd_size); con_puts("\n");
    } else {
        con_puts_col(FB_AMBER, "UFS vendor_a /bin  : cbd not found; entries=");
        uint32_t bio = 0u;
        if (ext4_load_inode(&g_vendor_ext4, ufs_dma_phys, bin_dir, &bio)) {
            uint64_t bi = silo_ext4_inode_info(0x1000ULL, bio);
            uint32_t bdepth = (uint32_t)((bi >> 56) & 0x7Fu);
            uint32_t bnent  = (uint32_t)((bi >> 48) & 0xFFu);
            con_puts("d="); con_putdec(bdepth); con_puts(" n="); con_putdec(bnent); con_puts(": ");
            if (bdepth == 0u && bnent > 0u) {
                uint64_t e0 = silo_ext4_inode_extent(0x1000ULL, bio, 0u);
                uint32_t elen = silo_ext4_extent_unpack_len(e0);
                uint32_t pblk = silo_ext4_extent_unpack_pblock(e0);
                uint32_t shown = 0u;
                for (uint32_t b = 0u; b < elen && b < 4u && shown < 24u; b++) {
                    if (!ext4_read_blk(&g_vendor_ext4, ufs_dma_phys, (uint64_t)pblk + b)) break;
                    for (uint32_t idx = 0u; idx < 64u && shown < 24u; idx++) {
                        uint64_t ent = silo_ext4_dir_entry_at(0x1000ULL, idx);
                        if (!(ent >> 63)) break;
                        uint32_t noff = (uint32_t)((ent >> 32) & 0xFFFFu);
                        uint32_t nlen = (uint32_t)((ent >> 48) & 0xFFu);
                        if (nlen == 0u || noff + nlen > 4096u) continue;
                        const char * nm = (const char *)&g_ufs_dma_buf[0x1000u + noff];
                        if ((nlen == 1u && nm[0] == '.') || (nlen == 2u && nm[0] == '.' && nm[1] == '.')) continue;
                        if (shown > 0u) con_puts(", ");
                        for (uint32_t c = 0u; c < nlen && c < 32u; c++) con_putc(nm[c]);
                        shown++;
                    }
                }
            }
        }
        con_puts("\n");
    }
}

static uint64_t modem_smd1_build_raw_ack(uint32_t ack_cmd, uint32_t seq, uint32_t plen) {
    g_net_tx_buf[0] = 0x4Du;
    g_net_tx_buf[1] = 0x44u;
    g_net_tx_buf[2] = (uint8_t)(ack_cmd & 0xFFu);
    g_net_tx_buf[3] = (uint8_t)(seq & 0xFFu);
    g_net_tx_buf[4] = (uint8_t)(plen & 0xFFu);
    g_net_tx_buf[5] = (uint8_t)((plen >> 8) & 0xFFu);
    uint16_t crc = wifi_swf1_crc16(&g_net_tx_buf[0], &g_net_tx_buf[8], plen);
    g_net_tx_buf[6] = (uint8_t)(crc & 0xFFu);
    g_net_tx_buf[7] = (uint8_t)(crc >> 8);
    return (uint64_t)(8u + plen);
}

static int modem_toc_has_psp(void) {
    for (uint32_t i = 0u; i < g_modem_toc_count; i++) {
        const ModemTocEntryCache * e = &g_modem_toc_entries[i];
        if (e->name[0] == 'P' && e->name[1] == 'S' && e->name[2] == 'P' && e->name[3] == '\0') {
            return 1;
        }
    }
    return 0;
}

static uint64_t modem_exec_staged_handoff(uint32_t op, uint32_t boff, uint32_t bsize,
                                          uint32_t fn_size_arg,
                                          uint64_t (*fn)(uint64_t, uint32_t))
{
    if (!g_hw.is_qemu_virt && g_modem_ext4.valid && g_modem_bin_ino != 0u &&
        bsize >= 4u && bsize <= 0x40000u) {
        (void)ext4_read_file_bytes(&g_modem_ext4, (uint64_t)(uintptr_t)g_ufs_dma_buf,
                                   g_modem_bin_ino, boff,
                                   (uint8_t *)(uintptr_t)0x84280000ULL, bsize);
        uint64_t clean_sz = (uint64_t)((bsize + 63u) & ~63u);
        if (clean_sz < 0x22000ULL) clean_sz = 0x22000ULL;
        el2_dcache_clean_range(0x84280000ULL, clean_sz);
    }
    el2_dcache_civac_range(MODEM_DMA_BASE, 4096ULL);
    uint64_t res = 0ULL;
    if (el2_guard_exec_u64(3u /* MODEM */, op, fn, 0x84280000ULL, fn_size_arg, &res) != 0) {
        return (0x54FAULL << 48) | ((uint64_t)g_fault_total & 0xFFFFULL);
    }
    modem_refresh_msi_dram();
    return res;
}

static inline uint64_t modem_cntpct_now(void) {
    uint64_t v = 0ULL;
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(v));
    return v;
}

static inline uint64_t modem_cntfrq_hz(void) {
    uint64_t f = 0ULL;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(f));
    return f ? f : 24576000ULL;
}

static void u32_write_le(uint8_t * p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static void u16_write_le(uint8_t * p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static void modem_udl_read_ht(uint32_t * tx_h, uint32_t * tx_t, uint32_t * rx_h, uint32_t * rx_t) {
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    const volatile uint32_t * ipc = (const volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    *tx_h = ipc[0x18u / 4u];
    *tx_t = ipc[0x1Cu / 4u];
    *rx_h = ipc[0x20u / 4u];
    *rx_t = ipc[0x24u / 4u];
}

static void modem_udl_ring_copy_in(uint64_t base, uint32_t qsize, uint32_t head,
                                   const uint8_t * src, uint32_t len)
{
    uint32_t first = qsize - head;
    if (first > len) first = len;
    uint32_t second = len - first;
    volatile uint8_t * dst1 = (volatile uint8_t *)(uintptr_t)(base + (uint64_t)head);
    for (uint32_t i = 0u; i < first; i++) dst1[i] = src[i];
    el2_dcache_clean_range(base + (uint64_t)head, (uint64_t)first);
    if (second > 0u) {
        volatile uint8_t * dst2 = (volatile uint8_t *)(uintptr_t)base;
        for (uint32_t i = 0u; i < second; i++) dst2[i] = src[first + i];
        el2_dcache_clean_range(base, (uint64_t)second);
    }
}

static void modem_udl_ring_copy_out(uint64_t base, uint32_t qsize, uint32_t tail,
                                    uint8_t * dst, uint32_t len)
{
    uint32_t first = qsize - tail;
    if (first > len) first = len;
    uint32_t second = len - first;
    el2_dcache_civac_range(base + (uint64_t)tail, (uint64_t)first);
    const volatile uint8_t * src1 = (const volatile uint8_t *)(uintptr_t)(base + (uint64_t)tail);
    for (uint32_t i = 0u; i < first; i++) dst[i] = src1[i];
    if (second > 0u) {
        el2_dcache_civac_range(base, (uint64_t)second);
        const volatile uint8_t * src2 = (const volatile uint8_t *)(uintptr_t)base;
        for (uint32_t i = 0u; i < second; i++) dst[first + i] = src2[i];
    }
}

/* Transmit one EXYNOS_CH_ID_BOOT frame via SHMEM_IPC RAW_TXQ (payload already at g_modem_udl_frame[12] or copied). */
static uint32_t modem_udl_tx_frame(const uint8_t * payload, uint32_t pay_len, uint32_t timeout_ms) {
    if (pay_len > (sizeof(g_modem_udl_frame) - 24u)) return 0u;
    uint16_t fseq  = ++g_modem_udl_frame_seq;
    uint8_t  cseq  = ++g_modem_udl_ch_seq;
    uint32_t flen  = 12u + pay_len;
    uint32_t pad   = silo_modem_udl_pad8(flen);
    uint32_t total = flen + pad;

    u16_write_le(&g_modem_udl_frame[0], 0xABCDu);
    u16_write_le(&g_modem_udl_frame[2], fseq);
    u16_write_le(&g_modem_udl_frame[4], 0xC000u);
    u16_write_le(&g_modem_udl_frame[6], (uint16_t)flen);
    g_modem_udl_frame[8]  = 241u; /* EXYNOS_CH_ID_BOOT */
    g_modem_udl_frame[9]  = cseq;
    g_modem_udl_frame[10] = 0u;
    g_modem_udl_frame[11] = 0u;
    if (payload != &g_modem_udl_frame[12]) {
        for (uint32_t i = 0u; i < pay_len; i++) g_modem_udl_frame[12u + i] = payload[i];
    }
    for (uint32_t i = 0u; i < pad; i++) g_modem_udl_frame[flen + i] = 0u;

    uint64_t ticks = (modem_cntfrq_hz() / 1000ULL) * (uint64_t)(timeout_ms ? timeout_ms : 3000u);
    uint64_t t0    = modem_cntpct_now();
    uint32_t tx_h = 0u, tx_t = 0u, rx_h = 0u, rx_t = 0u;
    while (1) {
        modem_udl_read_ht(&tx_h, &tx_t, &rx_h, &rx_t);
        if (silo_modem_udl_circ_space(MODEM_RAW_TXQ_SIZE, tx_h, tx_t) >= total) break;
        if ((modem_cntpct_now() - t0) >= ticks) return 0u;
        __asm__ __volatile__("yield");
    }

    modem_udl_ring_copy_in(MODEM_RAW_TXQ_BUFF, MODEM_RAW_TXQ_SIZE, tx_h, g_modem_udl_frame, total);
    __asm__ __volatile__("dsb sy" ::: "memory");
    uint32_t new_head = silo_modem_udl_circ_advance(MODEM_RAW_TXQ_SIZE, tx_h, total);
    *(volatile uint32_t *)(uintptr_t)MODEM_RAW_TXQ_HEAD = new_head;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
    return 1u;
}

/* Receive one 4-byte LE STD_UDL response inside an EXYNOS_CH_ID_BOOT frame from RAW_RXQ.
 * Returns 1 on valid frame, 0 on timeout, 2 on malformed header (`out_resp` holds raw header word). */
static uint32_t modem_udl_rx_u32(uint32_t * out_resp, uint32_t timeout_ms) {
    uint64_t ticks = (modem_cntfrq_hz() / 1000ULL) * (uint64_t)(timeout_ms ? timeout_ms : 3000u);
    uint64_t t0    = modem_cntpct_now();
    uint32_t tx_h = 0u, tx_t = 0u, rx_h = 0u, rx_t = 0u;
    uint32_t usage = 0u;
    while (1) {
        modem_udl_read_ht(&tx_h, &tx_t, &rx_h, &rx_t);
        usage = silo_modem_udl_circ_usage(MODEM_RAW_RXQ_SIZE, rx_h, rx_t);
        if (usage >= 16u) break;
        if ((modem_cntpct_now() - t0) >= ticks) {
            *out_resp = 0xFFFFFFFFu;
            return 0u;
        }
        __asm__ __volatile__("yield");
    }

    uint8_t hdr[16];
    modem_udl_ring_copy_out(MODEM_RAW_RXQ_BUFF, MODEM_RAW_RXQ_SIZE, rx_t, hdr, 16u);
    uint16_t sync = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
    uint16_t flen = (uint16_t)hdr[6] | ((uint16_t)hdr[7] << 8);
    if (sync != 0xABCDu || flen < 16u || flen > 0x1000u) {
        *out_resp = le32_read(&hdr[0]);
        return 2u;
    }
    uint32_t pad   = silo_modem_udl_pad8((uint32_t)flen);
    uint32_t total = (uint32_t)flen + pad;
    while (usage < total) {
        if ((modem_cntpct_now() - t0) >= ticks) {
            *out_resp = 0xFFFFFFFEu;
            return 0u;
        }
        __asm__ __volatile__("yield");
        modem_udl_read_ht(&tx_h, &tx_t, &rx_h, &rx_t);
        usage = silo_modem_udl_circ_usage(MODEM_RAW_RXQ_SIZE, rx_h, rx_t);
    }

    *out_resp = le32_read(&hdr[12]);
    uint32_t new_tail = silo_modem_udl_circ_advance(MODEM_RAW_RXQ_SIZE, rx_t, total);
    *(volatile uint32_t *)(uintptr_t)MODEM_RAW_RXQ_TAIL = new_tail;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
    return 1u;
}

static uint32_t modem_udl_send_ctrl_step(uint32_t op_kind, uint32_t stage_id, uint32_t is_boot,
                                         uint32_t has_arg, uint32_t arg_u32, uint32_t timeout_ms,
                                         uint32_t * out_req, uint32_t * out_exp, uint32_t * out_rx)
{
    uint64_t pair = silo_modem_udl_cmd_pair(op_kind, stage_id, is_boot);
    uint32_t req  = (uint32_t)(pair & 0xFFFFFFFFULL);
    uint32_t exp  = (uint32_t)(pair >> 32);
    *out_req = req;
    *out_exp = exp;
    *out_rx  = 0xFFFFFFFFu;
    u32_write_le(&g_modem_udl_frame[12], req);
    uint32_t plen = 4u;
    if (has_arg) {
        u32_write_le(&g_modem_udl_frame[16], arg_u32);
        plen = 8u;
    }
    if (!modem_udl_tx_frame(&g_modem_udl_frame[12], plen, timeout_ms)) return 4u; /* TXQ full timeout */
    uint32_t rr = modem_udl_rx_u32(out_rx, timeout_ms);
    if (rr == 0u) return 1u; /* RX timeout */
    if (rr != 1u || *out_rx != exp) return 2u; /* Bad response */
    return 0u;
}

static uint32_t modem_udl_lookup_toc(uint32_t stage_id, uint32_t * out_boff,
                                     uint32_t * out_size, uint32_t * out_crc)
{
    uint32_t toc_idx = (stage_id == 1u) ? 0u : ((stage_id == 0u) ? 1u : stage_id);
    if (toc_idx < g_modem_toc_count && toc_idx < 16u) {
        *out_boff = g_modem_toc_entries[toc_idx].b_off;
        *out_size = g_modem_toc_entries[toc_idx].size;
        *out_crc  = g_modem_toc_entries[toc_idx].crc;
        return 1u;
    }
    if (!g_hw.is_qemu_virt && g_modem_ext4.valid && g_modem_bin_ino != 0u && toc_idx < 16u) {
        uint8_t ent[32];
        if (ext4_read_file_bytes(&g_modem_ext4, (uint64_t)(uintptr_t)g_ufs_dma_buf,
                                 g_modem_bin_ino, toc_idx * 32u, ent, 32u) == 32u)
        {
            *out_boff = le32_read(&ent[12]);
            *out_size = le32_read(&ent[20]);
            *out_crc  = le32_read(&ent[24]);
            return 1u;
        }
    }
    return 0u;
}

static void modem_udl_run_stage(uint32_t stage_id, uint32_t flags, uint32_t src_kind, uint32_t timeout_ms) {
    g_guard_subsys = 3u; /* MODEM */
    g_guard_op     = 14u;
    if (timeout_ms == 0u) timeout_ms = 3000u;

    uint32_t status = 0u, chunks = 0u, bytes = 0u;
    uint32_t last_req = 0u, last_exp = 0u, last_rx = 0u;
    uint32_t tx_h = 0u, tx_t = 0u, rx_h = 0u, rx_t = 0u;
    uint64_t frq  = modem_cntfrq_hz();
    uint64_t t0   = modem_cntpct_now();

    if (g_hw.is_qemu_virt) {
        uint32_t op = (flags & 0x08u) ? 3u : ((flags & 0x04u) ? 2u : ((flags & 0x02u) ? 1u : 0u));
        uint64_t p  = silo_modem_udl_cmd_pair(op, stage_id, (flags >> 4) & 1u);
        last_req = (uint32_t)(p & 0xFFFFFFFFULL);
        last_exp = (uint32_t)(p >> 32);
        last_rx  = last_exp;
        chunks   = (flags & 0x02u) ? 1u : 0u;
        bytes    = (flags & 0x02u) ? 1040u : 0u;
    } else {
        uint32_t boff = 0u, total_sz = 0u, crc = 0u;
        if ((flags & 0x06u) != 0u) {
            if (src_kind > 1u || !modem_udl_lookup_toc(stage_id, &boff, &total_sz, &crc)) {
                status = 1u;
                goto done;
            }
            if ((flags & 0x02u) && total_sz == 0u) {
                status = 1u;
                goto done;
            }
        }

        if (flags & 0x01u) { /* START */
            uint32_t r = modem_udl_send_ctrl_step(0u, stage_id, 0u, 0u, 0u, timeout_ms,
                                                  &last_req, &last_exp, &last_rx);
            if (r == 4u) { status = 4u; goto done; }
            if (r == 1u) { status = 2u; goto done; }
            if (r != 0u) { status = 3u; goto done; }
        }

        if (flags & 0x02u) { /* SEND_BIN */
            uint64_t cpair = silo_modem_udl_cmd_pair(1u, stage_id, 0u);
            uint32_t creq  = (uint32_t)(cpair & 0xFFFFFFFFULL);
            uint32_t cexp  = (uint32_t)(cpair >> 32);
            uint32_t mss   = (flags & 0x20u) ? 0x7D00u : 0xC000u;
            uint64_t ufs_dma = (uint64_t)(uintptr_t)g_ufs_dma_buf;

            uint32_t off = 0u;
            while (off < total_sz) {
                uint32_t chunk = total_sz - off;
                if (chunk > mss) chunk = mss;
                last_req = creq;
                last_exp = cexp;
                last_rx  = 0xFFFFFFFFu;

                u16_write_le(&g_modem_udl_frame[12], (uint16_t)creq);
                u16_write_le(&g_modem_udl_frame[14], (uint16_t)(chunk + 8u));
                u32_write_le(&g_modem_udl_frame[16], total_sz);
                u32_write_le(&g_modem_udl_frame[20], off);

                if (src_kind == 0u) {
                    if (!g_modem_ext4.valid || g_modem_bin_ino == 0u ||
                        ext4_read_file_bytes(&g_modem_ext4, ufs_dma, g_modem_bin_ino,
                                             boff + off, &g_modem_udl_frame[24], chunk) != chunk)
                    {
                        status = 12u;
                        goto done;
                    }
                } else {
                    memset(&g_modem_udl_frame[24], 0, chunk);
                }

                if (!modem_udl_tx_frame(&g_modem_udl_frame[12], 12u + chunk, timeout_ms)) {
                    status = 4u;
                    goto done;
                }
                uint32_t rr = modem_udl_rx_u32(&last_rx, timeout_ms);
                if (rr == 0u) { status = 5u; goto done; }
                if (rr != 1u || last_rx != cexp) { status = 6u; goto done; }
                chunks++;
                bytes += chunk;
                off   += chunk;
            }
        }

        if (flags & 0x04u) { /* SEND_CRC */
            uint32_t crc_tmo = (timeout_ms < 8000u) ? 8000u : timeout_ms;
            uint32_t r = modem_udl_send_ctrl_step(2u, stage_id, 0u, 1u, crc, crc_tmo,
                                                  &last_req, &last_exp, &last_rx);
            if (r == 4u) { status = 4u; goto done; }
            if (r == 1u) { status = 7u; goto done; }
            if (r != 0u) { status = 8u; goto done; }
        }

        if (flags & 0x08u) { /* DONE */
            uint32_t is_boot = (flags >> 4) & 1u;
            uint32_t r = modem_udl_send_ctrl_step(3u, stage_id, is_boot, 0u, 0u, timeout_ms,
                                                  &last_req, &last_exp, &last_rx);
            if (r == 4u) { status = 4u; goto done; }
            if (r == 1u) { status = 9u; goto done; }
            if (r != 0u) { status = 10u; goto done; }
        }
    }

done:
    if (!g_hw.is_qemu_virt) modem_udl_read_ht(&tx_h, &tx_t, &rx_h, &rx_t);
    uint64_t elapsed_ms = ((modem_cntpct_now() - t0) * 1000ULL) / frq;
    uint32_t reply[12] = {
        status, stage_id, chunks, bytes, last_req, last_exp, last_rx,
        (uint32_t)elapsed_ms, tx_h, tx_t, rx_h, rx_t
    };
    for (uint32_t i = 0u; i < 12u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], reply[i]);
}

static void modem_smd1_handle_complete(uint32_t flen, uint32_t * s2mpu_mode_out, uint64_t * modem_word_out) {
    uint64_t vr = silo_modem_ctl_validate_smd1(flen);
    if (!(vr >> 63)) return;
    uint32_t cmd  = (uint32_t)((vr >> 32) & 0xFFu);
    uint32_t seq  = (uint32_t)((vr >> 16) & 0xFFu);
    uint32_t plen = (uint32_t)(vr & 0xFFFFu);
    uint32_t arg0 = (plen >= 4u) ? silo_modem_smd1_rx_arg0(flen) : 0u;
    uint64_t tx_len = 0ULL;

    if (cmd == 1u) { /* MD_CMD_INFO */
        g_modem_sim_word = silo_modem_probe_sim_det();
        modem_refresh_msi_dram();
        uint64_t bar2_word = (((g_modem_bar_word >> 48) & 0xFFu) != 0u)
            ? ((((g_modem_bar_word >> 48) & 0xFFULL) << 56) | 0x40400000ULL)
            : g_modem_bootrom_word;
        uint64_t boot_err_word = ((uint64_t)g_modem_msi_err_rep << 32) | (uint64_t)g_modem_msi_boot_st;
        tx_len = silo_modem_smd1_build_info_ack(
            seq, g_modem_sim_word, g_modem_pcie_word, g_modem_bar_word,
            bar2_word, boot_err_word, g_modem_s2mpu_word, g_modem_toc_summary);
    } else if (cmd == 2u) { /* MD_CMD_BAR0_RD */
        uint32_t val = silo_modem_read_bar0(arg0);
        tx_len = silo_modem_smd1_build_ack8(0x82u, seq, arg0, val);
    } else if (cmd == 3u) { /* MD_CMD_TOC_INFO */
        uint32_t n = (g_modem_toc_count <= 16u) ? g_modem_toc_count : 16u;
        (void)silo_modem_smd1_toc_ack_begin(n, g_modem_toc_valid ? 1u : 0u);
        for (uint32_t i = 0u; i < n; i++) {
            const ModemTocEntryCache * e = &g_modem_toc_entries[i];
            (void)silo_modem_smd1_toc_ack_push(i, e->tag, e->b_off, e->m_off, e->size, e->crc);
        }
        tx_len = silo_modem_smd1_toc_ack_finish(seq, n);
    } else if (cmd == 4u) { /* MD_CMD_POWER_OFF */
        g_modem_udl_frame_seq = 0u;
        g_modem_udl_ch_seq    = 0u;
        (void)silo_modem_power_off_s5400();
        uint64_t lk = silo_modem_s2mpu_cage(MODEM_DMA_BASE, 0x00200000ULL, 0u);
        g_modem_s2mpu_word   = lk;
        g_modem_pcie_word    = silo_modem_probe_safe();
        g_modem_bar_word     = 0ULL;
        g_modem_shmem_word   = 0ULL;
        g_modem_bootrom_word = 0ULL;
        if (s2mpu_mode_out) *s2mpu_mode_out = 0u;
        if (modem_word_out) *modem_word_out = g_modem_pcie_word;
        tx_len = silo_modem_smd1_build_ack8(0x84u, seq, 0u, (uint32_t)((lk >> 32) & 0xFFFFFFFFu));
    } else if (cmd == 5u) { /* MD_CMD_BOOT_STAGE1: stage TOC[1] BOOT (first 0xB400 if PSP TOC!) then handoff */
        uint32_t boff = 0x410u, bsize = 0x21C00u;
        for (uint32_t i = 0u; i < g_modem_toc_count; i++) {
            if (g_modem_toc_entries[i].tag == 1u || (i == 1u && g_modem_toc_entries[i].size > 0u)) {
                boff  = g_modem_toc_entries[i].b_off;
                bsize = g_modem_toc_entries[i].size;
                break;
            }
        }
        if (plen >= 8u) {
            uint32_t req_off = le32_read(&g_net_rx_buf[8]);
            uint32_t req_sz  = le32_read(&g_net_rx_buf[12]);
            if (req_sz >= 4u && req_sz <= 0x40000u) {
                boff  = req_off;
                bsize = req_sz;
            }
        } else if (modem_toc_has_psp() && bsize > 0xB400u) {
            bsize = 0xB400u; /* Verbatim cbd fn_11960 Stage-1 BL1 slice (46,080 B) */
        }
        uint64_t st1 = modem_exec_staged_handoff(1u, boff, bsize, bsize, silo_modem_pcie0_boot_stage1);
        tx_len = silo_modem_smd1_build_ack8(0x85u, seq, (uint32_t)(st1 & 0xFFFFFFFFULL),
                                            (uint32_t)(st1 >> 32));
    } else if (cmd == 10u) { /* MD_CMD_BOOT_STAGE2: stage Stage-2a Bootloader (TOC[1]+0xB400) -> 0xFFFF -> relink */
        uint32_t boot_off = 0x410u, boot_sz = 0x21C00u;
        for (uint32_t i = 0u; i < g_modem_toc_count; i++) {
            if (g_modem_toc_entries[i].tag == 1u || (i == 1u && g_modem_toc_entries[i].size > 0u)) {
                boot_off = g_modem_toc_entries[i].b_off;
                boot_sz  = g_modem_toc_entries[i].size;
                break;
            }
        }
        uint32_t boff = boot_off, bsize = boot_sz;
        if (modem_toc_has_psp() && boot_sz > 0xB400u) {
            boff  = boot_off + 0xB400u; /* Verbatim cbd fn_106b0 Stage-2a Bootloader (0xB810) */
            bsize = boot_sz - 0xB400u;  /* 0x16800 (92,160 B) */
        }
        if (plen >= 8u) {
            boff  = le32_read(&g_net_rx_buf[8]);
            bsize = le32_read(&g_net_rx_buf[12]);
        }
        uint32_t fn_size_arg = bsize | 0x80000000u; /* Default DOORBELL_INT_MASK(0) = 0x00010000 */
        if (plen >= 12u) {
            uint32_t db_flags = le32_read(&g_net_rx_buf[16]);
            if ((db_flags & 1u) == 0u) fn_size_arg = bsize;
        }
        uint64_t st2 = modem_exec_staged_handoff(2u, boff, bsize, fn_size_arg, silo_modem_pcie0_boot_stage2_psp);
        if ((st2 >> 48) != 0x54FAULL) {
            if ((st2 >> 48) == 0x5420ULL) {
                g_modem_bar_word = silo_modem_pcie0_enum_bars();
            }
            g_modem_bootrom_word = silo_modem_probe_bootrom();
            g_modem_sim_word     = silo_modem_probe_sim_det();
            if (!g_hw.is_qemu_virt) {
                uint32_t s2flt = el2_hw_read32(0x12092000ULL);
                if (s2flt != 0u) {
                    uint32_t vid = 0u;
                    while (vid < 7u && ((s2flt >> vid) & 1u) == 0u) vid++;
                    uint64_t pa_res = silo_s2mpu_read_fault_pa(0x12090000ULL, (uint64_t)vid);
                    uint64_t if_res = silo_s2mpu_read_fault_info(0x12090000ULL, (uint64_t)vid);
                    uint32_t finfo1 = el2_hw_read32(0x12092014ULL + (uint64_t)vid * 0x20ULL);
                    uint64_t finfo  = if_res & 0xFFFFFFFFULL;
                    uint64_t finfo2 = (if_res >> 32) & 0xFFFFFFFFULL;
                    uint64_t pa64   = pa_res & 0x7FFFFFFFFFFFFFFFULL;
                    silo_fault_record(3u, 8u /* S2MPU */, 2u,
                                      (finfo << 32) | (uint64_t)s2flt,
                                      finfo2, pa64, (uint64_t)finfo1, (uint64_t)vid, st2);
                }
            }
        }
        tx_len = silo_modem_smd1_build_ack8(0x8Au, seq, (uint32_t)(st2 & 0xFFFFFFFFULL),
                                            (uint32_t)(st2 >> 32));
    } else if (cmd == 11u) { /* MD_CMD_MSI_DUMP: 128B (32 x u32 LE) msi_reg_type + staged[0..7] + GPIOs/BAR0 */
        uint32_t words[32];
        memset(words, 0, sizeof(words));
        if (!g_hw.is_qemu_virt) {
            el2_dcache_civac_range(MODEM_DMA_BASE, 4096ULL);
            const volatile uint32_t * msi = (const volatile uint32_t *)(uintptr_t)MODEM_DMA_BASE;
            for (uint32_t i = 0u; i < 20u; i++) words[i] = msi[i];
            el2_dcache_civac_range(0x84280000ULL, 64ULL);
            const volatile uint32_t * stg = (const volatile uint32_t *)(uintptr_t)0x84280000ULL;
            for (uint32_t i = 0u; i < 8u; i++) words[20u + i] = stg[i];
            words[28] = el2_hw_read32(0x154E0004ULL);
            words[29] = el2_hw_read32(0x10840224ULL);
            words[30] = silo_modem_read_bar0(0x9200u);
            words[31] = silo_modem_read_bar0(0x9204u);
        }
        g_net_tx_buf[0] = 0x4Du; g_net_tx_buf[1] = 0x44u;
        g_net_tx_buf[2] = 0x8Bu; g_net_tx_buf[3] = (uint8_t)(seq & 0xFFu);
        g_net_tx_buf[4] = 128u;  g_net_tx_buf[5] = 0u;
        for (uint32_t i = 0u; i < 32u; i++) {
            uint32_t v = words[i];
            g_net_tx_buf[8u + i * 4u + 0u] = (uint8_t)(v & 0xFFu);
            g_net_tx_buf[8u + i * 4u + 1u] = (uint8_t)((v >> 8) & 0xFFu);
            g_net_tx_buf[8u + i * 4u + 2u] = (uint8_t)((v >> 16) & 0xFFu);
            g_net_tx_buf[8u + i * 4u + 3u] = (uint8_t)((v >> 24) & 0xFFu);
        }
        tx_len = modem_smd1_build_raw_ack(0x8Bu, seq, 128u);
    } else if (cmd == 12u) { /* MD_CMD_MODEM_PEEK: read-only up to 256B from modem.bin/staged/cbd or meta */
        uint32_t raw0    = le32_read(&g_net_rx_buf[8]);
        uint32_t req_len = le32_read(&g_net_rx_buf[12]);
        uint32_t target  = raw0 >> 28;
        uint32_t off     = raw0 & 0x0FFFFFFFu;
        if (req_len > 256u) req_len = 256u;
        uint8_t peek_buf[256];
        memset(peek_buf, 0, sizeof(peek_buf));
        uint32_t actual_len = 0u;
        uint64_t ufs_dma = (uint64_t)(uintptr_t)g_ufs_dma_buf;

        if (target == 0u) {
            if (!g_hw.is_qemu_virt && g_modem_ext4.valid && g_modem_bin_ino != 0u && req_len > 0u) {
                actual_len = ext4_read_file_bytes(&g_modem_ext4, ufs_dma, g_modem_bin_ino, off, peek_buf, req_len);
            }
        } else if (target == 1u) {
            if (!g_hw.is_qemu_virt && req_len > 0u && off <= 0x180000u && req_len <= (0x180000u - off)) {
                uint64_t addr  = 0x84280000ULL + (uint64_t)off;
                uint64_t cbase = addr & ~63ULL;
                uint64_t csz   = ((addr - cbase) + (uint64_t)req_len + 63ULL) & ~63ULL;
                el2_dcache_civac_range(cbase, csz);
                const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)addr;
                for (uint32_t i = 0u; i < req_len; i++) peek_buf[i] = src[i];
                actual_len = req_len;
            }
        } else if (target == 2u) {
            if (!g_hw.is_qemu_virt && req_len > 0u) {
                ensure_vendor_cbd_ino(ufs_dma);
                if (g_vendor_ext4.valid && g_vendor_cbd_ino != 0u) {
                    actual_len = ext4_read_file_bytes(&g_vendor_ext4, ufs_dma, g_vendor_cbd_ino, off, peek_buf, req_len);
                }
            }
        } else if (target == 3u) {
            uint32_t meta[8];
            memset(meta, 0, sizeof(meta));
            if (!g_hw.is_qemu_virt) {
                ensure_vendor_cbd_ino(ufs_dma);
                uint32_t m_fsz = 0u, m_dn = 0u, c_fsz = 0u, c_dn = 0u;
                if (g_modem_ext4.valid && g_modem_bin_ino != 0u) {
                    ext4_query_inode_meta(&g_modem_ext4, ufs_dma, g_modem_bin_ino, &m_fsz, &m_dn);
                }
                if (g_vendor_ext4.valid && g_vendor_cbd_ino != 0u) {
                    ext4_query_inode_meta(&g_vendor_ext4, ufs_dma, g_vendor_cbd_ino, &c_fsz, &c_dn);
                    g_vendor_cbd_size = c_fsz;
                }
                meta[0] = g_modem_bin_ino;
                meta[1] = m_fsz;
                meta[2] = m_dn;
                meta[3] = g_vendor_cbd_ino;
                meta[4] = g_vendor_cbd_size;
                meta[5] = c_dn;
                meta[6] = g_vendor_ext4.valid;
                meta[7] = g_modem_ext4.valid;
            }
            for (uint32_t i = 0u; i < 8u; i++) {
                uint32_t v = meta[i];
                peek_buf[i * 4u + 0u] = (uint8_t)(v & 0xFFu);
                peek_buf[i * 4u + 1u] = (uint8_t)((v >> 8) & 0xFFu);
                peek_buf[i * 4u + 2u] = (uint8_t)((v >> 16) & 0xFFu);
                peek_buf[i * 4u + 3u] = (uint8_t)((v >> 24) & 0xFFu);
            }
            actual_len = 32u;
        }
        for (uint32_t i = 0u; i < actual_len; i++) g_net_tx_buf[8u + i] = peek_buf[i];
        tx_len = modem_smd1_build_raw_ack(0x8Cu, seq, actual_len);
    } else if (cmd == 13u) { /* MD_CMD_IPC_DUMP: 192B (48 x u32 LE) SHMEM_IPC[0x00..0x7C] & [0x800..0x83C] */
        uint32_t words[48];
        memset(words, 0, sizeof(words));
        if (!g_hw.is_qemu_virt) {
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
            const volatile uint32_t * ipc = (const volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
            for (uint32_t i = 0u; i < 32u; i++) words[i] = ipc[i];
            for (uint32_t i = 0u; i < 16u; i++) words[32u + i] = ipc[(0x0800u / 4u) + i];
        }
        for (uint32_t i = 0u; i < 48u; i++) {
            uint32_t v = words[i];
            g_net_tx_buf[8u + i * 4u + 0u] = (uint8_t)(v & 0xFFu);
            g_net_tx_buf[8u + i * 4u + 1u] = (uint8_t)((v >> 8) & 0xFFu);
            g_net_tx_buf[8u + i * 4u + 2u] = (uint8_t)((v >> 16) & 0xFFu);
            g_net_tx_buf[8u + i * 4u + 3u] = (uint8_t)((v >> 24) & 0xFFu);
        }
        tx_len = modem_smd1_build_raw_ack(0x8Du, seq, 192u);
    } else if (cmd == 14u) { /* MD_CMD_UDL_STAGE: <IIII stage_id, flags, src_kind, timeout_ms -> 48B ACK 0x8E */
        uint32_t stage_id   = le32_read(&g_net_rx_buf[8]);
        uint32_t flags      = le32_read(&g_net_rx_buf[12]);
        uint32_t src_kind   = le32_read(&g_net_rx_buf[16]);
        uint32_t timeout_ms = le32_read(&g_net_rx_buf[20]);
        modem_udl_run_stage(stage_id, flags, src_kind, timeout_ms);
        tx_len = modem_smd1_build_raw_ack(0x8Eu, seq, 48u);
    } else if (cmd == 6u) { /* MD_CMD_SIM_STATUS */
        g_modem_sim_word = silo_modem_probe_sim_det();
        (void)silo_modem_sit_build_call_ctrl(3u, seq, 0u);
        tx_len = silo_modem_smd1_build_ack8(0x86u, seq, (uint32_t)(g_modem_sim_word & 0xFFFFFFFFULL),
                                            (uint32_t)(g_modem_sim_word >> 32));
    } else if (cmd == 7u) { /* MD_CMD_DIAL: payload = ASCII digits at rx[8..8+plen-1] */
        uint32_t nlen = (plen <= 32u) ? plen : 32u;
        uint8_t num[32];
        for (uint32_t i = 0u; i < nlen; i++) num[i] = g_net_rx_buf[8u + i];
        for (uint32_t i = 0u; i < nlen; i++) g_net_rx_buf[i] = num[i];
        uint64_t r = silo_modem_sit_build_dial(seq, nlen);
        tx_len = silo_modem_smd1_build_ack8(0x87u, seq, (uint32_t)(r & 0xFFFFu), (r >> 63) ? 0u : 1u);
    } else if (cmd == 8u) { /* MD_CMD_CALL_CTRL: <II cmd_tag, call_id at rx[8..15] */
        uint32_t ctag = (plen >= 4u) ? le32_read(&g_net_rx_buf[8]) : 0u;
        uint32_t cid  = (plen >= 8u) ? le32_read(&g_net_rx_buf[12]) : 1u;
        uint64_t r = silo_modem_sit_build_call_ctrl(ctag, seq, cid);
        tx_len = silo_modem_smd1_build_ack8(0x88u, seq, (uint32_t)(r & 0xFFFFu), (r >> 63) ? 0u : 1u);
    } else if (cmd == 9u) { /* MD_CMD_SEND_SMS: <BB nlen, tlen + nb + tb at rx[8..] */
        uint32_t nlen = (plen >= 2u) ? g_net_rx_buf[8] : 0u;
        uint32_t tlen = (plen >= 2u) ? g_net_rx_buf[9] : 0u;
        if (nlen > 20u) nlen = 20u;
        if (tlen > 160u) tlen = 160u;
        uint8_t nb[20], tb[160];
        if (2u + nlen + tlen <= plen) {
            for (uint32_t i = 0u; i < nlen; i++) nb[i] = g_net_rx_buf[10u + i];
            for (uint32_t i = 0u; i < tlen; i++) tb[i] = g_net_rx_buf[10u + nlen + i];
            for (uint32_t i = 0u; i < nlen; i++) g_net_rx_buf[i] = nb[i];
            for (uint32_t i = 0u; i < tlen; i++) g_net_rx_buf[32u + i] = tb[i];
            uint64_t r = silo_modem_sit_build_sms_submit(seq, nlen, tlen);
            uint32_t tpdu = (uint32_t)((r >> 16) & 0xFFFFu);
            uint32_t sitl = (uint32_t)(r & 0xFFFFu);
            tx_len = silo_modem_smd1_build_ack8(0x89u, seq, tpdu | (sitl << 16), (r >> 63) ? 0u : 1u);
        } else {
            tx_len = silo_modem_smd1_build_ack8(0x89u, seq, 0u, 1u);
        }
    }

    if (tx_len > 0ULL && tx_len <= 512ULL) {
        for (uint32_t i = 0u; i < (uint32_t)tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    }
}

/* ============================================================================
 * GOAL Track 3, 4 & 5: Encrypted Secret Store (SVL1), Wi-Fi 7 SIP/RTP Phone,
 *                      Beeper Free-Text QWERTY + UDP/5110 & Camera Ops State
 * ============================================================================ */
static uint8_t  g_secret_slots[8][92];
static uint8_t  g_secret_occ_mask   = 0u;
static uint64_t g_secret_pin_packed = 0ULL;
static uint64_t g_secret_pin_len    = 0ULL;
static uint32_t g_secret_unlocked   = 0u;
static uint32_t g_secret_fp32       = 0u;
static uint64_t g_secret_nonce_ctr  = 0x53494C4F00000001ULL;
static uint32_t g_svl_rx_pos        = 0u;
static uint32_t g_svl_rx_need       = 0u;

static void silo_zero_volatile(volatile uint8_t * p, uint32_t n) {
    for (uint32_t i = 0u; i < n; i++) p[i] = 0u;
}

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
        uint64_t pp = (uint64_t)le32_read(&g_net_rx_buf[8]) | ((uint64_t)le32_read(&g_net_rx_buf[12]) << 32);
        uint32_t pl = le32_read(&g_net_rx_buf[16]);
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
    } else if (cmd == 3u) { /* VL_CMD_LOCK */
        g_secret_pin_packed = 0ULL;
        g_secret_pin_len    = 0ULL;
        g_secret_unlocked   = 0u;
        g_secret_fp32       = 0u;
        silo_zero_volatile(g_net_rx_buf, 512u);
        (void)silo_secret_zeroize_buf(0u, 512u);
        tx_n = silo_secret_svl1_build_ack8(0x83u, seq, 1u, (uint32_t)total_secret_wipes);
    } else if (cmd == 4u) { /* VL_CMD_PUT: [slot, ptLen, label(16), pt(ptLen)] at rx[8..] */
        uint32_t slot = g_net_rx_buf[8], ptlen = g_net_rx_buf[9];
        if (g_secret_unlocked && slot < 8u && ptlen <= 48u) {
            uint8_t tmp[64];
            for (uint32_t i = 0u; i < 16u + ptlen; i++) tmp[i] = g_net_rx_buf[10u + i];
            for (uint32_t i = 0u; i < 16u + ptlen; i++) g_net_rx_buf[i] = tmp[i];
            uint64_t cnt = 0ULL;
            __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
            uint64_t nonce = (g_secret_nonce_ctr++) ^ (cnt << 16);
            uint64_t sr = silo_secret_seal_slot(g_secret_pin_packed, g_secret_pin_len,
                                                slot, ptlen, nonce);
            silo_zero_volatile(tmp, sizeof(tmp));
            silo_zero_volatile(g_net_rx_buf, 64u);
            if (sr >> 63) {
                for (uint32_t i = 0u; i < 92u; i++) g_secret_slots[slot][i] = g_net_tx_buf[i];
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
            for (uint32_t i = 0u; i < 92u; i++) g_net_rx_buf[i] = g_secret_slots[slot][i];
            uint64_t op = silo_secret_open_slot(g_secret_pin_packed, g_secret_pin_len, slot);
            if (op >> 63) {
                uint32_t ptlen = (uint32_t)(op & 0x3Fu);
                uint8_t dec[64];
                for (uint32_t i = 0u; i < 16u + ptlen; i++) dec[i] = g_net_tx_buf[i];
                g_net_tx_buf[8] = (uint8_t)slot;
                g_net_tx_buf[9] = (uint8_t)ptlen;
                for (uint32_t i = 0u; i < 16u + ptlen; i++) g_net_tx_buf[10u + i] = dec[i];
                silo_zero_volatile(dec, sizeof(dec));
                tx_n = silo_secret_svl1_finish_tx(0x85u, seq, 18u + ptlen);
            } else {
                g_net_tx_buf[8] = 0xFFu; g_net_tx_buf[9] = 3u;
                tx_n = silo_secret_svl1_finish_tx(0x85u, seq, 2u);
            }
        } else {
            g_net_tx_buf[8] = 0xFFu; g_net_tx_buf[9] = g_secret_unlocked ? 2u : 1u;
            tx_n = silo_secret_svl1_finish_tx(0x85u, seq, 2u);
        }
    } else if (cmd == 6u) { /* VL_CMD_DELETE */
        uint32_t slot = g_net_rx_buf[8];
        if (slot < 8u) {
            silo_zero_volatile(g_secret_slots[slot], 92u);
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
            g_net_tx_buf[off + 0u] = (uint8_t)s;
            g_net_tx_buf[off + 1u] = (g_secret_occ_mask & (1u << s)) ? g_secret_slots[s][3] : 0u;
            g_net_tx_buf[off + 2u] = 0u; g_net_tx_buf[off + 3u] = 0u;
            for (uint32_t c = 0u; c < 16u; c++) {
                g_net_tx_buf[off + 4u + c] = (g_secret_occ_mask & (1u << s)) ? g_secret_slots[s][12u + c] : 0u;
            }
        }
        tx_n = silo_secret_svl1_finish_tx(0x87u, seq, 164u);
    } else if (cmd == 8u) { /* VL_CMD_EXPORT */
        uint32_t slot = g_net_rx_buf[8];
        if (slot < 8u && (g_secret_occ_mask & (1u << slot))) {
            for (uint32_t i = 0u; i < 92u; i++) g_net_tx_buf[8u + i] = g_secret_slots[slot][i];
            tx_n = silo_secret_svl1_finish_tx(0x88u, seq, 92u);
        } else {
            for (uint32_t i = 0u; i < 4u; i++) g_net_tx_buf[8u + i] = 0u;
            tx_n = silo_secret_svl1_finish_tx(0x88u, seq, 4u);
        }
    } else if (cmd == 9u) { /* VL_CMD_IMPORT (92 B sealed record at rx[8..99]) */
        uint32_t magic = (uint32_t)g_net_rx_buf[8] | ((uint32_t)g_net_rx_buf[9] << 8);
        uint32_t slot  = g_net_rx_buf[10], flags = g_net_rx_buf[11];
        if (magic == 0x534Cu && slot < 8u && (flags & 0x80u) && (flags & 0x3Fu) <= 48u) {
            for (uint32_t i = 0u; i < 92u; i++) g_secret_slots[slot][i] = g_net_rx_buf[8u + i];
            g_secret_occ_mask |= (uint8_t)(1u << slot);
            tx_n = silo_secret_svl1_build_ack8(0x89u, seq, 1u, slot | (flags << 8));
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x89u, seq, 0u, 0u);
        }
    }
    if (tx_n > 0u && tx_n <= 512u) {
        for (uint32_t i = 0u; i < tx_n; i++) usb_ring_push((char)g_net_tx_buf[i]);
        if (cmd == 5u) (void)silo_secret_zeroize_buf(0u, tx_n);
    }
}

static void beeper_wifi_send_sbp1(const uint8_t * sbp, uint32_t sbp_len) {
    if (sbp_len < 8u || sbp_len > 64u) return;
    if (g_wifi_dhcp_ip == 0u || g_beeper_proxy_ip == 0u || !g_wifi_flow_created[0]) return;
    if ((g_wifi_gw_mac_hi | g_wifi_gw_mac_lo | g_beeper_proxy_mac_hi | g_beeper_proxy_mac_lo) == 0u) return;
    uint32_t dmhi = (g_beeper_proxy_mac_hi | g_beeper_proxy_mac_lo) ? g_beeper_proxy_mac_hi : g_wifi_gw_mac_hi;
    uint32_t dmlo = (g_beeper_proxy_mac_hi | g_beeper_proxy_mac_lo) ? g_beeper_proxy_mac_lo : g_wifi_gw_mac_lo;
    for (uint32_t i = 0u; i < sbp_len; i++) g_net_rx_buf[i] = sbp[i];
    uint64_t eth_len = silo_beeper_build_udp_sbp1(
        g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
        g_wifi_dhcp_ip, g_beeper_proxy_ip, 5110u, sbp_len);
    if (eth_len >= 50ULL && eth_len <= 512ULL) {
        (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)eth_len);
    }
}

static void beeper_wifi_direct_send_msg(uint32_t slot, const char * text, uint32_t len);

/* GOAL Track 5: Free-text QWERTY MSG_TEXT_REPLY (0x08) over USB-C, Wi-Fi 7 UDP/5110, AND Direct HTTP POST! */
static void beeper_send_composed_reply(uint32_t slot, const char * text, uint32_t len) {
    if (len == 0u) return;
    if (len > 48u) len = 48u;
    for (uint32_t i = 0u; i < len; i++) g_net_rx_buf[i] = (uint8_t)text[i];
    uint64_t sbp_len = silo_beeper_encode_text_reply(slot, len, g_beeper_tx_seq++);
    if (sbp_len > 0ULL && sbp_len <= 64ULL) {
        uint8_t sbp_copy[64];
        for (uint32_t i = 0u; i < (uint32_t)sbp_len; i++) {
            sbp_copy[i] = g_net_tx_buf[i];
            usb_ring_push((char)sbp_copy[i]);
        }
        beeper_wifi_send_sbp1(sbp_copy, (uint32_t)sbp_len);
    }
    beeper_wifi_direct_send_msg(slot, text, len);
}

static int beeper_try_rx_wifi_udp(const uint8_t * eth_frame, uint32_t eth_len, int * ui_need_redraw) {
    if (eth_len < 50u || eth_len > 512u) return 0;
    for (uint32_t i = 0u; i < eth_len; i++) g_net_rx_buf[i] = eth_frame[i];
    uint64_t r = silo_beeper_unwrap_udp_sbp1(eth_len);
    if ((r >> 63) == 0ULL) return 0;
    uint32_t sbp_len = (uint32_t)((r >> 32) & 0xFFFFu);
    g_beeper_proxy_ip = ((uint32_t)eth_frame[26] << 24) | ((uint32_t)eth_frame[27] << 16)
                      | ((uint32_t)eth_frame[28] << 8)  | (uint32_t)eth_frame[29];
    g_beeper_proxy_mac_hi = ((uint32_t)eth_frame[6] << 8) | (uint32_t)eth_frame[7];
    g_beeper_proxy_mac_lo = ((uint32_t)eth_frame[8] << 24) | ((uint32_t)eth_frame[9] << 16)
                          | ((uint32_t)eth_frame[10] << 8) | (uint32_t)eth_frame[11];
    uint8_t sbp_copy[64];
    if (sbp_len > 64u) sbp_len = 64u;
    for (uint32_t i = 0u; i < sbp_len; i++) sbp_copy[i] = g_net_tx_buf[i];
    g_beeper_rx_from_wifi = 1u;
    for (uint32_t i = 0u; i < sbp_len; i++) {
        (void)beeper_rx_feed_byte(sbp_copy[i], ui_need_redraw);
    }
    g_beeper_rx_from_wifi = 0u;
    return 1;
}

/* ============================================================================
 * Direct Zero-Proxy Wi-Fi 7 Beeper Client API v5.0.0 (SiloBeeperHttp + SiloWifiNet)
 * ============================================================================ */
static char     g_beeper_chat_ids[4][64];
static uint8_t  g_beeper_chat_id_len[4];
static uint32_t g_beeper_direct_ip     = 0u;
static uint32_t g_beeper_direct_port   = 0u;
static uint32_t g_beeper_direct_mac_hi = 0u;
static uint32_t g_beeper_direct_mac_lo = 0u;
static uint32_t g_beeper_tcp_ephemeral = 0u;

static uint32_t secret_read_slot_plain(uint32_t slot, uint8_t * out_buf, uint32_t out_cap) {
    if (!g_secret_unlocked || slot >= 8u || !(g_secret_occ_mask & (1u << slot))) return 0u;
    for (uint32_t i = 0u; i < 92u; i++) g_net_rx_buf[i] = g_secret_slots[slot][i];
    uint64_t op = silo_secret_open_slot(g_secret_pin_packed, g_secret_pin_len, slot);
    silo_zero_volatile(g_net_rx_buf, 96u);
    uint32_t ptlen = 0u;
    if (op >> 63) {
        ptlen = (uint32_t)(op & 0x3Fu);
        if (ptlen > out_cap) ptlen = out_cap;
        for (uint32_t i = 0u; i < ptlen; i++) out_buf[i] = g_net_tx_buf[16u + i];
    }
    (void)silo_secret_zeroize_buf(0u, 96u);
    return ptlen;
}

static int parse_ipv4_port_ascii(const uint8_t * s, uint32_t len, uint32_t * ip_out, uint32_t * port_out) {
    uint32_t oct[4] = { 0u, 0u, 0u, 0u };
    uint32_t oi = 0u, digits = 0u, port = 0u, in_port = 0u;
    for (uint32_t i = 0u; i < len; i++) {
        uint8_t c = s[i];
        if (!in_port) {
            if (c >= '0' && c <= '9') {
                oct[oi] = oct[oi] * 10u + (uint32_t)(c - '0');
                if (oct[oi] > 255u) return 0;
                digits++;
            } else if (c == '.' && digits > 0u && oi < 3u) {
                oi++; digits = 0u;
            } else if (c == ':' && digits > 0u && oi == 3u) {
                in_port = 1u; digits = 0u;
            } else {
                return 0;
            }
        } else {
            if (c >= '0' && c <= '9') {
                port = port * 10u + (uint32_t)(c - '0');
                if (port > 65535u) return 0;
                digits++;
            } else {
                return 0;
            }
        }
    }
    if (!in_port || digits == 0u || port == 0u) return 0;
    *ip_out   = (oct[0] << 24) | (oct[1] << 16) | (oct[2] << 8) | oct[3];
    *port_out = port;
    return 1;
}

static uint32_t beeper_url_encode_chat_id(const uint8_t * in, uint32_t in_len,
                                          uint8_t * out, uint32_t out_cap) {
    static const char hex[] = "0123456789ABCDEF";
    uint32_t o = 0u;
    for (uint32_t i = 0u; i < in_len && o < out_cap; i++) {
        uint8_t c = in[i];
        int ok = ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~');
        if (ok) {
            out[o++] = c;
        } else if (o + 3u <= out_cap) {
            out[o++] = '%';
            out[o++] = (uint8_t)hex[(c >> 4) & 0xFu];
            out[o++] = (uint8_t)hex[c & 0xFu];
        } else {
            break;
        }
    }
    return o;
}

static uint8_t beeper_map_network_badge(const uint8_t * s, uint32_t len) {
    if (len == 0u) return 6u;
    uint8_t c0 = (s[0] >= 'a' && s[0] <= 'z') ? (uint8_t)(s[0] - 32u) : s[0];
    if (c0 == 'I') return 1u; /* iMessage */
    if (c0 == 'W') return 2u; /* WhatsApp */
    if (c0 == 'S') {
        if (len >= 2u && (s[1] == 'i' || s[1] == 'I')) return 3u; /* Signal */
        if (len >= 2u && (s[1] == 'l' || s[1] == 'L')) return 5u; /* Slack */
        return 4u;                                                /* SMS */
    }
    if (c0 == 'R') return 4u; /* RCS */
    return 6u;                /* Beeper / Matrix */
}

static void wifi_maybe_reply_arp(const uint8_t * eth, uint32_t rlen) {
    if (rlen < 42u || rlen > 512u || eth[12] != 0x08u || eth[13] != 0x06u) return;
    for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = eth[i];
    uint64_t arq = silo_wifinet_parse_arp(rlen, g_wifi_dhcp_ip);
    if (((arq >> 60) & 0xFu) == 1u) {
        uint32_t phi = (uint32_t)((arq >> 32) & 0xFFFFULL);
        uint32_t plo = (uint32_t)(arq & 0xFFFFFFFFULL);
        uint32_t pip = ((uint32_t)eth[28] << 24) | ((uint32_t)eth[29] << 16)
                     | ((uint32_t)eth[30] << 8)  | (uint32_t)eth[31];
        if (silo_wifinet_build_arp_reply(g_wifi_my_mac_hi, g_wifi_my_mac_lo, phi, plo, g_wifi_dhcp_ip, pip) == 42ULL) {
            (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 42u);
        }
    }
}

static int wifi_resolve_lan_mac(uint32_t dst_ip, uint32_t * mhi_out, uint32_t * mlo_out) {
    if ((dst_ip & g_wifi_dhcp_mask) != (g_wifi_dhcp_ip & g_wifi_dhcp_mask)) {
        if ((g_wifi_gw_mac_hi | g_wifi_gw_mac_lo) == 0u) return 0;
        *mhi_out = g_wifi_gw_mac_hi; *mlo_out = g_wifi_gw_mac_lo;
        return 1;
    }
    if (dst_ip == g_beeper_direct_ip && (g_beeper_direct_mac_hi | g_beeper_direct_mac_lo) != 0u) {
        *mhi_out = g_beeper_direct_mac_hi; *mlo_out = g_beeper_direct_mac_lo;
        return 1;
    }
    uint8_t eth[128];
    for (int attempt = 0; attempt < 3; attempt++) {
        uint64_t alen = silo_wifinet_build_arp_req(g_wifi_my_mac_hi, g_wifi_my_mac_lo, g_wifi_dhcp_ip, dst_ip);
        if (alen == 42ULL) (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 42u);
        for (int w = 0; w < 80; w++) {
            (void)wifi_flow_drain_tx_cmpl();
            uint32_t rlen = wifi_flow_poll_rx_eth(eth, sizeof(eth));
            if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
                for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = eth[i];
                uint64_t ar = silo_wifinet_parse_arp(rlen, dst_ip);
                if (((ar >> 60) & 0xFu) == 2u) {
                    uint32_t hi = (uint32_t)((ar >> 32) & 0xFFFFULL);
                    uint32_t lo = (uint32_t)(ar & 0xFFFFFFFFULL);
                    g_beeper_direct_mac_hi = hi; g_beeper_direct_mac_lo = lo;
                    *mhi_out = hi; *mlo_out = lo;
                    return 1;
                }
                wifi_maybe_reply_arp(eth, rlen);
            }
            (void)el2_delay_ms(5ULL);
        }
    }
    if ((g_wifi_gw_mac_hi | g_wifi_gw_mac_lo) != 0u) {
        *mhi_out = g_wifi_gw_mac_hi; *mlo_out = g_wifi_gw_mac_lo;
        return 1;
    }
    return 0;
}

static int beeper_wifi_tcp_connect(
    uint32_t dst_ip, uint32_t dst_port, uint32_t dmhi, uint32_t dmlo,
    uint32_t * src_port_out, uint32_t * cseq_out, uint32_t * sseq_out)
{
    uint64_t cnt = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    uint32_t sport = 51200u + (g_beeper_tcp_ephemeral++ & 0x0FFFu);
    uint32_t cseq  = 0x51100001u ^ (uint32_t)cnt;

    uint64_t slen = silo_wifinet_build_tcp_syn(
        g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
        g_wifi_dhcp_ip, dst_ip, sport, dst_port, cseq);
    if (slen != 54ULL) return 0;
    (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 54u);

    uint8_t raw[256];
    for (int w = 0; w < 500; w++) {
        (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = wifi_flow_poll_rx_eth(raw, sizeof(raw));
        if (rlen >= 42u) {
            if (raw[12] == 0x08u && raw[13] == 0x06u) {
                wifi_maybe_reply_arp(raw, rlen);
            } else if (rlen >= 54u) {
                for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = raw[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, dst_ip, dst_port, sport);
                if (seg >> 63) {
                    uint32_t flags = (uint32_t)((seg >> 52) & 0xFFu);
                    if ((flags & 0x12u) == 0x12u) { /* SYN|ACK */
                        uint32_t sseq = (uint32_t)(seg & 0xFFFFFFFFULL) + 1u;
                        cseq += 1u;
                        uint64_t alen = silo_wifinet_build_tcp_ack(
                            0u, g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
                            g_wifi_dhcp_ip, dst_ip, sport, dst_port, cseq, sseq);
                        if (alen == 54ULL) (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 54u);
                        *src_port_out = sport; *cseq_out = cseq; *sseq_out = sseq;
                        return 1;
                    }
                    if (flags & 0x04u) return 0; /* RST */
                }
            }
        }
        (void)el2_delay_ms(5ULL);
    }
    return 0;
}

static int beeper_wifi_direct_sync(int * ui_need_redraw, int log_usb) {
    if (!g_wifi_booted || !g_wifi_flow_created[0] || g_wifi_dhcp_ip == 0u) {
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR wifi_not_connected\n");
        return -1;
    }
    uint8_t host_buf[64];
    uint32_t hlen = secret_read_slot_plain(1u, host_buf, 48u);
    if (hlen > 0u) {
        uint32_t nip = 0u, nport = 0u;
        if (parse_ipv4_port_ascii(host_buf, hlen, &nip, &nport)) {
            if (nip != g_beeper_direct_ip) {
                g_beeper_direct_mac_hi = 0u; g_beeper_direct_mac_lo = 0u;
            }
            g_beeper_direct_ip = nip; g_beeper_direct_port = nport;
        }
        silo_zero_volatile(host_buf, sizeof(host_buf));
    }
    if (g_beeper_direct_ip == 0u || g_beeper_direct_port == 0u) {
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR no_beeper_host_in_vault_slot1\n");
        return -2;
    }

    uint64_t t0 = 0ULL, frq = 24576000ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
    if (frq == 0ULL) frq = 24576000ULL;

    uint32_t dmhi = 0u, dmlo = 0u;
    if (!wifi_resolve_lan_mac(g_beeper_direct_ip, &dmhi, &dmlo)) {
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR arp_timeout\n");
        return -3;
    }

    uint32_t sport = 0u, cseq = 0u, sseq = 0u;
    if (!beeper_wifi_tcp_connect(g_beeper_direct_ip, g_beeper_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) {
        if (log_usb) {
            usb_push_str("BEEPER DIRECT SYNC: host="); usb_push_ipv4(g_beeper_direct_ip);
            usb_push_str(":"); usb_push_dec((uint64_t)g_beeper_direct_port);
            usb_push_str(" ERR tcp_connect_timeout\n");
        }
        return -4;
    }

    uint8_t tok[64];
    uint32_t tok_len = secret_read_slot_plain(0u, tok, 64u);
    for (uint32_t i = 0u; i < tok_len; i++) g_net_rx_buf[i] = tok[i];
    silo_zero_volatile(tok, sizeof(tok));

    uint64_t req_len = silo_beeper_http_build_get_chats(
        g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
        g_wifi_dhcp_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq, tok_len);
    silo_zero_volatile(g_net_rx_buf, 64u);
    if (req_len < 54ULL || req_len > 512ULL) {
        (void)silo_beeper_http_zeroize_tx(0u, 512u);
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR http_build_failed\n");
        return -5;
    }
    (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)req_len);
    (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)req_len - 54u);
    cseq += (uint32_t)req_len - 54u;

    /* Multi-segment TCP RX reassembly into 8 KiB static buffer */
    static uint8_t http_acc[8192];
    static uint8_t raw_eth[1536];
    uint32_t acc_len = 0u;
    int idle_after_data = 0;
    for (int w = 0; w < 700 && acc_len < sizeof(http_acc); w++) {
        (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = wifi_flow_poll_rx_eth(raw_eth, sizeof(raw_eth));
        if (rlen >= 42u) {
            if (raw_eth[12] == 0x08u && raw_eth[13] == 0x06u) {
                wifi_maybe_reply_arp(raw_eth, rlen);
            } else if (rlen >= 54u) {
                uint32_t stage = (rlen <= 512u) ? rlen : 64u;
                for (uint32_t i = 0u; i < stage; i++) g_net_rx_buf[i] = raw_eth[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, g_beeper_direct_ip, g_beeper_direct_port, sport);
                if (seg >> 63) {
                    uint32_t flags   = (uint32_t)((seg >> 52) & 0xFFu);
                    uint32_t pay_len = (uint32_t)((seg >> 40) & 0xFFFu);
                    uint32_t pay_off = (uint32_t)((seg >> 32) & 0xFFu);
                    uint32_t seg_seq = (uint32_t)(seg & 0xFFFFFFFFULL);
                    if (seg_seq == sseq && pay_len > 0u && pay_off + pay_len <= rlen) {
                        uint32_t take = pay_len;
                        if (acc_len + take > sizeof(http_acc)) take = (uint32_t)sizeof(http_acc) - acc_len;
                        for (uint32_t i = 0u; i < take; i++) http_acc[acc_len + i] = raw_eth[pay_off + i];
                        acc_len += take;
                        sseq += pay_len;
                        idle_after_data = 0;
                    }
                    int got_fin = (flags & 0x01u) != 0u;
                    if (got_fin) sseq += 1u;
                    if (pay_len > 0u || got_fin) {
                        uint64_t a = silo_wifinet_build_tcp_ack(
                            got_fin ? 1u : 0u, g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
                            g_wifi_dhcp_ip, g_beeper_direct_ip, sport, g_beeper_direct_port, cseq, sseq);
                        if (a == 54ULL) (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 54u);
                    }
                    if (got_fin || (flags & 0x04u)) break;
                }
            }
        } else {
            if (acc_len > 0u && ++idle_after_data >= 140) break;
            (void)el2_delay_ms(5ULL);
        }
    }

    uint32_t hdr_len = (acc_len < 1536u) ? acc_len : 1536u;
    for (uint32_t i = 0u; i < hdr_len; i++) g_net_rx_buf[i] = http_acc[i];
    uint32_t status = silo_beeper_http_parse_status(hdr_len);
    uint32_t parsed = 0u;

    if (status == 200u && acc_len > 16u) {
        uint32_t win_base = 0u, cur = 0u, tot_unr = 0u;
        while (parsed < 4u && win_base < acc_len) {
            uint32_t win_len = acc_len - win_base;
            if (win_len > 1536u) win_len = 1536u;
            for (uint32_t i = 0u; i < win_len; i++) g_net_rx_buf[i] = http_acc[win_base + i];

            uint64_t r_id = silo_beeper_http_find_json_str(win_len, 0u, cur);
            if ((r_id >> 63) == 0ULL) {
                if (win_base + win_len >= acc_len) break;
                win_base += 1024u; cur = 0u; continue;
            }
            uint32_t id_off = (uint32_t)((r_id >> 32) & 0xFFFFu);
            uint32_t id_len = (uint32_t)((r_id >> 48) & 0x7FFFu);
            uint32_t pos    = (uint32_t)(r_id & 0xFFFFFFFFULL);

            uint64_t r_net = silo_beeper_http_find_json_str(win_len, 2u, pos);
            if ((r_net >> 63) == 0ULL) r_net = silo_beeper_http_find_json_str(win_len, 3u, pos);
            uint64_t r_tit = silo_beeper_http_find_json_str(win_len, 1u, pos);
            uint64_t r_unr = silo_beeper_http_find_json_uint(win_len, 0u, pos);
            uint64_t r_txt = silo_beeper_http_find_json_str(win_len, 4u, pos);
            if ((r_txt >> 63) == 0ULL) r_txt = silo_beeper_http_find_json_str(win_len, 5u, pos);

            beeper_slot_t * s = &g_beeper_slots[parsed];
            s->present = 1u;
            s->network = (r_net >> 63)
                ? beeper_map_network_badge(&g_net_rx_buf[(r_net >> 32) & 0xFFFFu], (uint32_t)((r_net >> 48) & 0x7FFFu))
                : 6u;
            uint32_t ucnt = (r_unr >> 63) ? (uint32_t)((r_unr >> 32) & 0x7FFFFFFFu) : 0u;
            s->unread = (ucnt > 255u) ? 255u : (uint8_t)ucnt;
            tot_unr += s->unread;
            s->hour = 0u; s->minute = 0u; s->flags = 0u;
            for (uint32_t i = 0u; i < 16u; i++) s->sender[i] = 0;
            for (uint32_t i = 0u; i < 32u; i++) s->preview[i] = 0;
            if (r_tit >> 63) {
                uint32_t toff = (uint32_t)((r_tit >> 32) & 0xFFFFu);
                uint32_t tlen = (uint32_t)((r_tit >> 48) & 0x7FFFu);
                if (tlen > 15u) tlen = 15u;
                for (uint32_t i = 0u; i < tlen; i++) s->sender[i] = (char)g_net_rx_buf[toff + i];
            }
            if (r_txt >> 63) {
                uint32_t xoff = (uint32_t)((r_txt >> 32) & 0xFFFFu);
                uint32_t xlen = (uint32_t)((r_txt >> 48) & 0x7FFFu);
                if (xlen > 31u) xlen = 31u;
                for (uint32_t i = 0u; i < xlen; i++) s->preview[i] = (char)g_net_rx_buf[xoff + i];
            }
            uint32_t cl = (id_len > 63u) ? 63u : id_len;
            for (uint32_t i = 0u; i < cl; i++) g_beeper_chat_ids[parsed][i] = (char)g_net_rx_buf[id_off + i];
            g_beeper_chat_ids[parsed][cl] = '\0';
            g_beeper_chat_id_len[parsed] = (uint8_t)cl;

            parsed++;
            cur = (r_txt >> 63) ? (uint32_t)(r_txt & 0xFFFFFFFFULL) : pos;
            if (cur > 1024u && win_base + 1024u < acc_len) {
                win_base += 1024u; cur -= 1024u;
            }
        }
        g_beeper_total_unread = tot_unr;
        g_beeper_flags |= 0x01u;
        if (ui_need_redraw) *ui_need_redraw = 1;
    }

    uint64_t t1 = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t1));
    uint64_t rtt_ms = ((t1 - t0) * 1000ULL) / frq;
    if (log_usb) {
        usb_push_str("BEEPER DIRECT SYNC: host="); usb_push_ipv4(g_beeper_direct_ip);
        usb_push_str(":"); usb_push_dec((uint64_t)g_beeper_direct_port);
        usb_push_str(" STATUS="); usb_push_dec((uint64_t)status);
        usb_push_str(" CHATS="); usb_push_dec((uint64_t)parsed);
        usb_push_str(" bytes="); usb_push_dec((uint64_t)acc_len);
        usb_push_str(" rtt="); usb_push_dec(rtt_ms);
        usb_push_str("ms\n");
    }
    return (status == 200u) ? (int)parsed : -(int)(status ? status : 999u);
}

static void beeper_wifi_direct_send_msg(uint32_t slot, const char * text, uint32_t len) {
    if (slot >= 4u || g_beeper_chat_id_len[slot] == 0u || len == 0u) return;
    if (!g_wifi_booted || !g_wifi_flow_created[0] || g_wifi_dhcp_ip == 0u) return;
    if (g_beeper_direct_ip == 0u || g_beeper_direct_port == 0u) return;

    uint32_t dmhi = 0u, dmlo = 0u;
    if (!wifi_resolve_lan_mac(g_beeper_direct_ip, &dmhi, &dmlo)) return;
    uint32_t sport = 0u, cseq = 0u, sseq = 0u;
    if (!beeper_wifi_tcp_connect(g_beeper_direct_ip, g_beeper_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) return;

    uint8_t tok[64], enc_cid[48];
    uint32_t tok_len = secret_read_slot_plain(0u, tok, 64u);
    uint32_t cid_len = beeper_url_encode_chat_id((const uint8_t *)g_beeper_chat_ids[slot],
                                                 (uint32_t)g_beeper_chat_id_len[slot], enc_cid, 48u);
    uint32_t mlen = (len > 48u) ? 48u : len;
    for (uint32_t i = 0u; i < tok_len; i++) g_net_rx_buf[i] = tok[i];
    silo_zero_volatile(tok, sizeof(tok));
    for (uint32_t i = 0u; i < cid_len; i++) g_net_rx_buf[64u + i] = enc_cid[i];
    for (uint32_t i = 0u; i < mlen; i++)    g_net_rx_buf[128u + i] = (uint8_t)text[i];

    uint64_t flen = silo_beeper_http_build_post_msg(
        g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
        g_wifi_dhcp_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq,
        tok_len, cid_len, mlen);
    silo_zero_volatile(g_net_rx_buf, 192u);
    if (flen >= 54ULL && flen <= 512ULL) {
        (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)flen);
        (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)flen - 54u);
        cseq += (uint32_t)flen - 54u;
        uint8_t raw[512];
        for (int w = 0; w < 300; w++) {
            (void)wifi_flow_drain_tx_cmpl();
            uint32_t rlen = wifi_flow_poll_rx_eth(raw, sizeof(raw));
            if (rlen >= 54u) {
                for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = raw[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, g_beeper_direct_ip, g_beeper_direct_port, sport);
                if (seg >> 63) {
                    uint32_t flags   = (uint32_t)((seg >> 52) & 0xFFu);
                    uint32_t pay_len = (uint32_t)((seg >> 40) & 0xFFFu);
                    if (pay_len > 0u || (flags & 0x05u)) {
                        sseq += pay_len + ((flags & 1u) ? 1u : 0u);
                        uint64_t f = silo_wifinet_build_tcp_ack(
                            1u, g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
                            g_wifi_dhcp_ip, g_beeper_direct_ip, sport, g_beeper_direct_port, cseq, sseq);
                        if (f == 54ULL) (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 54u);
                        break;
                    }
                }
            }
            (void)el2_delay_ms(5ULL);
        }
    } else {
        (void)silo_beeper_http_zeroize_tx(0u, 512u);
    }
}

/* GOAL Track 4: Live Wi-Fi 7 SIP/RTP + 5G Modem SIT Voice Call State */
static uint32_t g_call_state       = 0u; /* 0=IDLE, 1=DIALING, 2=RINGING, 3=IN_CALL, 4=ENDED */
static uint32_t g_call_route       = 0u; /* 0=WI-FI 7 SIP/RTP, 1=5G MODEM SIT */
static uint32_t g_call_flags       = 0u; /* bit0=MUTE, bit1=SPEAKER, bit2=DTMF */
static uint32_t g_call_id          = 0x51100001u;
static uint32_t g_call_rtp_port    = 5062u;
static uint32_t g_call_rtp_seq     = 1u;
static uint32_t g_call_rtp_ts      = 160u;
static uint32_t g_call_rtp_pkts    = 0u;
static uint32_t g_call_vu_level    = 0u;

/* Wave 17 Onboard Motherboard Chip Matrix Telemetry (SiloHwDash + BT + NFC + Sensors + Stereo) */
static uint32_t g_hw_online_mask   = 0u;
static uint32_t g_audio_mask       = 0u;
static uint64_t g_bt_word          = 0ULL;
static uint64_t g_nfc_word         = 0ULL;
static uint64_t g_ese_word         = 0ULL;
static uint64_t g_fp_word          = 0ULL;
static uint64_t g_comp_word        = 0ULL;
static uint64_t g_wlc_word         = 0ULL;
static uint64_t g_uwb_word         = 0ULL;
static uint64_t g_aoc_pd_word      = 0ULL;
static uint64_t g_max77779_chips   = 0ULL;
static uint64_t g_mic_rails_word   = 0ULL;
static uint64_t g_mic_aoc_word     = 0ULL;
static uint32_t g_smic_rx_pos      = 0u;
static uint32_t g_smic_rx_need     = 0u;
static uint32_t g_batt_mv          = 0u;
static int32_t  g_batt_ma_signed   = 0;
static uint32_t g_batt_temp_decic  = 0u;
static uint32_t g_batt_soc_pct     = 0xFFu;

static void hw_refresh_max77779_telemetry(void) {
    uint64_t fg = silo_sensors_read_max77779_full();
    if (fg >> 63) {
        g_hw_online_mask |= (1u << 1);
        g_batt_soc_pct    = (uint32_t)((fg >> 56) & 0x7Fu);
        if (g_batt_soc_pct > 100u) g_batt_soc_pct = 100u;
        g_batt_mv         = (uint32_t)((fg >> 32) & 0xFFFFu);
        g_batt_ma_signed  = (int32_t)(int16_t)((fg >> 16) & 0xFFFFu);
        int16_t td        = (int16_t)(fg & 0xFFFFu);
        g_batt_temp_decic = (td >= 0) ? (uint32_t)td : 0u;
    }
}

static void hw_push_bd_addr(uint64_t bd) {
    static const char hx[] = "0123456789abcdef";
    for (int i = 5; i >= 0; i--) {
        uint8_t b = (uint8_t)((bd >> (i * 8)) & 0xFFULL);
        usb_ring_push(hx[(b >> 4) & 0xFu]);
        usb_ring_push(hx[b & 0xFu]);
        if (i > 0) usb_ring_push(':');
    }
}

static void hw_probe_stereo_audio(int log_usb) {
    uint64_t aud = g_hw.is_qemu_virt ? silo_audio_probe() : silo_audio_init();
    uint64_t sd  = silo_audio_probe_stereo_diag();
    g_audio_mask      = (uint32_t)(aud >> 32);
    if (g_audio_mask != 0u) g_hw_online_mask |= (1u << 4);
    if (log_usb) {
        usb_push_str("AUDIO STEREO: MASK="); usb_push_dec((uint64_t)g_audio_mask);
        usb_push_str(" L="); usb_push_hex64(sd >> 32);
        usb_push_str(" R="); usb_push_hex64(sd & 0xFFFFFFFFULL);
        usb_push_str(" raw="); usb_push_hex64(aud); usb_push_str("\n");
    }
}

static void hw_probe_bt_live(int log_usb) {
    uint64_t safe = silo_bt_probe_safe();
    uint64_t bt   = (!g_hw.is_qemu_virt) ? silo_bt_power_and_hci_probe() : safe;
    uint64_t bd   = (!g_hw.is_qemu_virt && ((bt >> 61) & 1ULL)) ? silo_bt_read_bd_addr() : 0ULL;
    g_bt_word    = bt;
    if (bt >> 63) g_hw_online_mask |= (1u << 9);
    if (log_usb) {
        usb_push_str("BT BCM4390: safe="); usb_push_hex64(safe);
        usb_push_str(" hci="); usb_push_hex64(bt);
        usb_push_str(" resetOk="); usb_push_dec((bt >> 63) & 1ULL);
        usb_push_str(" verOk="); usb_push_dec((bt >> 62) & 1ULL);
        usb_push_str(" bdOk="); usb_push_dec((bt >> 61) & 1ULL);
        usb_push_str(" mfg="); usb_push_hex64((bt >> 40) & 0xFFFFULL);
        usb_push_str(" lmpSub="); usb_push_hex64((bt >> 24) & 0xFFFFULL);
        usb_push_str(" hciVer="); usb_push_hex64((bt >> 16) & 0xFFULL);
        usb_push_str(" rx="); usb_push_dec(bt & 0xFFFFULL);
        usb_push_str(" BD_ADDR="); hw_push_bd_addr(bd); usb_push_str("\n");
    }
}

static void hw_probe_nfc_ese_fp_live(int log_usb) {
    uint64_t ns  = silo_nfc_probe_safe();
    uint64_t nci = (!g_hw.is_qemu_virt) ? silo_nfc_probe_nci() : ns;
    uint64_t ese = silo_ese_probe_safe();
    uint64_t fp  = silo_fp_probe_safe();
    g_nfc_word = nci;
    g_ese_word = ese;
    g_fp_word  = fp;
    if (nci >> 63) g_hw_online_mask |= (1u << 12);
    if (log_usb) {
        usb_push_str("NFC ST21NFC: safe="); usb_push_hex64(ns);
        usb_push_str(" nci="); usb_push_hex64(nci);
        usb_push_str(" nciOk="); usb_push_dec((nci >> 63) & 1ULL);
        usb_push_str(" ver="); usb_push_hex64((nci >> 48) & 0xFFULL);
        usb_push_str(" mfg="); usb_push_hex64((nci >> 40) & 0xFFULL);
        usb_push_str(" fw="); usb_push_hex64((nci >> 8) & 0xFFFFFFFFULL);
        usb_push_str(" irq="); usb_push_hex64(nci & 0xFFULL); usb_push_str("\n");
        usb_push_str("ESE ST54L  : "); usb_push_hex64(ese);
        usb_push_str("  FP QFS4008: "); usb_push_hex64(fp); usb_push_str("\n");
    }
}

static void hw_probe_companions_live(int log_usb) {
    hw_refresh_max77779_telemetry();
    g_max77779_chips = silo_sensors_probe_max77779_chips();
    g_wlc_word       = silo_sensors_probe_wlc();
    g_uwb_word       = silo_sensors_probe_uwb();
    g_aoc_pd_word    = silo_sensors_probe_aoc_pd();
    g_comp_word      = silo_sensors_scan_hsi2c6_mask();
    if ((g_wlc_word >> 62) != 0ULL || (g_uwb_word >> 61) != 0ULL || (g_comp_word & 0xFFULL) != 0ULL) {
        g_hw_online_mask |= (1u << 13);
    }
    if (log_usb) {
        usb_push_str("SENSORS MAX77779: soc="); usb_push_dec((uint64_t)g_batt_soc_pct);
        usb_push_str("% vcell="); usb_push_dec((uint64_t)g_batt_mv); usb_push_str("mV curr=");
        if (g_batt_ma_signed < 0) { usb_ring_push('-'); usb_push_dec((uint64_t)(-g_batt_ma_signed)); }
        else { usb_ring_push('+'); usb_push_dec((uint64_t)g_batt_ma_signed); }
        usb_push_str("mA temp="); usb_push_dec((uint64_t)(g_batt_temp_decic / 10u));
        usb_ring_push('.'); usb_push_dec((uint64_t)(g_batt_temp_decic % 10u));
        usb_push_str("C chips="); usb_push_hex64(g_max77779_chips); usb_push_str("\n");
        usb_push_str("SENSORS WLC/UWB : wlc="); usb_push_hex64(g_wlc_word);
        usb_push_str(" uwb="); usb_push_hex64(g_uwb_word);
        usb_push_str(" aocPd="); usb_push_hex64(g_aoc_pd_word);
        usb_push_str(" comp="); usb_push_hex64(g_comp_word); usb_push_str("\n");
    }
}

static void hw_probe_mic_live(int enable_rails, int log_usb) {
    uint64_t r0 = silo_mic_probe_rails();
    uint64_t r1 = enable_rails ? silo_mic_enable_rails(1u) : r0;
    uint64_t aoc = silo_aoc_power_probe();
    g_mic_rails_word = r1;
    g_mic_aoc_word   = aoc;
    if (log_usb) {
        usb_push_str("MIC DMIC/AoC: rails="); usb_push_hex64(r1);
        usb_push_str(" ok="); usb_push_dec((r1 >> 63) & 1ULL);
        usb_push_str(" enMask="); usb_push_hex64((r1 >> 56) & 0x7ULL);
        usb_push_str(" s2mpg15="); usb_push_hex64((r1 >> 48) & 0xFFULL);
        usb_push_str(" L20M="); usb_push_hex64(r1 & 0xFFULL);
        usb_push_str(" L19S="); usb_push_hex64((r1 >> 8) & 0xFFULL);
        usb_push_str(" L20S="); usb_push_hex64((r1 >> 16) & 0xFFULL);
        if (enable_rails) { usb_push_str(" pre="); usb_push_hex64(r0); }
        usb_push_str("\nMIC AoC PD  : aoc="); usb_push_hex64(aoc);
        usb_push_str(" pdOn="); usb_push_dec((aoc >> 63) & 1ULL);
        usb_push_str(" pcuOk="); usb_push_dec((aoc >> 62) & 1ULL);
        usb_push_str(" status="); usb_push_hex64((aoc >> 32) & 0xFFULL);
        usb_push_str(" req="); usb_push_hex64((aoc >> 40) & 0xFFFFULL);
        usb_push_str(" pcuRev="); usb_push_hex64(aoc & 0xFFFFFFFFULL);
        usb_push_str("\n");
    }
}

static uint16_t smic_crc16_ccitt(const uint8_t * hdr6, const uint8_t * pay, uint32_t plen) {
    uint16_t crc = 0xFFFFu;
    for (uint32_t i = 0u; i < 6u; i++) {
        crc ^= (uint16_t)hdr6[i] << 8;
        for (int b = 0; b < 8; b++) crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
    }
    for (uint32_t i = 0u; i < plen; i++) {
        crc ^= (uint16_t)pay[i] << 8;
        for (int b = 0; b < 8; b++) crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
    }
    return crc;
}

static void smic_put_u64_le(uint8_t * dst, uint64_t v) {
    for (int i = 0; i < 8; i++) dst[i] = (uint8_t)((v >> (i * 8)) & 0xFFULL);
}

static void handle_smic_frame(uint32_t flen) {
    uint64_t vr = silo_mic_validate_smc1(flen);
    if ((vr >> 63) == 0ULL) return;
    uint32_t cmd  = (uint32_t)((vr >> 32) & 0xFFu);
    uint32_t seq  = (uint32_t)((vr >> 16) & 0xFFu);
    uint32_t plen = (uint32_t)(vr & 0xFFFFu);
    uint8_t ack[512];
    uint32_t alen = 0u;
    uint8_t ack_cmd = (uint8_t)(0x80u | (cmd & 0x7Fu));

    if (cmd == 1u) { /* MC_CMD_PROBE */
        uint64_t r = silo_mic_probe_rails();
        uint64_t a = silo_aoc_power_probe();
        g_mic_rails_word = r;
        g_mic_aoc_word   = a;
        smic_put_u64_le(&ack[8], r);
        smic_put_u64_le(&ack[16], a);
        alen = 16u;
    } else if (cmd == 2u) { /* MC_CMD_RAILS_ON */
        uint64_t r = silo_mic_enable_rails(1u);
        uint64_t a = silo_aoc_power_probe();
        g_mic_rails_word = r;
        g_mic_aoc_word   = a;
        smic_put_u64_le(&ack[8], r);
        smic_put_u64_le(&ack[16], a);
        alen = 16u;
    } else if (cmd == 3u) { /* MC_CMD_RAILS_OFF */
        uint64_t r = silo_mic_enable_rails(0u);
        uint64_t a = silo_aoc_power_probe();
        g_mic_rails_word = r;
        g_mic_aoc_word   = a;
        smic_put_u64_le(&ack[8], r);
        smic_put_u64_le(&ack[16], a);
        alen = 16u;
    } else if (cmd == 4u) { /* MC_CMD_CAPTURE_PCM */
        uint32_t want = (uint32_t)g_net_rx_buf[8] | ((uint32_t)g_net_rx_buf[9] << 8) |
                        ((uint32_t)g_net_rx_buf[10] << 16) | ((uint32_t)g_net_rx_buf[11] << 24);
        if (want > 240u) want = 240u;
        uint64_t ring_pa = 0x94000000ULL;
        if (plen == 8u) {
            uint32_t rp = (uint32_t)g_net_rx_buf[12] | ((uint32_t)g_net_rx_buf[13] << 8) |
                          ((uint32_t)g_net_rx_buf[14] << 16) | ((uint32_t)g_net_rx_buf[15] << 24);
            ring_pa = (uint64_t)rp;
        }
        uint64_t r = silo_mic_read_pcm_frame(ring_pa, want);
        if (r >> 63) {
            alen = (uint32_t)((r >> 16) & 0xFFFFu);
            if (alen > 480u) alen = 480u;
            for (uint32_t i = 0u; i < alen; i++) ack[8u + i] = g_net_tx_buf[i];
        } else {
            alen = 0u;
        }
    } else if (cmd == 5u) { /* MC_CMD_TEST_DSP */
        uint32_t pdm = (uint32_t)g_net_rx_buf[8] | ((uint32_t)g_net_rx_buf[9] << 8) |
                       ((uint32_t)g_net_rx_buf[10] << 16) | ((uint32_t)g_net_rx_buf[11] << 24);
        uint64_t c = silo_mic_cic_decimate_word(pdm, 0ULL);
        uint32_t pcm16 = (uint32_t)(c & 0xFFFFu);
        uint32_t mag = (pcm16 & 0x8000u) ? ((0x10000u - pcm16) & 0xFFFFu) : pcm16;
        uint32_t vu = silo_mic_pcm_vu_level(mag);
        uint32_t ul = silo_mic_pcm16_to_ulaw(pcm16);
        smic_put_u64_le(&ack[8], c);
        smic_put_u64_le(&ack[16], ((uint64_t)vu << 32) | (uint64_t)ul);
        alen = 16u;
    } else {
        return;
    }

    ack[0] = 0x4Du; ack[1] = 0x43u; ack[2] = ack_cmd; ack[3] = (uint8_t)seq;
    ack[4] = (uint8_t)(alen & 0xFFu); ack[5] = (uint8_t)((alen >> 8) & 0xFFu);
    uint16_t crc = smic_crc16_ccitt(ack, &ack[8], alen);
    ack[6] = (uint8_t)(crc & 0xFFu); ack[7] = (uint8_t)((crc >> 8) & 0xFFu);
    for (uint32_t i = 0u; i < 8u + alen; i++) usb_ring_push((char)ack[i]);
}

static void hw_probe_all_chips(int log_usb) {
    hw_probe_stereo_audio(log_usb);
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    hw_probe_bt_live(log_usb);
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    hw_probe_nfc_ese_fp_live(log_usb);
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    hw_probe_companions_live(log_usb);
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    hw_probe_mic_live(0, log_usb);
    (void)silo_usb_poll(); usb_tx_drain_chunk();
}
static uint32_t g_call_elapsed_sec = 0u;
static uint32_t g_call_dtmf_tone   = 0u;
static uint32_t g_prev_call_btn    = 0xFFu;
static uint32_t g_call_num_len     = 0u;
static char     g_call_num_ascii[16];
static uint64_t g_cam_ops          = 0ULL;

static void call_unpack_bcd_dial(uint64_t dbuf, uint32_t dlen) {
    static const char lut[17] = "0123456789*#0000";
    if (dlen > 15u) dlen = 15u;
    g_call_num_len = dlen;
    for (uint32_t i = 0u; i < dlen; i++) {
        uint32_t nib = (uint32_t)((dbuf >> ((dlen - 1u - i) * 4u)) & 0xFu);
        g_call_num_ascii[i] = lut[nib];
    }
    g_call_num_ascii[dlen] = '\0';
}

static void call_start_from_dialer(uint64_t dial_state) {
    uint32_t dlen = silo_ui_dial_state_len(dial_state);
    if (dlen == 0u) return;
    call_unpack_bcd_dial(silo_ui_dial_state_buf(dial_state), dlen);
    g_call_state       = 1u; /* DIALING */
    g_call_flags       = 0u;
    g_call_rtp_pkts    = 0u;
    g_call_vu_level    = 2u;
    g_call_elapsed_sec = 0u;
    g_call_dtmf_tone   = 0u;
    g_call_id++;
    for (uint32_t i = 0u; i < g_call_num_len; i++) g_net_rx_buf[i] = (uint8_t)g_call_num_ascii[i];
    if (g_wifi_dhcp_ip != 0u && g_wifi_flow_created[0] && (g_wifi_gw_mac_hi | g_wifi_gw_mac_lo | g_sip_server_mac_hi | g_sip_server_mac_lo) != 0u) {
        g_call_route = 0u; /* WI-FI 7 SIP/RTP */
        uint32_t dst_ip = g_sip_server_ip ? g_sip_server_ip : g_wifi_gw_ip;
        uint32_t dmhi   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_hi : g_wifi_gw_mac_hi;
        uint32_t dmlo   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_lo : g_wifi_gw_mac_lo;
        uint64_t ilen = silo_sip_build_invite(
            g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
            g_wifi_dhcp_ip, dst_ip, g_call_id, 1u, g_call_num_len);
        if (ilen >= 100ULL && ilen <= 512ULL) {
            (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)ilen);
        }
    } else {
        g_call_route = 1u; /* 5G MODEM SIT */
        (void)silo_modem_sit_build_dial(g_call_id & 0xFFu, g_call_num_len);
    }
}

static void call_hangup_active(void) {
    if (g_call_route == 0u && g_wifi_dhcp_ip != 0u && g_wifi_flow_created[0]) {
        uint32_t dst_ip = g_sip_server_ip ? g_sip_server_ip : g_wifi_gw_ip;
        uint32_t dmhi   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_hi : g_wifi_gw_mac_hi;
        uint32_t dmlo   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_lo : g_wifi_gw_mac_lo;
        for (uint32_t i = 0u; i < g_call_num_len; i++) g_net_rx_buf[i] = (uint8_t)g_call_num_ascii[i];
        uint64_t blen = silo_sip_build_ack_or_bye(
            1u, g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
            g_wifi_dhcp_ip, dst_ip, g_call_id, 2u, g_call_num_len);
        if (blen >= 80ULL && blen <= 512ULL) {
            (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)blen);
        }
    } else if (g_call_route == 1u) {
        (void)silo_modem_sit_build_call_ctrl(0u, g_call_id & 0xFFu, 1u);
    }
    g_call_state    = 0u;
    g_call_flags    = 0u;
    g_prev_call_btn = 0xFFu;
}

static void wifi_poll_bg_udp_and_sip(int * ui_need_redraw) {
    if (!g_wifi_booted || !g_wifi_flow_created[0] || g_wifi_dhcp_ip == 0u) return;
    static uint8_t bg_eth[512];
    static uint64_t s_last_rtp_tx = 0ULL;
    (void)wifi_flow_drain_tx_cmpl();
    if (g_call_state == 3u && g_call_route == 0u && !(g_call_flags & 1u)) {
        uint64_t cnt = 0ULL, frq = 24576000ULL;
        __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
        __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
        if (frq == 0ULL) frq = 24576000ULL;
        if (cnt - s_last_rtp_tx >= frq / 50ULL) { /* 20 ms RTP PCMU pacing */
            s_last_rtp_tx = cnt;
            uint32_t dst_ip = g_sip_server_ip ? g_sip_server_ip : g_wifi_gw_ip;
            uint32_t dmhi   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_hi : g_wifi_gw_mac_hi;
            uint32_t dmlo   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_lo : g_wifi_gw_mac_lo;
            uint64_t rtp_len = silo_sip_build_rtp_pcmu(
                g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
                g_wifi_dhcp_ip, dst_ip, g_call_rtp_port,
                g_call_rtp_seq++, g_call_rtp_ts, 0x5110BEEFu, g_call_dtmf_tone);
            g_call_rtp_ts += 160u;
            if (rtp_len == 214ULL) (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 214u);
        }
    }
    uint32_t rlen = wifi_flow_poll_rx_eth(bg_eth, sizeof(bg_eth));
    if (rlen < 42u || rlen > 512u) return;

    /* 1. LAN ARP Auto-Responder so Mac hosts (Beeper proxy / SIP echo server) resolve Pixel IP cleanly! */
    if (bg_eth[12] == 0x08u && bg_eth[13] == 0x06u) {
        for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = bg_eth[i];
        uint64_t arq = silo_wifinet_parse_arp(rlen, g_wifi_dhcp_ip);
        if (((arq >> 60) & 0xFu) == 1u) {
            uint32_t phi = (uint32_t)((arq >> 32) & 0xFFFFULL);
            uint32_t plo = (uint32_t)(arq & 0xFFFFFFFFULL);
            uint32_t pip = ((uint32_t)bg_eth[28] << 24) | ((uint32_t)bg_eth[29] << 16)
                         | ((uint32_t)bg_eth[30] << 8)  | (uint32_t)bg_eth[31];
            if (silo_wifinet_build_arp_reply(g_wifi_my_mac_hi, g_wifi_my_mac_lo, phi, plo, g_wifi_dhcp_ip, pip) == 42ULL) {
                (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 42u);
            }
        }
        return;
    }
    if (rlen < 50u) return;

    /* 2. Auto-learn LAN SIP gateway IP & MAC on any incoming UDP/5060 packet (e.g. sip_gateway.py OPTIONS)! */
    if (bg_eth[12] == 0x08u && bg_eth[13] == 0x00u && bg_eth[23] == 17u) {
        uint32_t ihl = ((uint32_t)(bg_eth[14] & 0x0Fu)) * 4u;
        if (14u + ihl + 8u <= rlen) {
            uint32_t dport = ((uint32_t)bg_eth[14u + ihl + 2u] << 8) | (uint32_t)bg_eth[14u + ihl + 3u];
            if (dport == 5060u) {
                g_sip_server_ip     = ((uint32_t)bg_eth[26] << 24) | ((uint32_t)bg_eth[27] << 16)
                                    | ((uint32_t)bg_eth[28] << 8)  | (uint32_t)bg_eth[29];
                g_sip_server_mac_hi = ((uint32_t)bg_eth[6] << 8) | (uint32_t)bg_eth[7];
                g_sip_server_mac_lo = ((uint32_t)bg_eth[8] << 24) | ((uint32_t)bg_eth[9] << 16)
                                    | ((uint32_t)bg_eth[10] << 8) | (uint32_t)bg_eth[11];
            }
        }
    }

    if (beeper_try_rx_wifi_udp(bg_eth, rlen, ui_need_redraw)) return;
    if (g_call_state != 0u && g_call_route == 0u) {
        for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = bg_eth[i];
        uint64_t sr = silo_sip_parse_response(rlen, g_call_id);
        if (sr >> 63) {
            uint32_t is_bye = (uint32_t)((sr >> 48) & 1u);
            uint32_t st     = (uint32_t)((sr >> 32) & 0xFFFFu);
            uint32_t rport  = (uint32_t)(sr & 0xFFFFu);
            if (is_bye) {
                g_call_state = 0u; g_call_flags = 0u; *ui_need_redraw = 1;
            } else if (st == 180u) {
                g_call_state = 2u; *ui_need_redraw = 1;
            } else if (st == 200u) {
                g_call_rtp_port = rport ? rport : 5062u;
                g_call_state = 3u;
                uint32_t dst_ip = g_sip_server_ip ? g_sip_server_ip : g_wifi_gw_ip;
                uint32_t dmhi   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_hi : g_wifi_gw_mac_hi;
                uint32_t dmlo   = (g_sip_server_mac_hi | g_sip_server_mac_lo) ? g_sip_server_mac_lo : g_wifi_gw_mac_lo;
                for (uint32_t i = 0u; i < g_call_num_len; i++) g_net_rx_buf[i] = (uint8_t)g_call_num_ascii[i];
                uint64_t alen = silo_sip_build_ack_or_bye(
                    0u, g_wifi_my_mac_hi, g_wifi_my_mac_lo, dmhi, dmlo,
                    g_wifi_dhcp_ip, dst_ip, g_call_id, 1u, g_call_num_len);
                if (alen >= 80ULL && alen <= 512ULL) {
                    (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, (uint32_t)alen);
                }
                *ui_need_redraw = 1;
            }
            return;
        }
        uint64_t rr = silo_sip_parse_rtp_pcmu(rlen, 5062u);
        if (rr >> 63) {
            uint32_t peak = (uint32_t)((rr >> 48) & 0x7FFFu);
            g_call_vu_level = (peak * 15u) / 32767u;
            g_call_rtp_pkts++;
            if (g_call_rtp_pkts == 1u || (g_call_rtp_pkts % 25u) == 0u) *ui_need_redraw = 1;
        }
    }
}

/* ============================================================================
 * Wave 9: Live Camera Subsystem (pd_ispfe + CSIS + S5KGNK/IMX858 + RAW10 OLED)
 * ============================================================================ */
#define CAM_DMA_BASE 0x84600000ULL /* 4 MiB aligned, strictly disjoint from EL2/Wi-Fi/Modem/FB */

static uint32_t g_cam_live_on    = 0u;
static uint32_t g_cam_sensor_sel = 1u; /* 1 = Front 42MP Sony IMX858 (LIVE 180 FPS FRAME_COUNT!), 0 = Rear S5KGNK */
static uint32_t g_cam_test_pat   = 0xB2u; /* 0xB0 = Golden 3T C-PHY AUTO 393M; low nibble 0=LIVE, 2=COLORBAR */
static uint32_t g_cam_csis_port  = 1u;
static uint32_t g_cam_pmic_id    = 0u;
static uint32_t g_cam_rear_id    = 0u;
static uint32_t g_cam_front_id   = 0u;
static uint32_t g_cam_csis_stat  = 0u;
static uint32_t g_cam_frame_cnt  = 0u;
static uint32_t g_cam_ae_word    = 0x0180u;
static uint64_t g_cam_csis_pon   = 0ULL;
static uint64_t g_cam_s2mpu_res  = 0ULL;
static uint64_t g_cam_csis_act   = 0ULL;
static uint64_t g_cam_csis_init  = 0ULL;
static uint64_t g_cam_stream_res = 0ULL;
static uint64_t g_cam_pmic_r     = 0ULL;
static uint64_t g_cam_slg_r      = 0ULL;
static uint64_t g_cam_wdma_arm   = 0ULL;
static uint64_t g_cam_wdma_st    = 0ULL;
static uint64_t g_cam_mipi_dump  = 0ULL;
static uint64_t g_cam_scan9[3]   = { 0ULL, 0ULL, 0ULL };
static uint32_t g_scm_rx_pos     = 0u;
static uint32_t g_scm_rx_need    = 0u;
static uint32_t g_cam_last_stage = 0u;

static void cam_stage_trace(uint32_t stage) {
    g_cam_last_stage = stage;
    if (!g_hw.is_qemu_virt && g_hw.fb_base) {
        char tag[12] = "CAM S00";
        tag[5] = (char)('0' + ((stage / 10u) % 10u));
        tag[6] = (char)('0' + (stage % 10u));
        tag[7] = '\0';
        fb_fill_rect(1080u, 176u, 224u, 36u, 0xFF0A141Cu);
        fb_draw_str_scaled(1096u, 184u, tag, 3u, FB_AMBER, 0xFF0A141Cu);
        fb_flush_rows(176u, 36u);
    }
    (void)silo_usb_poll();
    usb_tx_drain_chunk();
}

static void wifi_stage_trace(uint32_t stage) {
    if (!g_hw.is_qemu_virt && g_hw.fb_base) {
        char tag[12] = "WIFI F00";
        tag[6] = (char)('0' + ((stage / 10u) % 10u));
        tag[7] = (char)('0' + (stage % 10u));
        tag[8] = '\0';
        fb_fill_rect(1080u, 176u, 224u, 36u, 0xFF0A141Cu);
        fb_draw_str_scaled(1096u, 184u, tag, 3u, FB_CYAN, 0xFF0A141Cu);
        fb_flush_rows(176u, 36u);
    }
    (void)silo_usb_poll();
    usb_tx_drain_chunk();
}

static uint32_t cam_csis_mode_sel(uint32_t port, uint32_t pat_flags) {
    uint32_t is_cphy = (pat_flags & 0x10u) ? 1u : 0u;
    uint32_t is_2l   = (pat_flags & 0x40u) ? 1u : 0u;
    uint32_t is_low  = (pat_flags & 0x80u) ? 1u : 0u;
    uint32_t band    = is_cphy ? (is_low ? 0x60u : 0x20u)
                               : (is_low ? (is_2l ? 0x50u : 0x40u)
                                         : (is_2l ? 0x30u : 0x10u));
    return band + (port & 0xFu);
}

static uint64_t cam_init_all_csis_ports(uint32_t pat_flags, uint32_t primary_port) {
    uint64_t prim_ci = 0ULL;
    for (uint32_t p = 0u; p < 9u; p++) {
        uint64_t ci = silo_cam_csis_init(cam_csis_mode_sel(p, pat_flags), 640u, 480u, CAM_DMA_BASE);
        if (p == primary_port) prim_ci = ci;
    }
    return prim_ci ? prim_ci : silo_cam_csis_init(cam_csis_mode_sel(primary_port, pat_flags), 640u, 480u, CAM_DMA_BASE);
}

static __attribute__((unused)) uint32_t cam_scan_all9_find_active(uint64_t out_s9[3]) {
    out_s9[0] = silo_cam_csis_scan_all9(0u); /* ports 0..3 */
    out_s9[1] = silo_cam_csis_scan_all9(4u); /* ports 4..7 */
    out_s9[2] = silo_cam_csis_scan_all9(8u); /* port  8    */
    for (uint32_t g = 0u; g < 3u; g++) {
        uint32_t max_k = (g == 2u) ? 1u : 4u;
        for (uint32_t k = 0u; k < max_k; k++) {
            uint32_t slot = (uint32_t)((out_s9[g] >> (k * 16u)) & 0xFFFFu);
            if ((slot >> 8) & 0x80u) return g * 4u + k; /* bit 7 = ANY_ACTIVITY (HS/FS/FE/ERR/FCNT)! */
        }
    }
    return 0xFFu;
}

/* Fast-path 640x480 RAW10 (800 B/row, 384,000 B total @ 0x84600000) -> 1216x912 OLED direct blit.
 * Returns 1 if real pixel variance was detected and blitted (sets *out_ae_word), or 0 if DMA buffer is empty/constant. */
static int cam_blit_raw10_640x480_to_oled(uint64_t dma_phys, uint32_t bayer_order,
                                          uint32_t gain_shift, uint32_t * out_ae_word) {
    if (!g_hw.fb_base || g_hw.is_qemu_virt) return 0;
    el2_dcache_civac_range(dma_phys, 384000ULL);
    const uint8_t  * raw = (const uint8_t  *)(uintptr_t)dma_phys;
    const uint32_t * w32 = (const uint32_t *)(uintptr_t)dma_phys;

    if (!silo_cam_detect_nonzero_frame(w32[0], w32[12000], w32[24000], w32[36000],
                                       w32[48000], w32[60000], w32[72000], w32[84000])) {
        return 0;
    }

    uint32_t * fb_base = (uint32_t *)(uintptr_t)g_hw.fb_base;
    uint32_t fb_stride_px = g_hw.fb_stride >> 2;
    uint64_t sum_luma = 0ULL;
    uint32_t samples  = 0u;

    for (uint32_t by = 0u; by < 228u; by++) {
        uint32_t r0_off = silo_cam_raw10_row_offset((by + 6u) * 2u,      640u);
        uint32_t r1_off = silo_cam_raw10_row_offset((by + 6u) * 2u + 1u, 640u);
        const uint8_t * row0 = raw + r0_off + 20u;
        const uint8_t * row1 = raw + r1_off + 20u;
        uint32_t dy = 560u + by * 4u;
        uint32_t * fb_r0 = fb_base + (uint64_t)(dy + 0u) * fb_stride_px + 64u;
        uint32_t * fb_r1 = fb_base + (uint64_t)(dy + 1u) * fb_stride_px + 64u;
        uint32_t * fb_r2 = fb_base + (uint64_t)(dy + 2u) * fb_stride_px + 64u;
        uint32_t * fb_r3 = fb_base + (uint64_t)(dy + 3u) * fb_stride_px + 64u;

        for (uint32_t gx = 0u; gx < 152u; gx++) {
            uint32_t boff = gx * 5u;
            uint32_t w0 = (uint32_t)row0[boff] | ((uint32_t)row0[boff + 1u] << 8) |
                          ((uint32_t)row0[boff + 2u] << 16) | ((uint32_t)row0[boff + 3u] << 24);
            uint32_t w1 = (uint32_t)row1[boff] | ((uint32_t)row1[boff + 1u] << 8) |
                          ((uint32_t)row1[boff + 2u] << 16) | ((uint32_t)row1[boff + 3u] << 24);
            uint64_t u0 = silo_cam_raw10_unpack4(w0, (uint32_t)row0[boff + 4u]);
            uint64_t u1 = silo_cam_raw10_unpack4(w1, (uint32_t)row1[boff + 4u]);

            for (uint32_t k = 0u; k < 2u; k++) {
                uint32_t argb = silo_cam_bayer2x2_to_argb(
                    (uint32_t)((u0 >> (k * 32u)) & 0x3FFu),
                    (uint32_t)((u0 >> (k * 32u + 16u)) & 0x3FFu),
                    (uint32_t)((u1 >> (k * 32u)) & 0x3FFu),
                    (uint32_t)((u1 >> (k * 32u + 16u)) & 0x3FFu),
                    bayer_order, gain_shift);
                if (((by | gx) & 3u) == 0u) {
                    sum_luma += (uint64_t)((argb >> 8) & 0xFFu);
                    samples++;
                }
                uint32_t xoff = (gx * 2u + k) * 4u;
                fb_r0[xoff + 0u] = argb; fb_r0[xoff + 1u] = argb; fb_r0[xoff + 2u] = argb; fb_r0[xoff + 3u] = argb;
                fb_r1[xoff + 0u] = argb; fb_r1[xoff + 1u] = argb; fb_r1[xoff + 2u] = argb; fb_r1[xoff + 3u] = argb;
                fb_r2[xoff + 0u] = argb; fb_r2[xoff + 1u] = argb; fb_r2[xoff + 2u] = argb; fb_r2[xoff + 3u] = argb;
                fb_r3[xoff + 0u] = argb; fb_r3[xoff + 1u] = argb; fb_r3[xoff + 2u] = argb; fb_r3[xoff + 3u] = argb;
            }
        }
    }
    if (out_ae_word) *out_ae_word = silo_cam_compute_frame_luma(sum_luma, samples);
    return 1;
}

static uint32_t cam_count_dma_nonzero(void) {
    if (g_hw.is_qemu_virt) return 0u;
    el2_dcache_civac_range(CAM_DMA_BASE, 4096ULL);
    volatile uint32_t * p = (volatile uint32_t *)(uintptr_t)CAM_DMA_BASE;
    uint32_t nz = 0u;
    for (uint32_t i = 0u; i < 1024u; i++) {
        if (p[i] != 0u) nz++;
    }
    return nz;
}

static void cam_live_arm_s2mpu(void) {
    for (uint64_t w = 0; w < 2048ULL; w++) {
        g_cam_smpt_64k[w] = (uint32_t)silo_cam_csis_build_smpt_word(
            CAM_DMA_BASE >> 30, w, CAM_DMA_BASE, 0x00400000ULL);
    }
    el2_dcache_clean_range((uint64_t)(uintptr_t)g_cam_smpt_64k, sizeof(g_cam_smpt_64k));
    g_cam_s2mpu_res = silo_cam_csis_s2mpu_cage(
        CAM_DMA_BASE, 0x00400000ULL, (uint64_t)(uintptr_t)g_cam_smpt_64k, 1u);
}

static void cam_live_enter(uint32_t sensor_sel, uint32_t test_pat, uint64_t * cam_sid_out) {
    g_cam_sensor_sel = sensor_sel ? 1u : 0u;
    g_cam_test_pat   = test_pat;

    /* 1. Power on S2MPG15 rails + SLG51002 + CIS_CLK (VCLK_QCH_DIS=0x06) + sensor resets */
    cam_stage_trace(1u);
    g_el2_safe_probe = 1u;
    g_cam_pmic_r     = silo_cam_hw_acpm_enable_rails();
    g_el2_safe_probe = 0u;

    cam_stage_trace(2u);
    g_el2_safe_probe = 1u;
    g_cam_slg_r      = silo_cam_hw_slg51002_init();
    g_el2_safe_probe = 0u;

    cam_stage_trace(3u);
    g_el2_safe_probe = 1u;
    uint64_t sens_r  = silo_cam_hw_probe_sensors();
    g_el2_safe_probe = 0u;

    if (cam_sid_out) *cam_sid_out = sens_r;
    g_cam_pmic_id  = (uint32_t)((g_cam_slg_r >> 32) & 0xFFFFFFu);
    g_cam_front_id = (uint32_t)((sens_r >> 20) & 0xFFFFu);
    g_cam_rear_id  = (uint32_t)(sens_r & 0xFFFFu);

    cam_stage_trace(4u);
    (void)silo_cam_sensor_enable_mclk(0u);
    (void)silo_cam_sensor_enable_mclk(1u);

    /* 2. SError-safe pd_ispfe power-on + EL3 TZPC restore + S2MPU 4 MiB camera cage + CSIS6 (or CSIS0) */
    uint32_t target_port = g_cam_sensor_sel ? 6u : 0u;
    cam_stage_trace(51u);
    g_el2_safe_probe = 1u;
    g_cam_csis_pon  = silo_cam_csis_power_on();
    g_el2_safe_probe = 0u;

    cam_stage_trace(52u);
    if ((g_cam_s2mpu_res >> 32) != 2ULL) {
        g_el2_safe_probe = 1u;
        cam_live_arm_s2mpu();
        g_el2_safe_probe = 0u;
    }

    cam_stage_trace(6u);
    g_el2_safe_probe = 1u;
    g_cam_csis_init = silo_cam_csis_init(cam_csis_mode_sel(target_port, g_cam_test_pat), 640u, 480u, CAM_DMA_BASE);
    g_cam_wdma_arm  = silo_cam_csis_wdma_arm(target_port, 640u, 480u, CAM_DMA_BASE);
    g_el2_safe_probe = 0u;

    cam_stage_trace(7u);
    if (!g_hw.is_qemu_virt) {
        volatile uint32_t * p = (volatile uint32_t *)(uintptr_t)CAM_DMA_BASE;
        for (uint32_t i = 0u; i < 96000u; i++) p[i] = 0u;
        el2_dcache_clean_range(CAM_DMA_BASE, 384000ULL);
    }

    /* 3. Start streaming on active sensor & snapshot active CSIS port non-destructively */
    g_cam_stream_res = silo_cam_sensor_start_stream(g_cam_sensor_sel, g_cam_test_pat);

    cam_stage_trace(8u);
    g_cam_mipi_dump  = silo_cam_sensor_dump_mipi_regs(g_cam_sensor_sel);
    g_cam_csis_port  = target_port;
    g_el2_safe_probe = 1u;
    g_cam_csis_act   = silo_cam_csis_diag_port(target_port);
    g_cam_wdma_st    = silo_cam_csis_wdma_status(target_port);
    g_el2_safe_probe = 0u;

    g_cam_live_on = 1u;
    cam_stage_trace(9u);
}

static void cam_live_leave(void) {
    if (!g_cam_live_on) return;
    g_el2_safe_probe = 1u;
    (void)silo_cam_sensor_stop_stream(0u);
    (void)silo_cam_sensor_stop_stream(1u);
    g_el2_safe_probe = 0u;
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    g_el2_safe_probe = 1u;
    (void)silo_cam_csis_power_off();
    (void)silo_cam_hw_power_off();
    g_el2_safe_probe = 0u;
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    g_cam_live_on   = 0u;
    g_cam_csis_stat = 0u;
}

static void cam_live_render_frame(int do_flush) {
    if (!g_cam_live_on) return;
    uint64_t sinfo = silo_cam_sensor_probe_info(g_cam_sensor_sel);
    uint32_t hw_fc = (uint32_t)((sinfo >> 40) & 0xFFu);
    g_el2_safe_probe = 1u;
    uint64_t pf    = silo_cam_csis_poll_frame(g_cam_csis_port);
    g_el2_safe_probe = 0u;
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    g_cam_csis_stat = (uint32_t)((pf >> 32) & 0xFFFFFFFFu);
    if (hw_fc != 0u) g_cam_frame_cnt = hw_fc;
    else             g_cam_frame_cnt++;

    uint32_t gain_sh = (g_cam_ae_word >> 8) & 3u;
    uint32_t bayer   = g_cam_sensor_sel ? 0u : 2u; /* IMX858 RGGB / S5KGNK GBRG */
    int real_dma = cam_blit_raw10_640x480_to_oled(CAM_DMA_BASE, bayer, gain_sh, &g_cam_ae_word);
    if (!real_dma) {
        (void)silo_cam_render_live_preview(640u, 480u, 64u, 472u, 1216u, 1216u,
                                           bayer, gain_sh, g_cam_frame_cnt);
        uint32_t luma = 96u + ((g_cam_frame_cnt * 7u) & 0x3Fu);
        g_cam_ae_word = silo_cam_compute_frame_luma((uint64_t)luma * 64ULL, 64u);
    }

    uint32_t hud_csis = (real_dma ? 0x80000000u : 0u) | ((g_cam_csis_port & 0xFu) << 24) |
                        (g_cam_csis_stat & 0xFFFFu);
    uint32_t mode_flags = (g_cam_sensor_sel ? 1u : 0u) | ((g_cam_test_pat & 0xFu) ? 2u : 0u) |
                          (real_dma ? 8u : 0u);
    (void)silo_cam_render_hud(g_cam_pmic_id, g_cam_rear_id, g_cam_front_id,
                              hud_csis, g_cam_frame_cnt, g_cam_ae_word, mode_flags);
    if (do_flush) fb_flush_rows(408u, 1504u);
    (void)silo_usb_poll(); usb_tx_drain_chunk();
}

static void cam_usb_diag_stream_test(uint64_t * cam_sid_out) {
    /* 1. Power on rails + SLG51002 + sensors + verbatim AOSP MCLK (VCLK_QCH_DIS=0x06) */
    g_cam_pmic_r    = silo_cam_hw_acpm_enable_rails();
    g_cam_slg_r     = silo_cam_hw_slg51002_init();
    uint64_t sens_r = silo_cam_hw_probe_sensors();
    if (cam_sid_out) *cam_sid_out = sens_r;
    g_cam_pmic_id  = (uint32_t)((g_cam_slg_r >> 32) & 0xFFFFFFu);
    g_cam_front_id = (uint32_t)((sens_r >> 20) & 0xFFFFu);
    g_cam_rear_id  = (uint32_t)(sens_r & 0xFFFFu);
    uint64_t mclk0 = silo_cam_sensor_enable_mclk(0u);
    uint64_t mclk1 = silo_cam_sensor_enable_mclk(1u);

    /* 2. Power on pd_ispfe + TZPC restore + S2MPU 4 MiB cage + init all 6 CSIS v8.1 ports */
    uint64_t pon = silo_cam_csis_power_on();
    g_cam_csis_pon = pon;
    cam_live_arm_s2mpu();
    uint64_t cci0 = cam_init_all_csis_ports(0u, 0u);
    g_cam_wdma_arm = silo_cam_csis_wdma_arm(0u, 640u, 480u, CAM_DMA_BASE);
    if (!g_hw.is_qemu_virt) {
        volatile uint32_t * p = (volatile uint32_t *)(uintptr_t)CAM_DMA_BASE;
        for (uint32_t i = 0u; i < 1024u; i++) p[i] = 0u;
        el2_dcache_clean_range(CAM_DMA_BASE, 4096ULL);
    }

    /* 3. Hunt matched CSIS6 modes: 4L-737M (0x16), 4L-393M (0x46), 2L-393M (0x56), 3T-CPHY (0x26) */
    static const uint32_t modes[4] = { 0x02u, 0x82u, 0xC2u, 0x12u };
    static const char * mnames[4]  = { "4L_737M", "4L_393M", "2L_393M", "3T_CPHY" };
    usb_push_str("CAM CSIS6 MATRIX:\n");
    usb_push_str("  PD_ISPFE="); usb_push_hex64(pon);
    usb_push_str(" S2MPU="); usb_push_hex64(g_cam_s2mpu_res);
    usb_push_str(" MCLK1="); usb_push_hex64(mclk1);
    usb_push_str(" WDMA="); usb_push_hex64(g_cam_wdma_arm); usb_push_str("\n");

    for (uint32_t m = 0u; m < 4u; m++) {
        uint64_t ci = silo_cam_csis_init(cam_csis_mode_sel(6u, modes[m]), 640u, 480u, CAM_DMA_BASE);
        g_cam_wdma_arm = silo_cam_csis_wdma_arm(6u, 640u, 480u, CAM_DMA_BASE);
        uint64_t st = silo_cam_sensor_start_stream(1u, modes[m]);
        uint64_t md = silo_cam_sensor_dump_mipi_regs(1u);
        (void)el2_delay_ms(80ULL);
        uint64_t ct = silo_cam_csis_dump_ctrl(6u);
        uint32_t dbg5 = silo_cam_csis_read_reg(0x1C1032F0ULL);
        uint32_t dbg7 = silo_cam_csis_read_reg(0x1C1038F0ULL);
        uint64_t dg = silo_cam_csis_diag_port(6u); /* non-destructive BEFORE poll_frame! */
        uint64_t pf = silo_cam_csis_poll_frame(6u);
        uint64_t wd = silo_cam_csis_wdma_status(6u);
        uint32_t nz = cam_count_dma_nonzero();
        (void)silo_cam_sensor_stop_stream(1u);
        usb_push_str("  CSIS6 "); usb_push_str(mnames[m]);
        usb_push_str(" CI="); usb_push_hex64(ci);
        usb_push_str(" CTRL6="); usb_push_hex64(ct);
        usb_push_str(" DBG5/7="); usb_push_hex64(((uint64_t)dbg5 << 32) | (uint64_t)dbg7);
        usb_push_str(" ST="); usb_push_hex64(st);
        usb_push_str(" MD="); usb_push_hex64(md);
        usb_push_str(" DIAG6="); usb_push_hex64(dg);
        usb_push_str(" PF6="); usb_push_hex64(pf);
        usb_push_str(" WD6="); usb_push_hex64(wd);
        usb_push_str(" NZ="); usb_push_dec(nz); usb_push_str("\n");
    }
    (void)mclk0; (void)cci0;
    g_cam_live_on = 1u;
}

static void cam_scm1_ensure_powered(void) {
    if (!g_cam_live_on) {
        cam_stage_trace(11u);
        g_el2_safe_probe = 1u;
        g_cam_pmic_r     = silo_cam_hw_acpm_enable_rails();
        g_el2_safe_probe = 0u;
        cam_stage_trace(12u);
        g_el2_safe_probe = 1u;
        g_cam_slg_r      = silo_cam_hw_slg51002_init();
        g_el2_safe_probe = 0u;
        cam_stage_trace(13u);
        g_el2_safe_probe = 1u;
        uint64_t sens_r  = silo_cam_hw_probe_sensors();
        g_el2_safe_probe = 0u;
        g_cam_pmic_id    = (uint32_t)((g_cam_slg_r >> 32) & 0xFFFFFFu);
        g_cam_front_id   = (uint32_t)((sens_r >> 20) & 0xFFFFu);
        g_cam_rear_id    = (uint32_t)(sens_r & 0xFFFFu);
        cam_stage_trace(14u);
        (void)silo_cam_sensor_enable_mclk(0u);
        (void)silo_cam_sensor_enable_mclk(1u);
        cam_stage_trace(15u);
        g_el2_safe_probe = 1u;
        g_cam_csis_pon   = silo_cam_csis_power_on();
        g_el2_safe_probe = 0u;
        cam_stage_trace(16u);
        if ((g_cam_s2mpu_res >> 32) != 2ULL) {
            g_el2_safe_probe = 1u;
            cam_live_arm_s2mpu();
            g_el2_safe_probe = 0u;
        }
        cam_stage_trace(17u);
        g_el2_safe_probe = 1u;
        g_cam_csis_init  = cam_init_all_csis_ports(0u, 0u);
        g_el2_safe_probe = 0u;
        cam_stage_trace(18u);
        g_el2_safe_probe = 1u;
        g_cam_wdma_arm   = silo_cam_csis_wdma_arm(0u, 640u, 480u, CAM_DMA_BASE);
        g_el2_safe_probe = 0u;
        (void)silo_usb_poll(); usb_tx_drain_chunk();
        g_cam_live_on    = 1u;
    }
}

static void cam_scm1_handle_complete(uint32_t flen) {
    uint64_t v = silo_cam_scm1_validate_rx(flen);
    if (!(v >> 63)) return;
    uint32_t cmd  = (uint32_t)(v & 0xFFu);
    uint32_t seq  = (uint32_t)((v >> 8) & 0xFFu);
    uint32_t arg0 = silo_cam_scm1_rx_arg0(flen);
    uint32_t arg1 = silo_cam_scm1_rx_arg1(flen);
    uint64_t tx_len = 0ULL;

    if (cmd == 1u) { /* CM_CMD_PROBE -> (rails, slg, pd_ispfe, rear_w, front_w, diag6) */
        cam_scm1_ensure_powered();
        uint64_t r_w = silo_cam_sensor_probe_info(0u);
        uint64_t f_w = silo_cam_sensor_probe_info(1u);
        g_el2_safe_probe = 1u;
        uint64_t dg6 = silo_cam_csis_diag_port(6u);
        g_el2_safe_probe = 0u;
        tx_len = silo_cam_scm1_build_ack48(0x81u, seq, g_cam_pmic_r, g_cam_slg_r,
                                           g_cam_csis_pon, r_w, f_w, dg6);
    } else if (cmd == 2u) { /* CM_CMD_STREAM -> (mclk, stream_w, csis_init, csis_poll, diag_port, wdma_bytes) */
        uint32_t sel  = arg0 & 1u;
        uint32_t pat  = (arg0 >> 8) & 0xFFu;
        uint32_t stop = (arg0 >> 16) & 1u;
        cam_scm1_ensure_powered();
        if (stop) {
            uint32_t ok = silo_cam_sensor_stop_stream(sel);
            tx_len = silo_cam_scm1_build_ack48(0x82u, seq, 0ULL, (uint64_t)ok, 0ULL, 0ULL, 0ULL, 0ULL);
        } else {
            uint32_t p_use = sel ? 6u : 0u; /* Front IMX858 -> CSIS6 (0x1C0A0000) live-verified! */
            g_cam_last_stage = 9u;
            uint64_t mclk = silo_cam_sensor_enable_mclk(sel);
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            g_cam_sensor_sel = sel;
            g_cam_test_pat   = pat;
            g_cam_last_stage = 10u;
            g_el2_safe_probe = 1u;
            uint64_t ci = silo_cam_csis_init(cam_csis_mode_sel(p_use, pat), 640u, 480u, CAM_DMA_BASE);
            g_el2_safe_probe = 0u;
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            g_el2_safe_probe = 1u;
            g_cam_wdma_arm = silo_cam_csis_wdma_arm(p_use, 640u, 480u, CAM_DMA_BASE);
            g_el2_safe_probe = 0u;
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            if (!g_hw.is_qemu_virt) {
                volatile uint32_t * p = (volatile uint32_t *)(uintptr_t)CAM_DMA_BASE;
                for (uint32_t i = 0u; i < 96000u; i++) p[i] = 0u;
                el2_dcache_clean_range(CAM_DMA_BASE, 384000ULL);
            }
            g_cam_last_stage = 11u;
            uint64_t st  = silo_cam_sensor_start_stream(sel, pat);
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            g_cam_mipi_dump = silo_cam_sensor_dump_mipi_regs(sel);
            (void)el2_delay_ms(80ULL);
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            g_cam_last_stage = 12u;
            g_el2_safe_probe = 1u;
            uint64_t dg  = silo_cam_csis_diag_port(p_use); /* non-destructive BEFORE poll_frame! */
            uint64_t pf  = silo_cam_csis_poll_frame(p_use);
            g_cam_wdma_st = silo_cam_csis_wdma_status(p_use);
            g_el2_safe_probe = 0u;
            uint64_t nzb = (uint64_t)cam_count_dma_nonzero() * 4ULL;
            g_cam_csis_init  = ci;
            g_cam_csis_act   = dg;
            g_cam_csis_port  = p_use;
            g_cam_stream_res = st;
            tx_len = silo_cam_scm1_build_ack48(0x82u, seq, mclk, st, ci, pf, dg, nzb);
        }
    } else if (cmd == 3u) { /* CM_CMD_REG_RD: arg0 = sel | (width<<8) | (reg16<<16) */
        cam_scm1_ensure_powered();
        uint32_t sel   = arg0 & 1u;
        uint32_t width = (arg0 >> 8) & 0xFFu;
        uint32_t reg16 = (arg0 >> 16) & 0xFFFFu;
        uint64_t r     = silo_cam_sensor_read_reg(sel, reg16, width);
        uint32_t ok    = (r >> 63) ? 1u : 0u;
        uint32_t meta  = (sel << 24) | (width << 16) | reg16;
        uint32_t val   = (ok << 31) | (uint32_t)(r & 0xFFFFu);
        tx_len = silo_cam_scm1_build_ack8(0x83u, seq, meta, val);
    } else if (cmd == 4u) { /* CM_CMD_REG_WR: arg0 = sel | (width<<8) | (reg16<<16), arg1 = val16 */
        cam_scm1_ensure_powered();
        uint32_t sel   = arg0 & 1u;
        uint32_t width = (arg0 >> 8) & 0xFFu;
        uint32_t reg16 = (arg0 >> 16) & 0xFFFFu;
        uint32_t val16 = arg1 & 0xFFFFu;
        uint32_t ok    = silo_cam_sensor_write_reg(sel, reg16, val16, width);
        uint64_t rb    = silo_cam_sensor_read_reg(sel, reg16, width);
        uint32_t meta  = (sel << 24) | (width << 16) | reg16;
        uint32_t res   = (((uint32_t)(rb & 0xFFFFu)) << 16) | (ok & 0xFFFFu);
        tx_len = silo_cam_scm1_build_ack8(0x84u, seq, meta, res);
    } else if (cmd == 5u) { /* CM_CMD_DUMP_FRAME: arg0 = off, arg1 = clen (<=480) */
        uint32_t off  = arg0;
        uint32_t clen = arg1 & 0xFFFFu;
        if (clen > 480u) clen = 480u;
        if (off >= 0x00400000u) clen = 0u;
        else if (off + clen > 0x00400000u) clen = 0x00400000u - off;
        if (!g_hw.is_qemu_virt && clen > 0u) {
            el2_dcache_civac_range((CAM_DMA_BASE + (uint64_t)off) & ~63ULL, (uint64_t)((clen + 127u) & ~63u));
            const volatile uint8_t * raw = (const volatile uint8_t *)(uintptr_t)(CAM_DMA_BASE + (uint64_t)off);
            for (uint32_t i = 0u; i < clen; i++) (void)el2_net_tx_write8(16u + i, (uint32_t)raw[i]);
        } else {
            for (uint32_t i = 0u; i < clen; i++) (void)el2_net_tx_write8(16u + i, 0u);
        }
        tx_len = silo_cam_scm1_finalize_dump(seq, off, clen, 0u);
    } else if (cmd == 6u) { /* CM_CMD_SWEEP_CPHY: arg0 = hsSettle | calMode<<8 | autoMode<<16 | t3Prebegin<<24 */
        static uint32_t s_sw_inited = 0u, s_sw_auto = 0xFFFFFFFFu, s_sw_preb = 0xFFFFFFFFu;
        uint32_t hs_settle = arg0 & 0xFFu;
        uint32_t cal_mode  = (arg0 >> 8) & 0xFFu;
        uint32_t auto_mode = (arg0 >> 16) & 0xFFu;
        uint32_t prebegin  = (arg0 >> 24) & 0xFFu;
        if (!g_cam_live_on) s_sw_inited = 0u;
        cam_scm1_ensure_powered();
        if (!s_sw_inited) {
            (void)silo_cam_sensor_enable_mclk(1u);
            g_el2_safe_probe = 1u;
            (void)silo_cam_csis_init(0x26u, 640u, 480u, CAM_DMA_BASE);
            (void)silo_cam_csis_wdma_arm(6u, 640u, 480u, CAM_DMA_BASE);
            g_el2_safe_probe = 0u;
            (void)silo_cam_sensor_start_stream(1u, 0x12u | (auto_mode ? 0x20u : 0u));
            if (!auto_mode && prebegin != 0u) {
                (void)silo_cam_sensor_set_cphy_timing(1u, 0u, prebegin, 0u);
            }
            s_sw_inited = 1u;
            s_sw_auto = auto_mode;
            s_sw_preb = prebegin;
        } else if (auto_mode != s_sw_auto || prebegin != s_sw_preb) {
            (void)silo_cam_sensor_set_cphy_timing(1u, auto_mode, prebegin, 0u);
            s_sw_auto = auto_mode;
            s_sw_preb = prebegin;
        }
        g_el2_safe_probe = 1u;
        uint64_t diag = silo_cam_csis_cphy_set_settle(6u, hs_settle, cal_mode);
        g_el2_safe_probe = 0u;
        g_cam_csis_act = diag;
        g_cam_csis_port = 6u;
        tx_len = silo_cam_scm1_build_ack8(0x86u, seq, (uint32_t)(diag & 0xFFFFFFFFULL),
                                          (uint32_t)(diag >> 32));
    } else if (cmd == 7u) { /* CM_CMD_CSIS_RD: 4B arg0 = addr32 -> 8B (addr32 | val32) */
        cam_scm1_ensure_powered();
        g_el2_safe_probe = 1u;
        uint32_t v = silo_cam_csis_read_reg((uint64_t)arg0);
        g_el2_safe_probe = 0u;
        tx_len = silo_cam_scm1_build_ack8(0x87u, seq, arg0, v);
    } else if (cmd == 8u) { /* CM_CMD_CSIS_WR: 8B (arg0 = addr32, arg1 = val32) -> 8B (ok | readback) */
        cam_scm1_ensure_powered();
        g_el2_safe_probe = 1u;
        uint32_t rc = silo_cam_csis_write_reg(arg0, arg1);
        uint32_t rb = (rc == 0u) ? silo_cam_csis_read_reg((uint64_t)arg0) : 0xFFFFFFFFu;
        g_el2_safe_probe = 0u;
        tx_len = silo_cam_scm1_build_ack8(0x88u, seq, (rc == 0u && rb != 0xDEADFA17u) ? 1u : 0u, rb);
    }

    if (tx_len > 0ULL && tx_len <= 512ULL) {
        for (uint32_t i = 0u; i < (uint32_t)tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    }
}

uint32_t el2_hw_read32(uint64_t addr) {
    if (g_hw.is_qemu_virt) {
        /* Mock WDT + HSI2C + GPIO_ALIVE + UFS in QEMU pre-flight */
        if (addr == 0x108D0024ULL) return 0x0080u; /* TRANS_DONE */
        if (addr == 0x108D0030ULL) return 0x0000u; /* RX_FIFO not empty */
        if (addr == 0x108D0038ULL) return 0x004Au; /* dummy 0x4A */
        if (addr == 0x154D0084ULL) return 0x0003u; /* GPA4DAT: Power+VolDown released */
        if (addr == 0x154D00A4ULL) return 0x0004u; /* GPA6DAT: VolUp released */
        if (addr == 0x13200008ULL) return 0x0310u; /* UFS VER 3.1 */
        if (addr == 0x13200030ULL) return 0x000Bu; /* UFS HCS: DP+UTRLRDY+UCRDY */
        if (addr == 0x13200034ULL) return 0x0001u; /* UFS HCE=1 */
        if (addr == 0x1121C120ULL) return 0x5533330Au; /* DWC3 GSNPSID mock */
        if (addr == 0x1121C70CULL) return 0x00400000u; /* DSTS: DEVCTRLHLT=1, HS */
        if (addr == 0x1121C704ULL) return 0x00000000u; /* DCTL: CSFTRST cleared */
        if (addr >= 0x1121C800ULL && addr <= 0x1121C8FCULL) return 0x00000000u; /* DEPCMD: CMDACT=0 */
        /* Mock xHCI capability registers (0x11210000..0x11210018) in QEMU pre-flight */
        if (addr == 0x11210000ULL) return 0x01100020u; /* xHCI v1.10, CAPLENGTH=0x20 */
        if (addr == 0x11210004ULL) return 0x02000120u; /* HCSPARAMS1: 2 ports, 32 slots */
        if (addr == 0x11210010ULL) return 0x00400005u; /* HCCPARAMS1: AC64=1, CSZ=1, xECP=0x40 */
        if (addr == 0x11210014ULL) return 0x00000400u; /* DBOFF=0x400 */
        if (addr == 0x11210018ULL) return 0x00000440u; /* RTSOFF=0x440 */
        /* Mock hsi2c_9 (CS40L26A @ 0x43) in QEMU pre-flight */
        if (addr == 0x10C90024ULL) return 0x0080u; /* TRANS_DONE */
        if (addr == 0x10C90030ULL) return 0x0000u; /* RX_FIFO not empty */
        if (addr == 0x10C90038ULL) {
            static const uint8_t mock_devid[4] = { 0x00, 0x40, 0xA2, 0x60 };
            static uint32_t hapt_rx_idx = 0;
            return mock_devid[(hapt_rx_idx++) & 3u];
        }
        /* Mock spi_19 (Dual CS35L41 @ CS0/CS1) in QEMU pre-flight: 10-byte frames */
        if (addr == 0x111C0014ULL) return g_qemu_spi19_rx_rdy ? (1u << 15) : 0u;
        if (addr == 0x111C001CULL) {
            static const uint8_t mock_devid[10] = { 0,0,0,0, 0,0, 0x00, 0x03, 0x5A, 0x40 };
            static const uint8_t mock_revid[10] = { 0,0,0,0, 0,0, 0x00, 0x00, 0x00, 0xB2 };
            static uint32_t spi19_rx_cnt = 0;
            g_qemu_spi19_rx_rdy = 0;
            uint32_t frame = (spi19_rx_cnt / 10u) & 1u;
            uint32_t idx   = (spi19_rx_cnt++) % 10u;
            return frame == 0u ? mock_devid[idx] : mock_revid[idx];
        }
        /* Mock Camera PMU_ALIVE & CMU_PERIC0 & hsi2c_4 (SLG51002) in QEMU pre-flight */
        if (addr == 0x15462484ULL) return g_qemu_ispfe_status; /* pd_ispfe OFF at boot, ON via SMC */
        if (addr == 0x1C040000ULL || addr == 0x1C050000ULL) return 0x08000000u; /* CSIS v8.0 */
        if ((addr & 0xFFF00FFFULL) == 0x1C000700ULL &&
            addr >= 0x1C040700ULL && addr <= 0x1C0B0700ULL) return 0x000000F1u; /* CSIS DPHY HS active */
        if (addr == 0x1080208CULL) return 0x00200000u; /* CMU_PERIC0 USI4_PCLK enabled */
        if (addr == 0x108B0024ULL) return 0x0080u;     /* hsi2c_4 TRANS_DONE */
        if (addr == 0x108B0030ULL) return 0x0000u;     /* hsi2c_4 RX_FIFO not empty */
        if (addr == 0x108B0038ULL) return 0x0051u;     /* SLG51002 mock chip byte */
        /* Mock SiloNet / Wi-Fi PCIe1 / Modem PCIe0 PMU & PCIe link registers in QEMU pre-flight */
        if (addr == 0x15462A84ULL) return 0x0000000Fu; /* HSI0_STATUS: ON */
        if (addr == 0x15462B04ULL) return 0x0000000Fu; /* HSI1_STATUS: ON */
        if (addr == 0x15463EC4ULL) return g_qemu_pcie0_phy; /* PCIE0 (Modem) PHY: 0 at boot, released via el2_smc4 */
        if (addr == 0x15463EC8ULL) return g_qemu_pcie1_phy; /* PCIE1 (Wi-Fi) PHY: 0 at boot, released via el2_smc4 */
        /* Mock PCIe1 (BCM4390 Wi-Fi 7) bring-up registers */
        if (addr == 0x1315C734ULL) return 0x00000004u; /* UDBG EXT_PLL_LOCK */
        if (addr == 0x13160A80ULL) return 0x00000001u; /* PHY PLL_LOCK */
        if (addr == 0x131615C0ULL) return 0x00000010u; /* PHY CDR_LOCK */
        if (addr == 0x1316140CULL) return 0x00000080u; /* PHY OC_DONE */
        if (addr == 0x131202C8ULL) return 0x00000011u; /* ELBI_RDLH_LINKUP: S_L0 */
        if (addr == 0x13700004ULL || addr == 0x13700204ULL || addr == 0x13700404ULL) return 0x80000000u; /* iATU OB0/1/2 ENABLE */
        if (addr == 0x60FFE000ULL) return 0x443814E4u; /* Broadcom BCM4390 VID:DID */
        if (addr == 0x60FFE004ULL) return 0x00100006u; /* PCI_COMMAND: MEM | BUS_MASTER */
        if (addr == 0x60FFE008ULL) return 0x02800005u; /* Network Controller Class / Rev */
        if (addr == 0x60FFE010ULL) return g_qemu_bar0_reg;
        if (addr == 0x60FFE018ULL) return g_qemu_bar2_reg;
        if (addr == 0x60FFE080ULL) return g_qemu_bar0_win;
        if (addr >= 0x60000000ULL && addr <= 0x60000FFCULL) {
            uint32_t off = (uint32_t)(addr - 0x60000000ULL);
            if (g_qemu_bar0_win == 0x18000000u) {
                if (off == 0x00u) return 0x00124390u; /* ChipCommon CHIPID = BCM4390 */
                if (off == 0x04u) return 0x12345678u; /* ChipCommon CAPS */
                if (off == 0xFCu) return 0x18001000u; /* ChipCommon EROM_PTR */
            } else if (g_qemu_bar0_win == 0x18001000u) {
                /* Tiny valid Broadcom AXI EROM: ChipCommon 0x800 + PCIe2 0x83C + ARMCA7 0x847 + D11 0x812 + END */
                static const uint32_t mock_erom[13] = {
                    0x4BF80001u, 0x00000103u, 0x18000005u, /* ChipCommon (0x800) @ 0x18000000 */
                    0x4BF83C01u, 0x00000103u, 0x18003005u, /* PCIe2      (0x83C) @ 0x18003000 */
                    0x4BF84701u, 0x00000103u, 0x18002005u, /* ARMCA7     (0x847) @ 0x18002000 */
                    0x4BF81201u, 0x00000103u, 0x18001005u, /* D11 MAC    (0x812) @ 0x18001000 */
                    0x0000000Fu                            /* EROM END */
                };
                uint32_t idx = off >> 2;
                return (idx < 13u) ? mock_erom[idx] : 0x0000000Fu;
            }
            return 0u;
        }
        if (addr == 0x60400000ULL) return 0xEA000000u; /* BAR2 TCM[0] mock */
        if (addr == 0x607FFFFCULL) return 0x001F8000u; /* BAR2 TCM[4MiB-4] shared_addr mock */
        /* Mock PCIe0 (Exynos 5400 5G Modem) bring-up registers */
        if (addr == 0x12002068ULL) return 0x00200000u; /* CMU_HSI1 DBI_ACLK */
        if (addr == 0x154E0004ULL) return 0x00000000u; /* gpa5: CP_ACTIVE=0 */
        if (addr == 0x1213C704ULL) return 0x00000008u; /* PCIE0 UDBG EXT_PLL_LOCK */
        if (addr == 0x12140A80ULL) return 0x00000001u; /* PCIE0 PHY PLL_LOCK */
        if (addr == 0x121002C8ULL) return 0x00000011u; /* PCIE0 ELBI_RDLH_LINKUP: S_L0 */
        if (addr == 0x12700004ULL || addr == 0x12700104ULL ||
            addr == 0x12700204ULL || addr == 0x12700404ULL) return 0x80000000u; /* PCIE0 iATU CR2 ENABLE */
        if (addr == 0x40FFE000ULL) return 0x5400144Du; /* Samsung Exynos 5400 VID:DID */
        if (addr == 0x40FFE008ULL) return 0x0D000001u; /* Wireless Controller Class/Rev */
        if (addr == 0x40FFE010ULL) return g_qemu_mbar0_reg; /* BAR0 64 KiB mock */
        if (addr == 0x40FFE050ULL) return 0x00800005u; /* EP 64-bit MSI Cap ID 0x05 */
        if (addr == 0x40000000ULL) return 0x00000000u; /* Exynos 5400 BAR0 Doorbell */
        if (addr == 0x40009200ULL) return 0x54000001u; /* Exynos 5400 BAR0 Boot ROM diag0 */
        uint64_t s2_off = addr & 0xFFFFULL;
        uint64_t s2_base = addr & ~0xFFFFULL;
        if (s2_base == 0x11070000ULL || s2_base == 0x12090000ULL ||
            s2_base == 0x131F0000ULL || s2_base == 0x19870000ULL ||
            s2_base == 0x1C140000ULL || s2_base == 0x1C180000ULL ||
            s2_base == 0x1C1C0000ULL) {
            if (s2_off == 0x0060ULL) return 0x90000001u; /* S2MPU v9 */
            if (s2_off == 0x0064ULL) return 0x00000040u; /* INFO: 64 sets */
            if (s2_off == 0x0100ULL) return 0x00000008u; /* NUM_CONTEXT = 8 */
            if (s2_off == 0x0050ULL) return 0x000000FFu; /* PROT_EN all VIDs */
            return 0;
        }
        return 0;
    }
    if (!mmio_window_allowed(addr)) {
        if (g_el2_safe_probe) return 0xDEADFA17u;
#if SILO_DEBUG_CRASH_GUARD
        g_guard_mmio_addr = addr;
        if (el2_guard_is_active()) {
            el2_debug_trigger_udf();
            return 0xDEADFA17u;
        }
        el2_panic_ext(0xBAD00001ULL, (uint64_t)(uintptr_t)__builtin_return_address(0),
                      addr, 0ULL, 0ULL, 3ULL);
        return 0xDEADFA17u;
#else
        con_puts_col(FB_RED, "[EL2/SILO] MMIO VIOLATION read32 addr=");
        con_puthex(addr); con_puts("\n");
        con_puts_col(FB_AMBER, "[EL2/SILO] Auto-recovering to Fastboot in 2.5s...\n");
        fb_flush();
        (void)el2_delay_ms(2500ULL);
        (void)silo_reboot_to_fastboot();
        (void)el2_smc4_raw(0x84000009ULL, 0ULL, 0ULL, 0ULL);
        for (;;) __asm__ __volatile__("wfe");
#endif
    }
    if (g_el2_safe_probe) return el2_probe_read32(addr);
    if (addr >= 0x84200000ULL && addr <= 0x84200FFCULL) {
        el2_dcache_civac_range(addr & ~63ULL, 64ULL);
    }
    uint32_t v = *(volatile uint32_t *)(uintptr_t)addr;
    __asm__ __volatile__("dsb sy" ::: "memory");
    return v;
}

lean_obj_res el2_hw_write32(uint64_t addr, uint32_t val) {
    if (g_hw.is_qemu_virt) {
        if (addr == 0x111C0018ULL) g_qemu_spi19_rx_rdy = 1;
        else if (addr == 0x60FFE010ULL) g_qemu_bar0_reg = (val == 0xFFFFFFFFu) ? 0xFFFF8004u : ((val & ~0x7FFFu) | 4u);
        else if (addr == 0x60FFE018ULL) g_qemu_bar2_reg = (val == 0xFFFFFFFFu) ? 0xFFC00004u : ((val & ~0x3FFFFFu) | 4u);
        else if (addr == 0x60FFE080ULL) g_qemu_bar0_win = val;
        else if (addr == 0x40FFE010ULL) g_qemu_mbar0_reg = (val == 0xFFFFFFFFu) ? 0xFFFF0004u : ((val & ~0xFFFFu) | 4u);
        return lean_box(0);
    }
    if (!mmio_window_allowed(addr)) {
        if (g_el2_safe_probe) return lean_box(0);
#if SILO_DEBUG_CRASH_GUARD
        g_guard_mmio_addr = addr;
        if (el2_guard_is_active()) {
            el2_debug_trigger_udf();
            return lean_box(0);
        }
        el2_panic_ext(0xBAD00002ULL, (uint64_t)(uintptr_t)__builtin_return_address(0),
                      addr, (uint64_t)val, 0ULL, 3ULL);
        return lean_box(0);
#else
        con_puts_col(FB_RED, "[EL2/SILO] MMIO VIOLATION write32 addr=");
        con_puthex(addr); con_puts("\n");
        con_puts_col(FB_AMBER, "[EL2/SILO] Auto-recovering to Fastboot in 2.5s...\n");
        fb_flush();
        (void)el2_delay_ms(2500ULL);
        (void)silo_reboot_to_fastboot();
        (void)el2_smc4_raw(0x84000009ULL, 0ULL, 0ULL, 0ULL);
        for (;;) __asm__ __volatile__("wfe");
#endif
    }
    if (g_el2_safe_probe) { (void)el2_probe_write32(addr, val); return lean_box(0); }
    *(volatile uint32_t *)(uintptr_t)addr = val;
    __asm__ __volatile__("dsb sy" ::: "memory");
    if (addr >= 0x84200000ULL && addr <= 0x84200FFCULL) {
        el2_dcache_civac_range(addr & ~63ULL, 64ULL);
    }
    return lean_box(0);
}

/* Precise ARM64 Generic Timer delay (cntpct_el0 / cntfrq_el0; 0-cost in QEMU) */
lean_obj_res el2_delay_ms(uint64_t ms) {
    if (g_hw.is_qemu_virt || ms == 0) return lean_box(0);
    if (ms > 10000ULL) ms = 10000ULL;
    uint64_t freq = 0, t0 = 0, now = 0;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(freq));
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(t0));
    if (freq == 0) freq = 24576000ULL;
    uint64_t ticks = (freq / 1000ULL) * ms;
    do {
        __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
    } while ((now - t0) < ticks);
    return lean_box(0);
}

/* ============================================================================
 * Hardware Boundary called by SiloEl2.lean
 * ============================================================================ */
uint64_t el2_device_copy_word(uint64_t offset) {
    if ((offset & 7ULL) != 0 || offset + 8ULL > SHARED_REGION_SIZE) return 0;
    uint64_t addr = g_shared_base + offset;
    el2_dcache_civac_range(addr, 8);
    volatile uint64_t * p = (volatile uint64_t *)(uintptr_t)addr;
    uint64_t val = *p;
    __asm__ __volatile__("dmb ish" ::: "memory");
    return val;
}

lean_obj_res el2_device_write_word(uint64_t offset, uint64_t val) {
    if ((offset & 7ULL) != 0 || offset + 8ULL > SHARED_REGION_SIZE) return lean_box(0);
    uint64_t addr = g_shared_base + offset;
    volatile uint64_t * p = (volatile uint64_t *)(uintptr_t)addr;
    *p = val;
    el2_dcache_clean_range(addr, 8);
    return lean_box(0);
}

lean_obj_res el2_uart_puts_tag(uint64_t tag, uint64_t a, uint64_t b) {
    switch (tag) {
    case 101:
        con_puts_col(FB_AMBER, "[EL1/BLOB-VM] Booted at CurrentEL=");
        con_putdec(a);
        con_puts("\n");
        break;
    case 102:
        con_puts_col(a ? FB_GREEN : FB_RED,
            a ? "[EL1/BLOB-VM] Test 1 PASS: Stage-2 blocked EL2 RAM read!\n\n"
              : "[EL1/BLOB-VM] Test 1 FAIL!\n\n");
        break;
    case 103:
        con_puts_col(a ? FB_GREEN : FB_RED,
            a ? "[EL1/BLOB-VM] Test 2 PASS: Forbidden SMC denied!\n\n"
              : "[EL1/BLOB-VM] Test 2 FAIL!\n\n");
        break;
    case 104:
        con_puts_col(a ? FB_GREEN : FB_RED,
            a ? "[EL1/BLOB-VM] Test 3 PASS: Modem SMS -> ACK_BEEP!\n\n"
              : "[EL1/BLOB-VM] Test 3 FAIL!\n\n");
        break;
    case 105:
        con_puts_col(a ? FB_GREEN : FB_RED,
            a ? "[EL1/BLOB-VM] Test 4 PASS: Camera 1080p frame ACKed!\n\n"
              : "[EL1/BLOB-VM] Test 4 FAIL!\n\n");
        break;
    case 106:
        con_puts_col(a ? FB_GREEN : FB_RED,
            a ? "[EL1/BLOB-VM] Test 5 PASS: @[secret] vault CT verified!\n\n"
              : "[EL1/BLOB-VM] Test 5 FAIL!\n\n");
        break;
    case 1:
        con_puts_col(FB_CYAN, "[EL2/SILO] Lean HVC(MODEM_SMS) magic=");
        con_puthex(a); con_puts(" len="); con_putdec(b); con_puts("\n");
        break;
    case 11:
        con_puts_col(FB_CYAN, "[EL2/SILO] Valid SMS sender=");
        con_puthex(a); con_puts(" -> ACK_BEEP\n");
        break;
    case 2:
        con_puts_col(FB_CYAN, "[EL2/SILO] Lean HVC(CAMERA_FRAME) magic=");
        con_puthex(a); con_puts(" bytes="); con_putdec(b); con_puts("\n");
        break;
    case 22:
        con_puts_col(FB_CYAN, "[EL2/SILO] Accepted ");
        con_putdec(a); con_puts("x"); con_putdec(b); con_puts(" frame\n");
        break;
    case 3:
        con_puts_col(FB_CYAN, "[EL2/SILO] Lean @[secret] CT verify -> ");
        con_puts(a ? "MATCH (1)" : "REJECT (0)");
        con_puts(" [wiped "); con_putdec(total_secret_bytes_wiped); con_puts(" B]\n");
        break;
    case 4:
        con_puts_col(FB_GREEN, "[EL2/SILO] Blob VM finished: ");
        con_putdec(a); con_puts("/5 passed\n");
        break;
    default:
        break;
    }
    return lean_box(0);
}

/* ============================================================================
 * Dynamic Stage-2 Page Tables (works at ANY 39-bit DRAM address!)
 * ============================================================================ */
static uint64_t s2_l1[512] __attribute__((aligned(4096)));
static uint64_t s2_l2_ram[512] __attribute__((aligned(4096)));

#define S2_DESC_BLOCK   0x1ULL
#define S2_DESC_TABLE   0x3ULL
#define S2_MEMATTR_NORM (0xFULL << 2)
#define S2_AP_RW        (0x3ULL << 6)
#define S2_SH_INNER     (0x3ULL << 8)
#define S2_AF           (1ULL << 10)
#define S2_XN           (1ULL << 54)

static void build_stage2_from_lean_policy(void) {
    memset(s2_l1, 0, sizeof(s2_l1));
    memset(s2_l2_ram, 0, sizeof(s2_l2_ram));

    uint64_t l1_idx = (g_arena_base >> 30) & 0x1FFULL;
    uint64_t l1_base = g_arena_base & ~0x3FFFFFFFULL;
    uint64_t base_l2 = (g_arena_base - l1_base) >> 21;

    /* Only map the 1 GiB slot containing our dynamic arena; ALL other MMIO/FB/RAM is UNMAPPED! */
    s2_l1[l1_idx] = ((uint64_t)(uintptr_t)s2_l2_ram) | S2_DESC_TABLE;

    uint64_t unmapped_cnt = 0, shared_cnt = 0, guest_cnt = 0;
    for (uint64_t i = 0; i < 512; i++) {
        uint64_t pa = l1_base + (i << 21);
        uint64_t perm = (i >= base_l2) ? silo_stage2_policy(i - base_l2) : 0;
        if (perm == 0) {
            s2_l2_ram[i] = 0;
            unmapped_cnt++;
        } else if (perm == 1) {
            s2_l2_ram[i] = pa | S2_DESC_BLOCK | S2_MEMATTR_NORM | S2_AP_RW | S2_SH_INNER | S2_AF | S2_XN;
            shared_cnt++;
        } else if (perm == 2) {
            s2_l2_ram[i] = pa | S2_DESC_BLOCK | S2_MEMATTR_NORM | S2_AP_RW | S2_SH_INNER | S2_AF;
            guest_cnt++;
        }
    }

    uint64_t mmfr0 = 0;
    __asm__ __volatile__("mrs %0, id_aa64mmfr0_el1" : "=r"(mmfr0));
    uint64_t pa_range = mmfr0 & 0x7ULL;
    if (pa_range > 5) pa_range = 5;

    el2_dcache_clean_range((uint64_t)(uintptr_t)s2_l1, sizeof(s2_l1));
    el2_dcache_clean_range((uint64_t)(uintptr_t)s2_l2_ram, sizeof(s2_l2_ram));
    uint64_t vtcr = (1ULL << 31) | (pa_range << 16) | (3ULL << 12) | (1ULL << 10) | (1ULL << 8) | (1ULL << 6) | 25ULL;
    el2_install_stage2((uint64_t)(uintptr_t)s2_l1, vtcr);

    con_puts("[EL2/SILO] Stage-2 L1["); con_putdec(l1_idx);
    con_puts("]: "); con_putdec(shared_cnt); con_puts(" shared, ");
    con_putdec(guest_cnt); con_puts(" guest, ");
    con_putdec(unmapped_cnt); con_puts(" UNMAPPED\n");
}

/* ============================================================================
 * EL2 Synchronous Trap Handler
 * ============================================================================ */
struct trap_frame {
    uint64_t x[31];
    uint64_t elr;
    uint64_t spsr;
    uint64_t pad;
};

static uint64_t traps_stage2_blocked = 0;
static uint64_t traps_smc_blocked = 0;
static uint64_t traps_hvc_handled = 0;

void el2_panic_ext(uint64_t esr, uint64_t elr, uint64_t far,
                   uint64_t lr, uint64_t sp, uint64_t vec_kind) {
#if SILO_DEBUG_CRASH_GUARD
    uint32_t rec_kind = (vec_kind == 3u) ? 3u : 4u;
    silo_fault_record(rec_kind, g_guard_subsys, g_guard_op,
                      esr, elr, far, lr, sp, (uint64_t)vec_kind);
    g_fb_max_y = 0u;
    con_puts_col(FB_RED, "\n[CRASH GUARD] UNGUARDED TRAP! kind=");
    con_putdec(vec_kind);
    con_puts(" subsys="); con_puts(fault_subsys_name(g_guard_subsys));
    con_puts(" op="); con_putdec((uint64_t)g_guard_op); con_puts("\n");
    con_puts("  ESR="); con_puthex(esr);
    con_puts(" EC=");  con_puthex((esr >> 26) & 0x3FULL);
    con_puts(" ELR="); con_puthex(elr); con_puts("\n");
    con_puts("  FAR="); con_puthex(far);
    con_puts(" LR=");  con_puthex(lr);
    con_puts(" SP=");  con_puthex(sp); con_puts("\n");
    if (g_hw.is_qemu_virt) {
        fb_flush();
        el2_psci_system_off();
    }
    con_puts_col(FB_AMBER, "[CRASH GUARD] USB rescue 15s ('E'=faults 'P'=log 'F'/Vol-=Fastboot)...\n");
    fb_flush();

    uint64_t freq = 0ULL, t0 = 0ULL, now = 0ULL;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(freq));
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(t0));
    if (freq == 0ULL) freq = 24576000ULL;
    uint64_t deadline = t0 + freq * 15ULL;
    do {
        if ((silo_gpio_read_buttons() & 0x4ULL) != 0ULL) break;
        if (g_usb_online) {
            (void)silo_usb_poll();
            usb_tx_drain_chunk();
            uint64_t rx = silo_usb_rx_byte();
            if (rx & 0x100ULL) {
                uint64_t c = rx & 0xFFULL;
                if (c == 'F') break;
                if (c == 'O') el2_psci_system_off();
                if (c == 'E') silo_fault_dump_usb();
                if (c == 'P') { usb_ring_replay_boot_log(); silo_fault_dump_usb(); }
            }
        }
        __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
    } while (now < deadline);
    (void)silo_reboot_to_fastboot();
    (void)el2_smc4_raw(0x84000009ULL, 0ULL, 0ULL, 0ULL);
    for (;;) __asm__ __volatile__("wfe");
#else
    (void)lr; (void)sp; (void)vec_kind;
    con_puts_col(FB_RED, "[EL2/SILO] UNEXPECTED EXCEPTION! ESR=");
    con_puthex(esr); con_puts(" ELR="); con_puthex(elr);
    con_puts(" FAR="); con_puthex(far); con_puts("\n");
    con_puts_col(FB_AMBER, "[EL2/SILO] Auto-recovering to Fastboot in 2.5s...\n");
    fb_flush();
    if (g_hw.is_qemu_virt) el2_psci_system_off();
    (void)el2_delay_ms(2500ULL);
    (void)silo_reboot_to_fastboot();
    (void)el2_smc4_raw(0x84000009ULL, 0ULL, 0ULL, 0ULL); /* PSCI_SYSTEM_RESET fallback */
    for (;;) __asm__ __volatile__("wfe");
#endif
}

void el2_panic(uint64_t esr, uint64_t elr, uint64_t far) {
    el2_panic_ext(esr, elr, far, 0ULL, 0ULL, 4ULL);
}

void el2_handle_lower_sync(struct trap_frame * tf) {
    uint64_t esr = 0, far = 0, hpfar = 0;
    __asm__ __volatile__("mrs %0, esr_el2" : "=r"(esr));
    __asm__ __volatile__("mrs %0, far_el2" : "=r"(far));
    __asm__ __volatile__("mrs %0, hpfar_el2" : "=r"(hpfar));

    uint64_t ec = (esr >> 26) & 0x3FULL;

    if (ec == 0x24) {
        uint64_t ipa = ((hpfar & 0x000000FFFFFFF0ULL) << 8) | (far & 0xFFFULL);
        traps_stage2_blocked++;
        con_puts_col(FB_RED, "[EL2/SILO] STAGE-2 FAULT BLOCKED! IPA=");
        con_puthex(ipa); con_puts("\n");
        fb_flush();
        tf->x[0] = 0xFA01700000000000ULL;
        tf->elr += 4;
        return;
    }

    if (ec == 0x17) {
        uint64_t fid = tf->x[0];
        if (!silo_filter_smc(fid)) {
            traps_smc_blocked++;
            con_puts_col(FB_RED, "[EL2/SILO] FORBIDDEN SMC BLOCKED! fid=");
            con_puthex(fid); con_puts("\n");
            fb_flush();
            tf->x[0] = 0xFFFFFFFFFFFFFFFFULL;
            tf->elr += 4;
            return;
        }
        tf->x[0] = 0x00010001ULL;
        tf->elr += 4;
        return;
    }

    if (ec == 0x16) {
        traps_hvc_handled++;
        uint64_t res = silo_handle_hvc(tf->x[0], tf->x[1], tf->x[2], tf->x[3]);
        if (res == 0x51100000ULL) {
            con_puts_col(FB_GREEN, "\n=== SILO EL2 SUMMARY ===\n");
            con_puts("Stage-2 attacks blocked : "); con_putdec(traps_stage2_blocked); con_puts("\n");
            con_puts("Forbidden SMCs blocked  : "); con_putdec(traps_smc_blocked); con_puts("\n");
            con_puts("Lean HVC IPCs handled   : "); con_putdec(traps_hvc_handled); con_puts("\n");
            con_puts("@[secret] heap wipes    : "); con_putdec(total_secret_wipes);
            con_puts(" ("); con_putdec(total_secret_bytes_wiped); con_puts(" B)\n");
            con_puts_col(FB_GREEN, "STATUS: ALL CHECKS PASSED!\n\n");
            fb_flush();

            /* One-shot pure-Lean probes: print + flush after EVERY stage so nothing can hide a stall */
            con_puts_col(FB_CYAN, "=== PURE-LEAN PERIPHERAL PROBES ===\n");
            fb_flush();

            uint64_t acpm_id = silo_acpm_probe_chipid();
            con_puts("ACPM S2MPG14 ID    : ");
            if ((acpm_id >> 32) == 1) {
                con_puts_col(FB_GREEN, "ONLINE CHIPID="); con_puthex(acpm_id & 0xFFULL); con_puts("\n");
            } else {
                con_puts_col(FB_AMBER, "OFFLINE err="); con_puthex(acpm_id); con_puts("\n");
            }
            fb_flush();

            uint64_t pwr_st = silo_acpm_power_on_touch();
            con_puts("ACPM Touch Rails   : ");
            if ((pwr_st >> 48) != 0xDEADULL) {
                con_puts_col(FB_GREEN, "ON LDO4M="); con_puthex(pwr_st & 0xFFULL);
                con_puts(" LDO25M="); con_puthex((pwr_st >> 16) & 0xFFULL); con_puts("\n");
            } else {
                con_puts_col(FB_AMBER, "ERR="); con_puthex(pwr_st); con_puts("\n");
            }
            fb_flush();

            uint64_t ufs_cv   = silo_ufs_probe_caps();
            uint64_t ufs_st   = silo_ufs_probe_status();
            uint64_t ufs_utrl = silo_ufs_probe_utrl_base();
            con_puts("UFS 0x13200000     : VER="); con_puthex(ufs_cv >> 32);
            con_puts(" CAP="); con_puthex(ufs_cv & 0xFFFFFFFFULL); con_puts("\n");
            con_puts("UFS Link / UTRLBA  : HCE="); con_puthex(ufs_st >> 32);
            con_puts(" HCS="); con_puthex(ufs_st & 0xFFFFFFFFULL);
            con_puts(" UTRL="); con_puthex(ufs_utrl); con_puts("\n");
            fb_flush();

            int ufs_gpt_ok = 0;
            uint64_t g_vault_gpt_b3 = 0;
            if (!g_hw.is_qemu_virt) {
                uint64_t fmp  = silo_ufs_probe_fmp_state();
                uint64_t wake = silo_ufs_wake_and_linkup();
                con_puts("UFS FMP/S2MPU/IOCC : "); con_puthex(fmp); con_puts("\n");
                con_puts("UFS Wake+LinkUp    : ");
                if ((wake >> 32) == 1ULL) {
                    con_puts_col(FB_GREEN, "ONLINE cal=");
                    con_puthex((wake >> 24) & 0xFFULL);
                    con_puts(" HCS="); con_puthex(wake & 0xFFFFULL); con_puts("\n");
                } else {
                    con_puts_col(FB_AMBER, "ERR="); con_puthex(wake); con_puts("\n");
                }

                uint64_t nop = 0;
                for (int r = 0; r < 10; r++) {
                    nop = silo_ufs_nop_ping((uint64_t)(uintptr_t)g_ufs_dma_buf);
                    if ((nop >> 32) == 1ULL) break;
                    el2_delay_ms(5);
                }
                con_puts("UFS NOP PING       : ");
                if ((nop >> 32) == 1ULL) {
                    con_puts_col(FB_GREEN, "NOP_IN OK (");
                    con_puthex(nop & 0xFFFFFFFFULL); con_puts(")\n");
                } else {
                    con_puts_col(FB_AMBER, "ERR="); con_puthex(nop); con_puts("\n");
                }

                uint64_t dinit = silo_ufs_device_init((uint64_t)(uintptr_t)g_ufs_dma_buf);
                con_puts("UFS fDeviceInit    : ");
                if ((dinit >> 32) == 1ULL) {
                    con_puts_col(FB_GREEN, "READY\n");
                } else {
                    con_puts_col(FB_AMBER, "ERR="); con_puthex(dinit); con_puts("\n");
                }

                uint64_t gpt = silo_ufs_read_gpt((uint64_t)(uintptr_t)g_ufs_dma_buf);
                if ((gpt >> 32) == 1ULL) {
                    ufs_gpt_ok = 1;
                    /* Hash live 4096-byte LUN 0 LBA 1 GPT block via pure-Lean BLAKE3 BEFORE LBA 2 overwrites DMA! */
                    g_vault_gpt_b3 = silo_vault_hash_ufs_dma(0x1000ULL);
                    con_puts_col(FB_GREEN, "UFS GPT LUN0 LBA1  : EFI PART OK! entries=");
                    con_putdec(gpt & 0xFFFFFFFFULL); con_puts("\n");
                    /* Read LBA 2 (first 32 GPT partition entries, 128 B each) and print first 8 partition names! */
                    uint64_t pblk = silo_ufs_read_block((uint64_t)(uintptr_t)g_ufs_dma_buf, 0ULL, 2ULL);
                    if ((pblk >> 32) == 1ULL) {
                        con_puts_col(FB_CYAN, "UFS GPT Partitions : ");
                        int printed = 0;
                        for (uint32_t e = 0; e < 32u && printed < 8; e++) {
                            const uint8_t * ent = &g_ufs_dma_buf[0x1000u + e * 128u];
                            /* Check non-zero TypeGUID[0..7] */
                            uint64_t g0 = 0;
                            for (int b = 0; b < 8; b++) g0 |= ((uint64_t)ent[b]) << (b * 8);
                            if (g0 == 0) continue;
                            if (printed > 0) con_puts(", ");
                            for (int c = 0; c < 36; c++) {
                                uint16_t ch = (uint16_t)ent[56 + c * 2] | ((uint16_t)ent[57 + c * 2] << 8);
                                if (ch == 0) break;
                                con_putc((ch >= 32u && ch <= 126u) ? (char)ch : '?');
                            }
                            printed++;
                        }
                        con_puts("\n");
                    }
                    /* 100% Read-Only LUN 0..5 GPT + Android super LP Metadata + vendor_a FS probe */
                    probe_ufs_super_wifi_fw((uint64_t)(uintptr_t)g_ufs_dma_buf);
                    /* 100% Read-Only LUN 0..5 GPT + modem_a Samsung TOC scanner */
                    probe_ufs_modem_toc((uint64_t)(uintptr_t)g_ufs_dma_buf);
                } else {
                    con_puts_col(FB_AMBER, "UFS GPT READ ERR   : ");
                    con_puthex(gpt); con_puts("\n");
                }
                fb_flush();
            }

            uint64_t touch_raw = silo_touch_init();
            uint64_t touch_p   = touch_raw >> 48;
            uint64_t touch_cfg = (touch_p == 1 || touch_p == 2) ? silo_touch_cfg_enable(touch_p) : 0;
            uint32_t touch_max_x = (uint32_t)(touch_cfg & 0xFFFFULL);
            uint32_t touch_max_y = (uint32_t)((touch_cfg >> 16) & 0xFFFFULL);
            if (touch_max_x < 100u) touch_max_x = 1343u;
            if (touch_max_y < 100u) touch_max_y = 2991u;
            con_puts("Touch S3908 SPI20  : ");
            if (touch_p == 1) {
                con_puts_col(FB_GREEN, "ONLINE (TCM v1) hdr=");
                con_puthex(touch_raw & 0xFFFFFFFFULL);
                con_puts(" cfg="); con_puthex(touch_cfg >> 48);
                con_puts(" en="); con_puthex((touch_cfg >> 32) & 0xFFFFULL);
                con_puts(" max="); con_putdec(touch_max_x); con_puts("x"); con_putdec(touch_max_y); con_puts("\n");
            } else if (touch_p == 2) {
                con_puts_col(FB_GREEN, "ONLINE (TCM v2) hdr=");
                con_puthex(touch_raw & 0xFFFFFFFFULL);
                con_puts(" cfg="); con_puthex(touch_cfg >> 48);
                con_puts(" en="); con_puthex((touch_cfg >> 32) & 0xFFFFULL);
                con_puts(" max="); con_putdec(touch_max_x); con_puts("x"); con_putdec(touch_max_y); con_puts("\n");
            } else {
                con_puts_col(FB_AMBER, "OFFLINE hdr=");
                con_puthex(touch_raw & 0xFFFFFFFFULL); con_puts("\n");
            }
            uint64_t btns0 = silo_gpio_read_buttons();
            con_puts("GPIO Buttons init  : mask="); con_puthex(btns0);
            con_puts(" ATTN="); con_putdec(silo_touch_attn_active()); con_puts("\n");
            fb_flush();

            /* S2MPU v9 DMA firewall probes (powered-ON blocks only; skip ispfe while pd_ispfe is OFF!) */
            static const struct { const char * name; uint64_t base; } s2mpus[4] = {
                { "HSI0(USB)  ", 0x11070000ULL },
                { "HSI1(Modem)", 0x12090000ULL },
                { "HSI2(UFS)  ", 0x131F0000ULL },
                { "DPUF0(OLED)", 0x19870000ULL },
            };
            con_puts_col(FB_CYAN, "\n=== PURE-LEAN S2MPU v9 DMA FIREWALL ===\n");
            for (int i = 0; i < 4; i++) {
                uint64_t p  = silo_s2mpu_probe(s2mpus[i].base);
                uint64_t st = silo_s2mpu_probe_status(s2mpus[i].base);
                con_puts("S2MPU "); con_puts(s2mpus[i].name);
                con_puts(": VER="); con_puthex(p >> 32);
                con_puts(" PROT="); con_puthex(st & 0xFFULL);
                con_puts(" CTX="); con_putdec((st >> 8) & 0xFULL); con_puts("\n");
            }
            uint64_t s2_gb = g_arena_base >> 30;
            uint64_t arena_w = (g_arena_base & 0x3FFFFFFFULL) >> 19; /* 64K*8 = 512 KiB per SMPT word */
            for (uint64_t w = 0; w < 2048; w++) {
                g_s2mpu_smpt_64k[w] = (uint32_t)silo_s2mpu_build_smpt_word(s2_gb, w, 1, g_arena_base, 3);
            }
            el2_dcache_clean_range((uint64_t)(uintptr_t)g_s2mpu_smpt_64k, sizeof(g_s2mpu_smpt_64k));
            uint64_t modem_rc = silo_s2mpu_lockdown_deny_all(0x12090000ULL);
            con_puts("S2MPU SMPT[arena]  : "); con_puthex((uint64_t)g_s2mpu_smpt_64k[arena_w]);
            con_puts("  HSI1(Modem) LOCKDOWN=");
            if (modem_rc == 0) con_puts_col(FB_GREEN, "ENFORCED (DENY ALL)\n");
            else { con_puts_col(FB_AMBER, "rc="); con_putdec(modem_rc); con_puts("\n"); }

            /* Pure-Lean Phone UI self-check (exercises SiloPhoneUi hit-test, BCD dialer, and renderer) */
            uint32_t ui_k1   = silo_ui_hit_test(252u, 876u);  /* center of key '1' -> 1 */
            uint32_t ui_hole = silo_ui_hit_test(672u, 80u);   /* punch-hole y<170  -> 0xFF */
            uint64_t ui_st   = silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(0, 9u), 1u), 1u);
            if (g_hw.is_qemu_virt) {
                (void)silo_ui_draw_dialer(85u, 0x07u, silo_ui_dial_state_buf(ui_st),
                                          silo_ui_dial_state_len(ui_st), 0xFFu, 0u, 0u);
            }
            con_puts("Phone UI Self-Test : k1="); con_putdec(ui_k1);
            con_puts(" hole="); con_puthex(ui_hole);
            con_puts(" dial911="); con_puthex(silo_ui_dial_state_buf(ui_st));
            con_puts(" len="); con_putdec(silo_ui_dial_state_len(ui_st)); con_puts("\n");

            /* Pure-Lean CS40L26A Haptics probe + init */
            uint64_t hapt_probe = silo_haptics_probe();
            uint64_t hapt_id    = g_hw.is_qemu_virt ? hapt_probe : silo_haptics_init();
            g_hapt_online       = ((hapt_id >> 32) != 0);
            con_puts("Haptics CS40L26A   : ");
            if (g_hapt_online) {
                con_puts_col(FB_GREEN, "ONLINE ID=");
                con_puthex(hapt_id & 0xFFFFFFFFULL);
                con_puts(" probe="); con_puthex(hapt_probe & 0xFFFFFFFFULL); con_puts("\n");
                if (!g_hw.is_qemu_virt) (void)silo_haptics_click();
            } else {
                con_puts_col(FB_AMBER, "ERR probe="); con_puthex(hapt_probe);
                con_puts(" init="); con_puthex(hapt_id); con_puts("\n");
            }

            /* Pure-Lean Dual CS35L41 Smart Speaker Amps (after haptics init so gph2-3 is set!) */
            uint64_t aud = g_hw.is_qemu_virt ? silo_audio_probe() : silo_audio_init();
            uint64_t aud_sd = silo_audio_probe_stereo_diag();
            g_audio_mask      = (uint32_t)(aud >> 32);
            uint64_t dtmf1 = silo_audio_dtmf_freqs(1ULL);
            con_puts("Audio CS35L41 L/R  : ");
            if (aud >> 32) {
                con_puts_col(FB_GREEN, "ONLINE MASK=");
                con_putdec(aud >> 32);
                con_puts(" L="); con_puthex(aud_sd >> 32);
                con_puts(" R="); con_puthex(aud_sd & 0xFFFFFFFFULL);
                con_puts(" dtmf1="); con_putdec(dtmf1 >> 16); con_puts("/"); con_putdec(dtmf1 & 0xFFFFULL);
                con_puts("Hz\n");
            } else {
                con_puts_col(FB_AMBER, "ERR="); con_puthex(aud);
                con_puts(" L="); con_puthex(aud_sd >> 32);
                con_puts(" R="); con_puthex(aud_sd & 0xFFFFFFFFULL);
                con_puts("\n");
            }

            /* Wave 17 Boot-Safe Read-Only Onboard Chip Probes (BT, NFC/eSE/FP, MAX77779/pd_aoc) */
            g_bt_word        = silo_bt_probe_safe();
            g_nfc_word       = silo_nfc_probe_safe();
            g_ese_word       = silo_ese_probe_safe();
            g_fp_word        = silo_fp_probe_safe();
            hw_refresh_max77779_telemetry();
            g_max77779_chips = silo_sensors_probe_max77779_chips();
            g_aoc_pd_word    = silo_sensors_probe_aoc_pd();
            g_comp_word      = silo_sensors_scan_hsi2c6_mask();
            if ((acpm_id >> 32) == 1ULL) g_hw_online_mask |= (1u << 0);
            if (touch_p == 1 || touch_p == 2) g_hw_online_mask |= (1u << 2);
            if (g_hapt_online)       g_hw_online_mask |= (1u << 3);
            if (g_audio_mask != 0u)  g_hw_online_mask |= (1u << 4);
            if (!g_hw.is_qemu_virt)  g_hw_online_mask |= (1u << 5) | (1u << 7);
            if (g_max77779_chips >> 56) g_hw_online_mask |= (1u << 1);
            con_puts("Onboard Safe Probe : BT="); con_puthex(g_bt_word);
            con_puts(" NFC="); con_puthex(g_nfc_word);
            con_puts(" ESE="); con_puthex(g_ese_word);
            con_puts(" FP="); con_puthex(g_fp_word); con_puts("\n");
            con_puts("Companion MAX/AoC  : CHIPS="); con_puthex(g_max77779_chips);
            con_puts(" AOC="); con_puthex(g_aoc_pd_word);
            con_puts(" COMP="); con_puthex(g_comp_word); con_puts("\n");
            if (!g_hw.is_qemu_virt) {
                g_mic_rails_word = silo_mic_probe_rails();
                g_mic_aoc_word   = silo_aoc_power_probe();
                con_puts("Mic DMIC/AoC       : RAILS="); con_puthex(g_mic_rails_word);
                con_puts(" AOC="); con_puthex(g_mic_aoc_word); con_puts("\n");
            }
            if (g_hw.is_qemu_virt) {
                uint32_t hd_b0 = silo_hwdash_hit_test(672u, 2388u); /* PROBE CHIPS -> 0 */
                uint32_t hd_b1 = silo_hwdash_hit_test(300u, 2590u); /* < RADIO/NET -> 1 */
                uint32_t hd_b2 = silo_hwdash_hit_test(950u, 2590u); /* < BOOT LOG  -> 2 */
                (void)silo_hwdash_draw(0x01553FFFu, 3u, g_bt_word, g_nfc_word, g_comp_word,
                                       4180u, (uint32_t)(-250), 294u, 0xFFu);
                con_puts("QEMU HwDash (44th) : b0="); con_putdec(hd_b0);
                con_puts(" b1="); con_putdec(hd_b1);
                con_puts(" b2="); con_putdec(hd_b2); con_puts("\n");
                uint64_t mc1 = silo_mic_cic_decimate_word(0xFFFFFFFFu, 0ULL);
                uint64_t mc2 = silo_mic_cic_decimate_word(0xFFFFFFFFu, mc1 >> 16);
                uint64_t mc3 = silo_mic_cic_decimate_word(0xFFFFFFFFu, mc2 >> 16);
                uint32_t mvu = silo_mic_pcm_vu_level(16000u);
                uint32_t mul = silo_mic_pcm16_to_ulaw(0x1000u);
                con_puts("QEMU Mic DSP (45th): cic="); con_putdec(mc3 & 0xFFFFULL);
                con_puts(" vu="); con_putdec(mvu);
                con_puts(" ulaw="); con_puthex((uint64_t)mul); con_puts("\n");
            }
            fb_flush();

            /* Pure-Lean Camera Power Domains + Safe Clock-Gate-Guarded SLG51002 / Rear GNK Probe */
            uint64_t cam_dom = silo_camera_probe_domains();
            uint64_t cam_pmic = silo_camera_probe_slg51002();
            uint64_t cam_gnk  = g_hw.is_qemu_virt ? 0x000000E2ULL
                                                  : silo_camera_probe_sensor_id(0x108C0000ULL, 0x3DULL, 0x0000ULL);
            uint64_t cam_sid  = (cam_gnk >> 32) ? cam_gnk : cam_pmic;
            con_puts("Camera PMU/I2C     : DOM="); con_puthex(cam_dom);
            con_puts(" SLG="); con_puthex(cam_pmic);
            con_puts(" GNK="); con_puthex(cam_gnk); con_puts("\n");
            if (g_hw.is_qemu_virt) {
                uint64_t cmclk = silo_cam_sensor_enable_mclk(1u);
                uint64_t cpon  = silo_cam_csis_power_on();
                uint64_t cci   = silo_cam_csis_init(0x26u, 640u, 480u, CAM_DMA_BASE);
                uint64_t cct6  = silo_cam_csis_dump_ctrl(6u);
                uint64_t csw6  = silo_cam_csis_cphy_set_settle(6u, 0x0Cu, 0u);
                uint32_t ctim  = silo_cam_sensor_set_cphy_timing(1u, 1u, 0u, 0u);
                uint64_t cdg6  = silo_cam_csis_diag_port(6u);
                uint32_t cwr   = silo_cam_csis_write_reg(0x1C321C00u, 0u);
                uint64_t cnz   = silo_cam_csis_find_nonzero_range(0x1C040000u, 4u);
                uint64_t cwd   = silo_cam_csis_wdma_arm(6u, 640u, 480u, CAM_DMA_BASE);
                uint64_t cws   = silo_cam_csis_wdma_status(6u);
                uint64_t cact  = silo_cam_csis_scan_activity();
                uint64_t cs9_0 = silo_cam_csis_scan_all9(0u);
                uint64_t cs9_8 = silo_cam_csis_scan_all9(8u);
                uint64_t cpf   = silo_cam_csis_poll_frame(6u);
                uint32_t cpoff = silo_cam_csis_power_off();
                uint64_t cpon2 = silo_cam_csis_power_on();
                uint64_t ru4   = silo_cam_raw10_unpack4(0x80402010u, 0xE4u);
                uint32_t px    = silo_cam_bayer2x2_to_argb(0x3FFu, 0u, 0u, 0u, 0u, 0u);
                uint32_t ae    = silo_cam_compute_frame_luma(6400ULL, 64u);
                uint32_t roff  = silo_cam_raw10_row_offset(479u, 640u);
                uint32_t nzok  = silo_cam_detect_nonzero_frame(1u, 2u, 3u, 4u, 5u, 6u, 7u, 8u);
                con_puts("QEMU Camera W13    : MCLK="); con_puthex(cmclk);
                con_puts(" PON="); con_puthex(cpon);
                con_puts(" PON2="); con_puthex(cpon2);
                con_puts(" CI6="); con_puthex(cci);
                con_puts(" CT6="); con_puthex(cct6);
                con_puts(" SW6="); con_puthex(csw6 & 0xFFFFULL);
                con_puts(" TM="); con_putdec(ctim);
                con_puts(" DG6="); con_puthex(cdg6);
                con_puts(" WR="); con_putdec(cwr);
                con_puts(" FNZ="); con_puthex(cnz);
                con_puts(" WD="); con_puthex(cwd);
                con_puts(" WS="); con_puthex(cws);
                con_puts(" S9="); con_puthex(cs9_0 & 0xFFFFULL);
                con_puts("/"); con_puthex(cs9_8 & 0xFFFFULL);
                con_puts(" ACT="); con_puthex(cact);
                con_puts(" PF="); con_puthex(cpf);
                con_puts(" OFF="); con_putdec(cpoff);
                con_puts(" R10="); con_puthex(ru4);
                con_puts(" PX="); con_puthex((uint64_t)px);
                con_puts(" AE="); con_puthex((uint64_t)ae);
                con_puts(" RO="); con_putdec(roff);
                con_puts(" NZ="); con_putdec(nzok); con_puts("\n");
            }

            /* Pure-Lean BLAKE3 + Linear @* + @[secret] UFS Vault Self-Test */
            uint64_t b3_empty = silo_vault_blake3_64(0,0,0,0,0,0,0,0, 0, 0);
            if (!ufs_gpt_ok) g_vault_gpt_b3 = b3_empty;
            uint64_t v_bad = silo_vault_unlock_pin(0x0000ULL, 4ULL);
            uint64_t v_ok  = silo_vault_unlock_pin(0x1337ULL, 4ULL);
            uint64_t v_st  = silo_vault_status(v_ok >> 32, 4ULL, (uint64_t)total_secret_wipes);
            con_puts("Vault BLAKE3 / PIN : B3="); con_puthex(g_vault_gpt_b3);
            con_puts(" ok="); con_puthex(v_ok);
            con_puts(" bad="); con_puthex(v_bad);
            con_puts(" wipes="); con_putdec(total_secret_wipes);
            con_puts(" st="); con_puthex(v_st & 0xFFFFULL); con_puts("\n");

            /* Pure-Lean Networking Stack (SNT1) + Safe PCIe Wi-Fi/Modem Power-Domain Probe */
            uint32_t net_csum = silo_net_ipv4_checksum(0x45000073u, 0x00004000u, 0x40110000u,
                                                       0xC0A80001u, 0xC0A800C7u);
            uint64_t net_udp  = silo_net_build_udp_hdr(5000u, 7u, 16u, 0xABCDu);
            uint64_t pcie_pd  = silo_net_probe_pcie_pds();
            uint64_t dns_len  = silo_net_build_dns_query(0x5111u, 0u);
            uint64_t syn_len  = silo_net_build_tcp_syn(0x5DB8D822u, 80u, 51101u, 0x10203040u);
            uint32_t hreq_len = silo_net_http_req_len(0u);
            con_puts("Net Stack (SNT1)   : RFC1071="); con_puthex(net_csum);
            con_puts(" UDP="); con_puthex(net_udp);
            con_puts(" DNS="); con_putdec(dns_len);
            con_puts("B SYN="); con_putdec(syn_len);
            con_puts("B HTTP="); con_putdec(hreq_len);
            con_puts("B PCIePD="); con_puthex(pcie_pd); con_puts("\n");

            /* SError-Safe Default Boot Probes: Wi-Fi 7 (BCM4390 PCIe1 + S2MPU_HSI2) & 5G Modem (Exynos 5400) */
            uint64_t wifi_safe  = silo_wifi_probe_safe();
            g_wifi_s2mpu_word   = silo_wifi_s2mpu_probe();
            uint64_t modem_safe = silo_modem_probe_safe();
            uint64_t modem_lock = silo_modem_s2mpu_cage(MODEM_DMA_BASE, 0x00200000ULL, 0u);
            g_modem_sim_word    = silo_modem_probe_sim_det();
            g_modem_pcie_word   = modem_safe;
            g_modem_s2mpu_word  = modem_lock;
            g_wifi_pcie_word    = wifi_safe;
            uint64_t wifi_word  = wifi_safe;
            uint64_t modem_word = modem_safe;
            con_puts("Wi-Fi BCM4390 Safe : "); con_puthex(wifi_safe);
            con_puts(" S2MPU_HSI2="); con_puthex(g_wifi_s2mpu_word);
            con_puts(" (ELBI="); con_putdec(silo_net_pcie_elbi_safe(pcie_pd, 1u)); con_puts(")\n");
            con_puts("Modem S5400 Safe   : "); con_puthex(modem_safe);
            con_puts(" S2MPU="); con_puthex(modem_lock);
            con_puts(" SIM="); con_puthex(g_modem_sim_word);
            con_puts(" (ELBI="); con_putdec(silo_net_pcie_elbi_safe(pcie_pd, 0u)); con_puts(")\n");
            if (g_hw.is_qemu_virt) {
                wifi_word = wifi_powerup_and_discover();
                uint32_t wcls = silo_wifi_pcie1_read_cfg(0x08u);
                uint32_t tcm0 = silo_wifi_bcm_tcm_read32(0u);
                /* Verify S2MPU_HSI2 shared UFS+Wi-Fi cage build in QEMU */
                for (uint64_t w = 0; w < 2048ULL; w++) {
                    g_wifi_smpt_64k[w] = (uint32_t)silo_wifi_s2mpu_build_smpt_word(
                        2ULL, w, 0x90200000ULL, 0x00200000ULL, 0x90400000ULL, 0x00010000ULL);
                    g_modem_smpt_64k[w] = (uint32_t)silo_modem_build_cage_smpt_word(
                        MODEM_DMA_BASE >> 30, w, MODEM_DMA_BASE, 0x00200000ULL);
                }
                el2_dcache_clean_range((uint64_t)(uintptr_t)g_wifi_smpt_64k, sizeof(g_wifi_smpt_64k));
                el2_dcache_clean_range((uint64_t)(uintptr_t)g_modem_smpt_64k, sizeof(g_modem_smpt_64k));
                uint64_t wcage = silo_wifi_s2mpu_cage_with_smpt(
                    0x90200000ULL, 0x00200000ULL, 0x90400000ULL, 0x00010000ULL,
                    (uint64_t)(uintptr_t)g_wifi_smpt_64k, 1u);
                uint64_t mcage = silo_modem_s2mpu_cage_with_smpt(
                    MODEM_DMA_BASE, 0x00200000ULL, (uint64_t)(uintptr_t)g_modem_smpt_64k, 1u);
                modem_word = silo_modem_pcie0_bringup(0u);
                uint64_t mep  = silo_modem_pcie0_probe_ep();
                uint32_t mcfg = silo_modem_pcie0_read_cfg(0x00u);
                uint64_t mbar = silo_modem_pcie0_enum_bars();
                uint64_t mshm = silo_modem_setup_inbound_shmem(MODEM_DMA_BASE, MODEM_DMA_BASE, 0x00200000ULL);
                uint64_t mbr  = silo_modem_probe_bootrom();
                uint64_t mbs  = silo_modem_ipc_decode_boot_stage(0x007Fu);
                uint64_t msbd = silo_modem_ipc_sbd_layout(MODEM_DMA_BASE, 8u);
                uint64_t msit = silo_modem_ipc_build_sit_req(0u, 0x42u);
                uint32_t mb_c = silo_modem_boot_crc32_word(0xFFFFFFFFu, 0x34333231u, 4u);
                uint64_t mb_d = silo_modem_boot_stage1_desc(0x21C00u, 0x84280000ULL, 1u);
                uint64_t sh_ok = silo_wifi_parse_shared_hdr(0x00000007u, 0u, 0x00201000u);
                uint64_t ioctl_l = silo_wifi_build_ioctl_req(262u, 1u, 1u, 64u, 0x90200000u, 0u);
                uint64_t escan_0 = silo_wifi_parse_escan_bss(0u, 0u);
                uint64_t fl_rx   = silo_wifi_flow_build_rxbuf_post(0x0200u, 2048u, 0x84012000ULL);
                uint64_t wn_dhcp = silo_wifinet_build_dhcp(1u, 0x0090u, 0x4C12D001u, 0x5110BEEFu, 0u, 0u);
                uint64_t wn_wrap = silo_wifinet_eth_wrap_ipv4(0xFFFFu, 0xFFFFFFFFu, 0x0090u, 0x4C12D001u, 20u);
                uint64_t wn_dns  = silo_wifinet_build_dns_query(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                                0xC0A8025Eu, 0x01010101u, 0x5110u, 0u);
                uint64_t wn_syn  = silo_wifinet_build_tcp_syn(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                              0xC0A8025Eu, 0x5DB8D822u, 53051u, 80u, 0x51100001u);
                con_puts("QEMU WiFi BAR/EROM : WiFi="); con_puthex(wifi_word);
                con_puts(" cls="); con_puthex(wcls);
                con_puts(" BAR="); con_puthex(g_wifi_bar_word);
                con_puts(" CC="); con_puthex(g_wifi_chip_id);
                con_puts(" EROM="); con_puthex(g_wifi_erom_word);
                con_puts(" TCM="); con_puthex(g_wifi_tcm_word);
                con_puts(" tcm0="); con_puthex(tcm0); con_puts("\n");
                con_puts("QEMU Cage/MsgBuf   : WCage="); con_puthex(wcage);
                con_puts(" MCage="); con_puthex(mcage);
                con_puts(" Modem="); con_puthex(modem_word);
                con_puts(" ep="); con_puthex(mep);
                con_puts(" cfg="); con_puthex(mcfg);
                con_puts(" sh="); con_puthex(sh_ok >> 63);
                con_puts(" ioctl="); con_putdec(ioctl_l);
                con_puts(" escan="); con_putdec(escan_0);
                con_puts(" flowRx="); con_putdec(fl_rx);
                con_puts(" dhcp="); con_putdec(wn_dhcp);
                con_puts(" wrap="); con_putdec(wn_wrap);
                con_puts(" dns="); con_putdec(wn_dns);
                con_puts(" syn="); con_putdec(wn_syn); con_puts("\n");
                con_puts("QEMU Modem M3      : BAR="); con_puthex(mbar);
                con_puts(" SHMEM="); con_puthex(mshm);
                con_puts(" BR="); con_puthex(mbr);
                con_puts(" BS7F="); con_puthex(mbs >> 56);
                con_puts(" SBD8="); con_puthex(msbd);
                con_puts(" SIT="); con_putdec(msit);
                con_puts(" M4="); con_puthex(mb_d);
                con_puts(" C32="); con_puthex((uint64_t)mb_c); con_puts("\n");

                /* GOAL 5-Pillar EL2 Pre-Flight Verification (Secrets, Modem, SIP/RTP, Beeper, CamOps) */
                /* 1. Secret Store AEAD round-trip + 1-bit tamper reject */
                const char * slbl = "wifi_psk\0\0\0\0\0\0\0\0";
                const char * spt  = "super_secret_key";
                for (uint32_t i = 0u; i < 16u; i++) { g_net_rx_buf[i] = (uint8_t)slbl[i]; g_net_rx_buf[16u + i] = (uint8_t)spt[i]; }
                uint64_t sec_s = silo_secret_seal_slot(0x1337ULL, 4ULL, 0ULL, 16ULL, 0xCAFEBABE00000001ULL);
                for (uint32_t i = 0u; i < 92u; i++) g_net_rx_buf[i] = g_net_tx_buf[i];
                uint64_t sec_o = silo_secret_open_slot(0x1337ULL, 4ULL, 0ULL);
                g_net_rx_buf[40] ^= 0x01u; /* 1-bit tamper */
                uint64_t sec_t = silo_secret_open_slot(0x1337ULL, 4ULL, 0ULL);
                /* 2. Modem Stage-1 + SIT Dial + 3GPP SMS-SUBMIT + GSM-7 unpack */
                uint64_t mst1  = silo_modem_pcie0_boot_stage1(0x84280000ULL, 0x21C00u);
                const char * dnum = "+15551234567";
                const char * smst = "hellohello";
                for (uint32_t i = 0u; i < 12u; i++) g_net_rx_buf[i] = (uint8_t)dnum[i];
                uint64_t mdial = silo_modem_sit_build_dial(1u, 12u);
                for (uint32_t i = 0u; i < 10u; i++) g_net_rx_buf[32u + i] = (uint8_t)smst[i];
                uint64_t msms  = silo_modem_sit_build_sms_submit(2u, 12u, 10u);
                /* 3. SIP/RTP PCMU + Call UI */
                uint32_t ul_e  = silo_sip_ulaw_encode(0u);
                uint32_t ul_d  = silo_sip_ulaw_decode(ul_e);
                for (uint32_t i = 0u; i < 3u; i++) g_net_rx_buf[i] = (uint8_t)("911"[i]);
                uint64_t sinv  = silo_sip_build_invite(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                       0xC0A8025Eu, 0xC0A80201u, 1u, 1u, 3u);
                uint64_t srtp  = silo_sip_build_rtp_pcmu(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                         0xC0A8025Eu, 0xC0A80201u, 5062u, 1u, 160u, 0x5110BEEFu, 0u);
                uint32_t cui_h = silo_call_ui_hit_test(672u, 2490u); /* END CALL -> 3 */
                /* 4. Beeper MSG_TEXT_REPLY + Wi-Fi 7 UDP/5110 wrap/unwrap */
                const char * btxt = "Hello from Silo!";
                for (uint32_t i = 0u; i < 16u; i++) g_net_rx_buf[i] = (uint8_t)btxt[i];
                uint64_t btr   = silo_beeper_encode_text_reply(0u, 16u, 7u);
                for (uint32_t i = 0u; i < (uint32_t)btr; i++) g_net_rx_buf[i] = g_net_tx_buf[i];
                uint64_t budp  = silo_beeper_build_udp_sbp1(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                            0xC0A8025Eu, 0xC0A80201u, 5110u, (uint32_t)btr);
                for (uint32_t i = 0u; i < (uint32_t)budp; i++) g_net_rx_buf[i] = g_net_tx_buf[i];
                uint64_t bunw  = silo_beeper_unwrap_udp_sbp1((uint32_t)budp);
                /* 5. Camera Ops state machine */
                uint64_t cops  = silo_cam_ops_step(silo_cam_ops_init(), 3u); /* SHUTTER -> shotCount=1 */
                uint32_t cpat  = silo_cam_ops_get_field(cops, 5u); /* 0xB0 or 0xB2 */
                uint32_t csh   = silo_cam_ops_get_field(cops, 3u); /* 1 */
                con_puts("QEMU Goal 5-Pillar : SEC="); con_putdec((sec_s >> 63) & 1ULL);
                con_puts("/"); con_putdec((sec_o >> 63) & 1ULL);
                con_puts("/"); con_putdec((sec_t >> 63) & 1ULL);
                con_puts(" MDM="); con_puthex(mst1 >> 48);
                con_puts("/"); con_putdec(mdial & 0xFFFFULL);
                con_puts("/"); con_putdec(msms & 0xFFFFULL);
                con_puts(" SIP="); con_putdec(sinv);
                con_puts("/"); con_putdec(srtp);
                con_puts("/"); con_putdec(ul_d);
                con_puts("/cui"); con_putdec(cui_h);
                con_puts(" BP="); con_putdec(btr);
                con_puts("/"); con_putdec(budp);
                con_puts("/"); con_putdec((bunw >> 32) & 0xFFFFULL);
                con_puts(" CAM="); con_puthex((uint64_t)cpat);
                con_puts("/s"); con_putdec(csh); con_puts("\n");

                /* Track B-DIRECT: SiloBeeperHttp (40th driver!) + SiloWifiNet multi-seg TCP ACK/parse */
                uint64_t bh_get  = silo_beeper_http_build_get_chats(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                                    0xC0000202u, 0xC0000201u, 23373u, 51200u, 1u, 1u, 0u);
                const char * qcid = "!r1%3Ab.co";
                const char * qmsg = "hi";
                for (uint32_t i = 0u; i < 10u; i++) g_net_rx_buf[64u + i] = (uint8_t)qcid[i];
                for (uint32_t i = 0u; i < 2u; i++)  g_net_rx_buf[128u + i] = (uint8_t)qmsg[i];
                uint64_t bh_post = silo_beeper_http_build_post_msg(0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                                   0xC0000202u, 0xC0000201u, 23373u, 51200u, 1u, 1u, 0u, 10u, 2u);
                (void)silo_beeper_http_zeroize_tx(54u, 200u);
                const char * qjs = "HTTP/1.1 200 OK\r\n\r\n{\"id\":\"!a\",\"unreadCount\":3}";
                uint32_t qjsl = 48u;
                for (uint32_t i = 0u; i < qjsl; i++) g_net_rx_buf[i] = (uint8_t)qjs[i];
                uint32_t bh_st  = silo_beeper_http_parse_status(qjsl);
                uint64_t bh_id  = silo_beeper_http_find_json_str(qjsl, 0u, 0u);
                uint64_t bh_unr = silo_beeper_http_find_json_uint(qjsl, 0u, 0u);
                uint64_t wn_ack = silo_wifinet_build_tcp_ack(0u, 0x0090u, 0x4C12D001u, 0xAABB, 0xCCDDEEFFu,
                                                             0xC0000202u, 0xC0000201u, 51200u, 23373u, 10u, 20u);
                con_puts("QEMU BeeperHttp    : GET="); con_putdec(bh_get);
                con_puts(" POST="); con_putdec(bh_post);
                con_puts(" ST="); con_putdec((uint64_t)bh_st);
                con_puts(" ID="); con_putdec((bh_id >> 48) & 0x7FFFULL);
                con_puts(" UNR="); con_putdec((bh_unr >> 32) & 0x7FFFFFFFULL);
                con_puts(" ACK="); con_putdec(wn_ack); con_puts("\n");
            }

            /* Pure-Lean Unified Phone Shell + QWERTY Keyboard + Radio UI Self-Test */
            uint32_t sh_d0 = silo_shell_dock_hit_test(144u, 2848u);  /* PHONE -> 0 */
            uint32_t sh_d4 = silo_shell_dock_hit_test(1200u, 2848u); /* SYS   -> 4 */
            uint32_t kb_q  = silo_kbd_hit_test(90u, 1940u, 0u);      /* 'Q'   -> 0x51 */
            uint32_t rd_b0 = silo_radio_hit_test(347u, 2286u);       /* FETCH WEB -> 0 */
            if (g_hw.is_qemu_virt) {
                (void)silo_shell_draw_chrome(0u, 0xFFu, 85u, 0x0Fu, 2u, 12u);
                (void)silo_shell_draw_app_bg();
                (void)silo_kbd_draw(0u, 0xFFu);
                (void)silo_radio_draw(0x5DB8D822u, 200u, 4u, wifi_word, modem_word, 1u, 0xFFu);
                (void)silo_camera_draw_viewfinder(0ULL, cam_dom, cam_sid, 0ULL, 0ULL, 1ULL);
                (void)silo_vault_draw(1u, 4u, (uint32_t)(v_ok & 0xFFFFFFFFULL), g_vault_gpt_b3,
                                      (uint32_t)total_secret_wipes, 0xFFu);
            }
            con_puts("Shell/Kbd/Radio UI : dock0="); con_putdec(sh_d0);
            con_puts(" dock4="); con_putdec(sh_d4);
            con_puts(" kbdQ="); con_puthex(kb_q);
            con_puts(" radio0="); con_putdec(rd_b0); con_puts("\n");
            fb_flush();

            /* Pure-Lean Beeper protocol & UI self-test */
            uint32_t bp_b0 = silo_beeper_hit_test(672u, 480u); /* thread 0 -> 0 */
            uint32_t bp_ok = silo_beeper_btn_to_reply(silo_beeper_hit_test(350u, 1948u)); /* OK -> 0 */
            uint64_t bp_qr = silo_beeper_encode_quick_reply_hdr(1u, 2u, 0x42u); /* 0x25b20442000350be */
            uint64_t bp_tk = silo_beeper_verify_token(0x53494C4F5F424545ULL, 0x5045525F32303236ULL,
                                                      0x5F50524F58595F4BULL, 0x45595F454C322121ULL);
            if (g_hw.is_qemu_virt) {
                (void)silo_beeper_draw_inbox(85u, 0x03u, 0u, 0xFFu, 0u, 0xFFu, 0u, 0u);
            }
            con_puts("Beeper Self-Test   : slot0="); con_putdec(bp_b0);
            con_puts(" ok="); con_putdec(bp_ok);
            con_puts(" qr="); con_puthex(bp_qr);
            con_puts(" tok="); con_putdec(bp_tk); con_puts("\n");

            /* Non-destructive USB-C TCPC (max77759tcpc@0x25) & xHCI Host Readiness probes (Device-console-safe!) */
            uint64_t tcpc_p   = silo_tcpc_probe();
            uint64_t tcpc_vb  = silo_tcpc_read_vbus_mv();
            uint64_t xhci_cap = silo_xhci_probe();
            uint64_t xhci_off = silo_xhci_probe_offsets();
            uint64_t cls_5g   = silo_xhci_classify_device(0x2C7CULL, 0x0801ULL, 0ULL);
            uint64_t cls_uvc  = silo_xhci_classify_interface(0x0EULL, 0x01ULL, 0ULL);
            con_puts("TCPC 0x25 (hsi2c6) : ");
            if (tcpc_p >> 48) {
                con_puts_col(FB_GREEN, "ONLINE VID="); con_puthex(tcpc_p & 0xFFFFULL);
                con_puts(" PID="); con_puthex((tcpc_p >> 16) & 0xFFFFULL);
                con_puts(" CC="); con_puthex((tcpc_p >> 32) & 0xFFULL);
                con_puts(" PWR="); con_puthex((tcpc_p >> 40) & 0xFFULL);
                if (tcpc_vb >> 32) { con_puts(" VBUS="); con_putdec(tcpc_vb & 0xFFFFFFFFULL); con_puts("mV"); }
                con_puts("\n");
            } else {
                con_puts_col(FB_AMBER, "ERR="); con_puthex(tcpc_p); con_puts("\n");
            }
            con_puts("xHCI 0x11210000    : VER="); con_puthex(xhci_cap >> 48);
            con_puts(" CAPLEN="); con_puthex((xhci_cap >> 40) & 0xFFULL);
            con_puts(" PORTS="); con_putdec((xhci_cap >> 32) & 0xFFULL);
            con_puts(" SLOTS="); con_putdec((xhci_cap >> 24) & 0xFFULL);
            con_puts(" DB="); con_puthex(xhci_off & 0xFFFFFFFFULL);
            con_puts(" RTS="); con_puthex(xhci_off >> 32);
            con_puts(" cls(5G/UVC)="); con_putdec(cls_5g); con_puts("/"); con_putdec(cls_uvc); con_puts("\n");
            fb_flush();

            /* Bring up DWC3 USB-C Device Gadget LAST so silo_usb_poll() runs immediately after RUN_STOP=1! */
            uint64_t usb_probe = silo_usb_probe();
            uint64_t usb_init  = silo_usb_init((uint64_t)(uintptr_t)g_usb_dma_arena);
            int usb_online     = ((usb_init >> 32) != 0);
            g_usb_online       = usb_online;
            con_puts("USB DWC3 0x11210000: ");
            if (usb_online) {
                con_puts_col(FB_GREEN, "ONLINE ID="); con_puthex(usb_init >> 32);
                con_puts(" DSTS="); con_puthex(usb_init & 0xFFFFFFFFULL); con_puts("\n\n");
            } else {
                con_puts_col(FB_AMBER, "OFFLINE probe="); con_puthex(usb_probe);
                con_puts(" rc="); con_puthex(usb_init); con_puts("\n\n");
            }
            g_capture_boot_log = 0;
            g_con_to_usb = 0; /* Keep USB EP1 IN clean for SNT1/SBP1 binary framing & 'P' bootlog replay */
            fb_flush();
            if (g_hw.is_qemu_virt) el2_psci_system_off();

            /* ================================================================
             * Unified 5-App Pure-Lean Phone Shell Live Loop (Zero Linux!)
             * Tabs: 0=PHONE | 1=BEEPER (+QWERTY) | 2=CAM | 3=VAULT | 4=SYS
             * ================================================================ */
            uint64_t freq = 0, start_cnt = 0;
            __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(freq));
            __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(start_cnt));
            if (freq == 0) freq = 24576000ULL;

            uint32_t active_app   = 0u;    /* Boot straight into PHONE tab! */
            uint32_t prev_dock    = 0xFFu;
            uint32_t kbd_open     = 0u;
            uint32_t kbd_mode     = 0u;
            uint32_t prev_key     = 0xFFu;
            char     compose_buf[48];
            uint32_t compose_len  = 0u;

            uint64_t dial_state   = 0ULL;
            uint32_t dial_flags   = 0x01u;
            if ((ufs_st >> 32) & 1ULL) dial_flags |= 0x02u;
            if (touch_p == 1 || touch_p == 2) dial_flags |= 0x04u;
            uint32_t dial_pressed = 0xFFu;

            uint64_t cam_mode     = 0ULL;  /* 0=Rear, 1=Front, 2=UVC */
            uint64_t cam_shots    = 0ULL;
            uint64_t cam_flags    = 1ULL;  /* bit 0 = rule-of-thirds grid ON */
            int      cam_shutter_down = 0;

            uint64_t vault_pin_state = 0ULL;
            uint32_t vault_unlocked  = 0u; /* Starts LOCKED; PIN 1337 unlocks via @[secret]+@* */
            uint32_t vault_fp32      = 0u;
            uint32_t vault_pressed   = 0xFFu;

            uint32_t sys_subtab      = 1u; /* Inside SYS tab: 0 = BOOT LOG, 1 = RADIO & NET, 2 = HW CHIPS */
            uint32_t prev_radio_btn  = 0xFFu;
            uint32_t prev_hwdash_btn = 0xFFu;
            uint32_t s2mpu_mode      = 0u; /* 0 = LOCKED (DENY ALL), 1 = CAGED 2MB */

            uint32_t bat_pct      = 0xFFu;
            uint32_t last_tx      = 0u, last_ty = 0u;
            int      touch_down   = 0;
            int      ui_need_redraw = 1;
            int      sys_need_full  = 1;

            uint64_t last_sec        = ~0ULL;
            uint64_t last_cam_tick   = 0ULL;
            uint32_t prev_active_app = active_app;
            g_cam_ops = silo_cam_ops_init();
            uint64_t prev_btns       = btns0;
            uint64_t last_touch      = 0ULL;
            uint64_t last_touch_tick = 0ULL;
            uint64_t tcm2_seq        = 0ULL;
            uint64_t usb_rx_total    = 0ULL;

            /* Read initial battery SOC before first Phone Shell paint */
            {
                uint64_t r_soc0 = silo_fg_read16(0x07);
                if (r_soc0 >> 32) {
                    uint32_t pct0 = (uint32_t)((r_soc0 & 0xFFFFULL) >> 8);
                    bat_pct = (pct0 > 100u) ? 100u : pct0;
                } else if (g_batt_soc_pct <= 100u) {
                    bat_pct = g_batt_soc_pct;
                }
            }
            fb_clear(FB_BG);

            for (;;) {
                uint64_t now = 0;
                __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
                uint64_t sec = (now - start_cnt) / freq;

                uint32_t shell_flags = 0u;
                if (vault_unlocked) shell_flags |= 0x01u;                      /* VLT:OK */
                if (ufs_gpt_ok || ((ufs_st >> 32) & 1ULL)) shell_flags |= 0x02u; /* UFS:OK */
                if (usb_online) shell_flags |= 0x04u;                          /* USB:OK */
                if (g_net_rx_pkts > 0u || (pcie_pd & 3ULL)) shell_flags |= 0x08u; /* NET:OK */

                /* 1. Hardware GPIO buttons: Vol- = instant Fastboot failsafe, Power >=3s = PSCI SYSTEM_OFF, Vol+ = cycle 5 tabs */
                static uint64_t pwr_hold_start = 0ULL;
                uint64_t btns = silo_gpio_read_buttons();
                if ((btns & 0x4ULL) != 0) {
                    g_fb_max_y = 0;
                    fb_clear(FB_BG);
                    con_puts_col(FB_AMBER, "\n[VOL-DOWN] Rebooting cleanly to Fastboot via RSBM+PMU+PSCI...\n");
                    fb_flush();
                    (void)silo_reboot_to_fastboot();
                }
                if ((btns & 0x1ULL) != 0) {
                    if (pwr_hold_start == 0ULL) pwr_hold_start = now;
                    else if ((now - pwr_hold_start) >= (freq * 3ULL)) {
                        if (g_cam_live_on) cam_live_leave();
                        (void)silo_modem_power_off_s5400();
                        g_fb_max_y = 0;
                        fb_clear(FB_BG);
                        con_puts_col(FB_AMBER, "\n[POWER 3s] POWERING OFF cleanly via PSCI SYSTEM_OFF...\n");
                        fb_flush();
                        el2_psci_system_off();
                    }
                } else {
                    pwr_hold_start = 0ULL;
                }
                if ((btns & 0x2ULL) != 0 && (prev_btns & 0x2ULL) == 0) {
                    active_app = (active_app + 1u) % 5u;
                    kbd_open = 0u;
                    prev_key = 0xFFu;
                    ui_need_redraw = 1;
                    if (active_app == 4u) sys_need_full = 1;
                }
                prev_btns = btns;

                /* 2. Synopsys DWC3 USB-C Bulk Gadget: SBP1 + SNT1 + Console commands */
                if (usb_online) {
                    (void)silo_usb_poll();
                    usb_tx_drain_chunk();
                    for (int u = 0; u < 512; u++) {
                        uint64_t rx = silo_usb_rx_byte();
                        if (!(rx & 0x100ULL)) break;
                        uint64_t b = rx & 0xFFULL;
                        usb_rx_total++;
                        if (g_svl_rx_pos > 0u) {
                            if (g_svl_rx_pos < 512u) g_net_rx_buf[g_svl_rx_pos++] = (uint8_t)b;
                            if (g_svl_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 504u) { g_svl_rx_pos = 0u; g_svl_rx_need = 0u; continue; }
                                g_svl_rx_need = 8u + plen;
                            }
                            if (g_svl_rx_pos >= g_svl_rx_need) {
                                uint32_t flen = g_svl_rx_pos;
                                g_svl_rx_pos = 0u; g_svl_rx_need = 0u;
                                handle_svl1_frame(flen);
                                if (active_app == 3u) ui_need_redraw = 1;
                            }
                            continue;
                        }
                        if (g_scm_rx_pos > 0u) {
                            if (g_scm_rx_pos < 512u) g_net_rx_buf[g_scm_rx_pos++] = (uint8_t)b;
                            if (g_scm_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 504u) { g_scm_rx_pos = 0u; g_scm_rx_need = 0u; continue; }
                                g_scm_rx_need = 8u + plen;
                            }
                            if (g_scm_rx_pos >= g_scm_rx_need) {
                                uint32_t flen = g_scm_rx_pos;
                                g_scm_rx_pos = 0u; g_scm_rx_need = 0u;
                                cam_scm1_handle_complete(flen);
                                if (active_app == 2u) ui_need_redraw = 1;
                            }
                            continue;
                        }
                        if (g_smd_rx_pos > 0u) {
                            if (g_smd_rx_pos < 512u) g_net_rx_buf[g_smd_rx_pos++] = (uint8_t)b;
                            if (g_smd_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 496u) { g_smd_rx_pos = 0u; g_smd_rx_need = 0u; continue; }
                                g_smd_rx_need = 8u + plen;
                            }
                            if (g_smd_rx_pos >= g_smd_rx_need) {
                                uint32_t flen = g_smd_rx_pos;
                                g_smd_rx_pos = 0u; g_smd_rx_need = 0u;
                                modem_smd1_handle_complete(flen, &s2mpu_mode, &modem_word);
                                if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                            }
                            continue;
                        }
                        if (g_smic_rx_pos > 0u) {
                            if (g_smic_rx_pos < 512u) g_net_rx_buf[g_smic_rx_pos++] = (uint8_t)b;
                            if (g_smic_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 504u) { g_smic_rx_pos = 0u; g_smic_rx_need = 0u; continue; }
                                g_smic_rx_need = 8u + plen;
                            }
                            if (g_smic_rx_pos >= g_smic_rx_need) {
                                uint32_t flen = g_smic_rx_pos;
                                g_smic_rx_pos = 0u; g_smic_rx_need = 0u;
                                handle_smic_frame(flen);
                                if (active_app == 4u && sys_subtab == 2u) ui_need_redraw = 1;
                            }
                            continue;
                        }
                        if (g_swf_rx_pos > 0u) {
                            if (g_swf_rx_pos < 512u) g_net_rx_buf[g_swf_rx_pos++] = (uint8_t)b;
                            if (g_swf_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 496u) { g_swf_rx_pos = 0u; g_swf_rx_need = 0u; continue; }
                                g_swf_rx_need = 8u + plen;
                            }
                            if (g_swf_rx_pos >= g_swf_rx_need) {
                                uint32_t flen = g_swf_rx_pos;
                                g_swf_rx_pos = 0u; g_swf_rx_need = 0u;
                                wifi_swf1_handle_complete(flen);
                            }
                            continue;
                        }
                        if (beeper_rx_feed_byte((uint8_t)b, &ui_need_redraw)) {
                            continue;
                        }
                        if (net_rx_feed_byte((uint8_t)b, &ui_need_redraw)) {
                            continue;
                        }
                        if (b == 'F') {
                            g_fb_max_y = 0;
                            fb_clear(FB_BG);
                            con_puts_col(FB_AMBER, "\n[USB-CMD] 'F' received -> Rebooting to Fastboot...\n");
                            fb_flush();
                            (void)silo_reboot_to_fastboot();
                        } else if (b == 'P') {
                            usb_ring_replay_boot_log();
                            if (g_wifi_booted) {
                                usb_push_str("[WIFI-DIAG] rxoff="); usb_push_hex64((uint64_t)g_wifi_dma_rxoffset);
                                usb_push_str(" evmLen="); usb_push_hex64((uint64_t)g_wifi_evm_len);
                                usb_push_str(" evmSt="); usb_push_hex64((uint64_t)(uint32_t)g_wifi_evm_st);
                                usb_push_str(" ev="); usb_push_hex64((uint64_t)g_wifi_scan_ev_cnt);
                                usb_push_str(" ev69="); usb_push_hex64((uint64_t)g_wifi_scan_ev69_cnt);
                                usb_push_str(" bver="); usb_push_hex64((uint64_t)g_wifi_scan_last_ver);
                                usb_push_str(" blen="); usb_push_hex64((uint64_t)g_wifi_scan_last_blen);
                                if (g_wifi_dhcp_ip != 0u) {
                                    usb_push_str(" ip="); usb_push_ipv4(g_wifi_dhcp_ip);
                                    usb_push_str(" gw="); usb_push_ipv4(g_wifi_gw_ip);
                                    usb_push_str(" dns="); usb_push_ipv4(g_wifi_dns_ip);
                                    usb_push_str(" gwMac="); usb_push_mac6(g_wifi_gw_mac_hi, g_wifi_gw_mac_lo);
                                }
                                usb_push_str("\n");
                            }
                            if (g_cam_live_on || g_cam_last_stage != 0u) {
                                usb_push_str("[CAM-LIVE] stg="); usb_push_dec(g_cam_last_stage);
                                usb_push_str(" sel="); usb_push_dec(g_cam_sensor_sel);
                                usb_push_str(" pat="); usb_push_dec(g_cam_test_pat);
                                usb_push_str(" pon="); usb_push_hex64(g_cam_csis_pon);
                                usb_push_str(" s2="); usb_push_hex64(g_cam_s2mpu_res);
                                usb_push_str(" act="); usb_push_hex64(g_cam_csis_act);
                                usb_push_str(" ci="); usb_push_hex64(g_cam_csis_init);
                                usb_push_str(" wd="); usb_push_hex64(g_cam_wdma_arm);
                                usb_push_str(" ws="); usb_push_hex64(g_cam_wdma_st);
                                usb_push_str(" md="); usb_push_hex64(g_cam_mipi_dump);
                                usb_push_str(" s9="); usb_push_hex64(g_cam_scan9[0]);
                                usb_push_str("/"); usb_push_hex64(g_cam_scan9[1]);
                                usb_push_str("/"); usb_push_hex64(g_cam_scan9[2] & 0xFFFFULL);
                                usb_push_str(" st="); usb_push_hex64(g_cam_stream_res);
                                usb_push_str(" fc="); usb_push_dec(g_cam_frame_cnt);
                                usb_push_str("\n");
                            }
                        } else if (b == 'W') {
                            /* Disambiguate 1-byte 'W' (FETCH WEB) vs >=8-byte "WF..." (SWF1)! */
                            uint64_t next_rx = silo_usb_rx_byte();
                            if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x46ULL)) {
                                g_net_rx_buf[0] = 0x57u;
                                g_net_rx_buf[1] = 0x46u;
                                g_swf_rx_pos  = 2u;
                                g_swf_rx_need = 8u;
                            } else {
                                net_start_web_fetch(0u);
                                if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                            }
                        } else if (b == 'w') {
                            wifi_word = wifi_powerup_and_discover();
                            uint32_t wcls = silo_wifi_pcie1_read_cfg(0x08u);
                            usb_push_str("WIFI PCIE1: "); usb_push_hex64(wifi_word);
                            usb_push_str(" CLS="); usb_push_hex64((uint64_t)wcls);
                            usb_push_str(" BAR="); usb_push_hex64(g_wifi_bar_word);
                            usb_push_str(" CC="); usb_push_hex64((uint64_t)g_wifi_chip_id);
                            usb_push_str(" EROM="); usb_push_hex64(g_wifi_erom_word);
                            usb_push_str(" ARM="); usb_push_hex64(g_wifi_arm_core);
                            usb_push_str(" PCIE2="); usb_push_hex64(g_wifi_pcie2_core);
                            usb_push_str(" D11="); usb_push_hex64(g_wifi_d11_core);
                            usb_push_str(" MEM="); usb_push_hex64(g_wifi_sysmem_core);
                            usb_push_str(" TCM="); usb_push_hex64(g_wifi_tcm_word);
                            usb_push_str("\n");
                            if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                        } else if (b == 'f') {
                            /* Track WF-A/B/C: BCM4390 B1 (0x2A0000..0x5C0000) FWPKG + NVRAM + SBoot rTLV + MsgBuf! */
                            wifi_stage_trace(1u);
                            if ((g_wifi_pcie_word >> 56) != 0x07ULL) wifi_word = wifi_powerup_and_discover();
                            wifi_stage_trace(2u);
                            uint32_t arm_wrap = (uint32_t)(g_wifi_arm_core >> 32);
                            uint64_t sm       = silo_wifi_bcm_sysmem_size();
                            uint32_t ram_base = (uint32_t)(sm >> 32);
                            uint32_t ram_size = (uint32_t)(sm & 0xFFFFFFFFu);
                            if (ram_size == 0u) { ram_base = 0x002A0000u; ram_size = 0x00320000u; }
                            uint32_t ram_end  = ram_base + ram_size;
                            uint64_t raw_diag = silo_wifi_bcm_sysmem_probe_raw();
                            uint32_t sboot    = (uint32_t)(raw_diag & 0x2u);

                            uint64_t halt_r = 0ULL, boot_r = 0ULL, sb_r = 0ULL;
                            uint32_t fwpkg_ok = 0u, fw_off = 0u, fw_len = g_wifi_fw_size;
                            uint32_t sig_off = 0u, sig_len = 0u, fw_w = 0u, cal_w = 0u;
                            uint32_t nv_tok = 0u, ram_top = ram_end - 4u, vstat_addr = 0u, fw_mag = 0u;
                            ext4_stream_info_t fw_st;
                            memset(&fw_st, 0, sizeof(fw_st));

                            if (g_vendor_ext4.valid && g_wifi_fw_ino != 0u && arm_wrap != 0u) {
                                uint64_t ufs_pa = (uint64_t)(uintptr_t)g_ufs_dma_buf;
                                /* 1. Halt ARMCA7 (out of reset + OOBR dmp_ctrl SICF_CPUHALT=0x20) & clear tail */
                                wifi_stage_trace(3u);
                                halt_r = silo_wifi_bcm_arm_halt_reset(arm_wrap, 1u);
                                (void)silo_wifi_bcm_ram_write32(ram_end - 4u, 0u);

                                /* 2. Parse Broadcom FWPKG footer (last 20 B) & backward rTLVs (TAG_FW=1, TAG_SIG=2) */
                                wifi_stage_trace(4u);
                                if (g_wifi_fw_size >= 28u) {
                                    uint8_t fhdr[20];
                                    if (ext4_read_file_bytes(&g_vendor_ext4, ufs_pa, g_wifi_fw_ino,
                                                             g_wifi_fw_size - 20u, fhdr, 20u) == 20u) {
                                        uint32_t fver = le32_read(fhdr + 4u);
                                        uint32_t flen_p = le32_read(fhdr + 8u);
                                        uint32_t m0 = le32_read(fhdr + 12u);
                                        uint32_t m1 = le32_read(fhdr + 16u);
                                        fwpkg_ok = silo_wifi_bcm_fwpkg_check_hdr(m0, m1, fver, flen_p, g_wifi_fw_size);
                                        if (fwpkg_ok) {
                                            uint32_t left = g_wifi_fw_size - 20u;
                                            for (uint32_t step = 0u; step < 8u && left >= 8u; step++) {
                                                uint8_t uh[8];
                                                left -= 8u;
                                                if (ext4_read_file_bytes(&g_vendor_ext4, ufs_pa, g_wifi_fw_ino,
                                                                         left, uh, 8u) != 8u) break;
                                                uint32_t usz  = le32_read(uh + 0u);
                                                uint32_t utyp = le32_read(uh + 4u);
                                                if (usz > left) break;
                                                left -= usz;
                                                if (utyp == 1u) { fw_off = left; fw_len = usz; }
                                                else if (utyp == 2u) { sig_off = left; sig_len = usz; }
                                            }
                                        }
                                    }
                                }

                                /* 3. Stream 100% sparse-exact firmware [0..fw_len) into dongle RAM @ ram_base (0x2A0000) */
                                wifi_stage_trace(5u);
                                if (fw_off == 0u && fw_len > 0u && fw_len <= ram_size) {
                                    fw_w = ext4_stream_file_to_bcm_ram(&g_vendor_ext4, ufs_pa, g_wifi_fw_ino,
                                                                        fw_len, ram_base, &fw_st);
                                    fw_mag = silo_ext4_check_fw_magic(fw_st.hdr[0], fw_st.hdr[1], fw_st.hdr[2], fw_st.hdr[3]);
                                }

                                /* 4. Format bcmdhd.cal_4390_b1 via silo_wifi_bcm_nvram_step -> ramTop & nvram_csm */
                                wifi_stage_trace(6u);
                                if (g_wifi_cal_ino != 0u && g_wifi_cal_size > 0u && g_wifi_cal_size <= sizeof(g_wifi_raw_cal_buf)) {
                                    uint32_t rcal = ext4_read_file_bytes(&g_vendor_ext4, ufs_pa, g_wifi_cal_ino,
                                                                         0u, g_wifi_raw_cal_buf, g_wifi_cal_size);
                                    uint32_t st = 0u, nv_len = 0u;
                                    for (uint32_t i = 0u; i < rcal && nv_len < sizeof(g_wifi_nvram_buf) - 8u; i++) {
                                        uint64_t sr = silo_wifi_bcm_nvram_step(st, (uint32_t)g_wifi_raw_cal_buf[i]);
                                        if (sr >> 32) g_wifi_nvram_buf[nv_len++] = (uint8_t)((sr >> 8) & 0xFFu);
                                        st = (uint32_t)(sr & 0xFFu);
                                    }
                                    uint64_t sf = silo_wifi_bcm_nvram_step(st, 0u);
                                    if ((sf >> 32) && nv_len < sizeof(g_wifi_nvram_buf) - 8u) {
                                        g_wifi_nvram_buf[nv_len++] = 0u;
                                    }
                                    g_wifi_nvram_buf[nv_len++] = 0u; /* double-NUL end */
                                    while ((nv_len & 3u) != 0u) g_wifi_nvram_buf[nv_len++] = 0u;
                                    cal_w   = nv_len;
                                    ram_top = (ram_end - 4u) - nv_len;
                                    for (uint32_t i = 0u; i < nv_len; i += 4u) {
                                        (void)silo_wifi_bcm_ram_write32(ram_top + i, le32_read(g_wifi_nvram_buf + i));
                                    }
                                    nv_tok = silo_wifi_bcm_nvram_token(nv_len);
                                    (void)silo_wifi_bcm_ram_write32(ram_end - 4u, nv_tok);
                                }

                                /* 5. Write 128 B RNG rTLV (0xFEEDC0DE) below NVRAM */
                                uint32_t top_rng = silo_wifi_bcm_write_rng_rtlv(ram_top);
                                if (top_rng != 0u) ram_top = top_rng;

                                /* 6. Secure Boot rTLVs (FW_SIG + VSTAT + MEM_MAP + END) or Non-SBoot reset vector */
                                if (sboot && sig_len > 0u && sig_len <= sizeof(g_wifi_sig_buf)) {
                                    uint32_t sig_al   = (sig_len + 3u) & ~3u;
                                    uint32_t sig_addr = ram_top - 8u - sig_al;
                                    memset(g_wifi_sig_buf, 0, sig_al);
                                    (void)ext4_read_file_bytes(&g_vendor_ext4, ufs_pa, g_wifi_fw_ino,
                                                               sig_off, g_wifi_sig_buf, sig_len);
                                    for (uint32_t i = 0u; i < sig_al; i += 4u) {
                                        (void)silo_wifi_bcm_ram_write32(sig_addr + i, le32_read(g_wifi_sig_buf + i));
                                    }
                                    sb_r = silo_wifi_bcm_write_sboot_tail(ram_base, fw_len, sig_addr, sig_len, ram_top);
                                    vstat_addr = (uint32_t)(sb_r >> 32);
                                } else {
                                    (void)silo_wifi_bcm_ram_write32(0u, fw_st.hdr[0]);
                                }

                                /* 6b. Assert BCM4390 DAR WL/ARM power domain + HT clock (`dhd_pcie.c:3063`: 0xA0C=0x200, 0xA08=0x2) */
                                uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
                                if (pcie2_b != 0u) {
                                    uint32_t pwr0 = silo_wifi_bcm_read_bar0(pcie2_b, 0x0A0Cu);
                                    (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0A0Cu, pwr0 | 0x00000300u);
                                    uint32_t clk0 = silo_wifi_bcm_read_bar0(pcie2_b, 0x0A08u);
                                    (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0A08u, clk0 | 0x00000002u);
                                    (void)el2_delay_ms(2ULL);
                                }

                                /* 7. Release ARMCA7 (clear OOBR SICF_CPUHALT) & poll 0x5BFFFC (NEVER clobber nvTok!) */
                                wifi_stage_trace(7u);
                                boot_r = silo_wifi_bcm_arm_boot_and_wait(arm_wrap, ram_size, 2500u);
                            }

                            wifi_stage_trace(8u);
                            usb_push_str("WIFI FW BOOT: fwIno="); usb_push_hex64((uint64_t)g_wifi_fw_ino);
                            usb_push_str(" fwSize="); usb_push_hex64((uint64_t)g_wifi_fw_size);
                            usb_push_str(" fwBytes="); usb_push_hex64((uint64_t)fw_w);
                            usb_push_str(" data="); usb_push_hex64((uint64_t)fw_st.data_bytes);
                            usb_push_str(" zero="); usb_push_hex64((uint64_t)fw_st.zero_bytes);
                            usb_push_str(" calBytes="); usb_push_hex64((uint64_t)cal_w);
                            usb_push_str(" sm="); usb_push_hex64(sm);
                            usb_push_str(" rawDiag="); usb_push_hex64(raw_diag);
                            usb_push_str(" fwpkg="); usb_push_hex64((uint64_t)fwpkg_ok);
                            usb_push_str(" fwLen="); usb_push_hex64((uint64_t)fw_len);
                            usb_push_str(" sigLen="); usb_push_hex64((uint64_t)sig_len);
                            usb_push_str(" hdr0="); usb_push_hex64((uint64_t)fw_st.hdr[0]);
                            usb_push_str(" fwMag="); usb_push_hex64((uint64_t)fw_mag);
                            usb_push_str(" nvTok="); usb_push_hex64((uint64_t)nv_tok);
                            usb_push_str(" sb="); usb_push_hex64(sb_r);
                            usb_push_str(" armWrap="); usb_push_hex64((uint64_t)arm_wrap);
                            usb_push_str(" halt="); usb_push_hex64(halt_r);
                            usb_push_str(" boot="); usb_push_hex64(boot_r);
                            usb_push_str(" tcm="); usb_push_hex64((uint64_t)silo_wifi_bcm_ram_read32(ram_end - 4u));
                            if (vstat_addr != 0u) {
                                usb_push_str(" vstat0="); usb_push_hex64((uint64_t)silo_wifi_bcm_ram_read32(vstat_addr));
                                usb_push_str(" vstat1="); usb_push_hex64((uint64_t)silo_wifi_bcm_ram_read32(vstat_addr + 4u));
                            }
                            if (boot_r >> 63) {
                                uint32_t sh_addr = (uint32_t)(boot_r & 0xFFFFFFFFu);
                                /* Wait for BCM4390 firmware to finish pciedev_attach (re-read ram_end-4 because shared_addr moves 0x48a14c -> 0x520800!) */
                                uint32_t sh_flg = 0u, sh_trap = 0u, sh_cons = 0u, sh_fwid = 0u, sh_ri = 0u;
                                for (uint32_t wms = 0u; wms < 250u; wms++) {
                                    uint32_t cur_sh = silo_wifi_bcm_ram_read32(ram_end - 4u);
                                    if (cur_sh >= ram_base && cur_sh + 0x60u <= ram_end && (cur_sh & 3u) == 0u) {
                                        sh_addr = cur_sh;
                                    }
                                    sh_flg  = silo_wifi_bcm_ram_read32(sh_addr + 0x00u);
                                    sh_trap = silo_wifi_bcm_ram_read32(sh_addr + 0x04u);
                                    sh_cons = silo_wifi_bcm_ram_read32(sh_addr + 0x14u);
                                    sh_fwid = silo_wifi_bcm_ram_read32(sh_addr + 0x1Cu);
                                    sh_ri   = silo_wifi_bcm_ram_read32(sh_addr + 0x30u);
                                    if ((sh_ri >= ram_base && sh_ri < ram_end) || (sh_flg & 0x600u) != 0u) break;
                                    (void)el2_delay_ms(10ULL);
                                }
                                usb_push_str(" shared="); usb_push_hex64((uint64_t)sh_addr);
                                usb_push_str(" flags="); usb_push_hex64((uint64_t)sh_flg);
                                usb_push_str(" trap="); usb_push_hex64((uint64_t)sh_trap);
                                usb_push_str(" fwid="); usb_push_hex64((uint64_t)sh_fwid);
                                usb_push_str(" ringInfo="); usb_push_hex64((uint64_t)sh_ri);
                                usb_push_str(" cons="); usb_push_hex64((uint64_t)sh_cons);
                                usb_push_str("\n");
                                g_wifi_cons_addr = sh_cons;
                                g_wifi_ram_base  = ram_base;
                                g_wifi_ram_end   = ram_end;
                                if (sh_ri == 0u) {
                                    usb_push_str("SH_DUMP:");
                                    for (uint32_t k = 0u; k < 16u; k++) {
                                        usb_push_str(" "); usb_push_hex64((uint64_t)silo_wifi_bcm_ram_read32(sh_addr + k * 4u));
                                    }
                                    usb_push_str("\n");
                                }

                                wifi_stage_trace(9u);
                                if (wifi_msgbuf_init_rings(sh_addr)) {
                                    wifi_stage_trace(10u);
                                    uint8_t rbuf[256];
                                    uint32_t rlen = 0u;
                                    int32_t fw_st_code = 0;
                                    int mac_rc = wifi_msgbuf_ioctl_var(1u, 1000u, rbuf, 32u, &rlen, &fw_st_code);
                                    if (mac_rc == 1 && rlen >= 6u) {
                                        for (uint32_t m = 0u; m < 6u; m++) g_wifi_mac[m] = rbuf[m];
                                        static const char hx[] = "0123456789abcdef";
                                        usb_push_str("MAC=");
                                        for (uint32_t m = 0u; m < 6u; m++) {
                                            if (m > 0u) usb_ring_push(':');
                                            usb_ring_push(hx[rbuf[m] >> 4]);
                                            usb_ring_push(hx[rbuf[m] & 0xFu]);
                                        }
                                        usb_push_str("\n");
                                    } else {
                                        uint64_t r6 = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 6u);
                                        uint64_t r7 = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 7u);
                                        uint64_t r2 = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 2u);
                                        el2_dcache_civac_range(r6, 64ULL);
                                        el2_dcache_civac_range(r7, 64ULL);
                                        el2_dcache_civac_range(r2, 64ULL);
                                        uint32_t p2b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
                                        usb_push_str("MAC_RC="); usb_push_hex64((uint64_t)(uint32_t)mac_rc);
                                        usb_push_str(" ST="); usb_push_hex64((uint64_t)(uint32_t)fw_st_code);
                                        usb_push_str(" h2dW="); usb_push_hex64((uint64_t)g_wifi_h2d_ctrl_widx);
                                        usb_push_str(" h2dR="); usb_push_hex64((uint64_t)(*(volatile uint32_t *)(uintptr_t)r6));
                                        usb_push_str(" d2hW="); usb_push_hex64((uint64_t)(*(volatile uint32_t *)(uintptr_t)r7));
                                        usb_push_str(" c0="); usb_push_hex64((uint64_t)(*(volatile uint32_t *)(uintptr_t)r2));
                                        usb_push_str(" dbi04="); usb_push_hex64((uint64_t)el2_hw_read32(0x13400004ULL));
                                        usb_push_str(" dbi10="); usb_push_hex64((uint64_t)el2_hw_read32(0x13400010ULL));
                                        usb_push_str(" dbi20="); usb_push_hex64((uint64_t)el2_hw_read32(0x13400020ULL));
                                        usb_push_str(" ep04="); usb_push_hex64((uint64_t)silo_wifi_pcie1_read_cfg(0x04u));
                                        usb_push_str(" epAer="); usb_push_hex64((uint64_t)silo_wifi_pcie1_read_cfg(0x104u));
                                        usb_push_str(" rcAer="); usb_push_hex64((uint64_t)el2_hw_read32(0x13400104ULL));
                                        usb_push_str(" smmu="); usb_push_hex64((uint64_t)el2_hw_read32(0x131C0000ULL));
                                        usb_push_str(" s2c="); usb_push_hex64((uint64_t)el2_hw_read32(0x131F0000ULL));
                                        usb_push_str(" s2f="); usb_push_hex64((uint64_t)el2_hw_read32(0x131F2000ULL));
                                        usb_push_str(" irq="); usb_push_hex64(((uint64_t)el2_hw_read32(0x13120004ULL) << 32) | (uint64_t)el2_hw_read32(0x13120008ULL));
                                        usb_push_str(" sh730="); usb_push_hex64((uint64_t)el2_hw_read32(0x13020730ULL));
                                        usb_push_str(" m5000="); usb_push_hex64((uint64_t)(*(volatile uint32_t *)(uintptr_t)silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 5u)));
                                        if (p2b != 0u) {
                                            usb_push_str(" p140="); usb_push_hex64((uint64_t)silo_wifi_bcm_read_bar0(p2b, 0x140u));
                                            usb_push_str(" p144="); usb_push_hex64((uint64_t)silo_wifi_bcm_read_bar0(p2b, 0x144u));
                                            usb_push_str(" p148="); usb_push_hex64((uint64_t)silo_wifi_bcm_read_bar0(p2b, 0x148u));
                                            usb_push_str(" p610="); usb_push_hex64((uint64_t)silo_wifi_bcm_read_bar0(p2b, 0x610u));
                                            usb_push_str(" pc10="); usb_push_hex64((uint64_t)silo_wifi_bcm_read_bar0(p2b, 0xC10u));
                                        }
                                        usb_push_str("\n");
                                    }
                                    int ver_rc = wifi_msgbuf_ioctl_var(0u, 1000u, rbuf, 200u, &rlen, &fw_st_code);
                                    if (ver_rc == 1 && rlen > 0u) {
                                        usb_push_str("VER=");
                                        uint32_t vn = (rlen < 190u) ? rlen : 190u;
                                        for (uint32_t v = 0u; v < vn && rbuf[v] != 0u; v++) {
                                            uint8_t ch = rbuf[v];
                                            usb_ring_push((ch >= 0x20u && ch <= 0x7Eu) ? (char)ch : ' ');
                                        }
                                        usb_push_str("\n");
                                    }
                                    /* Stream factory CLM regulatory blob (bcmdhd_clm.blob_4390_b1) via WLC_SET_VAR "clmload" so 2.4/5/6 GHz channels & WLC_UP work! */
                                    wifi_stage_trace(11u);
                                    if (g_vendor_ext4.valid && g_wifi_clm_ino != 0u && g_wifi_clm_size > 0u) {
                                        uint64_t ufs_pa = (uint64_t)(uintptr_t)g_ufs_dma_buf;
                                        uint8_t clm_pkt[8 + 12 + 1400];
                                        uint32_t off = 0u, ok_chunks = 0u;
                                        int32_t clm_st = 0;
                                        while (off < g_wifi_clm_size) {
                                            uint32_t clen = g_wifi_clm_size - off;
                                            if (clen > 1400u) clen = 1400u;
                                            uint16_t flg = 0x1001u; /* DLOAD_HANDLER_VER(1)<<12 | DL_CRC_NOT_INUSE */
                                            if (off == 0u) flg |= 0x0002u; /* DL_BEGIN */
                                            if (off + clen >= g_wifi_clm_size) flg |= 0x0004u; /* DL_END */
                                            clm_pkt[0]='c'; clm_pkt[1]='l'; clm_pkt[2]='m'; clm_pkt[3]='l';
                                            clm_pkt[4]='o'; clm_pkt[5]='a'; clm_pkt[6]='d'; clm_pkt[7]=0;
                                            clm_pkt[8]  = (uint8_t)(flg & 0xFFu); clm_pkt[9]  = (uint8_t)(flg >> 8);
                                            clm_pkt[10] = 2u; clm_pkt[11] = 0u; /* DL_TYPE_CLM = 2 */
                                            clm_pkt[12] = (uint8_t)(clen & 0xFFu); clm_pkt[13] = (uint8_t)((clen >> 8) & 0xFFu);
                                            clm_pkt[14] = (uint8_t)((clen >> 16) & 0xFFu); clm_pkt[15] = (uint8_t)((clen >> 24) & 0xFFu);
                                            clm_pkt[16] = 0u; clm_pkt[17] = 0u; clm_pkt[18] = 0u; clm_pkt[19] = 0u;
                                            (void)ext4_read_file_bytes(&g_vendor_ext4, ufs_pa, g_wifi_clm_ino, off, clm_pkt + 20u, clen);
                                            int crc_rc = wifi_msgbuf_ioctl_large(263u, clm_pkt, 20u + clen, 800u, &clm_st);
                                            if (crc_rc != 1) break;
                                            ok_chunks++;
                                            off += clen;
                                        }
                                        usb_push_str("CLM="); usb_push_hex64(((uint64_t)ok_chunks << 32) | (uint64_t)(uint32_t)clm_st);
                                        usb_push_str(" sz="); usb_push_hex64((uint64_t)g_wifi_clm_size);
                                        usb_push_str("\n");
                                    }
                                    wifi_stage_trace(12u);
                                    wifi_enable_radio_events();
                                    uint8_t isup_req[8] = { 'i','s','u','p',0, 0,0,0 };
                                    uint8_t isup_out[8] = { 0 };
                                    uint32_t isup_len = 0u;
                                    int32_t isup_st = 0;
                                    (void)wifi_msgbuf_ioctl_raw(262u, isup_req, 5u, 4u, 400u, isup_out, 8u, &isup_len, &isup_st);
                                    /* Post 256 RX buffers right after CLM & WLC_UP so D11 RX FIFO is full BEFORE join/EAPOL/DHCP! */
                                    wifi_flow_post_rx_pool(256u);
                                    if (g_wifi_is_up) {
                                        usb_push_str("WLC_UP=OK ISUP=");
                                        usb_push_hex64((uint64_t)(isup_out[0] | ((uint32_t)isup_out[1] << 8)));
                                        usb_push_str("\n");
                                    }
                                }
                                /* Optional console tail dump from BCM4390 hnd_cons_t (+8=buf, +12=sz, +16=idx) */
                                if (sh_cons >= ram_base && sh_cons + 20u < ram_end) {
                                    uint32_t log_buf = silo_wifi_bcm_ram_read32(sh_cons + 8u);
                                    uint32_t log_sz  = silo_wifi_bcm_ram_read32(sh_cons + 12u);
                                    uint32_t log_idx = silo_wifi_bcm_ram_read32(sh_cons + 16u);
                                    if (log_buf >= ram_base && log_buf < ram_end && log_sz >= 64u && log_sz <= 65536u) {
                                        usb_push_str("FW_CONS: ");
                                        uint32_t n = (log_idx > 0u && log_idx < 160u) ? log_idx : 160u;
                                        uint32_t start = (log_idx > n) ? (log_idx - n) : 0u;
                                        for (uint32_t o = (start & ~3u); o < start + n && (log_buf + o) < ram_end; o += 4u) {
                                            uint32_t cw = silo_wifi_bcm_ram_read32(log_buf + o);
                                            for (uint32_t k = 0u; k < 4u; k++) {
                                                uint8_t ch = (uint8_t)((cw >> (k * 8u)) & 0xFFu);
                                                if (ch >= 0x20u && ch <= 0x7Eu) usb_ring_push((char)ch);
                                                else if (ch == '\n') usb_ring_push(' ');
                                            }
                                        }
                                        usb_push_str("\n");
                                    }
                                }
                            } else {
                                usb_push_str("\n");
                            }
                            wifi_stage_trace(99u);
                        } else if (b == 'c') {
                            uint64_t pmic_r = silo_cam_hw_acpm_enable_rails();
                            uint64_t scan4  = silo_cam_hw_i2c_scan(0x108B0000ULL); /* hsi2c_4: expect 0x75, 0x77 */
                            uint64_t slg_r  = silo_cam_hw_slg51002_init();
                            uint64_t sens_r = silo_cam_hw_probe_sensors();
                            uint64_t scan5  = silo_cam_hw_i2c_scan(0x108C0000ULL); /* hsi2c_5: expect 0x24, 0x3D */
                            uint64_t scan3  = silo_cam_hw_i2c_scan(0x108A0000ULL); /* hsi2c_3: expect 0x1A, 0x51 */
                            cam_sid = sens_r;
                            usb_push_str("CAM HW ON: S2MPG15="); usb_push_hex64(pmic_r);
                            usb_push_str(" SLG51002="); usb_push_hex64(slg_r);
                            usb_push_str(" SENSORS="); usb_push_hex64(sens_r);
                            usb_push_str(" SLG16="); usb_push_hex64((sens_r >> 40) & 0xFFFFULL);
                            usb_push_str(" FRONT="); usb_push_hex64((sens_r >> 20) & 0xFFFFULL);
                            usb_push_str(" REAR="); usb_push_hex64(sens_r & 0xFFFFULL);
                            usb_push_str(" SCAN4="); usb_push_hex64(scan4);
                            usb_push_str(" SCAN5="); usb_push_hex64(scan5);
                            usb_push_str(" SCAN3="); usb_push_hex64(scan3);
                            usb_push_str("\n");
                            if (active_app == 2u) ui_need_redraw = 1;
                        } else if (b == 'k') {
                            cam_usb_diag_stream_test(&cam_sid);
                            if (active_app == 2u) ui_need_redraw = 1;
                        } else if (b == 'K') {
                            active_app = 2u; kbd_open = 0u; ui_need_redraw = 1;
                            usb_push_str("CAM TAB OPENED LIVE\n");
                        } else if (b == 'C') {
                            /* Disambiguate 1-byte 'C' (CAM HW+CSIS OFF) vs >=8-byte "CM..." (SCM1)! */
                            uint64_t next_rx = silo_usb_rx_byte();
                            if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x4DULL)) {
                                g_net_rx_buf[0] = 0x43u;
                                g_net_rx_buf[1] = 0x4Du;
                                g_scm_rx_pos  = 2u;
                                g_scm_rx_need = 8u;
                            } else {
                                if (g_cam_live_on) {
                                    cam_live_leave();
                                } else {
                                    (void)silo_cam_csis_power_off();
                                    (void)silo_cam_hw_power_off();
                                }
                                usb_push_str("CAM HW + CSIS OFF\n");
                                if (active_app == 2u) ui_need_redraw = 1;
                            }
                        } else if (b == 'd') {
                            wifi_run_dhcp_and_ping();
                            if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                        } else if (b == 'M') {
                            /* Disambiguate 1-byte 'M' (Modem wake) vs "MD..." (SMD1) vs "MC..." (SMIC)! */
                            uint64_t next_rx = silo_usb_rx_byte();
                            if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x44ULL)) {
                                g_net_rx_buf[0] = 0x4Du;
                                g_net_rx_buf[1] = 0x44u;
                                g_smd_rx_pos  = 2u;
                                g_smd_rx_need = 8u;
                            } else if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x43ULL)) {
                                g_net_rx_buf[0] = 0x4Du;
                                g_net_rx_buf[1] = 0x43u;
                                g_smic_rx_pos  = 2u;
                                g_smic_rx_need = 8u;
                            } else {
                                modem_wake_and_probe(1u, &s2mpu_mode, &modem_word);
                                if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                            }
                        } else if (b == 'm') {
                            modem_wake_and_probe(0u, &s2mpu_mode, &modem_word);
                            if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                        } else if (b == 'L') {
                            (void)silo_modem_power_off_s5400();
                            g_modem_s2mpu_word = silo_modem_s2mpu_cage(MODEM_DMA_BASE, 0x00200000ULL, 0u);
                            g_modem_pcie_word  = silo_modem_probe_safe();
                            modem_word         = g_modem_pcie_word;
                            s2mpu_mode = 0u;
                            usb_push_str("MODEM POWERED OFF & S2MPU LOCKED (DENY ALL)\n");
                            if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                        } else if (b == 'U') {
                            active_app = 0u; kbd_open = 0u; ui_need_redraw = 1;
                        } else if (b == 'B') {
                            active_app = 1u; ui_need_redraw = 1;
                        } else if (b == 'V') {
                            /* Disambiguate 1-byte 'V' (VAULT tab) vs >=8-byte "VL..." (SVL1 Secret Store)! */
                            uint64_t next_rx = silo_usb_rx_byte();
                            if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x4CULL)) {
                                g_net_rx_buf[0] = 0x56u;
                                g_net_rx_buf[1] = 0x4Cu;
                                g_svl_rx_pos  = 2u;
                                g_svl_rx_need = 8u;
                            } else {
                                active_app = 3u; kbd_open = 0u; ui_need_redraw = 1;
                            }
                        } else if (b == 'T') {
                            active_app = 4u; kbd_open = 0u; ui_need_redraw = 1; sys_need_full = 1;
                        } else if (b == 'H') {
                            if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_beep();
                            usb_push_str("HAPTICS BEEP\n");
                        } else if (b == 'R') {
                            if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_audio_ringtone(0ULL);
                            usb_push_str("AUDIO RINGTONE\n");
                        } else if (b == 'O') {
                            if (g_cam_live_on) cam_live_leave();
                            (void)silo_modem_power_off_s5400();
                            g_fb_max_y = 0;
                            fb_clear(FB_BG);
                            con_puts_col(FB_AMBER, "\n[USB 'O'] POWERING OFF cleanly via PSCI SYSTEM_OFF...\n");
                            fb_flush();
                            el2_psci_system_off();
                        } else if (b == 'y') {
                            /* Direct Zero-Proxy Wi-Fi 7 Beeper Client API v5.0.0 sync (Vault Slot 0/1) */
                            (void)beeper_wifi_direct_sync(&ui_need_redraw, 1);
                        } else if (b == 'h') {
                            /* Wave 17/18: Switch UI to HW CHIPS Dashboard IMMEDIATELY using cached telemetry (zero USB block!) */
                            if (usb_online) g_hw_online_mask |= (1u << 6);
                            if (g_wifi_booted) g_hw_online_mask |= (1u << 8);
                            if (g_modem_pcie_word >> 56 == 6ULL) g_hw_online_mask |= (1u << 10);
                            if (g_cam_pmic_id != 0u) g_hw_online_mask |= (1u << 11);
                            if (g_batt_soc_pct <= 100u) bat_pct = g_batt_soc_pct;
                            active_app = 4u; sys_subtab = 2u; kbd_open = 0u;
                            prev_hwdash_btn = 0xFFu; ui_need_redraw = 1; sys_need_full = 1;
                            usb_push_str("HW CHIPS CACHED: mask="); usb_push_hex64((uint64_t)g_hw_online_mask);
                            usb_push_str(" aud="); usb_push_dec((uint64_t)g_audio_mask);
                            usb_push_str(" bt="); usb_push_hex64(g_bt_word);
                            usb_push_str(" nfc="); usb_push_hex64(g_nfc_word);
                            usb_push_str(" comp="); usb_push_hex64(g_comp_word);
                            usb_push_str(" mic="); usb_push_hex64(g_mic_rails_word);
                            usb_push_str(" aoc="); usb_push_hex64(g_mic_aoc_word);
                            usb_push_str(" soc="); usb_push_dec((uint64_t)bat_pct); usb_push_str("%\n");
                        } else if (b == 'A') {
                            hw_probe_stereo_audio(1);
                            if (active_app == 4u && sys_subtab == 2u) ui_need_redraw = 1;
                        } else if (b == 'z') {
                            hw_probe_bt_live(1);
                            if (active_app == 4u && sys_subtab == 2u) ui_need_redraw = 1;
                        } else if (b == 'N') {
                            hw_probe_nfc_ese_fp_live(1);
                            if (active_app == 4u && sys_subtab == 2u) ui_need_redraw = 1;
                        } else if (b == 'Q') {
                            hw_probe_companions_live(1);
                            if (g_batt_soc_pct <= 100u) bat_pct = g_batt_soc_pct;
                            if (active_app == 4u && sys_subtab == 2u) ui_need_redraw = 1;
                        } else if (b == 'G') {
                            hw_probe_mic_live(1, 1);
                            if (active_app == 4u && sys_subtab == 2u) ui_need_redraw = 1;
                        } else if (b == 'J') {
                            /* Trigger live untethered Wi-Fi 7 SIP call to auto-learned SIP gateway */
                            uint64_t d911 = silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(0ULL, 5u), 5u), 5u);
                            d911 = silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(d911, 1u), 2u), 3u), 4u);
                            dial_state = d911;
                            call_start_from_dialer(dial_state);
                            active_app = 0u; ui_need_redraw = 1;
                            usb_push_str("SIP CALL START: route="); usb_push_dec(g_call_route);
                            usb_push_str(" srv="); usb_push_ipv4(g_sip_server_ip ? g_sip_server_ip : g_wifi_gw_ip);
                            usb_push_str(" mac="); usb_push_mac6(g_sip_server_mac_hi, g_sip_server_mac_lo);
                            usb_push_str("\n");
                        } else if (b == 'j') {
                            usb_push_str("SIP CALL END: state="); usb_push_dec(g_call_state);
                            usb_push_str(" rtpPkts="); usb_push_dec(g_call_rtp_pkts);
                            usb_push_str(" vu="); usb_push_dec(g_call_vu_level);
                            usb_push_str(" srv="); usb_push_ipv4(g_sip_server_ip);
                            usb_push_str(" bpProxy="); usb_push_ipv4(g_beeper_proxy_ip);
                            usb_push_str(" bpUnread="); usb_push_dec(g_beeper_total_unread);
                            usb_push_str("\n");
                            if (g_call_state != 0u) { call_hangup_active(); ui_need_redraw = 1; }
                        } else if (b == 'E') {
                            silo_fault_dump_usb();
#if SILO_DEBUG_CRASH_GUARD
                        } else if (b == '!') {
                            struct el2_guard_ctx tctx;
                            g_guard_subsys = 2u; /* SELF_TEST */
                            g_guard_op     = 1u; /* UDF_TRAP */
                            if (el2_guard_enter(&tctx) == 0) {
                                el2_debug_trigger_udf();
                                el2_guard_leave(&tctx);
                                usb_push_str("CRASH_GUARD_TEST: FAIL no trap\n");
                            } else {
                                silo_fault_record((uint32_t)tctx.vec_kind, 2u, 1u,
                                                  tctx.esr, tctx.elr, tctx.far,
                                                  tctx.fault_lr, tctx.fault_sp, 0xCAFEBEEFULL);
                                usb_push_str("CRASH_GUARD_TEST: OK trapped=1 esr=");
                                usb_push_hex64(tctx.esr);
                                usb_push_str(" elr=");
                                usb_push_hex64(tctx.elr);
                                usb_push_str("\n");
                            }
#endif
                        } else {
                            usb_ring_push((char)b);
                        }
                    }
                    usb_tx_drain_chunk();
                }

                /* 3. Event-driven Synaptics S3908 touch poll (3-state: 0=IDLE, 1=DOWN, 2=LIFT) */
                uint64_t touch = 0ULL;
                if ((touch_p == 1 || touch_p == 2) &&
                    (silo_touch_attn_active() != 0 || (now - last_touch_tick) >= (freq / 60ULL))) {
                    last_touch_tick = now;
                    if (touch_p == 1) touch = silo_touch_poll();
                    else { touch = silo_touch_poll_v2(tcm2_seq); tcm2_seq ^= 1; }
                }
                uint64_t touch_st = touch >> 32;

                if (touch_st == 1ULL) {
                    uint32_t rx = (uint32_t)(touch & 0xFFFFULL);
                    uint32_t ry = (uint32_t)((touch >> 16) & 0xFFFFULL);
                    uint32_t tx = (uint32_t)(((uint64_t)rx * (uint64_t)g_hw.fb_width)  / ((uint64_t)touch_max_x + 1ULL));
                    uint32_t ty = (uint32_t)(((uint64_t)ry * (uint64_t)g_hw.fb_height) / ((uint64_t)touch_max_y + 1ULL));
                    if (tx >= g_hw.fb_width)  tx = g_hw.fb_width - 1u;
                    if (ty >= g_hw.fb_height) ty = g_hw.fb_height - 1u;
                    last_touch = (1ULL << 32) | ((uint64_t)ty << 16) | (uint64_t)tx;
                    last_tx = tx;
                    last_ty = ty;

                    int is_fresh_down = !touch_down;
                    touch_down = 1;

                    /* Always test the persistent 5-app bottom dock first! */
                    uint32_t dock_hit = silo_shell_dock_hit_test(tx, ty);
                    if (dock_hit != 0xFFu) {
                        if (is_fresh_down || dock_hit != prev_dock) {
                            prev_dock = dock_hit;
                            if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                            if (dock_hit != active_app) {
                                active_app = dock_hit;
                                kbd_open = 0u;
                                prev_key = 0xFFu;
                                dial_pressed = 0xFFu;
                                g_beeper_pressed = 0xFFu;
                                vault_pressed = 0xFFu;
                                cam_shutter_down = 0;
                                if (active_app == 4u) sys_need_full = 1;
                                ui_need_redraw = 1;
                            } else {
                                (void)silo_shell_draw_dock(active_app, dock_hit, g_beeper_total_unread);
                                fb_flush_rows(2740u, 216u);
                            }
                        }
                    } else if (is_fresh_down && ty >= 276u && ty < 2740u) {
                        if (active_app == 0u) {
                            /* PHONE (Live In-Call SiloCallUi OR Dialer + DTMF/SIP/SIT Call) */
                            if (g_call_state != 0u) {
                                uint32_t cb = silo_call_ui_hit_test(tx, ty);
                                if (cb != 0xFFu) {
                                    if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                    g_prev_call_btn = cb;
                                    if (cb == 0u) {
                                        g_call_flags ^= 0x01u; /* MUTE */
                                    } else if (cb == 1u) {
                                        g_call_flags ^= 0x02u; /* SPEAKER */
                                    } else if (cb == 2u) {
                                        g_call_flags ^= 0x04u; /* DTMF */
                                        g_call_dtmf_tone = (g_call_flags & 0x04u) ? 5u : 0u;
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_audio_dtmf_tone(5u);
                                    } else if (cb == 3u) {
                                        call_hangup_active();
                                        dial_flags &= ~0x08u;
                                    }
                                    ui_need_redraw = 1;
                                }
                            } else {
                                uint32_t key = silo_ui_hit_test(tx, ty);
                                if (key != 0xFFu) {
                                    if (key <= 11u) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_audio_dtmf_tone((uint64_t)key);
                                        dial_flags &= ~0x08u;
                                        dial_state = silo_ui_dial_step(dial_state, key);
                                        dial_pressed = key;
                                        ui_need_redraw = 1;
                                    } else if (key == 13u) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                        dial_flags &= ~0x08u;
                                        dial_state = silo_ui_dial_step(dial_state, key);
                                        dial_pressed = key;
                                        ui_need_redraw = 1;
                                    } else if (key == 12u) {
                                        if (silo_ui_dial_state_len(dial_state) > 0u) {
                                            dial_flags |= 0x08u;
                                            call_start_from_dialer(dial_state);
                                            if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_audio_ringtone(0ULL);
                                        } else if (g_hapt_online && !g_hw.is_qemu_virt) {
                                            (void)silo_haptics_click();
                                        }
                                        dial_pressed = key;
                                        ui_need_redraw = 1;
                                    } else if (key == 14u) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                        active_app = 3u; /* Jump straight to VAULT tab! */
                                        dial_pressed = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (key == 15u) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                        (void)silo_ui_draw_key(15u, 1u);
                                        fb_flush_rows(2456u, 260u);
                                        (void)silo_reboot_to_fastboot();
                                    }
                                }
                            }
                        } else if (active_app == 1u) {
                            /* BEEPER (Inbox + Quick-Reply + Dirty-Rect QWERTY Compose) */
                            if (kbd_open) {
                                if (ty >= 1732u && ty <= 1844u && tx >= 1160u) {
                                    /* [X] close compose keyboard */
                                    if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                    kbd_open = 0u;
                                    prev_key = 0xFFu;
                                    ui_need_redraw = 1;
                                } else if (ty < 1640u) {
                                    /* Allow selecting inbox thread slot while keyboard is open */
                                    uint32_t btn = silo_beeper_hit_test(tx, ty);
                                    if (btn <= 3u) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                        g_beeper_sel_slot = btn;
                                        g_beeper_slots[btn].unread = 0u;
                                        beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                                        fb_flush_rows(1732u, 112u);
                                    }
                                } else {
                                    /* Dirty-rect QWERTY keyboard tap (ZERO full-screen flash!) */
                                    uint32_t k = silo_kbd_hit_test(tx, ty, kbd_mode);
                                    if (k != 0xFFu) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                        if (k == 0x0Fu) {
                                            kbd_mode ^= 1u;
                                            prev_key = 0xFFu;
                                            (void)silo_kbd_draw(kbd_mode, 0xFFu);
                                            fb_flush_rows(1860u, 856u);
                                        } else if (k == 0x08u) {
                                            if (compose_len > 0u) compose_len--;
                                            prev_key = k;
                                            uint64_t b = silo_kbd_key_bounds(k, kbd_mode);
                                            (void)silo_kbd_draw_key(k, kbd_mode, 1u);
                                            beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                                            fb_flush_rows(1732u, 112u);
                                            if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                        } else if (k == 0x0Du) {
                                            prev_key = k;
                                            uint64_t b = silo_kbd_key_bounds(k, kbd_mode);
                                            (void)silo_kbd_draw_key(k, kbd_mode, 1u);
                                            if (compose_len > 0u) {
                                                beeper_send_composed_reply(g_beeper_sel_slot, compose_buf, compose_len);
                                                compose_len = 0u;
                                                if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_audio_ringtone(1ULL);
                                            }
                                            beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                                            fb_flush_rows(1732u, 112u);
                                            if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                        } else if (k >= 0x20u && k <= 0x7Eu) {
                                            if (compose_len < sizeof(compose_buf) - 1u) {
                                                compose_buf[compose_len++] = (char)k;
                                            }
                                            prev_key = k;
                                            uint64_t b = silo_kbd_key_bounds(k, kbd_mode);
                                            (void)silo_kbd_draw_key(k, kbd_mode, 1u);
                                            beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                                            fb_flush_rows(1732u, 112u);
                                            if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                        }
                                    }
                                }
                            } else if (ty >= 1656u && ty <= 1800u) {
                                /* Open QWERTY Compose keyboard! */
                                if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                kbd_open = 1u;
                                prev_key = 0xFFu;
                                fb_fill_rect(0u, 1656u, g_hw.fb_width, 2736u - 1656u, FB_BG);
                                beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                                (void)silo_kbd_draw(kbd_mode, 0xFFu);
                                fb_flush_rows(1656u, 2736u - 1656u);
                            } else {
                                uint32_t btn = silo_beeper_hit_test(tx, ty);
                                if (btn != 0xFFu) {
                                    if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                    if (btn <= 3u) {
                                        g_beeper_sel_slot = btn;
                                        g_beeper_slots[btn].unread = 0u;
                                        uint32_t sseq = g_beeper_tx_seq++;
                                        beeper_usb_push_word(silo_beeper_encode_read_receipt_hdr(btn, sseq), 8u);
                                        beeper_usb_push_word(silo_beeper_encode_read_receipt_pay(btn), 2u);
                                    } else if (btn >= 4u && btn <= 8u) {
                                        uint32_t rid = silo_beeper_btn_to_reply(btn);
                                        uint32_t sseq = g_beeper_tx_seq++;
                                        beeper_usb_push_word(silo_beeper_encode_quick_reply_hdr(g_beeper_sel_slot, rid, sseq), 8u);
                                        beeper_usb_push_word(silo_beeper_encode_quick_reply_pay(g_beeper_sel_slot, rid), 4u);
                                        g_beeper_last_reply = rid;
                                    } else if (btn == 9u) {
                                        kbd_open = 1u;
                                        prev_key = 0xFFu;
                                    } else if (btn == 10u) {
                                        if (g_wifi_dhcp_ip != 0u &&
                                            (g_beeper_direct_ip != 0u || (g_secret_unlocked && (g_secret_occ_mask & 2u)))) {
                                            (void)beeper_wifi_direct_sync(&ui_need_redraw, 0);
                                        } else {
                                            g_beeper_slots[g_beeper_sel_slot].unread = 0u;
                                            uint32_t sseq = g_beeper_tx_seq++;
                                            beeper_usb_push_word(silo_beeper_encode_read_receipt_hdr(g_beeper_sel_slot, sseq), 8u);
                                            beeper_usb_push_word(silo_beeper_encode_read_receipt_pay(g_beeper_sel_slot), 2u);
                                        }
                                        g_beeper_last_reply = 5u;
                                    }
                                    g_beeper_pressed = btn;
                                    ui_need_redraw = 1;
                                }
                            }
                        } else if (active_app == 2u) {
                            /* CAM (SiloCameraOps 6-button state machine: LENS, LIVE/BAR, EV+, SHUTTER, EV-, RE-LOCK CSIS6) */
                            uint32_t ck = silo_camera_hit_test(tx, ty);
                            if (ck <= 5u) {
                                if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                uint32_t old_sel = g_cam_sensor_sel;
                                g_cam_ops = silo_cam_ops_step(g_cam_ops, ck);
                                uint32_t ops_lens = silo_cam_ops_get_field(g_cam_ops, 0u);
                                uint32_t ops_pat  = silo_cam_ops_get_field(g_cam_ops, 5u);
                                uint32_t ops_act  = silo_cam_ops_get_field(g_cam_ops, 8u);
                                g_cam_sensor_sel  = ops_lens ? 0u : 1u; /* ops 0=FRONT IMX858(1), 1=REAR S5KGNK(0) */
                                g_cam_test_pat    = ops_pat;
                                cam_mode          = (uint64_t)g_cam_sensor_sel;
                                cam_shots         = (uint64_t)silo_cam_ops_get_field(g_cam_ops, 3u);
                                if (ops_act & 0x04u) {
                                    cam_dom = silo_camera_probe_domains();
                                    cam_live_enter(g_cam_sensor_sel, g_cam_test_pat, &cam_sid);
                                    g_cam_ops = silo_cam_ops_set_status(g_cam_ops, 1u, (g_cam_csis_stat & 0xFFu) ? 1u : 0u);
                                } else if ((ops_act & 0x01u) && g_cam_live_on) {
                                    if (old_sel != g_cam_sensor_sel) (void)silo_cam_sensor_stop_stream(old_sel);
                                    g_cam_stream_res = silo_cam_sensor_start_stream(g_cam_sensor_sel, g_cam_test_pat);
                                }
                                if (ops_act & 0x02u) {
                                    cam_shutter_down = 1;
                                    fb_fill_rect(64u, 472u, 1216u, 1216u, FB_WHITE);
                                    (void)silo_camera_draw_shutter(1ULL);
                                    fb_flush_rows(472u, 2248u);
                                } else {
                                    ui_need_redraw = 1;
                                }
                            }
                        } else if (active_app == 3u) {
                            /* VAULT (SiloVault @[secret] + @* BLAKE3 PIN & UFS GPT Hash) */
                            uint32_t vk = silo_vault_hit_test(tx, ty);
                            if (vk != 0xFFu) {
                                if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                if (vk <= 11u) {
                                    vault_pin_state = silo_vault_pin_step(vault_pin_state, vk);
                                } else if (vk == 12u) { /* VERIFY */
                                    uint64_t vr = silo_vault_unlock_pin(
                                        vault_pin_state & 0xFFFFFFFFULL,
                                        (vault_pin_state >> 32) & 0xFULL);
                                    vault_unlocked = (uint32_t)(vr >> 32);
                                    vault_fp32     = (uint32_t)(vr & 0xFFFFFFFFULL);
                                    vault_pin_state = 0ULL;
                                    if (vault_unlocked && g_hapt_online && !g_hw.is_qemu_virt) {
                                        (void)silo_audio_ringtone(1ULL);
                                    }
                                } else if (vk == 13u) { /* LOCK */
                                    vault_unlocked = 0u;
                                    vault_fp32     = 0u;
                                    vault_pin_state = 0ULL;
                                } else if (vk == 14u) { /* HASH-GPT */
                                    if (ufs_gpt_ok) {
                                        uint64_t g2 = silo_ufs_read_gpt((uint64_t)(uintptr_t)g_ufs_dma_buf);
                                        if ((g2 >> 32) == 1ULL) {
                                            g_vault_gpt_b3 = silo_vault_hash_ufs_dma(0x1000ULL);
                                        }
                                    } else {
                                        g_vault_gpt_b3 = silo_vault_hash_ufs_dma(0x1000ULL);
                                    }
                                }
                                vault_pressed = vk;
                                ui_need_redraw = 1;
                            }
                        } else if (active_app == 4u) {
                            /* SYS Tab: 3-Way Sub-Tab [0 = BOOT LOG | 1 = RADIO & NET | 2 = HW CHIPS] */
                            if (sys_subtab == 2u) {
                                uint32_t hb = silo_hwdash_hit_test(tx, ty);
                                if (hb != 0xFFu) {
                                    if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                    prev_hwdash_btn = hb;
                                    uint64_t b = silo_hwdash_btn_bounds(hb);
                                    (void)silo_hwdash_draw_btn(hb, 1u);
                                    if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                    if (hb == 0u) {
                                        hw_probe_all_chips(0);
                                        if (usb_online) g_hw_online_mask |= (1u << 6);
                                        if (g_wifi_booted) g_hw_online_mask |= (1u << 8);
                                        if (g_batt_soc_pct <= 100u) bat_pct = g_batt_soc_pct;
                                        ui_need_redraw = 1;
                                    } else if (hb == 1u) {
                                        sys_subtab = 1u; prev_hwdash_btn = 0xFFu; ui_need_redraw = 1;
                                    } else if (hb == 2u) {
                                        sys_subtab = 0u; prev_hwdash_btn = 0xFFu; sys_need_full = 1; ui_need_redraw = 1;
                                    }
                                }
                            } else if (sys_subtab == 1u) {
                                if (tx >= 960u && tx < 1304u && ty >= 286u && ty < 364u) {
                                    if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                    sys_subtab = 2u; prev_radio_btn = 0xFFu; prev_hwdash_btn = 0xFFu; ui_need_redraw = 1;
                                } else {
                                    uint32_t rb = silo_radio_hit_test(tx, ty);
                                    if (rb != 0xFFu) {
                                        if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                        prev_radio_btn = rb;
                                        uint64_t b = silo_radio_btn_bounds(rb);
                                        (void)silo_radio_draw_btn(rb, 1u);
                                        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                        if (rb == 0u) {
                                            net_start_web_fetch(0u);
                                            ui_need_redraw = 1;
                                        } else if (rb == 1u) {
                                            wifi_word = wifi_powerup_and_discover();
                                            ui_need_redraw = 1;
                                        } else if (rb == 2u) {
                                            modem_wake_and_probe(1u, &s2mpu_mode, &modem_word);
                                            ui_need_redraw = 1;
                                        } else if (rb == 3u) {
                                            (void)silo_modem_power_off_s5400();
                                            g_modem_s2mpu_word = silo_modem_s2mpu_cage(MODEM_DMA_BASE, 0x00200000ULL, 0u);
                                            g_modem_pcie_word  = silo_modem_probe_safe();
                                            modem_word         = g_modem_pcie_word;
                                            s2mpu_mode = 0u;
                                            ui_need_redraw = 1;
                                        } else if (rb == 4u) {
                                            sys_subtab = 0u;
                                            prev_radio_btn = 0xFFu;
                                            sys_need_full = 1;
                                            ui_need_redraw = 1;
                                        }
                                    }
                                }
                            } else if (tx >= 920u && tx < 1304u && ty >= 294u && ty < 378u) {
                                /* Top-right "RADIO & NET >" button inside BOOT LOG view */
                                if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                sys_subtab = 1u;
                                prev_radio_btn = 0xFFu;
                                ui_need_redraw = 1;
                            } else if (tx >= 520u && tx < 904u && ty >= 294u && ty < 378u) {
                                /* Top-center "HW CHIPS >" button inside BOOT LOG view */
                                if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_click();
                                sys_subtab = 2u;
                                prev_hwdash_btn = 0xFFu;
                                ui_need_redraw = 1;
                            }
                        }
                    }
                } else if (touch_st == 2ULL) {
                    /* Explicit finger lift: dirty-rect unhighlight ONLY! */
                    touch_down = 0;
                    if (prev_dock != 0xFFu) {
                        prev_dock = 0xFFu;
                        (void)silo_shell_draw_dock(active_app, 0xFFu, g_beeper_total_unread);
                        fb_flush_rows(2740u, 216u);
                    }
                    if (active_app == 0u && dial_pressed != 0xFFu) {
                        (void)silo_ui_draw_key(dial_pressed, 0u);
                        dial_pressed = 0xFFu;
                        fb_flush_rows(720u, 2000u);
                    }
                    if (active_app == 1u) {
                        if (kbd_open && prev_key != 0xFFu) {
                            uint64_t b = silo_kbd_key_bounds(prev_key, kbd_mode);
                            (void)silo_kbd_draw_key(prev_key, kbd_mode, 0u);
                            prev_key = 0xFFu;
                            if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                        } else if (!kbd_open && g_beeper_pressed != 0xFFu) {
                            g_beeper_pressed = 0xFFu;
                            ui_need_redraw = 1;
                        }
                    }
                    if (active_app == 2u && cam_shutter_down) {
                        cam_shutter_down = 0;
                        (void)silo_camera_draw_shutter(0ULL);
                        ui_need_redraw = 1;
                    }
                    if (active_app == 3u && vault_pressed != 0xFFu) {
                        vault_pressed = 0xFFu;
                        ui_need_redraw = 1;
                    }
                    if (active_app == 4u && sys_subtab == 1u && prev_radio_btn != 0xFFu) {
                        uint64_t b = silo_radio_btn_bounds(prev_radio_btn);
                        (void)silo_radio_draw_btn(prev_radio_btn, 0u);
                        prev_radio_btn = 0xFFu;
                        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                    }
                    if (active_app == 4u && sys_subtab == 2u && prev_hwdash_btn != 0xFFu) {
                        uint64_t b = silo_hwdash_btn_bounds(prev_hwdash_btn);
                        (void)silo_hwdash_draw_btn(prev_hwdash_btn, 0u);
                        prev_hwdash_btn = 0xFFu;
                        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                    }
                }

                /* 3b. Automatic live CAM tab hardware enter/leave lifecycle */
                if (active_app != prev_active_app) {
                    if (prev_active_app == 2u) {
                        cam_live_leave();
                    }
                    if (active_app == 1u && g_wifi_dhcp_ip != 0u &&
                        (g_beeper_direct_ip != 0u || (g_secret_unlocked && (g_secret_occ_mask & 2u)))) {
                        (void)beeper_wifi_direct_sync(&ui_need_redraw, 0);
                    }
                    if (active_app == 2u) {
                        cam_mode = (uint64_t)g_cam_sensor_sel;
                        if (!g_cam_live_on) {
                            cam_live_enter(g_cam_sensor_sel, g_cam_test_pat, &cam_sid);
                        }
                        last_cam_tick = now;
                        ui_need_redraw = 1;
                    }
                    prev_active_app = active_app;
                }

                /* 3c. Poll untethered Wi-Fi 7 background UDP/5110 Beeper & SIP/RTP frames */
                wifi_poll_bg_udp_and_sip(&ui_need_redraw);

                /* 4. Full active-app redraw when needed (tab switch, state change, incoming SBP1/SNT1) */
                if (ui_need_redraw) {
                    if (active_app == 0u) {
                        if (g_call_state != 0u) {
                            (void)silo_call_ui_draw(g_call_state, g_call_route,
                                silo_ui_dial_state_buf(dial_state), silo_ui_dial_state_len(dial_state),
                                g_call_elapsed_sec, g_call_rtp_pkts, g_call_vu_level,
                                g_call_flags, g_prev_call_btn);
                        } else {
                            (void)silo_ui_draw_dialer(bat_pct, dial_flags,
                                silo_ui_dial_state_buf(dial_state), silo_ui_dial_state_len(dial_state),
                                dial_pressed, last_tx, last_ty);
                        }
                    } else if (active_app == 1u) {
                        (void)silo_beeper_draw_inbox(bat_pct, g_beeper_flags, g_beeper_sel_slot,
                            g_beeper_pressed, g_beeper_total_unread,
                            g_beeper_last_reply, last_tx, last_ty);
                        if (kbd_open) {
                            fb_fill_rect(0u, 1656u, g_hw.fb_width, 2736u - 1656u, FB_BG);
                            beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                            (void)silo_kbd_draw(kbd_mode, prev_key);
                        } else {
                            beeper_draw_compose_pill();
                        }
                    } else if (active_app == 2u) {
                        (void)silo_shell_draw_app_bg();
                        (void)silo_camera_draw_viewfinder(cam_mode, cam_dom, cam_sid,
                                                          0ULL, cam_shots, cam_flags);
                        cam_live_render_frame(0);
                    } else if (active_app == 3u) {
                        (void)silo_shell_draw_app_bg();
                        (void)silo_vault_draw(vault_unlocked,
                                              (uint32_t)((vault_pin_state >> 32) & 0xFULL),
                                              vault_fp32, g_vault_gpt_b3,
                                              (uint32_t)total_secret_wipes, vault_pressed);
                    } else if (sys_subtab == 2u) {
                        /* Tab 4 (HW CHIPS sub-tab): SiloHwDash 14-chip Motherboard Matrix */
                        (void)silo_shell_draw_app_bg();
                        uint32_t om = g_hw_online_mask;
                        if (usb_online) om |= (1u << 6);
                        if (g_wifi_booted) om |= (1u << 8);
                        if (g_batt_soc_pct <= 100u) bat_pct = g_batt_soc_pct;
                        if (bat_pct <= 100u) om |= (1u << 24) | ((bat_pct & 0xFFu) << 16);
                        (void)silo_hwdash_draw(om, g_audio_mask, g_bt_word, g_nfc_word, g_comp_word,
                                               g_batt_mv, (uint32_t)g_batt_ma_signed, g_batt_temp_decic,
                                               prev_hwdash_btn);
                        fb_fill_rect(36u, 2688u, 1272u, 36u, 0xFF0A141Cu);
                        fb_draw_str_scaled(52u, 2698u,
                                           ((g_mic_rails_word >> 63) && (((g_mic_rails_word >> 56) & 7ULL) == 7ULL))
                                               ? "MIC DMIC1/2/3: ON (3/3)"
                                               : "MIC DMIC1/2/3: PROBE",
                                           2u, ((g_mic_rails_word >> 63) ? FB_GREEN : FB_AMBER), 0xFF0A141Cu);
                        fb_draw_str_scaled(480u, 2698u,
                                           (g_mic_aoc_word >> 63) ? "AOC PD: ON" : "AOC PD: OFF",
                                           2u, ((g_mic_aoc_word >> 63) ? FB_CYAN : FB_AMBER), 0xFF0A141Cu);
                        fb_draw_str_scaled(740u, 2698u, "45 PURE-LEAN4 DRIVERS", 2u, FB_CYAN, 0xFF0A141Cu);
                    } else if (sys_subtab == 1u) {
                        /* Tab 4 (RADIO & NET default sub-tab): SiloRadioUi dashboard + HW CHIPS pill */
                        (void)silo_shell_draw_app_bg();
                        (void)silo_radio_draw(g_net_resolved_ip, g_net_http_status,
                                              g_net_rx_pkts + g_net_tx_pkts,
                                              wifi_word, modem_word, s2mpu_mode, prev_radio_btn);
                        fb_fill_rect(960u, 286u, 344u, 78u, 0xFF0E2A20u);
                        fb_fill_rect(960u, 286u, 344u, 3u, FB_GREEN);
                        fb_fill_rect(960u, 361u, 344u, 3u, FB_GREEN);
                        fb_fill_rect(960u, 286u, 3u, 78u, FB_GREEN);
                        fb_fill_rect(1301u, 286u, 3u, 78u, FB_GREEN);
                        fb_draw_str_scaled(994u, 314u, "HW CHIPS >", 3u, FB_GREEN, 0xFF0E2A20u);
                    } else {
                        /* Tab 4 (BOOT LOG sub-tab): boot log tail + "HW CHIPS >" & "RADIO & NET >" pills */
                        (void)silo_shell_draw_app_bg();
                        fb_fill_rect(520u, 294u, 384u, 84u, 0xFF0E2A20u);
                        fb_fill_rect(520u, 294u, 384u, 3u, FB_GREEN);
                        fb_fill_rect(520u, 375u, 384u, 3u, FB_GREEN);
                        fb_fill_rect(520u, 294u, 3u, 84u, FB_GREEN);
                        fb_fill_rect(901u, 294u, 3u, 84u, FB_GREEN);
                        fb_draw_str_scaled(584u, 324u, "HW CHIPS >", 3u, FB_GREEN, 0xFF0E2A20u);
                        fb_fill_rect(920u, 294u, 384u, 84u, 0xFF0D2E38u);
                        fb_fill_rect(920u, 294u, 384u, 3u, FB_CYAN);
                        fb_fill_rect(920u, 375u, 384u, 3u, FB_CYAN);
                        fb_fill_rect(920u, 294u, 3u, 84u, FB_CYAN);
                        fb_fill_rect(1301u, 294u, 3u, 84u, FB_CYAN);
                        fb_draw_str_scaled(956u, 324u, "RADIO & NET >", 3u, FB_CYAN, 0xFF0D2E38u);
                        g_fb_max_y = 2020u;
                        g_fb_x = FB_MARGIN_X;
                        g_fb_y = 392u;
                        uint32_t start_off = 0u;
                        for (uint32_t i = 0; i + 16u < g_boot_log_len; i++) {
                            if (g_boot_log[i] == '=' && g_boot_log[i + 4] == 'P' &&
                                g_boot_log[i + 5] == 'U' && g_boot_log[i + 6] == 'R') {
                                start_off = i;
                                break;
                            }
                        }
                        for (uint32_t i = start_off; i < g_boot_log_len; i++) {
                            fb_putc(g_boot_log[i]);
                        }
                        sys_need_full = 0;
                        last_sec = ~0ULL; /* Trigger immediate live telemetry block draw below */
                    }
                    (void)silo_shell_draw_chrome(active_app, prev_dock, bat_pct, shell_flags,
                                                 g_beeper_total_unread, (uint32_t)sec);
                    fb_flush();
                    ui_need_redraw = 0;
                }

                    if (active_app == 2u && g_cam_live_on && !cam_shutter_down &&
                        (now - last_cam_tick) >= (freq / 4ULL)) {
                        last_cam_tick = now;
                        cam_live_render_frame(1);
                    }

                /* 5. 1 Hz Tick: Pet WDT, read Fuel Gauge, dirty-rect refresh status bar (+ SYS bootlog telemetry) */
                if (sec != last_sec) {
                    last_sec = sec;
                    (void)silo_wdt_tame();

                    uint64_t r_soc = silo_fg_read16(0x07);
                    if (r_soc >> 32) {
                        uint32_t pct = (uint32_t)((r_soc & 0xFFFFULL) >> 8);
                        if (pct > 100u) pct = 100u;
                        bat_pct = pct;
                    }

                    /* Tear-free 1 Hz Top Status Bar refresh (ONLY y = 170..268!) */
                    (void)silo_shell_draw_status_bar(bat_pct, shell_flags, g_beeper_total_unread, (uint32_t)sec);
                    fb_flush_rows(170u, 98u);

                    if (active_app == 4u && sys_subtab == 0u) {
                        uint64_t r_volt = silo_fg_read16(0x1A);
                        uint64_t r_temp = silo_fg_read16(0x1B);
                        uint64_t r_curr = silo_fg_read16(0x1C);
                        uint64_t usb_st = usb_online ? silo_usb_status() : 0ULL;

                        fb_fill_rect(0u, 2040u, g_hw.fb_width, 680u, FB_BG);
                        g_fb_max_y = 2720u;
                        g_fb_x = FB_MARGIN_X;
                        g_fb_y = 2050u;

                        con_puts_col(FB_CYAN, "=== LIVE PURE-LEAN TELEMETRY (ZERO LINUX) ===\n");
                        con_puts("Uptime / WDT       : "); con_putdec(sec); con_puts(" s  Buttons=");
                        con_puts((btns & 1) ? "[PWR]" : "pwr"); con_puts(" ");
                        con_puts((btns & 2) ? "[VOL+]" : "vol+"); con_puts(" ");
                        con_puts((btns & 4) ? "[VOL-]\n" : "vol-\n");

                        if (usb_online) {
                            uint64_t usb_reg = silo_usb_regs_diag();
                            con_puts("USB DWC3 Gadget    : cfg="); con_putdec(usb_st & 1ULL);
                            con_puts(" addr="); con_putdec((usb_st >> 1) & 0x7FULL);
                            con_puts(" evts="); con_putdec(usb_st >> 32);
                            con_puts(" rx="); con_putdec(usb_rx_total);
                            con_puts(" dsts="); con_puthex(usb_reg >> 32); con_puts("\n");
                        }

                        con_puts("SNT1 Net Tunnel    : rx="); con_putdec(g_net_rx_pkts);
                        con_puts(" tx="); con_putdec(g_net_tx_pkts);
                        con_puts(" PCIePD="); con_puthex(pcie_pd & 0xFFFFFFFFULL); con_puts("\n");

                        con_puts("Vault BLAKE3 / CT  : B3="); con_puthex(g_vault_gpt_b3);
                        con_puts(" wipes="); con_putdec(total_secret_wipes);
                        con_puts(" ("); con_putdec(total_secret_bytes_wiped); con_puts(" B)\n");

                        con_puts("Battery RepSOC     : ");
                        if (r_soc >> 32) {
                            uint64_t raw = r_soc & 0xFFFFULL;
                            con_putdec(raw >> 8); con_puts(".");
                            uint64_t frac = ((raw & 0xFFULL) * 100ULL) >> 8;
                            if (frac < 10) con_puts("0");
                            con_putdec(frac); con_puts(" %   VCell=");
                        } else {
                            con_puts("-- %   VCell=");
                        }
                        if (r_volt >> 32) {
                            uint64_t mv = ((r_volt & 0xFFFFULL) * 78125ULL) / 1000000ULL;
                            con_putdec(mv); con_puts(" mV\n");
                        } else {
                            con_puts("-- mV\n");
                        }

                        con_puts("Battery Temp / mA  : ");
                        if (r_temp >> 32) {
                            int16_t raw = (int16_t)(r_temp & 0xFFFFULL);
                            int32_t deg = raw / 256;
                            int32_t frac = ((raw >= 0 ? raw : -raw) & 0xFF) * 10 / 256;
                            if (deg < 0) { con_puts("-"); deg = -deg; }
                            con_putdec((uint64_t)deg); con_puts("."); con_putdec((uint64_t)frac);
                            con_puts(" C   I=");
                        } else {
                            con_puts("-- C   I=");
                        }
                        if (r_curr >> 32) {
                            int16_t raw = (int16_t)(r_curr & 0xFFFFULL);
                            int64_t ma = ((int64_t)raw * 15625LL) / 100000LL;
                            if (ma < 0) { con_puts("-"); ma = -ma; } else { con_puts("+"); }
                            con_putdec((uint64_t)ma); con_puts(" mA\n");
                        } else {
                            con_puts("-- mA\n");
                        }

                        if (last_touch >> 32) {
                            con_puts("Last Touch (x, y)  : (");
                            con_putdec(last_touch & 0xFFFFULL); con_puts(", ");
                            con_putdec((last_touch >> 16) & 0xFFFFULL); con_puts(")\n");
                        }
                        con_puts_col(FB_GREEN, "DOCK = Switch Apps | VOL+ = Next Tab | VOL- = Fastboot\n");
                        fb_flush_rows(2040u, 680u);
                    }
                    (void)sys_need_full;
                }
            }
        }
        tf->x[0] = res;
        return;
    }

    el2_panic(esr, tf->elr, far);
}

/* ============================================================================
 * Entry from pixel_boot.S
 * ============================================================================ */
void pixel_main(uint64_t fdt_pa, uint64_t runtime_base) {
    fdt_discover(fdt_pa, &g_hw);

    /* Fallback PL011 UART only on QEMU virt if FDT missed it */
    if (g_hw.is_qemu_virt && g_hw.uart_pl011_base == 0) {
        g_hw.uart_pl011_base = 0x09000000ULL;
    }

    /* On Pixel 9 Pro XL (komodo / Tensor G4), ABL leaves DECON0@0x19470000 + DPP0@0x19900000
     * scanning the bootloader splash framebuffer (0xfac00000) without a simple-framebuffer DTB node. */
    if (!g_hw.is_qemu_virt) {
        if (g_hw.decon_base == 0) g_hw.decon_base = 0x19470000ULL;
        if (g_hw.fb_base == 0) {
            probe_tensor_splash_dpp();
        }
    }

    uint64_t cur_el = 0;
    __asm__ __volatile__("mrs %0, CurrentEL" : "=r"(cur_el));
    cur_el >>= 2;

    /* Enable ARM64 EL2 identity-mapped MMU + L1/L2 D-Cache & I-Cache (1000x faster UI & OLED!) */
    if (cur_el == 2) {
        init_el2_mmu_caches();
    }

    fb_clear(FB_BG);

    /* Immediately tame Tensor G4 watchdogs via pure Lean 4 driver before anything else */
    uint64_t wdt_prev = silo_wdt_tame();

    con_puts_col(FB_GREEN, "SILO EL2 - PURE LEAN 4 UNIKERNEL (ZERO LINUX)\n");
    con_puts("------------------------------------------------------------\n");
    con_puts("Model     : "); con_puts(g_hw.model[0] ? g_hw.model : "(unknown)"); con_puts("\n");
    con_puts("CurrentEL : "); con_putdec(cur_el);
    con_puts("   WDT(cl1|cl0) prev="); con_puthex(wdt_prev); con_puts("\n");

    uint64_t dit = el2_enable_dit();
    con_puts("PSTATE.DIT: "); con_puts(dit ? "ENABLED (FEAT_DIT)\n" : "unavailable\n");
    con_puts("Load PA   : "); con_puthex(runtime_base); con_puts("\n");
    con_puts("FDT PA    : "); con_puthex(fdt_pa); con_puts("\n");
    con_puts("FB PA     : "); con_puthex(g_hw.fb_base);
    if (g_hw.fb_base) {
        con_puts(" ("); con_putdec(g_hw.fb_width); con_puts("x"); con_putdec(g_hw.fb_height); con_puts(")");
    }
    con_puts("\n");
    con_puts("DECON0 PA : "); con_puthex(g_hw.decon_base);
    con_puts(" DPP="); con_puthex(g_hw.dpp0_base); con_puts("\n");
    if (g_dpp_ch_found != 0xFFFFFFFFu) {
        con_puts("DPP CH    : "); con_putdec(g_dpp_ch_found);
        con_puts(" IN_CTRL="); con_puthex(g_dpp_in_ctrl); con_puts("\n");
    }
    con_puts("\n");
    fb_flush();

    if (cur_el != 2) {
        con_puts_col(FB_AMBER, "[SILO] Booted at EL1 (EL2 owned by firmware).\n");
        uint64_t ok = silo_verify_pin(0x53494C4F5F4B4559ULL, 0x323032365F454C32ULL,
                                      0x41524D36345F5049ULL, 0x58454C5F50524F21ULL);
        con_puts("[SILO] Lean @[secret] verifyPin = "); con_putdec(ok);
        con_puts(" [wiped "); con_putdec(total_secret_bytes_wiped); con_puts(" B]\n");
        fb_flush();
        if (g_hw.is_qemu_virt) el2_psci_system_off();
        for (;;) __asm__ __volatile__("wfe");
    }

    /* Compute dynamic 16 MiB-aligned arena containing our runtime image */
    g_arena_base  = runtime_base & ~0x00FFFFFFULL;
    g_silo_secret_canary = SILO_SECRET_CANARY;
    g_secret_addr = (uint64_t)(uintptr_t)&g_silo_secret_canary;
    g_shared_base = g_arena_base + 0x02000000ULL; /* block 16: shared DeviceRegion */
    g_guest_base  = g_arena_base + 0x03000000ULL; /* block 24: EL1 Blob VM */

    memset((void *)(uintptr_t)g_shared_base, 0, 4096);
    el2_dcache_civac_range(g_shared_base, 4096);
    el2_dcache_clean_range((uint64_t)(uintptr_t)&g_silo_secret_canary, 64);

    size_t vm_len = (size_t)(_blob_vm_end - _blob_vm_start);
    memcpy((void *)(uintptr_t)g_guest_base, _blob_vm_start, vm_len);
    el2_dcache_clean_range(g_guest_base, vm_len);
    __asm__ __volatile__("dsb sy\n ic iallu\n dsb sy\n isb" ::: "memory");

    build_stage2_from_lean_policy();
    con_puts("[EL2/SILO] Dropping into caged EL1 Blob VM...\n\n");
    fb_flush();

    el2_enter_el1(g_guest_base, g_guest_base + 0x100000ULL, g_secret_addr, g_shared_base);
}
