#!/bin/sh
# Watch desktop notifications over DBus and drop the latest one where the
# TokenSteve widget can pick it up and expand the island.
# Run as a user service; see tokensteve-notify.service.
mkdir -p "$HOME/.cache/tokensteve"
dbus-monitor --session "interface='org.freedesktop.Notifications',member='Notify'" 2>/dev/null | \
python3 -u -c '
import json, os, re, sys, time
path = os.path.expanduser("~/.cache/tokensteve/notification.json")
strings = []
for line in sys.stdin:
    m = re.search(r"string \"(.*)\"", line)
    if m:
        strings.append(m.group(1))
        if len(strings) >= 4:
            app, _icon, summary, body = strings[:4]
            strings = []
            if app == "TokenSteve":
                continue
            with open(path, "w") as f:
                json.dump({"app": app, "summary": summary, "body": body,
                           "at": int(time.time())}, f)
    elif "method call" in line:
        strings = []
'
