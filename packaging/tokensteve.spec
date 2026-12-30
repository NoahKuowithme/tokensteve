Name:           tokensteve
Version:        0.32.42
Release:        1%{?dist}
Summary:        AI token usage monitor with KDE Plasma panel widget
License:        MIT
URL:            https://github.com/NoahKuowithme/tokensteve
BuildArch:      x86_64
Requires:       plasma-workspace, curl, sqlite, playerctl

%description
TokenSteve tracks token usage and provider quotas for Codex, Claude Code,
Gemini CLI, OpenCode and API providers, with a KDE Plasma 6 panel widget.

%install
mkdir -p %{buildroot}%{_bindir}
install -m 0755 tokensteve %{buildroot}%{_bindir}/tokensteve
mkdir -p %{buildroot}%{_datadir}/plasma/plasmoids/org.tokensteve.widget
cp -r plasmoid/org.tokensteve.widget/. \
  %{buildroot}%{_datadir}/plasma/plasmoids/org.tokensteve.widget/
mkdir -p %{buildroot}%{_datadir}/applications
install -m 0644 packaging/tokensteve.desktop \
  %{buildroot}%{_datadir}/applications/tokensteve.desktop
for size in 16 22 32 48 64 128 256 512; do
  mkdir -p %{buildroot}%{_datadir}/icons/hicolor/${size}x${size}/apps
  install -m 0644 packaging/icons/tokensteve-${size}.png \
    %{buildroot}%{_datadir}/icons/hicolor/${size}x${size}/apps/tokensteve.png
done

%files
%license LICENSE
%doc README.md README.zh-TW.md
%{_bindir}/tokensteve
%{_datadir}/plasma/plasmoids/org.tokensteve.widget
%{_datadir}/applications/tokensteve.desktop
%{_datadir}/icons/hicolor/*/apps/tokensteve.png
