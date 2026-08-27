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
