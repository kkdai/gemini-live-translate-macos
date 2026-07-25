# 會議記錄與 Action Items 自動生成 — 設計文件

日期：2026-07-25

## 背景與目標

MeetingTranslator 目前能即時翻譯並在停止時把雙語逐字稿存成 `meeting-<timestamp>.md`。這份逐字稿是原始資料,但使用者真正想要的是「會議記錄」：一段摘要、討論重點、以及待辦事項(action items)。本功能在既有逐字稿匯出流程之後,加一段會後(post-meeting)的 LLM 分析,把逐字稿轉成結構化會議記錄。

這是「幫翻譯會議更方便地產出會議記錄與 action items」大方向下,優先落地的第一個子功能(對照先前討論的 A/B/C/D 分類，本次只做 B)。

## 架構

新增一個獨立檔案 `GeminiSummaryService.swift`,職責單純：輸入一段文字逐字稿,呼叫 Gemini 標準 `generateContent` REST API(非 Live WebSocket),回傳結構化的 `MeetingMinutes`。它與現有的 `GeminiLiveConnection`(即時雙向串流)完全解耦，互不依賴 — 一個負責即時翻譯,一個負責會後分析。

流程整合點在 `ContentView.swift` 的 `TranslatorViewModel.stop()`：

```
stop()
  → captureManager.stopCapture() / geminiConnection?.disconnect() (不變)
  → exportTranscript()  // 逐字稿存檔優先，永遠不受摘要功能影響
      → 若存檔成功且翻譯文字夠長，背景 Task 觸發 generateMinutes()
```

摘要產生失敗不影響已經落地的逐字稿檔案 — 這是設計上的硬性原則：原始資料的完整性優先於加值功能。

## 資料模型

```swift
struct ActionItem: Codable {
    let task: String
    let owner: String?      // 逐字稿裡有明確提到負責人才填，否則為 nil
    let deadline: String?   // 同上，語意上是「期限」的自由文字，不強制格式
}

struct MeetingMinutes: Codable {
    let summary: String        // 一段話摘要
    let keyPoints: [String]    // 討論重點條列
    let actionItems: [ActionItem]
}
```

## API 呼叫方式

- 端點：Gemini 標準 `generateContent`（`https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent`），沿用使用者已輸入的同一組 API Key。
- 模型：固定於程式碼常數 `gemini-3.5-flash`（穩定版文字模型，非 preview，適合一次性、非高頻的會後摘要任務）。不在 UI 曝露，避免使用者填錯型號造成失敗。
- 輸出格式：帶 `responseMimeType: "application/json"` + `responseSchema`（對應上面的 `MeetingMinutes` 結構），讓 Gemini 直接回傳可解析的 JSON，不用自己寫脆弱的文字 parser。
- 分析文字來源：把 `subtitleHistory` 中每一句的 `translatedText`（繁中翻譯）依序串接成一段文字送出。不使用原文（`originalText`），理由是產出內容全部是中文，一致性優先；風險是若翻譯本身有誤（人名、專有名詞），摘要會延續該誤差 — 可接受，之後若需要更高準確度可再擴充成雙語輸入。

## 觸發時機與狀態

- 時機：`stop()` 呼叫後、`exportTranscript()` 存檔成功之後，自動觸發，使用者不需額外操作。
- 觸發前檢查：把所有 `translatedText` 合併，若長度 < 30 字（例如按下開始後幾秒內就停止），直接跳過，不呼叫 API。
- `TranslatorViewModel` 新增狀態：
  - `@Published var minutes: MeetingMinutes?`
  - `@Published var isGeneratingMinutes: Bool`
  - `@Published var showMinutesSheet: Bool`
- 產生中：狀態列文字顯示「正在整理會議記錄...」，不阻塞其他操作（翻譯已經停止，UI 本來就是閒置狀態）。

## 成功與失敗處理

- 成功：
  - 用跟逐字稿相同的 timestamp 存成 `meeting-<timestamp>-minutes.md`（兩個檔案同名配對，方便使用者對照）。
  - `showMinutesSheet = true`，彈出新的 `MeetingMinutesView`（`.sheet`），顯示摘要／討論重點／待辦事項三段，附「在 Finder 顯示」按鈕。
- 失敗（網路錯誤、API 錯誤、JSON 解析失敗）：
  - 狀態列顯示錯誤訊息（例如「會議記錄產生失敗：<原因>，逐字稿已保存於 ~/Desktop/...」）。
  - 不彈窗、不 crash、不重試。逐字稿檔案完全不受影響。

## 新增/修改檔案

- 新增 `GeminiSummaryService.swift`：封裝 API 呼叫、schema、prompt 組裝。
- 新增 `MeetingMinutesView.swift`：顯示會議記錄的 sheet 畫面。
- 修改 `ContentView.swift`：`TranslatorViewModel` 新增狀態與 `generateMinutes()` 方法，`exportTranscript()` 微調為回傳這次匯出用的 timestamp（讓摘要檔案能配對命名）。
- 修改 `build_app.sh`：新增的兩個 `.swift` 檔案加入 `swiftc` 編譯清單。

## 驗證方式

專案沒有 XCTest / Xcode 專案，是用 `swiftc` + `build_app.sh` 直接編譯。驗證靠手動跑三種情境：

1. **正常流程**：開始翻譯 → 說幾句話 → 停止 → 確認狀態列顯示「正在整理會議記錄」→ 確認彈出 `MeetingMinutesView` 且桌面同時有 `meeting-<ts>.md` 與 `meeting-<ts>-minutes.md` 兩個檔案，內容合理。
2. **邊界情況（逐字稿過短）**：開始後立刻停止 → 確認不會呼叫 API、不 crash、不跳出摘要視窗。
3. **錯誤情況（API Key 錯誤或斷網）**：填錯 Key 或關閉網路後停止 → 確認狀態列顯示錯誤訊息，但逐字稿仍正常存檔，App 不 crash。

## 明確排除的範圍（YAGNI）

- 不做即時滾動摘要（先前討論的另一個選項），本次只做會議結束後一次產生。
- 不做說話者辨識／分軌擷取（歸類於之前討論的 A 方向，是本功能的地基但不在此次範圍內，目前輸入純粹是「翻譯後文字」，不區分是誰講的）。
- 不做 Email 寄送、Calendar 寫回等後續整合（歸類於之前討論的 C 方向）。
- 不讓使用者在 UI 自訂摘要用的模型名稱。
