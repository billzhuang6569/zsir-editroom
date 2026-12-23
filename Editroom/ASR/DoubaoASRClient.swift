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
    var hotwords:[String] = []

    // Both endpoints use a JSON string for corpus.context. No language hint
    // and no enable_auto_lang in mixed speech mode. Never send the manuscript.
    func body(_ audio:[String:Any]) throws -> Data {
        var input = audio
        if !language.isEmpty { input["language"] = language }
        var options:[String:Any] = ["model_name":"bigmodel","enable_itn":enableITN,
            "enable_punc":enablePunctuation,"enable_ddc":enableSemanticSmoothing,
            "enable_speaker_info":enableSpeakerInfo,"show_utterances":true,"vad_segment":false]
        if !hotwords.isEmpty {
            let context = try JSONSerialization.data(withJSONObject:["hotwords":hotwords.map { ["word":$0] }])
            options["corpus"] = ["context":String(decoding:context,as:UTF8.self)]
        }
        return try JSONSerialization.data(withJSONObject:["user":["uid":"zsir-editroom"],"audio":input,"request":options])
    }
}

enum DoubaoASRError: LocalizedError {
    case missingAPIKey
    case keyAccess
    case localFileNeedsPublicURL
    case requestFailed(String)
    case timedOut
    case invalidTaskID
    case keychainFailure
    case uploadFailed(String)
    case localFileTooLarge

    var errorDescription: String? {
        switch self {
        case .missingAPIKey: return ui("请先在「设置 → 助手」中连接豆包。","Connect Doubao in Settings → Assistant.")
        case .keyAccess: return ui("剪辑室未能读取豆包密钥。请允许访问钥匙串后重试，或选择本机识别。","Allow Editroom to access the saved Doubao key and retry, or transcribe on this Mac.")
        case .localFileNeedsPublicURL: return ui("请选择「豆包识别」直接识别本地音频，或提供可以访问的 HTTPS 音频链接。","Choose Doubao for local audio or supply an accessible HTTPS audio link.")
        case .requestFailed(let message),.uploadFailed(let message): return message
        case .timedOut: return ui("豆包暂时没有响应，请稍后重试。","Doubao did not respond in time. Try again later.")
        case .invalidTaskID: return ui("找不到这次识别任务，请重新识别。","Transcription not found. Please start again.")
        case .keychainFailure: return ui("无法保存豆包密钥，请检查钥匙串权限。","Could not save the Doubao key. Check Keychain permissions.")
        case .localFileTooLarge: return ui("音频超过 100 MB，请分段识别。","Audio is over 100 MB. Split it into smaller parts.")
        }
    }

    static func response(_ http:Int, status:String?) -> DoubaoASRError {
        if status == "45000010" || http == 401 {
            return .requestFailed(ui("豆包密钥无效，请在「设置 → 助手」中更新。","Update the Doubao key in Settings → Assistant."))
        }
        if status == "45000030" || http == 403 {
            return .requestFailed(ui("豆包未授权这项识别服务，请检查账号权限或选择本机识别。","Access to this Doubao service was denied. Check the account or transcribe on this Mac."))
        }
        if http == 429 { return .requestFailed(ui("豆包当前请求过多，请稍后重试。","Doubao is busy. Please try again later.")) }
        if http == 413 { return .localFileTooLarge }
        if http == 408 || http == 504 { return .timedOut }
        if status == "20000003" { return .requestFailed(ui("没有听到说话声，请检查音轨。","No speech detected. Check the audio tracks.")) }
        return .requestFailed(ui("豆包未能完成识别，请稍后重试或选择本机识别。","Doubao could not transcribe this audio. Retry later or transcribe on this Mac."))
    }
}

/// A host-provided uploader. It may use a short-lived signed URL or a user's own object storage,
/// but it must return an HTTPS URL that the recording-file API can fetch. The API key never goes to it.
protocol DoubaoASRAudioUploadBridge: Sendable {
    func upload(localFile: URL) async throws -> URL
}

/// Keychain-backed storage. API keys never enter project files, logs or MCP responses.
enum DoubaoAPIKeyStore {
    static let service = "com.billzhuang.zsir-editroom.doubao-asr"
    static let account = "api-key"

    /// Opening a picker is not authorization to read the stored API secret.
    /// Check only for a matching entry. Self-tests never query this keychain.
    static func configured() -> Bool {
        guard !CommandLine.arguments.contains("--selftest") else { return false }
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:service,kSecAttrAccount as String:account,
            kSecReturnAttributes as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        return SecItemCopyMatching(query as CFDictionary,nil) == errSecSuccess
    }
    static func read() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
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
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let attributes: [String: Any] = [kSecValueData as String: data]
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
                                          kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary) }
}

/// The asynchronous recording-file API. This layer deliberately accepts a public audio URL. The Mac-only
/// upload bridge supplies that URL for local camera files without changing the task or transcript contract.
private final class SpeechRedirectPolicy:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {
        completionHandler(nil)
    }
}

actor DoubaoASRClient {
    private let configuration: DoubaoASRConfiguration
    private let session: URLSession
    private let ownsSession:Bool
    private let directURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash")!

    init(configuration: DoubaoASRConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        ownsSession = session == nil
        if let session { self.session = session }
        else {
            let policy = URLSessionConfiguration.ephemeral
            policy.urlCache = nil
            policy.httpCookieStorage = nil
            policy.urlCredentialStorage = nil
            policy.requestCachePolicy = .reloadIgnoringLocalCacheData
            policy.timeoutIntervalForRequest = 300
            policy.timeoutIntervalForResource = 1800
            self.session = URLSession(configuration:policy,delegate:SpeechRedirectPolicy(),delegateQueue:nil)
        }
    }
    deinit { if ownsSession { session.invalidateAndCancel() } }

    func submit(publicAudioURL: URL, format: String? = nil) async throws -> String {
        guard !configuration.apiKey.isEmpty else { throw DoubaoASRError.missingAPIKey }
        guard publicAudioURL.scheme?.lowercased() == "https" else { throw DoubaoASRError.localFileNeedsPublicURL }
        let requestID = UUID().uuidString
        var request = URLRequest(url: configuration.submitURL)
        request.httpMethod = "POST"
        let normalizedFormat = (format ?? publicAudioURL.pathExtension).lowercased()
        guard ["raw", "wav", "mp3", "ogg"].contains(normalizedFormat) else {
            throw DoubaoASRError.requestFailed(ui("请选择 WAV、MP3、OGG 或 RAW 音频。","Choose WAV, MP3, OGG or RAW audio."))
        }
        var audio: [String: Any] = ["url": publicAudioURL.absoluteString, "format": normalizedFormat]
        if normalizedFormat == "raw" { audio.merge(["codec": "raw", "rate": 16_000, "bits": 16, "channel": 1]) { _, new in new } }
        request.httpBody = try configuration.body(audio)
        setHeaders(&request, requestID: requestID)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let http = response as? HTTPURLResponse
            throw DoubaoASRError.response(http?.statusCode ?? 0,status:http?.value(forHTTPHeaderField:"X-Api-Status-Code") ?? Self.status(in:data))
        }
        let status = http.value(forHTTPHeaderField: "X-Api-Status-Code") ?? Self.status(in:data)
        guard status == nil || status == "20000000" else {
            throw DoubaoASRError.response(http.statusCode,status:status)
        }
        return requestID
    }

    func submit(localAudioURL: URL, via bridge: DoubaoASRAudioUploadBridge, format: String? = nil) async throws -> String {
        guard localAudioURL.isFileURL, FileManager.default.fileExists(atPath: localAudioURL.path) else {
            throw DoubaoASRError.uploadFailed(ui("找不到本地音频文件。","The local audio file is missing."))
        }
        let publicURL: URL
        do {
            publicURL = try await bridge.upload(localFile: localAudioURL)
        } catch {
            throw DoubaoASRError.uploadFailed(error.localizedDescription)
        }
        guard publicURL.scheme?.lowercased() == "https" else {
            throw DoubaoUploadError.invalidReturnedURL
        }
        return try await submit(publicAudioURL: publicURL, format: format)
    }

    /// Sends a prepared local file directly as base64 to Doubao's one-shot endpoint.
    /// This avoids a third-party upload service and keeps the original media on the Mac.
    /// The endpoint supports up to 100 MB and returns the complete word-timed result.
    func recognize(localAudioURL: URL, format: String? = nil) async throws -> DoubaoTranscript {
        guard !configuration.apiKey.isEmpty else { throw DoubaoASRError.missingAPIKey }
        guard localAudioURL.isFileURL, FileManager.default.fileExists(atPath: localAudioURL.path) else {
            throw DoubaoASRError.uploadFailed(ui("找不到本地音频文件。","The local audio file is missing."))
        }
        let data: Data
        do { data = try Data(contentsOf: localAudioURL) }
        catch { throw DoubaoASRError.uploadFailed(error.localizedDescription) }
        guard data.count <= 100 * 1024 * 1024 else { throw DoubaoASRError.localFileTooLarge }
        let normalizedFormat = (format ?? localAudioURL.pathExtension).lowercased()
        guard ["wav", "mp3", "ogg"].contains(normalizedFormat) else {
            throw DoubaoASRError.requestFailed(ui("请选择 WAV、MP3 或 OGG 音频。","Choose WAV, MP3 or OGG audio."))
        }
        var request = URLRequest(url: directURL)
        request.httpMethod = "POST"
        request.httpBody = try configuration.body(["data":data.base64EncodedString(),"format":normalizedFormat])
        try Task.checkCancellation()
        let requestID = UUID().uuidString
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue("volc.bigasr.auc_turbo", forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
        let (responseData, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.value(forHTTPHeaderField:"X-Api-Status-Code") ?? Self.status(in:responseData)
        guard let code = http?.statusCode,(200..<300).contains(code),status == nil || status == "20000000" else {
            throw DoubaoASRError.response(http?.statusCode ?? 0,status:status)
        }
        let value = try DoubaoASRResponseParser.parse(responseData)
        guard !value.words.isEmpty else { throw DoubaoASRError.requestFailed(ui("没有识别到带时间的字幕，已保留原稿。","No timed words returned. Original captions kept.")) }
        return value
    }

    private static func status(in data:Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return nil }
        let status = root["X-Api-Status-Code"] ?? root["code"]
        let value = status as? String ?? (status as? NSNumber)?.stringValue
        return value == "0" ? nil : value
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
        if let managed = bridge as? DoubaoHTTPSUploadBridge {
            return try await managed.withTemporaryAudio(localAudioURL) { url in
                try await self.recognize(publicAudioURL:url,format:format,pollEvery:pollEvery,timeout:timeout)
            }
        }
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
            let http = response as? HTTPURLResponse
            throw DoubaoASRError.response(http?.statusCode ?? 0,status:http?.value(forHTTPHeaderField:"X-Api-Status-Code") ?? Self.status(in:data))
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = http.value(forHTTPHeaderField: "X-Api-Status-Code") ?? (object["X-Api-Status-Code"] as? String)
        if status == "20000003" { return DoubaoTranscript(text: "", language: configuration.language, utterances: [], words: [], rawStatus: status) }
        if status == "20000000" || (status == nil && object["result"] != nil) { return try DoubaoASRResponseParser.parse(data) }
        if status == "20000001" || status == "20000002" { return nil }
        throw DoubaoASRError.response(http.statusCode,status:status)
    }

    private func setHeaders(_ request: inout URLRequest, requestID: String) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(configuration.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
    }
}
