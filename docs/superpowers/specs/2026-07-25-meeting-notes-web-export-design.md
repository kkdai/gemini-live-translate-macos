# 會議筆記編輯器與網頁版會議記錄匯出 — 設計文件

日期：2026-07-25

## 背景與目標

MeetingTranslator 目前已經能自動翻譯字幕、產生雙語逐字稿、以及會後用 Gemini 產生結構化 AI 摘要（見 `docs/superpowers/specs/2026-07-25-meeting-minutes-design.md`）。這次要補上「使用者自己動手寫」的部分：讓使用者能在開會的同時，用 Markdown 寫自己的筆記、貼上截圖，最後跟 AI 摘要、雙語逐字稿一起整合成一份**網頁版的會議記錄**。

## 架構總覽

新增三個獨立檔案，加上對 `ContentView.swift` 的擴充：

- **`MarkdownRenderer.swift`**：純邏輯、無外部套件依賴的 Markdown → HTML 轉換器。同時服務兩個用途：即時預覽面板，以及最終網頁匯出，避免兩套渲染邏輯不一致。
- **`MeetingNotesEditor.swift`**：包一個自訂 `NSTextView` 子類別的 `NSViewRepresentable`，覆寫 `paste(_:)` — 剪貼簿有圖片就存檔並插入 Markdown 圖片語法，沒有就正常貼文字。
- **`NotesPreviewView.swift`**：包 `WKWebView` 的 `NSViewRepresentable`，即時把筆記渲染成 HTML 顯示，用 `loadHTMLString(_:baseURL:)` 讓相對路徑的圖片能讀到本機檔案。
- **`ContentView.swift`**：三欄式版面（字幕｜筆記編輯｜即時預覽），視窗加寬至 1200pt+；`TranslatorViewModel` 新增筆記狀態、session timestamp 重構、圖片存檔邏輯、網頁匯出流程。

這個功能與現有的 AI 摘要功能（`GeminiSummaryService.swift`）平行存在、互不依賴 — 網頁匯出流程在 AI 摘要流程「結束」後（不論成功/跳過/失敗）才啟動，讀取 AI 摘要的結果（如果有）與使用者筆記，兩者都是唯讀輸入，不會反過來影響彼此的產生邏輯。

## Markdown → HTML 轉換器

`MarkdownRenderer.swift` 提供：

```swift
enum MarkdownRenderer {
    static func renderHTML(_ markdown: String) -> String   // 回傳 <body> 內的 HTML 片段
    static func renderFullPage(title: String, sections: [(heading: String, html: String)]) -> String
}
```

支援的 Markdown 子集（逐行掃描，非完整 CommonMark 實作）：
- 標題 `#` `##` `###`
- 粗體 `**x**`、斜體 `*x*`
- 行內程式碼 `` `x` ``、程式碼區塊 ```` ``` ````
- 無序清單 `-`/`*`、有序清單 `1.`
- 連結 `[text](url)`、圖片 `![alt](path)`（相對路徑原樣輸出，由呼叫端決定 `baseURL`）
- 段落、換行、分隔線 `---`

不支援表格、巢狀清單、HTML 混排等進階語法 — 這些超出會議筆記的實際需求（YAGNI）。

## Session Timestamp 重構

**現況**：`exportTranscript()` 在 `stop()` 當下用 `Date()` 產生 timestamp，做為逐字稿檔名的一部分。

**問題**：筆記裡的圖片可能在開會過程中隨時被貼上，這時還不知道最終的 timestamp，圖片沒有地方可以「最終存放」。

**改法**：`TranslatorViewModel` 新增 `private var sessionTimestamp: String?`。
- `start()` 時，若 `sessionTimestamp` 為 `nil`，才產生一組新的（用開始時間，語意上比結束時間更貼近「這是哪一場會議」）。
- 若使用者在按下「開始」之前就已經在筆記裡貼了圖片，貼圖當下若 `sessionTimestamp` 仍是 `nil`，就在那個時間點就地產生一組（取「現在」時間），之後 `start()` 不會再覆蓋它。
- `exportTranscript()`、`generateMinutes(timestamp:)`、圖片存檔、最終網頁匯出全部改用這同一組 `sessionTimestamp`，不再各自產生。
- 按下「開始」進入新會議時，`sessionTimestamp` 重置為新的一組；但 **`meetingNotes`（筆記文字）不會被清空** — 筆記是使用者手寫內容，跟自動累積的字幕歷史性質不同，清掉會造成資料遺失的觀感。

## 圖片貼上與存檔

`MeetingNotesEditor.swift` 內的自訂 `NSTextView` 覆寧 `paste(_:)`：

1. 檢查 `NSPasteboard.general` 是否含有影像型別（`.png`/`.tiff` 等）。
2. 若有：轉成 PNG data，確保 `meeting-<sessionTimestamp>-assets/` 資料夾存在（**延遲建立** — 只有真的要存第一張圖片時才建立，避免空資料夾污染桌面），寫入 `img-<uuid>.png`，在目前游標/選取位置插入 `![](assets/img-<uuid>.png)`，不呼叫 `super.paste(_:)`。
3. 若沒有影像（純文字剪貼簿內容）：呼叫 `super.paste(_:)` 走正常文字貼上流程。

圖片存檔的實際邏輯（建資料夾、寫檔、決定檔名）放在 `TranslatorViewModel` 的方法裡（例如 `saveNoteImage(_ image: NSImage) -> String`，回傳要插入筆記文字的相對路徑），`MeetingNotesEditor` 只負責偵測貼上事件與呼叫這個方法、把回傳的路徑插入文字 — 圖片存檔屬於「資料層」邏輯，不屬於這個編輯器元件的責任。

## 版面配置

視窗寬度從現有的 550pt 加寬到至少 1200pt，三欄並列：

1. **字幕區**（現有內容不變，只是欄寬縮小）
2. **筆記編輯區**：`MeetingNotesEditor`，即時雙向綁定 `viewModel.meetingNotes`
3. **即時預覽區**：`NotesPreviewView`，內容跟隨 `meetingNotes` 變化即時重新渲染（debounce ~300ms，避免每個按鍵都重新渲染 WebView）

筆記編輯區在任何時候都可編輯，不受 `isRunning` 狀態限制。

## 最終網頁匯出

`stop()` 觸發的既有流程（`exportTranscript()` → `generateMinutes(timestamp:)`）之後，不論 AI 摘要成功、被跳過（逐字稿太短）、還是失敗，只要逐字稿有成功存檔，就接著觸發網頁匯出：

```swift
private func exportWebPage(timestamp: String) {
    // 組合以下區塊（有才放，沒有就省略該區塊，不報錯）：
    // 1. AI 摘要（若 self.minutes 非 nil）
    // 2. 使用者筆記（渲染 meetingNotes，若非空）
    // 3. 雙語逐字稿（既有 subtitleHistory 內容，一定會有，因為進到這裡代表 exportTranscript 已成功）
    // 寫入 meeting-<timestamp>.html 到桌面
}
```

輸出是單一自帶樣式（inline `<style>`）的 HTML 檔案，圖片以相對路徑指向同一層的 `meeting-<timestamp>-assets/` 資料夾 — 使用者把 `.html` 檔跟 assets 資料夾一起搬動或分享，圖片連結都不會壞掉。若這場會議完全沒有 AI 摘要、也沒有筆記（純粹只有逐字稿），網頁仍然會產生，只是只有逐字稿那一段 — 讓使用者隨時都能拿到「網頁版」，不用額外判斷條件。

## 明確排除的範圍（YAGNI）

- 不實作完整 CommonMark（不支援表格、巢狀清單、HTML 混排）。
- 不做筆記自動存檔到磁碟（跟 `subtitleHistory` 一樣，筆記只存在記憶體裡，直到 `stop()` 產生最終檔案）。
- 不做筆記編輯器的語法高亮，編輯區是純文字，渲染結果只在預覽/最終網頁看得到。
- 不支援直接拖曳圖片檔案（僅支援「貼上剪貼簿圖片」，符合這次需求的字面描述）。
- 不做多場會議記錄的歷史瀏覽/搜尋介面（每場會議各自產生獨立檔案，沿用現有模式）。
