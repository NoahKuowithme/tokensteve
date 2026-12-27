# TokenSteve on Sway / Hyprland (Waybar)

1. Install the backend (`tokensteve` binary) from deb/rpm/arch/tarball.
2. Copy `tokensteve-waybar.sh` to `~/.local/bin/` and make it executable.
3. Add to `~/.config/waybar/config`:

```json
"custom/tokensteve": {
  "exec": "tokensteve-waybar.sh",
  "return-type": "json",
  "interval": 30,
  "on-click": "kitty -e sh -c 'tokensteve; read'"
}
```

4. Style it like a Dynamic Island pill in `~/.config/waybar/style.css`:

```css
#custom-tokensteve {
  background: #000;
  color: #fff;
  border-radius: 999px;
  padding: 0 14px;
  margin: 4px 6px;
  font-weight: bold;
}
```
