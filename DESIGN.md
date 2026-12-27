# TokenSteve 設計規範（Apple HIG 對齊）

介面遵循 Apple Human Interface Guidelines 的原則，落在 KDE Plasma panel 的
QML 殼上；資料與核心邏輯由 Rust 後端（`rust/src/main.rs`）負責。
Apple 沒有官方的 agent 規範檔，這裡是把 HIG 官方數字與原則寫成專案規範。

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
