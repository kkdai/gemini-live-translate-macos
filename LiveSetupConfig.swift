import Foundation

/// Live API 的三種使用模式，由模型名稱推導。
enum LiveMode {
    /// gemini-*-live-translate-*：輸出翻譯語音，同時取得原文與中譯字幕。
    case translate
    /// gemini-*-transcribe-live：純逐字稿，只輸出文字。
    case transcribe
    /// 其他 Live 模型：靠 systemInstruction 做口譯。
    case general

    static func from(modelName: String) -> LiveMode {
        if modelName.contains("transcribe") { return .transcribe }
        if modelName.contains("live-translate") { return .translate }
        return .general
    }
}

/// 從 serverContent 解析出來的事件。
enum LiveServerEvent: Equatable {
    /// 已定稿的原文逐字稿
    case inputTranscription(String)
    /// 說話中的暫定逐字稿，會被後續內容覆蓋
    case interimInputTranscription(String)
    /// 翻譯後的中文字幕
    case outputTranscription(String)
    /// 翻譯後的語音 PCM 資料
    case audio(Data)
    /// 伺服器即將關閉連線
    case goAway(String?)
}

enum LiveSetupConfig {
    static let targetLanguageCode = "zh-TW"

    static func make(modelName: String) -> [String: Any] {
        let model = "models/\(modelName)"

        switch LiveMode.from(modelName: modelName) {
        case .transcribe:
            return [
                "setup": [
                    "model": model,
                    "generationConfig": [
                        "responseModalities": ["TEXT"]
                    ],
                    "inputAudioTranscription": [
                        // 留空代表自動偵測語言
                        "languageCodes": [String](),
                        // SMART 會去掉 uh/um 這類填充詞並補上格式，比 VERBATIM 更適合會議記錄
                        "mode": "SMART"
                    ],
                    "realtimeInputConfig": [
                        "automaticActivityDetection": [
                            "disabled": false
                        ]
                    ]
                ]
            ]

        case .translate:
            return [
                "setup": [
                    "model": model,
                    "inputAudioTranscription": [String: Any](),
                    "outputAudioTranscription": [String: Any](),
                    "generationConfig": [
                        "responseModalities": ["AUDIO"],
                        "translationConfig": [
                            "targetLanguageCode": targetLanguageCode,
                            "echoTargetLanguage": true
                        ]
                    ]
                ]
            ]

        case .general:
            return [
                "setup": [
                    "model": model,
                    "generationConfig": [
                        "responseModalities": ["AUDIO"]
                    ],
                    "systemInstruction": [
                        "parts": [
                            [
                                "text": "你是一個專業的即時口譯機器人。請聽取輸入的音訊(可能是英文、日文等各國語言),並將其即時、通順地翻譯成台灣繁體中文語音輸出。"
                            ]
                        ]
                    ]
                ]
            ]
        }
    }
}

enum LiveResponseParser {
    static func parse(_ jsonString: String, mode: LiveMode) -> [LiveServerEvent] {
        guard
            let jsonData = jsonString.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: jsonData, options: []) as? [String: Any]
        else {
            return []
        }

        if let goAway = json["goAway"] as? [String: Any] {
            return [.goAway(goAway["timeLeft"] as? String)]
        }

        guard let serverContent = json["serverContent"] as? [String: Any] else { return [] }

        var events: [LiveServerEvent] = []

        if let text = nonEmptyText(serverContent["interimInputTranscription"]) {
            events.append(.interimInputTranscription(text))
        }

        if let text = nonEmptyText(serverContent["inputTranscription"]) {
            events.append(.inputTranscription(text))
        }

        if let text = nonEmptyText(serverContent["outputTranscription"]) {
            events.append(.outputTranscription(text))
        }

        if let modelTurn = serverContent["modelTurn"] as? [String: Any],
           let parts = modelTurn["parts"] as? [[String: Any]] {
            for part in parts {
                if let inlineData = part["inlineData"] as? [String: Any],
                   let mimeType = inlineData["mimeType"] as? String, mimeType.hasPrefix("audio/pcm"),
                   let base64Audio = inlineData["data"] as? String,
                   let audioData = Data(base64Encoded: base64Audio) {
                    events.append(.audio(audioData))
                }

                // 純逐字稿模式的內容已經由 inputTranscription 提供，
                // 再收 modelTurn 的文字會讓同一句話重覆出現。
                if mode != .transcribe,
                   let text = part["text"] as? String, !text.isEmpty {
                    events.append(.outputTranscription(text))
                }
            }
        }

        return events
    }

    private static func nonEmptyText(_ node: Any?) -> String? {
        guard let dict = node as? [String: Any],
              let text = dict["text"] as? String,
              !text.isEmpty else { return nil }
        return text
    }
}
