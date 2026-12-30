# TokenSteve 設計規範（Apple HIG 硬門檻 + Tokamak 材質）

介面遵循 Apple Human Interface Guidelines 的原則，落在 KDE Plasma panel 的
QML 殼上；資料與核心邏輯由 Rust 後端（`rust/src/main.rs`）負責。
Apple 沒有官方的 agent 規範檔，這裡是把 HIG 官方數字與原則寫成專案規範。

## Tokamak 材質角色（0.31.0 起，預設主題）

Tokamak 是 KDE 開發者 Niccolò Venerandi 的個人設計提案，不是 KDE 官方
決策；這裡只借用它的材質分工，不複製其 mockup 或程式碼。

- **Frost（外殼）**：panel 膠囊與展開 Token 面板用 94% 不透明、
  系統 accent 微染的深色面，頂部克制 specular。Plasmoid 無法保證
  KWin 背景模糊，所以可讀性由不透明度本身負責，不假裝有真模糊。
- **Pastel（內容卡）**：卡片不透明、accent 輕染、圓角 20，
  不用大面積漸層色塊；設定值仍叫 `black` 以相容既有使用者設定，
  介面顯示為「Tokamak（預設）」。
- **Glaze（可點元件）**：Token／音樂切換與排行分頁依 hover／checked
  亮起 accent 光澤與頂部亮線；反光強度沿用既有滑桿設定
  （`glassIntensity`），0 就是全關。
- **Veil（焦點）**：Plasmoid 無法模糊彈出視窗外的桌面，改以
  非作用中控制項降至 82% 不透明度退後，作用中項保持全亮。
- **Accent**：取 KDE `Kirigami.Theme.highlightColor`（系統 accent）。
  Plasmoid 讀不到桌布主色，不宣稱是桌布取色。
- **動效**：尺寸變化用 spring 且不彈跳（Qt `SpringAnimation`
  damping 愈低愈快靜止，現用 spring 4.2 / damping 0.16）；
  顏色與不透明度用淡入淡出。Pet 的跳動是吉祥物表現，不在此列。
- **例外**：音樂頁維持已核准的純黑 `#000` 規格，不套 Frost。

## 硬門檻（官方數字）

- 互動熱區 ≥ 44×44 pt：重新整理按鈕、panel 緊湊區都滿足。
- 小字對比 ≥ 4.5:1：次要文字用主題文字色 72% 不透明度，不再更淡；
  accent 橘 `#FF7A1A` 只用於圖形（進度條），不承載小字。
- 字級下限：caption 不小於 11pt 等效（Kirigami smallFont），
  內文用系統字級，不自訂縮小。

## 佈局與層級

- 8pt 間距網格：區塊間距 16、卡片內距 12、列間距 8/4。
- 分組卡片（iOS grouped inset 風格）：每個主題一張圓角 12 的卡片，
  背景用主題 alternate background、1px 主題邊框，淺色模式不全白刺眼。
- 字體階層：Large Title（總量數字，semibold）→ Headline（卡片標題）
  → Body（列主文）→ Caption（來源/路徑/時間）。
- 數字用 tabular 對齊感：總量三欄等寬，排行數字靠右。

## 動效與回饋

- 高頻操作不加動畫；展開/收合交給 Plasma 本身（尊重系統 reduced-motion）。
- 載入中顯示 BusyIndicator；錯誤訊息用主題 negative 色並給修復路徑，
  不只顯示錯誤碼。
- 進度條圓角、高度 6；額度 ≥90% 轉 negative 色、≥70% 轉 neutral 色，
  不只靠顏色傳達（同時顯示百分比文字）。

## 圖示

- Steve 封面圖做成 Apple 式圓角（半徑約 22.37%）圖示，
  16–512px 全尺寸進 hicolor 主題。
