#!/usr/bin/env python3
"""Converte le serie nel formato della mini TV: H.265 a 8 bit, al massimo 1024x600, audio stereo.

Uso:  converti.py ORIGINALI DESTINAZIONE [--segui]

ORIGINALI contiene una cartella per serie; in DESTINAZIONE si ritrova la stessa struttura.
Gli originali non vengono mai toccati e gli episodi già convertiti vengono saltati.
Con --segui resta attivo e converte i nuovi episodi man mano che li aggiungi.
"""
import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

VIDEO = {".mkv", ".mp4", ".avi", ".m4v", ".mov", ".webm", ".ts", ".m2ts", ".mpg", ".mpeg", ".wmv", ".flv", ".ogm"}
# Prima i pixel quadrati (i DVD non li hanno), poi la misura dello schermo.
SCALE = "scale=trunc(iw*sar/2)*2:ih,setsar=1,scale=w='min(1024,iw)':h='min(600,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
SETTLE = 60     # con --segui, secondi senza modifiche prima di considerare finita la copia di un file


def subtitle_codecs(src):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "s", "-show_entries", "stream=codec_name", "-of", "json", src],
        capture_output=True, text=True, check=True,
    ).stdout
    return [s.get("codec_name") for s in json.loads(out).get("streams", [])]


def convert(src, dst):
    """Scrive in un file provvisorio e lo rinomina solo alla fine: un'interruzione non lascia episodi a metà."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    part = dst.with_name(f".{dst.stem}.parziale.mkv")
    try:
        cmd = ["ffmpeg", "-nostdin", "-v", "error", "-stats", "-y", "-i", src,
               "-map", "0:V:0", "-map", "0:a?", "-map", "0:s?", "-map", "0:t?",
               "-vf", SCALE, "-c:v", "libx265", "-preset", "medium", "-crf", "26", "-x265-params", "log-level=error", "-pix_fmt", "yuv420p",
               "-c:a", "aac", "-ac", "2", "-b:a", "128k", "-c:s", "copy", "-c:t", "copy"]
        for i, codec in enumerate(subtitle_codecs(src)):
            if codec == "mov_text":     # i sottotitoli degli MP4 non entrano così come sono in un MKV
                cmd += [f"-c:s:{i}", "srt"]
        subprocess.run([*cmd, part], check=True)
        os.replace(part, dst)
    finally:
        part.unlink(missing_ok=True)


def pending(src_root, dst_root, settle=0):
    """Episodi da convertire, come coppie (originale, destinazione)."""
    seen = set()
    for src in sorted(src_root.rglob("*")):
        rel = src.relative_to(src_root)
        if src.suffix.lower() not in VIDEO or not src.is_file() or any(p.startswith(".") for p in rel.parts):
            continue
        if len(rel.parts) < 2:
            print(f"Salto {rel}: va messo nella cartella della sua serie", file=sys.stderr)
            continue
        dst = dst_root / rel.with_suffix(".mkv")
        if dst in seen:
            print(f"Salto {rel}: c'è già un episodio con lo stesso nome", file=sys.stderr)
            continue
        seen.add(dst)
        info = src.stat()
        if dst.exists() and dst.stat().st_mtime >= info.st_mtime:
            continue
        if time.time() - info.st_mtime >= settle or not settle:
            yield src, dst


def run(src_root, dst_root, failed, settle=0):
    todo = [(s, d) for s, d in pending(src_root, dst_root, settle) if failed.get(s) != s.stat().st_mtime]
    for n, (src, dst) in enumerate(todo, 1):
        print(f"[{n}/{len(todo)}] {src.relative_to(src_root)}", flush=True)
        try:
            convert(src, dst)
            print(f"      {src.stat().st_size / 1e6:.0f} MB -> {dst.stat().st_size / 1e6:.0f} MB", flush=True)
        except (subprocess.CalledProcessError, OSError) as e:
            failed[src] = src.stat().st_mtime if src.exists() else 0
            print(f"      Non convertito: {e}", file=sys.stderr, flush=True)
    return len(todo)


def main():
    ap = argparse.ArgumentParser(description="Converte le serie nel formato della mini TV.")
    ap.add_argument("originali", type=Path)
    ap.add_argument("destinazione", type=Path)
    ap.add_argument("--segui", action="store_true", help="resta attivo e converte i nuovi episodi")
    a = ap.parse_args()
    src, dst = a.originali.resolve(), a.destinazione.resolve()
    if not src.is_dir():
        ap.error(f"{src} non è una cartella")
    if dst == src or src in dst.parents or dst in src.parents:
        ap.error("originali e destinazione devono essere due cartelle separate")
    os.nice(10)     # il PC resta reattivo mentre converte
    failed = {}
    if not run(src, dst, failed, SETTLE if a.segui else 0) and not a.segui:
        print("Niente da convertire: è già tutto pronto.")
    while a.segui:
        time.sleep(30)
        run(src, dst, failed, SETTLE)
    if failed:
        print(f"{len(failed)} episodi non convertiti, vedi i messaggi sopra.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit("\nInterrotto: rilancia lo stesso comando per riprendere.")
