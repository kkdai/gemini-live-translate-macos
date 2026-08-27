# MeetingTranslator 專案路線圖

**目前狀態**：Completed — 純逐字稿模式已完成，測試與打包皆通過
**最後更新**：2026-08-28

macOS 原生會議即時翻譯／逐字稿工具。以 ScreenCaptureKit 擷取指定 App 的音訊，透過 Gemini Live API 的雙向 WebSocket 產生即時字幕、翻譯語音與會議記錄。

---

## 目前焦點

純逐字稿模式（`gemini-3.5-transcribe-live`）已完成並通過 37 項單元測試與 `build_app.sh` 打包。尚未在真實會議中跑過端對端驗證。

---

## 進度總覽

| 階段 | 內容 | 狀態 | 完成日 |
|------|------|------|--------|
| 1 | 音訊擷取與 Live Translate 連線（ScreenCaptureKit + WebSocket + 重採樣） | Completed | 2026-06-19 |
| 2 | 浮動字幕視窗、逐字稿匯出、App 圖示、自動重連 | Completed | 2026-07-02 |
| 3 | AI 會議記錄與行動項目（`GeminiSummaryService`） | Completed | 2026-07-25 |
| 4 | 會議筆記編輯器、Markdown 即時預覽、會議記錄網頁匯出 | Completed | 2026-07-25 |
| 5 | 連線狀態競爭條件修正（stateQueue 序列化） | Completed | 2026-07-27 |
| 6 | 純逐字稿模式（`gemini-3.5-transcribe-live`） | Completed | 2026-08-28 |

---

## 階段 6：純逐字稿模式

**目標**：不翻譯、不播語音，只用 Live API 的專用轉錄模型產生高品質原文逐字稿，並沿用既有的匯出與 AI 摘要流程。

| 任務 | 狀態 |
|------|------|
| `LiveMode` 由模型名稱推導三種模式 | Completed |
| transcribe 模式的 setup config（TEXT 模態、SMART、自動偵測語言、自動 VAD） | Completed |
| `interimInputTranscription` 暫定字幕的解析與顯示 | Completed |
| transcribe 模式忽略 `modelTurn` 文字，避免同句重覆 | Completed |
| 匯出與 AI 摘要在無中譯時退回原文 | Completed |
| UI：模型快捷鈕、按鈕／標題文字、停用雙語與語音開關 | Completed |
| 浮動字幕在無中譯時以原文為主角 | Completed |
| 測試套件（`run_tests.sh`，37 項） | Completed |

**測試結果**：`./run_tests.sh` 37 項全數通過；`./build_app.sh` 編譯打包成功。

**已知限制**：`gemini-3.5-transcribe-live` 單次 session 上限 10 分鐘，靠既有的 `goAway` 事件與自動重連續接，重連瞬間可能漏掉半句。

---

## 下一步候選

- 端對端實測：以真實會議音訊驗證逐字稿品質與重連續接的漏字狀況。
- `customVocabulary`：讓使用者輸入人名與專有名詞（上限 1,000 條，建議 100 條內）提升辨識率。
- `languageCodes` 手動指定：已知會議語言時關掉自動偵測，減少誤判。
- 擴大測試覆蓋：目前只測純函式，音訊重採樣與連線生命週期仍無自動化測試。

---

## 相關文件

- 設計與實作計畫：[docs/superpowers/specs/](../superpowers/specs/)、[docs/superpowers/plans/](../superpowers/plans/)
- 建置與使用說明：[README.md](../../README.md)
