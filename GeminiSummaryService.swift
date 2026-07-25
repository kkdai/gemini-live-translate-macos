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
}
