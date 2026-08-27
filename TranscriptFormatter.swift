import Foundation

/// 一句字幕：原文與（若有）中譯。
struct SubtitleLine: Identifiable, Equatable {
    let id = UUID()
    var originalText: String = ""
    var translatedText: String = ""
}

/// 把字幕列表轉成匯出用的 Markdown。
/// 純逐字稿模式沒有中譯，格式與雙語模式不同，這裡統一決定。
enum TranscriptFormatter {
    /// 這批字幕是否含有中譯（純逐字稿模式為 false）
    static func hasTranslation(_ lines: [SubtitleLine]) -> Bool {
        return lines.contains { !$0.translatedText.isEmpty }
    }

    /// 逐字稿本文，md 與網頁匯出共用
    static func body(_ lines: [SubtitleLine]) -> String {
        // 只有雙語時才需要用 > 區隔原文與中譯；純逐字稿加上引言符號只會變得難讀。
        let quoteOriginal = hasTranslation(lines)

        var output: [String] = []
        for line in lines {
            if !line.originalText.isEmpty {
                output.append(quoteOriginal ? "> \(line.originalText)" : line.originalText)
            }
            if !line.translatedText.isEmpty {
                output.append(line.translatedText)
            }
            output.append("")
        }
        return output.joined(separator: "\n")
    }

    static func markdownDocument(lines: [SubtitleLine], displayDate: String) -> String {
        let title = hasTranslation(lines) ? "# 會議翻譯記錄" : "# 會議逐字稿"
        let header = [title, "日期：\(displayDate)", "", "---", ""].joined(separator: "\n")
        return header + "\n" + body(lines)
    }

    /// 網頁匯出的逐字稿區塊標題
    static func sectionHeading(_ lines: [SubtitleLine]) -> String {
        return hasTranslation(lines) ? "雙語逐字稿" : "逐字稿"
    }

    /// 浮動字幕當下該顯示的一句。純逐字稿模式沒有「組裝中的當前句」，
    /// 內容來自暫定字，沒有暫定字時退回最後一句定稿。
    static func liveDisplayLine(history: [SubtitleLine],
                                current: SubtitleLine,
                                interim: String) -> (original: String, translated: String) {
        if !current.originalText.isEmpty || !current.translatedText.isEmpty {
            return (current.originalText, current.translatedText)
        }
        if !interim.isEmpty {
            return (interim, "")
        }
        guard let last = history.last else { return ("", "") }
        return (last.originalText, last.translatedText)
    }

    /// 送去產生 AI 會議記錄的內容：有中譯就用中譯，純逐字稿模式退回原文。
    static func summaryInput(_ lines: [SubtitleLine]) -> String {
        return lines
            .map { $0.translatedText.isEmpty ? $0.originalText : $0.translatedText }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
