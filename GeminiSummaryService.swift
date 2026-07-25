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
}
