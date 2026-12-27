"""Tests convert.py on videos generated on the fly. Usage: python3 test_convert.py"""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).with_name("convert.py")


def ff(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", *map(str, args)], check=True)


def streams(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-of", "json", path], capture_output=True, text=True, check=True)
    return json.loads(out.stdout)["streams"]


def run(src, dst):
    return subprocess.run([sys.executable, SCRIPT, src, dst], check=False, capture_output=True, text=True)


with tempfile.TemporaryDirectory() as tmp:
    src, dst = Path(tmp, "source"), Path(tmp, "tv")
    anime, show = src / "Someone's anime", src / "Series" / "Season 1"
    anime.mkdir(parents=True), show.mkdir(parents=True)
    srt = Path(tmp, "s.srt")
    srt.write_text("1\n00:00:00,000 --> 00:00:01,000\nHello\n")
    clip = ["-f", "lavfi", "-i", "testsrc2=s=1920x1080:d=1", "-f", "lavfi", "-i", "sine=d=1", "-i", srt]
    # Anime: 10 bit, two languages, subtitles.
    ff(*clip, "-map", 0, "-map", 1, "-map", 1, "-map", 2, "-c:v", "libx264", "-pix_fmt", "yuv420p10le", anime / "S01E01.mkv")
    # MP4 with mov_text subtitles; DVD with non-square pixels.
    ff(*clip, "-map", 0, "-map", 1, "-map", 2, "-c:s", "mov_text", show / "S01E01.mp4")
    ff("-f", "lavfi", "-i", "testsrc2=s=720x576:d=1", "-vf", "setsar=64/45", "-c:v", "mpeg2video", show / "S01E02.mpg")
    # 4:3: HD to 800x600, PAL DVD to 768x576: never stretched or enlarged.
    old = src / "Series in 4-3"
    old.mkdir()
    ff("-f", "lavfi", "-i", "testsrc2=s=1440x1080:d=1", old / "S01E01.mkv")
    ff("-f", "lavfi", "-i", "testsrc2=s=720x576:d=1", "-vf", "setsar=16/15", "-c:v", "mpeg2video", old / "S01E02.mpg")
    (show / "S01E03.mkv").write_bytes(b"damaged file")
    (old / "S01E01.mp4").write_bytes(b"duplicate")

    r = run(src, dst)
    assert r.returncode == 1 and "1 episodes not converted" in r.stderr and "same name" in r.stderr, r.stderr
    a = streams(dst / "Someone's anime" / "S01E01.mkv")
    assert [s["codec_type"] for s in a] == ["video", "audio", "audio", "subtitle"], a
    assert (a[0]["codec_name"], a[0]["pix_fmt"], a[0]["width"], a[0]["height"]) == ("hevc", "yuv420p", 1024, 576), a[0]
    b = streams(dst / "Series" / "Season 1" / "S01E01.mkv")
    assert b[-1]["codec_name"] == "subrip", b[-1]
    d = streams(dst / "Series" / "Season 1" / "S01E02.mkv")[0]
    assert (d["width"], d["height"]) == (1024, 576), (d["width"], d["height"])
    for e, size in (("S01E01", (800, 600)), ("S01E02", (768, 576))):
        v = streams(dst / "Series in 4-3" / f"{e}.mkv")[0]
        assert (v["width"], v["height"], v.get("sample_aspect_ratio", "1:1")) == (*size, "1:1"), v
    assert not (dst / "Series" / "Season 1" / "S01E03.mkv").exists()
    assert not list(dst.rglob(".*partial*")), "temporary files left behind"

    (show / "S01E03.mkv").unlink()
    before = (dst / "Series" / "Season 1" / "S01E01.mkv").stat().st_mtime_ns
    r = run(src, dst)
    assert r.returncode == 0 and "everything is ready" in r.stdout, r.stdout + r.stderr
    assert before == (dst / "Series" / "Season 1" / "S01E01.mkv").stat().st_mtime_ns
    # Half a file is converted, but it says so.
    ff("-f", "lavfi", "-i", "testsrc2=s=320x180:d=20", show / "S01E04.mkv")
    whole = (show / "S01E04.mkv").read_bytes()
    (show / "S01E04.mkv").write_bytes(whole[:len(whole) // 2])
    r = run(src, dst)
    assert r.returncode == 0 and "Check it" in r.stderr, r.stderr
    assert run(src, src / "tv").returncode == 2, "must refuse a destination inside the source"
print("All good")
