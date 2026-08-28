import Foundation

/// 把即時擷取的 PCM 同步寫成 WAV 檔。
/// 格式固定為 16kHz / 單聲道 / 16-bit little-endian，與送去 Live API 的音訊完全相同，
/// 所以不需要任何重新編碼，只是把同一份資料多寫一份到磁碟。
///
/// 所有檔案狀態都只在內部的 serial queue 上讀寫，因此對外標記為 @unchecked Sendable。
final class WAVRecorder: @unchecked Sendable {
    static let sampleRate = 16000
    static let channels = 1
    static let bitsPerSample = 16

    /// 44 bytes 的標準 PCM WAV 檔頭。開檔時先寫入長度為 0 的版本佔位，
    /// 收檔時再回填真正的長度。
    static func header(dataByteCount: Int) -> Data {
        var data = Data()

        func appendASCII(_ text: String) {
            data.append(contentsOf: Array(text.utf8))
        }
        func appendUInt32(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendUInt16(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }

        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + dataByteCount))
        appendASCII("WAVE")

        appendASCII("fmt ")
        appendUInt32(16)                          // fmt 區塊長度
        appendUInt16(1)                           // 1 = 未壓縮 PCM
        appendUInt16(UInt16(channels))
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(byteRate))
        appendUInt16(UInt16(blockAlign))
        appendUInt16(UInt16(bitsPerSample))

        appendASCII("data")
        appendUInt32(UInt32(dataByteCount))

        return data
    }

    // 音訊回呼來自擷取執行緒，檔案狀態一律在這條 serial queue 上讀寫
    private let queue = DispatchQueue(label: "com.poc.MeetingTranslator.WAVRecorder")
    private var handle: FileHandle?
    private var fileURL: URL?
    private var byteCount = 0

    func start(url: URL) {
        queue.async {
            self.closeLocked()
            FileManager.default.createFile(atPath: url.path, contents: Self.header(dataByteCount: 0))
            guard let handle = try? FileHandle(forWritingTo: url) else {
                print("❌ 無法建立錄音檔：\(url.path)")
                return
            }
            _ = try? handle.seekToEnd()
            self.handle = handle
            self.fileURL = url
            self.byteCount = 0
        }
    }

    func append(_ data: Data) {
        queue.async {
            guard let handle = self.handle else { return }
            do {
                try handle.write(contentsOf: data)
                self.byteCount += data.count
            } catch {
                print("❌ 寫入錄音檔失敗：\(error.localizedDescription)")
            }
        }
    }

    /// 回填檔頭長度並關檔。回傳檔案位置與 PCM 資料長度；沒有錄到東西則回傳 nil。
    func finish() async -> (url: URL, byteCount: Int)? {
        return await withCheckedContinuation { continuation in
            queue.async {
                guard let handle = self.handle, let url = self.fileURL, self.byteCount > 0 else {
                    self.closeLocked()
                    continuation.resume(returning: nil)
                    return
                }

                let total = self.byteCount
                do {
                    try handle.seek(toOffset: 0)
                    try handle.write(contentsOf: Self.header(dataByteCount: total))
                } catch {
                    print("❌ 回填 WAV 檔頭失敗：\(error.localizedDescription)")
                }

                self.closeLocked()
                continuation.resume(returning: (url, total))
            }
        }
    }

    /// 必須在 queue 上執行
    private func closeLocked() {
        try? handle?.close()
        handle = nil
        fileURL = nil
        byteCount = 0
    }
}
