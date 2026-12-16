#!/usr/bin/env python3
"""Silo EL2 Pixel 9 Pro XL Onboard Microphone Controller (`SMIC` over USB-C 18d1:5110).

Zero pip dependencies — uses macOS libusb-1.0 via ctypes (`EP1 OUT 0x01`, `EP1 IN 0x81`).
Speaks the `SMIC` (`0x4D 0x43`, "MC") binary protocol implemented in `drivers/audio/SiloMic.lean`,
cleanly disjoint from `SBP1` (0xBE50), `SNT1` (0x534E), `SWF1` (0x5746), `SMD1` (0x4D44),
`SCM1` (0x434D), and `SVL1` (0x564C).

Usage:
  python3 mic_ctl.py --self-test
  python3 mic_ctl.py --probe
  python3 mic_ctl.py --rails-on
  python3 mic_ctl.py --rails-off
  python3 mic_ctl.py --capture-wav out.wav [--seconds 2] [--rate 16000]
"""
import argparse
import ctypes
import os
import struct
import sys
import tempfile
import time
import wave

VID = 0x18D1
PID = 0x5110
EP_OUT = 0x01
EP_IN = 0x81

SMIC_MAGIC = b"MC"          # 0x4D, 0x43
SMIC_HEADER_LEN = 8
SMIC_MAX_PAYLOAD = 504

MC_CMD_PROBE = 1
MC_CMD_RAILS_ON = 2
MC_CMD_RAILS_OFF = 3
MC_CMD_CAPTURE_PCM = 4
MC_CMD_TEST_DSP = 5

MC_ACK_PROBE = 0x81
MC_ACK_RAILS_ON = 0x82
MC_ACK_RAILS_OFF = 0x83
MC_ACK_CAPTURE_PCM = 0x84
MC_ACK_TEST_DSP = 0x85

OTHER_MAGICS = (b"\xbe\x50", b"SN", b"WF", b"MD", b"CM", b"VL")

AOC_RESERVE_BASE = 0x94000000
AOC_RESERVE_SIZE = 0x03000000
AOC_RESERVE_END = 0x97000000
AOC_MIN_FW_SIZE = 0x1020
AOC_PAGE_ALIGN_MASK = 0x0FFF

AOC_SUPERBIN_MAGIC = 0xAABBCCDD
AOC_AUTH_MAGIC = 0x00434F41
AOC_PARAM_MAGIC = 0x0A0CDA7A
AOC_CONTROL_MAGIC = 0xA0C00A0C  # post-boot aoc_control_block magic (aoc_core.ko:0x6520)
AOC_MIN_SUPERBIN_HDR = 0x1080
AOC_VA_BASE = 0x98000000
AOC_HEAP0_SIZE = 0x00400000     # sensor_direct_heap (4 MiB)
AOC_HEAP1_SIZE = 0x00004000     # aaudio_playback_heap (16 KiB)
AOC_HEAP2_SIZE = 0x00010000     # aaudio_capture_heap (64 KiB)
AOC_MIN_HEAP_CARVEOUT = 0x00414000
AOC_DEFAULT_RAND_SEED = 0x5110A0C1
AOC_PARAM_COUNT_22 = 22
AOC_PARAM_TOTAL_276 = 276       # 12 + 22 * 12 = 0x114
AOC_TLV22_KEYS = (
    0x1001, 0x1002, 0x1003, 0x1005, 0x1006,
    0x1007, 0x1008, 0x100C, 0x100D, 0x100E, 0x100F,
    0x1009, 0x100A, 0x100B, 0x1010, 0x1011, 0x1012,
    0x1013, 0x1014, 0x1015, 0x1016, 0x1017,
)

# Verified verbatim from Pixel 9 Pro XL vendor_dlkm_a:/lib/modules/snd-soc-cs35l41.ko
CS35_GLOBAL_FS = {8000: 0x11, 16000: 0x12, 48000: 0x03}
CS35_PLL_BCLK = {1536000: 0x0370, 3072000: 0x0430, 6144000: 0x0510, 12288000: 0x0670}
CS35_VOL_MUTE = 0xA678
CS35_VOL_NEG24DB = 0xBA00
CS35_VOL_NEG12DB = 0xBD00
CS35_VOL_NEG6DB = 0xBE80
CS35_VOL_0DB = 0x8000

GSA_CMD_LOAD_AOC_FW_IMG = 90    # 0x5A: GSA_MB_CMD_LOAD_AOC_FW_IMG (verified gsa.ko:0x166c)
GSA_CMD_AOC_CMD = 91            # 0x5B: legacy ref (unused; AoC cmds go via Trusty hwmgr)
FORBIDDEN_GSA_CMDS = (60, 61, 70, 92)

# VERBATIM Trusty com.android.trusty.gsa.hwmgr.aoc wire protocol (gsa.ko + aoc_core.ko):
HWMGR_MSG_CMD_STATE = 1         # req 8B LE {1, aoc_cmd}, rsp 12B LE {0x80000001, err, result}
HWMGR_MSG_CMD_UNLOAD = 2        # req 4B LE {2}, rsp 8B LE {0x80000002, err}
HWMGR_RSP_BIT = 0x80000000
AOC_CMD_START = 1               # aoc_fw_callback:0x2e18
AOC_CMD_SHUTDOWN = 4            # aoc_take_offline:0x12d8 (expects result == 1)


def is_valid_aoc_fw_image(img_phys: int, img_size: int) -> bool:
    u64_max = (1 << 64) - 1
    sz = img_size & 0xFFFFFFFF
    end = (img_phys + sz) & u64_max
    return (
        (img_phys & AOC_PAGE_ALIGN_MASK) == 0
        and img_phys >= AOC_RESERVE_BASE
        and sz >= AOC_MIN_FW_SIZE
        and sz <= AOC_RESERVE_SIZE
        and img_phys < end
        and end <= AOC_RESERVE_END
    )


def is_allowed_aoc_gsa_cmd(cmd: int) -> bool:
    return cmd not in FORBIDDEN_GSA_CMDS and cmd == GSA_CMD_LOAD_AOC_FW_IMG


def pack_gsa_aoc_ret(ok: bool, err: int, rsp_cmd: int, reason: int) -> int:
    return (
        ((1 << 63) if ok else 0)
        | ((err & 0x7FFF) << 48)
        | ((rsp_cmd & 0xFFFFFFFF) << 16)
        | (reason & 0xFFFF)
    )


def unpack_gsa_aoc_ret(word: int) -> dict:
    return {
        "ok": (word >> 63) & 1,
        "err": (word >> 48) & 0x7FFF,
        "rsp_cmd": (word >> 16) & 0xFFFFFFFF,
        "reason": word & 0xFFFF,
    }


def parse_aoc_superbin_info(buf: bytes) -> dict:
    """Mirror of `SiloMic.aocParseSuperbinInfo` for host-side `aoc.bin` header inspection."""
    if len(buf) < AOC_MIN_SUPERBIN_HDR:
        raise ValueError(f"aoc.bin buffer too short: {len(buf)} < {AOC_MIN_SUPERBIN_HDR}")
    m_auth, auth_ver, _, signed_sz = struct.unpack_from("<IIII", buf, 0x400)
    if m_auth != AOC_AUTH_MAGIC:
        raise ValueError(f"bad AOC auth magic: 0x{m_auth:08x}")
    m_sup, sup_ver, _, dram_sz, _, va_base, bl_off, bl_sz = struct.unpack_from("<IIIIIIII", buf, 0x1000)
    if m_sup != AOC_SUPERBIN_MAGIC:
        raise ValueError(f"bad superbin magic: 0x{m_sup:08x}")
    info_off = struct.unpack_from("<I", buf, 0x1070)[0]
    if dram_sz == 0 or dram_sz > AOC_RESERVE_SIZE or bl_sz == 0:
        raise ValueError(f"invalid superbin bounds: dram_sz=0x{dram_sz:x} bl_sz=0x{bl_sz:x}")
    return {
        "auth_ver": auth_ver,
        "signed_size": signed_sz,
        "ver": sup_ver,
        "dram_size": dram_sz,
        "va_base": va_base,
        "bl_off": bl_off,
        "bl_size": bl_sz,
        "info_off": info_off,
        "packed": (1 << 63) | ((sup_ver & 0xF) << 56) | (((dram_sz >> 16) & 0xFFFF) << 32) | info_off,
    }


def aoc_heap_va(carveout_addr: int, carveout_size: int, heap_kind: int) -> int:
    """Mirror of `SiloMic.aocHeapVa` / `aoc_core.ko:aoc_create_dma_buf_heaps:0x40dc..0x41dc`."""
    if carveout_size < AOC_MIN_HEAP_CARVEOUT:
        return 0
    res_end = carveout_addr + carveout_size - 1
    offsets = {0: 0x3FFFFF, 1: 0x403FFF, 2: 0x413FFF}
    if heap_kind not in offsets:
        return 0
    heap_pa = res_end - offsets[heap_kind]
    if heap_pa <= 0 or heap_pa < carveout_addr:
        return 0
    return (AOC_VA_BASE + (heap_pa - carveout_addr)) & 0xFFFFFFFF


def build_aoc_param_tlv22(
    board_id: int = 0x00040802,
    board_rev: int = 0x00010000,
    carveout_addr: int = AOC_RESERVE_BASE,
    carveout_size: int = AOC_RESERVE_SIZE,
    rand_seed: int = 0,
    soc_rev: int = 0,
    soc_type: int = 0,
    soc_prod_id: int = 0,
    gnss_type: int = 0,
    wifi_chip: int = 0,
    force_vnom: int = 1,
) -> bytes:
    """Bit-exact 276 B mirror of `SiloMic.aocPatchHeaderFull` / `aoc_core.ko:0x3398`."""
    bid = board_id or 0x00040802
    brv = board_rev or 0x00010000
    ca = carveout_addr or AOC_RESERVE_BASE
    cs = carveout_size or AOC_RESERVE_SIZE
    seed = rand_seed or AOC_DEFAULT_RAND_SEED
    fv = 1 if force_vnom else 0
    vals = (
        bid, brv, 0, ca, cs,
        aoc_heap_va(ca, cs, 0), AOC_HEAP0_SIZE,
        aoc_heap_va(ca, cs, 1), AOC_HEAP1_SIZE,
        aoc_heap_va(ca, cs, 2), AOC_HEAP2_SIZE,
        fv, 0, 0, 0, seed, soc_rev,
        soc_type, gnss_type, 0, soc_prod_id, wifi_chip,
    )
    out = bytearray(struct.pack("<III", AOC_PARAM_MAGIC, AOC_PARAM_COUNT_22, AOC_PARAM_TOTAL_276))
    for k, v in zip(AOC_TLV22_KEYS, vals):
        out.extend(struct.pack("<III", k, 4, v & 0xFFFFFFFF))
    assert len(out) == AOC_PARAM_TOTAL_276
    return bytes(out)


def parse_aoc_control_block(buf: bytes) -> dict:
    """Decode verbatim `aoc_control_block` (`aoc_core.ko:0xa188`/`0x8ce8`, verified live `#70`)."""
    if len(buf) < 0xC0:
        raise ValueError(f"aoc_control buffer too short: {len(buf)} < 0xC0")
    hdr = struct.unpack_from("<9I", buf, 0)
    magic, svc_cnt, svc_size, svc_off = hdr[0], hdr[6], hdr[7], hdr[8]
    if magic not in (AOC_CONTROL_MAGIC, 0) or not (1 <= svc_cnt <= 200) or svc_size < 0x5C or svc_off < 0xC0:
        raise ValueError(f"invalid aoc_control header: magic=0x{magic:08x} cnt={svc_cnt} sz=0x{svc_size:x} off=0x{svc_off:x}")
    svcs = []
    for i in range(svc_cnt):
        o = svc_off + i * svc_size
        if o + 0x5C > len(buf):
            break
        name = buf[o : o + 32].split(b"\x00", 1)[0].decode("ascii", "replace")
        flags = struct.unpack_from("<I", buf, o + 0x20)[0]
        d0 = struct.unpack_from("<7I", buf, o + 0x24)
        d1 = struct.unpack_from("<7I", buf, o + 0x40)
        svcs.append({"idx": i, "name": name, "flags": flags, "d0": d0, "d1": d1})
    return {
        "magic": magic,
        "ready": magic == AOC_CONTROL_MAGIC,
        "version_word": hdr[2],
        "service_count": svc_cnt,
        "service_size": svc_size,
        "services_off": svc_off,
        "sha": buf[0x24:0x54].split(b"\x00", 1)[0].decode("ascii", "replace"),
        "rev": buf[0x54:0x84].split(b"\x00", 1)[0].decode("ascii", "replace"),
        "services": svcs,
    }


def is_safe_cs35_vol_code(code: int) -> bool:
    """Mirror of `SiloAudio.isSafeCs35VolCode` (HPF_EN=1, aligned, <= 0 dB)."""
    if (code & ~0xBFF8) != 0 or (code & 0x8000) == 0:
        return False
    pcm = (code >> 3) & 0x7FF
    return pcm == 0x000 or (0x4CF <= pcm <= 0x7FF)


def is_safe_chime_vol_code(code: int) -> bool:
    """Mirror of `SiloAudio.isSafeChimeVolCode` (strictly muted 0xA678 through -24 dB 0xBA00)."""
    if not is_safe_cs35_vol_code(code):
        return False
    pcm = (code >> 3) & 0x7FF
    return 0x4CF <= pcm <= 0x740


# Verified verbatim from live FDT aoc@17000000 mboxes (384 B, 48 pairs) + mailbox-wc.ko:
AOC_MBOX_INST0_BASE = 0x15200000  # irq_index 0..15 (control/debug iq=0, logging iq=10)
AOC_MBOX_INST1_BASE = 0x15220000  # irq_index 16..31 (audio_output/input_control iq=16, rtp_tx iq=30)
AOC_MBOX_INST2_BASE = 0x15240000  # irq_index 32..47 (unused)
AOC_MBOX_INTGR0_OFF = 0x20
AOC_MBOX_INTCR1_OFF = 0x44
AOC_MBOX_INTSR1_OFF = 0x4C


def aoc_mbox_base_for_irq(irq_idx: int) -> int:
    """Mirror of `SiloMic.aocMboxBaseForIrqPure` (verbatim FDT `aoc@17000000`)."""
    if 0 <= irq_idx < 16:
        return AOC_MBOX_INST0_BASE
    if 16 <= irq_idx < 32:
        return AOC_MBOX_INST1_BASE
    if 32 <= irq_idx < 48:
        return AOC_MBOX_INST2_BASE
    return 0


def decode_zuma_chipid(r00: int, r10: int) -> int:
    """Mirror of `SiloMic.decodeZumaChipIdPure` (masked r00/r10 only; never reads lot_id +0x04)."""
    v0 = r00 & 0xFFFFFFFF
    v1 = r10 & 0xFFFFFFFF
    prod_id = v0 & 0xFFFFF000
    soc_type = v0 & 0xFF
    if prod_id == 0x09855000:
        soc_type |= (v1 >> 20) & 0x0F
    rev = ((v0 & 0x0F) << 4) | ((v1 >> 16) & 0x0F)
    pkg_ver = (v1 >> 24) & 0x03
    return (prod_id << 32) | (pkg_ver << 16) | (soc_type << 8) | rev


def align_drop_even(diff: int, ring_sz: int) -> int:
    """Mirror of `SiloMic.alignDropEven` (preserves 2-byte PCM16 alignment on overflow drop)."""
    if diff > ring_sz:
        raw = diff - ring_sz
        return raw + 1 if (raw & 1) else raw
    return 0


def div6_s16(sum6: int) -> int:
    """Mirror of `SiloMic.div6S16Pure` (exact shift-add *10923>>16 over [-196608, 196602])."""
    neg = sum6 < 0
    mag = -sum6 if neg else sum6
    q = (mag * 10923) >> 16
    s = -q if neg else q
    return max(-32768, min(32767, s)) & 0xFFFF


def _sign_ext_s16(s16: int) -> int:
    v = s16 & 0xFFFF
    return v - 0x10000 if (v & 0x8000) else v


def interp6_s16(prev_s16: int, cur_s16: int, k: int) -> int:
    """Mirror of `SiloMic.interp6S16Pure` (exact shift-add *0x2AAAB>>20 trunc-toward-zero)."""
    p = _sign_ext_s16(prev_s16)
    c = _sign_ext_s16(cur_s16)
    prod = (c - p) * (k + 1)
    neg = prod < 0
    mag = -prod if neg else prod
    q = (mag * 0x2AAAB) >> 20
    s = p + (-q if neg else q)
    return max(-32768, min(32767, s)) & 0xFFFF


def upsample_8k_mono_to_48k_stereo(samples_s16: list[int], prev_sample: int = 0) -> list[int]:
    """Mirror of `SiloMic.aocPcm16Upsample8kMonoTo48kStereo` (`1..40` mono -> `12*n` L=R stereo)."""
    if not (1 <= len(samples_s16) <= 40):
        return []
    out: list[int] = []
    prev = _sign_ext_s16(prev_sample)
    for cur_raw in samples_s16:
        cur = _sign_ext_s16(cur_raw)
        for k in range(6):
            y = interp6_s16(prev, cur, k)
            out.append(y)
            out.append(y)
        prev = cur
    return out


def aoc_needs_doorbell(flags: int) -> bool:
    """Mirror of `SiloMic.aocNeedsDoorbellPure` (`aoc_core.ko:0x8f78..0x8fa4`)."""
    return (flags & 0x01070000) != 0x00010000


def build_aoc_cmd_hdr(seq: int, total_sz: int, cmd_id: int) -> bytes:
    return struct.pack("<BBHI", 0, seq & 0xFF, total_sz & 0xFFFF, cmd_id & 0xFFFFFFFF)


def build_aoc_pb_set_params1(seq: int, ref_rate_hz: int, ch: int, bits: int, rate_code: int, stream_id: int, fmt_extra: int = 0) -> bytes:
    bd = {8: 0, 16: 1, 24: 2, 32: 3}[bits]
    return build_aoc_cmd_hdr(seq, 28, 0x00CE) + struct.pack(
        "<IIIBBBBBBBB", 0, ref_rate_hz or 48000, 0, ch, bd, rate_code, 1, 0, stream_id, 1, fmt_extra
    )


def build_aoc_cap_set_params1(seq: int, ch: int, bits: int, rate_code: int, mic_mask: int, packed_mics: int, proc_flag: int = 0) -> bytes:
    if not (1 <= ch <= 4):
        raise ValueError(f"invalid capture channels: {ch}")
    bd = {8: 0, 16: 1, 24: 3, 32: 3}[bits]  # differs from playback for 24-bit!
    return build_aoc_cmd_hdr(seq, 22, 0x00E0) + struct.pack(
        "<BBBBBBHIBB", ch, bd, rate_code, 1, 0, mic_mask, 0x040A, packed_mics & 0xFFFFFFFF, rate_code, proc_flag
    )


def build_aoc_path_bind(seq: int, src_id: int, sink_id: int, enable: int) -> bytes:
    return build_aoc_cmd_hdr(seq, 11, 0x010F) + struct.pack("<BBB", src_id, sink_id, 1 if enable else 0)


def clamp_i32(val: int, min_val: int, max_val: int) -> int:
    """Mirror of `SiloMic.clampI32Pure` (returns signed 32-bit two's-complement u32)."""
    v = val & 0xFFFFFFFF
    if v & 0x80000000:
        s = v - 0x100000000
    else:
        s = v
    s = max(min_val, min(max_val, s))
    return s & 0xFFFFFFFF


def build_aoc_mic_hw_gain(seq: int, low_power: int, gain_cb: int) -> bytes:
    cmd = 0x00FE if low_power else 0x00FD
    return build_aoc_cmd_hdr(seq, 12, cmd) + struct.pack("<I", clamp_i32(gain_cb, -720, 240))


def build_aoc_mic_dc_blocker(seq: int, enable: int) -> bytes:
    return build_aoc_cmd_hdr(seq, 9, 0x00FC) + struct.pack("<B", 1 if enable else 0)


def build_aoc_incall_mic_gain(seq: int, enable: int, gain_db: int) -> bytes:
    return build_aoc_cmd_hdr(seq, 18, 0x00D1) + struct.pack(
        "<BBII", 0x13, 0x1E if enable else 0x00, 0x10, clamp_i32(gain_db, -300, 30)
    )


def build_aoc_sink_mode_get(seq: int, sink_id: int) -> bytes:
    if not (0 <= sink_id <= 4):
        return b""
    return build_aoc_cmd_hdr(seq, 10, 0x00EA) + struct.pack("<BB", sink_id, 0)


def build_aoc_mic_power_get(seq: int, mic_id: int) -> bytes:
    if not (0 <= mic_id <= 3):
        return b""
    return build_aoc_cmd_hdr(seq, 10, 0x00CD) + struct.pack("<BB", mic_id, 0)


def build_aoc_mic_power_set(seq: int, mic_id: int, enable: int) -> bytes:
    if not (0 <= mic_id <= 3):
        return b""
    return build_aoc_cmd_hdr(seq, 9, 0x00CB if enable else 0x00CC) + struct.pack("<B", mic_id)


def build_aoc_sink_ch_bitmap_get(seq: int) -> bytes:
    return build_aoc_cmd_hdr(seq, 18, 0x00F5) + b"\x00" * 10


def build_aoc_sink_resync(seq: int, sink_id: int) -> bytes:
    if not (0 <= sink_id <= 4):
        return b""
    return build_aoc_cmd_hdr(seq, 9, 0x00D8) + struct.pack("<B", sink_id)


def build_aoc_output_gain_set(seq: int, sink_id: int, ch: int, gain_u16: int) -> bytes:
    if not (0 <= sink_id <= 4):
        return b""
    return build_aoc_cmd_hdr(seq, 12, 0x00CC) + struct.pack("<BBH", sink_id, ch & 0xFF, gain_u16 & 0xFFFF)


def build_aoc_mic_hw_gain_get(seq: int, low_power: int) -> bytes:
    return build_aoc_cmd_hdr(seq, 12, 0x00F9 if low_power else 0x00F8) + b"\x00" * 4


def build_aoc_mic_clk_rate_get(seq: int) -> bytes:
    return build_aoc_cmd_hdr(seq, 12, 0x00F7) + b"\x00" * 4


def build_hwmgr_msg(state_cmd: int) -> int:
    """Verbatim gsa.ko:0x14b0 8-byte LE struct {u32 msg_cmd=1, u32 aoc_cmd} packed as u64."""
    sc = state_cmd & 0xFFFFFFFF
    if sc not in (AOC_CMD_START, AOC_CMD_SHUTDOWN):
        return 0
    return (sc << 32) | HWMGR_MSG_CMD_STATE


def parse_hwmgr_state_rsp(rsp: bytes):
    """Verbatim gsa.ko:0x14b0 12-byte LE rsp {u32 0x80000001, u32 err, u32 result}."""
    if len(rsp) != 12:
        return None
    rcmd, rerr, res = struct.unpack_from("<III", rsp, 0)
    if rcmd != (HWMGR_MSG_CMD_STATE | HWMGR_RSP_BIT) or rerr != 0:
        return None
    return res


def parse_hwmgr_unload_rsp(rsp: bytes) -> bool:
    """Verbatim gsa.ko:0x0b30 8-byte LE rsp {u32 0x80000002, u32 err}."""
    if len(rsp) != 8:
        return False
    rcmd, rerr = struct.unpack_from("<II", rsp, 0)
    return rcmd == (HWMGR_MSG_CMD_UNLOAD | HWMGR_RSP_BIT) and rerr == 0


def pcm16_tone_sample(phase_idx: int, freq_step: int) -> int:
    """Bit-exact mirror of `SiloMic.pcm16ToneSamplePure` (returns 16-bit two's-complement u16)."""
    p = ((phase_idx & 0xFFFF) * (freq_step & 0xFFFF)) & 0xFFFF
    q = p >> 14
    t = p & 0x3FFF
    if q == 0:
        s = t << 1
    elif q == 1:
        s = (0x3FFF - t) << 1
    elif q == 2:
        mag = t << 1
        s = 0 if mag == 0 else (-mag) & 0xFFFF
    else:
        mag = (0x3FFF - t) << 1
        s = 0 if mag == 0 else (-mag) & 0xFFFF
    return s & 0xFFFF


def is_s16_in_range(s: int) -> bool:
    if s < 0 or s > 0xFFFF:
        return False
    if s & 0x8000:
        return ((0x10000 - s) & 0xFFFF) <= 32768
    return s <= 32767


def is_valid_pcm_ring_slot(ring_phys: int, idx: int) -> bool:
    u64_max = (1 << 64) - 1
    word_off = ((idx & 0xFFFFFFFF) >> 1) << 2
    word_addr = (ring_phys + word_off) & u64_max
    return (
        (ring_phys & 3) == 0
        and ring_phys >= AOC_RESERVE_BASE
        and ring_phys + 4 <= AOC_RESERVE_END
        and word_addr >= ring_phys
        and (word_addr & 3) == 0
        and word_addr >= AOC_RESERVE_BASE
        and word_addr + 4 <= AOC_RESERVE_END
    )


def merge_pcm16_lane(cur: int, idx: int, sample: int) -> int:
    s16 = sample & 0xFFFF
    c32 = cur & 0xFFFFFFFF
    if (idx & 1) == 0:
        return (c32 & 0xFFFF0000) | s16
    return (c32 & 0x0000FFFF) | (s16 << 16)


def crc16_ccitt(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= (b << 8)
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def smic_encode(cmd: int, seq: int, payload: bytes = b"") -> bytes:
    if len(payload) > SMIC_MAX_PAYLOAD:
        raise ValueError(f"SMIC payload too large: {len(payload)}")
    hdr6 = struct.pack("<2sBBH", SMIC_MAGIC, cmd & 0xFF, seq & 0xFF, len(payload))
    crc = crc16_ccitt(hdr6 + payload)
    return hdr6 + struct.pack("<H", crc) + payload


def smic_decode(frame: bytes):
    if len(frame) < SMIC_HEADER_LEN:
        return None
    magic, cmd, seq, plen, rx_crc = struct.unpack_from("<2sBBHH", frame, 0)
    if magic != SMIC_MAGIC or len(frame) != SMIC_HEADER_LEN + plen:
        return None
    payload = frame[SMIC_HEADER_LEN:]
    if crc16_ccitt(frame[:6] + payload) != rx_crc:
        return None
    return cmd, seq, payload


def cic_decimate_word(pdm_word32: int, prev_state: int = 0):
    """Bit-exact Python mirror of `SiloMic.cicDecimateWordPure` (3rd-order CIC PDM->PCM)."""
    ones = bin(pdm_word32 & 0xFFFFFFFF).count("1")
    d = (ones * 2) - 32
    p1 = prev_state & 0xFFFF
    if p1 & 0x8000:
        p1 -= 0x10000
    p2 = (prev_state >> 16) & 0xFFFF
    if p2 & 0x8000:
        p2 -= 0x10000
    acc = d + (p1 * 2) + p2
    scaled = acc * 252
    pcm = max(-32768, min(32767, scaled))
    new_state = (((p1 & 0xFFFF) << 16) | (d & 0xFFFF)) & 0xFFFFFFFF
    return pcm, new_state


def pcm_peak_to_vu(peak_abs: int) -> int:
    thresholds = (1, 128, 256, 512, 1024, 2048, 3072, 4608, 6144, 8192, 11264, 14336, 18432, 23552, 28672)
    vu = 0
    for t in thresholds:
        if peak_abs >= t:
            vu += 1
    return vu


def pcm16_to_ulaw(sample_s16: int) -> int:
    """Bit-exact ITU-T G.711 u-law encoder matching `SiloMic.pcm16ToUlawPure`."""
    r = sample_s16 & 0xFFFF
    neg = (r & 0x8000) != 0
    sign = 0x80 if neg else 0x00
    mag = ((0x10000 - r) & 0xFFFF) if neg else r
    if mag > 32635:
        mag = 32635
    biased = mag + 132
    exp = 0
    for e, th in ((7, 16384), (6, 8192), (5, 4096), (4, 2048), (3, 1024), (2, 512), (1, 256)):
        if biased >= th:
            exp = e
            break
    mant = (biased >> (exp + 3)) & 0x0F
    return (sign | (exp << 4) | mant) ^ 0xFF


def decode_probe_ack(payload: bytes) -> dict:
    if len(payload) < 16:
        raise ValueError(f"short probe ACK ({len(payload)} B)")
    rails_w, aoc_w = struct.unpack_from("<QQ", payload, 0)
    return {
        "rails_ok": (rails_w >> 63) & 1,
        "en_mask": (rails_w >> 56) & 0x7,
        "s2mpg15_id": (rails_w >> 48) & 0xFF,
        "l20m_dmic1": rails_w & 0xFF,
        "l19s_dmic3": (rails_w >> 8) & 0xFF,
        "l20s_dmic2": (rails_w >> 16) & 0xFF,
        "pd_aoc_on": (aoc_w >> 63) & 1,
        "pcu_ok": (aoc_w >> 62) & 1,
        "aoc_req": (aoc_w >> 40) & 0xFFFF,
        "pd_aoc_status": (aoc_w >> 32) & 0xFF,
        "pcu_rev": aoc_w & 0xFFFFFFFF,
    }


def write_pcm16_wav(path: str, pcm_bytes: bytes, sample_rate: int = 16000) -> None:
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        wf.writeframes(pcm_bytes)


class SiloUsbMicLink:
    """Zero-pip-dependency macOS libusb-1.0 bulk link to Silo EL2 (18d1:5110)."""

    def __init__(self):
        self.lib = self._load_libusb()
        self.ctx = ctypes.c_void_p()
        rc = self.lib.libusb_init(ctypes.byref(self.ctx))
        if rc != 0:
            raise RuntimeError(f"libusb_init failed: {rc}")
        self.lib.libusb_open_device_with_vid_pid.restype = ctypes.c_void_p
        self.handle = self.lib.libusb_open_device_with_vid_pid(self.ctx, VID, PID)
        if not self.handle:
            self.lib.libusb_exit(self.ctx)
            raise RuntimeError(f"Silo EL2 USB device {VID:04x}:{PID:04x} not found")
        rc = self.lib.libusb_claim_interface(ctypes.c_void_p(self.handle), 0)
        if rc != 0:
            self.close()
            raise RuntimeError(f"libusb_claim_interface failed: {rc}")
        self.seq = 1

    @staticmethod
    def _load_libusb():
        for cand in (
            "/opt/homebrew/lib/libusb-1.0.dylib",
            "/usr/local/lib/libusb-1.0.dylib",
            "libusb-1.0.dylib",
            "libusb-1.0.so.0",
        ):
            if os.path.exists(cand) or "/" not in cand:
                try:
                    return ctypes.CDLL(cand)
                except OSError:
                    pass
        raise RuntimeError("libusb-1.0 not found (install via `brew install libusb`)")

    def close(self):
        if getattr(self, "handle", None):
            self.lib.libusb_release_interface(ctypes.c_void_p(self.handle), 0)
            self.lib.libusb_close(ctypes.c_void_p(self.handle))
            self.handle = None
        if getattr(self, "ctx", None):
            self.lib.libusb_exit(self.ctx)
            self.ctx = None

    def xfer(self, cmd: int, payload: bytes = b"", timeout_ms: int = 1500):
        seq = self.seq & 0xFF
        self.seq = (self.seq + 1) & 0xFF
        pkt = smic_encode(cmd, seq, payload)
        out_buf = (ctypes.c_ubyte * len(pkt)).from_buffer_copy(pkt)
        xferred = ctypes.c_int(0)
        rc = self.lib.libusb_bulk_transfer(
            ctypes.c_void_p(self.handle), EP_OUT, out_buf, len(pkt), ctypes.byref(xferred), timeout_ms
        )
        if rc != 0:
            raise RuntimeError(f"USB bulk OUT error {rc}")
        in_buf = (ctypes.c_ubyte * 512)()
        deadline = time.monotonic() + (timeout_ms / 1000.0)
        acc = bytearray()
        while time.monotonic() < deadline:
            rx_n = ctypes.c_int(0)
            rc = self.lib.libusb_bulk_transfer(
                ctypes.c_void_p(self.handle), EP_IN, in_buf, 512, ctypes.byref(rx_n), 250
            )
            if rc == 0 and rx_n.value > 0:
                acc.extend(bytes(in_buf[: rx_n.value]))
                idx = acc.find(SMIC_MAGIC)
                if idx >= 0 and len(acc) >= idx + SMIC_HEADER_LEN:
                    _, rcmd, rseq, rplen, _ = struct.unpack_from("<2sBBHH", acc, idx)
                    if rplen > SMIC_MAX_PAYLOAD:
                        del acc[: idx + 2]
                        continue
                    if len(acc) >= idx + SMIC_HEADER_LEN + rplen:
                        dec = smic_decode(bytes(acc[idx : idx + SMIC_HEADER_LEN + rplen]))
                        if dec and dec[1] == seq:
                            return dec
                        del acc[: idx + 2]
        raise TimeoutError(f"Timed out waiting for SMIC ACK (cmd={cmd}, seq={seq})")


FIR19_TAPS = (-2, -2, 0, 8, 25, 53, 87, 120, 145, 156, 145, 120, 87, 53, 25, 8, 0, -2, -2)


def fir19_step_s16(window19: list[int]) -> int:
    """Mirror of `SiloMic.fir19StepPure` (19-tap symmetric Hamming LPF, sum=1024)."""
    assert len(window19) == 19
    acc = 0
    for tap, sample in zip(FIR19_TAPS, window19):
        acc += tap * _sign_ext_s16(sample)
    neg = acc < 0
    mag = -acc if neg else acc
    q = (mag + 512) >> 10
    s = -q if neg else q
    return max(-32768, min(32767, s)) & 0xFFFF


def decimate_48k_to_8k_fir(samples48: list[int], out_samples: int) -> list[int]:
    """Mirror of `SiloMic.aocPcm16Decimate48kTo8kFir` (reads `6*out_samples + 18` samples)."""
    if out_samples <= 0 or out_samples > 80:
        return []
    need = 6 * out_samples + 18
    if len(samples48) < need:
        raise ValueError(f"need {need} samples, got {len(samples48)}")
    return [fir19_step_s16(samples48[i * 6 : i * 6 + 19]) for i in range(out_samples)]


def run_self_test() -> int:
    # 1. CRC-16-CCITT canonical vector & protocol magic disjointness
    assert crc16_ccitt(b"123456789") == 0x29B1
    assert SMIC_MAGIC not in OTHER_MAGICS
    print("  [PASS 1/22] SMIC CRC-16-CCITT ('123456789'==0x29B1) & magic 'MC' disjointness")

    # 2. SMIC framing round-trip & 1-bit CRC rejection
    pkt = smic_encode(MC_CMD_CAPTURE_PCM, 42, struct.pack("<I", 160))
    dec = smic_decode(pkt)
    assert dec == (MC_CMD_CAPTURE_PCM, 42, struct.pack("<I", 160))
    bad = bytearray(pkt)
    bad[-1] ^= 1
    assert smic_decode(bytes(bad)) is None
    print("  [PASS 2/22] SMIC framing encode/decode & 1-bit CRC corruption rejection")

    # 3. 3rd-order CIC PDM-to-PCM decimator parity with SiloMic.lean
    pcm_sil, _ = cic_decimate_word(0xAAAAAAAA, 0)
    assert pcm_sil == 0
    st = 0
    for _ in range(3):
        pcm_pos, st = cic_decimate_word(0xFFFFFFFF, st)
    assert pcm_pos == 32256
    st = 0
    for _ in range(3):
        pcm_neg, st = cic_decimate_word(0x00000000, st)
    assert pcm_neg == -32256
    print("  [PASS 3/22] 3rd-order CIC PDM decimator parity (silence=0, +FS=32256, -FS=-32256)")

    # 4. VU meter & ITU-T G.711 u-law parity with SiloMic.lean
    assert pcm_peak_to_vu(0) == 0 and pcm_peak_to_vu(4000) == 7 and pcm_peak_to_vu(32767) == 15
    assert pcm16_to_ulaw(0) == 0xFF and pcm16_to_ulaw(32767) == 0x80 and pcm16_to_ulaw(-32768) == 0x00
    print("  [PASS 4/22] Audio VU bar (0..15) & ITU-T G.711 u-law bit-exact parity")

    # 5. Probe ACK decoder (DMIC1/2/3 PMIC rails + pd_aoc status)
    rails_w = (1 << 63) | (7 << 56) | (0x15 << 48) | (0xEE << 16) | (0xEE << 8) | 0xEE
    aoc_w = (0 << 63) | (0x0001 << 40) | (0x00 << 32)
    info = decode_probe_ack(struct.pack("<QQ", rails_w, aoc_w))
    assert info["rails_ok"] == 1 and info["en_mask"] == 7 and info["pd_aoc_on"] == 0
    print("  [PASS 5/22] DMIC1/2/3 rail + pd_aoc probe ACK decoding")

    # 6. 16-bit mono PCM WAV writer round-trip
    with tempfile.NamedTemporaryFile(suffix=".wav", delete=False) as tf:
        wav_path = tf.name
    try:
        samples = struct.pack("<4h", 0, 16384, -16384, 0)
        write_pcm16_wav(wav_path, samples, 16000)
        with wave.open(wav_path, "rb") as wf:
            assert wf.getnchannels() == 1 and wf.getsampwidth() == 2 and wf.getframerate() == 16000
            assert wf.readframes(4) == samples
    finally:
        if os.path.exists(wav_path):
            os.remove(wav_path)
    print("  [PASS 6/22] 16-bit mono 16 kHz PCM WAV export round-trip")

    # 7. aoc_reserve firmware bounds & 4 KiB alignment checks
    assert is_valid_aoc_fw_image(0x94000000, 0x1020)
    assert is_valid_aoc_fw_image(0x94000000, 0x03000000)
    assert is_valid_aoc_fw_image(0x96FFE000, 0x2000)
    assert not is_valid_aoc_fw_image(0x94000000, 0x101F)
    assert not is_valid_aoc_fw_image(0x94000000, 0x03000001)
    assert not is_valid_aoc_fw_image(0x96FFF000, 0x1020)
    assert not is_valid_aoc_fw_image(0x94000004, 0x2000)
    assert not is_valid_aoc_fw_image(0x80080000, 0x2000)
    assert not is_valid_aoc_fw_image(0x93FFF000, 0x2000)
    assert not is_valid_aoc_fw_image(0x97000000, 0x2000)
    assert not is_valid_aoc_fw_image(0xFFFFFFFFFFFFF000, 0x2000)
    print("  [PASS 7/22] aoc_reserve firmware bounds, 4 KiB alignment & wrap rejection")

    # 8. GSA AoC command safety allowlist & structured return encoding
    for bad_cmd in (60, 61, 70, 92, 3, 0):
        assert not is_allowed_aoc_gsa_cmd(bad_cmd)
    assert is_allowed_aoc_gsa_cmd(GSA_CMD_LOAD_AOC_FW_IMG)
    ok_w = pack_gsa_aoc_ret(True, 0, 0x8000005A, 0)
    assert ok_w == 0x80008000005A0000
    assert unpack_gsa_aoc_ret(ok_w) == {"ok": 1, "err": 0, "rsp_cmd": 0x8000005A, "reason": 0}
    err_w = pack_gsa_aoc_ret(False, 0x07, 0x8000005A, 0x0006)
    assert err_w == 0x00078000005A0006
    assert unpack_gsa_aoc_ret(err_w) == {"ok": 0, "err": 7, "rsp_cmd": 0x8000005A, "reason": 6}
    print("  [PASS 8/22] GSA AoC command allowlist (blocks 60/61/70/92) & return word pack/unpack")

    # 9. Verbatim gsa.ko Trusty hwmgr command/response encoding
    assert build_hwmgr_msg(AOC_CMD_START) == 0x0000000100000001
    assert build_hwmgr_msg(AOC_CMD_SHUTDOWN) == 0x0000000400000001
    assert struct.pack("<Q", build_hwmgr_msg(AOC_CMD_START)) == struct.pack("<II", 1, 1)
    assert struct.pack("<Q", build_hwmgr_msg(AOC_CMD_SHUTDOWN)) == struct.pack("<II", 1, 4)
    assert build_hwmgr_msg(0) == 0 and build_hwmgr_msg(2) == 0 and build_hwmgr_msg(0xFFFFFFFF) == 0
    assert parse_hwmgr_state_rsp(struct.pack("<III", 0x80000001, 0, 1)) == 1
    assert parse_hwmgr_state_rsp(struct.pack("<III", 0x80000001, 5, 1)) is None
    assert parse_hwmgr_state_rsp(struct.pack("<II", 0x80000001, 0)) is None
    assert parse_hwmgr_unload_rsp(struct.pack("<II", 0x80000002, 0))
    assert not parse_hwmgr_unload_rsp(struct.pack("<II", 0x80000002, 5))
    assert not parse_hwmgr_unload_rsp(struct.pack("<II", 0x80000001, 0))
    print("  [PASS 9/22] Verbatim gsa.ko Trusty hwmgr START/SHUTDOWN/UNLOAD codec")

    # 10. PCM16 triangle tone generator clamping & ring write bounds/RMW lane merge
    assert pcm16_tone_sample(0, 4096) == 0
    assert pcm16_tone_sample(123, 0) == 0
    assert pcm16_tone_sample(1, 16383) == 0x7FFE
    assert pcm16_tone_sample(1, 16384) == 0x7FFE
    assert pcm16_tone_sample(1, 32767) == 0
    assert pcm16_tone_sample(1, 32768) == 0
    assert pcm16_tone_sample(1, 49151) == 0x8002
    assert pcm16_tone_sample(1, 49152) == 0x8002
    assert pcm16_tone_sample(1, 65535) == 0
    for i in range(16):
        assert is_s16_in_range(pcm16_tone_sample(i, 4096))
    assert is_s16_in_range(pcm16_tone_sample(0xFFFFFFFF, 0xFFFFFFFF))
    assert is_valid_pcm_ring_slot(0x94000000, 0)
    assert is_valid_pcm_ring_slot(0x96FFFFFC, 0)
    assert is_valid_pcm_ring_slot(0x96FFFFFC, 1)
    assert not is_valid_pcm_ring_slot(0x96FFFFFC, 2)
    assert is_valid_pcm_ring_slot(0x94000000, 0x017FFFFF)
    assert not is_valid_pcm_ring_slot(0x94000000, 0x01800000)
    assert not is_valid_pcm_ring_slot(0x80080000, 0)
    assert not is_valid_pcm_ring_slot(0x94000002, 0)
    assert merge_pcm16_lane(0x12345678, 0, 0xABCD) == 0x1234ABCD
    assert merge_pcm16_lane(0x12345678, 1, 0xABCD) == 0xABCD5678
    print("  [PASS 10/22] PCM16 triangle tone clamping & aoc_reserve ring RMW helpers")

    # 11. aoc.bin superbin header parser (synthetic + matches komodo 15231849-polygon layout)
    syn = bytearray(0x1100)
    struct.pack_into("<IIII", syn, 0x400, AOC_AUTH_MAGIC, 2, 0, 0x01BB9AC0)
    struct.pack_into("<IIIIIIII", syn, 0x1000, AOC_SUPERBIN_MAGIC, 1, 0, 0x01C00000, 0, 0x98000000, 0x1000, 0x7000)
    struct.pack_into("<I", syn, 0x1070, 0xC000)
    sb = parse_aoc_superbin_info(bytes(syn))
    assert sb["ver"] == 1 and sb["dram_size"] == 0x01C00000 and sb["info_off"] == 0xC000
    assert sb["packed"] == 0x810001C00000C000
    print("  [PASS 11/22] aoc.bin auth+superbin header parsing & bounds check")

    # 12. Verified snd-soc-cs35l41.ko clock & safe volume guard parity
    assert CS35_GLOBAL_FS[48000] == 0x03 and CS35_GLOBAL_FS[16000] == 0x12 and CS35_GLOBAL_FS[8000] == 0x11
    assert CS35_PLL_BCLK[3072000] == 0x0430 and CS35_PLL_BCLK[6144000] == 0x0510
    for ok_v in (CS35_VOL_MUTE, CS35_VOL_NEG24DB, CS35_VOL_NEG12DB, CS35_VOL_NEG6DB, CS35_VOL_0DB):
        assert is_safe_cs35_vol_code(ok_v)
    for bad_v in (0x8008, 0x0200, 0xA679, 0x1A678, 0x0000):
        assert not is_safe_cs35_vol_code(bad_v)
    print("  [PASS 12/22] CS35L41 GLOBAL_FS/PLL/safe-volume guard parity")

    # 13. Verbatim 22-entry aoc_pass_fw_information TLV table & DMA-buf heap VA layout
    assert aoc_heap_va(0x94000000, 0x03000000, 0) == 0x9AC00000
    assert aoc_heap_va(0x94000000, 0x03000000, 1) == 0x9ABFC000
    assert aoc_heap_va(0x94000000, 0x03000000, 2) == 0x9ABEC000
    assert aoc_heap_va(0x94000000, 0x00413FFF, 0) == 0
    tlv = build_aoc_param_tlv22()
    assert len(tlv) == 276
    magic, cnt, tot = struct.unpack_from("<III", tlv, 0)
    assert (magic, cnt, tot) == (AOC_PARAM_MAGIC, 22, 276)
    entries = [struct.unpack_from("<III", tlv, 12 + 12 * i) for i in range(22)]
    assert tuple(e[0] for e in entries) == AOC_TLV22_KEYS
    assert all(e[1] == 4 for e in entries)
    assert entries[5][2] == 0x9AC00000 and entries[6][2] == 0x00400000
    assert entries[7][2] == 0x9ABFC000 and entries[8][2] == 0x00004000
    assert entries[9][2] == 0x9ABEC000 and entries[10][2] == 0x00010000
    assert entries[11][2] == 1 and entries[15][2] == AOC_DEFAULT_RAND_SEED
    assert 0x1004 not in AOC_TLV22_KEYS
    print("  [PASS 13/22] Verbatim aoc_core.ko 22-TLV table (276 B) & heap VA layout")

    # 14. Verbatim aoc_control_block parser (synthetic + ready magic 0xA0C00A0C)
    cb = bytearray(0xC0 + 2 * 0x5C)
    struct.pack_into("<9I", cb, 0, AOC_CONTROL_MAGIC, 0, 0x00041A53, 0, 0, 0, 2, 0x5C, 0xC0)
    cb[0xC0 : 0xC0 + 7] = b"control"
    cb[0xC0 + 0x5C : 0xC0 + 0x5C + 15] = b"audio_playback0"
    struct.pack_into("<I", cb, 0xC0 + 0x5C + 0x20, 0x00A10000)
    struct.pack_into("<II", cb, 0xC0 + 0x5C + 0x40, 0x15C000, 0x3C00)
    parsed = parse_aoc_control_block(bytes(cb))
    assert parsed["ready"] and parsed["service_count"] == 2 and parsed["services"][1]["name"] == "audio_playback0"
    assert parsed["services"][1]["d1"][0] == 0x15C000 and parsed["services"][1]["d1"][1] == 0x3C00
    print("  [PASS 14/22] Verbatim aoc_control_block (0xA0C00A0C) & service descriptor parser")

    # 15. Wave 4 CS35L41 chime volume cap (<= -24 dB 0xBA00) & doorbell rule
    assert is_safe_chime_vol_code(CS35_VOL_MUTE) and is_safe_chime_vol_code(CS35_VOL_NEG24DB)
    for loud in (CS35_VOL_NEG12DB, CS35_VOL_NEG6DB, CS35_VOL_0DB, 0x8008, 0x0200):
        assert not is_safe_chime_vol_code(loud)
    assert aoc_needs_doorbell(0x00000000) and aoc_needs_doorbell(0x00800000) and aoc_needs_doorbell(0x01F10000)
    assert not aoc_needs_doorbell(0x00A10000) and not aoc_needs_doorbell(0x00B10000)
    print("  [PASS 15/22] CS35L41 chime <= -24 dB guard & AoC doorbell mask rule")

    # 16. Wave 4 ALSA command wire parity (0x00CE vs 0x00E0 24-bit code diff, 0x010F bind)
    pb1 = build_aoc_pb_set_params1(7, 48000, 2, 24, 5, 0)
    assert len(pb1) == 28 and pb1[21] == 2 and struct.unpack_from("<I", pb1, 4)[0] == 0x00CE
    cap1 = build_aoc_cap_set_params1(9, 2, 24, 5, 0x07, 0xFF020100)
    assert len(cap1) == 22 and cap1[9] == 3 and struct.unpack_from("<HI", cap1, 14) == (0x040A, 0xFF020100)
    pb_bind = build_aoc_path_bind(2, 1, 0, 1)
    assert len(pb_bind) == 11 and pb_bind[8:] == b"\x01\x00\x01"
    print("  [PASS 16/22] Verbatim AOC_IPC_SPEC.md ALSA cmd wire builders (0x00CE/0x00E0/0x010F)")

    # 17. Wave 5 FDT-verified mailbox-wc controller mapping (0x15200000/0x15220000/0x15240000)
    assert aoc_mbox_base_for_irq(0) == 0x15200000 and aoc_mbox_base_for_irq(15) == 0x15200000
    assert aoc_mbox_base_for_irq(16) == 0x15220000 and aoc_mbox_base_for_irq(30) == 0x15220000
    assert aoc_mbox_base_for_irq(32) == 0x15240000 and aoc_mbox_base_for_irq(48) == 0
    assert aoc_mbox_base_for_irq(16) != 0x154B0000  # aoc_req is NOT a mailbox controller
    print("  [PASS 17/22] FDT-verified mailbox-wc base mapping (iq 0..47 -> 0x1520/22/240000)")

    # 18. Wave 7 VoIP PCM16 frame alignment, 48k->8k shift-add div6 & masked Zuma CHIPID decoder
    assert decode_zuma_chipid(0x09855012, 0x01230000) == 0x0985500000011223
    assert decode_zuma_chipid(0x09875021, 0x02F40000) == 0x0987500000022114
    assert align_drop_even(1024, 1024) == 0 and align_drop_even(1025, 1024) == 2
    assert div6_s16(0) == 0 and div6_s16(6 * 1234) == 1234
    assert div6_s16(6 * 32767) == 0x7FFF and div6_s16(6 * -32768) == 0x8000
    print("  [PASS 18/22] Wave 7 PCM16 align/div6 (48k<->8k) & masked Zuma CHIPID decoder")

    # 19. Wave 8 Phase 5/6 AoC mic HW gain (0x00FD/0x00FE [-720,+240]), DC blocker (0x00FC) & incall gain ([-300,+30])
    mg = build_aoc_mic_hw_gain(5, 0, 180)
    assert len(mg) == 12 and struct.unpack_from("<II", mg, 4) == (0x00FD, 180)
    mg_hi = build_aoc_mic_hw_gain(5, 0, 1800)
    assert struct.unpack_from("<II", mg_hi, 4) == (0x00FD, 240)
    mg_lp = build_aoc_mic_hw_gain(6, 1, -2400)
    assert len(mg_lp) == 12 and struct.unpack_from("<Ii", mg_lp, 4) == (0x00FE, -720)
    dc = build_aoc_mic_dc_blocker(7, 1)
    assert len(dc) == 9 and dc[4:] == b"\xfc\x00\x00\x00\x01"
    icg = build_aoc_incall_mic_gain(8, 1, 12)
    assert len(icg) == 18 and struct.unpack_from("<IBBII", icg, 4) == (0x00D1, 0x13, 0x1E, 0x10, 12)
    icg_hi = build_aoc_incall_mic_gain(8, 1, 40)
    assert struct.unpack_from("<IBBII", icg_hi, 4) == (0x00D1, 0x13, 0x1E, 0x10, 30)
    icg_cl = build_aoc_incall_mic_gain(9, 0, -500)
    assert len(icg_cl) == 18 and struct.unpack_from("<IBBIi", icg_cl, 4) == (0x00D1, 0x13, 0x00, 0x10, -300)
    print("  [PASS 19/22] Wave 8 Phase 6 verbatim gain/DC blocker parity (0x00FD/FE [-720,+240], 0x00D1 [-300,+30])")

    # 20. Wave 8 Phase 6 sink_mode_get (0x00EA), mic_power_get (0x00CD), mic_power_set (0x00CB/0x00CC)
    smg = build_aoc_sink_mode_get(10, 0)
    assert len(smg) == 10 and smg == b"\x00\x0a\x0a\x00\xea\x00\x00\x00\x00\x00"
    assert build_aoc_sink_mode_get(10, 5) == b""
    mpg = build_aoc_mic_power_get(11, 2)
    assert len(mpg) == 10 and mpg == b"\x00\x0b\x0a\x00\xcd\x00\x00\x00\x02\x00"
    assert build_aoc_mic_power_get(11, 4) == b""
    mpon = build_aoc_mic_power_set(12, 1, 1)
    assert len(mpon) == 9 and mpon == b"\x00\x0c\x09\x00\xcb\x00\x00\x00\x01"
    mpoff = build_aoc_mic_power_set(13, 3, 0)
    assert len(mpoff) == 9 and mpoff == b"\x00\x0d\x09\x00\xcc\x00\x00\x00\x03"
    assert build_aoc_mic_power_set(13, 4, 1) == b""
    print("  [PASS 20/22] Wave 8 Phase 6 sink_mode_get (0x00EA) & mic_power get/set (0x00CD/CB/CC)")

    # 21. Wave 8 Phase 7 AoC output/mic probes & cmds (0x00F5/0x00D8/0x00CC/0x00F8/0x00F9/0x00F7) + 750 Hz tone
    assert build_aoc_sink_ch_bitmap_get(14) == b"\x00\x0e\x12\x00\xf5\x00\x00\x00" + b"\x00" * 10
    assert build_aoc_sink_resync(15, 0) == b"\x00\x0f\x09\x00\xd8\x00\x00\x00\x00"
    assert build_aoc_sink_resync(15, 5) == b""
    og = build_aoc_output_gain_set(16, 0, 1, 0x0123)
    assert len(og) == 12 and og == b"\x00\x10\x0c\x00\xcc\x00\x00\x00\x00\x01\x23\x01"
    assert build_aoc_output_gain_set(16, 5, 0, 0) == b""
    assert build_aoc_mic_hw_gain_get(17, 0) == b"\x00\x11\x0c\x00\xf8\x00\x00\x00\x00\x00\x00\x00"
    assert build_aoc_mic_hw_gain_get(18, 1) == b"\x00\x12\x0c\x00\xf9\x00\x00\x00\x00\x00\x00\x00"
    assert build_aoc_mic_clk_rate_get(19) == b"\x00\x13\x0c\x00\xf7\x00\x00\x00\x00\x00\x00\x00"
    assert pcm16_tone_sample(16, 1024) == 0x7FFE and pcm16_tone_sample(48, 1024) == 0x8002
    print("  [PASS 21/22] Wave 8 Phase 7 output/mic probes & cmds (0x00F5/D8/CC/F8/F9/F7) + 750 Hz")

    # 22. Wave 8 Phase 8 linear-interpolating 8 kHz mono -> 48 kHz 2-ch stereo upsampler
    assert upsample_8k_mono_to_48k_stereo([], 0) == []
    assert upsample_8k_mono_to_48k_stereo([0] * 41, 0) == []
    u_pos = upsample_8k_mono_to_48k_stereo([600], 0)
    assert u_pos == [100, 100, 200, 200, 300, 300, 400, 400, 500, 500, 600, 600]
    u_neg = upsample_8k_mono_to_48k_stereo([600], -600)
    assert u_neg == [0xFE70, 0xFE70, 0xFF38, 0xFF38, 0, 0, 200, 200, 400, 400, 600, 600]
    assert interp6_s16(-32768, 32767, 5) == 0x7FFF and interp6_s16(32767, -32768, 5) == 0x8000
    assert interp6_s16(-32768, 32767, 0) == 0xAAAA
    assert len(upsample_8k_mono_to_48k_stereo([0] * 40, 0)) == 480
    print("  [PASS 22/23] Wave 8 Phase 8 8k mono -> 48k stereo linear upsampler (<= 960 B)")

    # 23. 19-tap Hamming FIR anti-aliasing decimator (48 kHz -> 8 kHz)
    import math as _math
    assert sum(FIR19_TAPS) == 1024 and FIR19_TAPS == FIR19_TAPS[::-1]
    for dc in (0, 1000, -1000, 32767, -32768):
        assert fir19_step_s16([dc] * 19) == (dc & 0xFFFF)
    assert fir19_step_s16([0] * 9 + [1024] + [0] * 9) == 156
    assert fir19_step_s16([1024] + [0] * 18) == ((-2) & 0xFFFF)
    assert decimate_48k_to_8k_fir([], 0) == []
    assert decimate_48k_to_8k_fir([0] * 500, 81) == []
    def _rms_tone(freq_hz: float) -> float:
        n_in = 6 * 80 + 18
        sig = [int(round(16000.0 * _math.sin(2.0 * _math.pi * freq_hz * i / 48000.0))) for i in range(n_in)]
        out = [_sign_ext_s16(v) for v in decimate_48k_to_8k_fir(sig, 80)]
        return _math.sqrt(sum(v * v for v in out) / len(out))
    rms_1k = _rms_tone(1000.0)
    rms_8k = _rms_tone(8000.0)
    rms_12k = _rms_tone(12000.0)
    rej_8k = 20.0 * _math.log10(rms_1k / max(rms_8k, 1e-9))
    rej_12k = 20.0 * _math.log10(rms_1k / max(rms_12k, 1e-9))
    assert rej_8k >= 45.0, f"8 kHz alias rejection too low: {rej_8k:.1f} dB"
    assert rej_12k >= 45.0, f"12 kHz alias rejection too low: {rej_12k:.1f} dB"
    print(f"  [PASS 23/23] 19-tap FIR decimator unity DC & alias rejection (8k={rej_8k:.1f} dB, 12k={rej_12k:.1f} dB)")
    print("ALL 23/23 Silo Mic mic_ctl.py self-tests PASSED!")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Silo EL2 Pixel 9 Pro XL Microphone Controller (SMIC)")
    ap.add_argument("--self-test", action="store_true", help="Run offline SMIC/CIC/u-law/WAV self-tests")
    ap.add_argument("--probe", action="store_true", help="Probe DMIC1/2/3 PMIC rails & pd_aoc status")
    ap.add_argument("--rails-on", action="store_true", help="Enable L20M_DMIC1, L19S_DMIC3, L20S_DMIC2")
    ap.add_argument("--rails-off", action="store_true", help="Disable L20M_DMIC1, L19S_DMIC3, L20S_DMIC2")
    ap.add_argument("--capture-wav", metavar="OUT.WAV", help="Capture mono 16-bit PCM WAV from Silo Mic")
    ap.add_argument("--seconds", type=float, default=2.0, help="Capture duration in seconds (default: 2.0)")
    ap.add_argument("--rate", type=int, default=16000, help="PCM sample rate Hz (default: 16000)")
    ap.add_argument("--superbin-info", metavar="HEAD_AND_MID.BIN", help="Offline parse aoc.bin auth+superbin header")
    ap.add_argument("--ipc-info", metavar="AOC_IPC.BIN", help="Offline parse dumped 0x95C00000 aoc_control_block")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()
    if args.ipc_info:
        with open(args.ipc_info, "rb") as f:
            cb = parse_aoc_control_block(f.read())
        print(f"aoc_control: magic=0x{cb['magic']:08x} ready={cb['ready']} ver=0x{cb['version_word']:x} "
              f"cnt={cb['service_count']} stride=0x{cb['service_size']:x} off=0x{cb['services_off']:x} "
              f"rev='{cb['rev']}'")
        for s in cb["services"]:
            if any(k in s["name"] for k in ("control", "audio_output_control", "audio_input_control", "audio_playback0", "audio_capture0", "audio_voip", "audio_rtp", "ambient_pcm", "ultrasonic")):
                print(f"  [{s['idx']:2d}] {s['name']:24s} flg=0x{s['flags']:08x} d0=0x{s['d0'][0]:x}+0x{s['d0'][1]:x} d1=0x{s['d1'][0]:x}+0x{s['d1'][1]:x}")
        return 0
    if args.superbin_info:
        with open(args.superbin_info, "rb") as f:
            info = parse_aoc_superbin_info(f.read(0x2000))
        print(f"aoc.bin superbin: ver={info['ver']} dram_size=0x{info['dram_size']:x} "
              f"va_base=0x{info['va_base']:x} bl_off=0x{info['bl_off']:x} bl_size=0x{info['bl_size']:x} "
              f"info_off=0x{info['info_off']:x} packed=0x{info['packed']:016x}")
        return 0
    if not (args.probe or args.rails_on or args.rails_off or args.capture_wav):
        ap.print_help()
        return 0

    link = SiloUsbMicLink()
    try:
        if args.rails_on:
            _, _, pay = link.xfer(MC_CMD_RAILS_ON)
            info = decode_probe_ack(pay)
            print(f"DMIC RAILS ON: mask=0x{info['en_mask']:x} L20M=0x{info['l20m_dmic1']:02x} "
                  f"L19S=0x{info['l19s_dmic3']:02x} L20S=0x{info['l20s_dmic2']:02x}")
        if args.rails_off:
            _, _, pay = link.xfer(MC_CMD_RAILS_OFF)
            info = decode_probe_ack(pay)
            print(f"DMIC RAILS OFF: mask=0x{info['en_mask']:x} L20M=0x{info['l20m_dmic1']:02x} "
                  f"L19S=0x{info['l19s_dmic3']:02x} L20S=0x{info['l20s_dmic2']:02x}")
        if args.probe:
            _, _, pay = link.xfer(MC_CMD_PROBE)
            info = decode_probe_ack(pay)
            print(
                f"DMIC Rails: ok={info['rails_ok']} enMask=0x{info['en_mask']:x} "
                f"S2MPG15=0x{info['s2mpg15_id']:02x} L20M_DMIC1=0x{info['l20m_dmic1']:02x} "
                f"L19S_DMIC3=0x{info['l19s_dmic3']:02x} L20S_DMIC2=0x{info['l20s_dmic2']:02x}"
            )
            print(
                f"AoC PD:     on={info['pd_aoc_on']} "
                f"status=0x{info['pd_aoc_status']:02x} aoc_req=0x{info['aoc_req']:04x} "
                f"(0x1840F000 unprobed by design since 50889ae)"
            )
            if not info["pd_aoc_on"]:
                print("Note: pd_aoc is OFF (fused komodo AoC requires Trusty/GSA HWMGR_START to run PDM DSP).")
        if args.capture_wav:
            total_samples = max(1, int(args.seconds * args.rate))
            pcm_out = bytearray()
            chunk_samples = 240  # 480 B <= 504 B SMIC payload
            while len(pcm_out) // 2 < total_samples:
                want = min(chunk_samples, total_samples - (len(pcm_out) // 2))
                _, _, pay = link.xfer(MC_CMD_CAPTURE_PCM, struct.pack("<I", want))
                if len(pay) < 2:
                    print("AoC capture ring offline (0 PCM bytes returned); stopping capture.")
                    break
                pcm_out.extend(pay)
            write_pcm16_wav(args.capture_wav, bytes(pcm_out), args.rate)
            print(f"Wrote {len(pcm_out) // 2} samples ({len(pcm_out)} B) to {args.capture_wav}")
    finally:
        link.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
