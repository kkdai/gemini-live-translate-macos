import Foundation

/// 批次轉錄結果的一段：同一位語者的連續發言。
struct DiarizedSegment: Equatable {
    var speaker: String
    var text: String
}

enum GeminiTranscribeError: LocalizedError {
    case invalidURL
    case requestFailed(String)
    case httpError(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "無法建立轉錄 API 請求網址"
        case .requestFailed(let msg): return "轉錄請求失敗：\(msg)"
        case .httpError(let code, let msg): return "轉錄 API 回應錯誤（\(code)）：\(msg)"
        case .emptyResponse: return "轉錄 API 未回傳內容"
        }
    }
}

/// Gemini 3.5 Transcribe（非串流）的客戶端。
/// 走的是 Interactions API，與 GeminiSummaryService 使用的 generateContent 是不同端點。
enum GeminiTranscribeService {
    static let model = "gemini-3.5-transcribe"
    static let endpoint = "https://generativelanguage.googleapis.com/v1beta/interactions"

    /// 把字詞層級的標註依語者連續分組。
    /// 語者分離只能配 verbatim 模式，所以這裡拿到的是逐字結果，包含贅詞。
    static func parseDiarized(from responseBody: Data) -> [DiarizedSegment] {
        guard let json = try? JSONSerialization.jsonObject(with: responseBody) as? [String: Any] else {
            return []
        }

        var words: [(text: String, speaker: String)] = []
        var plainTexts: [String] = []

        if let steps = json["steps"] as? [[String: Any]] {
            for step in steps {
                guard let contents = step["content"] as? [[String: Any]] else { continue }
                for content in contents {
                    if let text = content["text"] as? String, !text.isEmpty {
                        plainTexts.append(text)
                    }
                    guard let annotations = content["annotations"] as? [[String: Any]] else { continue }
                    for annotation in annotations {
                        guard (annotation["type"] as? String) == "word_info",
                              let text = annotation["text"] as? String, !text.isEmpty else { continue }
                        words.append((text, annotation["speaker"] as? String ?? ""))
                    }
                }
            }
        }

        // 沒有字詞層級標註時（例如模型沒回 annotations），至少要把整段文字保住
        if words.isEmpty {
            if let text = json["output_text"] as? String, !text.isEmpty {
                return [DiarizedSegment(speaker: "", text: text)]
            }
            if !plainTexts.isEmpty {
                return [DiarizedSegment(speaker: "", text: plainTexts.joined(separator: "\n"))]
            }
            return []
        }

        var segments: [DiarizedSegment] = []
        var currentSpeaker = words[0].speaker
        var buffer: [String] = []

        for word in words {
            if word.speaker != currentSpeaker {
                segments.append(DiarizedSegment(speaker: currentSpeaker, text: joinWords(buffer)))
                currentSpeaker = word.speaker
                buffer = []
            }
            buffer.append(word.text)
        }
        segments.append(DiarizedSegment(speaker: currentSpeaker, text: joinWords(buffer)))

        return segments
    }

    /// 把字詞接成句子。中日韓文字之間不加空格，標點也不會被空格推開。
    static func joinWords(_ words: [String]) -> String {
        var result = ""
        for word in words {
            guard let first = word.first else { continue }
            if let last = result.last, needsSpace(after: last, before: first) {
                result.append(" ")
            }
            result += word
        }
        return result
    }

    private static func needsSpace(after previous: Character, before next: Character) -> Bool {
        if isCJK(previous) || isCJK(next) { return false }
        if next.isPunctuation { return false }
        return true
    }

    private static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x303F,   // CJK 標點
             0x3040...0x30FF,   // 日文假名
             0x3400...0x4DBF,   // CJK 擴充 A
             0x4E00...0x9FFF,   // CJK 統一表意文字
             0xAC00...0xD7AF,   // 韓文
             0xF900...0xFAFF,   // CJK 相容表意文字
             0xFF00...0xFFEF:   // 全形字元
            return true
        default:
            return false
        }
    }

    static func makeRequestBody(fileURI: String, mimeType: String) -> [String: Any] {
        return [
            "model": model,
            "input": [
                [
                    "type": "audio",
                    "uri": fileURI,
                    "mime_type": mimeType
                ]
            ],
            "generation_config": [
                "transcription_config": [
                    // 留空自動偵測語言
                    "language_codes": [String](),
                    "mode": [
                        // 語者分離只能搭配 verbatim，不能用 smart
                        "type": "verbatim",
                        "diarization_mode": "speaker",
                        // 語者代號是掛在 word_info 標註上的，不要求字詞層級標註就整份都不會回傳。
                        // 文件的簡短範例沒有這個欄位，實測少了它就拿不到任何語者資訊。
                        "timestamp_granularities": ["word"]
                    ]
                ]
            ]
        ]
    }

    static func transcribe(apiKey: String, fileURI: String, mimeType: String) async throws -> [DiarizedSegment] {
        guard let url = URL(string: endpoint) else {
            throw GeminiTranscribeError.invalidURL
        }

        let body = makeRequestBody(fileURI: fileURI, mimeType: mimeType)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        // 一段 30 分鐘的音訊轉錄可能要跑好幾分鐘
        request.timeoutInterval = 900

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GeminiTranscribeError.requestFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let message = String(data: data, encoding: .utf8) ?? ""
            throw GeminiTranscribeError.httpError(http.statusCode, message)
        }

        let segments = parseDiarized(from: data)
        guard !segments.isEmpty else { throw GeminiTranscribeError.emptyResponse }
        return segments
    }
}
