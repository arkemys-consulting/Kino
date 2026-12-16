"""Generate tiny original media; no user movies or network downloads are used."""
import pathlib, struct, subprocess, sys, shutil

ffmpeg = shutil.which("ffmpeg")
mkvmerge = shutil.which("mkvmerge")
if not ffmpeg or not mkvmerge:
    raise SystemExit("Tests require ffmpeg and mkvmerge on PATH.")

base = pathlib.Path(sys.argv[1]).resolve()
bdmv = base / "Test Disc" / "BDMV"
(bdmv / "STREAM").mkdir(parents=True, exist_ok=True)
(bdmv / "PLAYLIST").mkdir(exist_ok=True)
(bdmv / "index.bdmv").write_bytes(b"INDX0200")
for index, seconds in enumerate([3, 2, 1]):
    target = bdmv / "STREAM" / f"{index:05d}.m2ts"
    subprocess.run([ffmpeg, "-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24", "-f", "lavfi", "-i", f"sine=frequency={440+index*100}:sample_rate=48000", "-f", "lavfi", "-i", "sine=frequency=880:sample_rate=48000", "-t", str(seconds), "-map", "0:v", "-map", "1:a", "-map", "2:a", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "ac3", "-b:a", "192k", "-metadata:s:a:0", "language=fra", "-metadata:s:a:1", "language=eng", "-mpegts_m2ts_mode", "1", "-muxdelay", "0", str(target)], check=True)

def playlist(name, clips):
    items = []
    for clip, seconds in clips:
        stn = b"\0" * 14
        item = f"{clip:05d}".encode() + b"M2TS" + b"\0\x01" + b"\0" + struct.pack(">II", 0, seconds * 45000) + b"\0" * 8 + b"\0" * 4 + struct.pack(">H", len(stn)) + stn
        items.append(struct.pack(">H", len(item)) + item)
    body = b"\0\0" + struct.pack(">HH", len(items), 0) + b"".join(items)
    marks = struct.pack(">H", len(items)) + b"".join(struct.pack(">BBHIHI", 0, 1, i, 0, 0xffff, 0) for i in range(len(items)))
    header = b"MPLS0200" + struct.pack(">III", 40, 40 + 4 + len(body), 0) + b"\0" * 20
    (bdmv / "PLAYLIST" / name).write_bytes(header + struct.pack(">I", len(body)) + body + struct.pack(">I", len(marks)) + marks)

playlist("00000.mpls", [(0, 3), (1, 2)])
playlist("00001.mpls", [(0, 3), (1, 2)])
playlist("00002.mpls", [(2, 1)])
(base / "French.srt").write_text("1\n00:00:00,000 --> 00:00:01,000\nSous-titre de test\n", encoding="utf-8")
(base / "English.srt").write_text("1\n00:00:00,000 --> 00:00:01,000\nTest subtitle\n", encoding="utf-8")
(base / "Kino attachment.txt").write_text("Original Kino test attachment.\n", encoding="utf-8")
(base / "chapters.xml").write_text("<?xml version='1.0'?><Chapters><EditionEntry><ChapterAtom><ChapterTimeStart>00:00:00.000000000</ChapterTimeStart><ChapterDisplay><ChapterString>Test chapter</ChapterString><ChapterLanguage>eng</ChapterLanguage></ChapterDisplay></ChapterAtom></EditionEntry></Chapters>", encoding="utf-8")
subprocess.run([mkvmerge, "-q", "-o", str(base / "Track Test.mkv"), "--title", "Original MKV title", "--chapters", str(base / "chapters.xml"), "--attachment-mime-type", "text/plain", "--attach-file", str(base / "Kino attachment.txt"), str(bdmv / "STREAM" / "00000.m2ts"), "--language", "0:fra", "--forced-display-flag", "0:1", "--default-track-flag", "0:1", str(base / "French.srt"), "--language", "0:eng", str(base / "English.srt")], check=True)

# A tiny, original HDMV PGS display set (a white rectangle), not a bitmap/font dependency.
def segment(pts, kind, payload):
    return b"PG" + struct.pack(">IIBH", pts, pts, kind, len(payload)) + payload

pcs = struct.pack(">HHBHBBBB", 320, 180, 0x10, 1, 0x80, 0, 0, 1) + struct.pack(">HBBHH", 0, 0, 0, 30, 140)
wds = struct.pack(">BBHHHH", 1, 0, 0, 0, 320, 180)
pds = bytes([0, 0, 0, 16, 128, 128, 0, 1, 235, 128, 128, 255])
rle = bytes([0, 0xc0, 100, 1, 0, 0]) * 15
ods = struct.pack(">HBB", 0, 0, 0xc0) + (len(rle) + 4).to_bytes(3, "big") + struct.pack(">HH", 100, 15) + rle
clear = struct.pack(">HHBHBBBB", 320, 180, 0x10, 2, 0, 0, 0, 0)
pgs = b"".join(segment(45000, kind, payload) for kind, payload in [(0x16, pcs), (0x17, wds), (0x14, pds), (0x15, ods), (0x80, b"")]) + segment(135000, 0x16, clear) + segment(135000, 0x80, b"")
(base / "Test.sup").write_bytes(pgs)
subprocess.run([ffmpeg, "-y", "-hide_banner", "-loglevel", "error", "-i", str(bdmv / "STREAM" / "00000.m2ts"), "-i", str(base / "Test.sup"), "-map", "0", "-map", "1", "-c", "copy", "-mpegts_m2ts_mode", "1", "-muxdelay", "0", str(base / "PGS Test.m2ts")], check=True)
print(f"Fixtures: {base}")

# Regression: a silent video intro can hide every later audio/subtitle stream
# from the engine's identification of the original multi-clip MPLS.
original_bdmv = bdmv
silent_intro = base / "Silent Intro.m2ts"
subprocess.run([ffmpeg, "-y", "-hide_banner", "-loglevel", "error", "-i", str(original_bdmv / "STREAM/00000.m2ts"), "-map", "0:v:0", "-c", "copy", "-t", "2", "-mpegts_m2ts_mode", "1", "-muxdelay", "0", str(silent_intro)], check=True)
all_i = base / "All I PGS.m2ts"
subprocess.run([ffmpeg, "-y", "-hide_banner", "-loglevel", "error", "-i", str(base / "PGS Test.m2ts"), "-map", "0", "-c", "copy", "-c:v", "libx264", "-preset", "ultrafast", "-g", "1", "-mpegts_m2ts_mode", "1", "-muxdelay", "0", str(all_i)], check=True)
for label, sequence in [("Late Tracks Disc", [(9, 2), (4, 3), (12, 1)]), ("Multi Late Tracks Disc", [(9, 2), (4, 3), (4, 3), (12, 1)]), ("Late Subtitle Disc", [(9, 2), (5, 3), (4, 3), (12, 1)])]:
    bdmv = base / label / "BDMV"
    (bdmv / "STREAM").mkdir(parents=True, exist_ok=True)
    (bdmv / "PLAYLIST").mkdir(exist_ok=True)
    (bdmv / "index.bdmv").write_bytes(b"INDX0200")
    for clip, src in [(9, silent_intro), (12, silent_intro), (4, base / "PGS Test.m2ts"), (5, original_bdmv / "STREAM/00000.m2ts")]:
        shutil.copyfile(src, bdmv / "STREAM" / f"{clip:05d}.m2ts")
    playlist("00004.mpls", sequence)

bdmv = base / "Trimmed Late Tracks Disc" / "BDMV"
(bdmv / "STREAM").mkdir(parents=True, exist_ok=True)
(bdmv / "PLAYLIST").mkdir(exist_ok=True)
(bdmv / "index.bdmv").write_bytes(b"INDX0200")
for clip, src in [(9, silent_intro), (12, silent_intro), (4, all_i)]:
    shutil.copyfile(src, bdmv / "STREAM" / f"{clip:05d}.m2ts")
playlist("00004.mpls", [(9, 2), (4, 2), (12, 1)])
file = bdmv / "PLAYLIST/00004.mpls"
data = bytearray(file.read_bytes()); start = struct.unpack_from(">I", data, 8)[0]; cursor = start + 10
cursor += struct.unpack_from(">H", data, cursor)[0] + 2
struct.pack_into(">II", data, cursor + 2 + 12, 22500, 112500)  # Keep only 0.5–2.5 seconds of the body clip.
file.write_bytes(data)
