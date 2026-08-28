import Foundation

// 極簡斷言 runner：專案沒有 XCTest／SwiftPM 環境，
// 直接用 swiftc 把純函式與這支測試編成執行檔，非 0 離開碼代表失敗。

var passedCount = 0
var failures: [String] = []

func check(_ condition: Bool, _ name: String) {
    if condition {
        passedCount += 1
    } else {
        failures.append(name)
    }
}

func checkEqual<T: Equatable>(_ actual: T?, _ expected: T, _ name: String) {
    if actual == expected {
        passedCount += 1
    } else {
        failures.append("\(name)（實際：\(String(describing: actual))，預期：\(expected)）")
    }
}

/// 以 "a.b.c" 路徑取出巢狀字典的值
func dig(_ dict: [String: Any], _ path: String) -> Any? {
    var current: Any? = dict
    for key in path.split(separator: ".") {
        guard let node = current as? [String: Any] else { return nil }
        current = node[String(key)]
    }
    return current
}

// MARK: - LiveMode

check(LiveMode.from(modelName: "gemini-3.5-transcribe-live") == .transcribe,
      "transcribe 模型名稱推導出 .transcribe")
check(LiveMode.from(modelName: "gemini-3.5-live-translate-preview") == .translate,
      "live-translate 模型名稱推導出 .translate")
check(LiveMode.from(modelName: "gemini-2.0-flash-exp") == .general,
      "其他模型名稱推導出 .general")

// MARK: - Setup config：transcribe 模式

let transcribeSetup = LiveSetupConfig.make(modelName: "gemini-3.5-transcribe-live")

checkEqual(dig(transcribeSetup, "setup.model") as? String, "models/gemini-3.5-transcribe-live",
           "transcribe setup 帶上 models/ 前綴的模型名稱")
checkEqual(dig(transcribeSetup, "setup.generationConfig.responseModalities") as? [String], ["TEXT"],
           "transcribe setup 的 responseModalities 為 TEXT")
checkEqual(dig(transcribeSetup, "setup.inputAudioTranscription.mode") as? String, "SMART",
           "transcribe setup 使用 SMART 轉錄模式")
checkEqual(dig(transcribeSetup, "setup.inputAudioTranscription.languageCodes") as? [String], [],
           "transcribe setup 的 languageCodes 留空以自動偵測語言")
checkEqual(dig(transcribeSetup, "setup.realtimeInputConfig.automaticActivityDetection.disabled") as? Bool, false,
           "transcribe setup 啟用自動語音活動偵測")
check(dig(transcribeSetup, "setup.outputAudioTranscription") == nil,
      "transcribe setup 不要求輸出語音轉錄")

// MARK: - Setup config：translate 模式（維持現有行為）

let translateSetup = LiveSetupConfig.make(modelName: "gemini-3.5-live-translate-preview")

checkEqual(dig(translateSetup, "setup.generationConfig.responseModalities") as? [String], ["AUDIO"],
           "translate setup 的 responseModalities 為 AUDIO")
checkEqual(dig(translateSetup, "setup.generationConfig.translationConfig.targetLanguageCode") as? String, "zh-TW",
           "translate setup 指定繁中為翻譯目標語言")
check(dig(translateSetup, "setup.inputAudioTranscription") != nil,
      "translate setup 要求輸入語音轉錄")
check(dig(translateSetup, "setup.outputAudioTranscription") != nil,
      "translate setup 要求輸出語音轉錄")

// MARK: - Setup config：general 模式（維持現有行為）

let generalSetup = LiveSetupConfig.make(modelName: "gemini-2.0-flash-exp")

checkEqual(dig(generalSetup, "setup.generationConfig.responseModalities") as? [String], ["AUDIO"],
           "general setup 的 responseModalities 為 AUDIO")
check(dig(generalSetup, "setup.systemInstruction") != nil,
      "general setup 帶上口譯 systemInstruction")

// MARK: - 回應解析

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"interimInputTranscription":{"text":"hello wor"}}}"#, mode: .transcribe),
    [.interimInputTranscription("hello wor")],
    "解析出 interim 暫定逐字稿")

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"inputTranscription":{"text":"Hello world."}}}"#, mode: .transcribe),
    [.inputTranscription("Hello world.")],
    "解析出 final 逐字稿")

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"inputTranscription":{"text":""}}}"#, mode: .transcribe),
    [],
    "空字串的逐字稿不產生事件")

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"outputTranscription":{"text":"你好"}}}"#, mode: .translate),
    [.outputTranscription("你好")],
    "translate 模式解析出中譯字幕")

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"modelTurn":{"parts":[{"text":"你好"}]}}}"#, mode: .translate),
    [.outputTranscription("你好")],
    "translate 模式把 modelTurn 文字視為中譯字幕")

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"modelTurn":{"parts":[{"text":"Hello world."}]}}}"#, mode: .transcribe),
    [],
    "transcribe 模式忽略 modelTurn 文字，避免與 inputTranscription 重覆")

checkEqual(
    LiveResponseParser.parse(
        #"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"AAAB"}}]}}}"#,
        mode: .translate),
    [.audio(Data(base64Encoded: "AAAB")!)],
    "解析出翻譯語音的 PCM 資料")

checkEqual(
    LiveResponseParser.parse(#"{"goAway":{"timeLeft":"5s"}}"#, mode: .transcribe),
    [.goAway("5s")],
    "解析出 GoAway 信號")

checkEqual(
    LiveResponseParser.parse("這不是 JSON", mode: .transcribe),
    [],
    "無法解析的訊息不產生事件")

// MARK: - 逐字稿格式

let bilingualLines = [
    SubtitleLine(originalText: "Hello world.", translatedText: "你好，世界。"),
    SubtitleLine(originalText: "How are you?", translatedText: "你好嗎？")
]
let transcriptOnlyLines = [
    SubtitleLine(originalText: "Hello world.", translatedText: ""),
    SubtitleLine(originalText: "How are you?", translatedText: "")
]

checkEqual(
    TranscriptFormatter.body(bilingualLines),
    "> Hello world.\n你好，世界。\n\n> How are you?\n你好嗎？\n",
    "雙語逐字稿以 > 標示原文、下一行放中譯")

checkEqual(
    TranscriptFormatter.body(transcriptOnlyLines),
    "Hello world.\n\nHow are you?\n",
    "純逐字稿不加 > 引言符號")

check(TranscriptFormatter.markdownDocument(lines: transcriptOnlyLines, displayDate: "2026-08-27 10:00")
        .hasPrefix("# 會議逐字稿\n日期：2026-08-27 10:00"),
      "純逐字稿的 Markdown 標題為「會議逐字稿」")

check(TranscriptFormatter.markdownDocument(lines: bilingualLines, displayDate: "2026-08-27 10:00")
        .hasPrefix("# 會議翻譯記錄\n日期：2026-08-27 10:00"),
      "雙語逐字稿的 Markdown 標題維持「會議翻譯記錄」")

checkEqual(TranscriptFormatter.sectionHeading(bilingualLines), "雙語逐字稿",
           "有中譯時網頁區塊標題為雙語逐字稿")
checkEqual(TranscriptFormatter.sectionHeading(transcriptOnlyLines), "逐字稿",
           "無中譯時網頁區塊標題為逐字稿")

checkEqual(TranscriptFormatter.summaryInput(bilingualLines), "你好，世界。\n你好嗎？",
           "摘要輸入優先使用中譯")
checkEqual(TranscriptFormatter.summaryInput(transcriptOnlyLines), "Hello world.\nHow are you?",
           "沒有中譯時摘要輸入退回原文")

// MARK: - 浮動字幕顯示內容

do {
    let line = TranscriptFormatter.liveDisplayLine(
        history: transcriptOnlyLines, current: SubtitleLine(), interim: "How are y")
    checkEqual(line.original, "How are y", "純逐字稿模式優先顯示暫定字")
    checkEqual(line.translated, "", "純逐字稿模式沒有中譯可顯示")
}

do {
    let line = TranscriptFormatter.liveDisplayLine(
        history: transcriptOnlyLines, current: SubtitleLine(), interim: "")
    checkEqual(line.original, "How are you?", "沒有暫定字時顯示最後一句定稿")
}

do {
    let current = SubtitleLine(originalText: "Hello wor", translatedText: "你好")
    let line = TranscriptFormatter.liveDisplayLine(
        history: bilingualLines, current: current, interim: "")
    checkEqual(line.original, "Hello wor", "翻譯模式顯示組裝中的當前句原文")
    checkEqual(line.translated, "你好", "翻譯模式顯示組裝中的當前句中譯")
}

// MARK: - WAV 檔頭

do {
    let produced = WAVRecorder.header(dataByteCount: 64000)
    checkEqual(produced.count, 44, "WAV 檔頭為 44 bytes")

    // 長度不足時補零再讀，讓後續每個欄位都能各自回報失敗而不是整支測試崩掉
    let header = produced + Data(repeating: 0, count: max(0, 44 - produced.count))

    func ascii(_ range: Range<Int>) -> String {
        return String(data: header.subdata(in: range), encoding: .ascii) ?? ""
    }
    func uint32(_ offset: Int) -> UInt32 {
        return header.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    }
    func uint16(_ offset: Int) -> UInt16 {
        return header.subdata(in: offset..<(offset + 2)).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }
    }

    checkEqual(ascii(0..<4), "RIFF", "WAV 檔頭以 RIFF 開頭")
    checkEqual(ascii(8..<12), "WAVE", "WAV 檔頭標示 WAVE 格式")
    checkEqual(ascii(12..<16), "fmt ", "WAV 檔頭含 fmt 區塊")
    checkEqual(ascii(36..<40), "data", "WAV 檔頭含 data 區塊")

    checkEqual(uint32(4), UInt32(36 + 64000), "RIFF 長度為 36 加上資料長度")
    checkEqual(uint16(20), UInt16(1), "音訊格式為未壓縮 PCM")
    checkEqual(uint16(22), UInt16(1), "單聲道")
    checkEqual(uint32(24), UInt32(16000), "取樣率為 16000")
    checkEqual(uint32(28), UInt32(32000), "位元組率為 32000")
    checkEqual(uint16(32), UInt16(2), "區塊對齊為 2 bytes")
    checkEqual(uint16(34), UInt16(16), "每個取樣 16 bits")
    checkEqual(uint32(40), UInt32(64000), "data 區塊長度等於資料長度")
}

// MARK: - 音訊切段

func seconds(_ value: Double) -> Int {
    return Int(value * 32000)
}

do {
    let ranges = AudioChunker.chunkRanges(totalBytes: seconds(29 * 60))
    checkEqual(ranges.count, 1, "29 分鐘只切成一段")
    checkEqual(ranges.first?.lowerBound, 0, "單段從頭開始")
    checkEqual(ranges.first?.upperBound, seconds(29 * 60), "單段涵蓋整個檔案")
}

checkEqual(AudioChunker.chunkRanges(totalBytes: seconds(30 * 60)).count, 1,
           "剛好 30 分鐘仍是一段")
checkEqual(AudioChunker.chunkRanges(totalBytes: seconds(60 * 60)).count, 2,
           "60 分鐘切成兩段")
checkEqual(AudioChunker.chunkRanges(totalBytes: seconds(90.5 * 60)).count, 4,
           "90.5 分鐘切成四段")
checkEqual(AudioChunker.chunkRanges(totalBytes: seconds(5)).count, 0,
           "不足 10 秒不送轉錄")

do {
    // 平均切分，避免出現只有幾秒的零頭段落，也不讓任何一段超過 30 分鐘上限
    let total = seconds(30 * 60 + 1)
    let ranges = AudioChunker.chunkRanges(totalBytes: total)
    checkEqual(ranges.count, 2, "超過 30 分鐘一秒就切成兩段")
    check(ranges.allSatisfy { $0.count <= seconds(30 * 60) }, "每一段都不超過 30 分鐘上限")
    check(ranges.allSatisfy { $0.count >= seconds(10) }, "不會產生短於 10 秒的零頭段落")
    checkEqual(ranges.first?.lowerBound, 0, "第一段從頭開始")
    checkEqual(ranges.last?.upperBound, total, "最後一段結束於檔案結尾")
    checkEqual(ranges.first?.upperBound, ranges.last?.lowerBound, "段落之間不重疊也不留空隙")
    check(ranges.allSatisfy { $0.lowerBound % 2 == 0 && $0.upperBound % 2 == 0 },
          "段落邊界對齊 16-bit 取樣")
}

// MARK: - 語者分離回應解析

func diarizedResponse(_ words: [(String, String)]) -> String {
    let annotations = words.map { word in
        "{\"type\":\"word_info\",\"text\":\"\(word.0)\",\"speaker\":\"\(word.1)\"}"
    }.joined(separator: ",")
    return "{\"steps\":[{\"type\":\"model_output\",\"content\":[{\"type\":\"text\",\"text\":\"忽略\",\"annotations\":[\(annotations)]}]}]}"
}

do {
    let segments = GeminiTranscribeService.parseDiarized(
        from: Data(diarizedResponse([("Hello", "spk_1"), ("world", "spk_1")]).utf8))
    checkEqual(segments.count, 1, "同一語者的連續字詞合併成一段")
    checkEqual(segments.first?.speaker, "spk_1", "段落帶上語者代號")
    checkEqual(segments.first?.text, "Hello world", "英文字詞以空格相連")
}

do {
    let segments = GeminiTranscribeService.parseDiarized(
        from: Data(diarizedResponse([
            ("Hello", "spk_1"), ("Hi", "spk_2"), ("there", "spk_2")]).utf8))
    checkEqual(segments.count, 2, "語者換人就切成新的段落")
    checkEqual(segments.last?.speaker, "spk_2", "第二段是另一位語者")
    checkEqual(segments.last?.text, "Hi there", "第二段合併該語者的字詞")
}

do {
    let segments = GeminiTranscribeService.parseDiarized(
        from: Data(diarizedResponse([("你好", "spk_1"), ("世界", "spk_1")]).utf8))
    checkEqual(segments.first?.text, "你好世界", "中文字詞之間不加空格")
}

do {
    let segments = GeminiTranscribeService.parseDiarized(
        from: Data(diarizedResponse([("Hello", "spk_1"), (",", "spk_1"), ("world", "spk_1")]).utf8))
    checkEqual(segments.first?.text, "Hello, world", "標點不會被前置空格推開")
}

do {
    // 沒有字詞層級標註時，至少要保住整段文字
    let json = "{\"output_text\":\"Hello world.\",\"steps\":[]}"
    let segments = GeminiTranscribeService.parseDiarized(from: Data(json.utf8))
    checkEqual(segments.count, 1, "沒有語者標註時退回整段文字")
    checkEqual(segments.first?.speaker, "", "退回的段落沒有語者代號")
    checkEqual(segments.first?.text, "Hello world.", "退回的段落保留完整文字")
}

checkEqual(GeminiTranscribeService.parseDiarized(from: Data("這不是 JSON".utf8)).count, 0,
           "無法解析的回應不產生段落")

// MARK: - 語者逐字稿格式

let chunkOne = [
    DiarizedSegment(speaker: "spk_1", text: "Hello world."),
    DiarizedSegment(speaker: "spk_2", text: "Hi there.")
]
let chunkTwo = [
    DiarizedSegment(speaker: "spk_1", text: "Let's wrap up.")
]

checkEqual(
    TranscriptFormatter.diarizedMarkdown(chunks: [chunkOne], names: [:]),
    "**語者 1**：Hello world.\n\n**語者 2**：Hi there.\n",
    "沒有推斷出姓名時以語者代號呈現")

checkEqual(
    TranscriptFormatter.diarizedMarkdown(chunks: [chunkOne], names: ["spk_1": "Evan"]),
    "**Evan（spk_1）**：Hello world.\n\n**語者 2**：Hi there.\n",
    "推斷出姓名時保留代號在括號中")

do {
    let markdown = TranscriptFormatter.diarizedMarkdown(chunks: [chunkOne, chunkTwo], names: [:])
    check(markdown.contains("第 2 段"), "多段逐字稿標示段落分界")
    check(markdown.contains("語者代號與前一段不互通"), "多段逐字稿說明代號不跨段互通")
}

checkEqual(
    TranscriptFormatter.diarizedMarkdown(
        chunks: [[DiarizedSegment(speaker: "", text: "Hello world.")]], names: [:]),
    "Hello world.\n",
    "沒有語者資訊時只輸出純文字")

// 送去做摘要的文字用代號而非顯示名稱，模型才有東西可以對應
checkEqual(
    TranscriptFormatter.diarizedSummaryInput(chunks: [chunkOne]),
    "spk_1: Hello world.\nspk_2: Hi there.",
    "單段摘要輸入直接使用語者代號")

checkEqual(
    TranscriptFormatter.diarizedSummaryInput(chunks: [chunkOne, chunkTwo]),
    "第1段-spk_1: Hello world.\n第1段-spk_2: Hi there.\n第2段-spk_1: Let's wrap up.",
    "多段摘要輸入的代號帶上段號，避免跨段誤認為同一人")

checkEqual(
    TranscriptFormatter.speakerLabels(chunks: [chunkOne, chunkTwo]),
    ["第1段-spk_1", "第1段-spk_2", "第2段-spk_1"],
    "取出所有語者代號供摘要推斷姓名")

// MARK: - 與會者區塊

do {
    let minutes = MeetingMinutes(
        summary: "摘要", keyPoints: [], actionItems: [],
        speakers: [
            SpeakerGuess(label: "spk_1", name: "Evan", evidence: "第 3 段被稱呼「Evan 你那邊」"),
            SpeakerGuess(label: "spk_2", name: nil, evidence: nil)
        ])
    let markdown = GeminiSummaryService.renderMarkdown(minutes)
    check(markdown.contains("## 與會者"), "有語者推斷結果時輸出與會者區塊")
    check(markdown.contains("- **Evan**（spk_1）— 依據：第 3 段被稱呼「Evan 你那邊」"),
          "推斷成功的語者列出姓名與依據")
    check(markdown.contains("- spk_2 — 逐字稿與筆記中沒有足夠線索指出姓名"),
          "推斷不出來的語者明講沒有線索，不臆測")
}

do {
    let minutes = MeetingMinutes(summary: "摘要", keyPoints: [], actionItems: [], speakers: nil)
    check(!GeminiSummaryService.renderMarkdown(minutes).contains("## 與會者"),
          "沒有語者推斷時不輸出與會者區塊")
}

// MARK: - 摘要請求的組裝

do {
    let schema = GeminiSummaryService.makeResponseSchema(includeSpeakers: false)
    let properties = dig(schema, "properties") as? [String: Any]
    check(properties?["speakers"] == nil, "沒有語者資訊時 schema 不含 speakers 欄位")
}

do {
    let schema = GeminiSummaryService.makeResponseSchema(includeSpeakers: true)
    let properties = dig(schema, "properties") as? [String: Any]
    check(properties?["speakers"] != nil, "有語者資訊時 schema 要求回傳 speakers")
    checkEqual(dig(schema, "properties.speakers.items.properties.name.nullable") as? Bool, true,
               "推斷不出姓名時允許回傳 null")
}

do {
    let prompt = GeminiSummaryService.makePrompt(
        transcript: "spk_1: Hello", speakerLabels: [], notes: "")
    check(prompt.contains("spk_1: Hello"), "prompt 帶上逐字稿內容")
    check(!prompt.contains("與會者"), "沒有語者代號時不要求推斷姓名")
}

do {
    let prompt = GeminiSummaryService.makePrompt(
        transcript: "spk_1: 我是 Evan", speakerLabels: ["spk_1", "spk_2"], notes: "參與者：Evan、Sarah")
    check(prompt.contains("spk_1") && prompt.contains("spk_2"), "prompt 列出所有待推斷的語者代號")
    check(prompt.contains("參與者：Evan、Sarah"), "prompt 帶上會議筆記當作推斷線索")
    check(prompt.contains("不要") && prompt.contains("臆測"), "prompt 明確禁止臆測姓名")
    check(prompt.contains("筆記"), "prompt 區分筆記與逐字稿兩種來源")
}

do {
    let prompt = GeminiSummaryService.makePrompt(
        transcript: "spk_1: 我是 Evan", speakerLabels: ["spk_1"], notes: "   ")
    check(!prompt.contains("會議筆記："), "筆記是空白時不要塞空區塊進 prompt")
}

// MARK: - 批次轉錄請求（實測發現的兩個問題）

do {
    let body = GeminiTranscribeService.makeRequestBody(fileURI: "files/abc", mimeType: "audio/wav")

    checkEqual(dig(body, "model") as? String, "gemini-3.5-transcribe", "指定批次轉錄模型")
    checkEqual(dig(body, "generation_config.transcription_config.mode.type") as? String, "verbatim",
               "語者分離只能搭配 verbatim")
    checkEqual(dig(body, "generation_config.transcription_config.mode.diarization_mode") as? String, "speaker",
               "開啟語者分離")
    // 實測：少了這個欄位，回應就完全不會帶 word_info 標註，語者代號也就無從取得
    checkEqual(dig(body, "generation_config.transcription_config.mode.timestamp_granularities") as? [String], ["word"],
               "要求字詞層級標註，語者代號才會回傳")
}

do {
    // 實測回傳的代號是 spk:0、spk:1（冒號、從 0 開始），與文件寫的 spk_1 不同
    let realResponse = """
    {"steps":[{"type":"model_output","content":[{"type":"text","text":"忽略",
    "annotations":[
      {"type":"word_info","text":"Hi","speaker":"spk:0"},
      {"type":"word_info","text":"there","speaker":"spk:0"},
      {"type":"word_info","text":"Hello","speaker":"spk:1"}
    ]}]}]}
    """
    let segments = GeminiTranscribeService.parseDiarized(from: Data(realResponse.utf8))
    checkEqual(segments.count, 2, "spk:0 與 spk:1 分成兩段")
    checkEqual(segments.first?.speaker, "spk:0", "保留 API 實際回傳的代號格式")

    checkEqual(
        TranscriptFormatter.diarizedMarkdown(chunks: [segments], names: [:]),
        "**語者 1**：Hi there\n\n**語者 2**：Hello\n",
        "spk:0 顯示為語者 1，不是把原始代號直接印出來")

    checkEqual(
        TranscriptFormatter.diarizedMarkdown(chunks: [segments], names: ["spk:0": "Evan"]),
        "**Evan（spk:0）**：Hi there\n\n**語者 2**：Hello\n",
        "推斷出姓名時仍以實際代號當對應鍵")
}

// MARK: - 降級要講出來

check(TranscriptFormatter.hasSpeakerLabels(chunks: [chunkOne]),
      "有語者代號時回報取得語者資訊")
check(!TranscriptFormatter.hasSpeakerLabels(
        chunks: [[DiarizedSegment(speaker: "", text: "Hello world.")]]),
      "退回整段文字時要能判斷出沒有語者資訊，才不會謊稱成功")

// MARK: - 結果

if failures.isEmpty {
    print("✅ 全部 \(passedCount) 項測試通過")
    exit(0)
} else {
    print("✅ 通過 \(passedCount) 項")
    print("❌ 失敗 \(failures.count) 項：")
    for failure in failures {
        print("   - \(failure)")
    }
    exit(1)
}
