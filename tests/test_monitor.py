#!/usr/bin/env python3
"""Fixture tests: fake HOME with every local log format, run the Rust binary."""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

BIN = Path(__file__).resolve().parent.parent / "rust" / "target" / "release" / "tokensteve"


def run_report(env):
    out = subprocess.run([str(BIN), "--json"], env=env,
                         capture_output=True, text=True, check=True)
    return json.loads(out.stdout)

NOW = datetime.now(timezone.utc)
TODAY = NOW.isoformat().replace("+00:00", "Z")
YESTERDAY = (NOW - timedelta(days=1)).isoformat().replace("+00:00", "Z")


def write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def main() -> int:
    failures = []

    def check(name, got, want):
        if got != want:
            failures.append(f"{name}: got {got!r}, want {want!r}")
        else:
            print(f"ok {name} = {got!r}")

    with tempfile.TemporaryDirectory() as tmp:
        home = Path(tmp)
        os.environ["TOKENSTEVE_HOME"] = str(home)
        os.environ.pop("CODEX_HOME", None)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        os.environ["XDG_CONFIG_HOME"] = str(home / ".config")
        os.environ["XDG_CACHE_HOME"] = str(home / ".cache")
        os.environ["XDG_DATA_HOME"] = str(home / ".local" / "share")
        for key in ("OPENAI_ADMIN_KEY", "ANTHROPIC_ADMIN_KEY",
                    "GEMINI_API_KEY", "GOOGLE_API_KEY"):
            os.environ.pop(key, None)

        # Codex: cumulative snapshots 1000 -> 2500 today, rate limit 42%
        codex_lines = [
            {"timestamp": TODAY, "type": "session_meta",
             "payload": {"id": "codex-session-1", "cwd": "/home/user/nas-website"}},
            {"timestamp": TODAY, "type": "turn_context",
             "payload": {"model": "gpt-5-codex"}},
            {"timestamp": TODAY, "type": "event_msg", "payload": {
                "type": "token_count",
                "info": {"total_token_usage": {
                    "input_tokens": 800, "cached_input_tokens": 600,
                    "output_tokens": 200, "reasoning_output_tokens": 50,
                    "total_tokens": 1000}},
                "rate_limits": {"plan_type": "plus", "primary": {
                    "used_percent": 42.0, "window_minutes": 300,
                    "resets_at": int((NOW + timedelta(hours=2)).timestamp())},
                    "secondary": {"used_percent": 10.0, "window_minutes": 10080,
                                  "resets_at": int((NOW + timedelta(days=3)).timestamp())}}}},
            {"timestamp": TODAY, "type": "event_msg", "payload": {
                "type": "token_count",
                "info": {"total_token_usage": {
                    "input_tokens": 2000, "cached_input_tokens": 1500,
                    "output_tokens": 500, "reasoning_output_tokens": 120,
                    "total_tokens": 2500}},
                "rate_limits": {"plan_type": "plus", "primary": {
                    "used_percent": 55.0, "window_minutes": 300,
                    "resets_at": int((NOW + timedelta(hours=2)).timestamp())}}}},
        ]
        write(home / ".codex/sessions/2026/01/01/rollout-a.jsonl",
              "\n".join(json.dumps(x) for x in codex_lines))

        # Claude Code: one message duplicated (streaming), must count once
        claude_row = {"timestamp": TODAY, "requestId": "r1",
                      "cwd": "/home/user/nas-website", "sessionId": "claude-1",
                      "message": {
            "id": "m1", "model": "claude-sonnet", "usage": {
                "input_tokens": 100, "cache_read_input_tokens": 900,
                "cache_creation_input_tokens": 0, "output_tokens": 50}}}
        write(home / ".claude/projects/p/s.jsonl",
              json.dumps(claude_row) + "\n" + json.dumps(claude_row))

        # Gemini CLI: tokens block yesterday
        write(home / ".gemini/tmp/proj/chats/session-1.json", json.dumps({
            "sessionId": "s1", "messages": [{
                "id": "g1", "timestamp": YESTERDAY, "type": "gemini",
                "model": "gemini-2.5-pro",
                "tokens": {"input": 700, "output": 300, "cached": 100,
                           "thoughts": 80, "total": 1000}}]}))

        # OpenCode sqlite
        db = home / ".local/share/opencode/opencode.db"
        db.parent.mkdir(parents=True, exist_ok=True)
        conn = sqlite3.connect(db)
        conn.execute("CREATE TABLE message (id TEXT, session_id TEXT, "
                     "time_created INTEGER, data TEXT)")
        conn.execute("CREATE TABLE session (id TEXT, directory TEXT, title TEXT)")
        conn.execute("INSERT INTO session VALUES (?, ?, ?)",
                     ("ses_1", "/home/user/rina", "RinA 桌面版修復"))
        conn.execute("INSERT INTO message VALUES (?, ?, ?, ?)", (
            "o1", "ses_1", int(NOW.timestamp() * 1000), json.dumps({
                "sessionID": "ses_1",
                "providerID": "openai", "modelID": "gpt-5", "cost": 0.25,
                "time": {"created": int(NOW.timestamp() * 1000)},
                "tokens": {"input": 400, "output": 100, "reasoning": 20,
                           "cache": {"read": 300, "write": 0}}})))
        conn.commit()
        conn.close()

        report = run_report(os.environ.copy())
        by_id = {p["id"]: p for p in report["providers"]}

        check("codex today total (delta, not snapshot sum)",
              by_id["codex"]["periods"]["today"]["total"], 2500)
        check("codex today cached", by_id["codex"]["periods"]["today"]["cached"], 1500)
        check("codex rate limit %", by_id["codex"]["rate_limits"][0]["used_percent"], 55.0)
        check("codex plan", by_id["codex"]["plan"], "plus")
        check("claude today total (dedup)", by_id["claude"]["periods"]["today"]["total"], 1050)
        check("gemini today total", by_id["gemini"]["periods"]["today"]["total"], 0)
        check("gemini 7d total", by_id["gemini"]["periods"]["7d"]["total"], 1000)
        check("opencode today total", by_id["opencode"]["periods"]["today"]["total"], 820)
        check("opencode cost", by_id["opencode"]["periods"]["today"]["cost_usd"], 0.25)
        check("openai api not configured", by_id["openai-api"]["status"], "not_configured")
        check("totals today", report["totals"]["today"]["total"], 2500 + 1050 + 820)
        check("top model", report["top_models"][0]["label"], "gpt-5-codex")
        check("top model 30d", report["top_models"][0]["periods"]["30d"]["total"], 2500)
        check("top place merges codex+claude same cwd",
              report["top_places"][0]["label"], "nas-website")
        check("top place 30d", report["top_places"][0]["periods"]["30d"]["total"],
              2500 + 1050)
        check("opencode place", by_id["opencode"]["places"][0]["label"], "rina")
        check("opencode session label",
              by_id["opencode"]["sessions"][0]["label"], "RinA 桌面版修復")
        check("codex model breakdown",
              by_id["codex"]["models"][0]["periods"]["today"]["total"], 2500)

        # Expired 5h snapshot must not lock the quota card at the old
        # reset time: primary window already reset -> dropped, weekly
        # (still in the future) kept and marked as a session snapshot.
        stale = {"timestamp": TODAY, "type": "event_msg", "payload": {
            "type": "token_count",
            "info": {"total_token_usage": {
                "input_tokens": 3000, "cached_input_tokens": 1500,
                "output_tokens": 500, "reasoning_output_tokens": 120,
                "total_tokens": 3500}},
            "rate_limits": {"plan_type": "plus", "primary": {
                "used_percent": 100.0, "window_minutes": 300,
                "resets_at": int((NOW - timedelta(hours=1)).timestamp())},
                "secondary": {"used_percent": 80.0, "window_minutes": 10080,
                              "resets_at": int((NOW + timedelta(days=2)).timestamp())}}}}
        with open(home / ".codex/sessions/2026/01/01/rollout-a.jsonl", "a") as fh:
            fh.write("\n" + json.dumps(stale))
        report_stale = run_report(os.environ.copy())
        codex_stale = {p["id"]: p for p in report_stale["providers"]}["codex"]
        check("expired 5h snapshot dropped, weekly kept",
              [l["label"] for l in codex_stale["rate_limits"]], ["7 天"])
        check("snapshot source marked",
              codex_stale["rate_limits"][0].get("source"), "session")

        # volume-set must spawn wpctl once (no read-back spawn per drag tick)
        fakebin = home / "fakebin"; fakebin.mkdir(exist_ok=True)
        log = home / "wpctl.log"
        wpctl = fakebin / "wpctl"
        wpctl.write_text('#!/bin/sh\necho "$@" >> "%s"\n'
                         'if [ "$1" = get-volume ]; then echo "Volume: 0.50"; fi\n' % log)
        wpctl.chmod(0o755)
        env = os.environ.copy()
        env["PATH"] = str(fakebin) + ":" + env["PATH"]
        out = subprocess.run([str(BIN), "--volume-set", "42"], env=env,
                             capture_output=True, text=True, check=True)
        check("volume-set percent", json.loads(out.stdout)["percent"], 42)
        check("volume-set wpctl spawns",
              len(log.read_text().strip().splitlines()), 1)

        # second run hits the file cache and must agree
        report2 = run_report(os.environ.copy())
        check("cached run totals", report2["totals"]["today"]["total"],
              report_stale["totals"]["today"]["total"])

    if failures:
        print("\nFAILURES:")
        for failure in failures:
            print(" -", failure)
        return 1
    print("\nall tests passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
