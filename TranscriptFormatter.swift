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

    // MARK: - 語者分離逐字稿

    /// 語者代號在不同段落之間並不互通（第 2 段的 spk_1 不一定是第 1 段的 spk_1），
    /// 所以只要切過段就把段號併進代號，讓摘要與匯出用同一套代號詞彙。
    static func qualifiedLabel(chunkIndex: Int, chunkCount: Int, speaker: String) -> String {
        guard chunkCount > 1 else { return speaker }
        return "第\(chunkIndex + 1)段-\(speaker)"
    }

    /// 這批結果是否真的帶有語者資訊。抓不到字詞標註時會退回整段文字，
    /// 那種情況下逐字稿還在、但語者分離等於沒生效，必須講出來而不是照常回報成功。
    static func hasSpeakerLabels(chunks: [[DiarizedSegment]]) -> Bool {
        return chunks.contains { chunk in chunk.contains { !$0.speaker.isEmpty } }
    }

    /// 出現過的所有語者代號，依出現順序排列
    static func speakerLabels(chunks: [[DiarizedSegment]]) -> [String] {
        var labels: [String] = []
        for (index, chunk) in chunks.enumerated() {
            for segment in chunk where !segment.speaker.isEmpty {
                let label = qualifiedLabel(chunkIndex: index, chunkCount: chunks.count, speaker: segment.speaker)
                if !labels.contains(label) { labels.append(label) }
            }
        }
        return labels
    }

    /// 送去推斷姓名與產生摘要的文字：用代號而非顯示名稱，模型才有東西可以對應回來
    static func diarizedSummaryInput(chunks: [[DiarizedSegment]]) -> String {
        var lines: [String] = []
        for (index, chunk) in chunks.enumerated() {
            for segment in chunk {
                if segment.speaker.isEmpty {
                    lines.append(segment.text)
                } else {
                    let label = qualifiedLabel(chunkIndex: index, chunkCount: chunks.count, speaker: segment.speaker)
                    lines.append("\(label): \(segment.text)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 匯出用的語者逐字稿。names 是代號到推斷姓名的對應，沒有推斷出來的維持代號。
    static func diarizedMarkdown(chunks: [[DiarizedSegment]], names: [String: String]) -> String {
        var output: [String] = []

        for (index, chunk) in chunks.enumerated() {
            let order = speakerOrder(in: chunk)

            if index > 0 {
                output.append("---")
                output.append("")
                output.append("> 第 \(index + 1) 段（語者代號與前一段不互通）")
                output.append("")
            }

            for segment in chunk {
                if segment.speaker.isEmpty {
                    output.append(segment.text)
                } else {
                    let label = qualifiedLabel(chunkIndex: index, chunkCount: chunks.count, speaker: segment.speaker)
                    let rank = order[segment.speaker] ?? 1
                    output.append("**\(speakerDisplay(label: label, speaker: segment.speaker, rank: rank, names: names))**：\(segment.text)")
                }
                output.append("")
            }
        }

        return output.joined(separator: "\n")
    }

    /// 推斷出姓名時把代號留在括號裡，讓人一眼看得出這是推斷來的、對不上時也能自己核對
    static func speakerDisplay(label: String, speaker: String, rank: Int, names: [String: String]) -> String {
        if let name = names[label], !name.isEmpty {
            return "\(name)（\(speaker)）"
        }
        return "語者 \(rank)"
    }

    /// 代號的實際格式由 API 決定（實測回傳 spk:0、spk:1，官方文件寫的則是 spk_1），
    /// 所以不去解析代號裡的數字，改用它在這一段裡第一次出現的順序來編號。
    static func speakerOrder(in chunk: [DiarizedSegment]) -> [String: Int] {
        var order: [String: Int] = [:]
        for segment in chunk where !segment.speaker.isEmpty {
            if order[segment.speaker] == nil {
                order[segment.speaker] = order.count + 1
            }
        }
        return order
    }

    /// 送去產生 AI 會議記錄的內容：有中譯就用中譯，純逐字稿模式退回原文。
    static func summaryInput(_ lines: [SubtitleLine]) -> String {
        return lines
            .map { $0.translatedText.isEmpty ? $0.originalText : $0.translatedText }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
