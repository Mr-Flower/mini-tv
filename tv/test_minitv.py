"""Prova il programma della TV con mpv e serie finte. Uso: python3 test_minitv.py"""
import json
import os
import socket
import subprocess
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).parent


class Tv:
    def __init__(self, tmp, serie=None, **extra):
        self.sock = f"{tmp}/mpv.sock"
        Path(self.sock).unlink(missing_ok=True)
        self.state = Path(tmp, "stato.json")
        env = {**os.environ, "MINITV_STATO": str(self.state), **extra}
        self.p = subprocess.Popen([HERE / "minitv", *([serie] if serie else []), "--vo=null", "--ao=null", f"--input-ipc-server={self.sock}"],
                                  env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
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


def clip(path, secs=30):
    path.parent.mkdir(parents=True, exist_ok=True)
    srt = path.with_suffix(".tmp")
    srt.write_text("1\n00:00:00,000 --> 00:01:00,000\nCiao\n")
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", f"testsrc2=s=320x180:r=10:d={secs}", "-f", "lavfi", "-i", f"sine=d={secs}",
                    "-f", "srt", "-i", srt, "-f", "srt", "-i", srt, "-map", "0", "-map", "1", "-map", "2", "-map", "3", "-metadata:s:s:0", "title=Cartelli", "-metadata:s:s:1",
                    "language=ita", "-disposition:s:0", "default", "-c:v", "libx264", "-preset", "ultrafast", path], check=True)
    srt.unlink()


with tempfile.TemporaryDirectory() as tmp:
    serie = Path(tmp, "serie")
    clip(serie / "Anime" / "Anime - S01E02 - Secondo.mkv")
    clip(serie / "Anime" / "Anime - S01E10 - Decimo.mkv")
    clip(serie / "Anime" / "Anime - S01E01 - Primo.mkv", 4)
    clip(serie / "Lupin" / "Stagione 1" / "1x01.mkv")
    (serie / "Rotta").mkdir()
    (serie / "Rotta" / "01.mkv").write_bytes(b"rovinato")
    clip(serie / "Rotta" / "02.mkv")

    tv = Tv(tmp, serie)
    assert tv.file() == "Anime - S01E01 - Primo.mkv" and tv.get("pause"), "menu con anteprima ferma"
    tv.tap("ENTER", 1)
    assert not tv.get("pause") and tv.get("current-tracks/sub/title") == "Cartelli"
    time.sleep(4.5)
    assert tv.file() == "Anime - S01E02 - Secondo.mkv" and not tv.get("pause"), "dopo l'1 viene il 2: " + tv.file()
    v = tv.get("volume")
    tv.tap("RIGHT")
    tv.tap("m")
    assert tv.get("volume") == v + 5 and tv.get("mute")
    tv.tap("LEFT")
    assert tv.get("volume") == v and not tv.get("mute")
    tv.hold("m", 0.8)
    assert not tv.get("mute"), "tenere premuto non mette il muto"
    tv.tap("RIGHT")
    assert tv.get("current-tracks/sub/lang") == "ita" and tv.get("volume") == v
    tv.tap("m")
    assert not tv.get("mute") and not tv.get("pause")
    tv.tap("ENTER")
    assert tv.get("pause")
    t = tv.get("time-pos")

    # Il menu mostra le altre serie ma cambia solo su conferma, e senza tocchi torna all'episodio.
    tv.tap("DOWN")
    tv.tap("DOWN", 1)
    assert tv.file() == "1x01.mkv" and tv.get("pause")
    tv.tap("UP", 1)
    assert tv.file() == "Anime - S01E02 - Secondo.mkv" and abs(tv.get("time-pos") - t) < 0.5, "ripresa al punto giusto"
    tv.tap("ENTER", 0.5)
    assert not tv.get("pause")
    tv.tap("DOWN")
    tv.tap("DOWN", 1)
    assert tv.file() == "1x01.mkv"
    time.sleep(15)
    assert tv.file() == "Anime - S01E02 - Secondo.mkv" and not tv.get("pause"), "torna da solo"

    tv.hold("ENTER", 0.9)
    assert not tv.get("pause"), "spegnimento annullato"
    tv.cmd("set_property", "time-pos", 12)
    time.sleep(0.5)
    tv.hold("ENTER", 2.3)
    tv.p.wait(timeout=5)
    tv.close()
    s = json.loads(tv.state.read_text())
    assert s["ultima"] == "Anime" and 12 <= s["serie"]["Anime"]["t"] < 14, s

    # Riaccensione: stessa serie, stesso punto, stessi sottotitoli.
    tv = Tv(tmp, serie)
    assert tv.file() == "Anime - S01E02 - Secondo.mkv" and tv.get("time-pos") > 11.5
    tv.tap("ENTER")
    assert tv.get("current-tracks/sub/lang") == "ita"
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Anime - S01E10 - Decimo.mkv" and tv.get("current-tracks/sub/lang") == "ita"
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.get("pause") and tv.file() == "Anime - S01E01 - Primo.mkv", "fine serie: menu, dal primo"

    # Un file rovinato viene saltato.
    tv.tap("DOWN")
    tv.tap("DOWN", 1)
    tv.tap("ENTER", 1)
    tv.tap("ENTER", 1)
    assert tv.file() == "02.mkv" and not tv.get("pause"), tv.file()
    tv.close()

    empty = Path(tmp, "vuota")
    empty.mkdir()
    tv = Tv(tmp, empty)
    tv.tap("ENTER")
    tv.tap("DOWN")
    (serie / "Lupin").rename(empty / "Lupin")
    time.sleep(6)
    assert tv.file() == "1x01.mkv", "una serie nuova compare da sola"
    tv.close()

    # Versione PC: si sceglie la cartella, si va avanti e indietro.
    sfusi = Path(tmp, "Puntate sfuse")
    for n in (1, 2, 3):
        clip(sfusi / f"Serie - S01E0{n}.mkv")
    (Path(tmp, "bin")).mkdir()
    kdialog = Path(tmp, "bin", "kdialog")
    kdialog.write_text(f"#!/bin/sh\necho '{sfusi}'\n")
    kdialog.chmod(0o755)
    (Path(tmp) / "stato.json").unlink()
    pc = {"MINITV_PC": "1", "XDG_CURRENT_DESKTOP": "KDE", "PATH": f"{tmp}/bin:{os.environ['PATH']}"}
    tv = Tv(tmp, **pc)
    assert tv.get("path") is None, "all'apertura chiede la cartella"
    tv.tap("ENTER", 1.5)
    assert tv.file() == "Serie - S01E01.mkv" and tv.get("pause")
    tv.tap("d")
    assert tv.get("time-pos") < 1, "nel menu non si sposta"
    tv.tap("ENTER")
    tv.tap("d")
    tv.tap("d")
    t = tv.get("time-pos")
    assert 20 <= t < 24, t
    tv.tap("a")
    assert 10 <= tv.get("time-pos") < 14
    tv.tap("PGDWN", 1)
    assert tv.file() == "Serie - S01E02.mkv" and tv.get("time-pos") < 3 and not tv.get("pause")
    tv.tap("PGUP", 1)
    tv.tap("PGUP", 1)
    assert tv.file() == "Serie - S01E01.mkv" and tv.get("time-pos") < 3
    tv.tap("f")
    assert tv.get("fullscreen")
    tv.tap("ESC")
    assert not tv.get("fullscreen"), "Esc esce prima dallo schermo intero"
    tv.tap("PGDWN", 1)
    tv.tap("o")
    assert tv.get("path") is None
    tv.close()
    tv = Tv(tmp, **pc)
    tv.tap("ENTER", 1)
    assert tv.file() == "Serie - S01E02.mkv", "la cartella recente è già la prima della lista"
    tv.close()

    # Sulla TV i tasti del PC non fanno nulla.
    tv = Tv(tmp, serie)
    tv.tap("ENTER")
    tv.tap("d")
    assert tv.get("time-pos") < 5
    tv.close()
print("Tutto a posto")
