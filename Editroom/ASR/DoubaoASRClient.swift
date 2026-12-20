import Foundation
import Security

struct DoubaoASRConfiguration: Equatable {
    var apiKey: String
    var resourceID = "volc.seedasr.auc"
    var language = "zh-CN"
    var submitURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/submit")!
    var queryURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/query")!
    var enableITN = true
    var enablePunctuation = true
    var enableSemanticSmoothing = false
    var enableSpeakerInfo = true
}

enum DoubaoASRError: LocalizedError {
    case missingAPIKey
    case localFileNeedsPublicURL
    case requestFailed(String)
    case timedOut
    case invalidTaskID
    case keychainFailure
    case uploadFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: return "还没有配置豆包语音 API Key。"
        case .localFileNeedsPublicURL: return "豆包录音文件接口需要可访问的音频 URL，当前本地文件还没有上传桥接。"
        case .requestFailed(let message): return "豆包语音请求失败：\(message)"
        case .timedOut: return "豆包语音识别等待超时。"
        case .invalidTaskID: return "豆包语音没有返回任务 ID。"
        case .keychainFailure: return "无法安全保存豆包语音 API Key。"
        case .uploadFailed(let message): return "本地音频上传失败：\(message)"
        }
    }
}

/// A host-provided uploader. It may use a short-lived signed URL or a user's own object storage,
/// but it must return an HTTPS URL that the recording-file API can fetch. The API key never goes to it.
protocol DoubaoASRAudioUploadBridge {
    func upload(localFile: URL) async throws -> URL
}

/// Keychain-backed storage. API keys never enter project files, logs or MCP responses.
enum DoubaoAPIKeyStore {
    static let service = "com.billzhuang.zsir-editroom.doubao-asr"
    static let account = "api-key"

    static func read() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecUseDataProtectionKeychain as String: true,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) throws {
        let data = Data(key.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecUseDataProtectionKeychain as String: true]
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var create = query
            attributes.forEach { create[$0.key] = $0.value }
            guard SecItemAdd(create as CFDictionary, nil) == errSecSuccess else { throw DoubaoASRError.keychainFailure }
        } else if status != errSecSuccess {
            throw DoubaoASRError.keychainFailure
        }
    }

    static func remove() { SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                          kSecAttrService as String: service, kSecAttrAccount as String: account,
                                          kSecUseDataProtectionKeychain as String: true] as CFDictionary) }
}

/// The asynchronous recording-file API. This layer deliberately accepts a public audio URL. A later Mac-only
/// upload bridge can provide that URL for local camera files without changing the task or transcript contract.
actor DoubaoASRClient {
    private let configuration: DoubaoASRConfiguration
    private let session: URLSession

    init(configuration: DoubaoASRConfiguration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    func submit(publicAudioURL: URL, format: String? = nil) async throws -> String {
        guard !configuration.apiKey.isEmpty else { throw DoubaoASRError.missingAPIKey }
        guard publicAudioURL.scheme?.lowercased() == "https" else { throw DoubaoASRError.localFileNeedsPublicURL }
        let requestID = UUID().uuidString
        var request = URLRequest(url: configuration.submitURL)
        request.httpMethod = "POST"
        let normalizedFormat = (format ?? publicAudioURL.pathExtension).lowercased()
        guard ["raw", "wav", "mp3", "ogg"].contains(normalizedFormat) else {
            throw DoubaoASRError.requestFailed("豆包录音文件接口需要 raw、wav、mp3 或 ogg 音频。请先从视频提取音频，或通过上传桥接返回可访问的音频 URL。")
        }
        var audio: [String: Any] = ["url": publicAudioURL.absoluteString, "format": normalizedFormat]
        if normalizedFormat == "raw" { audio.merge(["codec": "raw", "rate": 16_000, "bits": 16, "channel": 1]) { _, new in new } }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "audio": audio,
            "request": ["model_name": "bigmodel", "enable_itn": configuration.enableITN,
                        "enable_punc": configuration.enablePunctuation, "enable_ddc": configuration.enableSemanticSmoothing,
                        "enable_speaker_info": configuration.enableSpeakerInfo, "show_utterances": true,
                        "vad_segment": false, "language": configuration.language]
        ])
        setHeaders(&request, requestID: requestID)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DoubaoASRError.requestFailed(String(data: data, encoding: .utf8) ?? "HTTP error")
        }
        let status = http.value(forHTTPHeaderField: "X-Api-Status-Code")
        guard status == nil || status == "20000000" else {
            throw DoubaoASRError.requestFailed(http.value(forHTTPHeaderField: "X-Api-Message") ?? "status \(status!)")
        }
        return requestID
    }

    func submit(localAudioURL: URL, via bridge: DoubaoASRAudioUploadBridge, format: String? = nil) async throws -> String {
        guard localAudioURL.isFileURL, FileManager.default.fileExists(atPath: localAudioURL.path) else {
            throw DoubaoASRError.uploadFailed("找不到本地音频文件。")
        }
        let publicURL: URL
        do {
            publicURL = try await bridge.upload(localFile: localAudioURL)
        } catch {
            throw DoubaoASRError.uploadFailed(error.localizedDescription)
        }
        guard publicURL.scheme?.lowercased() == "https" else {
            throw DoubaoASRError.uploadFailed("上传桥接必须返回 HTTPS URL。")
        }
        return try await submit(publicAudioURL: publicURL, format: format)
    }

    func recognize(publicAudioURL: URL, format: String? = nil, pollEvery: Duration = .seconds(2), timeout: Duration = .seconds(10_800)) async throws -> DoubaoTranscript {
        let taskID = try await submit(publicAudioURL: publicAudioURL, format: format)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let result = try await query(taskID: taskID) { return result }
            try await clock.sleep(for: pollEvery)
        }
        throw DoubaoASRError.timedOut
    }

    func recognize(localAudioURL: URL, via bridge: DoubaoASRAudioUploadBridge, format: String? = nil,
                   pollEvery: Duration = .seconds(2), timeout: Duration = .seconds(10_800)) async throws -> DoubaoTranscript {
        let taskID = try await submit(localAudioURL: localAudioURL, via: bridge, format: format)
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if let result = try await query(taskID: taskID) { return result }
            try await clock.sleep(for: pollEvery)
        }
        throw DoubaoASRError.timedOut
    }

    /// Polls one task without sleeping. MCP exposes this so a long recording can be handled by
    /// short-lived calls instead of holding an agent connection open for hours.
    func poll(taskID: String) async throws -> DoubaoTranscript? {
        guard !taskID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw DoubaoASRError.invalidTaskID }
        return try await query(taskID: taskID)
    }

    private func query(taskID: String) async throws -> DoubaoTranscript? {
        var request = URLRequest(url: configuration.queryURL)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        setHeaders(&request, requestID: taskID)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DoubaoASRError.requestFailed(String(data: data, encoding: .utf8) ?? "HTTP error")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = http.value(forHTTPHeaderField: "X-Api-Status-Code") ?? (object["X-Api-Status-Code"] as? String)
        if status == "20000003" { return DoubaoTranscript(text: "", language: configuration.language, utterances: [], words: [], rawStatus: status) }
        if status == "20000000" || object["result"] != nil { return try DoubaoASRResponseParser.parse(data) }
        if status == "20000001" || status == "20000002" { return nil }
        if status == nil { throw DoubaoASRError.requestFailed("豆包响应缺少任务状态。") }
        throw DoubaoASRError.requestFailed(http.value(forHTTPHeaderField: "X-Api-Message") ?? (object["X-Api-Message"] as? String) ?? "status \(status ?? "unknown")")
    }

    private func setHeaders(_ request: inout URLRequest, requestID: String) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(configuration.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
    }
}
