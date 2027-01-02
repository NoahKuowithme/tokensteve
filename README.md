# TokenSteve

English | [繁體中文](README.zh-TW.md)

Track AI provider token usage from your KDE Plasma panel: totals for
today / the last 7 days / the last 30 days, which model burns the most,
which project (working directory) burns the most, which session burns
the most, and your Codex 5-hour / weekly quota percentages.

Architecture: a **Rust backend** (`rust/src/main.rs`, a single binary)
reads the logs, computes the rankings, and queries the APIs. The Plasma
panel itself is a QML plasmoid shell per KDE conventions; the interface
follows Apple HIG hard thresholds and the Tokamak material split
(Frost / Pastel / Glaze, see `DESIGN.md`).

## Install

```bash
sudo apt install ./tokensteve_0.33.20_amd64.deb
```

After installing: right-click the panel → "Add Widgets" → search for
"TokenSteve" → drag it onto the panel. The panel shows the Steve icon
plus today's total tokens; click it for the full rankings. Right-click
the widget → "Configure" to change the refresh interval and the panel
display mode (today's total / Codex quota % / last 30 days).

Remove with: `sudo apt remove tokensteve`

Requirements: KDE Plasma 6, amd64. The dependencies `curl` (Admin API
queries) and `sqlite3` (reading the OpenCode DB) are installed by apt
alongside. Plasma 5 is not supported.

## Data sources

| Source | What it reads | Key needed |
|---|---|---|
| Codex | `~/.codex/sessions/**/rollout-*.jsonl` (quota %, plan, project cwd, model) | No |
| Gemini | `~/.gemini/tmp/<project>/chats/session-*.json` (Gemini CLI local logs) | No |
| Claude Code | `~/.claude/projects/**/*.jsonl` (cwd, model) | No |
| OpenCode | `~/.local/share/opencode/opencode.db` (or legacy `storage/message`): provider/model, project directory, session title, cost | No |
| GPT / OpenAI API | Organization Usage + Costs API | OpenAI **Admin** key (`sk-admin-…`) |
| Claude API | Anthropic Usage Report API | Anthropic **Admin** key |

Boundaries to be aware of:

- A regular OpenAI API key (`sk-proj-…`) **cannot** query usage; an
  organization Admin key is required.
- The Gemini API has **no** endpoint for querying token usage with an
  API key, so Gemini only counts Gemini CLI local logs; web / direct
  API usage is not included.
- ChatGPT / Claude / Gemini web subscription usage has no public API
  and is not counted (the Codex subscription quota % is, because it is
  written into the local session logs).
- If OpenCode calls the OpenAI API and an OpenAI Admin key is also
  configured, the same call may be counted once in each source; keep
  that in mind when looking at totals.

## Configuring API keys (optional)

```bash
tokensteve --init-config
# Edit ~/.config/tokensteve/config.json (mode 0600) and fill in the keys you need
```

Environment variables also work: `OPENAI_ADMIN_KEY`,
`ANTHROPIC_ADMIN_KEY`, `GEMINI_API_KEY`. Keys live only in the local
config file and never appear in backend output; curl receives headers
via stdin, never argv. Remote usage queries are cached for 10 minutes;
the panel's refresh button forces a re-query.

## Terminal usage

```bash
tokensteve            # text table + model/project/session rankings
tokensteve --json     # JSON (this is what the plasmoid uses)
tokensteve --no-api   # local logs only
tokensteve --refresh  # ignore the API cache
```

## How it works / performance

- Session logs: only files modified in the last 35 days are scanned,
  and parse results are cached by mtime+size (`~/.cache/tokensteve/`),
  so the panel's 5-minute refresh does not rescan every log.
- Codex cumulative snapshots are attributed to dates by delta, so
  cumulative values are never double-counted; the newer
  `token_usage_record` is deduplicated by response_id. Claude Code is
  deduplicated by message id + requestId (streaming duplicate lines
  count once).
- Quota/API queries and the GPU/Ollama probes run in parallel; opening
  the panel reuses the quota cache (60 s TTL) instead of force-refreshing
  every provider, unchanged reports do not rebuild the widget, and only
  derived lists whose content changed are reassigned. Collapsed, the
  panel polls music every 2-4 s (without the position probe) and token
  data every 30 s; the volume slider sends trailing-throttled updates.
- Live quota wins over session snapshots: an expired 5-hour snapshot is
  dropped instead of locking the card at the old reset time, a failed
  quota query keeps the last good data, and OAuth token refresh is
  attempted at most once per provider per 5 minutes.
- Project rankings merge by working directory: the same repo run under
  Codex, Claude, and OpenCode becomes one row listing the sources that
  contributed.

## Development

```bash
cd rust && cargo build --release
python3 tests/test_monitor.py   # fixture tests (fake HOME, all formats, vs the Rust binary)
./build-deb.sh                  # produces dist/tokensteve_<version>_amd64.deb
```

The only Rust dependency is `serde_json`; HTTPS and SQLite go through
the system `curl` / `sqlite3` instead of bundling a TLS stack and a
database engine into the binary.

## License and attribution

The code is licensed under the [MIT License](LICENSE).

The Steve artwork (including the plasmoid images in the source tree,
the icons and cover under `packaging/`, `windows/steve.png`, and the
same artwork bundled in release packages) is fan art of a third-party
character. It is **not covered by the MIT license** and must not be
used commercially. See the note at the end of `LICENSE`.

## Unofficial-project disclaimer

TokenSteve is an unofficial fan/community project. It is not affiliated
with, endorsed by, sponsored by, or approved by Minecraft, Mojang
Studios, or Microsoft. Minecraft and Steve are trademarks and
characters of their respective owners; the project name and artwork are
used for reference and fan purposes only.

Note: Gemini quota auto-refresh needs `TOKENSTEVE_GEMINI_CLIENT_ID` and
`TOKENSTEVE_GEMINI_CLIENT_SECRET` in the backend environment (the OAuth
client of your Gemini CLI installation). Without them, quota still works
while the existing access token is valid.
