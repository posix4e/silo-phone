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
extern uint64_t silo_ufs_write_block(uint64_t dmaPhysBase, uint64_t lun, uint64_t lba);
extern uint64_t silo_touch_init(void);
extern uint64_t silo_touch_cfg_enable(uint64_t proto);
extern uint64_t silo_touch_peek_raw(void);
extern uint64_t silo_touch_attn_active(void);
extern uint64_t silo_touch_poll(void);
extern uint64_t silo_touch_poll_v2(uint64_t seqBit);
extern uint64_t silo_acpm_probe_chipid(void);
extern uint64_t silo_acpm_power_on_touch(void);
extern uint64_t silo_acpm_rtc_read(void);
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
extern uint64_t silo_haptics_set_level(uint64_t level);
extern uint64_t silo_haptics_click(void);
extern uint64_t silo_haptics_beep(void);
/* Pure-Lean 4 GSA / Titan M2 Mailbox & ST54L eSE T=1' (drivers/security/SiloSecElem.lean) */
extern uint64_t silo_gsa_probe_safe(void);
extern uint64_t silo_gsa_cmd0(uint64_t cmd);
extern uint64_t silo_gsa_sr_read(uint64_t idx);
extern uint64_t silo_ese_t1_resync(void);
extern uint64_t silo_ese_t1_get_challenge(void);
extern uint64_t silo_ese_t1_get_cplc(void);
extern uint64_t silo_ese_t1_get_cplc_ns(uint64_t ns);
extern uint64_t silo_ese_t1_session_probe(void);
extern uint64_t silo_ese_mix_entropy(uint64_t trng48, uint64_t salt64);
extern uint64_t silo_ese_spi_poll_raw8(void);
/* Pure-Lean 4 Trusty Virtio-over-SMC & TIPC Client (drivers/security/SiloTrustyTipc.lean) */
extern uint64_t silo_trusty_smc_id(uint32_t kind);
extern uint32_t silo_trusty_smc_allowed(uint64_t fid);
extern uint64_t silo_trusty_vring_layout(uint32_t num, uint32_t align);
extern uint64_t silo_trusty_tipc_ctrl_word(uint32_t msgType, uint32_t bodyLen);
extern uint32_t silo_trusty_port_is_verified(uint32_t portId);
extern uint32_t silo_trusty_port_len(uint32_t portId);
extern uint32_t silo_trusty_port_name_safe(uint64_t shmPhys, uint32_t shmSize, uint32_t nameOff, uint32_t nameLen);
extern uint64_t silo_trusty_virtio_parse_descr(uint64_t shmPhys, uint32_t shmSize, uint32_t descrSz);
extern uint64_t silo_trusty_tipc_init_rings(uint64_t shmPhys, uint32_t shmSize, uint32_t vr0Num, uint32_t vr1Num, uint32_t vrAlign);
extern uint64_t silo_trusty_tipc_encode_conn_req(uint64_t shmPhys, uint32_t shmSize, uint32_t vr1Num, uint32_t localAddr, uint32_t portId, uint32_t txSlotIdx);
extern uint64_t silo_trusty_tipc_encode_disc_req(uint64_t shmPhys, uint32_t shmSize, uint32_t vr1Num, uint32_t localAddr, uint32_t remoteAddr, uint32_t txSlotIdx);
extern uint64_t silo_trusty_tipc_encode_release(uint64_t shmPhys, uint32_t shmSize, uint32_t vr1Num, uint32_t localAddr, uint32_t txSlotIdx);
extern uint64_t silo_trusty_tipc_parse_conn_rsp(uint64_t shmPhys, uint32_t shmSize, uint32_t rxSlotIdx, uint32_t rxLen, uint32_t expectLocal);
extern uint64_t silo_trusty_virtio_probe_descr(uint64_t shmPhys, uint32_t shmSize);
extern uint64_t silo_trusty_virtio_stop_reset(uint32_t vdevId);
extern uint64_t silo_trusty_tipc_probe_port(uint64_t shmPhys, uint32_t shmSize, uint32_t portId);
extern uint64_t silo_trusty_tipc_probe_port_buf(uint64_t shmPhys, uint32_t shmSize, uint32_t nameOff, uint32_t nameLen);
extern uint64_t silo_trusty_tipc_probe_fp_candidates(uint64_t shmPhys, uint32_t shmSize);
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
extern uint32_t silo_beeper_pack_ui_flags(uint32_t baseFlags, uint32_t syncStatus);
extern uint32_t silo_beeper_sync_status_from_rc(uint32_t rc);
extern uint32_t silo_beeper_v2_hit_test(uint32_t view, uint32_t kbdOpen, uint32_t x, uint32_t y);
extern lean_obj_res silo_beeper_draw_inbox_v2(uint32_t uiFlags, uint32_t selectedSlot,
                                              uint32_t pressedBtn, uint32_t totalUnread);
extern lean_obj_res silo_beeper_draw_thread_v2(uint32_t selectedSlot, uint32_t uiFlags,
                                               uint32_t pressedBtn, uint32_t kbdOpen,
                                               uint32_t draftLen);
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
extern uint64_t silo_aoc_gsa_load_fw(uint64_t imgPhys, uint32_t imgSize);
extern uint64_t silo_aoc_gsa_unload_fw(void);
extern uint64_t silo_aoc_build_hwmgr_msg(uint32_t stateCmd);
extern uint32_t silo_audio_pcm16_tone_sample(uint32_t phaseIdx, uint32_t freqStep);
extern uint32_t silo_mic_pcm_ring_write(uint64_t ringPhys, uint32_t idx, uint32_t sample);
/* Pure-Lean 4 Broadcom BCM4390 Bluetooth 5.4 HCI UART (drivers/bt/SiloBluetooth.lean) */
extern uint64_t silo_bt_probe_safe(void);
extern uint64_t silo_bt_power_and_hci_probe(void);
extern uint64_t silo_bt_read_bd_addr(void);
extern lean_obj_res silo_bt_power_off(void);
extern uint64_t silo_bt_le_scan_start(void);
extern uint64_t silo_bt_le_scan_stop(void);
extern uint64_t silo_bt_le_poll_adv(void);
/* Pure-Lean 4 ST21NFC NCI 2.0 + ST54L eSE + QFS4008 Ultrasonic FP (drivers/nfc/SiloNfcFp.lean) */
extern uint64_t silo_nfc_probe_safe(void);
extern uint64_t silo_nfc_probe_nci(void);
extern uint64_t silo_nfc_rf_discover_start(void);
extern uint64_t silo_nfc_rf_poll_tag_uid(void);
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
extern uint32_t silo_vault_pack_clock(uint32_t valid, uint32_t src, uint32_t hour, uint32_t min);
extern uint32_t silo_vault_pack_date(uint32_t year, uint32_t mon, uint32_t day);
extern uint32_t silo_vault_lock_hit_test(uint32_t x, uint32_t y);
extern uint32_t silo_vault_lock_hit_test_mode(uint32_t mode, uint32_t x, uint32_t y);
extern uint64_t silo_vault_lock_btn_bounds(uint32_t key);
extern lean_obj_res silo_vault_lock_draw(uint32_t mode, uint32_t pinLen, uint32_t fpStatus, uint32_t udStatus,
                                         uint32_t clockPacked, uint32_t datePacked, uint32_t pressedKey);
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
extern uint64_t silo_wifinet_select_best_saved_ap(uint32_t savedCount, uint32_t apCount);
/* Track B-DIRECT-A: Direct Zero-Proxy Wi-Fi 7 Beeper Client API v5.0.0 HTTP/1.0 + JSON (40th driver!) */
extern uint64_t silo_beeper_http_build_get_chats(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen);
extern uint64_t silo_beeper_http_build_get_messages(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t chatIdLen);
extern uint64_t silo_beeper_http_build_post_msg(
    uint32_t srcMacHi16, uint32_t srcMacLo32,
    uint32_t dstMacHi16, uint32_t dstMacLo32,
    uint32_t srcIp, uint32_t dstIp,
    uint32_t dstPort, uint32_t srcPort,
    uint32_t seq, uint32_t ack,
    uint32_t tokenLen, uint32_t chatIdLen, uint32_t msgLen);
extern lean_obj_res silo_beeper_http_zeroize_tx(uint32_t startOff, uint32_t len);
extern uint32_t silo_beeper_http_parse_status(uint32_t bufLen);
extern uint32_t silo_beeper_http_classify_status(uint32_t status);
extern uint64_t silo_beeper_http_find_json_str(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint64_t silo_beeper_http_find_json_uint(uint32_t bufLen, uint32_t keyTag, uint32_t startOff);
extern uint32_t silo_beeper_http_scan_depth(uint32_t bufLen, uint32_t startOff, uint32_t endOff, uint32_t initState);
extern uint64_t silo_beeper_http_find_json_str_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);
extern uint64_t silo_beeper_http_find_json_uint_depth(uint32_t bufLen, uint32_t keyTag, uint32_t startOff, uint32_t initState, uint32_t depthSpec);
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
extern uint64_t silo_cam_front_probe(void);
extern uint64_t silo_cam_front_start_stream(void);
extern uint64_t silo_cam_front_stop_stream(void);
/* Pure-Lean 4 Real-Time RAW10 Bayer Demosaic & Live OLED Viewfinder HUD (drivers/camera/SiloCameraDebayer.lean) */
extern uint64_t silo_cam_raw10_unpack4(uint32_t w0, uint32_t b4);
extern uint32_t silo_cam_bayer2x2_to_argb(uint32_t p00, uint32_t p01, uint32_t p10, uint32_t p11,
                                          uint32_t bayerOrder, uint32_t gainShift);
extern uint32_t silo_cam_compute_frame_luma(uint64_t sumLuma, uint32_t sampleCount);
extern uint64_t silo_cam_awb_compute_gains(uint32_t avgR, uint32_t avgG, uint32_t avgB);
extern uint32_t silo_cam_ae_step(uint32_t lumaAvg, uint32_t targetLuma, uint32_t curExp);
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
extern uint64_t silo_modem_build_gb3_smpt_word(uint64_t wordIdx);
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
extern uint64_t silo_modem_build_unsol_filter(uint32_t token, uint32_t mask);
extern uint64_t silo_modem_build_ap_time(uint32_t token, uint32_t yOff, uint32_t mon0,
                                         uint32_t mday, uint32_t hour, uint32_t min, uint32_t sec);
extern uint64_t silo_modem_build_radio_power(uint32_t token, uint32_t on);
extern uint64_t silo_modem_build_ps_service(uint32_t token, uint32_t allow);
extern uint64_t silo_modem_build_modems_config(uint32_t token, uint32_t numModems);
extern uint64_t silo_modem_build_screen_state(uint32_t token, uint32_t on);
extern uint64_t silo_modem_build_pref_data(uint32_t token, uint32_t modemId);
extern uint64_t silo_modem_build_allowed_ntw(uint32_t token, uint32_t bitmap);
extern uint64_t silo_modem_build_simple_req(uint32_t msgId, uint32_t token);
extern uint64_t silo_modem_build_ia_apn(uint32_t token, uint32_t cid, uint32_t pdpType,
                                       uint32_t roamPdpType, uint32_t apnLen);
extern uint64_t silo_modem_build_setup_data(uint32_t token, uint32_t cid, uint32_t rat,
                                            uint32_t pdpType, uint32_t apnType, uint32_t apnLen);
extern uint64_t silo_modem_build_uicc_sub(uint32_t token, uint32_t enable);
extern uint64_t silo_modem_build_mobile_data(uint32_t token, uint32_t mobileOn, uint32_t roamOn);
extern uint64_t silo_modem_build_dev_info(uint32_t token);
extern uint64_t silo_modem_build_sgc_val(uint32_t token);
extern uint64_t silo_modem_build_carrier_manifest_fi(uint32_t token);
extern uint64_t silo_modem_parse_ps_reg(uint32_t rxLen);
extern uint64_t silo_modem_parse_setup_data_v4(uint32_t rxLen);
extern uint64_t silo_modem_parse_setup_data_v6(uint32_t rxLen);
extern uint64_t silo_modem_parse_nitz_time(uint32_t rxLen);
/* Pure-Lean 4 Exynos 5400 PKTPROC UL/DL RMNET0 IPv4 Data Plane (drivers/modem/SiloModemPktProc.lean) */
extern uint64_t silo_modem_pktproc_build_ul_desc(uint32_t qIdx, uint32_t descIdx, uint32_t pktLen,
                                                  uint32_t chId, uint32_t endBitOwner, uint32_t padEn);
extern uint64_t silo_modem_pktproc_parse_dl_desc(uint32_t qIdx);
extern uint64_t silo_modem_pktproc_build_dl_desc(uint32_t qIdx, uint32_t descIdx);
extern uint64_t silo_modem_rmnet_build_icmp_ping(uint32_t srcIp, uint32_t dstIp, uint32_t seq);
extern uint64_t silo_modem_rmnet_parse_icmp_reply(uint32_t pktLen, uint32_t expectedSeq);
extern uint64_t silo_modem_rmnet_build_dns_query(uint32_t srcIp, uint32_t dstIp, uint32_t txid, uint32_t hostTag);
extern uint64_t silo_modem_rmnet_parse_dns_reply(uint32_t pktLen, uint32_t expectedTxid);
extern uint64_t silo_modem_rmnet_eth_to_l3(uint32_t ethLen);
extern uint64_t silo_modem_rmnet_l3_to_eth(uint32_t l3Len);
/* Pure-Lean 4 Authenticated Encrypted Secret Store (@[secret] + @* + BLAKE3 AEAD + SVL1, drivers/vault/SiloSecretStore.lean) */
extern uint64_t silo_secret_kdf_fingerprint(uint64_t pinPacked, uint64_t pinLen);
extern uint64_t silo_secret_seal_slot(uint64_t pinPacked, uint64_t pinLen,
                                      uint64_t slotId, uint64_t ptLen, uint64_t nonce);
extern uint64_t silo_secret_open_slot(uint64_t pinPacked, uint64_t pinLen, uint64_t expectedSlot);
extern uint32_t silo_secret_zeroize_buf(uint32_t startOff, uint32_t byteLen);
extern uint32_t silo_secret_slot_offset(uint32_t slotId);
extern uint32_t silo_secret_vlt_check_header(uint32_t ver, uint32_t occMask);
extern uint32_t silo_secret_wifi_slot_pair(uint32_t profileIdx);
extern uint64_t silo_secret_cfg3_default_meta(void);
extern uint64_t silo_secret_cfg3_pack_meta(uint32_t autoNet, uint32_t wifiEn, uint32_t cellEn,
                                           uint32_t cellSlot, uint32_t cellPdp, uint32_t cellRat,
                                           uint32_t hapticLvl, uint32_t homeTab);
extern uint32_t silo_secret_cfg3_write_tx(uint64_t meta64, uint32_t apnLen);
extern uint64_t silo_secret_cfg3_read_rx(uint32_t v2AutoNet);
extern uint32_t silo_secret_cfg3_get_airplane(uint64_t meta64);
extern uint32_t silo_secret_cfg3_get_lockdown(uint64_t meta64);
extern uint32_t silo_secret_cfg3_get_devtrap(uint64_t meta64);
extern uint64_t silo_secret_cfg3_set_sec_flags(uint64_t meta64, uint32_t airplane,
                                               uint32_t lockdown, uint32_t devTrap);
/* Pure-Lean 4 Continuous Security Monitor & Auto-Isolate (drivers/security/SiloShield.lean) */
extern uint32_t silo_shield_canary_zone_count(void);
extern uint64_t silo_shield_canary_expected(uint64_t bootSeed, uint32_t zoneId);
extern uint32_t silo_shield_canary_verify(uint64_t bootSeed, uint32_t zoneId, uint64_t observed);
extern uint64_t silo_shield_fw_base(uint32_t fwId);
extern uint64_t silo_shield_poll_all_s2mpu(void);
extern uint64_t silo_shield_read_fault_pa(uint32_t fwId, uint32_t vid);
extern uint64_t silo_shield_hash_init(uint64_t bootSeed);
extern uint64_t silo_shield_hash_chunk(uint64_t state, uint64_t baseAddr,
                                       uint32_t startWord, uint32_t wordCount);
extern uint32_t silo_shield_hash_verify(uint64_t computed, uint64_t expected);
extern uint32_t silo_shield_isolation_plan(uint32_t offenderMask, uint32_t lockdownOn, uint32_t devTrapOn);
extern uint32_t silo_shield_modem_chan_allowed(uint32_t chId, uint32_t bootMode, uint32_t dataAllowed);
extern uint32_t silo_shield_bt_hard_off(uint32_t airplaneOn, uint32_t lockdownOn);
extern uint32_t silo_shield_tripwire_mask(uint32_t devTrapOn);
/* Pure-Lean 4 Sub-Page Settings UI (drivers/ui/SiloSettingsUi.lean) */
extern uint32_t silo_settings_hit_test(uint32_t page, uint32_t x, uint32_t y);
extern uint64_t silo_settings_btn_bounds(uint32_t page, uint32_t btnId);
extern uint32_t silo_settings_is_btn_enabled(uint32_t page, uint32_t btnId, uint32_t stateFlags);
extern lean_obj_res silo_settings_draw_home(uint32_t stateFlags, uint32_t pressedBtn);
extern lean_obj_res silo_settings_draw_sec_dev(uint32_t stateFlags, uint32_t s2mpuStates,
                                               uint32_t canaryChecks, uint32_t textChecks,
                                               uint32_t tripCount, uint32_t tripCode,
                                               uint32_t pressedBtn);
extern uint8_t _image_start[];
extern uint8_t _rela_start[];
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
extern uint64_t silo_sip_build_invite_port(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                           uint32_t dstMacHi16, uint32_t dstMacLo32,
                                           uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                           uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_ack_or_bye(uint32_t isBye,
                                          uint32_t srcMacHi16, uint32_t srcMacLo32,
                                          uint32_t dstMacHi16, uint32_t dstMacLo32,
                                          uint32_t srcIp, uint32_t dstIp,
                                          uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_build_ack_or_bye_port(uint32_t isBye,
                                               uint32_t srcMacHi16, uint32_t srcMacLo32,
                                               uint32_t dstMacHi16, uint32_t dstMacLo32,
                                               uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                               uint32_t callId, uint32_t cseq, uint32_t numLen);
extern uint64_t silo_sip_parse_response(uint32_t ethLen, uint32_t expectedCallId);
extern uint64_t silo_sip_build_rtp_pcmu(uint32_t srcMacHi16, uint32_t srcMacLo32,
                                        uint32_t dstMacHi16, uint32_t dstMacLo32,
                                        uint32_t srcIp, uint32_t dstIp, uint32_t dstPort,
                                        uint32_t seq, uint32_t ts, uint32_t ssrc, uint32_t toneCode);
extern uint32_t silo_sip_rtp_payload_offset(uint32_t ethLen);
extern uint64_t silo_sip_parse_rtp_pcmu(uint32_t ethLen, uint32_t expectedDstPort);
/* Pure-Lean 4 Camera Operations State Machine & Live In-Call OLED UI */
extern uint64_t silo_cam_ops_init(void);
extern uint64_t silo_cam_ops_step(uint64_t state, uint32_t btnId);
extern uint64_t silo_cam_ops_set_status(uint64_t state, uint32_t streamActive, uint32_t csisLock);
extern uint32_t silo_cam_ops_get_field(uint64_t state, uint32_t fieldId);
extern uint64_t silo_cam_snap_pack_meta(uint32_t width, uint32_t height, uint32_t sensorId, uint32_t awbGainsLo);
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
extern void el2_smc8_raw(uint64_t *regs8);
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
static uint64_t g_el2_mmu_l2_gb3[512] __attribute__((aligned(4096)));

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

#define SILO_TRUSTY_SHM_SIZE 0x10000u
#define g_trusty_shm ((uint8_t *)(uintptr_t)(g_arena_base + 0x04E00000ULL))

uint64_t el2_smc8_buf(uint64_t regsPhys) {
    if (regsPhys == 0ULL || (regsPhys & 7ULL) != 0ULL || regsPhys < 0x40000000ULL) {
        return 0xFFFFFFFFFFFFFFFFULL;
    }
    uint64_t * regs = (uint64_t *)(uintptr_t)regsPhys;
    if (g_hw.is_qemu_virt) {
        regs[0] = 0x84000060ULL; /* SMC_FC_FFA_ERROR */
        regs[1] = 0ULL;
        regs[2] = 0xFFFFFFFFULL; /* FFA_ERROR_NOT_SUPPORTED */
        regs[3] = 0ULL;
        return regs[0];
    }
    uint64_t shm_pa = (uint64_t)(uintptr_t)g_trusty_shm;
    el2_dcache_civac_range(shm_pa, (uint64_t)SILO_TRUSTY_SHM_SIZE);
    el2_smc8_raw(regs);
    el2_dcache_civac_range(shm_pa, (uint64_t)SILO_TRUSTY_SHM_SIZE);
    return regs[0];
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
        /* Split GB 3 (0xC000_0000..0xFFFF_FFFF) into 512 x 2 MiB L2 blocks so Exynos 5400
         * SHMEM_PKTPROC (0xE8000000..0xE9FFFFFF), SHMEM_IPC (0xEA400000..0xEAFFFFFF), and
         * SHMEM_MSI (0xF6200000..0xF63FFFFF) are Normal Non-Cacheable (AttrIdx=2, 0x44),
         * preventing 64 B WB-WA cache-line write-backs from clobbering adjacent CP-written
         * ring pointers (fmt_tx_t/fmt_rx_h/raw_rx_h/cp2ap_msg/ul_rear/dl_rear). OLED FB
         * (0xFAC00000) and all other GB 3 RAM remain Normal WB-WA (AttrIdx=1). */
        for (uint64_t j = 0; j < 512; j++) {
            uint64_t pa = 0xC0000000ULL + (j << 21);
            if ((pa >= 0xE8000000ULL && pa < 0xEB000000ULL) || (pa == 0xF6200000ULL)) {
                g_el2_mmu_l2_gb3[j] = pa | 0x0040000000000609ULL; /* AttrIdx=2 (NC), SH=OS, AF=1, XN=1, L2 Block */
            } else {
                g_el2_mmu_l2_gb3[j] = pa | 0x0000000000000705ULL; /* AttrIdx=1 (WB-WA), SH=IS, AF=1, L2 Block */
            }
        }
        g_el2_mmu_l1[3] = ((uint64_t)(uintptr_t)g_el2_mmu_l2_gb3) | 0x3ULL; /* L1 Table descriptor */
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
static uint64_t g_fb_draw_base = 0ULL; /* Offscreen WB-WA shadow backbuffer (eliminates mid-frame flicker) */
static int      g_fb_force_full_present = 1;

static inline uint64_t fb_target_base(void) {
    return g_fb_draw_base ? g_fb_draw_base : g_hw.fb_base;
}

static void fb_putpixel(uint32_t x, uint32_t y, uint32_t argb) {
    uint64_t base = fb_target_base();
    if (!base || x >= g_hw.fb_width || y >= g_hw.fb_height) return;
    volatile uint32_t * row = (volatile uint32_t *)(uintptr_t)(base + (uint64_t)y * g_hw.fb_stride);
    row[x] = argb;
}

static void fb_fill_rect(uint32_t x0, uint32_t y0, uint32_t w, uint32_t h, uint32_t argb) {
    uint64_t base = fb_target_base();
    if (!base || w == 0 || h == 0) return;
    if (x0 >= g_hw.fb_width || y0 >= g_hw.fb_height) return;
    uint32_t x1 = x0 + w; if (x1 > g_hw.fb_width) x1 = g_hw.fb_width;
    uint32_t y1 = y0 + h; if (y1 > g_hw.fb_height) y1 = g_hw.fb_height;
    uint64_t pair = ((uint64_t)argb << 32) | (uint64_t)argb;
    for (uint32_t y = y0; y < y1; y++) {
        uint32_t * row = (uint32_t *)(uintptr_t)(base + (uint64_t)y * g_hw.fb_stride);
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
    if (!fb_target_base()) return;
    fb_fill_rect(0, 0, g_hw.fb_width, g_hw.fb_height, argb);
    /* Emerald top accent bar cleanly below punch-hole camera */
    if (g_hw.fb_width > 2u * FB_MARGIN_X) {
        fb_fill_rect(FB_MARGIN_X, 156u, g_hw.fb_width - 2u * FB_MARGIN_X, 20u, FB_GREEN);
    }
    g_fb_x = FB_MARGIN_X;
    g_fb_y = FB_MARGIN_Y;
    g_fb_force_full_present = 1;
}

/* Narrow framebuffer externs called by SiloPhoneUi.lean */
lean_obj_res el2_fb_fill_rect(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t color) {
    fb_fill_rect(x, y, w, h, color);
    return lean_box(0);
}

lean_obj_res el2_fb_draw_char(uint32_t x, uint32_t y, uint32_t ch,
                              uint32_t scale, uint32_t fg, uint32_t bg) {
    uint64_t base = fb_target_base();
    if (!base || scale == 0) return lean_box(0);
    uint8_t idx = (ch >= 32u && ch <= 126u) ? (uint8_t)(ch - 32u) : 0u;
    for (uint32_t row = 0; row < 8u; row++) {
        uint8_t bits = font8x8[idx][row];
        for (uint32_t col = 0; col < 8u; col++) {
            uint32_t color = (bits & (0x80u >> col)) ? fg : bg;
            for (uint32_t sy = 0; sy < scale; sy++) {
                uint32_t py = y + row * scale + sy;
                if (py >= g_hw.fb_height) continue;
                uint32_t * dst = (uint32_t *)(uintptr_t)(
                    base + (uint64_t)py * g_hw.fb_stride);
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

    /* 2. Unmask HW trigger & clear any prior SW trigger bits so HW TE owns frame pacing cleanly */
    uint32_t tc = *trig;
    tc = (tc & ~((1u << 4) | (1u << 8) | (1u << 1))) | (1u << 0);
    *trig = tc;
    __asm__ __volatile__("dsb sy" ::: "memory");

    /* 3. Poll briefly (~22ms > 16.6ms 60Hz TE via CNTPCT_EL0) for HW TE trigger to clear SHD_REG_UP_REQ */
    uint64_t freq = 0, t0 = 0, now = 0;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(freq));
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(t0));
    uint64_t limit = (freq > 0) ? (freq / 45ULL) : 550000ULL;
    do {
        if (*shd == 0) return;
        __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
    } while (now - t0 < limit);

    /* 4. Fallback: pulse SW trigger (SW_TRIG_EN | SW_TRIG_DET_EN, clear HW_TRIG_EN) */
    tc = (*trig & ~(1u << 0)) | (1u << 8) | (1u << 1);
    *trig = tc;
    __asm__ __volatile__("dsb sy" ::: "memory");
}

static void fb_present_rows(uint32_t y0, uint32_t h) {
    if (!g_hw.fb_base || y0 >= g_hw.fb_height || h == 0u) return;
    if (y0 + h > g_hw.fb_height) h = g_hw.fb_height - y0;
    if (g_fb_draw_base != 0ULL && g_fb_draw_base != g_hw.fb_base) {
        if (g_fb_force_full_present) {
            y0 = 0u;
            h  = g_hw.fb_height;
        }
        uint32_t words = g_hw.fb_stride >> 3;
        uint32_t min_y = g_hw.fb_height;
        uint32_t max_y = 0u;
        int any_dirty = 0;
        for (uint32_t y = y0; y < y0 + h; y++) {
            const uint64_t * src = (const uint64_t *)(uintptr_t)(g_fb_draw_base + (uint64_t)y * g_hw.fb_stride);
            uint64_t       * dst = (uint64_t *)(uintptr_t)(g_hw.fb_base       + (uint64_t)y * g_hw.fb_stride);
            int row_dirty = g_fb_force_full_present;
            if (g_fb_force_full_present) {
                for (uint32_t w = 0u; w < words; w++) dst[w] = src[w];
            } else {
                for (uint32_t w = 0u; w < words; w++) {
                    uint64_t v = src[w];
                    if (dst[w] != v) { dst[w] = v; row_dirty = 1; }
                }
            }
            if (row_dirty) {
                if (!any_dirty) min_y = y;
                max_y = y;
                any_dirty = 1;
            }
        }
        g_fb_force_full_present = 0;
        if (!any_dirty) return;
        uint64_t start = g_hw.fb_base + (uint64_t)min_y * g_hw.fb_stride;
        uint64_t bytes = (uint64_t)(max_y - min_y + 1u) * g_hw.fb_stride;
        if (g_hw.fb_size && start + bytes > g_hw.fb_base + g_hw.fb_size) {
            bytes = (g_hw.fb_base + g_hw.fb_size) - start;
        }
        el2_dcache_clean_range(start, bytes);
        decon_trigger_update();
        return;
    }
    uint64_t start = g_hw.fb_base + (uint64_t)y0 * g_hw.fb_stride;
    uint64_t bytes = (uint64_t)h * g_hw.fb_stride;
    if (g_hw.fb_size && start + bytes > g_hw.fb_base + g_hw.fb_size) {
        bytes = (g_hw.fb_base + g_hw.fb_size) - start;
    }
    el2_dcache_clean_range(start, bytes);
    decon_trigger_update();
}

static void fb_flush(void) {
    if (!g_hw.fb_base) return;
    fb_present_rows(0u, g_hw.fb_height);
}

static void fb_flush_rows(uint32_t y0, uint32_t h) {
    fb_present_rows(y0, h);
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
#define USB_TX_RING_SIZE 16384u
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

static void usb_flush_tx_ms(uint32_t max_ms) {
    if (!g_usb_online || g_hw.is_qemu_virt) return;
    (void)silo_usb_poll();
    uint64_t frq = 0ULL, t0 = 0ULL;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(frq));
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(t0));
    if (frq == 0ULL) frq = 24576000ULL;
    uint64_t ticks = (frq / 1000ULL) * (uint64_t)(max_ms ? max_ms : 10u);
    while (g_usb_tx_head != g_usb_tx_tail) {
        (void)silo_usb_poll();
        for (uint32_t k = 0u; k < 16u && g_usb_tx_head != g_usb_tx_tail; k++) {
            usb_tx_drain_chunk();
        }
        uint64_t now = 0ULL;
        __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
        if ((now - t0) >= ticks) break;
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
    char    sender[24];
    char    preview[80];
} beeper_slot_t;

typedef struct {
    uint8_t present;
    uint8_t is_sender;
    uint8_t network;
    uint8_t hour;
    uint8_t minute;
    uint8_t flags;
    char    sender[24];
    char    text[96];
} beeper_msg_t;

static beeper_slot_t g_beeper_slots[6];
static beeper_msg_t  g_beeper_msgs[6];
static uint32_t g_beeper_view = 0u; /* 0=Inbox, 1=Thread */
static uint8_t  g_beeper_rx_buf[64];
static uint32_t g_beeper_rx_pos = 0;
static uint32_t g_beeper_rx_need = 0;
static uint32_t g_beeper_tx_seq = 1;
static uint32_t g_beeper_flags = 0;
static uint32_t g_beeper_sync_status = 0u;
static uint32_t g_beeper_total_unread = 0;
static uint32_t g_beeper_sel_slot = 0;
static uint32_t g_beeper_pressed = 0xFFu;
static uint32_t g_beeper_rx_from_wifi = 0u;
static uint32_t g_beeper_proxy_rx_cnt = 0u;
static void beeper_wifi_send_sbp1(const uint8_t * sbp, uint32_t sbp_len);
static int      g_hapt_online = 0;
static uint32_t g_hapt_level  = 1u; /* 0=OFF, 1=SOFT (3.8V VP bypass), 2=MED (5.0V) */

static void ui_haptic_click(void) {
    if (g_hapt_online && !g_hw.is_qemu_virt && g_hapt_level != 0u) (void)silo_haptics_click();
}
static void ui_haptic_beep(void) {
    if (g_hapt_online && !g_hw.is_qemu_virt && g_hapt_level != 0u) (void)silo_haptics_beep();
}
static void ui_haptic_dtmf(uint64_t key) {
    if (g_hapt_online && !g_hw.is_qemu_virt && g_hapt_level != 0u) (void)silo_audio_dtmf_tone(key);
}
static void ui_haptic_ring(uint64_t pat) {
    if (g_hapt_online && !g_hw.is_qemu_virt && g_hapt_level != 0u) (void)silo_audio_ringtone(pat);
}

uint32_t el2_beeper_rx_read8(uint32_t idx) {
    return (idx < 64u) ? (uint32_t)g_beeper_rx_buf[idx] : 0u;
}

uint64_t el2_beeper_slot_meta(uint32_t slot) {
    if (slot < 6u) {
        if (!g_beeper_slots[slot].present) return 0ULL;
        const beeper_slot_t * s = &g_beeper_slots[slot];
        return (1ULL << 40) |
               ((uint64_t)s->flags  << 32) |
               ((uint64_t)s->minute << 24) |
               ((uint64_t)s->hour   << 16) |
               ((uint64_t)s->unread <<  8) |
               ((uint64_t)s->network);
    }
    if (slot >= 8u && slot < 14u) {
        const beeper_msg_t * m = &g_beeper_msgs[slot - 8u];
        if (!m->present) return 0ULL;
        return (1ULL << 40) |
               ((uint64_t)m->flags      << 32) |
               ((uint64_t)m->minute     << 24) |
               ((uint64_t)m->hour       << 16) |
               ((uint64_t)m->network    <<  8) |
               ((uint64_t)(m->is_sender & 1u));
    }
    return 0ULL;
}

uint32_t el2_beeper_slot_char(uint32_t slot, uint32_t field, uint32_t idx) {
    if (slot >= 6u) return 0u;
    if (field == 0u && idx < 24u) return (uint32_t)(uint8_t)g_beeper_slots[slot].sender[idx];
    if (field == 1u && idx < 80u) return (uint32_t)(uint8_t)g_beeper_slots[slot].preview[idx];
    if (field == 2u && idx < 24u) return (uint32_t)(uint8_t)g_beeper_msgs[slot].sender[idx];
    if (field == 3u && idx < 96u) return (uint32_t)(uint8_t)g_beeper_msgs[slot].text[idx];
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
                g_beeper_sync_status = 1u;
                s->network = g_beeper_rx_buf[8 + 1];
                s->unread  = g_beeper_rx_buf[8 + 2];
                s->hour    = g_beeper_rx_buf[8 + 3];
                s->minute  = g_beeper_rx_buf[8 + 4];
                s->flags   = (uint8_t)flags;
                for (int i = 0; i < 24; i++) s->sender[i]  = (i < 16) ? (char)g_beeper_rx_buf[8 + 6 + i] : 0;
                for (int i = 0; i < 80; i++) s->preview[i] = (i < 32) ? (char)g_beeper_rx_buf[8 + 22 + i] : 0;
                if ((vr >> 48) & 1ULL) {
                    ui_haptic_beep();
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

static void beeper_draw_compose_bar(uint32_t slot, const char * buf, uint32_t len) {
    /* Input bar sits cleanly at y = 1732..1844 between thread bubbles (<=1432) and QWERTY (1860..2716) */
    fb_fill_rect(48u, 1732u, 1248u, 112u, 0xFF10192Bu);
    fb_fill_rect(48u, 1732u, 1248u, 3u, FB_CYAN);
    fb_fill_rect(48u, 1841u, 1248u, 3u, FB_CYAN);
    fb_fill_rect(48u, 1732u, 3u, 112u, FB_CYAN);
    fb_fill_rect(1293u, 1732u, 3u, 112u, FB_CYAN);
    /* Close [X] button on the right (x = 1170..1286) */
    fb_fill_rect(1170u, 1744u, 116u, 88u, 0xFF381218u);
    fb_draw_str_scaled(1212u, 1772u, "X", 4u, FB_RED, 0xFF381218u);
    /* Slot prefix + composed text + cursor */
    char hdr[8] = { 'S', (char)('0' + (slot % 10u)), '>', ' ', 0, 0, 0, 0 };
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
static int net_fetch_http_auto(uint32_t host_tag);
static void net_start_web_fetch(uint32_t host_tag) {
    if (net_fetch_http_auto(host_tag)) return;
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
static uint32_t g_sip_server_port      = 5060u;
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

typedef struct {
    char     ssid[33];
    uint8_t  ssid_len;
    uint8_t  ch;
    int8_t   rssi;
    uint8_t  rsn;
    uint8_t  bssid[6];
} wifi_ap_entry_t;

static wifi_ap_entry_t g_wifi_aps[8];
static uint32_t        g_wifi_ap_cnt = 0u;
static char            g_wifi_cur_ssid[33];
static uint32_t        g_wifi_cur_ssid_len = 0u;

static void wifi_ap_record(const uint8_t * ssid, uint8_t slen, uint8_t ch, uint8_t rssi_u8,
                           uint8_t rsn, const uint8_t * bssid) {
    if (slen == 0u || slen > 32u) return;
    int8_t rssi = (int8_t)rssi_u8;
    for (uint32_t i = 0u; i < g_wifi_ap_cnt; i++) {
        if (g_wifi_aps[i].ssid_len == slen) {
            int eq = 1;
            for (uint32_t k = 0u; k < slen; k++) {
                if ((uint8_t)g_wifi_aps[i].ssid[k] != ssid[k]) { eq = 0; break; }
            }
            if (eq) {
                if (rssi > g_wifi_aps[i].rssi) {
                    g_wifi_aps[i].rssi = rssi;
                    g_wifi_aps[i].ch   = ch;
                    g_wifi_aps[i].rsn  = rsn;
                    for (uint32_t k = 0u; k < 6u; k++) g_wifi_aps[i].bssid[k] = bssid[k];
                }
                return;
            }
        }
    }
    uint32_t slot = g_wifi_ap_cnt;
    if (slot >= 8u) {
        uint32_t worst = 0u;
        for (uint32_t i = 1u; i < 8u; i++) {
            if (g_wifi_aps[i].rssi < g_wifi_aps[worst].rssi) worst = i;
        }
        if (rssi <= g_wifi_aps[worst].rssi) return;
        slot = worst;
    } else {
        g_wifi_ap_cnt++;
    }
    for (uint32_t k = 0u; k < slen; k++) {
        uint8_t c = ssid[k];
        g_wifi_aps[slot].ssid[k] = (c >= 0x20u && c <= 0x7Eu) ? (char)c : '?';
    }
    g_wifi_aps[slot].ssid[slen] = '\0';
    g_wifi_aps[slot].ssid_len   = slen;
    g_wifi_aps[slot].ch         = ch;
    g_wifi_aps[slot].rssi       = rssi;
    g_wifi_aps[slot].rsn        = rsn;
    for (uint32_t k = 0u; k < 6u; k++) g_wifi_aps[slot].bssid[k] = bssid[k];
}

static uint32_t wifi_escan_collect(uint8_t * scan_pay, uint32_t * out_pos,
                                   uint8_t * out_status, uint16_t * out_flags) {
    uint8_t seen_bssid[16][6];
    uint32_t pos = 4u;
    uint8_t ap_cnt = 0u;
    uint8_t status = 1u; /* 1=not booted */
    uint16_t flags = 0u;
    g_wifi_ap_cnt = 0u;

    if (g_wifi_booted) {
        int32_t fw_st = 0;
        uint32_t rlen = 0u;
        if (!g_wifi_is_up) {
            if (wifi_msgbuf_ioctl_var(3u, 800u, 0, 0u, &rlen, &fw_st) == 1) g_wifi_is_up = 1u;
        }
        wifi_enable_radio_events();
        int es_rc = wifi_msgbuf_ioctl_var(2u, 800u, 0, 0u, &rlen, &fw_st);
        if (es_rc != 1) {
            for (uint32_t ver = 3u; ver <= 4u && es_rc != 1; ver++) {
                uint8_t evx[104];
                memset(evx, 0, sizeof(evx));
                evx[0]='e'; evx[1]='s'; evx[2]='c'; evx[3]='a'; evx[4]='n'; evx[5]=0;
                evx[6] = (uint8_t)ver;
                evx[10] = 1u;
                evx[12] = 0x55u;
                evx[14] = (uint8_t)ver;
                uint32_t plen = (ver == 3u) ? 72u : 76u;
                evx[16] = (uint8_t)plen;
                for (uint32_t k = 0u; k < 6u; k++) evx[54u + k] = 0xFFu;
                evx[60] = 2u;
                uint32_t t_off = (ver == 3u) ? 66u : 70u;
                for (uint32_t k = 0u; k < 16u; k++) evx[t_off + k] = 0xFFu;
                uint32_t tot = 14u + plen;
                es_rc = wifi_msgbuf_ioctl_raw(263u, evx, tot, tot, 800u, 0, 0u, &rlen, &fw_st);
            }
        }
        if (es_rc != 1) {
            uint8_t sp1[84];
            memset(sp1, 0, sizeof(sp1));
            sp1[0] = 4u; sp1[2] = 80u;
            for (uint32_t k = 0u; k < 6u; k++) sp1[40u + k] = 0xFFu;
            sp1[46] = 2u;
            for (uint32_t k = 56u; k < 72u; k++) sp1[k] = 0xFFu;
            int sc_rc = wifi_msgbuf_ioctl_raw(50u, sp1, 80u, 80u, 800u, 0, 0u, &rlen, &fw_st);
            if (sc_rc == 1) {
                (void)el2_delay_ms(1800ULL);
                uint32_t sr_len = 0u;
                int32_t sr_st = 0;
                uint8_t sr_hdr[12] = { 0 };
                sr_hdr[0] = 0x00u; sr_hdr[1] = 0x20u;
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
                            if (slen <= 32u && soff + slen <= 512u) {
                                wifi_ap_record(g_net_rx_buf + soff, slen, ch, rssi, rsn, g_net_rx_buf + 8u);
                                if (scan_pay && pos + 10u + slen <= 496u) {
                                    scan_pay[pos++] = slen; scan_pay[pos++] = ch;
                                    scan_pay[pos++] = rssi; scan_pay[pos++] = rsn;
                                    for (uint32_t k = 0u; k < 6u; k++) scan_pay[pos++] = g_net_rx_buf[8u + k];
                                    for (uint32_t k = 0u; k < slen; k++) scan_pay[pos++] = g_net_rx_buf[soff + k];
                                }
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
        flags = (uint16_t)(int16_t)fw_st;
        if (es_rc == 1) status = 0u;
        else if (status != 0u) status = 2u;
        if (es_rc == 1) {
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
                        uint32_t rxo = g_wifi_dma_rxoffset;
                        if (rxo + 84u <= 2048u && !(ep[rxo + 12u] == 0x88u && ep[rxo + 13u] == 0x6Cu)) {
                            if (ep[12u] == 0x88u && ep[13u] == 0x6Cu) rxo = 0u;
                        }
                        const uint8_t * pkt = ep + rxo;
                        uint32_t avail = (rxo < 2048u) ? (2048u - rxo) : 0u;
                        if (ev_len > avail) ev_len = avail;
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
                                    if (!dup && slen <= 32u && soff + slen <= 512u) {
                                        for (uint32_t k = 0u; k < 6u; k++) seen_bssid[ap_cnt][k] = g_net_rx_buf[8u + k];
                                        wifi_ap_record(g_net_rx_buf + soff, slen, ch, rssi, rsn, g_net_rx_buf + 8u);
                                        if (scan_pay && pos + 10u + slen <= 496u) {
                                            scan_pay[pos++] = slen;
                                            scan_pay[pos++] = ch;
                                            scan_pay[pos++] = rssi;
                                            scan_pay[pos++] = rsn;
                                            for (uint32_t k = 0u; k < 6u; k++) scan_pay[pos++] = g_net_rx_buf[8u + k];
                                            for (uint32_t k = 0u; k < slen; k++) scan_pay[pos++] = g_net_rx_buf[soff + k];
                                        }
                                        ap_cnt++;
                                    }
                                }
                                if (blen < 0x7Cu) break;
                                boff += (blen + 3u) & ~3u;
                            }
                        }
                        wifi_post_event_buf(ev_slot);
                        if (ev_type == 69u && ev_stat == 0u) ms = 3500u;
                    }
                }
                (void)el2_delay_ms(1ULL);
            }
        }
    }
    if (out_pos)    *out_pos    = pos;
    if (out_status) *out_status = status;
    if (out_flags)  *out_flags  = flags;
    return (uint32_t)ap_cnt;
}

static int wifi_join_direct(const uint8_t * ssid, uint32_t ssid_len,
                            const uint8_t * psk, uint32_t psk_len,
                            uint32_t * out_step_mask, uint32_t * out_status,
                            uint32_t * out_link_st, int32_t * out_fw_err) {
    uint32_t step_mask = 0u, status = 1u, link_st = 0u;
    int32_t fw_err = 0;
    if (g_wifi_booted && ssid_len > 0u && ssid_len <= 32u && psk_len <= 64u) {
        uint8_t tmp_ssid[32], tmp_psk[64];
        for (uint32_t i = 0u; i < ssid_len; i++) tmp_ssid[i] = ssid[i];
        for (uint32_t i = 0u; i < psk_len;  i++) tmp_psk[i]  = psk[i];

        uint32_t rlen = 0u;
        if (!g_wifi_is_up) {
            if (wifi_msgbuf_ioctl_var(3u, 800u, 0, 0u, &rlen, &fw_err) == 1) g_wifi_is_up = 1u;
        }
        wifi_enable_radio_events();
        if (wifi_msgbuf_ioctl_var(5u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x02u;
        if (wifi_msgbuf_ioctl_var(6u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x04u;
        if (psk_len > 0u) {
            if (wifi_msgbuf_ioctl_var(4u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x01u;
            uint8_t mfp0[8] = { 'm','f','p',0, 0,0,0,0 };
            (void)wifi_msgbuf_ioctl_raw(263u, mfp0, 8u, 8u, 400u, 0, 0u, &rlen, &fw_err);
            uint8_t eapv[20] = { 's','u','p','_','w','p','a','2','_','e','a','p','v','e','r',0, 0xFF,0xFF,0xFF,0xFF };
            (void)wifi_msgbuf_ioctl_raw(263u, eapv, 20u, 20u, 400u, 0, 0u, &rlen, &fw_err);
            uint8_t eapr[17] = { 'e','a','p','_','r','e','s','t','r','i','c','t',0, 0,0,0,0 };
            (void)wifi_msgbuf_ioctl_raw(263u, eapr, 17u, 17u, 400u, 0, 0u, &rlen, &fw_err);
            if (wifi_msgbuf_ioctl_var(7u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x08u;
            if (wifi_msgbuf_ioctl_var(8u, 500u, 0, 0u, &rlen, &fw_err) == 1) step_mask |= 0x10u;
            for (uint32_t i = 0u; i < psk_len; i++) g_net_rx_buf[i] = tmp_psk[i];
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
            volatile uint8_t * vp = tmp_psk;
            for (uint32_t i = 0u; i < 64u; i++) { vp[i] = 0u; g_net_rx_buf[i] = 0u; }
            volatile uint8_t * dma_req = (volatile uint8_t *)(uintptr_t)req_pa;
            for (uint32_t i = 0u; i < 264u; i++) dma_req[i] = 0u;
            el2_dcache_civac_range(req_pa, 512ULL);
            step_mask |= 0x40u;
        } else {
            uint8_t sup0[12] = { 's','u','p','_','w','p','a',0, 0,0,0,0 };
            uint8_t mfp0[8]  = { 'm','f','p',0, 0,0,0,0 };
            uint8_t eapr[17] = { 'e','a','p','_','r','e','s','t','r','i','c','t',0, 0,0,0,0 };
            uint8_t z4[4]    = { 0, 0, 0, 0 };
            (void)wifi_msgbuf_ioctl_raw(263u, sup0, 12u, 12u, 400u, 0, 0u, &rlen, &fw_err);
            (void)wifi_msgbuf_ioctl_raw(263u, mfp0, 8u, 8u, 400u, 0, 0u, &rlen, &fw_err);
            (void)wifi_msgbuf_ioctl_raw(263u, eapr, 17u, 17u, 400u, 0, 0u, &rlen, &fw_err);
            (void)wifi_msgbuf_ioctl_raw(134u, z4, 4u, 4u, 400u, 0, 0u, &rlen, &fw_err);
            (void)wifi_msgbuf_ioctl_raw(165u, z4, 4u, 4u, 400u, 0, 0u, &rlen, &fw_err);
            step_mask |= 0x01u;
        }
        g_wifi_join_ev_cnt = 0u;
        g_wifi_flow_created[0] = 0u;
        g_wifi_flow_created[1] = 0u;
        g_wifi_dhcp_ip = 0u;
        uint8_t up0[4] = { 0, 0, 0, 0 };
        (void)wifi_msgbuf_ioctl_raw(2u, up0, 4u, 4u, 800u, 0, 0u, &rlen, &fw_err);
        for (uint32_t i = 0u; i < ssid_len; i++) g_net_rx_buf[i] = tmp_ssid[i];
        uint64_t req_pa = silo_wifi_msgbuf_ring_base(WIFI_DMA_BASE, 10u);
        uint32_t tid = g_wifi_trans_id++;
        uint64_t sb = silo_wifi_build_set_ssid(0u, ssid_len, wifi_next_ctrl_pktid(), tid, req_pa);
        if (sb >> 63) {
            int rc = wifi_msgbuf_submit_and_wait((uint32_t)((sb >> 16) & 0xFFFFu), (uint32_t)(sb & 0xFFFFu),
                                                 tid, 1200u, 0, 0u, &rlen, &fw_err);
            if (rc == 1) {
                step_mask |= 0x80u; status = 0u; link_st = 1u;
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
                            for (uint32_t k = 0u; k < ssid_len; k++) g_wifi_cur_ssid[k] = (char)tmp_ssid[k];
                            g_wifi_cur_ssid[ssid_len] = '\0';
                            g_wifi_cur_ssid_len = ssid_len;
                            link_st = 2u;
                        }
                    }
                }
            } else {
                status = 2u;
            }
        }
    }
    if (out_step_mask) *out_step_mask = step_mask;
    if (out_status)    *out_status    = status;
    if (out_link_st)   *out_link_st   = link_st;
    if (out_fw_err)    *out_fw_err    = fw_err;
    return (link_st == 2u) ? 1 : 0;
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
        uint32_t pos = 4u;
        uint8_t status = 1u;
        uint16_t flags = 0u;
        uint8_t ap_cnt = (uint8_t)wifi_escan_collect(scan_pay, &pos, &status, &flags);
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
            uint8_t tmp_ssid[32], tmp_psk[64];
            for (uint32_t i = 0u; i < ssid_len && i < 32u; i++) tmp_ssid[i] = g_net_rx_buf[ssid_off + i];
            for (uint32_t i = 0u; i < psk_len  && i < 64u; i++) tmp_psk[i]  = g_net_rx_buf[psk_off + i];
            for (uint32_t i = 0u; i < psk_len  && (psk_off + i) < 512u; i++) g_net_rx_buf[psk_off + i] = 0u;
            (void)wifi_join_direct(tmp_ssid, (ssid_len <= 32u ? ssid_len : 32u),
                                   tmp_psk,  (psk_len  <= 64u ? psk_len  : 64u),
                                   &step_mask, &status, &link_st, &fw_err);
            volatile uint8_t * vp = tmp_psk;
            for (uint32_t i = 0u; i < 64u; i++) vp[i] = 0u;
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

static void modem_read_s2mpu_vid_fault(uint32_t vid, uint64_t * pa_out,
                                        uint32_t * info0_out, uint32_t * info1_out, uint32_t * info2_out)
{
    uint64_t pa_res = silo_s2mpu_read_fault_pa(0x12090000ULL, (uint64_t)vid);
    uint64_t if_res = silo_s2mpu_read_fault_info(0x12090000ULL, (uint64_t)vid);
    uint32_t finfo1 = el2_hw_read32(0x12092014ULL + (uint64_t)vid * 0x20ULL);
    if (pa_out)    *pa_out    = pa_res & 0x7FFFFFFFFFFFFFFFULL;
    if (info0_out) *info0_out = (uint32_t)(if_res & 0xFFFFFFFFULL);
    if (info1_out) *info1_out = finfo1;
    if (info2_out) *info2_out = (uint32_t)((if_res >> 32) & 0xFFFFFFFFULL);
}

static void silo_fault_dump_usb(void) {
    uint32_t s2h1 = g_hw.is_qemu_virt ? 0u : el2_hw_read32(0x12092000ULL);
    usb_push_str("FAULTS total="); usb_push_dec((uint64_t)g_fault_total);
    usb_push_str(" guard="); usb_push_dec((uint64_t)SILO_DEBUG_CRASH_GUARD);
    usb_push_str(" lastSubsys="); usb_push_str(fault_subsys_name(g_guard_subsys));
    usb_push_str(" lastOp="); usb_push_dec((uint64_t)g_guard_op);
    usb_push_str(" s2mpuHsi1Flt="); usb_push_hex64((uint64_t)s2h1);
    usb_push_str("\n");
    if (!g_hw.is_qemu_virt && s2h1 != 0u) {
        for (uint32_t vid = 0u; vid < 8u; vid++) {
            if (((s2h1 >> vid) & 1u) == 0u) continue;
            uint64_t pa64 = 0ULL;
            uint32_t f0 = 0u, f1 = 0u, f2 = 0u;
            modem_read_s2mpu_vid_fault(vid, &pa64, &f0, &f1, &f2);
            usb_push_str("S2MPU_HSI1_FLT vid="); usb_push_dec((uint64_t)vid);
            usb_push_str(" pa=");    usb_push_hex64(pa64);
            usb_push_str(" info0="); usb_push_hex64((uint64_t)f0);
            usb_push_str(" info1="); usb_push_hex64((uint64_t)f1);
            usb_push_str(" info2="); usb_push_hex64((uint64_t)f2);
            usb_push_str("\n");
        }
    }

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
    if (addr >= 0x16490000ULL && addr <= 0x16490FFCULL) return 1; /* GSA NS mailbox (Titan M2 GSC proxy) */
    if (addr >= 0x10CA0000ULL && addr <= 0x10CA0FFCULL) return 1; /* hsi2c_10 (RA9530 WLC + m24c08 EEPROM) */
    if (addr >= 0x111B0000ULL && addr <= 0x111B0FFCULL) return 1; /* spi_18 (Qorvo QM35 UWB, pd_hsi0-guarded) */
    if (addr == 0x15462280ULL || addr == 0x15462284ULL) return 1; /* PMU_ALIVE pd_aoc CFG/STATUS (read-only) */
    /* Microphone / AoC Safe Probe (SiloMic.lean): BLK_ALIVE aoc_req, aoc_reserve DRAM */
    if (addr >= 0x154B0000ULL && addr <= 0x154B0FFCULL) return 1; /* BLK_ALIVE aoc_req */
    if (addr >= 0x94000000ULL && addr <= 0x96FFFFFCULL) return 1; /* aoc_reserve 48 MiB DRAM carveout */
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
    uint64_t lstart_blk;
    uint64_t blk_cnt;
    uint64_t phys_lba;
} ext4_lp_ext_t;

typedef struct {
    uint32_t valid;
    uint32_t lun;
    uint64_t part_lba;
    uint32_t desc_sz;
    uint32_t ino_sz;
    uint32_t ino_per_grp;
    uint32_t lp_ext_cnt;
    ext4_lp_ext_t lp_exts[32];
} ext4_ctx_t;

static ext4_ctx_t g_vendor_ext4;
static ext4_ctx_t g_vdlkm_ext4;
static uint32_t   g_wifi_fw_ino     = 0u;
static uint32_t   g_wifi_fw_size    = 0u;
static uint32_t   g_wifi_cal_ino    = 0u;
static uint32_t   g_wifi_cal_size   = 0u;
static uint32_t   g_wifi_clm_ino    = 0u;
static uint32_t   g_wifi_clm_size   = 0u;
static uint32_t           g_vendor_cbd_ino      = 0u;
static uint32_t           g_vendor_cbd_size     = 0u;
static uint32_t           g_vendor_sit_ino      = 0u;
static uint32_t           g_vendor_sit_size     = 0u;
static uint32_t           g_vendor_sit_prio     = 0u;
static ext4_ctx_t         g_sit_extra_ext4;
static const ext4_ctx_t * g_vendor_sit_fs       = &g_vendor_ext4;
static uint32_t           g_vendor_sitbase_ino  = 0u;
static uint32_t           g_vendor_sitbase_size = 0u;
static ext4_ctx_t         g_sitbase_extra_ext4;
static const ext4_ctx_t * g_vendor_sitbase_fs   = &g_vendor_ext4;
static uint8_t            g_lp_hdr_buf[8192];

static int ext4_read_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t blk) {
    uint64_t lba = fs->part_lba + blk;
    if (fs->lp_ext_cnt > 0u) {
        int found = 0;
        for (uint32_t i = 0u; i < fs->lp_ext_cnt; i++) {
            uint64_t s = fs->lp_exts[i].lstart_blk;
            uint64_t c = fs->lp_exts[i].blk_cnt;
            if (blk >= s && blk < s + c) {
                lba = fs->lp_exts[i].phys_lba + (blk - s);
                found = 1;
                break;
            }
        }
        if (!found) return 0;
    }
    return (silo_ufs_read_block(ufs_dma_phys, fs->lun, lba) >> 32) == 1ULL;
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
static void probe_vendor_sit_lib(uint64_t ufs_dma_phys);

static uint64_t lp_populate_ext4_extents(ext4_ctx_t * fs, uint64_t super_lba,
                                         uint32_t first_ext, uint32_t num_ext);

static void probe_ext4_wifi_fw(uint32_t lun, uint64_t vendor_lba, uint64_t ufs_dma_phys,
                               uint64_t super_lba, uint32_t va_fe, uint32_t va_ne) {
    if ((silo_ufs_read_block(ufs_dma_phys, lun, vendor_lba) >> 32) != 1ULL) return;
    uint64_t sb = silo_ext4_parse_super(0x1000ULL);
    if (!(sb >> 63)) {
        con_puts_col(FB_AMBER, "UFS ext4 vendor_a  : SUPER INVALID\n");
        return;
    }
    memset(&g_vendor_ext4, 0, sizeof(g_vendor_ext4));
    g_vendor_ext4.valid       = 1u;
    g_vendor_ext4.lun         = lun;
    g_vendor_ext4.part_lba    = vendor_lba;
    g_vendor_ext4.desc_sz     = (uint32_t)((sb >> 48) & 0x7FFFu);
    g_vendor_ext4.ino_sz      = (uint32_t)((sb >> 32) & 0xFFFFu);
    g_vendor_ext4.ino_per_grp = (uint32_t)(sb & 0xFFFFFFFFu);
    uint64_t va_tot_blks = lp_populate_ext4_extents(&g_vendor_ext4, super_lba, va_fe, va_ne);
    con_puts("UFS ext4 vendor_a  : SUPER OK desc="); con_putdec(g_vendor_ext4.desc_sz);
    con_puts(" inoSz="); con_putdec(g_vendor_ext4.ino_sz);
    con_puts(" inoGrp="); con_putdec(g_vendor_ext4.ino_per_grp);
    con_puts(" lpExt="); con_putdec(g_vendor_ext4.lp_ext_cnt);
    con_puts(" totBlks="); con_putdec(va_tot_blks); con_puts("\n");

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
    probe_vendor_sit_lib(ufs_dma_phys);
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
        memcpy(&out_buf[dst_in_out], &g_ufs_dma_buf[0x1000u + src_in_blk], n);
    }
}

typedef struct {
    uint32_t valid;
    const ext4_ctx_t * fs;
    uint32_t ino;
    uint32_t fsz;
    uint32_t le_cnt;
    uint64_t leaves[340];
} ext4_file_cache_t;

static ext4_file_cache_t g_modem_file_cache;

static void ext4_cache_append_leaf_blk(ext4_file_cache_t * c, const ext4_ctx_t * fs,
                                       uint64_t ufs_dma_phys, uint32_t leaf_blk) {
    if (!c->valid) return;
    if (!ext4_read_blk(fs, ufs_dma_phys, leaf_blk)) { c->valid = 0u; return; }
    uint64_t eh = silo_ext4_extent_block_header(0x1000ULL);
    if (!silo_ext4_extent_block_is_leaf(eh)) return;
    uint32_t cnt = (uint32_t)(eh & 0xFFFFu);
    if (cnt > 340u || c->le_cnt + cnt > 340u) { c->valid = 0u; return; }
    for (uint32_t j = 0u; j < cnt; j++) {
        c->leaves[c->le_cnt++] = silo_ext4_extent_block_entry(0x1000ULL, j);
    }
}

static void ext4_open_file_cache(ext4_file_cache_t * c, const ext4_ctx_t * fs,
                                 uint64_t ufs_dma_phys, uint32_t ino) {
    memset(c, 0, sizeof(*c));
    if (!fs || !fs->valid || ino == 0u) return;
    uint32_t ino_off = 0u;
    if (!ext4_load_inode(fs, ufs_dma_phys, ino, &ino_off)) return;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    uint32_t fsz   = (uint32_t)(info & 0xFFFFFFFFULL);
    if (nent == 0u || depth > 2u) return;
    if (nent > 4u) nent = 4u;
    uint64_t top_exts[4];
    for (uint32_t i = 0u; i < nent; i++) top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    c->fs    = fs;
    c->ino   = ino;
    c->fsz   = fsz;
    c->valid = 1u;
    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) c->leaves[c->le_cnt++] = top_exts[i];
    } else if (depth == 1u) {
        for (uint32_t i = 0u; i < nent && c->valid; i++) {
            ext4_cache_append_leaf_blk(c, fs, ufs_dma_phys, silo_ext4_extent_unpack_pblock(top_exts[i]));
        }
    } else { /* depth == 2u */
        for (uint32_t i = 0u; i < nent && c->valid; i++) {
            uint32_t idx_blk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (!ext4_read_blk(fs, ufs_dma_phys, idx_blk)) { c->valid = 0u; break; }
            uint64_t ih = silo_ext4_extent_block_header(0x1000ULL);
            if (!(ih >> 63) || ((ih >> 32) & 0xFFFFu) != 1u) continue;
            uint32_t icnt = (uint32_t)(ih & 0xFFFFu);
            if (icnt > 340u) { c->valid = 0u; break; }
            for (uint32_t k = 0u; k < icnt; k++) g_ext4_idx[k] = silo_ext4_extent_block_entry(0x1000ULL, k);
            for (uint32_t k = 0u; k < icnt && c->valid; k++) {
                ext4_cache_append_leaf_blk(c, fs, ufs_dma_phys, silo_ext4_extent_unpack_pblock(g_ext4_idx[k]));
            }
        }
    }
}

/* Random-access byte-range reader for arbitrary ext4 file offsets (depths 0/1/2, sparse holes -> 0). */
static uint32_t ext4_read_file_bytes(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                     uint32_t ino, uint32_t req_off, uint8_t * out_buf, uint32_t req_len) {
    uint32_t ino_off = 0u;
    if (!fs || !fs->valid || req_len == 0u || !ext4_load_inode(fs, ufs_dma_phys, ino, &ino_off)) return 0u;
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

static uint32_t ext4_read_cached_bytes(const ext4_file_cache_t * c, uint64_t ufs_dma_phys,
                                       uint32_t req_off, uint8_t * out_buf, uint32_t req_len) {
    if (!c || !c->valid || !c->fs || c->ino == 0u) {
        return (c && c->fs && c->ino) ? ext4_read_file_bytes(c->fs, ufs_dma_phys, c->ino, req_off, out_buf, req_len) : 0u;
    }
    if (req_off >= c->fsz || req_len == 0u) return 0u;
    if (req_len > c->fsz - req_off) req_len = c->fsz - req_off;
    memset(out_buf, 0, req_len);
    uint64_t rend = (uint64_t)req_off + (uint64_t)req_len;
    for (uint32_t j = 0u; j < c->le_cnt; j++) {
        uint64_t ext = c->leaves[j];
        if (silo_ext4_extent_byte_offset(ext, 0u) >= rend) break;
        ext4_copy_from_leaf_extent(c->fs, ufs_dma_phys, ext, req_off, req_len, out_buf);
    }
    return req_len;
}

static uint32_t le32_read(const uint8_t * p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint32_t           g_persist_lun       = 0u;
static uint64_t           g_modem_persist_lba = 0ULL;

static int ext4_name_eq(const char * a, uint32_t alen, const char * b, uint32_t blen);
static uint32_t ext4_dir_find_name(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t dir_ino,
                                   const char * target_name, uint32_t target_len);
static void ext4_query_inode_meta(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t ino,
                                  uint32_t * fsz_out, uint32_t * depth_nent_out);
static int modem_ext4_mount_ro(uint32_t lun, uint64_t lba, uint64_t ufs_dma_phys,
                               const char * label, ext4_ctx_t * out_fs);
static void sit_bfs_search_fs(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                              const char * part_name, uint32_t descend_all, int is_vendor_a);

static void lp_find_part_extents(const char * part_name, uint32_t * first_out, uint32_t * num_out) {
    *first_out = 0u;
    *num_out   = 0u;
    if (le32_read(g_lp_hdr_buf + 0u) != 0x414C5030u) return;
    uint32_t hdr_sz   = le32_read(g_lp_hdr_buf + 8u);
    uint32_t part_off = hdr_sz + le32_read(g_lp_hdr_buf + 80u);
    uint32_t part_num = le32_read(g_lp_hdr_buf + 84u);
    uint32_t part_esz = le32_read(g_lp_hdr_buf + 88u);
    if (hdr_sz < 128u || part_esz != 52u || part_off >= (uint32_t)sizeof(g_lp_hdr_buf)) return;
    uint32_t tlen = 0u;
    while (part_name[tlen] != '\0') tlen++;
    for (uint32_t i = 0u; i < part_num && i < 24u; i++) {
        uint32_t eo = part_off + i * 52u;
        if (eo + 52u > (uint32_t)sizeof(g_lp_hdr_buf)) break;
        const uint8_t * pe = &g_lp_hdr_buf[eo];
        uint32_t plen = 0u;
        while (plen < 36u && pe[plen] != 0u) plen++;
        if (ext4_name_eq((const char *)pe, plen, part_name, tlen)) {
            *first_out = le32_read(pe + 40u);
            *num_out   = le32_read(pe + 44u);
            return;
        }
    }
}

static uint64_t lp_populate_ext4_extents(ext4_ctx_t * fs, uint64_t super_lba,
                                         uint32_t first_ext, uint32_t num_ext) {
    if (!fs || le32_read(g_lp_hdr_buf + 0u) != 0x414C5030u) return 0ULL;
    uint32_t hdr_sz  = le32_read(g_lp_hdr_buf + 8u);
    uint32_t ext_off = hdr_sz + le32_read(g_lp_hdr_buf + 92u);
    uint32_t ext_num = le32_read(g_lp_hdr_buf + 96u);
    uint32_t ext_esz = le32_read(g_lp_hdr_buf + 100u);
    if (ext_esz != 24u || ext_off >= (uint32_t)sizeof(g_lp_hdr_buf)) return 0ULL;
    fs->lp_ext_cnt = 0u;
    uint64_t cur_blk = 0ULL;
    for (uint32_t k = 0u; k < num_ext; k++) {
        uint32_t idx = first_ext + k;
        if (idx >= ext_num || ext_off + idx * 24u + 24u > (uint32_t)sizeof(g_lp_hdr_buf)) break;
        const uint8_t * ee = &g_lp_hdr_buf[ext_off + idx * 24u];
        uint64_t cnt = (uint64_t)le32_read(ee + 0u) | ((uint64_t)le32_read(ee + 4u) << 32);
        uint32_t typ = le32_read(ee + 8u);
        uint64_t sec = (uint64_t)le32_read(ee + 12u) | ((uint64_t)le32_read(ee + 16u) << 32);
        uint64_t blk_cnt = cnt >> 3;
        if (typ == 0u && blk_cnt > 0ULL && fs->lp_ext_cnt < 32u) {
            uint32_t s = fs->lp_ext_cnt++;
            fs->lp_exts[s].lstart_blk = cur_blk;
            fs->lp_exts[s].blk_cnt    = blk_cnt;
            fs->lp_exts[s].phys_lba   = silo_ufs_lp_sector_to_lba(super_lba, sec);
        }
        cur_blk += blk_cnt;
    }
    return cur_blk;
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
                if (f >> 63) {
                    persist_lba = f & 0x00FFFFFFFFFFFFFFULL;
                    if (!g_modem_persist_lba) {
                        g_persist_lun       = lun;
                        g_modem_persist_lba = persist_lba;
                    }
                }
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
    memcpy(g_lp_hdr_buf, &g_ufs_dma_buf[0x1000u], 4096u);
    uint64_t va = silo_ufs_lp_find_vendor(0x1000ULL, 0u); /* vendor_a */
    uint64_t vd = silo_ufs_lp_find_vendor(0x1000ULL, 1u); /* vendor_dlkm_a */
    memset(&g_lp_hdr_buf[4096], 0, 4096u);
    if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, hdr_lba + 1ULL) >> 32) == 1ULL) {
        memcpy(&g_lp_hdr_buf[4096], &g_ufs_dma_buf[0x1000u], 4096u);
    }
    {
        const uint8_t * lp = g_lp_hdr_buf;
        if (le32_read(lp + 0u) == 0x414C5030u) {
            uint32_t hdr_sz   = le32_read(lp + 8u);
            uint32_t part_off = hdr_sz + le32_read(lp + 80u);
            uint32_t part_num = le32_read(lp + 84u);
            uint32_t part_esz = le32_read(lp + 88u);
            if (hdr_sz >= 128u && part_esz == 52u && part_off < (uint32_t)sizeof(g_lp_hdr_buf)) {
                con_puts("UFS super LP parts : ");
                uint32_t shown = 0u;
                for (uint32_t i = 0u; i < part_num && i < 24u; i++) {
                    uint32_t eo = part_off + i * 52u;
                    if (eo + 36u > (uint32_t)sizeof(g_lp_hdr_buf)) break;
                    if (shown > 0u) con_puts(", ");
                    for (uint32_t c = 0u; c < 36u && lp[eo + c] != 0u; c++) {
                        uint8_t ch = lp[eo + c];
                        con_putc((ch >= 32u && ch <= 126u) ? (char)ch : '?');
                    }
                    shown++;
                }
                con_puts("\n");
            }
        }
    }
    uint64_t va_lba_found = 0ULL;
    uint32_t va_fs_found  = 0u;
    uint32_t va_fe = 0u, va_ne = 0u;
    if (va >> 63) {
        uint64_t va_sec = va & 0xFFFFFFFFULL;
        uint64_t va_cnt = (va >> 32) & 0x7FFFFFFFULL;
        uint64_t va_lba = silo_ufs_lp_sector_to_lba(super_lba, va_sec);
        uint32_t fs = 0u;
        if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, va_lba) >> 32) == 1ULL) {
            fs = silo_ufs_probe_fs_magic(0x1000ULL);
        }
        lp_find_part_extents("vendor_a", &va_fe, &va_ne);
        va_lba_found = va_lba;
        va_fs_found  = fs;
        con_puts_col(FB_GREEN, "UFS LP vendor_a    : LBA="); con_puthex(va_lba);
        con_puts(" sec512="); con_putdec(va_cnt);
        con_puts(" ext="); con_putdec(va_ne);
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
        uint32_t vd_fe = 0u, vd_ne = 0u;
        lp_find_part_extents("vendor_dlkm_a", &vd_fe, &vd_ne);
        con_puts_col(FB_GREEN, "UFS LP vendor_dlkm : LBA="); con_puthex(vd_lba);
        con_puts(" sec512="); con_putdec(vd_cnt);
        con_puts(" ext="); con_putdec(vd_ne);
        con_puts(" FS="); con_puts(fs_magic_name(fs));
        con_puts("\n");
        if (fs == 2u && modem_ext4_mount_ro((uint32_t)super_lun, vd_lba, ufs_dma_phys, "vendor_dlkm_a", &g_vdlkm_ext4)) {
            (void)lp_populate_ext4_extents(&g_vdlkm_ext4, super_lba, vd_fe, vd_ne);
        }
    }
    if (va_lba_found && va_fs_found == 2u) {
        probe_ext4_wifi_fw((uint32_t)super_lun, va_lba_found, ufs_dma_phys, super_lba, va_fe, va_ne);
    }
    if ((g_vendor_sit_prio < 5u || g_vendor_sitbase_ino == 0u) &&
        le32_read(g_lp_hdr_buf + 0u) == 0x414C5030u) {
        uint32_t hdr_sz   = le32_read(g_lp_hdr_buf + 8u);
        uint32_t part_off = hdr_sz + le32_read(g_lp_hdr_buf + 80u);
        uint32_t part_num = le32_read(g_lp_hdr_buf + 84u);
        uint32_t part_esz = le32_read(g_lp_hdr_buf + 88u);
        uint32_t ext_off  = hdr_sz + le32_read(g_lp_hdr_buf + 92u);
        uint32_t ext_num  = le32_read(g_lp_hdr_buf + 96u);
        uint32_t ext_esz  = le32_read(g_lp_hdr_buf + 100u);
        if (hdr_sz >= 128u && part_esz == 52u && ext_esz == 24u &&
            part_off < (uint32_t)sizeof(g_lp_hdr_buf) &&
            ext_off < (uint32_t)sizeof(g_lp_hdr_buf)) {
            static const char * const sit_lp_targets[4] = {
                "vendor_dlkm_a", "system_ext_a", "product_a", "system_a"
            };
            static ext4_ctx_t tmp_lp_fs;
            for (uint32_t k = 0u; k < 4u && (g_vendor_sit_prio < 5u || g_vendor_sitbase_ino == 0u); k++) {
                const char * tgt = sit_lp_targets[k];
                uint32_t tl = 0u;
                while (tgt[tl] != '\0') tl++;
                for (uint32_t i = 0u; i < part_num && i < 24u; i++) {
                    uint32_t eo = part_off + i * 52u;
                    if (eo + 52u > (uint32_t)sizeof(g_lp_hdr_buf)) break;
                    const uint8_t * pe = &g_lp_hdr_buf[eo];
                    uint32_t plen = 0u;
                    while (plen < 36u && pe[plen] != 0u) plen++;
                    if (!ext4_name_eq((const char *)pe, plen, tgt, tl)) continue;
                    char part_name[40];
                    for (uint32_t c = 0u; c < plen; c++) part_name[c] = (char)pe[c];
                    part_name[plen] = '\0';
                    uint32_t first_ext = le32_read(pe + 40u);
                    uint32_t num_ext   = le32_read(pe + 44u);
                    if (num_ext == 0u || first_ext >= ext_num ||
                        ext_off + first_ext * 24u + 24u > (uint32_t)sizeof(g_lp_hdr_buf)) break;
                    const uint8_t * ee = &g_lp_hdr_buf[ext_off + first_ext * 24u];
                    uint32_t ttype = le32_read(ee + 8u);
                    if (ttype != 0u) break;
                    uint64_t sec  = (uint64_t)le32_read(ee + 12u) | ((uint64_t)le32_read(ee + 16u) << 32);
                    uint64_t plba = silo_ufs_lp_sector_to_lba(super_lba, sec);
                    if ((silo_ufs_read_block(ufs_dma_phys, (uint32_t)super_lun, plba) >> 32) != 1ULL) break;
                    uint32_t fs = silo_ufs_probe_fs_magic(0x1000ULL);
                    con_puts("UFS LP "); con_puts(part_name);
                    con_puts(" : LBA="); con_puthex(plba);
                    con_puts(" ext="); con_putdec(num_ext);
                    con_puts(" FS="); con_puts(fs_magic_name(fs)); con_puts("\n");
                    if (fs == 2u && modem_ext4_mount_ro((uint32_t)super_lun, plba, ufs_dma_phys, part_name, &tmp_lp_fs)) {
                        (void)lp_populate_ext4_extents(&tmp_lp_fs, super_lba, first_ext, num_ext);
                        uint32_t d_all = (k == 0u) ? 1u : 0u; /* vendor_dlkm_a: descend all non-skip */
                        sit_bfs_search_fs(&tmp_lp_fs, ufs_dma_phys, part_name, d_all, 0);
                    }
                    break;
                }
            }
        }
    }
}

/* ============================================================================
 * Wave 8: Exynos 5400 5G Modem Telemetry, UFS modem_a TOC & SMD1 USB-C Handler
 * ============================================================================ */
#define MODEM_DMA_BASE        0x84200000ULL /* 2 MiB aligned, strictly disjoint from EL2/Wi-Fi/FB */
#define MODEM_SHMEM_GB3_BASE  0xE8000000ULL /* 48 MiB GB 3 cage: cp_rmem_1 (PKTPROC) + cp_rmem (SHMEM_IPC) */
#define MODEM_SHMEM_GB3_SIZE  0x03000000ULL /* Strictly below OLED FB (0xFA000000) */
#define MODEM_PKTPROC_DL_BASE 0xE8000000ULL /* 28 MiB cp_rmem_1 SHMEM_PKTPROC DL */
#define MODEM_PKTPROC_UL_BASE 0xE9C00000ULL /* 4 MiB cp_rmem_1 SHMEM_PKTPROC_UL */
#define MODEM_MSI_RMEM_BASE   0xF6200000ULL /* 4 KiB (64 KiB S2MPU) cp_msi_rmem SHMEM_MSI */
#define MODEM_IPC_BASE        0xEA400000ULL /* 12 MiB `cp_rmem` (`SHMEM_IPC`) in GB 3, disjoint from OLED FB */
#define MODEM_IPC_SIZE        0x00C00000ULL
#define MODEM_RFCFG_RAW_BASE  0x86000000ULL /* 8 MiB gunzipped RF_CFG staging DRAM */
#define MODEM_RFCFG_RAW_MAX   0x00800000u
#define MODEM_RFCFG_GZ_BASE   0x86800000ULL /* 4 MiB compressed RF_CFG.gz UFS read DRAM */
#define MODEM_RFCFG_GZ_MAX    0x00400000u
#define MODEM_FMT_TXQ_HEAD    (MODEM_IPC_BASE + 0x08ULL)
#define MODEM_FMT_TXQ_TAIL    (MODEM_IPC_BASE + 0x0CULL)
#define MODEM_FMT_RXQ_HEAD    (MODEM_IPC_BASE + 0x10ULL)
#define MODEM_FMT_RXQ_TAIL    (MODEM_IPC_BASE + 0x14ULL)
#define MODEM_FMT_TXQ_BUFF    (MODEM_IPC_BASE + 0x1000ULL)
#define MODEM_FMT_TXQ_SIZE    0x1000u
#define MODEM_FMT_RXQ_BUFF    (MODEM_IPC_BASE + 0x2000ULL)
#define MODEM_FMT_RXQ_SIZE    0x1000u
#define MODEM_RAW_TXQ_HEAD    (MODEM_IPC_BASE + 0x18ULL)
#define MODEM_RAW_TXQ_TAIL    (MODEM_IPC_BASE + 0x1CULL)
#define MODEM_RAW_RXQ_HEAD    (MODEM_IPC_BASE + 0x20ULL)
#define MODEM_RAW_RXQ_TAIL    (MODEM_IPC_BASE + 0x24ULL)
#define MODEM_RAW_TXQ_BUFF    (MODEM_IPC_BASE + 0x3000ULL)
#define MODEM_RAW_TXQ_SIZE    0x1FD000u
#define MODEM_RAW_RXQ_BUFF    (MODEM_IPC_BASE + 0x200000ULL)
#define MODEM_RAW_RXQ_SIZE    0x200000u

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
static uint8_t            g_modem_cpsig[65];
static uint32_t           g_modem_cpsig_len   = 0u;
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
#define SILO_MODEM_UDL_FRAME_SIZE 0xC040u
#define g_modem_udl_frame ((uint8_t *)(uintptr_t)(g_arena_base + 0x04E10000ULL))
static uint16_t           g_modem_udl_frame_seq = 0u;
static uint8_t            g_modem_udl_ch_seq    = 0u;
static uint16_t           g_modem_fmt_frame_seq = 0u;
static uint8_t            g_modem_fmt_ch_seq    = 0u;

/* Standalone on-phone Google Fi LTE cellular data state (public runtime telemetry only) */
static uint32_t           g_cell_data_up      = 0u;
static uint32_t           g_cell_reg_state    = 0u;
static uint32_t           g_cell_rat          = 0u;
static uint32_t           g_cell_cid          = 0u;
static uint32_t           g_cell_active       = 0u;
static uint32_t           g_cell_ip_be        = 0u;
static uint32_t           g_cell_ping_ok      = 0u;
static uint32_t           g_cell_ping_rtt_ms  = 0u;
static uint32_t           g_cell_ping_ttl     = 0u;
static uint32_t           g_cell_dns_ok       = 0u;
static uint32_t           g_cell_dns_ip_be    = 0u;
static uint32_t           g_cell_dns_rtt_ms   = 0u;
static uint8_t            g_cell_ipv6[16];
static uint32_t           g_cell_has_v6       = 0u;
static uint8_t            g_cell_dns_v6[16];

/* SILOCFG3 persisted runtime configuration (synced with Vault [800..863], defaults from Lean) */
static uint32_t           g_vault_auto_net    = 1u;
static uint32_t           g_cfg_wifi_en       = 1u;
static uint32_t           g_cfg_cell_en       = 1u;
static uint32_t           g_cfg_cell_slot     = 1u;          /* 0=SIM0(ch245,cid1), 1=eSIM1/Fi(ch246,cid17) */
static uint32_t           g_cfg_cell_pdp      = 1u;          /* 1=IP(default), 2=IPV6, 3=IPV4V6 */
static uint32_t           g_cfg_cell_rat      = 0x00000080u; /* 0x80=LTE(default), 0x403FE=NR+LTE */
static char               g_cfg_cell_apn[33]  = "h2g2";
static uint32_t           g_cfg_cell_apn_len  = 4u;
static uint32_t           g_cfg_home_tab      = 0u;

/* Live clock state: PMIC S2MPG14 RTC (read-only) + NITZ 0x0905/0x0955 fallback */
static uint64_t           g_rtc_last_word     = 0ULL;
static uint64_t           g_rtc_last_sec_tick = ~0ULL;
static uint64_t           g_nitz_word         = 0ULL;
static uint64_t           g_nitz_cntpct       = 0ULL;
static uint32_t           g_nitz_valid        = 0u;
static uint32_t           g_clock_src_last    = 0u; /* 0=NONE, 1=RTC, 2=NITZ */

static uint32_t silo_days_in_month(uint32_t year, uint32_t mon) {
    static const uint8_t dtab[12] = { 31,28,31,30,31,30,31,31,30,31,30,31 };
    if (mon < 1u || mon > 12u) return 30u;
    uint32_t d = (uint32_t)dtab[mon - 1u];
    if (mon == 2u && ((year % 4u == 0u && year % 100u != 0u) || (year % 400u == 0u))) d = 29u;
    return d;
}

static void silo_time_add_secs(uint32_t * yr, uint32_t * mo, uint32_t * dy,
                               uint32_t * hr, uint32_t * mi, uint32_t * sc, int64_t delta) {
    int64_t sec_of_day = (int64_t)(*hr) * 3600LL + (int64_t)(*mi) * 60LL + (int64_t)(*sc) + delta;
    while (sec_of_day < 0LL) {
        sec_of_day += 86400LL;
        if (*dy > 1u) {
            (*dy)--;
        } else {
            if (*mo > 1u) (*mo)--;
            else { *mo = 12u; if (*yr > 2000u) (*yr)--; }
            *dy = silo_days_in_month(*yr, *mo);
        }
    }
    while (sec_of_day >= 86400LL) {
        sec_of_day -= 86400LL;
        uint32_t dim = silo_days_in_month(*yr, *mo);
        if (*dy < dim) {
            (*dy)++;
        } else {
            *dy = 1u;
            if (*mo < 12u) (*mo)++;
            else { *mo = 1u; (*yr)++; }
        }
    }
    *hr = (uint32_t)(sec_of_day / 3600LL);
    sec_of_day %= 3600LL;
    *mi = (uint32_t)(sec_of_day / 60LL);
    *sc = (uint32_t)(sec_of_day % 60LL);
}

static int silo_time_read_live(uint32_t * out_src, uint32_t * out_yr, uint32_t * out_mo, uint32_t * out_dy,
                               uint32_t * out_hr, uint32_t * out_mi, uint32_t * out_sc) {
    uint64_t frq = 0ULL, now = 0ULL;
    __asm__ __volatile__("mrs %0, cntfrq_el0" : "=r"(frq));
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
    if (frq == 0ULL) frq = 24576000ULL;
    uint64_t sec_now = now / frq;

    if (!g_hw.is_qemu_virt && sec_now != g_rtc_last_sec_tick) {
        g_rtc_last_sec_tick = sec_now;
        uint64_t rw = silo_acpm_rtc_read();
        if (rw >> 63) g_rtc_last_word = rw;
    }

    if (g_rtc_last_word >> 63) {
        uint64_t r = g_rtc_last_word;
        if (out_src) *out_src = 1u;
        if (out_yr)  *out_yr  = (uint32_t)((r >> 40) & 0xFFFFULL);
        if (out_mo)  *out_mo  = (uint32_t)((r >> 32) & 0xFFULL);
        if (out_dy)  *out_dy  = (uint32_t)((r >> 24) & 0xFFULL);
        if (out_hr)  *out_hr  = (uint32_t)((r >> 16) & 0xFFULL);
        if (out_mi)  *out_mi  = (uint32_t)((r >> 8)  & 0xFFULL);
        if (out_sc)  *out_sc  = (uint32_t)(r & 0xFFULL);
        g_clock_src_last = 1u;
        return 1;
    }
    if (g_nitz_valid && (g_nitz_word >> 63)) {
        uint64_t nw = g_nitz_word;
        uint32_t yr = 2000u + (uint32_t)((nw >> 56) & 0x7FULL);
        uint32_t mo = (uint32_t)((nw >> 52) & 0x0FULL);
        uint32_t dy = (uint32_t)((nw >> 47) & 0x1FULL);
        uint32_t hr = (uint32_t)((nw >> 42) & 0x1FULL);
        uint32_t mi = (uint32_t)((nw >> 36) & 0x3FULL);
        uint32_t sc = (uint32_t)((nw >> 30) & 0x3FULL);
        int32_t tz_qtr = (int32_t)(int8_t)((nw >> 22) & 0xFFULL);
        int64_t delta = (int64_t)tz_qtr * 900LL;
        if (now >= g_nitz_cntpct) delta += (int64_t)((now - g_nitz_cntpct) / frq);
        silo_time_add_secs(&yr, &mo, &dy, &hr, &mi, &sc, delta);
        if (out_src) *out_src = 2u;
        if (out_yr)  *out_yr  = yr;
        if (out_mo)  *out_mo  = mo;
        if (out_dy)  *out_dy  = dy;
        if (out_hr)  *out_hr  = hr;
        if (out_mi)  *out_mi  = mi;
        if (out_sc)  *out_sc  = sc;
        g_clock_src_last = 2u;
        return 1;
    }
    g_clock_src_last = 0u;
    if (out_src) *out_src = 0u;
    if (out_yr)  *out_yr  = 0u;
    if (out_mo)  *out_mo  = 0u;
    if (out_dy)  *out_dy  = 0u;
    if (out_hr)  *out_hr  = 0u;
    if (out_mi)  *out_mi  = 0u;
    if (out_sc)  *out_sc  = 0u;
    return 0;
}

static void silo_time_get_packed(uint32_t * out_clk, uint32_t * out_date) {
    uint32_t src = 0u, yr = 0u, mo = 0u, dy = 0u, hr = 0u, mi = 0u, sc = 0u;
    int ok = silo_time_read_live(&src, &yr, &mo, &dy, &hr, &mi, &sc);
    if (out_clk)  *out_clk  = silo_vault_pack_clock(ok ? 1u : 0u, src, hr, mi);
    if (out_date) *out_date = ok ? silo_vault_pack_date(yr, mo, dy) : silo_vault_pack_date(0u, 0u, 0u);
}

static void silo_nitz_capture_buf(uint32_t rx_len) {
    uint64_t nw = silo_modem_parse_nitz_time(rx_len);
    if (nw >> 63) {
        uint64_t now = 0ULL;
        __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
        g_nitz_word   = nw;
        g_nitz_cntpct = now;
        g_nitz_valid  = 1u;
    }
}

static uint32_t silo_cfg3_stage_apn_rx(void) {
    uint32_t al = g_cfg_cell_apn_len;
    if (al == 0u || al > 32u) {
        const char * def = "h2g2";
        al = 4u;
        for (uint32_t i = 0u; i < al; i++) g_net_rx_buf[i] = (uint8_t)def[i];
        return al;
    }
    for (uint32_t i = 0u; i < al; i++) g_net_rx_buf[i] = (uint8_t)g_cfg_cell_apn[i];
    return al;
}

static uint64_t g_modem_toc_dma_off = 0x1000ULL;

/* Walk an ext4 directory (inode `dir_ino`), printing entries and checking every regular file's
 * first block for Samsung "TOC\0" (`silo_modem_toc_validate`). Returns non-zero `tv` if found! */
static ext4_ctx_t g_modem_ext4;
static uint32_t   g_modem_bin_ino     = 0u;
static uint32_t   g_modem_bin_dir_ino = 0u;
static uint32_t   g_modem_rfcfg_ino       = 0u;
static uint32_t   g_modem_rfcfg_size      = 0u;
static uint32_t   g_modem_rfcfg_raw_valid = 0u;
static uint32_t   g_modem_rfcfg_raw_size  = 0u;
static uint32_t   g_modem_hwcfg_ino       = 0u;
static ext4_ctx_t g_efs_ext4;
static uint32_t   g_efs_nv_norm_ino   = 0u;
static uint32_t   g_efs_nv_norm_size  = 0u;
static uint32_t   g_efs_nv_prot_ino   = 0u;
static uint32_t   g_efs_nv_prot_size  = 0u;
static ext4_ctx_t g_udata_ext4;
static uint32_t   g_udata_replay_ino  = 0u;
static uint32_t   g_udata_replay_size = 0u;
static ext4_ctx_t g_persist_ext4;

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
                    g_modem_bin_dir_ino = dir_ino;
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

static int ext4_name_eq(const char * a, uint32_t alen, const char * b, uint32_t blen);
static uint32_t ext4_dir_find_name(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t dir_ino,
                                   const char * target_name, uint32_t target_len);
static void ext4_query_inode_meta(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t ino,
                                  uint32_t * fsz_out, uint32_t * depth_nent_out);

static int modem_ext4_mount_ro(uint32_t lun, uint64_t lba, uint64_t ufs_dma_phys,
                               const char * label, ext4_ctx_t * out_fs) {
    memset(out_fs, 0, sizeof(*out_fs));
    if (lba == 0ULL) return 0;
    if ((silo_ufs_read_block(ufs_dma_phys, lun, lba) >> 32) != 1ULL) return 0;
    uint32_t fs_id = silo_ufs_probe_fs_magic(0x1000ULL);
    con_puts("UFS "); con_puts(label); con_puts(" FS   : "); con_puts(fs_magic_name(fs_id));
    if (fs_id != 2u) { con_puts("\n"); return 0; }
    uint64_t sb = silo_ext4_parse_super(0x1000ULL);
    if (!(sb >> 63)) { con_puts(" (super err)\n"); return 0; }
    out_fs->valid       = 1u;
    out_fs->lun         = lun;
    out_fs->part_lba    = lba;
    out_fs->desc_sz     = (uint32_t)((sb >> 48) & 0x7FFFu);
    out_fs->ino_sz      = (uint32_t)((sb >> 32) & 0xFFFFu);
    out_fs->ino_per_grp = (uint32_t)(sb & 0xFFFFFFFFu);
    con_puts(" SUPER OK inoGrp="); con_putdec(out_fs->ino_per_grp); con_puts("\n");
    return 1;
}

static void modem_ext4_lookup_meta(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                   uint32_t dir_ino, const char * name, uint32_t nlen,
                                   const char * label, uint32_t * out_ino, uint32_t * out_sz) {
    if (!fs->valid || dir_ino == 0u) return;
    uint32_t ino = ext4_dir_find_name(fs, ufs_dma_phys, dir_ino, name, nlen);
    if (ino == 0u) return;
    uint32_t sz = 0u;
    ext4_query_inode_meta(fs, ufs_dma_phys, ino, &sz, NULL);
    *out_ino = ino;
    *out_sz  = sz;
    con_puts("  "); con_puts(label); con_puts(" ino="); con_putdec(ino);
    con_puts(" sz="); con_puthex((uint64_t)sz); con_puts("\n");
}

typedef struct {
    uint32_t expected_sz;
    uint32_t shown;
    uint32_t best_ino;
    uint32_t best_sz;
    uint32_t best_prio;
} rfcfg_scan_st_t;

typedef void (*ext4_dir_blk_cb_t)(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t blk, void * ctx);

static void ext4_for_each_dir_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                  uint32_t dir_ino, ext4_dir_blk_cb_t cb, void * ctx) {
    if (!fs->valid || dir_ino == 0u || !cb) return;
    uint32_t ino_off = 0u;
    if (!ext4_load_inode(fs, ufs_dma_phys, dir_ino, &ino_off)) return;
    uint64_t info  = silo_ext4_inode_info(0x1000ULL, ino_off);
    uint32_t depth = (uint32_t)((info >> 56) & 0x7Fu);
    uint32_t nent  = (uint32_t)((info >> 48) & 0xFFu);
    if (nent == 0u) return;
    if (nent > 4u) nent = 4u;
    uint64_t top_exts[4];
    for (uint32_t i = 0u; i < nent; i++) top_exts[i] = silo_ext4_inode_extent(0x1000ULL, ino_off, i);

    if (depth == 0u) {
        for (uint32_t i = 0u; i < nent; i++) {
            uint32_t elen = silo_ext4_extent_unpack_len(top_exts[i]);
            uint32_t pblk = silo_ext4_extent_unpack_pblock(top_exts[i]);
            if (elen > 256u) elen = 256u;
            for (uint32_t b = 0u; b < elen; b++) {
                cb(fs, ufs_dma_phys, (uint64_t)pblk + b, ctx);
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
                if (elen > 256u) elen = 256u;
                for (uint32_t b = 0u; b < elen; b++) {
                    cb(fs, ufs_dma_phys, (uint64_t)pblk + b, ctx);
                }
            }
        }
    }
}

typedef struct {
    const char * rfcfg_name; /* 47 chars: "RF_CFG_<40-hex>" */
    uint32_t     hwinfo;
    uint32_t     rfid;
} modem_hwcfg_match_t;

static modem_hwcfg_match_t modem_resolve_hwcfg(uint32_t plat, uint32_t prod, uint32_t sku, uint32_t rfsub) {
    modem_hwcfg_match_t m;
    if (plat == 6u && prod == 8u) {
        if (sku == 0u) {
            m.hwinfo     = 321u;
            m.rfid       = (rfsub == 1u) ? 225u : 223u;
            m.rfcfg_name = (rfsub == 1u)
                ? "RF_CFG_ea3a795ef09e64478197c078addb9ad0ce3bd680"
                : "RF_CFG_49d098cb5398eb12b7b5d140ce9c1c66efd59d24";
        } else {
            m.hwinfo     = 322u;
            m.rfid       = (rfsub == 1u) ? 226u : 224u;
            m.rfcfg_name = (rfsub == 1u)
                ? "RF_CFG_917bb7fcdbb951283b74a41aecc38749e3a52ab1"
                : "RF_CFG_917f608791d5d5fa3eb1b5fe1d72151501f75023";
        }
    } else { /* fallback: plat=6 prod=10 */
        if (sku == 0u) {
            m.hwinfo     = 273u;
            m.rfid       = 423u;
            m.rfcfg_name = "RF_CFG_3a248b1daec887bdee2b7c354d1d3bc319ce4bdc";
        } else {
            m.hwinfo     = 274u;
            m.rfid       = 424u;
            m.rfcfg_name = "RF_CFG_e5e51da1fc7d740f358f02168d7f1193ffb5bdd4";
        }
    }
    return m;
}

static void modem_scan_rfcfg_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                 uint64_t blk, void * ctx) {
    rfcfg_scan_st_t * st = (rfcfg_scan_st_t *)ctx;
    uint32_t hit_inos[32];
    uint32_t hit_nlens[32];
    char     hit_names[32][64];
    uint32_t hit_cnt = 0u;
    if (!ext4_read_blk(fs, ufs_dma_phys, blk)) return;
    uint32_t pos = 0u;
    while (pos + 8u <= 4096u && hit_cnt < 32u) {
        uint32_t fino = le32_read(&g_ufs_dma_buf[0x1000u + pos]);
        uint32_t rlen = (uint32_t)g_ufs_dma_buf[0x1000u + pos + 4u]
                      | ((uint32_t)g_ufs_dma_buf[0x1000u + pos + 5u] << 8);
        uint32_t nlen = g_ufs_dma_buf[0x1000u + pos + 6u];
        uint32_t ft   = g_ufs_dma_buf[0x1000u + pos + 7u];
        if (rlen < 8u || pos + rlen > 4096u) break;
        if (fino != 0u && nlen >= 6u && ft != 2u && pos + 8u + nlen <= 4096u) {
            const char * nm = (const char *)&g_ufs_dma_buf[0x1000u + pos + 8u];
            if (nm[0] == 'R' && nm[1] == 'F' && nm[2] == '_' && nm[3] == 'C' && nm[4] == 'F' && nm[5] == 'G') {
                uint32_t cp = (nlen < 63u) ? nlen : 63u;
                for (uint32_t c = 0u; c < cp; c++) hit_names[hit_cnt][c] = nm[c];
                hit_names[hit_cnt][cp] = '\0';
                hit_inos[hit_cnt]      = fino;
                hit_nlens[hit_cnt]     = nlen;
                hit_cnt++;
            }
        }
        pos += rlen;
    }
    for (uint32_t i = 0u; i < hit_cnt; i++) {
        uint32_t sz = 0u;
        ext4_query_inode_meta(fs, ufs_dma_phys, hit_inos[i], &sz, NULL);
        if (st->shown < 6u) {
            con_puts("  modem_a/"); con_puts(hit_names[i]);
            con_puts(" ino="); con_putdec(hit_inos[i]);
            con_puts(" sz="); con_puthex((uint64_t)sz); con_puts("\n");
            st->shown++;
        }
        if (sz == 0u) continue;
        uint32_t prio  = 1u;
        modem_hwcfg_match_t m = modem_resolve_hwcfg(
            g_hw.cdt_valid ? g_hw.cdt_platform : 6u,
            g_hw.cdt_valid ? g_hw.cdt_product  : 8u,
            g_hw.cdt_valid ? g_hw.cdt_rf_sku   : 0u,
            g_hw.cdt_valid ? g_hw.cdt_rf_sub   : 0u);
        if (hit_nlens[i] >= 47u &&
            ext4_name_eq(hit_names[i], 47u, m.rfcfg_name, 47u)) {
            prio = 5u;
        } else if (hit_nlens[i] == 14u &&
                   ext4_name_eq(hit_names[i], 14u, "RF_CFG_DEFAULT", 14u)) {
            prio = 3u;
        } else if (st->expected_sz != 0u && sz == st->expected_sz) {
            prio = 2u;
        }
        if (prio > st->best_prio) {
            st->best_ino  = hit_inos[i];
            st->best_sz   = sz;
            st->best_prio = prio;
        }
    }
}

static void modem_ext4_find_rf_cfg(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                                   uint32_t dir_ino, uint32_t expected_sz) {
    if (!fs->valid || dir_ino == 0u) return;
    rfcfg_scan_st_t st;
    memset(&st, 0, sizeof(st));
    st.expected_sz = expected_sz;
    ext4_for_each_dir_blk(fs, ufs_dma_phys, dir_ino, modem_scan_rfcfg_blk, &st);

    if (st.best_ino != 0u) {
        g_modem_rfcfg_ino  = st.best_ino;
        g_modem_rfcfg_size = st.best_sz;
        modem_hwcfg_match_t m = modem_resolve_hwcfg(
            g_hw.cdt_valid ? g_hw.cdt_platform : 6u,
            g_hw.cdt_valid ? g_hw.cdt_product  : 8u,
            g_hw.cdt_valid ? g_hw.cdt_rf_sku   : 0u,
            g_hw.cdt_valid ? g_hw.cdt_rf_sub   : 0u);
        const char * tag = (st.best_prio == 5u) ? "exact "
                         : (st.best_prio == 3u) ? "DEFAULT "
                         : "";
        con_puts_col(FB_GREEN, "UFS modem_a RF_CFG : ");
        con_puts(tag);
        con_puts("ino="); con_putdec(st.best_ino);
        con_puts(" sz="); con_puthex((uint64_t)st.best_sz);
        con_puts(" rfid="); con_putdec(m.rfid);
        con_puts(" hwinfo="); con_putdec(m.hwinfo); con_puts("\n");
    } else {
        con_puts_col(FB_AMBER, "UFS modem_a RF_CFG : NOT FOUND\n");
    }
}

static int cstr_contains_bytes(const char * hay, uint32_t hlen, const char * needle, uint32_t nlen) {
    if (nlen == 0u || hlen < nlen) return 0;
    for (uint32_t i = 0u; i + nlen <= hlen; i++) {
        uint32_t j = 0u;
        while (j < nlen && hay[i + j] == needle[j]) j++;
        if (j == nlen) return 1;
    }
    return 0;
}

typedef struct {
    const char * dir_label;
    uint32_t     shown;
    uint32_t     subdirs_shown;
    uint32_t     total_blks;
    uint32_t     total_entries;
    uint32_t     log_all;
    uint32_t     diag_blocks;
    uint32_t     best_ino;
    uint32_t     best_sz;
    uint32_t     best_prio;
} vendor_sit_scan_t;

static void copy_clean_name(char * dst, uint32_t cap, const char * src, uint32_t slen) {
    uint32_t cp = (slen < cap - 1u) ? slen : (cap - 1u);
    for (uint32_t c = 0u; c < cp; c++) {
        uint8_t ch = (uint8_t)src[c];
        dst[c] = (ch >= 32u && ch <= 126u) ? (char)ch : '?';
    }
    dst[cp] = '\0';
}

static void vendor_scan_sit_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t blk, void * ctx) {
    vendor_sit_scan_t * st = (vendor_sit_scan_t *)ctx;
    uint32_t hit_inos[24];
    uint32_t hit_nlens[24];
    uint32_t hit_ft[24];
    char     hit_names[24][64];
    uint32_t hit_cnt = 0u;
    uint32_t blk_valid = 0u;
    char     first_nm[24];
    char     last_nm[24];
    first_nm[0] = '\0';
    last_nm[0]  = '\0';
    st->total_blks++;
    if (!ext4_read_blk(fs, ufs_dma_phys, blk)) return;
    uint32_t pos = 0u;
    while (pos + 8u <= 4096u) {
        uint32_t fino = le32_read(&g_ufs_dma_buf[0x1000u + pos]);
        uint32_t rlen = (uint32_t)g_ufs_dma_buf[0x1000u + pos + 4u]
                      | ((uint32_t)g_ufs_dma_buf[0x1000u + pos + 5u] << 8);
        uint32_t nlen = g_ufs_dma_buf[0x1000u + pos + 6u];
        uint32_t ft   = g_ufs_dma_buf[0x1000u + pos + 7u];
        if (rlen < 8u || pos + rlen > 4096u) break;
        if (fino != 0u && nlen > 0u && pos + 8u + nlen <= 4096u) {
            st->total_entries++;
            blk_valid++;
            const char * nm = (const char *)&g_ufs_dma_buf[0x1000u + pos + 8u];
            if (first_nm[0] == '\0') copy_clean_name(first_nm, sizeof(first_nm), nm, nlen);
            copy_clean_name(last_nm, sizeof(last_nm), nm, nlen);
            int is_dot = ((nlen == 1u && nm[0] == '.') || (nlen == 2u && nm[0] == '.' && nm[1] == '.'));
            if (!is_dot && (ft == 2u || st->log_all) && st->subdirs_shown < 12u) {
                con_puts("  "); con_puts(st->dir_label); con_putc('/');
                for (uint32_t c = 0u; c < nlen && c < 63u; c++) con_putc(nm[c]);
                if (ft == 2u) con_putc('/');
                con_puts(" ino="); con_putdec(fino); con_puts("\n");
                st->subdirs_shown++;
            }
            if (!st->log_all && nlen >= 3u && ft != 2u && hit_cnt < 24u &&
                (cstr_contains_bytes(nm, nlen, "sit", 3u) ||
                 cstr_contains_bytes(nm, nlen, "rild", 4u) ||
                 cstr_contains_bytes(nm, nlen, "vendor.radio", 12u) ||
                 cstr_contains_bytes(nm, nlen, "protocol", 8u))) {
                uint32_t cp = (nlen < 63u) ? nlen : 63u;
                for (uint32_t c = 0u; c < cp; c++) hit_names[hit_cnt][c] = nm[c];
                hit_names[hit_cnt][cp] = '\0';
                hit_inos[hit_cnt]      = fino;
                hit_nlens[hit_cnt]     = cp;
                hit_ft[hit_cnt]        = ft;
                hit_cnt++;
            }
        }
        pos += rlen;
    }
    if (st->diag_blocks && st->total_blks <= 16u) {
        con_puts("  lib64 blk="); con_putdec(st->total_blks - 1u);
        con_puts(" cnt="); con_putdec(blk_valid);
        con_puts(" first="); con_puts(first_nm[0] ? first_nm : "(none)");
        con_puts(" last="); con_puts(last_nm[0] ? last_nm : "(none)");
        con_puts("\n");
    }
    for (uint32_t i = 0u; i < hit_cnt; i++) {
        uint32_t sz = 0u;
        ext4_query_inode_meta(fs, ufs_dma_phys, hit_inos[i], &sz, NULL);
        if (st->shown < 24u) {
            con_puts("  "); con_puts(st->dir_label); con_putc('/'); con_puts(hit_names[i]);
            con_puts(" ino="); con_putdec(hit_inos[i]);
            con_puts(" sz="); con_putdec(sz); con_puts("\n");
            st->shown++;
        }
        if (sz == 0u || hit_ft[i] == 7u) continue;
        uint32_t prio = 0u;
        uint32_t nl   = hit_nlens[i];
        int ends_so   = (nl >= 3u && ext4_name_eq(&hit_names[i][nl - 3u], 3u, ".so", 3u));
        if (nl == 35u && ext4_name_eq(hit_names[i], 35u, "vendor.radio.protocol.sit.stream.so", 35u)) {
            prio = 5u;
        } else if (nl == 33u && ext4_name_eq(hit_names[i], 33u, "vendor.radio.protocol.sit.base.so", 33u)) {
            prio = 4u;
        } else if (nl >= 25u && ext4_name_eq(hit_names[i], 25u, "vendor.radio.protocol.sit", 25u) && ends_so) {
            prio = 3u;
        } else if (nl == 19u && ext4_name_eq(hit_names[i], 19u, "libsit_oem_proto.so", 19u)) {
            prio = 2u;
        } else if (cstr_contains_bytes(hit_names[i], nl, "sit", 3u) && ends_so) {
            prio = 1u;
        }
        if (prio > st->best_prio || (prio != 0u && prio == st->best_prio && sz > st->best_sz)) {
            st->best_ino  = hit_inos[i];
            st->best_sz   = sz;
            st->best_prio = prio;
        }
    }
}

#define SIT_DIRQ_MAX 512u
static uint32_t g_sit_dirq_ino[SIT_DIRQ_MAX];
static uint8_t  g_sit_dirq_depth[SIT_DIRQ_MAX];
static char     g_sit_dirq_path[SIT_DIRQ_MAX][64];

typedef struct {
    const char * part_name;
    const char * cur_path;
    uint32_t     cur_depth;
    uint32_t     descend_all;
    uint32_t     is_lib_dir;
    uint32_t     q_tail;
    uint32_t     match_logs;
    uint32_t     root_len;
    char         root_dirs[256];
    uint32_t     found_stream_ino;
    uint32_t     found_stream_sz;
    uint32_t     found_base_ino;
    uint32_t     found_base_sz;
} sit_bfs_ctx_t;

static void sit_append_root_dir(sit_bfs_ctx_t * ctx, const char * nm, uint32_t nlen, uint32_t ft) {
    if (ctx->root_len + 3u >= sizeof(ctx->root_dirs)) return;
    if (ctx->root_len > 0u) ctx->root_dirs[ctx->root_len++] = ' ';
    uint32_t cp = (nlen < 24u) ? nlen : 24u;
    for (uint32_t c = 0u; c < cp && ctx->root_len + 3u < sizeof(ctx->root_dirs); c++) {
        uint8_t ch = (uint8_t)nm[c];
        ctx->root_dirs[ctx->root_len++] = (ch >= 32u && ch <= 126u) ? (char)ch : '?';
    }
    if (ft == 2u) ctx->root_dirs[ctx->root_len++] = '/';
    else if (ft == 7u) ctx->root_dirs[ctx->root_len++] = '@';
    ctx->root_dirs[ctx->root_len] = '\0';
}

static void sit_join_path(char * dst, const char * base, const char * nm, uint32_t nlen) {
    uint32_t p = 0u;
    if (base && base[0] != '\0') {
        while (base[p] != '\0' && p + 2u < 64u) { dst[p] = base[p]; p++; }
        if (p + 2u < 64u) dst[p++] = '/';
    }
    for (uint32_t c = 0u; c < nlen && p + 1u < 64u; c++) {
        uint8_t ch = (uint8_t)nm[c];
        dst[p++] = (ch >= 32u && ch <= 126u) ? (char)ch : '?';
    }
    dst[p] = '\0';
}

static int sit_is_lib_dirname(const char * path) {
    if (!path || path[0] == '\0') return 0;
    const char * base = path;
    for (const char * p = path; *p != '\0'; p++) {
        if (*p == '/') base = p + 1;
    }
    uint32_t blen = 0u;
    while (base[blen] != '\0') blen++;
    return ext4_name_eq(base, blen, "lib", 3u) || ext4_name_eq(base, blen, "lib64", 5u);
}

static int sit_should_descend(const char * nm, uint32_t nlen, uint32_t descend_all, uint32_t is_lib_dir) {
    static const char * const skip_dirs[10] = {
        "app", "priv-app", "fonts", "media", "framework",
        "firmware", "etc", "usr", "overlay", "res"
    };
    for (uint32_t i = 0u; i < 10u; i++) {
        uint32_t sl = 0u;
        while (skip_dirs[i][sl] != '\0') sl++;
        if (ext4_name_eq(nm, nlen, skip_dirs[i], sl)) return 0;
    }
    if (descend_all || is_lib_dir) return 1;
    static const char * const keep_dirs[12] = {
        "system", "system_ext", "product", "vendor", "odm", "lib",
        "lib64", "apex", "bin", "hw", "egl", "bootstrap"
    };
    for (uint32_t i = 0u; i < 12u; i++) {
        uint32_t kl = 0u;
        while (keep_dirs[i][kl] != '\0') kl++;
        if (ext4_name_eq(nm, nlen, keep_dirs[i], kl)) return 1;
    }
    if (cstr_contains_bytes(nm, nlen, "vndk", 4u) ||
        cstr_contains_bytes(nm, nlen, "rild", 4u) ||
        cstr_contains_bytes(nm, nlen, "radio", 5u) ||
        cstr_contains_bytes(nm, nlen, "sit", 3u) ||
        cstr_contains_bytes(nm, nlen, "modem", 5u) ||
        cstr_contains_bytes(nm, nlen, "telephony", 9u)) {
        return 1;
    }
    return 0;
}

static void sit_bfs_scan_blk(const ext4_ctx_t * fs, uint64_t ufs_dma_phys, uint64_t blk, void * vctx) {
    sit_bfs_ctx_t * ctx = (sit_bfs_ctx_t *)vctx;
    uint32_t hit_inos[16];
    uint32_t hit_ft[16];
    uint32_t hit_kind[16];
    char     hit_names[16][64];
    uint32_t hit_cnt = 0u;
    if (!ext4_read_blk(fs, ufs_dma_phys, blk)) return;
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
            int is_dot = ((nlen == 1u && nm[0] == '.') || (nlen == 2u && nm[0] == '.' && nm[1] == '.'));
            if (!is_dot) {
                if (ctx->cur_depth == 0u && (ft == 2u || ft == 7u)) {
                    sit_append_root_dir(ctx, nm, nlen, ft);
                }
                if (ft == 2u) {
                    if (ctx->cur_depth < 4u && ctx->q_tail < SIT_DIRQ_MAX &&
                        sit_should_descend(nm, nlen, ctx->descend_all, ctx->is_lib_dir)) {
                        g_sit_dirq_ino[ctx->q_tail]   = fino;
                        g_sit_dirq_depth[ctx->q_tail] = (uint8_t)(ctx->cur_depth + 1u);
                        sit_join_path(g_sit_dirq_path[ctx->q_tail], ctx->cur_path, nm, nlen);
                        ctx->q_tail++;
                    }
                } else {
                    uint32_t kind = 0u;
                    if (nlen == 35u && ext4_name_eq(nm, 35u, "vendor.radio.protocol.sit.stream.so", 35u)) {
                        kind = 1u;
                    } else if (nlen == 33u && ext4_name_eq(nm, 33u, "vendor.radio.protocol.sit.base.so", 33u)) {
                        kind = 2u;
                    } else if (cstr_contains_bytes(nm, nlen, "vendor.radio", 12u) ||
                               cstr_contains_bytes(nm, nlen, "sit.stream", 10u) ||
                               cstr_contains_bytes(nm, nlen, "sit.base", 8u)) {
                        kind = 3u;
                    }
                    if (kind != 0u && hit_cnt < 16u) {
                        copy_clean_name(hit_names[hit_cnt], sizeof(hit_names[0]), nm, nlen);
                        hit_inos[hit_cnt]  = fino;
                        hit_ft[hit_cnt]    = ft;
                        hit_kind[hit_cnt]  = kind;
                        hit_cnt++;
                    }
                }
            }
        }
        pos += rlen;
    }
    for (uint32_t i = 0u; i < hit_cnt; i++) {
        uint32_t sz = 0u;
        ext4_query_inode_meta(fs, ufs_dma_phys, hit_inos[i], &sz, NULL);
        if (ctx->match_logs < 16u) {
            con_puts("  BFS hit : "); con_puts(ctx->part_name);
            con_putc('/');
            if (ctx->cur_path[0] != '\0') { con_puts(ctx->cur_path); con_putc('/'); }
            con_puts(hit_names[i]);
            con_puts(" ino="); con_putdec(hit_inos[i]);
            con_puts(" sz="); con_putdec(sz);
            con_puts(" ft="); con_putdec(hit_ft[i]);
            con_puts("\n");
            ctx->match_logs++;
        }
        if (hit_ft[i] != 7u && sz > 0u) {
            if (hit_kind[i] == 1u && ctx->found_stream_ino == 0u) {
                ctx->found_stream_ino = hit_inos[i];
                ctx->found_stream_sz  = sz;
            } else if (hit_kind[i] == 2u && ctx->found_base_ino == 0u) {
                ctx->found_base_ino = hit_inos[i];
                ctx->found_base_sz  = sz;
            }
        }
    }
}

static void sit_bfs_search_fs(const ext4_ctx_t * fs, uint64_t ufs_dma_phys,
                              const char * part_name, uint32_t descend_all, int is_vendor_a) {
    if (!fs || !fs->valid) return;
    static sit_bfs_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.part_name   = part_name;
    ctx.descend_all = descend_all;

    g_sit_dirq_ino[0]     = 2u;
    g_sit_dirq_depth[0]   = 0u;
    g_sit_dirq_path[0][0] = '\0';
    ctx.q_tail            = 1u;

    uint32_t q_head = 0u;
    while (q_head < ctx.q_tail) {
        ctx.cur_path   = g_sit_dirq_path[q_head];
        ctx.cur_depth  = (uint32_t)g_sit_dirq_depth[q_head];
        ctx.is_lib_dir = sit_is_lib_dirname(ctx.cur_path) ? 1u : 0u;
        ext4_for_each_dir_blk(fs, ufs_dma_phys, g_sit_dirq_ino[q_head], sit_bfs_scan_blk, &ctx);
        if (q_head == 0u) {
            con_puts("UFS "); con_puts(part_name); con_puts(" /dirs : ");
            con_puts(ctx.root_dirs[0] ? ctx.root_dirs : "(none)");
            con_puts("\n");
        }
        q_head++;
    }
    con_puts("UFS BFS "); con_puts(part_name);
    con_puts(" : dirs="); con_putdec(q_head);
    con_puts(" stream="); con_putdec(ctx.found_stream_ino);
    con_puts("/"); con_putdec(ctx.found_stream_sz);
    con_puts(" base="); con_putdec(ctx.found_base_ino);
    con_puts("/"); con_putdec(ctx.found_base_sz);
    con_puts("\n");

    if (ctx.found_stream_ino != 0u && g_vendor_sit_prio < 5u) {
        if (is_vendor_a) {
            g_vendor_sit_fs = &g_vendor_ext4;
        } else {
            g_sit_extra_ext4 = *fs;
            g_vendor_sit_fs  = &g_sit_extra_ext4;
        }
        g_vendor_sit_ino  = ctx.found_stream_ino;
        g_vendor_sit_size = ctx.found_stream_sz;
        g_vendor_sit_prio = 5u;
        con_puts_col(FB_GREEN, "UFS SIT stream     : "); con_puts(part_name);
        con_puts(" ino="); con_putdec(g_vendor_sit_ino);
        con_puts(" sz="); con_putdec(g_vendor_sit_size); con_puts("\n");
    }
    if (ctx.found_base_ino != 0u && g_vendor_sitbase_ino == 0u) {
        if (is_vendor_a) {
            g_vendor_sitbase_fs = &g_vendor_ext4;
        } else {
            g_sitbase_extra_ext4 = *fs;
            g_vendor_sitbase_fs  = &g_sitbase_extra_ext4;
        }
        g_vendor_sitbase_ino  = ctx.found_base_ino;
        g_vendor_sitbase_size = ctx.found_base_sz;
        con_puts_col(FB_GREEN, "UFS SIT base       : "); con_puts(part_name);
        con_puts(" ino="); con_putdec(g_vendor_sitbase_ino);
        con_puts(" sz="); con_putdec(g_vendor_sitbase_size); con_puts("\n");
    }
}

static void vendor_direct_sit_check(uint64_t ufs_dma_phys, uint32_t dir_ino, const char * fname,
                                    uint32_t flen, uint32_t prio, vendor_sit_scan_t * st) {
    if (!dir_ino || st->best_prio >= prio) return;
    uint32_t ino = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, dir_ino, fname, flen);
    if (ino == 0u) return;
    uint32_t sz = 0u;
    ext4_query_inode_meta(&g_vendor_ext4, ufs_dma_phys, ino, &sz, NULL);
    if (sz > 0u) {
        st->best_ino  = ino;
        st->best_sz   = sz;
        st->best_prio = prio;
    }
}

static void probe_vendor_sit_lib(uint64_t ufs_dma_phys) {
    static uint32_t s_sit_probed = 0u;
    if (!g_vendor_ext4.valid || g_vendor_sit_ino != 0u || s_sit_probed) return;
    s_sit_probed = 1u;
    uint32_t lib64_dir = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, 2u, 16u);
    if (!lib64_dir) lib64_dir = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, 2u, "lib64", 5u);
    if (!lib64_dir) {
        con_puts_col(FB_AMBER, "UFS vendor_a sit   : /lib64 NOT FOUND\n");
        sit_bfs_search_fs(&g_vendor_ext4, ufs_dma_phys, "vendor_a", 1u, 1);
        return;
    }
    uint32_t l64_fsz = 0u, l64_dn = 0u;
    ext4_query_inode_meta(&g_vendor_ext4, ufs_dma_phys, lib64_dir, &l64_fsz, &l64_dn);
    {
        uint32_t l64_ioff = 0u;
        if (ext4_load_inode(&g_vendor_ext4, ufs_dma_phys, lib64_dir, &l64_ioff)) {
            uint64_t info = silo_ext4_inode_info(0x1000ULL, l64_ioff);
            uint32_t d = (uint32_t)((info >> 56) & 0x7Fu);
            uint32_t n = (uint32_t)((info >> 48) & 0xFFu);
            if (n > 4u) n = 4u;
            con_puts("UFS vendor_a lib64e: d="); con_putdec(d);
            con_puts(" n="); con_putdec(n); con_puts(" exts=");
            for (uint32_t i = 0u; i < n; i++) {
                uint64_t ex = silo_ext4_inode_extent(0x1000ULL, l64_ioff, i);
                if (i > 0u) con_puts(" ");
                con_putdec(i); con_puts(":(");
                con_putdec(silo_ext4_extent_unpack_lblock(ex)); con_puts(",");
                con_putdec(silo_ext4_extent_unpack_len(ex)); con_puts(",");
                con_putdec(silo_ext4_extent_unpack_pblock(ex)); con_puts(")");
            }
            con_puts("\n");
        }
    }

    vendor_sit_scan_t st;
    memset(&st, 0, sizeof(st));
    st.dir_label   = "vendor_a/lib64";
    st.diag_blocks = 1u;
    ext4_for_each_dir_blk(&g_vendor_ext4, ufs_dma_phys, lib64_dir, vendor_scan_sit_blk, &st);
    vendor_direct_sit_check(ufs_dma_phys, lib64_dir, "vendor.radio.protocol.sit.stream.so", 35u, 5u, &st);
    vendor_direct_sit_check(ufs_dma_phys, lib64_dir, "vendor.radio.protocol.sit.base.so", 33u, 4u, &st);
    con_puts("UFS vendor_a lib64 : fsz="); con_putdec(l64_fsz);
    con_puts(" d="); con_putdec(l64_dn >> 16);
    con_puts(" n="); con_putdec(l64_dn & 0xFFFFu);
    con_puts(" blks="); con_putdec(st.total_blks);
    con_puts(" ents="); con_putdec(st.total_entries);
    con_puts(" sitIno="); con_putdec(st.best_ino);
    con_puts(" sitSz="); con_putdec(st.best_sz); con_puts("\n");

    st.diag_blocks = 0u;
    if (st.best_prio < 5u) {
        uint32_t hw_dir = ext4_dir_lookup_tag(&g_vendor_ext4, ufs_dma_phys, lib64_dir, 24u);
        if (!hw_dir) hw_dir = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, lib64_dir, "hw", 2u);
        if (hw_dir) {
            st.dir_label = "vendor_a/lib64/hw";
            st.subdirs_shown = 0u;
            ext4_for_each_dir_blk(&g_vendor_ext4, ufs_dma_phys, hw_dir, vendor_scan_sit_blk, &st);
        }
        uint32_t odm_dir = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, 2u, "odm", 3u);
        uint32_t odm_l64 = odm_dir ? ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, odm_dir, "lib64", 5u) : 0u;
        if (odm_l64) {
            st.dir_label = "vendor_a/odm/lib64";
            st.subdirs_shown = 0u;
            ext4_for_each_dir_blk(&g_vendor_ext4, ufs_dma_phys, odm_l64, vendor_scan_sit_blk, &st);
        }
        uint32_t apex_dir = ext4_dir_find_name(&g_vendor_ext4, ufs_dma_phys, 2u, "apex", 4u);
        if (apex_dir) {
            vendor_sit_scan_t ax;
            memset(&ax, 0, sizeof(ax));
            ax.dir_label = "vendor_a/apex";
            ax.log_all   = 1u;
            ext4_for_each_dir_blk(&g_vendor_ext4, ufs_dma_phys, apex_dir, vendor_scan_sit_blk, &ax);
        }
    }
    if (st.best_ino != 0u) {
        g_vendor_sit_fs   = &g_vendor_ext4;
        g_vendor_sit_ino  = st.best_ino;
        g_vendor_sit_size = st.best_sz;
        g_vendor_sit_prio = st.best_prio;
        con_puts_col(FB_GREEN, "UFS vendor_a sit   : ino="); con_putdec(g_vendor_sit_ino);
        con_puts(" sz="); con_putdec(g_vendor_sit_size); con_puts("\n");
    } else {
        con_puts_col(FB_AMBER, "UFS vendor_a sit   : NOT FOUND in /lib64\n");
    }
    sit_bfs_search_fs(&g_vendor_ext4, ufs_dma_phys, "vendor_a", 1u, 1);
}

/* 100% Read-Only Linux 6.1 F2FS Reader (single 4 KiB UFS PRDT reads; zero raw payload logging) */
typedef struct {
    uint32_t valid;
    uint32_t lun;
    uint64_t part_lba;
    uint32_t blks_per_seg;
    uint32_t cp_blkaddr;
    uint32_t nat_blkaddr;
    uint32_t root_ino;
    uint32_t cp_payload;
    uint32_t feature;
    uint64_t total_blocks;
    uint64_t cp_ver;
    uint32_t cp_base_blk;
    uint32_t cp_flags;
    uint32_t cp_start_sum;
    uint32_t cp_total_blks;
    uint32_t next_free_nid;
    uint32_t valid_ino_cnt;
    uint32_t sit_bm_sz;
    uint32_t nat_bm_sz;
    uint32_t nat_bm_off;
    uint8_t  nat_bm[4096];
    uint32_t nj_cnt;
    uint32_t nj_nid[38];
    uint32_t nj_ino[38];
    uint32_t nj_blk[38];
} f2fs_ro_ctx_t;

typedef struct {
    uint32_t valid;
    uint32_t ino;
    uint32_t blkaddr;
    uint32_t flags;
    uint32_t addr_off;
    uint32_t xattr_u32;
    uint64_t size;
    uint64_t blocks;
    uint8_t  inline_flags;
} f2fs_ro_file_t;

typedef struct {
    const char     * name;
    uint32_t         nlen;
    f2fs_ro_file_t * out;
    uint32_t         ino;
    uint32_t         in_root;
} f2fs_ro_target_t;

typedef struct {
    uint32_t              nat_valid;
    const f2fs_ro_ctx_t * nat_fs;
    uint32_t              nat_blk_nr;
    uint32_t              file_valid;
    const f2fs_ro_ctx_t * fs;
    uint32_t              ino;
    uint32_t              dnid;
    uint32_t              inid;
    uint32_t              data_fblk;
    uint8_t               nat_blk[4096];
    uint8_t               inode_blk[4096];
    uint8_t               dnode_blk[4096];
    uint8_t               ind_blk[4096];
    uint8_t               data_blk[4096];
} f2fs_ro_cache_t;

static f2fs_ro_ctx_t   g_efs_f2fs;
static f2fs_ro_ctx_t   g_udata_f2fs;
static f2fs_ro_ctx_t   g_persist_f2fs;
static f2fs_ro_file_t  g_f2fs_nv_norm;
static f2fs_ro_file_t  g_f2fs_nv_prot;
static f2fs_ro_file_t  g_f2fs_replay;
static f2fs_ro_file_t  g_f2fs_cpsha;
static f2fs_ro_cache_t g_f2fs_cache;
static uint8_t         g_f2fs_tmp_blk[4096];

static uint16_t f2fs_le16(const uint8_t * p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint64_t f2fs_le64(const uint8_t * p) {
    return (uint64_t)le32_read(p) | ((uint64_t)le32_read(p + 4u) << 32);
}

static int f2fs_ro_read_blk(const f2fs_ro_ctx_t * fs, uint64_t ufs_dma_phys,
                            uint64_t blk, uint8_t * out_buf) {
    if (!fs || fs->part_lba == 0ULL) return 0;
    if ((silo_ufs_read_block(ufs_dma_phys, fs->lun, fs->part_lba + blk) >> 32) != 1ULL) return 0;
    if (out_buf) {
        memcpy(out_buf, &g_ufs_dma_buf[0x1000u], 4096u);
    }
    return 1;
}

static int f2fs_ro_nat_bm_bit(const f2fs_ro_ctx_t * fs, uint64_t ufs_dma_phys, uint32_t block_off) {
    uint32_t byte_idx = block_off >> 3;
    if (byte_idx >= fs->nat_bm_sz) return 0;
    uint8_t byte_val = 0u;
    if (byte_idx < (uint32_t)sizeof(fs->nat_bm)) {
        byte_val = fs->nat_bm[byte_idx];
    } else {
        uint32_t abs_off = fs->nat_bm_off + byte_idx;
        if (!f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)fs->cp_base_blk + (abs_off >> 12), NULL)) {
            return 0;
        }
        byte_val = g_ufs_dma_buf[0x1000u + (abs_off & 0xFFFu)];
    }
    /* Linux F2FS f2fs_test_bit is MSB-first per byte */
    return (byte_val & (uint8_t)(1u << (7u - (block_off & 7u)))) != 0u;
}

static int f2fs_ro_lookup_nat(const f2fs_ro_ctx_t * fs, uint64_t ufs_dma_phys,
                              uint32_t nid, uint32_t * out_ino, uint32_t * out_blk) {
    if (!fs || !fs->valid || nid == 0u) return 0;
    for (uint32_t i = 0u; i < fs->nj_cnt; i++) {
        if (fs->nj_nid[i] == nid) {
            if (out_ino) *out_ino = fs->nj_ino[i];
            if (out_blk) *out_blk = fs->nj_blk[i];
            return (fs->nj_blk[i] != 0u);
        }
    }
    uint32_t blk_nr = nid / 455u;
    uint32_t idx    = nid % 455u;
    if (!g_f2fs_cache.nat_valid || g_f2fs_cache.nat_fs != fs || g_f2fs_cache.nat_blk_nr != blk_nr) {
        uint32_t pblk = fs->nat_blkaddr + (blk_nr << 1) - (blk_nr & (fs->blks_per_seg - 1u));
        if (f2fs_ro_nat_bm_bit(fs, ufs_dma_phys, blk_nr)) pblk += fs->blks_per_seg;
        if (!f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)pblk, g_f2fs_cache.nat_blk)) return 0;
        g_f2fs_cache.nat_valid  = 1u;
        g_f2fs_cache.nat_fs     = fs;
        g_f2fs_cache.nat_blk_nr = blk_nr;
    }
    const uint8_t * ent = &g_f2fs_cache.nat_blk[idx * 9u];
    uint32_t ino = le32_read(ent + 1u);
    uint32_t blk = le32_read(ent + 5u);
    if (out_ino) *out_ino = ino;
    if (out_blk) *out_blk = blk;
    return (blk != 0u);
}

static void f2fs_ro_parse_nj(f2fs_ro_ctx_t * ctx, const uint8_t * jhdr) {
    uint32_t n = (uint32_t)f2fs_le16(jhdr);
    if (n > 38u) n = 38u;
    for (uint32_t i = 0u; i < n; i++) {
        const uint8_t * e = &jhdr[2u + i * 13u];
        ctx->nj_nid[i] = le32_read(e + 0u);
        ctx->nj_ino[i] = le32_read(e + 5u);
        ctx->nj_blk[i] = le32_read(e + 9u);
    }
    ctx->nj_cnt = n;
}

static int f2fs_ro_mount(uint32_t lun, uint64_t lba, uint64_t ufs_dma_phys,
                         const char * label, f2fs_ro_ctx_t * ctx) {
    memset(ctx, 0, sizeof(*ctx));
    if (lba == 0ULL) return 0;
    ctx->lun      = lun;
    ctx->part_lba = lba;

    const uint8_t * sb = NULL;
    for (uint64_t sblk = 0ULL; sblk < 2ULL; sblk++) {
        if (!f2fs_ro_read_blk(ctx, ufs_dma_phys, sblk, g_f2fs_tmp_blk)) continue;
        if (le32_read(&g_f2fs_tmp_blk[0x400u]) == 0xF2F52010u) {
            sb = &g_f2fs_tmp_blk[0x400u];
            break;
        }
    }
    if (!sb) return 0;

    uint32_t log_blksz = le32_read(sb + 0x10u);
    uint32_t log_bseg  = le32_read(sb + 0x14u);
    if (log_blksz != 12u || log_bseg > 16u) return 0;
    ctx->blks_per_seg = 1u << log_bseg;
    ctx->total_blocks = f2fs_le64(sb + 0x28u);
    ctx->cp_blkaddr   = le32_read(sb + 0x4Cu);
    ctx->nat_blkaddr  = le32_read(sb + 0x54u);
    ctx->root_ino     = le32_read(sb + 0x60u);
    ctx->cp_payload   = le32_read(sb + 0x680u);
    ctx->feature      = le32_read(sb + 0x884u);

    uint32_t best_base = 0u;
    uint64_t best_ver  = 0ULL;
    uint32_t have_pack = 0u;
    for (uint32_t p = 0u; p < 2u; p++) {
        uint32_t pbase = ctx->cp_blkaddr + p * ctx->blks_per_seg;
        if (!f2fs_ro_read_blk(ctx, ufs_dma_phys, (uint64_t)pbase, g_f2fs_tmp_blk)) continue;
        uint64_t ver1  = f2fs_le64(g_f2fs_tmp_blk + 0x00u);
        uint32_t total = le32_read(g_f2fs_tmp_blk + 0x88u);
        if (total < 2u || total > ctx->blks_per_seg) continue;
        if (!f2fs_ro_read_blk(ctx, ufs_dma_phys, (uint64_t)(pbase + total - 1u), g_f2fs_tmp_blk)) continue;
        uint64_t ver2  = f2fs_le64(g_f2fs_tmp_blk + 0x00u);
        if (ver1 != ver2) continue;
        if (!have_pack || ver1 > best_ver) {
            have_pack = 1u;
            best_ver  = ver1;
            best_base = pbase;
        }
    }
    if (!have_pack) return 0;

    if (!f2fs_ro_read_blk(ctx, ufs_dma_phys, (uint64_t)best_base, g_f2fs_tmp_blk)) return 0;
    ctx->cp_ver        = best_ver;
    ctx->cp_base_blk   = best_base;
    ctx->cp_flags      = le32_read(g_f2fs_tmp_blk + 0x84u);
    ctx->cp_total_blks = le32_read(g_f2fs_tmp_blk + 0x88u);
    ctx->cp_start_sum  = le32_read(g_f2fs_tmp_blk + 0x8Cu);
    ctx->valid_ino_cnt = le32_read(g_f2fs_tmp_blk + 0x94u);
    ctx->next_free_nid = le32_read(g_f2fs_tmp_blk + 0x98u);
    ctx->sit_bm_sz     = le32_read(g_f2fs_tmp_blk + 0x9Cu);
    ctx->nat_bm_sz     = le32_read(g_f2fs_tmp_blk + 0xA0u);
    ctx->nat_bm_off    = (ctx->cp_flags & 0x400u)
                             ? 0x0C4u
                             : ((ctx->cp_payload > 0u) ? 0x0C0u : (0x0C0u + ctx->sit_bm_sz));
    uint32_t cur_data0 = le32_read(g_f2fs_tmp_blk + 0x54u);

    uint32_t copy_len = ctx->nat_bm_sz;
    if (copy_len > (uint32_t)sizeof(ctx->nat_bm)) copy_len = (uint32_t)sizeof(ctx->nat_bm);
    uint32_t copied = 0u;
    while (copied < copy_len) {
        uint32_t abs_off = ctx->nat_bm_off + copied;
        uint32_t blk_rel = abs_off >> 12;
        uint32_t in_blk  = abs_off & 0xFFFu;
        uint32_t take    = 4096u - in_blk;
        if (take > copy_len - copied) take = copy_len - copied;
        if (!f2fs_ro_read_blk(ctx, ufs_dma_phys, (uint64_t)(best_base + blk_rel), g_f2fs_tmp_blk)) break;
        memcpy(&ctx->nat_bm[copied], &g_f2fs_tmp_blk[in_blk], take);
        copied += take;
    }

    if (ctx->cp_flags & 0x04u) { /* CP_COMPACT_SUM_FLAG */
        if (ctx->cp_start_sum < ctx->cp_total_blks &&
            f2fs_ro_read_blk(ctx, ufs_dma_phys, (uint64_t)(best_base + ctx->cp_start_sum), g_f2fs_tmp_blk)) {
            f2fs_ro_parse_nj(ctx, &g_f2fs_tmp_blk[0]);
        }
    } else if (cur_data0 != 0xFFFFFFFFu) {
        uint32_t base_sum = (ctx->cp_flags & 0x21u) ? 6u : 3u;
        if (ctx->cp_total_blks >= base_sum + 2u) {
            uint32_t sblk = best_base + ctx->cp_total_blks - (base_sum + 1u);
            if (f2fs_ro_read_blk(ctx, ufs_dma_phys, (uint64_t)sblk, g_f2fs_tmp_blk) &&
                g_f2fs_tmp_blk[0xFFBu] == 0u /* SUM_TYPE_DATA */) {
                f2fs_ro_parse_nj(ctx, &g_f2fs_tmp_blk[0xE00u]);
            }
        }
    }

    ctx->valid = 1u;
    con_puts("UFS "); con_puts(label); con_puts(" F2FS : cpVer=");
    con_puthex(ctx->cp_ver);
    con_puts(" flags="); con_puthex((uint64_t)ctx->cp_flags);
    con_puts(" root="); con_putdec(ctx->root_ino);
    con_puts(" freeNid="); con_putdec(ctx->next_free_nid);
    con_puts(" feat="); con_puthex((uint64_t)ctx->feature);
    con_puts("\n");
    return 1;
}

static uint32_t f2fs_inode_addr_off(const f2fs_ro_ctx_t * fs, const uint8_t * node,
                                    uint32_t * out_xattr_u32, uint32_t * out_addrs) {
    uint8_t  inl       = node[0x03u];
    uint32_t extra_b   = (inl & 0x20u) ? (uint32_t)f2fs_le16(node + 0x168u) : 0u;
    if (extra_b > 512u || (extra_b & 3u) != 0u) extra_b = 0u;
    uint32_t xattr_u32 = 0u;
    if (inl & 0x01u) { /* F2FS_INLINE_XATTR */
        if ((inl & 0x20u) && (fs->feature & 0x40u)) {
            xattr_u32 = (uint32_t)f2fs_le16(node + 0x16Au);
        } else {
            xattr_u32 = 50u;
        }
    }
    uint32_t used_u32 = (extra_b >> 2) + xattr_u32;
    uint32_t addrs    = (used_u32 < 923u) ? (923u - used_u32) : 0u;
    if (out_xattr_u32) *out_xattr_u32 = xattr_u32;
    if (out_addrs)     *out_addrs     = addrs;
    return 0x168u + extra_b;
}

static void f2fs_ro_fill_file(const f2fs_ro_ctx_t * fs, const uint8_t * node,
                              uint32_t ino, uint32_t blk, f2fs_ro_file_t * out_f) {
    out_f->valid        = 1u;
    out_f->ino          = ino;
    out_f->blkaddr      = blk;
    out_f->size         = f2fs_le64(node + 0x10u);
    out_f->blocks       = f2fs_le64(node + 0x18u);
    out_f->flags        = le32_read(node + 0x50u);
    out_f->inline_flags = node[0x03u];
    out_f->addr_off     = f2fs_inode_addr_off(fs, node, &out_f->xattr_u32, NULL);
}

static void f2fs_ro_scan_dentries(const uint8_t * base, uint32_t nr, uint32_t bm_bytes,
                                  uint32_t de_rel, uint32_t fn_rel,
                                  f2fs_ro_target_t * t, uint32_t nt,
                                  uint32_t * log_left) {
    uint32_t bit = 0u;
    while (bit < nr) {
        if ((bit >> 3) >= bm_bytes || ((base[bit >> 3] >> (bit & 7u)) & 1u) == 0u) {
            bit++;
            continue;
        }
        const uint8_t * de = base + de_rel + bit * 11u;
        uint32_t dino = le32_read(de + 4u);
        uint32_t dlen = (uint32_t)f2fs_le16(de + 8u);
        if (dlen == 0u) { bit++; continue; }
        uint32_t slots = (dlen + 7u) / 8u;
        if (bit + slots > nr) break;
        const char * fn = (const char *)(base + fn_rel + bit * 8u);
        if (log_left && *log_left > 0u && dino != 0u) {
            con_puts("    f2fs_root: ");
            for (uint32_t c = 0u; c < dlen && c < 48u; c++) {
                uint8_t ch = (uint8_t)fn[c];
                con_putc((ch >= 32u && ch <= 126u) ? (char)ch : '?');
            }
            con_puts(" ino="); con_putdec(dino); con_puts("\n");
            (*log_left)--;
        }
        for (uint32_t k = 0u; k < nt; k++) {
            if (t[k].ino == 0u && dino != 0u && ext4_name_eq(fn, dlen, t[k].name, t[k].nlen)) {
                t[k].ino     = dino;
                t[k].in_root = 1u;
            }
        }
        bit += slots;
    }
}

static void f2fs_ro_log_file_meta(const char * label, const f2fs_ro_file_t * f) {
    if (!f || !f->valid) {
        con_puts("  "); con_puts(label); con_puts(" NOT FOUND\n");
        return;
    }
    con_puts("  "); con_puts(label);
    con_puts(" ino=");   con_putdec(f->ino);
    con_puts(" sz=");    con_puthex(f->size);
    con_puts(" nblks="); con_putdec(f->blocks);
    con_puts(" flg=");   con_puthex((uint64_t)f->flags);
    con_puts(" inl=");   con_puthex((uint64_t)f->inline_flags);
    con_puts("\n");
}

static void f2fs_ro_walk_dir_dentries(const f2fs_ro_ctx_t * fs, uint32_t dir_ino,
                                       uint64_t ufs_dma_phys, f2fs_ro_target_t * t,
                                       uint32_t nt, uint32_t log_limit, uint32_t want_dir) {
    uint32_t rnat_ino = 0u, rblk = 0u;
    if (dir_ino == 0u ||
        !f2fs_ro_lookup_nat(fs, ufs_dma_phys, dir_ino, &rnat_ino, &rblk) ||
        rnat_ino != dir_ino || rblk == 0u || rblk >= fs->total_blocks ||
        !f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)rblk, g_f2fs_tmp_blk)) {
        return;
    }
    uint16_t rmode = f2fs_le16(g_f2fs_tmp_blk + 0x00u);
    if ((rmode & 0xF000u) != 0x4000u) return;

    uint32_t xattr_u32 = 0u, addrs = 0u;
    uint32_t addr_off  = f2fs_inode_addr_off(fs, g_f2fs_tmp_blk, &xattr_u32, &addrs);
    (void)xattr_u32;
    uint32_t log_left  = log_limit;

    if (g_f2fs_tmp_blk[0x03u] & 0x04u) { /* F2FS_INLINE_DENTRY */
        uint32_t max_inl = (addrs > 1u) ? (4u * (addrs - 1u)) : 0u;
        uint32_t nr      = (max_inl * 8u) / 153u;
        uint32_t bm_b    = (nr + 7u) / 8u;
        if (max_inl >= 19u * nr + bm_b && nr > 0u) {
            uint32_t res_b  = max_inl - (19u * nr + bm_b);
            uint32_t de_rel = bm_b + res_b;
            uint32_t fn_rel = de_rel + 11u * nr;
            f2fs_ro_scan_dentries(&g_f2fs_tmp_blk[addr_off + 4u], nr, bm_b,
                                  de_rel, fn_rel, t, nt, &log_left);
        }
    } else {
        uint64_t rsz   = f2fs_le64(g_f2fs_tmp_blk + 0x10u);
        uint32_t dblks = (uint32_t)((rsz + 4095ULL) >> 12);
        if (dblks > addrs) dblks = addrs;
        if (dblks > 64u)   dblks = 64u;
        for (uint32_t b = 0u; b < dblks; b++) {
            uint32_t db = le32_read(&g_f2fs_tmp_blk[addr_off + b * 4u]);
            if (db == 0u || db >= fs->total_blocks) continue;
            g_f2fs_cache.file_valid = 0u;
            if (!f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)db, g_f2fs_cache.data_blk)) continue;
            f2fs_ro_scan_dentries(g_f2fs_cache.data_blk, 214u, 27u, 0x1Eu, 0x950u, t, nt, &log_left);
        }
    }
    if (log_limit == 0u && t != NULL) {
        for (uint32_t k = 0u; k < nt; k++) {
            if (t[k].ino == 0u) continue;
            uint32_t nat_i = 0u, fblk = 0u;
            if (f2fs_ro_lookup_nat(fs, ufs_dma_phys, t[k].ino, &nat_i, &fblk) &&
                nat_i == t[k].ino && fblk != 0u && fblk < fs->total_blocks &&
                f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)fblk, g_f2fs_tmp_blk)) {
                uint16_t fm = f2fs_le16(g_f2fs_tmp_blk + 0x00u);
                if (want_dir != 0u) {
                    if ((fm & 0xF000u) != 0x4000u) {
                        t[k].ino = 0u;
                    }
                } else {
                    if ((fm & 0xF000u) == 0x8000u && t[k].out != NULL) {
                        f2fs_ro_fill_file(fs, g_f2fs_tmp_blk, t[k].ino, fblk, t[k].out);
                    }
                }
            } else if (want_dir != 0u) {
                t[k].ino = 0u;
            }
        }
    }
}

static void f2fs_ro_scan_targets(const f2fs_ro_ctx_t * fs, uint64_t ufs_dma_phys,
                                 f2fs_ro_target_t * t, uint32_t nt) {
    if (!fs || !fs->valid) return;

    /* 1. Fast path: inspect root directory dentries (handles renamed files too) */
    f2fs_ro_walk_dir_dentries(fs, fs->root_ino, ufs_dma_phys, t, nt, 0u, 0u);

    /* 2. Fallback scan: nid = 4 .. min(next_free_nid, 2048) if any target missing */
    uint32_t all_found = 1u;
    for (uint32_t k = 0u; k < nt; k++) {
        if (!t[k].out->valid) { all_found = 0u; break; }
    }
    if (all_found) return;

    uint32_t lim = fs->next_free_nid;
    if (lim > 2048u) lim = 2048u;
    for (uint32_t nid = 4u; nid < lim; nid++) {
        uint32_t pending = 0u;
        for (uint32_t k = 0u; k < nt; k++) {
            if (!t[k].out->valid || !t[k].in_root) pending = 1u;
        }
        if (!pending) break;
        uint32_t nat_i = 0u, fblk = 0u;
        if (!f2fs_ro_lookup_nat(fs, ufs_dma_phys, nid, &nat_i, &fblk)) continue;
        if (nat_i != nid || fblk == 0u || fblk >= fs->total_blocks) continue;
        if (!f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)fblk, g_f2fs_tmp_blk)) continue;
        uint16_t fm = f2fs_le16(g_f2fs_tmp_blk + 0x00u);
        if ((fm & 0xF000u) != 0x8000u) continue;
        uint32_t pino = le32_read(g_f2fs_tmp_blk + 0x54u);
        uint32_t nlen = le32_read(g_f2fs_tmp_blk + 0x58u);
        if (nlen == 0u || nlen > 255u) continue;
        const char * iname = (const char *)&g_f2fs_tmp_blk[0x5Cu];
        for (uint32_t k = 0u; k < nt; k++) {
            if (ext4_name_eq(iname, nlen, t[k].name, t[k].nlen)) {
                uint32_t is_root = (pino == fs->root_ino) ? 1u : 0u;
                if (!t[k].out->valid || (!t[k].in_root && is_root)) {
                    t[k].ino     = nid;
                    t[k].in_root = is_root;
                    f2fs_ro_fill_file(fs, g_f2fs_tmp_blk, nid, fblk, t[k].out);
                }
            }
        }
    }

    for (uint32_t k = 0u; k < nt; k++) {
        if (!t[k].out->valid) {
            f2fs_ro_walk_dir_dentries(fs, fs->root_ino, ufs_dma_phys, t, nt, 12u, 0u);
            break;
        }
    }
}

static uint32_t f2fs_ro_map_block(const f2fs_ro_ctx_t * fs, const f2fs_ro_file_t * f,
                                  uint64_t ufs_dma_phys, uint32_t fblk) {
    uint32_t used_u32 = ((f->addr_off - 0x168u) >> 2) + f->xattr_u32;
    uint32_t addrs_in = (used_u32 < 923u) ? (923u - used_u32) : 0u;
    if (fblk < addrs_in) {
        return le32_read(&g_f2fs_cache.inode_blk[f->addr_off + fblk * 4u]);
    }
    uint32_t rem = fblk - addrs_in;
    if (rem < 2u * 1018u) {
        uint32_t which = rem / 1018u;
        uint32_t slot  = rem % 1018u;
        uint32_t dnid  = le32_read(&g_f2fs_cache.inode_blk[0xFD4u + which * 4u]);
        if (dnid == 0u) return 0u;
        if (g_f2fs_cache.dnid != dnid) {
            uint32_t nino = 0u, nblk = 0u;
            if (!f2fs_ro_lookup_nat(fs, ufs_dma_phys, dnid, &nino, &nblk) ||
                nblk == 0u || nblk >= fs->total_blocks ||
                !f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)nblk, g_f2fs_cache.dnode_blk)) {
                return 0u;
            }
            g_f2fs_cache.dnid = dnid;
        }
        return le32_read(&g_f2fs_cache.dnode_blk[slot * 4u]);
    }
    rem -= 2u * 1018u;
    uint64_t ind_span = 1018ULL * 1018ULL;
    if ((uint64_t)rem < 2ULL * ind_span) {
        uint32_t which_i = (uint32_t)((uint64_t)rem / ind_span);
        uint32_t irem    = (uint32_t)((uint64_t)rem % ind_span);
        uint32_t dslot   = irem / 1018u;
        uint32_t slot    = irem % 1018u;
        uint32_t inid    = le32_read(&g_f2fs_cache.inode_blk[0xFD4u + (2u + which_i) * 4u]);
        if (inid == 0u) return 0u;
        if (g_f2fs_cache.inid != inid) {
            uint32_t nino = 0u, nblk = 0u;
            if (!f2fs_ro_lookup_nat(fs, ufs_dma_phys, inid, &nino, &nblk) ||
                nblk == 0u || nblk >= fs->total_blocks ||
                !f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)nblk, g_f2fs_cache.ind_blk)) {
                return 0u;
            }
            g_f2fs_cache.inid = inid;
        }
        uint32_t dnid = le32_read(&g_f2fs_cache.ind_blk[dslot * 4u]);
        if (dnid == 0u) return 0u;
        if (g_f2fs_cache.dnid != dnid) {
            uint32_t nino = 0u, nblk = 0u;
            if (!f2fs_ro_lookup_nat(fs, ufs_dma_phys, dnid, &nino, &nblk) ||
                nblk == 0u || nblk >= fs->total_blocks ||
                !f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)nblk, g_f2fs_cache.dnode_blk)) {
                return 0u;
            }
            g_f2fs_cache.dnid = dnid;
        }
        return le32_read(&g_f2fs_cache.dnode_blk[slot * 4u]);
    }
    return 0u;
}

static uint32_t f2fs_ro_read_bytes(const f2fs_ro_ctx_t * fs, const f2fs_ro_file_t * f,
                                   uint64_t ufs_dma_phys, uint64_t off, uint8_t * dst, uint32_t len) {
    if (!fs || !fs->valid || !f || !f->valid || off >= f->size || len == 0u) return 0u;
    uint64_t avail = f->size - off;
    if ((uint64_t)len > avail) len = (uint32_t)avail;

    if (!g_f2fs_cache.file_valid || g_f2fs_cache.fs != fs || g_f2fs_cache.ino != f->ino) {
        if (!f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)f->blkaddr, g_f2fs_cache.inode_blk)) {
            return 0u;
        }
        g_f2fs_cache.file_valid = 1u;
        g_f2fs_cache.fs         = fs;
        g_f2fs_cache.ino        = f->ino;
        g_f2fs_cache.dnid       = 0u;
        g_f2fs_cache.inid       = 0u;
        g_f2fs_cache.data_fblk  = 0xFFFFFFFFu;
    }

    if (f->inline_flags & 0x02u) { /* F2FS_INLINE_DATA */
        uint32_t used_u32 = ((f->addr_off - 0x168u) >> 2) + f->xattr_u32;
        uint32_t addrs_in = (used_u32 < 923u) ? (923u - used_u32) : 0u;
        uint32_t max_inl  = (addrs_in > 1u) ? (4u * (addrs_in - 1u)) : 0u;
        if ((f->inline_flags & 0x08u) && off < (uint64_t)max_inl) {
            uint32_t cp = max_inl - (uint32_t)off;
            if (cp > len) cp = len;
            memcpy(dst, &g_f2fs_cache.inode_blk[f->addr_off + 4u + (uint32_t)off], cp);
            if (cp < len) memset(dst + cp, 0, len - cp);
        } else {
            memset(dst, 0, len);
        }
        return len;
    }

    uint32_t total = 0u;
    while (total < len) {
        uint64_t cur    = off + (uint64_t)total;
        uint32_t fblk   = (uint32_t)(cur >> 12);
        uint32_t in_blk = (uint32_t)(cur & 0xFFFu);
        uint32_t take   = 4096u - in_blk;
        if (take > len - total) take = len - total;

        uint32_t pblk = f2fs_ro_map_block(fs, f, ufs_dma_phys, fblk);
        if (pblk == 0u || pblk == 0xFFFFFFFFu || pblk >= fs->total_blocks) {
            memset(dst + total, 0, take);
        } else {
            if (g_f2fs_cache.data_fblk != fblk) {
                if (!f2fs_ro_read_blk(fs, ufs_dma_phys, (uint64_t)pblk, g_f2fs_cache.data_blk)) break;
                g_f2fs_cache.data_fblk = fblk;
            }
            memcpy(dst + total, &g_f2fs_cache.data_blk[in_blk], take);
        }
        total += take;
    }
    return total;
}

/* Zero-heap RFC 1951 / RFC 1952 Gunzip for compressed modem_a/RF_CFG_*.gz */
static uint32_t silo_ieee_crc32(const uint8_t * buf, uint32_t len) {
    uint32_t crc = 0xFFFFFFFFu;
    for (uint32_t i = 0u; i < len; i++) {
        crc ^= (uint32_t)buf[i];
        for (uint32_t b = 0u; b < 8u; b++) {
            crc = (crc & 1u) ? ((crc >> 1) ^ 0xEDB88320u) : (crc >> 1);
        }
    }
    return ~crc;
}

typedef struct {
    uint16_t count[16];
    uint16_t sym[288];
} gz_huff_t;

typedef struct {
    const uint8_t * src;
    uint32_t        end;
    uint32_t        pos;
    uint32_t        bitbuf;
    uint32_t        bitcnt;
} gz_bs_t;

static gz_huff_t g_gz_lit_huff;
static gz_huff_t g_gz_dist_huff;
static gz_huff_t g_gz_cl_huff;

static int gz_bits(gz_bs_t * s, uint32_t n, uint32_t * out) {
    while (s->bitcnt < n) {
        if (s->pos >= s->end) return 0;
        s->bitbuf |= (uint32_t)s->src[s->pos++] << s->bitcnt;
        s->bitcnt += 8u;
    }
    *out = (n == 0u) ? 0u : (s->bitbuf & ((1u << n) - 1u));
    s->bitbuf >>= n;
    s->bitcnt -= n;
    return 1;
}

static int gz_build_huff(gz_huff_t * h, const uint8_t * lens, uint32_t n) {
    uint16_t offs[16];
    for (uint32_t b = 0u; b < 16u; b++) h->count[b] = 0u;
    for (uint32_t i = 0u; i < n; i++) {
        if (lens[i] > 15u) return 0;
        h->count[lens[i]]++;
    }
    if (h->count[0] == (uint16_t)n) return 1;
    uint32_t left = 1u;
    for (uint32_t len = 1u; len <= 15u; len++) {
        left <<= 1;
        if (left < (uint32_t)h->count[len]) return 0;
        left -= (uint32_t)h->count[len];
    }
    offs[1] = 0u;
    for (uint32_t len = 1u; len < 15u; len++) {
        offs[len + 1u] = (uint16_t)(offs[len] + h->count[len]);
    }
    for (uint32_t i = 0u; i < n; i++) {
        if (lens[i] != 0u) {
            h->sym[offs[lens[i]]++] = (uint16_t)i;
        }
    }
    return 1;
}

static int gz_decode(gz_bs_t * s, const gz_huff_t * h, uint32_t * out_sym) {
    int32_t code = 0, first = 0, index = 0;
    for (uint32_t len = 1u; len <= 15u; len++) {
        uint32_t bit = 0u;
        if (!gz_bits(s, 1u, &bit)) return 0;
        code |= (int32_t)bit;
        int32_t cnt = (int32_t)h->count[len];
        if (code - cnt < first) {
            *out_sym = (uint32_t)h->sym[index + (code - first)];
            return 1;
        }
        index += cnt;
        first += cnt;
        first <<= 1;
        code  <<= 1;
    }
    return 0;
}

static uint32_t silo_gunzip(const uint8_t * in, uint32_t in_len,
                            uint8_t * out, uint32_t out_cap,
                            uint32_t * out_len, uint32_t * out_crc) {
    if (out_len) *out_len = 0u;
    if (out_crc) *out_crc = 0u;
    if (!in || !out || in_len < 18u) return 1u;
    if (in[0] != 0x1Fu || in[1] != 0x8Bu || in[2] != 0x08u) return 2u;

    uint8_t  flg = in[3];
    if (flg & 0xE0u) return 3u;
    uint32_t pos = 10u;
    uint32_t end = in_len - 8u;
    if (flg & 0x04u) { /* FEXTRA */
        if (pos + 2u > end) return 4u;
        uint32_t xlen = (uint32_t)in[pos] | ((uint32_t)in[pos + 1u] << 8);
        pos += 2u;
        if (xlen > end - pos) return 4u;
        pos += xlen;
    }
    if (flg & 0x08u) { /* FNAME */
        while (pos < end && in[pos] != 0u) pos++;
        if (pos >= end) return 4u;
        pos++;
    }
    if (flg & 0x10u) { /* FCOMMENT */
        while (pos < end && in[pos] != 0u) pos++;
        if (pos >= end) return 4u;
        pos++;
    }
    if (flg & 0x02u) { /* FHCRC */
        if (pos + 2u > end) return 4u;
        pos += 2u;
    }

    static const uint16_t len_base[29] = {
        3u, 4u, 5u, 6u, 7u, 8u, 9u, 10u, 11u, 13u, 15u, 17u, 19u, 23u, 27u,
        31u, 35u, 43u, 51u, 59u, 67u, 83u, 99u, 115u, 131u, 163u, 195u, 227u, 258u
    };
    static const uint8_t len_extra[29] = {
        0u, 0u, 0u, 0u, 0u, 0u, 0u, 0u, 1u, 1u, 1u, 1u, 2u, 2u, 2u,
        2u, 3u, 3u, 3u, 3u, 4u, 4u, 4u, 4u, 5u, 5u, 5u, 5u, 0u
    };
    static const uint16_t dist_base[30] = {
        1u, 2u, 3u, 4u, 5u, 7u, 9u, 13u, 17u, 25u, 33u, 49u, 65u, 97u, 129u,
        193u, 257u, 385u, 513u, 769u, 1025u, 1537u, 2049u, 3073u, 4097u,
        6145u, 8193u, 12289u, 16385u, 24577u
    };
    static const uint8_t dist_extra[30] = {
        0u, 0u, 0u, 0u, 1u, 1u, 2u, 2u, 3u, 3u, 4u, 4u, 5u, 5u, 6u,
        6u, 7u, 7u, 8u, 8u, 9u, 9u, 10u, 10u, 11u, 11u, 12u, 12u, 13u, 13u
    };
    static const uint8_t cl_order[19] = {
        16u, 17u, 18u, 0u, 8u, 7u, 9u, 6u, 10u, 5u, 11u, 4u, 12u, 3u, 13u, 2u, 14u, 1u, 15u
    };

    gz_bs_t bs;
    bs.src    = in;
    bs.end    = end;
    bs.pos    = pos;
    bs.bitbuf = 0u;
    bs.bitcnt = 0u;

    uint32_t opos   = 0u;
    uint32_t bfinal = 0u;
    do {
        uint32_t btype = 0u;
        if (!gz_bits(&bs, 1u, &bfinal) || !gz_bits(&bs, 2u, &btype)) return 5u;

        if (btype == 0u) {
            uint32_t rem = bs.bitcnt & 7u;
            bs.bitbuf >>= rem;
            bs.bitcnt  -= rem;
            while (bs.bitcnt >= 8u) {
                bs.pos--;
                bs.bitcnt -= 8u;
            }
            bs.bitbuf = 0u;
            bs.bitcnt = 0u;
            if (bs.pos + 4u > end) return 6u;
            uint32_t blen = (uint32_t)in[bs.pos] | ((uint32_t)in[bs.pos + 1u] << 8);
            uint32_t nlen = (uint32_t)in[bs.pos + 2u] | ((uint32_t)in[bs.pos + 3u] << 8);
            bs.pos += 4u;
            if ((blen ^ 0xFFFFu) != nlen) return 6u;
            if (blen > end - bs.pos || blen > out_cap - opos) return 7u;
            memcpy(out + opos, in + bs.pos, blen);
            bs.pos += blen;
            opos   += blen;
        } else if (btype == 1u || btype == 2u) {
            uint8_t  lens[320];
            uint32_t hlit = 288u, hdist = 30u;
            if (btype == 1u) {
                uint32_t i = 0u;
                for (; i < 144u; i++) lens[i] = 8u;
                for (; i < 256u; i++) lens[i] = 9u;
                for (; i < 280u; i++) lens[i] = 7u;
                for (; i < 288u; i++) lens[i] = 8u;
                if (!gz_build_huff(&g_gz_lit_huff, lens, 288u)) return 8u;
                for (i = 0u; i < 30u; i++) lens[i] = 5u;
                if (!gz_build_huff(&g_gz_dist_huff, lens, 30u)) return 8u;
            } else {
                uint32_t b_hlit = 0u, b_hdist = 0u, b_hclen = 0u;
                if (!gz_bits(&bs, 5u, &b_hlit) ||
                    !gz_bits(&bs, 5u, &b_hdist) ||
                    !gz_bits(&bs, 4u, &b_hclen)) return 9u;
                hlit  = b_hlit + 257u;
                hdist = b_hdist + 1u;
                uint32_t hclen = b_hclen + 4u;
                if (hlit > 286u || hdist > 30u) return 9u;
                uint8_t cl_lens[19];
                for (uint32_t i = 0u; i < 19u; i++) cl_lens[i] = 0u;
                for (uint32_t i = 0u; i < hclen; i++) {
                    uint32_t v = 0u;
                    if (!gz_bits(&bs, 3u, &v)) return 9u;
                    cl_lens[cl_order[i]] = (uint8_t)v;
                }
                if (!gz_build_huff(&g_gz_cl_huff, cl_lens, 19u)) return 9u;

                uint32_t total = hlit + hdist;
                uint32_t idx   = 0u;
                while (idx < total) {
                    uint32_t sym = 0u;
                    if (!gz_decode(&bs, &g_gz_cl_huff, &sym)) return 10u;
                    if (sym < 16u) {
                        lens[idx++] = (uint8_t)sym;
                    } else {
                        uint32_t rep = 0u, ex = 0u;
                        uint8_t  val = 0u;
                        if (sym == 16u) {
                            if (idx == 0u || !gz_bits(&bs, 2u, &ex)) return 10u;
                            val = lens[idx - 1u];
                            rep = 3u + ex;
                        } else if (sym == 17u) {
                            if (!gz_bits(&bs, 3u, &ex)) return 10u;
                            rep = 3u + ex;
                        } else if (sym == 18u) {
                            if (!gz_bits(&bs, 7u, &ex)) return 10u;
                            rep = 11u + ex;
                        } else {
                            return 10u;
                        }
                        if (idx + rep > total) return 10u;
                        while (rep--) lens[idx++] = val;
                    }
                }
                if (lens[256] == 0u) return 11u;
                if (!gz_build_huff(&g_gz_lit_huff, lens, hlit)) return 11u;
                if (!gz_build_huff(&g_gz_dist_huff, &lens[hlit], hdist)) return 11u;
            }

            while (1) {
                uint32_t sym = 0u;
                if (!gz_decode(&bs, &g_gz_lit_huff, &sym)) return 12u;
                if (sym < 256u) {
                    if (opos >= out_cap) return 7u;
                    out[opos++] = (uint8_t)sym;
                } else if (sym == 256u) {
                    break;
                } else {
                    uint32_t lidx = sym - 257u;
                    if (lidx >= 29u) return 12u;
                    uint32_t lex = 0u, dsym = 0u, dex = 0u;
                    if (!gz_bits(&bs, len_extra[lidx], &lex)) return 12u;
                    uint32_t length = (uint32_t)len_base[lidx] + lex;
                    if (!gz_decode(&bs, &g_gz_dist_huff, &dsym) || dsym >= 30u) return 13u;
                    if (!gz_bits(&bs, dist_extra[dsym], &dex)) return 13u;
                    uint32_t dist = (uint32_t)dist_base[dsym] + dex;
                    if (dist > opos || length > out_cap - opos) return 14u;
                    for (uint32_t k = 0u; k < length; k++) {
                        out[opos] = out[opos - dist];
                        opos++;
                    }
                }
            }
        } else {
            return 5u;
        }
    } while (!bfinal);

    const uint8_t * tr = in + in_len - 8u;
    uint32_t tr_crc = (uint32_t)tr[0] | ((uint32_t)tr[1] << 8)
                    | ((uint32_t)tr[2] << 16) | ((uint32_t)tr[3] << 24);
    uint32_t tr_sz  = (uint32_t)tr[4] | ((uint32_t)tr[5] << 8)
                    | ((uint32_t)tr[6] << 16) | ((uint32_t)tr[7] << 24);
    uint32_t crc = silo_ieee_crc32(out, opos);
    if (out_len) *out_len = opos;
    if (out_crc) *out_crc = crc;
    if (crc != tr_crc || opos != tr_sz) return 15u;
    return 0u;
}

static void probe_ufs_modem_toc(uint64_t ufs_dma_phys) {
    g_modem_rfcfg_ino       = 0u;
    g_modem_rfcfg_size      = 0u;
    g_modem_rfcfg_raw_valid = 0u;
    g_modem_rfcfg_raw_size  = 0u;
    memset(&g_efs_ext4, 0, sizeof(g_efs_ext4));
    memset(&g_udata_ext4, 0, sizeof(g_udata_ext4));
    memset(&g_persist_ext4, 0, sizeof(g_persist_ext4));
    g_efs_nv_norm_ino   = 0u; g_efs_nv_norm_size  = 0u;
    g_efs_nv_prot_ino   = 0u; g_efs_nv_prot_size  = 0u;
    g_udata_replay_ino  = 0u; g_udata_replay_size = 0u;
    g_modem_cpsig_len   = 0u;
    memset(g_modem_cpsig, 0, sizeof(g_modem_cpsig));
    memset(&g_efs_f2fs, 0, sizeof(g_efs_f2fs));
    memset(&g_udata_f2fs, 0, sizeof(g_udata_f2fs));
    memset(&g_persist_f2fs, 0, sizeof(g_persist_f2fs));
    memset(&g_f2fs_nv_norm, 0, sizeof(g_f2fs_nv_norm));
    memset(&g_f2fs_nv_prot, 0, sizeof(g_f2fs_nv_prot));
    memset(&g_f2fs_replay, 0, sizeof(g_f2fs_replay));
    memset(&g_f2fs_cpsha, 0, sizeof(g_f2fs_cpsha));
    memset(&g_f2fs_cache, 0, sizeof(g_f2fs_cache));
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
            if (!g_modem_persist_lba) {
                uint64_t f = silo_ufs_gpt_find_part(0x1000ULL, rem, 2u); /* "persist" */
                if (f >> 63) {
                    g_persist_lun       = lun;
                    g_modem_persist_lba = f & 0x00FFFFFFFFFFFFFFULL;
                }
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
                memset(&mfs, 0, sizeof(mfs));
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
    if (cnt == 10u) {
        uint32_t rw0 = silo_modem_toc_entry_name_word(g_modem_toc_dma_off, 10u, 0u);
        uint32_t rw1 = silo_modem_toc_entry_name_word(g_modem_toc_dma_off, 10u, 1u);
        uint32_t rsz = (uint32_t)silo_modem_toc_entry_size(g_modem_toc_dma_off, 10u);
        if (rw0 == 0x4C504552u && (rw1 & 0xFFFFu) == 0x5941u && rsz > 0u) { /* "REPLAY" */
            cnt = 11u;
        }
    }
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

    /* Read-only discovery of RF_CFG (modem_a), efs NV files, and modem_userdata REPLAY */
    uint32_t rfcfg_exp_sz = (cnt > 7u) ? g_modem_toc_entries[7].size : 0u;
    modem_ext4_find_rf_cfg(&g_modem_ext4, ufs_dma_phys,
                           g_modem_bin_dir_ino ? g_modem_bin_dir_ino : 2u, rfcfg_exp_sz);
    if (!g_hw.is_qemu_virt && g_modem_ext4.valid && g_modem_rfcfg_ino != 0u &&
        g_modem_rfcfg_size >= 18u && g_modem_rfcfg_size <= MODEM_RFCFG_GZ_MAX) {
        uint8_t * gz_buf  = (uint8_t *)(uintptr_t)MODEM_RFCFG_GZ_BASE;
        uint8_t * raw_buf = (uint8_t *)(uintptr_t)MODEM_RFCFG_RAW_BASE;
        ext4_open_file_cache(&g_modem_file_cache, &g_modem_ext4, ufs_dma_phys, g_modem_rfcfg_ino);
        uint32_t rd = ext4_read_cached_bytes(&g_modem_file_cache, ufs_dma_phys, 0u, gz_buf, g_modem_rfcfg_size);
        if (rd == g_modem_rfcfg_size && gz_buf[0] == 0x1Fu && gz_buf[1] == 0x8Bu && gz_buf[2] == 0x08u) {
            uint32_t rsz = 0u, rcrc = 0u;
            uint32_t grc = silo_gunzip(gz_buf, rd, raw_buf, MODEM_RFCFG_RAW_MAX, &rsz, &rcrc);
            if (grc == 0u && rsz > 0u) {
                g_modem_rfcfg_raw_valid = 1u;
                g_modem_rfcfg_raw_size  = rsz;
                con_puts_col(FB_GREEN, "UFS modem_a RF_CFG : gunzip OK in=");
                con_puthex((uint64_t)rd); con_puts(" out="); con_puthex((uint64_t)rsz);
                con_puts(" crc="); con_puthex((uint64_t)rcrc); con_puts("\n");
            } else {
                con_puts_col(FB_AMBER, "UFS modem_a RF_CFG : gunzip ERR rc=");
                con_putdec(grc); con_puts(" out="); con_puthex((uint64_t)rsz); con_puts("\n");
            }
        }
    }
    if (modem_ext4_mount_ro(g_modem_a_lun, g_modem_efs_lba, ufs_dma_phys, "efs  ", &g_efs_ext4)) {
        modem_ext4_lookup_meta(&g_efs_ext4, ufs_dma_phys, 2u, "nv_normal.bin", 13u,
                               "efs/nv_normal.bin", &g_efs_nv_norm_ino, &g_efs_nv_norm_size);
        modem_ext4_lookup_meta(&g_efs_ext4, ufs_dma_phys, 2u, "nv_protected.bin", 16u,
                               "efs/nv_protected.bin", &g_efs_nv_prot_ino, &g_efs_nv_prot_size);
    } else if (f2fs_ro_mount(g_modem_a_lun, g_modem_efs_lba, ufs_dma_phys, "efs  ", &g_efs_f2fs)) {
        f2fs_ro_target_t efs_tgts[2] = {
            { "nv_normal.bin",    13u, &g_f2fs_nv_norm, 0u, 0u },
            { "nv_protected.bin", 16u, &g_f2fs_nv_prot, 0u, 0u },
        };
        f2fs_ro_scan_targets(&g_efs_f2fs, ufs_dma_phys, efs_tgts, 2u);
        f2fs_ro_log_file_meta("efs/nv_normal.bin", &g_f2fs_nv_norm);
        f2fs_ro_log_file_meta("efs/nv_protected.bin", &g_f2fs_nv_prot);
    }
    if (modem_ext4_mount_ro(g_modem_a_lun, g_modem_udata_lba, ufs_dma_phys, "udata", &g_udata_ext4)) {
        modem_ext4_lookup_meta(&g_udata_ext4, ufs_dma_phys, 2u, "replay_region.bin", 17u,
                               "udata/replay_region.bin", &g_udata_replay_ino, &g_udata_replay_size);
    } else if (f2fs_ro_mount(g_modem_a_lun, g_modem_udata_lba, ufs_dma_phys, "udata", &g_udata_f2fs)) {
        f2fs_ro_target_t udata_tgts[1] = {
            { "replay_region.bin", 17u, &g_f2fs_replay, 0u, 0u },
        };
        f2fs_ro_scan_targets(&g_udata_f2fs, ufs_dma_phys, udata_tgts, 1u);
        f2fs_ro_log_file_meta("udata/replay_region.bin", &g_f2fs_replay);
    }
    if (g_modem_persist_lba != 0ULL) {
        if (modem_ext4_mount_ro(g_persist_lun, g_modem_persist_lba, ufs_dma_phys, "prst ", &g_persist_ext4)) {
            uint32_t mdir = ext4_dir_find_name(&g_persist_ext4, ufs_dma_phys, 2u, "modem", 5u);
            if (mdir != 0u) {
                uint32_t cino = ext4_dir_find_name(&g_persist_ext4, ufs_dma_phys, mdir, "cpsha", 5u);
                if (cino != 0u) {
                    uint32_t rd = ext4_read_file_bytes(&g_persist_ext4, ufs_dma_phys, cino, 0u,
                                                       g_modem_cpsig, 64u);
                    g_modem_cpsig[rd] = 0u;
                    g_modem_cpsig_len = rd;
                }
            }
        } else if (f2fs_ro_mount(g_persist_lun, g_modem_persist_lba, ufs_dma_phys, "prst ", &g_persist_f2fs)) {
            f2fs_ro_target_t mdir_tgt[1] = {
                { "modem", 5u, NULL, 0u, 0u },
            };
            f2fs_ro_walk_dir_dentries(&g_persist_f2fs, g_persist_f2fs.root_ino, ufs_dma_phys,
                                      mdir_tgt, 1u, 0u, 1u);
            if (mdir_tgt[0].ino != 0u) {
                f2fs_ro_target_t cpsha_tgt[1] = {
                    { "cpsha", 5u, &g_f2fs_cpsha, 0u, 0u },
                };
                f2fs_ro_walk_dir_dentries(&g_persist_f2fs, mdir_tgt[0].ino, ufs_dma_phys,
                                          cpsha_tgt, 1u, 0u, 0u);
                if (g_f2fs_cpsha.valid) {
                    uint32_t rd = f2fs_ro_read_bytes(&g_persist_f2fs, &g_f2fs_cpsha, ufs_dma_phys,
                                                     0ULL, g_modem_cpsig, 64u);
                    while (rd > 0u && (g_modem_cpsig[rd - 1u] == (uint8_t)'\n' ||
                                       g_modem_cpsig[rd - 1u] == (uint8_t)'\r')) {
                        rd--;
                    }
                    g_modem_cpsig[rd] = 0u;
                    g_modem_cpsig_len = rd;
                } else {
                    con_puts("  persist/modem/ entries:\n");
                    f2fs_ro_walk_dir_dentries(&g_persist_f2fs, mdir_tgt[0].ino, ufs_dma_phys,
                                              NULL, 0u, 24u, 0u);
                }
            } else {
                con_puts("  persist root entries:\n");
                f2fs_ro_walk_dir_dentries(&g_persist_f2fs, g_persist_f2fs.root_ino, ufs_dma_phys,
                                          NULL, 0u, 32u, 0u);
            }
        }
    }
    con_puts("UFS persist/modem/cpsha : len="); con_putdec(g_modem_cpsig_len); con_puts("\n");
    con_puts("FDT/Handover : cdt="); con_putdec(g_hw.cdt_valid);
    con_puts(" plat="); con_putdec(g_hw.cdt_platform);
    con_puts(" prod="); con_putdec(g_hw.cdt_product);
    con_puts(" stg="); con_putdec(g_hw.cdt_stage);
    con_puts(" maj="); con_putdec(g_hw.cdt_major);
    con_puts(" min="); con_putdec(g_hw.cdt_minor);
    con_puts(" sku="); con_putdec(g_hw.cdt_rf_sku);
    con_puts(" rfsub="); con_putdec(g_hw.cdt_rf_sub);
    con_puts(" mhw="); con_putdec(g_hw.cdt_modem_hw);
    con_puts(" mflag="); con_puthex((uint64_t)g_hw.modem_flag);
    con_puts(" prfid="); con_puthex((uint64_t)g_hw.plat_rfid);
    con_puts(" imeiLen="); con_putdec(g_hw.modem_imei1_len); con_puts("/"); con_putdec(g_hw.modem_imei2_len);
    con_puts(" cpshaLen="); con_putdec(g_modem_cpsig_len); con_puts("\n");
    con_puts("FDT/Chosen   : bootargsLen="); con_putdec(g_hw.bootargs_len);
    con_puts(" cdtRaw="); con_puts(g_hw.cdt_raw[0] ? g_hw.cdt_raw : "(none)");
    con_puts(" plat=["); con_puts(g_hw.chosen_plat_props);
    con_puts("] cfg=["); con_puts(g_hw.chosen_cfg_props); con_puts("]\n");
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

static void u32_write_le(uint8_t * p, uint32_t v);

static void modem_write_handover_block(void) {
    if (g_hw.is_qemu_virt) return;
    uint8_t hb[161];
    memset(hb, 0, sizeof(hb));

    uint32_t plat   = g_hw.cdt_valid ? g_hw.cdt_platform : 6u;
    uint32_t prod   = g_hw.cdt_valid ? g_hw.cdt_product  : 8u;
    uint32_t stage  = g_hw.cdt_valid ? g_hw.cdt_stage    : 6u;
    uint32_t maj    = g_hw.cdt_valid ? g_hw.cdt_major    : 1u;
    uint32_t minr   = g_hw.cdt_valid ? g_hw.cdt_minor    : 0u;
    uint32_t var    = g_hw.cdt_valid ? g_hw.cdt_variant  : 0u;
    uint32_t sku    = g_hw.cdt_valid ? g_hw.cdt_rf_sku   : 0u;
    uint32_t mhw    = g_hw.cdt_valid ? g_hw.cdt_modem_hw : 0u;
    uint32_t rfsub  = g_hw.cdt_valid ? g_hw.cdt_rf_sub   : 0u;
    modem_hwcfg_match_t m = modem_resolve_hwcfg(plat, prod, sku, rfsub);
    uint32_t hwinfo = m.hwinfo;
    uint32_t rfid   = (g_hw.plat_rfid_valid && g_hw.plat_rfid != 0u) ? g_hw.plat_rfid : m.rfid;

    u32_write_le(&hb[0x00], 1u);                                      /* version = 1 */
    u32_write_le(&hb[0x04], plat);                                    /* project_id */
    u32_write_le(&hb[0x08], hwinfo);                                  /* revision */
    u32_write_le(&hb[0x0C], maj);                                     /* major_id */
    u32_write_le(&hb[0x10], minr);                                    /* minor_id */
    u32_write_le(&hb[0x14], sku);                                     /* modem_sku */
    u32_write_le(&hb[0x18], mhw);                                     /* modem_hw */
    u32_write_le(&hb[0x1C], 0u);                                      /* cpinfo0 */
    u32_write_le(&hb[0x20], 0u);                                      /* cpinfo1 */
    u32_write_le(&hb[0x24], g_hw.modem_flag_valid ? g_hw.modem_flag : 0u); /* cpinfo2 */
    u32_write_le(&hb[0x28], rfsub);                                   /* rf_sub */
    u32_write_le(&hb[0x2C], rfid);                                    /* rf_config */
    u32_write_le(&hb[0x30], prod);                                    /* reserved[0] = product */
    u32_write_le(&hb[0x34], stage);                                   /* reserved[1] = stage */
    u32_write_le(&hb[0x38], var);                                     /* reserved[2] = variant */
    u32_write_le(&hb[0x3C], 0u);                                      /* reserved[3] */

    uint32_t n1 = (g_hw.modem_imei1_len <= 15u) ? g_hw.modem_imei1_len : 15u;
    for (uint32_t i = 0u; i < n1; i++) hb[0x40u + i] = (uint8_t)g_hw.modem_imei1[i];
    uint32_t n2 = (g_hw.modem_imei2_len <= 15u) ? g_hw.modem_imei2_len : 15u;
    for (uint32_t i = 0u; i < n2; i++) hb[0x50u + i] = (uint8_t)g_hw.modem_imei2[i];
    uint32_t ns = (g_modem_cpsig_len <= 64u) ? g_modem_cpsig_len : 64u;
    for (uint32_t i = 0u; i < ns; i++) hb[0x60u + i] = g_modem_cpsig[i];

    volatile uint8_t * dst = (volatile uint8_t *)(uintptr_t)(MODEM_IPC_BASE + 0x82CULL);
    for (uint32_t i = 0u; i < 161u; i++) dst[i] = hb[i];
}

static void modem_init_pktproc_ul(uint32_t preserve_cp_hdr);

static void modem_init_shmem_ipc(void) {
    g_modem_udl_frame_seq = 0u;
    g_modem_udl_ch_seq    = 0u;
    g_modem_fmt_frame_seq = 0u;
    g_modem_fmt_ch_seq    = 0u;
    if (g_hw.is_qemu_virt) return;
    volatile uint32_t * pkt_dl   = (volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_DL_BASE;
    volatile uint32_t * pkt_ul   = (volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_UL_BASE;
    volatile uint32_t * msi_rmem = (volatile uint32_t *)(uintptr_t)MODEM_MSI_RMEM_BASE;
    for (uint32_t i = 0u; i < 1024u; i++) {
        pkt_dl[i]   = 0u;
        pkt_ul[i]   = 0u;
        msi_rmem[i] = 0u;
    }
    el2_dcache_clean_range(MODEM_PKTPROC_DL_BASE, 0x1000ULL);
    el2_dcache_clean_range(MODEM_PKTPROC_UL_BASE, 0x1000ULL);
    el2_dcache_clean_range(MODEM_MSI_RMEM_BASE,   0x1000ULL);
    modem_init_pktproc_ul(0u);
    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    for (uint32_t i = 0u; i < 4096u; i++) ipc[i] = 0u; /* 16 KiB: header, legacy H/T, cmsg, start */
    ipc[0x0000u / 4u] = 0x0000BDBDu; /* SHM_BOOT_MAGIC */
    ipc[0x0004u / 4u] = 1u;          /* mem_access = 1 */
    ipc[0x0064u / 4u] = 0x00400000u; /* srinfo_offset */
    ipc[0x0070u / 4u] = 0x000000A0u; /* capability_offset */
    ipc[0x0808u / 4u] = (1u << 5) | (1u << 14); /* ap2cp_united_status: PDA_ACTIVE=1 | ds_det=1 */
    modem_write_handover_block();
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
         *    - GB 3 [0xE8000000, 0xEB000000) PKTPROC + SHMEM_IPC AND [0xF6200000, 0xF6210000) cp_msi_rmem */
        for (uint64_t w = 0; w < 2048ULL; w++) {
            g_modem_smpt_64k[w] = (uint32_t)silo_modem_build_cage_smpt_word(
                MODEM_DMA_BASE >> 30, w, MODEM_DMA_BASE, 0x00200000ULL);
            g_modem_ipc_smpt_64k[w] = (uint32_t)silo_modem_build_gb3_smpt_word(w);
        }
        el2_dcache_clean_range((uint64_t)(uintptr_t)g_modem_smpt_64k, sizeof(g_modem_smpt_64k));
        el2_dcache_clean_range((uint64_t)(uintptr_t)g_modem_ipc_smpt_64k, sizeof(g_modem_ipc_smpt_64k));
        g_modem_s2mpu_word = silo_modem_s2mpu_cage_dual(
            MODEM_DMA_BASE, 0x00200000ULL, (uint64_t)(uintptr_t)g_modem_smpt_64k,
            MODEM_SHMEM_GB3_BASE, MODEM_SHMEM_GB3_SIZE, (uint64_t)(uintptr_t)g_modem_ipc_smpt_64k);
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
    if (pay_len > (SILO_MODEM_UDL_FRAME_SIZE - 24u)) return 0u;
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

static uint32_t g_cell_bringup_active = 0u;

static void modem_cell_oled_progress(const char * label, uint32_t pct) {
    if (!g_hw.is_qemu_virt && g_hw.fb_base) {
        if (pct > 100u) pct = 100u;
        fb_fill_rect(40u, 286u, 1264u, 86u, FB_CYAN);
        fb_fill_rect(43u, 289u, 1258u, 80u, 0xFF0A141Cu);
        fb_draw_str_scaled(64u, 298u, label, 3u, (pct >= 100u) ? FB_GREEN : FB_CYAN, 0xFF0A141Cu);
        char ptxt[6];
        uint32_t p = 0u;
        if (pct >= 100u) ptxt[p++] = '1';
        if (pct >= 10u)  ptxt[p++] = (char)('0' + ((pct / 10u) % 10u));
        ptxt[p++] = (char)('0' + (pct % 10u));
        ptxt[p++] = '%';
        ptxt[p] = '\0';
        uint32_t px = 1276u - p * 24u;
        fb_draw_str_scaled(px, 298u, ptxt, 3u, FB_GREEN, 0xFF0A141Cu);
        fb_fill_rect(64u, 344u, 1216u, 14u, 0xFF152238u);
        uint32_t fw = (1216u * pct) / 100u;
        if (fw > 0u) fb_fill_rect(64u, 344u, fw, 14u, FB_GREEN);
        fb_flush_rows(286u, 86u);
    }
    (void)silo_usb_poll();
    usb_tx_drain_chunk();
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
            if (src_kind > 5u || !modem_udl_lookup_toc(stage_id, &boff, &total_sz, &crc)) {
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

            const ext4_ctx_t     * src_fs    = NULL;
            const f2fs_ro_ctx_t  * src_f2fs  = NULL;
            const f2fs_ro_file_t * src_ffile = NULL;
            const uint8_t        * src_mem   = NULL;
            uint32_t               src_ino   = 0u;
            uint32_t               src_off   = 0u;
            uint32_t               src_lim   = total_sz;
            if (src_kind == 0u) {
                if (!g_modem_ext4.valid || g_modem_bin_ino == 0u) { status = 12u; goto done; }
                src_fs  = &g_modem_ext4;
                src_ino = g_modem_bin_ino;
                src_off = boff;
            } else if (src_kind == 2u) {
                if (g_modem_rfcfg_raw_valid && g_modem_rfcfg_raw_size > 0u) {
                    src_mem = (const uint8_t *)(uintptr_t)MODEM_RFCFG_RAW_BASE;
                    if (g_modem_rfcfg_raw_size <= total_sz) {
                        total_sz = g_modem_rfcfg_raw_size;
                        src_lim  = g_modem_rfcfg_raw_size;
                    }
                } else {
                    if (!g_modem_ext4.valid || g_modem_rfcfg_ino == 0u) { status = 12u; goto done; }
                    src_fs  = &g_modem_ext4;
                    src_ino = g_modem_rfcfg_ino;
                    if (g_modem_rfcfg_size > 0u && g_modem_rfcfg_size <= total_sz) {
                        total_sz = g_modem_rfcfg_size;
                        src_lim  = g_modem_rfcfg_size;
                    }
                }
            } else if (src_kind == 3u) {
                if (g_efs_ext4.valid && g_efs_nv_norm_ino != 0u) {
                    src_fs  = &g_efs_ext4;
                    src_ino = g_efs_nv_norm_ino;
                    if (g_efs_nv_norm_size < src_lim) src_lim = g_efs_nv_norm_size;
                } else if (g_efs_f2fs.valid && g_f2fs_nv_norm.valid) {
                    src_f2fs  = &g_efs_f2fs;
                    src_ffile = &g_f2fs_nv_norm;
                    if (g_f2fs_nv_norm.size < (uint64_t)src_lim) src_lim = (uint32_t)g_f2fs_nv_norm.size;
                }
            } else if (src_kind == 4u) {
                if (g_efs_ext4.valid && g_efs_nv_prot_ino != 0u) {
                    src_fs  = &g_efs_ext4;
                    src_ino = g_efs_nv_prot_ino;
                    if (g_efs_nv_prot_size < src_lim) src_lim = g_efs_nv_prot_size;
                } else if (g_efs_f2fs.valid && g_f2fs_nv_prot.valid) {
                    src_f2fs  = &g_efs_f2fs;
                    src_ffile = &g_f2fs_nv_prot;
                    if (g_f2fs_nv_prot.size < (uint64_t)src_lim) src_lim = (uint32_t)g_f2fs_nv_prot.size;
                }
            } else if (src_kind == 5u) {
                if (g_udata_ext4.valid && g_udata_replay_ino != 0u) {
                    src_fs  = &g_udata_ext4;
                    src_ino = g_udata_replay_ino;
                    if (g_udata_replay_size < src_lim) src_lim = g_udata_replay_size;
                } else if (g_udata_f2fs.valid && g_f2fs_replay.valid) {
                    src_f2fs  = &g_udata_f2fs;
                    src_ffile = &g_f2fs_replay;
                    if (g_f2fs_replay.size < (uint64_t)src_lim) src_lim = (uint32_t)g_f2fs_replay.size;
                }
            }

            if (src_fs && src_ino != 0u) {
                ext4_open_file_cache(&g_modem_file_cache, src_fs, ufs_dma, src_ino);
            }

            uint32_t off = 0u;
            uint32_t last_pct_step = 0u;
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

                if (src_fs && src_ino != 0u && off < src_lim) {
                    uint32_t rd_len = (src_lim - off < chunk) ? (src_lim - off) : chunk;
                    uint32_t got    = ext4_read_cached_bytes(&g_modem_file_cache, ufs_dma,
                                                             src_off + off, &g_modem_udl_frame[24], rd_len);
                    if (src_kind == 0u && got != chunk) {
                        status = 12u;
                        goto done;
                    }
                    if (got < chunk) {
                        memset(&g_modem_udl_frame[24u + got], 0, chunk - got);
                    }
                } else if (src_f2fs && src_ffile && off < src_lim) {
                    uint32_t rd_len = (src_lim - off < chunk) ? (src_lim - off) : chunk;
                    uint32_t got    = f2fs_ro_read_bytes(src_f2fs, src_ffile, ufs_dma,
                                                         (uint64_t)(src_off + off),
                                                         &g_modem_udl_frame[24], rd_len);
                    if (got < chunk) {
                        memset(&g_modem_udl_frame[24u + got], 0, chunk - got);
                    }
                } else if (src_mem && off < src_lim) {
                    uint32_t rd_len = (src_lim - off < chunk) ? (src_lim - off) : chunk;
                    memcpy(&g_modem_udl_frame[24], src_mem + off, rd_len);
                    if (rd_len < chunk) {
                        memset(&g_modem_udl_frame[24u + rd_len], 0, chunk - rd_len);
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
                if (total_sz >= 0x100000u) {
                    uint32_t pct = (uint32_t)(((uint64_t)off * 100ULL) / (uint64_t)total_sz);
                    if (pct > 100u) pct = 100u;
                    if (((chunks & 31u) == 0u) || (off >= total_sz)) {
                        char lbl[28] = "MODEM UDL 00 (MAIN)...";
                        lbl[10] = (char)('0' + ((stage_id / 10u) % 10u));
                        lbl[11] = (char)('0' + (stage_id % 10u));
                        if (stage_id != 3u) lbl[12] = '\0';
                        modem_cell_oled_progress(lbl, pct);
                    }
                    if ((pct / 10u) > last_pct_step) {
                        last_pct_step = pct / 10u;
                        if (g_cell_bringup_active != 0u) {
                            usb_push_str("[CELL-UP]   UDL st="); usb_push_dec((uint64_t)stage_id);
                            usb_push_str(" "); usb_push_dec((uint64_t)pct); usb_push_str("%\n");
                            usb_flush_tx_ms(5u);
                        }
                    }
                }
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

static uint32_t modem_kerneltime_word(uint64_t frq) {
    uint64_t ticks = modem_cntpct_now();
    uint64_t sec   = ticks / frq;
    uint64_t usec  = ((ticks % frq) * 1000000ULL) / frq;
    return ((uint32_t)(sec & 0xFFFu) << 20) | ((uint32_t)(usec & 0xFFFFFu));
}

static uint32_t g_pktproc_dl_done[4] = { 0u, 0u, 0u, 0u };
static uint32_t g_pktproc_ul_tx_cnt  = 0u;
static uint8_t  g_pktproc_io_buf[1600];

static void modem_init_pktproc_dl(void) {
    for (uint32_t q = 0u; q < 4u; q++) g_pktproc_dl_done[q] = 0u;
    if (g_hw.is_qemu_virt) return;
    volatile uint32_t * info = (volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_DL_BASE;
    for (uint32_t i = 0u; i < 1024u; i++) info[i] = 0u;

    /* pktproc_info_v2: num_queues=4 [3:0], desc_mode=1 SKTBUF [5:4], irq_mode=1 [7:6], max_pkt=1584 [23:8] */
    info[0] = 0x00063054u;
    for (uint32_t q = 0u; q < 4u; q++) {
        uint32_t cp_desc = 0x20001000u + q * 0x00008000u; /* 2048 * 16 B = 0x8000 per queue */
        uint32_t cp_buff = 0x20100000u + q * 0x006C0000u;
        volatile uint32_t * d = (volatile uint32_t *)(uintptr_t)(
            MODEM_PKTPROC_DL_BASE + 0x1000ULL + (uint64_t)q * 0x8000ULL);
        for (uint32_t i = 0u; i < 2048u; i++) {
            uint32_t ctl_hi = 0u;
            if (i == 0u)    ctl_hi |= 0x00008000u; /* control[7] HEAD */
            if (i == 2047u) ctl_hi |= 0x00000800u; /* control[3] RINGEND */
            d[i * 4u + 0u] = cp_buff + i * 2048u;  /* cp_data_paddr[31:0] */
            d[i * 4u + 1u] = ctl_hi;
            d[i * 4u + 2u] = 0u;
            d[i * 4u + 3u] = 0u;
        }
        uint32_t base_idx = 1u + q * 5u;
        info[base_idx + 0u] = cp_desc; /* cp_desc_pbase */
        info[base_idx + 1u] = 2048u;   /* num_desc */
        info[base_idx + 2u] = cp_buff; /* cp_buff_pbase */
        info[base_idx + 3u] = 2047u;   /* fore_ptr = num_desc - 1 */
        info[base_idx + 4u] = 0u;      /* rear_ptr = 0 */
    }
    el2_dcache_clean_range(MODEM_PKTPROC_DL_BASE, 0x21000ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
}

static void modem_init_pktproc_ul(uint32_t preserve_cp_hdr) {
    if (!preserve_cp_hdr) g_pktproc_ul_tx_cnt = 0u;
    if (g_hw.is_qemu_virt) return;
    volatile uint32_t * ul_info = (volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_UL_BASE;
    if (!preserve_cp_hdr) {
        for (uint32_t i = 0u; i < 1024u; i++) ul_info[i] = 0u;
        volatile uint32_t * ul_desc = (volatile uint32_t *)(uintptr_t)(MODEM_PKTPROC_UL_BASE + 0x1000ULL);
        for (uint32_t i = 0u; i < (0x14A00u / 4u); i++) ul_desc[i] = 0u;
        ul_info[0] = 2u; /* num_queues = 2 */
        ul_info[1] = 0u;
    } else {
        el2_dcache_civac_range(MODEM_PKTPROC_UL_BASE, 0x1000ULL);
        ul_info[0] = (ul_info[0] & ~0xFu) | 2u; /* preserve end_bit_owner, set num_queues = 2 */
    }
    /* Q0: HIPRIO (1760 * 1024 B) */
    ul_info[2]  = 0x21C01000u; /* cp_desc_pbase */
    ul_info[3]  = 1760u;       /* num_desc */
    ul_info[4]  = 0x21C90000u; /* cp_buff_pbase */
    ul_info[5]  = 0u;          /* fore_ptr */
    ul_info[6]  = 0u;          /* rear_ptr */
    /* Q1: NORM (880 * 2048 B) */
    ul_info[7]  = 0x21C0EC00u; /* cp_desc_pbase = 0x21C01000 + 1760*32 */
    ul_info[8]  = 880u;        /* num_desc */
    ul_info[9]  = 0x21E48000u; /* cp_buff_pbase = 0x21C90000 + 0x1B8000 */
    ul_info[10] = 0u;          /* fore_ptr */
    ul_info[11] = 0u;          /* rear_ptr */
    el2_dcache_clean_range(MODEM_PKTPROC_UL_BASE, preserve_cp_hdr ? 0x1000ULL : 0x15A00ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
}

static void modem_online_handshake(uint32_t timeout_ms) {
    g_guard_subsys = 3u; /* MODEM */
    g_guard_op     = 15u;
    if (timeout_ms == 0u) timeout_ms = 15000u;

    uint32_t status = 0u, phase_mask = 0u;
    uint32_t cp2ap_msg = 0u, cp2ap_st = 0u, gpa5 = 0u;
    uint32_t magic = 0u, mem_acc = 0u, cp_cap0 = 0u, cp_cap1 = 0u;
    uint32_t fmt_rx_h = 0u, raw_rx_h = 0u;
    uint64_t frq = modem_cntfrq_hz();
    uint64_t t0  = modem_cntpct_now();

    if (g_hw.is_qemu_virt) {
        phase_mask = 0x1Fu;
        cp2ap_msg  = 0x00C8u;
        cp2ap_st   = 0x0020u;
        gpa5       = 0x07u;
        magic      = 0x000000AAu;
        mem_acc    = 1u;
    } else {
        volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
        uint64_t ticks = (frq / 1000ULL) * (uint64_t)timeout_ms;

        while (1) {
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
            magic     = ipc[0x0000u / 4u];
            cp2ap_msg = ipc[0x0804u / 4u];
            if (magic == 0xDEADDEADu) { phase_mask |= 0x20u; status = 3u; goto online_done; }
            if (cp2ap_msg == 0x00C1u || cp2ap_msg == 0x00C8u) break;
            if ((modem_cntpct_now() - t0) >= ticks) { status = 1u; goto online_done; }
            (void)el2_delay_ms(1ULL);
        }

        if (cp2ap_msg == 0x00C1u) {
            phase_mask |= 0x01u;
            modem_init_pktproc_dl();
            modem_init_pktproc_ul(0u);
            ipc[0x00A0u / 4u] = 0x00000003u; /* AP_CAP_0_PKTPROC_UL_BIT | AP_CAP_0_CH_EXTENSION_BIT */
            ipc[0x00A8u / 4u] = 0u;          /* ap_capability[1] = 0 */
            ipc[0x0824u / 4u] = modem_kerneltime_word(frq); /* ap2cp_kerneltime */
            ipc[0x0800u / 4u] = 0x00CDu; /* CMD_PIF_INIT_DONE */
            el2_dcache_clean_range(MODEM_IPC_BASE, 0x1000ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");
            (void)silo_modem_write_bar0(0u, 0x00010000u);
            (void)silo_modem_read_bar0(0u);
            phase_mask |= 0x02u;

            uint64_t t1 = modem_cntpct_now();
            while (1) {
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
                magic     = ipc[0x0000u / 4u];
                cp2ap_msg = ipc[0x0804u / 4u];
                if (magic == 0xDEADDEADu) { phase_mask |= 0x20u; status = 3u; goto online_done; }
                if (cp2ap_msg == 0x00C8u) break;
                if ((modem_cntpct_now() - t1) >= ticks) { status = 2u; goto online_done; }
                (void)el2_delay_ms(1ULL);
            }
        }

        if (cp2ap_msg == 0x00C8u) {
            phase_mask |= 0x04u;
            modem_init_pktproc_ul(1u); /* preserve CP end_bit_owner & cp_quota */
            /* init_legacy_link (link_device_memory_legacy.c:236-261) */
            ipc[0x0000u / 4u] = 0u;
            ipc[0x0004u / 4u] = 0u;
            for (uint32_t off = 0x08u; off <= 0x24u; off += 4u) ipc[off / 4u] = 0u;
            g_modem_udl_frame_seq = 0u;
            g_modem_udl_ch_seq    = 0u;
            g_modem_fmt_frame_seq = 0u;
            g_modem_fmt_ch_seq    = 0u;
            el2_dcache_clean_range(MODEM_IPC_BASE, 0x1000ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");

            ipc[0x0000u / 4u] = 0x000000AAu; /* MEM_IPC_MAGIC */
            ipc[0x0004u / 4u] = 1u;          /* mem_access = 1 */
            ipc[0x0808u / 4u] = (1u << 5) | (1u << 14); /* PDA_ACTIVE=1 | ds_det=1 */
            ipc[0x0824u / 4u] = modem_kerneltime_word(frq); /* ap2cp_kerneltime */
            ipc[0x0800u / 4u] = 0x00C2u;     /* CMD_INIT_END */
            el2_dcache_clean_range(MODEM_IPC_BASE, 0x1000ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");
            (void)silo_modem_write_bar0(0u, 0x00010000u);
            (void)silo_modem_read_bar0(0u);
            phase_mask |= 0x08u;

            uint64_t t2 = modem_cntpct_now();
            uint64_t settle_ticks = (frq / 1000ULL) * 200ULL;
            uint64_t act_ticks    = (frq / 1000ULL) * 1000ULL;
            while (1) {
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
                magic = ipc[0x0000u / 4u];
                gpa5  = (uint32_t)((silo_modem_probe_sim_det() >> 8) & 0x7u);
                if (magic == 0xDEADDEADu) { phase_mask |= 0x20u; status = 3u; goto online_done; }
                uint64_t dt = modem_cntpct_now() - t2;
                if ((gpa5 & 0x4u) != 0u && dt >= settle_ticks) { phase_mask |= 0x10u; break; }
                if (dt >= act_ticks) break;
                (void)el2_delay_ms(1ULL);
            }
        }
    }

online_done:
    if (!g_hw.is_qemu_virt) {
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
        const volatile uint32_t * ipc = (const volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
        magic     = ipc[0x0000u / 4u];
        mem_acc   = ipc[0x0004u / 4u];
        fmt_rx_h  = ipc[0x0010u / 4u];
        raw_rx_h  = ipc[0x0020u / 4u];
        cp2ap_msg = ipc[0x0804u / 4u];
        cp2ap_st  = ipc[0x080Cu / 4u];
        cp_cap0   = ipc[0x00A4u / 4u];
        cp_cap1   = ipc[0x00ACu / 4u];
        gpa5      = (uint32_t)((silo_modem_probe_sim_det() >> 8) & 0x7u);
        if ((gpa5 & 0x4u) != 0u) phase_mask |= 0x10u;
    }
    uint64_t elapsed_ms = ((modem_cntpct_now() - t0) * 1000ULL) / frq;
    uint32_t reply[12] = {
        status, phase_mask, cp2ap_msg, cp2ap_st, gpa5, magic, mem_acc,
        cp_cap0, cp_cap1, fmt_rx_h, raw_rx_h, (uint32_t)elapsed_ms
    };
    for (uint32_t i = 0u; i < 12u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], reply[i]);
}

static uint32_t g_cfg_airplane            = 0u;
static uint32_t g_cfg_lockdown            = 0u;
static uint32_t g_cfg_dev_trap            = 0u;
static uint32_t g_settings_page           = 0u; /* 0=Home, 1=WiFi, 2=Cell, 3=Vault/Beeper/SIP, 4=Sec&Dev */
static uint32_t g_settings_prev_btn       = 0xFFu;
static uint64_t g_shield_seed             = 0ULL;
static volatile uint64_t g_shield_canaries[9];
static uint64_t g_shield_text_golden      = 0ULL;
static uint64_t g_shield_text_acc         = 0ULL;
static uint32_t g_shield_text_word_idx    = 0u;
static uint32_t g_shield_text_word_total  = 0u;
static uint32_t g_shield_canary_checks    = 0u;
static uint32_t g_shield_text_checks      = 0u;
static uint32_t g_shield_trip_count       = 0u;
static uint32_t g_shield_last_trip_code   = 0u;
static uint32_t g_shield_tripped          = 0u;
static uint32_t g_shield_canary_bad_mask  = 0u;
static uint32_t g_shield_blocked_ch_id    = 0u;
static uint32_t g_s2mpu_modem_state       = 1u;
static uint32_t g_s2mpu_wifi_state        = 1u;
static uint32_t g_s2mpu_cam_state         = 0u;
static uint32_t g_s2mpu_usb_state         = 3u;
static uint32_t g_s2mpu_disp_state        = 3u;

#define SILO_SET_F_AIRPLANE  (1u << 0)
#define SILO_SET_F_WIFI      (1u << 1)
#define SILO_SET_F_CELL      (1u << 2)
#define SILO_SET_F_LOCKDOWN  (1u << 3)
#define SILO_SET_F_TRIPPED   (1u << 4)
#define SILO_SET_F_DEV_USB   (1u << 5)
#define SILO_SET_F_VAULT_OPN (1u << 6)

static void shield_execute_plan(uint32_t offender, uint64_t poll, uint32_t is_tripwire);

/* Exchange a live legacy FMT (is_raw=0) or RAW (is_raw=1) Exynos IPC frame over SHMEM_IPC.
 * Request: g_net_rx_buf[8..15] = <II (timeout_ms, ch_id_flags), [16..16+tx_len-1] = payload.
 * Reply: 32 B header (status, rx_flen, copy_len, tx_h, tx_t, rx_h, rx_t, cp2ap_msg) + copied frame. */
static uint64_t modem_ipc_ring_xchg(uint32_t is_raw, uint32_t seq, uint32_t plen) {
    g_guard_subsys = 3u; /* MODEM */
    g_guard_op     = is_raw ? 17u : 16u;
    uint32_t timeout_ms  = (plen >= 4u) ? le32_read(&g_net_rx_buf[8]) : 1000u;
    uint32_t ch_id_flags = (plen >= 8u) ? le32_read(&g_net_rx_buf[12]) : 0u;
    if (timeout_ms == 0u) timeout_ms = 1000u;
    uint32_t ch_id     = ch_id_flags & 0xFFu;
    if (ch_id == 0u) ch_id = is_raw ? 10u : 245u;
    uint32_t ap2cp_irq = (ch_id_flags >> 8) & 0xFFFFu;
    if (ap2cp_irq == 0u) ap2cp_irq = is_raw ? 0x0081u : 0x0082u;
    uint32_t skip_sig  = (!is_raw && ((ch_id_flags >> 24) & 1u)) ? 1u : 0u;
    uint32_t tx_len    = (plen > 8u) ? (plen - 8u) : 0u;

    uint32_t status = 1u, rx_flen = 0u, copy_len = 0u;
    uint32_t tx_h = 0u, tx_t = 0u, rx_h = 0u, rx_t = 0u, cp2ap_msg = 0u;

    if (!g_hw.is_qemu_virt) {
        uint64_t ht_off  = is_raw ? 0x18ULL : 0x08ULL;
        uint64_t tx_buff = is_raw ? MODEM_RAW_TXQ_BUFF : MODEM_FMT_TXQ_BUFF;
        uint32_t tx_sz   = is_raw ? MODEM_RAW_TXQ_SIZE : MODEM_FMT_TXQ_SIZE;
        uint64_t rx_buff = is_raw ? MODEM_RAW_RXQ_BUFF : MODEM_FMT_RXQ_BUFF;
        uint32_t rx_sz   = is_raw ? MODEM_RAW_RXQ_SIZE : MODEM_FMT_RXQ_SIZE;
        volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
        uint64_t frq   = modem_cntfrq_hz();
        uint64_t ticks = (frq / 1000ULL) * (uint64_t)timeout_ms;
        uint64_t t0    = modem_cntpct_now();

        if (g_cfg_lockdown != 0u && !is_raw &&
            !silo_shield_modem_chan_allowed(ch_id, 0u, g_cfg_cell_en)) {
            g_shield_blocked_ch_id = ch_id;
            shield_execute_plan(0x80u, 0ULL, 0u);
            status = 3u;
            goto xchg_read_state;
        }

        if (tx_len > 0u) {
            if (tx_len > 1384u) {
                status = 2u; /* BAD_ARG */
                goto xchg_read_state;
            }
            uint16_t fseq = is_raw ? ++g_modem_udl_frame_seq : ++g_modem_fmt_frame_seq;
            uint8_t  cseq = is_raw ? ++g_modem_udl_ch_seq    : ++g_modem_fmt_ch_seq;
            uint32_t flen = 12u + tx_len;
            uint32_t pad  = silo_modem_udl_pad8(flen);
            uint32_t tot  = flen + pad;

            u16_write_le(&g_modem_udl_frame[0], 0xABCDu);
            u16_write_le(&g_modem_udl_frame[2], fseq);
            u16_write_le(&g_modem_udl_frame[4], 0xC000u);
            u16_write_le(&g_modem_udl_frame[6], (uint16_t)flen);
            g_modem_udl_frame[8]  = (uint8_t)ch_id;
            g_modem_udl_frame[9]  = cseq;
            g_modem_udl_frame[10] = 0u;
            g_modem_udl_frame[11] = 0u;
            for (uint32_t i = 0u; i < tx_len; i++) g_modem_udl_frame[12u + i] = g_net_rx_buf[16u + i];
            for (uint32_t i = 0u; i < pad; i++) g_modem_udl_frame[flen + i] = 0u;

            while (1) {
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                tx_h = ipc[(ht_off + 0u) / 4u];
                tx_t = ipc[(ht_off + 4u) / 4u];
                if (silo_modem_udl_circ_space(tx_sz, tx_h, tx_t) >= tot) break;
                if ((modem_cntpct_now() - t0) >= ticks) { status = 4u; goto xchg_read_state; }
                (void)el2_delay_ms(1ULL);
            }

            modem_udl_ring_copy_in(tx_buff, tx_sz, tx_h, g_modem_udl_frame, tot);
            __asm__ __volatile__("dsb sy" ::: "memory");
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            ipc[(ht_off + 0u) / 4u] = silo_modem_udl_circ_advance(tx_sz, tx_h, tot);
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            el2_dcache_civac_range(MODEM_IPC_BASE + 0x0800ULL, 0x40ULL);
            ipc[0x0800u / 4u]       = ap2cp_irq;
            el2_dcache_civac_range(MODEM_IPC_BASE + 0x0800ULL, 0x40ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");
            (void)silo_modem_write_bar0(0u, 0x00010000u);
            (void)silo_modem_read_bar0(0u);
        }

        uint32_t usage = 0u;
        for (uint32_t drop = 0u; drop < 256u; drop++) {
            while (1) {
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
                rx_h  = ipc[(ht_off + 8u) / 4u];
                rx_t  = ipc[(ht_off + 12u) / 4u];
                usage = silo_modem_udl_circ_usage(rx_sz, rx_h, rx_t);
                if (usage >= 12u) break;
                if ((modem_cntpct_now() - t0) >= ticks) { status = 1u; goto xchg_read_state; }
                (void)el2_delay_ms(1ULL);
            }

            uint8_t hdr[12];
            modem_udl_ring_copy_out(rx_buff, rx_sz, rx_t, hdr, 12u);
            uint16_t sync = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
            uint16_t flen = (uint16_t)hdr[6] | ((uint16_t)hdr[7] << 8);
            if (sync != 0xABCDu || flen < 12u || (uint32_t)flen > rx_sz) {
                rx_flen = le32_read(&hdr[0]);
                status  = 3u; /* BAD_FRAME */
                goto xchg_read_state;
            }
            rx_flen = (uint32_t)flen;
            uint32_t tot = rx_flen + silo_modem_udl_pad8(rx_flen);
            while (usage < tot) {
                if ((modem_cntpct_now() - t0) >= ticks) { status = 1u; goto xchg_read_state; }
                (void)el2_delay_ms(1ULL);
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                rx_h  = ipc[(ht_off + 8u) / 4u];
                rx_t  = ipc[(ht_off + 12u) / 4u];
                usage = silo_modem_udl_circ_usage(rx_sz, rx_h, rx_t);
            }

            if (skip_sig && rx_flen >= 20u && (hdr[8] == 245u || hdr[8] == 246u)) {
                uint8_t rcm_hdr[8];
                modem_udl_ring_copy_out(rx_buff, rx_sz, (rx_t + 12u) % rx_sz, rcm_hdr, 8u);
                uint16_t rcm_id = (uint16_t)rcm_hdr[2] | ((uint16_t)rcm_hdr[3] << 8);
                if (rcm_hdr[0] == 2u && rcm_id == 0x0906u) {
                    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                    ipc[(ht_off + 12u) / 4u] = silo_modem_udl_circ_advance(rx_sz, rx_t, tot);
                    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                    __asm__ __volatile__("dsb sy" ::: "memory");
                    continue;
                }
            }

            copy_len = (rx_flen <= 1280u) ? rx_flen : 1280u;
            modem_udl_ring_copy_out(rx_buff, rx_sz, rx_t, &g_net_tx_buf[8u + 32u], copy_len);
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            ipc[(ht_off + 12u) / 4u] = silo_modem_udl_circ_advance(rx_sz, rx_t, tot);
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");
            status = 0u;
            break;
        }

xchg_read_state:
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
        tx_h      = ipc[(ht_off + 0u) / 4u];
        tx_t      = ipc[(ht_off + 4u) / 4u];
        rx_h      = ipc[(ht_off + 8u) / 4u];
        rx_t      = ipc[(ht_off + 12u) / 4u];
        cp2ap_msg = ipc[0x0804u / 4u];
    }

    uint32_t meta[8] = { status, rx_flen, copy_len, tx_h, tx_t, rx_h, rx_t, cp2ap_msg };
    for (uint32_t i = 0u; i < 8u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], meta[i]);
    return modem_smd1_build_raw_ack(is_raw ? 0x91u : 0x90u, seq, 32u + copy_len);
}

static uint16_t pktproc_rfc1071_be(const uint8_t * data, uint32_t len) {
    uint32_t acc = 0u;
    for (uint32_t i = 0u; i + 1u < len; i += 2u) {
        acc += ((uint32_t)data[i] << 8) | (uint32_t)data[i + 1u];
    }
    if (len & 1u) acc += (uint32_t)data[len - 1u] << 8;
    acc = (acc & 0xFFFFu) + (acc >> 16);
    acc = (acc & 0xFFFFu) + (acc >> 16);
    return (uint16_t)(~acc & 0xFFFFu);
}

static uint64_t modem_pktproc_info_ack(uint32_t seq) {
    g_guard_subsys = 3u; /* MODEM */
    g_guard_op     = 18u;
    uint32_t words[38];
    for (uint32_t i = 0u; i < 38u; i++) words[i] = 0u;

    if (g_hw.is_qemu_virt) {
        words[0] = 0x00063054u;
        for (uint32_t q = 0u; q < 4u; q++) {
            uint32_t bi = 1u + q * 5u;
            words[bi + 0u] = 0x20001000u + q * 0x00008000u;
            words[bi + 1u] = 2048u;
            words[bi + 2u] = 0x20100000u + q * 0x006C0000u;
            words[bi + 3u] = 2047u;
            words[bi + 4u] = 0u;
            words[21u + q] = g_pktproc_dl_done[q];
        }
        words[25] = 2u;
        words[26] = 0u;
        words[27] = 0x21C01000u; words[28] = 1760u; words[29] = 0x21C90000u; words[30] = g_pktproc_ul_tx_cnt; words[31] = 0u;
        words[32] = 0x21C0EC00u; words[33] = 880u;  words[34] = 0x21E48000u; words[35] = 0u; words[36] = 0u;
        words[37] = 0u;
    } else {
        el2_dcache_civac_range(MODEM_PKTPROC_DL_BASE, 0x1000ULL);
        el2_dcache_civac_range(MODEM_PKTPROC_UL_BASE, 0x1000ULL);
        const volatile uint32_t * dl_info = (const volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_DL_BASE;
        const volatile uint32_t * ul_info = (const volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_UL_BASE;
        words[0] = dl_info[0];
        for (uint32_t i = 0u; i < 20u; i++) words[1u + i] = dl_info[1u + i];
        for (uint32_t q = 0u; q < 4u; q++)  words[21u + q] = g_pktproc_dl_done[q];
        for (uint32_t i = 0u; i < 12u; i++) words[25u + i] = ul_info[i];
        words[37] = el2_hw_read32(0x12092000ULL);
    }

    for (uint32_t i = 0u; i < 38u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], words[i]);
    return modem_smd1_build_raw_ack(0x92u, seq, 152u);
}

static uint32_t modem_pktproc_tx_raw(
    uint32_t ch_id, uint32_t q_idx, uint32_t pad_en,
    const uint8_t * pkt, uint32_t pkt_len,
    uint32_t * out_fore, uint32_t * out_rear, uint32_t * out_end_owner)
{
    g_guard_subsys = 3u;
    g_guard_op     = 19u;
    uint32_t fore = 0u, rear = 0u, end_owner = 0u;
    if (out_fore)      *out_fore      = 0u;
    if (out_rear)      *out_rear      = 0u;
    if (out_end_owner) *out_end_owner = 0u;

    if (!pkt || q_idx > 1u || ch_id > 255u || pkt_len < 20u || pkt_len > (q_idx == 0u ? 948u : 1584u)) {
        return 1u; /* BAD_ARGS */
    }

    if (g_hw.is_qemu_virt) {
        uint64_t dr = silo_modem_pktproc_build_ul_desc(q_idx, 0u, pkt_len, ch_id, 0u, pad_en);
        if (!(dr >> 63)) return 4u;
        if (out_fore) *out_fore = 1u;
        g_pktproc_ul_tx_cnt++;
        return 0u;
    }

    volatile uint32_t * ipc     = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    volatile uint32_t * ul_info = (volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_UL_BASE;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    if (ipc[0] != 0x000000AAu) return 3u; /* CP_CRASH_OR_OFFLINE */

    el2_dcache_civac_range(MODEM_PKTPROC_UL_BASE, 0x1000ULL);
    end_owner         = (ul_info[0] >> 24) & 1u;
    uint32_t q_base   = (q_idx == 0u) ? 2u : 7u;
    uint32_t num_desc = ul_info[q_base + 1u];
    fore              = ul_info[q_base + 3u];
    rear              = ul_info[q_base + 4u];
    if (out_fore)      *out_fore      = fore;
    if (out_rear)      *out_rear      = rear;
    if (out_end_owner) *out_end_owner = end_owner;

    uint32_t exp_nd = (q_idx == 0u) ? 1760u : 880u;
    if (num_desc != exp_nd || fore >= num_desc || rear >= num_desc) return 3u;

    uint32_t next_fore = (fore + 1u) % num_desc;
    if (next_fore == rear) return 2u; /* RING_FULL */

    uint64_t dr = silo_modem_pktproc_build_ul_desc(q_idx, fore, pkt_len, ch_id, end_owner, pad_en);
    if (!(dr >> 63)) return 4u; /* LEAN_DESC_FAIL */

    uint8_t desc32[32];
    for (uint32_t i = 0u; i < 32u; i++) desc32[i] = g_net_tx_buf[i];

    uint64_t slot_sz = (q_idx == 0u) ? 1024ULL : 2048ULL;
    uint64_t buff_ap = MODEM_PKTPROC_UL_BASE + ((q_idx == 0u) ? 0x00090000ULL : 0x00248000ULL)
                     + (uint64_t)fore * slot_sz;
    volatile uint8_t * dst_pkt = (volatile uint8_t *)(uintptr_t)buff_ap;
    for (uint32_t i = 0u; i < pkt_len; i++) dst_pkt[i] = pkt[i];
    uint32_t pad_bytes = pad_en ? 76u : 0u;
    for (uint32_t i = 0u; i < pad_bytes; i++) dst_pkt[pkt_len + i] = 0u;

    uint64_t b_cbase = buff_ap & ~63ULL;
    uint64_t b_cend  = (buff_ap + (uint64_t)(pkt_len + pad_bytes) + 63ULL) & ~63ULL;
    el2_dcache_clean_range(b_cbase, b_cend - b_cbase);

    uint64_t desc_ap = MODEM_PKTPROC_UL_BASE + ((q_idx == 0u) ? 0x1000ULL : 0xEC00ULL)
                     + (uint64_t)fore * 32ULL;
    volatile uint32_t * dst_desc = (volatile uint32_t *)(uintptr_t)desc_ap;
    for (uint32_t i = 0u; i < 8u; i++) dst_desc[i] = le32_read(&desc32[i * 4u]);

    uint64_t d_cbase = desc_ap & ~63ULL;
    uint64_t d_cend  = (desc_ap + 32ULL + 63ULL) & ~63ULL;
    el2_dcache_clean_range(d_cbase, d_cend - d_cbase);
    __asm__ __volatile__("dsb sy" ::: "memory");

    ul_info[q_base + 3u] = next_fore;
    el2_dcache_clean_range(MODEM_PKTPROC_UL_BASE, 0x1000ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");

    el2_dcache_civac_range(MODEM_IPC_BASE + 0x0800ULL, 0x40ULL);
    ipc[0x0800u / 4u] = 0x0081u; /* mask2int(MASK_SEND_DATA) = 0x0080 | 0x0001 */
    el2_dcache_civac_range(MODEM_IPC_BASE + 0x0800ULL, 0x40ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
    (void)silo_modem_write_bar0(0u, 0x00010000u);
    (void)silo_modem_read_bar0(0u);

    if (out_fore) *out_fore = next_fore;
    g_pktproc_ul_tx_cnt++;
    return 0u;
}

static uint32_t modem_pktproc_rx_raw(
    uint32_t q_mask, uint32_t timeout_ms, uint8_t * out_pkt, uint32_t max_copy,
    uint32_t * out_q, uint32_t * out_ch, uint32_t * out_pkt_len,
    uint32_t * out_copy_len, uint32_t * out_dl_status,
    uint32_t * out_fore, uint32_t * out_rear)
{
    g_guard_subsys = 3u;
    g_guard_op     = 20u;
    if (out_q)         *out_q         = 0u;
    if (out_ch)        *out_ch        = 0u;
    if (out_pkt_len)   *out_pkt_len   = 0u;
    if (out_copy_len)  *out_copy_len  = 0u;
    if (out_dl_status) *out_dl_status = 0u;
    if (out_fore)      *out_fore      = g_hw.is_qemu_virt ? 2047u : 0u;
    if (out_rear)      *out_rear      = 0u;
    if (q_mask == 0u) q_mask = 0xFu;
    if (timeout_ms > 10000u) timeout_ms = 10000u;

    if (g_hw.is_qemu_virt) return 1u; /* RX_EMPTY_TMO */

    volatile uint32_t * ipc     = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    volatile uint32_t * dl_info = (volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_DL_BASE;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    if (ipc[0] == 0xDEADDEADu) return 3u; /* CP_CRASH */

    uint64_t frq   = modem_cntfrq_hz();
    uint64_t ticks = (frq / 1000ULL) * (uint64_t)timeout_ms;
    uint64_t t0    = modem_cntpct_now();

    while (1) {
        el2_dcache_civac_range(MODEM_PKTPROC_DL_BASE, 0x1000ULL);
        for (uint32_t q = 0u; q < 4u; q++) {
            if (!(q_mask & (1u << q))) continue;
            uint32_t q_off    = 1u + q * 5u;
            uint32_t num_desc = dl_info[q_off + 1u];
            uint32_t fore     = dl_info[q_off + 3u];
            uint32_t rear     = dl_info[q_off + 4u];
            if (num_desc != 2048u || rear >= 2048u) continue;
            if (g_pktproc_dl_done[q] == rear) continue;

            uint32_t idx     = g_pktproc_dl_done[q] & 2047u;
            uint64_t desc_ap = MODEM_PKTPROC_DL_BASE + 0x1000ULL
                             + (uint64_t)q * 0x8000ULL + (uint64_t)idx * 16ULL;
            uint64_t dcbase  = desc_ap & ~63ULL;
            uint64_t dclen   = ((desc_ap + 16ULL + 63ULL) & ~63ULL) - dcbase;
            el2_dcache_civac_range(dcbase, dclen);

            const volatile uint8_t * src_desc = (const volatile uint8_t *)(uintptr_t)desc_ap;
            for (uint32_t i = 0u; i < 16u; i++) g_net_rx_buf[i] = src_desc[i];

            uint64_t pr       = silo_modem_pktproc_parse_dl_desc(q);
            uint32_t pkt_len  = 0u, copy_len = 0u, ch_id = 0u, dl_st = 0u;
            if ((pr >> 63) != 0ULL) {
                uint32_t buff_off = (uint32_t)(pr & 0xFFFFFFULL);
                pkt_len           = (uint32_t)((pr >> 24) & 0xFFFFULL);
                ch_id             = (uint32_t)((pr >> 40) & 0xFFULL);
                dl_st             = (uint32_t)((pr >> 48) & 0xFFULL);
                uint64_t pkt_ap   = MODEM_PKTPROC_DL_BASE + 0x100000ULL
                                  + (uint64_t)q * 0x006C0000ULL + (uint64_t)buff_off;
                uint64_t pcbase   = pkt_ap & ~63ULL;
                uint64_t pclen    = ((pkt_ap + (uint64_t)pkt_len + 63ULL) & ~63ULL) - pcbase;
                el2_dcache_civac_range(pcbase, pclen);
                copy_len = (pkt_len <= max_copy) ? pkt_len : max_copy;
                if (out_pkt && copy_len > 0u) {
                    const volatile uint8_t * src_pkt = (const volatile uint8_t *)(uintptr_t)pkt_ap;
                    for (uint32_t i = 0u; i < copy_len; i++) out_pkt[i] = src_pkt[i];
                }
            }

            uint64_t br = silo_modem_pktproc_build_dl_desc(q, idx);
            if ((br >> 63) != 0ULL) {
                volatile uint32_t * dst_desc = (volatile uint32_t *)(uintptr_t)desc_ap;
                for (uint32_t i = 0u; i < 4u; i++) dst_desc[i] = le32_read(&g_net_tx_buf[i * 4u]);
                el2_dcache_clean_range(dcbase, dclen);
            }
            __asm__ __volatile__("dsb sy" ::: "memory");

            g_pktproc_dl_done[q] = (idx + 1u) & 2047u;
            uint32_t new_fore    = (fore + 1u) & 2047u;
            dl_info[q_off + 3u]  = new_fore;
            el2_dcache_clean_range(MODEM_PKTPROC_DL_BASE, 0x1000ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");

            if (out_q)         *out_q         = q;
            if (out_ch)        *out_ch        = ch_id;
            if (out_pkt_len)   *out_pkt_len   = pkt_len;
            if (out_copy_len)  *out_copy_len  = copy_len;
            if (out_dl_status) *out_dl_status = dl_st;
            if (out_fore)      *out_fore      = new_fore;
            if (out_rear)      *out_rear      = rear;
            return (pr >> 63) ? 0u : 2u; /* OK or BAD_DESC */
        }
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        if (ipc[0] == 0xDEADDEADu) return 3u;
        if ((modem_cntpct_now() - t0) >= ticks) break;
        (void)el2_delay_ms(1ULL);
    }

    el2_dcache_civac_range(MODEM_PKTPROC_DL_BASE, 0x1000ULL);
    if (out_fore) *out_fore = dl_info[1u + 3u];
    if (out_rear) *out_rear = dl_info[1u + 4u];
    return 1u; /* RX_EMPTY_TMO */
}

/* Poll SHMEM_IPC RAW_RXQ (ht_off=0x18) for a Layer-3 packet on `want_ch` (0 = any ch).
 * Pops every frame, strips the 12 B Exynos 0xABCD link header, and returns 0 on match,
 * 1 on timeout, 3 on CP crash (0xDEADDEAD). */
static uint32_t modem_raw_rx_poll_ch(
    uint32_t want_ch, uint32_t timeout_ms,
    uint8_t * out_pkt, uint32_t max_copy,
    uint32_t * out_ch, uint32_t * out_pkt_len, uint32_t * out_copy_len)
{
    if (out_ch)       *out_ch       = 0u;
    if (out_pkt_len)  *out_pkt_len  = 0u;
    if (out_copy_len) *out_copy_len = 0u;
    if (g_hw.is_qemu_virt) return 1u;

    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    uint64_t frq   = modem_cntfrq_hz();
    uint64_t ticks = (frq / 1000ULL) * (uint64_t)(timeout_ms ? timeout_ms : 1u);
    uint64_t t0    = modem_cntpct_now();

    for (uint32_t iter = 0u; iter < 512u; iter++) {
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        if (ipc[0] == 0xDEADDEADu) return 3u;
        uint32_t rx_h  = ipc[0x20u / 4u];
        uint32_t rx_t  = ipc[0x24u / 4u];
        uint32_t usage = silo_modem_udl_circ_usage(MODEM_RAW_RXQ_SIZE, rx_h, rx_t);
        if (usage >= 12u) {
            uint8_t hdr[12];
            modem_udl_ring_copy_out(MODEM_RAW_RXQ_BUFF, MODEM_RAW_RXQ_SIZE, rx_t, hdr, 12u);
            uint16_t sync = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
            uint16_t flen = (uint16_t)hdr[6] | ((uint16_t)hdr[7] << 8);
            if (sync != 0xABCDu || flen < 12u || (uint32_t)flen > MODEM_RAW_RXQ_SIZE) {
                return 2u;
            }
            uint32_t tot = (uint32_t)flen + silo_modem_udl_pad8((uint32_t)flen);
            while (usage < tot) {
                if ((modem_cntpct_now() - t0) >= ticks) return 1u;
                (void)el2_delay_ms(1ULL);
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                if (ipc[0] == 0xDEADDEADu) return 3u;
                rx_h  = ipc[0x20u / 4u];
                rx_t  = ipc[0x24u / 4u];
                usage = silo_modem_udl_circ_usage(MODEM_RAW_RXQ_SIZE, rx_h, rx_t);
            }
            uint32_t ch   = (uint32_t)hdr[8];
            uint32_t plen = (uint32_t)flen - 12u;
            uint32_t copy = (plen <= max_copy) ? plen : max_copy;
            if ((want_ch == 0u || ch == want_ch) && plen > 0u && out_pkt && copy > 0u) {
                modem_udl_ring_copy_out(MODEM_RAW_RXQ_BUFF, MODEM_RAW_RXQ_SIZE,
                                        (rx_t + 12u) % MODEM_RAW_RXQ_SIZE, out_pkt, copy);
            }
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            ipc[0x24u / 4u] = silo_modem_udl_circ_advance(MODEM_RAW_RXQ_SIZE, rx_t, tot);
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            __asm__ __volatile__("dsb sy" ::: "memory");
            if ((want_ch == 0u || ch == want_ch) && plen > 0u) {
                if (out_ch)       *out_ch       = ch;
                if (out_pkt_len)  *out_pkt_len  = plen;
                if (out_copy_len) *out_copy_len = copy;
                return 0u;
            }
            continue;
        }
        if ((modem_cntpct_now() - t0) >= ticks) break;
        (void)el2_delay_ms(1ULL);
    }
    return 1u;
}

static uint32_t g_cell_seen_4601      = 0u;
static uint32_t g_cell_seen_4601_mask = 0u; /* bit 0 = ch 245 (Slot 0), bit 1 = ch 246 (Slot 1) */

static void modem_fmt_drain_ind(uint32_t duration_ms, uint32_t quiet_ms) {
    if (g_hw.is_qemu_virt) return;
    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    uint64_t frq      = modem_cntfrq_hz();
    uint64_t t0       = modem_cntpct_now();
    uint64_t t_last   = t0;
    uint64_t dur_tk   = (frq / 1000ULL) * (uint64_t)duration_ms;
    uint64_t quiet_tk = (frq / 1000ULL) * (uint64_t)quiet_ms;
    while (1) {
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        if (ipc[0] == 0xDEADDEADu) return;
        if (((silo_modem_probe_sim_det() >> 8) & 0x4u) == 0u) return;
        uint32_t rx_h  = ipc[0x10u / 4u];
        uint32_t rx_t  = ipc[0x14u / 4u];
        uint32_t usage = silo_modem_udl_circ_usage(MODEM_FMT_RXQ_SIZE, rx_h, rx_t);
        if (usage >= 12u) {
            uint8_t hdr[12];
            modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE, rx_t, hdr, 12u);
            uint16_t sync = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
            uint16_t flen = (uint16_t)hdr[6] | ((uint16_t)hdr[7] << 8);
            if (sync != 0xABCDu || flen < 12u || (uint32_t)flen > MODEM_FMT_RXQ_SIZE) return;
            uint32_t tot = (uint32_t)flen + silo_modem_udl_pad8((uint32_t)flen);
            if (usage >= tot) {
                if (flen >= 20u && flen <= 1400u && (hdr[8] == 245u || hdr[8] == 246u)) {
                    uint8_t rcm[12];
                    uint32_t rcm_len_cp = (flen >= 24u) ? 12u : 8u;
                    modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE,
                                            (rx_t + 12u) % MODEM_FMT_RXQ_SIZE, rcm, rcm_len_cp);
                    uint16_t rmid = (uint16_t)rcm[2] | ((uint16_t)rcm[3] << 8);
                    if (rcm[0] == 2u && rmid == 0x4601u) {
                        g_cell_seen_4601_mask |= (hdr[8] == 245u) ? 1u : 2u;
                        if (hdr[8] == ((g_cfg_cell_slot == 0u) ? 245u : 246u)) g_cell_seen_4601 = 1u;
                    } else if (flen >= 24u && rcm[0] == 2u && rmid == 0x0905u) {
                        modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE, rx_t, g_net_rx_buf, flen);
                        silo_nitz_capture_buf(flen);
                    }
                }
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                ipc[0x14u / 4u] = silo_modem_udl_circ_advance(MODEM_FMT_RXQ_SIZE, rx_t, tot);
                el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
                __asm__ __volatile__("dsb sy" ::: "memory");
                t_last = modem_cntpct_now();
                continue;
            }
        }
        uint64_t now = modem_cntpct_now();
        if ((now - t0) >= dur_tk || (quiet_ms > 0u && (now - t_last) >= quiet_tk)) break;
        usb_flush_tx_ms(2u);
        (void)el2_delay_ms(5ULL);
    }
}

/* Send a prebuilt 24 B-header SIT frame (`g_net_tx_buf[0..flen-1]`) on FMT `ch_id` (245/246)
 * and wait for the matching RCM RESP (`rtype=1, msg_id==want_msg_id, token==want_token`). */
static uint32_t modem_fmt_send_and_wait(
    uint32_t ch_id, uint32_t want_msg_id, uint32_t want_token,
    const uint8_t * frame, uint32_t flen, uint32_t timeout_ms,
    uint8_t * out_rx, uint32_t max_rx, uint32_t * out_rx_len)
{
    if (out_rx_len) *out_rx_len = 0u;
    if (g_hw.is_qemu_virt || !frame || flen < 24u || flen > 1400u) return 2u;

    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    if (ipc[0] == 0xDEADDEADu) return 3u;
    if (((silo_modem_probe_sim_det() >> 8) & 0x4u) == 0u) return 6u;
    uint64_t frq   = modem_cntfrq_hz();
    uint64_t ticks = (frq / 1000ULL) * (uint64_t)(timeout_ms ? timeout_ms : 1000u);
    uint64_t t0    = modem_cntpct_now();

    uint32_t pad  = silo_modem_udl_pad8(flen);
    uint32_t tot  = flen + pad;
    uint16_t fseq = ++g_modem_fmt_frame_seq;
    uint8_t  cseq = ++g_modem_fmt_ch_seq;

    for (uint32_t i = 0u; i < flen; i++) g_modem_udl_frame[i] = frame[i];
    u16_write_le(&g_modem_udl_frame[2], fseq);
    g_modem_udl_frame[8] = (uint8_t)(ch_id & 0xFFu);
    g_modem_udl_frame[9] = cseq;
    for (uint32_t i = 0u; i < pad; i++) g_modem_udl_frame[flen + i] = 0u;

    while (1) {
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        if (ipc[0] == 0xDEADDEADu) return 3u;
        uint32_t tx_h = ipc[0x08u / 4u];
        uint32_t tx_t = ipc[0x0Cu / 4u];
        if (silo_modem_udl_circ_space(MODEM_FMT_TXQ_SIZE, tx_h, tx_t) >= tot) break;
        if ((modem_cntpct_now() - t0) >= ticks) return 4u;
        (void)el2_delay_ms(1ULL);
    }

    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    uint32_t tx_h = ipc[0x08u / 4u];
    modem_udl_ring_copy_in(MODEM_FMT_TXQ_BUFF, MODEM_FMT_TXQ_SIZE, tx_h, g_modem_udl_frame, tot);
    __asm__ __volatile__("dsb sy" ::: "memory");
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    ipc[0x08u / 4u]   = silo_modem_udl_circ_advance(MODEM_FMT_TXQ_SIZE, tx_h, tot);
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    el2_dcache_civac_range(MODEM_IPC_BASE + 0x0800ULL, 0x40ULL);
    ipc[0x0800u / 4u] = 0x0082u;
    el2_dcache_civac_range(MODEM_IPC_BASE + 0x0800ULL, 0x40ULL);
    __asm__ __volatile__("dsb sy" ::: "memory");
    (void)silo_modem_write_bar0(0u, 0x00010000u);
    (void)silo_modem_read_bar0(0u);

    for (uint32_t drop = 0u; drop < 2048u; drop++) {
        while (1) {
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            if (ipc[0] == 0xDEADDEADu) return 3u;
            uint32_t rx_h  = ipc[0x10u / 4u];
            uint32_t rx_t  = ipc[0x14u / 4u];
            uint32_t usage = silo_modem_udl_circ_usage(MODEM_FMT_RXQ_SIZE, rx_h, rx_t);
            if (usage >= 12u) break;
            if (((silo_modem_probe_sim_det() >> 8) & 0x4u) == 0u) return 6u;
            if ((modem_cntpct_now() - t0) >= ticks) return 1u;
            usb_flush_tx_ms(1u);
            (void)el2_delay_ms(2ULL);
        }
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        uint32_t rx_h  = ipc[0x10u / 4u];
        uint32_t rx_t  = ipc[0x14u / 4u];
        uint32_t usage = silo_modem_udl_circ_usage(MODEM_FMT_RXQ_SIZE, rx_h, rx_t);
        uint8_t hdr[12];
        modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE, rx_t, hdr, 12u);
        uint16_t sync = (uint16_t)hdr[0] | ((uint16_t)hdr[1] << 8);
        uint16_t rlen = (uint16_t)hdr[6] | ((uint16_t)hdr[7] << 8);
        if (sync != 0xABCDu || rlen < 12u || (uint32_t)rlen > MODEM_FMT_RXQ_SIZE) return 5u;
        uint32_t rtot = (uint32_t)rlen + silo_modem_udl_pad8((uint32_t)rlen);
        while (usage < rtot) {
            if ((modem_cntpct_now() - t0) >= ticks) return 1u;
            (void)el2_delay_ms(1ULL);
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
            rx_h  = ipc[0x10u / 4u];
            rx_t  = ipc[0x14u / 4u];
            usage = silo_modem_udl_circ_usage(MODEM_FMT_RXQ_SIZE, rx_h, rx_t);
        }
        uint32_t match = 0u;
        uint32_t copy  = ((uint32_t)rlen <= max_rx) ? (uint32_t)rlen : max_rx;
        if (rlen >= 20u && (hdr[8] == 245u || hdr[8] == 246u)) {
            uint8_t rcm[12];
            uint32_t rcm_len_cp = (rlen >= 24u) ? 12u : 8u;
            modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE,
                                    (rx_t + 12u) % MODEM_FMT_RXQ_SIZE, rcm, rcm_len_cp);
            uint16_t rmid = (uint16_t)rcm[2] | ((uint16_t)rcm[3] << 8);
            if (rcm[0] == 2u && rmid == 0x4601u) {
                g_cell_seen_4601_mask |= (hdr[8] == 245u) ? 1u : 2u;
                if (hdr[8] == (uint8_t)(ch_id & 0xFFu)) g_cell_seen_4601 = 1u;
            } else if (rlen >= 24u && rcm[0] == 2u && rmid == 0x0905u && (uint32_t)rlen <= 1400u) {
                modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE, rx_t, g_net_rx_buf, (uint32_t)rlen);
                silo_nitz_capture_buf((uint32_t)rlen);
            } else if (rlen >= 24u && hdr[8] == (uint8_t)(ch_id & 0xFFu) &&
                       rcm[0] == 1u && rmid == (uint16_t)want_msg_id) {
                uint32_t rtok = le32_read(&rcm[6]);
                if (rtok == want_token) {
                    if (out_rx && copy > 0u) {
                        modem_udl_ring_copy_out(MODEM_FMT_RXQ_BUFF, MODEM_FMT_RXQ_SIZE, rx_t, out_rx, copy);
                    }
                    match = 1u;
                }
            }
        }
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        ipc[0x14u / 4u] = silo_modem_udl_circ_advance(MODEM_FMT_RXQ_SIZE, rx_t, rtot);
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        __asm__ __volatile__("dsb sy" ::: "memory");
        if (match) {
            if (out_rx_len) *out_rx_len = copy;
            return 0u;
        }
    }
    return 1u;
}

static uint32_t modem_cell_tx_lean_wait(uint32_t ch_id, uint32_t msg_id, uint32_t token,
                                        uint64_t enc_res, uint32_t timeout_ms, uint32_t * out_rx_len)
{
    if ((enc_res >> 63) == 0ULL) return 2u;
    uint32_t flen = (uint32_t)(enc_res & 0xFFFFULL);
    uint32_t rc = modem_fmt_send_and_wait(ch_id, msg_id, token, g_net_tx_buf, flen,
                                          timeout_ms, g_net_rx_buf, 1416u, out_rx_len);
    if (rc == 0u) (void)el2_delay_ms(80ULL);
    return rc;
}

static void modem_cell_log_abort_diag(const char * tag, uint32_t idx, uint32_t rc) {
    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    el2_dcache_civac_range(MODEM_IPC_BASE + 0x800ULL, 0x40ULL);
    uint32_t gpa5 = (uint32_t)((silo_modem_probe_sim_det() >> 8) & 0x7ULL);
    uint32_t s2h1 = el2_hw_read32(0x12092000ULL);
    usb_push_str("[CELL-UP] FAIL "); usb_push_str(tag);
    if (idx != 0xFFFFFFFFu) { usb_push_str(" idx="); usb_push_dec((uint64_t)idx); }
    if (rc != 0xFFFFFFFFu) { usb_push_str(" rc="); usb_push_dec((uint64_t)rc); }
    usb_push_str(" magic="); usb_push_hex64((uint64_t)ipc[0x00u / 4u]);
    usb_push_str(" tx=("); usb_push_hex64((uint64_t)ipc[0x08u / 4u]);
    usb_ring_push(','); usb_push_hex64((uint64_t)ipc[0x0Cu / 4u]);
    usb_push_str(") rx=("); usb_push_hex64((uint64_t)ipc[0x10u / 4u]);
    usb_ring_push(','); usb_push_hex64((uint64_t)ipc[0x14u / 4u]);
    usb_push_str(") cp2ap="); usb_push_hex64((uint64_t)ipc[0x804u / 4u]);
    usb_push_str(" cpSt="); usb_push_hex64((uint64_t)ipc[0x80Cu / 4u]);
    usb_push_str(" gpa5="); usb_push_dec((uint64_t)gpa5);
    usb_push_str(" s2mpuHsi1Flt="); usb_push_hex64((uint64_t)s2h1);
    usb_push_str("\n");
    usb_flush_tx_ms(30u);
}

static void modem_standalone_cell_bringup(int log_usb, uint32_t * s2mpu_mode_out, uint64_t * modem_word_out) {
    g_cell_data_up     = 0u;
    g_cell_reg_state   = 0u;
    g_cell_rat         = 0u;
    g_cell_cid         = 0u;
    g_cell_active      = 0u;
    g_cell_ip_be       = 0u;
    g_cell_ping_ok     = 0u;
    g_cell_ping_rtt_ms = 0u;
    g_cell_ping_ttl    = 0u;
    g_cell_dns_ok      = 0u;
    g_cell_dns_ip_be   = 0u;
    g_cell_dns_rtt_ms  = 0u;

    if (g_hw.is_qemu_virt) {
        if (log_usb) usb_push_str("[CELL-UP] QEMU skip\n");
        return;
    }

    volatile uint32_t * ipc = (volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
    el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
    uint32_t already_online = ((((g_modem_pcie_word >> 56) & 0xFFu) == 0x06u) &&
                               (ipc[0] == 0x000000AAu) &&
                               (((silo_modem_probe_sim_det() >> 8) & 0x4u) != 0u)) ? 1u : 0u;

    uint32_t data_ch_slot = (g_cfg_cell_slot == 0u) ? 245u : 246u;
    uint32_t other_slot   = (data_ch_slot == 246u) ? 245u : 246u;
    uint32_t data_cid     = (g_cfg_cell_slot == 0u) ? 1u : 17u;
    uint32_t pref_modem   = (g_cfg_cell_slot == 0u) ? 0u : 1u;
    uint32_t pdp_type     = (g_cfg_cell_pdp == 2u || g_cfg_cell_pdp == 3u) ? g_cfg_cell_pdp : 1u;
    uint32_t rat_bm       = (g_cfg_cell_rat == 0x000403FEu) ? 0x000403FEu : 0x00000080u;
    uint32_t rat_id       = (rat_bm == 0x000403FEu) ? 21u : 14u;
    g_cell_has_v6 = 0u;
    for (uint32_t i = 0u; i < 16u; i++) { g_cell_ipv6[i] = 0u; g_cell_dns_v6[i] = 0u; }

    g_cell_bringup_active = 1u;
    g_cell_seen_4601      = 0u;
    g_cell_seen_4601_mask = 0u;

    if (!already_online) {
        modem_cell_oled_progress("CELL 1/5: WAKE + STAGE1/2A...", 5u);
        if (log_usb) { usb_push_str("[CELL-UP] 1/5 Wake + Stage1 + Stage2a + UDL...\n"); usb_flush_tx_ms(20u); }
        (void)silo_modem_power_off_s5400();
        modem_wake_and_probe(1u, s2mpu_mode_out, modem_word_out);
        if (g_modem_toc_count <= 1u) {
            if (log_usb) { usb_push_str("[CELL-UP] FAIL no modem TOC\n"); usb_flush_tx_ms(30u); }
            goto cell_done;
        }
        uint32_t boff = 0x410u, bsz = 0x21C00u;
        for (uint32_t i = 0u; i < g_modem_toc_count; i++) {
            if (g_modem_toc_entries[i].tag == 1u || (i == 1u && g_modem_toc_entries[i].size > 0u)) {
                boff = g_modem_toc_entries[i].b_off;
                bsz  = g_modem_toc_entries[i].size;
                break;
            }
        }
        uint32_t s1sz = (modem_toc_has_psp() && bsz > 0xB400u) ? 0xB400u : bsz;
        uint64_t st1  = modem_exec_staged_handoff(1u, boff, s1sz, s1sz, silo_modem_pcie0_boot_stage1);
        if ((st1 >> 48) == 0x54FAULL) {
            if (log_usb) { usb_push_str("[CELL-UP] FAIL stage1="); usb_push_hex64(st1); usb_push_str("\n"); usb_flush_tx_ms(30u); }
            goto cell_done;
        }
        uint32_t s2off = (modem_toc_has_psp() && bsz > 0xB400u) ? (boff + 0xB400u) : boff;
        uint32_t s2sz  = (modem_toc_has_psp() && bsz > 0xB400u) ? (bsz - 0xB400u) : bsz;
        uint64_t st2   = modem_exec_staged_handoff(2u, s2off, s2sz, s2sz | 0x80000000u,
                                                   silo_modem_pcie0_boot_stage2_psp);
        if ((st2 >> 48) != 0x5420ULL) {
            if (log_usb) { usb_push_str("[CELL-UP] FAIL stage2="); usb_push_hex64(st2); usb_push_str("\n"); usb_flush_tx_ms(30u); }
            goto cell_done;
        }
        g_modem_bar_word = silo_modem_pcie0_enum_bars();
        static const uint32_t udl_st[11] = { 1u,2u,3u,4u,5u,6u,7u,8u,9u,10u,15u };
        static const uint32_t udl_fl[11] = { 0x0Bu,0x0Bu,0x0Fu,0x0Fu,0x0Fu,0x0Fu,0x0Bu,0x0Bu,0x0Bu,0x0Bu,0x01u };
        static const uint32_t udl_sk[11] = { 0u,0u,0u,0u,0u,0u,2u,3u,4u,5u,0u };
        for (uint32_t si = 0u; si < 11u; si++) {
            uint32_t tmo = (udl_st[si] == 3u) ? 10000u : 3000u;
            modem_udl_run_stage(udl_st[si], udl_fl[si], udl_sk[si], tmo);
            uint32_t ust = le32_read(&g_net_tx_buf[8]);
            if (log_usb) {
                usb_push_str("[CELL-UP]   UDL st="); usb_push_dec((uint64_t)udl_st[si]);
                usb_push_str(" rc="); usb_push_dec((uint64_t)ust); usb_push_str("\n");
                usb_flush_tx_ms(15u);
            }
            if (ust != 0u) {
                if (log_usb) { usb_push_str("[CELL-UP] FAIL udl_stage\n"); usb_flush_tx_ms(30u); }
                goto cell_done;
            }
        }
        modem_cell_oled_progress("CELL 1/5: MODEM ONLINE HANDSHAKE...", 75u);
        modem_online_handshake(15000u);
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        if (ipc[0] != 0x000000AAu) {
            if (log_usb) {
                usb_push_str("[CELL-UP] FAIL boot_online magic="); usb_push_hex64((uint64_t)ipc[0]);
                usb_push_str("\n"); usb_flush_tx_ms(30u);
            }
            goto cell_done;
        }
        modem_cell_oled_progress("CELL 1/5: SETTLE BOOT CC (13S)...", 77u);
        if (log_usb) { usb_push_str("[CELL-UP] 1/5 settle 13s for boot carrier-cfg...\n"); usb_flush_tx_ms(20u); }
        (void)el2_delay_ms(6500ULL);
        (void)silo_wdt_tame();
        usb_flush_tx_ms(5u);
        (void)el2_delay_ms(6500ULL);
        (void)silo_wdt_tame();
        el2_dcache_civac_range(MODEM_IPC_BASE, 0x40ULL);
        if (ipc[0] == 0xDEADDEADu || ((silo_modem_probe_sim_det() >> 8) & 0x4u) == 0u) {
            if (log_usb) modem_cell_log_abort_diag("13s_settle", 0xFFFFFFFFu, 0xFFFFFFFFu);
            goto cell_done;
        }
        modem_fmt_drain_ind(1500u, 400u);
    } else {
        modem_cell_oled_progress("CELL 1/5: MODEM ALREADY ONLINE...", 75u);
        if (log_usb) { usb_push_str("[CELL-UP] 1/5 Modem already online -> draining FMT RXQ...\n"); usb_flush_tx_ms(20u); }
        modem_fmt_drain_ind(600u, 200u);
    }

    uint32_t rx_len = 0u, rc = 0u;
    uint32_t t_src = 0u, t_yr = 0u, t_mo = 0u, t_dy = 0u, t_hr = 0u, t_mi = 0u, t_sc = 0u;
    int have_time = silo_time_read_live(&t_src, &t_yr, &t_mo, &t_dy, &t_hr, &t_mi, &t_sc);
    uint32_t yoff = (have_time && t_yr >= 1900u) ? (t_yr - 1900u) : 0u;
    uint32_t mon0 = (have_time && t_mo >= 1u) ? (t_mo - 1u) : 0u;

    /* Stage 2/5: Exact task-9642 interleaved DSDS + carrier config handshake + Radio ON */
    modem_cell_oled_progress("CELL 2/5: CARRIER + RADIO ON...", 80u);
    uint32_t r0[6];
    uint32_t r1[10];
    r0[0] = have_time
        ? modem_cell_tx_lean_wait(other_slot, 0x0949u, 0x401u, silo_modem_build_ap_time(0x401u, yoff, mon0, t_dy, t_hr, t_mi, t_sc), 5000u, &rx_len)
        : 0u;
    r1[0] = have_time
        ? modem_cell_tx_lean_wait(data_ch_slot, 0x0949u, 0x411u, silo_modem_build_ap_time(0x411u, yoff, mon0, t_dy, t_hr, t_mi, t_sc), 5000u, &rx_len)
        : 0u;
    r0[1] = modem_cell_tx_lean_wait(other_slot, 0x0922u, 0x402u, silo_modem_build_dev_info(0x402u), 5000u, &rx_len);
    r1[1] = modem_cell_tx_lean_wait(data_ch_slot, 0x0922u, 0x412u, silo_modem_build_dev_info(0x412u), 5000u, &rx_len);
    r0[2] = modem_cell_tx_lean_wait(other_slot, 0x093Fu, 0x403u, silo_modem_build_modems_config(0x403u, 2u), 5000u, &rx_len);
    r0[3] = modem_cell_tx_lean_wait(other_slot, 0x0928u, 0x404u, silo_modem_build_unsol_filter(0x404u, 0x1Eu), 5000u, &rx_len);
    r1[2] = modem_cell_tx_lean_wait(data_ch_slot, 0x0928u, 0x413u, silo_modem_build_unsol_filter(0x413u, 0x1Eu), 5000u, &rx_len);
    r0[4] = modem_cell_tx_lean_wait(other_slot, 0x0902u, 0x405u, silo_modem_build_screen_state(0x405u, 1u), 5000u, &rx_len);
    r1[3] = modem_cell_tx_lean_wait(data_ch_slot, 0x0902u, 0x414u, silo_modem_build_screen_state(0x414u, 1u), 8000u, &rx_len);
    r0[5] = modem_cell_tx_lean_wait(other_slot, 0x0740u, 0x406u, silo_modem_build_pref_data(0x406u, pref_modem), 5000u, &rx_len);
    for (uint32_t i = 0u; i < 6u; i++) {
        if (r0[i] == 3u || r0[i] == 6u) {
            if (log_usb) modem_cell_log_abort_diag("Stage2_ctrl", i, r0[i]);
            goto cell_done;
        }
    }
    for (uint32_t i = 0u; i < 4u; i++) {
        if (r1[i] == 3u || r1[i] == 6u) {
            if (log_usb) modem_cell_log_abort_diag("Stage2_data", i, r1[i]);
            goto cell_done;
        }
    }

    r1[4] = modem_cell_tx_lean_wait(data_ch_slot, 0x0249u, 0x415u, silo_modem_build_uicc_sub(0x415u, 1u), 8000u, &rx_len);
    r1[5] = modem_cell_tx_lean_wait(data_ch_slot, 0x0710u, 0x416u, silo_modem_build_ps_service(0x416u, 1u), 5000u, &rx_len);
    r1[6] = modem_cell_tx_lean_wait(data_ch_slot, 0x0625u, 0x417u, silo_modem_build_mobile_data(0x417u, 1u, 1u), 5000u, &rx_len);
    r1[7] = modem_cell_tx_lean_wait(data_ch_slot, 0x0800u, 0x418u, silo_modem_build_radio_power(0x418u, 1u), 25000u, &rx_len);
    r1[8] = modem_cell_tx_lean_wait(data_ch_slot, 0x4605u, 0x419u, silo_modem_build_sgc_val(0x419u), 10000u, &rx_len);
    g_cell_seen_4601 = 0u;
    r1[9] = modem_cell_tx_lean_wait(data_ch_slot, 0x4600u, 0x41Au, silo_modem_build_carrier_manifest_fi(0x41Au), 10000u, &rx_len);
    uint32_t m4600_head = (r1[9] == 0u && rx_len >= 25u) ? (uint32_t)g_net_rx_buf[24] : 0xFFu;
    for (uint32_t i = 4u; i < 10u; i++) {
        if (r1[i] == 3u || r1[i] == 6u) {
            if (log_usb) modem_cell_log_abort_diag("Stage2_data", i, r1[i]);
            goto cell_done;
        }
    }
    /* Exact task-9642 handoff: queue 0x074F(rat_bm) + 0x0704 immediately after 0x4600
     * (NO 0x0801 wait loop!) so Exynos 5400 executes LTE-only clamp right after 0x4601
     * and BEFORE 0x070e starts RF network search. RX_EMPTY_TMO (1) is expected here. */
    modem_cell_oled_progress("CELL 2/5: QUEUE LTE-ONLY + CC...", 82u);
    modem_fmt_drain_ind(400u, 400u);
    modem_fmt_drain_ind(400u, 400u);
    modem_fmt_drain_ind(400u, 400u);
    (void)silo_wdt_tame();

    /* Stage 3/5: Network mode (0x074F + 0x0704) + pre-cycle PS reg polls + radio 0->1 + 0x0603 cycle */
    uint32_t r2[2] = { 0u, 0u };
    r2[0] = modem_cell_tx_lean_wait(data_ch_slot, 0x074Fu, 0x41Bu, silo_modem_build_allowed_ntw(0x41Bu, rat_bm), 6000u, &rx_len);
    if (r2[0] != 3u && r2[0] != 6u) {
        r2[1] = modem_cell_tx_lean_wait(data_ch_slot, 0x0704u, 0x41Cu, silo_modem_build_simple_req(0x0704u, 0x41Cu), 10000u, &rx_len);
    }
    (void)silo_wdt_tame();
    uint32_t cp_act = ((silo_modem_probe_sim_det() >> 8) & 0x4u) ? 1u : 0u;
    if (log_usb) {
        usb_push_str("[CELL-UP] 2/5 DSDS+CC slot="); usb_push_dec((uint64_t)g_cfg_cell_slot);
        usb_push_str(" r0=");
        for (uint32_t i = 0u; i < 6u; i++) {
            if (i) usb_ring_push('/');
            usb_push_dec((uint64_t)r0[i]);
        }
        usb_push_str(" r1=");
        for (uint32_t i = 0u; i < 10u; i++) {
            if (i) usb_ring_push('/');
            usb_push_dec((uint64_t)r1[i]);
        }
        uint32_t s0_bit = (other_slot == 245u) ? 1u : 2u;
        uint32_t s0cc   = (g_cell_seen_4601_mask & s0_bit) ? 1u : 0u;
        usb_push_str(" m4600="); usb_push_dec((uint64_t)m4600_head);
        usb_push_str(" s0cc="); usb_push_dec((uint64_t)s0cc);
        usb_push_str(" seen4601="); usb_push_dec((uint64_t)g_cell_seen_4601);
        usb_push_str(" cpAct="); usb_push_dec((uint64_t)cp_act);
        usb_push_str(have_time ? (t_src == 1u ? " time=RTC\n" : " time=NITZ\n") : " time=SKIP\n");
        usb_push_str("[CELL-UP] 3/5 NW ch="); usb_push_dec((uint64_t)data_ch_slot);
        usb_push_str(" rc="); usb_push_dec((uint64_t)r2[0]); usb_ring_push('/'); usb_push_dec((uint64_t)r2[1]);
        usb_push_str(" seen4601="); usb_push_dec((uint64_t)g_cell_seen_4601);
        usb_push_str("\n"); usb_flush_tx_ms(20u);
    }
    if (r2[0] == 3u || r2[0] == 6u || r2[1] == 3u || r2[1] == 6u) {
        if (log_usb) {
            uint32_t fidx = (r2[0] == 3u || r2[0] == 6u) ? 0u : 1u;
            modem_cell_log_abort_diag("Stage3_NW", fidx, r2[fidx]);
        }
        goto cell_done;
    }

    modem_cell_oled_progress("CELL 3/5: CELLULAR ATTACH...", 85u);
    modem_fmt_drain_ind(400u, 200u);

    uint32_t raw_reg = 0u, rej = 0u, sit_rat = 0u, tac_lo = 0u;
    uint32_t apn_len = 0u;
    for (uint32_t poll = 0u; poll < 3u; poll++) {
        uint32_t tok = 0x420u + poll;
        rc = modem_cell_tx_lean_wait(data_ch_slot, 0x0701u, tok, silo_modem_build_simple_req(0x0701u, tok), 5000u, &rx_len);
        if (rc == 3u || rc == 6u) {
            if (log_usb) modem_cell_log_abort_diag("Stage3_pre_ps_reg", poll, rc);
            goto cell_done;
        }
        if (rc == 0u) {
            uint64_t pr = silo_modem_parse_ps_reg(rx_len);
            if ((pr >> 63) != 0ULL) {
                raw_reg = (uint32_t)((pr >> 32) & 0xFFULL);
                rej     = (uint32_t)((pr >> 24) & 0xFFULL);
                sit_rat = (uint32_t)((pr >> 16) & 0xFFULL);
                tac_lo  = (uint32_t)(pr & 0xFFFFULL);
                if (raw_reg == 1u || raw_reg == 5u) break;
            }
        }
        if (poll + 1u < 3u) (void)el2_delay_ms(1000ULL);
    }
    if (log_usb) {
        usb_push_str("[CELL-UP] 3/5 pre-cyc reg="); usb_push_dec((uint64_t)raw_reg);
        usb_push_str(" rat="); usb_push_dec((uint64_t)sit_rat);
        usb_push_str(" seen4601="); usb_push_dec((uint64_t)g_cell_seen_4601);
        usb_push_str("\n"); usb_flush_tx_ms(20u);
    }
    if (raw_reg != 1u && raw_reg != 5u) {
        if (log_usb) { usb_push_str("[CELL-UP] 3/5 radio 0->1 + IA APN cycle...\n"); usb_flush_tx_ms(20u); }
        modem_cell_oled_progress("CELL 3/5: RADIO 0->1 + IA APN...", 87u);
        uint32_t rcyc[5] = { 0u, 0u, 0u, 0u, 0u };
        uint32_t cyc_n = 0u;
        rcyc[0] = modem_cell_tx_lean_wait(data_ch_slot, 0x0800u, 0x428u, silo_modem_build_radio_power(0x428u, 0u), 20000u, &rx_len);
        cyc_n = 1u;
        if (rcyc[0] == 0u) (void)el2_delay_ms(500ULL);
        if (rcyc[0] != 3u && rcyc[0] != 6u) {
            rcyc[1] = modem_cell_tx_lean_wait(data_ch_slot, 0x074Fu, 0x429u, silo_modem_build_allowed_ntw(0x429u, rat_bm), 12000u, &rx_len);
            cyc_n = 2u;
        }
        if (cyc_n == 2u && rcyc[1] != 3u && rcyc[1] != 6u) {
            apn_len = silo_cfg3_stage_apn_rx();
            rcyc[2] = modem_cell_tx_lean_wait(data_ch_slot, 0x0603u, 0x42Au, silo_modem_build_ia_apn(0x42Au, data_cid, pdp_type, pdp_type, apn_len), 12000u, &rx_len);
            cyc_n = 3u;
        }
        if (cyc_n == 3u && rcyc[2] != 3u && rcyc[2] != 6u) {
            rcyc[3] = modem_cell_tx_lean_wait(data_ch_slot, 0x0800u, 0x42Bu, silo_modem_build_radio_power(0x42Bu, 1u), 25000u, &rx_len);
            cyc_n = 4u;
            if (rcyc[3] == 0u) (void)el2_delay_ms(500ULL);
        }
        if (cyc_n == 4u && rcyc[3] != 3u && rcyc[3] != 6u) {
            rcyc[4] = modem_cell_tx_lean_wait(data_ch_slot, 0x0710u, 0x42Cu, silo_modem_build_ps_service(0x42Cu, 1u), 8000u, &rx_len);
            cyc_n = 5u;
        }
        if (log_usb) {
            usb_push_str("[CELL-UP] 3/5 cyc rc=");
            for (uint32_t i = 0u; i < cyc_n; i++) {
                if (i) usb_ring_push('/');
                usb_push_dec((uint64_t)rcyc[i]);
            }
            usb_push_str("\n"); usb_flush_tx_ms(20u);
        }
        for (uint32_t i = 0u; i < cyc_n; i++) {
            if (rcyc[i] == 3u || rcyc[i] == 6u) {
                if (log_usb) modem_cell_log_abort_diag("Stage3_radio_cyc", i, rcyc[i]);
                goto cell_done;
            }
        }
        for (uint32_t poll = 0u; poll < 25u; poll++) {
            uint32_t tok = 0x430u + poll;
            rc = modem_cell_tx_lean_wait(data_ch_slot, 0x0701u, tok, silo_modem_build_simple_req(0x0701u, tok), 4000u, &rx_len);
            if (rc == 3u || rc == 6u) {
                if (log_usb) modem_cell_log_abort_diag("Stage3_ps_reg", poll, rc);
                goto cell_done;
            }
            if (rc == 0u) {
                uint64_t pr = silo_modem_parse_ps_reg(rx_len);
                if ((pr >> 63) != 0ULL) {
                    raw_reg = (uint32_t)((pr >> 32) & 0xFFULL);
                    rej     = (uint32_t)((pr >> 24) & 0xFFULL);
                    sit_rat = (uint32_t)((pr >> 16) & 0xFFULL);
                    tac_lo  = (uint32_t)(pr & 0xFFFFULL);
                    if (raw_reg == 1u || raw_reg == 5u) break;
                }
            }
            modem_cell_oled_progress("CELL 3/5: WAIT CELL ATTACH...", 87u + (poll / 5u));
            (void)el2_delay_ms(1000ULL);
        }
    }
    g_cell_reg_state = raw_reg;
    g_cell_rat       = sit_rat;
    if (!g_nitz_valid) {
        if (modem_cell_tx_lean_wait(data_ch_slot, 0x0955u, 0x440u,
                                    silo_modem_build_simple_req(0x0955u, 0x440u), 3000u, &rx_len) == 0u) {
            silo_nitz_capture_buf(rx_len);
            if (g_nitz_valid && !have_time) {
                have_time = silo_time_read_live(&t_src, &t_yr, &t_mo, &t_dy, &t_hr, &t_mi, &t_sc);
                if (have_time && t_yr >= 1900u && t_mo >= 1u) {
                    (void)modem_cell_tx_lean_wait(data_ch_slot, 0x0949u, 0x441u,
                        silo_modem_build_ap_time(0x441u, t_yr - 1900u, t_mo - 1u, t_dy, t_hr, t_mi, t_sc),
                        3000u, &rx_len);
                }
            }
        }
    }
    if (log_usb) {
        usb_push_str("[CELL-UP] 3/5 reg="); usb_push_dec((uint64_t)raw_reg);
        usb_push_str(" rat="); usb_push_dec((uint64_t)sit_rat);
        usb_push_str(" rej="); usb_push_dec((uint64_t)rej);
        usb_push_str(" tac="); usb_push_hex64((uint64_t)tac_lo);
        usb_push_str(" nitz="); usb_push_dec((uint64_t)g_nitz_valid);
        usb_push_str("\n"); usb_flush_tx_ms(20u);
    }

    /* Stage 4/5: Activate persisted PDP call (IPv4 / IPv6 / dual-stack) */
    modem_cell_oled_progress("CELL 4/5: PDP ACTIVATION...", 92u);
    apn_len = silo_cfg3_stage_apn_rx();
    rc = modem_cell_tx_lean_wait(data_ch_slot, 0x0600u, 0x450u,
                                 silo_modem_build_setup_data(0x450u, data_cid, rat_id, pdp_type, 1u, apn_len),
                                 15000u, &rx_len);
    uint32_t pdp_st = 0u, pdp_err = rc;
    if (rc == 0u) {
        if (pdp_type == 1u || pdp_type == 3u) {
            uint64_t sr = silo_modem_parse_setup_data_v4(rx_len);
            if ((sr >> 63) != 0ULL) {
                g_cell_cid     = (uint32_t)((sr >> 56) & 0x7FULL);
                g_cell_active  = (uint32_t)((sr >> 48) & 0xFFULL);
                g_cell_ip_be   = (uint32_t)(sr & 0xFFFFFFFFULL);
                g_cell_data_up = 1u;
            } else {
                pdp_st  = (uint32_t)((sr >> 32) & 0xFFFFULL);
                pdp_err = (uint32_t)(sr & 0xFFULL);
            }
        }
        if (pdp_type == 2u || pdp_type == 3u) {
            uint64_t sr6 = silo_modem_parse_setup_data_v6(rx_len);
            if ((sr6 >> 63) != 0ULL) {
                g_cell_cid    = (uint32_t)((sr6 >> 56) & 0x7FULL);
                g_cell_active = (uint32_t)((sr6 >> 48) & 0xFFULL);
                uint32_t v4_b = (uint32_t)(sr6 & 0xFFFFFFFFULL);
                if (v4_b != 0u) g_cell_ip_be = v4_b;
                for (uint32_t i = 0u; i < 16u; i++) {
                    g_cell_ipv6[i]   = g_net_tx_buf[i];
                    g_cell_dns_v6[i] = g_net_tx_buf[16u + i];
                }
                g_cell_has_v6  = 1u;
                g_cell_data_up = 1u;
            } else if (!g_cell_data_up) {
                pdp_st  = (uint32_t)((sr6 >> 32) & 0xFFFFULL);
                pdp_err = (uint32_t)(sr6 & 0xFFULL);
            }
        }
    }
    if (log_usb) {
        if (g_cell_data_up) {
            usb_push_str("[CELL-UP] 4/5 PDP cid="); usb_push_dec((uint64_t)g_cell_cid);
            usb_push_str(" act="); usb_push_dec((uint64_t)g_cell_active);
            usb_push_str(" pdp="); usb_push_dec((uint64_t)pdp_type);
            usb_push_str(" ip="); usb_push_ipv4(g_cell_ip_be);
            usb_push_str(" v6="); usb_push_dec((uint64_t)g_cell_has_v6);
            usb_push_str("\n");
        } else {
            usb_push_str("[CELL-UP] 4/5 PDP FAIL rc="); usb_push_dec((uint64_t)rc);
            usb_push_str(" status="); usb_push_dec((uint64_t)pdp_st);
            usb_push_str(" err="); usb_push_dec((uint64_t)pdp_err);
            usb_push_str("\n");
        }
        usb_flush_tx_ms(20u);
    }

    /* Stage 5/5: Live native EL2 ICMP ping (1.1.1.1) + DNS A query (example.com) over PKTPROC UL + RAW_RXQ DL */
    if (g_cell_data_up && g_cell_ip_be != 0u) {
        modem_cell_oled_progress("CELL 5/5: LIVE PING 1.1.1.1 + DNS...", 96u);
        uint32_t data_ch = 180u + g_cell_cid;
        uint64_t frq     = modem_cntfrq_hz();
        uint64_t tmo_tk  = (frq / 1000ULL) * 3000ULL;

        for (uint32_t seq = 1u; seq <= 3u; seq++) {
            uint64_t pw = silo_modem_rmnet_build_icmp_ping(g_cell_ip_be, 0x01010101u, seq);
            if ((pw >> 63) == 0ULL) break;
            for (uint32_t i = 0u; i < 38u; i++) g_pktproc_io_buf[i] = g_net_tx_buf[i];
            uint32_t fore = 0u, rear = 0u, eo = 0u;
            uint64_t t_tx = modem_cntpct_now();
            if (modem_pktproc_tx_raw(data_ch, 0u, 1u, g_pktproc_io_buf, 38u, &fore, &rear, &eo) != 0u) break;
            while ((modem_cntpct_now() - t_tx) < tmo_tk) {
                uint64_t el = modem_cntpct_now() - t_tx;
                uint64_t rm = (el < tmo_tk) ? ((tmo_tk - el) / (frq / 1000ULL)) : 1ULL;
                if (rm > 80ULL) rm = 80ULL;
                if (rm == 0ULL) rm = 1ULL;
                uint32_t rch = 0u, rpl = 0u, rcl = 0u;
                uint32_t rst = modem_raw_rx_poll_ch(data_ch, (uint32_t)rm, g_pktproc_io_buf, 1584u, &rch, &rpl, &rcl);
                if (rst == 1u) {
                    uint32_t rq = 0u, rds = 0u, rf = 0u, rr = 0u;
                    rst = modem_pktproc_rx_raw(0xFu, 20u, g_pktproc_io_buf, 1584u, &rq, &rch, &rpl, &rcl, &rds, &rf, &rr);
                }
                if (rst == 3u) break;
                if (rst == 0u && rcl >= 28u && rcl <= 1584u) {
                    for (uint32_t i = 0u; i < rcl; i++) g_net_rx_buf[i] = g_pktproc_io_buf[i];
                    uint64_t ir = silo_modem_rmnet_parse_icmp_reply(rcl, seq);
                    if ((ir >> 63) != 0ULL) {
                        uint64_t dt = modem_cntpct_now() - t_tx;
                        g_cell_ping_ok     = 1u;
                        g_cell_ping_rtt_ms = (uint32_t)((dt * 1000ULL) / frq);
                        g_cell_ping_ttl    = (uint32_t)((ir >> 32) & 0xFFULL);
                        break;
                    }
                }
            }
            if (g_cell_ping_ok) break;
        }

        uint64_t dw = silo_modem_rmnet_build_dns_query(g_cell_ip_be, 0x01010101u, 0x5110u, 0u);
        if ((dw >> 63) != 0ULL) {
            uint32_t dlen = (uint32_t)(dw & 0xFFFFULL);
            for (uint32_t i = 0u; i < dlen; i++) g_pktproc_io_buf[i] = g_net_tx_buf[i];
            uint32_t fore = 0u, rear = 0u, eo = 0u;
            uint64_t t_tx = modem_cntpct_now();
            if (modem_pktproc_tx_raw(data_ch, 0u, 1u, g_pktproc_io_buf, dlen, &fore, &rear, &eo) == 0u) {
                while ((modem_cntpct_now() - t_tx) < tmo_tk) {
                    uint64_t el = modem_cntpct_now() - t_tx;
                    uint64_t rm = (el < tmo_tk) ? ((tmo_tk - el) / (frq / 1000ULL)) : 1ULL;
                    if (rm > 80ULL) rm = 80ULL;
                    if (rm == 0ULL) rm = 1ULL;
                    uint32_t rch = 0u, rpl = 0u, rcl = 0u;
                    uint32_t rst = modem_raw_rx_poll_ch(data_ch, (uint32_t)rm, g_pktproc_io_buf, 1584u, &rch, &rpl, &rcl);
                    if (rst == 1u) {
                        uint32_t rq = 0u, rds = 0u, rf = 0u, rr = 0u;
                        rst = modem_pktproc_rx_raw(0xFu, 20u, g_pktproc_io_buf, 1584u, &rq, &rch, &rpl, &rcl, &rds, &rf, &rr);
                    }
                    if (rst == 3u) break;
                    if (rst == 0u && rcl >= 40u && rcl <= 1584u) {
                        for (uint32_t i = 0u; i < rcl; i++) g_net_rx_buf[i] = g_pktproc_io_buf[i];
                        uint64_t dr = silo_modem_rmnet_parse_dns_reply(rcl, 0x5110u);
                        if ((dr >> 63) != 0ULL) {
                            uint64_t dt = modem_cntpct_now() - t_tx;
                            g_cell_dns_ok     = 1u;
                            g_cell_dns_ip_be  = (uint32_t)(dr & 0xFFFFFFFFULL);
                            g_cell_dns_rtt_ms = (uint32_t)((dt * 1000ULL) / frq);
                            break;
                        }
                    }
                }
            }
        }
    }

    uint32_t s2h1 = el2_hw_read32(0x12092000ULL);
    if (g_cell_ping_ok && g_cell_dns_ok) {
        modem_cell_oled_progress("CELL READY: LTE + PING + DNS OK", 100u);
    } else if (g_cell_data_up) {
        modem_cell_oled_progress("CELL READY: LTE IP ACTIVE", 100u);
    } else {
        modem_cell_oled_progress("CELL BRINGUP FAILED", 0u);
    }
    if (log_usb) {
        usb_push_str(g_cell_data_up ? "[CELL-UP] DONE reg=" : "[CELL-UP] FAIL reg=");
        usb_push_dec((uint64_t)g_cell_reg_state);
        usb_push_str(" rat="); usb_push_dec((uint64_t)g_cell_rat);
        usb_push_str(" cid="); usb_push_dec((uint64_t)g_cell_cid);
        usb_push_str(" ip="); usb_push_ipv4(g_cell_ip_be);
        usb_push_str(" ping="); usb_push_str(g_cell_ping_ok ? "OK(" : "FAIL(");
        usb_push_dec((uint64_t)g_cell_ping_rtt_ms);
        usb_push_str("ms,ttl="); usb_push_dec((uint64_t)g_cell_ping_ttl);
        usb_push_str(") dns="); usb_push_str(g_cell_dns_ok ? "OK(" : "FAIL(");
        usb_push_ipv4(g_cell_dns_ip_be);
        usb_push_str(","); usb_push_dec((uint64_t)g_cell_dns_rtt_ms);
        usb_push_str("ms) s2mpuHsi1Flt="); usb_push_hex64((uint64_t)s2h1);
        usb_push_str("\n");
        usb_flush_tx_ms(60u);
    }
cell_done:
    g_cell_bringup_active = 0u;
}

static uint32_t modem_peek_dram_range(uint64_t base, uint32_t limit, uint32_t off,
                                      uint32_t req_len, uint8_t * dst)
{
    if (g_hw.is_qemu_virt || req_len == 0u || off > limit || req_len > (limit - off)) return 0u;
    uint64_t addr  = base + (uint64_t)off;
    uint64_t cbase = addr & ~63ULL;
    uint64_t csz   = ((addr - cbase) + (uint64_t)req_len + 63ULL) & ~63ULL;
    el2_dcache_civac_range(cbase, csz);
    const volatile uint8_t * src = (const volatile uint8_t *)(uintptr_t)addr;
    for (uint32_t i = 0u; i < req_len; i++) dst[i] = src[i];
    return req_len;
}

static uint8_t           g_peek_tx_buf[1024];
static ext4_file_cache_t g_sit_peek_cache;
static uint32_t          g_sit_blk_valid = 0u;
static uint32_t          g_sit_blk_idx   = 0u;
static uint8_t           g_sit_blk_buf[4096];

static uint32_t ext4_peek_cached_range(const ext4_ctx_t * fs, uint32_t ino,
                                       uint64_t ufs_dma, uint32_t off,
                                       uint32_t req_len, uint8_t * dst) {
    if (!fs || !fs->valid || ino == 0u || req_len == 0u) return 0u;
    if (!g_sit_peek_cache.valid || g_sit_peek_cache.fs != fs || g_sit_peek_cache.ino != ino) {
        ext4_open_file_cache(&g_sit_peek_cache, fs, ufs_dma, ino);
        g_sit_blk_valid = 0u;
    }
    uint32_t fsz = g_sit_peek_cache.fsz;
    if (off >= fsz) return 0u;
    uint32_t take_total = req_len;
    if (take_total > fsz - off) take_total = fsz - off;
    uint32_t done = 0u;
    while (done < take_total) {
        uint32_t cur    = off + done;
        uint32_t fblk   = cur >> 12;
        uint32_t in_blk = cur & 0xFFFu;
        uint32_t chunk  = 4096u - in_blk;
        if (chunk > take_total - done) chunk = take_total - done;
        if (!g_sit_blk_valid || g_sit_blk_idx != fblk) {
            uint32_t rd_blk = ext4_read_cached_bytes(&g_sit_peek_cache, ufs_dma,
                                                     fblk << 12, g_sit_blk_buf, 4096u);
            if (rd_blk == 0u) break;
            g_sit_blk_valid = 1u;
            g_sit_blk_idx   = fblk;
        }
        memcpy(&dst[done], &g_sit_blk_buf[in_blk], chunk);
        done += chunk;
    }
    return done;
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
                    uint64_t pa64 = 0ULL;
                    uint32_t finfo = 0u, finfo1 = 0u, finfo2 = 0u;
                    modem_read_s2mpu_vid_fault(vid, &pa64, &finfo, &finfo1, &finfo2);
                    silo_fault_record(3u, 8u /* S2MPU */, 2u,
                                      ((uint64_t)finfo << 32) | (uint64_t)s2flt,
                                      (uint64_t)finfo2, pa64, (uint64_t)finfo1, (uint64_t)vid, st2);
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
    } else if (cmd == 12u) { /* MD_CMD_MODEM_PEEK: read-only up to 1024B from modem.bin/staged/cbd/sitlib/vendor/vdlkm or meta */
        uint32_t raw0    = le32_read(&g_net_rx_buf[8]);
        uint32_t raw1    = le32_read(&g_net_rx_buf[12]);
        uint32_t target  = raw0 >> 28;
        uint32_t off     = raw0 & 0x0FFFFFFFu;
        uint32_t req_len = (raw1 > 1024u) ? 1024u : raw1;
        memset(g_peek_tx_buf, 0, sizeof(g_peek_tx_buf));
        uint32_t actual_len = 0u;
        uint64_t ufs_dma = (uint64_t)(uintptr_t)g_ufs_dma_buf;

        if (target == 0u) {
            if (!g_hw.is_qemu_virt && g_modem_ext4.valid && g_modem_bin_ino != 0u && req_len > 0u) {
                actual_len = ext4_read_file_bytes(&g_modem_ext4, ufs_dma, g_modem_bin_ino, off, g_peek_tx_buf, req_len);
            }
        } else if (target == 1u) {
            actual_len = modem_peek_dram_range(0x84280000ULL, 0x180000u, off, req_len, g_peek_tx_buf);
        } else if (target == 2u) {
            if (!g_hw.is_qemu_virt && req_len > 0u) {
                ensure_vendor_cbd_ino(ufs_dma);
                if (g_vendor_ext4.valid && g_vendor_cbd_ino != 0u) {
                    actual_len = ext4_read_file_bytes(&g_vendor_ext4, ufs_dma, g_vendor_cbd_ino, off, g_peek_tx_buf, req_len);
                }
            }
        } else if (target == 4u) {
            actual_len = modem_peek_dram_range(MODEM_IPC_BASE, 0x800000u, off, req_len, g_peek_tx_buf);
        } else if (target == 5u) {
            if (!g_hw.is_qemu_virt && g_modem_ext4.valid && g_modem_bin_dir_ino != 0u && req_len > 0u) {
                if (g_modem_hwcfg_ino == 0u) {
                    g_modem_hwcfg_ino = ext4_dir_find_name(&g_modem_ext4, ufs_dma, g_modem_bin_dir_ino,
                                                           "hardware_config.json", 20u);
                }
                if (g_modem_hwcfg_ino != 0u) {
                    actual_len = ext4_read_file_bytes(&g_modem_ext4, ufs_dma, g_modem_hwcfg_ino,
                                                      off, g_peek_tx_buf, req_len);
                }
            }
        } else if (target == 6u) {
            actual_len = modem_peek_dram_range(MODEM_PKTPROC_DL_BASE, 0x2000000u, off, req_len, g_peek_tx_buf);
        } else if (target == 7u) {
            if (!g_hw.is_qemu_virt && req_len > 0u) {
                probe_vendor_sit_lib(ufs_dma);
                actual_len = ext4_peek_cached_range(g_vendor_sit_fs, g_vendor_sit_ino,
                                                    ufs_dma, off, req_len, g_peek_tx_buf);
            }
        } else if (target == 8u) {
            if (!g_hw.is_qemu_virt && req_len > 0u) {
                probe_vendor_sit_lib(ufs_dma);
                actual_len = ext4_peek_cached_range(g_vendor_sitbase_fs, g_vendor_sitbase_ino,
                                                    ufs_dma, off, req_len, g_peek_tx_buf);
            }
        } else if (target == 9u || target == 10u || target == 11u) {
            const ext4_ctx_t * pfs = (target == 10u) ? &g_vdlkm_ext4 : &g_vendor_ext4;
            uint32_t eff_off = (target == 11u) ? (off | 0x10000000u) : off;
            uint32_t ino  = raw1 >> 12;
            uint32_t take = raw1 & 0xFFFu;
            if (take > 1024u) take = 1024u;
            if (!g_hw.is_qemu_virt && pfs->valid && ino != 0u) {
                if (take == 0u) {
                    uint32_t fsz = 0u, fdn = 0u;
                    ext4_query_inode_meta(pfs, ufs_dma, ino, &fsz, &fdn);
                    u32_write_le(&g_peek_tx_buf[0], fsz);
                    u32_write_le(&g_peek_tx_buf[4], fdn);
                    actual_len = 8u;
                } else {
                    actual_len = ext4_peek_cached_range(pfs, ino, ufs_dma, eff_off, take, g_peek_tx_buf);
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
                g_peek_tx_buf[i * 4u + 0u] = (uint8_t)(v & 0xFFu);
                g_peek_tx_buf[i * 4u + 1u] = (uint8_t)((v >> 8) & 0xFFu);
                g_peek_tx_buf[i * 4u + 2u] = (uint8_t)((v >> 16) & 0xFFu);
                g_peek_tx_buf[i * 4u + 3u] = (uint8_t)((v >> 24) & 0xFFu);
            }
            actual_len = 32u;
        }
        for (uint32_t i = 0u; i < actual_len; i++) g_net_tx_buf[8u + i] = g_peek_tx_buf[i];
        tx_len = modem_smd1_build_raw_ack(0x8Cu, seq, actual_len);
    } else if (cmd == 13u) { /* MD_CMD_IPC_DUMP: 256B (64 x u32 LE) SHMEM_IPC + caps + gpa5 + s2mpu + pktproc */
        uint32_t words[64];
        memset(words, 0, sizeof(words));
        if (!g_hw.is_qemu_virt) {
            el2_dcache_civac_range(MODEM_IPC_BASE, 0x1000ULL);
            const volatile uint32_t * ipc = (const volatile uint32_t *)(uintptr_t)MODEM_IPC_BASE;
            for (uint32_t i = 0u; i < 32u; i++) words[i] = ipc[i];
            for (uint32_t i = 0u; i < 16u; i++) words[32u + i] = ipc[(0x0800u / 4u) + i];
            for (uint32_t i = 0u; i < 8u; i++)  words[48u + i] = ipc[(0x00A0u / 4u) + i];
            words[56] = el2_hw_read32(0x154E0004ULL);
            uint32_t s2h1 = el2_hw_read32(0x12092000ULL);
            words[57] = s2h1;
            if (s2h1 != 0u) {
                uint32_t vid = 0u;
                while (vid < 7u && ((s2h1 >> vid) & 1u) == 0u) vid++;
                uint64_t pa64 = 0ULL;
                uint32_t f0 = 0u, f1 = 0u, f2 = 0u;
                modem_read_s2mpu_vid_fault(vid, &pa64, &f0, &f1, &f2);
                (void)f2;
                words[58] = (uint32_t)(pa64 & 0xFFFFFFFFULL);
                words[59] = (uint32_t)(pa64 >> 32);
                words[60] = f0;
                words[61] = f1;
            } else {
                words[58] = el2_hw_read32(0x12400830ULL); /* PCIE0 DBI MSI_INTR0_STATUS */
                words[59] = silo_modem_pcie0_read_cfg(0x50u); /* EP CFG0 + 0x50 MSI Cap/Ctrl */
                el2_dcache_civac_range(MODEM_PKTPROC_UL_BASE, 64ULL);
                const volatile uint32_t * ul = (const volatile uint32_t *)(uintptr_t)MODEM_PKTPROC_UL_BASE;
                words[60] = ul[0];
                words[61] = ul[1];
            }
            el2_dcache_civac_range(MODEM_MSI_RMEM_BASE, 64ULL);
            const volatile uint32_t * msi_r = (const volatile uint32_t *)(uintptr_t)MODEM_MSI_RMEM_BASE;
            words[62] = msi_r[0];
            words[63] = msi_r[1];
        }
        for (uint32_t i = 0u; i < 64u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], words[i]);
        tx_len = modem_smd1_build_raw_ack(0x8Du, seq, 256u);
    } else if (cmd == 14u) { /* MD_CMD_UDL_STAGE: <IIII stage_id, flags, src_kind, timeout_ms -> 48B ACK 0x8E */
        uint32_t stage_id   = le32_read(&g_net_rx_buf[8]);
        uint32_t flags      = le32_read(&g_net_rx_buf[12]);
        uint32_t src_kind   = le32_read(&g_net_rx_buf[16]);
        uint32_t timeout_ms = le32_read(&g_net_rx_buf[20]);
        modem_udl_run_stage(stage_id, flags, src_kind, timeout_ms);
        tx_len = modem_smd1_build_raw_ack(0x8Eu, seq, 48u);
    } else if (cmd == 15u) { /* MD_CMD_ONLINE: <I timeout_ms -> 48B ACK 0x8F */
        modem_online_handshake(arg0);
        tx_len = modem_smd1_build_raw_ack(0x8Fu, seq, 48u);
    } else if (cmd == 16u) { /* MD_CMD_FMT_XCHG -> 0x90 */
        tx_len = modem_ipc_ring_xchg(0u, seq, plen);
    } else if (cmd == 17u) { /* MD_CMD_RAW_XCHG -> 0x91 */
        tx_len = modem_ipc_ring_xchg(1u, seq, plen);
    } else if (cmd == 18u) { /* MD_CMD_PKTPROC_INFO -> 0x92 (152 B) */
        tx_len = modem_pktproc_info_ack(seq);
    } else if (cmd == 19u) { /* MD_CMD_PKTPROC_TX: <II w0, timeout_ms + raw_ip -> 0x93 (32 B) */
        uint32_t w0         = le32_read(&g_net_rx_buf[8]);
        uint32_t timeout_ms = le32_read(&g_net_rx_buf[12]);
        (void)timeout_ms;
        uint32_t ch_id      = w0 & 0xFFu;
        uint32_t q_idx      = (w0 >> 8) & 0xFFu;
        uint32_t pad_en     = ((w0 >> 16) & 1u) ? 0u : 1u;
        uint32_t raw_len    = (plen > 8u) ? (plen - 8u) : 0u;
        if (raw_len > 1584u) raw_len = 1584u;
        for (uint32_t i = 0u; i < raw_len; i++) g_pktproc_io_buf[i] = g_net_rx_buf[16u + i];
        uint32_t fore = 0u, rear = 0u, end_owner = 0u;
        uint32_t st = modem_pktproc_tx_raw(ch_id, q_idx, pad_en, g_pktproc_io_buf, raw_len,
                                           &fore, &rear, &end_owner);
        uint32_t s2h1 = g_hw.is_qemu_virt ? 0u : el2_hw_read32(0x12092000ULL);
        uint32_t words[8] = { st, ch_id, q_idx, raw_len, fore, rear, end_owner, s2h1 };
        for (uint32_t i = 0u; i < 8u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], words[i]);
        tx_len = modem_smd1_build_raw_ack(0x93u, seq, 32u);
    } else if (cmd == 20u) { /* MD_CMD_PKTPROC_RX: <II q_mask, timeout_ms -> 0x94 (32 B + pkt) */
        uint32_t q_mask     = le32_read(&g_net_rx_buf[8]);
        uint32_t timeout_ms = le32_read(&g_net_rx_buf[12]);
        uint32_t rx_q = 0u, ch_id = 0u, pkt_len = 0u, copy_len = 0u, dl_st = 0u, fore = 0u, rear = 0u;
        uint32_t st = modem_pktproc_rx_raw(q_mask, timeout_ms, g_pktproc_io_buf, 1360u,
                                           &rx_q, &ch_id, &pkt_len, &copy_len, &dl_st, &fore, &rear);
        if (copy_len > 1360u) copy_len = 1360u;
        uint32_t s2h1 = g_hw.is_qemu_virt ? 0u : el2_hw_read32(0x12092000ULL);
        uint32_t words[8] = {
            st, rx_q, ch_id, pkt_len, copy_len, dl_st,
            (fore & 0xFFFFu) | ((rear & 0xFFFFu) << 16), s2h1
        };
        for (uint32_t i = 0u; i < 8u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], words[i]);
        for (uint32_t i = 0u; i < copy_len; i++) g_net_tx_buf[40u + i] = g_pktproc_io_buf[i];
        tx_len = modem_smd1_build_raw_ack(0x94u, seq, 32u + copy_len);
    } else if (cmd == 21u) { /* MD_CMD_RMNET_PING: <IIII src_ip, dst_ip, scf, timeout_ms -> 0x95 (32 B) */
        uint32_t src_ip     = le32_read(&g_net_rx_buf[8]);
        uint32_t dst_ip     = le32_read(&g_net_rx_buf[12]);
        uint32_t scf        = le32_read(&g_net_rx_buf[16]);
        uint32_t timeout_ms = le32_read(&g_net_rx_buf[20]);
        uint32_t icmp_seq   = scf & 0xFFFFu;
        uint32_t ch_id      = (scf >> 16) & 0xFFu;
        if (ch_id == 0u) ch_id = 181u;
        uint32_t q_idx      = (scf >> 24) & 1u;
        uint32_t pad_en     = ((scf >> 25) & 1u) ? 0u : 1u;
        if (timeout_ms == 0u) timeout_ms = 2500u;
        if (timeout_ms > 10000u) timeout_ms = 10000u;

        uint32_t st = 1u, rtt_us = 0u, reply_ttl = 0u, reply_src_ip = 0u;
        uint32_t rx_ch_id = 0u, rx_pkt_len = 0u, rx_cnt = 0u;
        uint64_t ping_w = silo_modem_rmnet_build_icmp_ping(src_ip, dst_ip, icmp_seq);
        if ((ping_w >> 63) != 0ULL && (ping_w & 0xFFFFULL) == 38ULL) {
            for (uint32_t i = 0u; i < 38u; i++) g_pktproc_io_buf[i] = g_net_tx_buf[i];
            uint32_t fore = 0u, rear = 0u, end_owner = 0u;
            uint64_t frq   = modem_cntfrq_hz();
            uint64_t ticks = (frq / 1000ULL) * (uint64_t)timeout_ms;
            uint64_t t_tx  = modem_cntpct_now();
            if (modem_pktproc_tx_raw(ch_id, q_idx, pad_en, g_pktproc_io_buf, 38u,
                                     &fore, &rear, &end_owner) == 0u)
            {
                st = 2u; /* RX_TMO unless matched */
                while (1) {
                    uint64_t elapsed = modem_cntpct_now() - t_tx;
                    if (elapsed >= ticks) break;
                    uint64_t rem_ms = (ticks - elapsed) / (frq / 1000ULL);
                    if (rem_ms == 0ULL) rem_ms = 1ULL;
                    uint64_t slice_ms = (rem_ms > 80ULL) ? 80ULL : rem_ms;
                    uint32_t rq = 0u, rc_id = 0u, rpl = 0u, rcl = 0u, rds = 0u, rf = 0u, rr = 0u;
                    uint32_t rx_st = modem_raw_rx_poll_ch(ch_id, (uint32_t)slice_ms, g_pktproc_io_buf, 1584u,
                                                          &rc_id, &rpl, &rcl);
                    if (rx_st == 1u) {
                        uint64_t pp_ms = (rem_ms > 20ULL) ? 20ULL : rem_ms;
                        rx_st = modem_pktproc_rx_raw(0xFu, (uint32_t)pp_ms, g_pktproc_io_buf, 1584u,
                                                     &rq, &rc_id, &rpl, &rcl, &rds, &rf, &rr);
                    }
                    if (rx_st == 3u) { st = 3u; break; }
                    if (rx_st == 1u) continue;
                    if (rx_st != 0u) break;
                    rx_cnt++;
                    rx_ch_id   = rc_id;
                    rx_pkt_len = rpl;
                    if (rcl >= 28u && rcl <= 1584u) {
                        for (uint32_t i = 0u; i < rcl; i++) g_net_rx_buf[i] = g_pktproc_io_buf[i];
                        uint64_t ir = silo_modem_rmnet_parse_icmp_reply(rcl, icmp_seq);
                        if ((ir >> 63) != 0ULL) {
                            uint64_t dt = modem_cntpct_now() - t_tx;
                            rtt_us       = (uint32_t)((dt * 1000000ULL) / frq);
                            reply_ttl    = (uint32_t)((ir >> 32) & 0xFFULL);
                            reply_src_ip = (uint32_t)(ir & 0xFFFFFFFFULL);
                            st = 0u;
                            break;
                        }
                    }
                }
            }
        }
        g_guard_subsys = 3u;
        g_guard_op     = 21u;
        uint32_t s2h1 = g_hw.is_qemu_virt ? 0u : el2_hw_read32(0x12092000ULL);
        uint32_t words[8] = { st, rtt_us, reply_ttl, reply_src_ip, rx_ch_id, rx_pkt_len, rx_cnt, s2h1 };
        for (uint32_t i = 0u; i < 8u; i++) u32_write_le(&g_net_tx_buf[8u + i * 4u], words[i]);
        tx_len = modem_smd1_build_raw_ack(0x95u, seq, 32u);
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

    if (tx_len > 0ULL && tx_len <= 1600ULL) {
        for (uint32_t i = 0u; i < (uint32_t)tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    }
}

/* ============================================================================
 * GOAL Track 3, 4 & 5: Encrypted Secret Store (SVL1), Wi-Fi 7 SIP/RTP Phone,
 *                      Beeper Free-Text QWERTY + UDP/5110 & Camera Ops State
 * ============================================================================ */
static uint8_t  g_secret_slots[16][92];
static uint16_t g_secret_occ_mask   = 0u;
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
static int sip_load_host_from_vault(void);
static void vault_hydrate_settings_from_slots(void);
static void silo_cfg3_apply_meta64(uint64_t meta);
static uint64_t silo_cfg3_current_meta64(void);
static void settings_set_msg(const char * s);

/* Persistent encrypted UFS A/B container (SILOVLT1 v3, 16 slots + SILOCFG3, 4096 B, zero plaintext on flash) */
#define SILO_UFS_STORE_MAGIC 0x31544C564F4C4953ULL /* "SILOVLT1" LE */
#define SILO_PIN_MAGIC       0x50494E5631303030ULL /* "PINV1000" LE */
#define SILO_PIN_ROUNDS      64u
static uint8_t  g_ufs_store_stage[4096] __attribute__((aligned(64)));
static uint64_t g_ufs_store_lba_a     = 0ULL;
static uint64_t g_ufs_store_lba_b     = 0ULL;
static uint32_t g_ufs_store_ready     = 0u;
static uint32_t g_ufs_store_seq       = 0u;
static uint32_t g_ufs_store_loaded    = 0u;
static uint32_t g_ufs_store_last_err  = 0u;
static char     g_ufs_store_part[16]  = "NONE";
static int      g_ufs_gpt_ready       = 0;
static uint32_t g_vault_custom_pin_set = 0u;
static uint64_t g_vault_hw_salt        = 0ULL;
static uint64_t g_vault_pin_verifier   = 0ULL;
static uint32_t g_vault_pin_rounds     = SILO_PIN_ROUNDS;

/* Vault-hydrated saved Wi-Fi cache (up to 4 profiles; PSKs are NEVER cached in plaintext RAM) */
static char     g_saved_wifi_ssid[36];
static uint32_t g_saved_wifi_ssid_len = 0u;
static uint32_t g_saved_wifi_ready    = 0u;
static char     g_saved_wifi_ssids[4][33];
static uint32_t g_saved_wifi_ssid_lens[4];
static uint32_t g_saved_wifi_mask     = 0u; /* bit i = profile i has SSID saved */

/* Boot PIN / AFU Lock Screen state (0=UNLOCKED, 1=BFU_LOCKED, 2=AFU_LOCKED) */
static uint32_t g_lock_state              = 1u; /* Hardware boots locked (BFU); QEMU exits before shell */
static uint32_t g_screen_blanked          = 0u;
static uint32_t g_lock_fp_status          = 2u; /* 2=PIN REQ (BFU) */
static uint32_t g_lock_ud_status          = 0u; /* 0=BFU gated */
static uint64_t g_lock_pin_state          = 0ULL;
static uint32_t g_lock_pressed_key        = 0xFFu;
static uint32_t g_post_pin_auto_net_pend  = 0u;
static uint32_t g_auto_net_ran            = 0u;
static uint32_t g_vault_ui_page           = 0u; /* 0 = slots 0..7, 1 = slots 8..15 */

/* On-phone unlocked Vault UI state */
static uint32_t g_vault_reveal_slot = 0xFFu;
static char     g_vault_reveal_buf[56];
static uint32_t g_vault_edit_slot   = 0xFFu;
static char     g_vault_edit_buf[56];
static uint32_t g_vault_edit_len    = 0u;
static char     g_vault_ui_msg[64]  = "READY";

static const char * vault_default_slot_label(uint32_t slot) {
    static const char * const defs[16] = {
        "beeper_tok", "beeper_host", "wifi_ssid", "wifi_psk",
        "cam_cfg", "sip_host", "secret_6", "secret_7",
        "wifi_ssid_1", "wifi_psk_1", "wifi_ssid_2", "wifi_psk_2",
        "wifi_ssid_3", "wifi_psk_3", "secret_14", "secret_15"
    };
    return (slot < 16u) ? defs[slot] : "secret";
}

static uint64_t silo_cfg3_current_meta64(void) {
    uint64_t base = silo_secret_cfg3_pack_meta(
        g_vault_auto_net ? 1u : 0u,
        g_cfg_wifi_en ? 1u : 0u,
        g_cfg_cell_en ? 1u : 0u,
        (g_cfg_cell_slot == 0u) ? 0u : 1u,
        (g_cfg_cell_pdp == 2u || g_cfg_cell_pdp == 3u) ? g_cfg_cell_pdp : 1u,
        (g_cfg_cell_rat == 0x000403FEu) ? 0x000403FEu : 0x00000080u,
        (g_hapt_level <= 2u) ? g_hapt_level : 1u,
        (g_cfg_home_tab < 5u) ? g_cfg_home_tab : 0u);
    return silo_secret_cfg3_set_sec_flags(base, g_cfg_airplane, g_cfg_lockdown, g_cfg_dev_trap);
}

static void silo_cfg3_apply_meta64(uint64_t meta) {
    g_vault_auto_net = (uint32_t)(meta & 1ULL);
    g_cfg_wifi_en    = (uint32_t)((meta >> 1) & 1ULL);
    g_cfg_cell_en    = (uint32_t)((meta >> 2) & 1ULL);
    g_cfg_airplane   = silo_secret_cfg3_get_airplane(meta);
    g_cfg_lockdown   = silo_secret_cfg3_get_lockdown(meta);
    g_cfg_dev_trap   = silo_secret_cfg3_get_devtrap(meta);
    g_cfg_cell_slot  = ((uint32_t)((meta >> 8) & 0xFFULL) == 0u) ? 0u : 1u;
    uint32_t pdp     = (uint32_t)((meta >> 16) & 0xFFULL);
    g_cfg_cell_pdp   = (pdp == 2u || pdp == 3u) ? pdp : 1u;
    uint32_t rat     = (uint32_t)((meta >> 24) & 0xFFFFFFFFULL);
    g_cfg_cell_rat   = (rat == 0x000403FEu) ? 0x000403FEu : 0x00000080u;
    uint32_t hl      = (uint32_t)((meta >> 56) & 0x0FULL);
    g_hapt_level     = (hl <= 2u) ? hl : 1u;
    if (g_hapt_online && !g_hw.is_qemu_virt) (void)silo_haptics_set_level((uint64_t)g_hapt_level);
    uint32_t ht      = (uint32_t)((meta >> 60) & 0x0FULL);
    g_cfg_home_tab   = (ht < 5u) ? ht : 0u;
}

static void vault_clear_saved_wifi_cache(void) {
    g_saved_wifi_ready    = 0u;
    g_saved_wifi_ssid_len = 0u;
    g_saved_wifi_mask     = 0u;
    silo_zero_volatile((volatile uint8_t *)g_saved_wifi_ssid, sizeof(g_saved_wifi_ssid));
    for (uint32_t i = 0u; i < 4u; i++) {
        g_saved_wifi_ssid_lens[i] = 0u;
        silo_zero_volatile((volatile uint8_t *)g_saved_wifi_ssids[i], sizeof(g_saved_wifi_ssids[i]));
    }
}

static void vault_hard_lock_zeroize(void) {
    g_secret_pin_packed = 0ULL;
    g_secret_pin_len    = 0ULL;
    g_secret_unlocked   = 0u;
    g_secret_fp32       = 0u;
    vault_clear_saved_wifi_cache();
    g_vault_reveal_slot = 0xFFu;
    silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
    g_vault_edit_slot   = 0xFFu;
    g_vault_edit_len    = 0u;
    silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
    g_lock_pin_state    = 0ULL;
    g_lock_state        = 1u; /* BFU_LOCKED */
    g_lock_fp_status    = 4u; /* HARD LOCK */
    g_lock_ud_status    = 0u; /* BFU gated */
    g_post_pin_auto_net_pend = 0u;
    silo_zero_volatile(g_net_rx_buf, 512u);
    (void)silo_secret_zeroize_buf(0u, 512u);
}

static uint32_t vlt_copy_str(char * dst, uint32_t cap, uint32_t pos, const char * s) {
    if (!dst || cap == 0u) return 0u;
    while (s && *s && pos + 1u < cap) dst[pos++] = *s++;
    dst[pos] = '\0';
    return pos;
}

static uint32_t vlt_append_u32(char * dst, uint32_t cap, uint32_t pos, uint32_t v) {
    char tmp[12];
    uint32_t n = 0u;
    if (v == 0u) tmp[n++] = '0';
    else {
        while (v > 0u && n < 10u) {
            tmp[n++] = (char)('0' + (v % 10u));
            v /= 10u;
        }
    }
    while (n > 0u && pos + 1u < cap) dst[pos++] = tmp[--n];
    dst[pos] = '\0';
    return pos;
}

static uint32_t vlt_append_hex32(char * dst, uint32_t cap, uint32_t pos, uint32_t v) {
    static const char hx[] = "0123456789ABCDEF";
    for (int i = 28; i >= 0; i -= 4) {
        if (pos + 1u < cap) dst[pos++] = hx[(v >> (uint32_t)i) & 0xFu];
    }
    dst[pos] = '\0';
    return pos;
}

static uint32_t vlt_append_ipv4(char * dst, uint32_t cap, uint32_t pos, uint32_t ip) {
    pos = vlt_append_u32(dst, cap, pos, (ip >> 24) & 0xFFu);
    pos = vlt_copy_str(dst, cap, pos, ".");
    pos = vlt_append_u32(dst, cap, pos, (ip >> 16) & 0xFFu);
    pos = vlt_copy_str(dst, cap, pos, ".");
    pos = vlt_append_u32(dst, cap, pos, (ip >> 8) & 0xFFu);
    pos = vlt_copy_str(dst, cap, pos, ".");
    return vlt_append_u32(dst, cap, pos, ip & 0xFFu);
}

static void vault_set_msg(const char * s) {
    (void)vlt_copy_str(g_vault_ui_msg, sizeof(g_vault_ui_msg), 0u, s);
}

static uint64_t le64_read(const uint8_t * p) {
    return (uint64_t)le32_read(p) | ((uint64_t)le32_read(p + 4u) << 32);
}

static void le32_write_buf(uint8_t * p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static void le64_write_buf(uint8_t * p, uint64_t v) {
    le32_write_buf(p, (uint32_t)(v & 0xFFFFFFFFULL));
    le32_write_buf(p + 4u, (uint32_t)(v >> 32));
}

static int ufs_store_validate_dma_block(uint32_t * out_seq, uint32_t * out_occ, uint64_t * out_nonce) {
    uint8_t * blk = &g_ufs_dma_buf[0x1000u];
    if (le64_read(blk + 0u) != SILO_UFS_STORE_MAGIC) return 0;
    uint32_t ver = le32_read(blk + 8u);
    uint32_t seq = le32_read(blk + 12u);
    uint32_t occ = le32_read(blk + 16u);
    uint64_t nce = le64_read(blk + 24u);
    if (!silo_secret_vlt_check_header(ver, occ)) return 0;

    uint64_t saved_tag = le64_read(blk + 4088u);
    le64_write_buf(blk + 4088u, 0ULL);
    uint64_t calc_tag = silo_vault_hash_ufs_dma(0x1000ULL);
    le64_write_buf(blk + 4088u, saved_tag);
    if (calc_tag != saved_tag) return 0;

    if (out_seq)   *out_seq   = seq;
    if (out_occ)   *out_occ   = occ;
    if (out_nonce) *out_nonce = nce;
    return 1;
}

static int ufs_store_block_is_zero(void) {
    const uint8_t * blk = &g_ufs_dma_buf[0x1000u];
    for (uint32_t i = 0u; i < 4096u; i++) {
        if (blk[i] != 0u) return 0;
    }
    return 1;
}

static int ufs_store_block_safe_to_write(uint64_t lba) {
    if (lba < 34ULL) return 0;
    uint64_t r = silo_ufs_read_block((uint64_t)(uintptr_t)g_ufs_dma_buf, 0ULL, lba);
    if ((r >> 32) != 1ULL) return 0;
    const uint8_t * blk = &g_ufs_dma_buf[0x1000u];
    if (le64_read(blk + 0u) == SILO_UFS_STORE_MAGIC) return 1;
    if (ufs_store_block_is_zero()) return 1;
    return 0;
}

static void ufs_audit_print_slot_status(const char * tag, uint64_t lba) {
    usb_push_str("  "); usb_push_str(tag); usb_push_str(" LBA="); usb_push_dec(lba); usb_push_str(": ");
    uint64_t r = silo_ufs_read_block((uint64_t)(uintptr_t)g_ufs_dma_buf, 0ULL, lba);
    if ((r >> 32) != 1ULL) {
        usb_push_str("READ_ERR="); usb_push_hex64(r); usb_push_str("\n");
        return;
    }
    const uint8_t * blk = &g_ufs_dma_buf[0x1000u];
    if (ufs_store_block_is_zero()) {
        usb_push_str("EMPTY_ZERO\n");
    } else if (le64_read(blk + 0u) == SILO_UFS_STORE_MAGIC) {
        uint32_t seq = 0u, occ = 0u;
        uint64_t nce = 0ULL;
        int ok = ufs_store_validate_dma_block(&seq, &occ, &nce);
        usb_push_str("SILOVLT1(seq="); usb_push_dec((uint64_t)(ok ? seq : le32_read(blk + 12u)));
        usb_push_str(", occ="); usb_push_hex64((uint64_t)(ok ? occ : le32_read(blk + 16u)));
        usb_push_str(ok ? ", b3=OK)\n" : ", b3=BAD)\n");
    } else {
        usb_push_str("NON_ZERO_REFUSED(first32="); usb_push_hex64((uint64_t)le32_read(blk + 0u)); usb_push_str(")\n");
    }
}

static int ufs_name_eq_ascii(const char * a, uint32_t alen, const char * lit) {
    uint32_t i = 0u;
    while (lit[i] != '\0') {
        if (i >= alen || a[i] != lit[i]) return 0;
        i++;
    }
    return i == alen;
}

static void ufs_gpt_audit_and_locate(uint64_t ufs_dma_phys, int log_usb) {
    if (g_hw.is_qemu_virt || !g_ufs_gpt_ready) {
        if (log_usb) usb_push_str("UFS GPT AUDIT: unavailable (QEMU or GPT not ready)\n");
        return;
    }
    uint64_t r1 = silo_ufs_read_block(ufs_dma_phys, 0ULL, 1ULL);
    if ((r1 >> 32) != 1ULL) {
        if (log_usb) { usb_push_str("UFS GPT AUDIT: LBA1 READ ERR="); usb_push_hex64(r1); usb_push_str("\n"); }
        return;
    }
    if (el2_dma_read32(0x1000ULL) != 0x20494645u || el2_dma_read32(0x1004ULL) != 0x54524150u) {
        if (log_usb) usb_push_str("UFS GPT AUDIT: bad EFI PART signature\n");
        return;
    }
    uint32_t num_ent = el2_dma_read32(0x1050ULL);
    uint32_t blk_cnt = (num_ent + 31u) / 32u;
    if (blk_cnt < 1u) blk_cnt = 1u;
    if (blk_cnt > 4u) blk_cnt = 4u;

    uint64_t misc_first = 0ULL, misc_last = 0ULL;
    uint64_t klog_first = 0ULL, klog_last = 0ULL;
    int have_misc = 0, have_klog = 0;

    if (log_usb) {
        usb_push_str("=== LUN0 GPT AUDIT (entries=");
        usb_push_dec((uint64_t)num_ent);
        usb_push_str(") ===\n");
    }

    for (uint32_t b = 0u; b < blk_cnt; b++) {
        uint64_t rb = silo_ufs_read_block(ufs_dma_phys, 0ULL, 2ULL + (uint64_t)b);
        if ((rb >> 32) != 1ULL) break;
        for (uint32_t e = 0u; e < 32u; e++) {
            uint32_t idx = b * 32u + e;
            if (idx >= num_ent) break;
            const uint8_t * ent = &g_ufs_dma_buf[0x1000u + e * 128u];
            uint64_t g0 = le64_read(ent + 0u);
            if (g0 == 0ULL) continue;
            uint64_t first_lba = le64_read(ent + 32u);
            uint64_t last_lba  = le64_read(ent + 40u);
            char name[40];
            uint32_t nlen = 0u;
            for (uint32_t c = 0u; c < 36u; c++) {
                uint16_t ch = (uint16_t)ent[56u + c * 2u] | ((uint16_t)ent[57u + c * 2u] << 8);
                if (ch == 0u) break;
                name[nlen++] = (ch >= 32u && ch <= 126u) ? (char)ch : '?';
            }
            name[nlen] = '\0';
            if (log_usb) {
                uint64_t kib = (last_lba >= first_lba) ? ((last_lba - first_lba + 1ULL) * 4ULL) : 0ULL;
                usb_push_str("  #"); usb_push_dec((uint64_t)idx);
                usb_push_str(" "); usb_push_str(name);
                usb_push_str(" "); usb_push_dec(first_lba);
                usb_push_str(".."); usb_push_dec(last_lba);
                usb_push_str(" ("); usb_push_dec(kib); usb_push_str(" KiB)\n");
            }
            if (ufs_name_eq_ascii(name, nlen, "misc")) {
                misc_first = first_lba; misc_last = last_lba; have_misc = 1;
            } else if (ufs_name_eq_ascii(name, nlen, "klog")) {
                klog_first = first_lba; klog_last = last_lba; have_klog = 1;
            }
        }
    }

    if (have_misc && misc_last >= misc_first + 15ULL) {
        g_ufs_store_lba_a = misc_last - 1ULL;
        g_ufs_store_lba_b = misc_last;
        g_ufs_store_ready = 1u;
        (void)vlt_copy_str(g_ufs_store_part, sizeof(g_ufs_store_part), 0u, "MISC");
    } else if (have_klog && klog_last >= klog_first + 15ULL) {
        g_ufs_store_lba_a = klog_last - 1ULL;
        g_ufs_store_lba_b = klog_last;
        g_ufs_store_ready = 1u;
        (void)vlt_copy_str(g_ufs_store_part, sizeof(g_ufs_store_part), 0u, "KLOG");
    } else {
        g_ufs_store_ready = 0u;
        (void)vlt_copy_str(g_ufs_store_part, sizeof(g_ufs_store_part), 0u, "NONE");
    }

    if (log_usb) {
        usb_push_str("UFS STORE TARGET: part="); usb_push_str(g_ufs_store_part);
        usb_push_str(" ready="); usb_push_dec((uint64_t)g_ufs_store_ready);
        usb_push_str(" loaded="); usb_push_dec((uint64_t)g_ufs_store_loaded);
        usb_push_str(" seq="); usb_push_dec((uint64_t)g_ufs_store_seq);
        usb_push_str(" lbaA="); usb_push_dec(g_ufs_store_lba_a);
        usb_push_str(" lbaB="); usb_push_dec(g_ufs_store_lba_b);
        usb_push_str(" lastErr=0x"); usb_push_hex64((uint64_t)g_ufs_store_last_err);
        usb_push_str("\n");
        if (g_ufs_store_ready) {
            ufs_audit_print_slot_status("SLOT_A", g_ufs_store_lba_a);
            ufs_audit_print_slot_status("SLOT_B", g_ufs_store_lba_b);
        }
    }
}

static void silo_ufs_store_load(void) {
    if (g_hw.is_qemu_virt || !g_ufs_store_ready) return;
    int have_best = 0;
    uint32_t best_seq = 0u, best_occ = 0u;
    uint64_t best_nonce = 0ULL;
    uint64_t cands[2] = { g_ufs_store_lba_a, g_ufs_store_lba_b };
    for (uint32_t i = 0u; i < 2u; i++) {
        uint64_t r = silo_ufs_read_block((uint64_t)(uintptr_t)g_ufs_dma_buf, 0ULL, cands[i]);
        if ((r >> 32) != 1ULL) continue;
        uint32_t seq = 0u, occ = 0u;
        uint64_t nce = 0ULL;
        if (ufs_store_validate_dma_block(&seq, &occ, &nce)) {
            if (!have_best || seq > best_seq) {
                have_best  = 1;
                best_seq   = seq;
                best_occ   = occ;
                best_nonce = nce;
                for (uint32_t b = 0u; b < 1600u; b++) g_ufs_store_stage[b] = g_ufs_dma_buf[0x1000u + b];
            }
        }
    }
    if (have_best) {
        uint32_t ver = le32_read(&g_ufs_store_stage[8u]);
        for (uint32_t s = 0u; s < 16u; s++) {
            uint32_t off = silo_secret_slot_offset(s);
            if (off >= 32u && off + 92u <= 1600u && (s < 8u || ver >= 3u)) {
                for (uint32_t j = 0u; j < 92u; j++) {
                    g_secret_slots[s][j] = g_ufs_store_stage[off + j];
                }
            } else {
                silo_zero_volatile(g_secret_slots[s], 92u);
            }
        }
        /* Backward-compatible v2 metadata at [768..799] */
        uint64_t pmag = le64_read(&g_ufs_store_stage[768u]);
        uint64_t hslt = le64_read(&g_ufs_store_stage[776u]);
        uint64_t pver = le64_read(&g_ufs_store_stage[784u]);
        uint32_t prnd = le32_read(&g_ufs_store_stage[792u]);
        uint32_t anet = le32_read(&g_ufs_store_stage[796u]);
        if (pmag == SILO_PIN_MAGIC && prnd >= 1u && prnd <= 256u) {
            g_vault_custom_pin_set = 1u;
            g_vault_hw_salt        = hslt;
            g_vault_pin_verifier   = pver;
            g_vault_pin_rounds     = prnd;
        } else {
            g_vault_custom_pin_set = 0u;
            g_vault_hw_salt        = 0ULL;
            g_vault_pin_verifier   = 0ULL;
            g_vault_pin_rounds     = SILO_PIN_ROUNDS;
        }
        /* Unpack SILOCFG3 at [800..863] (falls back cleanly to defaults + explicit v2AutoNet on v1/v2!) */
        for (uint32_t i = 0u; i < 64u; i++) g_net_rx_buf[i] = g_ufs_store_stage[800u + i];
        uint64_t meta = silo_secret_cfg3_read_rx((ver >= 2u || anet != 0u) ? (anet ? 1u : 0u) : 1u);
        silo_zero_volatile(g_net_rx_buf, 64u);
        silo_cfg3_apply_meta64(meta);
        uint32_t apn_len = (uint32_t)g_net_tx_buf[32];
        if (apn_len == 0u || apn_len > 32u) {
            (void)vlt_copy_str(g_cfg_cell_apn, sizeof(g_cfg_cell_apn), 0u, "h2g2");
            g_cfg_cell_apn_len = 4u;
        } else {
            for (uint32_t i = 0u; i < apn_len; i++) g_cfg_cell_apn[i] = (char)g_net_tx_buf[i];
            g_cfg_cell_apn[apn_len] = '\0';
            g_cfg_cell_apn_len = apn_len;
        }
        silo_zero_volatile(g_net_tx_buf, 64u);
        silo_zero_volatile(g_ufs_store_stage, 1600u);
        g_secret_occ_mask  = (uint16_t)(best_occ & ((ver >= 3u) ? 0xFFFFu : 0xFFu));
        g_ufs_store_seq    = best_seq;
        g_secret_nonce_ctr = best_nonce + 16ULL;
        g_ufs_store_loaded = 1u;
    } else {
        silo_cfg3_apply_meta64(silo_secret_cfg3_default_meta());
        (void)vlt_copy_str(g_cfg_cell_apn, sizeof(g_cfg_cell_apn), 0u, "h2g2");
        g_cfg_cell_apn_len = 4u;
    }
}

static int silo_ufs_store_save(void) {
    if (g_hw.is_qemu_virt || !g_ufs_store_ready) {
        g_ufs_store_last_err = 0xE0u;
        vault_set_msg("SAVED IN RAM ONLY (NO UFS)");
        return 0;
    }
    uint64_t target_lba = ((g_ufs_store_seq & 1u) == 0u) ? g_ufs_store_lba_a : g_ufs_store_lba_b;
    if (!ufs_store_block_safe_to_write(target_lba)) {
        g_ufs_store_last_err = 0xEEu;
        vault_set_msg("UFS WRITE REFUSED (NON-ZERO)");
        return 0;
    }
    uint32_t new_seq = g_ufs_store_seq + 1u;
    silo_zero_volatile(g_ufs_store_stage, sizeof(g_ufs_store_stage));
    le64_write_buf(g_ufs_store_stage + 0u, SILO_UFS_STORE_MAGIC);
    le32_write_buf(g_ufs_store_stage + 8u, 3u); /* SILOVLT1 v3 (16 slots + SILOCFG3) */
    le32_write_buf(g_ufs_store_stage + 12u, new_seq);
    le32_write_buf(g_ufs_store_stage + 16u, (uint32_t)g_secret_occ_mask);
    le32_write_buf(g_ufs_store_stage + 20u, 0u);
    le64_write_buf(g_ufs_store_stage + 24u, g_secret_nonce_ctr);
    for (uint32_t s = 0u; s < 16u; s++) {
        uint32_t off = silo_secret_slot_offset(s);
        if (off >= 32u && off + 92u <= 1600u) {
            for (uint32_t j = 0u; j < 92u; j++) {
                g_ufs_store_stage[off + j] = g_secret_slots[s][j];
            }
        }
    }
    if (g_vault_custom_pin_set) {
        le64_write_buf(g_ufs_store_stage + 768u, SILO_PIN_MAGIC);
        le64_write_buf(g_ufs_store_stage + 776u, g_vault_hw_salt);
        le64_write_buf(g_ufs_store_stage + 784u, g_vault_pin_verifier);
        le32_write_buf(g_ufs_store_stage + 792u, g_vault_pin_rounds);
    }
    le32_write_buf(g_ufs_store_stage + 796u, g_vault_auto_net ? 1u : 0u);
    /* Write SILOCFG3 at [800..863] */
    uint32_t al = silo_cfg3_stage_apn_rx();
    uint32_t cn = silo_secret_cfg3_write_tx(silo_cfg3_current_meta64(), al);
    silo_zero_volatile(g_net_rx_buf, 64u);
    if (cn == 64u) {
        for (uint32_t i = 0u; i < 64u; i++) g_ufs_store_stage[800u + i] = g_net_tx_buf[i];
    }
    silo_zero_volatile(g_net_tx_buf, 64u);
    for (uint32_t i = 0u; i < 4096u; i++) g_ufs_dma_buf[0x1000u + i] = g_ufs_store_stage[i];
    uint64_t tag = silo_vault_hash_ufs_dma(0x1000ULL);
    le64_write_buf(&g_ufs_dma_buf[0x1000u + 4088u], tag);

    uint64_t wr = silo_ufs_write_block((uint64_t)(uintptr_t)g_ufs_dma_buf, 0ULL, target_lba);
    if ((wr >> 32) != 1ULL || ((wr >> 24) & 0xFFu) != 0x21u ||
        ((wr >> 16) & 0xFFu) != 0u || ((wr >> 8) & 0xFFu) != 0u) {
        g_ufs_store_last_err = (uint32_t)(wr >> 56);
        usb_push_str("UFS STORE WRITE ERR lba="); usb_push_dec(target_lba);
        usb_push_str(" res="); usb_push_hex64(wr); usb_push_str("\n");
        vault_set_msg("UFS WRITE ERROR");
        return 0;
    }

    /* Read back and verify BLAKE3 integrity + monotonic sequence */
    uint64_t rd = silo_ufs_read_block((uint64_t)(uintptr_t)g_ufs_dma_buf, 0ULL, target_lba);
    uint32_t rb_seq = 0u, rb_occ = 0u;
    uint64_t rb_nonce = 0ULL;
    if ((rd >> 32) != 1ULL || !ufs_store_validate_dma_block(&rb_seq, &rb_occ, &rb_nonce) || rb_seq != new_seq) {
        g_ufs_store_last_err = 0xEFu;
        vault_set_msg("UFS READBACK VERIFY FAILED");
        return 0;
    }

    g_ufs_store_seq      = new_seq;
    g_ufs_store_loaded   = 1u;
    g_ufs_store_last_err = 0u;
    char m[64];
    uint32_t p = vlt_copy_str(m, sizeof(m), 0u, "SAVED UFS ");
    p = vlt_copy_str(m, sizeof(m), p, g_ufs_store_part);
    p = vlt_copy_str(m, sizeof(m), p, " SEQ=");
    (void)vlt_append_u32(m, sizeof(m), p, new_seq);
    vault_set_msg(m);
    return 1;
}

static uint64_t vault_compute_pin_verifier(uint64_t pin_packed, uint64_t pin_len,
                                           uint64_t hw_salt, uint32_t rounds) {
    uint64_t acc = silo_vault_blake3_64(
        pin_packed, pin_len, hw_salt, 0x53494C4F50494E32ULL,
        0ULL, 0ULL, 0ULL, 0ULL, 32ULL, 0ULL);
    for (uint32_t r = 0u; r < rounds; r++) {
        acc = silo_vault_blake3_64(
            acc, hw_salt, (uint64_t)r, pin_packed ^ ((uint64_t)r * 0x9E3779B97F4A7C15ULL),
            0ULL, 0ULL, 0ULL, 0ULL, 32ULL, 0ULL);
    }
    return acc;
}

static int vault_verify_pin_any(uint64_t pin_packed, uint64_t pin_len, uint32_t * out_fp32) {
    if (pin_len < 4ULL || pin_len > 8ULL) return 0;
    if (!g_vault_custom_pin_set) {
        uint64_t vr = silo_vault_unlock_pin(pin_packed, pin_len);
        if ((vr >> 32) == 0ULL) return 0;
        if (out_fp32) *out_fp32 = (uint32_t)(vr & 0xFFFFFFFFULL);
        return 1;
    }
    uint64_t v = vault_compute_pin_verifier(pin_packed, pin_len, g_vault_hw_salt, g_vault_pin_rounds);
    uint64_t diff = v ^ g_vault_pin_verifier;
    if (diff != 0ULL) return 0;
    uint64_t fp = silo_secret_kdf_fingerprint(pin_packed, pin_len);
    if ((fp >> 32) != 1ULL) return 0;
    if (out_fp32) *out_fp32 = (uint32_t)(fp & 0xFFFFFFFFULL);
    return 1;
}

static void handle_svl1_frame(uint32_t flen) {
    uint64_t vr = silo_secret_svl1_validate_rx(flen);
    if (!(vr >> 63)) return;
    uint32_t cmd  = (uint32_t)(vr & 0xFFu);
    uint32_t seq  = (uint32_t)((vr >> 8) & 0xFFu);
    uint32_t tx_n = 0u;

    if (cmd == 1u) { /* VL_CMD_STATUS */
        tx_n = silo_secret_svl1_build_status_ack(seq, g_secret_unlocked, (uint32_t)g_secret_occ_mask,
                                                 (uint32_t)total_secret_wipes, g_secret_fp32);
    } else if (cmd == 2u) { /* VL_CMD_UNLOCK: [pinPacked u64, pinLen u32] at rx[8..19] */
        uint64_t pp = (uint64_t)le32_read(&g_net_rx_buf[8]) | ((uint64_t)le32_read(&g_net_rx_buf[12]) << 32);
        uint32_t pl = le32_read(&g_net_rx_buf[16]);
        uint32_t vfp = 0u;
        if (vault_verify_pin_any(pp, (uint64_t)pl, &vfp)) {
            uint64_t fp = silo_secret_kdf_fingerprint(pp, (uint64_t)pl);
            g_secret_pin_packed = pp;
            g_secret_pin_len    = pl;
            g_secret_unlocked   = 1u;
            g_secret_fp32       = (fp >> 32) ? (uint32_t)(fp & 0xFFFFFFFFULL) : vfp;
            g_lock_state        = 0u;
            g_screen_blanked    = 0u;
            g_lock_fp_status    = 3u;
            if (!g_auto_net_ran && g_vault_auto_net) g_post_pin_auto_net_pend = 1u;
            vault_hydrate_settings_from_slots();
            tx_n = silo_secret_svl1_build_ack8(0x82u, seq, 1u, g_secret_fp32);
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x82u, seq, 0u, 0u);
        }
    } else if (cmd == 3u) { /* VL_CMD_LOCK (HARD LOCK) */
        vault_hard_lock_zeroize();
        vault_set_msg("LOCKED");
        tx_n = silo_secret_svl1_build_ack8(0x83u, seq, 1u, (uint32_t)total_secret_wipes);
    } else if (cmd == 4u) { /* VL_CMD_PUT: [slot, ptLen, label(16), pt(ptLen)] at rx[8..] */
        uint32_t slot = g_net_rx_buf[8], ptlen = g_net_rx_buf[9];
        if (g_secret_unlocked && slot < 16u && ptlen <= 48u) {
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
                g_secret_occ_mask |= (uint16_t)(1u << slot);
                if (g_ufs_store_ready && !g_hw.is_qemu_virt) (void)silo_ufs_store_save();
                if (slot == 5u) (void)sip_load_host_from_vault();
                tx_n = silo_secret_svl1_build_ack8(0x84u, seq, 1u, slot | (ptlen << 8));
            } else {
                tx_n = silo_secret_svl1_build_ack8(0x84u, seq, 0u, 2u);
            }
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x84u, seq, 0u, 1u);
        }
    } else if (cmd == 5u) { /* VL_CMD_GET: [slot] at rx[8] */
        uint32_t slot = g_net_rx_buf[8];
        if (g_secret_unlocked && slot < 16u && (g_secret_occ_mask & (uint16_t)(1u << slot))) {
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
        if (slot < 16u) {
            silo_zero_volatile(g_secret_slots[slot], 92u);
            g_secret_occ_mask &= (uint16_t)~(1u << slot);
            if (g_ufs_store_ready && !g_hw.is_qemu_virt) (void)silo_ufs_store_save();
            tx_n = silo_secret_svl1_build_ack8(0x86u, seq, 1u, (uint32_t)g_secret_occ_mask);
        } else {
            tx_n = silo_secret_svl1_build_ack8(0x86u, seq, 0u, (uint32_t)g_secret_occ_mask);
        }
    } else if (cmd == 7u) { /* VL_CMD_LIST (324 B payload, 16 slots, v3) */
        g_net_tx_buf[8] = (uint8_t)g_secret_unlocked;
        g_net_tx_buf[9] = (uint8_t)(g_secret_occ_mask & 0xFFu);
        g_net_tx_buf[10] = 16u;
        g_net_tx_buf[11] = (uint8_t)((g_secret_occ_mask >> 8) & 0xFFu);
        for (uint32_t s = 0u; s < 16u; s++) {
            uint32_t off = 12u + s * 20u;
            int occ = (g_secret_occ_mask & (uint16_t)(1u << s)) != 0u;
            g_net_tx_buf[off + 0u] = (uint8_t)s;
            g_net_tx_buf[off + 1u] = occ ? g_secret_slots[s][3] : 0u;
            g_net_tx_buf[off + 2u] = 0u; g_net_tx_buf[off + 3u] = 0u;
            for (uint32_t c = 0u; c < 16u; c++) {
                g_net_tx_buf[off + 4u + c] = occ ? g_secret_slots[s][12u + c] : 0u;
            }
        }
        tx_n = silo_secret_svl1_finish_tx(0x87u, seq, 324u);
    } else if (cmd == 8u) { /* VL_CMD_EXPORT */
        uint32_t slot = g_net_rx_buf[8];
        if (slot < 16u && (g_secret_occ_mask & (uint16_t)(1u << slot))) {
            for (uint32_t i = 0u; i < 92u; i++) g_net_tx_buf[8u + i] = g_secret_slots[slot][i];
            tx_n = silo_secret_svl1_finish_tx(0x88u, seq, 92u);
        } else {
            for (uint32_t i = 0u; i < 4u; i++) g_net_tx_buf[8u + i] = 0u;
            tx_n = silo_secret_svl1_finish_tx(0x88u, seq, 4u);
        }
    } else if (cmd == 9u) { /* VL_CMD_IMPORT (92 B sealed record at rx[8..99]) */
        uint32_t magic = (uint32_t)g_net_rx_buf[8] | ((uint32_t)g_net_rx_buf[9] << 8);
        uint32_t slot  = g_net_rx_buf[10], flags = g_net_rx_buf[11];
        if (magic == 0x534Cu && slot < 16u && (flags & 0x80u) && (flags & 0x3Fu) <= 48u) {
            for (uint32_t i = 0u; i < 92u; i++) g_secret_slots[slot][i] = g_net_rx_buf[8u + i];
            g_secret_occ_mask |= (uint16_t)(1u << slot);
            if (g_ufs_store_ready && !g_hw.is_qemu_virt) (void)silo_ufs_store_save();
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
    g_beeper_proxy_rx_cnt++;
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
#define g_beeper_http_acc  ((uint8_t *)(uintptr_t)(g_arena_base + 0x04E20000ULL))
#define BEEPER_HTTP_ACC_CAP (128u * 1024u) /* 0x84E20000..0x84E3FFFF */
static uint8_t  g_beeper_raw_eth[1536];
static char     g_beeper_chat_ids[6][64];
static uint8_t  g_beeper_chat_id_len[6];
static uint32_t g_beeper_direct_ip     = 0u;
static uint32_t g_beeper_direct_port   = 0u;
static uint32_t g_beeper_direct_mac_hi = 0u;
static uint32_t g_beeper_direct_mac_lo = 0u;
static uint32_t g_beeper_tcp_ephemeral = 0u;

static uint32_t secret_read_slot_plain(uint32_t slot, uint8_t * out_buf, uint32_t out_cap) {
    if (!g_secret_unlocked || slot >= 16u || !(g_secret_occ_mask & (uint16_t)(1u << slot))) return 0u;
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

static uint32_t secret_read_beeper_token(uint8_t out[96]) {
    uint32_t n0 = secret_read_slot_plain(0u, out, 48u);
    if (n0 == 48u && (g_secret_occ_mask & (uint16_t)(1u << 14))) {
        uint32_t n1 = secret_read_slot_plain(14u, out + 48u, 48u);
        return 48u + n1;
    }
    return n0;
}

static void beeper_parse_iso_hhmm(const uint8_t * s, uint32_t len, uint8_t * hr, uint8_t * mn) {
    *hr = 0u; *mn = 0u;
    for (uint32_t i = 0u; i + 6u <= len; i++) {
        if (s[i] == 'T' && s[i + 1u] >= '0' && s[i + 1u] <= '9' &&
            s[i + 2u] >= '0' && s[i + 2u] <= '9' && s[i + 3u] == ':' &&
            s[i + 4u] >= '0' && s[i + 4u] <= '9' && s[i + 5u] >= '0' && s[i + 5u] <= '9') {
            uint32_t h = (uint32_t)(s[i + 1u] - '0') * 10u + (uint32_t)(s[i + 2u] - '0');
            uint32_t m = (uint32_t)(s[i + 4u] - '0') * 10u + (uint32_t)(s[i + 5u] - '0');
            if (h <= 23u && m <= 59u) { *hr = (uint8_t)h; *mn = (uint8_t)m; }
            return;
        }
    }
}

static void beeper_json_copy_ascii(const uint8_t * src, uint32_t len, char * dst, uint32_t cap) {
    uint32_t o = 0u;
    for (uint32_t i = 0u; i < len && o < cap; i++) {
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
    if (len == 0u) return 7u;
    uint8_t c0 = (s[0] >= 'a' && s[0] <= 'z') ? (uint8_t)(s[0] - 32u) : s[0];
    if (c0 == 'D') return 8u; /* Discord (DSCD) */
    if (c0 == 'I') return 0u; /* iMessage (IMSG) */
    if (c0 == 'W') return 1u; /* WhatsApp (WAPP) */
    if (c0 == 'S') {
        if (len >= 2u && (s[1] == 'i' || s[1] == 'I')) return 2u; /* Signal (SGNL) */
        if (len >= 2u && (s[1] == 'l' || s[1] == 'L')) return 4u; /* Slack (SLCK) */
        return 3u;                                                /* SMS */
    }
    if (c0 == 'T') return 5u; /* Telegram (TGRM) */
    if (c0 == 'M' || c0 == 'B') return 6u; /* Matrix / Beeper (MTRX) */
    if (c0 == 'R') return 3u; /* RCS -> SMS */
    return 7u;                /* Other (OTHR) */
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
            for (int q = 0; q < 64; q++) {
                uint32_t rlen = wifi_flow_poll_rx_eth(eth, sizeof(eth));
                if (rlen == 0u) break;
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

static int net_is_wifi_ready(void) {
    return (g_wifi_booted && g_wifi_flow_created[0] && g_wifi_dhcp_ip != 0u) ? 1 : 0;
}

static int net_is_cell_v4_ready(void) {
    return (g_cell_data_up && g_cell_ip_be != 0u) ? 1 : 0;
}

static int net_is_public_ipv4(uint32_t ip) {
    uint32_t a = (ip >> 24) & 0xFFu;
    uint32_t b = (ip >> 16) & 0xFFu;
    if (a == 0u || a == 10u || a == 127u || a >= 224u) return 0;
    if (a == 100u && b >= 64u && b <= 127u) return 0;
    if (a == 169u && b == 254u) return 0;
    if (a == 172u && b >= 16u && b <= 31u) return 0;
    if (a == 192u && b == 168u) return 0;
    return 1;
}

static uint32_t net_cell_data_ch(void) {
    return 180u + g_cell_cid;
}

static int net_l2_tx_frame(int use_cell, const uint8_t * eth, uint32_t eth_len) {
    if (!eth || eth_len < 14u || eth_len > 1518u) return 0;
    if (!use_cell) {
        return (wifi_flow_tx_eth_frame(2u, eth, eth_len) == 0) ? 1 : 0;
    }
    if (!net_is_cell_v4_ready()) return 0;
    for (uint32_t i = 0u; i < eth_len; i++) g_net_tx_buf[i] = eth[i];
    uint64_t l3 = silo_modem_rmnet_eth_to_l3(eth_len);
    if ((l3 >> 63) == 0ULL) return 0;
    uint32_t l3_len = (uint32_t)(l3 & 0xFFFFULL);
    if (l3_len < 20u || l3_len > 1504u) return 0;
    for (uint32_t i = 0u; i < l3_len; i++) g_pktproc_io_buf[i] = g_net_tx_buf[i];
    uint32_t fore = 0u, rear = 0u, eo = 0u;
    return (modem_pktproc_tx_raw(net_cell_data_ch(), 0u, 1u, g_pktproc_io_buf, l3_len, &fore, &rear, &eo) == 0u) ? 1 : 0;
}

static uint32_t net_l2_rx_frame(int use_cell, uint8_t * out_eth, uint32_t out_cap, uint32_t cell_wait_ms) {
    if (!out_eth || out_cap < 42u) return 0u;
    if (!use_cell) {
        return wifi_flow_poll_rx_eth(out_eth, out_cap);
    }
    if (!net_is_cell_v4_ready()) return 0u;
    uint32_t rch = 0u, rpl = 0u, rcl = 0u;
    uint32_t rst = modem_raw_rx_poll_ch(net_cell_data_ch(), cell_wait_ms ? cell_wait_ms : 10u,
                                        g_pktproc_io_buf, 1584u, &rch, &rpl, &rcl);
    if (rst == 1u) {
        uint32_t rq = 0u, rds = 0u, rf = 0u, rr = 0u;
        rst = modem_pktproc_rx_raw(0xFu, 10u, g_pktproc_io_buf, 1584u, &rq, &rch, &rpl, &rcl, &rds, &rf, &rr);
    }
    if (rst != 0u || rcl < 20u || rcl > 1504u) return 0u;
    for (uint32_t i = 0u; i < rcl; i++) g_net_rx_buf[i] = g_pktproc_io_buf[i];
    uint64_t l2 = silo_modem_rmnet_l3_to_eth(rcl);
    if ((l2 >> 63) == 0ULL) return 0u;
    uint32_t l2_len = (uint32_t)(l2 & 0xFFFFULL);
    if (l2_len < 34u || l2_len > out_cap) return 0u;
    for (uint32_t i = 0u; i < l2_len; i++) out_eth[i] = g_net_tx_buf[i];
    return l2_len;
}

static uint32_t net_src_ip_for(int use_cell) {
    return use_cell ? g_cell_ip_be : g_wifi_dhcp_ip;
}

static void net_macs_for(int use_cell, uint32_t dst_mhi, uint32_t dst_mlo,
                         uint32_t * smhi, uint32_t * smlo, uint32_t * dmhi, uint32_t * dmlo) {
    if (use_cell) {
        *smhi = 0x0200u; *smlo = 0x00540001u;
        *dmhi = 0x0200u; *dmlo = 0x00511001u;
    } else {
        *smhi = g_wifi_my_mac_hi; *smlo = g_wifi_my_mac_lo;
        *dmhi = dst_mhi;          *dmlo = dst_mlo;
    }
}

static int net_fetch_http_via(int use_cell, uint32_t host_tag) {
    uint32_t htag   = host_tag % 3u;
    uint32_t src_ip = net_src_ip_for(use_cell);
    uint32_t dns_ip = use_cell ? 0x01010101u : (g_wifi_dns_ip ? g_wifi_dns_ip : 0x01010101u);
    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
    net_macs_for(use_cell, g_wifi_gw_mac_hi, g_wifi_gw_mac_lo, &smhi, &smlo, &dmhi, &dmlo);
    if (!use_cell && (dmhi | dmlo) == 0u) return 0;

    g_net_host_tag    = htag;
    g_net_dns_txid    = (g_net_dns_txid + 1u) & 0xFFFFu;
    g_net_local_port  = 51100u + (g_net_dns_txid & 0xFFu);
    g_net_local_iss  += 0x10001u;
    g_net_resolved_ip = 0u;
    g_net_http_status = 0u;
    g_net_http_preview[0] = '\0';

    uint64_t dq = silo_wifinet_build_dns_query(smhi, smlo, dmhi, dmlo, src_ip, dns_ip, g_net_dns_txid, htag);
    if (dq < 50ULL || dq > 512ULL) return 0;
    if (!net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)dq)) return 0;
    g_net_tx_pkts++;

    static uint8_t rx_pkt[1536];
    uint32_t resolved = 0u;
    for (int w = 0; w < (use_cell ? 80 : 250); w++) {
        if (!use_cell) (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = net_l2_rx_frame(use_cell, rx_pkt, sizeof(rx_pkt), 40u);
        if (rlen >= 50u) {
            if (!use_cell && rx_pkt[12] == 0x08u && rx_pkt[13] == 0x06u) {
                wifi_maybe_reply_arp(rx_pkt, rlen);
                continue;
            }
            for (uint32_t i = 0u; i < rlen && i < 1536u; i++) g_net_rx_buf[i] = rx_pkt[i];
            uint64_t dr = silo_wifinet_parse_dns_reply(rlen, g_net_dns_txid);
            if ((dr >> 32) != 0ULL) {
                resolved = (uint32_t)(dr & 0xFFFFFFFFULL);
                g_net_rx_pkts++;
                break;
            }
        } else if (!use_cell) {
            (void)el2_delay_ms(5ULL);
        }
    }
    if (resolved == 0u) return 0;
    g_net_resolved_ip = resolved;

    uint64_t syn = silo_wifinet_build_tcp_syn(smhi, smlo, dmhi, dmlo, src_ip, resolved, g_net_local_port, 80u, g_net_local_iss);
    if (syn != 54ULL) return 0;
    if (!net_l2_tx_frame(use_cell, g_net_tx_buf, 54u)) return 0;
    g_net_tx_pkts++;

    uint32_t tcp_state = 1u;
    for (int w = 0; w < (use_cell ? 100 : 400); w++) {
        if (!use_cell) (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = net_l2_rx_frame(use_cell, rx_pkt, sizeof(rx_pkt), 40u);
        if (rlen >= 54u) {
            uint32_t stg = (rlen <= 1536u) ? rlen : 1536u;
            for (uint32_t i = 0u; i < stg; i++) g_net_rx_buf[i] = rx_pkt[i];
            uint64_t tr = silo_wifinet_handle_tcp_rx(
                stg, smhi, smlo, dmhi, dmlo, src_ip, resolved,
                g_net_local_port, g_net_local_iss + 1u, tcp_state | (htag << 8), htag);
            if (tr >> 63) {
                uint32_t next_st = (uint32_t)((tr >> 56) & 0xFULL);
                uint32_t hstat   = (uint32_t)((tr >> 44) & 0xFFFULL);
                uint32_t tx_len  = (uint32_t)((tr >> 32) & 0xFFFULL);
                g_net_rx_pkts++;
                if (hstat != 0u) g_net_http_status = hstat;
                if (tx_len >= 54u && tx_len <= 512u) {
                    (void)net_l2_tx_frame(use_cell, g_net_tx_buf, tx_len);
                    g_net_tx_pkts++;
                }
                if (next_st >= 4u) break;
                tcp_state = next_st;
            }
        } else if (!use_cell) {
            (void)el2_delay_ms(5ULL);
        }
    }
    return (g_net_http_status != 0u) ? 1 : 0;
}

static int net_fetch_http_auto(uint32_t host_tag) {
    if (net_is_wifi_ready()) {
        if (net_fetch_http_via(0, host_tag)) return 1;
    }
    if (net_is_cell_v4_ready()) {
        if (net_fetch_http_via(1, host_tag)) return 1;
    }
    return 0;
}

static int beeper_tcp_connect_auto(
    int use_cell, uint32_t dst_ip, uint32_t dst_port, uint32_t dmhi_in, uint32_t dmlo_in,
    uint32_t * src_port_out, uint32_t * cseq_out, uint32_t * sseq_out)
{
    uint64_t cnt = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    uint32_t sport = 51200u + (g_beeper_tcp_ephemeral++ & 0x0FFFu);
    uint32_t cseq  = 0x51100001u ^ (uint32_t)cnt;
    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
    net_macs_for(use_cell, dmhi_in, dmlo_in, &smhi, &smlo, &dmhi, &dmlo);
    uint32_t src_ip = net_src_ip_for(use_cell);

    uint64_t slen = silo_wifinet_build_tcp_syn(smhi, smlo, dmhi, dmlo, src_ip, dst_ip, sport, dst_port, cseq);
    if (slen != 54ULL) return 0;
    if (!net_l2_tx_frame(use_cell, g_net_tx_buf, 54u)) return 0;

    uint8_t raw[256];
    for (int w = 0; w < (use_cell ? 100 : 500); w++) {
        if (!use_cell) (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = net_l2_rx_frame(use_cell, raw, sizeof(raw), 35u);
        if (rlen >= 42u) {
            if (!use_cell && raw[12] == 0x08u && raw[13] == 0x06u) {
                wifi_maybe_reply_arp(raw, rlen);
            } else if (rlen >= 54u) {
                for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = raw[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, dst_ip, dst_port, sport);
                if (seg >> 63) {
                    uint32_t flags = (uint32_t)((seg >> 52) & 0xFFu);
                    if ((flags & 0x12u) == 0x12u) {
                        uint32_t sseq = (uint32_t)(seg & 0xFFFFFFFFULL) + 1u;
                        cseq += 1u;
                        uint64_t alen = silo_wifinet_build_tcp_ack(
                            0u, smhi, smlo, dmhi, dmlo, src_ip, dst_ip, sport, dst_port, cseq, sseq);
                        if (alen == 54ULL) (void)net_l2_tx_frame(use_cell, g_net_tx_buf, 54u);
                        *src_port_out = sport; *cseq_out = cseq; *sseq_out = sseq;
                        return 1;
                    }
                    if (flags & 0x04u) return 0;
                }
            }
        } else if (!use_cell) {
            (void)el2_delay_ms(5ULL);
        }
    }
    return 0;
}

static uint32_t beeper_http_tcp_recv_all(int use_cell, uint32_t smhi, uint32_t smlo,
                                         uint32_t dmhi, uint32_t dmlo, uint32_t src_ip,
                                         uint32_t dst_ip, uint32_t dst_port, uint32_t sport,
                                         uint32_t cseq, uint32_t sseq) {
    uint32_t acc_len = 0u;
    int idle_after_data = 0;
    for (int w = 0; w < (use_cell ? 240 : 1200) && acc_len < BEEPER_HTTP_ACC_CAP; w++) {
        if (!use_cell) (void)wifi_flow_drain_tx_cmpl();
        uint32_t rlen = net_l2_rx_frame(use_cell, g_beeper_raw_eth, sizeof(g_beeper_raw_eth), 30u);
        if (rlen >= 42u) {
            if (!use_cell && g_beeper_raw_eth[12] == 0x08u && g_beeper_raw_eth[13] == 0x06u) {
                wifi_maybe_reply_arp(g_beeper_raw_eth, rlen);
            } else if (rlen >= 54u) {
                uint32_t stage = (rlen <= 512u) ? rlen : 64u;
                for (uint32_t i = 0u; i < stage; i++) g_net_rx_buf[i] = g_beeper_raw_eth[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, dst_ip, dst_port, sport);
                if (seg >> 63) {
                    uint32_t flags   = (uint32_t)((seg >> 52) & 0xFFu);
                    uint32_t pay_len = (uint32_t)((seg >> 40) & 0xFFFu);
                    uint32_t pay_off = (uint32_t)((seg >> 32) & 0xFFu);
                    uint32_t seg_seq = (uint32_t)(seg & 0xFFFFFFFFULL);
                    int in_order = (seg_seq == sseq);
                    if (in_order && pay_len > 0u && pay_off + pay_len <= rlen) {
                        uint32_t take = pay_len;
                        if (acc_len + take > BEEPER_HTTP_ACC_CAP) take = BEEPER_HTTP_ACC_CAP - acc_len;
                        for (uint32_t i = 0u; i < take; i++) g_beeper_http_acc[acc_len + i] = g_beeper_raw_eth[pay_off + i];
                        acc_len += take;
                        sseq += pay_len;
                        idle_after_data = 0;
                    }
                    int got_fin = (flags & 0x01u) != 0u;
                    if (in_order && got_fin) sseq += 1u;
                    if (pay_len > 0u || got_fin) {
                        uint64_t a = silo_wifinet_build_tcp_ack(
                            (in_order && got_fin) ? 1u : 0u, smhi, smlo, dmhi, dmlo,
                            src_ip, dst_ip, sport, dst_port, cseq, sseq);
                        if (a == 54ULL) (void)net_l2_tx_frame(use_cell, g_net_tx_buf, 54u);
                    }
                    if ((in_order && got_fin) || (flags & 0x04u)) break;
                }
            }
        } else {
            if (acc_len > 0u && ++idle_after_data >= (use_cell ? 30 : 140)) break;
            if (!use_cell) (void)el2_delay_ms(5ULL);
        }
    }
    return acc_len;
}

static uint32_t beeper_http_find_body_off(uint32_t acc_len) {
    for (uint32_t i = 0u; i + 4u <= acc_len; i++) {
        if (g_beeper_http_acc[i] == '\r' && g_beeper_http_acc[i + 1u] == '\n' &&
            g_beeper_http_acc[i + 2u] == '\r' && g_beeper_http_acc[i + 3u] == '\n') {
            return i + 4u;
        }
    }
    return 0u;
}

static int beeper_wifi_direct_sync(int * ui_need_redraw, int log_usb) {
    int use_cell = 0;
    if (!net_is_wifi_ready()) {
        if (net_is_cell_v4_ready()) {
            use_cell = 1;
        } else {
            if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR no_network\n");
            return -1;
        }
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
    if (use_cell && !net_is_public_ipv4(g_beeper_direct_ip)) {
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR cell_skip_lan_ip\n");
        return -6;
    }

    uint64_t t0 = 0ULL, frq = 24576000ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
    if (frq == 0ULL) frq = 24576000ULL;

    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
    if (!use_cell && !wifi_resolve_lan_mac(g_beeper_direct_ip, &dmhi, &dmlo)) {
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR arp_timeout\n");
        return -3;
    }
    net_macs_for(use_cell, dmhi, dmlo, &smhi, &smlo, &dmhi, &dmlo);
    uint32_t src_ip = net_src_ip_for(use_cell);

    uint32_t sport = 0u, cseq = 0u, sseq = 0u;
    if (!beeper_tcp_connect_auto(use_cell, g_beeper_direct_ip, g_beeper_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) {
        if (log_usb) {
            usb_push_str("BEEPER DIRECT SYNC: host="); usb_push_ipv4(g_beeper_direct_ip);
            usb_push_str(":"); usb_push_dec((uint64_t)g_beeper_direct_port);
            usb_push_str(use_cell ? " (CELL) ERR tcp_connect_timeout\n" : " ERR tcp_connect_timeout\n");
        }
        return -4;
    }

    uint8_t tok[96];
    uint32_t tok_len = secret_read_beeper_token(tok);
    for (uint32_t i = 0u; i < tok_len; i++) g_net_rx_buf[i] = tok[i];
    silo_zero_volatile(tok, sizeof(tok));

    uint64_t req_len = silo_beeper_http_build_get_chats(
        smhi, smlo, dmhi, dmlo, src_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq, tok_len);
    silo_zero_volatile(g_net_rx_buf, 96u);
    if (req_len < 54ULL || req_len > 512ULL) {
        (void)silo_beeper_http_zeroize_tx(0u, 512u);
        if (log_usb) usb_push_str("BEEPER DIRECT SYNC: ERR http_build_failed\n");
        return -5;
    }
    (void)net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)req_len);
    (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)req_len - 54u);
    cseq += (uint32_t)req_len - 54u;

    uint32_t acc_len = beeper_http_tcp_recv_all(
        use_cell, smhi, smlo, dmhi, dmlo, src_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq);

    uint32_t hdr_len = (acc_len < 1536u) ? acc_len : 1536u;
    for (uint32_t i = 0u; i < hdr_len; i++) g_net_rx_buf[i] = g_beeper_http_acc[i];
    uint32_t status = silo_beeper_http_parse_status(hdr_len);
    uint32_t scls   = silo_beeper_http_classify_status(status);
    uint32_t parsed = 0u;

    if (status == 200u && acc_len > 16u) {
        uint32_t body_off = beeper_http_find_body_off(acc_len);
        uint32_t win_base = body_off, cur = 0u, win_state = 0u, tot_unr = 0u;
        while (parsed < 6u && win_base < acc_len) {
            uint32_t win_len = acc_len - win_base;
            if (win_len > 1536u) win_len = 1536u;
            for (uint32_t i = 0u; i < win_len; i++) g_net_rx_buf[i] = g_beeper_http_acc[win_base + i];

            uint32_t min_d = (parsed == 0u) ? 0u : 2u;
            uint64_t r_id = silo_beeper_http_find_json_str_depth(win_len, 0u, cur, win_state, (min_d << 16) | 3u);
            if ((r_id >> 63) == 0ULL) {
                if (win_base + win_len >= acc_len) break;
                uint32_t step = (win_len > 1024u) ? 1024u : win_len;
                if (cur > step) step = cur;
                win_state = silo_beeper_http_scan_depth(win_len, cur, step, win_state);
                win_base += step;
                cur = 0u;
                continue;
            }
            uint32_t id_off = (uint32_t)((r_id >> 32) & 0xFFFFu);
            uint32_t id_len = (uint32_t)((r_id >> 48) & 0x7FFFu);
            uint32_t pos    = (uint32_t)(r_id & 0xFFFFFFFFULL);
            char id_buf[64];
            uint32_t id_cl = (id_len > 63u) ? 63u : id_len;
            for (uint32_t i = 0u; i < id_cl; i++) id_buf[i] = (char)g_net_rx_buf[id_off + i];
            id_buf[id_cl] = '\0';

            win_state = silo_beeper_http_scan_depth(win_len, cur, pos, win_state);
            if (pos > 256u && win_base + win_len < acc_len) {
                win_base += pos;
                cur = 0u;
                win_len = acc_len - win_base;
                if (win_len > 1536u) win_len = 1536u;
                for (uint32_t i = 0u; i < win_len; i++) g_net_rx_buf[i] = g_beeper_http_acc[win_base + i];
            } else {
                cur = pos;
            }

            uint64_t r_loc = silo_beeper_http_find_json_str_depth(win_len, 7u, cur, win_state, (3u << 16) | 3u);
            uint64_t r_net = silo_beeper_http_find_json_str_depth(win_len, 2u, cur, win_state, (3u << 16) | 3u);
            if ((r_net >> 63) == 0ULL) r_net = silo_beeper_http_find_json_str_depth(win_len, 3u, cur, win_state, (3u << 16) | 3u);
            uint64_t r_tit = silo_beeper_http_find_json_str_depth(win_len, 1u, cur, win_state, (3u << 16) | 3u);
            uint64_t r_act = silo_beeper_http_find_json_str_depth(win_len, 6u, cur, win_state, (3u << 16) | 3u);
            uint64_t r_unr = silo_beeper_http_find_json_uint_depth(win_len, 0u, cur, win_state, (3u << 16) | 3u);
            uint64_t r_txt = silo_beeper_http_find_json_str_depth(win_len, 4u, cur, win_state, (3u << 16) | 4u);
            if ((r_txt >> 63) == 0ULL) r_txt = silo_beeper_http_find_json_str_depth(win_len, 5u, cur, win_state, (3u << 16) | 4u);

            beeper_slot_t * s = &g_beeper_slots[parsed];
            s->present = 1u;
            s->network = (r_net >> 63)
                ? beeper_map_network_badge(&g_net_rx_buf[(r_net >> 32) & 0xFFFFu], (uint32_t)((r_net >> 48) & 0x7FFFu))
                : 7u;
            uint32_t ucnt = (r_unr >> 63) ? (uint32_t)((r_unr >> 32) & 0x7FFFFFFFu) : 0u;
            s->unread = (ucnt > 255u) ? 255u : (uint8_t)ucnt;
            tot_unr += s->unread;
            s->hour = 0u; s->minute = 0u; s->flags = 0u;
            if (r_act >> 63) {
                beeper_parse_iso_hhmm(&g_net_rx_buf[(r_act >> 32) & 0xFFFFu],
                                      (uint32_t)((r_act >> 48) & 0x7FFFu), &s->hour, &s->minute);
            }
            for (uint32_t i = 0u; i < 24u; i++) s->sender[i] = 0;
            for (uint32_t i = 0u; i < 80u; i++) s->preview[i] = 0;
            if (r_tit >> 63) {
                beeper_json_copy_ascii(&g_net_rx_buf[(r_tit >> 32) & 0xFFFFu],
                                       (uint32_t)((r_tit >> 48) & 0x7FFFu), s->sender, 23u);
            }
            if (r_txt >> 63) {
                beeper_json_copy_ascii(&g_net_rx_buf[(r_txt >> 32) & 0xFFFFu],
                                       (uint32_t)((r_txt >> 48) & 0x7FFFu), s->preview, 79u);
            }
            uint32_t loc_len = (r_loc >> 63) ? (uint32_t)((r_loc >> 48) & 0x7FFFu) : 0u;
            if (loc_len >= 1u && loc_len <= 48u) {
                uint32_t loff = (uint32_t)((r_loc >> 32) & 0xFFFFu);
                for (uint32_t i = 0u; i < loc_len; i++) g_beeper_chat_ids[parsed][i] = (char)g_net_rx_buf[loff + i];
                g_beeper_chat_ids[parsed][loc_len] = '\0';
                g_beeper_chat_id_len[parsed] = (uint8_t)loc_len;
            } else {
                for (uint32_t i = 0u; i < id_cl; i++) g_beeper_chat_ids[parsed][i] = id_buf[i];
                g_beeper_chat_ids[parsed][id_cl] = '\0';
                g_beeper_chat_id_len[parsed] = (uint8_t)id_cl;
            }

            uint32_t next_cur = cur;
            if ((r_loc >> 63) && (uint32_t)(r_loc & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_loc & 0xFFFFFFFFULL);
            if ((r_net >> 63) && (uint32_t)(r_net & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_net & 0xFFFFFFFFULL);
            if ((r_tit >> 63) && (uint32_t)(r_tit & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_tit & 0xFFFFFFFFULL);
            if ((r_act >> 63) && (uint32_t)(r_act & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_act & 0xFFFFFFFFULL);
            if ((r_unr >> 63) && (uint32_t)(r_unr & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_unr & 0xFFFFFFFFULL);
            if ((r_txt >> 63) && (uint32_t)(r_txt & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_txt & 0xFFFFFFFFULL);
            win_state = silo_beeper_http_scan_depth(win_len, cur, next_cur, win_state);
            cur = next_cur;
            parsed++;
            if (cur > 1024u && win_base + cur < acc_len) {
                win_base += cur;
                cur = 0u;
            }
        }
        for (uint32_t i = parsed; i < 6u; i++) {
            g_beeper_slots[i].present = 0u;
            g_beeper_chat_id_len[i] = 0u;
        }
        if (parsed > 0u && g_beeper_sel_slot >= parsed) g_beeper_sel_slot = 0u;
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
        usb_push_str(" CLS="); usb_push_dec((uint64_t)scls);
        usb_push_str(" CHATS="); usb_push_dec((uint64_t)parsed);
        usb_push_str(" bytes="); usb_push_dec((uint64_t)acc_len);
        usb_push_str(" rtt="); usb_push_dec(rtt_ms);
        usb_push_str("ms\n");
        if (scls == 2u) {
            usb_push_str("BEEPER 401: RE-AUTH TOKEN\n");
        }
    }
    int rc = (scls == 1u) ? (int)parsed : -(int)(status ? status : 999u);
    g_beeper_sync_status = silo_beeper_sync_status_from_rc((uint32_t)rc);
    if (ui_need_redraw) *ui_need_redraw = 1;
    return rc;
}

static int beeper_wifi_fetch_messages(uint32_t chat_slot, int log_usb) {
    if (chat_slot >= 6u || g_beeper_chat_id_len[chat_slot] == 0u) return -2;
    if (g_beeper_direct_ip == 0u || g_beeper_direct_port == 0u) return -2;
    int use_cell = 0;
    if (!net_is_wifi_ready()) {
        if (net_is_cell_v4_ready() && net_is_public_ipv4(g_beeper_direct_ip)) {
            use_cell = 1;
        } else {
            if (log_usb) usb_push_str("BEEPER MSGS: ERR no_network\n");
            return -1;
        }
    }

    uint64_t t0 = 0ULL, frq = 24576000ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
    if (frq == 0ULL) frq = 24576000ULL;

    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
    if (!use_cell && !wifi_resolve_lan_mac(g_beeper_direct_ip, &dmhi, &dmlo)) {
        if (log_usb) usb_push_str("BEEPER MSGS: ERR arp_timeout\n");
        return -3;
    }
    net_macs_for(use_cell, dmhi, dmlo, &smhi, &smlo, &dmhi, &dmlo);
    uint32_t src_ip = net_src_ip_for(use_cell);

    uint32_t sport = 0u, cseq = 0u, sseq = 0u;
    if (!beeper_tcp_connect_auto(use_cell, g_beeper_direct_ip, g_beeper_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) {
        if (log_usb) usb_push_str("BEEPER MSGS: ERR tcp_connect_timeout\n");
        return -4;
    }

    uint8_t tok[96], enc_cid[48];
    uint32_t tok_len = secret_read_beeper_token(tok);
    uint32_t cid_len = beeper_url_encode_chat_id((const uint8_t *)g_beeper_chat_ids[chat_slot],
                                                 (uint32_t)g_beeper_chat_id_len[chat_slot], enc_cid, 48u);
    for (uint32_t i = 0u; i < tok_len; i++) g_net_rx_buf[i] = tok[i];
    silo_zero_volatile(tok, sizeof(tok));
    for (uint32_t i = 0u; i < cid_len; i++) g_net_rx_buf[96u + i] = enc_cid[i];

    uint64_t req_len = silo_beeper_http_build_get_messages(
        smhi, smlo, dmhi, dmlo, src_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq,
        tok_len, cid_len);
    silo_zero_volatile(g_net_rx_buf, 160u);
    if (req_len < 54ULL || req_len > 512ULL) {
        (void)silo_beeper_http_zeroize_tx(0u, 512u);
        if (log_usb) usb_push_str("BEEPER MSGS: ERR http_build_failed\n");
        return -5;
    }
    (void)net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)req_len);
    (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)req_len - 54u);
    cseq += (uint32_t)req_len - 54u;

    uint32_t acc_len = beeper_http_tcp_recv_all(
        use_cell, smhi, smlo, dmhi, dmlo, src_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq);

    uint32_t hdr_len = (acc_len < 1536u) ? acc_len : 1536u;
    for (uint32_t i = 0u; i < hdr_len; i++) g_net_rx_buf[i] = g_beeper_http_acc[i];
    uint32_t status = silo_beeper_http_parse_status(hdr_len);
    uint32_t scls   = silo_beeper_http_classify_status(status);
    uint32_t kept = 0u;
    uint32_t seen = 0u;

    if (status == 200u && acc_len > 16u) {
        uint32_t body_off = beeper_http_find_body_off(acc_len);
        uint32_t win_base = body_off, cur = 0u, win_state = 0u;
        char ts_first[24], ts_cur[24];
        for (uint32_t i = 0u; i < 24u; i++) { ts_first[i] = 0; ts_cur[i] = 0; }
        int is_desc = 1; /* Beeper Client API default is newest-first */
        uint8_t chat_net = g_beeper_slots[chat_slot].network;
        while (seen < 24u && win_base < acc_len) {
            if (seen == 6u && is_desc) break;
            uint32_t win_len = acc_len - win_base;
            if (win_len > 1536u) win_len = 1536u;
            for (uint32_t i = 0u; i < win_len; i++) g_net_rx_buf[i] = g_beeper_http_acc[win_base + i];

            uint32_t min_d = (seen == 0u) ? 0u : 2u;
            uint64_t r_id = silo_beeper_http_find_json_str_depth(win_len, 0u, cur, win_state, (min_d << 16) | 3u);
            if ((r_id >> 63) == 0ULL) {
                if (win_base + win_len >= acc_len) break;
                uint32_t step = (win_len > 1024u) ? 1024u : win_len;
                if (cur > step) step = cur;
                win_state = silo_beeper_http_scan_depth(win_len, cur, step, win_state);
                win_base += step;
                cur = 0u;
                continue;
            }
            uint32_t pos = (uint32_t)(r_id & 0xFFFFFFFFULL);
            win_state = silo_beeper_http_scan_depth(win_len, cur, pos, win_state);
            if (pos > 256u && win_base + win_len < acc_len) {
                win_base += pos;
                cur = 0u;
                win_len = acc_len - win_base;
                if (win_len > 1536u) win_len = 1536u;
                for (uint32_t i = 0u; i < win_len; i++) g_net_rx_buf[i] = g_beeper_http_acc[win_base + i];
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
                for (uint32_t i = 0u; i < 24u; i++) ts_cur[i] = (i < tlen) ? (char)g_net_rx_buf[toff + i] : 0;
                if (seen == 0u) {
                    for (uint32_t i = 0u; i < 24u; i++) ts_first[i] = ts_cur[i];
                } else if (seen == 1u) {
                    int cmp = 0;
                    for (uint32_t i = 0u; i < 23u; i++) {
                        if (ts_first[i] != ts_cur[i]) {
                            cmp = ((uint8_t)ts_first[i] > (uint8_t)ts_cur[i]) ? 1 : -1;
                            break;
                        }
                    }
                    if (cmp < 0) is_desc = 0;
                }
            }

            uint32_t dst_idx = kept;
            if (kept < 6u) {
                kept++;
            } else {
                for (uint32_t i = 0u; i < 5u; i++) g_beeper_msgs[i] = g_beeper_msgs[i + 1u];
                dst_idx = 5u;
            }
            beeper_msg_t * m = &g_beeper_msgs[dst_idx];
            m->present   = 1u;
            m->is_sender = (r_iss >> 63) ? (uint8_t)(((r_iss >> 32) & 0x7FFFFFFFu) ? 1u : 0u) : 0u;
            m->network   = chat_net;
            m->hour = 0u; m->minute = 0u; m->flags = 0u;
            if (r_ts >> 63) {
                beeper_parse_iso_hhmm(&g_net_rx_buf[(r_ts >> 32) & 0xFFFFu],
                                      (uint32_t)((r_ts >> 48) & 0x7FFFu), &m->hour, &m->minute);
            }
            for (uint32_t i = 0u; i < 24u; i++) m->sender[i] = 0;
            for (uint32_t i = 0u; i < 96u; i++) m->text[i] = 0;
            if (r_snd >> 63) {
                beeper_json_copy_ascii(&g_net_rx_buf[(r_snd >> 32) & 0xFFFFu],
                                       (uint32_t)((r_snd >> 48) & 0x7FFFu), m->sender, 23u);
            }
            if (r_txt >> 63) {
                beeper_json_copy_ascii(&g_net_rx_buf[(r_txt >> 32) & 0xFFFFu],
                                       (uint32_t)((r_txt >> 48) & 0x7FFFu), m->text, 95u);
            }

            uint32_t next_cur = cur;
            if ((r_snd >> 63) && (uint32_t)(r_snd & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_snd & 0xFFFFFFFFULL);
            if ((r_ts >> 63) && (uint32_t)(r_ts & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_ts & 0xFFFFFFFFULL);
            if ((r_txt >> 63) && (uint32_t)(r_txt & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_txt & 0xFFFFFFFFULL);
            if ((r_iss >> 63) && (uint32_t)(r_iss & 0xFFFFFFFFULL) > next_cur) next_cur = (uint32_t)(r_iss & 0xFFFFFFFFULL);
            win_state = silo_beeper_http_scan_depth(win_len, cur, next_cur, win_state);
            cur = next_cur;
            seen++;
            if (cur > 1024u && win_base + cur < acc_len) {
                win_base += cur;
                cur = 0u;
            }
        }
        if (is_desc && kept > 1u) {
            for (uint32_t i = 0u; i < kept / 2u; i++) {
                beeper_msg_t tmp = g_beeper_msgs[i];
                g_beeper_msgs[i] = g_beeper_msgs[kept - 1u - i];
                g_beeper_msgs[kept - 1u - i] = tmp;
            }
        }
        for (uint32_t i = kept; i < 6u; i++) g_beeper_msgs[i].present = 0u;
    }

    uint64_t t1 = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t1));
    uint64_t rtt_ms = ((t1 - t0) * 1000ULL) / frq;
    if (log_usb) {
        usb_push_str("BEEPER MSGS: chat_len="); usb_push_dec((uint64_t)g_beeper_chat_id_len[chat_slot]);
        usb_push_str("B STATUS="); usb_push_dec((uint64_t)status);
        usb_push_str(" CLS="); usb_push_dec((uint64_t)scls);
        usb_push_str(" MSGS="); usb_push_dec((uint64_t)kept);
        usb_push_str(" bytes="); usb_push_dec((uint64_t)acc_len);
        usb_push_str(" rtt="); usb_push_dec(rtt_ms);
        usb_push_str("ms\n");
        if (scls == 2u) {
            usb_push_str("BEEPER 401: RE-AUTH TOKEN\n");
        }
    }
    return (scls == 1u) ? (int)kept : -(int)(status ? status : 999u);
}

static void beeper_wifi_direct_send_msg(uint32_t slot, const char * text, uint32_t len) {
    if (slot >= 6u || g_beeper_chat_id_len[slot] == 0u || len == 0u) return;
    if (g_beeper_direct_ip == 0u || g_beeper_direct_port == 0u) return;
    int use_cell = 0;
    if (!net_is_wifi_ready()) {
        if (net_is_cell_v4_ready() && net_is_public_ipv4(g_beeper_direct_ip)) use_cell = 1;
        else return;
    }

    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
    if (!use_cell && !wifi_resolve_lan_mac(g_beeper_direct_ip, &dmhi, &dmlo)) return;
    net_macs_for(use_cell, dmhi, dmlo, &smhi, &smlo, &dmhi, &dmlo);
    uint32_t src_ip = net_src_ip_for(use_cell);
    uint32_t sport = 0u, cseq = 0u, sseq = 0u;
    if (!beeper_tcp_connect_auto(use_cell, g_beeper_direct_ip, g_beeper_direct_port, dmhi, dmlo, &sport, &cseq, &sseq)) return;

    uint8_t tok[96], enc_cid[48];
    uint32_t tok_len = secret_read_beeper_token(tok);
    uint32_t cid_len = beeper_url_encode_chat_id((const uint8_t *)g_beeper_chat_ids[slot],
                                                 (uint32_t)g_beeper_chat_id_len[slot], enc_cid, 48u);
    uint32_t mlen = (len > 48u) ? 48u : len;
    for (uint32_t i = 0u; i < tok_len; i++) g_net_rx_buf[i] = tok[i];
    silo_zero_volatile(tok, sizeof(tok));
    for (uint32_t i = 0u; i < cid_len; i++) g_net_rx_buf[96u + i] = enc_cid[i];
    for (uint32_t i = 0u; i < mlen; i++)    g_net_rx_buf[160u + i] = (uint8_t)text[i];

    uint64_t flen = silo_beeper_http_build_post_msg(
        smhi, smlo, dmhi, dmlo, src_ip, g_beeper_direct_ip, g_beeper_direct_port, sport, cseq, sseq,
        tok_len, cid_len, mlen);
    silo_zero_volatile(g_net_rx_buf, 224u);
    if (flen >= 54ULL && flen <= 512ULL) {
        (void)net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)flen);
        (void)silo_beeper_http_zeroize_tx(54u, (uint32_t)flen - 54u);
        cseq += (uint32_t)flen - 54u;
        uint8_t raw[512];
        for (int w = 0; w < (use_cell ? 100 : 300); w++) {
            if (!use_cell) (void)wifi_flow_drain_tx_cmpl();
            uint32_t rlen = net_l2_rx_frame(use_cell, raw, sizeof(raw), 30u);
            if (rlen >= 54u) {
                for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = raw[i];
                uint64_t seg = silo_wifinet_parse_tcp_seg(rlen, g_beeper_direct_ip, g_beeper_direct_port, sport);
                if (seg >> 63) {
                    uint32_t flags   = (uint32_t)((seg >> 52) & 0xFFu);
                    uint32_t pay_len = (uint32_t)((seg >> 40) & 0xFFFu);
                    if (pay_len > 0u || (flags & 0x05u)) {
                        sseq += pay_len + ((flags & 1u) ? 1u : 0u);
                        uint64_t f = silo_wifinet_build_tcp_ack(
                            1u, smhi, smlo, dmhi, dmlo, src_ip, g_beeper_direct_ip, sport, g_beeper_direct_port, cseq, sseq);
                        if (f == 54ULL) (void)net_l2_tx_frame(use_cell, g_net_tx_buf, 54u);
                        break;
                    }
                }
            }
            if (!use_cell) (void)el2_delay_ms(5ULL);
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
    g_audio_mask = (uint32_t)(aud >> 32);
    uint64_t sd  = (g_audio_mask != 3u) ? silo_audio_probe_stereo_diag() : 0ULL;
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

static uint64_t g_trusty_api_ver   = 0xFFFFFFFFULL;
static char     g_trusty_ver_str[65];
static uint64_t g_gsa_safe_word    = 0ULL;
static uint64_t g_gsa_chipid_word  = 0ULL;
static uint64_t g_gsa_chipid_hi    = 0ULL;
static uint64_t g_gsa_sjtag_word   = 0ULL;
static uint64_t g_ese_resync_word  = 0ULL;
static uint64_t g_ese_trng_word    = 0ULL;
static uint64_t g_ese_cplc_word    = 0ULL;
static uint64_t g_ese_raw8_word    = 0ULL;
static uint64_t g_ese_entropy_mix  = 0ULL;
static uint64_t g_aoc_gsa_load_res = 0ULL;
static uint64_t g_cam_awb_word     = 0x0000010001000100ULL;
static uint32_t g_cam_ae_exp       = 256u;
static uint64_t g_cam_snap_meta    = 0ULL;
static uint32_t g_fp_last_ipc      = 0xFFu;
static uint32_t g_fp_ipc_edges     = 0u;
static uint32_t g_fp_pad_down      = 0u;

static void hw_probe_sec_and_fp_live(int log_usb) {
    /* 1. Trusty TEE SMC read-only version probe (guarded against EL3 trap) */
    g_trusty_api_ver = 0xFFFFFFFFULL;
    g_trusty_ver_str[0] = '\0';
    if (!g_hw.is_qemu_virt) {
        struct el2_guard_ctx tctx;
        g_guard_subsys = 5u; /* SECURITY */
        g_guard_op     = 1u; /* TRUSTY_API_VERSION */
        if (el2_guard_enter(&tctx) == 0) {
            uint64_t ver = el2_smc4(0xBC00000BULL, 5ULL, 0ULL, 0ULL);
            el2_guard_leave(&tctx);
            if ((uint32_t)ver <= 16u) {
                g_trusty_api_ver = (uint64_t)(uint32_t)ver;
                uint32_t len = 0u;
                for (uint32_t i = 0u; i < 64u; i++) {
                    g_guard_op = 2u; /* TRUSTY_GET_VERSION_STR */
                    if (el2_guard_enter(&tctx) == 0) {
                        uint64_t ch = el2_smc4(0xBC00000AULL, (uint64_t)i, 0ULL, 0ULL);
                        el2_guard_leave(&tctx);
                        uint8_t c = (uint8_t)(ch & 0xFFULL);
                        if ((int32_t)(uint32_t)ch < 0 || c == 0u) break;
                        g_trusty_ver_str[len++] = (c >= 32u && c <= 126u) ? (char)c : '?';
                    } else {
                        break;
                    }
                }
                g_trusty_ver_str[len] = '\0';
            }
        } else {
            silo_fault_record((uint32_t)tctx.vec_kind, 5u, 1u,
                              tctx.esr, tctx.elr, tctx.far, tctx.fault_lr, tctx.fault_sp, 0ULL);
        }
    }

    /* 2. GSA + Titan M2 (GSC, gpa6-1) mailbox read-only probes (guarded) */
    g_gsa_safe_word = 0ULL;
    g_gsa_chipid_word = 0ULL;
    g_gsa_chipid_hi = 0ULL;
    g_gsa_sjtag_word = 0ULL;
    {
        struct el2_guard_ctx gctx;
        g_guard_subsys = 5u;
        g_guard_op     = 3u; /* GSA_PROBE_SAFE */
        if (el2_guard_enter(&gctx) == 0) {
            g_gsa_safe_word = silo_gsa_probe_safe();
            el2_guard_leave(&gctx);
        } else {
            silo_fault_record((uint32_t)gctx.vec_kind, 5u, 3u,
                              gctx.esr, gctx.elr, gctx.far, gctx.fault_lr, gctx.fault_sp, 0x16490000ULL);
        }
        g_guard_op = 4u; /* GSA_GET_CHIP_ID */
        if (el2_guard_enter(&gctx) == 0) {
            g_gsa_chipid_word = silo_gsa_cmd0(3ULL);
            if (((g_gsa_chipid_word >> 40) & 0xFFULL) >= 2ULL) {
                g_gsa_chipid_hi = silo_gsa_sr_read(4ULL);
            }
            el2_guard_leave(&gctx);
        } else {
            silo_fault_record((uint32_t)gctx.vec_kind, 5u, 4u,
                              gctx.esr, gctx.elr, gctx.far, gctx.fault_lr, gctx.fault_sp, 0x16490000ULL);
        }
        g_guard_op = 5u; /* GSA_SJTAG_GET_STATUS */
        if (el2_guard_enter(&gctx) == 0) {
            g_gsa_sjtag_word = silo_gsa_cmd0(100ULL);
            el2_guard_leave(&gctx);
        } else {
            silo_fault_record((uint32_t)gctx.vec_kind, 5u, 5u,
                              gctx.esr, gctx.elr, gctx.far, gctx.fault_lr, gctx.fault_sp, 0x16490000ULL);
        }
    }

    /* 3. ST54L eSE non-destructive ISO 7816-4 T=1' probe over spi_15 (never toggles enable/reset!) */
    g_ese_word = silo_ese_probe_safe();
    g_ese_resync_word = 0ULL;
    g_ese_trng_word = 0ULL;
    g_ese_cplc_word = 0ULL;
    g_ese_raw8_word = 0ULL;
    {
        struct el2_guard_ctx ectx;
        g_guard_subsys = 5u;
        g_guard_op     = 6u; /* ESE_T1_RESYNC */
        if (el2_guard_enter(&ectx) == 0) {
            g_ese_resync_word = silo_ese_t1_resync();
            if (g_ese_resync_word >> 63) {
                g_guard_op = 7u; /* ESE_T1_GET_CHALLENGE */
                g_ese_trng_word = silo_ese_t1_get_challenge();
                if ((g_ese_trng_word >> 48) != 0x9000ULL) {
                    g_guard_op = 9u; /* ESE_T1_SESSION_PROBE */
                    uint64_t sp = silo_ese_t1_session_probe();
                    if ((sp >> 48) == 0x9000ULL) g_ese_trng_word = sp;
                }
                if ((g_ese_trng_word >> 48) == 0x9000ULL) {
                    uint64_t salt = 0ULL;
                    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(salt));
                    g_ese_entropy_mix = silo_ese_mix_entropy(g_ese_trng_word & 0xFFFFFFFFFFFFULL, salt);
                }
                g_guard_op = 8u; /* ESE_T1_GET_CPLC */
                g_ese_cplc_word = silo_ese_t1_get_cplc_ns(1ULL);
            } else {
                g_ese_raw8_word = silo_ese_spi_poll_raw8();
            }
            el2_guard_leave(&ectx);
        } else {
            silo_fault_record((uint32_t)ectx.vec_kind, 5u, 6u,
                              ectx.esr, ectx.elr, ectx.far, ectx.fault_lr, ectx.fault_sp, 0x10CE0000ULL);
        }
    }

    /* 4. Ultrasonic Fingerprint (QFS4008, Trusty-owned 40 MHz SPI, always-on 1.85V rail) */
    g_fp_word = silo_fp_probe_safe();
    uint32_t ipc_now = (uint32_t)((g_fp_word >> 48) & 1ULL);
    if (g_fp_last_ipc != 0xFFu && ipc_now != g_fp_last_ipc) g_fp_ipc_edges++;
    g_fp_last_ipc = ipc_now;

    if (log_usb) {
        usb_push_str("TRUSTY     : ");
        if (g_trusty_api_ver != 0xFFFFFFFFULL) {
            usb_push_str("API_VER="); usb_push_dec(g_trusty_api_ver);
            usb_push_str(" str='"); usb_push_str(g_trusty_ver_str); usb_push_str("'\n");
        } else {
            usb_push_str("UNAVAILABLE (SMC returned err or QEMU)\n");
        }
        usb_push_str("GSA/GSC    : safe="); usb_push_hex64(g_gsa_safe_word);
        usb_push_str(" ctdl_irq="); usb_push_dec((g_gsa_safe_word >> 62) & 1ULL);
        usb_push_str(" chipid="); usb_push_hex64(g_gsa_chipid_word);
        if (g_gsa_chipid_hi) { usb_push_str(" hi="); usb_push_hex64(g_gsa_chipid_hi); }
        usb_push_str(" sjtag="); usb_push_hex64(g_gsa_sjtag_word); usb_push_str("\n");
        usb_push_str("ESE ST54L  : safe="); usb_push_hex64(g_ese_word);
        usb_push_str(" resync="); usb_push_hex64(g_ese_resync_word);
        if (g_ese_resync_word >> 63) {
            usb_push_str(" trng="); usb_push_hex64(g_ese_trng_word);
            usb_push_str(" cplc="); usb_push_hex64(g_ese_cplc_word);
            if (g_ese_entropy_mix != 0ULL) {
                usb_push_str(" mix="); usb_push_hex64(g_ese_entropy_mix);
            }
        } else {
            usb_push_str(" raw8="); usb_push_hex64(g_ese_raw8_word);
        }
        usb_push_str("\n");
        usb_push_str("FP QFS4008 : "); usb_push_hex64(g_fp_word);
        usb_push_str(" ipc="); usb_push_dec((uint64_t)ipc_now);
        usb_push_str(" edges="); usb_push_dec((uint64_t)g_fp_ipc_edges);
        usb_push_str(" pad="); usb_push_dec((uint64_t)g_fp_pad_down);
        usb_push_str(" (1.85V always-on, SPI owned by Trusty TEE)\n");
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

static uint32_t g_sfp_rx_pos          = 0u;
static uint32_t g_sfp_rx_need         = 0u;
static uint64_t g_trusty_descr_res    = 0ULL;
static uint64_t g_trusty_hwmgr_res    = 0ULL;
static uint64_t g_trusty_fp_sweep_res = 0ULL;
static uint32_t g_trusty_fp_probed    = 0u;

static uint64_t trusty_guarded_call(uint32_t op, uint32_t arg, uint32_t name_len) {
    if (g_hw.is_qemu_virt) return 0ULL;
    uint64_t shm_pa = (uint64_t)(uintptr_t)g_trusty_shm;
    uint32_t shm_sz = (uint32_t)SILO_TRUSTY_SHM_SIZE;
    uint64_t res = 0ULL;
    struct el2_guard_ctx tctx;
    g_guard_subsys = 5u;
    g_guard_op     = 20u + op;
    el2_dcache_civac_range(shm_pa, (uint64_t)shm_sz);
    if (el2_guard_enter(&tctx) == 0) {
        if (op == 1u)      res = silo_trusty_virtio_probe_descr(shm_pa, shm_sz);
        else if (op == 2u) res = silo_trusty_tipc_probe_port(shm_pa, shm_sz, 0u);
        else if (op == 3u) res = silo_trusty_tipc_probe_fp_candidates(shm_pa, shm_sz);
        else if (op == 4u) res = silo_trusty_tipc_probe_port(shm_pa, shm_sz, arg);
        else if (op == 5u) res = silo_trusty_tipc_probe_port_buf(shm_pa, shm_sz, 0x9200u, name_len);
        else if (op == 6u) res = silo_trusty_virtio_stop_reset(0u);
        el2_guard_leave(&tctx);
    } else {
        silo_fault_record((uint32_t)tctx.vec_kind, 5u, 20u + op,
                          tctx.esr, tctx.elr, tctx.far, tctx.fault_lr, tctx.fault_sp, shm_pa);
        res = 0xDEAD000000000000ULL | (uint32_t)tctx.esr;
    }
    el2_dcache_civac_range(shm_pa, (uint64_t)shm_sz);
    return res;
}

static void trusty_push_result_line(uint32_t cmd, uint64_t res, uint32_t port_id) {
    uint32_t api  = (uint32_t)((res >> 56) & 0x0FULL);
    uint32_t step = (uint32_t)((res >> 48) & 0xFFULL);
    uint32_t err  = (uint32_t)(res & 0xFFFFFFFFULL);
    int32_t  st   = (int32_t)le32_read(&g_trusty_shm[0x9000u]);
    uint32_t rem  = le32_read(&g_trusty_shm[0x9004u]);
    uint32_t msz  = le32_read(&g_trusty_shm[0x9008u]);
    uint32_t mcnt = le32_read(&g_trusty_shm[0x900Cu]);
    uint32_t ver  = (cmd == 2u) ? silo_trusty_port_is_verified(0u)
                  : (cmd == 4u) ? silo_trusty_port_is_verified(port_id) : 0u;
    uint32_t mask = (cmd == 3u) ? (uint32_t)((res >> 48) & 0xFFULL) : 0u;
    usb_push_str("TRUSTY_TIPC: cmd="); usb_push_dec((uint64_t)cmd);
    usb_push_str(" res="); usb_push_hex64(res);
    usb_push_str(" api="); usb_push_dec((uint64_t)api);
    usb_push_str(" step="); usb_push_hex64((uint64_t)step);
    usb_push_str(" err="); usb_push_hex64((uint64_t)err);
    usb_push_str(" status=");
    if (st < 0) { usb_ring_push('-'); usb_push_dec((uint64_t)(-st)); }
    else usb_push_dec((uint64_t)st);
    usb_push_str(" remote="); usb_push_dec((uint64_t)rem);
    usb_push_str(" maxSz="); usb_push_dec((uint64_t)msz);
    usb_push_str(" maxCnt="); usb_push_dec((uint64_t)mcnt);
    usb_push_str(" verified="); usb_push_dec((uint64_t)ver);
    usb_push_str(" mask="); usb_push_hex64((uint64_t)mask);
    if (cmd == 1u || cmd == 2u || cmd == 3u) {
        uint32_t fver  = le32_read(&g_trusty_shm[0xC100u]);
        uint32_t flid  = le32_read(&g_trusty_shm[0xC104u]);
        uint32_t fstep = le32_read(&g_trusty_shm[0xC108u]);
        uint32_t ferr  = le32_read(&g_trusty_shm[0xC10Cu]);
        uint64_t h_dsc = le64_read(&g_trusty_shm[0xC110u]);
        uint64_t h_vr0 = le64_read(&g_trusty_shm[0xC118u]);
        uint64_t h_vr1 = le64_read(&g_trusty_shm[0xC120u]);
        uint32_t dsz   = le32_read(&g_trusty_shm[0x9014u]);
        uint32_t vr0n  = (uint32_t)((res >> 32) & 0xFFULL);
        uint32_t vr1n  = (uint32_t)((res >> 24) & 0xFFULL);
        usb_push_str(" ffaVer="); usb_push_hex64((uint64_t)fver);
        usb_push_str(" lid="); usb_push_hex64((uint64_t)flid);
        usb_push_str(" fStep="); usb_push_hex64((uint64_t)fstep);
        usb_push_str(" fErr="); usb_push_hex64((uint64_t)ferr);
        usb_push_str(" dH="); usb_push_hex64(h_dsc);
        usb_push_str(" vr0H="); usb_push_hex64(h_vr0);
        usb_push_str(" vr1H="); usb_push_hex64(h_vr1);
        if (cmd == 1u) {
            usb_push_str(" dsz="); usb_push_dec((uint64_t)dsz);
            usb_push_str(" vr0N="); usb_push_dec((uint64_t)vr0n);
            usb_push_str(" vr1N="); usb_push_dec((uint64_t)vr1n);
        }
    }
    usb_push_str("\n");
}

static void trusty_tipc_run_quick_audit(int log_usb) {
    g_trusty_descr_res    = trusty_guarded_call(1u, 0u, 0u);
    if (log_usb) trusty_push_result_line(1u, g_trusty_descr_res, 0u);
    g_trusty_hwmgr_res    = trusty_guarded_call(2u, 0u, 0u);
    if (log_usb) trusty_push_result_line(2u, g_trusty_hwmgr_res, 0u);
    g_trusty_fp_sweep_res = trusty_guarded_call(3u, 0u, 0u);
    g_trusty_fp_probed    = 1u;
    if (log_usb) trusty_push_result_line(3u, g_trusty_fp_sweep_res, 0u);
}

static uint16_t smic_crc16_ccitt(const uint8_t * hdr6, const uint8_t * pay, uint32_t plen);
static void handle_sfp1_frame(uint32_t flen) {
    if (flen < 8u || flen > 72u) return;
    if (g_net_rx_buf[0] != 0x54u || g_net_rx_buf[1] != 0x46u || g_net_rx_buf[2] != 1u) return;
    uint32_t cmd  = (uint32_t)g_net_rx_buf[3];
    uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
    if (plen > 64u || 8u + plen != flen) return;
    uint16_t want_crc = (uint16_t)g_net_rx_buf[6] | ((uint16_t)g_net_rx_buf[7] << 8);
    if (smic_crc16_ccitt(g_net_rx_buf, &g_net_rx_buf[8], plen) != want_crc) return;
    uint32_t port_id = 0u;
    uint64_t res = 0ULL;
    if (cmd == 1u && plen == 0u) {
        res = trusty_guarded_call(1u, 0u, 0u);
        g_trusty_descr_res = res;
    } else if (cmd == 2u && plen == 0u) {
        res = trusty_guarded_call(2u, 0u, 0u);
        g_trusty_hwmgr_res = res;
    } else if (cmd == 3u && plen == 0u) {
        res = trusty_guarded_call(3u, 0u, 0u);
        g_trusty_fp_sweep_res = res;
        g_trusty_fp_probed = 1u;
    } else if (cmd == 4u && plen >= 1u) {
        port_id = (uint32_t)g_net_rx_buf[8];
        if (port_id > 7u) return;
        res = trusty_guarded_call(4u, port_id, 0u);
    } else if (cmd == 5u && plen >= 1u && plen <= 64u) {
        for (uint32_t i = 0u; i < plen; i++) g_trusty_shm[0x9200u + i] = g_net_rx_buf[8u + i];
        res = trusty_guarded_call(5u, 0u, plen);
    } else if (cmd == 6u && plen == 0u) {
        res = trusty_guarded_call(6u, 0u, 0u);
    } else {
        return;
    }
    trusty_push_result_line(cmd, res, port_id);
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
        usb_push_str(" status="); usb_push_hex64((aoc >> 32) & 0xFFULL);
        usb_push_str(" req="); usb_push_hex64((aoc >> 40) & 0xFFFFULL);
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
static uint32_t g_call_num_len         = 0u;
static char     g_call_num_ascii[16];
static uint64_t g_call_state_since_cnt = 0ULL;
static uint64_t g_call_last_rtp_tx     = 0ULL;
static uint64_t g_call_last_sec_cnt    = 0ULL;
static uint32_t g_call_last_err        = 0u; /* 0=ok,1=no_sip_host,2=arp_fail,3=timeout,4=reject,5=no_net */
static int16_t  g_call_rx_pcm[160];
static uint64_t g_cam_ops              = 0ULL;

static int sip_resolve_lan_mac_strict(uint32_t dst_ip, uint32_t * mhi_out, uint32_t * mlo_out) {
    if ((dst_ip & g_wifi_dhcp_mask) != (g_wifi_dhcp_ip & g_wifi_dhcp_mask)) {
        if ((g_wifi_gw_mac_hi | g_wifi_gw_mac_lo) == 0u) return 0;
        *mhi_out = g_wifi_gw_mac_hi; *mlo_out = g_wifi_gw_mac_lo;
        return 1;
    }
    uint8_t eth[128];
    for (int attempt = 0; attempt < 3; attempt++) {
        uint64_t alen = silo_wifinet_build_arp_req(g_wifi_my_mac_hi, g_wifi_my_mac_lo, g_wifi_dhcp_ip, dst_ip);
        if (alen == 42ULL) (void)wifi_flow_tx_eth_frame(2u, g_net_tx_buf, 42u);
        for (int w = 0; w < 80; w++) {
            (void)wifi_flow_drain_tx_cmpl();
            for (int q = 0; q < 64; q++) {
                uint32_t rlen = wifi_flow_poll_rx_eth(eth, sizeof(eth));
                if (rlen == 0u) break;
                if (rlen >= 42u && eth[12] == 0x08u && eth[13] == 0x06u) {
                    for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = eth[i];
                    uint64_t ar = silo_wifinet_parse_arp(rlen, dst_ip);
                    if (((ar >> 60) & 0xFu) == 2u) {
                        *mhi_out = (uint32_t)((ar >> 32) & 0xFFFFULL);
                        *mlo_out = (uint32_t)(ar & 0xFFFFFFFFULL);
                        return 1;
                    }
                    wifi_maybe_reply_arp(eth, rlen);
                }
            }
            (void)el2_delay_ms(5ULL);
        }
    }
    return 0;
}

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
    if (g_sip_server_ip == 0u) (void)sip_load_host_from_vault();
    uint32_t dst_ip = g_sip_server_ip;
    uint32_t dst_port = g_sip_server_port ? g_sip_server_port : 5060u;
    if (dst_ip == 0u) {
        g_call_state = 0u; g_call_flags = 0u; g_call_last_err = 1u;
        usb_push_str("SIP CALL ERR: no sip_host (set vault slot 5 A.B.C.D:5060)\n");
        return;
    }
    int use_wifi = net_is_wifi_ready();
    int use_cell = (!use_wifi && net_is_cell_v4_ready() && net_is_public_ipv4(dst_ip));
    if (!use_wifi && !use_cell) {
        g_call_state = 0u; g_call_flags = 0u; g_call_last_err = 5u;
        usb_push_str("SIP CALL ERR: need Wi-Fi or public SIP host over LTE\n");
        return;
    }
    uint32_t ldmhi = g_sip_server_mac_hi;
    uint32_t ldmlo = g_sip_server_mac_lo;
    if (!use_cell && (ldmhi | ldmlo) == 0u) {
        if (!sip_resolve_lan_mac_strict(dst_ip, &ldmhi, &ldmlo)) {
            g_call_state = 0u; g_call_flags = 0u; g_call_last_err = 2u;
            usb_push_str("SIP CALL ERR: arp_fail my="); usb_push_ipv4(g_wifi_dhcp_ip);
            usb_push_str(" dst="); usb_push_ipv4(dst_ip);
            usb_push_str(" rx="); usb_push_dec((uint64_t)g_net_rx_pkts);
            usb_push_str(" tx="); usb_push_dec((uint64_t)g_net_tx_pkts);
            usb_push_str(" rw="); usb_push_dec((uint64_t)wifi_read_d2h_widx(2u));
            usb_push_str(" rr="); usb_push_dec((uint64_t)g_wifi_d2h_rx_ridx);
            usb_push_str(" rp="); usb_push_dec((uint64_t)g_wifi_rxpost_widx);
            usb_push_str(" tw="); usb_push_dec((uint64_t)wifi_read_d2h_widx(1u));
            usb_push_str(" fw="); usb_push_dec((uint64_t)g_wifi_flow_widx[0]);
            usb_push_str("\n");
            wifi_dump_fw_cons_tail(160u);
            return;
        }
        g_sip_server_mac_hi = ldmhi;
        g_sip_server_mac_lo = ldmlo;
    }
    uint64_t cnt = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    g_call_state           = 1u; /* DIALING */
    g_call_route           = use_cell ? 2u : 0u; /* 0=WI-FI SIP/RTP, 2=CELL SIP/RTP */
    g_call_flags           = 0u;
    g_call_rtp_pkts        = 0u;
    g_call_vu_level        = 2u;
    g_call_elapsed_sec     = 0u;
    g_call_dtmf_tone       = 0u;
    g_call_last_err        = 0u;
    g_call_state_since_cnt = cnt;
    g_call_last_sec_cnt    = cnt;
    g_call_last_rtp_tx     = 0ULL;
    g_call_id++;
    for (uint32_t i = 0u; i < g_call_num_len; i++) g_net_rx_buf[i] = (uint8_t)g_call_num_ascii[i];
    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
    net_macs_for(use_cell, ldmhi, ldmlo, &smhi, &smlo, &dmhi, &dmlo);
    uint64_t ilen = silo_sip_build_invite_port(
        smhi, smlo, dmhi, dmlo, net_src_ip_for(use_cell), dst_ip, dst_port, g_call_id, 1u, g_call_num_len);
    if (ilen >= 100ULL && ilen <= 640ULL) {
        (void)net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)ilen);
    }
}

static void call_hangup_active(void) {
    if (g_call_state == 0u) return;
    if (g_sip_server_ip != 0u &&
        ((g_call_route == 0u && net_is_wifi_ready()) || (g_call_route == 2u && net_is_cell_v4_ready()))) {
        int use_cell = (g_call_route == 2u) ? 1 : 0;
        uint32_t dst_port = g_sip_server_port ? g_sip_server_port : 5060u;
        uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
        net_macs_for(use_cell, g_sip_server_mac_hi, g_sip_server_mac_lo, &smhi, &smlo, &dmhi, &dmlo);
        for (uint32_t i = 0u; i < g_call_num_len; i++) g_net_rx_buf[i] = (uint8_t)g_call_num_ascii[i];
        uint64_t blen = silo_sip_build_ack_or_bye_port(
            1u, smhi, smlo, dmhi, dmlo, net_src_ip_for(use_cell), g_sip_server_ip, dst_port, g_call_id, 2u, g_call_num_len);
        if (blen >= 80ULL && blen <= 640ULL) {
            (void)net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)blen);
        }
    }
    g_call_state       = 0u;
    g_call_flags       = 0u;
    g_prev_call_btn    = 0xFFu;
    g_call_last_rtp_tx = 0ULL;
}

static void wifi_poll_bg_udp_and_sip(int * ui_need_redraw) {
    uint64_t cnt = 0ULL, frq = 24576000ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
    if (frq == 0ULL) frq = 24576000ULL;

    /* 10s INVITE / RINGING timeout runs even if Wi-Fi drops */
    if ((g_call_state == 1u || g_call_state == 2u) &&
        g_call_state_since_cnt != 0ULL && (cnt - g_call_state_since_cnt) >= 10ULL * frq) {
        call_hangup_active();
        g_call_last_err = 3u;
        ui_haptic_click();
        usb_push_str("SIP CALL TIMEOUT (10s)\n");
        if (ui_need_redraw) *ui_need_redraw = 1;
        return;
    }
    if (g_call_state == 3u && g_call_last_sec_cnt != 0ULL && (cnt - g_call_last_sec_cnt) >= frq) {
        while ((cnt - g_call_last_sec_cnt) >= frq) {
            g_call_last_sec_cnt += frq;
            g_call_elapsed_sec++;
        }
        if (ui_need_redraw) *ui_need_redraw = 1;
    }

    int use_cell = 0;
    if (net_is_wifi_ready()) {
        use_cell = 0;
    } else if (g_call_state != 0u && g_call_route == 2u && net_is_cell_v4_ready()) {
        use_cell = 1;
    } else {
        return;
    }
    static uint8_t bg_eth[1536];
    if (!use_cell) (void)wifi_flow_drain_tx_cmpl();
    if (g_call_state == 3u && g_sip_server_ip != 0u && (g_call_route == 0u || g_call_route == 2u)) {
        if (cnt - g_call_last_rtp_tx >= frq / 50ULL) {
            g_call_last_rtp_tx = cnt;
            uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
            net_macs_for(use_cell, g_sip_server_mac_hi, g_sip_server_mac_lo, &smhi, &smlo, &dmhi, &dmlo);
            uint32_t tone = (g_call_flags & 1u) ? 3u : g_call_dtmf_tone;
            uint64_t rtp_len = silo_sip_build_rtp_pcmu(
                smhi, smlo, dmhi, dmlo, net_src_ip_for(use_cell), g_sip_server_ip, g_call_rtp_port,
                g_call_rtp_seq++, g_call_rtp_ts, 0x5110BEEFu, tone);
            g_call_rtp_ts += 160u;
            if (rtp_len == 214ULL) (void)net_l2_tx_frame(use_cell, g_net_tx_buf, 214u);
        }
    }
    for (int burst = 0; burst < 4; burst++) {
        uint32_t rlen = net_l2_rx_frame(use_cell, bg_eth, sizeof(bg_eth), 5u);
        if (rlen == 0u) break;
        if (rlen < 42u || rlen > 1536u) continue;

        /* 1. LAN ARP Auto-Responder so Mac hosts (Beeper proxy / SIP echo server) resolve Pixel IP cleanly! */
        if (!use_cell && bg_eth[12] == 0x08u && bg_eth[13] == 0x06u) {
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
            continue;
        }
        if (rlen < 50u) continue;

        /* 2. Auto-learn LAN SIP gateway IP/MAC only when unconfigured & idle; refresh MAC when src==g_sip_server_ip */
        if (!use_cell && bg_eth[12] == 0x08u && bg_eth[13] == 0x00u && bg_eth[23] == 17u) {
            uint32_t ihl = ((uint32_t)(bg_eth[14] & 0x0Fu)) * 4u;
            if (14u + ihl + 8u <= rlen) {
                uint32_t dport = ((uint32_t)bg_eth[14u + ihl + 2u] << 8) | (uint32_t)bg_eth[14u + ihl + 3u];
                uint32_t sip = ((uint32_t)bg_eth[26] << 24) | ((uint32_t)bg_eth[27] << 16)
                             | ((uint32_t)bg_eth[28] << 8)  | (uint32_t)bg_eth[29];
                if (dport == 5060u && ((g_call_state == 0u && g_sip_server_ip == 0u) || sip == g_sip_server_ip)) {
                    g_sip_server_ip     = sip;
                    g_sip_server_mac_hi = ((uint32_t)bg_eth[6] << 8) | (uint32_t)bg_eth[7];
                    g_sip_server_mac_lo = ((uint32_t)bg_eth[8] << 24) | ((uint32_t)bg_eth[9] << 16)
                                        | ((uint32_t)bg_eth[10] << 8) | (uint32_t)bg_eth[11];
                }
            }
        }

        if (beeper_try_rx_wifi_udp(bg_eth, rlen, ui_need_redraw)) continue;
        if (g_call_state != 0u && (g_call_route == 0u || g_call_route == 2u)) {
            for (uint32_t i = 0u; i < rlen; i++) g_net_rx_buf[i] = bg_eth[i];
            uint64_t sr = silo_sip_parse_response(rlen, g_call_id);
            if (sr >> 63) {
                uint32_t is_bye = (uint32_t)((sr >> 48) & 1u);
                uint32_t st     = (uint32_t)((sr >> 32) & 0xFFFFu);
                uint32_t rport  = (uint32_t)(sr & 0xFFFFu);
                if (is_bye) {
                    g_call_state = 0u; g_call_flags = 0u; g_call_last_rtp_tx = 0ULL;
                    ui_haptic_click();
                    usb_push_str("SIP REMOTE BYE\n");
                    if (ui_need_redraw) *ui_need_redraw = 1;
                } else if (st >= 400u) {
                    g_call_state = 0u; g_call_flags = 0u; g_call_last_err = 4u; g_call_last_rtp_tx = 0ULL;
                    ui_haptic_click();
                    usb_push_str("SIP CALL REJECT: status="); usb_push_dec((uint64_t)st); usb_push_str("\n");
                    if (ui_need_redraw) *ui_need_redraw = 1;
                } else if (st == 180u) {
                    g_call_state = 2u;
                    if (ui_need_redraw) *ui_need_redraw = 1;
                } else if (st == 200u && g_sip_server_ip != 0u) {
                    g_call_rtp_port = rport ? rport : 5062u;
                    if (g_call_state != 3u) {
                        g_call_state        = 3u;
                        g_call_last_sec_cnt = cnt;
                        g_call_last_rtp_tx  = 0ULL;
                        ui_haptic_click();
                        usb_push_str("SIP 200 OK: rtpPort="); usb_push_dec((uint64_t)g_call_rtp_port); usb_push_str("\n");
                    }
                    uint32_t dst_port = g_sip_server_port ? g_sip_server_port : 5060u;
                    uint32_t smhi = 0u, smlo = 0u, dmhi = 0u, dmlo = 0u;
                    net_macs_for(use_cell, g_sip_server_mac_hi, g_sip_server_mac_lo, &smhi, &smlo, &dmhi, &dmlo);
                    for (uint32_t i = 0u; i < g_call_num_len; i++) g_net_rx_buf[i] = (uint8_t)g_call_num_ascii[i];
                    uint64_t alen = silo_sip_build_ack_or_bye_port(
                        0u, smhi, smlo, dmhi, dmlo, net_src_ip_for(use_cell), g_sip_server_ip, dst_port, g_call_id, 1u, g_call_num_len);
                    if (alen >= 80ULL && alen <= 640ULL) {
                        (void)net_l2_tx_frame(use_cell, g_net_tx_buf, (uint32_t)alen);
                    }
                    if (ui_need_redraw) *ui_need_redraw = 1;
                }
                continue;
            }
            uint64_t rr = silo_sip_parse_rtp_pcmu(rlen, 5062u);
            if (rr >> 63) {
                uint32_t peak = (uint32_t)((rr >> 48) & 0x7FFFu);
                uint32_t poff = silo_sip_rtp_payload_offset(rlen);
                if (poff >= 54u && poff < rlen) {
                    uint32_t n = rlen - poff;
                    if (n > 160u) n = 160u;
                    for (uint32_t i = 0u; i < n; i++) {
                        g_call_rx_pcm[i] = (int16_t)silo_sip_ulaw_decode((uint32_t)bg_eth[poff + i]);
                    }
                }
                g_call_vu_level = (peak * 15u) / 32767u;
                g_call_rtp_pkts++;
                if (ui_need_redraw && (g_call_rtp_pkts == 1u || (g_call_rtp_pkts % 25u) == 0u)) *ui_need_redraw = 1;
            }
        }
    }
}

static uint32_t beeper_msg_copy(char * dst, uint32_t cap, uint32_t pos, const char * s) {
    if (!dst || cap == 0u) return 0u;
    while (*s && pos + 1u < cap) dst[pos++] = *s++;
    dst[pos] = '\0';
    return pos;
}

static uint32_t beeper_msg_u32(char * dst, uint32_t cap, uint32_t pos, uint32_t v) {
    if (!dst || cap == 0u) return 0u;
    char tmp[12];
    uint32_t n = 0u;
    if (v == 0u) {
        tmp[n++] = '0';
    } else {
        while (v > 0u && n < 12u) {
            tmp[n++] = (char)('0' + (v % 10u));
            v /= 10u;
        }
    }
    while (n > 0u && pos + 1u < cap) dst[pos++] = tmp[--n];
    dst[pos] = '\0';
    return pos;
}

static void beeper_build_sbp1_ping(uint8_t out[8], uint32_t seq) {
    out[0] = 0xBEu;
    out[1] = 0x50u;
    out[2] = 0x07u; /* MSG_PING */
    out[3] = 0x00u;
    out[4] = (uint8_t)(seq & 0xFFu);
    out[5] = 0x00u; /* payload_len = 0 */
    uint32_t crc = 0xFFFFu;
    for (uint32_t i = 0u; i < 6u; i++) {
        crc ^= ((uint32_t)out[i]) << 8;
        for (uint32_t b = 0u; b < 8u; b++) {
            crc = (crc & 0x8000u) ? (((crc << 1) ^ 0x1021u) & 0xFFFFu) : ((crc << 1) & 0xFFFFu);
        }
    }
    out[6] = (uint8_t)(crc & 0xFFu);
    out[7] = (uint8_t)((crc >> 8) & 0xFFu);
}

/* Unified Wi-Fi Beeper sync: try Mac UDP/5110 proxy ping-sync first (supports OAuth 2.0 PKCE),
 * then fall back to direct HTTP :23373. Correctly treats negative return codes as errors. */
static int beeper_wifi_sync_any(int * ui_need_redraw, char * out_msg, uint32_t out_cap) {
    if (out_msg && out_cap > 0u) out_msg[0] = '\0';
    int wifi_ok = net_is_wifi_ready();
    int cell_ok = net_is_cell_v4_ready();
    if (!wifi_ok && !cell_ok) {
        g_beeper_sync_status = silo_beeper_sync_status_from_rc((uint32_t)(-1));
        (void)beeper_msg_copy(out_msg, out_cap, 0u, "NO WI-FI OR CELLULAR DATA");
        return -1;
    }
    if (g_beeper_proxy_ip == 0u && g_beeper_direct_ip == 0u) {
        uint8_t host_buf[64];
        uint32_t hlen = secret_read_slot_plain(1u, host_buf, 48u);
        if (hlen > 0u) {
            uint32_t nip = 0u, nport = 0u;
            if (parse_ipv4_port_ascii(host_buf, hlen, &nip, &nport)) {
                g_beeper_direct_ip   = nip;
                g_beeper_direct_port = nport;
                g_beeper_proxy_ip    = nip;
            }
            silo_zero_volatile(host_buf, sizeof(host_buf));
        }
    }
    uint32_t target_ip = g_beeper_proxy_ip ? g_beeper_proxy_ip : g_beeper_direct_ip;
    if (target_ip == 0u) {
        g_beeper_sync_status = silo_beeper_sync_status_from_rc((uint32_t)(-2));
        (void)beeper_msg_copy(out_msg, out_cap, 0u, "SET BEEPER HOST IP IN SETTINGS");
        return -2;
    }
    if (!wifi_ok && cell_ok) {
        if (!net_is_public_ipv4(target_ip)) {
            (void)beeper_msg_copy(out_msg, out_cap, 0u, "CELL UP (BEEPER HOST IS LAN IP)");
            return -6;
        }
        int rc = beeper_wifi_direct_sync(ui_need_redraw, 0);
        if (rc >= 0) {
            uint32_t p = beeper_msg_copy(out_msg, out_cap, 0u, "BEEPER CELL OK: ");
            p = beeper_msg_u32(out_msg, out_cap, p, (uint32_t)rc);
            (void)beeper_msg_copy(out_msg, out_cap, p, " CHATS");
            return rc;
        }
        (void)beeper_msg_copy(out_msg, out_cap, 0u, "BEEPER CELL FAIL");
        return rc;
    }

    /* Path A: Wi-Fi UDP/5110 SBP1 proxy ping -> push_sync(force_all=True) */
    uint32_t pmhi = 0u, pmlo = 0u;
    int arp_ok = wifi_resolve_lan_mac(target_ip, &pmhi, &pmlo);
    if (arp_ok) {
        g_beeper_proxy_ip     = target_ip;
        g_beeper_proxy_mac_hi = pmhi;
        g_beeper_proxy_mac_lo = pmlo;
        uint32_t rx_before = g_beeper_proxy_rx_cnt;
        uint32_t last_rx   = rx_before;
        uint32_t idle_ms   = 0u;
        uint8_t ping8[8];
        beeper_build_sbp1_ping(ping8, g_beeper_tx_seq++);
        beeper_wifi_send_sbp1(ping8, 8u);
        for (uint32_t w = 0u; w < 240u; w++) {
            wifi_poll_bg_udp_and_sip(ui_need_redraw);
            if (g_beeper_proxy_rx_cnt != last_rx) {
                last_rx = g_beeper_proxy_rx_cnt;
                idle_ms = 0u;
            } else if (last_rx > rx_before) {
                idle_ms += 5u;
                if (idle_ms >= 150u) break;
            } else if (w == 80u) {
                beeper_build_sbp1_ping(ping8, g_beeper_tx_seq++);
                beeper_wifi_send_sbp1(ping8, 8u);
            }
            (void)el2_delay_ms(5ULL);
        }
        if (g_beeper_proxy_rx_cnt > rx_before) {
            uint32_t cnt = 0u;
            for (uint32_t i = 0u; i < 6u; i++) {
                if (g_beeper_slots[i].present) cnt++;
            }
            g_beeper_sync_status = 1u;
            uint32_t p = beeper_msg_copy(out_msg, out_cap, 0u, "BEEPER SYNCED: ");
            p = beeper_msg_u32(out_msg, out_cap, p, cnt);
            (void)beeper_msg_copy(out_msg, out_cap, p, " CHATS (PROXY)");
            if (ui_need_redraw) *ui_need_redraw = 1;
            return (int)cnt;
        }
    }

    /* Path B: Direct HTTP :23373 fallback (requires valid Bearer token in Vault slot 0) */
    if (g_beeper_direct_ip != 0u && g_beeper_direct_port != 0u) {
        int rc = beeper_wifi_direct_sync(ui_need_redraw, 0);
        if (rc >= 0) {
            uint32_t p = beeper_msg_copy(out_msg, out_cap, 0u, "BEEPER DIRECT OK: ");
            p = beeper_msg_u32(out_msg, out_cap, p, (uint32_t)rc);
            (void)beeper_msg_copy(out_msg, out_cap, p, " CHATS");
            return rc;
        }
        if (rc == -401) {
            (void)beeper_msg_copy(out_msg, out_cap, 0u, "HTTP 401: RESTART BEEPER PROXY ON MAC");
        } else if (rc == -3) {
            (void)beeper_msg_copy(out_msg, out_cap, 0u, "ARP TIMEOUT (CHECK MAC IP)");
        } else if (rc == -4) {
            (void)beeper_msg_copy(out_msg, out_cap, 0u, "NO REPLY ON :5110 OR :23373");
        } else {
            uint32_t code = (uint32_t)(rc < 0 ? -rc : rc);
            uint32_t p = beeper_msg_copy(out_msg, out_cap, 0u, "BEEPER ERR CODE ");
            (void)beeper_msg_u32(out_msg, out_cap, p, code);
        }
        return rc;
    }

    if (!arp_ok) {
        (void)beeper_msg_copy(out_msg, out_cap, 0u, "ARP TIMEOUT (CHECK MAC IP)");
        return -3;
    }
    (void)beeper_msg_copy(out_msg, out_cap, 0u, "NO REPLY ON :5110 OR :23373");
    return -4;
}

/* ============================================================================
 * Wave 9: Live Camera Subsystem (pd_ispfe + CSIS + S5KGNK/IMX858 + RAW10 OLED)
 * ============================================================================ */
#define CAM_DMA_BASE  0x84600000ULL /* 4 MiB aligned, strictly disjoint from EL2/Wi-Fi/Modem/FB */
#define CAM_SNAP_BASE 0x84B00000ULL /* 3 MiB snapshot buffer [0x84B00000, 0x84E00000), strictly disjoint */

static uint32_t g_cam_live_on       = 0u;
static uint32_t g_cam_sensor_sel    = 1u; /* 1 = Front 42MP Sony IMX858 (LIVE 180 FPS FRAME_COUNT!), 0 = Rear S5KGNK */
static uint32_t g_cam_test_pat      = 0xB0u; /* 0xB0 = Golden 3T C-PHY AUTO 393M; low nibble 0=LIVE, 2=COLORBAR */
static uint32_t g_cam_rot_mode      = 0u;    /* 0 = 270 MIRROR (upright front selfie), 1 = 270, 2 = 90, 3 = 0 RAW */
static uint32_t g_cam_ev_step       = 2u;    /* 0..4 => EV -2..+2 */
static uint32_t g_cam_grid_on       = 0u;
static uint32_t g_cam_review_mode   = 0u;
static uint32_t g_cam_has_snap      = 0u;
static uint32_t g_cam_snap_is_1080p = 1u;
static uint32_t g_cam_snap_count    = 0u;
static uint32_t g_cam_pspan_ema     = 144u;
static uint32_t g_cam_fps_est       = 0u;
static uint32_t g_cam_fps_frames    = 0u;
static uint64_t g_cam_fps_t0        = 0ULL;
static uint32_t g_cam_last_real_dma = 0xFFu;
static uint32_t g_cam_csis_port  = 1u;
static uint32_t g_cam_pmic_id    = 0u;
static __attribute__((unused)) uint32_t g_cam_rear_id  = 0u;
static __attribute__((unused)) uint32_t g_cam_front_id = 0u;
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

/* Fast-path 1920x1080 (2400 B/row, 2,592,000 B) or 640x480 (800 B/row, 384,000 B) RAW10 @ 0x84600000 -> 1216x912 OLED direct blit.
 * Returns 1 if real pixel variance was detected and blitted (sets *out_ae_word), or 0 if DMA buffer is empty/constant. */
static int cam_blit_raw10_640x480_to_oled(uint64_t dma_phys, uint32_t src_w, uint32_t src_h,
                                          uint32_t bayer_order, uint32_t gain_shift,
                                          uint32_t * out_ae_word) {
    if (!g_hw.fb_base || g_hw.is_qemu_virt) return 0;
    const int is_1080p = (src_w == 1920u && src_h == 1080u);
    uint64_t frame_bytes = is_1080p ? 2592000ULL : 384000ULL;
    if (dma_phys == CAM_DMA_BASE) {
        el2_dcache_civac_range(dma_phys, frame_bytes);
    }
    const uint8_t  * raw = (const uint8_t  *)(uintptr_t)dma_phys;
    const uint32_t * w32 = (const uint32_t *)(uintptr_t)dma_phys;

    int has_data = is_1080p
        ? silo_cam_detect_nonzero_frame(w32[0], w32[80000], w32[160000], w32[240000],
                                        w32[320000], w32[400000], w32[480000], w32[560000])
        : silo_cam_detect_nonzero_frame(w32[0], w32[12000], w32[24000], w32[36000],
                                        w32[48000], w32[60000], w32[72000], w32[84000]);
    if (!has_data) {
        return 0;
    }

    uint32_t pspan = 112u;
    if (is_1080p) {
        uint32_t hist[64];
        for (uint32_t i = 0u; i < 64u; i++) hist[i] = 0u;
        uint32_t total = 0u;
        for (uint32_t by = 0u; by < 228u; by += 4u) {
            uint32_t sy = ((by * 1080u) / 228u) & ~1u;
            const uint8_t * row0 = raw + sy * 2400u;
            for (uint32_t gx = 0u; gx < 152u; gx += 4u) {
                uint32_t boff = (gx * 3u + 12u) * 5u;
                uint32_t w0 = (uint32_t)row0[boff] | ((uint32_t)row0[boff + 1u] << 8) |
                              ((uint32_t)row0[boff + 2u] << 16) | ((uint32_t)row0[boff + 3u] << 24);
                uint64_t u0 = silo_cam_raw10_unpack4(w0, (uint32_t)row0[boff + 4u]);
                uint32_t v0 = (uint32_t)(u0 & 0x3FFu);
                if (v0 != 0u) {
                    hist[v0 >> 4]++;
                    total++;
                }
            }
        }
        if (total > 0u) {
            uint32_t target = (total * 98u) / 100u;
            uint32_t acc = 0u;
            uint32_t p98 = 176u;
            for (uint32_t i = 0u; i < 64u; i++) {
                acc += hist[i];
                if (acc >= target) {
                    p98 = i * 16u + 16u;
                    break;
                }
            }
            pspan = (p98 > 64u) ? (p98 - 64u) : 64u;
            if (pspan < 64u)  pspan = 64u;
            if (pspan > 960u) pspan = 960u;
        }
    }

    uint32_t * fb_base = (uint32_t *)(uintptr_t)fb_target_base();
    uint32_t fb_stride_px = g_hw.fb_stride >> 2;
    uint64_t sum_luma = 0ULL;
    uint32_t samples  = 0u;

    if (is_1080p) {
        const uint32_t rot = g_cam_rot_mode & 3u;
        for (uint32_t by = 0u; by < 228u; by++) {
            uint32_t dy = 560u + by * 4u;
            uint32_t * fb_r0 = fb_base + (uint64_t)(dy + 0u) * fb_stride_px + 64u;
            uint32_t * fb_r1 = fb_base + (uint64_t)(dy + 1u) * fb_stride_px + 64u;
            uint32_t * fb_r2 = fb_base + (uint64_t)(dy + 2u) * fb_stride_px + 64u;
            uint32_t * fb_r3 = fb_base + (uint64_t)(dy + 3u) * fb_stride_px + 64u;

            for (uint32_t bx = 0u; bx < 304u; bx++) {
                uint32_t sy, sx;
                if (rot == 0u) {
                    /* 270 deg CW + horizontal selfie mirror: upright portrait front camera */
                    sy = (((303u - bx) * 1078u) / 303u) & ~1u;
                    sx = (((227u - by) * 1916u) / 227u) & ~1u;
                } else if (rot == 1u) {
                    /* 270 deg CW (upright non-mirrored) */
                    sy = ((bx * 1078u) / 303u) & ~1u;
                    sx = (((227u - by) * 1916u) / 227u) & ~1u;
                } else if (rot == 2u) {
                    /* 90 deg CW */
                    sy = (((303u - bx) * 1078u) / 303u) & ~1u;
                    sx = ((by * 1916u) / 227u) & ~1u;
                } else {
                    /* 0 deg RAW landscape */
                    sy = ((by * 1080u) / 228u) & ~1u;
                    sx = ((bx * 1916u) / 303u) & ~1u;
                }
                /* IMX858 MODE_4 fixed odd-row seam guard (y=621,623 clamp at 0x350) */
                if (sy == 620u || sy == 622u) sy = 618u;

                const uint8_t * row0 = raw + sy * 2400u;
                const uint8_t * row1 = raw + (sy + 1u) * 2400u;
                uint32_t boff = (sx >> 2) * 5u;
                uint32_t k    = (sx >> 1) & 1u;
                uint32_t w0 = (uint32_t)row0[boff] | ((uint32_t)row0[boff + 1u] << 8) |
                              ((uint32_t)row0[boff + 2u] << 16) | ((uint32_t)row0[boff + 3u] << 24);
                uint32_t w1 = (uint32_t)row1[boff] | ((uint32_t)row1[boff + 1u] << 8) |
                              ((uint32_t)row1[boff + 2u] << 16) | ((uint32_t)row1[boff + 3u] << 24);
                uint64_t u0 = silo_cam_raw10_unpack4(w0, (uint32_t)row0[boff + 4u]);
                uint64_t u1 = silo_cam_raw10_unpack4(w1, (uint32_t)row1[boff + 4u]);

                uint32_t p00 = (uint32_t)((u0 >> (k * 32u)) & 0x3FFu);
                uint32_t p01 = (uint32_t)((u0 >> (k * 32u + 16u)) & 0x3FFu);
                uint32_t p10 = (uint32_t)((u1 >> (k * 32u)) & 0x3FFu);
                uint32_t p11 = (uint32_t)((u1 >> (k * 32u + 16u)) & 0x3FFu);
                if (p10 >= 800u && p11 >= 800u && p00 < 400u && p01 < 400u) {
                    p10 = p01;
                    p11 = p00;
                }
                /* Sony IMX858 black pedestal=64, RGGB, daylight WB (R*2, G, B*1.5) */
                uint32_t q00 = (p00 > 64u) ? (p00 - 64u) : 0u;
                uint32_t q01 = (p01 > 64u) ? (p01 - 64u) : 0u;
                uint32_t q10 = (p10 > 64u) ? (p10 - 64u) : 0u;
                uint32_t q11 = (p11 > 64u) ? (p11 - 64u) : 0u;
                uint32_t r = (q00 * 2u * 255u) / pspan;
                uint32_t g = (((q01 + q10) >> 1) * 255u) / pspan;
                uint32_t b = (((q11 * 3u) >> 1) * 255u) / pspan;
                if (r > 255u) r = 255u;
                if (g > 255u) g = 255u;
                if (b > 255u) b = 255u;
                uint32_t argb = 0xFF000000u | (r << 16) | (g << 8) | b;

                if (((by | bx) & 7u) == 0u) {
                    sum_luma += (uint64_t)g;
                    samples++;
                }
                uint32_t xoff = bx * 4u;
                fb_r0[xoff + 0u] = argb; fb_r0[xoff + 1u] = argb; fb_r0[xoff + 2u] = argb; fb_r0[xoff + 3u] = argb;
                fb_r1[xoff + 0u] = argb; fb_r1[xoff + 1u] = argb; fb_r1[xoff + 2u] = argb; fb_r1[xoff + 3u] = argb;
                fb_r2[xoff + 0u] = argb; fb_r2[xoff + 1u] = argb; fb_r2[xoff + 2u] = argb; fb_r2[xoff + 3u] = argb;
                fb_r3[xoff + 0u] = argb; fb_r3[xoff + 1u] = argb; fb_r3[xoff + 2u] = argb; fb_r3[xoff + 3u] = argb;
            }
        }
        if (out_ae_word) *out_ae_word = silo_cam_compute_frame_luma(sum_luma, samples);
        return 1;
    }

    /* 640x480 RAW10 (800 B/row, Rear S5KGNK GBRG or Front D-PHY RGGB) inside 1260x1680 portrait viewfinder */
    (void)gain_shift;
    uint32_t hist[64];
    for (uint32_t i = 0u; i < 64u; i++) hist[i] = 0u;
    uint32_t total = 0u;
    for (uint32_t r = 0u; r < 20u; r++) {
        uint32_t sy = (r * 22u + 16u) & ~1u;
        const uint8_t * row = raw + sy * 800u;
        for (uint32_t c = 0u; c < 30u; c++) {
            uint32_t gx = c * 5u + 4u;
            uint8_t msb = row[gx * 5u];
            if (msb != 0u) { hist[msb >> 2]++; total++; }
        }
    }
    if (total > 0u) {
        uint32_t target = (total * 98u) / 100u;
        uint32_t acc = 0u, p98 = 176u;
        for (uint32_t i = 0u; i < 64u; i++) {
            acc += hist[i];
            if (acc >= target) { p98 = i * 16u + 16u; break; }
        }
        pspan = (p98 > 64u) ? (p98 - 64u) : 64u;
        if (pspan < 64u)  pspan = 64u;
        if (pspan > 960u) pspan = 960u;
        g_cam_pspan_ema = (g_cam_pspan_ema * 3u + pspan) >> 2;
        if (g_cam_pspan_ema < 64u)  g_cam_pspan_ema = 64u;
        if (g_cam_pspan_ema > 960u) g_cam_pspan_ema = 960u;
    }
    static const uint32_t ev_num640[5] = { 140u, 195u, 255u, 340u, 440u };
    uint32_t ev = (g_cam_ev_step <= 4u) ? g_cam_ev_step : 2u;
    uint32_t base_q14 = (ev_num640[ev] * 16384u) / g_cam_pspan_ema;
    uint32_t mul_r = base_q14 * 2u;
    uint32_t mul_g = base_q14 >> 1;
    uint32_t mul_b = (base_q14 * 3u) >> 1;

    const uint32_t rot = g_cam_rot_mode & 3u;
    if (rot == 3u) {
        const uint32_t bar_top = 368u, bar_bot = 368u;
        for (uint32_t y = 0u; y < bar_top; y++) {
            uint32_t * dst = fb_base + (uint64_t)(336u + y) * fb_stride_px + 42u;
            for (uint32_t x = 0u; x < 1260u; x++) dst[x] = 0xFF000000u;
        }
        uint32_t sx_boff[315]; uint8_t sx_k[315];
        for (uint32_t bx = 0u; bx < 315u; bx++) {
            uint32_t sx = ((bx * 636u) / 314u) & ~1u;
            sx_boff[bx] = (sx >> 2) * 5u; sx_k[bx] = (uint8_t)((sx >> 1) & 1u);
        }
        for (uint32_t by = 0u; by < 236u; by++) {
            uint32_t sy = ((by * 478u) / 235u) & ~1u;
            const uint8_t * row0 = raw + sy * 800u;
            const uint8_t * row1 = row0 + 800u;
            uint32_t dy = 336u + bar_top + by * 4u;
            uint32_t * fb_r0 = fb_base + (uint64_t)(dy + 0u) * fb_stride_px + 42u;
            uint32_t * fb_r1 = fb_base + (uint64_t)(dy + 1u) * fb_stride_px + 42u;
            uint32_t * fb_r2 = fb_base + (uint64_t)(dy + 2u) * fb_stride_px + 42u;
            uint32_t * fb_r3 = fb_base + (uint64_t)(dy + 3u) * fb_stride_px + 42u;
            for (uint32_t bx = 0u; bx < 315u; bx++) {
                uint32_t boff = sx_boff[bx], k = sx_k[bx];
                uint32_t b4 = row0[boff + 4u], c4 = row1[boff + 4u];
                uint32_t p00, p01, p10, p11;
                if (k == 0u) {
                    p00 = ((uint32_t)row0[boff + 0u] << 2) | (b4 & 3u);
                    p01 = ((uint32_t)row0[boff + 1u] << 2) | ((b4 >> 2) & 3u);
                    p10 = ((uint32_t)row1[boff + 0u] << 2) | (c4 & 3u);
                    p11 = ((uint32_t)row1[boff + 1u] << 2) | ((c4 >> 2) & 3u);
                } else {
                    p00 = ((uint32_t)row0[boff + 2u] << 2) | ((b4 >> 4) & 3u);
                    p01 = ((uint32_t)row0[boff + 3u] << 2) | ((b4 >> 6) & 3u);
                    p10 = ((uint32_t)row1[boff + 2u] << 2) | ((c4 >> 4) & 3u);
                    p11 = ((uint32_t)row1[boff + 3u] << 2) | ((c4 >> 6) & 3u);
                }
                uint32_t q00 = (p00 > 64u) ? (p00 - 64u) : 0u;
                uint32_t q01 = (p01 > 64u) ? (p01 - 64u) : 0u;
                uint32_t q10 = (p10 > 64u) ? (p10 - 64u) : 0u;
                uint32_t q11 = (p11 > 64u) ? (p11 - 64u) : 0u;
                uint32_t r = (bayer_order == 2u ? (q10 * mul_r) : (q00 * mul_r)) >> 14;
                uint32_t g = (bayer_order == 2u ? ((q00 + q11) * mul_g) : ((q01 + q10) * mul_g)) >> 14;
                uint32_t b = (bayer_order == 2u ? (q01 * mul_b) : (q11 * mul_b)) >> 14;
                if (r > 255u) r = 255u;
                if (g > 255u) g = 255u;
                if (b > 255u) b = 255u;
                uint32_t argb = 0xFF000000u | (r << 16) | (g << 8) | b;
                if (((by | bx) & 7u) == 0u) { sum_luma += (uint64_t)g; samples++; }
                uint32_t xoff = bx * 4u;
                fb_r0[xoff + 0u] = argb; fb_r0[xoff + 1u] = argb; fb_r0[xoff + 2u] = argb; fb_r0[xoff + 3u] = argb;
                fb_r1[xoff + 0u] = argb; fb_r1[xoff + 1u] = argb; fb_r1[xoff + 2u] = argb; fb_r1[xoff + 3u] = argb;
                fb_r2[xoff + 0u] = argb; fb_r2[xoff + 1u] = argb; fb_r2[xoff + 2u] = argb; fb_r2[xoff + 3u] = argb;
                fb_r3[xoff + 0u] = argb; fb_r3[xoff + 1u] = argb; fb_r3[xoff + 2u] = argb; fb_r3[xoff + 3u] = argb;
            }
        }
        uint32_t y_bot0 = 336u + bar_top + 236u * 4u;
        for (uint32_t y = 0u; y < bar_bot; y++) {
            uint32_t * dst = fb_base + (uint64_t)(y_bot0 + y) * fb_stride_px + 42u;
            for (uint32_t x = 0u; x < 1260u; x++) dst[x] = 0xFF000000u;
        }
    } else {
        uint32_t sy_off[315];
        for (uint32_t bx = 0u; bx < 315u; bx++) {
            uint32_t sy = (rot == 1u) ? (((bx * 478u) / 314u) & ~1u)
                                      : ((((314u - bx) * 478u) / 314u) & ~1u);
            sy_off[bx] = sy * 800u;
        }
        uint32_t sx_boff[420]; uint8_t sx_k[420];
        for (uint32_t by = 0u; by < 420u; by++) {
            uint32_t sx = (rot == 2u) ? (((by * 636u) / 419u) & ~1u)
                                      : ((((419u - by) * 636u) / 419u) & ~1u);
            sx_boff[by] = (sx >> 2) * 5u; sx_k[by] = (uint8_t)((sx >> 1) & 1u);
        }
        for (uint32_t by = 0u; by < 420u; by++) {
            uint32_t boff = sx_boff[by], k = sx_k[by];
            uint32_t dy = 336u + by * 4u;
            uint32_t * fb_r0 = fb_base + (uint64_t)(dy + 0u) * fb_stride_px + 42u;
            uint32_t * fb_r1 = fb_base + (uint64_t)(dy + 1u) * fb_stride_px + 42u;
            uint32_t * fb_r2 = fb_base + (uint64_t)(dy + 2u) * fb_stride_px + 42u;
            uint32_t * fb_r3 = fb_base + (uint64_t)(dy + 3u) * fb_stride_px + 42u;
            for (uint32_t bx = 0u; bx < 315u; bx++) {
                const uint8_t * row0 = raw + sy_off[bx];
                const uint8_t * row1 = row0 + 800u;
                uint32_t b4 = row0[boff + 4u], c4 = row1[boff + 4u];
                uint32_t p00, p01, p10, p11;
                if (k == 0u) {
                    p00 = ((uint32_t)row0[boff + 0u] << 2) | (b4 & 3u);
                    p01 = ((uint32_t)row0[boff + 1u] << 2) | ((b4 >> 2) & 3u);
                    p10 = ((uint32_t)row1[boff + 0u] << 2) | (c4 & 3u);
                    p11 = ((uint32_t)row1[boff + 1u] << 2) | ((c4 >> 2) & 3u);
                } else {
                    p00 = ((uint32_t)row0[boff + 2u] << 2) | ((b4 >> 4) & 3u);
                    p01 = ((uint32_t)row0[boff + 3u] << 2) | ((b4 >> 6) & 3u);
                    p10 = ((uint32_t)row1[boff + 2u] << 2) | ((c4 >> 4) & 3u);
                    p11 = ((uint32_t)row1[boff + 3u] << 2) | ((c4 >> 6) & 3u);
                }
                uint32_t q00 = (p00 > 64u) ? (p00 - 64u) : 0u;
                uint32_t q01 = (p01 > 64u) ? (p01 - 64u) : 0u;
                uint32_t q10 = (p10 > 64u) ? (p10 - 64u) : 0u;
                uint32_t q11 = (p11 > 64u) ? (p11 - 64u) : 0u;
                uint32_t r = (bayer_order == 2u ? (q10 * mul_r) : (q00 * mul_r)) >> 14;
                uint32_t g = (bayer_order == 2u ? ((q00 + q11) * mul_g) : ((q01 + q10) * mul_g)) >> 14;
                uint32_t b = (bayer_order == 2u ? (q01 * mul_b) : (q11 * mul_b)) >> 14;
                if (r > 255u) r = 255u;
                if (g > 255u) g = 255u;
                if (b > 255u) b = 255u;
                uint32_t argb = 0xFF000000u | (r << 16) | (g << 8) | b;
                if (((by | bx) & 7u) == 0u) { sum_luma += (uint64_t)g; samples++; }
                uint32_t xoff = bx * 4u;
                fb_r0[xoff + 0u] = argb; fb_r0[xoff + 1u] = argb; fb_r0[xoff + 2u] = argb; fb_r0[xoff + 3u] = argb;
                fb_r1[xoff + 0u] = argb; fb_r1[xoff + 1u] = argb; fb_r1[xoff + 2u] = argb; fb_r1[xoff + 3u] = argb;
                fb_r2[xoff + 0u] = argb; fb_r2[xoff + 1u] = argb; fb_r2[xoff + 2u] = argb; fb_r2[xoff + 3u] = argb;
                fb_r3[xoff + 0u] = argb; fb_r3[xoff + 1u] = argb; fb_r3[xoff + 2u] = argb; fb_r3[xoff + 3u] = argb;
            }
        }
    }
    if (g_cam_grid_on) {
        const uint32_t gc = 0xFF556880u;
        fb_fill_rect(462u, 336u, 2u, 1680u, gc);
        fb_fill_rect(882u, 336u, 2u, 1680u, gc);
        fb_fill_rect(42u,  896u, 1260u, 2u, gc);
        fb_fill_rect(42u, 1456u, 1260u, 2u, gc);
    }
    if (out_ae_word && samples > 0u) *out_ae_word = silo_cam_compute_frame_luma(sum_luma, samples);
    return 1;
}

static void cam_apply_ev_step(uint32_t ev_step) {
    if (ev_step > 4u) ev_step = 4u;
    g_cam_ev_step = ev_step;
    static const uint16_t ev_exp[5]  = { 0x0380u, 0x0700u, 0x0D80u, 0x0E00u, 0x0E10u };
    static const uint16_t ev_gain[5] = { 0x0180u, 0x0280u, 0x0380u, 0x03C0u, 0x03D8u };
    if (g_cam_live_on && !g_hw.is_qemu_virt && g_cam_sensor_sel == 1u) {
        (void)silo_cam_sensor_write_reg(1u, 0x0202u, (uint32_t)ev_exp[ev_step], 2u);
        (void)silo_cam_sensor_write_reg(1u, 0x0204u, (uint32_t)ev_gain[ev_step], 2u);
    }
}

/* True 1:1 square-pixel 3:4 portrait blitter (x=42..1302, y=336..2016, 1260x1680 = 315x420 @ 4x4 px).
 * Zero inner-loop divisions, inline MIPI RAW10 unpack, EMA exposure stretch, seam repair. */
static int cam_blit_1080p_portrait_fast(uint64_t dma_phys, int show_grid) {
    if (!g_hw.fb_base || g_hw.is_qemu_virt) return 0;
    const uint64_t frame_bytes = 2592000ULL;
    if (dma_phys == CAM_DMA_BASE) {
        el2_dcache_civac_range(dma_phys, frame_bytes);
    }
    const uint8_t  * raw = (const uint8_t  *)(uintptr_t)dma_phys;
    const uint32_t * w32 = (const uint32_t *)(uintptr_t)dma_phys;

    if (!silo_cam_detect_nonzero_frame(w32[0], w32[80000], w32[160000], w32[240000],
                                       w32[320000], w32[400000], w32[480000], w32[560000])) {
        return 0;
    }

    /* Sparse 30x20 = 600-sample 64-bin histogram using MSB byte (b0 >> 2 == p10 >> 4) */
    uint32_t hist[64];
    for (uint32_t i = 0u; i < 64u; i++) hist[i] = 0u;
    uint32_t total = 0u;
    for (uint32_t r = 0u; r < 20u; r++) {
        uint32_t sy = (r * 52u + 20u) & ~1u;
        if (sy == 620u || sy == 622u) sy = 618u;
        const uint8_t * row = raw + sy * 2400u;
        for (uint32_t c = 0u; c < 30u; c++) {
            uint32_t gx = c * 15u + 16u;
            uint8_t msb = row[gx * 5u];
            if (msb != 0u) {
                hist[msb >> 2]++;
                total++;
            }
        }
    }
    if (total > 0u) {
        uint32_t target = (total * 98u) / 100u;
        uint32_t acc = 0u;
        uint32_t p98 = 176u;
        for (uint32_t i = 0u; i < 64u; i++) {
            acc += hist[i];
            if (acc >= target) {
                p98 = i * 16u + 16u;
                break;
            }
        }
        uint32_t pspan = (p98 > 64u) ? (p98 - 64u) : 64u;
        if (pspan < 64u)  pspan = 64u;
        if (pspan > 960u) pspan = 960u;
        g_cam_pspan_ema = (g_cam_pspan_ema * 3u + pspan) >> 2;
        if (g_cam_pspan_ema < 64u)  g_cam_pspan_ema = 64u;
        if (g_cam_pspan_ema > 960u) g_cam_pspan_ema = 960u;
    }

    static const uint32_t ev_num[5] = { 140u, 195u, 255u, 340u, 440u };
    uint32_t ev = (g_cam_ev_step <= 4u) ? g_cam_ev_step : 2u;
    uint32_t base_q14 = (ev_num[ev] * 16384u) / g_cam_pspan_ema;
    /* Sony IMX858 daylight WB: R * 2.0, G * 1.0 (from q01+q10), B * 1.5 */
    uint32_t mul_r = base_q14 * 2u;
    uint32_t mul_g = base_q14 >> 1;
    uint32_t mul_b = (base_q14 * 3u) >> 1;

    uint32_t * fb_base = (uint32_t *)(uintptr_t)fb_target_base();
    uint32_t fb_stride_px = g_hw.fb_stride >> 2;
    const uint32_t rot = g_cam_rot_mode & 3u;
    uint64_t sum_luma = 0ULL;
    uint32_t samples  = 0u;

    if (rot == 3u) {
        /* 0 deg RAW landscape letterboxed cleanly inside 1260x1680 (177 blocks = 708 px tall) */
        const uint32_t bar_rows_top = 484u;
        const uint32_t bar_rows_bot = 488u;
        for (uint32_t y = 0u; y < bar_rows_top; y++) {
            uint32_t * dst = fb_base + (uint64_t)(336u + y) * fb_stride_px + 42u;
            for (uint32_t x = 0u; x < 1260u; x++) dst[x] = 0xFF000000u;
        }
        uint32_t sx_boff[315];
        uint8_t  sx_k[315];
        for (uint32_t bx = 0u; bx < 315u; bx++) {
            uint32_t sx = ((bx * 1916u) / 314u) & ~1u;
            sx_boff[bx] = (sx >> 2) * 5u;
            sx_k[bx]    = (uint8_t)((sx >> 1) & 1u);
        }
        for (uint32_t by = 0u; by < 177u; by++) {
            uint32_t sy = ((by * 1078u) / 176u) & ~1u;
            if (sy == 620u || sy == 622u) sy = 618u;
            const uint8_t * row0 = raw + sy * 2400u;
            const uint8_t * row1 = row0 + 2400u;
            uint32_t dy = 336u + bar_rows_top + by * 4u;
            uint32_t * fb_r0 = fb_base + (uint64_t)(dy + 0u) * fb_stride_px + 42u;
            uint32_t * fb_r1 = fb_base + (uint64_t)(dy + 1u) * fb_stride_px + 42u;
            uint32_t * fb_r2 = fb_base + (uint64_t)(dy + 2u) * fb_stride_px + 42u;
            uint32_t * fb_r3 = fb_base + (uint64_t)(dy + 3u) * fb_stride_px + 42u;
            for (uint32_t bx = 0u; bx < 315u; bx++) {
                uint32_t boff = sx_boff[bx];
                uint32_t k    = sx_k[bx];
                uint32_t b4 = row0[boff + 4u];
                uint32_t c4 = row1[boff + 4u];
                uint32_t p00, p01, p10, p11;
                if (k == 0u) {
                    p00 = ((uint32_t)row0[boff + 0u] << 2) | (b4 & 3u);
                    p01 = ((uint32_t)row0[boff + 1u] << 2) | ((b4 >> 2) & 3u);
                    p10 = ((uint32_t)row1[boff + 0u] << 2) | (c4 & 3u);
                    p11 = ((uint32_t)row1[boff + 1u] << 2) | ((c4 >> 2) & 3u);
                } else {
                    p00 = ((uint32_t)row0[boff + 2u] << 2) | ((b4 >> 4) & 3u);
                    p01 = ((uint32_t)row0[boff + 3u] << 2) | ((b4 >> 6) & 3u);
                    p10 = ((uint32_t)row1[boff + 2u] << 2) | ((c4 >> 4) & 3u);
                    p11 = ((uint32_t)row1[boff + 3u] << 2) | ((c4 >> 6) & 3u);
                }
                if (p10 >= 800u && p11 >= 800u && p00 < 400u && p01 < 400u) {
                    p10 = p01;
                    p11 = p00;
                }
                uint32_t q00 = (p00 > 64u) ? (p00 - 64u) : 0u;
                uint32_t q01 = (p01 > 64u) ? (p01 - 64u) : 0u;
                uint32_t q10 = (p10 > 64u) ? (p10 - 64u) : 0u;
                uint32_t q11 = (p11 > 64u) ? (p11 - 64u) : 0u;
                uint32_t r = (q00 * mul_r) >> 14;
                uint32_t g = ((q01 + q10) * mul_g) >> 14;
                uint32_t b = (q11 * mul_b) >> 14;
                if (r > 255u) r = 255u;
                if (g > 255u) g = 255u;
                if (b > 255u) b = 255u;
                uint32_t argb = 0xFF000000u | (r << 16) | (g << 8) | b;
                if (((by | bx) & 7u) == 0u) { sum_luma += (uint64_t)g; samples++; }
                uint32_t xoff = bx * 4u;
                fb_r0[xoff + 0u] = argb; fb_r0[xoff + 1u] = argb; fb_r0[xoff + 2u] = argb; fb_r0[xoff + 3u] = argb;
                fb_r1[xoff + 0u] = argb; fb_r1[xoff + 1u] = argb; fb_r1[xoff + 2u] = argb; fb_r1[xoff + 3u] = argb;
                fb_r2[xoff + 0u] = argb; fb_r2[xoff + 1u] = argb; fb_r2[xoff + 2u] = argb; fb_r2[xoff + 3u] = argb;
                fb_r3[xoff + 0u] = argb; fb_r3[xoff + 1u] = argb; fb_r3[xoff + 2u] = argb; fb_r3[xoff + 3u] = argb;
            }
        }
        uint32_t y_bot0 = 336u + bar_rows_top + 177u * 4u;
        for (uint32_t y = 0u; y < bar_rows_bot; y++) {
            uint32_t * dst = fb_base + (uint64_t)(y_bot0 + y) * fb_stride_px + 42u;
            for (uint32_t x = 0u; x < 1260u; x++) dst[x] = 0xFF000000u;
        }
    } else {
        /* Portrait 3:4 centered 1:1 crop: sy spans 0..1078, sx spans 240..1678 (1440 px) */
        uint32_t sy_off[315];
        for (uint32_t bx = 0u; bx < 315u; bx++) {
            uint32_t sy;
            if (rot == 1u) {
                sy = ((bx * 1078u) / 314u) & ~1u;
            } else {
                sy = (((314u - bx) * 1078u) / 314u) & ~1u;
            }
            if (sy == 620u || sy == 622u) sy = 618u;
            sy_off[bx] = sy * 2400u;
        }
        uint32_t sx_boff[420];
        uint8_t  sx_k[420];
        for (uint32_t by = 0u; by < 420u; by++) {
            uint32_t sx;
            if (rot == 2u) {
                sx = (240u + ((by * 1438u) / 419u)) & ~1u;
            } else {
                sx = (240u + (((419u - by) * 1438u) / 419u)) & ~1u;
            }
            sx_boff[by] = (sx >> 2) * 5u;
            sx_k[by]    = (uint8_t)((sx >> 1) & 1u);
        }

        for (uint32_t by = 0u; by < 420u; by++) {
            uint32_t boff = sx_boff[by];
            uint32_t k    = sx_k[by];
            uint32_t dy   = 336u + by * 4u;
            uint32_t * fb_r0 = fb_base + (uint64_t)(dy + 0u) * fb_stride_px + 42u;
            uint32_t * fb_r1 = fb_base + (uint64_t)(dy + 1u) * fb_stride_px + 42u;
            uint32_t * fb_r2 = fb_base + (uint64_t)(dy + 2u) * fb_stride_px + 42u;
            uint32_t * fb_r3 = fb_base + (uint64_t)(dy + 3u) * fb_stride_px + 42u;

            for (uint32_t bx = 0u; bx < 315u; bx++) {
                const uint8_t * row0 = raw + sy_off[bx];
                const uint8_t * row1 = row0 + 2400u;
                uint32_t b4 = row0[boff + 4u];
                uint32_t c4 = row1[boff + 4u];
                uint32_t p00, p01, p10, p11;
                if (k == 0u) {
                    p00 = ((uint32_t)row0[boff + 0u] << 2) | (b4 & 3u);
                    p01 = ((uint32_t)row0[boff + 1u] << 2) | ((b4 >> 2) & 3u);
                    p10 = ((uint32_t)row1[boff + 0u] << 2) | (c4 & 3u);
                    p11 = ((uint32_t)row1[boff + 1u] << 2) | ((c4 >> 2) & 3u);
                } else {
                    p00 = ((uint32_t)row0[boff + 2u] << 2) | ((b4 >> 4) & 3u);
                    p01 = ((uint32_t)row0[boff + 3u] << 2) | ((b4 >> 6) & 3u);
                    p10 = ((uint32_t)row1[boff + 2u] << 2) | ((c4 >> 4) & 3u);
                    p11 = ((uint32_t)row1[boff + 3u] << 2) | ((c4 >> 6) & 3u);
                }
                if (p10 >= 800u && p11 >= 800u && p00 < 400u && p01 < 400u) {
                    p10 = p01;
                    p11 = p00;
                }
                uint32_t q00 = (p00 > 64u) ? (p00 - 64u) : 0u;
                uint32_t q01 = (p01 > 64u) ? (p01 - 64u) : 0u;
                uint32_t q10 = (p10 > 64u) ? (p10 - 64u) : 0u;
                uint32_t q11 = (p11 > 64u) ? (p11 - 64u) : 0u;
                uint32_t r = (q00 * mul_r) >> 14;
                uint32_t g = ((q01 + q10) * mul_g) >> 14;
                uint32_t b = (q11 * mul_b) >> 14;
                if (r > 255u) r = 255u;
                if (g > 255u) g = 255u;
                if (b > 255u) b = 255u;
                uint32_t argb = 0xFF000000u | (r << 16) | (g << 8) | b;
                if (((by | bx) & 7u) == 0u) { sum_luma += (uint64_t)g; samples++; }
                uint32_t xoff = bx * 4u;
                fb_r0[xoff + 0u] = argb; fb_r0[xoff + 1u] = argb; fb_r0[xoff + 2u] = argb; fb_r0[xoff + 3u] = argb;
                fb_r1[xoff + 0u] = argb; fb_r1[xoff + 1u] = argb; fb_r1[xoff + 2u] = argb; fb_r1[xoff + 3u] = argb;
                fb_r2[xoff + 0u] = argb; fb_r2[xoff + 1u] = argb; fb_r2[xoff + 2u] = argb; fb_r2[xoff + 3u] = argb;
                fb_r3[xoff + 0u] = argb; fb_r3[xoff + 1u] = argb; fb_r3[xoff + 2u] = argb; fb_r3[xoff + 3u] = argb;
            }
        }
    }

    if (show_grid) {
        const uint32_t gc = 0xFF556880u;
        fb_fill_rect(462u, 336u, 2u, 1680u, gc);
        fb_fill_rect(882u, 336u, 2u, 1680u, gc);
        fb_fill_rect(42u,  896u, 1260u, 2u, gc);
        fb_fill_rect(42u, 1456u, 1260u, 2u, gc);
    }
    if (samples > 0u) {
        g_cam_ae_word = silo_cam_compute_frame_luma(sum_luma, samples);
    }
    return 1;
}

static void cam_draw_pill(uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                          const char * label, uint32_t scale,
                          uint32_t bg, uint32_t fg, uint32_t border) {
    fb_fill_rect(x, y, w, h, border);
    fb_fill_rect(x + 3u, y + 3u, w - 6u, h - 6u, bg);
    uint32_t len = 0u;
    while (label[len] != '\0') len++;
    uint32_t tw = len * 8u * scale;
    uint32_t th = 8u * scale;
    uint32_t tx = (w > tw) ? (x + ((w - tw) >> 1)) : (x + 6u);
    uint32_t ty = (h > th) ? (y + ((h - th) >> 1)) : (y + 6u);
    fb_draw_str_scaled(tx, ty, label, scale, fg, bg);
}

static void cam_draw_top_strip(int real_dma, int is_review) {
    const uint32_t bg = 0xFF0A0E14u;
    fb_fill_rect(40u, 276u, 1264u, 56u, bg);
    const char * lens_lbl = g_cam_sensor_sel ? "FRONT 1080P" : "REAR 640P";
    fb_draw_str_scaled(44u, 292u, lens_lbl, 3u, FB_WHITE, bg);

    static const char * ev_lbls[5] = { "EV -2", "EV -1", "EV +0", "EV +1", "EV +2" };
    uint32_t ev = (g_cam_ev_step <= 4u) ? g_cam_ev_step : 2u;
    fb_draw_str_scaled(360u, 292u, ev_lbls[ev], 3u, FB_CYAN, bg);

    const char * mode_lbl = is_review ? "REVIEW" : (real_dma ? "LIVE" : "WAIT");
    uint32_t mode_fg = is_review ? FB_AMBER : (real_dma ? FB_GREEN : 0xFF7A8B9Fu);
    fb_draw_str_scaled(540u, 292u, mode_lbl, 3u, mode_fg, bg);

    if (!is_review && real_dma && g_cam_fps_est > 0u) {
        char fbuf[12];
        uint32_t p = beeper_msg_u32(fbuf, sizeof(fbuf), 0u, g_cam_fps_est);
        (void)beeper_msg_copy(fbuf, sizeof(fbuf), p, "FPS");
        fb_draw_str_scaled(732u, 292u, fbuf, 3u, 0xFF9FB2C9u, bg);
    }

    char sbuf[16];
    uint32_t p = beeper_msg_copy(sbuf, sizeof(sbuf), 0u, "SHOTS:");
    (void)beeper_msg_u32(sbuf, sizeof(sbuf), p, g_cam_snap_count);
    fb_draw_str_scaled(1030u, 292u, sbuf, 3u, FB_WHITE, bg);
}

static void cam_draw_shutter_btn(int pressed) {
    const uint32_t outer = g_cam_review_mode ? FB_AMBER : 0xFFFFFFFFu;
    const uint32_t inner = pressed ? 0xFF9FB2C9u : (g_cam_review_mode ? 0xFF1F2937u : 0xFFF4F6F9u);
    fb_fill_rect(522u, 2246u, 300u, 300u, outer);
    fb_fill_rect(538u, 2262u, 268u, 268u, 0xFF05070Au);
    fb_fill_rect(558u, 2282u, 228u, 228u, inner);
    if (g_cam_review_mode) {
        fb_draw_str_scaled(624u, 2384u, "LIVE", 3u, FB_WHITE, inner);
    }
}

static void cam_draw_realistic_ui(void) {
    fb_fill_rect(0u, 272u, g_hw.fb_width, 2464u, 0xFF05070Au);
    cam_draw_top_strip(g_cam_last_real_dma == 1u, (int)g_cam_review_mode);

    /* Crisp 2px viewfinder frame around x=42..1302, y=336..2016 */
    const uint32_t bc = g_cam_review_mode ? FB_AMBER : 0xFF28364Au;
    fb_fill_rect(40u, 334u, 1264u, 2u, bc);
    fb_fill_rect(40u, 2016u, 1264u, 2u, bc);
    fb_fill_rect(40u, 334u, 2u, 1684u, bc);
    fb_fill_rect(1302u, 334u, 2u, 1684u, bc);

    /* Row 1 pills (y = 2044..2132, h = 88, 6 x 200 px with 12 px gaps) */
    cam_draw_pill(42u,   2044u, 200u, 88u, "FLIP", 3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    cam_draw_pill(254u,  2044u, 200u, 88u, "EV -", 3u, 0xFF111827u, FB_WHITE, 0xFF334155u);
    cam_draw_pill(466u,  2044u, 200u, 88u, "EV +", 3u, 0xFF111827u, FB_WHITE, 0xFF334155u);
    cam_draw_pill(678u,  2044u, 200u, 88u, "GRID", 3u,
                  g_cam_grid_on ? 0xFF0D2E38u : 0xFF111827u,
                  g_cam_grid_on ? FB_CYAN     : 0xFFCBD5E1u,
                  g_cam_grid_on ? FB_CYAN     : 0xFF334155u);
    cam_draw_pill(890u,  2044u, 200u, 88u, "ROT",  3u, 0xFF111827u, FB_WHITE, 0xFF334155u);
    const int mirrored = ((g_cam_rot_mode & 3u) == 0u);
    cam_draw_pill(1102u, 2044u, 200u, 88u, "MIR",  3u,
                  mirrored ? 0xFF0D2E38u : 0xFF111827u,
                  mirrored ? FB_CYAN     : 0xFFCBD5E1u,
                  mirrored ? FB_CYAN     : 0xFF334155u);

    /* Row 2 shutter deck: REVIEW/LIVE (84..364), SHUTTER (522..822), RELOCK (980..1260) */
    if (g_cam_review_mode) {
        cam_draw_pill(84u, 2316u, 280u, 160u, "LIVE", 3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);
    } else if (g_cam_has_snap) {
        cam_draw_pill(84u, 2316u, 280u, 160u, "REVIEW", 3u, 0xFF2B220Au, FB_AMBER, FB_AMBER);
    } else {
        cam_draw_pill(84u, 2316u, 280u, 160u, "REVIEW", 3u, 0xFF0F172Au, 0xFF64748Bu, 0xFF273449u);
    }
    cam_draw_shutter_btn(0);
    cam_draw_pill(980u, 2316u, 280u, 160u, "RELOCK", 3u, 0xFF0D2E38u, FB_CYAN, FB_CYAN);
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
    uint32_t w = (g_cam_sensor_sel && (g_cam_test_pat & 0x10u)) ? 1920u : 640u;
    uint32_t h = (g_cam_sensor_sel && (g_cam_test_pat & 0x10u)) ? 1080u : 480u;
    g_el2_safe_probe = 1u;
    g_cam_csis_init = silo_cam_csis_init(cam_csis_mode_sel(target_port, g_cam_test_pat), w, h, CAM_DMA_BASE);
    g_cam_wdma_arm  = silo_cam_csis_wdma_arm(target_port, w, h, CAM_DMA_BASE);
    g_el2_safe_probe = 0u;

    cam_stage_trace(7u);
    if (!g_hw.is_qemu_virt) {
        volatile uint32_t * p = (volatile uint32_t *)(uintptr_t)CAM_DMA_BASE;
        for (uint32_t i = 0u; i < 648000u; i++) p[i] = 0u;
        el2_dcache_clean_range(CAM_DMA_BASE, 2592000ULL);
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
    cam_apply_ev_step(g_cam_ev_step);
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
    if (g_cam_review_mode != 0u) {
        if (g_cam_has_snap != 0u) {
            if (g_cam_snap_is_1080p) {
                (void)cam_blit_1080p_portrait_fast(CAM_SNAP_BASE, (int)g_cam_grid_on);
            } else {
                (void)cam_blit_raw10_640x480_to_oled(CAM_SNAP_BASE, 640u, 480u, 2u, 0u, &g_cam_ae_word);
            }
        } else {
            fb_fill_rect(42u, 336u, 1260u, 1680u, 0xFF0B0F16u);
            fb_draw_str_scaled(492u, 1164u, "NO SNAPSHOT YET", 3u, 0xFF6E829Bu, 0xFF0B0F16u);
        }
        cam_draw_top_strip(0, 1);
        if (do_flush) fb_flush_rows(276u, 1740u);
        return;
    }
    if (!g_cam_live_on) return;

    g_el2_safe_probe = 1u;
    uint64_t pf    = silo_cam_csis_poll_frame(g_cam_csis_port);
    g_cam_wdma_st  = silo_cam_csis_wdma_status(g_cam_csis_port);
    g_el2_safe_probe = 0u;
    (void)silo_usb_poll(); usb_tx_drain_chunk();
    g_cam_csis_stat = (uint32_t)((pf >> 32) & 0xFFFFFFFFu);
    g_cam_frame_cnt++;

    uint32_t gain_sh = (g_cam_ae_word >> 8) & 3u;
    uint32_t bayer   = g_cam_sensor_sel ? 0u : 2u; /* IMX858 RGGB / S5KGNK GBRG */
    uint32_t src_w   = (g_cam_sensor_sel && (g_cam_test_pat & 0x10u)) ? 1920u : 640u;
    uint32_t src_h   = (g_cam_sensor_sel && (g_cam_test_pat & 0x10u)) ? 1080u : 480u;
    uint32_t luma_est = g_cam_ae_word & 0xFFu;
    if (luma_est > 0u) {
        g_cam_awb_word  = silo_cam_awb_compute_gains(luma_est, luma_est, luma_est);
        g_cam_ae_exp    = silo_cam_ae_step(luma_est, 128u, g_cam_ae_exp);
    }
    g_cam_snap_meta = silo_cam_snap_pack_meta(src_w, src_h, g_cam_sensor_sel,
                                              (uint32_t)(g_cam_awb_word & 0xFFFFULL));
    int real_dma = (src_w == 1920u && src_h == 1080u)
        ? cam_blit_1080p_portrait_fast(CAM_DMA_BASE, (int)g_cam_grid_on)
        : cam_blit_raw10_640x480_to_oled(CAM_DMA_BASE, src_w, src_h, bayer, gain_sh, &g_cam_ae_word);
    if (!real_dma) {
        fb_fill_rect(42u, 336u, 1260u, 1680u, 0xFF0B0F16u);
        fb_draw_str_scaled(432u, 1164u, "WAITING FOR FRAME...", 3u, 0xFF6E829Bu, 0xFF0B0F16u);
    }

    int top_dirty = (!do_flush || g_cam_last_real_dma != (uint32_t)(real_dma ? 1u : 0u));
    g_cam_last_real_dma = real_dma ? 1u : 0u;
    if (real_dma) {
        uint64_t now_cnt = 0ULL, frq = 24576000ULL;
        __asm__ volatile("mrs %0, cntpct_el0" : "=r"(now_cnt));
        __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(frq));
        if (frq == 0ULL) frq = 24576000ULL;
        g_cam_fps_frames++;
        if (g_cam_fps_t0 == 0ULL) {
            g_cam_fps_t0 = now_cnt;
        } else if ((now_cnt - g_cam_fps_t0) >= frq) {
            g_cam_fps_est = g_cam_fps_frames;
            g_cam_fps_frames = 0u;
            g_cam_fps_t0 = now_cnt;
            top_dirty = 1;
        }
    }
    if (top_dirty) {
        cam_draw_top_strip(real_dma, 0);
    }
    if (do_flush) {
        fb_flush_rows(336u, 1680u);
        if (top_dirty) fb_flush_rows(276u, 56u);
    }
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
    usb_push_str(" WDMA="); usb_push_hex64(g_cam_wdma_arm);
    usb_push_str(" META="); usb_push_hex64(g_cam_snap_meta); usb_push_str("\n");

    for (uint32_t m = 0u; m < 4u; m++) {
        uint32_t mw = (modes[m] & 0x10u) ? 1920u : 640u;
        uint32_t mh = (modes[m] & 0x10u) ? 1080u : 480u;
        uint64_t ci = silo_cam_csis_init(cam_csis_mode_sel(6u, modes[m]), mw, mh, CAM_DMA_BASE);
        g_cam_wdma_arm = silo_cam_csis_wdma_arm(6u, mw, mh, CAM_DMA_BASE);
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
            uint32_t w = (sel && (pat & 0x10u)) ? 1920u : 640u;
            uint32_t h = (sel && (pat & 0x10u)) ? 1080u : 480u;
            g_cam_last_stage = 10u;
            g_el2_safe_probe = 1u;
            uint64_t ci = silo_cam_csis_init(cam_csis_mode_sel(p_use, pat), w, h, CAM_DMA_BASE);
            g_el2_safe_probe = 0u;
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            g_el2_safe_probe = 1u;
            g_cam_wdma_arm = silo_cam_csis_wdma_arm(p_use, w, h, CAM_DMA_BASE);
            g_el2_safe_probe = 0u;
            (void)silo_usb_poll(); usb_tx_drain_chunk();
            if (!g_hw.is_qemu_virt) {
                volatile uint32_t * p = (volatile uint32_t *)(uintptr_t)CAM_DMA_BASE;
                for (uint32_t i = 0u; i < 648000u; i++) p[i] = 0u;
                el2_dcache_clean_range(CAM_DMA_BASE, 2592000ULL);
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
    } else if (cmd == 5u) { /* CM_CMD_DUMP_FRAME: arg0 = off, arg1 = clen (<=480) | (bit31 ? CAM_SNAP_BASE : CAM_DMA_BASE) */
        uint32_t off      = arg0;
        uint32_t clen     = arg1 & 0xFFFFu;
        int from_snap     = (arg1 & 0x80000000u) != 0u;
        uint64_t src_base = from_snap ? CAM_SNAP_BASE : CAM_DMA_BASE;
        uint32_t max_len  = from_snap ? 0x00300000u : 0x00400000u;
        if (clen > 480u) clen = 480u;
        if (off >= max_len) clen = 0u;
        else if (off + clen > max_len) clen = max_len - off;
        if (!g_hw.is_qemu_virt && clen > 0u) {
            el2_dcache_civac_range((src_base + (uint64_t)off) & ~63ULL, (uint64_t)((clen + 127u) & ~63u));
            const volatile uint8_t * raw = (const volatile uint8_t *)(uintptr_t)(src_base + (uint64_t)off);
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

    if (tx_len > 0ULL && tx_len <= 1600ULL) {
        for (uint32_t i = 0u; i < (uint32_t)tx_len; i++) usb_ring_push((char)g_net_tx_buf[i]);
    }
}

/* ============================================================================
 * On-Phone Settings & Standalone Wi-Fi / Beeper / Modem / Camera Config UI
 * ============================================================================ */
static uint32_t g_settings_edit_mode      = 0u; /* 0=none, 1=WIFI_PASS, 2=MANUAL_SSID, 3=BEEPER_HOST */
static uint32_t g_settings_pass_hide      = 1u; /* 1=masked '*', 0=visible */
static char     g_settings_input[65];
static uint32_t g_settings_input_len      = 0u;
static char     g_settings_target_ssid[33];
static uint32_t g_settings_target_ssid_len = 0u;
static char     g_settings_msg[64]        = "TAP BOOT & SCAN TO CONFIGURE WI-FI";

static void settings_zeroize_input(void) {
    volatile uint8_t * p = (volatile uint8_t *)g_settings_input;
    for (uint32_t i = 0u; i < sizeof(g_settings_input); i++) p[i] = 0u;
    g_settings_input_len = 0u;
}

static void settings_set_msg(const char * s) {
    uint32_t i = 0u;
    while (s && s[i] != '\0' && i + 1u < sizeof(g_settings_msg)) {
        g_settings_msg[i] = s[i];
        i++;
    }
    g_settings_msg[i] = '\0';
}

static uint32_t settings_append_str(char * dst, uint32_t cap, uint32_t pos, const char * s) {
    while (s && *s && pos + 1u < cap) dst[pos++] = *s++;
    dst[pos] = '\0';
    return pos;
}

static uint32_t settings_append_u32(char * dst, uint32_t cap, uint32_t pos, uint32_t v) {
    char tmp[12];
    uint32_t n = 0u;
    if (v == 0u) {
        tmp[n++] = '0';
    } else {
        while (v > 0u && n < 10u) {
            tmp[n++] = (char)('0' + (v % 10u));
            v /= 10u;
        }
    }
    while (n > 0u && pos + 1u < cap) dst[pos++] = tmp[--n];
    dst[pos] = '\0';
    return pos;
}

static uint32_t settings_append_i32(char * dst, uint32_t cap, uint32_t pos, int32_t v) {
    if (v < 0) {
        if (pos + 1u < cap) dst[pos++] = '-';
        return settings_append_u32(dst, cap, pos, (uint32_t)(-v));
    }
    return settings_append_u32(dst, cap, pos, (uint32_t)v);
}

static uint32_t settings_append_ipv4(char * dst, uint32_t cap, uint32_t pos, uint32_t ip) {
    pos = settings_append_u32(dst, cap, pos, (ip >> 24) & 0xFFu);
    pos = settings_append_str(dst, cap, pos, ".");
    pos = settings_append_u32(dst, cap, pos, (ip >> 16) & 0xFFu);
    pos = settings_append_str(dst, cap, pos, ".");
    pos = settings_append_u32(dst, cap, pos, (ip >> 8) & 0xFFu);
    pos = settings_append_str(dst, cap, pos, ".");
    return settings_append_u32(dst, cap, pos, ip & 0xFFu);
}

static int settings_parse_host_port(const char * s, uint32_t len, uint32_t * out_ip, uint32_t * out_port) {
    uint32_t oct[4] = { 0u, 0u, 0u, 0u };
    uint32_t oi = 0u, digits = 0u, port = 23373u, i = 0u;
    while (i < len && s[i] == ' ') i++;
    while (i < len && s[i] != ':' && s[i] != ' ') {
        char c = s[i++];
        if (c == '.') {
            if (digits == 0u || oi >= 3u) return 0;
            oi++;
            digits = 0u;
        } else if (c >= '0' && c <= '9') {
            oct[oi] = oct[oi] * 10u + (uint32_t)(c - '0');
            if (oct[oi] > 255u) return 0;
            digits++;
        } else {
            return 0;
        }
    }
    if (oi != 3u || digits == 0u) return 0;
    if (i < len && s[i] == ':') {
        i++;
        uint32_t p = 0u, pd = 0u;
        while (i < len && s[i] >= '0' && s[i] <= '9') {
            p = p * 10u + (uint32_t)(s[i++] - '0');
            if (p > 65535u) return 0;
            pd++;
        }
        if (pd == 0u || p == 0u) return 0;
        port = p;
    }
    if (out_ip)   *out_ip   = (oct[0] << 24) | (oct[1] << 16) | (oct[2] << 8) | oct[3];
    if (out_port) *out_port = port;
    return 1;
}

static int wifi_boot_from_ufs(uint64_t * wifi_word_io) {
    /* Track WF-A/B/C: BCM4390 B1 (0x2A0000..0x5C0000) FWPKG + NVRAM + SBoot rTLV + MsgBuf! */
    wifi_stage_trace(1u);
    if ((g_wifi_pcie_word >> 56) != 0x07ULL) {
        uint64_t ww = wifi_powerup_and_discover();
        if (wifi_word_io) *wifi_word_io = ww;
    }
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
        wifi_stage_trace(3u);
        halt_r = silo_wifi_bcm_arm_halt_reset(arm_wrap, 1u);
        (void)silo_wifi_bcm_ram_write32(ram_end - 4u, 0u);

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

        wifi_stage_trace(5u);
        if (fw_off == 0u && fw_len > 0u && fw_len <= ram_size) {
            fw_w = ext4_stream_file_to_bcm_ram(&g_vendor_ext4, ufs_pa, g_wifi_fw_ino,
                                                fw_len, ram_base, &fw_st);
            fw_mag = silo_ext4_check_fw_magic(fw_st.hdr[0], fw_st.hdr[1], fw_st.hdr[2], fw_st.hdr[3]);
        }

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
            g_wifi_nvram_buf[nv_len++] = 0u;
            while ((nv_len & 3u) != 0u) g_wifi_nvram_buf[nv_len++] = 0u;
            cal_w   = nv_len;
            ram_top = (ram_end - 4u) - nv_len;
            for (uint32_t i = 0u; i < nv_len; i += 4u) {
                (void)silo_wifi_bcm_ram_write32(ram_top + i, le32_read(g_wifi_nvram_buf + i));
            }
            nv_tok = silo_wifi_bcm_nvram_token(nv_len);
            (void)silo_wifi_bcm_ram_write32(ram_end - 4u, nv_tok);
        }

        uint32_t top_rng = silo_wifi_bcm_write_rng_rtlv(ram_top);
        if (top_rng != 0u) ram_top = top_rng;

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

        uint32_t pcie2_b = (uint32_t)(g_wifi_pcie2_core & 0xFFFFF000u);
        if (pcie2_b != 0u) {
            uint32_t pwr0 = silo_wifi_bcm_read_bar0(pcie2_b, 0x0A0Cu);
            (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0A0Cu, pwr0 | 0x00000300u);
            uint32_t clk0 = silo_wifi_bcm_read_bar0(pcie2_b, 0x0A08u);
            (void)silo_wifi_bcm_write_bar0(pcie2_b, 0x0A08u, clk0 | 0x00000002u);
            (void)el2_delay_ms(2ULL);
        }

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
        uint32_t sh_flg = 0u, sh_trap = 0u, sh_cons = 0u, sh_fwid = 0u, sh_ri = 0u;
        for (uint32_t wms = 0u; wms < 250u; wms++) {
            uint32_t cur_sh = silo_wifi_bcm_ram_read32(ram_end - 4u);
            if (cur_sh >= ram_base && cur_sh + 0x60u <= ram_end && (cur_sh & 3u) == 0u) sh_addr = cur_sh;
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
            wifi_stage_trace(11u);
            if (g_vendor_ext4.valid && g_wifi_clm_ino != 0u && g_wifi_clm_size > 0u) {
                uint64_t ufs_pa = (uint64_t)(uintptr_t)g_ufs_dma_buf;
                uint8_t clm_pkt[8 + 12 + 1400];
                uint32_t off = 0u, ok_chunks = 0u;
                int32_t clm_st = 0;
                while (off < g_wifi_clm_size) {
                    uint32_t clen = g_wifi_clm_size - off;
                    if (clen > 1400u) clen = 1400u;
                    uint16_t flg = 0x1001u;
                    if (off == 0u) flg |= 0x0002u;
                    if (off + clen >= g_wifi_clm_size) flg |= 0x0004u;
                    clm_pkt[0]='c'; clm_pkt[1]='l'; clm_pkt[2]='m'; clm_pkt[3]='l';
                    clm_pkt[4]='o'; clm_pkt[5]='a'; clm_pkt[6]='d'; clm_pkt[7]=0;
                    clm_pkt[8]  = (uint8_t)(flg & 0xFFu); clm_pkt[9]  = (uint8_t)(flg >> 8);
                    clm_pkt[10] = 2u; clm_pkt[11] = 0u;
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
            wifi_flow_post_rx_pool(256u);
            if (g_wifi_is_up) {
                usb_push_str("WLC_UP=OK ISUP=");
                usb_push_hex64((uint64_t)(isup_out[0] | ((uint32_t)isup_out[1] << 8)));
                usb_push_str("\n");
            }
        }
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
    return g_wifi_booted ? 1 : 0;
}

static void settings_draw_pill(uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                               const char * label, uint32_t scale,
                               uint32_t bg, uint32_t fg, uint32_t border) {
    fb_fill_rect(x, y, w, h, border);
    fb_fill_rect(x + 3u, y + 3u, w - 6u, h - 6u, bg);
    uint32_t len = 0u;
    while (label[len] != '\0') len++;
    uint32_t tw = len * 8u * scale;
    uint32_t th = 8u * scale;
    uint32_t tx = (w > tw) ? (x + ((w - tw) >> 1)) : (x + 8u);
    uint32_t ty = (h > th) ? (y + ((h - th) >> 1)) : (y + 8u);
    fb_draw_str_scaled(tx, ty, label, scale, fg, bg);
}

static int secret_put_slot_internal(uint32_t slot, const char * label,
                                    const uint8_t * pt, uint32_t ptlen, int persist_ufs) {
    if (!g_secret_unlocked) {
        vault_set_msg("UNLOCK VAULT TO SAVE");
        settings_set_msg("UNLOCK VAULT TO SAVE");
        return 0;
    }
    if (slot >= 16u || ptlen > 48u) return 0;
    silo_zero_volatile(g_net_rx_buf, 64u);
    uint32_t llen = 0u;
    if (label) {
        while (label[llen] != '\0' && llen < 16u) {
            g_net_rx_buf[llen] = (uint8_t)label[llen];
            llen++;
        }
    }
    for (uint32_t i = 0u; i < ptlen; i++) g_net_rx_buf[16u + i] = pt ? pt[i] : 0u;
    uint64_t cnt = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    uint64_t nonce = (g_secret_nonce_ctr++) ^ (cnt << 16);
    uint64_t sr = silo_secret_seal_slot(g_secret_pin_packed, g_secret_pin_len, slot, ptlen, nonce);
    silo_zero_volatile(g_net_rx_buf, 64u);
    if (!(sr >> 63)) {
        (void)silo_secret_zeroize_buf(0u, 96u);
        vault_set_msg("SEAL FAILED");
        settings_set_msg("VAULT SEAL FAILED");
        return 0;
    }
    for (uint32_t i = 0u; i < 92u; i++) g_secret_slots[slot][i] = g_net_tx_buf[i];
    (void)silo_secret_zeroize_buf(0u, 96u);
    g_secret_occ_mask |= (uint16_t)(1u << slot);
    if (persist_ufs) {
        if (g_ufs_store_ready && !g_hw.is_qemu_virt) {
            if (!silo_ufs_store_save()) {
                settings_set_msg(g_vault_ui_msg);
                return 0;
            }
            settings_set_msg(g_vault_ui_msg);
        } else {
            vault_set_msg("SAVED IN RAM ONLY");
            settings_set_msg("SAVED IN RAM ONLY");
        }
    }
    return 1;
}

static int secret_delete_slot_internal(uint32_t slot, int persist_ufs) {
    if (slot >= 16u) return 0;
    silo_zero_volatile(g_secret_slots[slot], 92u);
    g_secret_occ_mask &= (uint16_t)~(1u << slot);
    if (persist_ufs) {
        if (g_ufs_store_ready && !g_hw.is_qemu_virt) {
            return silo_ufs_store_save();
        }
        vault_set_msg("WIPED (RAM ONLY)");
    }
    return 1;
}

static int settings_save_beeper_to_vault(uint32_t ip, uint32_t port) {
    if (!g_secret_unlocked || ip == 0u) {
        if (!g_secret_unlocked) settings_set_msg("UNLOCK VAULT TO SAVE BEEPER");
        return 0;
    }
    char buf[32];
    uint32_t p = vlt_append_ipv4(buf, sizeof(buf), 0u, ip);
    p = vlt_copy_str(buf, sizeof(buf), p, ":");
    p = vlt_append_u32(buf, sizeof(buf), p, port ? port : 23373u);
    int ok = secret_put_slot_internal(1u, "beeper_host", (const uint8_t *)buf, p, 1);
    silo_zero_volatile((volatile uint8_t *)buf, sizeof(buf));
    return ok;
}

static int settings_save_wifi_to_vault(const char * ssid, uint32_t ssid_len,
                                       const char * psk, uint32_t psk_len) {
    if (!ssid || ssid_len == 0u) return 0;
    if (!g_secret_unlocked) {
        vault_set_msg("UNLOCK VAULT TO SAVE WI-FI");
        settings_set_msg("UNLOCK VAULT TO SAVE WI-FI");
        return 0;
    }
    uint32_t sl = (ssid_len <= 32u) ? ssid_len : 32u;
    /* Pick matching existing saved profile slot pair, else first empty pair, else overwrite pair 3 */
    uint32_t chosen = 4u;
    for (uint32_t i = 0u; i < 4u; i++) {
        if ((g_saved_wifi_mask & (1u << i)) && g_saved_wifi_ssid_lens[i] == sl) {
            int eq = 1;
            for (uint32_t k = 0u; k < sl; k++) {
                if (g_saved_wifi_ssids[i][k] != ssid[k]) { eq = 0; break; }
            }
            if (eq) { chosen = i; break; }
        }
    }
    if (chosen >= 4u) {
        for (uint32_t i = 0u; i < 4u; i++) {
            if (!(g_saved_wifi_mask & (1u << i))) { chosen = i; break; }
        }
    }
    if (chosen >= 4u) chosen = 3u;
    uint32_t pair = silo_secret_wifi_slot_pair(chosen);
    uint32_t s_slot = pair & 0xFFu;
    uint32_t p_slot = (pair >> 8) & 0xFFu;
    if (pair == 0xFFFFu || s_slot >= 16u || p_slot >= 16u) return 0;

    if (!secret_put_slot_internal(s_slot, vault_default_slot_label(s_slot), (const uint8_t *)ssid, sl, 0)) {
        return 0;
    }
    for (uint32_t i = 0u; i < sl; i++) g_saved_wifi_ssids[chosen][i] = ssid[i];
    g_saved_wifi_ssids[chosen][sl] = '\0';
    g_saved_wifi_ssid_lens[chosen] = sl;
    g_saved_wifi_mask |= (1u << chosen);
    if (chosen == 0u || !g_saved_wifi_ready) {
        for (uint32_t i = 0u; i < sl; i++) g_saved_wifi_ssid[i] = ssid[i];
        g_saved_wifi_ssid[sl] = '\0';
        g_saved_wifi_ssid_len = sl;
        g_saved_wifi_ready    = 1u;
    }
    int ok = 0;
    if (psk && psk_len > 0u) {
        uint32_t pl = (psk_len <= 48u) ? psk_len : 48u;
        ok = secret_put_slot_internal(p_slot, vault_default_slot_label(p_slot), (const uint8_t *)psk, pl, 1);
    } else {
        ok = secret_delete_slot_internal(p_slot, 1);
    }
    return ok;
}

static void settings_save_cam_to_vault(void) {
    if (!g_secret_unlocked) {
        settings_set_msg("UNLOCK VAULT TO SAVE CAM");
        return;
    }
    char buf[40];
    uint32_t p = 0u;
    p = vlt_copy_str(buf, sizeof(buf), p, "rot=");
    p = vlt_append_u32(buf, sizeof(buf), p, g_cam_rot_mode & 3u);
    p = vlt_copy_str(buf, sizeof(buf), p, " ev=");
    p = vlt_append_u32(buf, sizeof(buf), p, (g_cam_ev_step <= 4u) ? g_cam_ev_step : 2u);
    p = vlt_copy_str(buf, sizeof(buf), p, " grid=");
    p = vlt_append_u32(buf, sizeof(buf), p, g_cam_grid_on ? 1u : 0u);
    p = vlt_copy_str(buf, sizeof(buf), p, " sens=");
    p = vlt_append_u32(buf, sizeof(buf), p, g_cam_sensor_sel ? 1u : 0u);
    (void)secret_put_slot_internal(4u, "cam_cfg", (const uint8_t *)buf, p, 1);
    silo_zero_volatile((volatile uint8_t *)buf, sizeof(buf));
}

static void settings_save_cfg3(const char * prefix) {
    char m[64];
    uint32_t p = vlt_copy_str(m, sizeof(m), 0u, prefix);
    if (!g_hw.is_qemu_virt && g_ufs_store_ready) {
        if (silo_ufs_store_save()) {
            p = vlt_copy_str(m, sizeof(m), p, " SAVED UFS S=");
            (void)vlt_append_u32(m, sizeof(m), p, g_ufs_store_seq);
        } else {
            p = vlt_copy_str(m, sizeof(m), p, " SAVE FAILED");
        }
    } else {
        (void)vlt_copy_str(m, sizeof(m), p, " (RAM ONLY)");
    }
    vault_set_msg(m);
    settings_set_msg(m);
}

static int vlt_parse_kv_digit(const uint8_t * s, uint32_t len, const char * key, uint32_t * out_val) {
    uint32_t klen = 0u;
    while (key[klen] != '\0') klen++;
    for (uint32_t i = 0u; i + klen < len; i++) {
        int match = 1;
        for (uint32_t j = 0u; j < klen; j++) {
            if ((char)s[i + j] != key[j]) { match = 0; break; }
        }
        if (match && s[i + klen] >= '0' && s[i + klen] <= '9') {
            *out_val = (uint32_t)(s[i + klen] - '0');
            return 1;
        }
    }
    return 0;
}

static int sip_load_host_from_vault(void) {
    uint8_t tmp[64];
    uint32_t n = secret_read_slot_plain(5u, tmp, 48u);
    int ok = 0;
    if (n > 0u) {
        uint32_t sip = 0u, sport = 5060u;
        int parsed = parse_ipv4_port_ascii(tmp, n, &sip, &sport);
        if (!parsed) {
            int has_colon = 0;
            for (uint32_t i = 0u; i < n; i++) if (tmp[i] == ':') { has_colon = 1; break; }
            if (!has_colon && settings_parse_host_port((const char *)tmp, n, &sip, &sport)) {
                sport = 5060u;
                parsed = 1;
            }
        }
        if (parsed && sip != 0u) {
            g_sip_server_ip     = sip;
            g_sip_server_port   = sport ? sport : 5060u;
            g_sip_server_mac_hi = 0u;
            g_sip_server_mac_lo = 0u;
            ok = 1;
        }
        silo_zero_volatile(tmp, sizeof(tmp));
    }
    return ok;
}

static void vault_hydrate_settings_from_slots(void) {
    if (!g_secret_unlocked) return;
    uint32_t applied = 0u;
    uint8_t tmp[52];

    /* Slot 1: beeper_host (A.B.C.D:PORT) */
    uint32_t n = secret_read_slot_plain(1u, tmp, 48u);
    if (n > 0u) {
        uint32_t nip = 0u, nport = 23373u;
        if (parse_ipv4_port_ascii(tmp, n, &nip, &nport) && nip != 0u) {
            g_beeper_direct_ip     = nip;
            g_beeper_direct_port   = nport ? nport : 23373u;
            g_beeper_proxy_ip      = nip;
            g_beeper_direct_mac_hi = 0u;
            g_beeper_direct_mac_lo = 0u;
            g_beeper_proxy_mac_hi  = 0u;
            g_beeper_proxy_mac_lo  = 0u;
            applied++;
        }
        silo_zero_volatile(tmp, sizeof(tmp));
    }

    /* Slot pairs (2/3, 8/9, 10/11, 12/13): up to 4 saved Wi-Fi SSIDs (PSKs stay sealed!) */
    vault_clear_saved_wifi_cache();
    for (uint32_t i = 0u; i < 4u; i++) {
        uint32_t pair = silo_secret_wifi_slot_pair(i);
        uint32_t s_slot = pair & 0xFFu;
        if (s_slot >= 16u) continue;
        n = secret_read_slot_plain(s_slot, tmp, 32u);
        if (n > 0u) {
            for (uint32_t k = 0u; k < n; k++) g_saved_wifi_ssids[i][k] = (char)tmp[k];
            g_saved_wifi_ssids[i][n]  = '\0';
            g_saved_wifi_ssid_lens[i] = n;
            g_saved_wifi_mask |= (1u << i);
            if (!g_saved_wifi_ready) {
                for (uint32_t k = 0u; k < n; k++) g_saved_wifi_ssid[k] = (char)tmp[k];
                g_saved_wifi_ssid[n]  = '\0';
                g_saved_wifi_ssid_len = n;
                g_saved_wifi_ready    = 1u;
            }
            applied++;
            silo_zero_volatile(tmp, sizeof(tmp));
        }
    }

    /* Slot 4: cam_cfg ("rot=R ev=E grid=G sens=S") */
    n = secret_read_slot_plain(4u, tmp, 48u);
    if (n > 0u) {
        uint32_t v = 0u;
        if (vlt_parse_kv_digit(tmp, n, "rot=", &v))  g_cam_rot_mode   = v & 3u;
        if (vlt_parse_kv_digit(tmp, n, "ev=", &v) && v <= 4u) g_cam_ev_step = v;
        if (vlt_parse_kv_digit(tmp, n, "grid=", &v)) g_cam_grid_on    = v ? 1u : 0u;
        if (vlt_parse_kv_digit(tmp, n, "sens=", &v)) g_cam_sensor_sel = v ? 1u : 0u;
        if (g_cam_live_on && !g_hw.is_qemu_virt && g_cam_sensor_sel == 1u) cam_apply_ev_step(g_cam_ev_step);
        applied++;
        silo_zero_volatile(tmp, sizeof(tmp));
    }

    /* Slot 5: sip_host (A.B.C.D[:PORT], default 5060) */
    if (sip_load_host_from_vault()) applied++;

    char m[64];
    uint32_t p = vlt_copy_str(m, sizeof(m), 0u, "APPLIED ");
    p = vlt_append_u32(m, sizeof(m), p, applied);
    (void)vlt_copy_str(m, sizeof(m), p, " VAULT SETTING(S)");
    vault_set_msg(m);
}

static void vault_draw_locked_ufs_badge(void) {
    char b[28];
    uint32_t cnt = 0u;
    for (uint32_t s = 0u; s < 16u; s++) {
        if (g_secret_occ_mask & (uint16_t)(1u << s)) cnt++;
    }
    uint32_t p = vlt_copy_str(b, sizeof(b), 0u, "UFS:");
    p = vlt_copy_str(b, sizeof(b), p, g_ufs_store_ready ? g_ufs_store_part : "RAM");
    p = vlt_copy_str(b, sizeof(b), p, " ");
    p = vlt_append_u32(b, sizeof(b), p, cnt);
    (void)vlt_copy_str(b, sizeof(b), p, " SLOTS");
    fb_draw_str_scaled(744u, 508u, b, 3u, g_ufs_store_loaded ? FB_GREEN : FB_CYAN, 0xFF10192Bu);
}

static int vault_change_pin_reencrypt(uint64_t new_pp, uint64_t new_pl, uint64_t gpt_b3) {
    if (!g_secret_unlocked || new_pl < 4ULL || new_pl > 8ULL) return 0;
    uint8_t  pts[16][48];
    char     lbls[16][17];
    uint32_t lens[16];
    uint8_t  occ[16];
    for (uint32_t s = 0u; s < 16u; s++) {
        occ[s]  = 0u;
        lens[s] = 0u;
        silo_zero_volatile((volatile uint8_t *)pts[s], 48u);
        silo_zero_volatile((volatile uint8_t *)lbls[s], 17u);
        if (g_secret_occ_mask & (uint16_t)(1u << s)) {
            uint32_t pn = secret_read_slot_plain(s, pts[s], 48u);
            uint32_t ll = 0u;
            for (uint32_t c = 0u; c < 16u; c++) {
                uint8_t ch = g_secret_slots[s][12u + c];
                if (ch == 0u) break;
                lbls[s][ll++] = (char)ch;
            }
            lbls[s][ll] = '\0';
            if (ll == 0u) (void)vlt_copy_str(lbls[s], 17u, 0u, vault_default_slot_label(s));
            lens[s] = pn;
            occ[s]  = 1u;
        }
    }

    uint64_t old_pp = g_secret_pin_packed;
    uint64_t old_pl = g_secret_pin_len;
    uint64_t new_fp = silo_secret_kdf_fingerprint(new_pp, new_pl);
    if ((new_fp >> 32) != 1ULL) {
        for (uint32_t s = 0u; s < 16u; s++) silo_zero_volatile((volatile uint8_t *)pts[s], 48u);
        return 0;
    }

    g_secret_pin_packed = new_pp;
    g_secret_pin_len    = new_pl;
    g_secret_fp32       = (uint32_t)(new_fp & 0xFFFFFFFFULL);
    int all_ok = 1;
    for (uint32_t s = 0u; s < 16u; s++) {
        if (occ[s]) {
            if (!secret_put_slot_internal(s, lbls[s], pts[s], lens[s], 0)) {
                all_ok = 0;
                break;
            }
        }
    }
    for (uint32_t s = 0u; s < 16u; s++) {
        silo_zero_volatile((volatile uint8_t *)pts[s], 48u);
        silo_zero_volatile((volatile uint8_t *)lbls[s], 17u);
    }
    if (!all_ok) {
        g_secret_pin_packed = old_pp;
        g_secret_pin_len    = old_pl;
        return 0;
    }

    uint64_t cnt = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    g_vault_hw_salt        = gpt_b3 ^ (g_secret_nonce_ctr << 13) ^ (cnt << 7);
    g_vault_pin_rounds     = SILO_PIN_ROUNDS;
    g_vault_pin_verifier   = vault_compute_pin_verifier(new_pp, new_pl, g_vault_hw_salt, SILO_PIN_ROUNDS);
    g_vault_custom_pin_set = 1u;
    if (g_ufs_store_ready && !g_hw.is_qemu_virt) {
        if (!silo_ufs_store_save()) return 0;
    }
    vault_set_msg("CUSTOM PIN SAVED (64-RND)");
    return 1;
}

static void vault_draw_unlocked_ui(uint32_t kbd_mode, uint32_t prev_key) {
    (void)silo_shell_draw_app_bg();

    /* Top header card (x=40..1304, y=286..426) */
    fb_fill_rect(40u, 286u, 1264u, 140u, FB_GREEN);
    fb_fill_rect(43u, 289u, 1258u, 134u, 0xFF10192Bu);
    fb_draw_str_scaled(60u, 300u, "VAULT UNLOCKED", 3u, FB_GREEN, 0xFF10192Bu);

    char fpb[20];
    uint32_t p = vlt_copy_str(fpb, sizeof(fpb), 0u, "FP:0x");
    (void)vlt_append_hex32(fpb, sizeof(fpb), p, g_secret_fp32);
    fb_draw_str_scaled(428u, 300u, fpb, 3u, FB_CYAN, 0xFF10192Bu);

    char ufsb[28];
    p = vlt_copy_str(ufsb, sizeof(ufsb), 0u, "UFS:");
    if (g_ufs_store_ready) {
        p = vlt_copy_str(ufsb, sizeof(ufsb), p, g_ufs_store_part);
        p = vlt_copy_str(ufsb, sizeof(ufsb), p, " SEQ=");
        (void)vlt_append_u32(ufsb, sizeof(ufsb), p, g_ufs_store_seq);
    } else {
        (void)vlt_copy_str(ufsb, sizeof(ufsb), p, "RAM ONLY");
    }
    fb_draw_str_scaled(804u, 300u, ufsb, 3u, g_ufs_store_ready ? FB_GREEN : FB_AMBER, 0xFF10192Bu);

    char msg_short[38];
    uint32_t ml = 0u;
    while (g_vault_ui_msg[ml] != '\0' && ml < 36u) { msg_short[ml] = g_vault_ui_msg[ml]; ml++; }
    msg_short[ml] = '\0';
    fb_draw_str_scaled(60u, 368u, msg_short, 2u, 0xFF9FB2C9u, 0xFF10192Bu);

    settings_draw_pill(504u,  344u, 168u, 68u, g_vault_ui_page ? "S8-15>" : "S0-7 >", 2u, 0xFF1A2540u, FB_CYAN, FB_CYAN);
    settings_draw_pill(688u,  344u, 224u, 68u, "SAVE UFS", 3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);
    settings_draw_pill(928u,  344u, 172u, 68u, "APPLY",    3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    settings_draw_pill(1116u, 344u, 168u, 68u, "HARD LK",  2u, 0xFF381218u, FB_RED,   FB_RED);

    /* 8 encrypted slot rows for active page (0=S0..S7, 1=S8..S15; y = 446 + row*144, h = 132) */
    uint32_t sbase = g_vault_ui_page ? 8u : 0u;
    for (uint32_t row = 0u; row < 8u; row++) {
        uint32_t s = sbase + row;
        uint32_t ry = 446u + row * 144u;
        int occ = (g_secret_occ_mask & (uint16_t)(1u << s)) != 0u;
        int rev = (g_vault_reveal_slot == s);
        uint32_t bg = occ ? 0xFF152238u : 0xFF0D1422u;
        uint32_t bd = rev ? FB_AMBER : (occ ? 0xFF2B4A6Fu : 0xFF1E2B40u);
        fb_fill_rect(40u, ry, 1264u, 132u, bd);
        fb_fill_rect(43u, ry + 3u, 1258u, 126u, bg);

        char lbl[20];
        uint32_t ll = 0u;
        if (occ) {
            for (uint32_t c = 0u; c < 16u; c++) {
                uint8_t ch = g_secret_slots[s][12u + c];
                if (ch == 0u) break;
                lbl[ll++] = (ch >= 32u && ch <= 126u) ? (char)ch : '?';
            }
        }
        if (ll == 0u) (void)vlt_copy_str(lbl, sizeof(lbl), 0u, vault_default_slot_label(s));
        else lbl[ll] = '\0';

        char top[28];
        p = vlt_copy_str(top, sizeof(top), 0u, "S");
        p = vlt_append_u32(top, sizeof(top), p, s);
        p = vlt_copy_str(top, sizeof(top), p, " ");
        (void)vlt_copy_str(top, sizeof(top), p, lbl);
        fb_draw_str_scaled(60u, ry + 20u, top, 3u, occ ? FB_WHITE : 0xFF7D93B0u, bg);

        if (rev) {
            char val[44];
            uint32_t vl = 0u;
            while (g_vault_reveal_buf[vl] != '\0' && vl < 42u) { val[vl] = g_vault_reveal_buf[vl]; vl++; }
            val[vl] = '\0';
            fb_draw_str_scaled(60u, ry + 76u, val, 2u, FB_AMBER, bg);
        } else if (occ) {
            char sub[28];
            uint32_t ptlen = g_secret_slots[s][3] & 0x3Fu;
            p = vlt_copy_str(sub, sizeof(sub), 0u, "SEALED ");
            p = vlt_append_u32(sub, sizeof(sub), p, ptlen);
            (void)vlt_copy_str(sub, sizeof(sub), p, " B");
            fb_draw_str_scaled(60u, ry + 76u, sub, 2u, FB_GREEN, bg);
        } else {
            fb_draw_str_scaled(60u, ry + 76u, "EMPTY", 2u, 0xFF566882u, bg);
        }

        settings_draw_pill(776u,  ry + 28u, 168u, 76u, rev ? "HIDE" : "VIEW", 3u,
                           rev ? 0xFF33280Eu : (occ ? 0xFF0D2E38u : 0xFF0F172Au),
                           rev ? FB_AMBER    : (occ ? FB_CYAN     : 0xFF475569u),
                           rev ? FB_AMBER    : (occ ? FB_CYAN     : 0xFF273449u));
        settings_draw_pill(960u,  ry + 28u, 168u, 76u, "EDIT", 3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);
        settings_draw_pill(1144u, ry + 28u, 140u, 76u, "DEL",  3u,
                           occ ? 0xFF381218u : 0xFF0F172Au,
                           occ ? FB_RED      : 0xFF475569u,
                           occ ? FB_RED      : 0xFF273449u);
    }

    if (g_vault_edit_slot <= 16u) {
        fb_fill_rect(0u, 1650u, g_hw.fb_width, 2736u - 1650u, 0xFF0A101Du);
        char ehdr[40];
        if (g_vault_edit_slot == 16u) {
            (void)vlt_copy_str(ehdr, sizeof(ehdr), 0u, "SET NEW PIN (4-8 DIGITS)");
        } else {
            p = vlt_copy_str(ehdr, sizeof(ehdr), 0u, "EDIT S");
            p = vlt_append_u32(ehdr, sizeof(ehdr), p, g_vault_edit_slot);
            p = vlt_copy_str(ehdr, sizeof(ehdr), p, " (");
            p = vlt_copy_str(ehdr, sizeof(ehdr), p, vault_default_slot_label(g_vault_edit_slot));
            (void)vlt_copy_str(ehdr, sizeof(ehdr), p, ")");
        }
        fb_draw_str_scaled(60u, 1678u, ehdr, 3u, FB_AMBER, 0xFF0A101Du);
        settings_draw_pill(1084u, 1658u, 200u, 62u, "CANCEL", 3u, 0xFF381218u, FB_RED, FB_RED);

        fb_fill_rect(40u, 1732u, 1264u, 112u, 0xFF10192Bu);
        fb_fill_rect(40u, 1732u, 1264u, 3u, FB_GREEN);
        fb_fill_rect(40u, 1841u, 1264u, 3u, FB_GREEN);
        fb_fill_rect(40u, 1732u, 3u, 112u, FB_GREEN);
        fb_fill_rect(1301u, 1732u, 3u, 112u, FB_GREEN);
        char disp[56];
        uint32_t sn = g_vault_edit_len;
        if (sn > 46u) sn = 46u;
        uint32_t st = (g_vault_edit_len > sn) ? (g_vault_edit_len - sn) : 0u;
        for (uint32_t i = 0u; i < sn; i++) {
            disp[i] = (g_vault_edit_slot == 16u) ? '*' : g_vault_edit_buf[st + i];
        }
        disp[sn] = '_';
        disp[sn + 1u] = '\0';
        fb_draw_str_scaled(64u, 1776u, disp, 3u, FB_WHITE, 0xFF10192Bu);
        (void)silo_kbd_draw(kbd_mode, prev_key);
    } else {
        fb_fill_rect(40u, 1664u, 1264u, 286u, 0xFF10192Bu);
        fb_fill_rect(40u, 1664u, 1264u, 3u, 0xFF23344Eu);
        fb_fill_rect(40u, 1947u, 1264u, 3u, 0xFF23344Eu);
        char mshort[34];
        uint32_t msl = 0u;
        while (g_vault_ui_msg[msl] != '\0' && msl < 30u) { mshort[msl] = g_vault_ui_msg[msl]; msl++; }
        mshort[msl] = '\0';
        fb_draw_str_scaled(64u, 1692u, mshort, 3u, FB_CYAN, 0xFF10192Bu);
        char ub[64];
        p = vlt_copy_str(ub, sizeof(ub), 0u, "V3: ");
        p = vlt_copy_str(ub, sizeof(ub), p, g_ufs_store_part);
        if (g_ufs_store_ready) {
            p = vlt_copy_str(ub, sizeof(ub), p, " S=");
            p = vlt_append_u32(ub, sizeof(ub), p, g_ufs_store_seq);
            p = vlt_copy_str(ub, sizeof(ub), p, " APN:");
            p = vlt_copy_str(ub, sizeof(ub), p, g_cfg_cell_apn);
            p = vlt_copy_str(ub, sizeof(ub), p, " E=");
            (void)vlt_append_hex32(ub, sizeof(ub), p, g_ufs_store_last_err);
        } else {
            (void)vlt_copy_str(ub, sizeof(ub), p, " (RAM ONLY)");
        }
        fb_draw_str_scaled(64u, 1756u, ub, 2u, 0xFF9FB2C9u, 0xFF10192Bu);
        settings_draw_pill(720u, 1700u, 240u, 96u, "SET PIN", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
        settings_draw_pill(976u, 1700u, 308u, 96u,
                           g_vault_auto_net ? "AUTO-NET: ON" : "AUTO-NET:OFF", 2u,
                           g_vault_auto_net ? 0xFF0A3327u : 0xFF111827u,
                           g_vault_auto_net ? FB_GREEN    : 0xFFCBD5E1u,
                           g_vault_auto_net ? FB_GREEN    : 0xFF334155u);
        /* Row 2: SILOCFG3 persisted radio toggles (y=1836..1920) */
        settings_draw_pill(60u,   1836u, 224u, 84u, g_cfg_wifi_en ? "WIFI:ON" : "WIFI:OFF", 2u,
                           g_cfg_wifi_en ? 0xFF0A3327u : 0xFF111827u,
                           g_cfg_wifi_en ? FB_GREEN : 0xFFCBD5E1u, g_cfg_wifi_en ? FB_GREEN : 0xFF334155u);
        settings_draw_pill(300u,  1836u, 224u, 84u, g_cfg_cell_en ? "CELL:ON" : "CELL:OFF", 2u,
                           g_cfg_cell_en ? 0xFF0A3327u : 0xFF111827u,
                           g_cfg_cell_en ? FB_GREEN : 0xFFCBD5E1u, g_cfg_cell_en ? FB_GREEN : 0xFF334155u);
        settings_draw_pill(540u,  1836u, 224u, 84u, (g_cfg_cell_slot == 0u) ? "SIM:S0" : "SIM:S1", 2u,
                           0xFF0D2E38u, FB_CYAN, FB_CYAN);
        settings_draw_pill(780u,  1836u, 240u, 84u,
                           (g_cfg_cell_pdp == 2u) ? "PDP:V6" : ((g_cfg_cell_pdp == 3u) ? "PDP:V4V6" : "PDP:V4"),
                           2u, 0xFF0D2E38u, FB_CYAN, FB_CYAN);
        settings_draw_pill(1036u, 1836u, 248u, 84u,
                           (g_cfg_cell_rat == 0x000403FEu) ? "RAT:NR+LTE" : "RAT:LTE",
                           2u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
    }
}

static void settings_draw_input_bar(void) {
    if (g_settings_edit_mode == 0u) {
        fb_fill_rect(40u, 1732u, 1264u, 112u, 0xFF10192Bu);
        fb_fill_rect(40u, 1732u, 1264u, 3u, 0xFF23344Eu);
        fb_fill_rect(40u, 1841u, 1264u, 3u, 0xFF23344Eu);
        fb_fill_rect(40u, 1732u, 3u, 112u, 0xFF23344Eu);
        fb_fill_rect(1301u, 1732u, 3u, 112u, 0xFF23344Eu);
        fb_draw_str_scaled(64u, 1776u, g_settings_msg, 3u, FB_CYAN, 0xFF10192Bu);
        return;
    }
    /* Prompt strip + CANCEL + SHOW/HIDE above input bar (y = 1656..1722) */
    fb_fill_rect(0u, 1656u, g_hw.fb_width, 198u, 0xFF0A101Du);
    char hdr[64];
    uint32_t p = 0u;
    if (g_settings_edit_mode == 1u) {
        p = settings_append_str(hdr, sizeof(hdr), p, "PASS: ");
        p = settings_append_str(hdr, sizeof(hdr), p, g_settings_target_ssid);
    } else if (g_settings_edit_mode == 2u) {
        p = settings_append_str(hdr, sizeof(hdr), p, "ENTER WIFI SSID:");
    } else {
        p = settings_append_str(hdr, sizeof(hdr), p, "BEEPER IP:PORT:");
    }
    fb_draw_str_scaled(48u, 1676u, hdr, 3u, FB_AMBER, 0xFF0A101Du);
    settings_draw_pill(872u, 1658u, 200u, 62u, "CANCEL", 3u, 0xFF381218u, FB_RED, FB_RED);
    if (g_settings_edit_mode == 1u) {
        settings_draw_pill(1088u, 1658u, 216u, 62u, g_settings_pass_hide ? "SHOW" : "HIDE",
                           3u, 0xFF0D2E38u, FB_CYAN, FB_CYAN);
    }
    /* Active text entry box (y = 1732..1844) */
    fb_fill_rect(40u, 1732u, 1264u, 112u, 0xFF10192Bu);
    fb_fill_rect(40u, 1732u, 1264u, 3u, FB_GREEN);
    fb_fill_rect(40u, 1841u, 1264u, 3u, FB_GREEN);
    fb_fill_rect(40u, 1732u, 3u, 112u, FB_GREEN);
    fb_fill_rect(1301u, 1732u, 3u, 112u, FB_GREEN);
    char disp[68];
    uint32_t show_n = g_settings_input_len;
    if (show_n > 36u) show_n = 36u;
    uint32_t start = (g_settings_input_len > show_n) ? (g_settings_input_len - show_n) : 0u;
    for (uint32_t i = 0u; i < show_n; i++) {
        disp[i] = (g_settings_edit_mode == 1u && g_settings_pass_hide) ? '*' : g_settings_input[start + i];
    }
    disp[show_n] = '_';
    disp[show_n + 1u] = '\0';
    fb_draw_str_scaled(64u, 1772u, disp, 4u, FB_WHITE, 0xFF10192Bu);
}

static void shield_wifi_pins_off(void) {
    if (g_hw.is_qemu_virt) return;
    /* Pull WL_REG_ON (gph3-4) and PCIE1_PERST# (gph3-0) LOW without touching UFS or other pins. */
    uint32_t v = el2_probe_read32(0x13040004ULL);
    if (v != 0xDEADFA17u) {
        *(volatile uint32_t *)(uintptr_t)0x13040004ULL = v & ~0x11u;
    }
    g_wifi_booted = 0u;
    g_wifi_dhcp_ip = 0u;
    g_wifi_flow_created[0] = 0u;
    g_s2mpu_wifi_state = 1u;
}

static void shield_emit_sf01_forensic(uint32_t offender, uint32_t act, uint64_t poll, uint32_t is_tripwire) {
    if (g_cfg_dev_trap != 1u || !g_usb_online || g_hw.is_qemu_virt) return;
    uint8_t rec[128];
    for (uint32_t i = 0u; i < 128u; i++) rec[i] = 0u;
    uint64_t cnt = 0ULL;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(cnt));
    uint32_t first_fw  = (uint32_t)((poll >> 8) & 7ULL);
    uint32_t first_vid = (uint32_t)((poll >> 12) & 7ULL);
    uint32_t ispfe_on  = (uint32_t)((poll >> 15) & 1ULL);
    uint32_t finfo     = (uint32_t)(poll >> 32);
    uint64_t fpa       = (first_fw < 5u) ? silo_shield_read_fault_pa(first_fw, first_vid) : 0ULL;
    uint32_t flags = (g_cfg_lockdown ? 1u : 0u) | (g_cfg_airplane ? 2u : 0u)
                   | (1u << 2) | (is_tripwire ? (1u << 3) : 0u) | (ispfe_on ? (1u << 4) : 0u);
    le32_write_buf(&rec[0], 0x31304653u); /* "SF01" */
    rec[4] = 1u; rec[5] = 0u;
    rec[6] = (uint8_t)(flags & 0xFFu); rec[7] = 0u;
    le32_write_buf(&rec[8], offender);
    le32_write_buf(&rec[12], act);
    for (uint32_t i = 0u; i < 8u; i++) {
        rec[16u + i] = (uint8_t)((cnt >> (i * 8u)) & 0xFFu);
        rec[24u + i] = (uint8_t)((poll >> (i * 8u)) & 0xFFu);
        rec[32u + i] = (uint8_t)((fpa >> (i * 8u)) & 0xFFu);
        rec[48u + i] = (uint8_t)((g_shield_text_acc >> (i * 8u)) & 0xFFu);
        rec[56u + i] = (uint8_t)((g_shield_text_golden >> (i * 8u)) & 0xFFu);
    }
    le32_write_buf(&rec[40], finfo);
    le32_write_buf(&rec[44], g_shield_canary_bad_mask);
    le32_write_buf(&rec[64], g_shield_canary_checks);
    le32_write_buf(&rec[68], g_shield_text_checks);
    le32_write_buf(&rec[72], g_shield_blocked_ch_id);
    uint64_t csum = silo_shield_hash_chunk(0ULL, (uint64_t)(uintptr_t)rec, 0u, 30u);
    for (uint32_t i = 0u; i < 8u; i++) rec[120u + i] = (uint8_t)((csum >> (i * 8u)) & 0xFFu);
    for (uint32_t i = 0u; i < 128u; i++) usb_ring_push((char)rec[i]);
    usb_flush_tx_ms(30u);
}

static void shield_apply_wifi(int on) {
    g_cfg_wifi_en = on ? 1u : 0u;
    if (!on) {
        shield_wifi_pins_off();
    } else {
        g_s2mpu_wifi_state = 2u;
    }
    settings_save_cfg3(on ? "WIFI ON" : "WIFI OFF");
}

static void shield_apply_cellular(int on) {
    g_cfg_cell_en = on ? 1u : 0u;
    if (!on) {
        g_cell_data_up = 0u;
        if (!g_hw.is_qemu_virt) {
            (void)silo_modem_power_off_s5400();
            (void)silo_s2mpu_lockdown_deny_all(0x12090000ULL);
        }
        g_s2mpu_modem_state = 1u;
    } else {
        g_s2mpu_modem_state = 2u;
    }
    settings_save_cfg3(on ? "CELL ON" : "CELL OFF");
}

static void shield_apply_airplane(int on) {
    /* Independent from Lockdown! Never modifies g_cfg_lockdown or g_cfg_wifi_en / g_cfg_cell_en. */
    g_cfg_airplane = on ? 1u : 0u;
    if (on) {
        g_cell_data_up = 0u;
        if (!g_hw.is_qemu_virt) {
            (void)silo_modem_power_off_s5400();
            (void)silo_s2mpu_lockdown_deny_all(0x12090000ULL);
            shield_wifi_pins_off();
            (void)silo_bt_power_off();
            (void)silo_cam_csis_power_off();
            (void)silo_cam_hw_power_off();
            if ((el2_probe_read32(0x15462484ULL) & 1u) != 0u) {
                (void)silo_s2mpu_lockdown_deny_all(0x1C140000ULL);
                g_s2mpu_cam_state = 1u;
            }
        }
        g_s2mpu_modem_state = 1u;
        g_s2mpu_wifi_state  = 1u;
    }
    settings_save_cfg3(on ? "AIRPLANE ON" : "AIRPLANE OFF");
}

static void shield_apply_lockdown(int on) {
    /* Independent from Airplane! Never modifies g_cfg_airplane / g_cfg_wifi_en / g_cfg_cell_en. */
    g_cfg_lockdown = on ? 1u : 0u;
    if (on && !g_hw.is_qemu_virt && silo_shield_bt_hard_off(g_cfg_airplane, g_cfg_lockdown)) {
        (void)silo_bt_power_off();
    }
    settings_save_cfg3(on ? "LOCKDOWN ON" : "LOCKDOWN OFF");
}

static void shield_apply_dev_usb_trap(int on) {
    g_cfg_dev_trap = on ? 1u : 0u;
    settings_save_cfg3(on ? "DEV TRAP ON" : "DEV TRAP OFF");
}

static void shield_execute_plan(uint32_t offender, uint64_t poll, uint32_t is_tripwire) {
    uint32_t act = silo_shield_isolation_plan(offender, g_cfg_lockdown, g_cfg_dev_trap);
    if (act == 0u) return;
    g_shield_trip_count++;
    g_shield_last_trip_code = (offender & 0xFFFFu) | ((act & 0xFFFFu) << 16);
    if (act & 0x40000u) shield_emit_sf01_forensic(offender, act, poll, is_tripwire);
    if (act & 0x10000u) vault_hard_lock_zeroize();
    if (!g_hw.is_qemu_virt) {
        if (act & 0x00100u) (void)silo_modem_power_off_s5400();
        if (act & 0x00200u) shield_wifi_pins_off();
        if (act & 0x00400u) (void)silo_bt_power_off();
        if (act & 0x00800u) { (void)silo_cam_csis_power_off(); (void)silo_cam_hw_power_off(); }
        if (act & 0x00001u) { (void)silo_s2mpu_lockdown_deny_all(0x12090000ULL); g_s2mpu_modem_state = 1u; }
        if (act & 0x00002u) { (void)silo_s2mpu_lockdown_deny_all(0x131F0000ULL); g_s2mpu_wifi_state  = 1u; }
        if ((act & 0x00004u) && (el2_probe_read32(0x15462484ULL) & 1u) != 0u) {
            (void)silo_s2mpu_lockdown_deny_all(0x1C140000ULL);
            g_s2mpu_cam_state = 1u;
        }
        if ((act & 0x00008u) && g_cfg_dev_trap != 1u) {
            (void)silo_s2mpu_lockdown_deny_all(0x11070000ULL);
            g_s2mpu_usb_state = 1u;
        }
    }
    if (act & 0x20000u) g_shield_tripped = 1u;
    if ((act & 0x80000u) && !g_hw.is_qemu_virt) {
        (void)silo_settings_draw_sec_dev(SILO_SET_F_LOCKDOWN | SILO_SET_F_TRIPPED,
            (g_s2mpu_modem_state & 3u) | ((g_s2mpu_wifi_state & 3u) << 2) |
            ((g_s2mpu_cam_state & 3u) << 4) | ((g_s2mpu_usb_state & 3u) << 6) |
            ((g_s2mpu_disp_state & 3u) << 8),
            g_shield_canary_checks, g_shield_text_checks,
            g_shield_trip_count, g_shield_last_trip_code, 0xFFu);
        fb_flush_rows(276u, 2456u);
        for (;;) __asm__ __volatile__("wfe");
    }
}

static void shield_init_boot(uint64_t seed_salt) {
    uint64_t cnt = 0ULL;
    __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(cnt));
    g_shield_seed = cnt ^ seed_salt ^ 0x51105A1E1D2026ULL;
    if (g_shield_seed == 0ULL) g_shield_seed = 0x51105A1E1D2026ULL;
    uint32_t nz = silo_shield_canary_zone_count();
    if (nz > 9u) nz = 9u;
    for (uint32_t z = 0u; z < nz; z++) {
        g_shield_canaries[z] = silo_shield_canary_expected(g_shield_seed, z);
    }
    uint64_t t_start = (uint64_t)(uintptr_t)_image_start + 0x40ULL;
    uint64_t t_end   = (uint64_t)(uintptr_t)_rela_start;
    g_shield_text_word_total = (t_end > t_start) ? (uint32_t)((t_end - t_start) / 4ULL) : 0u;
    g_shield_text_word_idx   = 0u;
    g_shield_text_acc        = silo_shield_hash_init(g_shield_seed);
    g_shield_text_golden     = (g_shield_text_word_total > 0u)
        ? silo_shield_hash_chunk(g_shield_text_acc, t_start, 0u, g_shield_text_word_total)
        : g_shield_text_acc;
}

static void shield_poll_tick(int * ui_need_redraw) {
    if (g_hw.is_qemu_virt || g_shield_seed == 0ULL || g_cfg_lockdown == 0u) return;
    uint32_t off = 0u;
    uint64_t poll = silo_shield_poll_all_s2mpu();
    off |= (uint32_t)(poll & 0x1Fu);
    uint32_t bad = 0u;
    for (uint32_t z = 0u; z < 9u; z++) {
        if (!silo_shield_canary_verify(g_shield_seed, z, g_shield_canaries[z])) bad |= (1u << z);
    }
    g_shield_canary_checks++;
    if (bad != 0u) {
        g_shield_canary_bad_mask = bad;
        off |= 0x20u;
    }
    if (g_shield_text_word_total > 0u) {
        uint64_t t_start = (uint64_t)(uintptr_t)_image_start + 0x40ULL;
        uint32_t take = g_shield_text_word_total - g_shield_text_word_idx;
        if (take > 64u) take = 64u;
        g_shield_text_acc = silo_shield_hash_chunk(g_shield_text_acc, t_start, g_shield_text_word_idx, take);
        g_shield_text_word_idx += take;
        if (g_shield_text_word_idx >= g_shield_text_word_total) {
            g_shield_text_checks++;
            if (!silo_shield_hash_verify(g_shield_text_acc, g_shield_text_golden)) off |= 0x40u;
            g_shield_text_word_idx = 0u;
            g_shield_text_acc = silo_shield_hash_init(g_shield_seed);
        }
    }
    if (off != 0u) {
        shield_execute_plan(off, poll, 0u);
        if (ui_need_redraw) *ui_need_redraw = 1;
    }
}

static uint32_t shield_current_ui_flags(void) {
    uint32_t f = 0u;
    if (g_cfg_airplane)    f |= SILO_SET_F_AIRPLANE;
    if (g_cfg_wifi_en)     f |= SILO_SET_F_WIFI;
    if (g_cfg_cell_en)     f |= SILO_SET_F_CELL;
    if (g_cfg_lockdown)    f |= SILO_SET_F_LOCKDOWN;
    if (g_shield_tripped)  f |= SILO_SET_F_TRIPPED;
    if (g_cfg_dev_trap)    f |= SILO_SET_F_DEV_USB;
    if (g_secret_unlocked) f |= SILO_SET_F_VAULT_OPN;
    return f;
}

static uint32_t shield_pack_s2mpu_states(void) {
    return ((g_s2mpu_modem_state & 3u) << 0) |
           ((g_s2mpu_wifi_state  & 3u) << 2) |
           ((g_s2mpu_cam_state   & 3u) << 4) |
           ((g_s2mpu_usb_state   & 3u) << 6) |
           ((g_s2mpu_disp_state  & 3u) << 8);
}

static void shield_run_tripwire_self_test(void) {
    uint32_t tw = silo_shield_tripwire_mask(g_cfg_dev_trap);
    if (tw == 0u) return;
    shield_execute_plan(tw, silo_shield_poll_all_s2mpu(), 1u);
}

static void wifi_rejoin_saved_if_unassoc(void) {
    if (g_cfg_airplane || !g_cfg_wifi_en || !g_wifi_booted || !g_secret_unlocked || g_saved_wifi_mask == 0u) return;
    uint8_t bb[16]; memset(bb, 0, sizeof(bb));
    uint32_t bl = 0u; int32_t bst = 0;
    if (wifi_msgbuf_ioctl_raw(23u, 0, 0u, 6u, 400u, bb, 16u, &bl, &bst) == 1 && bl >= 6u) {
        if ((bb[0] | bb[1] | bb[2] | bb[3] | bb[4] | bb[5]) != 0u) return;
    }
    uint32_t prof = 0xFFu;
    for (uint32_t s = 0u; s < 4u; s++) {
        if (g_saved_wifi_mask & (1u << s)) { prof = s; break; }
    }
    if (prof >= 4u) return;
    uint32_t pair = silo_secret_wifi_slot_pair(prof);
    uint32_t p_slot = (pair >> 8) & 0xFFu;
    uint8_t psk_tmp[64];
    uint32_t plen = (p_slot < 16u) ? secret_read_slot_plain(p_slot, psk_tmp, 48u) : 0u;
    uint32_t smask = 0u, jst = 0u, lst = 0u; int32_t ferr = 0;
    usb_push_str("WIFI REJOIN: saved slot="); usb_push_dec((uint64_t)prof); usb_push_str("\n");
    int ok = wifi_join_direct((const uint8_t *)g_saved_wifi_ssids[prof],
                              g_saved_wifi_ssid_lens[prof],
                              plen ? psk_tmp : 0, plen,
                              &smask, &jst, &lst, &ferr);
    silo_zero_volatile(psk_tmp, sizeof(psk_tmp));
    if (ok) {
        g_wifi_d2h_rx_ridx = wifi_read_d2h_widx(2u);
        g_wifi_d2h_tx_ridx = wifi_read_d2h_widx(1u);
        g_wifi_dhcp_ip = 0u;
        wifi_run_dhcp_and_ping();
    }
}

static void settings_draw(uint32_t s2mpu_mode, uint64_t modem_word,
                          uint32_t kbd_mode, uint32_t prev_key) {
    (void)silo_shell_draw_app_bg();

    /* Header strip (y = 286..364) */
    settings_draw_pill(40u, 286u, 280u, 78u, "< RADIO", 3u, 0xFF0D2E38u, FB_CYAN, FB_CYAN);
    fb_draw_str_scaled(452u, 308u, "SILO SETTINGS", 4u, FB_WHITE, 0xFF0A101Du);
    settings_draw_pill(960u, 286u, 344u, 78u, "HW CHIPS >", 3u, 0xFF0E2A20u, FB_GREEN, FB_GREEN);

    /* Section 1: Wi-Fi 7 Status & AP Picker Card (y = 384..1250) */
    fb_fill_rect(40u, 384u, 1264u, 866u, 0xFF10192Bu);
    fb_fill_rect(40u, 384u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 1247u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 384u, 3u, 866u, 0xFF23344Eu);
    fb_fill_rect(1301u, 384u, 3u, 866u, 0xFF23344Eu);

    char line1[64];
    uint32_t p = 0u;
    p = settings_append_str(line1, sizeof(line1), p, "WIFI 7: ");
    if (g_wifi_dhcp_ip != 0u) {
        p = settings_append_str(line1, sizeof(line1), p, "ONLINE ");
        if (g_wifi_cur_ssid_len > 0u) p = settings_append_str(line1, sizeof(line1), p, g_wifi_cur_ssid);
    } else if (g_wifi_booted) {
        p = settings_append_str(line1, sizeof(line1), p, "BOOTED (NOT JOINED)");
    } else {
        p = settings_append_str(line1, sizeof(line1), p, "OFF (TAP BOOT & SCAN)");
    }
    fb_draw_str_scaled(64u, 404u, line1, 3u, (g_wifi_dhcp_ip ? FB_GREEN : (g_wifi_booted ? FB_CYAN : FB_AMBER)), 0xFF10192Bu);

    char line2[72];
    p = 0u;
    p = settings_append_str(line2, sizeof(line2), p, "IP: ");
    if (g_wifi_dhcp_ip != 0u) p = settings_append_ipv4(line2, sizeof(line2), p, g_wifi_dhcp_ip);
    else p = settings_append_str(line2, sizeof(line2), p, "--");
    p = settings_append_str(line2, sizeof(line2), p, "  GW: ");
    if (g_wifi_gw_ip != 0u) p = settings_append_ipv4(line2, sizeof(line2), p, g_wifi_gw_ip);
    else p = settings_append_str(line2, sizeof(line2), p, "--");
    fb_draw_str_scaled(64u, 456u, line2, 3u, FB_WHITE, 0xFF10192Bu);
    if (g_saved_wifi_ready != 0u) {
        settings_draw_pill(960u, 408u, 324u, 72u, "JOIN SAVED", 3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);
    }

    /* Wi-Fi action buttons (y = 516..604) */
    settings_draw_pill(60u,  516u, 392u, 88u, "BOOT & SCAN", 3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);
    settings_draw_pill(472u, 516u, 392u, 88u, "MANUAL SSID", 3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    settings_draw_pill(884u, 516u, 400u, 88u, "DHCP RENEW",  3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);

    /* 5 Tappable AP Rows (y = 628..1228, height 108, stride 120) */
    if (g_wifi_ap_cnt == 0u) {
        fb_draw_str_scaled(64u, 720u, "NO NETWORKS SCANNED YET.", 3u, 0xFF7D93B0u, 0xFF10192Bu);
        fb_draw_str_scaled(64u, 772u, "TAP [BOOT & SCAN] OR [MANUAL SSID].", 3u, 0xFF7D93B0u, 0xFF10192Bu);
    } else {
        uint32_t show = (g_wifi_ap_cnt < 5u) ? g_wifi_ap_cnt : 5u;
        for (uint32_t i = 0u; i < show; i++) {
            uint32_t ry = 628u + i * 120u;
            int is_cur = (g_wifi_cur_ssid_len > 0u && g_wifi_cur_ssid_len == g_wifi_aps[i].ssid_len);
            if (is_cur) {
                for (uint32_t k = 0u; k < g_wifi_cur_ssid_len; k++) {
                    if (g_wifi_cur_ssid[k] != g_wifi_aps[i].ssid[k]) { is_cur = 0; break; }
                }
            }
            uint32_t bg = is_cur ? 0xFF0A3327u : 0xFF152238u;
            uint32_t bd = is_cur ? FB_GREEN : 0xFF2B4163u;
            fb_fill_rect(60u, ry, 1224u, 108u, bd);
            fb_fill_rect(63u, ry + 3u, 1218u, 102u, bg);
            char sname[24];
            uint32_t sn = g_wifi_aps[i].ssid_len;
            if (sn > 22u) sn = 22u;
            for (uint32_t k = 0u; k < sn; k++) sname[k] = g_wifi_aps[i].ssid[k];
            sname[sn] = '\0';
            fb_draw_str_scaled(84u, ry + 20u, sname, 4u, FB_WHITE, bg);
            char meta[48];
            p = 0u;
            p = settings_append_str(meta, sizeof(meta), p, "CH ");
            p = settings_append_u32(meta, sizeof(meta), p, (uint32_t)g_wifi_aps[i].ch);
            p = settings_append_str(meta, sizeof(meta), p, "  ");
            p = settings_append_i32(meta, sizeof(meta), p, (int32_t)g_wifi_aps[i].rssi);
            p = settings_append_str(meta, sizeof(meta), p, " dBm  ");
            p = settings_append_str(meta, sizeof(meta), p, (g_wifi_aps[i].rsn != 0u) ? "WPA2" : "OPEN");
            fb_draw_str_scaled(84u, ry + 66u, meta, 3u, (is_cur ? FB_GREEN : FB_CYAN), bg);
            settings_draw_pill(1040u, ry + 18u, 224u, 72u, is_cur ? "JOINED" : "JOIN >",
                               3u, is_cur ? 0xFF0E2A20u : 0xFF0D2E38u,
                               is_cur ? FB_GREEN : FB_CYAN, is_cur ? FB_GREEN : FB_CYAN);
        }
    }

    if (g_settings_edit_mode != 0u) {
        settings_draw_input_bar();
        (void)silo_kbd_draw(kbd_mode, prev_key);
        return;
    }

    /* Section 2: Beeper, 5G Modem & Camera Controls (y = 1272..1708) */
    /* Row A: Beeper Host (y = 1272..1396) */
    fb_fill_rect(40u, 1272u, 1264u, 124u, 0xFF10192Bu);
    fb_fill_rect(40u, 1272u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 1393u, 1264u, 3u, 0xFF23344Eu);
    char bline[48];
    p = 0u;
    p = settings_append_str(bline, sizeof(bline), p, "BEEPER: ");
    uint32_t bip = g_beeper_direct_ip ? g_beeper_direct_ip : g_beeper_proxy_ip;
    uint32_t bpt = g_beeper_direct_port ? g_beeper_direct_port : 23373u;
    if (bip != 0u) {
        p = settings_append_ipv4(bline, sizeof(bline), p, bip);
        p = settings_append_str(bline, sizeof(bline), p, ":");
        p = settings_append_u32(bline, sizeof(bline), p, bpt);
    } else {
        p = settings_append_str(bline, sizeof(bline), p, "NOT SET");
    }
    fb_draw_str_scaled(64u, 1320u, bline, 3u, FB_WHITE, 0xFF10192Bu);
    settings_draw_pill(760u,  1292u, 256u, 84u, "EDIT HOST", 3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    settings_draw_pill(1032u, 1292u, 252u, 84u, "SYNC NOW",  3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);

    /* Row B: 5G Modem S5400 (y = 1416..1540) */
    fb_fill_rect(40u, 1416u, 1264u, 124u, 0xFF10192Bu);
    fb_fill_rect(40u, 1416u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 1537u, 1264u, 3u, 0xFF23344Eu);
    const char * mst = (s2mpu_mode == 0u) ? "MODEM: LOCKED (DENY)"
                     : (((modem_word >> 56) == 0x06ULL) ? "MODEM: S5400 ONLINE" : "MODEM: S2MPU CAGED");
    fb_draw_str_scaled(64u, 1464u, mst, 3u, (s2mpu_mode ? FB_CYAN : FB_AMBER), 0xFF10192Bu);
    settings_draw_pill(760u,  1436u, 256u, 84u, "WAKE 5G",   3u, 0xFF0D2E38u, FB_CYAN, FB_CYAN);
    settings_draw_pill(1032u, 1436u, 252u, 84u, "LOCK DENY", 3u, 0xFF381218u, FB_RED,  FB_RED);

    /* Row C: Camera IMX858 (y = 1560..1684) */
    fb_fill_rect(40u, 1560u, 1264u, 124u, 0xFF10192Bu);
    fb_fill_rect(40u, 1560u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 1681u, 1264u, 3u, 0xFF23344Eu);
    static const char * rot_names[4] = { "270 MIR", "270 DEG", "90 DEG", "0 RAW" };
    char cline[48];
    p = 0u;
    p = settings_append_str(cline, sizeof(cline), p, "CAM: ");
    p = settings_append_str(cline, sizeof(cline), p, rot_names[g_cam_rot_mode & 3u]);
    p = settings_append_str(cline, sizeof(cline), p, (g_cam_test_pat & 0xFu) ? " BARS" : " LIVE");
    fb_draw_str_scaled(64u, 1608u, cline, 3u, FB_WHITE, 0xFF10192Bu);
    settings_draw_pill(760u,  1580u, 256u, 84u, "ROTATE",    3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    settings_draw_pill(1032u, 1580u, 252u, 84u, "LIVE/BARS", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);

    settings_draw_input_bar();

    /* Row D: Haptics CS40L26A Level & Test (y = 1864..1988) */
    fb_fill_rect(40u, 1864u, 1264u, 124u, 0xFF10192Bu);
    fb_fill_rect(40u, 1864u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 1985u, 1264u, 3u, 0xFF23344Eu);
    static const char * hapt_names[3] = { "HAPTICS: OFF", "HAPTICS: SOFT (3.8V)", "HAPTICS: MED (5.0V)" };
    uint32_t hl = (g_hapt_level <= 2u) ? g_hapt_level : 1u;
    fb_draw_str_scaled(64u, 1912u, hapt_names[hl], 3u, (hl == 0u) ? FB_AMBER : FB_GREEN, 0xFF10192Bu);
    settings_draw_pill(760u,  1884u, 256u, 84u, "LEVEL", 3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    settings_draw_pill(1032u, 1884u, 252u, 84u, "TEST",  3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);

    /* Row E: Secure Elements & Fingerprint Status (y = 2008..2316) */
    fb_fill_rect(40u, 2008u, 1264u, 308u, 0xFF10192Bu);
    fb_fill_rect(40u, 2008u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 2313u, 1264u, 3u, 0xFF23344Eu);
    fb_fill_rect(40u, 2008u, 3u, 308u, 0xFF23344Eu);
    fb_fill_rect(1301u, 2008u, 3u, 308u, 0xFF23344Eu);
    static const char hex_ch[17] = "0123456789abcdef";

    char sline[72];
    p = 0u;
    p = settings_append_str(sline, sizeof(sline), p, "GSA/TITAN: ");
    if (g_gsa_chipid_word >> 63) {
        p = settings_append_str(sline, sizeof(sline), p, "ID=0x");
        for (int i = 7; i >= 0; i--) sline[p++] = hex_ch[(g_gsa_chipid_word >> (i * 4)) & 0xFu];
        sline[p] = '\0';
    } else if (g_gsa_safe_word >> 63) {
        p = settings_append_str(sline, sizeof(sline), p, "SAFE IRQ=");
        p = settings_append_u32(sline, sizeof(sline), p, (uint32_t)((g_gsa_safe_word >> 62) & 1ULL));
    } else {
        p = settings_append_str(sline, sizeof(sline), p, "TAP [PROBE SEC]");
    }
    fb_draw_str_scaled(64u, 2028u, sline, 3u, (g_gsa_chipid_word >> 63) ? FB_GREEN : FB_CYAN, 0xFF10192Bu);

    p = 0u;
    p = settings_append_str(sline, sizeof(sline), p, "ST54L eSE: ");
    if (g_ese_resync_word >> 63) {
        p = settings_append_str(sline, sizeof(sline), p, "T=1 OK TRNG=");
        if ((g_ese_trng_word >> 48) == 0x9000ULL) {
            for (int i = 11; i >= 0; i--) sline[p++] = hex_ch[(g_ese_trng_word >> (i * 4)) & 0xFu];
            sline[p] = '\0';
        } else {
            p = settings_append_str(sline, sizeof(sline), p, "--");
        }
    } else if (g_ese_word >> 63) {
        p = settings_append_str(sline, sizeof(sline), p, "READY (TAP PROBE)");
    } else {
        p = settings_append_str(sline, sizeof(sline), p, "UNAVAIL");
    }
    fb_draw_str_scaled(64u, 2076u, sline, 3u, (g_ese_resync_word >> 63) ? FB_GREEN : FB_AMBER, 0xFF10192Bu);

    p = 0u;
    p = settings_append_str(sline, sizeof(sline), p, "TRUSTY   : ");
    if (g_trusty_api_ver != 0xFFFFFFFFULL) {
        p = settings_append_str(sline, sizeof(sline), p, "API v");
        p = settings_append_u32(sline, sizeof(sline), p, (uint32_t)g_trusty_api_ver);
        p = settings_append_str(sline, sizeof(sline), p, " ");
        for (uint32_t i = 0u; g_trusty_ver_str[i] && p < 46u; i++) sline[p++] = g_trusty_ver_str[i];
        sline[p] = '\0';
    } else {
        p = settings_append_str(sline, sizeof(sline), p, "UNAVAIL");
    }
    fb_draw_str_scaled(64u, 2124u, sline, 3u, (g_trusty_api_ver != 0xFFFFFFFFULL) ? FB_GREEN : FB_AMBER, 0xFF10192Bu);

    p = 0u;
    p = settings_append_str(sline, sizeof(sline), p, "FP QFS4008: 1.85V IPC=");
    p = settings_append_u32(sline, sizeof(sline), p, (uint32_t)((g_fp_word >> 48) & 1ULL));
    p = settings_append_str(sline, sizeof(sline), p, g_fp_pad_down ? " [PAD] (TEE)" : " (TEE-SPI)");
    fb_draw_str_scaled(64u, 2172u, sline, 3u, g_fp_pad_down ? FB_GREEN : FB_CYAN, 0xFF10192Bu);

    settings_draw_pill(760u,  2216u, 256u, 80u, "PROBE SEC", 3u, 0xFF0D2E38u, FB_CYAN,  FB_CYAN);
    settings_draw_pill(1032u, 2216u, 252u, 80u, "eSE TRNG",  3u, 0xFF0A3327u, FB_GREEN, FB_GREEN);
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
        /* Mock GSA mailbox (0x16490000) & spi_15 (ST54L eSE) in QEMU pre-flight */
        if (addr == 0x1649002CULL) return 0x00000001u; /* INTSR0: response ready */
        if (addr == 0x16490080ULL) return 0x80000003u; /* SR0: GET_CHIP_ID | RSP */
        if (addr == 0x16490084ULL) return 0x00000000u; /* SR1: err=0 */
        if (addr == 0x16490088ULL) return 0x00000001u; /* SR2: argc=1 */
        if (addr == 0x1649008CULL) return 0x5A554D41u; /* SR3: 'ZUMA' */
        if (addr == 0x10C02060ULL || addr == 0x10C02064ULL) return 0x00200000u; /* USI15 clocks ON */
        if (addr == 0x154D0004ULL) return 0x00000002u; /* gpa0-1 ese_chip_enable=1 */
        if (addr == 0x12040024ULL) return 0x00000020u; /* gph1-5 esereset=1 */
        if (addr == 0x10CE0014ULL) return (1u << 15);  /* spi_15 RX_FIFO_LVL=1 */
        if (addr == 0x10CE001CULL) return 0x00000000u; /* spi_15 RX byte */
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
            if (!g_hw.is_qemu_virt) {
                struct el2_guard_ctx rctx;
                g_guard_subsys = 1u;
                g_guard_op     = 9u;
                uint64_t rw = 0ULL;
                if (el2_guard_enter(&rctx) == 0) {
                    rw = silo_acpm_rtc_read();
                    el2_guard_leave(&rctx);
                } else {
                    silo_fault_record((uint32_t)rctx.vec_kind, 1u, 9u,
                                      rctx.esr, rctx.elr, rctx.far, rctx.fault_lr, rctx.fault_sp, 0x15110000ULL);
                }
                if (rw >> 63) g_rtc_last_word = rw;
                con_puts("RTC S2MPG14        : ");
                if (rw >> 63) {
                    uint32_t yr = (uint32_t)((rw >> 40) & 0xFFFFULL);
                    uint32_t mo = (uint32_t)((rw >> 32) & 0xFFULL);
                    uint32_t dy = (uint32_t)((rw >> 24) & 0xFFULL);
                    uint32_t hr = (uint32_t)((rw >> 16) & 0xFFULL);
                    uint32_t mi = (uint32_t)((rw >> 8)  & 0xFFULL);
                    uint32_t sc = (uint32_t)(rw & 0xFFULL);
                    con_putdec((uint64_t)yr); con_putc('-');
                    if (mo < 10u) con_putc('0'); con_putdec((uint64_t)mo); con_putc('-');
                    if (dy < 10u) con_putc('0'); con_putdec((uint64_t)dy); con_putc(' ');
                    if (hr < 10u) con_putc('0'); con_putdec((uint64_t)hr); con_putc(':');
                    if (mi < 10u) con_putc('0'); con_putdec((uint64_t)mi); con_putc(':');
                    if (sc < 10u) con_putc('0'); con_putdec((uint64_t)sc); con_puts("\n");
                } else {
                    con_puts_col(FB_AMBER, "UNSET (0)\n");
                }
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
                    g_ufs_gpt_ready = 1;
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
                    /* Locate safe SILOVLT1 A/B container tail blocks & load encrypted slots (stays LOCKED) */
                    ufs_gpt_audit_and_locate((uint64_t)(uintptr_t)g_ufs_dma_buf, 0);
                    if (g_ufs_store_ready) silo_ufs_store_load();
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
            g_audio_mask = (uint32_t)(aud >> 32);
            uint64_t aud_sd = (g_audio_mask != 3u) ? silo_audio_probe_stereo_diag() : 0ULL;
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

                /* Pre-flight RF_CFG dynamic-Huffman gunzip verification (static buffers only) */
                {
                    static const uint8_t q_gz[211] = {
                        0x1fu, 0x8bu, 0x08u, 0x00u, 0x00u, 0x00u, 0x00u, 0x00u, 0x02u, 0xffu, 0xcdu, 0xc7u, 0x45u, 0x02u, 0x82u, 0x50u,
                        0x00u, 0x05u, 0x40u, 0xbbu, 0xbbu, 0xbbu, 0x11u, 0xecu, 0xeeu, 0x16u, 0x04u, 0x15u, 0xf0u, 0x2bu, 0xf6u, 0x8au,
                        0xfbu, 0xdfu, 0xc2u, 0xcdu, 0x3bu, 0xc0u, 0x5fu, 0x3au, 0xbbu, 0x31u, 0x18u, 0xe8u, 0x18u, 0x29u, 0x99u, 0x28u,
                        0x99u, 0x29u, 0x59u, 0x28u, 0x59u, 0x29u, 0xd9u, 0x28u, 0xd9u, 0x29u, 0x39u, 0xc0u, 0x09u, 0x2eu, 0x70u, 0x83u,
                        0x07u, 0xbcu, 0xe0u, 0x03u, 0x3fu, 0x04u, 0x20u, 0x08u, 0x21u, 0x08u, 0x43u, 0x04u, 0xa2u, 0x10u, 0x83u, 0x38u,
                        0x24u, 0x20u, 0x09u, 0x29u, 0x48u, 0x43u, 0x06u, 0xb2u, 0x90u, 0x83u, 0x3cu, 0x14u, 0x0au, 0xc5u, 0x62u, 0xa9u,
                        0x54u, 0x2eu, 0x57u, 0x2au, 0x0cu, 0x53u, 0xadu, 0xb2u, 0x2cu, 0xc7u, 0xd5u, 0x6au, 0xf5u, 0x7au, 0xa3u, 0xd1u,
                        0x6cu, 0xb6u, 0x5au, 0xedu, 0x76u, 0xa7u, 0xd3u, 0xedu, 0xf6u, 0x7au, 0xfdu, 0xfeu, 0x60u, 0x30u, 0x1cu, 0x8eu,
                        0x46u, 0xe3u, 0xf1u, 0x64u, 0x32u, 0x9du, 0xceu, 0x66u, 0xf3u, 0xf9u, 0x62u, 0xb1u, 0x5cu, 0xaeu, 0x56u, 0xebu,
                        0xf5u, 0x66u, 0xb3u, 0xddu, 0xeeu, 0x76u, 0xfbu, 0x3du, 0xcfu, 0x0bu, 0xc2u, 0xe1u, 0x20u, 0x8au, 0x92u, 0x74u,
                        0x3cu, 0x9eu, 0x4eu, 0xe7u, 0xb3u, 0x2cu, 0x2bu, 0x8au, 0xaau, 0x5eu, 0x2eu, 0x84u, 0x5cu, 0xafu, 0xb7u, 0x9bu,
                        0xa6u, 0xddu, 0xefu, 0x8fu, 0xc7u, 0xf3u, 0xf9u, 0x7au, 0xbdu, 0xdfu, 0x9fu, 0xcfu, 0xf7u, 0x2bu, 0x13u, 0x95u,
                        0x08u, 0x44u, 0xd7u, 0x44u, 0x9du, 0x17u, 0x25u, 0xfdu, 0x7fu, 0xf7u, 0x03u, 0x09u, 0x7fu, 0x4du, 0xf4u, 0x1cu,
                        0x03u, 0x00u, 0x00u
                    };
                    static uint8_t q_out[800];
                    uint32_t q_ol = 0u, q_oc = 0u;
                    uint32_t q_rc = silo_gunzip(q_gz, (uint32_t)sizeof(q_gz),
                                                q_out, (uint32_t)sizeof(q_out), &q_ol, &q_oc);
                    if (q_rc == 0u && q_ol == 796u && q_oc == 0xF44D7F09u) {
                        con_puts("QEMU RF_CFG Gunzip : PASS out="); con_putdec(q_ol);
                        con_puts(" crc="); con_puthex((uint64_t)q_oc); con_puts("\n");
                    } else {
                        con_puts("QEMU RF_CFG Gunzip : FAIL rc="); con_putdec(q_rc);
                        con_puts(" out="); con_putdec(q_ol);
                        con_puts(" crc="); con_puthex((uint64_t)q_oc); con_puts("\n");
                    }
                }

                /* Pre-flight Exynos 5400 PKTPROC UL/DL & raw RMNET0 IPv4/ICMP/DNS verification */
                {
                    uint64_t ul_r = silo_modem_pktproc_build_ul_desc(1u, 7u, 38u, 181u, 0u, 1u);
                    uint32_t ul_w0 = le32_read(&g_net_tx_buf[0]);
                    uint32_t ul_w1 = le32_read(&g_net_tx_buf[4]);
                    uint32_t ul_w2 = le32_read(&g_net_tx_buf[8]);
                    uint32_t ul_w4 = le32_read(&g_net_tx_buf[16]);
                    uint32_t ul_w5 = le32_read(&g_net_tx_buf[20]);
                    int ul_ok = ((ul_r >> 63) == 1ULL) && ((ul_r & 0xFFFFULL) == 32ULL) &&
                                ul_w0 == 114u && ul_w1 == 114u &&
                                ul_w2 == (0x21E48000u + 7u * 2048u) &&
                                ul_w4 == 1u && ul_w5 == 0xB500u;

                    uint64_t dl_b = silo_modem_pktproc_build_dl_desc(0u, 0u);
                    for (uint32_t i = 0u; i < 16u; i++) g_net_rx_buf[i] = g_net_tx_buf[i];
                    g_net_rx_buf[6] = 0x01u; /* status = DONE */
                    u32_write_le(&g_net_rx_buf[8], 38u);
                    g_net_rx_buf[14] = 181u; /* channel_id = EXYNOS_CH_EX_ID_PDP_0 */
                    uint64_t dl_p = silo_modem_pktproc_parse_dl_desc(0u);
                    int dl_ok = ((dl_b >> 63) == 1ULL) && ((dl_p >> 63) == 1ULL) &&
                                (((dl_p >> 48) & 0xFFULL) == 1ULL) &&
                                (((dl_p >> 40) & 0xFFULL) == 181ULL) &&
                                (((dl_p >> 24) & 0xFFFFULL) == 38ULL) &&
                                ((dl_p & 0xFFFFFFULL) == 0ULL);

                    uint64_t ic_b = silo_modem_rmnet_build_icmp_ping(0x0A000002u, 0x01010101u, 1u);
                    for (uint32_t i = 0u; i < 38u; i++) g_net_rx_buf[i] = g_net_tx_buf[i];
                    for (uint32_t i = 0u; i < 4u; i++) {
                        uint8_t tmp = g_net_rx_buf[12u + i];
                        g_net_rx_buf[12u + i] = g_net_rx_buf[16u + i];
                        g_net_rx_buf[16u + i] = tmp;
                    }
                    g_net_rx_buf[20] = 0u; /* Echo Reply */
                    g_net_rx_buf[22] = 0u; g_net_rx_buf[23] = 0u;
                    uint16_t rep_csum = pktproc_rfc1071_be(&g_net_rx_buf[20], 18u);
                    g_net_rx_buf[22] = (uint8_t)(rep_csum >> 8);
                    g_net_rx_buf[23] = (uint8_t)(rep_csum & 0xFFu);
                    uint64_t ic_p = silo_modem_rmnet_parse_icmp_reply(38u, 1u);
                    int ic_ok = ((ic_b >> 63) == 1ULL) && ((ic_b & 0xFFFFULL) == 38ULL) &&
                                ((ic_p >> 63) == 1ULL) &&
                                (((ic_p >> 32) & 0xFFULL) == 64ULL) &&
                                ((ic_p & 0xFFFFFFFFULL) == 0x01010101ULL);

                    uint64_t dn_b = silo_modem_rmnet_build_dns_query(0x0A000002u, 0x01010101u, 0x5110u, 0u);
                    static const uint8_t q_dns_rep[73] = {
                        0x45u, 0x00u, 0x00u, 0x49u, 0x51u, 0x10u, 0x40u, 0x00u,
                        0x40u, 0x11u, 0x00u, 0x00u, 0x01u, 0x01u, 0x01u, 0x01u,
                        0x0Au, 0x00u, 0x00u, 0x02u,
                        0x00u, 0x35u, 0xCFu, 0x3Bu, 0x00u, 0x35u, 0x00u, 0x00u,
                        0x51u, 0x10u, 0x81u, 0x80u, 0x00u, 0x01u, 0x00u, 0x01u,
                        0x00u, 0x00u, 0x00u, 0x00u,
                        0x07u, 0x65u, 0x78u, 0x61u, 0x6Du, 0x70u, 0x6Cu, 0x65u,
                        0x03u, 0x63u, 0x6Fu, 0x6Du, 0x00u, 0x00u, 0x01u, 0x00u, 0x01u,
                        0xC0u, 0x0Cu, 0x00u, 0x01u, 0x00u, 0x01u, 0x00u, 0x00u,
                        0x00u, 0x3Cu, 0x00u, 0x04u, 0x5Du, 0xB8u, 0xD8u, 0x22u
                    };
                    for (uint32_t i = 0u; i < 73u; i++) g_net_rx_buf[i] = q_dns_rep[i];
                    uint16_t dns_ip_csum = pktproc_rfc1071_be(&g_net_rx_buf[0], 20u);
                    g_net_rx_buf[10] = (uint8_t)(dns_ip_csum >> 8);
                    g_net_rx_buf[11] = (uint8_t)(dns_ip_csum & 0xFFu);
                    uint64_t dn_p = silo_modem_rmnet_parse_dns_reply(73u, 0x5110u);
                    int dn_ok = ((dn_b >> 63) == 1ULL) && ((dn_b & 0xFFFFULL) == 57ULL) &&
                                ((dn_p >> 63) == 1ULL) && ((dn_p & 0xFFFFFFFFULL) == 0x5DB8D822ULL);

                    if (ul_ok && dl_ok && ic_ok && dn_ok) {
                        con_puts("QEMU Modem PKTPROC : PASS ul="); con_putdec(ul_w0);
                        con_puts(" dl="); con_putdec((dl_p >> 40) & 0xFFULL);
                        con_puts(" icmp="); con_putdec(ic_b & 0xFFFFULL);
                        con_puts(" dns="); con_putdec(dn_b & 0xFFFFULL); con_puts("\n");
                    } else {
                        con_puts("QEMU Modem PKTPROC : FAIL flags=");
                        con_putdec((uint64_t)((ul_ok << 3) | (dl_ok << 2) | (ic_ok << 1) | dn_ok));
                        con_puts("\n");
                    }
                }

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
                for (uint32_t i = 0u; i < 10u; i++) g_net_rx_buf[96u + i] = (uint8_t)qcid[i];
                for (uint32_t i = 0u; i < 2u; i++)  g_net_rx_buf[160u + i] = (uint8_t)qmsg[i];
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

                /* Offline smoke verification for integrated swarm exports */
                uint64_t q_mix  = silo_ese_mix_entropy(0x123456789ABCULL, 0xCAFEBABEULL);
                uint64_t q_hm   = silo_aoc_build_hwmgr_msg(1u);
                uint32_t q_pcm  = silo_audio_pcm16_tone_sample(64u, 4u);
                uint64_t q_aoc  = silo_aoc_gsa_load_fw(0x10000000ULL, 0x2000u); /* must reject out-of-bounds PA */
                uint32_t q_cls  = silo_beeper_http_classify_status(401u);
                uint64_t q_awb  = silo_cam_awb_compute_gains(200u, 256u, 180u);
                uint32_t q_ae   = silo_cam_ae_step(80u, 128u, 256u);
                uint64_t q_meta = silo_cam_snap_pack_meta(1920u, 1080u, 1u, 0x0100u);
                uint64_t q_uf   = silo_modem_build_unsol_filter(1u, 0x1Eu);
                uint64_t q_tm   = silo_modem_build_ap_time(2u, 126u, 11u, 14u, 10u, 0u, 0u);
                uint64_t q_rp   = silo_modem_build_radio_power(3u, 1u);
                uint64_t q_ps   = silo_modem_build_ps_service(4u, 1u);
                uint64_t q_mc   = silo_modem_build_modems_config(5u, 2u);
                uint64_t q_sc   = silo_modem_build_screen_state(6u, 1u);
                uint64_t q_pd   = silo_modem_build_pref_data(7u, 1u);
                uint64_t q_an   = silo_modem_build_allowed_ntw(8u, 0x00000080u);
                uint64_t q_sr   = silo_modem_build_simple_req(0x0701u, 9u);
                uint64_t q_ia    = silo_modem_build_ia_apn(10u, 17u, 1u, 1u, 0u);
                uint64_t q_sd    = silo_modem_build_setup_data(11u, 17u, 14u, 1u, 1u, 0u);
                uint64_t q_uicc  = silo_modem_build_uicc_sub(12u, 1u);
                uint64_t q_mdata = silo_modem_build_mobile_data(13u, 1u, 1u);
                uint64_t q_dev   = silo_modem_build_dev_info(14u);
                uint64_t q_sgc   = silo_modem_build_sgc_val(15u);
                uint64_t q_cfg   = silo_modem_build_carrier_manifest_fi(16u);
                uint64_t q_clen  = (q_mc & 0xFFFFULL) + (q_sc & 0xFFFFULL) + (q_pd & 0xFFFFULL) +
                                   (q_an & 0xFFFFULL) + (q_sr & 0xFFFFULL) + (q_ia & 0xFFFFULL) +
                                   (q_sd & 0xFFFFULL) + (q_uicc & 0xFFFFULL) + (q_mdata & 0xFFFFULL) +
                                   (q_dev & 0xFFFFULL) + (q_sgc & 0xFFFFULL) + (q_cfg & 0xFFFFULL);
                /* Synthetic 0x0701 PS_REG RESP check (reg=1, rat=14, tac=0x794E) */
                memset(g_net_rx_buf, 0, 128u);
                g_net_rx_buf[0] = 0xCDu; g_net_rx_buf[1] = 0xABu;
                g_net_rx_buf[12] = 1u; g_net_rx_buf[14] = 0x01u; g_net_rx_buf[15] = 0x07u;
                g_net_rx_buf[24] = 1u; g_net_rx_buf[27] = 14u;
                g_net_rx_buf[37] = 0x4Eu; g_net_rx_buf[38] = 0x79u;
                uint64_t q_reg = silo_modem_parse_ps_reg(44u);
                uint32_t q_reg_ok = ((q_reg >> 63) && (((q_reg >> 32) & 0xFFULL) == 1ULL) &&
                                     (((q_reg >> 16) & 0xFFULL) == 14ULL) && ((q_reg & 0xFFFFULL) == 0x794EULL)) ? 1u : 0u;
                /* Synthetic 0x0600 SETUP_DATA_CALL RESP check (cid=17, act=1, pdp=1, ip=25.39.4.20) */
                memset(g_net_rx_buf, 0, 128u);
                g_net_rx_buf[0] = 0xCDu; g_net_rx_buf[1] = 0xABu;
                g_net_rx_buf[12] = 1u; g_net_rx_buf[14] = 0x00u; g_net_rx_buf[15] = 0x06u;
                g_net_rx_buf[26] = 17u; g_net_rx_buf[27] = 1u; g_net_rx_buf[28] = 1u;
                g_net_rx_buf[29] = 25u; g_net_rx_buf[30] = 39u; g_net_rx_buf[31] = 4u; g_net_rx_buf[32] = 20u;
                uint64_t q_pdp = silo_modem_parse_setup_data_v4(92u);
                uint32_t q_pdp_ok = ((q_pdp >> 63) && (((q_pdp >> 56) & 0x7FULL) == 17ULL) &&
                                     ((q_pdp & 0xFFFFFFFFULL) == 0x19270414u)) ? 1u : 0u;
                uint32_t q_b5   = silo_radio_hit_test(672u, 2080u);
                con_puts("QEMU AllTrack      : mix="); con_puthex(q_mix);
                con_puts(" hwmgr="); con_puthex(q_hm);
                con_puts(" pcm="); con_putdec((uint64_t)q_pcm);
                con_puts(" aocRej="); con_putdec(q_aoc >> 63);
                con_puts(" cls401="); con_putdec((uint64_t)q_cls);
                con_puts(" awb="); con_puthex(q_awb);
                con_puts(" ae="); con_putdec((uint64_t)q_ae);
                con_puts(" meta="); con_puthex(q_meta);
                con_puts(" ril="); con_putdec((q_uf & 0xFFFFULL) + (q_tm & 0xFFFFULL) +
                                              (q_rp & 0xFFFFULL) + (q_ps & 0xFFFFULL));
                con_puts(" cell="); con_putdec(q_clen);
                con_puts("/"); con_putdec((uint64_t)q_reg_ok);
                con_puts("/"); con_putdec((uint64_t)q_pdp_ok);
                con_puts(" b5="); con_putdec((uint64_t)q_b5); con_puts("\n");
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
            g_lock_state = 1u; /* Hardware always boots locked (BFU PIN gate; QEMU exits above) */
            g_screen_blanked = 0u;
            g_lock_fp_status = 2u; /* PIN REQ (BFU) */
            g_lock_ud_status = 0u; /* BFU gated */
            g_lock_pin_state = 0ULL;
            g_lock_pressed_key = 0xFFu;
            g_auto_net_ran = 0u;
            g_post_pin_auto_net_pend = 0u;
            shield_init_boot(g_vault_gpt_b3);
            uint32_t last_lock_clk = 0xFFFFFFFFu;
            uint64_t pwr_hold_start = 0ULL;
            uint32_t pwr_shut_fired = 0u;
            uint64_t last_udfps_probe_cnt = 0ULL;
            fb_clear(FB_BG);

            for (;;) {
                uint64_t now = 0;
                __asm__ __volatile__("mrs %0, cntpct_el0" : "=r"(now));
                uint64_t sec = (now - start_cnt) / freq;

                uint32_t shell_flags = 0u;
                if (vault_unlocked) shell_flags |= 0x01u;                      /* VLT:OK */
                if (ufs_gpt_ok || ((ufs_st >> 32) & 1ULL)) shell_flags |= 0x02u; /* UFS:OK */
                if (usb_online) shell_flags |= 0x04u;                          /* USB:OK */
                if (g_net_rx_pkts > 0u || (pcie_pd & 3ULL) || g_wifi_dhcp_ip != 0u || g_cell_data_up != 0u) shell_flags |= 0x08u; /* NET:OK */
                if (g_batt_ma_signed > 10) shell_flags |= 0x10u; /* CHG */

                /* 1. Hardware GPIO buttons: Vol- = instant Fastboot, Power short = AFU lock/blank/wake, Power >=3s = PSCI SYSTEM_OFF, Vol+ = cycle tabs (unlocked) */
                uint64_t btns = silo_gpio_read_buttons();
                if ((btns & 0x4ULL) != 0) {
                    g_fb_max_y = 0;
                    fb_clear(FB_BG);
                    con_puts_col(FB_AMBER, "\n[VOL-DOWN] Rebooting cleanly to Fastboot via RSBM+PMU+PSCI...\n");
                    fb_flush();
                    (void)silo_reboot_to_fastboot();
                }
                if ((btns & 0x1ULL) != 0) {
                    if (pwr_hold_start == 0ULL) {
                        pwr_hold_start = now;
                        pwr_shut_fired = 0u;
                    } else if (!pwr_shut_fired && (now - pwr_hold_start) >= (freq * 3ULL)) {
                        pwr_shut_fired = 1u;
                        if (g_cam_live_on) cam_live_leave();
                        (void)silo_modem_power_off_s5400();
                        g_fb_max_y = 0;
                        fb_clear(FB_BG);
                        con_puts_col(FB_AMBER, "\n[POWER 3s] POWERING OFF cleanly via PSCI SYSTEM_OFF...\n");
                        fb_flush();
                        el2_psci_system_off();
                    }
                } else {
                    if (pwr_hold_start != 0ULL && !pwr_shut_fired) {
                        uint64_t held = now - pwr_hold_start;
                        if (held >= (freq / 50ULL)) { /* >=20ms debounce short press */
                            if (g_lock_state == 0u) {
                                /* Short Power press from UNLOCKED -> AFU Lock + blank OLED (radios stay UP!) */
                                if (g_cam_live_on) cam_live_leave();
                                g_lock_state     = 2u; /* AFU_LOCKED */
                                g_screen_blanked = 1u;
                                g_lock_fp_status = 0u; /* idle */
                                g_lock_ud_status = 1u; /* ready (non-destructive probe) */
                                g_lock_pin_state = 0ULL;
                                g_lock_pressed_key = 0xFFu;
                                fb_clear(0xFF000000u);
                                fb_flush();
                            } else if (g_screen_blanked) {
                                g_screen_blanked = 0u;
                                ui_need_redraw   = 1;
                            } else {
                                g_screen_blanked = 1u;
                                fb_clear(0xFF000000u);
                                fb_flush();
                            }
                        }
                    }
                    pwr_hold_start = 0ULL;
                    pwr_shut_fired = 0u;
                }
                if (g_lock_state == 0u && (btns & 0x2ULL) != 0 && (prev_btns & 0x2ULL) == 0) {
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
                        if (g_sfp_rx_pos > 0u) {
                            if (g_sfp_rx_pos < 72u) g_net_rx_buf[g_sfp_rx_pos++] = (uint8_t)b;
                            if (g_sfp_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 64u) { g_sfp_rx_pos = 0u; g_sfp_rx_need = 0u; continue; }
                                g_sfp_rx_need = 8u + plen;
                            }
                            if (g_sfp_rx_pos >= g_sfp_rx_need) {
                                uint32_t flen = g_sfp_rx_pos;
                                g_sfp_rx_pos = 0u; g_sfp_rx_need = 0u;
                                handle_sfp1_frame(flen);
                            }
                            continue;
                        }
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
                            if (g_smd_rx_pos < 1416u) g_net_rx_buf[g_smd_rx_pos++] = (uint8_t)b;
                            if (g_smd_rx_pos == 6u) {
                                uint32_t plen = (uint32_t)g_net_rx_buf[4] | ((uint32_t)g_net_rx_buf[5] << 8);
                                if (plen > 1400u) { g_smd_rx_pos = 0u; g_smd_rx_need = 0u; continue; }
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
                            if (g_cell_data_up || g_cell_reg_state != 0u) {
                                usb_push_str("[CELL-DATA] reg="); usb_push_dec((uint64_t)g_cell_reg_state);
                                usb_push_str(" rat="); usb_push_dec((uint64_t)g_cell_rat);
                                usb_push_str(" cid="); usb_push_dec((uint64_t)g_cell_cid);
                                usb_push_str(" act="); usb_push_dec((uint64_t)g_cell_active);
                                usb_push_str(" ip="); usb_push_ipv4(g_cell_ip_be);
                                usb_push_str(" ping="); usb_push_str(g_cell_ping_ok ? "OK(" : "FAIL(");
                                usb_push_dec((uint64_t)g_cell_ping_rtt_ms); usb_push_str("ms) dns=");
                                usb_push_str(g_cell_dns_ok ? "OK(" : "FAIL(");
                                usb_push_ipv4(g_cell_dns_ip_be); usb_push_str(")\n");
                            }
                            usb_push_str("[STATE] lock="); usb_push_dec((uint64_t)g_lock_state);
                            usb_push_str(" clkSrc="); usb_push_dec((uint64_t)g_clock_src_last);
                            usb_push_str(" rtc=");
                            if (g_rtc_last_word >> 63) {
                                uint64_t rw = g_rtc_last_word;
                                uint32_t yr = (uint32_t)((rw >> 40) & 0xFFFFULL);
                                uint32_t mo = (uint32_t)((rw >> 32) & 0xFFULL);
                                uint32_t dy = (uint32_t)((rw >> 24) & 0xFFULL);
                                uint32_t hr = (uint32_t)((rw >> 16) & 0xFFULL);
                                uint32_t mi = (uint32_t)((rw >> 8)  & 0xFFULL);
                                uint32_t sc = (uint32_t)(rw & 0xFFULL);
                                usb_push_dec((uint64_t)yr); usb_ring_push('-');
                                if (mo < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)mo); usb_ring_push('-');
                                if (dy < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)dy); usb_ring_push(' ');
                                if (hr < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)hr); usb_ring_push(':');
                                if (mi < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)mi); usb_ring_push(':');
                                if (sc < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)sc);
                            } else {
                                usb_push_str("UNSET");
                            }
                            usb_push_str(" autoNet="); usb_push_dec((uint64_t)g_vault_auto_net);
                            usb_push_str(" wifiEn="); usb_push_dec((uint64_t)g_cfg_wifi_en);
                            usb_push_str(" cellEn="); usb_push_dec((uint64_t)g_cfg_cell_en);
                            usb_push_str(" slot="); usb_push_dec((uint64_t)g_cfg_cell_slot);
                            usb_push_str(" pdp="); usb_push_dec((uint64_t)g_cfg_cell_pdp);
                            usb_push_str(" rat="); usb_push_hex64((uint64_t)g_cfg_cell_rat);
                            usb_push_str(" savedWifi="); usb_push_hex64((uint64_t)g_saved_wifi_mask);
                            usb_push_str("\n");
                        } else if (b == 's') {
                            usb_push_str("[STATE] lock="); usb_push_dec((uint64_t)g_lock_state);
                            usb_push_str(" clkSrc="); usb_push_dec((uint64_t)g_clock_src_last);
                            usb_push_str(" rtc=");
                            if (g_rtc_last_word >> 63) {
                                uint64_t rw = g_rtc_last_word;
                                uint32_t yr = (uint32_t)((rw >> 40) & 0xFFFFULL);
                                uint32_t mo = (uint32_t)((rw >> 32) & 0xFFULL);
                                uint32_t dy = (uint32_t)((rw >> 24) & 0xFFULL);
                                uint32_t hr = (uint32_t)((rw >> 16) & 0xFFULL);
                                uint32_t mi = (uint32_t)((rw >> 8)  & 0xFFULL);
                                uint32_t sc = (uint32_t)(rw & 0xFFULL);
                                usb_push_dec((uint64_t)yr); usb_ring_push('-');
                                if (mo < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)mo); usb_ring_push('-');
                                if (dy < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)dy); usb_ring_push(' ');
                                if (hr < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)hr); usb_ring_push(':');
                                if (mi < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)mi); usb_ring_push(':');
                                if (sc < 10u) usb_ring_push('0'); usb_push_dec((uint64_t)sc);
                            } else {
                                usb_push_str("UNSET");
                            }
                            usb_push_str(" autoNet="); usb_push_dec((uint64_t)g_vault_auto_net);
                            usb_push_str(" wifiEn="); usb_push_dec((uint64_t)g_cfg_wifi_en);
                            usb_push_str(" cellEn="); usb_push_dec((uint64_t)g_cfg_cell_en);
                            usb_push_str(" slot="); usb_push_dec((uint64_t)g_cfg_cell_slot);
                            usb_push_str(" pdp="); usb_push_dec((uint64_t)g_cfg_cell_pdp);
                            usb_push_str(" rat="); usb_push_hex64((uint64_t)g_cfg_cell_rat);
                            usb_push_str(" savedWifi="); usb_push_hex64((uint64_t)g_saved_wifi_mask);
                            usb_push_str(" air="); usb_push_dec((uint64_t)g_cfg_airplane);
                            usb_push_str(" lck="); usb_push_dec((uint64_t)g_cfg_lockdown);
                            usb_push_str(" dev="); usb_push_dec((uint64_t)g_cfg_dev_trap);
                            usb_push_str(" trip="); usb_push_dec((uint64_t)g_shield_tripped);
                            usb_push_str("\n");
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
                            (void)wifi_boot_from_ufs(&wifi_word);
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
                            wifi_rejoin_saved_if_unassoc();
                            wifi_run_dhcp_and_ping();
                            if (active_app == 4u && sys_subtab == 1u) ui_need_redraw = 1;
                        } else if (b == 'D') {
                            modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word);
                            ui_need_redraw = 1;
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
                            /* Disambiguate 1-byte 'T' (SYS tab) vs framed "TF..." (SFP1 Trusty TIPC)! */
                            uint64_t next_rx = silo_usb_rx_byte();
                            if ((next_rx & 0x100ULL) && ((next_rx & 0xFFULL) == 0x46ULL)) {
                                g_net_rx_buf[0] = 0x54u;
                                g_net_rx_buf[1] = 0x46u;
                                g_sfp_rx_pos    = 2u;
                                g_sfp_rx_need   = 8u;
                            } else {
                                active_app = 4u; kbd_open = 0u; ui_need_redraw = 1; sys_need_full = 1;
                            }
                        } else if (b == 't') {
                            trusty_tipc_run_quick_audit(1);
                        } else if (b == 'H') {
                            ui_haptic_beep();
                            usb_push_str(g_hapt_level ? "HAPTICS BEEP\n" : "HAPTICS OFF\n");
                        } else if (b == 'v') {
                            g_hapt_level = (g_hapt_level + 1u) % 3u;
                            if (g_hapt_online && !g_hw.is_qemu_virt) {
                                (void)silo_haptics_set_level((uint64_t)g_hapt_level);
                                if (g_hapt_level != 0u) (void)silo_haptics_click();
                            }
                            settings_save_cfg3("HAPTICS");
                            static const char * hn[3] = { "OFF", "SOFT", "MED" };
                            usb_push_str("HAPTICS: level="); usb_push_dec((uint64_t)g_hapt_level);
                            usb_push_str(" ("); usb_push_str(hn[g_hapt_level]); usb_push_str(")\n");
                        } else if (b == 'Z') {
                            hw_probe_sec_and_fp_live(1);
                            if (active_app == 4u && sys_subtab == 3u) ui_need_redraw = 1;
                        } else if (b == 'R') {
                            ui_haptic_ring(0ULL);
                            usb_push_str(g_hapt_level ? "AUDIO RINGTONE\n" : "HAPTICS OFF\n");
                        } else if (b == 'O') {
                            if (g_cam_live_on) cam_live_leave();
                            (void)silo_modem_power_off_s5400();
                            g_fb_max_y = 0;
                            fb_clear(FB_BG);
                            con_puts_col(FB_AMBER, "\n[USB 'O'] POWERING OFF cleanly via PSCI SYSTEM_OFF...\n");
                            fb_flush();
                            el2_psci_system_off();
                        } else if (b == 'y') {
                            /* Direct Zero-Proxy Wi-Fi 7 Beeper Client API v5.0.0 sync (Vault Slots 0+14/1) */
                            (void)beeper_wifi_direct_sync(&ui_need_redraw, 1);
                        } else if (b == 'Y') {
                            /* Direct Zero-Proxy Beeper thread message fetch (GET /v1/chats/{localChatID}/messages) */
                            (void)beeper_wifi_fetch_messages(g_beeper_sel_slot, 1);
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
                        } else if (b == 'a') {
                            /* Guarded AoC GSA load test (does NOT invoke unconfirmed cmd 92 unload) */
                            struct el2_guard_ctx actx;
                            g_guard_subsys = 7u; /* AUDIO */
                            g_guard_op     = 10u; /* AOC_GSA_LOAD_FW */
                            if (el2_guard_enter(&actx) == 0) {
                                el2_dcache_civac_range(0x94000000ULL, 0x2000ULL);
                                g_aoc_gsa_load_res = silo_aoc_gsa_load_fw(0x94000000ULL, 0x2000u);
                                el2_guard_leave(&actx);
                            } else {
                                g_aoc_gsa_load_res = 0xDEAD000000000000ULL;
                                silo_fault_record((uint32_t)actx.vec_kind, 7u, 10u,
                                                  actx.esr, actx.elr, actx.far, actx.fault_lr, actx.fault_sp, 0x16490000ULL);
                            }
                            usb_push_str("AOC GSA LOAD: pd="); usb_push_hex64(silo_aoc_power_probe());
                            usb_push_str(" hwmgr="); usb_push_hex64(silo_aoc_build_hwmgr_msg(1u));
                            usb_push_str(" res="); usb_push_hex64(g_aoc_gsa_load_res); usb_push_str("\n");
                        } else if (b == 'b') {
                            /* BCM4390 BLE passive scan poll */
                            uint64_t st = silo_bt_le_scan_start();
                            uint64_t adv = 0ULL;
                            if (st >> 63) {
                                for (uint32_t i = 0u; i < 8u; i++) {
                                    uint64_t r = silo_bt_le_poll_adv();
                                    if (r >> 63) { adv = r; break; }
                                    (void)el2_delay_ms(5ULL);
                                }
                                (void)silo_bt_le_scan_stop();
                            }
                            usb_push_str("BT BLE SCAN: start="); usb_push_hex64(st);
                            usb_push_str(" adv="); usb_push_hex64(adv);
                            if (adv >> 63) {
                                usb_push_str(" mac="); hw_push_bd_addr(adv & 0xFFFFFFFFFFFFULL);
                                usb_push_str(" rssi="); usb_push_dec((adv >> 56) & 0xFFULL);
                            }
                            usb_push_str("\n");
                        } else if (b == 'n') {
                            /* ST21NFC NCI 2.0 RF_DISCOVER + tag UID poll (zero PMU_ALIVE writes) */
                            uint64_t st = silo_nfc_rf_discover_start();
                            uint64_t tg = 0ULL;
                            if (st >> 63) {
                                for (uint32_t i = 0u; i < 8u; i++) {
                                    uint64_t r = silo_nfc_rf_poll_tag_uid();
                                    if (r >> 63) { tg = r; break; }
                                    (void)el2_delay_ms(5ULL);
                                }
                            }
                            usb_push_str("NFC RF DISC: start="); usb_push_hex64(st);
                            usb_push_str(" tag="); usb_push_hex64(tg);
                            if (tg >> 63) {
                                usb_push_str(" tech="); usb_push_dec((tg >> 56) & 0x7FULL);
                                usb_push_str(" uidLen="); usb_push_dec((tg >> 48) & 0xFFULL);
                                usb_push_str(" uid="); usb_push_hex64(tg & 0xFFFFFFFFFFFFULL);
                            }
                            usb_push_str("\n");
                        } else if (b == 'g') {
                            ufs_gpt_audit_and_locate((uint64_t)(uintptr_t)g_ufs_dma_buf, 1);
                        } else if (b == 'J') {
                            /* Trigger live untethered Wi-Fi 7 SIP call to auto-learned SIP gateway */
                            uint64_t d911 = silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(0ULL, 5u), 5u), 5u);
                            d911 = silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(silo_ui_dial_step(d911, 1u), 2u), 3u), 4u);
                            dial_state = d911;
                            call_start_from_dialer(dial_state);
                            active_app = 0u; ui_need_redraw = 1;
                            usb_push_str("SIP CALL START: route="); usb_push_dec(g_call_route);
                            usb_push_str(" state="); usb_push_dec(g_call_state);
                            usb_push_str(" err="); usb_push_dec(g_call_last_err);
                            usb_push_str(" srv="); usb_push_ipv4(g_sip_server_ip);
                            usb_push_str(":"); usb_push_dec(g_sip_server_port);
                            usb_push_str(" mac="); usb_push_mac6(g_sip_server_mac_hi, g_sip_server_mac_lo);
                            usb_push_str("\n");
                        } else if (b == 'j') {
                            usb_push_str("SIP CALL END: state="); usb_push_dec(g_call_state);
                            usb_push_str(" err="); usb_push_dec(g_call_last_err);
                            usb_push_str(" sec="); usb_push_dec(g_call_elapsed_sec);
                            usb_push_str(" rtpPkts="); usb_push_dec(g_call_rtp_pkts);
                            usb_push_str(" vu="); usb_push_dec(g_call_vu_level);
                            usb_push_str(" srv="); usb_push_ipv4(g_sip_server_ip);
                            usb_push_str(":"); usb_push_dec(g_sip_server_port);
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
                    g_fp_pad_down = (tx >= 452u && tx <= 892u && ty >= 2220u && ty <= 2660u) ? 1u : 0u;
                    if (g_fp_pad_down) {
                        uint64_t fp_now = silo_fp_probe_safe();
                        uint32_t ipc_now = (uint32_t)((fp_now >> 48) & 1ULL);
                        if (g_fp_last_ipc != 0xFFu && ipc_now != g_fp_last_ipc) g_fp_ipc_edges++;
                        g_fp_last_ipc = ipc_now;
                        g_fp_word = fp_now;
                    }

                    if (g_screen_blanked) {
                        if (is_fresh_down) {
                            g_screen_blanked = 0u;
                            ui_need_redraw = 1;
                        }
                        continue;
                    }
                    if (g_lock_state != 0u) {
                        if (is_fresh_down) {
                            uint32_t lmode = (g_lock_state == 2u) ? 1u : 0u;
                            uint32_t lk = silo_vault_lock_hit_test_mode(lmode, tx, ty);
                            if (lk != 0xFFu) {
                                ui_haptic_click();
                                g_lock_pressed_key = lk;
                                if (lk <= 11u) {
                                    g_lock_pin_state = silo_vault_pin_step(g_lock_pin_state, lk);
                                    if (g_lock_fp_status == 1u) g_lock_fp_status = (lmode == 0u) ? 2u : 0u;
                                } else if (lk == 12u) { /* UNLOCK */
                                    uint64_t pp = g_lock_pin_state & 0xFFFFFFFFULL;
                                    uint64_t pl = (g_lock_pin_state >> 32) & 0xFULL;
                                    uint32_t vfp = 0u;
                                    g_lock_pin_state = 0ULL;
                                    if (vault_verify_pin_any(pp, pl, &vfp)) {
                                        uint64_t fp = silo_secret_kdf_fingerprint(pp, pl);
                                        vault_unlocked      = 1u;
                                        vault_fp32          = (fp >> 32) ? (uint32_t)(fp & 0xFFFFFFFFULL) : vfp;
                                        g_secret_pin_packed = pp;
                                        g_secret_pin_len    = pl;
                                        g_secret_unlocked   = 1u;
                                        g_secret_fp32       = vault_fp32;
                                        vault_hydrate_settings_from_slots();
                                        g_lock_state        = 0u;
                                        g_screen_blanked    = 0u;
                                        g_lock_fp_status    = 3u;
                                        g_lock_pressed_key  = 0xFFu;
                                        active_app          = (g_cfg_home_tab < 5u) ? g_cfg_home_tab : 0u;
                                        if (!g_auto_net_ran && g_vault_auto_net) g_post_pin_auto_net_pend = 1u;
                                        ui_haptic_ring(1ULL);
                                    } else {
                                        g_lock_fp_status = 1u; /* WRONG PIN */
                                    }
                                } else if (lk == 13u && lmode == 1u) { /* HARD LOCK (AFU only) */
                                    vault_hard_lock_zeroize();
                                    vault_unlocked = 0u;
                                    vault_fp32     = 0u;
                                    vault_set_msg("HARD LOCKED");
                                } else if (lk == 14u && lmode == 1u) { /* UDFPS (non-destructive probe; never spoofs auth!) */
                                    uint64_t fp_now = silo_fp_probe_safe();
                                    g_fp_word = fp_now;
                                    if (!g_trusty_fp_probed || (now - last_udfps_probe_cnt) >= (freq * 2ULL)) {
                                        last_udfps_probe_cnt = now;
                                        g_trusty_fp_sweep_res = trusty_guarded_call(3u, 0u, 0u);
                                        g_trusty_fp_probed = 1u;
                                    }
                                    g_lock_ud_status = 3u; /* UNAVAIL - USE PIN */
                                }
                                ui_need_redraw = 1;
                            }
                        }
                        continue;
                    }

                    /* Always test the persistent 5-app bottom dock first! */
                    uint32_t dock_hit = silo_shell_dock_hit_test(tx, ty);
                    if (dock_hit != 0xFFu) {
                        if (is_fresh_down || dock_hit != prev_dock) {
                            prev_dock = dock_hit;
                            ui_haptic_click();
                            if (dock_hit != active_app) {
                                active_app = dock_hit;
                                kbd_open = 0u;
                                g_settings_edit_mode = 0u;
                                settings_zeroize_input();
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
                                    ui_haptic_click();
                                    g_prev_call_btn = cb;
                                    if (cb == 0u) {
                                        g_call_flags ^= 0x01u; /* MUTE */
                                    } else if (cb == 1u) {
                                        g_call_flags ^= 0x02u; /* SPEAKER */
                                    } else if (cb == 2u) {
                                        g_call_flags ^= 0x04u; /* DTMF */
                                        g_call_dtmf_tone = (g_call_flags & 0x04u) ? 0x35u : 0u;
                                        ui_haptic_dtmf(5u);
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
                                        ui_haptic_dtmf((uint64_t)key);
                                        dial_flags &= ~0x08u;
                                        dial_state = silo_ui_dial_step(dial_state, key);
                                        dial_pressed = key;
                                        ui_need_redraw = 1;
                                    } else if (key == 13u) {
                                        ui_haptic_click();
                                        dial_flags &= ~0x08u;
                                        dial_state = silo_ui_dial_step(dial_state, key);
                                        dial_pressed = key;
                                        ui_need_redraw = 1;
                                    } else if (key == 12u) {
                                        if (silo_ui_dial_state_len(dial_state) > 0u) {
                                            dial_flags |= 0x08u;
                                            call_start_from_dialer(dial_state);
                                            ui_haptic_ring(0ULL);
                                        } else {
                                            ui_haptic_click();
                                        }
                                        dial_pressed = key;
                                        ui_need_redraw = 1;
                                    } else if (key == 14u) {
                                        ui_haptic_click();
                                        active_app = 3u; /* Jump straight to VAULT tab! */
                                        dial_pressed = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (key == 15u) {
                                        ui_haptic_click();
                                        (void)silo_ui_draw_key(15u, 1u);
                                        fb_flush_rows(2456u, 260u);
                                        (void)silo_reboot_to_fastboot();
                                    }
                                }
                            }
                        } else if (active_app == 1u) {
                            /* BEEPER v2 (Two-Screen Inbox + Thread View + Dirty-Rect QWERTY Compose) */
                            if (kbd_open && g_beeper_view == 1u) {
                                if (ty >= 1732u && ty <= 1844u && tx >= 1160u) {
                                    /* [X] close compose keyboard */
                                    ui_haptic_click();
                                    kbd_open = 0u;
                                    prev_key = 0xFFu;
                                    ui_need_redraw = 1;
                                } else if (ty < 1732u) {
                                    uint32_t btn = silo_beeper_v2_hit_test(1u, 1u, tx, ty);
                                    if (btn == 0u) {
                                        ui_haptic_click();
                                        kbd_open = 0u;
                                        prev_key = 0xFFu;
                                        g_beeper_view = 0u;
                                        g_beeper_pressed = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (btn == 1u) {
                                        ui_haptic_click();
                                        (void)beeper_wifi_fetch_messages(g_beeper_sel_slot, 0);
                                        ui_need_redraw = 1;
                                    }
                                } else {
                                    /* Dirty-rect QWERTY keyboard tap (ZERO full-screen flash!) */
                                    uint32_t k = silo_kbd_hit_test(tx, ty, kbd_mode);
                                    if (k != 0xFFu) {
                                        ui_haptic_click();
                                        if (k == 0x0Fu) {
                                            kbd_mode = (kbd_mode == 0u) ? 2u : ((kbd_mode == 2u) ? 1u : 0u);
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
                                            if (compose_len > 0u) {
                                                beeper_send_composed_reply(g_beeper_sel_slot, compose_buf, compose_len);
                                                compose_len = 0u;
                                                ui_haptic_ring(1ULL);
                                            }
                                            kbd_open = 0u;
                                            prev_key = 0xFFu;
                                            (void)beeper_wifi_fetch_messages(g_beeper_sel_slot, 0);
                                            ui_need_redraw = 1;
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
                            } else {
                                uint32_t btn = silo_beeper_v2_hit_test(g_beeper_view, 0u, tx, ty);
                                if (btn != 0xFFu) {
                                    ui_haptic_click();
                                    if (g_beeper_view == 0u) {
                                        if (btn <= 5u && g_beeper_slots[btn].present) {
                                            g_beeper_sel_slot = btn;
                                            g_beeper_slots[btn].unread = 0u;
                                            g_beeper_view = 1u;
                                            g_beeper_pressed = 0xFFu;
                                            (void)beeper_wifi_fetch_messages(btn, 0);
                                        } else if (btn == 6u) {
                                            g_beeper_pressed = 6u;
                                            char sync_msg[64];
                                            (void)beeper_wifi_sync_any(&ui_need_redraw, sync_msg, sizeof(sync_msg));
                                            settings_set_msg(sync_msg);
                                        }
                                    } else {
                                        if (btn == 0u) {
                                            kbd_open = 0u;
                                            prev_key = 0xFFu;
                                            g_beeper_view = 0u;
                                            g_beeper_pressed = 0xFFu;
                                        } else if (btn == 1u) {
                                            g_beeper_pressed = 1u;
                                            (void)beeper_wifi_fetch_messages(g_beeper_sel_slot, 0);
                                        } else if (btn == 2u) {
                                            kbd_open = 1u;
                                            prev_key = 0xFFu;
                                        } else if (btn == 3u) {
                                            g_beeper_pressed = 3u;
                                            if (compose_len > 0u) {
                                                beeper_send_composed_reply(g_beeper_sel_slot, compose_buf, compose_len);
                                                compose_len = 0u;
                                                ui_haptic_ring(1ULL);
                                                (void)beeper_wifi_fetch_messages(g_beeper_sel_slot, 0);
                                            }
                                        }
                                    }
                                    ui_need_redraw = 1;
                                }
                            }
                        } else if (active_app == 2u) {
                            /* Realistic Portrait Camera controls: FLIP/EV-/EV+/GRID/ROT/MIR + REVIEW/SHUTTER/RELOCK */
                            if (ty >= 2044u && ty < 2132u) {
                                if (tx >= 42u && tx < 242u) {
                                    /* FLIP: Front IMX858 1080p 3T C-PHY <-> Rear S5KGNK 640x480 4L D-PHY */
                                    ui_haptic_click();
                                    if (g_cam_live_on && !g_hw.is_qemu_virt) {
                                        (void)silo_cam_sensor_stop_stream(g_cam_sensor_sel);
                                    }
                                    g_cam_sensor_sel   ^= 1u;
                                    g_cam_test_pat      = g_cam_sensor_sel ? 0xB0u : 0x00u;
                                    g_cam_rot_mode      = g_cam_sensor_sel ? 0u : 1u;
                                    g_cam_review_mode   = 0u;
                                    g_cam_last_real_dma = 0xFFu;
                                    cam_mode            = (uint64_t)g_cam_sensor_sel;
                                    cam_live_enter(g_cam_sensor_sel, g_cam_test_pat, &cam_sid);
                                    if (!g_hw.is_qemu_virt && g_cam_sensor_sel == 1u) {
                                        uint64_t fp = silo_cam_front_probe();
                                        if (fp >> 63) g_cam_front_id = (uint32_t)(fp & 0xFFFFULL);
                                    }
                                    settings_save_cam_to_vault();
                                    ui_need_redraw = 1;
                                } else if (tx >= 254u && tx < 454u) {
                                    ui_haptic_click();
                                    if (g_cam_ev_step > 0u) cam_apply_ev_step(g_cam_ev_step - 1u);
                                    settings_save_cam_to_vault();
                                    ui_need_redraw = 1;
                                } else if (tx >= 466u && tx < 666u) {
                                    ui_haptic_click();
                                    if (g_cam_ev_step < 4u) cam_apply_ev_step(g_cam_ev_step + 1u);
                                    settings_save_cam_to_vault();
                                    ui_need_redraw = 1;
                                } else if (tx >= 678u && tx < 878u) {
                                    ui_haptic_click();
                                    g_cam_grid_on ^= 1u;
                                    cam_flags = (uint64_t)g_cam_grid_on;
                                    settings_save_cam_to_vault();
                                    ui_need_redraw = 1;
                                } else if (tx >= 890u && tx < 1090u) {
                                    ui_haptic_click();
                                    uint32_t r = g_cam_rot_mode & 3u;
                                    g_cam_rot_mode = (r <= 1u) ? 2u : (r == 2u ? 3u : 0u);
                                    settings_save_cam_to_vault();
                                    ui_need_redraw = 1;
                                } else if (tx >= 1102u && tx < 1302u) {
                                    ui_haptic_click();
                                    g_cam_rot_mode = ((g_cam_rot_mode & 3u) == 0u) ? 1u : 0u;
                                    settings_save_cam_to_vault();
                                    ui_need_redraw = 1;
                                }
                            } else if (tx >= 84u && tx < 364u && ty >= 2316u && ty < 2476u) {
                                /* REVIEW / LIVE toggle */
                                ui_haptic_click();
                                if (g_cam_review_mode) {
                                    g_cam_review_mode = 0u;
                                    g_cam_last_real_dma = 0xFFu;
                                } else if (g_cam_has_snap) {
                                    g_cam_review_mode = 1u;
                                }
                                ui_need_redraw = 1;
                            } else if (tx >= 522u && tx < 822u && ty >= 2246u && ty < 2546u) {
                                /* Big white SHUTTER: copy live DMA -> CAM_SNAP_BASE & review, or exit REVIEW */
                                ui_haptic_click();
                                if (g_cam_review_mode) {
                                    g_cam_review_mode = 0u;
                                    g_cam_last_real_dma = 0xFFu;
                                    ui_need_redraw = 1;
                                } else {
                                    cam_shutter_down = 1;
                                    fb_fill_rect(42u, 336u, 1260u, 1680u, FB_WHITE);
                                    cam_draw_shutter_btn(1);
                                    fb_flush_rows(336u, 1680u);
                                    fb_flush_rows(2246u, 300u);
                                    if (!g_hw.is_qemu_virt && g_cam_live_on) {
                                        uint32_t is_1080p = (g_cam_sensor_sel && (g_cam_test_pat & 0x10u)) ? 1u : 0u;
                                        uint64_t fbytes = is_1080p ? 2592000ULL : 384000ULL;
                                        uint32_t fwords = (uint32_t)(fbytes >> 2);
                                        el2_dcache_civac_range(CAM_DMA_BASE, fbytes);
                                        const uint32_t * src = (const uint32_t *)(uintptr_t)CAM_DMA_BASE;
                                        uint32_t * dst = (uint32_t *)(uintptr_t)CAM_SNAP_BASE;
                                        for (uint32_t i = 0u; i < fwords; i++) dst[i] = src[i];
                                        el2_dcache_clean_range(CAM_SNAP_BASE, fbytes);
                                        g_cam_snap_is_1080p = is_1080p;
                                        g_cam_has_snap = 1u;
                                        g_cam_snap_count++;
                                        cam_shots = (uint64_t)g_cam_snap_count;
                                        g_cam_review_mode = 1u;
                                    }
                                    (void)cam_mode; (void)cam_dom; (void)cam_sid; (void)cam_shots; (void)cam_flags;
                                }
                            } else if (tx >= 980u && tx < 1260u && ty >= 2316u && ty < 2476u) {
                                /* RELOCK CSIS6 */
                                ui_haptic_click();
                                cam_dom = silo_camera_probe_domains();
                                g_cam_review_mode = 0u;
                                g_cam_last_real_dma = 0xFFu;
                                cam_live_enter(g_cam_sensor_sel, g_cam_test_pat, &cam_sid);
                                g_cam_ops = silo_cam_ops_set_status(g_cam_ops, 1u, (g_cam_csis_stat & 0xFFu) ? 1u : 0u);
                                ui_need_redraw = 1;
                            }
                        } else if (active_app == 3u) {
                            /* VAULT: Locked PIN keypad (SiloVault + SiloSecretStore) OR Unlocked 8-slot manager */
                            if (g_secret_unlocked != 0u) {
                                if (g_vault_edit_slot <= 16u) {
                                    if (tx >= 1084u && tx < 1284u && ty >= 1656u && ty < 1724u) {
                                        ui_haptic_click();
                                        g_vault_edit_slot = 0xFFu;
                                        g_vault_edit_len  = 0u;
                                        silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                                        prev_key = 0xFFu;
                                        vault_set_msg("EDIT CANCELED");
                                        ui_need_redraw = 1;
                                    } else if (ty >= 1860u) {
                                        uint32_t k = silo_kbd_hit_test(tx, ty, kbd_mode);
                                        if (k != 0xFFu) {
                                            ui_haptic_click();
                                            if (k == 0x0Fu && g_vault_edit_slot < 16u) {
                                                kbd_mode = (kbd_mode == 0u) ? 2u : ((kbd_mode == 2u) ? 1u : 0u);
                                                prev_key = 0xFFu;
                                                (void)silo_kbd_draw(kbd_mode, 0xFFu);
                                                fb_flush_rows(1860u, 856u);
                                            } else if (k == 0x08u) {
                                                if (g_vault_edit_len > 0u) g_vault_edit_buf[--g_vault_edit_len] = '\0';
                                                prev_key = k;
                                                ui_need_redraw = 1;
                                            } else if (k == 0x0Du) {
                                                if (g_vault_edit_slot == 16u) {
                                                    if (g_vault_edit_len >= 4u && g_vault_edit_len <= 8u) {
                                                        uint64_t new_pp = 0ULL;
                                                        for (uint32_t i = 0u; i < g_vault_edit_len; i++) {
                                                            new_pp = (new_pp << 4) | (uint64_t)(g_vault_edit_buf[i] - '0');
                                                        }
                                                        uint64_t new_pl = (uint64_t)g_vault_edit_len;
                                                        silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                                                        g_vault_edit_len  = 0u;
                                                        g_vault_edit_slot = 0xFFu;
                                                        prev_key = 0xFFu;
                                                        if (vault_change_pin_reencrypt(new_pp, new_pl, g_vault_gpt_b3)) {
                                                            vault_fp32 = g_secret_fp32;
                                                        } else {
                                                            vault_set_msg("PIN UPDATE FAILED");
                                                        }
                                                    } else {
                                                        silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                                                        g_vault_edit_len  = 0u;
                                                        g_vault_edit_slot = 0xFFu;
                                                        prev_key = 0xFFu;
                                                        vault_set_msg("PIN MUST BE 4-8 DIGITS");
                                                    }
                                                } else {
                                                    uint32_t es = g_vault_edit_slot;
                                                    uint32_t el = (g_vault_edit_len <= 48u) ? g_vault_edit_len : 48u;
                                                    char slbl[20];
                                                    uint32_t ll = 0u;
                                                    if (g_secret_occ_mask & (uint16_t)(1u << es)) {
                                                        for (uint32_t c = 0u; c < 16u; c++) {
                                                            uint8_t ch = g_secret_slots[es][12u + c];
                                                            if (ch == 0u) break;
                                                            slbl[ll++] = (char)ch;
                                                        }
                                                        slbl[ll] = '\0';
                                                    }
                                                    if (ll == 0u) (void)vlt_copy_str(slbl, sizeof(slbl), 0u, vault_default_slot_label(es));
                                                    int ok = secret_put_slot_internal(es, slbl, (const uint8_t *)g_vault_edit_buf, el, 1);
                                                    silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                                                    g_vault_edit_len  = 0u;
                                                    g_vault_edit_slot = 0xFFu;
                                                    prev_key = 0xFFu;
                                                    if (g_vault_reveal_slot == es) {
                                                        g_vault_reveal_slot = 0xFFu;
                                                        silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
                                                    }
                                                    if (ok) {
                                                        char saved_msg[64];
                                                        (void)vlt_copy_str(saved_msg, sizeof(saved_msg), 0u, g_vault_ui_msg);
                                                        vault_hydrate_settings_from_slots();
                                                        vault_set_msg(saved_msg);
                                                    }
                                                }
                                                ui_need_redraw = 1;
                                            } else if (g_vault_edit_slot == 16u) {
                                                if (k >= '0' && k <= '9' && g_vault_edit_len < 8u) {
                                                    g_vault_edit_buf[g_vault_edit_len++] = (char)k;
                                                    g_vault_edit_buf[g_vault_edit_len] = '\0';
                                                }
                                                prev_key = k;
                                                ui_need_redraw = 1;
                                            } else if (k >= 0x20u && k <= 0x7Eu) {
                                                if (g_vault_edit_len < 48u) {
                                                    g_vault_edit_buf[g_vault_edit_len++] = (char)k;
                                                    g_vault_edit_buf[g_vault_edit_len] = '\0';
                                                }
                                                prev_key = k;
                                                ui_need_redraw = 1;
                                            }
                                        }
                                    }
                                } else if (ty >= 1700u && ty < 1796u) {
                                    if (tx >= 720u && tx < 960u) {
                                        ui_haptic_click();
                                        silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                                        g_vault_edit_len  = 0u;
                                        g_vault_edit_slot = 16u;
                                        kbd_mode = 1u;
                                        prev_key = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (tx >= 976u && tx < 1284u) {
                                        ui_haptic_click();
                                        g_vault_auto_net ^= 1u;
                                        settings_save_cfg3(g_vault_auto_net ? "AUTO-NET ON" : "AUTO-NET OFF");
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 1836u && ty < 1920u) {
                                    if (tx >= 60u && tx < 284u) {
                                        ui_haptic_click();
                                        g_cfg_wifi_en ^= 1u;
                                        settings_save_cfg3(g_cfg_wifi_en ? "WIFI ON" : "WIFI OFF");
                                        ui_need_redraw = 1;
                                    } else if (tx >= 300u && tx < 524u) {
                                        ui_haptic_click();
                                        g_cfg_cell_en ^= 1u;
                                        settings_save_cfg3(g_cfg_cell_en ? "CELL ON" : "CELL OFF");
                                        ui_need_redraw = 1;
                                    } else if (tx >= 540u && tx < 764u) {
                                        ui_haptic_click();
                                        g_cfg_cell_slot = (g_cfg_cell_slot == 0u) ? 1u : 0u;
                                        settings_save_cfg3(g_cfg_cell_slot ? "SIM SLOT 1" : "SIM SLOT 0");
                                        ui_need_redraw = 1;
                                    } else if (tx >= 780u && tx < 1020u) {
                                        ui_haptic_click();
                                        g_cfg_cell_pdp = (g_cfg_cell_pdp == 1u) ? 2u : ((g_cfg_cell_pdp == 2u) ? 3u : 1u);
                                        settings_save_cfg3((g_cfg_cell_pdp == 2u) ? "PDP IPV6" : ((g_cfg_cell_pdp == 3u) ? "PDP V4V6" : "PDP IPV4"));
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1036u && tx < 1284u) {
                                        ui_haptic_click();
                                        g_cfg_cell_rat = (g_cfg_cell_rat == 0x00000080u) ? 0x000403FEu : 0x00000080u;
                                        settings_save_cfg3((g_cfg_cell_rat == 0x000403FEu) ? "RAT NR+LTE" : "RAT LTE");
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 344u && ty < 412u) {
                                    if (tx >= 504u && tx < 672u) {
                                        ui_haptic_click();
                                        g_vault_ui_page ^= 1u;
                                        g_vault_reveal_slot = 0xFFu;
                                        silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
                                        ui_need_redraw = 1;
                                    } else if (tx >= 688u && tx < 912u) {
                                        ui_haptic_click();
                                        (void)silo_ufs_store_save();
                                        ui_need_redraw = 1;
                                    } else if (tx >= 928u && tx < 1100u) {
                                        ui_haptic_click();
                                        vault_hydrate_settings_from_slots();
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1116u && tx < 1284u) {
                                        ui_haptic_click();
                                        vault_hard_lock_zeroize();
                                        vault_unlocked  = 0u;
                                        vault_fp32      = 0u;
                                        vault_pin_state = 0ULL;
                                        vault_set_msg("HARD LOCKED");
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 446u && ty < 446u + 8u * 144u) {
                                    uint32_t row = (ty - 446u) / 144u;
                                    uint32_t s = (g_vault_ui_page ? 8u : 0u) + row;
                                    uint32_t ry = 446u + row * 144u;
                                    if (s < 16u && ty >= ry + 28u && ty < ry + 104u) {
                                        if (tx >= 776u && tx < 944u) {
                                            ui_haptic_click();
                                            if (g_vault_reveal_slot == s) {
                                                g_vault_reveal_slot = 0xFFu;
                                                silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
                                            } else if (g_secret_occ_mask & (uint16_t)(1u << s)) {
                                                uint8_t pt[52];
                                                uint32_t pn = secret_read_slot_plain(s, pt, 48u);
                                                silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
                                                for (uint32_t i = 0u; i < pn; i++) {
                                                    uint8_t ch = pt[i];
                                                    g_vault_reveal_buf[i] = (ch >= 32u && ch <= 126u) ? (char)ch : '?';
                                                }
                                                g_vault_reveal_buf[pn] = '\0';
                                                silo_zero_volatile(pt, sizeof(pt));
                                                g_vault_reveal_slot = (pn > 0u) ? s : 0xFFu;
                                                if (pn == 0u) vault_set_msg("AUTH FAIL / WRONG PIN");
                                            }
                                            ui_need_redraw = 1;
                                        } else if (tx >= 960u && tx < 1128u) {
                                            ui_haptic_click();
                                            silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                                            g_vault_edit_len = 0u;
                                            if (g_secret_occ_mask & (uint16_t)(1u << s)) {
                                                uint8_t pt[52];
                                                uint32_t pn = secret_read_slot_plain(s, pt, 48u);
                                                for (uint32_t i = 0u; i < pn && i < 48u; i++) {
                                                    g_vault_edit_buf[i] = (char)pt[i];
                                                    g_vault_edit_len++;
                                                }
                                                g_vault_edit_buf[g_vault_edit_len] = '\0';
                                                silo_zero_volatile(pt, sizeof(pt));
                                            }
                                            g_vault_edit_slot = s;
                                            kbd_mode = 2u;
                                            prev_key = 0xFFu;
                                            ui_need_redraw = 1;
                                        } else if (tx >= 1144u && tx < 1284u) {
                                            ui_haptic_click();
                                            if (g_secret_occ_mask & (uint16_t)(1u << s)) {
                                                int wok = secret_delete_slot_internal(s, 1);
                                                if (g_vault_reveal_slot == s) {
                                                    g_vault_reveal_slot = 0xFFu;
                                                    silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
                                                }
                                                if (s == 2u || s == 8u || s == 10u || s == 12u) {
                                                    vault_hydrate_settings_from_slots();
                                                }
                                                if (wok && g_ufs_store_ready && !g_hw.is_qemu_virt) vault_set_msg("WIPED - SAVED UFS");
                                                else if (!wok) vault_set_msg("WIPED RAM - UFS FAIL");
                                            }
                                            ui_need_redraw = 1;
                                        }
                                    }
                                }
                            } else {
                                uint32_t vk = silo_vault_hit_test(tx, ty);
                                if (vk != 0xFFu) {
                                    ui_haptic_click();
                                    if (vk <= 11u) {
                                        vault_pin_state = silo_vault_pin_step(vault_pin_state, vk);
                                    } else if (vk == 12u) { /* VERIFY */
                                        uint64_t pp = vault_pin_state & 0xFFFFFFFFULL;
                                        uint64_t pl = (vault_pin_state >> 32) & 0xFULL;
                                        uint32_t vfp = 0u;
                                        vault_pin_state = 0ULL;
                                        if (vault_verify_pin_any(pp, pl, &vfp)) {
                                            uint64_t fp = silo_secret_kdf_fingerprint(pp, pl);
                                            vault_unlocked      = 1u;
                                            vault_fp32          = (fp >> 32) ? (uint32_t)(fp & 0xFFFFFFFFULL) : vfp;
                                            g_secret_pin_packed = pp;
                                            g_secret_pin_len    = pl;
                                            g_secret_unlocked   = 1u;
                                            g_secret_fp32       = vault_fp32;
                                            vault_hydrate_settings_from_slots();
                                            if (g_vault_auto_net && g_saved_wifi_ready && g_wifi_dhcp_ip == 0u) {
                                                vault_set_msg("AUTO-NET: CONNECTING WI-FI...");
                                                if (!g_wifi_booted) (void)wifi_boot_from_ufs(&wifi_word);
                                                if (g_wifi_booted) {
                                                    uint8_t psk_tmp[64];
                                                    uint32_t plen = secret_read_slot_plain(3u, psk_tmp, 48u);
                                                    uint32_t smask = 0u, jst = 0u, lst = 0u; int32_t ferr = 0;
                                                    int ok = wifi_join_direct((const uint8_t *)g_saved_wifi_ssid,
                                                                              g_saved_wifi_ssid_len,
                                                                              plen ? psk_tmp : 0, plen,
                                                                              &smask, &jst, &lst, &ferr);
                                                    silo_zero_volatile(psk_tmp, sizeof(psk_tmp));
                                                    if (ok) {
                                                        wifi_run_dhcp_and_ping();
                                                        if (g_wifi_dhcp_ip != 0u) {
                                                            char sync_msg[64];
                                                            (void)beeper_wifi_sync_any(&ui_need_redraw, sync_msg, sizeof(sync_msg));
                                                            vault_set_msg(sync_msg);
                                                        } else {
                                                            vault_set_msg("AUTO-NET: DHCP PENDING");
                                                        }
                                                    } else {
                                                        vault_set_msg("AUTO-NET: WIFI JOIN FAILED");
                                                    }
                                                }
                                            }
                                            ui_haptic_ring(1ULL);
                                        } else {
                                            vault_unlocked = 0u;
                                            vault_fp32     = 0u;
                                        }
                                    } else if (vk == 13u) { /* LOCK */
                                        g_secret_pin_packed   = 0ULL;
                                        g_secret_pin_len      = 0ULL;
                                        g_secret_unlocked     = 0u;
                                        g_secret_fp32         = 0u;
                                        vault_unlocked        = 0u;
                                        vault_fp32            = 0u;
                                        vault_pin_state       = 0ULL;
                                        g_saved_wifi_ready    = 0u;
                                        g_vault_reveal_slot   = 0xFFu;
                                        silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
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
                            }
                        } else if (active_app == 4u) {
                            /* SYS Tab: 4-Way Sub-Tab [0 = BOOT LOG | 1 = RADIO & NET | 2 = HW CHIPS | 3 = SETTINGS] */
                            if (sys_subtab == 3u) {
                                if (g_settings_page == 0u || g_settings_page == 4u) {
                                    uint32_t sf = shield_current_ui_flags();
                                    uint32_t sb = silo_settings_hit_test(g_settings_page, tx, ty);
                                    if (sb != 0xFFu && silo_settings_is_btn_enabled(g_settings_page, sb, sf)) {
                                        ui_haptic_click();
                                        g_settings_prev_btn = sb;
                                        if (g_settings_page == 0u) {
                                            if (sb == 0u) shield_apply_airplane(!g_cfg_airplane);
                                            else if (sb == 1u) shield_apply_wifi(!g_cfg_wifi_en);
                                            else if (sb == 2u) shield_apply_cellular(!g_cfg_cell_en);
                                            else if (sb == 3u) shield_apply_lockdown(!g_cfg_lockdown);
                                            else if (sb == 4u) { g_settings_page = 1u; g_settings_prev_btn = 0xFFu; }
                                            else if (sb == 5u) { sys_subtab = 1u; prev_radio_btn = 0xFFu; }
                                            else if (sb == 6u) { g_settings_page = 3u; g_settings_prev_btn = 0xFFu; }
                                            else if (sb == 7u) { g_settings_page = 4u; g_settings_prev_btn = 0xFFu; }
                                        } else {
                                            if (sb == 0u) { g_settings_page = 0u; g_settings_prev_btn = 0xFFu; }
                                            else if (sb == 1u) shield_apply_lockdown(!g_cfg_lockdown);
                                            else if (sb == 2u) shield_apply_dev_usb_trap(!g_cfg_dev_trap);
                                            else if (sb == 3u) shield_run_tripwire_self_test();
                                        }
                                        ui_need_redraw = 1;
                                    }
                                    continue;
                                }
                                if (g_settings_edit_mode != 0u) {
                                    if (tx >= 872u && tx < 1072u && ty >= 1656u && ty < 1724u) {
                                        ui_haptic_click();
                                        g_settings_edit_mode = 0u;
                                        settings_zeroize_input();
                                        prev_key = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (g_settings_edit_mode == 1u && tx >= 1088u && tx < 1304u && ty >= 1656u && ty < 1724u) {
                                        ui_haptic_click();
                                        g_settings_pass_hide ^= 1u;
                                        settings_draw_input_bar();
                                        fb_flush_rows(1656u, 198u);
                                    } else if (ty >= 1860u) {
                                        uint32_t k = silo_kbd_hit_test(tx, ty, kbd_mode);
                                        if (k != 0xFFu) {
                                            ui_haptic_click();
                                            if (k == 0x0Fu) {
                                                kbd_mode = (kbd_mode == 0u) ? 2u : ((kbd_mode == 2u) ? 1u : 0u);
                                                prev_key = 0xFFu;
                                                (void)silo_kbd_draw(kbd_mode, 0xFFu);
                                                fb_flush_rows(1860u, 856u);
                                            } else if (k == 0x08u) {
                                                if (g_settings_input_len > 0u) g_settings_input[--g_settings_input_len] = '\0';
                                                prev_key = k;
                                                uint64_t b = silo_kbd_key_bounds(k, kbd_mode);
                                                (void)silo_kbd_draw_key(k, kbd_mode, 1u);
                                                settings_draw_input_bar();
                                                fb_flush_rows(1732u, 112u);
                                                if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                            } else if (k == 0x0Du) {
                                                prev_key = 0xFFu;
                                                if (g_settings_edit_mode == 2u) {
                                                    /* MANUAL SSID -> move to PASS prompt */
                                                    if (g_settings_input_len > 0u) {
                                                        uint32_t sl = (g_settings_input_len <= 32u) ? g_settings_input_len : 32u;
                                                        for (uint32_t i = 0u; i < sl; i++) g_settings_target_ssid[i] = g_settings_input[i];
                                                        g_settings_target_ssid[sl] = '\0';
                                                        g_settings_target_ssid_len = sl;
                                                        settings_zeroize_input();
                                                        g_settings_edit_mode = 1u;
                                                        g_settings_pass_hide = 1u;
                                                        kbd_mode = 2u;
                                                    } else {
                                                        g_settings_edit_mode = 0u;
                                                        settings_set_msg("EMPTY SSID CANCELED");
                                                    }
                                                } else if (g_settings_edit_mode == 1u) {
                                                    /* WIFI PASS -> boot if needed, join, zeroize password, DHCP! */
                                                    uint8_t psk_tmp[64];
                                                    uint32_t plen = (g_settings_input_len <= 64u) ? g_settings_input_len : 64u;
                                                    for (uint32_t i = 0u; i < plen; i++) psk_tmp[i] = (uint8_t)g_settings_input[i];
                                                    settings_zeroize_input();
                                                    g_settings_edit_mode = 0u;
                                                    settings_set_msg("JOINING WI-FI...");
                                                    settings_draw(s2mpu_mode, modem_word, kbd_mode, 0xFFu);
                                                    fb_flush();
                                                    if (!g_wifi_booted) (void)wifi_boot_from_ufs(&wifi_word);
                                                    uint32_t smask = 0u, jst = 0u, lst = 0u;
                                                    int32_t ferr = 0;
                                                    int ok = wifi_join_direct((const uint8_t *)g_settings_target_ssid,
                                                                              g_settings_target_ssid_len,
                                                                              psk_tmp, plen, &smask, &jst, &lst, &ferr);
                                                    int wifi_saved = 0;
                                                    if (ok) {
                                                        wifi_saved = settings_save_wifi_to_vault(g_settings_target_ssid,
                                                                                                 g_settings_target_ssid_len,
                                                                                                 (const char *)psk_tmp, plen);
                                                    }
                                                    volatile uint8_t * vp = psk_tmp;
                                                    for (uint32_t i = 0u; i < 64u; i++) vp[i] = 0u;
                                                    if (ok) {
                                                        settings_set_msg("ASSOCIATED - GETTING DHCP...");
                                                        settings_draw_input_bar();
                                                        fb_flush_rows(1732u, 112u);
                                                        wifi_run_dhcp_and_ping();
                                                        char m[64];
                                                        uint32_t p = 0u;
                                                        if (g_wifi_dhcp_ip != 0u) {
                                                            p = settings_append_str(m, sizeof(m), p, wifi_saved ? "SAVED " : "NO-SAVE ");
                                                            p = settings_append_str(m, sizeof(m), p, g_wifi_cur_ssid);
                                                            p = settings_append_str(m, sizeof(m), p, " ");
                                                            (void)settings_append_ipv4(m, sizeof(m), p, g_wifi_dhcp_ip);
                                                            ui_haptic_ring(1ULL);
                                                        } else {
                                                            p = settings_append_str(m, sizeof(m), p, wifi_saved ? "SAVED - TAP DHCP RENEW" : "ASSOC OK (NOT SAVED)");
                                                        }
                                                        settings_set_msg(m);
                                                    } else {
                                                        settings_set_msg("JOIN FAILED - CHECK PASSWORD/SIGNAL");
                                                    }
                                                } else if (g_settings_edit_mode == 3u) {
                                                    /* BEEPER HOST IP[:PORT] */
                                                    uint32_t nip = 0u, npt = 23373u;
                                                    if (settings_parse_host_port(g_settings_input, g_settings_input_len, &nip, &npt)) {
                                                        g_beeper_direct_ip     = nip;
                                                        g_beeper_direct_port   = npt;
                                                        g_beeper_proxy_ip      = nip;
                                                        g_beeper_direct_mac_hi = 0u;
                                                        g_beeper_direct_mac_lo = 0u;
                                                        g_beeper_proxy_mac_hi  = 0u;
                                                        g_beeper_proxy_mac_lo  = 0u;
                                                        int bsav = settings_save_beeper_to_vault(nip, npt);
                                                        char m[64];
                                                        uint32_t p = 0u;
                                                        p = settings_append_str(m, sizeof(m), p, bsav ? "SAVED " : "SET(NO UFS) ");
                                                        p = settings_append_ipv4(m, sizeof(m), p, nip);
                                                        p = settings_append_str(m, sizeof(m), p, ":");
                                                        (void)settings_append_u32(m, sizeof(m), p, npt);
                                                        settings_set_msg(m);
                                                    } else {
                                                        settings_set_msg("INVALID IP (USE A.B.C.D:PORT)");
                                                    }
                                                    settings_zeroize_input();
                                                    g_settings_edit_mode = 0u;
                                                }
                                                ui_need_redraw = 1;
                                            } else if (k >= 0x20u && k <= 0x7Eu) {
                                                uint32_t maxl = (g_settings_edit_mode == 2u) ? 32u : 63u;
                                                if (g_settings_input_len < maxl) {
                                                    g_settings_input[g_settings_input_len++] = (char)k;
                                                    g_settings_input[g_settings_input_len] = '\0';
                                                }
                                                prev_key = k;
                                                uint64_t b = silo_kbd_key_bounds(k, kbd_mode);
                                                (void)silo_kbd_draw_key(k, kbd_mode, 1u);
                                                settings_draw_input_bar();
                                                fb_flush_rows(1732u, 112u);
                                                if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                                            }
                                        }
                                    }
                                } else if (tx >= 40u && tx < 320u && ty >= 286u && ty < 364u) {
                                    ui_haptic_click();
                                    g_settings_page = 0u; g_settings_prev_btn = 0xFFu; ui_need_redraw = 1;
                                } else if (tx >= 960u && tx < 1304u && ty >= 286u && ty < 364u) {
                                    ui_haptic_click();
                                    sys_subtab = 2u; prev_hwdash_btn = 0xFFu; ui_need_redraw = 1;
                                } else if (g_saved_wifi_ready != 0u && tx >= 960u && tx < 1284u && ty >= 408u && ty < 480u) {
                                    /* JOIN SAVED: decrypt Slot 3 PSK into local stack buffer, join, zeroize! */
                                    ui_haptic_click();
                                    settings_set_msg("JOINING SAVED WI-FI...");
                                    settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                    if (!g_wifi_booted) (void)wifi_boot_from_ufs(&wifi_word);
                                    if (g_wifi_booted) {
                                        uint8_t psk_tmp[64];
                                        uint32_t plen = secret_read_slot_plain(3u, psk_tmp, 48u);
                                        uint32_t smask = 0u, jst = 0u, lst = 0u; int32_t ferr = 0;
                                        int ok = wifi_join_direct((const uint8_t *)g_saved_wifi_ssid,
                                                                  g_saved_wifi_ssid_len,
                                                                  plen ? psk_tmp : 0, plen,
                                                                  &smask, &jst, &lst, &ferr);
                                        silo_zero_volatile(psk_tmp, sizeof(psk_tmp));
                                        if (ok) {
                                            wifi_run_dhcp_and_ping();
                                            char m[64];
                                            uint32_t p = settings_append_str(m, sizeof(m), 0u, "JOINED ");
                                            p = settings_append_str(m, sizeof(m), p, g_saved_wifi_ssid);
                                            if (g_wifi_dhcp_ip) {
                                                p = settings_append_str(m, sizeof(m), p, " ");
                                                (void)settings_append_ipv4(m, sizeof(m), p, g_wifi_dhcp_ip);
                                            }
                                            settings_set_msg(m);
                                        } else {
                                            settings_set_msg("SAVED JOIN FAILED");
                                        }
                                    } else {
                                        settings_set_msg("WIFI BOOT FAILED");
                                    }
                                    ui_need_redraw = 1;
                                } else if (ty >= 516u && ty < 604u) {
                                    if (tx >= 60u && tx < 452u) {
                                        /* BOOT & SCAN */
                                        ui_haptic_click();
                                        if (!g_wifi_booted) {
                                            settings_set_msg("BOOTING BCM4390 FROM UFS...");
                                            settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                            (void)wifi_boot_from_ufs(&wifi_word);
                                        }
                                        if (g_wifi_booted) {
                                            settings_set_msg("SCANNING 2.4/5/6 GHZ WI-FI...");
                                            settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                            uint8_t st = 0u; uint16_t fl = 0u;
                                            (void)wifi_escan_collect(0, 0, &st, &fl);
                                            char m[64];
                                            uint32_t p = settings_append_str(m, sizeof(m), 0u, "FOUND ");
                                            p = settings_append_u32(m, sizeof(m), p, g_wifi_ap_cnt);
                                            (void)settings_append_str(m, sizeof(m), p, " WI-FI NETWORKS");
                                            settings_set_msg(m);
                                        } else {
                                            settings_set_msg("WIFI BOOT FAILED (CHECK UFS/PCIE)");
                                        }
                                        ui_need_redraw = 1;
                                    } else if (tx >= 472u && tx < 864u) {
                                        /* MANUAL SSID */
                                        ui_haptic_click();
                                        settings_zeroize_input();
                                        g_settings_edit_mode = 2u;
                                        kbd_mode = 2u;
                                        prev_key = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (tx >= 884u && tx < 1284u) {
                                        /* DHCP RENEW */
                                        ui_haptic_click();
                                        if (g_wifi_booted) {
                                            settings_set_msg("RUNNING DHCP...");
                                            settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                            wifi_run_dhcp_and_ping();
                                            if (g_wifi_dhcp_ip != 0u) {
                                                char m[64];
                                                uint32_t p = settings_append_str(m, sizeof(m), 0u, "DHCP OK: ");
                                                (void)settings_append_ipv4(m, sizeof(m), p, g_wifi_dhcp_ip);
                                                settings_set_msg(m);
                                            } else {
                                                settings_set_msg("DHCP FAILED (JOIN AN AP FIRST)");
                                            }
                                        } else {
                                            settings_set_msg("TAP BOOT & SCAN FIRST");
                                        }
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 628u && ty < 1228u && g_wifi_ap_cnt > 0u) {
                                    uint32_t idx = (ty - 628u) / 120u;
                                    uint32_t show = (g_wifi_ap_cnt < 5u) ? g_wifi_ap_cnt : 5u;
                                    if (idx < show && tx >= 60u && tx < 1284u) {
                                        ui_haptic_click();
                                        uint32_t sl = g_wifi_aps[idx].ssid_len;
                                        for (uint32_t k = 0u; k < sl; k++) g_settings_target_ssid[k] = g_wifi_aps[idx].ssid[k];
                                        g_settings_target_ssid[sl] = '\0';
                                        g_settings_target_ssid_len = sl;
                                        if (g_wifi_aps[idx].rsn == 0u) {
                                            settings_set_msg("JOINING OPEN NETWORK...");
                                            settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                            uint32_t smask = 0u, jst = 0u, lst = 0u; int32_t ferr = 0;
                                            if (wifi_join_direct((const uint8_t *)g_settings_target_ssid, sl,
                                                                 0, 0u, &smask, &jst, &lst, &ferr)) {
                                                int wsav = settings_save_wifi_to_vault(g_settings_target_ssid, sl, 0, 0u);
                                                wifi_run_dhcp_and_ping();
                                                char m[64];
                                                uint32_t p = settings_append_str(m, sizeof(m), 0u, wsav ? "SAVED " : "JOINED ");
                                                p = settings_append_str(m, sizeof(m), p, g_wifi_cur_ssid);
                                                if (g_wifi_dhcp_ip) {
                                                    p = settings_append_str(m, sizeof(m), p, " ");
                                                    (void)settings_append_ipv4(m, sizeof(m), p, g_wifi_dhcp_ip);
                                                }
                                                settings_set_msg(m);
                                            } else {
                                                settings_set_msg("OPEN JOIN FAILED");
                                            }
                                        } else {
                                            settings_zeroize_input();
                                            g_settings_edit_mode = 1u;
                                            g_settings_pass_hide = 1u;
                                            kbd_mode = 2u;
                                            prev_key = 0xFFu;
                                        }
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 1292u && ty < 1376u) {
                                    if (tx >= 760u && tx < 1016u) {
                                        /* EDIT BEEPER HOST */
                                        ui_haptic_click();
                                        settings_zeroize_input();
                                        uint32_t bip = g_beeper_direct_ip ? g_beeper_direct_ip : g_beeper_proxy_ip;
                                        uint32_t bpt = g_beeper_direct_port ? g_beeper_direct_port : 23373u;
                                        if (bip != 0u) {
                                            uint32_t p = settings_append_ipv4(g_settings_input, sizeof(g_settings_input), 0u, bip);
                                            p = settings_append_str(g_settings_input, sizeof(g_settings_input), p, ":");
                                            g_settings_input_len = settings_append_u32(g_settings_input, sizeof(g_settings_input), p, bpt);
                                        }
                                        g_settings_edit_mode = 3u;
                                        kbd_mode = 1u; /* Numeric page for IP entry! */
                                        prev_key = 0xFFu;
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1032u && tx < 1284u) {
                                        /* BEEPER SYNC NOW */
                                        ui_haptic_click();
                                        settings_set_msg("SYNCING BEEPER OVER WI-FI...");
                                        settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                        char sync_msg[64];
                                        (void)beeper_wifi_sync_any(&ui_need_redraw, sync_msg, sizeof(sync_msg));
                                        settings_set_msg(sync_msg);
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 1436u && ty < 1520u) {
                                    if (tx >= 760u && tx < 1016u) {
                                        ui_haptic_click();
                                        settings_set_msg("WAKING 5G MODEM S5400...");
                                        settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                        modem_wake_and_probe(1u, &s2mpu_mode, &modem_word);
                                        settings_set_msg(s2mpu_mode ? "5G MODEM CAGED & PROBED" : "MODEM WAKE FAILED");
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1032u && tx < 1284u) {
                                        ui_haptic_click();
                                        (void)silo_modem_power_off_s5400();
                                        g_modem_s2mpu_word = silo_modem_s2mpu_cage(MODEM_DMA_BASE, 0x00200000ULL, 0u);
                                        g_modem_pcie_word  = silo_modem_probe_safe();
                                        modem_word         = g_modem_pcie_word;
                                        s2mpu_mode = 0u;
                                        settings_set_msg("5G MODEM LOCKED (S2MPU DENY ALL)");
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 1580u && ty < 1664u) {
                                    if (tx >= 760u && tx < 1016u) {
                                        ui_haptic_click();
                                        g_cam_rot_mode = (g_cam_rot_mode + 1u) & 3u;
                                        settings_save_cam_to_vault();
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1032u && tx < 1284u) {
                                        ui_haptic_click();
                                        g_cam_test_pat ^= 2u;
                                        settings_set_msg((g_cam_test_pat & 2u) ? "CAMERA SET TO COLOR BARS" : "CAMERA SET TO LIVE SENSOR");
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 1884u && ty < 1968u) {
                                    if (tx >= 760u && tx < 1016u) {
                                        g_hapt_level = (g_hapt_level + 1u) % 3u;
                                        if (g_hapt_online && !g_hw.is_qemu_virt) {
                                            (void)silo_haptics_set_level((uint64_t)g_hapt_level);
                                        }
                                        ui_haptic_click();
                                        static const char * hm[3] = { "HAPT:OFF", "HAPT:SOFT", "HAPT:MED" };
                                        settings_save_cfg3(hm[g_hapt_level]);
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1032u && tx < 1284u) {
                                        ui_haptic_click();
                                        settings_set_msg(g_hapt_level ? "HAPTIC TEST TICK" : "HAPTICS ARE OFF");
                                        ui_need_redraw = 1;
                                    }
                                } else if (ty >= 2216u && ty < 2296u) {
                                    if (tx >= 760u && tx < 1016u) {
                                        ui_haptic_click();
                                        settings_set_msg("PROBING SEC/GSA/eSE/FP...");
                                        settings_draw_input_bar(); fb_flush_rows(1732u, 112u);
                                        hw_probe_sec_and_fp_live(0);
                                        settings_set_msg((g_ese_resync_word >> 63) ? "SEC OK: ST54L T=1 SYNCED"
                                                       : ((g_gsa_chipid_word >> 63) ? "GSA OK / ST54L NO RSP" : "SEC PROBE COMPLETE"));
                                        ui_need_redraw = 1;
                                    } else if (tx >= 1032u && tx < 1284u) {
                                        ui_haptic_click();
                                        uint64_t rs = silo_ese_t1_resync();
                                        g_ese_resync_word = rs;
                                        if (rs >> 63) {
                                            uint64_t tr = silo_ese_t1_get_challenge();
                                            g_ese_trng_word = tr;
                                            if ((tr >> 48) == 0x9000ULL) {
                                                static const char hx[17] = "0123456789abcdef";
                                                char m[48];
                                                uint32_t mp = settings_append_str(m, sizeof(m), 0u, "eSE TRNG: ");
                                                for (int i = 11; i >= 0; i--) m[mp++] = hx[(tr >> (i * 4)) & 0xFu];
                                                m[mp] = '\0';
                                                settings_set_msg(m);
                                            } else {
                                                settings_set_msg("eSE TRNG FAILED");
                                            }
                                        } else {
                                            settings_set_msg("eSE T=1 RESYNC NO RSP");
                                        }
                                        ui_need_redraw = 1;
                                    }
                                }
                            } else if (sys_subtab == 2u) {
                                uint32_t hb = silo_hwdash_hit_test(tx, ty);
                                if (hb != 0xFFu) {
                                    ui_haptic_click();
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
                                if (tx >= 984u && tx < 1304u && ty >= 294u && ty < 378u) {
                                    ui_haptic_click();
                                    sys_subtab = 2u; prev_radio_btn = 0xFFu; prev_hwdash_btn = 0xFFu; ui_need_redraw = 1;
                                } else if (tx >= 652u && tx < 968u && ty >= 294u && ty < 378u) {
                                    ui_haptic_click();
                                    sys_subtab = 3u; prev_radio_btn = 0xFFu; ui_need_redraw = 1;
                                } else {
                                    uint32_t rb = silo_radio_hit_test(tx, ty);
                                    if (rb != 0xFFu) {
                                        ui_haptic_click();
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
                                        } else if (rb == 5u) {
                                            /* Standalone on-phone 5G/LTE modem boot + Google Fi attach + ICMP/DNS self-test */
                                            modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word);
                                            ui_need_redraw = 1;
                                        }
                                    }
                                }
                            } else if (tx >= 920u && tx < 1304u && ty >= 294u && ty < 378u) {
                                /* Top-right "RADIO & NET >" button inside BOOT LOG view */
                                ui_haptic_click();
                                sys_subtab = 1u;
                                prev_radio_btn = 0xFFu;
                                ui_need_redraw = 1;
                            } else if (tx >= 520u && tx < 904u && ty >= 294u && ty < 378u) {
                                /* Top-center "HW CHIPS >" button inside BOOT LOG view */
                                ui_haptic_click();
                                sys_subtab = 2u;
                                prev_hwdash_btn = 0xFFu;
                                ui_need_redraw = 1;
                            } else if (tx >= 120u && tx < 504u && ty >= 294u && ty < 378u) {
                                /* Top-left "SETTINGS >" button inside BOOT LOG view */
                                ui_haptic_click();
                                sys_subtab = 3u;
                                ui_need_redraw = 1;
                            }
                        }
                    }
                } else if (touch_st == 2ULL) {
                    /* Explicit finger lift: dirty-rect unhighlight ONLY! */
                    touch_down = 0;
                    g_fp_pad_down = 0u;
                    if (g_lock_state != 0u) {
                        if (g_lock_pressed_key != 0xFFu) {
                            g_lock_pressed_key = 0xFFu;
                            if (!g_screen_blanked) ui_need_redraw = 1;
                        }
                        continue;
                    }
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
                        cam_draw_shutter_btn(0);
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
                    if (active_app == 4u && sys_subtab == 3u && g_settings_edit_mode != 0u && prev_key != 0xFFu) {
                        uint64_t b = silo_kbd_key_bounds(prev_key, kbd_mode);
                        (void)silo_kbd_draw_key(prev_key, kbd_mode, 0u);
                        prev_key = 0xFFu;
                        if (b) fb_flush_rows((uint32_t)((b >> 32) & 0xFFFFu), (uint32_t)(b & 0xFFFFu));
                    } else if (active_app == 4u && sys_subtab == 3u && g_settings_prev_btn != 0xFFu) {
                        g_settings_prev_btn = 0xFFu;
                        ui_need_redraw = 1;
                    }
                }

                /* 3b. Automatic live CAM tab hardware enter/leave lifecycle */
                if (active_app != prev_active_app) {
                    if (prev_active_app == 2u) {
                        cam_live_leave();
                    }
                    if (prev_active_app == 3u) {
                        g_vault_reveal_slot = 0xFFu;
                        silo_zero_volatile((volatile uint8_t *)g_vault_reveal_buf, sizeof(g_vault_reveal_buf));
                        g_vault_edit_slot   = 0xFFu;
                        g_vault_edit_len    = 0u;
                        silo_zero_volatile((volatile uint8_t *)g_vault_edit_buf, sizeof(g_vault_edit_buf));
                    }
                    if (active_app == 1u && g_wifi_dhcp_ip != 0u &&
                        (g_beeper_proxy_ip != 0u || g_beeper_direct_ip != 0u ||
                         (g_secret_unlocked && (g_secret_occ_mask & 2u)))) {
                        char sync_msg[64];
                        (void)beeper_wifi_sync_any(&ui_need_redraw, sync_msg, sizeof(sync_msg));
                        settings_set_msg(sync_msg);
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

                /* 3c. Poll untethered Wi-Fi 7 background UDP/5110 Beeper & SIP/RTP frames + SiloShield */
                wifi_poll_bg_udp_and_sip(&ui_need_redraw);
                shield_poll_tick(&ui_need_redraw);
                if (vault_unlocked != g_secret_unlocked) {
                    vault_unlocked = g_secret_unlocked;
                    vault_fp32     = g_secret_fp32;
                    ui_need_redraw = 1;
                }

                /* 3d. Automatic post-PIN dual-radio bring-up: Cellular first so ~3 min UDL never starves/deauths Wi-Fi! */
                if (g_lock_state == 0u && g_post_pin_auto_net_pend != 0u && g_secret_unlocked != 0u) {
                    g_post_pin_auto_net_pend = 0u;
                    g_auto_net_ran = 1u;
                    /* A. Cellular (if enabled in SILOCFG3 and not already up) */
                    if (!g_cfg_airplane && g_cfg_cell_en && !g_cell_data_up && !g_hw.is_qemu_virt) {
                        (void)silo_wdt_tame();
                        modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word);
                        if (!g_cell_data_up && !g_cfg_airplane && g_cfg_cell_en) {
                            usb_push_str("[AUTO-NET] CELL retry 1/1 after Stage fail\n");
                            usb_flush_tx_ms(20u);
                            (void)silo_modem_power_off_s5400();
                            (void)el2_delay_ms(2000ULL);
                            (void)silo_wdt_tame();
                            modem_standalone_cell_bringup(1, &s2mpu_mode, &modem_word);
                        }
                    }
                    /* B. Wi-Fi (if enabled in SILOCFG3, Airplane OFF, and at least 1 saved profile exists) */
                    if (!g_cfg_airplane && g_cfg_wifi_en && g_saved_wifi_mask != 0u && g_wifi_dhcp_ip == 0u) {
                        (void)silo_wdt_tame();
                        if (!g_screen_blanked) {
                            fb_clear(FB_BG);
                            fb_draw_str_scaled(80u, 1400u, "AUTO-NET: SCANNING SAVED WI-FI...", 4u, FB_CYAN, FB_BG);
                            fb_flush();
                        }
                        if (!g_wifi_booted) (void)wifi_boot_from_ufs(&wifi_word);
                        if (g_wifi_booted) {
                            uint8_t st = 0u; uint16_t fl = 0u;
                            (void)wifi_escan_collect(0, 0, &st, &fl);
                            uint32_t chosen_prof = 0xFFu;
                            if (g_wifi_ap_cnt > 0u) {
                                /* Stage up to 4 saved SSIDs at g_net_rx_buf[slot*33] */
                                silo_zero_volatile(g_net_rx_buf, 680u);
                                for (uint32_t s = 0u; s < 4u; s++) {
                                    if (g_saved_wifi_mask & (1u << s)) {
                                        uint32_t sl = (g_saved_wifi_ssid_lens[s] <= 32u) ? g_saved_wifi_ssid_lens[s] : 32u;
                                        g_net_rx_buf[s * 33u] = (uint8_t)sl;
                                        for (uint32_t k = 0u; k < sl; k++) g_net_rx_buf[s * 33u + 1u + k] = (uint8_t)g_saved_wifi_ssids[s][k];
                                    }
                                }
                                uint32_t ap_n = (g_wifi_ap_cnt <= 8u) ? g_wifi_ap_cnt : 8u;
                                for (uint32_t a = 0u; a < ap_n; a++) {
                                    uint32_t base = 132u + a * 34u;
                                    uint32_t al = (g_wifi_aps[a].ssid_len <= 32u) ? g_wifi_aps[a].ssid_len : 32u;
                                    g_net_rx_buf[base] = (uint8_t)al;
                                    g_net_rx_buf[base + 1u] = (uint8_t)g_wifi_aps[a].rssi;
                                    for (uint32_t k = 0u; k < al; k++) g_net_rx_buf[base + 2u + k] = (uint8_t)g_wifi_aps[a].ssid[k];
                                }
                                uint64_t sel = silo_wifinet_select_best_saved_ap(4u, ap_n);
                                if (sel >> 63) chosen_prof = (uint32_t)(sel & 0xFFULL);
                            }
                            if (chosen_prof >= 4u) {
                                /* Fallback for hidden SSID or empty scan: first saved slot */
                                for (uint32_t s = 0u; s < 4u; s++) {
                                    if (g_saved_wifi_mask & (1u << s)) { chosen_prof = s; break; }
                                }
                            }
                            if (chosen_prof < 4u) {
                                uint32_t pair = silo_secret_wifi_slot_pair(chosen_prof);
                                uint32_t p_slot = (pair >> 8) & 0xFFu;
                                uint8_t psk_tmp[64];
                                uint32_t plen = (p_slot < 16u) ? secret_read_slot_plain(p_slot, psk_tmp, 48u) : 0u;
                                uint32_t smask = 0u, jst = 0u, lst = 0u; int32_t ferr = 0;
                                int ok = wifi_join_direct((const uint8_t *)g_saved_wifi_ssids[chosen_prof],
                                                          g_saved_wifi_ssid_lens[chosen_prof],
                                                          plen ? psk_tmp : 0, plen,
                                                          &smask, &jst, &lst, &ferr);
                                silo_zero_volatile(psk_tmp, sizeof(psk_tmp));
                                if (ok) {
                                    wifi_run_dhcp_and_ping();
                                    if (g_wifi_dhcp_ip != 0u) {
                                        char sync_msg[64];
                                        (void)beeper_wifi_sync_any(&ui_need_redraw, sync_msg, sizeof(sync_msg));
                                        vault_set_msg(sync_msg);
                                        settings_set_msg(sync_msg);
                                    } else {
                                        vault_set_msg("AUTO-NET: DHCP PENDING");
                                    }
                                } else {
                                    vault_set_msg("AUTO-NET: WIFI JOIN FAIL");
                                }
                            }
                        }
                    }
                    usb_push_str("[AUTO-NET] DONE wifi="); usb_push_ipv4(g_wifi_dhcp_ip);
                    usb_push_str(" cell="); usb_push_dec((uint64_t)g_cell_data_up);
                    usb_push_str("\n");
                    usb_flush_tx_ms(20u);
                    ui_need_redraw = 1;
                }

                /* 4. Full active-app redraw when needed (tab switch, state change, incoming SBP1/SNT1) */
                if (!g_screen_blanked && ui_need_redraw) {
                    if (g_lock_state != 0u) {
                        uint32_t lclk = 0u, ldate = 0u;
                        silo_time_get_packed(&lclk, &ldate);
                        last_lock_clk = lclk;
                        (void)silo_vault_lock_draw((g_lock_state == 2u) ? 1u : 0u,
                                                   (uint32_t)((g_lock_pin_state >> 32) & 0xFULL),
                                                   g_lock_fp_status, g_lock_ud_status,
                                                   lclk, ldate, g_lock_pressed_key);
                        fb_flush();
                        ui_need_redraw = 0;
                    } else {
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
                        uint32_t uif = silo_beeper_pack_ui_flags(g_beeper_flags, g_beeper_sync_status);
                        if (g_beeper_view == 0u) {
                            (void)silo_beeper_draw_inbox_v2(uif, g_beeper_sel_slot, g_beeper_pressed, g_beeper_total_unread);
                        } else {
                            (void)silo_beeper_draw_thread_v2(g_beeper_sel_slot, uif, g_beeper_pressed, kbd_open, compose_len);
                            if (kbd_open) {
                                fb_fill_rect(0u, 1732u, g_hw.fb_width, 2732u - 1732u, FB_BG);
                                beeper_draw_compose_bar(g_beeper_sel_slot, compose_buf, compose_len);
                                (void)silo_kbd_draw(kbd_mode, prev_key);
                            }
                        }
                    } else if (active_app == 2u) {
                        cam_draw_realistic_ui();
                        cam_live_render_frame(0);
                    } else if (active_app == 3u) {
                        if (g_secret_unlocked != 0u) {
                            vault_draw_unlocked_ui(kbd_mode, prev_key);
                        } else {
                            (void)silo_shell_draw_app_bg();
                            (void)silo_vault_draw(vault_unlocked,
                                                  (uint32_t)((vault_pin_state >> 32) & 0xFULL),
                                                  vault_fp32, g_vault_gpt_b3,
                                                  (uint32_t)total_secret_wipes, vault_pressed);
                            vault_draw_locked_ufs_badge();
                        }
                    } else if (sys_subtab == 3u) {
                        /* Tab 4 (SETTINGS sub-tab): SiloSettingsUi Home / Sec&Dev + legacy sub-pages */
                        uint32_t sf = shield_current_ui_flags();
                        if (g_settings_page == 0u) {
                            (void)silo_shell_draw_app_bg();
                            (void)silo_settings_draw_home(sf, g_settings_prev_btn);
                        } else if (g_settings_page == 4u) {
                            (void)silo_shell_draw_app_bg();
                            (void)silo_settings_draw_sec_dev(sf, shield_pack_s2mpu_states(),
                                g_shield_canary_checks, g_shield_text_checks,
                                g_shield_trip_count, g_shield_last_trip_code, g_settings_prev_btn);
                        } else {
                            settings_draw(s2mpu_mode, modem_word, kbd_mode, prev_key);
                        }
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
                        fb_draw_str_scaled(740u, 2698u, "48 PURE-LEAN4 DRIVERS", 2u, FB_CYAN, 0xFF0A141Cu);
                    } else if (sys_subtab == 1u) {
                        /* Tab 4 (RADIO & NET default sub-tab): SiloRadioUi dashboard + SETTINGS & HW CHIPS pills */
                        (void)silo_shell_draw_app_bg();
                        (void)silo_radio_draw(g_net_resolved_ip, g_net_http_status,
                                              g_net_rx_pkts + g_net_tx_pkts,
                                              wifi_word, modem_word, s2mpu_mode, prev_radio_btn);
                        settings_draw_pill(652u, 294u, 316u, 84u, "SETTINGS >", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
                        fb_fill_rect(984u, 294u, 320u, 84u, 0xFF0E2A20u);
                        fb_fill_rect(984u, 294u, 320u, 3u, FB_GREEN);
                        fb_fill_rect(984u, 375u, 320u, 3u, FB_GREEN);
                        fb_fill_rect(984u, 294u, 3u, 84u, FB_GREEN);
                        fb_fill_rect(1301u, 294u, 3u, 84u, FB_GREEN);
                        fb_draw_str_scaled(1024u, 324u, "HW CHIPS >", 3u, FB_GREEN, 0xFF0E2A20u);
                        if (g_cell_data_up != 0u || g_cell_reg_state != 0u) {
                            uint32_t cbg = g_cell_data_up ? 0xFF0A3327u : 0xFF33280Eu;
                            uint32_t cfg = g_cell_data_up ? FB_GREEN : FB_AMBER;
                            fb_fill_rect(76u, 1938u, 1192u, 46u, cbg);
                            char cs[64];
                            uint32_t p = 0u;
                            const char * pfx = g_cell_data_up ? "LTE IP " : "LTE REG ";
                            while (*pfx && p < 60u) cs[p++] = *pfx++;
                            if (g_cell_data_up) {
                                uint32_t oct[4] = {
                                    (g_cell_ip_be >> 24) & 0xFFu, (g_cell_ip_be >> 16) & 0xFFu,
                                    (g_cell_ip_be >> 8) & 0xFFu, g_cell_ip_be & 0xFFu
                                };
                                for (uint32_t oi = 0u; oi < 4u; oi++) {
                                    uint32_t v = oct[oi];
                                    if (v >= 100u) cs[p++] = (char)('0' + (v / 100u));
                                    if (v >= 10u)  cs[p++] = (char)('0' + ((v / 10u) % 10u));
                                    cs[p++] = (char)('0' + (v % 10u));
                                    if (oi < 3u) cs[p++] = '.';
                                }
                                const char * sp = g_cell_ping_ok ? "  PING " : "  PING FAIL";
                                while (*sp && p < 55u) cs[p++] = *sp++;
                                if (g_cell_ping_ok) {
                                    uint32_t ms = (g_cell_ping_rtt_ms > 9999u) ? 9999u : g_cell_ping_rtt_ms;
                                    if (ms >= 1000u) cs[p++] = (char)('0' + (ms / 1000u));
                                    if (ms >= 100u)  cs[p++] = (char)('0' + ((ms / 100u) % 10u));
                                    if (ms >= 10u)   cs[p++] = (char)('0' + ((ms / 10u) % 10u));
                                    cs[p++] = (char)('0' + (ms % 10u));
                                    cs[p++] = 'm'; cs[p++] = 's';
                                }
                                const char * ds = g_cell_dns_ok ? "  DNS OK" : "  DNS --";
                                while (*ds && p < 63u) cs[p++] = *ds++;
                            } else {
                                cs[p++] = (char)('0' + ((g_cell_reg_state / 10u) % 10u));
                                cs[p++] = (char)('0' + (g_cell_reg_state % 10u));
                            }
                            cs[p] = '\0';
                            fb_draw_str_scaled(96u, 1950u, cs, 2u, cfg, cbg);
                        }
                    } else {
                        /* Tab 4 (BOOT LOG sub-tab): boot log tail + "SETTINGS >", "HW CHIPS >" & "RADIO & NET >" pills */
                        (void)silo_shell_draw_app_bg();
                        settings_draw_pill(120u, 294u, 384u, 84u, "SETTINGS >", 3u, 0xFF33280Eu, FB_AMBER, FB_AMBER);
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
                }

                    if (!g_screen_blanked && g_lock_state == 0u && active_app == 2u && g_cam_live_on && !g_cam_review_mode && !cam_shutter_down &&
                        (now - last_cam_tick) >= (freq / 20ULL)) {
                        last_cam_tick = now;
                        cam_live_render_frame(1);
                    }

                /* 5. 1 Hz Tick: Pet WDT, read Fuel Gauge, dirty-rect refresh status bar (+ lock clock / SYS bootlog telemetry) */
                if (sec != last_sec) {
                    last_sec = sec;
                    (void)silo_wdt_tame();

                    hw_refresh_max77779_telemetry();
                    if (g_batt_soc_pct <= 100u) {
                        bat_pct = g_batt_soc_pct;
                    } else {
                        uint64_t r_soc = silo_fg_read16(0x07);
                        if (r_soc >> 32) {
                            uint32_t pct = (uint32_t)((r_soc & 0xFFFFULL) >> 8);
                            if (pct > 100u) pct = 100u;
                            bat_pct = pct;
                        }
                    }
                    shell_flags = (shell_flags & ~0x10u) | ((g_batt_ma_signed > 10) ? 0x10u : 0u);

                    if (!g_screen_blanked) {
                        if (g_lock_state != 0u) {
                            uint32_t lclk = 0u, ldate = 0u;
                            silo_time_get_packed(&lclk, &ldate);
                            if (lclk != last_lock_clk) ui_need_redraw = 1;
                        } else {
                            /* Tear-free 1 Hz Top Status Bar refresh (ONLY y = 170..268!) */
                            (void)silo_shell_draw_status_bar(bat_pct, shell_flags, g_beeper_total_unread, (uint32_t)sec);
                            fb_flush_rows(170u, 98u);
                        }
                    }

                    if (!g_screen_blanked && g_lock_state == 0u && active_app == 4u && sys_subtab == 0u) {
                        uint64_t r_soc = silo_fg_read16(0x07);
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

    /* Configure 16 MiB offscreen WB-WA shadow backbuffer (eliminates mid-redraw OLED flicker) */
    if (!g_hw.is_qemu_virt && g_hw.fb_base != 0ULL && g_hw.fb_size <= 0x1000000ULL) {
        g_fb_draw_base = (fdt_pa >= 0x85000000ULL && fdt_pa < 0x86000000ULL)
                             ? 0x88000000ULL : 0x85000000ULL;
    } else {
        g_fb_draw_base = g_hw.fb_base;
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
    if (g_fb_draw_base && g_fb_draw_base != g_hw.fb_base) {
        con_puts("FB BackBuf: "); con_puthex(g_fb_draw_base); con_puts("\n");
    }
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
    memset((void *)(uintptr_t)(g_arena_base + 0x04E00000ULL), 0, 0x40000u);
    el2_dcache_clean_range(g_arena_base + 0x04E00000ULL, 0x40000ULL);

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
