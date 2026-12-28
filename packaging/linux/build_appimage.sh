#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.3.3}"
VERSION="${VERSION#v}"
BUNDLE_DIR="build/linux/x64/release/bundle"
APPDIR="dist/Sona.AppDir"
OUT_APPIMAGE="dist/Sona-x86_64.AppImage"

rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib" "$APPDIR/usr/share/icons/hicolor/256x256/apps" "$APPDIR/usr/share/applications"

cp -a "$BUNDLE_DIR/." "$APPDIR/usr/bin/"
if [ -f "rust_core/target/release/libsona_core.so" ]; then
  cp "rust_core/target/release/libsona_core.so" "$APPDIR/usr/bin/lib/"
fi

# Bundle libmpv.so.2 when available so AppImage runs out-of-the-box
MPV_SO=$(ldconfig -p 2>/dev/null | awk '/libmpv\.so\.2/{print $4; exit}' || true)
if [ -n "${MPV_SO}" ] && [ -f "${MPV_SO}" ]; then
  cp -L "${MPV_SO}" "$APPDIR/usr/lib/"
fi

cp "assets/icons/sona_icon.png" "$APPDIR/sona.png"
cp "assets/icons/sona_icon.png" "$APPDIR/usr/share/icons/hicolor/256x256/apps/sona.png"

cat > "$APPDIR/sona.desktop" <<'DESKTOP'
[Desktop Entry]
Name=Sona
Comment=Minimalist cross-platform studio music player
Exec=sona %U
Icon=sona
Terminal=false
Type=Application
Categories=AudioVideo;Audio;Music;Player;
StartupWMClass=sona
DESKTOP
cp "$APPDIR/sona.desktop" "$APPDIR/usr/share/applications/sona.desktop"

cat > "$APPDIR/AppRun" <<'APPRUN'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "${0}")")"
export LD_LIBRARY_PATH="${HERE}/usr/lib:${HERE}/usr/bin/lib:${LD_LIBRARY_PATH:-}"
exec "${HERE}/usr/bin/sona" "$@"
APPRUN
chmod 755 "$APPDIR/AppRun"

if ! command -v appimagetool >/dev/null 2>&1; then
  mkdir -p dist/tools
  curl -fsSL "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage" -o dist/tools/appimagetool
  chmod +x dist/tools/appimagetool
  TOOL="dist/tools/appimagetool"
else
  TOOL="$(command -v appimagetool)"
fi

mkdir -p dist
ARCH=x86_64 "$TOOL" --appimage-extract-and-run "$APPDIR" "$OUT_APPIMAGE"
echo "Built $OUT_APPIMAGE"
