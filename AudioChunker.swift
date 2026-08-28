import Foundation

/// 語者分離時 API 只吃 30 分鐘以內的音訊，超過就得切段。
/// 錄音格式固定，所以切段純粹是位元組位移的計算。
enum AudioChunker {
    static let bytesPerSecond = WAVRecorder.sampleRate * WAVRecorder.channels * WAVRecorder.bitsPerSample / 8
    static let maxChunkSeconds = 30 * 60
    /// 太短的音訊送去轉錄沒有意義，直接跳過
    static let minTotalSeconds = 10

    /// 回傳每一段在 PCM 資料中的位元組範圍（不含 WAV 檔頭）。
    /// 採平均切分而非「切滿 30 分鐘再留零頭」，這樣不會出現只有幾秒的尾段，
    /// 也保證每一段都在上限之內。
    static func chunkRanges(totalBytes: Int) -> [Range<Int>] {
        let blockAlign = WAVRecorder.channels * WAVRecorder.bitsPerSample / 8
        let usable = totalBytes - (totalBytes % blockAlign)

        guard usable >= minTotalSeconds * bytesPerSecond else { return [] }

        let maxChunkBytes = maxChunkSeconds * bytesPerSecond
        let count = (usable + maxChunkBytes - 1) / maxChunkBytes
        guard count > 1 else { return [0..<usable] }

        var ranges: [Range<Int>] = []
        var start = 0
        for index in 1...count {
            var end = usable * index / count
            end -= end % blockAlign
            if index == count { end = usable }
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }
}
