#!/usr/bin/env python3
"""Fail the build if any QML object sets the same property twice.

QML rejects the whole component at load time with
"Property value set multiple times" (hit in 0.24.0), and there is no
KDE session in the build environment to catch it, so scan statically.
"""
import collections
import pathlib
import re
import sys

PROP = re.compile(r"^([A-Za-z_][\w.]*)\s*:(?!=)")
STRING = re.compile(r'"[^"]*"')


def check(path):
    problems = []
    stack = [collections.defaultdict(list)]
    for lineno, line in enumerate(path.read_text(errors="ignore").splitlines(), 1):
        stripped = line.strip()
        match = PROP.match(stripped)
        if match and not stripped.startswith("//"):
            stack[-1][match.group(1)].append(lineno)
        for char in STRING.sub('""', line):
            if char == "{":
                stack.append(collections.defaultdict(list))
            elif char == "}" and len(stack) > 1:
                for name, lines in stack.pop().items():
                    if len(lines) > 1:
                        problems.append((name, lines))
    for scope in stack:
        for name, lines in scope.items():
            if len(lines) > 1:
                problems.append((name, lines))
    return problems


def main(roots):
    failed = False
    paths = []
    for root in roots:
        paths += sorted(pathlib.Path(root).rglob("*.qml"))
    for path in paths:
        for name, lines in check(path):
            print(f"{path}: property '{name}' set multiple times at lines {lines}")
            failed = True
    if failed:
        sys.exit(1)
    print("QML duplicate-property check passed")


if __name__ == "__main__":
    main(sys.argv[1:] or ["plasmoid"])
