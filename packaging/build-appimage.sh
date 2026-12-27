#!/bin/sh
# Build TokenSteve AppImage (backend CLI; plasmoid still needs the deb/rpm
# or a manual copy into ~/.local/share/plasma/plasmoids/).
set -eu
cd "$(dirname "$0")/.."
VERSION=$(grep -m1 '^version' rust/Cargo.toml | cut -d'"' -f2)
APPDIR=build/AppDir
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/share/icons/hicolor/256x256/apps"
cp rust/target/release/tokensteve "$APPDIR/usr/bin/"
cp packaging/icons/tokensteve-256.png \
   "$APPDIR/usr/share/icons/hicolor/256x256/apps/tokensteve.png"
cp packaging/icons/tokensteve-256.png "$APPDIR/tokensteve.png"
cat > "$APPDIR/tokensteve.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=TokenSteve
Comment=AI token usage monitor
Exec=tokensteve
Icon=tokensteve
Categories=Utility;Monitor;
Terminal=true
DESKTOP
cat > "$APPDIR/AppRun" <<'RUN'
#!/bin/sh
exec "$(dirname "$0")/usr/bin/tokensteve" "$@"
RUN
chmod +x "$APPDIR/AppRun"
chmod -R a+rX "$APPDIR"
mkdir -p dist
ARCH=x86_64 appimagetool "$APPDIR" "dist/TokenSteve-$VERSION-x86_64.AppImage"
