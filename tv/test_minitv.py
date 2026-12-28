"""Tests the TV program with mpv and fake series. Usage: python3 test_minitv.py"""
import atexit
import json
import os
import re
import shutil
import socket
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).parent


class Tv:
    def __init__(self, tmp, folder=None, **extra):
        self.sock = f"{tmp}/mpv.sock"
        Path(self.sock).unlink(missing_ok=True)
        self.state = Path(tmp, "state.json")
        env = {**os.environ, "MINITV_STATE": str(self.state), **extra}
        self.p = subprocess.Popen([HERE / "minitv", *([folder] if folder else []), "--vo=null", "--ao=null", f"--input-ipc-server={self.sock}"],
                                  env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        atexit.register(self.p.kill)
        self.s = socket.socket(socket.AF_UNIX)
        for _ in range(100):
            try:
                self.s.connect(self.sock)
                break
            except OSError:
                time.sleep(0.05)
        self.f = self.s.makefile("rw")
        time.sleep(1)

    def cmd(self, *args):
        self.f.write(json.dumps({"command": args, "request_id": 7}) + "\n")
        self.f.flush()
        while True:
            r = json.loads(self.f.readline())
            if r.get("request_id") == 7:
                return r.get("data")

    def get(self, name):
        return self.cmd("get_property", name)

    def tap(self, key, wait=0.6):
        self.cmd("keypress", key)
        time.sleep(wait)

    def hold(self, key, secs):
        self.cmd("keydown", key)
        time.sleep(secs)
        self.cmd("keyup", key)
        time.sleep(0.4)

    def file(self):
        return Path(self.get("path") or "").name

    def close(self):
        if self.p.poll() is None:
            self.cmd("quit")
        out = self.p.communicate(timeout=10)[0]
        assert "Lua error" not in out and "stack traceback" not in out, out


def serve(folder):
    """Web server that allows seeking within files, like NAS devices and Jellyfin do."""
    class Files(BaseHTTPRequestHandler):
        def do_GET(self):
            try:
                data = (folder / self.path.lstrip("/")).read_bytes()
            except OSError:
                return self.send_error(404)
            start = int((self.headers.get("Range") or "bytes=0-").split("=")[1].split("-")[0])
            self.send_response(206 if "Range" in self.headers else 200)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(len(data) - start))
            if "Range" in self.headers:
                self.send_header("Content-Range", f"bytes {start}-{len(data) - 1}/{len(data)}")
            self.end_headers()
            try:
                # "cut": the server drops after a third of the file
                self.wfile.write(data[start:int(len(data) * server.cut) if "cut" in self.path else None])
                self.wfile.flush()
                server.closed.wait(120)
            except OSError:
                pass

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Files)
    server.cut, server.closed = 1 / 3, threading.Event()
    server.closed.set()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def clip(path, secs=30, audio=("und",)):
    path.parent.mkdir(parents=True, exist_ok=True)
    srt = path.with_suffix(".tmp")
    srt.write_text(f"1\n00:00:00,000 --> 00:{secs // 60:02}:{secs % 60:02},000\nHello\n")
    voices = [a for i, lang in enumerate(audio) for a in ("-map", "1", f"-metadata:s:a:{i}", f"language={lang}")]
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", f"testsrc2=s=320x180:r=10:d={secs}", "-f", "lavfi", "-i", f"sine=d={secs}",
                    "-f", "srt", "-i", srt, "-f", "srt", "-i", srt, "-map", "0", *voices, "-map", "2", "-map", "3", "-metadata:s:s:0", "title=Signs", "-metadata:s:s:1",
                    "language=ita", "-disposition:s:0", "default", "-c:v", "libx264", "-preset", "ultrafast", path], check=True)
    srt.unlink()


with tempfile.TemporaryDirectory() as tmp:
    series = Path(tmp, "series")
    clip(series / "Anime" / "Anime - S01E02 - Second.mkv")
    clip(series / "Anime" / "Anime - S01E10 - Tenth.mkv")
    clip(series / "Anime" / "Anime - S01E01 - First.mkv", 4)
    clip(series / "Lupin" / "Season 1" / "1x01.mkv")
    (series / "Ruined").mkdir()
    (series / "Ruined" / "01.mkv").write_bytes(b"damaged")
    clip(series / "Ruined" / "02.mkv")

    tv = Tv(tmp, series)
    assert tv.file() == "Anime - S01E01 - First.mkv" and tv.get("pause"), "menu with a still preview"
    tv.tap("ENTER", 1)
    assert not tv.get("pause") and tv.get("current-tracks/sub/title") == "Signs"
    time.sleep(4.5)
    assert tv.file() == "Anime - S01E02 - Second.mkv" and not tv.get("pause"), "after 1 comes 2: " + tv.file()
    v = tv.get("volume")
    tv.tap("RIGHT")
    tv.tap("m")
    assert tv.get("volume") == v + 5 and tv.get("mute")
    tv.tap("LEFT")
    assert tv.get("volume") == v and not tv.get("mute")
    tv.hold("m", 0.8)
    assert not tv.get("mute"), "holding does not mute"
    tv.tap("RIGHT")
    assert tv.get("current-tracks/sub/lang") == "ita" and tv.get("volume") == v
    tv.tap("m")
    assert not tv.get("mute") and not tv.get("pause")
    tv.tap("ENTER")
    assert tv.get("pause")
    t = tv.get("time-pos")

    # The menu shows the other series but only changes when confirmed, and without input returns to the episode.
    tv.tap("DOWN")
    tv.tap("DOWN", 1)
    assert tv.file() == "1x01.mkv" and tv.get("pause")
    tv.tap("UP", 1)
    assert tv.file() == "Anime - S01E02 - Second.mkv" and abs(tv.get("time-pos") - t) < 0.5, "resumes at the right point"
    tv.tap("ENTER", 0.5)
    assert not tv.get("pause")
    tv.tap("DOWN")
    tv.tap("DOWN", 1)
    assert tv.file() == "1x01.mkv"
    time.sleep(15)
    assert tv.file() == "Anime - S01E02 - Second.mkv" and not tv.get("pause"), "returns by itself"

    tv.hold("ENTER", 0.9)
    assert not tv.get("pause"), "turning off cancelled"
    tv.cmd("set_property", "time-pos", 12)
    time.sleep(0.5)
    tv.hold("ENTER", 2.3)
    tv.p.wait(timeout=5)
    tv.close()
    s = json.loads(tv.state.read_text())
    assert s["last"] == "Anime" and 12 <= s["series"]["Anime"]["t"] < 14, s

    # Back on: same series, same point, same subtitles.
    tv = Tv(tmp, series)
    assert tv.file() == "Anime - S01E02 - Second.mkv" and tv.get("time-pos") > 11.5
    tv.tap("ENTER")
    assert tv.get("current-tracks/sub/lang") == "ita" and 6.5 < tv.get("time-pos") < 10, "repeats 5 seconds after being turned back on"
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Anime - S01E10 - Tenth.mkv" and tv.get("current-tracks/sub/lang") == "ita"
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.get("pause") and tv.file() == "Anime - S01E01 - First.mkv", "end of series: menu, from the first one"

    # A damaged file is skipped.
    tv.tap("DOWN")
    tv.tap("DOWN", 1)
    tv.tap("ENTER", 1)
    tv.tap("ENTER", 1)
    assert tv.file() == "02.mkv" and not tv.get("pause"), tv.file()
    tv.close()

    # In the menu the volume knob chooses the episode, which only changes when confirmed. The chosen audio applies to the whole series.
    choice = Path(tmp, "choice")
    for n in (1, 2, 3):
        clip(choice / "Abc" / f"0{n}.mkv", audio=("ita", "jpn"))
    clip(choice / "Abc" / "04.mkv")
    clip(choice / "Xyz" / "02.mkv")
    (Path(tmp) / "state.json").unlink()
    tv = Tv(tmp, choice)
    v = tv.get("volume")
    tv.tap("LEFT", 1)
    assert tv.file() == "01.mkv", "nothing before the first one"
    tv.tap("RIGHT")
    tv.tap("RIGHT", 1)
    assert tv.file() == "03.mkv" and tv.get("pause") and tv.get("volume") == v
    tv.tap("LEFT", 1)
    tv.tap("ENTER", 1)
    assert tv.file() == "02.mkv" and not tv.get("pause")
    tv.hold("m", 0.8)
    tv.tap("m")
    assert tv.get("current-tracks/audio/lang") == "ita"
    tv.tap("RIGHT")
    assert tv.get("current-tracks/audio/lang") == "jpn" and tv.get("volume") == v
    tv.tap("m")
    assert not tv.get("mute")
    tv.cmd("set_property", "time-pos", 12)
    time.sleep(0.5)
    tv.tap("DOWN")
    tv.tap("RIGHT", 1)
    assert tv.file() == "03.mkv" and tv.get("current-tracks/audio/lang") == "jpn"
    tv.tap("DOWN", 1)
    assert tv.file() == "02.mkv" and tv.get("path").endswith("Xyz/02.mkv")
    tv.tap("UP", 1)
    assert tv.get("path").endswith("Abc/02.mkv") and tv.get("time-pos") >= 12, "without confirming, the previous episode stays"
    tv.tap("RIGHT", 1)
    time.sleep(15)
    assert tv.file() == "02.mkv" and tv.get("time-pos") >= 12 and not tv.get("pause"), "returns to the episode being watched"
    tv.tap("DOWN")
    tv.tap("RIGHT")
    tv.tap("UP", 1)
    tv.tap("ENTER", 1)
    assert tv.file() == "03.mkv", "at the edge of the list the chosen episode stays"
    tv.hold("m", 0.8)
    tv.tap("m")
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    tv.tap("RIGHT")
    assert tv.file() == "04.mkv" and tv.get("current-tracks/audio/id") == 1, "the panel closes when the episode changes"
    tv.tap("ESC")
    tv.p.wait(timeout=5)
    tv.close()
    (Path(tmp) / "state.json").unlink()

    # The language is chosen in the menu, by holding the volume knob, and is remembered.
    texts = (HERE / "mpv" / "languages.lua").read_text().split("\n    {\n")[1:]
    keys = [sorted(re.findall(r"[{,\s](\w+) = (?=[\"{])", t)) for t in texts]
    assert len(texts) == 5 and all(k == keys[0] for k in keys), "every language has all the texts"
    assert all(re.findall(r"%[sd]", t) == re.findall(r"%[sd]", texts[0]) for t in texts), "and the same placeholders"
    tv = Tv(tmp, choice)
    tv.hold("m", 0.8)
    assert not tv.get("mute")
    for code in ("it", "fr", "es", "de", "en", "it"):
        tv.tap("RIGHT", 0.3)
        assert json.loads(tv.state.read_text())["language"] == code and tv.file() == "01.mkv"
    tv.tap("m")
    tv.tap("RIGHT", 1)
    assert tv.file() == "02.mkv", "with the panel closed the knob chooses the episode again"
    tv.close()
    tv = Tv(tmp, choice)
    tv.hold("m", 0.8)
    tv.tap("RIGHT")
    assert json.loads(tv.state.read_text())["language"] == "fr", "starts from the language of last time"
    tv.close()

    # The state of version 0.1.0 is still read, with its Italian names.
    tv.state.unlink()
    Path(tmp, "stato.json").write_text(json.dumps({"serie": {"Abc": {"t": 12, "dur": 30, "file": "02.mkv", "audio": "Giapponese", "sub": "Italiano"}}, "ultima": "Abc"}))
    tv = Tv(tmp, choice)
    assert tv.file() == "02.mkv" and tv.get("time-pos") > 11.5
    assert tv.get("current-tracks/audio/lang") == "jpn" and tv.get("current-tracks/sub/lang") == "ita"
    tv.close()
    s = json.loads(tv.state.read_text())
    assert s["last"] == "Abc" and s["series"]["Abc"]["file"] == "02.mkv" and "serie" not in s, s
    tv.state.unlink()
    Path(tmp, "stato.json").unlink()

    # Values of the wrong type are dropped, the good ones stay. A state that cannot be read is set aside, not destroyed.
    tv.state.write_text(json.dumps({"volume": "loud", "last": "Abc", "series": {"A": 5, "Abc": {"t": 12, "dur": "x", "file": "02.mkv"}, "B": {"t": "x", "file": 3}}}))
    tv = Tv(tmp, choice)
    assert tv.file() == "02.mkv" and tv.get("time-pos") > 11.5 and tv.get("volume") == 50
    # Only one at a time on the same state: the second leaves at once.
    second = subprocess.run([HERE / "minitv", choice, "--vo=null", "--ao=null"], check=False, env={**os.environ, "MINITV_STATE": str(tv.state)}, capture_output=True, text=True, timeout=10)
    assert "already open" in second.stderr, second
    tv.close()
    tv.state.write_text('{"series": {"Abc"')
    Tv(tmp, choice).close()
    assert Path(tmp, "state.json.bad").read_text() == '{"series": {"Abc"'
    tv.state.unlink()

    # A list with the name of a folder does not take its place, nor its position.
    twins = Path(tmp, "twins")
    clip(twins / "Foo" / "01.mkv")
    (twins / "Foo.m3u").write_text("http://127.0.0.1:9/live\n")
    tv.state.write_text(json.dumps({"series": {"Foo": {"t": 9, "file": "01.mkv"}}, "last": "Foo"}))
    tv = Tv(tmp, twins)
    assert tv.file() == "01.mkv" and tv.get("time-pos") > 8.5
    tv.close()
    tv.state.unlink()

    # A 4:3 picture inside a 16:9 frame loses its side bars; when the next episode is really 16:9 it is shown whole.
    bars = Path(tmp, "bars", "Old")
    clip(bars / "03.mkv")
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=240x180:r=10:d=70", "-vf", "pad=320:180:40:0", "-c:v", "libx264", "-preset", "ultrafast", bars / "01.mkv"], check=True)
    shutil.copy(bars / "01.mkv", bars / "02.mkv")
    tv = Tv(tmp, bars.parent)
    tv.tap("ENTER", 43)
    crop = tv.get("video-crop")
    assert crop == "232x180+44+0", crop
    tv.cmd("screenshot-to-file", str(Path(tmp, "frame.jpg")), "video")
    assert tv.p.poll() is None, "with an odd crop mpv crashes here"
    tv.tap("z", 0.3)
    assert tv.get("video-crop") == crop, "on the TV Z does nothing"
    tv.close()
    tv = Tv(tmp, bars.parent, MINITV_PC="1")
    assert tv.get("video-crop") == crop, "the crop is remembered"
    tv.tap("z", 0.3)
    assert tv.get("video-crop") == crop, "nothing happens in the menu"
    # Z changes how the picture fits the screen, and each series remembers it.
    look = lambda: (tv.get("video-crop"), tv.get("panscan"), tv.get("keepaspect"))
    tv.tap("ENTER", 0.5)
    seen = []
    for _ in range(4):
        tv.tap("z", 0.3)
        seen.append(look())
    assert seen == [("", 0, True), (crop, 1, True), (crop, 0, False), (crop, 0, True)], seen
    tv.tap("z")
    tv.tap("z", 0.3)
    tv.close()
    tv = Tv(tmp, bars.parent, MINITV_PC="1")
    assert look() == (crop, 1, True), look()
    tv.tap("ENTER", 0.5)
    tv.cmd("set_property", "time-pos", 69)
    time.sleep(4)
    assert tv.file() == "02.mkv" and look() == (crop, 1, True), "same bars in the next episode"
    tv.cmd("set_property", "time-pos", 69)
    time.sleep(4)
    assert tv.file() == "03.mkv" and look() == ("", 1, True), look()
    tv.close()
    tv.state.unlink()

    empty = Path(tmp, "empty")
    empty.mkdir()
    tv = Tv(tmp, empty)
    tv.tap("ENTER")
    tv.tap("DOWN")
    (series / "Lupin").rename(empty / "Lupin")
    time.sleep(6)
    assert tv.file() == "1x01.mkv", "a new series shows up by itself"
    tv.close()

    # Films right in the main folder: one entry each, that ends in the menu. Numbered episodes still make a series.
    films = Path(tmp, "films")
    clip(films / "Alpha 2 (1976) 1080p.mkv")
    (films / "Alien").mkdir()
    for name in "Beta.2002.720p.WEB.mkv", "Zeta - S01E01.mkv", "Zeta - S01E02.mkv", "Alien.mkv", "Alien/01.mkv", "Alien/02.mkv":
        shutil.copy(films / "Alpha 2 (1976) 1080p.mkv", films / name)
    # Version 0.4.0 kept all of them in a series named after the main folder.
    tv.state.write_text(json.dumps({"series": {"films": {"t": 12, "dur": 30, "file": "Beta.2002.720p.WEB.mkv"}, "Alien": {"t": 14, "dur": 30, "file": "02.mkv"}}, "last": "films"}))
    tv = Tv(tmp, films)
    assert tv.file() == "Beta.2002.720p.WEB.mkv" and tv.get("time-pos") > 11.5, "the old position is kept"
    tv.tap("ENTER")
    tv.cmd("set_property", "time-pos", 16)
    time.sleep(0.5)
    shutil.copy(films / "Alien.mkv", films / "Beta 2002 1080p.mkv")
    tv.tap("DOWN", 1)
    assert tv.file() == "Beta.2002.720p.WEB.mkv" and tv.get("time-pos") >= 16, "a film with the same name does not take its place"
    tv.tap("DOWN", 1)
    assert tv.file() == "Zeta - S01E01.mkv", tv.file()
    tv.tap("UP", 1)
    assert tv.file() == "Beta.2002.720p.WEB.mkv" and tv.get("time-pos") >= 16, "a film remembers its position"
    tv.tap("ENTER")
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Beta.2002.720p.WEB.mkv" and tv.get("pause"), "after a film, the menu"
    for want in "Beta 2002 1080p.mkv", "Alpha 2 (1976) 1080p.mkv", "Alien.mkv":
        tv.tap("UP", 1)
        assert tv.file() == want, tv.file()
    tv.tap("ENTER", 1)
    tv.tap("UP")
    tv.tap("UP", 1)
    assert tv.file() == "02.mkv" and tv.get("time-pos") > 13.5, "a film does not touch the series with the same name"
    tv.close()
    s = json.loads(tv.state.read_text())
    assert s["series"]["Alien"]["file"] == "02.mkv" and s["last"] == "Alien.mkv" and "Beta.2002.720p.WEB.mkv" in s["series"], s

    # PC version: MiniTV folder in the home directory, back and forward.
    (Path(tmp) / "state.json").unlink()
    pc = {"MINITV_PC": "1", "HOME": tmp}
    tv = Tv(tmp, **pc)
    tv.tap("ENTER")
    assert tv.get("path") is None and Path(tmp, "MiniTV").is_dir(), "the folder is created by itself"
    tv.close()
    for n in (1, 2, 3):
        clip(Path(tmp, "MiniTV", "Series", f"Series - S01E0{n}.mkv"))
    tv = Tv(tmp, **pc)
    assert tv.file() == "Series - S01E01.mkv" and tv.get("pause"), "new series are seen after a restart"
    tv.tap("RIGHT", 1)
    assert tv.file() == "Series - S01E02.mkv" and tv.get("pause"), "in the menu the arrows choose the episode"
    tv.tap("LEFT", 1)
    tv.tap("SPACE")
    tv.tap("RIGHT")
    tv.tap("RIGHT")
    t = tv.get("time-pos")
    assert 20 <= t < 24, t
    tv.tap("LEFT")
    assert 10 <= tv.get("time-pos") < 14
    # Space and Enter both stop, open the menu and go back to the episode; up and down are the volume.
    for key in "SPACE", "ENTER", "KP_ENTER":
        tv.tap(key)
        assert tv.get("pause")
        tv.tap("RIGHT")
        assert tv.file() == "Series - S01E02.mkv", key + " opens the menu"
        tv.tap("LEFT")
        tv.tap(key)
        assert not tv.get("pause") and tv.file() == "Series - S01E01.mkv"
    v = tv.get("volume")
    tv.tap("UP")
    assert tv.get("volume") == v + 5 and not tv.get("pause")
    tv.tap("DOWN")
    assert tv.get("volume") == v
    tv.tap("ENTER", 1)
    assert tv.get("pause")
    tv.tap("ENTER")
    assert not tv.get("pause") and tv.file() == "Series - S01E01.mkv"
    # S opens the subtitles: up and down scroll, Enter or S closes. A with one track only says so. L is for the menu.
    tv.tap("s")
    tv.tap("DOWN")
    assert tv.get("current-tracks/sub/lang") == "ita" and tv.get("volume") == v
    tv.tap("ENTER")
    assert not tv.get("pause"), "Enter closes the panel, not the episode"
    tv.tap("s")
    tv.tap("ESC")
    assert tv.p.poll() is None and not tv.get("pause"), "Esc closes the panel first"
    for key in "s", "s", "a", "l":
        tv.tap(key)
    tv.tap("DOWN")
    assert tv.get("volume") == v - 5 and tv.get("current-tracks/sub/lang") == "ita", "no panel left open"
    tv.tap("s")
    tv.tap("m")
    assert tv.get("mute"), "M always mutes"
    tv.tap("m")
    tv.tap("ENTER")
    tv.tap("l")
    tv.tap("DOWN")
    assert json.loads(tv.state.read_text())["language"] == "it"
    tv.tap("UP")
    tv.tap("l")
    tv.tap("ENTER")
    assert not tv.get("pause")
    tv.tap("PGDWN", 1)
    assert tv.file() == "Series - S01E02.mkv" and tv.get("time-pos") < 3 and not tv.get("pause")
    tv.tap("PGUP", 1)
    tv.tap("PGUP", 1)
    assert tv.file() == "Series - S01E01.mkv" and tv.get("time-pos") < 3
    tv.tap("f")
    assert tv.get("fullscreen")
    tv.tap("ESC")
    assert not tv.get("fullscreen"), "Esc leaves full screen first"
    tv.tap("PGDWN", 1)
    tv.close()
    s = json.loads(tv.state.read_text())
    # A name that is not UTF-8 (.m3u lists in Latin-1) must not put links among the arguments of mpv.
    text = json.dumps({"series": {"Caff@ TV": {"t": 0, "file": "http://x/a.ts?password=SECRET"}, **s["series"]}, "monitor": "DP-1", "last": "Series"}, separators=(",", ":"))
    tv.state.write_bytes(text.encode().replace(b"@", b"\xe8"))
    tv = Tv(tmp, **pc)
    assert tv.get("fullscreen") and tv.get("fs-screen-name") == "DP-1", "reopens in full screen on the same monitor"
    assert b"SECRET" not in Path(f"/proc/{tv.p.pid}/cmdline").read_bytes()
    tv.tap("ESC")
    assert not tv.get("fullscreen")
    tv.tap("ESC")
    tv.p.wait(timeout=5)
    tv.close()
    assert json.loads(tv.state.read_text(errors="replace"))["monitor"] == "DP-1", "quitting with Esc does not forget the monitor"
    tv = Tv(tmp, **pc)
    tv.tap("f")
    tv.tap("ENTER", 1)
    assert tv.file() == "Series - S01E02.mkv", "the position is saved after a first empty start"
    # An episode that arrives while watching the last one is queued; an unreadable one does not lose your place.
    tv.tap("PGDWN", 1)
    clip(Path(tmp, "MiniTV", "Series", "Series - S01E04.mkv"))
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Series - S01E04.mkv" and not tv.get("pause"), tv.file()
    tv.cmd("set_property", "time-pos", 12)
    time.sleep(0.5)
    tv.close()
    Path(tmp, "MiniTV", "Series", "Series - S01E04.mkv").chmod(0)
    tv = Tv(tmp, **pc)
    tv.tap("ENTER", 1)
    tv.tap("ENTER", 1)
    tv.close()
    m = json.loads(tv.state.read_text(errors="replace"))["series"]["Series"]
    assert m["file"] == "Series - S01E04.mkv" and m["t"] >= 12, m
    # The last episode deleted while watching it: the series is over, it does not start again by itself.
    Path(tmp, "MiniTV", "Series", "Series - S01E04.mkv").chmod(0o644)
    tv = Tv(tmp, **pc)
    tv.tap("ENTER", 1)
    Path(tmp, "MiniTV", "Series", "Series - S01E04.mkv").unlink()
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Series - S01E01.mkv" and tv.get("pause"), tv.file()
    tv.close()

    # .m3u files: list of episodes, live channel, link that does not respond.
    web, lists = Path(tmp, "web"), Path(tmp, "lists")
    for n in (1, 2):
        clip(web / f"6443{n}.mkv", 20)
    (web / "tv").mkdir()
    (web / "live.ts").write_bytes((web / "64431.mkv").read_bytes())
    http = serve(web)
    base = f"http://127.0.0.1:{http.server_port}"
    hls = subprocess.Popen(["ffmpeg", "-nostdin", "-v", "quiet", "-re", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=10", "-c:v", "libx264", "-preset", "ultrafast", "-g", "10",
                            "-f", "hls", "-hls_time", "1", "-hls_list_size", "10", "-hls_flags", "delete_segments", web / "tv" / "live.m3u8"])
    try:
        for name, text in {
            "Channel/channel.m3u": f"{base}/tv/live.m3u8\n",
            "Zeta/channel.m3u": f"{base}/live.ts\n",
            "Dead/x.m3u": f"{base}/missing.mkv\n",
            "Series/episodes.m3u": chr(0xFEFF) + f"#EXTM3U\r\n#EXTINF:-1 group-title=\"a, b\",Series - S01E01 - One\r\n{base}/64431.mkv\r\n{base}/64431.mkv\r\n\r\n{base}/64432.mkv\r\nfile:///etc/passwd\r\n",
        }.items():
            (lists / name).parent.mkdir(parents=True)
            (lists / name).write_text(text, newline="")
        time.sleep(12)
        (Path(tmp) / "state.json").unlink()
        tv = Tv(tmp, lists, **pc)
        assert tv.get("path") is None, "links do not open by themselves in the menu"
        tv.tap("ENTER", 3)
        assert tv.file() == "live.m3u8" and tv.get("time-pos") > 2 and not tv.get("pause"), "a live stream starts from now"
        tv.tap("RIGHT")
        tv.tap("ENTER", 0.6)
        assert tv.get("pause"), "on a PC the menu stops a live stream too"
        tv.tap("ENTER", 2)
        assert not tv.get("pause")
        tv.tap("SPACE")
        first = tv.get("playlist/0/id")
        time.sleep(20.5)
        assert tv.get("pause") and tv.get("playlist/0/id") == first, "the menu waits, it does not resume by itself"
        tv.tap("SPACE", 3)
        assert tv.get("playlist/0/id") != first and not tv.get("pause"), "after a long pause it jumps back to now"
        tv.tap("ENTER", 0.6)
        tv.tap("DOWN", 0.6)
        assert tv.get("path") is None
        tv.tap("UP", 1)
        assert tv.file() == "Channel.jpg", "a channel shows the last frame watched too"
        tv.tap("DOWN", 1)
        assert tv.get("path") is None
        tv.tap("ENTER", 1.5)
        assert tv.get("path") is None and tv.get("idle-active"), "link that does not respond: back to the menu"
        tv.tap("DOWN")
        tv.tap("ENTER", 2.5)
        assert tv.file() == "64431.mkv"
        tv.cmd("set_property", "time-pos", 19)
        time.sleep(3)
        assert tv.file() == "64432.mkv", "the episodes in the list play in order: " + tv.file()
        tv.cmd("set_property", "time-pos", 11)
        time.sleep(1)
        tv.tap("ESC")
        tv.p.wait(timeout=5)
        tv.close()
        s = json.loads(tv.state.read_text())["series"]
        assert s["Channel"].get("dur") is None, s
        tv = Tv(tmp, lists, **pc)
        assert tv.file() == "Series.jpg" and tv.get("width") == 320, "the menu shows the last frame, without opening the link"
        assert tv.get("current-ao") == "null", "the audio output stays awake behind the frame"
        time.sleep(1.5)
        assert tv.file() == "Series.jpg", "the frame stays still"
        tv.tap("LEFT", 1)
        assert tv.get("path") is None, "the frame belongs to another episode"
        tv.cmd("set_property", "aid", 2)     # as if chosen for another series
        tv.tap("RIGHT", 1)
        assert tv.file() == "Series.jpg"
        tv.tap("ENTER", 1.5)
        assert tv.get("options/aid") == "auto", "the audio of another series does not pass to this one"
        assert tv.file() == "64432.mkv" and 6 <= tv.get("time-pos") < 11, "resumes from the same episode, 5 seconds earlier"
        tv.tap("ENTER", 0.6)
        tv.tap("DOWN", 0.6)
        tv.tap("ENTER", 2)
        assert tv.file() == "live.ts"
        tv.close()
        assert json.loads(tv.state.read_text())["series"]["Zeta"].get("dur") is None, "a .ts link is a live stream"
        Path(tmp, "Series.jpg").unlink()
        tv = Tv(tmp, lists, **pc)
        tv.tap("UP", 1.5)
        assert tv.file() == "64432.mkv" and tv.get("pause") and tv.get("time-pos") > 5, "without a saved frame the real point is loaded"
        tv.close()
        # A live channel has no episodes to count: it asks after a while.
        Path(tmp, "one").mkdir()
        Path(tmp, "one", "x.m3u").write_text(f"{base}/live.ts\n")
        (Path(tmp) / "state.json").write_text(json.dumps({"series": {}, "ask": 2}))
        tv = Tv(tmp, Path(tmp, "one"), MINITV_ASK="3")
        tv.tap("ENTER", 4)
        assert not tv.get("pause"), "two hours, not one"
        time.sleep(3)
        assert tv.get("pause"), "asks"
        tv.p.wait(timeout=10)
        tv.close()
        # A channel that drops comes back by itself, also if it dropped behind the menu; one that never opened goes back to the menu.
        (Path(tmp) / "state.json").unlink()
        tv = Tv(tmp, Path(tmp, "one"))
        tv.tap("ENTER", 2)
        tv.tap("DOWN")
        tv.hold("ENTER", 0.9)
        assert not tv.get("pause"), "a live stream keeps going behind the menu, even after turning off was cancelled"
        tv.tap("ENTER", 2)
        for behind in False, True:
            assert tv.file() == "live.ts" and not tv.get("pause")
            (web / "live.ts").rename(web / "away.ts")
            if behind:
                tv.tap("DOWN")
            tv.cmd("set_property", "time-pos", 19)
            time.sleep(8 if not behind else 18)
            assert tv.get("path") is None
            (web / "away.ts").rename(web / "live.ts")
            time.sleep(5)
        assert tv.file() == "live.ts" and not tv.get("pause"), "back from behind the menu too"
        tv.close()
        (web / "live.ts").rename(web / "away.ts")
        tv = Tv(tmp, Path(tmp, "one"))
        tv.tap("ENTER", 2)
        (web / "away.ts").rename(web / "live.ts")
        time.sleep(5)
        assert tv.file() != "live.ts", "never opened: it does not insist"
        tv.close()
        # A channel name comes from the list: it must not be able to write outside the state folder.
        inside = Path(tmp, "a", "b")
        inside.mkdir(parents=True)
        Path(tmp, "odd").mkdir()
        Path(tmp, "odd", "x.m3u").write_text(f"#EXTINF:-1,../../Outside\n{base}/live.ts\n#EXTINF:-1,Zeta\n{base}/live.ts?2\n")
        tv = Tv(inside, Path(tmp, "odd"), **pc)
        tv.tap("ENTER", 2)
        tv.tap("SPACE", 1)
        tv.close()
        assert (inside / "..%2F..%2FOutside.jpg").exists() and not Path(tmp, "Outside.jpg").exists()
        # The server keeps answering but the channel stands still: it is opened again.
        Path(tmp, "stuck").mkdir()
        Path(tmp, "stuck", "x.m3u").write_text(f"{base}/tv/live.m3u8\n")
        (Path(tmp) / "state.json").unlink()
        tv = Tv(tmp, Path(tmp, "stuck"))
        tv.tap("ENTER", 3)
        first = tv.get("playlist/0/id")
        assert tv.get("time-pos") > 0
        hls.kill()
        time.sleep(25)
        assert tv.get("playlist/0/id") == first, "a short stop is left alone"
        time.sleep(25)
        assert tv.get("playlist/0/id") != first and not tv.get("pause"), "opened again"
        tv.close()
    finally:
        hls.kill()
        hls.wait()
        http.shutdown()

    # The network drops mid-episode: it carries on from there by itself. A long name that is not UTF-8 does not stop the program.
    clip(web / "cut.mkv", 90)
    http, net = serve(web), Path(tmp, "net")
    base = f"http://127.0.0.1:{http.server_port}"
    (net / "Net").mkdir(parents=True)
    (net / "Net" / "x.m3u").write_bytes(b"#EXTINF:-1," + b"caf\xe9 " * 30 + f"\n{base}/cut.mkv\n{base}/64432.mkv\n".encode())
    (Path(tmp) / "state.json").unlink()
    tv = Tv(tmp, net, **pc)
    tv.tap("ENTER", 3)
    assert tv.file() == "cut.mkv"
    tv.cmd("set_property", "speed", 8)
    for _ in range(100):
        if tv.get("path") is None:
            break
        time.sleep(0.1)
    assert tv.get("path") is None, "dropped"
    # It drops again and again right after coming back: the episode is not skipped and the position does not slip back.
    http.cut = 0.31
    tv.cmd("set_property", "speed", 1)
    time.sleep(20)
    http.cut = 1
    time.sleep(9)
    t = tv.get("time-pos")
    assert tv.file() == "cut.mkv" and not tv.get("pause") and 23 < t < 40, t
    tv.close()
    # The server stops sending, then closes just after the player has given up on it.
    http.cut = 1 / 3
    http.closed.clear()
    tv.state.unlink()
    tv = Tv(tmp, net, **pc)
    tv.tap("ENTER", 2)
    tv.cmd("set_property", "speed", 8)
    p = None
    while tv.get("time-pos") != p:
        p = tv.get("time-pos")
        time.sleep(0.4)
    time.sleep(30.4)
    http.closed.set()
    http.cut = 1
    tv.cmd("set_property", "speed", 1)
    time.sleep(6)
    assert tv.file() == "cut.mkv" and not tv.get("pause") and tv.get("time-pos") > p - 6, (p, tv.file(), tv.get("time-pos"))
    tv.tap("SPACE")
    assert tv.get("pause"), "the keys still work"
    tv.close()
    # Three times at the same point: the declared duration is wrong, so it moves on.
    http.cut = 1 / 3
    tv.state.unlink()
    tv = Tv(tmp, net, **pc)
    tv.tap("ENTER", 2)
    tv.cmd("set_property", "speed", 8)
    while tv.get("path"):
        time.sleep(0.1)
    tv.cmd("set_property", "speed", 1)
    time.sleep(9)
    assert tv.file() != "64432.mkv", "not at the second time"
    for _ in range(300):
        if tv.file() == "64432.mkv":
            break
        time.sleep(0.1)
    assert tv.file() == "64432.mkv", tv.file()
    tv.close()
    http.shutdown()

    # When set to three, after three episodes with no input it asks before the fourth; a press carries on, no answer turns it off.
    for n in range(1, 10):
        clip(Path(tmp, "many", "Long", f"0{n}.mkv"), 2)
    (Path(tmp) / "state.json").write_text(json.dumps({"series": {}, "ask": 3}))
    tv = Tv(tmp, Path(tmp, "many"), MINITV_ASK="8")
    tv.tap("ENTER", 10)
    assert tv.file() == "04.mkv" and tv.get("pause") and tv.get("time-pos") < 0.5, tv.file()
    tv.tap("ENTER", 1)
    assert tv.file() == "04.mkv" and not tv.get("pause"), "a press carries on"
    tv.p.wait(timeout=30)
    tv.close()
    m = json.loads(tv.state.read_text())["series"]["Long"]
    assert m["file"] == "07.mkv" and m["t"] < 0.5, m
    # At first it never asks. T changes the number of episodes, from the menu or while watching, and it is remembered.
    (Path(tmp) / "state.json").write_text(json.dumps({"series": {"Long": {"t": 0}}}))
    tv = Tv(tmp, Path(tmp, "many"))
    tv.tap("ENTER", 10)
    assert tv.file() > "04.mkv" and not tv.get("pause"), "never asks: " + tv.file()
    tv.tap("t", 4)
    assert tv.get("pause"), "asks after one"
    tv.tap("DOWN")
    for want in 2, 3, 0, 1:
        tv.tap("t", 0.2)
        assert json.loads(tv.state.read_text())["ask"] == want
    tv.close()
    tv = Tv(tmp, Path(tmp, "many"))
    tv.tap("ENTER", 5)
    assert tv.get("pause"), "remembered"
    tv.close()

    # While it asks, seeking does nothing; choosing never takes the question away. T in the menu starts the 15 seconds again.
    (Path(tmp) / "state.json").write_text(json.dumps({"series": {}, "ask": 3}))
    tv = Tv(tmp, Path(tmp, "many"), MINITV_ASK="5", MINITV_PC="1")
    tv.tap("ENTER", 8)
    assert tv.file() == "04.mkv" and tv.get("pause")
    tv.tap("RIGHT")
    assert tv.get("time-pos") < 0.5, "no seeking behind the question"
    tv.tap("t", 7)
    assert tv.p.poll() is None and tv.get("pause"), "never: it does not turn off"
    tv.close()
    tv = Tv(tmp, choice)
    tv.tap("ENTER")
    tv.tap("DOWN", 12)
    tv.tap("t", 6)
    assert tv.get("pause"), "the 15 seconds start again"
    tv.close()

    # H shows the keys and stops the episode; H again or Esc goes back to it, without quitting.
    tv = Tv(tmp, choice)
    tv.tap("ENTER")
    for close in "h", "ESC":
        tv.tap("h")
        assert tv.get("pause")
        tv.tap(close)
        assert tv.p.poll() is None and not tv.get("pause"), close
    tv.tap("DOWN")
    tv.tap("h", 16)
    assert tv.get("pause"), "the menu waits while the keys are shown"
    tv.close()

    # On the TV the PC keys do nothing.
    tv = Tv(tmp, series)
    tv.tap("ENTER")
    v = tv.get("volume")
    for key in "SPACE", "s", "RIGHT":
        tv.tap(key)
    assert not tv.get("pause") and tv.get("volume") == v + 5 and tv.get("time-pos") < 10
    tv.close()

    # Started by a program that has closed, there is nobody to read the output: the warning for a click must not end it.
    # Without the IPC socket, which hides the problem: with it, mpv ignores the signal by itself.
    click = Path(tmp, "click.lua")
    click.write_text('mp.add_timeout(1, function() mp.commandv("keypress", "MBTN_LEFT") mp.add_timeout(1, function() mp.command("quit 5") end) end)')
    p = subprocess.Popen([HERE / "minitv", series, "--vo=null", "--ao=null", f"--script={click}"],
                         env={**os.environ, "MINITV_STATE": f"{tmp}/state.json"}, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    p.stdout.close()
    assert p.wait(timeout=20) == 5, p.returncode
print("All good")
