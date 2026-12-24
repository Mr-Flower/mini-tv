#!/bin/sh
# Crea MiniTV-x86_64.AppImage. Uso: crea.sh APPIMAGETOOL RUNTIME
# RUNTIME è il runtime di tipo 2 (github.com/AppImage/type2-runtime). mpv non è incluso: si usa quello del sistema.
set -e
qui=$(dirname "$(readlink -f "$0")")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cp -R "$qui/../mpv" "$qui/../minitv" "$qui/AppRun" "$qui/minitv.desktop" "$qui/minitv.svg" "$dir"
ln -s minitv.svg "$dir/.DirIcon"
chmod +x "$dir/AppRun" "$dir/minitv"
ARCH=x86_64 "$1" --no-appstream --runtime-file "$2" "$dir" "$qui/../../MiniTV-x86_64.AppImage"
