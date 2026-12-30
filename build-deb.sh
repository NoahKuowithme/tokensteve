#!/usr/bin/env bash
# Build tokensteve_<version>_amd64.deb
# Rust backend binary + KDE Plasma 6 plasmoid (QML shell) + Steve icon.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$PATH"

python3 packaging/check-qml.py plasmoid overlay

VERSION="$(grep -m1 '^version' rust/Cargo.toml | cut -d'"' -f2)"
PKG="tokensteve"
ARCH="amd64"
STAGE="build/${PKG}_${VERSION}_${ARCH}"
rm -rf "$STAGE"

(cd rust && cargo build --release)

mkdir -p "$STAGE/DEBIAN" \
         "$STAGE/usr/lib/tokensteve" \
         "$STAGE/usr/bin" \
         "$STAGE/usr/share/plasma/plasmoids" \
         "$STAGE/usr/share/applications" \
         "$STAGE/usr/share/doc/${PKG}"

install -m 0755 rust/target/release/tokensteve "$STAGE/usr/bin/tokensteve"
install -m 0755 packaging/tokensteve-terminal.sh "$STAGE/usr/lib/tokensteve/terminal.sh"
install -m 0755 packaging/tokensteve-notify.sh "$STAGE/usr/lib/tokensteve/tokensteve-notify.sh"
mkdir -p "$STAGE/usr/lib/systemd/user"
install -m 0644 packaging/tokensteve-notify.service "$STAGE/usr/lib/systemd/user/tokensteve-notify.service"
cp -r plasmoid/org.tokensteve.widget "$STAGE/usr/share/plasma/plasmoids/"
mkdir -p "$STAGE/usr/share/tokensteve/overlay"
install -m 0644 overlay/main.qml "$STAGE/usr/share/tokensteve/overlay/main.qml"
install -m 0644 overlay/SteveCard.qml "$STAGE/usr/share/tokensteve/overlay/SteveCard.qml"
mkdir -p "$STAGE/usr/share/tokensteve/overlay/images"
cp plasmoid/org.tokensteve.widget/contents/images/steve-*.png plasmoid/org.tokensteve.widget/contents/images/steve.gif "$STAGE/usr/share/tokensteve/overlay/images/"
install -m 0644 packaging/tokensteve-overlay.desktop "$STAGE/usr/share/applications/tokensteve-overlay.desktop"
install -m 0755 overlay/tokensteve-overlay-bin "$STAGE/usr/bin/tokensteve-overlay"
install -m 0644 packaging/tokensteve.desktop \
    "$STAGE/usr/share/applications/tokensteve.desktop"
install -m 0644 README.md "$STAGE/usr/share/doc/${PKG}/README.md"
install -m 0644 README.zh-TW.md "$STAGE/usr/share/doc/${PKG}/README.zh-TW.md"
install -m 0644 LICENSE "$STAGE/usr/share/doc/${PKG}/copyright"
install -m 0644 DESIGN.md "$STAGE/usr/share/doc/${PKG}/DESIGN.md"
install -m 0644 packaging/cover.png "$STAGE/usr/share/doc/${PKG}/cover.png"
for size in 16 22 32 48 64 128 256 512; do
    dir="$STAGE/usr/share/icons/hicolor/${size}x${size}/apps"
    mkdir -p "$dir"
    install -m 0644 "packaging/icons/tokensteve-${size}.png" "$dir/tokensteve.png"
done
find "$STAGE/usr/share/plasma" "$STAGE/usr/share/tokensteve" -type f -exec chmod 0644 {} +

INSTALLED_SIZE="$(du -sk "$STAGE" | cut -f1)"
cat > "$STAGE/DEBIAN/control" <<EOF
Package: ${PKG}
Version: ${VERSION}
Section: utils
Priority: optional
Architecture: ${ARCH}
Installed-Size: ${INSTALLED_SIZE}
Depends: plasma-workspace, qml6-module-org-kde-plasma-plasma5support, qml6-module-org-kde-layershell, curl, sqlite3, playerctl, libc6
Conflicts: ai-token-monitor
Replaces: ai-token-monitor
Maintainer: TokenSteve contributors <noreply@example.invalid>
Description: TokenSteve - KDE Plasma panel widget tracking AI token usage
 Rust backend plus a Plasma 6 panel widget. Tracks token usage for Codex,
 Gemini CLI, Claude Code and OpenCode from local session logs, plus
 GPT/OpenAI and Claude API usage via organization admin keys. Shows
 today/7-day/30-day totals, top models, top projects (working
 directories), top sessions, and Codex rate-limit percentages.
 Interface follows Apple Human Interface Guidelines (see DESIGN.md).
EOF

cat > "$STAGE/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if command -v update-icon-caches >/dev/null 2>&1; then
    update-icon-caches /usr/share/icons/hicolor >/dev/null 2>&1 || true
fi
echo "TokenSteve installed."
echo "Add it: right-click the panel -> Add Widgets -> search 'TokenSteve'."
echo "Optional API keys: run 'tokensteve --init-config' as your user."
exit 0
EOF
chmod 0755 "$STAGE/DEBIAN/postinst"

find "$STAGE" -type d -exec chmod g-s {} +
find "$STAGE" -type d -exec chmod 0755 {} +
mkdir -p dist
dpkg-deb --root-owner-group --build "$STAGE" "dist/${PKG}_${VERSION}_${ARCH}.deb"
echo "built dist/${PKG}_${VERSION}_${ARCH}.deb"
