# 會議記錄與 Action Items 自動生成 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 停止翻譯後，自動把逐字稿送給 Gemini 文字模型整理成結構化會議記錄（摘要／討論重點／待辦事項），存成配對的 Markdown 檔案並在 App 內彈窗顯示，失敗時不影響已保存的原始逐字稿。

**Architecture:** 新增 `GeminiSummaryService.swift`（資料模型 + Gemini `generateContent` REST 呼叫 + JSON 解析 + Markdown 轉換），與現有 Live WebSocket 翻譯連線完全解耦；新增 `MeetingMinutesView.swift` 顯示結果；`ContentView.swift` 的 `TranslatorViewModel.stop()` 在逐字稿存檔成功後串接觸發。

**Tech Stack:** Swift 5 / SwiftUI / Foundation `URLSession` async-await，直接用 `swiftc` 編譯（專案沒有 Xcode 專案或 XCTest target），透過 `build_app.sh` 打包成 `.app`。

## Global Constraints

- 摘要模型固定為常數 `gemini-3.5-flash`，不在 UI 曝露（design spec：模型選用章節）。
- 分析文字來源只用 `subtitleHistory` 的 `translatedText`（繁中翻譯），不用原文（design spec：API 呼叫方式章節）。
- 逐字稿存檔（`exportTranscript`）永遠優先、不受摘要功能影響；摘要失敗不得刪除或覆蓋已存的逐字稿（design spec：架構、成功與失敗處理章節）。
- 翻譯文字合併後長度 < 30 字時，略過 API 呼叫（design spec：觸發時機與狀態章節）。
- 摘要檔案與逐字稿檔案共用同一組 timestamp，檔名分別為 `meeting-<ts>.md` 與 `meeting-<ts>-minutes.md`（design spec：成功與失敗處理章節）。
- 專案無 XCTest / Xcode 專案；本計畫的「測試」對純邏輯用暫存腳本 + `swiftc` 直接編譯執行驗證，對 UI／整合改動用 `swiftc -typecheck`（跨檔案型別檢查）與最終 `./build_app.sh` 全量編譯 + 手動情境驗證。

---

### Task 1: MeetingMinutes 資料模型與回應解析（GeminiSummaryService.swift）

**Files:**
- Create: `GeminiSummaryService.swift`
- Test: 暫存檔（`mktemp -d` 建立，驗證後刪除，不進 repo）

**Interfaces:**
- Produces:
  - `struct ActionItem: Codable { let task: String; let owner: String?; let deadline: String? }`
  - `struct MeetingMinutes: Codable { let summary: String; let keyPoints: [String]; let actionItems: [ActionItem] }`
  - `enum GeminiSummaryError: LocalizedError { case emptyTranscript, invalidURL, requestFailed(String), httpError(Int, String), emptyResponse, decodingFailed(String) }`（`errorDescription` 回傳中文說明）
  - `enum GeminiSummaryService { static func parseMinutes(from responseBody: Data) throws -> MeetingMinutes }`

- [ ] **Step 1: 建立 GeminiSummaryService.swift，含資料模型、錯誤型別，以及尚未實作的 parseMinutes stub**

```swift
import Foundation

struct ActionItem: Codable {
    let task: String
    let owner: String?
    let deadline: String?
}

struct MeetingMinutes: Codable {
    let summary: String
    let keyPoints: [String]
    let actionItems: [ActionItem]
}

enum GeminiSummaryError: LocalizedError {
    case emptyTranscript
    case invalidURL
    case requestFailed(String)
    case httpError(Int, String)
    case emptyResponse
    case decodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyTranscript: return "逐字稿內容為空"
        case .invalidURL: return "無法建立 API 請求網址"
        case .requestFailed(let msg): return "網路請求失敗：\(msg)"
        case .httpError(let code, let msg): return "API 回應錯誤（\(code)）：\(msg)"
        case .emptyResponse: return "API 未回傳內容"
        case .decodingFailed(let msg): return "解析回應失敗：\(msg)"
        }
    }
}

enum GeminiSummaryService {
    static let model = "gemini-3.5-flash"

    /// 從 Gemini generateContent 的完整回應 Data 中，取出 candidates[0].content.parts[0].text
    /// （這是一段 JSON 字串，因為請求時指定了 responseMimeType: application/json），
    /// 再把它解碼成 MeetingMinutes。
    static func parseMinutes(from responseBody: Data) throws -> MeetingMinutes {
        throw GeminiSummaryError.emptyResponse
    }
}
```

- [ ] **Step 2: 寫驗證腳本，餵一份模擬的 Gemini API 回應 envelope，斷言解析結果**

```bash
TESTDIR=$(mktemp -d)
cat > "$TESTDIR/verify_parse.swift" << 'SWIFT_EOF'
import Foundation

let sampleEnvelope = """
{
  "candidates": [
    {
      "content": {
        "role": "model",
        "parts": [
          {
            "text": "{\\"summary\\":\\"團隊討論了第三季的產品路線圖。\\",\\"keyPoints\\":[\\"確認新功能優先順序\\",\\"檢視上季度效能數據\\"],\\"actionItems\\":[{\\"task\\":\\"整理效能數據報告\\",\\"owner\\":\\"小美\\",\\"deadline\\":\\"下週五\\"},{\\"task\\":\\"更新路線圖文件\\",\\"owner\\":null,\\"deadline\\":null}]}"
          }
        ]
      }
    }
  ]
}
"""

let data = sampleEnvelope.data(using: .utf8)!
let minutes = try GeminiSummaryService.parseMinutes(from: data)

assert(minutes.summary == "團隊討論了第三季的產品路線圖。", "summary 不符")
assert(minutes.keyPoints.count == 2, "keyPoints 數量不符")
assert(minutes.actionItems.count == 2, "actionItems 數量不符")
assert(minutes.actionItems[0].owner == "小美", "owner 解析錯誤")
assert(minutes.actionItems[1].owner == nil, "owner 應為 nil")

print("OK: parseMinutes 驗證通過")
SWIFT_EOF
cp GeminiSummaryService.swift "$TESTDIR/"
swiftc "$TESTDIR/GeminiSummaryService.swift" "$TESTDIR/verify_parse.swift" -o "$TESTDIR/verify_parse" 2>&1
"$TESTDIR/verify_parse"
```

- [ ] **Step 3: 執行，確認因為 stub 而失敗**

Run 上面整段腳本。
Expected: 編譯成功，但執行時因為 `parseMinutes` 一定 throw `emptyResponse`，程式在 `try` 處拋出未捕捉的錯誤而中止（非 `OK:` 訊息）。

- [ ] **Step 4: 實作 parseMinutes 的真正邏輯**

把 `GeminiSummaryService.swift` 裡的 `parseMinutes` 換成：

```swift
    static func parseMinutes(from responseBody: Data) throws -> MeetingMinutes {
        guard
            let json = try? JSONSerialization.jsonObject(with: responseBody) as? [String: Any],
            let candidates = json["candidates"] as? [[String: Any]],
            let firstCandidate = candidates.first,
            let content = firstCandidate["content"] as? [String: Any],
            let parts = content["parts"] as? [[String: Any]],
            let text = parts.first?["text"] as? String,
            let textData = text.data(using: .utf8)
        else {
            throw GeminiSummaryError.emptyResponse
        }

        do {
            return try JSONDecoder().decode(MeetingMinutes.self, from: textData)
        } catch {
            throw GeminiSummaryError.decodingFailed(error.localizedDescription)
        }
    }
```

- [ ] **Step 5: 重新執行驗證腳本，確認通過**

```bash
cp GeminiSummaryService.swift "$TESTDIR/"
swiftc "$TESTDIR/GeminiSummaryService.swift" "$TESTDIR/verify_parse.swift" -o "$TESTDIR/verify_parse" 2>&1
"$TESTDIR/verify_parse"
rm -rf "$TESTDIR"
```

Expected: 印出 `OK: parseMinutes 驗證通過`，結束碼 0。

- [ ] **Step 6: Commit**

```bash
git add GeminiSummaryService.swift
git commit -m "feat: add MeetingMinutes model and Gemini response parsing"
```

---

### Task 2: 會議記錄轉 Markdown（renderMarkdown）

**Files:**
- Modify: `GeminiSummaryService.swift`
- Test: 暫存檔（`mktemp -d`，驗證後刪除）

**Interfaces:**
- Consumes: `MeetingMinutes`、`ActionItem`（Task 1）
- Produces: `enum GeminiSummaryService { static func renderMarkdown(_ minutes: MeetingMinutes) -> String }`

- [ ] **Step 1: 寫驗證腳本，先斷言 renderMarkdown 產出的 Markdown 內容（此時函式還不存在）**

```bash
TESTDIR=$(mktemp -d)
cat > "$TESTDIR/verify_render.swift" << 'SWIFT_EOF'
import Foundation

let minutes = MeetingMinutes(
    summary: "團隊討論了第三季的產品路線圖。",
    keyPoints: ["確認新功能優先順序", "檢視上季度效能數據"],
    actionItems: [
        ActionItem(task: "整理效能數據報告", owner: "小美", deadline: "下週五"),
        ActionItem(task: "更新路線圖文件", owner: nil, deadline: nil)
    ]
)

let markdown = GeminiSummaryService.renderMarkdown(minutes)

assert(markdown.contains("# 會議記錄"), "缺少標題")
assert(markdown.contains("## 摘要"), "缺少摘要段落")
assert(markdown.contains("團隊討論了第三季的產品路線圖。"), "缺少摘要內容")
assert(markdown.contains("- 確認新功能優先順序"), "缺少討論重點")
assert(markdown.contains("- [ ] 整理效能數據報告（負責人：小美，期限：下週五）"), "待辦事項格式不符")
assert(markdown.contains("- [ ] 更新路線圖文件") && !markdown.contains("更新路線圖文件（"), "無負責人/期限時不應附加括號")

print("OK: renderMarkdown 驗證通過")
SWIFT_EOF
cp GeminiSummaryService.swift "$TESTDIR/"
swiftc "$TESTDIR/GeminiSummaryService.swift" "$TESTDIR/verify_render.swift" -o "$TESTDIR/verify_render" 2>&1
"$TESTDIR/verify_render"
```

- [ ] **Step 2: 執行，確認編譯失敗（renderMarkdown 尚未定義）**

Run 上面整段腳本。
Expected: `swiftc` 編譯錯誤，訊息包含 `renderMarkdown` 找不到（例如 `error: type 'GeminiSummaryService' has no member 'renderMarkdown'`）。

- [ ] **Step 3: 在 GeminiSummaryService.swift 的 enum 內加入 renderMarkdown**

```swift
    static func renderMarkdown(_ minutes: MeetingMinutes) -> String {
        var lines = ["# 會議記錄", "", "## 摘要", minutes.summary, "", "## 討論重點"]

        if minutes.keyPoints.isEmpty {
            lines.append("（無）")
        } else {
            lines.append(contentsOf: minutes.keyPoints.map { "- \($0)" })
        }

        lines.append("")
        lines.append("## 待辦事項")

        if minutes.actionItems.isEmpty {
            lines.append("（無明確待辦事項）")
        } else {
            for item in minutes.actionItems {
                var line = "- [ ] \(item.task)"
                var meta: [String] = []
                if let owner = item.owner { meta.append("負責人：\(owner)") }
                if let deadline = item.deadline { meta.append("期限：\(deadline)") }
                if !meta.isEmpty { line += "（\(meta.joined(separator: "，"))）" }
                lines.append(line)
            }
        }

        return lines.joined(separator: "\n")
    }
```

- [ ] **Step 4: 重新執行驗證腳本，確認通過**

```bash
cp GeminiSummaryService.swift "$TESTDIR/"
swiftc "$TESTDIR/GeminiSummaryService.swift" "$TESTDIR/verify_render.swift" -o "$TESTDIR/verify_render" 2>&1
"$TESTDIR/verify_render"
rm -rf "$TESTDIR"
```

Expected: 印出 `OK: renderMarkdown 驗證通過`，結束碼 0。

- [ ] **Step 5: Commit**

```bash
git add GeminiSummaryService.swift
git commit -m "feat: render MeetingMinutes as markdown"
```

---

### Task 3: Gemini generateContent 網路呼叫（generateMinutes）

**Files:**
- Modify: `GeminiSummaryService.swift`

**Interfaces:**
- Consumes: `MeetingMinutes`, `ActionItem`, `GeminiSummaryError`, `GeminiSummaryService.parseMinutes(from:)`（Task 1）
- Produces: `enum GeminiSummaryService { static func generateMinutes(apiKey: String, transcript: String) async throws -> MeetingMinutes }`

這一步需要真實打 Gemini API，無法在無網路/無金鑰的環境自動化驗證，因此用型別檢查取代單元測試；實際行為在 Task 6 的手動情境驗證中確認。

- [ ] **Step 1: 在 GeminiSummaryService.swift 的 enum 內加入 generateMinutes**

```swift
    static func generateMinutes(apiKey: String, transcript: String) async throws -> MeetingMinutes {
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GeminiSummaryError.emptyTranscript
        }

        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent?key=\(apiKey)") else {
            throw GeminiSummaryError.invalidURL
        }

        let responseSchema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "summary": ["type": "STRING"],
                "keyPoints": ["type": "ARRAY", "items": ["type": "STRING"]],
                "actionItems": [
                    "type": "ARRAY",
                    "items": [
                        "type": "OBJECT",
                        "properties": [
                            "task": ["type": "STRING"],
                            "owner": ["type": "STRING", "nullable": true],
                            "deadline": ["type": "STRING", "nullable": true]
                        ],
                        "required": ["task"]
                    ]
                ]
            ],
            "required": ["summary", "keyPoints", "actionItems"]
        ]

        let prompt = """
        你是一位專業的會議記錄助理。以下是一場會議的繁體中文逐字稿（依發言順序排列，可能包含不通順或重複之處，請自行判讀語意）。
        請根據逐字稿內容，整理成結構化的會議記錄：
        1. summary：一段話總結這場會議討論的主題與結論。
        2. keyPoints：條列討論過程中的重點，依討論順序排列。
        3. actionItems：從逐字稿中明確可辨識的待辦事項，每項包含 task（待辦內容）；若逐字稿中有明確提到負責人才填 owner，有明確提到期限才填 deadline，否則留空。若逐字稿中沒有任何明確待辦事項，回傳空陣列，不要臆測。

        逐字稿：
        \(transcript)
        """

        let body: [String: Any] = [
            "contents": [
                ["role": "user", "parts": [["text": prompt]]]
            ],
            "generationConfig": [
                "responseMimeType": "application/json",
                "responseSchema": responseSchema
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GeminiSummaryError.requestFailed(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw GeminiSummaryError.requestFailed("無效的伺服器回應")
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let bodyText = String(data: data, encoding: .utf8) ?? ""
            throw GeminiSummaryError.httpError(httpResponse.statusCode, bodyText)
        }

        return try parseMinutes(from: data)
    }
```

- [ ] **Step 2: 型別檢查整個檔案（獨立編譯，不需要完整 App 的 SDK 目標）**

```bash
TESTDIR=$(mktemp -d)
swiftc -typecheck GeminiSummaryService.swift -o "$TESTDIR/out" 2>&1
```

Expected: 無錯誤輸出，結束碼 0。

- [ ] **Step 3: Commit**

```bash
git add GeminiSummaryService.swift
git commit -m "feat: call Gemini generateContent API to produce meeting minutes"
```

---

### Task 4: 會議記錄顯示畫面（MeetingMinutesView）

**Files:**
- Create: `MeetingMinutesView.swift`

**Interfaces:**
- Consumes: `MeetingMinutes`, `ActionItem`（Task 1）
- Produces: `struct MeetingMinutesView: View { let minutes: MeetingMinutes; let savedFileURL: URL?; init(minutes: MeetingMinutes, savedFileURL: URL?) }`

- [ ] **Step 1: 建立 MeetingMinutesView.swift**

```swift
import SwiftUI
import AppKit

struct MeetingMinutesView: View {
    let minutes: MeetingMinutes
    let savedFileURL: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("會議記錄")
                .font(.title2)
                .bold()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("摘要").font(.headline)
                        Text(minutes.summary)
                    }

                    if !minutes.keyPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("討論重點").font(.headline)
                            ForEach(minutes.keyPoints, id: \.self) { point in
                                Text("• \(point)")
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("待辦事項").font(.headline)
                        if minutes.actionItems.isEmpty {
                            Text("（無明確待辦事項）").foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(minutes.actionItems.enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("• \(item.task)")
                                    if let owner = item.owner {
                                        Text("   負責人：\(owner)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let deadline = item.deadline {
                                        Text("   期限：\(deadline)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            HStack {
                if let url = savedFileURL {
                    Button("在 Finder 顯示") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                Spacer()
                Button("關閉") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 380)
    }
}
```

- [ ] **Step 2: 型別檢查（跟 Task 1/2 的模型檔一起編譯）**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  GeminiSummaryService.swift MeetingMinutesView.swift \
  -o "$TESTDIR/out" 2>&1
```

Expected: 無錯誤輸出（可能有 `error: 'main' attribute...` 之類的無害警告可忽略，只要沒有型別或語法錯誤），結束碼 0。

- [ ] **Step 3: Commit**

```bash
git add MeetingMinutesView.swift
git commit -m "feat: add MeetingMinutesView sheet UI"
```

---

### Task 5: TranslatorViewModel 整合（觸發、狀態、存檔配對）

**Files:**
- Modify: `ContentView.swift:91-140`（`stop()` 與 `exportTranscript()`），並在 `TranslatorViewModel` 內新增狀態與 `generateMinutes` 方法
- Modify: `ContentView.swift:377-381`（`ContentView` body 尾端加上 `.sheet` 與產生中提示）

**Interfaces:**
- Consumes: `GeminiSummaryService.generateMinutes(apiKey:transcript:)`（Task 3）、`GeminiSummaryService.renderMarkdown(_:)`（Task 2）、`MeetingMinutesView`（Task 4）
- Produces: `TranslatorViewModel` 新增 `@Published var minutes: MeetingMinutes?`、`@Published var isGeneratingMinutes: Bool`、`@Published var showMinutesSheet: Bool`、`@Published var minutesFileURL: URL?`

- [ ] **Step 1: 修改 `exportTranscript()`，存檔成功時回傳 timestamp，失敗回傳 nil**

把 `ContentView.swift` 裡原本的：

```swift
    @discardableResult
    private func exportTranscript() -> Bool {
        guard !subtitleHistory.isEmpty else { return false }

        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HH-mm"
        let timestamp = formatter.string(from: now)
        let filename = "meeting-\(timestamp).md"

        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let displayDate = displayFormatter.string(from: now)

        var lines = ["# 會議翻譯記錄", "日期：\(displayDate)", "", "---", ""]
        for line in subtitleHistory {
            if !line.originalText.isEmpty {
                lines.append("> \(line.originalText)")
            }
            if !line.translatedText.isEmpty {
                lines.append(line.translatedText)
            }
            lines.append("")
        }

        let content = lines.joined(separator: "\n")

        do {
            try content.write(to: desktopURL, atomically: true, encoding: .utf8)
            self.status = "已儲存：~/Desktop/\(filename)"
        } catch {
            self.status = "匯出失敗：\(error.localizedDescription)"
        }
        return true
    }
```

換成：

```swift
    @discardableResult
    private func exportTranscript() -> String? {
        guard !subtitleHistory.isEmpty else { return nil }

        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HH-mm"
        let timestamp = formatter.string(from: now)
        let filename = "meeting-\(timestamp).md"

        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let displayDate = displayFormatter.string(from: now)

        var lines = ["# 會議翻譯記錄", "日期：\(displayDate)", "", "---", ""]
        for line in subtitleHistory {
            if !line.originalText.isEmpty {
                lines.append("> \(line.originalText)")
            }
            if !line.translatedText.isEmpty {
                lines.append(line.translatedText)
            }
            lines.append("")
        }

        let content = lines.joined(separator: "\n")

        do {
            try content.write(to: desktopURL, atomically: true, encoding: .utf8)
            self.status = "已儲存：~/Desktop/\(filename)"
        } catch {
            self.status = "匯出失敗：\(error.localizedDescription)"
            return nil
        }
        return timestamp
    }
```

（原本的實作無論存檔成功或失敗都回傳 `true`；這裡一併修正，因為本功能需要「存檔確實成功」這個訊號才能決定要不要觸發摘要產生，這正是 design spec 裡「摘要失敗不得影響逐字稿、逐字稿優先」原則的前提。）

- [ ] **Step 2: 修改 `stop()`，存檔成功後觸發 generateMinutes**

把：

```swift
    func stop() {
        isRunning = false
        Task { await captureManager.stopCapture() }
        geminiConnection?.disconnect()
        geminiConnection = nil
        playbackManager.stop()
        if !exportTranscript() {
            status = "已停止"
        }
    }
```

換成：

```swift
    func stop() {
        isRunning = false
        Task { await captureManager.stopCapture() }
        geminiConnection?.disconnect()
        geminiConnection = nil
        playbackManager.stop()
        if let timestamp = exportTranscript() {
            Task { await generateMinutes(timestamp: timestamp) }
        } else {
            status = "已停止"
        }
    }
```

- [ ] **Step 3: 新增狀態欄位與 generateMinutes 方法**

在 `TranslatorViewModel` 內，`@Published var enableVoiceTranslation = true` 那行下方加入：

```swift
    @Published var minutes: MeetingMinutes?
    @Published var isGeneratingMinutes: Bool = false
    @Published var showMinutesSheet: Bool = false
    @Published var minutesFileURL: URL?
```

並在 `exportTranscript()` 方法之後（`stop()` 之後也可以，只要在同一個 class 內）新增：

```swift
    private func generateMinutes(timestamp: String) async {
        let transcript = subtitleHistory.map { $0.translatedText }.joined(separator: "\n")
        guard transcript.count >= 30 else {
            status = "已停止"
            return
        }

        isGeneratingMinutes = true
        status = "正在整理會議記錄..."

        do {
            let result = try await GeminiSummaryService.generateMinutes(apiKey: apiKey, transcript: transcript)

            let filename = "meeting-\(timestamp)-minutes.md"
            let desktopURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop")
                .appendingPathComponent(filename)
            let markdown = GeminiSummaryService.renderMarkdown(result)
            try? markdown.write(to: desktopURL, atomically: true, encoding: .utf8)

            self.minutes = result
            self.minutesFileURL = desktopURL
            self.isGeneratingMinutes = false
            self.showMinutesSheet = true
            self.status = "會議記錄已儲存：~/Desktop/\(filename)"
        } catch {
            self.isGeneratingMinutes = false
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.status = "會議記錄產生失敗：\(message)（逐字稿已保存）"
        }
    }
```

- [ ] **Step 4: 在 ContentView 的 body 加上產生中提示與 sheet**

把 `ContentView.swift` 尾端：

```swift
        .frame(minWidth: 550, minHeight: 670)
        .onAppear {
            viewModel.refreshApps()
        }
    }
}
```

換成：

```swift
        .frame(minWidth: 550, minHeight: 670)
        .onAppear {
            viewModel.refreshApps()
        }
        .overlay(alignment: .bottom) {
            if viewModel.isGeneratingMinutes {
                Text("正在整理會議記錄...")
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(NSColor.windowBackgroundColor).opacity(0.9))
                    .cornerRadius(8)
                    .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $viewModel.showMinutesSheet) {
            if let minutes = viewModel.minutes {
                MeetingMinutesView(minutes: minutes, savedFileURL: viewModel.minutesFileURL)
            }
        }
    }
}
```

- [ ] **Step 5: 型別檢查整個專案（跨檔案，含 ScreenCaptureKit/AVFoundation 依賴，需要完整 SDK 目標）**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  TranslatorApp.swift ContentView.swift AudioCaptureManager.swift AudioPlaybackManager.swift GeminiLiveConnection.swift FloatingSubtitleWindow.swift GeminiSummaryService.swift MeetingMinutesView.swift \
  -o "$TESTDIR/out" 2>&1
```

Expected: 無型別錯誤輸出，結束碼 0。

- [ ] **Step 6: Commit**

```bash
git add ContentView.swift
git commit -m "feat: trigger meeting minutes generation after stopping translation"
```

---

### Task 6: 打包腳本更新與端對端手動驗證

**Files:**
- Modify: `build_app.sh:34-39`

**Interfaces:**
- Consumes: 全部前面任務的檔案

- [ ] **Step 1: 把新檔案加入 build_app.sh 的 swiftc 編譯清單**

把：

```bash
swiftc \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  -O \
  -o "${MAC_OS_DIR}/${APP_NAME}" \
  TranslatorApp.swift \
  ContentView.swift \
  AudioCaptureManager.swift \
  AudioPlaybackManager.swift \
  GeminiLiveConnection.swift \
  FloatingSubtitleWindow.swift
```

換成：

```bash
swiftc \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  -O \
  -o "${MAC_OS_DIR}/${APP_NAME}" \
  TranslatorApp.swift \
  ContentView.swift \
  AudioCaptureManager.swift \
  AudioPlaybackManager.swift \
  GeminiLiveConnection.swift \
  FloatingSubtitleWindow.swift \
  GeminiSummaryService.swift \
  MeetingMinutesView.swift
```

- [ ] **Step 2: 執行完整打包，確認編譯成功**

```bash
chmod +x build_app.sh
./build_app.sh
```

Expected: 印出 `✅ 打包完成！`，且產生 `MeetingTranslator.app`。

- [ ] **Step 3: Commit 打包腳本變更**

```bash
git add build_app.sh
git commit -m "build: include GeminiSummaryService and MeetingMinutesView in build_app.sh"
```

- [ ] **Step 4: 手動情境驗證一（正常流程）**

```bash
open MeetingTranslator.app
```

1. 貼上有效的 Gemini API Key，選擇一個有聲音播放的 App，點「開始即時翻譯」。
2. 讓它翻譯至少幾句話（確保合併後的翻譯文字 ≥ 30 字）。
3. 點「停止翻譯」。
4. 確認狀態列依序出現「正在整理會議記錄...」→「會議記錄已儲存：~/Desktop/...」。
5. 確認彈出 `MeetingMinutesView`，內容有摘要／討論重點／待辦事項（或「無明確待辦事項」）。
6. 確認桌面同時有 `meeting-<ts>.md` 與 `meeting-<ts>-minutes.md` 兩個檔案，且 timestamp 相同。
7. 點「在 Finder 顯示」，確認能正確跳到該檔案。

Expected: 以上全部符合，App 不 crash。

- [ ] **Step 5: 手動情境驗證二（逐字稿過短）**

1. 點「開始即時翻譯」後在 5 秒內立刻點「停止翻譯」（幾乎沒有字幕產生）。

Expected: 狀態列顯示「已停止」，不會呼叫摘要 API，不會彈出 `MeetingMinutesView`，App 不 crash。

- [ ] **Step 6: 手動情境驗證三（API 錯誤）**

1. 重新開始翻譯，讓它累積足夠的翻譯文字（≥ 30 字）。
2. 停止翻譯前，把系統網路關閉（或先把 API Key 改成無效值再開始/停止一輪）。
3. 點「停止翻譯」。

Expected: 狀態列顯示類似「會議記錄產生失敗：...（逐字稿已保存）」的訊息；桌面上的 `meeting-<ts>.md` 逐字稿檔案仍正常存在且內容完整；不會產生 `-minutes.md` 檔案；App 不 crash。
