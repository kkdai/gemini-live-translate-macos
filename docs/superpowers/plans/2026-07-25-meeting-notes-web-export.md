# 會議筆記編輯器與網頁版會議記錄匯出 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 讓使用者能在開會同時用 Markdown 寫筆記、貼上剪貼簿截圖，停止翻譯後自動把 AI 摘要、使用者筆記（含圖）、雙語逐字稿整合成一份可分享的網頁版會議記錄。

**Architecture:** 新增 `MarkdownRenderer.swift`（純邏輯的 Markdown → HTML 轉換器，供即時預覽與最終網頁匯出共用）、`MeetingNotesEditor.swift`（自訂 `NSTextView` 的貼圖筆記編輯器）、`NotesPreviewView.swift`（`WKWebView` 即時預覽）。`ContentView.swift` 重構 session timestamp 產生時機（從「停止時」提前到「開始時／首次需要時」），並把視窗改為三欄式版面。

**Tech Stack:** Swift 5 / SwiftUI / AppKit（`NSTextView`/`NSPasteboard`/`NSImage`）/ WebKit（`WKWebView`）/ Foundation（`NSRegularExpression`），直接用 `swiftc` 編譯，無 Xcode 專案、無 XCTest。已驗證 `import WebKit` 在這個專案的裸 `swiftc` 編譯流程下不需要額外的 `-framework` 旗標即可正常連結。

## Global Constraints

- 三欄視窗（字幕｜筆記編輯｜即時預覽）最小寬度 1200pt。
- Markdown 渲染只支援子集：標題 `#`/`##`/`###`、粗體 `**x**`、斜體 `*x*`、行內程式碼 `` `x` ``、程式碼區塊 ```` ``` ````、無序清單 `-`/`*`、有序清單 `1.`、連結 `[text](url)`、圖片 `![alt](path)`、分隔線 `---`、段落。不支援表格、巢狀清單、HTML 混排。
- 圖片一律轉存為 PNG，路徑格式 `meeting-<sessionTimestamp>-assets/img-<uuid>.png`；assets 資料夾**延遲建立**（第一次真的要存圖才建立，不在 `start()` 時預先建立）。
- Session timestamp 改由 `ensureSessionTimestamp()` 產生並快取；`start()` 時清空重置成新的一組；若使用者在按下「開始」前就已在筆記貼圖，貼圖當下即建立 timestamp，`start()` 之後不會覆蓋它。
- `meetingNotes`（筆記文字本身）在新會議 `start()` 時**不清空**，只有 `sessionTimestamp`／`assetsDirectoryURL` 會重置。
- 網頁匯出檔名 `meeting-<sessionTimestamp>.html`，存於 `~/Desktop/`；內容依序：AI 摘要（若 `minutes` 有值才附上）→ 使用者筆記（若非空才附上）→ 雙語逐字稿（一定有，因為進入這段流程前 `exportTranscript()` 已成功）。
- 網頁匯出必須在 AI 摘要流程「結束」後才觸發（不論摘要成功、被跳過、或失敗），但**新會議取消舊摘要任務時不觸發**（避免用已經過期的 `subtitleHistory`/`meetingNotes` 產生錯誤的網頁）。
- 專案無 XCTest / Xcode 專案：`MarkdownRenderer.swift` 純邏輯用 `mktemp` + `swiftc` 直接編譯執行驗證；其餘涉及 AppKit/SwiftUI/WebKit 的變更用 `swiftc -typecheck`（跨檔案型別檢查）驗證；實際貼圖/預覽/匯出行為在最後手動驗證。

---

### Task 1: MarkdownRenderer.swift — Markdown → HTML 轉換器

**Files:**
- Create: `MarkdownRenderer.swift`
- Test: 暫存檔（`mktemp -d`，驗證後刪除，不進 repo）

**Interfaces:**
- Produces:
  - `enum MarkdownRenderer { static func renderHTML(_ markdown: String) -> String }` — 回傳 `<body>` 內的 HTML 片段（不含外層 `<html>`/`<head>`）。
  - `enum MarkdownRenderer { static func renderFullPage(title: String, sections: [(heading: String, html: String)]) -> String }` — 回傳完整的自帶樣式 HTML 文件，依序把 `sections` 包成 `<section><h2>heading</h2>html</section>`。

- [ ] **Step 1: 建立 MarkdownRenderer.swift**

```swift
import Foundation

enum MarkdownRenderer {

    static func renderHTML(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var html: [String] = []
        var index = 0
        var paragraphBuffer: [String] = []
        var listBuffer: [String] = []
        var listTag: String?

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            html.append("<p>" + paragraphBuffer.joined(separator: "<br>") + "</p>")
            paragraphBuffer = []
        }

        func flushList() {
            guard let tag = listTag, !listBuffer.isEmpty else { return }
            html.append("<\(tag)>" + listBuffer.joined() + "</\(tag)>")
            listBuffer = []
            listTag = nil
        }

        while index < lines.count {
            let rawLine = lines[index]
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("```") {
                flushParagraph()
                flushList()
                index += 1
                var codeLines: [String] = []
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(escapeHTML(lines[index]))
                    index += 1
                }
                html.append("<pre><code>" + codeLines.joined(separator: "\n") + "</code></pre>")
                index += 1
                continue
            }

            if line.isEmpty {
                flushParagraph()
                flushList()
                index += 1
                continue
            }

            if line == "---" {
                flushParagraph()
                flushList()
                html.append("<hr>")
                index += 1
                continue
            }

            if let headerMatch = headerLevel(line) {
                flushParagraph()
                flushList()
                html.append("<h\(headerMatch.level)>" + renderInline(headerMatch.text) + "</h\(headerMatch.level)>")
                index += 1
                continue
            }

            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushParagraph()
                if listTag != "ul" {
                    flushList()
                    listTag = "ul"
                }
                let itemText = String(line.dropFirst(2))
                listBuffer.append("<li>" + renderInline(itemText) + "</li>")
                index += 1
                continue
            }

            if let orderedText = orderedListItem(line) {
                flushParagraph()
                if listTag != "ol" {
                    flushList()
                    listTag = "ol"
                }
                listBuffer.append("<li>" + renderInline(orderedText) + "</li>")
                index += 1
                continue
            }

            flushList()
            paragraphBuffer.append(renderInline(line))
            index += 1
        }

        flushParagraph()
        flushList()

        return html.joined(separator: "\n")
    }

    static func renderFullPage(title: String, sections: [(heading: String, html: String)]) -> String {
        let body = sections.map { section in
            "<section><h2>\(escapeHTML(section.heading))</h2>\n\(section.html)</section>"
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="zh-Hant">
        <head>
        <meta charset="UTF-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body { font-family: -apple-system, "PingFang TC", sans-serif; max-width: 860px; margin: 40px auto; padding: 0 20px; line-height: 1.6; color: #1a1a1a; }
        h1 { border-bottom: 2px solid #ddd; padding-bottom: 8px; }
        h2 { margin-top: 40px; color: #333; }
        section { margin-bottom: 32px; }
        pre { background: #f5f5f5; padding: 12px; border-radius: 6px; overflow-x: auto; }
        code { background: #f0f0f0; padding: 2px 4px; border-radius: 3px; font-family: ui-monospace, monospace; }
        pre code { background: none; padding: 0; }
        img { max-width: 100%; border-radius: 6px; }
        hr { border: none; border-top: 1px solid #ddd; margin: 24px 0; }
        </style>
        </head>
        <body>
        <h1>\(escapeHTML(title))</h1>
        \(body)
        </body>
        </html>
        """
    }

    private static func headerLevel(_ line: String) -> (level: Int, text: String)? {
        for level in stride(from: 3, through: 1, by: -1) {
            let prefix = String(repeating: "#", count: level) + " "
            if line.hasPrefix(prefix) {
                return (level, String(line.dropFirst(prefix.count)))
            }
        }
        return nil
    }

    private static func orderedListItem(_ line: String) -> String? {
        guard let dotRange = line.range(of: ". ") else { return nil }
        let prefix = line[line.startIndex..<dotRange.lowerBound]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber }) else { return nil }
        return String(line[dotRange.upperBound...])
    }

    private static func renderInline(_ text: String) -> String {
        var result = escapeHTML(text)
        result = replacePattern(in: result, pattern: #"!\[([^\]]*)\]\(([^)]+)\)"#) { groups in
            "<img src=\"\(groups[2])\" alt=\"\(groups[1])\">"
        }
        result = replacePattern(in: result, pattern: #"\[([^\]]*)\]\(([^)]+)\)"#) { groups in
            "<a href=\"\(groups[2])\">\(groups[1])</a>"
        }
        result = replacePattern(in: result, pattern: #"\*\*([^*]+)\*\*"#) { groups in
            "<strong>\(groups[1])</strong>"
        }
        result = replacePattern(in: result, pattern: #"`([^`]+)`"#) { groups in
            "<code>\(groups[1])</code>"
        }
        result = replacePattern(in: result, pattern: #"\*([^*]+)\*"#) { groups in
            "<em>\(groups[1])</em>"
        }
        return result
    }

    private static func replacePattern(in text: String, pattern: String, transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let nsText = text as NSString
        var result = ""
        var lastIndex = 0
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            guard match.range.location >= lastIndex else { continue }
            result += nsText.substring(with: NSRange(location: lastIndex, length: match.range.location - lastIndex))
            var groups: [String] = []
            for i in 0..<match.numberOfRanges {
                groups.append(match.range(at: i).location == NSNotFound ? "" : nsText.substring(with: match.range(at: i)))
            }
            result += transform(groups)
            lastIndex = match.range.location + match.range.length
        }
        result += nsText.substring(from: lastIndex)
        return result
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
```

- [ ] **Step 2: 寫驗證腳本，涵蓋標題／粗斜體／清單／圖片／行內與區塊程式碼／分隔線／HTML escape／段落／完整頁面組裝**

```bash
TESTDIR=$(mktemp -d)
cat > "$TESTDIR/verify_render.swift" << 'SWIFT_EOF'
import Foundation

let headerHTML = MarkdownRenderer.renderHTML("# Hello")
assert(headerHTML.contains("<h1>Hello</h1>"), "header 渲染錯誤: \(headerHTML)")

let boldItalicHTML = MarkdownRenderer.renderHTML("**bold** and *italic*")
assert(boldItalicHTML.contains("<strong>bold</strong>"), "bold 渲染錯誤: \(boldItalicHTML)")
assert(boldItalicHTML.contains("<em>italic</em>"), "italic 渲染錯誤: \(boldItalicHTML)")

let listHTML = MarkdownRenderer.renderHTML("- item1\n- item2")
assert(listHTML.contains("<ul><li>item1</li><li>item2</li></ul>"), "list 渲染錯誤: \(listHTML)")

let orderedHTML = MarkdownRenderer.renderHTML("1. first\n2. second")
assert(orderedHTML.contains("<ol><li>first</li><li>second</li></ol>"), "ordered list 渲染錯誤: \(orderedHTML)")

let imageHTML = MarkdownRenderer.renderHTML("![alt](assets/x.png)")
assert(imageHTML.contains("<img src=\"assets/x.png\" alt=\"alt\">"), "image 渲染錯誤: \(imageHTML)")

let codeHTML = MarkdownRenderer.renderHTML("`inline code`")
assert(codeHTML.contains("<code>inline code</code>"), "inline code 渲染錯誤: \(codeHTML)")

let fencedHTML = MarkdownRenderer.renderHTML("```\nlet x = 1\n```")
assert(fencedHTML.contains("<pre><code>let x = 1</code></pre>"), "fenced code 渲染錯誤: \(fencedHTML)")

let hrHTML = MarkdownRenderer.renderHTML("above\n\n---\n\nbelow")
assert(hrHTML.contains("<hr>"), "分隔線渲染錯誤: \(hrHTML)")

let escapedHTML = MarkdownRenderer.renderHTML("5 < 10 & 10 > 5")
assert(escapedHTML.contains("5 &lt; 10 &amp; 10 &gt; 5"), "HTML escape 錯誤: \(escapedHTML)")

let plainHTML = MarkdownRenderer.renderHTML("plain text")
assert(plainHTML.contains("<p>plain text</p>"), "段落渲染錯誤: \(plainHTML)")

let page = MarkdownRenderer.renderFullPage(title: "測試標題", sections: [("區塊A", "<p>內容</p>")])
assert(page.contains("<title>測試標題</title>"), "頁面標題錯誤: \(page)")
assert(page.contains("<h1>測試標題</h1>"), "h1 標題錯誤: \(page)")
assert(page.contains("<h2>區塊A</h2>"), "區塊標題錯誤: \(page)")
assert(page.contains("<p>內容</p>"), "區塊內容錯誤: \(page)")

print("OK: MarkdownRenderer 驗證通過")
SWIFT_EOF
cp MarkdownRenderer.swift "$TESTDIR/"
swiftc "$TESTDIR/MarkdownRenderer.swift" "$TESTDIR/verify_render.swift" -o "$TESTDIR/verify_render" 2>&1
"$TESTDIR/verify_render"
```

- [ ] **Step 3: 執行，確認全部通過**

Run 上面整段腳本。
Expected: 印出 `OK: MarkdownRenderer 驗證通過`，結束碼 0。若有 assertion 失敗，訊息會印出實際渲染結果方便除錯；修正 `MarkdownRenderer.swift` 後重新執行 Step 2 的編譯+執行指令，直到通過。

- [ ] **Step 4: 清理暫存檔並 Commit**

```bash
rm -rf "$TESTDIR"
git add MarkdownRenderer.swift
git commit -m "feat: add Markdown to HTML renderer"
```

---

### Task 2: Session Timestamp 重構

**Files:**
- Modify: `ContentView.swift`（`TranslatorViewModel` 內：新增 `sessionTimestamp` 屬性與 `ensureSessionTimestamp()` 方法，修改 `start()` 與 `exportTranscript()`）

**Interfaces:**
- Produces: `TranslatorViewModel { private func ensureSessionTimestamp() -> String }` — 之後 Task 3（圖片存檔）與 Task 7（網頁匯出的時機判斷已在 Task 1 完成的 `generateMinutes`／`exportWebPage` 呼叫鏈裡）都會用到這個方法產生的字串格式（`yyyy-MM-dd-HH-mm`）。

- [ ] **Step 1: 在 `private var minutesTask: Task<Void, Never>?` 下方新增 `sessionTimestamp` 屬性**

把：
```swift
    private var geminiConnection: GeminiLiveConnection?
    private var minutesTask: Task<Void, Never>?
```

換成：
```swift
    private var geminiConnection: GeminiLiveConnection?
    private var minutesTask: Task<Void, Never>?
    private var sessionTimestamp: String?
```

- [ ] **Step 2: 新增 `ensureSessionTimestamp()` 方法**

在 `stop()` 方法後面、`exportTranscript()` 方法前面插入：

```swift
    private func ensureSessionTimestamp() -> String {
        if let existing = sessionTimestamp {
            return existing
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HH-mm"
        let timestamp = formatter.string(from: Date())
        sessionTimestamp = timestamp
        return timestamp
    }
```

- [ ] **Step 3: `start()` 時重置 session timestamp**

把：
```swift
        minutesTask?.cancel()
        minutesTask = nil
        isGeneratingMinutes = false
        showMinutesSheet = false

        // 1. 初始化連線 (使用用戶輸入的模型)
```

換成：
```swift
        minutesTask?.cancel()
        minutesTask = nil
        isGeneratingMinutes = false
        showMinutesSheet = false
        sessionTimestamp = nil
        _ = ensureSessionTimestamp()

        // 1. 初始化連線 (使用用戶輸入的模型)
```

（這裡故意先清空再立刻呼叫 `ensureSessionTimestamp()` 重新產生：清空是為了讓新會議拿到新的一組時間戳，立刻呼叫是為了讓 timestamp 代表「會議開始時間」而不是等到停止或貼圖時才產生。）

- [ ] **Step 4: `exportTranscript()` 改用 `ensureSessionTimestamp()`，不再自己產生 timestamp**

把：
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
```

換成：
```swift
    @discardableResult
    private func exportTranscript() -> String? {
        guard !subtitleHistory.isEmpty else { return nil }

        let timestamp = ensureSessionTimestamp()
        let filename = "meeting-\(timestamp).md"

        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        let displayDate = displayFormatter.string(from: Date())
```

（其餘 `exportTranscript()` 的內容——組合 `lines`、寫檔、設定 `status`、回傳值——完全不變，只有 timestamp 來源跟 `displayDate` 改成呼叫 `Date()` 拿現在時間這兩處改變。）

- [ ] **Step 5: 型別檢查整個專案**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  TranslatorApp.swift ContentView.swift AudioCaptureManager.swift AudioPlaybackManager.swift GeminiLiveConnection.swift FloatingSubtitleWindow.swift GeminiSummaryService.swift MeetingMinutesView.swift MarkdownRenderer.swift
```

Expected: 無錯誤輸出，結束碼 0。

- [ ] **Step 6: Commit**

```bash
git add ContentView.swift
git commit -m "refactor: move session timestamp generation from stop() to start()"
```

---

### Task 3: 筆記狀態與圖片存檔（TranslatorViewModel）

**Files:**
- Modify: `ContentView.swift`（`TranslatorViewModel` 內：新增 `meetingNotes`／`assetsDirectoryURL` 狀態、`saveNoteImage(_:)` 方法、`start()` 內重置 `assetsDirectoryURL`、新增 `import AppKit`）

**Interfaces:**
- Consumes: `ensureSessionTimestamp()`（Task 2）
- Produces:
  - `TranslatorViewModel { @Published var meetingNotes: String }`
  - `TranslatorViewModel { @Published var assetsDirectoryURL: URL? }`
  - `TranslatorViewModel { func saveNoteImage(_ image: NSImage) -> String? }` — 成功回傳要插入筆記文字的相對路徑（例如 `"meeting-2026-07-25-14-30-assets/img-XXXX.png"`），失敗回傳 `nil`。

- [ ] **Step 1: 新增 `import AppKit`**

把 `ContentView.swift` 最頂端：
```swift
import SwiftUI
@preconcurrency import ScreenCaptureKit
```

換成：
```swift
import SwiftUI
import AppKit
@preconcurrency import ScreenCaptureKit
```

- [ ] **Step 2: 新增 `meetingNotes` 與 `assetsDirectoryURL` 狀態**

把：
```swift
    @Published var minutes: MeetingMinutes?
    @Published var isGeneratingMinutes: Bool = false
    @Published var showMinutesSheet: Bool = false
    @Published var minutesFileURL: URL?
```

換成：
```swift
    @Published var minutes: MeetingMinutes?
    @Published var isGeneratingMinutes: Bool = false
    @Published var showMinutesSheet: Bool = false
    @Published var minutesFileURL: URL?
    @Published var meetingNotes: String = ""
    @Published var assetsDirectoryURL: URL?
```

- [ ] **Step 3: `start()` 時重置 `assetsDirectoryURL`（但不清空 `meetingNotes`）**

把 Task 2 Step 3 加入的這段：
```swift
        sessionTimestamp = nil
        _ = ensureSessionTimestamp()
```

換成：
```swift
        sessionTimestamp = nil
        assetsDirectoryURL = nil
        _ = ensureSessionTimestamp()
```

- [ ] **Step 4: 新增 `saveNoteImage(_:)` 方法**

在 `ensureSessionTimestamp()` 方法後面插入：

```swift
    func saveNoteImage(_ image: NSImage) -> String? {
        guard let tiffData = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:])
        else {
            return nil
        }

        let timestamp = ensureSessionTimestamp()
        let assetsURL: URL
        if let existing = assetsDirectoryURL {
            assetsURL = existing
        } else {
            let url = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop")
                .appendingPathComponent("meeting-\(timestamp)-assets")
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                return nil
            }
            assetsDirectoryURL = url
            assetsURL = url
        }

        let filename = "img-\(UUID().uuidString).png"
        let fileURL = assetsURL.appendingPathComponent(filename)
        do {
            try pngData.write(to: fileURL)
        } catch {
            return nil
        }

        return "meeting-\(timestamp)-assets/\(filename)"
    }
```

- [ ] **Step 5: 型別檢查整個專案**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  TranslatorApp.swift ContentView.swift AudioCaptureManager.swift AudioPlaybackManager.swift GeminiLiveConnection.swift FloatingSubtitleWindow.swift GeminiSummaryService.swift MeetingMinutesView.swift MarkdownRenderer.swift
```

Expected: 無錯誤輸出，結束碼 0。

- [ ] **Step 6: Commit**

```bash
git add ContentView.swift
git commit -m "feat: add meeting notes state and clipboard image saving"
```

---

### Task 4: MeetingNotesEditor.swift — 貼圖筆記編輯器

**Files:**
- Create: `MeetingNotesEditor.swift`

**Interfaces:**
- Produces: `struct MeetingNotesEditor: NSViewRepresentable { @Binding var text: String; var onPasteImage: (NSImage) -> String? }` — `onPasteImage` 在偵測到剪貼簿含圖片時被呼叫，回傳值（非 nil 時）會被插入編輯器文字中，格式為 `![](回傳值)\n`。

- [ ] **Step 1: 建立 MeetingNotesEditor.swift**

```swift
import SwiftUI
import AppKit

struct MeetingNotesEditor: NSViewRepresentable {
    @Binding var text: String
    var onPasteImage: (NSImage) -> String?

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PasteImageTextView()
        textView.delegate = context.coordinator
        textView.onPasteImage = onPasteImage
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.string = text
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? PasteImageTextView else { return }
        textView.onPasteImage = onPasteImage
        if textView.string != text {
            textView.string = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

class PasteImageTextView: NSTextView {
    var onPasteImage: ((NSImage) -> String?)?

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard), let markdownPath = onPasteImage?(image) {
            insertText("![](\(markdownPath))\n", replacementRange: selectedRange())
            return
        }
        super.paste(sender)
    }
}
```

- [ ] **Step 2: 型別檢查（獨立編譯，需要完整 macOS SDK 目標）**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  MeetingNotesEditor.swift \
  -o "$TESTDIR/out" 2>&1
```

Expected: 無錯誤輸出，結束碼 0。

- [ ] **Step 3: Commit**

```bash
git add MeetingNotesEditor.swift
git commit -m "feat: add meeting notes editor with clipboard image paste"
```

---

### Task 5: NotesPreviewView.swift — WKWebView 即時預覽

**Files:**
- Create: `NotesPreviewView.swift`

**Interfaces:**
- Consumes: `MarkdownRenderer.renderHTML(_:)`（Task 1）
- Produces: `struct NotesPreviewView: NSViewRepresentable { var markdown: String; var baseURL: URL? }`

- [ ] **Step 1: 建立 NotesPreviewView.swift**

```swift
import SwiftUI
import WebKit

struct NotesPreviewView: NSViewRepresentable {
    var markdown: String
    var baseURL: URL?

    func makeNSView(context: Context) -> WKWebView {
        WKWebView()
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.scheduleRender(markdown: markdown, baseURL: baseURL, webView: webView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        private var pendingWork: DispatchWorkItem?

        func scheduleRender(markdown: String, baseURL: URL?, webView: WKWebView) {
            pendingWork?.cancel()
            let work = DispatchWorkItem { [weak webView] in
                guard let webView = webView else { return }
                let bodyHTML = MarkdownRenderer.renderHTML(markdown)
                let html = """
                <!DOCTYPE html>
                <html><head><meta charset="UTF-8">
                <style>
                body { font-family: -apple-system, "PingFang TC", sans-serif; padding: 12px; line-height: 1.5; color: #1a1a1a; }
                pre { background: #f5f5f5; padding: 10px; border-radius: 6px; overflow-x: auto; }
                code { background: #f0f0f0; padding: 2px 4px; border-radius: 3px; font-family: ui-monospace, monospace; }
                pre code { background: none; padding: 0; }
                img { max-width: 100%; border-radius: 6px; }
                hr { border: none; border-top: 1px solid #ddd; }
                </style></head>
                <body>\(bodyHTML)</body></html>
                """
                webView.loadHTMLString(html, baseURL: baseURL)
            }
            pendingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
}
```

- [ ] **Step 2: 型別檢查（獨立編譯，需要完整 macOS SDK 目標；同時驗證 WebKit 連結）**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  MarkdownRenderer.swift NotesPreviewView.swift \
  -o "$TESTDIR/out" 2>&1
```

Expected: 無錯誤輸出，結束碼 0。（這個專案已驗證過 `import WebKit` 在裸 `swiftc` 編譯下不需要額外的 `-framework WebKit` 旗標即可連結成功，`-typecheck` 不做連結但這個事實已經在寫這份計畫前用一個獨立的最小範例確認過。）

- [ ] **Step 3: Commit**

```bash
git add NotesPreviewView.swift
git commit -m "feat: add live Markdown preview using WKWebView"
```

---

### Task 6: ContentView 三欄式版面整合

**Files:**
- Modify: `ContentView.swift`（`ContentView` 的 `body`：加寬視窗、包成三欄）

**Interfaces:**
- Consumes: `MeetingNotesEditor`（Task 4）、`NotesPreviewView`（Task 5）、`viewModel.meetingNotes`／`viewModel.assetsDirectoryURL`／`viewModel.saveNoteImage(_:)`（Task 3）

- [ ] **Step 1: 把現有 body 的最外層 `VStack` 包進三欄 `HStack`，並加寬視窗**

把 `ContentView.swift` 目前的：
```swift
struct ContentView: View {
    @ObservedObject var viewModel: TranslatorViewModel
    
    var body: some View {
        VStack(spacing: 14) {
            Text("會議即時雙語翻譯工具")
                .font(.title)
                .bold()
                .padding(.top)
```

換成：
```swift
struct ContentView: View {
    @ObservedObject var viewModel: TranslatorViewModel
    
    var body: some View {
        HStack(spacing: 0) {
        VStack(spacing: 14) {
            Text("會議即時雙語翻譯工具")
                .font(.title)
                .bold()
                .padding(.top)
```

（注意縮排：原本的 `VStack { ... }` 整段內容完全不動，只是在它外層多包一層 `HStack(spacing: 0) {`，這一步只改開頭那幾行，其餘字幕顯示區的程式碼原封不動。）

- [ ] **Step 2: 在原本 `VStack` 結尾之後、`.frame(minWidth: 550, ...)` 之前，關閉這個 `VStack` 並加上筆記欄與預覽欄**

把：
```swift
            .padding([.horizontal, .bottom])
        }
        .frame(minWidth: 550, minHeight: 670)
        .onAppear {
            viewModel.refreshApps()
        }
```

換成：
```swift
            .padding([.horizontal, .bottom])
        }
        .frame(minWidth: 480, maxWidth: .infinity)

        Divider()

        VStack(alignment: .leading, spacing: 6) {
            Text("會議筆記")
                .font(.headline)
                .padding([.top, .horizontal])
            MeetingNotesEditor(text: $viewModel.meetingNotes, onPasteImage: { image in
                viewModel.saveNoteImage(image)
            })
            .padding(.horizontal)
            .padding(.bottom)
        }
        .frame(minWidth: 320, maxWidth: .infinity)

        Divider()

        VStack(alignment: .leading, spacing: 6) {
            Text("預覽")
                .font(.headline)
                .padding([.top, .horizontal])
            NotesPreviewView(markdown: viewModel.meetingNotes, baseURL: viewModel.assetsDirectoryURL)
                .padding(.horizontal)
                .padding(.bottom)
        }
        .frame(minWidth: 320, maxWidth: .infinity)
        }
        .frame(minWidth: 1200, minHeight: 700)
        .onAppear {
            viewModel.refreshApps()
        }
```

（這裡把原本直接掛在最外層 `VStack` 上的 `.frame(minWidth: 550, minHeight: 670)` 拿掉，改成掛在新的最外層 `HStack` 上，數值改成 `minWidth: 1200, minHeight: 700`；字幕區自己的 `VStack` 改成 `.frame(minWidth: 480, maxWidth: .infinity)`。`.onAppear`、`.overlay`、`.sheet` 這幾個 modifier 維持掛在同一層——也就是原本掛在字幕 `VStack` 最外層的那些 modifier，現在改成掛在新的最外層 `HStack` 上；`.overlay` 和 `.sheet` 那兩段本身的內容完全不變，只是因為上面插入了新的 `.frame(minWidth: 1200...)`，它們會接著往下自然銜接在同一個 modifier chain 上，不需要額外搬動。

注意：這兩個 Step 只用最小範圍的字串取代，原本字幕區 `VStack` 中間那一大段內容——Step 1 跟 Step 2 之間、沒有被列出來的所有程式碼——完全不動、不重新縮排。Swift 不在乎縮排，可以編譯通過，但縮排的視覺層級會跟實際的巢狀層級不一致。這是刻意的取捨：先讓功能正確、可編譯、可通過型別檢查，縮排留到之後有需要再處理，不要在這個 Task 裡花時間手動調整中間那段的縮排。）

- [ ] **Step 3: 型別檢查整個專案**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  TranslatorApp.swift ContentView.swift AudioCaptureManager.swift AudioPlaybackManager.swift GeminiLiveConnection.swift FloatingSubtitleWindow.swift GeminiSummaryService.swift MeetingMinutesView.swift MarkdownRenderer.swift MeetingNotesEditor.swift NotesPreviewView.swift
```

Expected: 無型別錯誤輸出，結束碼 0。

- [ ] **Step 4: Commit**

```bash
git add ContentView.swift
git commit -m "feat: add three-column layout with notes editor and live preview"
```

---

### Task 7: 最終網頁匯出（exportWebPage）

**Files:**
- Modify: `ContentView.swift`（`TranslatorViewModel` 內：新增 `exportWebPage(timestamp:)` 方法，修改 `generateMinutes(timestamp:)` 在每個非取消路徑結束前呼叫它）

**Interfaces:**
- Consumes: `MarkdownRenderer.renderHTML(_:)`、`MarkdownRenderer.renderFullPage(title:sections:)`（Task 1）、`GeminiSummaryService.renderMarkdown(_:)`（既有）、`self.minutes`／`self.meetingNotes`／`self.subtitleHistory`（既有／Task 3）
- Produces: `TranslatorViewModel { private func exportWebPage(timestamp: String) }`

- [ ] **Step 1: 新增 `exportWebPage(timestamp:)` 方法**

在 `generateMinutes(timestamp:)` 方法後面插入：

```swift
    private func exportWebPage(timestamp: String) {
        var sections: [(heading: String, html: String)] = []

        if let minutes = self.minutes {
            let minutesHTML = MarkdownRenderer.renderHTML(GeminiSummaryService.renderMarkdown(minutes))
            sections.append(("AI 會議摘要", minutesHTML))
        }

        if !meetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let notesHTML = MarkdownRenderer.renderHTML(meetingNotes)
            sections.append(("會議筆記", notesHTML))
        }

        var transcriptLines: [String] = []
        for line in subtitleHistory {
            if !line.originalText.isEmpty {
                transcriptLines.append("> \(line.originalText)")
            }
            if !line.translatedText.isEmpty {
                transcriptLines.append(line.translatedText)
            }
            transcriptLines.append("")
        }
        let transcriptHTML = MarkdownRenderer.renderHTML(transcriptLines.joined(separator: "\n"))
        sections.append(("雙語逐字稿", transcriptHTML))

        let page = MarkdownRenderer.renderFullPage(title: "會議記錄 \(timestamp)", sections: sections)

        let filename = "meeting-\(timestamp).html"
        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        do {
            try page.write(to: desktopURL, atomically: true, encoding: .utf8)
            self.status = "已產生會議記錄網頁：~/Desktop/\(filename)"
        } catch {
            // 網頁匯出失敗時保留先前的狀態訊息（逐字稿／AI 摘要已各自成功保存），
            // 這是附加的便利功能，失敗不應該掩蓋前面已經成功的訊息。
        }
    }
```

- [ ] **Step 2: 修改 `generateMinutes(timestamp:)`，在每個非取消路徑結束前呼叫 `exportWebPage`**

把目前的：
```swift
    private func generateMinutes(timestamp: String) async {
        let transcript = subtitleHistory.map { $0.translatedText }.joined(separator: "\n")
        guard transcript.count >= 30 else {
            return
        }

        isGeneratingMinutes = true
        status = "正在整理會議記錄..."

        do {
            let result = try await GeminiSummaryService.generateMinutes(apiKey: apiKey, transcript: transcript)
            guard !Task.isCancelled else { return }

            let filename = "meeting-\(timestamp)-minutes.md"
            let desktopURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop")
                .appendingPathComponent(filename)
            let markdown = GeminiSummaryService.renderMarkdown(result)
            try markdown.write(to: desktopURL, atomically: true, encoding: .utf8)

            self.minutes = result
            self.minutesFileURL = desktopURL
            self.isGeneratingMinutes = false
            self.showMinutesSheet = true
            self.status = "會議記錄已儲存：~/Desktop/\(filename)"
        } catch {
            guard !Task.isCancelled else { return }
            self.isGeneratingMinutes = false
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.status = "會議記錄產生失敗：\(message)（逐字稿已保存）"
        }
    }
```

換成：
```swift
    private func generateMinutes(timestamp: String) async {
        let transcript = subtitleHistory.map { $0.translatedText }.joined(separator: "\n")
        guard transcript.count >= 30 else {
            exportWebPage(timestamp: timestamp)
            return
        }

        isGeneratingMinutes = true
        status = "正在整理會議記錄..."

        do {
            let result = try await GeminiSummaryService.generateMinutes(apiKey: apiKey, transcript: transcript)
            guard !Task.isCancelled else { return }

            let filename = "meeting-\(timestamp)-minutes.md"
            let desktopURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop")
                .appendingPathComponent(filename)
            let markdown = GeminiSummaryService.renderMarkdown(result)
            try markdown.write(to: desktopURL, atomically: true, encoding: .utf8)

            self.minutes = result
            self.minutesFileURL = desktopURL
            self.isGeneratingMinutes = false
            self.showMinutesSheet = true
            self.status = "會議記錄已儲存：~/Desktop/\(filename)"
        } catch {
            guard !Task.isCancelled else { return }
            self.isGeneratingMinutes = false
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.status = "會議記錄產生失敗：\(message)（逐字稿已保存）"
        }

        exportWebPage(timestamp: timestamp)
    }
```

（重點：`exportWebPage` 在「逐字稿太短跳過摘要」的分支裡明確呼叫一次然後 `return`；在成功／失敗兩個分支各自的 `guard !Task.isCancelled else { return }` 沒有觸發的情況下，會自然流到 `do/catch` 區塊結束後的最後一行呼叫一次。任何一個 `Task.isCancelled` 的提早 `return` 都不會走到這行，符合「新會議取消舊摘要任務時不觸發網頁匯出」的規則。）

- [ ] **Step 3: 型別檢查整個專案**

```bash
TESTDIR=$(mktemp -d)
SDK_PATH=$(xcrun --show-sdk-path --sdk macosx)
ARCH=$(uname -m)
swiftc -typecheck \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macos13.0" \
  TranslatorApp.swift ContentView.swift AudioCaptureManager.swift AudioPlaybackManager.swift GeminiLiveConnection.swift FloatingSubtitleWindow.swift GeminiSummaryService.swift MeetingMinutesView.swift MarkdownRenderer.swift MeetingNotesEditor.swift NotesPreviewView.swift
```

Expected: 無型別錯誤輸出，結束碼 0。

- [ ] **Step 4: Commit**

```bash
git add ContentView.swift
git commit -m "feat: export combined meeting record webpage after minutes flow settles"
```

---

### Task 8: 打包腳本更新與端對端手動驗證

**Files:**
- Modify: `build_app.sh:34-41`（`swiftc` 編譯清單加入三個新檔案）

**Interfaces:**
- Consumes: 全部前面任務的檔案

- [ ] **Step 1: 把三個新檔案加入 build_app.sh 的 swiftc 編譯清單**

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
  FloatingSubtitleWindow.swift \
  GeminiSummaryService.swift \
  MeetingMinutesView.swift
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
  MeetingMinutesView.swift \
  MarkdownRenderer.swift \
  MeetingNotesEditor.swift \
  NotesPreviewView.swift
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
git commit -m "build: include MarkdownRenderer, MeetingNotesEditor, and NotesPreviewView in build_app.sh"
```

- [ ] **Step 4: 手動情境驗證一（正常流程：邊開會邊寫筆記、貼圖）**

```bash
open MeetingTranslator.app
```

1. 貼上有效的 Gemini API Key，選擇一個有聲音播放的 App，點「開始即時翻譯」。
2. 在中間的「會議筆記」欄位輸入一些 Markdown（例如 `# 標題`、`- 項目一`、`**重點**`），確認右側「預覽」欄位大約 0.3 秒後跟著更新顯示渲染結果。
3. 複製一張截圖（例如 `Cmd+Shift+Ctrl+4` 截圖到剪貼簿），在筆記欄位游標處按 `Cmd+V`，確認：筆記文字裡出現一行 `![](meeting-<ts>-assets/img-....png)`；右側預覽面板隨後顯示出該圖片；桌面立即出現 `meeting-<ts>-assets/` 資料夾且裡面有對應的 PNG 檔（不需要等到停止翻譯）。
4. 讓它翻譯至少幾句話（累積翻譯文字 ≥30 字）。
5. 點「停止翻譯」，等 AI 摘要流程跑完（狀態列會依序顯示整理中→已儲存）。
6. 確認桌面最終出現 `meeting-<ts>.html`，用瀏覽器打開，確認依序看得到：AI 摘要區塊、會議筆記區塊（含剛剛貼的圖片，圖片正常顯示，不是壞圖示）、雙語逐字稿區塊。

Expected: 以上全部符合，App 不 crash。

- [ ] **Step 5: 手動情境驗證二（開始翻譯前就先貼圖）**

1. 重新開啟 App（或確保尚未按過「開始」）。
2. 直接在筆記欄位貼上一張剪貼簿圖片。
3. 確認桌面出現一個新的 `meeting-<ts>-assets/` 資料夾（這個 `ts` 是貼圖當下的時間）。
4. 接著點「開始即時翻譯」，說幾句話後停止。
5. 確認最終產生的 `meeting-<ts>.md`／`meeting-<ts>-minutes.md`／`meeting-<ts>.html` 用的都是同一組 timestamp，跟貼圖時建立的 assets 資料夾一致（沒有另外產生第二組時間戳或第二個 assets 資料夾）。

Expected: 時間戳從頭到尾一致，圖片在最終網頁裡正常顯示。

- [ ] **Step 6: 手動情境驗證三（無筆記、逐字稿過短，仍應產生網頁）**

1. 開始翻譯後在 5 秒內立刻停止（不寫筆記、逐字稿太短不足以觸發 AI 摘要）。

Expected: 若逐字稿完全為空，跟先前功能一樣不會產生任何檔案；若逐字稿非空但少於 30 字，仍然會產生 `meeting-<ts>.html`，但裡面只有「雙語逐字稿」區塊（沒有 AI 摘要、沒有筆記區塊），不會報錯或 crash。

- [ ] **Step 7: 手動情境驗證四（新會議不清空筆記文字）**

1. 完成一場會議並停止後，筆記欄位裡應該還留著剛剛寫的文字。
2. 點「開始即時翻譯」開始下一場會議。

Expected: 筆記欄位文字**不會**被清空；若接著在這場新會議貼新的圖片，會存進一個**新的** `meeting-<ts2>-assets/` 資料夾（`ts2` 跟第一場會議的 `ts` 不同）。
