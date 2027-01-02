# TokenSteve

[English](README.md) | 繁體中文

在 KDE Plasma panel 追蹤各 AI provider 的 token 用量：今天／近 7 天／近 30 天總量、
哪個模型燒最兇、哪個專案（工作目錄）燒最兇、哪個 session 燒最兇，
以及 Codex 的 5 小時／每週額度百分比。

架構：**Rust 後端**（`rust/src/main.rs`，單一 binary）負責讀紀錄、算排行、查 API；
Plasma panel 本體依 KDE 規範是 QML plasmoid 殼，介面遵循 Apple HIG 硬門檻
與 Tokamak 材質分工（Frost／Pastel／Glaze，見 `DESIGN.md`）。

## 安裝

```bash
sudo apt install ./tokensteve_0.33.17_amd64.deb
```

裝完後：右鍵 panel →「新增 Widget」→ 搜尋「TokenSteve」→ 拖到 panel。
Panel 上顯示 Steve 圖示＋今天總 token，點開看完整排行；
右鍵 widget →「設定」可改更新間隔與 panel 顯示模式
（今天總量／Codex 額度 %／近 30 天）。

移除：`sudo apt remove tokensteve`

需求：KDE Plasma 6、amd64。相依套件 `curl`（查 Admin API）、`sqlite3`（讀 OpenCode DB）
會由 apt 一併安裝。Plasma 5 不支援。

## 資料來源

| 來源 | 讀什麼 | 需要 key |
|---|---|---|
| Codex | `~/.codex/sessions/**/rollout-*.jsonl`（含額度 %、plan、專案 cwd、模型） | 否 |
| Gemini | `~/.gemini/tmp/<專案>/chats/session-*.json`（Gemini CLI 本機紀錄） | 否 |
| Claude Code | `~/.claude/projects/**/*.jsonl`（含 cwd、模型） | 否 |
| OpenCode | `~/.local/share/opencode/opencode.db`（或舊版 `storage/message`），含 provider/模型、專案目錄、session 標題、cost | 否 |
| GPT / OpenAI API | Organization Usage + Costs API | OpenAI **Admin** key（`sk-admin-…`） |
| Claude API | Anthropic Usage Report API | Anthropic **Admin** key |

注意邊界：

- 一般 OpenAI API key（`sk-proj-…`）**不能**查用量，必須是組織 Admin key。
- Gemini API **沒有**以 API key 查 token 用量的端點，所以 Gemini 只統計
  Gemini CLI 的本機紀錄；網頁版／API 直呼的用量不在內。
- ChatGPT／Claude／Gemini 網頁訂閱用量沒有公開 API，不在統計內
  （Codex 訂閱額度 % 有，因為它寫在本機 session 紀錄裡）。
- OpenCode 若呼叫 OpenAI API、同時又設定了 OpenAI Admin key，
  同一筆呼叫可能在兩個來源各算一次；合計時請留意。

## 設定 API key（選用）

```bash
tokensteve --init-config
# 編輯 ~/.config/tokensteve/config.json（權限 0600），填入需要的 key
```

也可以用環境變數：`OPENAI_ADMIN_KEY`、`ANTHROPIC_ADMIN_KEY`、`GEMINI_API_KEY`。
Key 只存在本機設定檔，後端輸出永遠不包含 key；curl 以 stdin 接收 header，不進 argv。
遠端用量查詢快取 10 分鐘，panel 上的重新整理按鈕會強制重查。

## 終端用法

```bash
tokensteve            # 文字表格 + 模型/專案/session 排行
tokensteve --json     # JSON（plasmoid 用的就是這個）
tokensteve --no-api   # 只算本機紀錄
tokensteve --refresh  # 忽略 API 快取
```

## 原理與效能

- Session log 只掃近 35 天有異動的檔案，且以 mtime+size 快取解析結果
  （`~/.cache/tokensteve/`），panel 每 5 分鐘更新不會重掃全部 log。
- Codex 的累計快照用差值歸屬到日期，不會把累計值重複加總；
  新版 `token_usage_record` 以 response_id 去重。Claude Code 以
  message id + requestId 去重（串流重複行只算一次）。
- 額度／API 查詢與 GPU／Ollama 探測平行執行；展開 panel 沿用額度快取
  （60 秒 TTL）不強制重查全部 provider，內容未變的 report 不重建 widget，
  衍生清單也只在內容真的改變時才重新指派。收合時音樂每 2–4 秒輪詢
  （不查播放位置）、token 資料每 30 秒；音量拉桿以 trailing 節流送出。
- 即時額度優先於 session 快照：已過期的 5 小時快照會被丟棄，不再鎖在
  舊重置時間；額度查詢失敗保留上一份好資料；OAuth token refresh 每家
  最多每 5 分鐘嘗試一次。
- 專案排行以工作目錄合併：同一個 repo 用 Codex、Claude、OpenCode 跑，
  會合併成同一列並標出參與的來源。

## 開發

```bash
cd rust && cargo build --release
python3 tests/test_monitor.py   # fixture 測試（假 HOME 跑全部格式，對照 Rust binary）
./build-deb.sh                  # 產出 dist/tokensteve_<版本>_amd64.deb
```

Rust 依賴只有 `serde_json`；HTTPS 與 SQLite 分別呼叫系統 `curl`／`sqlite3`，
避免把 TLS 與資料庫引擎包進 binary。

## 授權與歸屬

程式碼以 [MIT License](LICENSE) 授權。

Steve 圖（包含原始碼樹中的 plasmoid 圖片、`packaging/` 圖示與封面、
`windows/steve.png`，以及 release 套件內附的同一批圖）是第三方角色的
同人圖，**不在 MIT 授權範圍內**，不得商用。詳見 `LICENSE` 末尾註記。

## 非官方免責聲明

TokenSteve 是非官方的同人／社群專案，與 Minecraft、Mojang Studios、
Microsoft 無關，未經其背書、贊助或核准。Minecraft 與 Steve 為其
各自權利人的商標與角色；本專案名稱與圖示僅作指涉與同人用途。

注意：Gemini 額度自動 refresh 需要後端環境變數
`TOKENSTEVE_GEMINI_CLIENT_ID` 與 `TOKENSTEVE_GEMINI_CLIENT_SECRET`
（你 Gemini CLI 安裝的 OAuth client）。未設定時，現有 access token
有效期間額度查詢仍可運作。
