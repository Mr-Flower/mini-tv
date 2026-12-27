#!/bin/sh
# Builds MiniTV-x86_64.AppImage. Usage: build.sh APPIMAGETOOL RUNTIME
# RUNTIME is the type 2 runtime (github.com/AppImage/type2-runtime). mpv is not included: the system one is used.
set -e
here=$(dirname "$(readlink -f "$0")")
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cp -R "$here/../mpv" "$here/../minitv" "$here/AppRun" "$here/mini_tv.desktop" "$here/minitv.svg" "$here/../../LICENSE.md" "$dir"
ln -s minitv.svg "$dir/.DirIcon"
chmod +x "$dir/AppRun" "$dir/minitv"
ARCH=x86_64 "$1" --no-appstream --runtime-file "$2" "$dir" "$dir.AppImage"
# Moved into place: a file in use cannot be overwritten, but can be replaced
mv -f "$dir.AppImage" "$here/../../MiniTV-x86_64.AppImage"
