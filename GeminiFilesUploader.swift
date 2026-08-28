import Foundation

enum GeminiFilesError: LocalizedError {
    case invalidURL
    case requestFailed(String)
    case httpError(Int, String)
    case missingUploadURL
    case missingFileURI
    case processingFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "無法建立檔案上傳網址"
        case .requestFailed(let msg): return "檔案上傳失敗：\(msg)"
        case .httpError(let code, let msg): return "檔案 API 回應錯誤（\(code)）：\(msg)"
        case .missingUploadURL: return "檔案 API 未回傳上傳網址"
        case .missingFileURI: return "檔案 API 未回傳檔案位置"
        case .processingFailed: return "音訊檔在伺服器端處理失敗"
        }
    }
}

struct UploadedFile {
    /// 形如 files/abc123，刪除時使用
    let name: String
    /// 送進轉錄請求的檔案位置
    let uri: String
}

/// Gemini Files API 的最小實作：上傳、等待處理完成、刪除。
/// 上傳的檔案在伺服器端只存 48 小時，我們用完會立刻刪掉，不留在雲端等它自己過期。
enum GeminiFilesUploader {
    private static let uploadEndpoint = "https://generativelanguage.googleapis.com/upload/v1beta/files"
    private static let filesEndpoint = "https://generativelanguage.googleapis.com/v1beta"

    static func upload(apiKey: String,
                       fileURL: URL,
                       mimeType: String,
                       displayName: String) async throws -> UploadedFile {
        let byteCount = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? nil
        guard let size = byteCount else {
            throw GeminiFilesError.requestFailed("讀不到檔案大小：\(fileURL.lastPathComponent)")
        }

        let uploadURL = try await startResumableUpload(apiKey: apiKey,
                                                       byteCount: size,
                                                       mimeType: mimeType,
                                                       displayName: displayName)
        let file = try await uploadBytes(uploadURL: uploadURL, fileURL: fileURL, byteCount: size)
        return try await waitUntilActive(apiKey: apiKey, file: file)
    }

    /// 第一步：宣告要上傳的大小與型別，換取一次性的上傳網址
    private static func startResumableUpload(apiKey: String,
                                             byteCount: Int,
                                             mimeType: String,
                                             displayName: String) async throws -> URL {
        guard let url = URL(string: uploadEndpoint) else { throw GeminiFilesError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        request.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        request.setValue("\(byteCount)", forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        request.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["file": ["display_name": displayName]], options: [])

        let (data, response) = try await send(request)
        guard let http = response as? HTTPURLResponse else {
            throw GeminiFilesError.requestFailed("沒有取得 HTTP 回應")
        }
        guard (200...299).contains(http.statusCode) else {
            throw GeminiFilesError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard let header = http.value(forHTTPHeaderField: "x-goog-upload-url"),
              let uploadURL = URL(string: header) else {
            throw GeminiFilesError.missingUploadURL
        }
        return uploadURL
    }

    /// 第二步：把檔案內容送上去並收尾。用 fromFile 直接串流，避免把上百 MB 的錄音整個讀進記憶體。
    private static func uploadBytes(uploadURL: URL, fileURL: URL, byteCount: Int) async throws -> UploadedFile {
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "POST"
        request.setValue("\(byteCount)", forHTTPHeaderField: "Content-Length")
        request.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        request.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        request.timeoutInterval = 900

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.upload(for: request, fromFile: fileURL)
        } catch {
            throw GeminiFilesError.requestFailed(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw GeminiFilesError.httpError(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }

        guard let file = parseFile(from: data) else { throw GeminiFilesError.missingFileURI }
        return file
    }

    /// 第三步：音訊上傳後伺服器端還要處理一段時間，要等到 ACTIVE 才能拿去轉錄
    private static func waitUntilActive(apiKey: String, file: UploadedFile) async throws -> UploadedFile {
        guard let url = URL(string: "\(filesEndpoint)/\(file.name)") else { return file }

        for _ in 0..<60 {
            var request = URLRequest(url: url)
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

            let (data, _) = try await send(request)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { break }
            let state = (json["state"] as? String) ?? ((json["file"] as? [String: Any])?["state"] as? String)

            switch state {
            case "ACTIVE", .none:
                return file
            case "FAILED":
                throw GeminiFilesError.processingFailed
            default:
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }

        return file
    }

    static func delete(apiKey: String, name: String) async {
        guard let url = URL(string: "\(filesEndpoint)/\(name)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        // 清理是 best-effort，失敗了檔案 48 小時後也會自動消失
        _ = try? await send(request)
    }

    private static func parseFile(from data: Data) -> UploadedFile? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let node = (json["file"] as? [String: Any]) ?? json
        guard let uri = node["uri"] as? String else { return nil }
        let name = (node["name"] as? String) ?? ""
        return UploadedFile(name: name, uri: uri)
    }

    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch {
            throw GeminiFilesError.requestFailed(error.localizedDescription)
        }
    }
}
