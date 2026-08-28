# MeetingTranslator 專案路線圖

**目前狀態**：Completed — 語者分離逐字稿已完成，測試與打包皆通過
**最後更新**：2026-08-28

macOS 原生會議即時翻譯／逐字稿工具。以 ScreenCaptureKit 擷取指定 App 的音訊，透過 Gemini Live API 的雙向 WebSocket 產生即時字幕、翻譯語音與會議記錄。

---

## 目前焦點

會後語者分離逐字稿（`gemini-3.5-transcribe` 批次轉錄）已完成並通過 98 項單元測試與 `build_app.sh` 打包。上傳與轉錄本身無法自動化測試，尚未在真實會議中跑過端對端驗證。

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
| 7 | 會後語者分離逐字稿與語者姓名推斷（`gemini-3.5-transcribe`） | Completed | 2026-08-28 |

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

## 階段 7：語者分離逐字稿

**目標**：即時逐字稿照舊，停止後在背景把整場音訊送去批次轉錄，額外產出帶語者標籤的逐字稿，並讓 AI 反推各代號對應到誰。

| 任務 | 狀態 |
|------|------|
| `WAVRecorder`：把送給 Live API 的 PCM 同步寫成 WAV | Completed |
| `AudioChunker`：30 分鐘上限的平均切段計算 | Completed |
| `GeminiFilesUploader`：Files API resumable 上傳、等待 ACTIVE、用完刪除 | Completed |
| `GeminiTranscribeService`：Interactions API 客戶端與語者分組解析 | Completed |
| 中英文字詞相接規則（CJK 不加空格、標點不被推開） | Completed |
| 語者逐字稿 Markdown 與跨段代號命名空間 | Completed |
| 摘要 prompt／schema 擴充：從逐字稿與會議筆記推斷語者姓名 | Completed |
| 兩階段匯出：階段一不變，階段二完成後補寫並重新產出網頁 | Completed |
| UI：預設關閉的開關、分段轉錄進度顯示 | Completed |
| 測試套件擴充至 98 項 | Completed |

**測試結果**：`./run_tests.sh` 106 項全數通過；`./build_app.sh` 編譯打包成功，無警告。

**2026-08-28 實測修正**：第一次實跑產出的 `-diarized.md` 沒有任何語者標籤。用 `say` 合成兩位語者的音訊建立最小重現案例後，抓到兩個問題：一是請求少了 `timestamp_granularities: ["word"]`，語者資訊掛在字詞標註上，沒要求標註就整份都不會回傳；二是實際代號格式是 `spk:0` 而非文件寫的 `spk_1`，顯示端解析不到數字會把原始代號直接印出來。兩個都已修正並補上測試。

**設計決策**：
- 姓名推斷採「有證據才填」，找不到明確稱呼或自我介紹一律回 null，並在會議記錄附上判斷依據；刻意不提供信心分數，避免讓推斷看起來比實際可信。
- 錄音檔只在勾選時才產生，轉錄成功即刪除；失敗則保留供重試。
- 雲端副本用完立即刪除，不依賴 Files API 的 48 小時自動過期。

**已知限制**：語者分離只能搭配 `verbatim`，無法同時使用 `smart` 去贅詞；最多 8 位講者且 3 人以上歸屬為實驗性質；切段後語者代號不跨段互通，靠段號命名空間與姓名推斷來銜接。

---

## 下一步候選

- 端對端實測：以真實會議音訊驗證逐字稿品質、重連續接的漏字狀況，以及語者分離與姓名推斷的準確度。
- `customVocabulary`：讓使用者輸入人名與專有名詞（上限 1,000 條，建議 100 條內）提升辨識率。
- `languageCodes` 手動指定：已知會議語言時關掉自動偵測，減少誤判。
- 擴大測試覆蓋：目前只測純函式，音訊重採樣、連線生命週期與檔案上傳仍無自動化測試。
- 語者改名：讓使用者把 `spk_1` 手動改成真實姓名再匯出（目前只有 AI 推斷，推不出來就維持代號）。
- 字詞層級時間戳：批次轉錄本來就會回傳 `start_offset`／`end_offset`，可在逐字稿加上 [00:12] 方便回頭對照。

---

## 相關文件

- 設計與實作計畫：[docs/superpowers/specs/](../superpowers/specs/)、[docs/superpowers/plans/](../superpowers/plans/)
- 建置與使用說明：[README.md](../../README.md)
