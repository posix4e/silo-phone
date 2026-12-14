#!/usr/bin/env python3
"""Silo EL2 Exynos 5400 5G Modem Inspector (`SMD1` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SMD1` (`0x4D 0x44`, "MD") binary protocol implemented in `drivers/modem/SiloModemIpc.lean`,
cleanly disjoint from `SBP1` (`0xBE 0x50`), `SNT1` (`0x53 0x4E`), and `SWF1` (`0x57 0x46`).

Usage:
  python3 modem_ctl.py --self-test
  python3 modem_ctl.py --info [--wake]
  python3 modem_ctl.py --toc
  python3 modem_ctl.py --bar0-read 0x10
  python3 modem_ctl.py --dump-bar0 17
  python3 modem_ctl.py --boot-stage1 [--boff HEX] [--bsize HEX]
  python3 modem_ctl.py --boot-stage2 [--db-mask] [--boff HEX] [--bsize HEX]
  python3 modem_ctl.py --dump-msi
  python3 modem_ctl.py --dump-ipc
  python3 modem_ctl.py --udl-stage 15
  python3 modem_ctl.py --boot-udl [--udl-stages 1,2,3]
  python3 modem_ctl.py --online [--online-timeout 15000]
  python3 modem_ctl.py --boot-online
  python3 modem_ctl.py --peek-meta
  python3 modem_ctl.py --peek TARGET OFF LEN [--out FILE]
  python3 modem_ctl.py --baseband-version
  python3 modem_ctl.py --sim-status
  python3 modem_ctl.py --sim-gpio
  python3 modem_ctl.py --radio-state
  python3 modem_ctl.py --radio-power 1
  python3 modem_ctl.py --data-reg
  python3 modem_ctl.py --operator
  python3 modem_ctl.py --signal
  python3 modem_ctl.py --data-list
  python3 modem_ctl.py --setup-data APN
  python3 modem_ctl.py --deact-data CID
  python3 modem_ctl.py --dial +17875551234
  python3 modem_ctl.py --answer
  python3 modem_ctl.py --hangup
  python3 modem_ctl.py --send-sms +17875551234 "hellohello"
  python3 modem_ctl.py --pktproc-info
  python3 modem_ctl.py --pktproc-rx [--dl-qmask 0xf] [--ipc-timeout 1500]
  python3 modem_ctl.py --pktproc-tx HEX [--rmnet-cid 1] [--ul-queue 1] [--no-ul-pad]
  python3 modem_ctl.py --rmnet-ping SRC_IP DST_IP [--rmnet-cid 1] [--ping-count 4]
  python3 modem_ctl.py --power-off
"""
import argparse
import ctypes
import ipaddress
import os
import struct
import sys
import time

# Silo EL2 High-Speed USB-C Bulk Gadget (SiloUsb.lean)
VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

# SMD1 Framing Constants (must match drivers/modem/SiloModemIpc.lean bit-for-bit)
SMD1_MAGIC = b"MD"          # 0x4D, 0x44
SMD1_HEADER_LEN = 8
SMD1_MAX_PAYLOAD = 1400
SMD1_MAX_FRAME = 1416

MD_CMD_INFO = 1
MD_CMD_BAR0_RD = 2
MD_CMD_TOC_INFO = 3
MD_CMD_POWER_OFF = 4
MD_CMD_BOOT_STAGE1 = 5
MD_CMD_SIM_STATUS = 6
MD_CMD_DIAL = 7
MD_CMD_CALL_CTRL = 8
MD_CMD_SEND_SMS = 9
MD_CMD_BOOT_STAGE2 = 10
MD_CMD_MSI_DUMP = 11
MD_CMD_MODEM_PEEK = 12
MD_CMD_IPC_DUMP = 13
MD_CMD_UDL_STAGE = 14
MD_CMD_ONLINE = 15
MD_CMD_FMT_XCHG = 16
MD_CMD_RAW_XCHG = 17
MD_CMD_PKTPROC_INFO = 18
MD_CMD_PKTPROC_TX = 19
MD_CMD_PKTPROC_RX = 20
MD_CMD_RMNET_PING = 21

MD_ACK_INFO = 0x81
MD_ACK_BAR0_RD = 0x82
MD_ACK_TOC_INFO = 0x83
MD_ACK_POWER_OFF = 0x84
MD_ACK_BOOT_STAGE1 = 0x85
MD_ACK_SIM_STATUS = 0x86
MD_ACK_DIAL = 0x87
MD_ACK_CALL_CTRL = 0x88
MD_ACK_SEND_SMS = 0x89
MD_ACK_BOOT_STAGE2 = 0x8A
MD_ACK_MSI_DUMP = 0x8B
MD_ACK_MODEM_PEEK = 0x8C
MD_ACK_IPC_DUMP = 0x8D
MD_ACK_UDL_STAGE = 0x8E
MD_ACK_ONLINE = 0x8F
MD_ACK_FMT_XCHG = 0x90
MD_ACK_RAW_XCHG = 0x91
MD_ACK_PKTPROC_INFO = 0x92
MD_ACK_PKTPROC_TX = 0x93
MD_ACK_PKTPROC_RX = 0x94
MD_ACK_RMNET_PING = 0x95

EXYNOS_CH_EX_ID_PDP_0 = 181
CP_UL_PADDING = 76

UDL_FLAG_START = 0x01
UDL_FLAG_BIN = 0x02
UDL_FLAG_CRC = 0x04
UDL_FLAG_DONE = 0x08
UDL_FLAG_BOOT = 0x10
UDL_FLAG_32K = 0x20

UDL_STAGE_NAMES = {
    0: "BOOT", 1: "TOC", 2: "PSP", 3: "MAIN", 4: "APM", 5: "VSS",
    6: "DBGCORE", 7: "RF_CFG", 8: "NV_NORM", 9: "NV_PROT", 10: "REPLAY", 15: "END",
}
UDL_STAGE_DEFAULT_FLAGS = {
    0: UDL_FLAG_DONE | UDL_FLAG_BOOT,                                 # 0x18
    1: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    2: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    3: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE,  # 0x0F
    4: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE,  # 0x0F
    5: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE,  # 0x0F
    6: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE,  # 0x0F
    7: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    8: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    9: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                 # 0x0B
    10: UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE,                # 0x0B
    15: UDL_FLAG_START,                                               # 0x01 (0xA400 -> 0xC400)
}
UDL_STAGE_DEFAULT_SRC = {
    7: 2,   # modem_a RF_CFG
    8: 3,   # efs/nv_normal.bin
    9: 4,   # efs/nv_protected.bin
    10: 5,  # modem_userdata/replay_region.bin
}
UDL_FULL_SEQUENCE = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15)
ONLINE_STATUS_NAMES = {
    0: "ONLINE",
    1: "TMO_WAIT_INIT_START",
    2: "TMO_WAIT_PHONE_START",
    3: "CP_CRASH_MAGIC",
}
UDL_STATUS_NAMES = {
    0: "OK",
    1: "BAD_STATE_OR_ARG",
    2: "START_TMO",
    3: "START_BAD_RESP",
    4: "TXQ_FULL_TMO",
    5: "CHUNK_TMO",
    6: "CHUNK_BAD_RESP",
    7: "CRC_TMO",
    8: "CRC_BAD_RESP",
    9: "DONE_TMO",
    10: "DONE_BAD_RESP",
    11: "RX_BAD_FRAME",
    12: "UFS_READ_ERR",
}

PEEK_TARGETS = {"modem": 0, "staged": 1, "cbd": 2, "shmem": 4, "hwcfg": 5, "pktproc": 6, "sitlib": 7, "sitbase": 8}

# Verbatim AOSP s5400 constants (modem_ctrl.h / sbd.h / exynos_ipc.h / sipc5.h)
MODEM_DMA_BASE = 0x84200000
MODEM_DMA_END = 0x84400000

SBD_REGION_OFFSETS = (
    0x000000,  # 0: CTRL_RGN
    0x000400,  # 1: CMD_RGN
    0x000800,  # 2: DESC_RGN / sbd_global_desc
    0x000F0C,  # 3: RPWP_ARRAY
    0x010000,  # 4: FMT0_UL_BUFF
    0x020000,  # 5: FMT0_DL_BUFF
    0x030000,  # 6: BOOT_UL_BUFF
    0x040000,  # 7: BOOT_DL_BUFF
    0x080000,  # 8: STAGE1_IMG_BUF
    0x100000,  # 9: MSI_SHADOW_BUF
)

BOOT_STAGE_CLASSES = {
    0: "ROM_IDLE",
    1: "ROM_START",
    2: "PCI_LINKUP",
    3: "CP_BOOT_WAIT_DB",
    4: "STAGE1_PBL_DL",
    5: "STAGE2_BL1_DONE",
    6: "BOOT_STAGE_DONE",
    7: "BOOT_FAIL",
}

MSI_REG_NAMES = {
    0x00: "msi_data",
    0x04: "msi_check",
    0x08: "err_report",
    0x0C: "reserved",
    0x10: "boot_stage",
    0x14: "img_addr_lo",
    0x18: "img_addr_hi",
    0x1C: "img_size",
    0x20: "otp_version",
    0x30: "flag_cafe",
    0x34: "sub_boot_stage",
    0x38: "db_loop_cnt",
    0x3C: "db_received",
    0x40: "boot_size",
}

TOC_TAG_NAMES = {
    0: "BOOT",
    1: "MAIN",
    2: "VSS",
    3: "NV",
    4: "OFFSET",
    5: "BOOT_2",
    6: "MAIN_2",
    7: "SIGN/HASH",
}

EXYNOS_START_MASK = 0xABCD
EXYNOS_SINGLE_CFG = 0xC000
EXYNOS_CH_ID_FMT_0 = 245
EXYNOS_CH_ID_FMT_1 = 246
RCM_TYPE_REQ = 0
RCM_TYPE_RESP = 1
RCM_TYPE_IND = 2
SIPC5_START_MASK = 0xF8
SIPC5_CH_ID_FMT_0 = 235

SIT_DIAL = 0x0001
SIT_HANGUP = 0x0002
SIT_ANSWER = 0x0003
SIT_GET_CURRENT_CALLS = 0x0004
SIT_IND_CALL_STATE = 0x0005
SIT_IND_EMERGENCY_CALL_LIST = 0x000D

SIT_GET_SIM_STATUS = 0x0200
SIT_IND_SIM_STATUS_CHANGED = 0x0210
SIT_IND_SIM_PB_READY = 0x0246
SIT_SET_UICC_SUBSCRIPTION = 0x0249
SIT_SET_SIM_CARD_POWER = 0x024C
SIT_GET_SLOT_STATUS = 0x024D
SIT_IND_SIM_SLOT_STATUS_CHANGED = 0x024E
SIT_IND_SIM_DATA_INFO = 0x024F

SIT_IND_STK_SESSION_END = 0x0306

SIT_SETUP_DATA_CALL = 0x0600
SIT_DEACT_DATA_CALL = 0x0601
SIT_GET_DATA_CALL_LIST = 0x0602
SIT_SET_INITIAL_ATTACH_APN = 0x0603
SIT_IND_DATA_CALL_LIST_CHANGED = 0x0604
SIT_IND_PCO_DATA = 0x060D
SIT_SET_DATA_PROFILE = 0x0613
SIT_IND_PS_DATA_OFF_STATUS = 0x0619
SIT_ALLOC_PDU_SESSION = 0x061A
SIT_REL_PDU_SESSION = 0x061B
SIT_SET_MOBILE_DATA_STATE = 0x0625

SIT_GET_CS_REG_STATE = 0x0700
SIT_GET_PS_REG_STATE = 0x0701
SIT_GET_NET_REG_STATE = SIT_GET_PS_REG_STATE
SIT_GET_OPERATOR = 0x0702
SIT_GET_NTW_MODE = 0x0703
SIT_SET_NTW_MODE_AUTO = 0x0704
SIT_SET_NTW_MODE_MANUAL = 0x0705
SIT_GET_AVAILABLE_NETWORKS = 0x0706
SIT_GET_CELL_INFO_LIST = 0x070C
SIT_IND_NTW_STATE_CHANGED = 0x070E
SIT_IND_CELL_INFO_LIST = 0x070F
SIT_SET_PS_SERVICE = 0x0710
SIT_GET_PS_SERVICE = 0x0711
SIT_SET_PREFERRED_DATA_MODEM = 0x0740
SIT_SET_ALLOWED_NETWORK_TYPE_BITMAP = 0x074F
SIT_GET_ALLOWED_NETWORK_TYPE_BITMAP = 0x0750

SIT_SET_RADIO_POWER = 0x0800
SIT_GET_RADIO_POWER = 0x0801
SIT_IND_RADIO_STATE_CHANGED = 0x0802
SIT_IND_RADIO_READY = 0x0803
SIT_SET_STACK_STATUS = 0x080F
SIT_GET_STACK_STATUS = 0x0810

SIT_GET_SIGNAL_STRENGTH = 0x0900
SIT_GET_BASEBAND_VERSION = 0x0901
SIT_SET_SCREEN_STATE = 0x0902
SIT_IND_SIGNAL_STRENGTH = 0x0906
SIT_SET_UNSOL_RESPONSE_FILTER = 0x0928
SIT_SET_MODEMS_CONFIG = 0x093F
SIT_SET_AP_SYSTEM_TIME = 0x0949
SIT_GET_NITZ_TIME = 0x0955
SIT_SEND_SMS = 0x0040

SIT_IND_NTN_STATE = 0x1309
SIT_OEM_SET_CARRIER_CONFIG_MANIFEST = 0x4600
SIT_OEM_IND_CARRIER_CONFIG_STATUS = 0x4601
SIT_OEM_IND_CARRIER_CONFIG_SIM_INFO = 0x4602

SIT_MSG_NAMES = {
    0x0001: "SIT_DIAL",
    0x0002: "SIT_HANGUP",
    0x0003: "SIT_ANSWER",
    0x0004: "SIT_GET_CURRENT_CALLS",
    0x0005: "SIT_IND_CALL_STATE",
    0x000D: "SIT_IND_EMERGENCY_CALL_LIST",
    0x0200: "SIT_GET_SIM_STATUS",
    0x0208: "SIT_SIM_IO",
    0x0210: "SIT_IND_SIM_STATUS_CHANGED",
    0x0246: "SIT_IND_SIM_PB_READY",
    0x0249: "SIT_SET_UICC_SUBSCRIPTION",
    0x024A: "SIT_IND_UICC_SUBSCRIPTION_STATE_CHANGED",
    0x024C: "SIT_SET_SIM_CARD_POWER",
    0x024D: "SIT_GET_SLOT_STATUS",
    0x024E: "SIT_IND_SIM_SLOT_STATUS_CHANGED",
    0x024F: "SIT_IND_SIM_DATA_INFO",
    0x0250: "SIT_SET_LOGICAL_TO_PHYSICAL_SLOT_MAPPING",
    0x0306: "SIT_IND_STK_SESSION_END",
    0x0401: "SIT_GET_IMEI",
    0x0402: "SIT_GET_IMEISV",
    0x0600: "SIT_SETUP_DATA_CALL",
    0x0601: "SIT_DEACT_DATA_CALL",
    0x0602: "SIT_GET_DATA_CALL_LIST",
    0x0603: "SIT_SET_INITIAL_ATTACH_APN",
    0x0604: "SIT_IND_DATA_CALL_LIST_CHANGED",
    0x0605: "SIT_SET_FD_INFO",
    0x0607: "SIT_IND_NAS_TIMER_STATUS",
    0x0608: "SIT_DETACH",
    0x0609: "SIT_IND_DATA_STATE_CHANGE",
    0x060A: "SIT_START_KEEPALIVE",
    0x060B: "SIT_STOP_KEEPALIVE",
    0x060C: "SIT_IND_KEEPALIVE_STATUS",
    0x060D: "SIT_IND_PCO_DATA",
    0x0613: "SIT_SET_DATA_PROFILE",
    0x0615: "SIT_GET_PHONE_CAPABILITY",
    0x0616: "SIT_SET_PDN_IP_ADDRESS",
    0x0617: "SIT_IND_ADDR_STATUS",
    0x0619: "SIT_IND_PS_DATA_OFF_STATUS",
    0x061A: "SIT_ALLOC_PDU_SESSION",
    0x061B: "SIT_REL_PDU_SESSION",
    0x061E: "SIT_IND_UNTHROTTLE_APN",
    0x0625: "SIT_SET_MOBILE_DATA_STATE",
    0x0700: "SIT_GET_CS_REG_STATE",
    0x0701: "SIT_GET_PS_REG_STATE",
    0x0702: "SIT_GET_OPERATOR",
    0x0703: "SIT_GET_NTW_MODE",
    0x0704: "SIT_SET_NTW_MODE_AUTO",
    0x0705: "SIT_SET_NTW_MODE_MANUAL",
    0x0706: "SIT_GET_AVAILABLE_NETWORKS",
    0x070A: "SIT_SET_PREFERRED_NTW_TYPE",
    0x070B: "SIT_GET_PREFERRED_NTW_TYPE",
    0x070C: "SIT_GET_CELL_INFO_LIST",
    0x070E: "SIT_IND_NTW_STATE_CHANGED",
    0x070F: "SIT_IND_CELL_INFO_LIST",
    0x0710: "SIT_SET_PS_SERVICE",
    0x0711: "SIT_GET_PS_SERVICE",
    0x0718: "SIT_GET_RADIO_CAPABILITY",
    0x072B: "SIT_SET_DUAL_NTW_AND_PS_TYPE",
    0x072C: "SIT_IND_TOTAL_OOS",
    0x072D: "SIT_IND_MCC",
    0x073D: "SIT_SET_ENDC_MODE",
    0x073E: "SIT_GET_ENDC_MODE",
    0x0740: "SIT_SET_PREFERRED_DATA_MODEM",
    0x0741: "SIT_IND_FREQUENCY_INFO",
    0x0742: "SIT_IND_PHYSICAL_CHANNEL_CONFIG",
    0x0746: "SIT_GET_FREQUENCY_INFO",
    0x0747: "SIT_IND_RRC_INFO",
    0x0748: "SIT_SET_NR_MODE",
    0x0749: "SIT_GET_NR_MODE",
    0x074A: "SIT_IND_REG_FAILED",
    0x074B: "SIT_IND_BARRING_INFO_CHANGED",
    0x074F: "SIT_SET_ALLOWED_NETWORK_TYPE_BITMAP",
    0x0750: "SIT_GET_ALLOWED_NETWORK_TYPE_BITMAP",
    0x0754: "SIT_SET_SA_MODE",
    0x0755: "SIT_GET_SA_MODE",
    0x0800: "SIT_SET_RADIO_POWER",
    0x0801: "SIT_GET_RADIO_POWER",
    0x0802: "SIT_IND_RADIO_STATE_CHANGED",
    0x0803: "SIT_IND_RADIO_READY",
    0x0804: "SIT_IND_PHONE_RESET",
    0x0805: "SIT_IND_MODEM_RESTART",
    0x080F: "SIT_SET_STACK_STATUS",
    0x0810: "SIT_GET_STACK_STATUS",
    0x0900: "SIT_GET_SIGNAL_STRENGTH",
    0x0901: "SIT_GET_BASEBAND_VERSION",
    0x0902: "SIT_SET_SCREEN_STATE",
    0x0905: "SIT_IND_NITZ_TIME_RECEIVED",
    0x0906: "SIT_IND_SIGNAL_STRENGTH",
    0x0908: "SIT_SET_ENG_MODE",
    0x0909: "SIT_SET_SCREEN_LINE",
    0x090A: "SIT_IND_DISPLAY_ENG",
    0x090C: "SIT_GET_ACTIVITY_INFO",
    0x0928: "SIT_SET_UNSOL_RESPONSE_FILTER",
    0x093F: "SIT_SET_MODEMS_CONFIG",
    0x0949: "SIT_SET_AP_SYSTEM_TIME",
    0x0955: "SIT_GET_NITZ_TIME",
    0x0977: "SIT_GET_NTN_FEATURE",
    0x1309: "SIT_IND_NTN_STATE",
    0x4100: "SIT_OEM_GET_SAR_STATE",
    0x4600: "SIT_OEM_SET_CARRIER_CONFIG_MANIFEST",
    0x4601: "SIT_OEM_IND_CARRIER_CONFIG_STATUS",
    0x4602: "SIT_OEM_IND_CARRIER_CONFIG_SIM_INFO",
}

SIT_PRIVACY_REDACTED_IDS = set(range(0x0200, 0x0251)) | {0x0401, 0x0402, 0x0413, 0x0414, 0x090A, 0x4602}

# Verified from vendor.radio.protocol.sit.base.so @ 0x80dc (raw err 0..32 -> RIL error)
SIT_ERR_TO_RIL_TABLE = (
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    16, 17, 52, 2, 2, 2, 6, 2, 2, 67, 68, 69, 70, 71, 40, 2, 45,
)

# Verified from vendor.radio.protocol.sit.base.so @ 0x561c (sit_rat 1..22 -> RIL_RadioTechnology)
SIT_TO_RADIO_TECH = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 17, 9, 14, 20, 21)

RADIO_TECH_NAMES = {
    0: "UNKNOWN", 1: "GPRS", 2: "EDGE", 3: "UMTS", 4: "IS95A", 5: "IS95B",
    6: "1xRTT", 7: "EVDO_0", 8: "EVDO_A", 9: "HSDPA", 10: "HSUPA", 11: "HSPA",
    12: "EVDO_B", 13: "EHRPD", 14: "LTE", 15: "HSPAP", 16: "GSM",
    17: "TD_SCDMA", 18: "IWLAN", 19: "LTE_CA", 20: "NR", 21: "NR_5G",
}

SIT_REG_STATE_NAMES = {
    0: "NOT_REG",
    1: "REG_HOME",
    2: "NOT_REG_SEARCHING",
    3: "DENIED",
    4: "UNKNOWN",
    5: "ROAMING",
    10: "NOT_REG_EMERG",
    12: "SEARCHING_EMERG",
    13: "DENIED_EMERG",
    14: "UNKNOWN_EMERG",
    20: "REG_EMERG_ONLY",
    50: "DENIED_ROAMING",
}

SIT_CARD_STATE_NAMES = {0: "ABSENT", 1: "PRESENT", 2: "ERROR", 3: "PRESENT_NO_APPS", 4: "RESTRICTED"}
SIT_APP_TYPE_NAMES = {0: "UNKNOWN", 1: "SIM", 2: "USIM", 3: "RUIM", 4: "CSIM", 5: "ISIM"}
SIT_APP_STATE_NAMES = {0: "UNKNOWN", 1: "DETECTED", 2: "PIN", 3: "PUK", 4: "SUBSCRIPTION_PERSO", 5: "READY"}
SIT_PIN_STATE_NAMES = {0: "UNKNOWN", 1: "ENABLED_NOT_VERIFIED", 2: "ENABLED_VERIFIED", 3: "DISABLED", 4: "ENABLED_BLOCKED", 5: "ENABLED_PERM_BLOCKED"}
SIT_PDP_TYPE_NAMES = {0: "UNKNOWN", 1: "IP", 2: "IPV6", 3: "IPV4V6", 4: "PPP", 5: "NON-IP"}
SIT_PDP_TYPE_MAP = {"IP": 1, "IPV6": 2, "IPV4V6": 3, "NON-IP": 5}
SIT_DC_ACTIVE_NAMES = {0: "INACTIVE", 1: "DORMANT", 2: "ACTIVE"}
SIT_RADIO_STATE_NAMES = {0: "OFF", 1: "UNAVAILABLE", 10: "ON"}

STAGE1_CODE_NAMES = {
    0x5401: "BL1_DOWNLOAD_DONE",
    0x5402: "BOOT_STAGE_5400_DONE",
    0x5403: "IN_PROGRESS",
    0x5404: "POLL_TIMEOUT",
    0x54EE: "CP_ERR_REPORT",
    0x54FA: "TRAPPED_BY_CRASH_GUARD",
}

STAGE2_CODE_NAMES = {
    0x5420: "STAGE2_PSP_RELINK_OK",
    0x5421: "STUCK_AT_BL1",
    0x5422: "WAIT_CP2AP_WAKE_TIMEOUT",
    0x5423: "RELINK_TIMEOUT",
    0x5424: "PSP_IN_PROGRESS_TIMEOUT",
    0x54EE: "CP_ERR_REPORT",
    0x54FA: "TRAPPED_BY_CRASH_GUARD",
}


# ============================================================================
# CRC-16-CCITT & SMD1 Codec (Bit-Identical to SiloModemIpc.lean)
# ============================================================================

def crc16_ccitt(data: bytes, init: int = 0xFFFF) -> int:
    crc = init & 0xFFFF
    for b in data:
        crc = (crc ^ ((b & 0xFF) << 8)) & 0xFFFF
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def encode_smd1(cmd_type: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SMD1_MAX_PAYLOAD:
        raise ValueError(f"SMD1 payload {len(payload)} exceeds max {SMD1_MAX_PAYLOAD}")
    prefix = struct.pack("<2sBBH", SMD1_MAGIC, cmd_type & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(prefix + payload)
    return prefix + struct.pack("<H", crc) + payload


def decode_smd1(frame: bytes):
    if len(frame) < SMD1_HEADER_LEN or len(frame) > SMD1_MAX_FRAME:
        raise ValueError(f"Invalid SMD1 length {len(frame)}")
    magic, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", frame[:SMD1_HEADER_LEN])
    if magic != SMD1_MAGIC:
        raise ValueError(f"Bad SMD1 magic {magic!r}")
    if SMD1_HEADER_LEN + plen != len(frame):
        raise ValueError(f"SMD1 len mismatch: hdr={plen} actual={len(frame) - SMD1_HEADER_LEN}")
    calc = crc16_ccitt(frame[:6] + frame[SMD1_HEADER_LEN:])
    if calc != rx_crc:
        raise ValueError(f"SMD1 CRC-16 mismatch: rx=0x{rx_crc:04x} calc=0x{calc:04x}")
    return cmd, seq, frame[SMD1_HEADER_LEN:]


def extract_smd1_from_stream(buf: bytearray):
    valid_cmds = {
        MD_CMD_INFO, MD_CMD_BAR0_RD, MD_CMD_TOC_INFO, MD_CMD_POWER_OFF,
        MD_CMD_BOOT_STAGE1, MD_CMD_SIM_STATUS, MD_CMD_DIAL, MD_CMD_CALL_CTRL, MD_CMD_SEND_SMS,
        MD_CMD_BOOT_STAGE2, MD_CMD_MSI_DUMP, MD_CMD_MODEM_PEEK, MD_CMD_IPC_DUMP,
        MD_CMD_UDL_STAGE, MD_CMD_ONLINE, MD_CMD_FMT_XCHG, MD_CMD_RAW_XCHG,
        MD_CMD_PKTPROC_INFO, MD_CMD_PKTPROC_TX, MD_CMD_PKTPROC_RX, MD_CMD_RMNET_PING,
        MD_ACK_INFO, MD_ACK_BAR0_RD, MD_ACK_TOC_INFO, MD_ACK_POWER_OFF,
        MD_ACK_BOOT_STAGE1, MD_ACK_SIM_STATUS, MD_ACK_DIAL, MD_ACK_CALL_CTRL, MD_ACK_SEND_SMS,
        MD_ACK_BOOT_STAGE2, MD_ACK_MSI_DUMP, MD_ACK_MODEM_PEEK, MD_ACK_IPC_DUMP,
        MD_ACK_UDL_STAGE, MD_ACK_ONLINE, MD_ACK_FMT_XCHG, MD_ACK_RAW_XCHG,
        MD_ACK_PKTPROC_INFO, MD_ACK_PKTPROC_TX, MD_ACK_PKTPROC_RX, MD_ACK_RMNET_PING,
    }
    while True:
        idx = buf.find(SMD1_MAGIC)
        if idx < 0:
            if len(buf) > 0 and buf[-1] == SMD1_MAGIC[0]:
                del buf[:-1]
            else:
                buf.clear()
            return None
        if idx > 0:
            del buf[:idx]
        if len(buf) < SMD1_HEADER_LEN:
            return None
        _, cmd, seq, plen, rx_crc = struct.unpack("<2sBBHH", buf[:SMD1_HEADER_LEN])
        if cmd not in valid_cmds or plen > SMD1_MAX_PAYLOAD:
            del buf[:1]
            continue
        need = SMD1_HEADER_LEN + plen
        if len(buf) < need:
            return None
        cand = bytes(buf[:need])
        if crc16_ccitt(cand[:6] + cand[SMD1_HEADER_LEN:]) != rx_crc:
            del buf[:1]
            continue
        del buf[:need]
        return cmd, seq, cand[SMD1_HEADER_LEN:]


# ============================================================================
# Exynos 5400 Boot Stage, SBD, SIT/SIPCv5 & SMD1 Telemetry Decoders
# ============================================================================

def decode_boot_stage(raw: int) -> dict:
    raw32 = raw & 0xFFFFFFFF
    if (raw32 >> 16) != 0:
        return {"valid": False, "class_id": 7, "class_name": "BOOT_FAIL", "hi_bit": 0, "raw": raw32}
    hi = raw32.bit_length() - 1 if raw32 else 0
    if raw32 == 0:
        cls = 0
    elif raw32 == 0xFFFF or (raw32 & 0x8000):
        cls = 6
    elif raw32 == 0x3FFF or (raw32 & 0x2000):
        cls = 5
    elif hi >= 7:
        cls = 4
    elif raw32 & 0x0040:
        cls = 3
    elif hi >= 1:
        cls = 2
    else:
        cls = 1
    return {
        "valid": True,
        "class_id": cls,
        "class_name": BOOT_STAGE_CLASSES[cls],
        "hi_bit": hi,
        "raw": raw32,
    }


def sbd_layout_addr(shmem_base: int, region_id: int) -> int:
    if (shmem_base & 0xFFF) != 0 or not (0 <= region_id < len(SBD_REGION_OFFSETS)):
        return 0
    return shmem_base + SBD_REGION_OFFSETS[region_id]


def build_sbd_rb_desc_20b(ch_id: int, direction: int, link_id: int, slots: int, buff_size: int) -> bytes:
    """Exact 20-byte packed AOSP sbd.h struct sbd_rb_desc."""
    return struct.pack(
        "<HHHHIHHHH",
        ch_id & 0xFFFF, 0, direction & 0xFFFF, 1,
        (1 << link_id) & 0xFFFFFFFF,
        slots & 0xFFFF, link_id & 0xFFFF, buff_size & 0xFFFF, 0,
    )


def build_boot_stage1_hdr_24b(img_phys: int, img_size: int, boot_cmd: int = 0x0001) -> bytes:
    return struct.pack(
        "<IIIIII",
        img_phys & 0xFFFFFFFF, (img_phys >> 32) & 0xFFFFFFFF,
        img_size & 0xFFFFFFFF, boot_cmd & 0xFFFFFFFF,
        0xBDBD, 0xCAFE,
    )


def sit_err_to_ril(raw_err: int) -> int:
    if 0 <= raw_err < len(SIT_ERR_TO_RIL_TABLE):
        return SIT_ERR_TO_RIL_TABLE[raw_err]
    return 2


def build_sit_rcm_8b(msg_id: int, token: int, payload: bytes = b"", rcm_type: int = RCM_TYPE_REQ) -> bytes:
    """Legacy 8-byte RCM header + payload (kept for EL2 Dial/SMS unit tests)."""
    return struct.pack(
        "<HHHH",
        rcm_type & 0xFFFF,
        msg_id & 0xFFFF,
        (8 + len(payload)) & 0xFFFF,
        token & 0xFFFF,
    ) + payload


def build_sit_rcm_req(msg_id: int, token: int, payload: bytes = b"") -> bytes:
    """Verified 12-byte Exynos 5400 SIT RCM REQ header (<BBHHIBB) + payload."""
    return struct.pack(
        "<BBHHIBB",
        RCM_TYPE_REQ,
        0,
        msg_id & 0xFFFF,
        (12 + len(payload)) & 0xFFFF,
        token & 0xFFFFFFFF,
        0,
        0,
    ) + payload


def build_sit_rcm_resp(msg_id: int, token: int, err_code: int = 0, payload: bytes = b"") -> bytes:
    """Verified 12-byte Exynos 5400 SIT RCM RESP header (<BBHHIBB) + payload."""
    return struct.pack(
        "<BBHHIBB",
        RCM_TYPE_RESP,
        0,
        msg_id & 0xFFFF,
        (12 + len(payload)) & 0xFFFF,
        token & 0xFFFFFFFF,
        err_code & 0xFF,
        0,
    ) + payload


def build_sit_rcm_ind(msg_id: int, payload: bytes = b"") -> bytes:
    """Verified 8-byte Exynos 5400 SIT RCM IND header (<BBHHH) + payload."""
    return struct.pack(
        "<BBHHH",
        RCM_TYPE_IND,
        0,
        msg_id & 0xFFFF,
        (8 + len(payload)) & 0xFFFF,
        0,
    ) + payload


def decode_exynos_sit_frame(frame: bytes) -> dict:
    if len(frame) < 12:
        return {"valid": False, "raw": frame}
    sync, fseq, cfg, flen, ch_id, ch_seq, res = struct.unpack_from("<HHHHBBH", frame, 0)
    out = {
        "valid": sync == EXYNOS_START_MASK,
        "sync": sync, "fseq": fseq, "cfg": cfg, "flen": flen,
        "ch_id": ch_id, "ch_seq": ch_seq, "res": res,
    }
    if len(frame) >= 20 and ch_id in (EXYNOS_CH_ID_FMT_0, EXYNOS_CH_ID_FMT_1):
        rcm_type = frame[12]
        msg_id, rcm_len = struct.unpack_from("<HH", frame, 14)
        msg_name = SIT_MSG_NAMES.get(msg_id, f"0x{msg_id:04x}")
        if rcm_type == RCM_TYPE_IND:
            hdr_len = 8
            token = 0
            err_code = 0
            pay_len = max(0, rcm_len - 8)
            payload = frame[20 : min(len(frame), 20 + pay_len)]
            truncated = (len(frame) < flen) or (len(payload) < pay_len)
        elif rcm_type in (RCM_TYPE_REQ, RCM_TYPE_RESP) and len(frame) >= 24:
            hdr_len = 12
            token, err_code, _ = struct.unpack_from("<IBB", frame, 18)
            pay_len = max(0, rcm_len - 12)
            payload = frame[24 : min(len(frame), 24 + pay_len)]
            truncated = (len(frame) < flen) or (len(payload) < pay_len)
        else:
            hdr_len = 12 if rcm_type in (RCM_TYPE_REQ, RCM_TYPE_RESP) else 8
            token = struct.unpack_from("<H", frame, 18)[0] if len(frame) >= 20 else 0
            err_code = 0
            pay_len = max(0, rcm_len - hdr_len)
            payload = b""
            truncated = True
        out.update({
            "msg_id": msg_id, "msg_name": msg_name, "rcm_type": rcm_type,
            "hdr_len": hdr_len, "rcm_len": rcm_len, "token": token,
            "err_code": err_code, "ril_err": sit_err_to_ril(err_code),
            "pay_len": pay_len, "truncated": truncated, "payload": payload,
        })
    else:
        out["payload"] = frame[12:]
    return out


def build_sit_req_24b(msg_id: int, token: int, payload: bytes = b"") -> bytes:
    flen = 24 + len(payload)
    return struct.pack(
        "<HHHHBBH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
    ) + build_sit_rcm_req(msg_id, token, payload)


def build_sit_resp(
    msg_id: int, token: int, err_code: int = 0, payload: bytes = b"", ch_id: int = EXYNOS_CH_ID_FMT_0
) -> bytes:
    flen = 24 + len(payload)
    return struct.pack(
        "<HHHHBBH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        ch_id & 0xFF, token & 0xFF, 0,
    ) + build_sit_rcm_resp(msg_id, token, err_code, payload)


def _cstr(buf: bytes) -> str:
    return buf.split(b"\x00", 1)[0].decode("ascii", errors="replace").strip()


def decode_nitz_time(payload: bytes) -> dict:
    """Verified ProtocolNitzData decoder (vendor.radio.protocol.sit.stream.so @ 0x46ec0..0x47124)."""
    if len(payload) < 17:
        return {"valid": False}
    dst_valid = payload[0] != 0
    year2, mon, day, hour, minute, sec = payload[1:7]
    tz_qtr = struct.unpack_from("<b", payload, 7)[0]
    dst_adj, dow, mm_info = payload[8], payload[9], payload[10]
    max_day = 29 if mon == 2 else (30 if mon in (4, 6, 9, 11) else 31)
    if not (
        year2 <= 99 and 1 <= mon <= 12 and 1 <= day <= max_day
        and hour <= 23 and minute <= 59 and sec <= 59
        and -56 <= tz_qtr <= 56 and dst_adj <= 2
    ):
        return {"valid": False}
    age = struct.unpack_from("<Q", payload, 17)[0] if len(payload) >= 25 else None
    return {
        "valid": True,
        "dst_valid": dst_valid,
        "year": 2000 + year2,
        "year2": year2,
        "month": mon,
        "day": day,
        "hour": hour,
        "minute": minute,
        "second": sec,
        "tz_qtr": tz_qtr,
        "dst_adjust": dst_adj,
        "dow": dow,
        "mm_info": mm_info,
        "age": age,
    }


def decode_baseband_version(payload: bytes) -> dict:
    if not payload:
        return {"valid": False}
    mask = payload[0]
    sw_ver = _cstr(payload[1:33]) if len(payload) >= 2 else ""
    hw_ver = _cstr(payload[33:65]) if len(payload) >= 34 else ""
    rf_cal = _cstr(payload[65:97]) if len(payload) >= 66 else ""
    prod_code = _cstr(payload[97:129]) if len(payload) >= 98 else ""
    cp_chip = _cstr(payload[250:282]) if len(payload) >= 251 else ""
    return {
        "valid": True,
        "mask": mask,
        "sw_ver": sw_ver,
        "hw_ver": hw_ver,
        "rf_cal_date": rf_cal,
        "prod_code": prod_code,
        "cp_chipset": cp_chip,
    }


def decode_sim_status(payload: bytes) -> dict:
    """Privacy-safe SIM status decoder: NEVER touches AID, label, or ICCID bytes."""
    if len(payload) < 3:
        return {"valid": False}
    raw_cs = payload[0]
    upin_state = payload[1]
    raw_num_apps = payload[2]
    if raw_cs == 4:
        card_state = 4
        eff_apps = raw_num_apps
    elif raw_cs == 3:
        card_state = 1
        eff_apps = 0
    else:
        card_state = raw_cs
        eff_apps = raw_num_apps
    apps = []
    for i in range(min(eff_apps, 8)):
        off = 3 + 63 * i
        if off + 63 > len(payload):
            break
        # Note: strictly skip payload[off+3 : off+57] (AID/label) for privacy.
        app_type = payload[off + 0]
        app_state = payload[off + 1]
        perso = payload[off + 2]
        pin1_st = payload[off + 57]
        pin2_st = payload[off + 58]
        pin1_rem = payload[off + 59]
        puk1_rem = payload[off + 60]
        pin2_rem = payload[off + 61]
        puk2_rem = payload[off + 62]
        apps.append({
            "index": i,
            "app_type": app_type,
            "app_type_name": SIT_APP_TYPE_NAMES.get(app_type, f"TYPE_{app_type}"),
            "app_state": app_state,
            "app_state_name": SIT_APP_STATE_NAMES.get(app_state, f"STATE_{app_state}"),
            "perso_substate": perso,
            "pin1_state": pin1_st,
            "pin1_state_name": SIT_PIN_STATE_NAMES.get(pin1_st, f"PIN_{pin1_st}"),
            "pin2_state": pin2_st,
            "pin1_remain": pin1_rem,
            "puk1_remain": puk1_rem,
            "pin2_remain": pin2_rem,
            "puk2_remain": puk2_rem,
        })
    return {
        "valid": True,
        "raw_card_state": raw_cs,
        "card_state": card_state,
        "card_state_name": SIT_CARD_STATE_NAMES.get(card_state, f"CS_{card_state}"),
        "universal_pin_state": upin_state,
        "universal_pin_name": SIT_PIN_STATE_NAMES.get(upin_state, f"PIN_{upin_state}"),
        "num_apps": raw_num_apps,
        "apps": apps,
    }


def decode_radio_state(payload: bytes, is_ind: bool = False) -> dict:
    if len(payload) >= 4:
        raw = struct.unpack_from("<I", payload, 0)[0]
    elif len(payload) >= 1:
        raw = payload[0]
    else:
        return {"valid": False}
    if is_ind:
        ril_state = 0 if raw in (0, 1) else (10 if raw == 2 else 1)
    else:
        ril_state = 0 if raw == 0 else (10 if 2 <= raw <= 10 else 1)
    return {
        "valid": True,
        "raw": raw,
        "state": ril_state,
        "state_name": SIT_RADIO_STATE_NAMES.get(ril_state, f"STATE_{ril_state}"),
    }


def build_radio_power_payload(on: bool) -> bytes:
    return struct.pack("<IBB", 2 if on else 1, 0, 0)


def decode_data_reg_state(payload: bytes) -> dict:
    if len(payload) < 4:
        return {"valid": False}
    raw_reg, reject_cause, max_sdc, sit_rat = payload[0], payload[1], payload[2], payload[3]
    valid_reg = {1: 1, 2: 2, 3: 3, 4: 4, 5: 5, 10: 10, 12: 12, 13: 13, 14: 14, 20: 20, 50: 50}
    reg_state = valid_reg.get(raw_reg, 0)
    ril_rat = SIT_TO_RADIO_TECH[sit_rat - 1] if 1 <= sit_rat <= len(SIT_TO_RADIO_TECH) else 0
    lac = struct.unpack_from("<H", payload, 4)[0] if len(payload) >= 6 else 0
    cell_id = struct.unpack_from("<I", payload, 8)[0] if len(payload) >= 12 else 0
    psc = payload[12] if len(payload) >= 13 else 255
    is_nr_ext = (len(payload) >= 62 and sit_rat == 0x15)
    tac_off = 54 if is_nr_ext else 13
    tac = struct.unpack_from("<I", payload, tac_off)[0] if len(payload) >= tac_off + 4 else 0
    ch_off = 58 if is_nr_ext else 35
    ch_num = struct.unpack_from("<I", payload, ch_off)[0] if len(payload) >= ch_off + 4 else 0
    endc_avail = payload[39] if len(payload) >= 42 else 0
    dc_nr_restr = payload[40] if len(payload) >= 42 else 0
    nr_avail = payload[41] if len(payload) >= 42 else 0
    nr_cid = struct.unpack_from("<Q", payload, 42)[0] if len(payload) >= 62 else 0
    emc_service = payload[0x22] if len(payload) >= 0x23 else 0
    emf = struct.unpack_from("<I", payload, 0x3E)[0] if len(payload) >= 0x42 else 0
    attach_type = struct.unpack_from("<I", payload, 0x42)[0] if len(payload) >= 0x4A else 0
    return {
        "valid": True,
        "raw_reg_state": raw_reg,
        "reg_state": reg_state,
        "reg_state_name": SIT_REG_STATE_NAMES.get(reg_state, f"REG_{reg_state}"),
        "reject_cause": reject_cause,
        "max_sdc": max_sdc,
        "sit_rat": sit_rat,
        "ril_rat": ril_rat,
        "rat_name": RADIO_TECH_NAMES.get(ril_rat, f"RAT_{ril_rat}"),
        "lac": lac,
        "cell_id": cell_id,
        "psc": psc,
        "tac": tac,
        "channel_num": ch_num,
        "endc_available": endc_avail == 1,
        "dc_nr_restricted": dc_nr_restr == 1,
        "nr_available": nr_avail == 1,
        "nr_cid": nr_cid,
        "emc_service": emc_service,
        "emf": emf,
        "attach_type": attach_type,
    }


MCCMNC_CARRIER_NAMES = {
    # T-Mobile US / Sprint / Google Fi / T-Mobile MVNOs
    "310260": "T-Mobile US",
    "310240": "T-Mobile US",
    "310120": "T-Mobile US (ex-Sprint)",
    "310160": "T-Mobile US",
    "310200": "T-Mobile US",
    "310210": "T-Mobile US",
    "310220": "T-Mobile US",
    "310230": "T-Mobile US",
    "310250": "T-Mobile US",
    "310270": "T-Mobile US",
    "310310": "T-Mobile US",
    "310490": "T-Mobile US",
    "310580": "T-Mobile US",
    "310660": "T-Mobile US",
    "310800": "T-Mobile US",
    "311882": "T-Mobile US (ex-Sprint)",
    # AT&T / FirstNet
    "310410": "AT&T",
    "310280": "AT&T",
    "310380": "AT&T",
    "310150": "AT&T",
    "310170": "AT&T",
    "310070": "AT&T",
    "310560": "AT&T",
    "310680": "AT&T",
    "313100": "AT&T FirstNet",
    # Verizon
    "311480": "Verizon",
    "310004": "Verizon",
    "310012": "Verizon",
    "311270": "Verizon",
    # Puerto Rico
    "313790": "Liberty Mobile PR",
    "330110": "Claro PR",
    # Dish / Boost / US Cellular
    "311490": "Boost/Dish",
    "313340": "Dish Wireless",
    "311580": "US Cellular",
    # Major international
    "334020": "Telcel MX",
    "23415": "Vodafone UK",
    "20801": "Orange FR",
    "302720": "Rogers CA",
    "302610": "Bell CA",
    "302220": "Telus CA",
}


def decode_carrier_config_sim_info(payload: bytes) -> dict:
    """Privacy-safe 0x4602 decoder: ONLY extracts public MCC+MNC, SPN, and PNN.

    NEVER reads ICCID (payload[4:25]), subscriber MSIN digits, or GID bytes.
    """
    if len(payload) < 138:
        return {"valid": False}
    mnc_len = payload[57]
    mccmnc = ""
    if mnc_len in (2, 3):
        plen = 3 + mnc_len
        raw = payload[25 : 25 + plen] if payload[25] != 0 else payload[41 : 41 + plen]
        cand = raw.split(b"\x00", 1)[0].decode("ascii", errors="ignore")
        if len(cand) == plen and cand.isdigit():
            mccmnc = cand
    spn = _cstr(payload[58:74])
    pnn = _cstr(payload[74:138])
    return {
        "valid": True,
        "mccmnc": mccmnc,
        "mnc_len": mnc_len if mnc_len in (2, 3) else 0,
        "carrier": MCCMNC_CARRIER_NAMES.get(mccmnc, "Unknown"),
        "spn": spn,
        "pnn": pnn,
    }


def decode_operator(payload: bytes) -> dict:
    if len(payload) < 6:
        return {"valid": False}
    raw_plmn = _cstr(payload[0:6])
    plmn = "" if raw_plmn.startswith("#") else raw_plmn
    short_name = _cstr(payload[6:38]) if len(payload) >= 38 else _cstr(payload[6:])
    long_name = _cstr(payload[38:102]) if len(payload) >= 102 else _cstr(payload[38:])
    return {
        "valid": True,
        "plmn": plmn,
        "short_name": short_name,
        "long_name": long_name,
        "reg_state": payload[102] if len(payload) >= 103 else None,
        "lac": struct.unpack_from("<I", payload, 103)[0] if len(payload) >= 107 else None,
    }


def _s32_invalid(v: int) -> int:
    return v if v in (0x7FFFFFFF, -1, -2147483648) else v


def decode_signal_strength(payload: bytes) -> dict:
    if len(payload) < 2:
        return {"valid": False}
    rat_mask = struct.unpack_from("<h", payload, 0)[0]
    d = payload[2:]
    out = {"valid": True, "rat_mask": rat_mask & 0xFFFF}
    if len(d) < 196:
        out["short"] = True
        return out
    if rat_mask & 0x01:
        sig, ber, ta = struct.unpack_from("<3i", d, 0x00)
        out["gsm"] = {"signal_strength": sig, "ber": ber, "ta": ta}
    if rat_mask & 0x20:
        sig, ber, ecno = struct.unpack_from("<3i", d, 0x30)
        out["wcdma"] = {"signal_strength": sig, "ber": ber, "ecno": ecno}
    if rat_mask & 0x84:
        sig, rsrp, rsrq, rssnr, cqi_tbl, cqi, ta = struct.unpack_from("<7i", d, 0x3C)
        out["lte"] = {
            "signal_strength": sig, "rsrp": rsrp, "rsrq": rsrq,
            "rssnr": rssnr, "cqi_table_index": cqi_tbl, "cqi": cqi, "ta": ta,
        }
    if rat_mask & 0x40:
        ss_rsrp, ss_rsrq, ss_sinr, csi_rsrp, csi_rsrq, csi_sinr = struct.unpack_from("<6i", d, 0x58)
        nr_ta = struct.unpack_from("<i", d, 0xC4)[0] if len(d) >= 200 else 0x7FFFFFFF
        out["nr"] = {
            "ss_rsrp": ss_rsrp, "ss_rsrq": ss_rsrq, "ss_sinr": ss_sinr,
            "csi_rsrp": csi_rsrp, "csi_rsrq": csi_rsrq, "csi_sinr": csi_sinr,
            "ta": nr_ta,
        }
    return out


def build_setup_data_call_payload(
    apn: str, cid: int = 1, pdp_type: int = 1, rat: int = 21, apn_type: int = 0
) -> bytes:
    """Verified 234B payload (246B RCM) matching ProtocolPsBuilder::BuildSetupDataCall @ 0x7ae10."""
    buf = bytearray(234)
    buf[0] = cid & 0xFF
    buf[1] = rat & 0xFF
    buf[2] = 0
    buf[3] = apn_type & 0xFF
    ab = apn.encode("ascii")[:100]
    buf[4 : 4 + len(ab)] = ab
    buf[205] = 0
    buf[206] = pdp_type & 0xFF
    buf[207] = 0
    return bytes(buf)


def build_deact_data_call_payload(cid: int, reason: int = 0) -> bytes:
    return struct.pack("<BB", cid & 0xFF, reason & 0xFF)


def build_set_uicc_payload(enable: bool) -> bytes:
    """Verified 1B payload (13B RCM) matching ProtocolSimBuilder::BuildSetUicc @ 0x81f60."""
    return struct.pack("<B", 1 if enable else 0)


def build_set_mobile_data_state_payload(mobile_data: bool, roaming_data: bool = False) -> bytes:
    """Verified 2B payload (14B RCM) matching ProtocolNetworkBuilder::BuildSetMobileDataState @ 0x78f50."""
    return struct.pack("<BB", 1 if mobile_data else 0, 1 if roaming_data else 0)


def build_set_modems_config_payload(num_modems: int) -> bytes:
    """Verified 1B payload (13B RCM) matching ProtocolRadioConfigBuilder::BuildSetModemsConfig @ 0x7f220."""
    return struct.pack("<B", 0 if num_modems == 1 else 1)


def build_set_unsol_filter_payload(mask: int) -> bytes:
    """Verified 4B payload (16B RCM) matching ProtocolMiscBuilder::BuildSetUnsolicitedResponseFilter @ 0x74d40."""
    return struct.pack("<I", mask & 0xFFFFFFFF)


def build_set_ap_system_time_payload(tm=None) -> bytes:
    """Verified 6B payload (18B RCM) matching ProtocolMiscBuilder::BuildSetApSystemTime @ 0x76340."""
    t = time.localtime() if tm is None else tm
    return struct.pack(
        "<6B",
        (t.tm_year - 1900) & 0xFF,
        (t.tm_mon - 1) & 0xFF,
        t.tm_mday & 0xFF,
        t.tm_hour & 0xFF,
        t.tm_min & 0xFF,
        t.tm_sec & 0xFF,
    )


def build_set_data_profile_payload(
    apn: str,
    profile_id: int = 0,
    pdp_type: int = 3,
    roam_pdp_type: int = 3,
    auth_type: int = 0,
    mtu: int = 1500,
    enabled: bool = True,
    preferred: bool = True,
    persistent: bool = True,
) -> bytes:
    """Verified 234B payload (246B RCM = 0xF6) matching ProtocolPsBuilder::BuildSetDataProfile @ 0x7cae0."""
    del mtu, preferred, persistent
    buf = bytearray(234)
    struct.pack_into("<I", buf, 0, profile_id & 0xFFFFFFFF)
    ab = apn.encode("ascii")[:99]
    buf[4 : 4 + len(ab)] = ab
    buf[105] = pdp_type & 0xFF
    buf[106] = roam_pdp_type & 0xFF
    buf[107] = auth_type & 0xFF
    struct.pack_into("<III", buf, 209, 1, 0, 0)
    buf[221] = 1 if enabled else 0
    struct.pack_into("<II", buf, 222, 0x11, 0)
    return bytes(buf)


def build_ipc_ch_flags(ch_id: int = 0, irq_override: int = 0, skip_sig: bool = False) -> int:
    return (ch_id & 0xFF) | ((irq_override & 0xFFFF) << 8) | ((1 if skip_sig else 0) << 24)


def build_initial_attach_apn_payload(
    apn: str, cid: int = 1, pdp_type: int = 1, roam_pdp_type=None, apn_type: int = 0, auth_type: int = 0
) -> bytes:
    """Verified 239B payload (251B RCM) matching ProtocolPsBuilder::BuildSetInitialAttachApn @ 0x7c280."""
    buf = bytearray(239)
    roam_pdp = pdp_type if roam_pdp_type is None else roam_pdp_type
    proto_rat = 0x16 if (pdp_type == 5 or roam_pdp == 5) else 0x0E
    buf[0] = cid & 0xFF
    buf[1] = proto_rat
    buf[2] = 0
    buf[3] = apn_type & 0xFF
    if apn:
        ab = apn.encode("ascii")[:100]
        buf[4 : 4 + len(ab)] = ab
    buf[205] = auth_type & 0xFF
    buf[206] = pdp_type & 0xFF
    buf[207] = 0
    buf[236] = roam_pdp & 0xFF
    buf[237] = 0
    buf[238] = 0
    return bytes(buf)


def decode_cell_info_list(payload: bytes) -> dict:
    """Decode SIT_GET_CELL_INFO_LIST (0x070C) count + safe public structural summary.

    Only reads `<I count` and bounded per-entry framing/header words (public radio cell
    list metadata). Never parses or exposes subscriber IDs (IMSI/ICCID/IMEI/MSISDN/AID).
    """
    if len(payload) < 4:
        return {
            "valid": False,
            "count": 0,
            "payload_len": len(payload),
            "body_len": 0,
            "stride": 0,
            "truncated": True,
            "entries": [],
        }
    count = struct.unpack_from("<I", payload, 0)[0]
    body = payload[4:]
    if count == 0:
        return {
            "valid": True,
            "count": 0,
            "payload_len": len(payload),
            "body_len": len(body),
            "stride": 0,
            "truncated": False,
            "entries": [],
        }
    max_entries = 64
    if count > max_entries or len(body) < count:
        return {
            "valid": True,
            "count": count,
            "payload_len": len(payload),
            "body_len": len(body),
            "stride": 0,
            "truncated": True,
            "entries": [],
        }
    stride = len(body) // count
    truncated = (len(body) % count) != 0
    entries = []
    for i in range(count):
        off = i * stride
        entry = body[off : off + stride]
        head_u32 = struct.unpack_from("<I", entry, 0)[0] if len(entry) >= 4 else 0
        word1_u32 = struct.unpack_from("<I", entry, 4)[0] if len(entry) >= 8 else 0
        entries.append({
            "index": i,
            "offset": 4 + off,
            "length": len(entry),
            "head_u32": head_u32,
            "word1_u32": word1_u32,
        })
    return {
        "valid": True,
        "count": count,
        "payload_len": len(payload),
        "body_len": len(body),
        "stride": stride,
        "truncated": truncated,
        "entries": entries,
    }


def decode_available_networks(payload: bytes) -> dict:
    """Verified ProtocolNetAvailableNetworkAdapter @ 0x4c310, 0x4c380."""
    if len(payload) < 4:
        return {"valid": False, "count": 0, "networks": []}
    count = struct.unpack_from("<I", payload, 0)[0]
    st_map = {1: "available", 2: "current", 3: "forbidden"}
    networks = []
    for i in range(count):
        off = 4 + 14 * i
        if off + 14 > len(payload):
            break
        sit_rat, raw_plmn, status = struct.unpack_from("<I6sI", payload, off)
        plmn = raw_plmn.split(b"\x00", 1)[0].split(b"#", 1)[0].decode("ascii", errors="replace").strip()
        ril_rat = SIT_TO_RADIO_TECH[sit_rat - 1] if 1 <= sit_rat <= len(SIT_TO_RADIO_TECH) else 0
        networks.append({
            "sit_rat": sit_rat,
            "ril_rat": ril_rat,
            "rat_name": RADIO_TECH_NAMES.get(ril_rat, f"RAT_{ril_rat}"),
            "plmn": plmn,
            "status": status,
            "status_name": st_map.get(status, "unknown"),
        })
    return {"valid": True, "count": count, "networks": networks}


def build_set_ntw_manual_payload(plmn: str, proto_rat: int = 0) -> bytes:
    """Verified 10B payload (22B RCM) matching BuildSetNetworkSelectionManual @ 0x770c0."""
    pb = plmn.encode("ascii")[:6].ljust(6, b"#")[:6]
    return struct.pack("<I6s", proto_rat & 0xFFFFFFFF, pb)


def build_set_stack_status_payload(enable: bool) -> bytes:
    """Verified 1B payload (13B RCM) matching BuildSetStatckStatus @ 0x752b0."""
    return struct.pack("<B", 1 if enable else 0)


def build_set_ps_service_payload(allow: bool) -> bytes:
    """Verified 1B payload (13B RCM) matching BuildAllowData @ 0x77560."""
    return struct.pack("<B", 1 if allow else 0)


def build_set_screen_state_payload(on: bool) -> bytes:
    """Verified 4B payload (16B RCM) matching ProtocolMiscBuilder::SetScreenState @ 0x73de0."""
    return struct.pack("<I", 1 if on else 0)


def _fmt_ip(raw: bytes, is_v6: bool) -> str:
    if not any(raw):
        return ""
    try:
        if is_v6:
            return str(ipaddress.IPv6Address(raw[:16]))
        return str(ipaddress.IPv4Address(raw[:4]))
    except ValueError:
        return ""


def decode_data_call_item(buf: bytes) -> dict:
    if len(buf) < 67:
        return {"valid": False, "len": len(buf)}
    status = struct.unpack_from("<H", buf, 0)[0]
    cid = buf[2]
    raw_active = buf[3]
    active = 2 if raw_active == 1 else (1 if raw_active == 2 else raw_active)
    pdp_type = buf[4]
    ipv4 = _fmt_ip(buf[5:9], False) if pdp_type in (1, 3) else ""
    ipv6 = _fmt_ip(buf[9:25], True) if pdp_type in (2, 3) else ""
    dns_type = buf[0x19]
    dns_v4 = []
    dns_v6 = []
    if dns_type in (1, 3):
        for off in (0x1A, 0x2E):
            s = _fmt_ip(buf[off : off + 4], False)
            if s:
                dns_v4.append(s)
    if dns_type in (2, 3):
        for off in (0x1E, 0x32):
            s = _fmt_ip(buf[off : off + 16], True)
            if s:
                dns_v6.append(s)
    mtu = struct.unpack_from("<I", buf, 0x7F)[0] if len(buf) >= 0x84 else 0
    if len(buf) >= 280:
        mtu_v4 = struct.unpack_from("<H", buf, 0x103)[0]
        if mtu == 0 and mtu_v4:
            mtu = mtu_v4
    return {
        "valid": True,
        "status": status,
        "cid": cid,
        "raw_active": raw_active,
        "active": active,
        "active_name": SIT_DC_ACTIVE_NAMES.get(active, f"ACT_{active}"),
        "pdp_type": pdp_type,
        "pdp_type_name": SIT_PDP_TYPE_NAMES.get(pdp_type, f"PDP_{pdp_type}"),
        "ipv4": ipv4,
        "ipv6": ipv6,
        "dns_v4": dns_v4,
        "dns_v6": dns_v6,
        "mtu": mtu,
    }


def decode_data_call_list(payload: bytes) -> dict:
    if not payload:
        return {"valid": False, "count": 0, "calls": []}
    count = payload[0]
    body = payload[1:]
    if count == 0:
        return {"valid": True, "count": 0, "stride": 0, "calls": []}
    stride = len(body) // count
    for cand in (125, 132, 234, 239, 246, 280, 292):
        if count * cand == len(body):
            stride = cand
            break
    calls = []
    if stride >= 67:
        for i in range(count):
            off = i * stride
            if off + 67 > len(body):
                break
            calls.append(decode_data_call_item(body[off : off + stride]))
    return {
        "valid": True,
        "count": count,
        "stride": stride,
        "truncated_items": count - len(calls),
        "calls": calls,
    }


def gsm7_pack(text: str) -> bytes:
    """3GPP TS 23.038 §6.1.2.1 GSM-7 septet packer (bit-identical to SiloModemControl.lean)."""
    septets = [ord(c) & 0x7F for c in text]
    out = bytearray()
    shift = 0
    for i, cur in enumerate(septets):
        if shift == 7:
            shift = 0
            continue
        nxt = septets[i + 1] if (i + 1) < len(septets) else 0
        oct_val = ((cur >> shift) | ((nxt << (7 - shift)) & 0xFF)) & 0xFF
        out.append(oct_val)
        shift += 1
    return bytes(out)


def gsm7_unpack(data: bytes, septet_count: int) -> str:
    """3GPP TS 23.038 GSM-7 septet unpacker (bit-identical to SiloModemControl.lean)."""
    chars = []
    for k in range(septet_count):
        bit_pos = k * 7
        byte_idx = bit_pos >> 3
        bit_off = bit_pos & 7
        b0 = data[byte_idx]
        b1 = data[byte_idx + 1] if (bit_off > 1 and byte_idx + 1 < len(data)) else 0
        ch = ((b0 >> bit_off) | ((b1 << (8 - bit_off)) if bit_off > 1 else 0)) & 0x7F
        chars.append(chr(ch))
    return "".join(chars)


def encode_bcd_phone(number: str):
    """3GPP TS 23.040 semi-octet swapped BCD phone number encoder."""
    is_intl = number.startswith("+")
    digits = number[1:] if is_intl else number
    toa = 0x91 if is_intl else 0x81
    nib_map = {"*": 0x0A, "#": 0x0B}
    nibs = []
    for ch in digits:
        if "0" <= ch <= "9":
            nibs.append(ord(ch) - 0x30)
        elif ch in nib_map:
            nibs.append(nib_map[ch])
        else:
            raise ValueError(f"Invalid dial char {ch!r}")
    out = bytearray()
    for i in range(0, len(nibs), 2):
        d0 = nibs[i]
        d1 = nibs[i + 1] if (i + 1) < len(nibs) else 0x0F
        out.append(((d1 & 0x0F) << 4) | (d0 & 0x0F))
    return len(nibs), toa, bytes(out)


def build_sit_dial(number: str, token: int = 1) -> bytes:
    nb = number.encode("ascii")
    pay = struct.pack("<BBBB", 0, 0, len(nb), 0) + nb
    flen = 20 + len(pay)
    return struct.pack(
        "<HHHHBBH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
    ) + build_sit_rcm_8b(SIT_DIAL, token, pay, RCM_TYPE_REQ)


def build_sit_sms_submit(number: str, text: str, token: int = 1) -> bytes:
    num_dig, toa, bcd = encode_bcd_phone(number)
    ud = gsm7_pack(text)
    tpdu = struct.pack("<BBBBB", 0x00, 0x01, token & 0xFF, num_dig, toa) + bcd + struct.pack("<BBB", 0x00, 0x00, len(text)) + ud
    flen = 20 + len(tpdu)
    return struct.pack(
        "<HHHHBBH",
        EXYNOS_START_MASK, token & 0xFFFF, EXYNOS_SINGLE_CFG, flen,
        EXYNOS_CH_ID_FMT_0, token & 0xFF, 0,
    ) + build_sit_rcm_8b(SIT_SEND_SMS, token, tpdu, RCM_TYPE_REQ)


def decode_stage1_ack(w64: int) -> dict:
    code = (w64 >> 48) & 0xFFFF
    diag0 = (w64 >> 32) & 0xFFFF
    bs = w64 & 0xFFFFFFFF
    return {
        "raw": w64,
        "stage_code": code,
        "stage_name": STAGE1_CODE_NAMES.get(code, f"ERR_0x{w64 & 0xFF:02x}" if code == 0 else f"0x{code:04x}"),
        "diag0_lo16": diag0,
        "boot_stage": bs,
        "boot_decoded": decode_boot_stage(bs),
    }


def decode_stage2_ack(w64: int) -> dict:
    code = (w64 >> 48) & 0xFFFF
    mid = (w64 >> 32) & 0xFFFF
    lo32 = w64 & 0xFFFFFFFF
    return {
        "raw": w64,
        "stage_code": code,
        "stage_name": STAGE2_CODE_NAMES.get(code, f"ERR_0x{w64 & 0xFF:02x}" if code == 0 else f"0x{code:04x}"),
        "meta16": mid,
        "lo32": lo32,
    }


def decode_md_info_ack(payload: bytes) -> dict:
    if len(payload) != 56:
        raise ValueError(f"Expected 56-byte MD_ACK_INFO payload, got {len(payload)}")
    spmi_sim, pcie_w, bar0_w, bar2_w, boot_err, s2mpu_w, toc_w = struct.unpack("<7Q", payload)
    boot_stage = boot_err & 0xFFFFFFFF
    err_rep = (boot_err >> 32) & 0xFFFFFFFF
    return {
        "spmi_sim": spmi_sim,
        "sim_det": (spmi_sim >> 56) & 0xFF,
        "pcie_word": pcie_w,
        "stage": (pcie_w >> 56) & 0xFF,
        "ltssm": (pcie_w >> 48) & 0xFF,
        "vid": pcie_w & 0xFFFF,
        "did": (pcie_w >> 16) & 0xFFFF,
        "bar0_word": bar0_w,
        "bar2_word": bar2_w,
        "boot_stage": boot_stage,
        "boot_decoded": decode_boot_stage(boot_stage),
        "err_report": err_rep,
        "s2mpu_word": s2mpu_w,
        "toc_summary": toc_w,
    }


def decode_md_toc_ack(payload: bytes) -> dict:
    if len(payload) < 4:
        raise ValueError(f"Short MD_ACK_TOC_INFO payload ({len(payload)} B)")
    toc_count, valid_flags = struct.unpack_from("<HH", payload, 0)
    entries = []
    pos = 4
    while pos + 24 <= len(payload):
        tag, b_off, m_off, size, crc, _ = struct.unpack_from("<6I", payload, pos)
        entries.append({
            "tag": tag,
            "name": TOC_TAG_NAMES.get(tag, f"SEC_{tag}"),
            "b_offset": b_off,
            "m_offset": m_off,
            "size": size,
            "crc": crc,
        })
        pos += 24
    return {"toc_count": toc_count, "valid_flags": valid_flags, "entries": entries}


def print_md_info(info: dict, rtt_ms: float) -> None:
    ltssm_str = "S_L0 (LINK UP!)" if info["ltssm"] == 0x11 else f"0x{info['ltssm']:02x}"
    bd = info["boot_decoded"]
    print(f"=== Exynos 5400 5G Modem Telemetry (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(f"  s5910 SPMI / SIM  : 0x{info['spmi_sim']:016x}  SIM_DET={info['sim_det']}")
    print(f"  PCIe0 Link        : stage=0x{info['stage']:02x}  LTSSM={ltssm_str}  VID:DID={info['vid']:04x}:{info['did']:04x}")
    print(f"  BAR0 / BAR2       : BAR0=0x{info['bar0_word']:016x}  BAR2=0x{info['bar2_word']:016x}")
    print(f"  Boot ROM Stage    : 0x{info['boot_stage']:08x} ({bd['class_name']})  err_report=0x{info['err_report']:08x}")
    print(f"  S2MPU_HSI1 Cage   : 0x{info['s2mpu_word']:016x}")
    print(f"  modem_a TOC       : 0x{info['toc_summary']:016x}")


def format_toc_table(toc: dict) -> str:
    lines = [
        f"modem_a TOC (count={toc['toc_count']}, validFlags=0x{toc['valid_flags']:04x}):",
        f"  {'NAME':<10}  {'B_OFFSET':>10}  {'M_OFFSET':>10}  {'SIZE':>10}  {'CRC32':>10}",
        f"  {'-'*10}  {'-'*10}  {'-'*10}  {'-'*10}  {'-'*10}",
    ]
    for e in toc["entries"]:
        lines.append(
            f"  {e['name']:<10}  0x{e['b_offset']:08x}  0x{e['m_offset']:08x}  0x{e['size']:08x}  0x{e['crc']:08x}"
        )
    if not toc["entries"]:
        lines.append("  (no TOC entries reported)")
    return "\n".join(lines)


def cid_to_rmnet_ch(cid: int, ch_ext: bool = True) -> int:
    if 1 <= cid <= 31:
        return (180 + cid) if ch_ext else cid
    return 0


def decode_pktproc_info(payload: bytes) -> dict:
    if len(payload) < 152:
        return {"valid": False, "len": len(payload)}
    w = struct.unpack_from("<38I", payload, 0)
    dl_info0 = w[0]
    dl_queues = []
    for q in range(4):
        b = 1 + q * 5
        dl_queues.append({
            "q": q,
            "cp_desc_pbase": w[b + 0],
            "num_desc": w[b + 1],
            "cp_buff_pbase": w[b + 2],
            "fore_ptr": w[b + 3],
            "rear_ptr": w[b + 4],
            "done_ptr": w[21 + q],
        })
    ul_info0, ul_info1 = w[25], w[26]
    ul_queues = []
    for q in range(2):
        b = 27 + q * 5
        ul_queues.append({
            "q": q,
            "name": "HIPRIO" if q == 0 else "NORM",
            "cp_desc_pbase": w[b + 0],
            "num_desc": w[b + 1],
            "cp_buff_pbase": w[b + 2],
            "fore_ptr": w[b + 3],
            "rear_ptr": w[b + 4],
        })
    return {
        "valid": True,
        "dl_info0": dl_info0,
        "dl_num_queues": dl_info0 & 0xF,
        "dl_desc_mode": (dl_info0 >> 4) & 0x3,
        "dl_irq_mode": (dl_info0 >> 6) & 0x3,
        "dl_max_pkt": (dl_info0 >> 8) & 0xFFFF,
        "dl_queues": dl_queues,
        "ul_info0": ul_info0,
        "ul_num_queues": ul_info0 & 0xF,
        "end_bit_owner": (ul_info0 >> 24) & 1,
        "cp_quota": ul_info1 & 0xFFFF,
        "ul_queues": ul_queues,
        "s2mpu_flt": w[37],
    }


def rfc1071_checksum(data: bytes) -> int:
    acc = 0
    for i in range(0, len(data) - 1, 2):
        acc += (data[i] << 8) | data[i + 1]
    if len(data) & 1:
        acc += data[-1] << 8
    acc = (acc & 0xFFFF) + (acc >> 16)
    acc = (acc & 0xFFFF) + (acc >> 16)
    return (~acc) & 0xFFFF


def build_raw_ipv4_icmp_ping(src_ip: str, dst_ip: str, seq: int = 1) -> bytes:
    src_b = ipaddress.IPv4Address(src_ip).packed
    dst_b = ipaddress.IPv4Address(dst_ip).packed
    ip_hdr = bytearray(struct.pack("!BBHHHBBH4s4s", 0x45, 0, 38, 0x5110, 0x4000, 64, 1, 0, src_b, dst_b))
    struct.pack_into("!H", ip_hdr, 10, rfc1071_checksum(bytes(ip_hdr)))
    icmp = bytearray(struct.pack("!BBHHH", 8, 0, 0, 0x5110, seq & 0xFFFF) + b"SILO-5G-NR")
    struct.pack_into("!H", icmp, 2, rfc1071_checksum(bytes(icmp)))
    return bytes(ip_hdr + icmp)


def build_raw_ipv4_udp_dns(
    src_ip: str, dst_ip: str, txid: int = 0x5200, qname: str = "example.com", qtype: int = 1, sport: int = 53511
) -> bytes:
    src_b = ipaddress.IPv4Address(src_ip).packed
    dst_b = ipaddress.IPv4Address(dst_ip).packed
    q = bytearray(struct.pack("!HHHHHH", txid & 0xFFFF, 0x0100, 1, 0, 0, 0))
    for lbl in qname.strip(".").split("."):
        b = lbl.encode("ascii")
        q.append(len(b))
        q.extend(b)
    q.append(0)
    q.extend(struct.pack("!HH", qtype & 0xFFFF, 1))
    udp = bytearray(struct.pack("!HHHH", sport & 0xFFFF, 53, 8 + len(q), 0) + bytes(q))
    pseudo = src_b + dst_b + struct.pack("!BBH", 0, 17, len(udp))
    csum = rfc1071_checksum(pseudo + bytes(udp))
    struct.pack_into("!H", udp, 6, 0xFFFF if csum == 0 else csum)
    ip_hdr = bytearray(struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), txid & 0xFFFF, 0x4000, 64, 17, 0, src_b, dst_b))
    struct.pack_into("!H", ip_hdr, 10, rfc1071_checksum(bytes(ip_hdr)))
    return bytes(ip_hdr) + bytes(udp)


def ipv6_l4_checksum(src_b: bytes, dst_b: bytes, next_hdr: int, l4: bytes) -> int:
    pseudo = src_b + dst_b + struct.pack("!I3xB", len(l4), next_hdr & 0xFF)
    c = rfc1071_checksum(pseudo + l4)
    return 0xFFFF if (next_hdr == 17 and c == 0) else c


def build_raw_ipv6_icmp_ping(
    src_ip: str, dst_ip: str, seq: int = 1, ident: int = 0x5110, data: bytes = b"SILOEL2!"
) -> bytes:
    src_b = ipaddress.IPv6Address(src_ip).packed
    dst_b = ipaddress.IPv6Address(dst_ip).packed
    icmp = bytearray(struct.pack("!BBHHH", 128, 0, 0, ident & 0xFFFF, seq & 0xFFFF) + data)
    struct.pack_into("!H", icmp, 2, ipv6_l4_checksum(src_b, dst_b, 58, bytes(icmp)))
    hdr = struct.pack("!IHBB16s16s", 0x60000000, len(icmp), 58, 64, src_b, dst_b)
    return hdr + bytes(icmp)


def build_raw_ipv6_udp_dns(
    src_ip: str, dst_ip: str, txid: int = 0x5200, qname: str = "example.com", qtype: int = 1, sport: int = 53511
) -> bytes:
    src_b = ipaddress.IPv6Address(src_ip).packed
    dst_b = ipaddress.IPv6Address(dst_ip).packed
    q = bytearray(struct.pack("!HHHHHH", txid & 0xFFFF, 0x0100, 1, 0, 0, 0))
    for lbl in qname.strip(".").split("."):
        b = lbl.encode("ascii")
        q.append(len(b))
        q.extend(b)
    q.append(0)
    q.extend(struct.pack("!HH", qtype & 0xFFFF, 1))
    udp = bytearray(struct.pack("!HHHH", sport & 0xFFFF, 53, 8 + len(q), 0) + bytes(q))
    struct.pack_into("!H", udp, 6, ipv6_l4_checksum(src_b, dst_b, 17, bytes(udp)))
    hdr = struct.pack("!IHBB16s16s", 0x60000000, len(udp), 17, 64, src_b, dst_b)
    return hdr + bytes(udp)


def _skip_dns_name(buf: bytes, off: int) -> int:
    for _ in range(64):
        if off >= len(buf):
            return len(buf)
        ln = buf[off]
        if ln == 0:
            return off + 1
        if (ln & 0xC0) == 0xC0:
            return min(len(buf), off + 2)
        off += 1 + ln
    return len(buf)


def parse_dns_response(dns: bytes) -> dict:
    if len(dns) < 12:
        return {"valid": False}
    txid, flags, qd, an, _, _ = struct.unpack_from("!HHHHHH", dns, 0)
    off = 12
    for _ in range(qd):
        off = _skip_dns_name(dns, off) + 4
    answers = []
    for _ in range(an):
        if off >= len(dns):
            break
        off = _skip_dns_name(dns, off)
        if off + 10 > len(dns):
            break
        rtype, _, ttl, rdlen = struct.unpack_from("!HHIH", dns, off)
        off += 10
        if off + rdlen > len(dns):
            break
        rdata = dns[off : off + rdlen]
        off += rdlen
        if rtype == 1 and len(rdata) == 4:
            answers.append(("A", ttl, str(ipaddress.IPv4Address(rdata))))
        elif rtype == 28 and len(rdata) == 16:
            answers.append(("AAAA", ttl, str(ipaddress.IPv6Address(rdata))))
    return {"valid": True, "txid": txid, "flags": flags, "rcode": flags & 0xF, "ancount": an, "answers": answers}


def parse_raw_ipv6_summary(pkt: bytes) -> str:
    if len(pkt) < 40 or (pkt[0] >> 4) != 6:
        return f"RAW(len={len(pkt)}, head={pkt[:16].hex()})"
    plen, nh, hlim = struct.unpack_from("!HBB", pkt, 4)
    src = str(ipaddress.IPv6Address(pkt[8:24]))
    dst = str(ipaddress.IPv6Address(pkt[24:40]))
    l4 = pkt[40 : 40 + plen] if (40 + plen <= len(pkt)) else pkt[40:]
    extra = ""
    if nh == 58 and len(l4) >= 4:
        itype, icode = l4[0], l4[1]
        if itype in (128, 129) and len(l4) >= 8:
            iid, iseq = struct.unpack_from("!HH", l4, 4)
            extra = f" ICMPv6(t={itype},c={icode},id=0x{iid:04x},seq={iseq})"
        else:
            extra = f" ICMPv6(t={itype},c={icode})"
    elif nh == 17 and len(l4) >= 8:
        sport, dport, ulen, _ = struct.unpack_from("!HHHH", l4, 0)
        extra = f" UDP({sport}->{dport},len={ulen})"
        if sport == 53 and len(l4) >= 20:
            dns = parse_dns_response(l4[8:])
            if dns.get("valid"):
                extra += f" DNS(txid=0x{dns['txid']:04x},rcode={dns['rcode']},an={dns['ancount']},ans={dns['answers']})"
    return f"IPv6 {src} -> {dst} nh={nh} hlim={hlim} plen={plen}{extra}"


def parse_raw_ipv4_summary(pkt: bytes) -> str:
    if not pkt:
        return "(empty)"
    ver = pkt[0] >> 4
    if ver == 4 and len(pkt) >= 20:
        ihl = (pkt[0] & 0xF) * 4
        if ihl < 20 or len(pkt) < ihl:
            return f"IPv4(bad_ihl={ihl}, len={len(pkt)})"
        tot_len, _, _, ttl, proto, csum = struct.unpack_from("!HHHBBH", pkt, 2)
        src = str(ipaddress.IPv4Address(pkt[12:16]))
        dst = str(ipaddress.IPv4Address(pkt[16:20]))
        ip_ok = int(rfc1071_checksum(pkt[:ihl]) == 0)
        extra = ""
        if proto == 1 and len(pkt) >= ihl + 8:
            itype, icode, _, iid, iseq = struct.unpack_from("!BBHHH", pkt, ihl)
            extra = f" ICMP(t={itype},c={icode},id=0x{iid:04x},seq={iseq})"
        elif proto in (6, 17) and len(pkt) >= ihl + 4:
            sport, dport = struct.unpack_from("!HH", pkt, ihl)
            pnm = "TCP" if proto == 6 else "UDP"
            extra = f" {pnm}({sport}->{dport})"
            if proto == 17 and sport == 53 and len(pkt) >= ihl + 20:
                dns = parse_dns_response(pkt[ihl + 8 :])
                if dns.get("valid"):
                    extra += f" DNS(txid=0x{dns['txid']:04x},rcode={dns['rcode']},an={dns['ancount']},ans={dns['answers']})"
        return f"IPv4 {src} -> {dst} proto={proto} ttl={ttl} len={tot_len} ipCsumOk={ip_ok}{extra}"
    if ver == 6 and len(pkt) >= 40:
        return parse_raw_ipv6_summary(pkt)
    return f"RAW(len={len(pkt)}, head={pkt[:16].hex()})"


# ============================================================================
# macOS libusb-1.0 Transport (Zero Pip Deps)
# ============================================================================

class SiloUsbModemLink:
    def __init__(self, vid: int = VID, pid: int = PID):
        self.vid = vid
        self.pid = pid
        self.lib = self._load_libusb()
        self.ctx = ctypes.c_void_p()
        self.handle = None
        self.rx_stream = bytearray()

    @staticmethod
    def _load_libusb():
        for path in ("/opt/homebrew/lib/libusb-1.0.dylib", "/usr/local/lib/libusb-1.0.dylib",
                     "libusb-1.0.dylib", "libusb-1.0.so.0"):
            if os.path.sep in path and not os.path.exists(path):
                continue
            try:
                lib = ctypes.CDLL(path)
                lib.libusb_init.argtypes = [ctypes.POINTER(ctypes.c_void_p)]
                lib.libusb_exit.argtypes = [ctypes.c_void_p]
                lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
                lib.libusb_open_device_with_vid_pid.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_uint16]
                lib.libusb_claim_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_release_interface.argtypes = [ctypes.c_void_p, ctypes.c_int]
                lib.libusb_close.argtypes = [ctypes.c_void_p]
                lib.libusb_bulk_transfer.argtypes = [
                    ctypes.c_void_p, ctypes.c_ubyte, ctypes.c_void_p, ctypes.c_int,
                    ctypes.POINTER(ctypes.c_int), ctypes.c_uint,
                ]
                return lib
            except OSError:
                continue
        raise RuntimeError("Could not load libusb-1.0 (install via `brew install libusb`)")

    def open(self, timeout_s: float = 10.0) -> None:
        if self.lib.libusb_init(ctypes.byref(self.ctx)) != 0:
            raise RuntimeError("libusb_init failed")
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout_s:
            h = self.lib.libusb_open_device_with_vid_pid(self.ctx, self.vid, self.pid)
            if h:
                if self.lib.libusb_claim_interface(h, 0) == 0:
                    self.handle = h
                    self._drain_rx()
                    return
                self.lib.libusb_close(h)
            time.sleep(0.2)
        self.lib.libusb_exit(self.ctx)
        self.ctx = ctypes.c_void_p()
        raise RuntimeError(f"Silo EL2 USB gadget {self.vid:04x}:{self.pid:04x} not found")

    def close(self) -> None:
        if self.handle:
            self.lib.libusb_release_interface(self.handle, 0)
            self.lib.libusb_close(self.handle)
            self.handle = None
        if self.ctx:
            self.lib.libusb_exit(self.ctx)
            self.ctx = ctypes.c_void_p()

    def _drain_rx(self) -> None:
        buf = (ctypes.c_ubyte * 512)()
        for _ in range(32):
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), 20)
            if rc != 0 or got.value == 0:
                break
        self.rx_stream.clear()

    def send_bytes(self, data: bytes, timeout_ms: int = 1000) -> None:
        tx = (ctypes.c_ubyte * len(data)).from_buffer_copy(data)
        sent = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(self.handle, EP_OUT, tx, len(data), ctypes.byref(sent), timeout_ms)
        if rc != 0 or sent.value != len(data):
            raise RuntimeError(f"USB Bulk OUT failed: rc={rc}, sent={sent.value}/{len(data)}")

    def recv_smd1(self, timeout_s: float = 3.0):
        buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            res = extract_smd1_from_stream(self.rx_stream)
            if res is not None:
                return res
            rem_ms = max(20, int((deadline - time.monotonic()) * 1000))
            got = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(self.handle, EP_IN, buf, 512, ctypes.byref(got), min(rem_ms, 200))
            if rc == 0 and got.value > 0:
                self.rx_stream.extend(bytes(buf[:got.value]))
            elif rc not in (0, -7):
                raise RuntimeError(f"USB Bulk IN failed: rc={rc}")
        raise TimeoutError(f"No valid SMD1 reply received within {timeout_s:.2f}s")

    def exchange_smd1(self, cmd_type: int, seq: int, payload: bytes = b"", timeout_s: float = 3.0):
        frame = encode_smd1(cmd_type, seq, payload)
        t0 = time.perf_counter()
        self.send_bytes(frame)
        rcmd, rseq, rpay = self.recv_smd1(timeout_s=timeout_s)
        return rcmd, rseq, rpay, (time.perf_counter() - t0) * 1000.0


# ============================================================================
# CLI Operations (`--self-test`, `--info`, `--toc`, `--bar0-read`, `--dump-bar0`, `--power-off`)
# ============================================================================

def run_self_test() -> int:
    tests = []

    # 1. CRC-16-CCITT & SMD1 magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert crc16_ccitt(SMD1_MAGIC) == 0x6EDF
    assert SMD1_MAGIC not in (b"SN", b"WF", b"\xbe\x50")
    tests.append("SMD1 CRC-16-CCITT ('123456789'==0x29B1, 'MD'==0x6EDF) & disjointness")

    # 2. SMD1 encode/decode + noisy stream resync + CRC corruption rejection
    req = encode_smd1(MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    assert decode_smd1(req) == (MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    noisy = bytearray(b"MODEM PCIE0 MD_NOISE \x57\x46\x01\x00" + req + b"TAIL")
    assert extract_smd1_from_stream(noisy) == (MD_CMD_BAR0_RD, 11, struct.pack("<I", 0x10))
    assert bytes(noisy) == b"TAIL"
    bad = bytearray(req)
    bad[-1] ^= 0x33
    try:
        decode_smd1(bytes(bad))
        raise AssertionError("Should reject bad CRC")
    except ValueError:
        pass
    tests.append("SMD1 framing encode/decode, stream resync & CRC rejection")

    # 3. Exynos 5400 BOOT_STAGE_5400 decoder
    assert decode_boot_stage(0x0000)["class_name"] == "ROM_IDLE"
    assert decode_boot_stage(0x0001)["class_name"] == "ROM_START"
    assert decode_boot_stage(0x001F)["class_name"] == "PCI_LINKUP"
    assert decode_boot_stage(0x007F)["class_name"] == "CP_BOOT_WAIT_DB"
    assert decode_boot_stage(0x0FFF)["class_name"] == "STAGE1_PBL_DL"
    assert decode_boot_stage(0x3FFF)["class_name"] == "STAGE2_BL1_DONE"
    assert decode_boot_stage(0xFFFF)["class_name"] == "BOOT_STAGE_DONE"
    assert not decode_boot_stage(0xFFFFFFFF)["valid"]
    tests.append("Exynos 5400 BOOT_STAGE_5400 classification (ROM..DONE + BOOT_FAIL)")

    # 4. SBD 2 MiB SHMEM cage layout + 20B sbd_rb_desc + 24B Stage 1 boot header
    for rid in range(len(SBD_REGION_OFFSETS)):
        addr = sbd_layout_addr(MODEM_DMA_BASE, rid)
        assert MODEM_DMA_BASE <= addr < MODEM_DMA_END
    assert sbd_layout_addr(MODEM_DMA_BASE, 3) == 0x84200F0C
    assert sbd_layout_addr(MODEM_DMA_BASE, 8) == 0x84280000
    assert sbd_layout_addr(MODEM_DMA_BASE, 10) == 0
    rb = build_sbd_rb_desc_20b(EXYNOS_CH_ID_FMT_0, 0, 1, 32, 2048)
    assert len(rb) == 20 and struct.unpack("<HHHHIHHHH", rb) == (245, 0, 0, 1, 2, 32, 1, 2048, 0)
    b1 = build_boot_stage1_hdr_24b(0x84280000, 0x18000, 0x0001)
    assert len(b1) == 24 and struct.unpack("<6I", b1) == (0x84280000, 0, 0x18000, 1, 0xBDBD, 0xCAFE)
    tests.append("SBD 2 MiB SHMEM layout (0x84200000), 20B sbd_rb_desc & 24B Stage 1 hdr")

    # 5. Exynos/SIT 12B REQ/RESP & 8B IND framing
    sit_req = build_sit_req_24b(SIT_GET_BASEBAND_VERSION, 0x0042, b"\xff")
    assert len(sit_req) == 25 and struct.unpack_from("<HHHHBB", sit_req, 0) == (0xABCD, 0x42, 0xC000, 25, 245, 0x42)
    assert struct.unpack_from("<BBHHIBB", sit_req, 12) == (RCM_TYPE_REQ, 0, SIT_GET_BASEBAND_VERSION, 13, 0x42, 0, 0)
    sit_rep = build_sit_resp(SIT_GET_BASEBAND_VERSION, 0x42, 0, b"\xffg5400c-test")
    assert len(sit_rep) == 36 and sit_rep[24:] == b"\xffg5400c-test"
    sit_ind = struct.pack("<HHHHBBH", EXYNOS_START_MASK, 1, EXYNOS_SINGLE_CFG, 24, EXYNOS_CH_ID_FMT_0, 1, 0) \
            + build_sit_rcm_ind(SIT_IND_RADIO_STATE_CHANGED, struct.pack("<I", 2))
    dec_ind = decode_exynos_sit_frame(sit_ind)
    assert dec_ind["valid"] and dec_ind["rcm_type"] == RCM_TYPE_IND and dec_ind["hdr_len"] == 8 and dec_ind["pay_len"] == 4
    tests.append("Exynos/SIT 12B link + 12B REQ/RESP & 8B IND RCM framing")

    # 6. MD_ACK_INFO (56 B) & MD_ACK_TOC_INFO decode + table formatting
    info_pay = struct.pack(
        "<7Q",
        0x0100000000000059,
        0x06111000A5A5144D,
        0x0001000040000000,
        0x0000000000000000,
        0x000000000000007F,
        0x0000000200000002,
        0x8004000000000200,
    )
    info = decode_md_info_ack(info_pay)
    assert info["vid"] == 0x144D and info["did"] == 0xA5A5 and info["ltssm"] == 0x11
    assert info["boot_decoded"]["class_name"] == "CP_BOOT_WAIT_DB"
    toc_pay = struct.pack("<HH", 4, 1) + struct.pack("<6I", 0, 0x200, 0x0, 0x18000, 0x12345678, 0) \
            + struct.pack("<6I", 1, 0x20000, 0x40000000, 0x3800000, 0x9ABCDEF0, 0)
    toc = decode_md_toc_ack(toc_pay)
    assert toc["toc_count"] == 4 and len(toc["entries"]) == 2 and toc["entries"][0]["name"] == "BOOT"
    assert "MAIN" in format_toc_table(toc)
    tests.append("SMD1 MD_ACK_INFO (56B) & MD_ACK_TOC_INFO decode + table format")

    # 7. 3GPP TS 23.038 GSM-7 canonical "hellohello", semi-octet BCD, SIT_DIAL, SIT_SEND_SMS & Stage-1 handoff
    packed = gsm7_pack("hellohello")
    assert packed == bytes.fromhex("E8329BFD4697D9EC37")
    assert gsm7_unpack(packed, 10) == "hellohello"
    ndig, toa, bcd = encode_bcd_phone("+17875551234")
    assert (ndig, toa, bcd) == (11, 0x91, bytes.fromhex("7178551532F4"))
    dial_f = build_sit_dial("+17875551234", token=0x42)
    assert len(dial_f) == 36 and dial_f[24:] == b"+17875551234"
    sms_f = build_sit_sms_submit("+17875551234", "hellohello", token=9)
    assert len(sms_f) == 43 and sms_f[34:] == bytes.fromhex("E8329BFD4697D9EC37")
    st1 = decode_stage1_ack(0x5401A5A500003FFF)
    assert st1["stage_name"] == "BL1_DOWNLOAD_DONE" and st1["diag0_lo16"] == 0xA5A5
    st2_ok = decode_stage2_ack(0x54200711A5A5144D)
    assert st2_ok["stage_name"] == "STAGE2_PSP_RELINK_OK" and st2_ok["lo32"] == 0xA5A5144D
    assert decode_stage2_ack(0x5421000000003FFF)["stage_name"] == "STUCK_AT_BL1"
    assert decode_stage2_ack(0x542200010000FFFF)["stage_name"] == "WAIT_CP2AP_WAKE_TIMEOUT"
    assert decode_stage2_ack(0x542304010000FFFF)["stage_name"] == "RELINK_TIMEOUT"
    assert decode_stage2_ack(0x54FA000000000001)["stage_name"] == "TRAPPED_BY_CRASH_GUARD"
    assert decode_smd1(encode_smd1(MD_CMD_BOOT_STAGE2, 25, b"")) == (MD_CMD_BOOT_STAGE2, 25, b"")
    st2_pay = struct.pack("<III", 0xB810, 0x16800, 1)
    assert decode_smd1(encode_smd1(MD_CMD_BOOT_STAGE2, 26, st2_pay)) == (MD_CMD_BOOT_STAGE2, 26, st2_pay)
    st1_pay = struct.pack("<II", 0x410, 0xB400)
    assert decode_smd1(encode_smd1(MD_CMD_BOOT_STAGE1, 29, st1_pay)) == (MD_CMD_BOOT_STAGE1, 29, st1_pay)
    assert decode_smd1(encode_smd1(MD_CMD_MSI_DUMP, 27, b"")) == (MD_CMD_MSI_DUMP, 27, b"")
    peek_pay = struct.pack("<II", (2 << 28) | 0x400, 256)
    assert decode_smd1(encode_smd1(MD_CMD_MODEM_PEEK, 28, peek_pay)) == (MD_CMD_MODEM_PEEK, 28, peek_pay)
    assert decode_smd1(encode_smd1(MD_CMD_IPC_DUMP, 30, b"")) == (MD_CMD_IPC_DUMP, 30, b"")
    smd_dial = encode_smd1(MD_CMD_DIAL, 21, b"+17875551234")
    assert decode_smd1(smd_dial) == (MD_CMD_DIAL, 21, b"+17875551234")
    tests.append("3GPP GSM-7 ('hellohello'==E8329BFD4697D9EC37), BCD, SIT_DIAL/SMS & Stage-1/2 handoff")

    udl_req = struct.pack("<IIII", 3, UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_CRC | UDL_FLAG_DONE, 0, 10000)
    assert decode_smd1(encode_smd1(MD_CMD_UDL_STAGE, 31, udl_req)) == (MD_CMD_UDL_STAGE, 31, udl_req)
    udl_ack = struct.pack("<12I", 0, 3, 1756, 0x524E694, 0xA13D, 0xC13D, 0xC13D, 4200, 0x5000, 0x5000, 0x700, 0x700)
    assert decode_smd1(encode_smd1(MD_ACK_UDL_STAGE, 31, udl_ack)) == (MD_ACK_UDL_STAGE, 31, udl_ack)
    assert UDL_STATUS_NAMES[0] == "OK"
    assert UDL_STAGE_DEFAULT_FLAGS[0] == (UDL_FLAG_DONE | UDL_FLAG_BOOT)
    assert UDL_STAGE_DEFAULT_FLAGS[1] == (UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE)
    assert UDL_STAGE_DEFAULT_FLAGS[15] == UDL_FLAG_START
    tests.append("STD_UDL (MD_CMD_UDL_STAGE / 0x8E) framing, stage flags & status codec")

    # 9. Full stage table (1..10 + 0xF END), MD_CMD_ONLINE (0x0F/0x8F) & FMT/RAW XCHG (16/17) stream codecs
    assert UDL_FULL_SEQUENCE == (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15)
    assert tuple(UDL_STAGE_DEFAULT_SRC.get(s, 0) for s in UDL_FULL_SEQUENCE) == (0, 0, 0, 0, 0, 0, 2, 3, 4, 5, 0)
    on_req = struct.pack("<I", 15000)
    assert decode_smd1(encode_smd1(MD_CMD_ONLINE, 32, on_req)) == (MD_CMD_ONLINE, 32, on_req)
    on_ack = struct.pack("<12I", 0, 0x1F, 0xC8, 0x20, 0x7, 0xAA, 1, 0, 0, 0, 0, 42)
    on_frame = encode_smd1(MD_ACK_ONLINE, 32, on_ack)
    assert extract_smd1_from_stream(bytearray(on_frame)) == (MD_ACK_ONLINE, 32, on_ack)
    rcm = build_sit_rcm_req(SIT_GET_BASEBAND_VERSION, 0x55, b"\xff")
    fmt_req = struct.pack("<II", 1500, EXYNOS_CH_ID_FMT_0) + rcm
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_CMD_FMT_XCHG, 33, fmt_req))) == (MD_CMD_FMT_XCHG, 33, fmt_req)
    fmt_ack = struct.pack("<8I", 0, 24, 24, 32, 32, 32, 32, 0x82) + build_sit_resp(SIT_GET_BASEBAND_VERSION, 0x55)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_ACK_FMT_XCHG, 33, fmt_ack))) == (MD_ACK_FMT_XCHG, 33, fmt_ack)
    raw_ack = struct.pack("<8I", 1, 0, 0, 0, 0, 0, 0, 0)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_ACK_RAW_XCHG, 34, raw_ack))) == (MD_ACK_RAW_XCHG, 34, raw_ack)
    dec = decode_exynos_sit_frame(build_sit_resp(SIT_GET_BASEBAND_VERSION, 0x55, 0, b"\xffS5400"))
    assert dec["valid"] and dec["msg_id"] == SIT_GET_BASEBAND_VERSION and dec["rcm_type"] == RCM_TYPE_RESP and dec["rcm_len"] == 18 and dec["payload"] == b"\xffS5400"
    assert "shmem" in PEEK_TARGETS and "hwcfg" in PEEK_TARGETS and "pktproc" in PEEK_TARGETS and PEEK_TARGETS.get("sitbase") == 8
    assert ONLINE_STATUS_NAMES[0] == "ONLINE"
    tests.append("MD_CMD_ONLINE (0x0F/0x8F) & FMT/RAW XCHG (0x10/0x90, 0x11/0x91) stream resync")

    # 10. Verified Exynos 5400 SIT payload encoders & privacy-safe decoders
    assert sit_err_to_ril(0) == 0 and sit_err_to_ril(18) == 52 and sit_err_to_ril(22) == 6 and sit_err_to_ril(99) == 2
    bb_pay = bytearray(282)
    bb_pay[0] = 0xFF
    bb_pay[1:12] = b"g5400c-test"
    bb_pay[33:39] = b"REV1.0"
    bb_pay[250:255] = b"S5400"
    bb = decode_baseband_version(bytes(bb_pay))
    assert bb["sw_ver"] == "g5400c-test" and bb["hw_ver"] == "REV1.0" and bb["cp_chipset"] == "S5400"
    sim_pay = bytearray(3 + 63)
    sim_pay[0], sim_pay[1], sim_pay[2] = 1, 3, 1
    sim_pay[3], sim_pay[4], sim_pay[5] = 2, 5, 0
    sim_pay[6:22] = b"SECRET_AID_VALUE"
    sim_pay[3 + 57 : 3 + 63] = bytes([3, 3, 3, 10, 3, 10])
    sim_dec = decode_sim_status(bytes(sim_pay))
    assert sim_dec["card_state_name"] == "PRESENT" and sim_dec["num_apps"] == 1
    assert sim_dec["apps"][0]["app_type_name"] == "USIM" and sim_dec["apps"][0]["app_state_name"] == "READY"
    assert "SECRET_AID_VALUE" not in repr(sim_dec)
    assert decode_radio_state(struct.pack("<I", 2))["state_name"] == "ON"
    assert decode_radio_state(struct.pack("<I", 1), is_ind=True)["state_name"] == "OFF"
    assert build_radio_power_payload(True) == struct.pack("<IBB", 2, 0, 0)
    reg_nr = bytearray(75)
    reg_nr[0], reg_nr[3] = 1, 21
    struct.pack_into("<I", reg_nr, 8, 0x123456)
    reg_nr[0x22] = 2
    reg_nr[39], reg_nr[41] = 1, 1
    struct.pack_into("<Q", reg_nr, 42, 0x1122334455)
    struct.pack_into("<II", reg_nr, 54, 0x555, 640000)
    struct.pack_into("<II", reg_nr, 0x3E, 3, 7)
    dr = decode_data_reg_state(bytes(reg_nr))
    assert dr["reg_state_name"] == "REG_HOME" and dr["rat_name"] == "NR" and dr["tac"] == 0x555 and dr["channel_num"] == 640000 and dr["nr_cid"] == 0x1122334455
    assert dr["emc_service"] == 2 and dr["emf"] == 3 and dr["attach_type"] == 7
    reg_em = bytearray(75)
    reg_em[0], reg_em[3] = 20, 21
    assert decode_data_reg_state(bytes(reg_em))["reg_state_name"] == "REG_EMERG_ONLY"
    op_pay = b"310260" + b"T-Mobile".ljust(32, b"\x00") + b"T-Mobile US".ljust(64, b"\x00")
    op = decode_operator(op_pay)
    assert op["plmn"] == "310260" and op["short_name"] == "T-Mobile" and op["long_name"] == "T-Mobile US"
    sig_pay = bytearray(202)
    struct.pack_into("<h", sig_pay, 0, 0x44)
    struct.pack_into("<7i", sig_pay, 2 + 0x3C, 28, 95, 10, 120, 1, 12, 2)
    struct.pack_into("<6i", sig_pay, 2 + 0x58, -88, -9, 18, -90, -10, 15)
    struct.pack_into("<i", sig_pay, 2 + 0xC4, 4)
    sg = decode_signal_strength(bytes(sig_pay))
    assert sg["lte"]["rsrp"] == 95 and sg["nr"]["ss_rsrp"] == -88 and sg["nr"]["ta"] == 4
    sdc_pay = build_setup_data_call_payload("fast.t-mobile.com", cid=1, pdp_type=1, rat=21)
    assert len(sdc_pay) == 234 and sdc_pay[0] == 1 and sdc_pay[1] == 21 and sdc_pay[206] == 1
    assert len(build_sit_rcm_req(SIT_SETUP_DATA_CALL, 7, sdc_pay)) == 246
    assert build_deact_data_call_payload(1, 0) == b"\x01\x00"
    assert build_set_uicc_payload(True) == b"\x01"
    assert len(build_sit_rcm_req(SIT_SET_UICC_SUBSCRIPTION, 1, build_set_uicc_payload(True))) == 13
    assert build_set_mobile_data_state_payload(True, True) == b"\x01\x01"
    assert len(build_sit_rcm_req(SIT_SET_MOBILE_DATA_STATE, 2, build_set_mobile_data_state_payload(True, True))) == 14
    assert build_set_modems_config_payload(2) == b"\x01" and build_set_modems_config_payload(1) == b"\x00"
    ia_pay = build_initial_attach_apn_payload("fast.t-mobile.com", cid=1, pdp_type=3)
    assert len(ia_pay) == 239 and ia_pay[0] == 1 and ia_pay[1] == 0x0E
    assert ia_pay[4:21] == b"fast.t-mobile.com" and ia_pay[206] == 3 and ia_pay[236] == 3
    assert len(build_sit_rcm_req(SIT_SET_INITIAL_ATTACH_APN, 8, ia_pay)) == 251
    avail_pay = struct.pack("<I", 2) + struct.pack("<I6sI", 20, b"310260", 1) + struct.pack("<I6sI", 21, b"310410", 3)
    an = decode_available_networks(avail_pay)
    assert an["valid"] and an["count"] == 2 and len(an["networks"]) == 2
    assert an["networks"][0]["plmn"] == "310260" and an["networks"][0]["rat_name"] == "LTE" and an["networks"][0]["status_name"] == "available"
    assert an["networks"][1]["plmn"] == "310410" and an["networks"][1]["rat_name"] == "NR" and an["networks"][1]["status_name"] == "forbidden"
    man_pay = build_set_ntw_manual_payload("310260", 14)
    assert len(man_pay) == 10 and len(build_sit_rcm_req(SIT_SET_NTW_MODE_MANUAL, 9, man_pay)) == 22
    assert build_set_stack_status_payload(True) == b"\x01"
    assert build_set_ps_service_payload(True) == b"\x01"
    assert build_set_screen_state_payload(False) == b"\x00\x00\x00\x00"
    assert len(build_sit_rcm_req(SIT_SET_SCREEN_STATE, 10, build_set_screen_state_payload(False))) == 16
    assert len(build_sit_rcm_req(SIT_GET_AVAILABLE_NETWORKS, 11, struct.pack("<I", 0))) == 16
    dc_item = bytearray(132)
    struct.pack_into("<HBBB", dc_item, 0, 0, 1, 1, 1)
    dc_item[5:9] = bytes([10, 42, 0, 7])
    dc_item[0x19] = 1
    dc_item[0x1A:0x1E] = bytes([8, 8, 8, 8])
    dc_item[0x2E:0x32] = bytes([1, 1, 1, 1])
    struct.pack_into("<I", dc_item, 0x7F, 1420)
    dcl = decode_data_call_list(bytes([1]) + bytes(dc_item))
    assert dcl["count"] == 1 and dcl["calls"][0]["active_name"] == "ACTIVE" and dcl["calls"][0]["ipv4"] == "10.42.0.7"
    assert dcl["calls"][0]["dns_v4"] == ["8.8.8.8", "1.1.1.1"] and dcl["calls"][0]["mtu"] == 1420
    rep_s1 = build_sit_resp(SIT_GET_SIM_STATUS, 0x77, 0, bytes(sim_pay), ch_id=EXYNOS_CH_ID_FMT_1)
    dec_s1 = decode_exynos_sit_frame(rep_s1)
    assert dec_s1["ch_id"] == EXYNOS_CH_ID_FMT_1 == 246 and dec_s1["msg_id"] == SIT_GET_SIM_STATUS
    tests.append("Verified Exynos 5400 SIT payload codecs (BB/SIM/Radio/Reg/Op/Sig/DataCall)")

    # 11. PKTPROC RMNET0 channel map, INFO decoder, raw IPv4/ICMP builder & SMD1 cmd 18..21 round-trip
    assert cid_to_rmnet_ch(1) == EXYNOS_CH_EX_ID_PDP_0 == 181
    assert cid_to_rmnet_ch(31) == 211 and cid_to_rmnet_ch(1, ch_ext=False) == 1 and cid_to_rmnet_ch(0) == 0
    pp_words = [
        0x00063054,
        0x20001000, 2048, 0x20100000, 2047, 0,
        0x20009000, 2048, 0x207C0000, 2047, 0,
        0x20011000, 2048, 0x20E80000, 2047, 0,
        0x20019000, 2048, 0x21540000, 2047, 0,
        0, 0, 0, 0,
        0x01000002, 16,
        0x21C01000, 1760, 0x21C90000, 1, 0,
        0x21C0EC00, 880, 0x21E48000, 2, 1,
        0,
    ]
    pp_dec = decode_pktproc_info(struct.pack("<38I", *pp_words))
    assert pp_dec["valid"] and pp_dec["dl_num_queues"] == 4 and pp_dec["dl_max_pkt"] == 1584
    assert pp_dec["end_bit_owner"] == 1 and pp_dec["cp_quota"] == 16
    assert pp_dec["ul_queues"][1]["num_desc"] == 880 and pp_dec["ul_queues"][1]["fore_ptr"] == 2
    icmp_pkt = build_raw_ipv4_icmp_ping("10.0.0.2", "1.1.1.1", seq=1)
    assert len(icmp_pkt) == 38 and rfc1071_checksum(icmp_pkt[:20]) == 0 and rfc1071_checksum(icmp_pkt[20:]) == 0
    assert icmp_pkt[28:] == b"SILO-5G-NR" and "10.0.0.2 -> 1.1.1.1" in parse_raw_ipv4_summary(icmp_pkt)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_ACK_PKTPROC_INFO, 40, struct.pack("<38I", *pp_words))))[0] == MD_ACK_PKTPROC_INFO
    ptx_pay = struct.pack("<II", 181 | (1 << 8), 1500) + icmp_pkt
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_CMD_PKTPROC_TX, 41, ptx_pay))) == (MD_CMD_PKTPROC_TX, 41, ptx_pay)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_ACK_PKTPROC_TX, 41, struct.pack("<8I", 0, 181, 1, 38, 1, 0, 1, 0))))[0] == MD_ACK_PKTPROC_TX
    prx_pay = struct.pack("<II", 0xF, 500)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_CMD_PKTPROC_RX, 42, prx_pay))) == (MD_CMD_PKTPROC_RX, 42, prx_pay)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_ACK_PKTPROC_RX, 42, struct.pack("<8I", 0, 0, 181, 38, 38, 1, 0, 0) + icmp_pkt)))[0] == MD_ACK_PKTPROC_RX
    png_pay = struct.pack("<IIII", 0x0A000002, 0x01010101, 1 | (181 << 16) | (1 << 24), 2500)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_CMD_RMNET_PING, 43, png_pay))) == (MD_CMD_RMNET_PING, 43, png_pay)
    assert extract_smd1_from_stream(bytearray(encode_smd1(MD_ACK_RMNET_PING, 43, struct.pack("<8I", 0, 1200, 64, 0x01010101, 181, 38, 1, 0))))[0] == MD_ACK_RMNET_PING
    tests.append("PKTPROC UL/DL ring info decoder, RMNET0 ch=181, raw IPv4/ICMP & SMD1 cmds 18..21")

    # Privacy-safe 0x4602 carrier config SIM info test (never leaks ICCID or full IMSI)
    assert SIT_OEM_IND_CARRIER_CONFIG_SIM_INFO in SIT_PRIVACY_REDACTED_IDS
    ci_buf = bytearray(199)
    iccid_sen = b"8901260999999999999"
    imsi_sen = b"310260123456789"
    ci_buf[4 : 4 + len(iccid_sen)] = iccid_sen
    ci_buf[25 : 25 + len(imsi_sen)] = imsi_sen
    ci_buf[57] = 3
    ci_buf[58 : 58 + 8] = b"T-Mobile"
    ci_buf[74 : 74 + 8] = b"T-Mobile"
    ci_res = decode_carrier_config_sim_info(bytes(ci_buf))
    assert ci_res["valid"] is True
    assert ci_res["mccmnc"] == "310260" and ci_res["mnc_len"] == 3
    assert ci_res["spn"] == "T-Mobile" and ci_res["pnn"] == "T-Mobile"
    assert "T-Mobile" in ci_res["carrier"]
    assert "890126" not in str(ci_res) and "123456789" not in str(ci_res)
    ci_buf[57] = 0
    ci_res0 = decode_carrier_config_sim_info(bytes(ci_buf))
    assert ci_res0["valid"] is True and ci_res0["mccmnc"] == "" and ci_res0["mnc_len"] == 0
    assert "890126" not in str(ci_res0) and "123456789" not in str(ci_res0)
    assert decode_carrier_config_sim_info(bytes(100))["valid"] is False
    tests.append("Privacy-safe 0x4602 carrier config decoder (MCCMNC/SPN/PNN only, no ICCID/IMSI)")

    # RIL init parity payloads + EL2 0x0906 skip_sig flag
    assert build_set_unsol_filter_payload(0x1E) == b"\x1e\x00\x00\x00"
    tm_fix = time.struct_time((2026, 12, 14, 9, 30, 45, 0, 348, 0))
    assert build_set_ap_system_time_payload(tm_fix) == bytes([126, 11, 14, 9, 30, 45])
    dp_pay = build_set_data_profile_payload("fast.t-mobile.com", profile_id=0, pdp_type=3, roam_pdp_type=3)
    assert len(dp_pay) == 234
    assert dp_pay[4 : 4 + 17] == b"fast.t-mobile.com"
    assert dp_pay[105] == 3 and dp_pay[106] == 3 and dp_pay[221] == 1
    assert struct.unpack_from("<I", dp_pay, 222)[0] == 0x11
    assert build_ipc_ch_flags(245, 0, True) == (245 | (1 << 24))
    assert build_ipc_ch_flags(245, 0, False) == 245
    tests.append("RIL init parity payloads (0x0928/0x0949/0x0613) & skip_sig bit 24 encoding")

    # SIT_GET_CELL_INFO_LIST (0x070C) safe public summary decoder
    ci_short = decode_cell_info_list(b"\x01\x00")
    assert ci_short["valid"] is False and ci_short["count"] == 0 and ci_short["truncated"] is True
    ci_empty = decode_cell_info_list(struct.pack("<I", 0))
    assert ci_empty["valid"] is True and ci_empty["count"] == 0 and ci_empty["entries"] == [] and ci_empty["truncated"] is False
    cell0 = struct.pack("<IIII", 5, 1, 0x00112233, 0x00445566)
    cell1 = struct.pack("<IIII", 3, 0, 0x00778899, 0x00AABBCC)
    ci_two = decode_cell_info_list(struct.pack("<I", 2) + cell0 + cell1)
    assert ci_two["valid"] is True and ci_two["count"] == 2 and ci_two["stride"] == 16 and ci_two["truncated"] is False
    assert ci_two["body_len"] == 32 and len(ci_two["entries"]) == 2
    assert ci_two["entries"][0] == {"index": 0, "offset": 4, "length": 16, "head_u32": 5, "word1_u32": 1}
    assert ci_two["entries"][1] == {"index": 1, "offset": 20, "length": 16, "head_u32": 3, "word1_u32": 0}
    ci_trunc_hdr = decode_cell_info_list(struct.pack("<I", 3) + b"\x01\x02")
    assert ci_trunc_hdr["valid"] is True and ci_trunc_hdr["count"] == 3 and ci_trunc_hdr["truncated"] is True and ci_trunc_hdr["entries"] == []
    ci_uneven = decode_cell_info_list(struct.pack("<I", 2) + bytes(13))
    assert ci_uneven["valid"] is True and ci_uneven["count"] == 2 and ci_uneven["truncated"] is True and ci_uneven["stride"] == 6
    ci_huge = decode_cell_info_list(struct.pack("<I", 999))
    assert ci_huge["valid"] is True and ci_huge["count"] == 999 and ci_huge["truncated"] is True and ci_huge["entries"] == []
    for bad_key in ("imsi", "iccid", "imei", "msisdn"):
        assert bad_key not in str(ci_two).lower()
    tests.append("SIT_GET_CELL_INFO_LIST (0x070C) safe public summary decoder (no subscriber IDs)")

    # Privacy redaction set, apn_type byte, and IPv6 ICMPv6/UDP DNS codecs
    assert 0x0401 in SIT_PRIVACY_REDACTED_IDS and 0x090A in SIT_PRIVACY_REDACTED_IDS
    sd_h2g2 = build_setup_data_call_payload("h2g2", cid=17, pdp_type=2, rat=14, apn_type=1)
    assert sd_h2g2[0] == 17 and sd_h2g2[1] == 14 and sd_h2g2[3] == 1 and sd_h2g2[206] == 2
    p6 = build_raw_ipv6_icmp_ping("2607:fb91::1", "2606:4700:4700::1111", seq=7)
    assert len(p6) == 56 and ipv6_l4_checksum(p6[8:24], p6[24:40], 58, p6[40:]) == 0
    s6 = parse_raw_ipv6_summary(p6)
    assert "ICMPv6" in s6 and "2606:4700:4700::1111" in s6 and "seq=7" in s6
    d6 = build_raw_ipv6_udp_dns("2607:fb91::1", "2606:4700:4700::1111", txid=0x5201, qname="example.com")
    assert len(d6) == 77 and d6[40:44] == struct.pack("!HH", 53511, 53)
    assert rfc1071_checksum(d6[8:24] + d6[24:40] + struct.pack("!I3xB", len(d6[40:]), 17) + d6[40:]) == 0
    synth_dns = (
        struct.pack("!HHHHHH", 0x5201, 0x8180, 1, 1, 0, 0)
        + b"\x07example\x03com\x00" + struct.pack("!HH", 1, 1)
        + b"\xc0\x0c" + struct.pack("!HHIH", 1, 1, 300, 4)
        + ipaddress.IPv4Address("93.184.216.34").packed
    )
    parsed_dns = parse_dns_response(synth_dns)
    assert parsed_dns["valid"] is True and parsed_dns["txid"] == 0x5201 and parsed_dns["rcode"] == 0
    assert parsed_dns["ancount"] == 1 and parsed_dns["answers"] == [("A", 300, "93.184.216.34")]
    d4 = build_raw_ipv4_udp_dns("25.39.4.20", "1.1.1.1", txid=0x5202, qname="example.com")
    assert rfc1071_checksum(d4[:20]) == 0
    assert rfc1071_checksum(d4[12:20] + struct.pack("!BBH", 0, 17, len(d4[20:])) + d4[20:]) == 0
    assert "UDP(53512->53)" not in parse_raw_ipv4_summary(d4)
    assert "UDP(53511->53)" in parse_raw_ipv4_summary(d4)
    d4_53512 = build_raw_ipv4_udp_dns("25.39.4.20", "1.1.1.1", txid=0x5202, qname="example.com", sport=53512)
    assert rfc1071_checksum(d4_53512[:20]) == 0
    assert rfc1071_checksum(d4_53512[12:20] + struct.pack("!BBH", 0, 17, len(d4_53512[20:])) + d4_53512[20:]) == 0
    assert "UDP(53512->53)" in parse_raw_ipv4_summary(d4_53512)
    tests.append("Privacy redaction IDs (0x0401/0x090A), apn_type, IPv4/IPv6 ICMP & UDP DNS codecs")

    # Verified ProtocolNitzData (0x0905 IND / 0x0955 RESP), NR+LTE bitmap, and dual-stack IPv6 setup_data
    nitz_pay = struct.pack("<7Bb3B6sQ", 1, 26, 12, 14, 17, 15, 30, -16, 0, 1, 0x5A, b"310260", 1234)
    nitz_ind = struct.pack("<HHHHBBH", EXYNOS_START_MASK, 0, EXYNOS_SINGLE_CFG, 20 + len(nitz_pay),
                           EXYNOS_CH_ID_FMT_1, 0, 0) + build_sit_rcm_ind(0x0905, nitz_pay)
    nitz_meta = decode_exynos_sit_frame(nitz_ind)
    assert nitz_meta["valid"] and nitz_meta["msg_id"] == 0x0905 and nitz_meta["rcm_type"] == RCM_TYPE_IND
    nd = decode_nitz_time(nitz_meta["payload"])
    assert nd["valid"] and nd["year"] == 2026 and nd["month"] == 12 and nd["day"] == 14
    assert nd["hour"] == 17 and nd["minute"] == 15 and nd["second"] == 30
    assert nd["tz_qtr"] == -16 and nd["dst_adjust"] == 0 and nd["age"] == 1234
    assert decode_nitz_time(nitz_pay[:16])["valid"] is False
    assert decode_nitz_time(struct.pack("<7Bb3B6s", 1, 26, 2, 30, 12, 0, 0, 0, 0, 0, 0, b"310260"))["valid"] is False
    assert decode_nitz_time(struct.pack("<7Bb3B6s", 1, 26, 12, 14, 12, 0, 0, 60, 0, 0, 0, b"310260"))["valid"] is False
    get_nitz = build_sit_req_24b(SIT_GET_NITZ_TIME, 9)
    assert len(get_nitz) == 24 and decode_exynos_sit_frame(get_nitz)["msg_id"] == 0x0955
    assert struct.pack("<I", 0x000403FE) == b"\xfe\x03\x04\x00"
    tests.append("SIT_IND_NITZ_TIME_RECEIVED (0x0905/0x0955) ProtocolNitzData & NR+LTE bitmap")

    for i, name in enumerate(tests, 1):
        print(f"  [PASS {i}/{len(tests)}] {name}")
    print(f"ALL {len(tests)}/{len(tests)} Silo Modem modem_ctl.py self-tests PASSED!")
    return 0


def send_wake(link: SiloUsbModemLink) -> None:
    print("Sending 'M' over USB-C -> waking s5910 + S2MPU_HSI1 + Exynos 5400 PCIe0...", flush=True)
    link.send_bytes(b"M")
    time.sleep(0.7)
    link._drain_rx()


def cmd_info(link: SiloUsbModemLink, wake: bool) -> int:
    if wake:
        send_wake(link)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_INFO, 1, b"")
    if rcmd != MD_ACK_INFO:
        print(f"ERROR: Expected MD_ACK_INFO (0x81), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print_md_info(decode_md_info_ack(rpay), rtt_ms)
    return 0


def cmd_toc(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_TOC_INFO, 2, b"")
    if rcmd != MD_ACK_TOC_INFO:
        print(f"ERROR: Expected MD_ACK_TOC_INFO (0x83), got 0x{rcmd:02x}", file=sys.stderr)
        return 1
    print(f"=== modem_a TOC Table (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(format_toc_table(decode_md_toc_ack(rpay)))
    return 0


def cmd_bar0_read(link: SiloUsbModemLink, reg_off: int, seq: int = 3) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BAR0_RD, seq, struct.pack("<I", reg_off & 0xFFFFFFFF))
    if rcmd != MD_ACK_BAR0_RD or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BAR0_RD (0x82, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    roff, rval = struct.unpack("<II", rpay)
    note = f"  ({MSI_REG_NAMES[roff]})" if roff in MSI_REG_NAMES else ""
    if roff == 0x10:
        note += f" [{decode_boot_stage(rval)['class_name']}]"
    print(f"BAR0[+0x{roff:04x}] = 0x{rval:08x}  ({rtt_ms:.2f} ms){note}")
    return 0


def cmd_dump_bar0(link: SiloUsbModemLink, count: int) -> int:
    print(f"=== Exynos 5400 BAR0 Live Dump ({count} x u32) ===")
    for i in range(count):
        rc = cmd_bar0_read(link, i * 4, seq=(0x10 + i) & 0xFF)
        if rc != 0:
            return rc
    return 0


def cmd_power_off(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_POWER_OFF, 0xFE, b"")
    if rcmd != MD_ACK_POWER_OFF or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_POWER_OFF (0x84, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    status, s2mpu_lock = struct.unpack("<II", rpay)
    print(f"MODEM POWER OFF ACK ({rtt_ms:.2f} ms): status=0x{status:08x}  s2mpuLock=0x{s2mpu_lock:08x}")
    return 0 if status == 0 else 1


def cmd_boot_stage1(link: SiloUsbModemLink, boff=None, bsize=None) -> int:
    pay = b""
    if boff is not None or bsize is not None:
        use_boff = 0x410 if boff is None else boff
        use_bsize = 0xB400 if bsize is None else bsize
        pay = struct.pack("<II", use_boff & 0xFFFFFFFF, use_bsize & 0xFFFFFFFF)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BOOT_STAGE1, 0x20, pay, timeout_s=5.0)
    if rcmd != MD_ACK_BOOT_STAGE1 or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BOOT_STAGE1 (0x85, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (w64,) = struct.unpack("<Q", rpay)
    d = decode_stage1_ack(w64)
    print(
        f"STAGE-1 BOOT HANDOFF ({rtt_ms:.2f} ms): {d['stage_name']} "
        f"(raw=0x{w64:016x} diag0=0x{d['diag0_lo16']:04x} boot_stage=0x{d['boot_stage']:08x} [{d['boot_decoded']['class_name']}])"
    )
    return 0 if d["stage_code"] in (0x5401, 0x5402, 0x5403) else 1


def cmd_boot_stage2(link: SiloUsbModemLink, boff=None, bsize=None, db_mask=False) -> int:
    pay = b""
    if boff is not None or bsize is not None or db_mask:
        use_boff = 0xB810 if boff is None else boff
        use_bsize = 0x16800 if bsize is None else bsize
        flags = 1 if db_mask else 0
        pay = struct.pack("<III", use_boff & 0xFFFFFFFF, use_bsize & 0xFFFFFFFF, flags)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_BOOT_STAGE2, 0x25, pay, timeout_s=10.0)
    if rcmd != MD_ACK_BOOT_STAGE2 or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_BOOT_STAGE2 (0x8A, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (w64,) = struct.unpack("<Q", rpay)
    d = decode_stage2_ack(w64)
    extra = ""
    if d["stage_code"] == 0x5420:
        gpa5 = (d["meta16"] >> 8) & 0xFF
        ltssm = d["meta16"] & 0xFF
        vid = d["lo32"] & 0xFFFF
        did = (d["lo32"] >> 16) & 0xFFFF
        extra = f" gpa5=0x{gpa5:02x} ltssm=0x{ltssm:02x} id={vid:04x}:{did:04x}"
    elif d["stage_code"] in (0x5421, 0x5424, 0x54EE):
        extra = f" sub_boot_stage=0x{d['meta16']:04x} boot_stage=0x{d['lo32']:08x}"
    elif d["stage_code"] == 0x5422:
        extra = f" gpa5=0x{d['meta16']:04x} (waiting CP2AP_WAKEUP==1)"
    elif d["stage_code"] == 0x5423:
        ltssm = (d["meta16"] >> 8) & 0xFF
        gpa5 = d["meta16"] & 0xFF
        extra = f" ltssm=0x{ltssm:02x} gpa5=0x{gpa5:02x}"
    elif d["stage_code"] == 0x54FA:
        extra = f" fault_seq={d['lo32']}"
    print(f"STAGE-2a PSP HANDOFF ({rtt_ms:.2f} ms): {d['stage_name']} (raw=0x{w64:016x}{extra})")
    return 0 if d["stage_code"] == 0x5420 else 1


def cmd_dump_msi(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_MSI_DUMP, 0x26, b"", timeout_s=3.0)
    if rcmd != MD_ACK_MSI_DUMP or len(rpay) != 128:
        print(f"ERROR: Expected MD_ACK_MSI_DUMP (0x8B, 128B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    words = struct.unpack("<32I", rpay)
    print(f"=== Exynos 5400 MSI SHMEM & Staging Dump (SMD1 RTT={rtt_ms:.2f} ms) ===")
    for i in range(20):
        off = i * 4
        name = MSI_REG_NAMES.get(off, f"off_0x{off:02x}")
        note = f" [{decode_boot_stage(words[i])['class_name']}]" if off == 0x10 else ""
        print(f"  SHMEM[+0x{off:02x}] {name:<14s} = 0x{words[i]:08x}{note}")
    stg = " ".join(f"0x{words[20 + k]:08x}" for k in range(8))
    print(f"  STAGED[0x84280000..+1C] = {stg}")
    gpa5, gpp16, b9200, b9204 = words[28], words[29], words[30], words[31]
    print(
        f"  GPIOs: gpa5=0x{gpa5:04x} (PS_HOLD={gpa5 & 1} CP2AP_WAKE={(gpa5 >> 1) & 1} CP_ACTIVE={(gpa5 >> 2) & 1}) "
        f"gpp16=0x{gpp16:04x} (AP2CP_WAKE={gpp16 & 1} DUMP={(gpp16 >> 1) & 1} PDA_ACT={(gpp16 >> 2) & 1} CP_WRST={(gpp16 >> 3) & 1})"
    )
    print(f"  BAR0[0x9200]=0x{b9200:08x}  BAR0[0x9204]=0x{b9204:08x}")
    return 0


def cmd_dump_ipc(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_IPC_DUMP, 0x31, b"", timeout_s=3.0)
    if rcmd != MD_ACK_IPC_DUMP or len(rpay) != 256:
        print(f"ERROR: Expected MD_ACK_IPC_DUMP (0x8D, 256B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    words = struct.unpack("<64I", rpay)
    hdr_names = {
        0x00: "magic", 0x04: "mem_access",
        0x08: "fmt_tx_h", 0x0C: "fmt_tx_t", 0x10: "fmt_rx_h", 0x14: "fmt_rx_t",
        0x18: "raw_tx_h", 0x1C: "raw_tx_t", 0x20: "raw_rx_h", 0x24: "raw_rx_t",
        0x64: "srinfo_off", 0x70: "cap_off",
    }
    cmsg_names = {
        0x800: "ap2cp_msg", 0x804: "cp2ap_msg",
        0x808: "ap2cp_united_status", 0x80C: "cp2ap_united_status",
        0x824: "ap2cp_kerneltime", 0x82C: "ap2cp_handover_blk", 0x830: "cp_fault_830",
    }
    print(f"=== Exynos 5400 SHMEM_IPC (0xEA400000) Dump (SMD1 RTT={rtt_ms:.2f} ms) ===")
    for i in range(32):
        off = i * 4
        if off in hdr_names or words[i] != 0:
            nm = hdr_names.get(off, f"hdr_0x{off:02x}")
            print(f"  IPC[+0x{off:03x}] {nm:<20s} = 0x{words[i]:08x}")
    for i in range(16):
        off = 0x800 + i * 4
        val = words[32 + i]
        if off in cmsg_names or val != 0:
            nm = cmsg_names.get(off, f"cmsg_0x{off:03x}")
            print(f"  IPC[+0x{off:03x}] {nm:<20s} = 0x{val:08x}")
    ap_cap0, cp_cap0, ap_cap1, cp_cap1 = words[48], words[49], words[50], words[51]
    print(f"  IPC[+0x0a0] caps                 = ap=[0x{ap_cap0:08x}, 0x{ap_cap1:08x}] cp=[0x{cp_cap0:08x}, 0x{cp_cap1:08x}]")
    gpa5, s2h1, fpa_lo, fpa_hi, finfo0, finfo1 = words[56:62]
    print(
        f"  GPIOs/Faults: gpa5=0x{gpa5:04x} (PS_HOLD={gpa5 & 1} CP2AP_WAKE={(gpa5 >> 1) & 1} "
        f"CP_ACTIVE={(gpa5 >> 2) & 1}) s2mpuHsi1Flt=0x{s2h1:08x}"
    )
    if s2h1 != 0:
        fpa = (fpa_hi << 32) | fpa_lo
        print(f"  S2MPU_HSI1 FAULT_PA = 0x{fpa:016x}  info0=0x{finfo0:08x} info1=0x{finfo1:08x}")
    else:
        print(
            f"  dbiMsiSt=0x{fpa_lo:08x} epMsiCtrl=0x{fpa_hi:08x} "
            f"pktUl=[0x{finfo0:08x}, 0x{finfo1:08x}] "
            f"(cp_quota={finfo1 & 0xFFFF}, ebo={(finfo0 >> 24) & 1})"
        )
    print(f"  MSI_RMEM[0xF6200000]=0x{words[62]:08x}  MSI_RMEM[+4]=0x{words[63]:08x}")
    return 0


def cmd_watch_ipc(link: SiloUsbModemLink, seconds: int) -> int:
    print(f"Watching SHMEM_IPC for {seconds}s (1.0s interval)...", flush=True)
    for sec in range(seconds):
        rcmd, _, rpay, _ = link.exchange_smd1(MD_CMD_IPC_DUMP, (0x31 + sec) & 0xFF, b"", timeout_s=3.0)
        if rcmd != MD_ACK_IPC_DUMP or len(rpay) != 256:
            print(f"ERROR: Expected MD_ACK_IPC_DUMP (0x8D, 256B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
            return 1
        words = struct.unpack("<64I", rpay)
        magic = words[0]
        fmt_rx_h = words[4]
        cp2ap_msg = words[33]
        ap_cap0, cp_cap0 = words[48], words[49]
        gpa5, s2h1 = words[56], words[57]
        cp_act = (gpa5 >> 2) & 1
        wake = (gpa5 >> 1) & 1
        if s2h1 == 0:
            dbi_st, ep_msi, ul0, ul1 = words[58], words[59], words[60], words[61]
            tail_str = f"dbiMsiSt=0x{dbi_st:08x} epMsi=0x{ep_msi:08x} cp_quota={ul1 & 0xFFFF} ebo={(ul0 >> 24) & 1}"
        else:
            fpa = (words[59] << 32) | words[58]
            tail_str = f"S2MPU_FLT=0x{s2h1:08x} PA=0x{fpa:016x}"
        print(
            f"  t={sec}s gpa5=0x{gpa5:x}(ACT={cp_act},WAKE={wake}) cp2ap=0x{cp2ap_msg:04x} "
            f"magic=0x{magic:08x} fmt_rx_h=0x{fmt_rx_h:x} cap=(0x{ap_cap0:x},0x{cp_cap0:x}) {tail_str}",
            flush=True,
        )
        if sec + 1 < seconds:
            time.sleep(1.0)
    return 0


def _ipc_xchg(link: SiloUsbModemLink, is_raw: bool, tx_pay: bytes = b"",
              ch_id: int = 0, irq_override: int = 0, timeout_ms: int = 1000, seq: int = 0x60,
              skip_sig: bool = False):
    cmd = MD_CMD_RAW_XCHG if is_raw else MD_CMD_FMT_XCHG
    exp_ack = MD_ACK_RAW_XCHG if is_raw else MD_ACK_FMT_XCHG
    ch_flags = build_ipc_ch_flags(ch_id=ch_id, irq_override=irq_override, skip_sig=(skip_sig and not is_raw))
    pay = struct.pack("<II", timeout_ms & 0xFFFFFFFF, ch_flags & 0xFFFFFFFF) + tx_pay
    usb_tmo = max(5.0, (timeout_ms / 1000.0) + 5.0)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(cmd, seq & 0xFF, pay, timeout_s=usb_tmo)
    if rcmd != exp_ack or len(rpay) < 32:
        raise RuntimeError(f"Expected 0x{exp_ack:02x} (>=32B), got 0x{rcmd:02x} ({len(rpay)}B)")
    meta = struct.unpack_from("<8I", rpay, 0)
    return meta, rpay[32:], rtt_ms


def _print_sim_status(sim: dict) -> None:
    if not sim.get("valid"):
        print("  SIM: invalid/empty payload")
        return
    print(
        f"  SIM card={sim['card_state_name']}({sim['raw_card_state']}) "
        f"upin={sim['universal_pin_name']} num_apps={sim['num_apps']}"
    )
    for app in sim["apps"]:
        print(
            f"    app[{app['index']}]: type={app['app_type_name']} state={app['app_state_name']} "
            f"perso={app['perso_substate']} pin1={app['pin1_state_name']} "
            f"(rem: pin1={app['pin1_remain']} puk1={app['puk1_remain']})"
        )


def _print_data_call_item(item: dict, prefix: str = "  ") -> None:
    if not item.get("valid"):
        print(f"{prefix}data_call: short/invalid ({item.get('len', 0)}B)")
        return
    d4 = ",".join(item["dns_v4"]) if item["dns_v4"] else "-"
    d6 = ",".join(item["dns_v6"]) if item["dns_v6"] else "-"
    print(
        f"{prefix}cid={item['cid']} {item['active_name']} status={item['status']} "
        f"type={item['pdp_type_name']} mtu={item['mtu']} ipv4={item['ipv4'] or '-'} "
        f"ipv6={item['ipv6'] or '-'} dns4={d4} dns6={d6}"
    )


def _print_sit_decoded(d: dict) -> None:
    mid = d.get("msg_id", 0)
    rtype = d.get("rcm_type")
    p = d.get("payload", b"")
    if not p:
        return
    if rtype == RCM_TYPE_RESP and mid == SIT_GET_BASEBAND_VERSION:
        bb = decode_baseband_version(p)
        if bb.get("valid"):
            print(f"  bb_ver sw={bb['sw_ver']!r} hw={bb['hw_ver']!r} cal={bb['rf_cal_date']!r} chip={bb['cp_chipset']!r}")
    elif mid == SIT_GET_SIM_STATUS and rtype == RCM_TYPE_RESP:
        _print_sim_status(decode_sim_status(p))
    elif (rtype == RCM_TYPE_RESP and mid == SIT_GET_RADIO_POWER) or (rtype == RCM_TYPE_IND and mid == SIT_IND_RADIO_STATE_CHANGED):
        rs = decode_radio_state(p, is_ind=(rtype == RCM_TYPE_IND))
        if rs.get("valid"):
            print(f"  radio_state={rs['state_name']} (raw={rs['raw']}, ril={rs['state']})")
    elif rtype == RCM_TYPE_RESP and mid in (SIT_GET_CS_REG_STATE, SIT_GET_PS_REG_STATE):
        dr = decode_data_reg_state(p)
        if dr.get("valid"):
            print(
                f"  reg={dr['reg_state_name']}({dr['raw_reg_state']}) rat={dr['rat_name']}({dr['sit_rat']}) "
                f"rej={dr['reject_cause']} cid=0x{dr['cell_id']:x} tac=0x{dr['tac']:x} ch={dr['channel_num']} "
                f"endc={int(dr['endc_available'])} nr_avail={int(dr['nr_available'])} nr_cid=0x{dr['nr_cid']:x} "
                f"emc={dr['emc_service']} emf={dr['emf']} attach={dr['attach_type']}"
            )
    elif rtype == RCM_TYPE_RESP and mid == SIT_GET_OPERATOR:
        op = decode_operator(p)
        if op.get("valid"):
            print(f"  operator plmn={op['plmn']!r} short={op['short_name']!r} long={op['long_name']!r}")
    elif (rtype == RCM_TYPE_RESP and mid == SIT_GET_SIGNAL_STRENGTH) or (rtype == RCM_TYPE_IND and mid == SIT_IND_SIGNAL_STRENGTH):
        sg = decode_signal_strength(p)
        if sg.get("valid"):
            parts = [f"mask=0x{sg['rat_mask']:04x}"]
            if "lte" in sg:
                l = sg["lte"]
                parts.append(f"LTE(sig={l['signal_strength']} rsrp={l['rsrp']} rsrq={l['rsrq']} rssnr={l['rssnr']})")
            if "nr" in sg:
                n = sg["nr"]
                parts.append(f"NR(ssRsrp={n['ss_rsrp']} ssRsrq={n['ss_rsrq']} ssSinr={n['ss_sinr']} ta={n['ta']})")
            if "wcdma" in sg:
                w = sg["wcdma"]
                parts.append(f"WCDMA(sig={w['signal_strength']} ecno={w['ecno']})")
            print("  signal " + " ".join(parts))
    elif rtype == RCM_TYPE_RESP and mid == SIT_SETUP_DATA_CALL:
        _print_data_call_item(decode_data_call_item(p), prefix="  setup_data ")
    elif (rtype == RCM_TYPE_RESP and mid == SIT_GET_DATA_CALL_LIST) or (rtype == RCM_TYPE_IND and mid == SIT_IND_DATA_CALL_LIST_CHANGED):
        dcl = decode_data_call_list(p)
        print(f"  data_calls count={dcl['count']} stride={dcl.get('stride', 0)} truncated_items={dcl.get('truncated_items', 0)}")
        for item in dcl["calls"]:
            _print_data_call_item(item, prefix="    ")
    elif rtype == RCM_TYPE_RESP and mid == SIT_GET_AVAILABLE_NETWORKS:
        an = decode_available_networks(p)
        print(f"  avail_networks count={an['count']} parsed={len(an['networks'])}")
        for n in an["networks"]:
            print(f"    plmn={n['plmn']} rat={n['rat_name']}({n['sit_rat']}) status={n['status_name']}({n['status']})")
    elif (rtype == RCM_TYPE_RESP and mid == SIT_GET_CELL_INFO_LIST) or (rtype == RCM_TYPE_IND and mid == SIT_IND_CELL_INFO_LIST):
        ci_list = decode_cell_info_list(p)
        print(
            f"  cell_info count={ci_list['count']} body_len={ci_list['body_len']} "
            f"stride={ci_list['stride']} truncated={int(ci_list['truncated'])}"
        )
        for ent in ci_list["entries"]:
            print(
                f"    [{ent['index']}] off={ent['offset']} len={ent['length']} "
                f"head=0x{ent['head_u32']:08x} word1=0x{ent['word1_u32']:08x}"
            )
    elif rtype == RCM_TYPE_RESP and mid == SIT_GET_STACK_STATUS:
        print(f"  stack_enabled={int(p[0] != 0)} (raw=0x{p[0]:02x})")
    elif rtype == RCM_TYPE_IND and mid == SIT_OEM_IND_CARRIER_CONFIG_SIM_INFO:
        ci = decode_carrier_config_sim_info(p)
        if ci.get("valid"):
            print(
                f"  sim_carrier mccmnc={ci['mccmnc']!r} carrier={ci['carrier']!r} "
                f"spn={ci['spn']!r} pnn={ci['pnn']!r}"
            )
        else:
            print(f"  sim_carrier invalid/short len={len(p)}")


def _print_rx_ipc_frame(label: str, meta, rx_frame: bytes, rtt_ms: float) -> None:
    status, rx_flen, copy_len, tx_h, tx_t, rx_h, rx_t, cp2ap_msg = meta
    st_map = {0: "OK", 1: "RX_EMPTY_TMO", 2: "BAD_ARG", 3: "BAD_FRAME", 4: "TX_FULL_TMO"}
    st_name = st_map.get(status, f"ERR_{status}")
    print(
        f"{label}: status={status} [{st_name}] rx_flen={rx_flen} copy={copy_len} "
        f"tx=(0x{tx_h:x},0x{tx_t:x}) rx=(0x{rx_h:x},0x{rx_t:x}) cp2ap=0x{cp2ap_msg:08x} ({rtt_ms:.2f} ms)"
    )
    if copy_len > 0:
        d = decode_exynos_sit_frame(rx_frame)
        if d.get("valid") and "msg_id" in d:
            mid = d["msg_id"]
            p = d["payload"]
            rtype = d["rcm_type"]
            rname = {RCM_TYPE_REQ: "REQ", RCM_TYPE_RESP: "RESP", RCM_TYPE_IND: "IND"}.get(rtype, str(rtype))
            if mid in SIT_PRIVACY_REDACTED_IDS:
                head4 = "<REDACTED>"
            elif not p:
                head4 = "(empty)"
            else:
                head4 = "0x" + p[:4].hex()
            err_s = f" err={d['err_code']}(ril={d['ril_err']})" if rtype == RCM_TYPE_RESP else ""
            trunc_s = f" WARNING:TRUNCATED(copy={copy_len}<rx_flen={rx_flen})" if (copy_len < rx_flen or d.get("truncated")) else ""
            print(
                f"  SIT ch={d['ch_id']} fseq=0x{d['fseq']:04x} type={rname} id=0x{mid:04x} ({d['msg_name']}) "
                f"rcm_len={d['rcm_len']} tok=0x{d['token']:08x}{err_s} plen={d['pay_len']} head4={head4}{trunc_s}"
            )
            _print_sit_decoded(d)
        elif d.get("valid"):
            p = d["payload"]
            head4 = "0x" + p[:4].hex() if p else "(empty)"
            print(
                f"  NON_FMT ch={d['ch_id']} fseq=0x{d['fseq']:04x} flen={d['flen']} "
                f"plen={len(p)} head4={head4}"
            )
        else:
            print(f"  RAW_FRAME len={len(rx_frame)} sync=0x{rx_frame[:2].hex() if len(rx_frame) >= 2 else ''}")


def cmd_fmt_drain(link: SiloUsbModemLink, timeout_ms: int = 300, max_frames: int = 256) -> int:
    print(f"Draining FMT_RXQ (tmo={timeout_ms}ms, max={max_frames})...")
    sig_seen = 0
    for idx in range(max_frames):
        meta, rx_frame, rtt_ms = _ipc_xchg(link, False, b"", timeout_ms=timeout_ms, seq=(0x60 + idx) & 0xFF)
        if meta[0] != 0:
            _print_rx_ipc_frame(f"FMT_DRAIN[{idx}]", meta, rx_frame, rtt_ms)
            break
        d = decode_exynos_sit_frame(rx_frame)
        is_sig = d.get("valid") and d.get("rcm_type") == RCM_TYPE_IND and d.get("msg_id") == SIT_IND_SIGNAL_STRENGTH
        if is_sig:
            sig_seen += 1
            if sig_seen <= 2:
                _print_rx_ipc_frame(f"FMT_DRAIN[{idx}]", meta, rx_frame, rtt_ms)
        else:
            _print_rx_ipc_frame(f"FMT_DRAIN[{idx}]", meta, rx_frame, rtt_ms)
    if sig_seen > 2:
        print(f"  (suppressed {sig_seen - 2} additional SIT_IND_SIGNAL_STRENGTH frames)")
    return 0


def cmd_raw_drain(link: SiloUsbModemLink, timeout_ms: int = 300, max_frames: int = 16) -> int:
    print(f"Draining RAW_RXQ (tmo={timeout_ms}ms, max={max_frames})...")
    for idx in range(max_frames):
        meta, rx_frame, rtt_ms = _ipc_xchg(link, True, b"", timeout_ms=timeout_ms, seq=0x70 + idx)
        _print_rx_ipc_frame(f"RAW_DRAIN[{idx}]", meta, rx_frame, rtt_ms)
        if meta[0] != 0:
            break
    return 0


def sit_exchange(
    link: SiloUsbModemLink,
    msg_id: int,
    payload: bytes = b"",
    token: int = 0x0101,
    timeout_ms: int = 3000,
    ch_id: int = EXYNOS_CH_ID_FMT_0,
    irq_override: int = 0,
    max_ind_drain: int = 2048,
    label: str = "",
):
    """Send 12B SIT RCM REQ, drain interleaved INDs, and return matching (meta, rx_frame, dec, rtt_ms)."""
    rcm = build_sit_rcm_req(msg_id, token, payload)
    mname = label or SIT_MSG_NAMES.get(msg_id, f"0x{msg_id:04x}")
    deadline = time.monotonic() + max(timeout_ms, 500) / 1000.0
    sig_suppressed = 0
    for step in range(max_ind_drain + 1):
        rem_ms = max(250, int((deadline - time.monotonic()) * 1000))
        tx_now = rcm if step == 0 else b""
        seq = (0x80 + (token & 0xF) + step) & 0xFF
        meta, rx_frame, rtt_ms = _ipc_xchg(
            link, False, tx_now, ch_id=ch_id, irq_override=irq_override, timeout_ms=rem_ms, seq=seq,
            skip_sig=True,
        )
        if meta[0] != 0:
            if sig_suppressed > 1:
                print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")
            _print_rx_ipc_frame(f"{mname}({step})", meta, rx_frame, rtt_ms)
            return meta, rx_frame, None, rtt_ms
        d = decode_exynos_sit_frame(rx_frame)
        if (
            d.get("valid")
            and d.get("ch_id") == ch_id
            and d.get("rcm_type") == RCM_TYPE_RESP
            and d.get("msg_id") == msg_id
            and d.get("token") == (token & 0xFFFFFFFF)
        ):
            if sig_suppressed > 1:
                print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")
            _print_rx_ipc_frame(mname, meta, rx_frame, rtt_ms)
            return meta, rx_frame, d, rtt_ms
        is_sig = d.get("valid") and d.get("rcm_type") == RCM_TYPE_IND and d.get("msg_id") == SIT_IND_SIGNAL_STRENGTH
        if is_sig:
            sig_suppressed += 1
            if sig_suppressed == 1:
                _print_rx_ipc_frame(f"{mname}_IND[{step}]", meta, rx_frame, rtt_ms)
        else:
            _print_rx_ipc_frame(f"{mname}_IND[{step}]", meta, rx_frame, rtt_ms)
        if time.monotonic() >= deadline:
            break
    if sig_suppressed > 1:
        print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")
    print(f"ERROR: Timed out waiting for RESP id=0x{msg_id:04x} ch={ch_id} tok=0x{token:08x}", file=sys.stderr)
    return (1, 0, 0, 0, 0, 0, 0, 0), b"", None, 0.0


def _sit_rc(meta, dec) -> int:
    if meta[0] != 0 or dec is None:
        return 1
    return 0 if dec.get("err_code", 1) == 0 else 1


def cmd_sit_req(link: SiloUsbModemLink, msg_id: int, pay_hex: str = "",
                timeout_ms: int = 3000, ch_id: int = EXYNOS_CH_ID_FMT_0,
                irq_override: int = 0, token: int = 0x0101) -> int:
    pay = bytes.fromhex(pay_hex) if pay_hex else b""
    meta, _, dec, _ = sit_exchange(
        link, msg_id, pay, token=token, timeout_ms=timeout_ms,
        ch_id=ch_id, irq_override=irq_override,
        label=f"SIT_REQ(0x{msg_id:04x}, irq=0x{irq_override or 0x82:04x})",
    )
    return 0 if (meta[0] == 0 and dec is not None) else 1


def cmd_sit_probe(
    link: SiloUsbModemLink, timeout_ms: int = 2500, ch_id: int = EXYNOS_CH_ID_FMT_0, irq_override: int = 0
) -> int:
    cmd_fmt_drain(link, timeout_ms=250, max_frames=16)
    rc = 0
    probes = (
        (SIT_GET_BASEBAND_VERSION, b"\xff", "SIT_GET_BASEBAND_VERSION", timeout_ms),
        (SIT_GET_SIM_STATUS, b"", "SIT_GET_SIM_STATUS", max(timeout_ms, 6000)),
        (SIT_GET_RADIO_POWER, b"", "SIT_GET_RADIO_POWER", timeout_ms),
        (SIT_GET_PS_REG_STATE, b"", "SIT_GET_PS_REG_STATE", timeout_ms),
        (SIT_GET_SIGNAL_STRENGTH, b"", "SIT_GET_SIGNAL_STRENGTH", timeout_ms),
        (SIT_GET_OPERATOR, b"", "SIT_GET_OPERATOR", timeout_ms),
        (SIT_GET_DATA_CALL_LIST, b"", "SIT_GET_DATA_CALL_LIST", timeout_ms),
    )
    for idx, (mid, pay, nm, tmo) in enumerate(probes):
        print(f"--- Probing {nm} (0x{mid:04x}, ch={ch_id}) ---")
        meta, _, dec, _ = sit_exchange(
            link, mid, pay, token=0x0101 + idx, timeout_ms=tmo, ch_id=ch_id, irq_override=irq_override
        )
        if meta[0] != 0 or dec is None:
            rc = 1
    return rc


def cmd_baseband_version(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_BASEBAND_VERSION, b"\xff", token=0x0201, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_radio_state(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_RADIO_POWER, b"", token=0x0202, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_radio_power(
    link: SiloUsbModemLink, on: bool, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 25000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_RADIO_POWER, build_radio_power_payload(on),
        token=0x0203, timeout_ms=timeout_ms, ch_id=ch_id, label=f"SIT_SET_RADIO_POWER({int(on)}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_data_reg(
    link: SiloUsbModemLink, cs: bool = False, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    mid = SIT_GET_CS_REG_STATE if cs else SIT_GET_PS_REG_STATE
    meta, _, dec, _ = sit_exchange(
        link, mid, b"", token=0x0204 if cs else 0x0205, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_operator(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_OPERATOR, b"", token=0x0206, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_signal(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_SIGNAL_STRENGTH, b"", token=0x0207, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_data_list(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_DATA_CALL_LIST, b"", token=0x0208, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_set_pref_data(
    link: SiloUsbModemLink, modem_id: int, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 2500
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_PREFERRED_DATA_MODEM, struct.pack("<B", modem_id & 0xFF),
        token=0x0209, timeout_ms=timeout_ms, ch_id=ch_id,
    )
    return _sit_rc(meta, dec)


def cmd_setup_data(
    link: SiloUsbModemLink, apn: str, cid: int = 1, pdp_type_name: str = "IP",
    rat: int = 21, apn_type: int = 0, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 15000,
) -> int:
    pdp_t = SIT_PDP_TYPE_MAP.get(pdp_type_name.upper(), 1)
    pay = build_setup_data_call_payload(apn, cid=cid, pdp_type=pdp_t, rat=rat, apn_type=apn_type)
    meta, _, dec, _ = sit_exchange(
        link, SIT_SETUP_DATA_CALL, pay, token=0x020A, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SETUP_DATA_CALL({apn}, cid={cid}, {pdp_type_name}, rat={rat}, apn_type={apn_type}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_deact_data(
    link: SiloUsbModemLink, cid: int, reason: int = 0, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 10000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_DEACT_DATA_CALL, build_deact_data_call_payload(cid, reason),
        token=0x020B, timeout_ms=timeout_ms, ch_id=ch_id, label=f"SIT_DEACT_DATA_CALL(cid={cid}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_uicc(
    link: SiloUsbModemLink, enable: bool, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_UICC_SUBSCRIPTION, build_set_uicc_payload(enable),
        token=0x020D, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_UICC_SUBSCRIPTION({int(enable)}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_sim_power(
    link: SiloUsbModemLink, state: int, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 8000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_SIM_CARD_POWER, bytes([state & 0xFF]),
        token=0x0217, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_SIM_CARD_POWER({state}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def _sit_exchange_capture_sim_info(
    link: SiloUsbModemLink,
    msg_id: int,
    payload: bytes,
    token: int,
    ch_id: int,
    timeout_ms: int,
    label: str,
    found_map: dict,
):
    rcm = build_sit_rcm_req(msg_id, token, payload)
    deadline = time.monotonic() + max(timeout_ms, 500) / 1000.0
    sig_suppressed = 0
    for step in range(2049):
        rem_ms = max(250, int((deadline - time.monotonic()) * 1000))
        tx_now = rcm if step == 0 else b""
        seq = (0x80 + (token & 0xF) + step) & 0xFF
        meta, rx_frame, rtt_ms = _ipc_xchg(
            link, False, tx_now, ch_id=ch_id, timeout_ms=rem_ms, seq=seq, skip_sig=True
        )
        if meta[0] != 0:
            if sig_suppressed > 1:
                print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")
            _print_rx_ipc_frame(f"{label}({step})", meta, rx_frame, rtt_ms)
            return meta, None
        d = decode_exynos_sit_frame(rx_frame)
        if (
            d.get("valid")
            and d.get("rcm_type") == RCM_TYPE_IND
            and d.get("msg_id") == SIT_OEM_IND_CARRIER_CONFIG_SIM_INFO
        ):
            ci = decode_carrier_config_sim_info(d.get("payload", b""))
            if ci.get("valid"):
                found_map[d.get("ch_id")] = ci
        if (
            d.get("valid")
            and d.get("ch_id") == ch_id
            and d.get("rcm_type") == RCM_TYPE_RESP
            and d.get("msg_id") == msg_id
            and d.get("token") == (token & 0xFFFFFFFF)
        ):
            if sig_suppressed > 1:
                print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")
            _print_rx_ipc_frame(label, meta, rx_frame, rtt_ms)
            return meta, d
        is_sig = d.get("valid") and d.get("rcm_type") == RCM_TYPE_IND and d.get("msg_id") == SIT_IND_SIGNAL_STRENGTH
        if is_sig:
            sig_suppressed += 1
            if sig_suppressed == 1:
                _print_rx_ipc_frame(f"{label}_IND[{step}]", meta, rx_frame, rtt_ms)
        else:
            _print_rx_ipc_frame(f"{label}_IND[{step}]", meta, rx_frame, rtt_ms)
        if time.monotonic() >= deadline:
            break
    if sig_suppressed > 1:
        print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")
    print(f"ERROR: Timed out waiting for RESP id=0x{msg_id:04x} ch={ch_id} tok=0x{token:08x}", file=sys.stderr)
    return (1, 0, 0, 0, 0, 0, 0, 0), None


def _drain_for_sim_info(
    link: SiloUsbModemLink, ch_id: int, timeout_ms: int, max_frames: int, found_map: dict, label: str
) -> None:
    deadline = time.monotonic() + max(timeout_ms, 200) / 1000.0
    sig_suppressed = 0
    for idx in range(max_frames):
        rem_ms = max(150, min(400, int((deadline - time.monotonic()) * 1000)))
        meta, rx_frame, rtt_ms = _ipc_xchg(link, False, b"", timeout_ms=rem_ms, seq=(0x60 + idx) & 0xFF, skip_sig=True)
        if meta[0] != 0:
            if time.monotonic() >= deadline or ch_id in found_map:
                break
            continue
        d = decode_exynos_sit_frame(rx_frame)
        is_sig = d.get("valid") and d.get("rcm_type") == RCM_TYPE_IND and d.get("msg_id") == SIT_IND_SIGNAL_STRENGTH
        if (
            d.get("valid")
            and d.get("rcm_type") == RCM_TYPE_IND
            and d.get("msg_id") == SIT_OEM_IND_CARRIER_CONFIG_SIM_INFO
        ):
            _print_rx_ipc_frame(f"{label}[{idx}]", meta, rx_frame, rtt_ms)
            ci = decode_carrier_config_sim_info(d.get("payload", b""))
            if ci.get("valid"):
                found_map[d.get("ch_id")] = ci
            if d.get("ch_id") == ch_id:
                break
        elif is_sig:
            sig_suppressed += 1
            if sig_suppressed == 1:
                _print_rx_ipc_frame(f"{label}[{idx}]", meta, rx_frame, rtt_ms)
        else:
            _print_rx_ipc_frame(f"{label}[{idx}]", meta, rx_frame, rtt_ms)
        if time.monotonic() >= deadline:
            break
    if sig_suppressed > 1:
        print(f"  (suppressed {sig_suppressed - 1} additional SIT_IND_SIGNAL_STRENGTH frames)")


def cmd_sim_carrier(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 12000
) -> int:
    slot = 1 if ch_id == EXYNOS_CH_ID_FMT_1 else 0
    found_map = {}
    print(f"Checking queued FMT frames for slot={slot} ch={ch_id} SIM carrier info (0x4602)...")
    _drain_for_sim_info(link, ch_id, timeout_ms=400, max_frames=64, found_map=found_map, label="SIM_CARRIER_PRE")

    if ch_id not in found_map:
        print(f"Bouncing SIM card power on slot={slot} ch={ch_id} to trigger 0x4602...")
        m0, d0 = _sit_exchange_capture_sim_info(
            link, SIT_SET_SIM_CARD_POWER, bytes([0]), token=0x0220, ch_id=ch_id,
            timeout_ms=8000, label=f"SIT_SET_SIM_CARD_POWER(0, ch={ch_id})", found_map=found_map,
        )
        used_uicc_fallback = False
        if m0[0] == 0 and d0 is not None and d0.get("err_code", 1) == 0:
            _sit_exchange_capture_sim_info(
                link, SIT_SET_SIM_CARD_POWER, bytes([1]), token=0x0221, ch_id=ch_id,
                timeout_ms=8000, label=f"SIT_SET_SIM_CARD_POWER(1, ch={ch_id})", found_map=found_map,
            )
        else:
            used_uicc_fallback = True
            print(f"SIT_SET_SIM_CARD_POWER(0) failed or errored; falling back to SIT_SET_UICC_SUBSCRIPTION(0->1)...")
            _sit_exchange_capture_sim_info(
                link, SIT_SET_UICC_SUBSCRIPTION, build_set_uicc_payload(False), token=0x0222, ch_id=ch_id,
                timeout_ms=8000, label=f"SIT_SET_UICC_SUBSCRIPTION(0, ch={ch_id})", found_map=found_map,
            )
            _sit_exchange_capture_sim_info(
                link, SIT_SET_UICC_SUBSCRIPTION, build_set_uicc_payload(True), token=0x0223, ch_id=ch_id,
                timeout_ms=8000, label=f"SIT_SET_UICC_SUBSCRIPTION(1, ch={ch_id})", found_map=found_map,
            )

        if ch_id not in found_map:
            _drain_for_sim_info(
                link, ch_id, timeout_ms=timeout_ms, max_frames=256, found_map=found_map, label="SIM_CARRIER_WAIT"
            )
        if ch_id not in found_map and not used_uicc_fallback:
            print(f"No 0x4602 seen after SIM power bounce; trying SIT_SET_UICC_SUBSCRIPTION(0->1)...")
            _sit_exchange_capture_sim_info(
                link, SIT_SET_UICC_SUBSCRIPTION, build_set_uicc_payload(False), token=0x0224, ch_id=ch_id,
                timeout_ms=8000, label=f"SIT_SET_UICC_SUBSCRIPTION(0, ch={ch_id})", found_map=found_map,
            )
            _sit_exchange_capture_sim_info(
                link, SIT_SET_UICC_SUBSCRIPTION, build_set_uicc_payload(True), token=0x0225, ch_id=ch_id,
                timeout_ms=8000, label=f"SIT_SET_UICC_SUBSCRIPTION(1, ch={ch_id})", found_map=found_map,
            )
            if ch_id not in found_map:
                _drain_for_sim_info(
                    link, ch_id, timeout_ms=timeout_ms, max_frames=256, found_map=found_map, label="SIM_CARRIER_UICC"
                )

    if ch_id in found_map:
        ci = found_map[ch_id]
        print(
            f"SIM_CARRIER_SUMMARY slot={slot} ch={ch_id} mccmnc={ci['mccmnc']!r} "
            f"carrier={ci['carrier']!r} spn={ci['spn']!r} pnn={ci['pnn']!r}"
        )
        return 0
    if found_map:
        for other_ch, ci in sorted(found_map.items()):
            oslot = 1 if other_ch == EXYNOS_CH_ID_FMT_1 else 0
            print(
                f"SIM_CARRIER_OTHER slot={oslot} ch={other_ch} mccmnc={ci['mccmnc']!r} "
                f"carrier={ci['carrier']!r} spn={ci['spn']!r} pnn={ci['pnn']!r}"
            )
    print(f"SIM_CARRIER_SUMMARY slot={slot} ch={ch_id} NOT_RECEIVED")
    return 1


def cmd_set_mobile_data(
    link: SiloUsbModemLink, mobile_on: bool, roaming_on: bool = False,
    ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000,
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_MOBILE_DATA_STATE, build_set_mobile_data_state_payload(mobile_on, roaming_on),
        token=0x020E, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_MOBILE_DATA_STATE(data={int(mobile_on)}, roam={int(roaming_on)}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_ntw_auto(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 10000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_NTW_MODE_AUTO, b"",
        token=0x020F, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_NTW_MODE_AUTO(ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_ia_apn(
    link: SiloUsbModemLink, apn: str, cid: int = 1, pdp_type_name: str = "IPV4V6",
    ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000,
) -> int:
    pdp_t = SIT_PDP_TYPE_MAP.get(pdp_type_name.upper(), 3)
    pay = build_initial_attach_apn_payload(apn, cid=cid, pdp_type=pdp_t)
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_INITIAL_ATTACH_APN, pay,
        token=0x0210, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_INITIAL_ATTACH_APN({apn!r}, cid={cid}, {pdp_type_name}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_modems_config(
    link: SiloUsbModemLink, num_modems: int, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_MODEMS_CONFIG, build_set_modems_config_payload(num_modems),
        token=0x0211, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_MODEMS_CONFIG({num_modems}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_stack_status(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_STACK_STATUS, b"",
        token=0x0212, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_GET_STACK_STATUS(ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_stack(
    link: SiloUsbModemLink, enable: bool, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_STACK_STATUS, build_set_stack_status_payload(enable),
        token=0x0213, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_STACK_STATUS({int(enable)}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_ps(
    link: SiloUsbModemLink, allow: bool, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_PS_SERVICE, build_set_ps_service_payload(allow),
        token=0x0214, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_PS_SERVICE({int(allow)}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_avail_networks(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 60000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_AVAILABLE_NETWORKS, struct.pack("<I", 0),
        token=0x0215, timeout_ms=timeout_ms, ch_id=ch_id, max_ind_drain=2048,
        label=f"SIT_GET_AVAILABLE_NETWORKS(ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_ntw_manual(
    link: SiloUsbModemLink, plmn: str, proto_rat: int = 0,
    ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 30000,
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_NTW_MODE_MANUAL, build_set_ntw_manual_payload(plmn, proto_rat),
        token=0x0216, timeout_ms=timeout_ms, ch_id=ch_id, max_ind_drain=2048,
        label=f"SIT_SET_NTW_MODE_MANUAL({plmn}, rat={proto_rat}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_screen_state(
    link: SiloUsbModemLink, on: bool, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 10000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_SCREEN_STATE, build_set_screen_state_payload(on),
        token=0x0217, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_SCREEN_STATE({int(on)}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_unsol_filter(
    link: SiloUsbModemLink, mask: int, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_UNSOL_RESPONSE_FILTER, build_set_unsol_filter_payload(mask),
        token=0x0230, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_UNSOL_RESPONSE_FILTER(0x{mask:x}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_ap_time(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_AP_SYSTEM_TIME, build_set_ap_system_time_payload(),
        token=0x0231, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_AP_SYSTEM_TIME(ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_data_profile(
    link: SiloUsbModemLink, apn: str, pdp_type_name: str = "IPV4V6",
    ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000,
) -> int:
    pdp_t = SIT_PDP_TYPE_MAP.get(pdp_type_name.upper(), 3)
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_DATA_PROFILE,
        build_set_data_profile_payload(apn, profile_id=0, pdp_type=pdp_t, roam_pdp_type=pdp_t),
        token=0x0232, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_SET_DATA_PROFILE({apn!r}, {pdp_type_name}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_allowed_ntw(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_ALLOWED_NETWORK_TYPE_BITMAP, b"",
        token=0x0233, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_GET_ALLOWED_NETWORK_TYPE_BITMAP(ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_set_allowed_ntw(
    link: SiloUsbModemLink, bitmap: int, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 6000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_SET_ALLOWED_NETWORK_TYPE_BITMAP, struct.pack("<I", bitmap & 0xFFFFFFFF),
        token=0x0235, timeout_ms=timeout_ms, ch_id=ch_id, max_ind_drain=2048,
        label=f"SIT_SET_ALLOWED_NETWORK_TYPE_BITMAP(0x{bitmap & 0xFFFFFFFF:08x}, ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_cell_info(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_CELL_INFO_LIST, b"",
        token=0x0234, timeout_ms=timeout_ms, ch_id=ch_id,
        label=f"SIT_GET_CELL_INFO_LIST(ch={ch_id})",
    )
    return _sit_rc(meta, dec)


def cmd_ril_init(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 5000
) -> int:
    rc = 0
    rc |= cmd_unsol_filter(link, 0x1E, ch_id=ch_id, timeout_ms=timeout_ms)
    rc |= cmd_set_ap_time(link, ch_id=ch_id, timeout_ms=timeout_ms)
    rc |= cmd_screen_state(link, True, ch_id=ch_id, timeout_ms=max(timeout_ms, 8000))
    return rc


def cmd_udl_stage(
    link: SiloUsbModemLink,
    stage_id: int,
    flags: int,
    src_kind: int = 0,
    timeout_ms: int = 3000,
) -> int:
    usb_tmo = max(120.0, (timeout_ms / 1000.0) + 180.0)
    pay = struct.pack("<IIII", stage_id & 0xFFFFFFFF, flags & 0xFFFFFFFF, src_kind & 0xFFFFFFFF, timeout_ms & 0xFFFFFFFF)
    sname = UDL_STAGE_NAMES.get(stage_id, f"STAGE_{stage_id}")
    print(f"Sending STD_UDL stage={stage_id} ({sname}) flags=0x{flags:02x} src={src_kind} tmo={timeout_ms}ms...", flush=True)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_UDL_STAGE, (0x40 + stage_id) & 0xFF, pay, timeout_s=usb_tmo)
    if rcmd != MD_ACK_UDL_STAGE or len(rpay) != 48:
        print(f"ERROR: Expected MD_ACK_UDL_STAGE (0x8E, 48B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (status, st_id, chunks, nbytes, last_req, last_exp, last_rx, elapsed_ms,
     tx_h, tx_t, rx_h, rx_t) = struct.unpack("<12I", rpay)
    st_name = UDL_STATUS_NAMES.get(status, f"ERR_{status}")
    mbps = (nbytes / (1024.0 * 1024.0)) / (max(elapsed_ms, 1) / 1000.0) if nbytes > 0 else 0.0
    print(
        f"STD_UDL Stage {st_id} ({sname}): status={status} [{st_name}] "
        f"chunks={chunks} bytes={nbytes} (0x{nbytes:x}) elapsed={elapsed_ms} ms "
        f"({mbps:.2f} MiB/s, USB RTT={rtt_ms:.2f} ms)"
    )
    print(
        f"  last_req=0x{last_req:04x} exp=0x{last_exp:04x} rx=0x{last_rx:08x} "
        f"RAW_TXQ(h=0x{tx_h:x},t=0x{tx_t:x}) RAW_RXQ(h=0x{rx_h:x},t=0x{rx_t:x})"
    )
    return 0 if status == 0 else 1


def cmd_boot_udl(link: SiloUsbModemLink, timeout_ms: int = 3000, stages=None) -> int:
    stage_list = stages if stages is not None else UDL_FULL_SEQUENCE
    for st_id in stage_list:
        fl = UDL_STAGE_DEFAULT_FLAGS.get(st_id, UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE)
        sk = UDL_STAGE_DEFAULT_SRC.get(st_id, 0)
        tmo = max(timeout_ms, 10000) if st_id == 3 else timeout_ms
        rc = cmd_udl_stage(link, st_id, fl, src_kind=sk, timeout_ms=tmo)
        if rc != 0:
            return rc
    return 0


def cmd_online(link: SiloUsbModemLink, timeout_ms: int = 15000) -> int:
    usb_tmo = max(30.0, (timeout_ms / 1000.0) + 15.0)
    pay = struct.pack("<I", timeout_ms & 0xFFFFFFFF)
    print(f"Running legacy SHMEM_IPC online handshake (tmo={timeout_ms}ms)...", flush=True)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_ONLINE, 0x50, pay, timeout_s=usb_tmo)
    if rcmd != MD_ACK_ONLINE or len(rpay) != 48:
        print(f"ERROR: Expected MD_ACK_ONLINE (0x8F, 48B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    (status, phase_mask, cp2ap_msg, cp2ap_st, gpa5, magic, mem_acc,
     cp_cap0, cp_cap1, fmt_rx_h, raw_rx_h, elapsed_ms) = struct.unpack("<12I", rpay)
    st_name = ONLINE_STATUS_NAMES.get(status, f"ERR_{status}")
    cp_act = (gpa5 >> 2) & 1
    print(
        f"ONLINE Handshake: status={status} [{st_name}] phase=0x{phase_mask:02x} "
        f"CP_ACTIVE={cp_act} (gpa5=0x{gpa5:x}) elapsed={elapsed_ms} ms (USB RTT={rtt_ms:.2f} ms)"
    )
    print(
        f"  magic=0x{magic:08x} mem_acc={mem_acc} cp2ap_msg=0x{cp2ap_msg:08x} "
        f"cp2ap_st=0x{cp2ap_st:08x} cp_cap=[0x{cp_cap0:08x}, 0x{cp_cap1:08x}] "
        f"fmt_rx_h=0x{fmt_rx_h:x} raw_rx_h=0x{raw_rx_h:x}"
    )
    return 0 if status == 0 else 1


def cmd_boot_online(link: SiloUsbModemLink, timeout_ms: int = 3000, online_tmo_ms: int = 15000, db_mask: bool = True) -> int:
    send_wake(link)
    rc = cmd_info(link, wake=False)
    if rc != 0:
        return rc
    rc = cmd_boot_stage1(link)
    if rc != 0:
        return rc
    rc = cmd_boot_stage2(link, db_mask=db_mask)
    if rc != 0:
        return rc
    rc = cmd_boot_udl(link, timeout_ms=timeout_ms)
    if rc != 0:
        return rc
    return cmd_online(link, timeout_ms=online_tmo_ms)


def cmd_peek_meta(link: SiloUsbModemLink) -> int:
    pay = struct.pack("<II", 3 << 28, 0)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_MODEM_PEEK, 0x30, pay, timeout_s=3.0)
    if rcmd != MD_ACK_MODEM_PEEK or len(rpay) != 32:
        print(f"ERROR: Expected MD_ACK_MODEM_PEEK (0x8C, 32B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    m_ino, m_sz, m_dn, c_ino, c_sz, c_dn, v_valid, m_valid = struct.unpack("<8I", rpay)
    print(f"=== Modem & Vendor ext4 Metadata (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(
        f"  modem_a/modem.bin  : valid={m_valid} ino={m_ino} size={m_sz} (0x{m_sz:08x}) "
        f"depth={m_dn >> 16} nent={m_dn & 0xFFFF}"
    )
    print(
        f"  vendor_a/bin/cbd   : valid={v_valid} ino={c_ino} size={c_sz} (0x{c_sz:08x}) "
        f"depth={c_dn >> 16} nent={c_dn & 0xFFFF}"
    )
    return 0


def _print_hex_dump(data: bytes, base_off: int) -> None:
    for pos in range(0, len(data), 16):
        chunk = data[pos : pos + 16]
        hexs = " ".join(f"{b:02x}" for b in chunk)
        asci = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
        print(f"  0x{base_off + pos:08x}: {hexs:<47s}  |{asci}|")


def cmd_peek(link: SiloUsbModemLink, target_name: str, off: int, req_len: int, out_path=None) -> int:
    if target_name not in PEEK_TARGETS:
        print(
            f"ERROR: Unknown peek target '{target_name}' "
            f"(use modem, staged, cbd, shmem, hwcfg, pktproc, sitlib, sitbase)",
            file=sys.stderr,
        )
        return 1
    target_id = PEEK_TARGETS[target_name]
    data = bytearray()
    cur_off = off
    remaining = req_len
    seq = 0x40
    t0 = time.perf_counter()
    next_prog = 65536
    while remaining > 0:
        chunk_req = min(1024, remaining)
        raw0 = ((target_id & 0xF) << 28) | (cur_off & 0x0FFFFFFF)
        pay = struct.pack("<II", raw0, chunk_req)
        rcmd, _, rpay, _ = link.exchange_smd1(MD_CMD_MODEM_PEEK, seq & 0xFF, pay, timeout_s=5.0)
        seq = (seq + 1) & 0xFF
        if rcmd != MD_ACK_MODEM_PEEK:
            print(f"ERROR: Expected MD_ACK_MODEM_PEEK (0x8C), got 0x{rcmd:02x}", file=sys.stderr)
            return 1
        if not rpay:
            break
        data.extend(rpay)
        cur_off += len(rpay)
        remaining -= len(rpay)
        if req_len >= 65536 and len(data) >= next_prog:
            print(f"  ... read {len(data)}/{req_len} B ({time.perf_counter() - t0:.2f}s)", flush=True)
            next_prog += 65536
        if len(rpay) < chunk_req:
            break
    elapsed = time.perf_counter() - t0
    if out_path is not None:
        with open(out_path, "wb") as f:
            f.write(data)
        print(f"PEEK {target_name}@0x{off:x} -> {len(data)} bytes written to {out_path} ({elapsed:.2f}s)")
    else:
        print(f"=== PEEK {target_name}@0x{off:08x} ({len(data)} B, {elapsed:.2f}s) ===")
        _print_hex_dump(bytes(data), off)
    return 0


def cmd_sim_gpio(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_SIM_STATUS, 0x21, b"")
    if rcmd != MD_ACK_SIM_STATUS or len(rpay) < 8:
        print(f"ERROR: Expected MD_ACK_SIM_STATUS (0x86), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    sim_det = struct.unpack_from("<Q", rpay, 0)[0]
    sit_w = struct.unpack_from("<Q", rpay, 8)[0] if len(rpay) >= 16 else 0
    ese_en = sim_det & 1
    ese_rst = (sim_det >> 1) & 1
    print(f"SIM / eSIM GPIO STATUS ({rtt_ms:.2f} ms): sim_probe=0x{sim_det:016x} (eSE_EN={ese_en} eSE_RST={ese_rst}) sit=0x{sit_w:016x}")
    return 0


def cmd_sim_status(
    link: SiloUsbModemLink, ch_id: int = EXYNOS_CH_ID_FMT_0, timeout_ms: int = 6000
) -> int:
    meta, _, dec, _ = sit_exchange(
        link, SIT_GET_SIM_STATUS, b"", token=0x020C, timeout_ms=timeout_ms, ch_id=ch_id
    )
    return _sit_rc(meta, dec)


def cmd_dial(link: SiloUsbModemLink, number: str) -> int:
    nb = number.encode("ascii")
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_DIAL, 0x22, nb)
    if rcmd != MD_ACK_DIAL or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_DIAL (0x87, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    sit_len, status = struct.unpack("<II", rpay)
    print(f"SIT_DIAL '{number}' ({rtt_ms:.2f} ms): sit_frame={sit_len} B status=0x{status:08x}")
    return 0 if status == 0 else 1


def cmd_call_ctrl(link: SiloUsbModemLink, cmd_tag: int, call_id: int = 1, label: str = "CALL_CTRL") -> int:
    pay = struct.pack("<II", cmd_tag & 0xFFFFFFFF, call_id & 0xFFFFFFFF)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_CALL_CTRL, 0x23, pay)
    if rcmd != MD_ACK_CALL_CTRL or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_CALL_CTRL (0x88, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    sit_len, status = struct.unpack("<II", rpay)
    print(f"{label} ({rtt_ms:.2f} ms): sit_frame={sit_len} B status=0x{status:08x}")
    return 0 if status == 0 else 1


def cmd_send_sms(link: SiloUsbModemLink, number: str, text: str) -> int:
    nb = number.encode("ascii")
    tb = text.encode("ascii")
    pay = struct.pack("<BB", len(nb), len(tb)) + nb + tb
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_SEND_SMS, 0x24, pay)
    if rcmd != MD_ACK_SEND_SMS or len(rpay) != 8:
        print(f"ERROR: Expected MD_ACK_SEND_SMS (0x89, 8B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    tpdu_sit, status = struct.unpack("<II", rpay)
    print(
        f"SIT_SEND_SMS '{number}' ({len(tb)} chars, {rtt_ms:.2f} ms): "
        f"tpdu={tpdu_sit & 0xFFFF} B sit_frame={(tpdu_sit >> 16) & 0xFFFF} B status=0x{status:08x}"
    )
    return 0 if status == 0 else 1


PKTPROC_TX_STATUS = {0: "OK", 1: "BAD_ARGS", 2: "RING_FULL", 3: "CP_CRASH_OR_OFFLINE", 4: "LEAN_DESC_FAIL"}
PKTPROC_RX_STATUS = {0: "OK", 1: "RX_EMPTY_TMO", 2: "BAD_DESC", 3: "CP_CRASH"}
RMNET_PING_STATUS = {0: "REPLY_OK", 1: "TX_FAIL", 2: "RX_TMO", 3: "CP_CRASH"}


def cmd_pktproc_info(link: SiloUsbModemLink) -> int:
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_PKTPROC_INFO, 0x70, b"", timeout_s=3.0)
    if rcmd != MD_ACK_PKTPROC_INFO or len(rpay) < 152:
        print(f"ERROR: Expected MD_ACK_PKTPROC_INFO (0x92, 152B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    d = decode_pktproc_info(rpay)
    print(f"=== Exynos 5400 PKTPROC Ring State (SMD1 RTT={rtt_ms:.2f} ms) ===")
    print(
        f"  DL info0=0x{d['dl_info0']:08x} queues={d['dl_num_queues']} mode={d['dl_desc_mode']}(SKTBUF) "
        f"irq={d['dl_irq_mode']} max_pkt={d['dl_max_pkt']}"
    )
    for q in d["dl_queues"]:
        print(
            f"    DL Q{q['q']}: desc=0x{q['cp_desc_pbase']:08x} n={q['num_desc']} buff=0x{q['cp_buff_pbase']:08x} "
            f"fore={q['fore_ptr']} rear={q['rear_ptr']} ap_done={q['done_ptr']}"
        )
    print(
        f"  UL info0=0x{d['ul_info0']:08x} queues={d['ul_num_queues']} "
        f"end_bit_owner={d['end_bit_owner']} ({'CP' if d['end_bit_owner'] else 'AP'}) cp_quota={d['cp_quota']}"
    )
    for q in d["ul_queues"]:
        print(
            f"    UL Q{q['q']} ({q['name']:<6s}): desc=0x{q['cp_desc_pbase']:08x} n={q['num_desc']} "
            f"buff=0x{q['cp_buff_pbase']:08x} fore={q['fore_ptr']} rear={q['rear_ptr']}"
        )
    print(f"  s2mpuHsi1Flt=0x{d['s2mpu_flt']:08x}")
    return 0 if d["s2mpu_flt"] == 0 else 1


def cmd_pktproc_tx(
    link: SiloUsbModemLink,
    hex_pkt: str,
    cid: int = 1,
    q_idx: int = 1,
    no_pad: bool = False,
    timeout_ms: int = 1500,
) -> int:
    clean_hex = hex_pkt.strip().replace(" ", "")
    if clean_hex.lower().startswith("0x"):
        clean_hex = clean_hex[2:]
    raw_pkt = bytes.fromhex(clean_hex)
    ch_id = cid_to_rmnet_ch(cid, ch_ext=True)
    if ch_id == 0:
        print(f"ERROR: Invalid PDP CID {cid} (expected 1..31)", file=sys.stderr)
        return 1
    w0 = (ch_id & 0xFF) | ((q_idx & 0xFF) << 8) | ((1 if no_pad else 0) << 16)
    pay = struct.pack("<II", w0, timeout_ms & 0xFFFFFFFF) + raw_pkt
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_PKTPROC_TX, 0x71, pay, timeout_s=5.0)
    if rcmd != MD_ACK_PKTPROC_TX or len(rpay) < 32:
        print(f"ERROR: Expected MD_ACK_PKTPROC_TX (0x93, 32B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    st, r_ch, r_q, r_len, fore, rear, ebo, s2flt = struct.unpack_from("<8I", rpay, 0)
    st_name = PKTPROC_TX_STATUS.get(st, f"ERR_{st}")
    print(
        f"PKTPROC_TX ({rtt_ms:.2f} ms): status={st} [{st_name}] ch={r_ch}(cid={cid}) q={r_q} "
        f"len={r_len} fore={fore} rear={rear} ebo={ebo} s2mpuHsi1Flt=0x{s2flt:08x}"
    )
    print(f"  {parse_raw_ipv4_summary(raw_pkt)}")
    return 0 if (st == 0 and s2flt == 0) else 1


def cmd_pktproc_rx(link: SiloUsbModemLink, q_mask: int = 0xF, timeout_ms: int = 1500) -> int:
    usb_tmo = max(5.0, (timeout_ms / 1000.0) + 5.0)
    pay = struct.pack("<II", q_mask & 0xF, timeout_ms & 0xFFFFFFFF)
    rcmd, _, rpay, rtt_ms = link.exchange_smd1(MD_CMD_PKTPROC_RX, 0x72, pay, timeout_s=usb_tmo)
    if rcmd != MD_ACK_PKTPROC_RX or len(rpay) < 32:
        print(f"ERROR: Expected MD_ACK_PKTPROC_RX (0x94, >=32B), got 0x{rcmd:02x} ({len(rpay)}B)", file=sys.stderr)
        return 1
    st, rx_q, ch_id, pkt_len, copy_len, dl_st, fore_rear, s2flt = struct.unpack_from("<8I", rpay, 0)
    fore, rear = fore_rear & 0xFFFF, (fore_rear >> 16) & 0xFFFF
    st_name = PKTPROC_RX_STATUS.get(st, f"ERR_{st}")
    print(
        f"PKTPROC_RX ({rtt_ms:.2f} ms): status={st} [{st_name}] q={rx_q} ch={ch_id} "
        f"pkt_len={pkt_len} copy={copy_len} dl_st=0x{dl_st:02x} fore={fore} rear={rear} s2mpuHsi1Flt=0x{s2flt:08x}"
    )
    if copy_len > 0:
        print(f"  {parse_raw_ipv4_summary(rpay[32 : 32 + copy_len])}")
    return 0 if (st in (0, 1) and s2flt == 0) else 1


def _rmnet_tx_and_rx_ip(
    link: SiloUsbModemLink,
    raw_pkt: bytes,
    cid: int,
    q_idx: int,
    no_pad: bool,
    timeout_ms: int,
    match_fn,
):
    ch_id = cid_to_rmnet_ch(cid, ch_ext=True)
    if ch_id == 0:
        raise ValueError(f"Invalid PDP CID {cid} (expected 1..31)")
    w0 = (ch_id & 0xFF) | ((q_idx & 0xFF) << 8) | ((1 if no_pad else 0) << 16)
    pay = struct.pack("<II", w0, timeout_ms & 0xFFFFFFFF) + raw_pkt
    t0 = time.monotonic()
    rcmd, _, rpay, _ = link.exchange_smd1(MD_CMD_PKTPROC_TX, 0x71, pay, timeout_s=5.0)
    if rcmd != MD_ACK_PKTPROC_TX or len(rpay) < 32:
        raise RuntimeError(f"Expected MD_ACK_PKTPROC_TX (0x93, 32B), got 0x{rcmd:02x} ({len(rpay)}B)")
    st, _, _, _, _, _, _, s2flt = struct.unpack_from("<8I", rpay, 0)
    if st != 0 or s2flt != 0:
        return False, b"", (time.monotonic() - t0) * 1000.0, f"TX_ERR_{st}", s2flt

    deadline = time.monotonic() + max(timeout_ms, 500) / 1000.0
    step = 0
    while time.monotonic() < deadline:
        rem_ms = max(100, min(500, int((deadline - time.monotonic()) * 1000)))
        rmeta, rframe, _ = _ipc_xchg(link, True, b"", timeout_ms=rem_ms, seq=(0x90 + step) & 0xFF)
        step += 1
        if rmeta[0] == 0 and rmeta[2] > 0:
            d = decode_exynos_sit_frame(rframe)
            if d.get("valid") and d.get("ch_id") == ch_id:
                p = d.get("payload", b"")
                if match_fn(p):
                    return True, p, (time.monotonic() - t0) * 1000.0, "RAW_RXQ", s2flt
        elif rmeta[0] != 0:
            # Fallback single poll of PKTPROC_RX in case CP delivered over PKTPROC DL
            pp_tmo = max(100, min(250, int((deadline - time.monotonic()) * 1000)))
            pp_pay = struct.pack("<II", 0xF, pp_tmo)
            pcmd, _, prpay, _ = link.exchange_smd1(MD_CMD_PKTPROC_RX, 0x72, pp_pay, timeout_s=5.0)
            if pcmd == MD_ACK_PKTPROC_RX and len(prpay) >= 32:
                pst, _, pch, _, pcopy, _, _, ps2flt = struct.unpack_from("<8I", prpay, 0)
                if ps2flt != 0:
                    return False, b"", (time.monotonic() - t0) * 1000.0, "PKTPROC_RX", ps2flt
                if pst == 0 and pch == ch_id and pcopy > 0:
                    p = prpay[32 : 32 + pcopy]
                    if match_fn(p):
                        return True, p, (time.monotonic() - t0) * 1000.0, "PKTPROC_RX", ps2flt
    return False, b"", (time.monotonic() - t0) * 1000.0, "TIMEOUT", s2flt


_rmnet_tx_and_rx_ipv6 = _rmnet_tx_and_rx_ip


def cmd_rmnet_ping(
    link: SiloUsbModemLink,
    src_ip: str,
    dst_ip: str,
    cid: int = 1,
    count: int = 4,
    q_idx: int = 1,
    no_pad: bool = False,
    timeout_ms: int = 2500,
) -> int:
    ident = 0x5110
    ch_id = cid_to_rmnet_ch(cid, ch_ext=True)
    if ch_id == 0:
        print(f"ERROR: Invalid PDP CID {cid} (expected 1..31)", file=sys.stderr)
        return 1
    rc_all = 0
    for seq in range(1, count + 1):
        pkt = build_raw_ipv4_icmp_ping(src_ip, dst_ip, seq=seq)

        def _match(p: bytes, exp_seq: int = seq) -> bool:
            if len(p) < 28 or (p[0] >> 4) != 4 or p[9] != 1:
                return False
            ihl = (p[0] & 0xF) * 4
            if ihl < 20 or len(p) < ihl + 8:
                return False
            itype, icode, _, iid, iseq = struct.unpack_from("!BBHHH", p, ihl)
            return itype == 0 and icode == 0 and iid == ident and iseq == (exp_seq & 0xFFFF)

        ok, rep, rtt_ms, rx_path, s2flt = _rmnet_tx_and_rx_ip(
            link, pkt, cid=cid, q_idx=q_idx, no_pad=no_pad, timeout_ms=timeout_ms, match_fn=_match
        )
        if ok and s2flt == 0:
            ttl = rep[8]
            rep_src = str(ipaddress.IPv4Address(rep[12:16]))
            print(
                f"RMNET{cid - 1}_PING seq={seq} ({src_ip}->{dst_ip}, ch={ch_id}): OK "
                f"rtt={rtt_ms:.2f}ms ttl={ttl} src={rep_src} path={rx_path} len={len(rep)} s2mpuHsi1Flt=0x{s2flt:08x}"
            )
        else:
            print(
                f"RMNET{cid - 1}_PING seq={seq} ({src_ip}->{dst_ip}, ch={ch_id}): FAIL "
                f"path={rx_path} rtt={rtt_ms:.2f}ms s2mpuHsi1Flt=0x{s2flt:08x}"
            )
            rc_all = 1
    return rc_all


def cmd_rmnet_dns(
    link: SiloUsbModemLink,
    src_ip: str,
    dst_ip: str,
    qname: str = "example.com",
    cid: int = 17,
    q_idx: int = 0,
    no_pad: bool = False,
    timeout_ms: int = 2500,
) -> int:
    ns = time.time_ns()
    txid = ((ns ^ 0x5202) & 0xFFFF) or 0x5202
    sport = 50000 + ((ns >> 8) % 10000)
    ch_id = cid_to_rmnet_ch(cid, ch_ext=True)
    if ch_id == 0:
        print(f"ERROR: Invalid PDP CID {cid} (expected 1..31)", file=sys.stderr)
        return 1
    pkt = build_raw_ipv4_udp_dns(src_ip, dst_ip, txid=txid, qname=qname, qtype=1, sport=sport)

    def _match(p: bytes) -> bool:
        if len(p) < 40 or (p[0] >> 4) != 4 or p[9] != 17:
            return False
        ihl = (p[0] & 0xF) * 4
        if ihl < 20 or len(p) < ihl + 20:
            return False
        sp, dp = struct.unpack_from("!HH", p, ihl)
        if sp != 53 or dp != sport:
            return False
        dns = parse_dns_response(p[ihl + 8 :])
        return dns.get("valid") is True and dns.get("txid") == txid

    ok, rep, rtt_ms, rx_path, s2flt = _rmnet_tx_and_rx_ip(
        link, pkt, cid=cid, q_idx=q_idx, no_pad=no_pad, timeout_ms=timeout_ms, match_fn=_match
    )
    if ok and s2flt == 0:
        ihl = (rep[0] & 0xF) * 4
        dns = parse_dns_response(rep[ihl + 8 :])
        print(
            f"RMNET{cid - 1}_DNS {qname} @{dst_ip} (ch={ch_id}): OK rtt={rtt_ms:.2f}ms path={rx_path} "
            f"rcode={dns['rcode']} an={dns['ancount']} answers={dns['answers']} s2mpuHsi1Flt=0x{s2flt:08x}"
        )
        return 0 if (dns["rcode"] == 0 and dns["ancount"] >= 1) else 1
    print(
        f"RMNET{cid - 1}_DNS {qname} @{dst_ip} (ch={ch_id}): FAIL "
        f"path={rx_path} rtt={rtt_ms:.2f}ms s2mpuHsi1Flt=0x{s2flt:08x}"
    )
    return 1


def cmd_rmnet_ping6(
    link: SiloUsbModemLink,
    src_ip: str,
    dst_ip: str,
    cid: int = 17,
    count: int = 4,
    q_idx: int = 0,
    no_pad: bool = False,
    timeout_ms: int = 2500,
) -> int:
    ident = 0x5110
    ch_id = cid_to_rmnet_ch(cid, ch_ext=True)
    if ch_id == 0:
        print(f"ERROR: Invalid PDP CID {cid} (expected 1..31)", file=sys.stderr)
        return 1
    rc_all = 0
    for seq in range(1, count + 1):
        pkt = build_raw_ipv6_icmp_ping(src_ip, dst_ip, seq=seq, ident=ident)

        def _match(p: bytes, exp_seq: int = seq) -> bool:
            if len(p) < 48 or (p[0] >> 4) != 6 or p[6] != 58:
                return False
            itype, icode, _, iid, iseq = struct.unpack_from("!BBHHH", p, 40)
            return itype == 129 and icode == 0 and iid == ident and iseq == (exp_seq & 0xFFFF)

        ok, rep, rtt_ms, rx_path, s2flt = _rmnet_tx_and_rx_ip(
            link, pkt, cid=cid, q_idx=q_idx, no_pad=no_pad, timeout_ms=timeout_ms, match_fn=_match
        )
        if ok and s2flt == 0:
            hl = rep[7]
            rep_src = str(ipaddress.IPv6Address(rep[8:24]))
            print(
                f"RMNET{cid - 1}_PING6 seq={seq} ({src_ip}->{dst_ip}, ch={ch_id}): OK "
                f"rtt={rtt_ms:.2f}ms hl={hl} src={rep_src} path={rx_path} len={len(rep)} s2mpuHsi1Flt=0x{s2flt:08x}"
            )
        else:
            print(
                f"RMNET{cid - 1}_PING6 seq={seq} ({src_ip}->{dst_ip}, ch={ch_id}): FAIL "
                f"path={rx_path} rtt={rtt_ms:.2f}ms s2mpuHsi1Flt=0x{s2flt:08x}"
            )
            rc_all = 1
    return rc_all


def cmd_rmnet_dns6(
    link: SiloUsbModemLink,
    src_ip: str,
    dst_ip: str,
    qname: str = "example.com",
    cid: int = 17,
    q_idx: int = 0,
    no_pad: bool = False,
    timeout_ms: int = 2500,
) -> int:
    ns = time.time_ns()
    txid = ((ns ^ 0x5201) & 0xFFFF) or 0x5201
    sport = 50000 + ((ns >> 8) % 10000)
    ch_id = cid_to_rmnet_ch(cid, ch_ext=True)
    if ch_id == 0:
        print(f"ERROR: Invalid PDP CID {cid} (expected 1..31)", file=sys.stderr)
        return 1
    pkt = build_raw_ipv6_udp_dns(src_ip, dst_ip, txid=txid, qname=qname, qtype=1, sport=sport)

    def _match(p: bytes) -> bool:
        if len(p) < 60 or (p[0] >> 4) != 6 or p[6] != 17:
            return False
        sp, dp = struct.unpack_from("!HH", p, 40)
        if sp != 53 or dp != sport:
            return False
        dns = parse_dns_response(p[48:])
        return dns.get("valid") is True and dns.get("txid") == txid

    ok, rep, rtt_ms, rx_path, s2flt = _rmnet_tx_and_rx_ip(
        link, pkt, cid=cid, q_idx=q_idx, no_pad=no_pad, timeout_ms=timeout_ms, match_fn=_match
    )
    if ok and s2flt == 0:
        dns = parse_dns_response(rep[48:])
        print(
            f"RMNET{cid - 1}_DNS6 {qname} @{dst_ip} (ch={ch_id}): OK rtt={rtt_ms:.2f}ms path={rx_path} "
            f"rcode={dns['rcode']} an={dns['ancount']} answers={dns['answers']} s2mpuHsi1Flt=0x{s2flt:08x}"
        )
        return 0 if (dns["rcode"] == 0 and dns["ancount"] >= 1) else 1
    print(
        f"RMNET{cid - 1}_DNS6 {qname} @{dst_ip} (ch={ch_id}): FAIL "
        f"path={rx_path} rtt={rtt_ms:.2f}ms s2mpuHsi1Flt=0x{s2flt:08x}"
    )
    return 1


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Exynos 5400 5G Modem Operator (SMD1 over USB-C)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SMD1 / Boot Stage / SBD / SIT / 3GPP SMS unit tests")
    ap.add_argument("--info", action="store_true", help="Query Exynos 5400 SPMI/SIM/PCIe0/BAR/boot_stage/S2MPU/TOC info")
    ap.add_argument("--wake", action="store_true", help="Send 'M' to wake Exynos 5400 PCIe0 before commands")
    ap.add_argument("--toc", action="store_true", help="Fetch parsed modem_a Samsung TOC entries")
    ap.add_argument("--bar0-read", metavar="OFF_HEX", help="Peek single 32-bit Exynos 5400 BAR0 register")
    ap.add_argument("--dump-bar0", type=int, metavar="COUNT", help="Dump COUNT consecutive 32-bit BAR0 registers")
    ap.add_argument("--boot-stage1", action="store_true", help="Trigger Exynos 5400 Stage-1 BL1 handoff (TOC[1] 0x410/0xB400)")
    ap.add_argument("--boot-stage2", action="store_true", help="Trigger Exynos 5400 Stage-2a Bootloader (TOC[1]+0xB400) handoff + PCIe recycle")
    ap.add_argument("--boff", metavar="HEX", help="Override modem.bin file offset for --boot-stage1 / --boot-stage2")
    ap.add_argument("--bsize", metavar="HEX", help="Override image byte size for --boot-stage1 / --boot-stage2")
    ap.add_argument("--db-mask", action="store_true", help="Use DOORBELL_INT_MASK(0) = 0x00010000 for --boot-stage2")
    ap.add_argument("--dump-msi", action="store_true", help="Dump SHMEM msi_reg_type, staged[0..7], GPIOs & BAR0 diag")
    ap.add_argument("--dump-ipc", action="store_true", help="Dump SHMEM_IPC (0xEA400000) header & control messages")
    ap.add_argument("--watch-ipc", type=int, default=0, metavar="SECS", help="Poll SHMEM_IPC every 1s for SECS seconds")
    ap.add_argument("--udl-stage", type=lambda s: int(s, 0), metavar="STAGE", help="Stream STD_UDL stage via SHMEM_IPC RAW_TXQ/RXQ")
    ap.add_argument("--udl-flags", type=lambda s: int(s, 0), default=None, metavar="HEX", help="STD_UDL bitmask (1=START,2=BIN,4=CRC,8=DONE,16=BOOT,32=32K)")
    ap.add_argument("--udl-src", type=int, default=None, metavar="KIND", help="STD_UDL payload source (0=modem.bin, 1=zero, 2=RF_CFG, 3=NV_NORM, 4=NV_PROT, 5=REPLAY)")
    ap.add_argument("--udl-timeout", type=lambda s: int(s, 0), default=3000, metavar="MS", help="STD_UDL per-step timeout ms (default 3000)")
    ap.add_argument("--udl-stages", metavar="LIST", help="Comma-separated STD_UDL stage IDs for --boot-udl (default 1,2,3,4,5,6,7,8,9,10,15)")
    ap.add_argument("--boot-udl", action="store_true", help="Run Stage-2b STD_UDL stages 1..10 + 15 (END 0xA400->0xC400)")
    ap.add_argument("--online", action="store_true", help="Run post-0xA400 SHMEM_IPC online handshake (MD_CMD_ONLINE)")
    ap.add_argument("--online-timeout", type=lambda s: int(s, 0), default=15000, metavar="MS", help="MD_CMD_ONLINE phase timeout ms (default 15000)")
    ap.add_argument("--boot-online", action="store_true", help="Full Wake -> Stage-1 -> Stage-2a -> STD_UDL 1..10+END -> Online handshake")
    ap.add_argument("--fmt-drain", action="store_true", help="Drain & decode RX frames from legacy FMT_RXQ")
    ap.add_argument("--raw-drain", action="store_true", help="Drain & decode RX frames from legacy RAW_RXQ")
    ap.add_argument("--sit-req", nargs="+", metavar="MSG_ID [PAY_HEX]", help="Send live SIT RCM request over EXYNOS_CH_ID_FMT_0 (245)")
    ap.add_argument("--sit-probe", action="store_true", help="Drain FMT_RXQ and probe BASEBAND_VERSION, SIM_STATUS & NET_REG_STATE")
    ap.add_argument("--ipc-irq", type=lambda s: int(s, 0), default=0, metavar="HEX", help="Override ap2cp_msg IRQ value (default 0x82 FMT / 0x81 RAW)")
    ap.add_argument("--ipc-timeout", type=lambda s: int(s, 0), default=1500, metavar="MS", help="FMT/RAW IPC RX wait timeout ms (default 1500)")
    ap.add_argument("--slot", type=int, choices=(0, 1), default=0, help="SIM/stack slot: 0=FMT_0 ch 245 (default), 1=FMT_1 ch 246 (eSIM)")
    ap.add_argument("--peek-meta", action="store_true", help="Read modem.bin and vendor_a/bin/cbd inode metadata")
    ap.add_argument("--peek", nargs=3, metavar=("TARGET", "OFF", "LEN"), help="Read bytes from modem|staged|cbd|shmem|hwcfg|pktproc|sitlib|sitbase")
    ap.add_argument("--out", metavar="FILE", help="Write --peek raw bytes to FILE instead of hex dump")
    ap.add_argument("--baseband-version", action="store_true", help="Query SIT_GET_BASEBAND_VERSION (0x0901)")
    ap.add_argument("--sim-status", action="store_true", help="Query live SIT_GET_SIM_STATUS (0x0200, redacted)")
    ap.add_argument("--sim-power", type=int, choices=(0, 1), metavar="{0,1}", help="Send SIT_SET_SIM_CARD_POWER (0x024C): 0=DOWN, 1=UP")
    ap.add_argument("--sim-carrier", action="store_true", help="Privacy-safe SIM carrier lookup via 0x4602 (MCCMNC/SPN/PNN only)")
    ap.add_argument("--sim-gpio", action="store_true", help="Probe hardware SIM_DET / eSE GPIO pins (MD_CMD_SIM_STATUS)")
    ap.add_argument("--radio-state", action="store_true", help="Query SIT_GET_RADIO_POWER (0x0801)")
    ap.add_argument("--radio-power", type=int, choices=(0, 1), metavar="{0,1}", help="Set SIT_SET_RADIO_POWER (0x0800): 0=OFF, 1=ON")
    ap.add_argument("--data-reg", action="store_true", help="Query SIT_GET_PS_REG_STATE (0x0701)")
    ap.add_argument("--cs-reg", action="store_true", help="Query SIT_GET_CS_REG_STATE (0x0700)")
    ap.add_argument("--operator", action="store_true", help="Query SIT_GET_OPERATOR (0x0702)")
    ap.add_argument("--signal", action="store_true", help="Query SIT_GET_SIGNAL_STRENGTH (0x0900)")
    ap.add_argument("--data-list", action="store_true", help="Query SIT_GET_DATA_CALL_LIST (0x0602)")
    ap.add_argument("--setup-data", metavar="APN", help="Activate PS data call via SIT_SETUP_DATA_CALL (0x0600)")
    ap.add_argument("--cid", type=int, default=1, help="Context ID for --setup-data / --set-ia-apn (default 1)")
    ap.add_argument("--pdp-type", default=None, choices=("IP", "IPV6", "IPV4V6", "NON-IP"), help="PDP type for --setup-data (default IP) / --set-ia-apn (default IPV4V6)")
    ap.add_argument("--data-rat", type=lambda s: int(s, 0), default=21, help="Protocol RAT byte for --setup-data (default 21=NR, 14=LTE)")
    ap.add_argument("--apn-type", type=lambda s: int(s, 0), default=0, help="APN type byte for --setup-data (0=none, 1=DEFAULT, default 0)")
    ap.add_argument("--deact-data", type=int, metavar="CID", help="Deactivate PS data call CID via SIT_DEACT_DATA_CALL (0x0601)")
    ap.add_argument("--set-pref-data", type=int, metavar="MODEM_ID", help="Send SIT_SET_PREFERRED_DATA_MODEM (0x0740)")
    ap.add_argument("--set-uicc", type=int, choices=(0, 1), metavar="{0,1}", help="Send SIT_SET_UICC_SUBSCRIPTION (0x0249)")
    ap.add_argument("--set-mobile-data", type=int, choices=(0, 1), metavar="{0,1}", help="Send SIT_SET_MOBILE_DATA_STATE (0x0625)")
    ap.add_argument("--roaming-data", type=int, choices=(0, 1), default=0, metavar="{0,1}", help="Roaming data flag for --set-mobile-data (default 0)")
    ap.add_argument("--set-ntw-auto", action="store_true", help="Send SIT_SET_NTW_MODE_AUTO (0x0704)")
    ap.add_argument("--set-ia-apn", metavar="APN", help="Send SIT_SET_INITIAL_ATTACH_APN (0x0603); empty string for null APN")
    ap.add_argument("--set-modems-config", type=int, choices=(1, 2), metavar="{1,2}", help="Send SIT_SET_MODEMS_CONFIG (0x093F)")
    ap.add_argument("--stack-status", action="store_true", help="Query SIT_GET_STACK_STATUS (0x0810)")
    ap.add_argument("--set-stack", type=int, choices=(0, 1), metavar="{0,1}", help="Send SIT_SET_STACK_STATUS (0x080F)")
    ap.add_argument("--set-ps", type=int, choices=(0, 1), metavar="{0,1}", help="Send SIT_SET_PS_SERVICE (0x0710)")
    ap.add_argument("--avail-networks", action="store_true", help="Query SIT_GET_AVAILABLE_NETWORKS (0x0706)")
    ap.add_argument("--set-ntw-manual", metavar="PLMN", help="Send SIT_SET_NTW_MODE_MANUAL (0x0705)")
    ap.add_argument("--manual-rat", type=lambda s: int(s, 0), default=0, help="Protocol RAT for --set-ntw-manual (default 0)")
    ap.add_argument("--screen-state", type=int, choices=(0, 1), metavar="{0,1}", help="Send SIT_SET_SCREEN_STATE (0x0902)")
    ap.add_argument("--unsol-filter", type=lambda s: int(s, 0), default=None, metavar="MASK", help="Send SIT_SET_UNSOL_RESPONSE_FILTER (0x0928)")
    ap.add_argument("--set-ap-time", action="store_true", help="Send SIT_SET_AP_SYSTEM_TIME (0x0949) from host localtime")
    ap.add_argument("--set-data-profile", metavar="APN", help="Send SIT_SET_DATA_PROFILE (0x0613) with APN")
    ap.add_argument("--allowed-ntw", action="store_true", help="Query SIT_GET_ALLOWED_NETWORK_TYPE_BITMAP (0x0750)")
    ap.add_argument("--set-allowed-ntw", type=lambda s: int(s, 0), default=None, metavar="HEX", help="Send SIT_SET_ALLOWED_NETWORK_TYPE_BITMAP (0x074F), e.g. 0x80=LTE-only, 0x403FE=all")
    ap.add_argument("--cell-info", action="store_true", help="Query SIT_GET_CELL_INFO_LIST (0x070C) safe public summary")
    ap.add_argument("--ril-init", action="store_true", help="Android RIL startup parity: unsol-filter 0x1E + set-ap-time + screen-state 1")
    ap.add_argument("--dial", metavar="NUMBER", help="Build & send SIT_DIAL outgoing cellular voice call")
    ap.add_argument("--hangup", action="store_true", help="Send SIT_HANGUP call release")
    ap.add_argument("--answer", action="store_true", help="Send SIT_ANSWER call accept")
    ap.add_argument("--send-sms", nargs=2, metavar=("NUMBER", "TEXT"), help="Build & send 3GPP TS 23.040 SMS-SUBMIT (GSM-7)")
    ap.add_argument("--pktproc-info", action="store_true", help="Inspect live PKTPROC UL/DL ring descriptors & S2MPU fault status")
    ap.add_argument("--pktproc-tx", metavar="HEX", help="Transmit raw Layer-3 IP packet (hex) over PKTPROC UL")
    ap.add_argument("--pktproc-rx", action="store_true", help="Poll & decode one packet from PKTPROC DL rings (0..3)")
    ap.add_argument("--rmnet-ping", nargs=2, metavar=("SRC_IP", "DST_IP"), help="Send RMNET ICMP Echo ping over PKTPROC UL + RAW_RXQ/PKTPROC DL")
    ap.add_argument("--rmnet-dns", nargs=3, metavar=("SRC_IP", "DST_IP", "QNAME"), help="Send RMNET IPv4 UDP/53 DNS A query over PKTPROC UL + RAW_RXQ/PKTPROC DL")
    ap.add_argument("--rmnet-ping6", nargs=2, metavar=("SRC_IP6", "DST_IP6"), help="Send RMNET ICMPv6 Echo ping over PKTPROC UL + RAW_RXQ/PKTPROC DL")
    ap.add_argument("--rmnet-dns6", nargs=3, metavar=("SRC_IP6", "DST_IP6", "QNAME"), help="Send RMNET IPv6 UDP/53 DNS A query over PKTPROC UL + RAW_RXQ/PKTPROC DL")
    ap.add_argument("--rmnet-cid", type=int, default=1, help="PDP CID for PKTPROC TX/ping (1->rmnet0 ch=181, default 1)")
    ap.add_argument("--ul-queue", type=int, choices=(0, 1), default=1, help="PKTPROC UL queue: 0=HIPRIO, 1=NORM (default 1)")
    ap.add_argument("--no-ul-pad", action="store_true", help="Disable 76B CP_PADDING on PKTPROC UL descriptor")
    ap.add_argument("--ping-count", type=int, default=4, help="ICMP echo count for --rmnet-ping (default 4)")
    ap.add_argument("--dl-qmask", type=lambda s: int(s, 0), default=0xF, help="Bitmask of PKTPROC DL queues 0..3 to poll (default 0xf)")
    ap.add_argument("--power-off", action="store_true", help="Cleanly power off Exynos 5400 & lock S2MPU_HSI1 DENY ALL")
    ap.add_argument("--timeout", type=float, default=10.0, help="USB open timeout seconds")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    any_op = any([
        args.info, args.toc, args.bar0_read is not None, args.dump_bar0 is not None,
        args.boot_stage1, args.boot_stage2, args.dump_msi, args.dump_ipc, args.watch_ipc > 0,
        args.udl_stage is not None, args.boot_udl, args.online, args.boot_online,
        args.fmt_drain, args.raw_drain, args.sit_req is not None, args.sit_probe,
        args.peek_meta, args.peek is not None,
        args.baseband_version, args.sim_status, args.sim_power is not None, args.sim_carrier, args.sim_gpio,
        args.radio_state, args.radio_power is not None,
        args.data_reg, args.cs_reg, args.operator, args.signal,
        args.data_list, args.setup_data is not None, args.deact_data is not None,
        args.set_pref_data is not None, args.set_uicc is not None,
        args.set_mobile_data is not None, args.set_ntw_auto,
        args.set_ia_apn is not None, args.set_modems_config is not None,
        args.stack_status, args.set_stack is not None, args.set_ps is not None,
        args.avail_networks, args.set_ntw_manual is not None,
        args.screen_state is not None,
        args.unsol_filter is not None, args.set_ap_time,
        args.set_data_profile is not None, args.allowed_ntw, args.set_allowed_ntw is not None, args.cell_info, args.ril_init,
        args.dial is not None, args.hangup, args.answer,
        args.send_sms is not None,
        args.pktproc_info, args.pktproc_tx is not None, args.pktproc_rx, args.rmnet_ping is not None,
        args.rmnet_dns is not None,
        args.rmnet_ping6 is not None, args.rmnet_dns6 is not None,
        args.power_off,
    ])
    if not any_op:
        ap.print_help()
        return 1

    link = SiloUsbModemLink()
    link.open(timeout_s=args.timeout)
    try:
        rc = 0
        if args.wake:
            send_wake(link)
        if args.info:
            rc |= cmd_info(link, wake=False)
        if args.toc:
            rc |= cmd_toc(link)
        if args.bar0_read is not None:
            rc |= cmd_bar0_read(link, int(args.bar0_read, 0))
        if args.dump_bar0 is not None:
            rc |= cmd_dump_bar0(link, args.dump_bar0)
        boff_v = int(args.boff, 0) if args.boff is not None else None
        bsize_v = int(args.bsize, 0) if args.bsize is not None else None
        if args.boot_stage1:
            rc |= cmd_boot_stage1(link, boff=boff_v, bsize=bsize_v)
        if args.boot_stage2:
            rc |= cmd_boot_stage2(link, boff=boff_v, bsize=bsize_v, db_mask=args.db_mask)
        if args.dump_msi:
            rc |= cmd_dump_msi(link)
        if args.dump_ipc:
            rc |= cmd_dump_ipc(link)
        if args.watch_ipc > 0:
            rc |= cmd_watch_ipc(link, args.watch_ipc)
        if args.udl_stage is not None:
            ufl = args.udl_flags
            if ufl is None:
                ufl = UDL_STAGE_DEFAULT_FLAGS.get(args.udl_stage, UDL_FLAG_START | UDL_FLAG_BIN | UDL_FLAG_DONE)
            usk = args.udl_src if args.udl_src is not None else UDL_STAGE_DEFAULT_SRC.get(args.udl_stage, 0)
            rc |= cmd_udl_stage(link, args.udl_stage, ufl, src_kind=usk, timeout_ms=args.udl_timeout)
        if args.boot_udl:
            st_list = [int(x, 0) for x in args.udl_stages.split(",") if x.strip()] if args.udl_stages else None
            rc |= cmd_boot_udl(link, timeout_ms=args.udl_timeout, stages=st_list)
        if args.online:
            rc |= cmd_online(link, timeout_ms=args.online_timeout)
        if args.boot_online:
            rc |= cmd_boot_online(link, timeout_ms=args.udl_timeout, online_tmo_ms=args.online_timeout, db_mask=True)
        if args.fmt_drain:
            rc |= cmd_fmt_drain(link, timeout_ms=min(args.ipc_timeout, 400))
        if args.raw_drain:
            rc |= cmd_raw_drain(link, timeout_ms=min(args.ipc_timeout, 400))
        slot_ch = EXYNOS_CH_ID_FMT_1 if args.slot == 1 else EXYNOS_CH_ID_FMT_0
        if args.sit_req is not None:
            mid = int(args.sit_req[0], 0)
            phex = args.sit_req[1] if len(args.sit_req) > 1 else ""
            rc |= cmd_sit_req(link, mid, phex, timeout_ms=args.ipc_timeout, ch_id=slot_ch, irq_override=args.ipc_irq)
        if args.sit_probe:
            rc |= cmd_sit_probe(link, timeout_ms=max(args.ipc_timeout, 2500), ch_id=slot_ch, irq_override=args.ipc_irq)
        if args.peek_meta:
            rc |= cmd_peek_meta(link)
        if args.peek is not None:
            p_tgt, p_off, p_len = args.peek
            rc |= cmd_peek(link, p_tgt, int(p_off, 0), int(p_len, 0), out_path=args.out)
        if args.baseband_version:
            rc |= cmd_baseband_version(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.sim_status:
            rc |= cmd_sim_status(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 6000))
        if args.sim_power is not None:
            rc |= cmd_sim_power(link, args.sim_power, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 8000))
        if args.sim_carrier:
            rc |= cmd_sim_carrier(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 12000))
        if args.sim_gpio:
            rc |= cmd_sim_gpio(link)
        if args.radio_state:
            rc |= cmd_radio_state(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.radio_power is not None:
            rc |= cmd_radio_power(link, args.radio_power == 1, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 25000))
        if args.data_reg:
            rc |= cmd_data_reg(link, cs=False, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.cs_reg:
            rc |= cmd_data_reg(link, cs=True, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.operator:
            rc |= cmd_operator(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.signal:
            rc |= cmd_signal(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.data_list:
            rc |= cmd_data_list(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.screen_state is not None:
            rc |= cmd_screen_state(link, args.screen_state == 1, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 10000))
        if args.unsol_filter is not None:
            rc |= cmd_unsol_filter(link, args.unsol_filter, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_ap_time:
            rc |= cmd_set_ap_time(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_data_profile is not None:
            rc |= cmd_set_data_profile(
                link, args.set_data_profile, pdp_type_name=(args.pdp_type or "IPV4V6"),
                ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000),
            )
        if args.allowed_ntw:
            rc |= cmd_allowed_ntw(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_allowed_ntw is not None:
            rc |= cmd_set_allowed_ntw(link, args.set_allowed_ntw, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 6000))
        if args.cell_info:
            rc |= cmd_cell_info(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.ril_init:
            rc |= cmd_ril_init(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.stack_status:
            rc |= cmd_stack_status(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_stack is not None:
            rc |= cmd_set_stack(link, args.set_stack == 1, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_ps is not None:
            rc |= cmd_set_ps(link, args.set_ps == 1, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_modems_config is not None:
            rc |= cmd_set_modems_config(link, args.set_modems_config, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_uicc is not None:
            rc |= cmd_set_uicc(link, args.set_uicc == 1, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000))
        if args.set_pref_data is not None:
            rc |= cmd_set_pref_data(link, args.set_pref_data, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 2500))
        if args.set_mobile_data is not None:
            rc |= cmd_set_mobile_data(
                link, args.set_mobile_data == 1, roaming_on=(args.roaming_data == 1),
                ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000),
            )
        if args.set_ia_apn is not None:
            rc |= cmd_set_ia_apn(
                link, args.set_ia_apn, cid=args.cid, pdp_type_name=(args.pdp_type or "IPV4V6"),
                ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 5000),
            )
        if args.set_ntw_auto:
            rc |= cmd_set_ntw_auto(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 10000))
        if args.set_ntw_manual is not None:
            rc |= cmd_set_ntw_manual(
                link, args.set_ntw_manual, proto_rat=args.manual_rat,
                ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 30000),
            )
        if args.avail_networks:
            rc |= cmd_avail_networks(link, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 60000))
        if args.setup_data is not None:
            rc |= cmd_setup_data(
                link, args.setup_data, cid=args.cid, pdp_type_name=(args.pdp_type or "IP"),
                rat=args.data_rat, apn_type=args.apn_type, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 15000),
            )
        if args.deact_data is not None:
            rc |= cmd_deact_data(link, args.deact_data, ch_id=slot_ch, timeout_ms=max(args.ipc_timeout, 10000))
        if args.dial is not None:
            rc |= cmd_dial(link, args.dial)
        if args.answer:
            rc |= cmd_call_ctrl(link, 1, 0, "SIT_ANSWER")
        if args.hangup:
            rc |= cmd_call_ctrl(link, 0, 1, "SIT_HANGUP")
        if args.send_sms is not None:
            rc |= cmd_send_sms(link, args.send_sms[0], args.send_sms[1])
        if args.pktproc_info:
            rc |= cmd_pktproc_info(link)
        if args.pktproc_tx is not None:
            rc |= cmd_pktproc_tx(
                link, args.pktproc_tx, cid=args.rmnet_cid, q_idx=args.ul_queue,
                no_pad=args.no_ul_pad, timeout_ms=args.ipc_timeout,
            )
        if args.pktproc_rx:
            rc |= cmd_pktproc_rx(link, q_mask=args.dl_qmask, timeout_ms=args.ipc_timeout)
        if args.rmnet_ping is not None:
            rc |= cmd_rmnet_ping(
                link, args.rmnet_ping[0], args.rmnet_ping[1], cid=args.rmnet_cid,
                count=args.ping_count, q_idx=args.ul_queue, no_pad=args.no_ul_pad,
                timeout_ms=max(args.ipc_timeout, 2500),
            )
        if args.rmnet_dns is not None:
            rc |= cmd_rmnet_dns(
                link, args.rmnet_dns[0], args.rmnet_dns[1], qname=args.rmnet_dns[2],
                cid=args.rmnet_cid, q_idx=args.ul_queue, no_pad=args.no_ul_pad,
                timeout_ms=max(args.ipc_timeout, 2500),
            )
        if args.rmnet_ping6 is not None:
            rc |= cmd_rmnet_ping6(
                link, args.rmnet_ping6[0], args.rmnet_ping6[1], cid=args.rmnet_cid,
                count=args.ping_count, q_idx=args.ul_queue, no_pad=args.no_ul_pad,
                timeout_ms=max(args.ipc_timeout, 2500),
            )
        if args.rmnet_dns6 is not None:
            rc |= cmd_rmnet_dns6(
                link, args.rmnet_dns6[0], args.rmnet_dns6[1], qname=args.rmnet_dns6[2],
                cid=args.rmnet_cid, q_idx=args.ul_queue, no_pad=args.no_ul_pad,
                timeout_ms=max(args.ipc_timeout, 2500),
            )
        if args.power_off:
            rc |= cmd_power_off(link)
        return rc
    finally:
        link.close()


if __name__ == "__main__":
    raise SystemExit(main())
