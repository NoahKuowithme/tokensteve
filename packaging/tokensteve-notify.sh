#!/bin/sh
# Watch desktop notifications over DBus; latest one goes to a JSON file
# the TokenSteve widget reads to expand the island.
mkdir -p "$HOME/.cache/tokensteve"
dbus-monitor --session "interface='org.freedesktop.Notifications',member='Notify'" 2>/dev/null | \
python3 -u -c '
import json, os, re, sys, time
path = os.path.expanduser("~/.cache/tokensteve/notification.json")
HINT_KEYS = {"urgency", "image-path", "image_path", "icon_data",
             "desktop-entry", "category", "resident", "transient",
             "action-icons", "sound-name", "sound-file", "suppress-sound",
             "x", "y", "value"}
strings = []
in_hints = False
for line in sys.stdin:
    if "method call" in line and "Notify" in line:
        strings = []
        in_hints = False
        continue
    if "array [" in line and len(strings) >= 4:
        in_hints = True
    m = re.search(r"string \"(.*)\"", line)
    if m and not in_hints:
        strings.append(m.group(1))
        if len(strings) == 4:
            app, _icon, summary, body = strings
            if app != "TokenSteve" and summary not in HINT_KEYS:
                with open(path, "w") as f:
                    json.dump({"app": app, "summary": summary,
                               "body": body, "at": int(time.time())}, f)
'
