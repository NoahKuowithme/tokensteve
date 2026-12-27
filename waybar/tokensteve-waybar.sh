#!/bin/sh
# Waybar custom module for TokenSteve (Sway / Hyprland / wlroots).
# Usage in waybar config:
#   "custom/tokensteve": {
#     "exec": "tokensteve-waybar.sh",
#     "return-type": "json",
#     "interval": 30,
#     "on-click": "tokensteve | less"
#   }
tokensteve --json | python3 -c '
import json, sys
r = json.load(sys.stdin)
def fmt(n):
    for unit, div in [("B", 1e9), ("M", 1e6), ("K", 1e3)]:
        if n >= div:
            return f"{n/div:.2f}{unit}"
    return str(n)
today = r["totals"]["today"]["total"]
quota = ""
tooltip = [f"今天 {fmt(today)} · 30 天 {fmt(r[\"totals\"][\"30d\"][\"total\"])}"]
for p in r["providers"]:
    for l in p.get("rate_limits") or []:
        if not quota:
            quota = f" {round(l[\"used_percent\"])}%"
        tooltip.append(f"{p[\"name\"]} {l[\"label\"]} {round(l[\"used_percent\"])}%")
if r["top_models"]:
    m = r["top_models"][0]
    tooltip.append(f"燒最兇 {m[\"label\"]} {round(m[\"share_30d_percent\"])}%")
print(json.dumps({"text": f"⛏ {fmt(today)}{quota}",
                  "tooltip": "\n".join(tooltip), "class": "tokensteve"}))
'
