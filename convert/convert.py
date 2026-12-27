#!/usr/bin/env python3
"""Converts series to the mini TV format: 8-bit H.265, 1024x600 at most, stereo audio.

Usage:  convert.py SOURCE DESTINATION [--follow]

SOURCE contains one folder per series; DESTINATION ends up with the same structure.
The originals are never touched and episodes already converted are skipped.
With --follow it keeps running and converts new episodes as you add them.
"""
import argparse
import json
import os
import subprocess
import sys
import time
from pathlib import Path

VIDEO = {".mkv", ".mp4", ".avi", ".m4v", ".mov", ".webm", ".ts", ".m2ts", ".mpg", ".mpeg", ".wmv", ".flv", ".ogm"}
# First square pixels (DVDs do not have them), then the size of the screen.
SCALE = "scale=trunc(iw*sar/2)*2:ih,setsar=1,scale=w='min(1024,iw)':h='min(600,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
SETTLE = 60     # with --follow, seconds without changes before a file is considered fully copied


def subtitle_codecs(src):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "s", "-show_entries", "stream=codec_name", "-of", "json", src],
        capture_output=True, text=True, check=True,
    ).stdout
    return [s.get("codec_name") for s in json.loads(out).get("streams", [])]


def duration(path):
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "json", path],
                         capture_output=True, text=True, check=True).stdout
    return float(json.loads(out).get("format", {}).get("duration", 0))


def convert(src, dst):
    """Writes to a temporary file and only renames it at the end: an interruption leaves no half-made episodes."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    part = dst.with_name(f".{dst.stem}.partial.mkv")
    try:
        cmd = ["ffmpeg", "-nostdin", "-v", "error", "-stats", "-y", "-i", src,
               "-map", "0:V:0", "-map", "0:a?", "-map", "0:s?", "-map", "0:t?",
               "-vf", SCALE, "-c:v", "libx265", "-preset", "medium", "-crf", "26", "-x265-params", "log-level=error", "-pix_fmt", "yuv420p",
               "-c:a", "aac", "-ac", "2", "-b:a", "128k", "-c:s", "copy", "-c:t", "copy"]
        for i, codec in enumerate(subtitle_codecs(src)):
            if codec == "mov_text":     # MP4 subtitles cannot go into an MKV as they are
                cmd += [f"-c:s:{i}", "srt"]
        subprocess.run([*cmd, part], check=True)
        os.replace(part, dst)
    finally:
        part.unlink(missing_ok=True)


def pending(src_root, dst_root, settle=0):
    """Episodes to convert, as (source, destination) pairs."""
    seen = set()
    for src in sorted(src_root.rglob("*")):
        rel = src.relative_to(src_root)
        if src.suffix.lower() not in VIDEO or not src.is_file() or any(p.startswith(".") for p in rel.parts):
            continue
        if len(rel.parts) < 2:
            print(f"Skipping {rel}: it must go in the folder of its series", file=sys.stderr)
            continue
        dst = dst_root / rel.with_suffix(".mkv")
        if dst in seen:
            print(f"Skipping {rel}: there is already an episode with the same name", file=sys.stderr)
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
            was, now = duration(src), duration(dst)
            if now < was * 0.9:     # ffmpeg is happy with half a file; only a warning, some originals declare a wrong duration
                print(f"      Check it before deleting the original: it lasts {now:.0f} s instead of {was:.0f}", file=sys.stderr, flush=True)
            print(f"      {src.stat().st_size / 1e6:.0f} MB -> {dst.stat().st_size / 1e6:.0f} MB", flush=True)
        except (subprocess.CalledProcessError, OSError, ValueError) as e:
            failed[src] = src.stat().st_mtime if src.exists() else 0
            print(f"      Not converted: {e}", file=sys.stderr, flush=True)
    return len(todo)


def main():
    ap = argparse.ArgumentParser(description="Converts series to the mini TV format.")
    ap.add_argument("source", type=Path)
    ap.add_argument("destination", type=Path)
    ap.add_argument("--follow", action="store_true", help="keep running and convert new episodes")
    a = ap.parse_args()
    src, dst = a.source.resolve(), a.destination.resolve()
    if not src.is_dir():
        ap.error(f"{src} is not a folder")
    if dst == src or src in dst.parents or dst in src.parents:
        ap.error("source and destination must be two separate folders")
    os.nice(10)     # the PC stays responsive while converting
    failed = {}
    if not run(src, dst, failed, SETTLE if a.follow else 0) and not a.follow:
        print("Nothing to convert: everything is ready.")
    while a.follow:
        time.sleep(30)
        run(src, dst, failed, SETTLE)
    if failed:
        print(f"{len(failed)} episodes not converted, see the messages above.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit("\nInterrupted: run the same command again to resume.")
