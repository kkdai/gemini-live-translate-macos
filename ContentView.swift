import SwiftUI
import AppKit
@preconcurrency import ScreenCaptureKit

@MainActor
class TranslatorViewModel: ObservableObject, @preconcurrency AudioCaptureDelegate, @preconcurrency GeminiLiveConnectionDelegate {
    @Published var apiKey: String = ""
    @Published var status: String = "未連線"
    
    // 當前正在接收並翻譯的句子
    @Published var currentLine = SubtitleLine()
    // 歷史翻譯字幕列表
    @Published var subtitleHistory: [SubtitleLine] = []
    // 純逐字稿模式下說話中的暫定文字，收到定稿就清空
    @Published var interimText: String = ""
    
    @Published var shareableApps: [SCRunningApplication] = []
    @Published var selectedApp: SCRunningApplication?
    
    // 允許用戶自由輸入任何模型名稱
    @Published var selectedModel = "gemini-3.5-live-translate-preview"
    
    @Published var isRunning = false
    @Published var showBilingual = true         // 是否顯示中英雙語對照字幕
    @Published var enableVoiceTranslation = true // 是否播放即時中文語音同聲傳譯
    @Published var minutes: MeetingMinutes?
    @Published var isGeneratingMinutes: Bool = false
    @Published var showMinutesSheet: Bool = false
    @Published var minutesFileURL: URL?
    @Published var meetingNotes: String = ""
    @Published var assetsDirectoryURL: URL?
    // 會後語者分離逐字稿：預設關閉，因為會額外花費與時間
    @Published var enableDiarization: Bool = false
    @Published var isDiarizing: Bool = false
    private var diarizedChunks: [[DiarizedSegment]] = []
    private var speakerNames: [String: String] = [:]

    // 純逐字稿模式：只轉文字、不翻譯也不播語音
    var isTranscribeMode: Bool { LiveMode.from(modelName: selectedModel) == .transcribe }

    // 浮動字幕當下要顯示的一句
    var floatingLine: (original: String, translated: String) {
        TranscriptFormatter.liveDisplayLine(history: subtitleHistory,
                                            current: currentLine,
                                            interim: interimText)
    }

    private let captureManager = AudioCaptureManager()
    private let playbackManager = AudioPlaybackManager()
    private let wavRecorder = WAVRecorder()
    private var geminiConnection: GeminiLiveConnection?
    private var minutesTask: Task<Void, Never>?
    private var diarizationTask: Task<Void, Never>?
    private var sessionTimestamp: String?

    init() {
        captureManager.delegate = self
        if let savedKey = UserDefaults.standard.string(forKey: "GeminiAPIKey") {
            self.apiKey = savedKey
        }
        if let savedModel = UserDefaults.standard.string(forKey: "GeminiModel") {
            self.selectedModel = savedModel
        }
        self.enableDiarization = UserDefaults.standard.bool(forKey: "EnableDiarization")
    }
    
    func refreshApps() {
        Task {
            let result = await captureManager.fetchShareableApps()
            self.shareableApps = result.apps
            if let errMsg = result.error {
                self.status = errMsg
            }
            if self.selectedApp == nil, let firstApp = result.apps.first(where: {
                let name = $0.applicationName
                return name.contains("Zoom") || name.contains("Chrome") || name.contains("Safari") || name.contains("Meet") || name.contains("Teams")
            }) {
                self.selectedApp = firstApp
            } else if self.selectedApp == nil {
                self.selectedApp = result.apps.first
            }
        }
    }
    
    func start() {
        guard !apiKey.isEmpty else {
            status = "錯誤: 請輸入 Gemini API Key"
            return
        }
        guard let app = selectedApp else {
            status = "錯誤: 請選擇要擷取音訊的應用程式"
            return
        }
        
        UserDefaults.standard.set(apiKey, forKey: "GeminiAPIKey")
        UserDefaults.standard.set(selectedModel, forKey: "GeminiModel")
        UserDefaults.standard.set(enableDiarization, forKey: "EnableDiarization")
        
        status = "連線中..."
        isRunning = true
        currentLine = SubtitleLine()
        subtitleHistory = []
        interimText = ""

        minutesTask?.cancel()
        minutesTask = nil
        diarizationTask?.cancel()
        diarizationTask = nil
        isDiarizing = false
        diarizedChunks = []
        speakerNames = [:]
        isGeneratingMinutes = false
        showMinutesSheet = false
        minutes = nil
        minutesFileURL = nil
        sessionTimestamp = nil
        assetsDirectoryURL = nil
        _ = ensureSessionTimestamp()

        // 1. 初始化連線 (使用用戶輸入的模型)
        geminiConnection = GeminiLiveConnection(apiKey: apiKey, modelName: selectedModel)
        geminiConnection?.delegate = self
        geminiConnection?.connect()
        
        // 2. 只有要做語者分離時才把音訊同步錄成檔案，平常不佔硬碟
        if enableDiarization {
            let recordingURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("meeting-\(ensureSessionTimestamp()).wav")
            wavRecorder.start(url: recordingURL)
        }

        // 3. 開始音訊擷取
        Task {
            await captureManager.startCapture(for: app)
        }
    }
    
    func stop() {
        isRunning = false
        Task { await captureManager.stopCapture() }
        geminiConnection?.disconnect()
        geminiConnection = nil
        playbackManager.stop()
        interimText = ""

        // 階段二：語者分離在背景跑，不影響下面既有的匯出與摘要流程
        let recordingTimestamp = ensureSessionTimestamp()
        let shouldDiarize = enableDiarization
        diarizationTask = Task { [weak self] in
            await self?.finishRecording(timestamp: recordingTimestamp, diarize: shouldDiarize)
        }

        if let timestamp = exportTranscript() {
            minutesTask = Task { await generateMinutes(timestamp: timestamp) }
        } else if subtitleHistory.isEmpty {
            if meetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                status = "已停止"
            } else {
                // 沒有逐字稿內容（例如尚未成功轉出任何一句字幕），但使用者已經寫了筆記／貼了圖，
                // 仍然要產生會議記錄網頁，否則筆記和圖片會完全沒有被匯出。
                let timestamp = ensureSessionTimestamp()
                exportWebPage(timestamp: timestamp)
            }
        }
    }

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

        let content = TranscriptFormatter.markdownDocument(lines: subtitleHistory, displayDate: displayDate)

        do {
            try content.write(to: desktopURL, atomically: true, encoding: .utf8)
            self.status = "已儲存：~/Desktop/\(filename)"
        } catch {
            self.status = "匯出失敗：\(error.localizedDescription)"
            return nil
        }
        return timestamp
    }

    private func generateMinutes(timestamp: String) async {
        let transcript = TranscriptFormatter.summaryInput(subtitleHistory)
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

        if !diarizedChunks.isEmpty {
            let diarizedHTML = MarkdownRenderer.renderHTML(
                TranscriptFormatter.diarizedMarkdown(chunks: diarizedChunks, names: speakerNames))
            sections.append(("語者逐字稿", diarizedHTML))
        }

        if !subtitleHistory.isEmpty {
            let transcriptHTML = MarkdownRenderer.renderHTML(TranscriptFormatter.body(subtitleHistory))
            sections.append((TranscriptFormatter.sectionHeading(subtitleHistory), transcriptHTML))
        }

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

    // MARK: - 階段二：語者分離逐字稿

    /// 收掉錄音檔。沒有要做語者分離就直接刪掉，不留在硬碟上。
    private func finishRecording(timestamp: String, diarize: Bool) async {
        guard let recording = await wavRecorder.finish() else { return }

        guard diarize, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: recording.url)
            return
        }

        await runDiarization(timestamp: timestamp, recording: recording)
    }

    private func runDiarization(timestamp: String, recording: (url: URL, byteCount: Int)) async {
        let ranges = AudioChunker.chunkRanges(totalBytes: recording.byteCount)
        guard !ranges.isEmpty else {
            // 太短的錄音送去轉錄沒有意義
            try? FileManager.default.removeItem(at: recording.url)
            return
        }

        isDiarizing = true
        var chunks: [[DiarizedSegment]] = []

        for (index, range) in ranges.enumerated() {
            guard !Task.isCancelled else {
                isDiarizing = false
                return
            }

            status = ranges.count > 1
                ? "正在轉錄第 \(index + 1)/\(ranges.count) 段音訊..."
                : "正在轉錄音訊..."

            do {
                // 只有一段時直接用原檔，不必再複製一份上百 MB 的音訊
                let chunkURL = ranges.count > 1
                    ? try makeChunkFile(from: recording.url, range: range, index: index, timestamp: timestamp)
                    : recording.url

                let uploaded = try await GeminiFilesUploader.upload(
                    apiKey: apiKey,
                    fileURL: chunkURL,
                    mimeType: "audio/wav",
                    displayName: "meeting-\(timestamp)-\(index + 1)")

                let segments = try await GeminiTranscribeService.transcribe(
                    apiKey: apiKey, fileURI: uploaded.uri, mimeType: "audio/wav")

                // 用完立刻把雲端副本刪掉，不留著等 48 小時自動過期
                await GeminiFilesUploader.delete(apiKey: apiKey, name: uploaded.name)
                if chunkURL != recording.url {
                    try? FileManager.default.removeItem(at: chunkURL)
                }

                chunks.append(segments)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                // 錄音檔刻意保留，讓使用者能自己重試或另行處理
                status = "語者逐字稿失敗：\(message)（錄音檔保留於 \(recording.url.path)）"
                isDiarizing = false
                return
            }
        }

        diarizedChunks = chunks

        // 先寫出代號版，就算接下來的姓名推斷失敗，逐字稿本身也保得住
        writeDiarizedTranscript(timestamp: timestamp)

        await inferSpeakerNamesAndRefreshMinutes(timestamp: timestamp, chunks: chunks)

        exportWebPage(timestamp: timestamp)
        try? FileManager.default.removeItem(at: recording.url)
        isDiarizing = false
    }

    /// 把 PCM 的某一段切成獨立的 WAV 暫存檔
    private func makeChunkFile(from source: URL, range: Range<Int>, index: Int, timestamp: String) throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeting-\(timestamp)-part\(index + 1).wav")

        FileManager.default.createFile(atPath: destination.path,
                                       contents: WAVRecorder.header(dataByteCount: range.count))

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        try output.seekToEnd()
        try input.seek(toOffset: UInt64(44 + range.lowerBound))

        // 分塊搬移，避免把整段音訊一次讀進記憶體
        var remaining = range.count
        while remaining > 0 {
            let size = min(remaining, 4 * 1024 * 1024)
            guard let block = try input.read(upToCount: size), !block.isEmpty else { break }
            try output.write(contentsOf: block)
            remaining -= block.count
        }

        return destination
    }

    /// 拿語者版逐字稿重跑會議記錄，順便讓模型從對話與筆記推斷各代號對應到誰
    private func inferSpeakerNamesAndRefreshMinutes(timestamp: String, chunks: [[DiarizedSegment]]) async {
        let transcript = TranscriptFormatter.diarizedSummaryInput(chunks: chunks)
        let labels = TranscriptFormatter.speakerLabels(chunks: chunks)
        guard transcript.count >= 30, !labels.isEmpty else { return }
        guard TranscriptFormatter.hasSpeakerLabels(chunks: chunks) else { return }

        // 等階段一的摘要落地，否則它可能在我們之後才回來，把語者版的結果蓋掉
        await minutesTask?.value
        guard !Task.isCancelled else { return }

        status = "正在用語者逐字稿重新整理會議記錄..."

        do {
            let result = try await GeminiSummaryService.generateMinutes(
                apiKey: apiKey,
                transcript: transcript,
                speakerLabels: labels,
                notes: meetingNotes)
            guard !Task.isCancelled else { return }

            var names: [String: String] = [:]
            for guess in result.speakers ?? [] {
                if let name = guess.name, !name.isEmpty {
                    names[guess.label] = name
                }
            }

            self.minutes = result
            self.speakerNames = names

            let filename = "meeting-\(timestamp)-minutes.md"
            let desktopURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop")
                .appendingPathComponent(filename)
            try? GeminiSummaryService.renderMarkdown(result).write(to: desktopURL, atomically: true, encoding: .utf8)
            self.minutesFileURL = desktopURL

            // 帶著推斷出來的姓名再寫一次逐字稿
            writeDiarizedTranscript(timestamp: timestamp)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            status = "語者版會議記錄產生失敗：\(message)（語者逐字稿已保存）"
        }
    }

    private func writeDiarizedTranscript(timestamp: String) {
        guard !diarizedChunks.isEmpty else { return }

        let filename = "meeting-\(timestamp)-diarized.md"
        let desktopURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop")
            .appendingPathComponent(filename)

        let displayFormatter = DateFormatter()
        displayFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        let hasSpeakers = TranscriptFormatter.hasSpeakerLabels(chunks: diarizedChunks)
        let body = TranscriptFormatter.diarizedMarkdown(chunks: diarizedChunks, names: speakerNames)
        let content = [hasSpeakers ? "# 會議語者逐字稿" : "# 會議逐字稿（未取得語者資訊）",
                       "日期：\(displayFormatter.string(from: Date()))",
                       "",
                       "---",
                       "",
                       body].joined(separator: "\n")

        do {
            try content.write(to: desktopURL, atomically: true, encoding: .utf8)
            // 抓不到字詞標註時會退回整段文字。逐字稿還在，但語者分離等於沒生效，
            // 這種情況照常回報「已儲存」會讓失敗看起來像成功。
            status = hasSpeakers
                ? "語者逐字稿已儲存：~/Desktop/\(filename)"
                : "逐字稿已儲存，但這次沒有取得語者資訊：~/Desktop/\(filename)"
        } catch {
            status = "語者逐字稿寫入失敗：\(error.localizedDescription)"
        }
    }

    // MARK: - AudioCaptureDelegate
    func didCaptureAudioData(_ data: Data) {
        geminiConnection?.sendAudioChunk(data)
        wavRecorder.append(data)
    }
    
    func didUpdateApplications(_ apps: [SCRunningApplication]) {
        DispatchQueue.main.async {
            self.shareableApps = apps
        }
    }
    
    // MARK: - GeminiLiveConnectionDelegate
    
    // 收到原始會議發言字句 (例如英文)
    func didReceiveInputTranscription(_ text: String) {
        // 純逐字稿模式的每則 inputTranscription 本身就是一句定稿，
        // 直接推進歷史即可，不必再靠標點切句。
        if isTranscribeMode {
            interimText = ""
            subtitleHistory.append(SubtitleLine(originalText: text, translatedText: ""))
            return
        }

        currentLine.originalText += text
        checkAndRotateSubtitle(text: text)
    }

    // 收到說話中的暫定逐字稿 (只有純逐字稿模式會有)
    func didReceiveInterimInputTranscription(_ text: String) {
        interimText = text
    }
    
    // 收到翻譯後的繁中字句
    func didReceiveOutputTranscription(_ text: String) {
        currentLine.translatedText += text
        checkAndRotateSubtitle(text: text)
    }
    
    // 收到翻譯後的中文語音 PCM 資料，即時播音
    func didReceiveAudioData(_ data: Data) {
        if enableVoiceTranslation {
            playbackManager.playAudioData(data)
        }
    }
    
    func didUpdateConnectionStatus(_ status: String) {
        self.status = status
    }

    func didPermanentlyDisconnect() {
        isRunning = false
    }
    
    private func checkAndRotateSubtitle(text: String) {
        let sentenceEndings = ["。", "？", "！", ".", "?", "!", "\n"]
        if sentenceEndings.contains(where: { text.contains($0) }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self = self else { return }
                
                if !self.currentLine.originalText.isEmpty || !self.currentLine.translatedText.isEmpty {
                    self.subtitleHistory.append(self.currentLine)
                    self.currentLine = SubtitleLine()
                }
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: TranslatorViewModel

    var body: some View {
        HStack(spacing: 0) {
        VStack(spacing: 14) {
            Text("會議即時雙語翻譯工具")
                .font(.title)
                .bold()
                .padding(.top)
            
            // API Key 設定
            VStack(alignment: .leading, spacing: 4) {
                Text("1. 設定 Gemini API Key")
                    .font(.headline)
                SecureField("請輸入 Gemini API Key", text: $viewModel.apiKey)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
            }
            .padding(.horizontal)
            
            // 模型與來源 App 設定
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("2. 輸入或快速選擇 Gemini 模型")
                        .font(.headline)
                    TextField("請輸入模型名稱", text: $viewModel.selectedModel)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .disabled(viewModel.isRunning)
                    
                    HStack(spacing: 8) {
                        Button("3.5-Translate-Preview") { viewModel.selectedModel = "gemini-3.5-live-translate-preview" }
                            .buttonStyle(BorderlessButtonStyle())
                            .font(.caption)
                            .foregroundColor(.blue)
                        
                        Button("3.5-Transcribe-Live") { viewModel.selectedModel = "gemini-3.5-transcribe-live" }
                            .buttonStyle(BorderlessButtonStyle())
                            .font(.caption)
                            .foregroundColor(.blue)

                        Button("2.0-Flash-Exp") { viewModel.selectedModel = "gemini-2.0-flash-exp" }
                            .buttonStyle(BorderlessButtonStyle())
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("3. 選擇會議來源 App")
                            .font(.headline)
                        Spacer()
                        Button(action: { viewModel.refreshApps() }) {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(BorderlessButtonStyle())
                        .disabled(viewModel.isRunning)
                    }
                    Picker("目標 App", selection: $viewModel.selectedApp) {
                        if viewModel.shareableApps.isEmpty {
                            Text("點擊重新整理").tag(nil as SCRunningApplication?)
                        } else {
                            ForEach(viewModel.shareableApps, id: \.processID) { app in
                                Text(app.applicationName).tag(app as SCRunningApplication?)
                            }
                        }
                    }
                    .pickerStyle(DefaultPickerStyle())
                    .disabled(viewModel.isRunning)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal)
            
            // 開關設定與控制按鈕
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("顯示雙語對照 (原文/中文)", isOn: $viewModel.showBilingual)
                        .toggleStyle(CheckboxToggleStyle())
                        .disabled(viewModel.isTranscribeMode)

                    Toggle("啟用中文語音播放 (即時同傳) 🔊", isOn: $viewModel.enableVoiceTranslation)
                        .toggleStyle(CheckboxToggleStyle())
                        .disabled(viewModel.isTranscribeMode)

                    Toggle("會後產生語者分離逐字稿 👥", isOn: $viewModel.enableDiarization)
                        .toggleStyle(CheckboxToggleStyle())
                        .disabled(viewModel.isRunning)
                        .help("停止後會把整場音訊送去 gemini-3.5-transcribe 批次轉錄，標出 spk_1／spk_2 並嘗試推斷姓名。會額外花費與時間，超過 30 分鐘會自動切段。")
                }
                
                Spacer()
                
                if !viewModel.isRunning {
                    Button(action: { viewModel.start() }) {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(viewModel.isTranscribeMode ? "開始逐字稿" : "開始即時翻譯")
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 20)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(8)
                    }
                } else {
                    Button(action: { viewModel.stop() }) {
                        HStack {
                            Image(systemName: "stop.fill")
                            Text(viewModel.isTranscribeMode ? "停止逐字稿" : "停止翻譯")
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 20)
                        .background(Color.red)
                        .foregroundColor(.white)
                        .cornerRadius(8)
                    }
                }
            }
            .padding(.horizontal)
            
            Divider()
            
            // 字幕顯示區
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("連線狀態:")
                        .font(.subheadline)
                        .bold()
                    Text(viewModel.status)
                        .font(.subheadline)
                        .foregroundColor(viewModel.isRunning ? .green : .gray)
                    Spacer()
                }
                
                Text(viewModel.isTranscribeMode ? "即時逐字稿:" : "即時翻譯字幕:")
                    .font(.headline)
                
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(viewModel.subtitleHistory) { line in
                                VStack(alignment: .leading, spacing: 4) {
                                    if !line.originalText.isEmpty,
                                       viewModel.showBilingual || line.translatedText.isEmpty {
                                        Text(line.originalText)
                                            .foregroundColor(line.translatedText.isEmpty ? .primary : .gray)
                                            .font(.system(size: line.translatedText.isEmpty ? 16 : 14,
                                                          weight: line.translatedText.isEmpty ? .medium : .regular,
                                                          design: .monospaced))
                                    }
                                    if !line.translatedText.isEmpty {
                                        Text(line.translatedText)
                                            .foregroundColor(.primary)
                                            .font(.system(size: 16, weight: .medium))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            
                            if !viewModel.currentLine.originalText.isEmpty || !viewModel.currentLine.translatedText.isEmpty {
                                VStack(alignment: .leading, spacing: 4) {
                                    if viewModel.showBilingual && !viewModel.currentLine.originalText.isEmpty {
                                        Text(viewModel.currentLine.originalText)
                                            .foregroundColor(.blue.opacity(0.8))
                                            .font(.system(size: 15, design: .monospaced))
                                    }
                                    if !viewModel.currentLine.translatedText.isEmpty {
                                        Text(viewModel.currentLine.translatedText)
                                            .foregroundColor(.primary)
                                            .font(.system(size: 18, weight: .bold))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id("currentLine")
                            } else if !viewModel.interimText.isEmpty {
                                Text(viewModel.interimText)
                                    .foregroundColor(.gray)
                                    .font(.italic(.system(size: 16, design: .monospaced))())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id("currentLine")
                            } else if viewModel.subtitleHistory.isEmpty {
                                Text("等待音訊輸入... (請確保選擇正確的會議 App 並在該 App 中有聲音播放)")
                                    .foregroundColor(.gray)
                                    .font(.italic(.system(size: 14))())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            Color.clear
                                .frame(height: 1)
                                .id("bottomAnchor")
                        }
                        .padding()
                    }
                    .background(Color(NSColor.windowBackgroundColor))
                    .cornerRadius(8)
                    .border(Color.gray.opacity(0.2), width: 1)
                    .onChange(of: viewModel.subtitleHistory) { _ in
                        withAnimation {
                            proxy.scrollTo("bottomAnchor", anchor: .bottom)
                        }
                    }
                    .onChange(of: viewModel.interimText) { _ in
                        proxy.scrollTo("bottomAnchor", anchor: .bottom)
                    }
                }
            }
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
        .overlay(alignment: .bottom) {
            if viewModel.isGeneratingMinutes || viewModel.isDiarizing {
                Text(viewModel.isDiarizing ? viewModel.status : "正在整理會議記錄...")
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
