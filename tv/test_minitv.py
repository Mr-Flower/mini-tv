"""Prova il programma della TV con mpv e serie finte. Uso: python3 test_minitv.py"""
import atexit
import json
import os
import socket
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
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
    """Server web che permette di saltare avanti nei file, come fanno NAS e Jellyfin."""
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
                # "tagliato": il server cade dopo un terzo del file
                self.wfile.write(data[start:len(data) // 3 if "tagliato" in self.path else None])
            except OSError:
                pass

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Files)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def clip(path, secs=30, audio=("und",)):
    path.parent.mkdir(parents=True, exist_ok=True)
    srt = path.with_suffix(".tmp")
    srt.write_text(f"1\n00:00:00,000 --> 00:{secs // 60:02}:{secs % 60:02},000\nCiao\n")
    voices = [a for i, lang in enumerate(audio) for a in ("-map", "1", f"-metadata:s:a:{i}", f"language={lang}")]
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", f"testsrc2=s=320x180:r=10:d={secs}", "-f", "lavfi", "-i", f"sine=d={secs}",
                    "-f", "srt", "-i", srt, "-f", "srt", "-i", srt, "-map", "0", *voices, "-map", "2", "-map", "3", "-metadata:s:s:0", "title=Cartelli", "-metadata:s:s:1",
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
    assert tv.get("current-tracks/sub/lang") == "ita" and 6.5 < tv.get("time-pos") < 10, "dopo una riaccensione ripete 5 secondi"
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

    # Nel menu la manopola del volume sceglie l'episodio, che cambia solo su conferma. L'audio scelto vale per tutta la serie.
    scelta = Path(tmp, "scelta")
    for n in (1, 2, 3):
        clip(scelta / "Due" / f"0{n}.mkv", audio=("ita", "jpn"))
    clip(scelta / "Due" / "04.mkv")
    clip(scelta / "Una" / "02.mkv")
    (Path(tmp) / "stato.json").unlink()
    tv = Tv(tmp, scelta)
    v = tv.get("volume")
    tv.tap("LEFT", 1)
    assert tv.file() == "01.mkv", "prima del primo non c'è niente"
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
    assert tv.file() == "02.mkv" and tv.get("path").endswith("Una/02.mkv")
    tv.tap("UP", 1)
    assert tv.get("path").endswith("Due/02.mkv") and tv.get("time-pos") >= 12, "senza conferma resta l'episodio di prima"
    tv.tap("RIGHT", 1)
    time.sleep(15)
    assert tv.file() == "02.mkv" and tv.get("time-pos") >= 12 and not tv.get("pause"), "torna all'episodio che si guardava"
    tv.tap("DOWN")
    tv.tap("RIGHT")
    tv.tap("UP", 1)
    tv.tap("ENTER", 1)
    assert tv.file() == "03.mkv", "al bordo dell'elenco l'episodio scelto resta"
    tv.hold("m", 0.8)
    tv.tap("m")
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    tv.tap("RIGHT")
    assert tv.file() == "04.mkv" and tv.get("current-tracks/audio/id") == 1, "al cambio di episodio il pannello si chiude"
    tv.tap("ESC")
    tv.p.wait(timeout=5)
    tv.close()
    (Path(tmp) / "stato.json").unlink()

    empty = Path(tmp, "vuota")
    empty.mkdir()
    tv = Tv(tmp, empty)
    tv.tap("ENTER")
    tv.tap("DOWN")
    (serie / "Lupin").rename(empty / "Lupin")
    time.sleep(6)
    assert tv.file() == "1x01.mkv", "una serie nuova compare da sola"
    tv.close()

    # Versione PC: cartella MiniTV nella home, si va avanti e indietro.
    (Path(tmp) / "stato.json").unlink()
    pc = {"MINITV_PC": "1", "HOME": tmp}
    tv = Tv(tmp, **pc)
    tv.tap("ENTER")
    assert tv.get("path") is None and Path(tmp, "MiniTV").is_dir(), "la cartella si crea da sola"
    tv.close()
    for n in (1, 2, 3):
        clip(Path(tmp, "MiniTV", "Serie", f"Serie - S01E0{n}.mkv"))
    tv = Tv(tmp, **pc)
    assert tv.file() == "Serie - S01E01.mkv" and tv.get("pause"), "le serie nuove si vedono al riavvio"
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
    tv.close()
    s = json.loads(tv.state.read_text())
    # Un nome non UTF-8 (elenchi .m3u in Latin-1) non deve far finire i link tra gli argomenti di mpv.
    testo = json.dumps({"serie": {"Caff@ TV": {"t": 0, "file": "http://x/a.ts?password=SEGRETA"}, **s["serie"]}, "monitor": "DP-1", "ultima": "Serie"}, separators=(",", ":"))
    tv.state.write_bytes(testo.encode().replace(b"@", b"\xe8"))
    tv = Tv(tmp, **pc)
    assert tv.get("fullscreen") and tv.get("fs-screen-name") == "DP-1", "si riapre a schermo intero sullo stesso monitor"
    assert b"SEGRETA" not in Path(f"/proc/{tv.p.pid}/cmdline").read_bytes()
    tv.tap("ESC")
    assert not tv.get("fullscreen")
    tv.tap("ESC")
    tv.p.wait(timeout=5)
    tv.close()
    assert json.loads(tv.state.read_text(errors="replace"))["monitor"] == "DP-1", "uscire con Esc non fa dimenticare il monitor"
    tv = Tv(tmp, **pc)
    tv.tap("f")
    tv.tap("ENTER", 1)
    assert tv.file() == "Serie - S01E02.mkv", "dopo un primo avvio vuoto la posizione si salva"
    # Un episodio arrivato mentre si guarda l'ultimo va in fila; uno illeggibile non fa perdere il posto.
    tv.tap("PGDWN", 1)
    clip(Path(tmp, "MiniTV", "Serie", "Serie - S01E04.mkv"))
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Serie - S01E04.mkv" and not tv.get("pause"), tv.file()
    tv.cmd("set_property", "time-pos", 12)
    time.sleep(0.5)
    tv.close()
    Path(tmp, "MiniTV", "Serie", "Serie - S01E04.mkv").chmod(0)
    tv = Tv(tmp, **pc)
    tv.tap("ENTER", 1)
    tv.tap("ENTER", 1)
    tv.close()
    m = json.loads(tv.state.read_text(errors="replace"))["serie"]["Serie"]
    assert m["file"] == "Serie - S01E04.mkv" and m["t"] >= 12, m
    # L'ultimo episodio cancellato mentre lo si guarda: la serie è finita, non ricomincia da sola.
    Path(tmp, "MiniTV", "Serie", "Serie - S01E04.mkv").chmod(0o644)
    tv = Tv(tmp, **pc)
    tv.tap("ENTER", 1)
    Path(tmp, "MiniTV", "Serie", "Serie - S01E04.mkv").unlink()
    tv.cmd("set_property", "time-pos", 29)
    time.sleep(2.5)
    assert tv.file() == "Serie - S01E01.mkv" and tv.get("pause"), tv.file()
    tv.close()

    # File .m3u: elenco di episodi, canale in diretta, link che non risponde.
    web, liste = Path(tmp, "web"), Path(tmp, "liste")
    for n in (1, 2):
        clip(web / f"6443{n}.mkv", 20)
    (web / "tv").mkdir()
    (web / "diretta.ts").write_bytes((web / "64431.mkv").read_bytes())
    http = serve(web)
    base = f"http://127.0.0.1:{http.server_port}"
    hls = subprocess.Popen(["ffmpeg", "-nostdin", "-v", "quiet", "-re", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=10", "-c:v", "libx264", "-preset", "ultrafast", "-g", "10",
                            "-f", "hls", "-hls_time", "1", "-hls_list_size", "10", "-hls_flags", "delete_segments", web / "tv" / "live.m3u8"])
    try:
        for name, text in {
            "Canale/canale.m3u": f"{base}/tv/live.m3u8\n",
            "Zeta/canale.m3u": f"{base}/diretta.ts\n",
            "Rotto/x.m3u": f"{base}/manca.mkv\n",
            "Serie/episodi.m3u": chr(0xFEFF) + f"#EXTM3U\r\n#EXTINF:-1 group-title=\"a, b\",Serie - S01E01 - Uno\r\n{base}/64431.mkv\r\n{base}/64431.mkv\r\n\r\n{base}/64432.mkv\r\nfile:///etc/passwd\r\n",
        }.items():
            (liste / name).parent.mkdir(parents=True)
            (liste / name).write_text(text, newline="")
        time.sleep(12)
        (Path(tmp) / "stato.json").unlink()
        tv = Tv(tmp, liste, **pc)
        assert tv.get("path") is None, "i link non si aprono da soli nel menu"
        tv.tap("ENTER", 3)
        assert tv.file() == "live.m3u8" and tv.get("time-pos") > 2 and not tv.get("pause"), "la diretta parte da adesso"
        tv.tap("d")
        tv.tap("DOWN", 0.6)
        assert not tv.get("pause"), "la diretta va avanti dietro il menu"
        tv.hold("ENTER", 0.9)
        assert not tv.get("pause"), "anche dopo uno spegnimento annullato"
        tv.tap("ENTER", 2)
        assert not tv.get("pause")
        tv.tap("ENTER")
        first = tv.get("playlist/0/id")
        time.sleep(20.5)
        tv.tap("DOWN", 0.6)
        tv.tap("ENTER", 3)
        assert tv.get("playlist/0/id") != first and not tv.get("pause"), "dopo una pausa lunga riparte da adesso, anche dal menu"
        tv.tap("DOWN", 0.6)
        tv.tap("DOWN", 0.6)
        assert tv.get("path") is None
        tv.tap("UP", 1)
        assert tv.file() == "Canale.jpg", "anche un canale mostra l'ultimo fotogramma visto"
        tv.tap("DOWN", 1)
        assert tv.get("path") is None
        tv.tap("ENTER", 1.5)
        assert tv.get("path") is None and tv.get("idle-active"), "link che non risponde: si torna al menu"
        tv.tap("DOWN")
        tv.tap("ENTER", 2.5)
        assert tv.file() == "64431.mkv"
        tv.cmd("set_property", "time-pos", 19)
        time.sleep(3)
        assert tv.file() == "64432.mkv", "gli episodi dell'elenco vanno in fila: " + tv.file()
        tv.cmd("set_property", "time-pos", 11)
        time.sleep(1)
        tv.tap("ESC")
        tv.p.wait(timeout=5)
        tv.close()
        s = json.loads(tv.state.read_text())["serie"]
        assert s["Canale"].get("dur") is None, s
        tv = Tv(tmp, liste, **pc)
        assert tv.file() == "Serie.jpg" and tv.get("width") == 320, "nel menu c'è l'ultimo fotogramma, senza aprire il link"
        time.sleep(1.5)
        assert tv.file() == "Serie.jpg", "il fotogramma resta fermo"
        tv.tap("LEFT", 1)
        assert tv.get("path") is None, "il fotogramma è di un altro episodio"
        tv.tap("RIGHT", 1)
        assert tv.file() == "Serie.jpg"
        tv.tap("ENTER", 1.5)
        assert tv.file() == "64432.mkv" and 6 <= tv.get("time-pos") < 11, "riprende dallo stesso episodio, 5 secondi prima"
        tv.tap("DOWN", 0.6)
        tv.tap("DOWN", 0.6)
        tv.tap("ENTER", 2)
        assert tv.file() == "diretta.ts"
        tv.close()
        assert json.loads(tv.state.read_text())["serie"]["Zeta"].get("dur") is None, "un link .ts è una diretta"
        Path(tmp, "Serie.jpg").unlink()
        tv = Tv(tmp, liste, **pc)
        tv.tap("UP", 1.5)
        assert tv.file() == "64432.mkv" and tv.get("pause") and tv.get("time-pos") > 5, "senza fotogramma salvato si carica il punto vero"
        tv.close()
        # Il nome di un canale viene dall'elenco: non deve poter scrivere fuori dalla cartella dello stato.
        dentro = Path(tmp, "a", "b")
        dentro.mkdir(parents=True)
        Path(tmp, "strani").mkdir()
        Path(tmp, "strani", "x.m3u").write_text(f"#EXTINF:-1,../../Fuori\n{base}/diretta.ts\n#EXTINF:-1,Zeta\n{base}/diretta.ts?2\n")
        tv = Tv(dentro, Path(tmp, "strani"), **pc)
        tv.tap("ENTER", 2)
        tv.tap("ENTER", 1)
        tv.close()
        assert (dentro / "..%2F..%2FFuori.jpg").exists() and not Path(tmp, "Fuori.jpg").exists()
    finally:
        hls.kill()
        hls.wait()
        http.shutdown()

    # La rete cade a metà episodio: la posizione resta. Un nome lungo non UTF-8 non blocca il programma.
    clip(web / "tagliato.mkv", 90)
    http, rete = serve(web), Path(tmp, "rete")
    base = f"http://127.0.0.1:{http.server_port}"
    (rete / "Rete").mkdir(parents=True)
    (rete / "Rete" / "x.m3u").write_bytes(b"#EXTINF:-1," + b"perch\xf9 " * 30 + f"\n{base}/tagliato.mkv\n{base}/64432.mkv\n".encode())
    (Path(tmp) / "stato.json").unlink()
    tv = Tv(tmp, rete, **pc)
    tv.tap("ENTER", 3)
    assert tv.file() == "tagliato.mkv"
    tv.cmd("set_property", "speed", 8)
    time.sleep(7)
    assert tv.get("path") is None, "si torna al menu"
    tv.close()
    m = json.loads(tv.state.read_text())["serie"]["Rete"]
    assert m["file"].endswith("tagliato.mkv") and m["t"] > 10, m
    # Due volte nello stesso punto: la durata dichiarata è sbagliata, si va avanti.
    tv = Tv(tmp, rete, **pc)
    tv.tap("ENTER", 9)      # riparte 5 secondi prima
    tv.tap("ENTER", 4)
    assert tv.file() == "64432.mkv", tv.file()
    tv.close()
    http.shutdown()

    # Sulla TV i tasti del PC non fanno nulla.
    tv = Tv(tmp, serie)
    tv.tap("ENTER")
    tv.tap("d")
    assert tv.get("time-pos") < 5
    tv.close()
print("Tutto a posto")
