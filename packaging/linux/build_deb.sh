#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.8.0}"
VERSION="${VERSION#v}"
BUNDLE_DIR="build/linux/x64/release/bundle"
PKG_ROOT="dist/deb_pkg"
OUT_DEB="dist/sona_${VERSION}_amd64.deb"

rm -rf "$PKG_ROOT"
mkdir -p "$PKG_ROOT/DEBIAN"
mkdir -p "$PKG_ROOT/opt/sona"
mkdir -p "$PKG_ROOT/usr/bin"
mkdir -p "$PKG_ROOT/usr/share/applications"
mkdir -p "$PKG_ROOT/usr/share/icons/hicolor/256x256/apps"

cp -a "$BUNDLE_DIR/." "$PKG_ROOT/opt/sona/"
if [ -f "rust_core/target/release/libsona_core.so" ]; then
  cp "rust_core/target/release/libsona_core.so" "$PKG_ROOT/opt/sona/lib/"
fi

cat > "$PKG_ROOT/usr/bin/sona" <<'WRAP'
#!/usr/bin/env bash
exec /opt/sona/sona "$@"
WRAP
chmod 755 "$PKG_ROOT/usr/bin/sona"

cp "assets/icons/sona_icon.png" "$PKG_ROOT/usr/share/icons/hicolor/256x256/apps/sona.png"

cat > "$PKG_ROOT/usr/share/applications/sona.desktop" <<'DESKTOP'
[Desktop Entry]
Name=Sona
Comment=Minimalist cross-platform studio music player
Exec=/usr/bin/sona %U
Icon=sona
Terminal=false
Type=Application
Categories=AudioVideo;Audio;Music;Player;
MimeType=audio/flac;audio/mpeg;audio/mp4;audio/ogg;audio/opus;audio/wav;
StartupWMClass=sona
DESKTOP

cat > "$PKG_ROOT/DEBIAN/control" <<CONTROL
Package: sona
Version: ${VERSION}
Section: sound
Priority: optional
Architecture: amd64
Maintainer: Sona Contributors <noreply@github.com>
Depends: libgtk-3-0, libmpv2 | libmpv1, libayatana-appindicator3-1 | libappindicator3-1, libsecret-1-0, libsqlite3-0
Replaces: sona (<< ${VERSION})
Conflicts: sona (<< ${VERSION})
Description: Minimalist studio music player for Linux, Windows, Android and iOS
 Fast, offline-first music player with local FLAC/MP3/Opus library support,
 online streaming, synced LRC lyrics, MPRIS2, system tray, and delta sync.
CONTROL

mkdir -p dist
dpkg-deb --build --root-owner-group "$PKG_ROOT" "$OUT_DEB"
echo "Built $OUT_DEB"
