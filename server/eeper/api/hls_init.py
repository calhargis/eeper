"""Repair go2rtc's placeholder H.264 parameters in an fMP4 HLS init segment.

go2rtc builds the HLS init segment from the camera's RTSP SDP. When that SDP has no
sprop-parameter-sets, go2rtc (1.9.14, also 1.10.0) writes a placeholder SPS/PPS for a
128x96 picture (pkg/mp4/muxer.go: "some dummy SPS and PPS not a problem for MP4, but
problem for HLS"). An on-demand camera adapter answers go2rtc's first DESCRIBE before it
has encoded a frame, so this happens at most camera starts, and go2rtc keeps that SDP for
the whole camera session. AVPlayer (the Apple TV app) configures its decoder from the init
segment and ignores the real SPS/PPS in the stream, so it plays the sound over a black
picture.

By the time a player asks for the init segment, go2rtc is reading the camera, so the
adapter knows the real parameter sets: one DESCRIBE returns them. They replace the
placeholder, and the picture size in the track header and the sample entry follows. The
result is the init segment go2rtc itself writes when the SDP had them (byte for byte).
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import contextlib
import struct
from urllib.parse import urlsplit

# go2rtc's placeholder avcC (EncodeConfig of SPS 67 42 00 0a f8 41 a2, PPS 68 ce 38 80).
_PLACEHOLDER_AVCC = b"avcC" + bytes.fromhex("0142000affe100076742000af841a201000468ce3880")
_CONTAINERS = frozenset({b"moov", b"trak", b"mdia", b"minf", b"stbl"})
_VISUAL_ENTRY_FIELDS = 78  # ISO 14496-12 VisualSampleEntry fields before its child boxes
_MAX_RESPONSE = 64 * 1024


def has_placeholder(init: bytes) -> bool:
    return _PLACEHOLDER_AVCC in init


# --- H.264 parameter sets ------------------------------------------------------------


class _Bits:
    def __init__(self, data: bytes) -> None:
        self._data = data
        self._pos = 0

    def bit(self) -> int:
        byte = self._pos >> 3
        if byte >= len(self._data):
            raise ValueError("SPS ends early")
        value = (self._data[byte] >> (7 - (self._pos & 7))) & 1
        self._pos += 1
        return value

    def bits(self, n: int) -> int:
        value = 0
        for _ in range(n):
            value = value << 1 | self.bit()
        return value

    def ue(self) -> int:
        zeros = 0
        while self.bit() == 0:
            zeros += 1
            if zeros > 31:
                raise ValueError("bad Exp-Golomb code")
        return (1 << zeros) - 1 + self.bits(zeros)

    def se(self) -> int:
        value = self.ue()
        return (value + 1) // 2 if value & 1 else -(value // 2)


def _rbsp(nal: bytes) -> bytes:
    """The NAL payload without emulation-prevention bytes (00 00 03 -> 00 00)."""
    out = bytearray()
    zeros = 0
    for byte in nal:
        if zeros >= 2 and byte == 3:
            zeros = 0
            continue
        out.append(byte)
        zeros = zeros + 1 if byte == 0 else 0
    return bytes(out)


def sps_size(sps: bytes) -> tuple[int, int]:
    """Picture width and height from an SPS NAL unit, computed as go2rtc's
    h264.DecodeSPS does (crop offsets count 2 pixels each)."""
    if not sps or sps[0] & 0x1F != 7:
        raise ValueError("not an SPS")
    r = _Bits(_rbsp(sps[1:]))
    profile = r.bits(8)
    r.bits(16)  # constraint flags, level
    r.ue()  # seq_parameter_set_id
    if profile in (100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135):
        lists = 8
        if r.ue() == 3:  # chroma_format_idc
            r.bit()  # separate_colour_plane_flag
            lists = 12
        r.ue()  # bit_depth_luma_minus8
        r.ue()  # bit_depth_chroma_minus8
        r.bit()  # qpprime_y_zero_transform_bypass_flag
        if r.bit():  # seq_scaling_matrix_present_flag
            for i in range(lists):
                if r.bit():
                    last = nxt = 8
                    for _ in range(16 if i < 6 else 64):
                        if nxt:
                            nxt = (last + r.se()) % 256
                        last = nxt or last
    r.ue()  # log2_max_frame_num_minus4
    poc_type = r.ue()
    if poc_type == 0:
        r.ue()
    elif poc_type == 1:
        r.bit()
        r.se()
        r.se()
        for _ in range(r.ue()):
            r.se()
    r.ue()  # max_num_ref_frames
    r.bit()  # gaps_in_frame_num_value_allowed_flag
    width = 16 * (r.ue() + 1)
    height = 16 * (r.ue() + 1)
    if not r.bit():  # frame_mbs_only_flag
        height *= 2
        r.bit()  # mb_adaptive_frame_field_flag
    r.bit()  # direct_8x8_inference_flag
    if r.bit():  # frame_cropping_flag
        left, right, top, bottom = r.ue(), r.ue(), r.ue(), r.ue()
        width -= 2 * (left + right)
        height -= 2 * (top + bottom)
    if not (0 < width <= 0xFFFF and 0 < height <= 0xFFFF):
        raise ValueError("bad picture size")
    return width, height


def avc_config(sps: bytes, pps: bytes) -> bytes:
    """An avcC record (AVCDecoderConfigurationRecord) as go2rtc's EncodeConfig writes it."""
    if len(sps) < 4 or len(sps) > 0xFFFF or not pps or len(pps) > 0xFFFF:
        raise ValueError("bad parameter sets")
    return (
        b"\x01"
        + sps[1:4]
        + b"\xff\xe1"
        + struct.pack(">H", len(sps))
        + sps
        + b"\x01"
        + struct.pack(">H", len(pps))
        + pps
    )


# --- MP4 boxes -----------------------------------------------------------------------


def _boxes(data: bytes) -> list[tuple[bytes, bytes]]:
    boxes = []
    i = 0
    while i < len(data):
        if i + 8 > len(data):
            raise ValueError("truncated box")
        size, kind = struct.unpack_from(">I4s", data, i)
        if size < 8 or i + size > len(data):
            raise ValueError("bad box size")  # also 64-bit and to-end sizes: go2rtc writes neither
        boxes.append((kind, data[i + 8 : i + size]))
        i += size
    return boxes


def _box(kind: bytes, payload: bytes) -> bytes:
    return struct.pack(">I4s", 8 + len(payload), kind) + payload


class _Patch:
    def __init__(self, avcc: bytes, width: int, height: int) -> None:
        self.avcc = avcc
        self.width = width
        self.height = height
        self.found = False

    def boxes(self, data: bytes) -> bytes:
        out = bytearray()
        for kind, payload in _boxes(data):
            if kind == b"trak":
                payload = self.trak(payload)
            elif kind in _CONTAINERS:
                payload = self.boxes(payload)
            elif kind == b"stsd":
                payload = payload[:8] + self.entries(payload[8:])  # version, flags, count
            out += _box(kind, payload)
        return bytes(out)

    def trak(self, data: bytes) -> bytes:
        before = self.found
        body = self.boxes(data)
        if self.found == before:
            return body
        # This is the video track: its header carries the picture size too (16.16 fixed
        # point at the end of a version-0 tkhd, which is what go2rtc writes).
        out = bytearray()
        for kind, payload in _boxes(body):
            if kind == b"tkhd":
                if len(payload) != 84 or payload[0] != 0:
                    raise ValueError("unexpected tkhd")
                payload = payload[:76] + struct.pack(">II", self.width << 16, self.height << 16)
            out += _box(kind, payload)
        return bytes(out)

    def entries(self, data: bytes) -> bytes:
        out = bytearray()
        for kind, payload in _boxes(data):
            if kind == b"avc1" and len(payload) >= _VISUAL_ENTRY_FIELDS:
                fields = bytearray(payload[:_VISUAL_ENTRY_FIELDS])
                struct.pack_into(">HH", fields, 24, self.width, self.height)
                children = bytearray()
                for child, content in _boxes(payload[_VISUAL_ENTRY_FIELDS:]):
                    if child == b"avcC":
                        content = self.avcc
                        self.found = True
                    children += _box(child, content)
                payload = bytes(fields) + bytes(children)
            out += _box(kind, payload)
        return bytes(out)


def replace_parameter_sets(init: bytes, sps: bytes, pps: bytes) -> bytes:
    """The init segment with the H.264 track's avcC and picture size taken from these
    parameter sets. Raises ValueError if the segment or the sets cannot be read."""
    width, height = sps_size(sps)
    patch = _Patch(avc_config(sps, pps), width, height)
    out = patch.boxes(init)
    if not patch.found:
        raise ValueError("no H.264 track")
    return out


# --- RTSP DESCRIBE -------------------------------------------------------------------


def sdp_parameter_sets(sdp: str) -> tuple[bytes, bytes] | None:
    """The first H.264 SPS and PPS in an SDP's sprop-parameter-sets, if any."""
    sps = pps = None
    for line in sdp.splitlines():
        if not line.startswith("a=fmtp:"):
            continue
        for param in line.split(" ", 1)[-1].split(";"):
            key, _, value = param.strip().partition("=")
            if key.lower() != "sprop-parameter-sets":
                continue
            for item in value.split(","):
                try:
                    nal = base64.b64decode(item.strip() + "=" * (-len(item.strip()) % 4))
                except (binascii.Error, ValueError):
                    continue
                if nal and nal[0] & 0x1F == 7 and sps is None:
                    sps = nal
                elif nal and nal[0] & 0x1F == 8 and pps is None:
                    pps = nal
        if sps and pps:
            return sps, pps
    return None


async def describe_parameter_sets(url: str, timeout: float) -> tuple[bytes, bytes] | None:
    """Ask an RTSP source for its H.264 SPS/PPS with one DESCRIBE. None when the source
    does not answer, needs authentication, or has no sprop-parameter-sets."""
    parts = urlsplit(url)
    if parts.scheme != "rtsp" or not parts.hostname:
        return None
    try:
        port = parts.port or 554
    except ValueError:
        return None
    host = f"[{parts.hostname}]" if ":" in parts.hostname else parts.hostname
    target = f"rtsp://{host}:{port}{parts.path or '/'}" + (f"?{parts.query}" if parts.query else "")
    request = (
        f"DESCRIBE {target} RTSP/1.0\r\nCSeq: 1\r\nAccept: application/sdp\r\n"
        "User-Agent: eeper\r\n\r\n"
    ).encode()
    try:
        async with asyncio.timeout(timeout):
            reader, writer = await asyncio.open_connection(parts.hostname, port)
            try:
                writer.write(request)
                await writer.drain()
                head = (await reader.readuntil(b"\r\n\r\n")).decode("latin-1")
                status_line, *headers = head.split("\r\n")
                if status_line.split(" ")[1:2] != ["200"]:
                    return None
                length = 0
                for header in headers:
                    name, _, value = header.partition(":")
                    if name.strip().lower() == "content-length":
                        length = int(value.strip())
                if not 0 < length <= _MAX_RESPONSE:
                    return None
                body = await reader.readexactly(length)
            finally:
                writer.close()
                with contextlib.suppress(OSError):
                    await writer.wait_closed()
    except (
        OSError,
        TimeoutError,
        ValueError,
        asyncio.IncompleteReadError,
        asyncio.LimitOverrunError,
    ):
        return None
    return sdp_parameter_sets(body.decode("utf-8", "replace"))
