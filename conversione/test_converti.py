"""Prova converti.py su video generati al momento. Uso: python3 test_converti.py"""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

SCRIPT = Path(__file__).with_name("converti.py")


def ff(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", *map(str, args)], check=True)


def streams(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-of", "json", path], capture_output=True, text=True, check=True)
    return json.loads(out.stdout)["streams"]


def run(src, dst):
    return subprocess.run([sys.executable, SCRIPT, src, dst], capture_output=True, text=True)


with tempfile.TemporaryDirectory() as tmp:
    src, dst = Path(tmp, "originali"), Path(tmp, "tv")
    anime, film = src / "L'anime d'esempio", src / "Serie" / "Stagione 1"
    anime.mkdir(parents=True), film.mkdir(parents=True)
    srt = Path(tmp, "s.srt")
    srt.write_text("1\n00:00:00,000 --> 00:00:01,000\nCiao\n")
    clip = ["-f", "lavfi", "-i", "testsrc2=s=1920x1080:d=1", "-f", "lavfi", "-i", "sine=d=1", "-i", srt]
    # Anime: 10 bit, due lingue, sottotitoli.
    ff(*clip, "-map", 0, "-map", 1, "-map", 1, "-map", 2, "-c:v", "libx264", "-pix_fmt", "yuv420p10le", anime / "S01E01.mkv")
    # MP4 con sottotitoli mov_text; DVD con pixel non quadrati.
    ff(*clip, "-map", 0, "-map", 1, "-map", 2, "-c:s", "mov_text", film / "S01E01.mp4")
    ff("-f", "lavfi", "-i", "testsrc2=s=720x576:d=1", "-vf", "setsar=64/45", "-c:v", "mpeg2video", film / "S01E02.mpg")
    # 4:3: HD a 800x600, DVD PAL a 768x576: mai stirati né ingranditi.
    vecchia = src / "Serie in 4-3"
    vecchia.mkdir()
    ff("-f", "lavfi", "-i", "testsrc2=s=1440x1080:d=1", vecchia / "S01E01.mkv")
    ff("-f", "lavfi", "-i", "testsrc2=s=720x576:d=1", "-vf", "setsar=16/15", "-c:v", "mpeg2video", vecchia / "S01E02.mpg")
    (film / "S01E03.mkv").write_bytes(b"file rovinato")
    (vecchia / "S01E01.mp4").write_bytes(b"doppione")

    r = run(src, dst)
    assert r.returncode == 1 and "1 episodi non convertiti" in r.stderr and "stesso nome" in r.stderr, r.stderr
    a = streams(dst / "L'anime d'esempio" / "S01E01.mkv")
    assert [s["codec_type"] for s in a] == ["video", "audio", "audio", "subtitle"], a
    assert (a[0]["codec_name"], a[0]["pix_fmt"], a[0]["width"], a[0]["height"]) == ("hevc", "yuv420p", 1024, 576), a[0]
    b = streams(dst / "Serie" / "Stagione 1" / "S01E01.mkv")
    assert b[-1]["codec_name"] == "subrip", b[-1]
    d = streams(dst / "Serie" / "Stagione 1" / "S01E02.mkv")[0]
    assert (d["width"], d["height"]) == (1024, 576), (d["width"], d["height"])
    for e, size in (("S01E01", (800, 600)), ("S01E02", (768, 576))):
        v = streams(dst / "Serie in 4-3" / f"{e}.mkv")[0]
        assert (v["width"], v["height"], v.get("sample_aspect_ratio", "1:1")) == (*size, "1:1"), v
    assert not (dst / "Serie" / "Stagione 1" / "S01E03.mkv").exists()
    assert not list(dst.rglob(".*parziale*")), "restano file provvisori"

    (film / "S01E03.mkv").unlink()
    before = (dst / "Serie" / "Stagione 1" / "S01E01.mkv").stat().st_mtime_ns
    r = run(src, dst)
    assert r.returncode == 0 and "già tutto pronto" in r.stdout, r.stdout + r.stderr
    assert before == (dst / "Serie" / "Stagione 1" / "S01E01.mkv").stat().st_mtime_ns
    assert run(src, src / "tv").returncode == 2, "deve rifiutare la destinazione dentro gli originali"
print("Tutto a posto")
