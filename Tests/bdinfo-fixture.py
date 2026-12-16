"""Add generated Blu-ray metadata for real bdinfo-rs tests only.

The general media fixtures intentionally contain no MPLS stream table. Here
declare the actual FFmpeg M2TS PIDs, so bdinfo-rs can measure their payloads.
"""
from pathlib import Path
import struct
import sys

folder = Path(sys.argv[1]) / "Test Disc/BDMV/CLIPINF"
folder.mkdir(parents=True, exist_ok=True)
streams = [(0x1011, bytes([0x1B, 0x62, 0x30])), (0x1100, bytes([0x81, 0x31]) + b"fra"), (0x1101, bytes([0x81, 0x31]) + b"eng")]
for index in range(3):
    header = bytearray(40)
    header[:8] = b"HDMV0200"
    header[12:16] = struct.pack(">I", 40)
    clip = bytearray(10)
    clip[1] = 1  # One program sequence.
    clip[8] = len(streams)
    for pid, attributes in streams:
        clip += struct.pack(">H", pid) + bytes([len(attributes)]) + attributes
    (folder / f"{index:05d}.clpi").write_bytes(header + struct.pack(">I", len(clip)) + clip)

stn = bytearray(14)
stn[2:4] = bytes([1, 2])
for pid, attributes in streams:
    stn += bytes([9, 1]) + struct.pack(">H", pid) + bytes(6)
    stn += bytes([len(attributes)]) + attributes
for name, clips in [("00000.mpls", [(0, 3), (1, 2)]), ("00001.mpls", [(0, 3), (1, 2)]), ("00002.mpls", [(2, 1)])]:
    items = []
    for clip, seconds in clips:
        item = f"{clip:05d}".encode() + b"M2TS" + b"\0\x01\0" + struct.pack(">II", 0, seconds * 45000) + bytes(12) + struct.pack(">H", len(stn)) + stn
        items.append(struct.pack(">H", len(item)) + item)
    body = bytes(2) + struct.pack(">HH", len(items), 0) + b"".join(items)
    marks = struct.pack(">H", len(items)) + b"".join(struct.pack(">BBHIHI", 0, 1, i, 0, 0xffff, 0) for i in range(len(items)))
    header = b"MPLS0200" + struct.pack(">III", 40, 44 + len(body), 0) + bytes(20)
    (folder.parent / "PLAYLIST" / name).write_bytes(header + struct.pack(">I", len(body)) + body + struct.pack(">I", len(marks)) + marks)
