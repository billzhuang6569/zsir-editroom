import AVFoundation
import Foundation
import Security
import Darwin

/// Settings for the user-owned HTTPS upload service used to bridge a local recording to Doubao.
/// The service receives only a temporary WAV file. The Doubao API key remains in Keychain and is
/// never included in this request.
enum DoubaoUploadSettings {
    static let endpointKey = "zsir.doubao.upload.endpoint"
    static let responseURLKey = "zsir.doubao.upload.response_url_key"
    static let defaultResponseURLKey = "url"

    static var endpoint: URL? {
        guard let raw = UserDefaults.standard.string(forKey: endpointKey),
              let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    static var responseURLKeyPath: String {
        let value = UserDefaults.standard.string(forKey: responseURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? defaultResponseURLKey : value
    }

    static func setEndpoint(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || (URL(string: trimmed)?.scheme?.lowercased() == "https" && URL(string: trimmed)?.host != nil) else {
            throw DoubaoUploadError.invalidEndpoint
        }
        if trimmed.isEmpty { UserDefaults.standard.removeObject(forKey: endpointKey) }
        else { UserDefaults.standard.set(trimmed, forKey: endpointKey) }
    }

    static func setResponseURLKey(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == defaultResponseURLKey { UserDefaults.standard.removeObject(forKey: responseURLKey) }
        else { UserDefaults.standard.set(trimmed, forKey: responseURLKey) }
    }
}

enum DoubaoUploadError: LocalizedError {
    case invalidEndpoint
    case missingEndpoint
    case missingFile
    case noAudioTrack
    case decodeFailed(String)
    case http(String)
    case invalidResponse
    case invalidReturnedURL
    case keychainFailure
    case localCleanup

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return ui("请填写以 https:// 开头的存储地址。","Use a storage address beginning with https://.")
        case .missingEndpoint: return ui("请先在「设置 → 助手」中添加音频存储地址。","Add an audio storage address in Settings → Assistant.")
        case .missingFile: return ui("找不到素材，请重新链接。","Relink the missing media and try again.")
        case .noAudioTrack: return ui("没有可以识别的声音，请检查音轨是否静音。","No audio to transcribe. Check for muted tracks.")
        case .decodeFailed(let message): return ui("无法从素材提取音频：\(message)","Could not extract audio. \(message)")
        case .http(let message): return message
        case .invalidResponse: return ui("未能获取音频链接，请检查存储设置。","No audio link was returned. Check your storage settings.")
        case .invalidReturnedURL: return ui("音频链接必须使用 HTTPS。","The audio link must use HTTPS.")
        case .keychainFailure: return ui("无法保存存储服务的访问令牌。","Could not save the storage access token.")
        case .localCleanup: return ui("未能确认本机临时音频已删除，请检查临时文件夹的权限。","Could not verify removal of temporary audio. Check permissions on the temporary folder.")
        }
    }
}

/// A separate Keychain item keeps the upload service token away from project files, logs and MCP
/// responses. It is optional because a presigned upload endpoint may not require one.
enum DoubaoUploadTokenStore {
    static let service = "com.billzhuang.zsir-editroom.doubao-upload"
    static let account = "bearer-token"

    static func configured()->Bool {
        guard !CommandLine.arguments.contains("--selftest") else { return false }
        let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:service,kSecAttrAccount as String:account,kSecMatchLimit as String:kSecMatchLimitOne]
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

    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var create = query
            attributes.forEach { create[$0.key] = $0.value }
            guard SecItemAdd(create as CFDictionary, nil) == errSecSuccess else { throw DoubaoUploadError.keychainFailure }
        } else if status != errSecSuccess { throw DoubaoUploadError.keychainFailure }
    }

    static func remove() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: service, kSecAttrAccount as String: account] as CFDictionary)
    }
}

/// Converts a local movie or audio file into a temporary 16 kHz mono PCM WAV. It streams decoded
/// blocks to disk and never changes or copies the original media into the project.
enum DoubaoLocalAudioPreparer {
    private static let sampleRate = 16_000
    private static let wavHeaderBytes: Int64 = 44

    struct Segment {
        let url: URL
        let offset: Double
    }

    /// One private directory per job covers partial writes as well as segments.
    /// Cleanup is synchronous even when the recognition task has been cancelled.
    @MainActor static func withWorkspace<T>(in parent:URL = FileManager.default.temporaryDirectory,
                                            _ work:@MainActor (URL) async throws -> T) async throws -> T {
        let folder = parent.appendingPathComponent("zsir-speech-\(UUID().uuidString)",isDirectory:true)
        let fm = FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let outcome:Result<T,Error>
        do {
            try Task.checkCancellation()
            outcome = .success(try await work(folder))
        } catch { outcome = .failure(error) }
        try? fm.removeItem(at:folder)
        var info = stat()
        guard lstat(folder.path,&info) == -1, errno == ENOENT else { throw DoubaoUploadError.localCleanup }
        return try outcome.get()
    }

    private static func createWAV(in directory:URL, prefix:String) throws -> URL {
        let url = directory.appendingPathComponent("zsir-doubao-\(prefix)\(UUID().uuidString).wav")
        let fd = Darwin.open(url.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DoubaoUploadError.decodeFailed(ui("请检查磁盘空间和写入权限。","Check disk space and write permissions.")) }
        Darwin.close(fd)
        return url
    }

    static func prepare(assetURL: URL, in directory:URL = FileManager.default.temporaryDirectory) async throws -> URL {
        guard assetURL.isFileURL, FileManager.default.fileExists(atPath: assetURL.path) else { throw DoubaoUploadError.missingFile }
        let asset = AVURLAsset(url: assetURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw DoubaoUploadError.noAudioTrack }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw DoubaoUploadError.decodeFailed(error.localizedDescription) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
                                       AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false,
                                       AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw DoubaoUploadError.decodeFailed(ui("不能创建音频读取器。","Could not create the audio reader.")) }
        reader.add(output)

        let destination = try createWAV(in:directory,prefix:"")
        do {
            let file = try FileHandle(forWritingTo: destination)
            try file.write(contentsOf: wavHeader(dataBytes: 0))
            guard reader.startReading() else { throw DoubaoUploadError.decodeFailed(reader.error?.localizedDescription ?? ui("不能开始读取音频。","Could not start the audio reader.")) }
            var dataBytes: Int64 = 0
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                guard length > 0 else { continue }
                var data = Data(count: length)
                data.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base) }
                }
                try file.write(contentsOf: data)
                dataBytes += Int64(length)
            }
            guard reader.status == .completed else { throw DoubaoUploadError.decodeFailed(reader.error?.localizedDescription ?? ui("音频解码没有完成。","Audio decoding was interrupted.")) }
            guard dataBytes > 0 else { throw DoubaoUploadError.decodeFailed(ui("音轨没有可读样本。","No readable samples on this track.")) }
            try file.seek(toOffset: 0)
            try file.write(contentsOf: wavHeader(dataBytes: dataBytes))
            try file.close()
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if error is CancellationError { throw error }
            if let e = error as? DoubaoUploadError { throw e }
            throw DoubaoUploadError.decodeFailed(error.localizedDescription)
        }
    }

    /// Renders the timeline's audible audio tracks to one continuous WAV. This is the input for
    /// caption recognition. It deliberately uses the same composition and audio mix as playback and
    /// export, so camera tracks, edits, fades, mute/solo and track gain are heard exactly once by ASR.
    @MainActor
    static func prepare(project: Project, media: MediaStore, in directory:URL = FileManager.default.temporaryDirectory,
                        range:Range<Double>? = nil) async throws -> URL {
        guard let built = CompositionBuilder.build(project: project, media: media,
                                                   renderSize: CGSize(width: 2, height: 2),
                                                   includeVideo: false, includeAudio: true) else {
            throw DoubaoUploadError.noAudioTrack
        }
        let tracks = built.composition.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw DoubaoUploadError.noAudioTrack }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: built.composition) }
        catch { throw DoubaoUploadError.decodeFailed(error.localizedDescription) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
                                       AVSampleRateKey: sampleRate,
                                       AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16,
                                       AVLinearPCMIsFloatKey: false,
                                       AVLinearPCMIsBigEndianKey: false,
                                       AVLinearPCMIsNonInterleaved: false]
        // Slice the finished mix, retaining fades, speed ramps and ducking at both edges.
        // Reader timestamps stay on the composition clock. Rebase each WAV to local zero.
        if let range {
            reader.timeRange = CMTimeRange(start:CMTime(seconds:range.lowerBound,preferredTimescale:CMTimeScale(sampleRate)),
                                           end:CMTime(seconds:range.upperBound,preferredTimescale:CMTimeScale(sampleRate)))
        }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.audioMix = built.audioMix
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw DoubaoUploadError.decodeFailed(ui("不能创建时间线音频读取器。","Could not create a timeline audio reader.")) }
        reader.add(output)

        let destination = try createWAV(in:directory,prefix:"timeline-")
        do {
            let file = try FileHandle(forWritingTo: destination)
            try file.write(contentsOf: wavHeader(dataBytes: 0))
            guard reader.startReading() else { throw DoubaoUploadError.decodeFailed(reader.error?.localizedDescription ?? ui("不能开始读取时间线音频。","Could not start reading the timeline audio.")) }
            var dataBytes: Int64 = 0
            var writtenFrames: Int64 = 0
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                guard length > 0 else { continue }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                let targetFrame = Int64(max(0, ((pts - (range?.lowerBound ?? 0)) * Double(sampleRate)).rounded()))
                if targetFrame > writtenFrames {
                    let silenceFrames = targetFrame - writtenFrames
                    try writeZeros(frames: silenceFrames, to: file)
                    let silenceBytes = silenceFrames * 2
                    dataBytes += silenceBytes
                    writtenFrames = targetFrame
                }
                var data = Data(count: length)
                data.withUnsafeMutableBytes { raw in
                    if let base = raw.baseAddress {
                        _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base)
                    }
                }
                try file.write(contentsOf: data)
                dataBytes += Int64(length)
                writtenFrames += Int64(length / 2)
            }
            guard reader.status == .completed else { throw DoubaoUploadError.decodeFailed(reader.error?.localizedDescription ?? ui("时间线音频解码没有完成。","Timeline audio decoding was interrupted.")) }
            guard dataBytes > 0 else { throw DoubaoUploadError.decodeFailed(ui("时间线没有可读音频。","No readable audio on the timeline.")) }
            try file.seek(toOffset: 0)
            try file.write(contentsOf: wavHeader(dataBytes: dataBytes))
            try file.close()
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if error is CancellationError { throw error }
            if let e = error as? DoubaoUploadError { throw e }
            throw DoubaoUploadError.decodeFailed(error.localizedDescription)
        }
    }

    /// Splits a prepared PCM WAV only when the direct Doubao endpoint would reject it. Segments
    /// overlap by one second so a word crossing a boundary is heard in at least one complete chunk.
    /// The returned offset is the segment's absolute timeline time.
    static func segmentsIfNeeded(_ url: URL, maxBytes: Int64 = 80 * 1024 * 1024,
                                 in directory:URL = FileManager.default.temporaryDirectory) throws -> [Segment] {
        // FileManager may bridge the `.size` attribute as Int, Int64, or NSNumber depending
        // on the Foundation/runtime version. A failed cast must never silently disable the
        // size guard, otherwise a long mix falls through to Doubao's 100 MB rejection.
        let rawSize = try FileManager.default.attributesOfItem(atPath: url.path)[.size]
        let fileBytes: Int64
        if let value = rawSize as? NSNumber {
            fileBytes = value.int64Value
        } else if let value = rawSize as? Int64 {
            fileBytes = value
        } else if let value = rawSize as? Int {
            fileBytes = Int64(value)
        } else {
            fileBytes = 0
        }
        guard fileBytes > maxBytes, fileBytes > wavHeaderBytes else { return [Segment(url: url, offset: 0)] }
        let payload = fileBytes - wavHeaderBytes
        let chunkBytes = max(2, (maxBytes - wavHeaderBytes) / 2 * 2)
        let overlapBytes = Int64(sampleRate * 2)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var segments: [Segment] = []
        var complete = false
        defer {
            if !complete {
                for segment in segments { try? FileManager.default.removeItem(at:segment.url) }
            }
        }
        var start: Int64 = 0
        while start < payload {
            try Task.checkCancellation()
            let length = min(chunkBytes, payload - start)
            let destination = try createWAV(in:directory,prefix:"segment-")
            do {
                let output = try FileHandle(forWritingTo: destination)
                try output.write(contentsOf: wavHeader(dataBytes: length))
                try input.seek(toOffset: UInt64(wavHeaderBytes + start))
                var remaining = length
                while remaining > 0 {
                    let data = try input.read(upToCount: Int(min(remaining, 1 << 20))) ?? Data()
                    guard !data.isEmpty else { throw DoubaoUploadError.decodeFailed(ui("音频分段读取不完整。","An audio segment is incomplete.")) }
                    try output.write(contentsOf: data)
                    remaining -= Int64(data.count)
                }
                try output.close()
                segments.append(Segment(url: destination, offset: Double(start) / Double(sampleRate * 2)))
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            if start + length >= payload { break }
            start += max(2, length - overlapBytes)
        }
        complete = true
        return segments
    }

    private static func writeZeros(frames: Int64, to file: FileHandle) throws {
        guard frames > 0 else { return }
        let chunk = Data(repeating: 0, count: 32_000)
        var bytes = frames * 2
        while bytes > 0 {
            let count = min(bytes, Int64(chunk.count))
            try file.write(contentsOf: chunk.prefix(Int(count)))
            bytes -= count
        }
    }

    private static func wavHeader(dataBytes: Int64) -> Data {
        var d = Data()
        func u32(_ value: UInt32) { var v = value.littleEndian; d.append(Data(bytes: &v, count: 4)) }
        func u16(_ value: UInt16) { var v = value.littleEndian; d.append(Data(bytes: &v, count: 2)) }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(clamping: 36 + dataBytes)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(clamping: dataBytes))
        return d
    }
}

/// Uploads the prepared WAV as multipart/form-data to a user-owned HTTPS service. The service must
/// return `{ "url": "https://..." }` or a configured nested JSON key. The returned URL is what the
/// Doubao recording-file API fetches, so no API key or local path is exposed to the upload service.
final class DoubaoHTTPSUploadBridge: DoubaoASRAudioUploadBridge, @unchecked Sendable {
    private final class HTTPSRedirectGuard: NSObject, URLSessionTaskDelegate {
        private let host: String

        init(host: String) { self.host = host.lowercased() }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard request.url?.scheme?.lowercased() == "https",
                  request.url?.host?.lowercased() == host else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    private let endpoint: URL
    private let token: String?
    private let responseURLKeyPath: String
    private let session: URLSession
    private let ownsSession: Bool
    let receipts: URL

    // Empty files carry only an opaque receipt. The directory name binds them
    // to the exact original bridge without persisting a URL, token or audio.
    static func receiptFolder(_ url:URL,root:URL? = nil) -> URL {
        let base = root ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("zsir-editroom/AudioCleanup",isDirectory:true)
        return base.appendingPathComponent(CutHash.text(url.absoluteString),isDirectory:true)
    }
    static func outstanding(_ directory:URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath:directory.path)) ?? []).filter {
            UUID(uuidString:$0)?.uuidString == $0
        }.sorted()
    }
    static func hasPending() -> Bool {
        guard let url = DoubaoUploadSettings.endpoint else { return false }
        return !outstanding(receiptFolder(url)).isEmpty
    }
    @discardableResult static func resumeCleanup() async -> Bool {
        guard let endpoint = DoubaoUploadSettings.endpoint else { return true }
        guard !outstanding(receiptFolder(endpoint)).isEmpty else { return true }
        guard let bridge = try? DoubaoHTTPSUploadBridge(endpoint:endpoint,token:DoubaoUploadTokenStore.read()) else { return false }
        return await bridge.recover()
    }
    /// Exclusive nonblocking opens ensure a second window or running Dev build
    /// cannot erase audio from a live recognition. Crashes release the lease.
    func recover() async -> Bool {
        for receipt in Self.outstanding(receipts) {
            let marker = receipts.appendingPathComponent(receipt)
            let fd = Darwin.open(marker.path,O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            if await verifyCleanup(receipt) { try? FileManager.default.removeItem(at:marker) }
        }
        return Self.outstanding(receipts).isEmpty
    }
    private func verifyCleanup(_ receipt:String) async -> Bool {
        for _ in 0..<2 {
            _ = try? await control("delete",receipt)
            if let state = try? await control("status",receipt),
               state["receipt"] as? String == receipt, state["state"] as? String == "deleted" { return true }
        }
        return false
    }

    init(endpoint: URL, token: String? = nil, responseURLKeyPath: String = DoubaoUploadSettings.defaultResponseURLKey,
         session: URLSession? = nil, receiptRoot:URL? = nil) throws {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil else { throw DoubaoUploadError.invalidEndpoint }
        receipts = Self.receiptFolder(endpoint,root:receiptRoot)
        self.endpoint = endpoint
        self.token = token
        self.responseURLKeyPath = responseURLKeyPath
        self.ownsSession = session == nil
        self.session = session ?? URLSession(configuration: .ephemeral,
                                             delegate: HTTPSRedirectGuard(host: endpoint.host!), delegateQueue: nil)
    }

    deinit { if ownsSession { session.finishTasksAndInvalidate() } }

    /// Only an explicitly selected, cooperating bridge may receive a recording.
    /// Client-generated receipts let us request cleanup even if POST timed out.
    func withTemporaryAudio<T>(_ localFile:URL,perform:(URL) async throws -> T) async throws -> T {
        let receipt = UUID().uuidString
        let capabilities = try await control("capabilities",receipt)
        guard capabilities["temporary_audio"] as? String == "delete-and-verify-v1" else {
            throw DoubaoUploadError.http(ui("存储服务无法确认删除结果，音频未发送。","Storage cannot confirm deletion. No audio was sent."))
        }
        let marker = receipts.appendingPathComponent(receipt)
        try FileManager.default.createDirectory(at:receipts,withIntermediateDirectories:true,
                                                 attributes:[.posixPermissions:0o700])
        let fd = Darwin.open(marker.path,O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard fd >= 0 else {
            throw DoubaoUploadError.http(ui("无法保存清理回执，未上传音频。","Could not record a cleanup receipt. No audio sent."))
        }
        defer { Darwin.close(fd) }
        let outcome:Result<T,Error>
        do {
            try Task.checkCancellation()
            let url = try await upload(localFile:localFile,receipt:receipt)
            try Task.checkCancellation()
            outcome = .success(try await perform(url))
        } catch { outcome = .failure(error) }
        // Caller cancellation must not cancel a request to erase remote audio.
        let removed = await Task.detached(priority:.utility) { [self] in
            await verifyCleanup(receipt)
        }.value
        guard removed else {
            throw DoubaoUploadError.http(ui("尚未确认删除临时音频，请在「设置 → 助手」中重试清理。","Temporary audio deletion is unconfirmed. Retry cleanup in Settings → Assistant."))
        }
        try? FileManager.default.removeItem(at:marker)
        return try outcome.get()
    }

    private func control(_ action:String,_ receipt:String) async throws -> [String:Any] {
        var request = URLRequest(url:endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:12)
        request.httpMethod = action == "capabilities" ? "OPTIONS" : "POST"
        request.setValue(action,forHTTPHeaderField:"X-Editroom-Action")
        request.setValue(receipt,forHTTPHeaderField:"X-Editroom-Receipt")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        if let token,!token.isEmpty { request.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization") }
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse,(200..<300).contains(http.statusCode),
              http.url == endpoint, data.count < 65536, let result = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw DoubaoUploadError.http(ui("存储服务未能确认清理状态。","Storage could not confirm cleanup."))
        }
        return result
    }

    func upload(localFile: URL) async throws -> URL {
        try await upload(localFile:localFile,receipt:nil)
    }
    private func upload(localFile:URL,receipt:String?) async throws -> URL {
        guard localFile.isFileURL, FileManager.default.fileExists(atPath: localFile.path) else { throw DoubaoUploadError.missingFile }
        let boundary = "zsir-\(UUID().uuidString)"
        let parent = localFile.deletingLastPathComponent()
        let directory = parent.lastPathComponent.hasPrefix("zsir-speech-") ? parent : FileManager.default.temporaryDirectory
        let multipart = directory.appendingPathComponent("zsir-upload-\(UUID().uuidString).multipart")
        defer { try? FileManager.default.removeItem(at: multipart) }
        guard FileManager.default.createFile(atPath:multipart.path,contents:nil,attributes:[.posixPermissions:0o600])
            else { throw DoubaoUploadError.decodeFailed(ui("无法准备临时音频。","Could not prepare temporary audio.")) }
        let output = try FileHandle(forWritingTo: multipart)
        try output.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        let input = try FileHandle(forReadingFrom: localFile)
        while true {
            let chunk = try input.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            try output.write(contentsOf: chunk)
        }
        try input.close()
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try output.close()

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        if let receipt {
            request.setValue("upload",forHTTPHeaderField:"X-Editroom-Action")
            request.setValue(receipt,forHTTPHeaderField:"X-Editroom-Receipt")
        }
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.upload(for: request, fromFile: multipart)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw DoubaoUploadError.http(ui("存储服务未能接收音频，请检查存储设置。","Audio upload failed. Check your storage settings."))
        }
        guard http.url?.scheme?.lowercased() == "https" else { throw DoubaoUploadError.http(ui("上传请求被重定向到非 HTTPS 地址。","An audio upload was redirected to an insecure address.")) }
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw DoubaoUploadError.invalidResponse }
        let raw = value(in: object, keyPath: responseURLKeyPath) as? String ?? (object as? String)
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https" else {
            throw DoubaoUploadError.invalidReturnedURL
        }
        return url
    }

    private func value(in object: Any, keyPath: String) -> Any? {
        keyPath.split(separator: ".").reduce(object) { current, key in
            guard let dictionary = current as? [String: Any] else { return nil }
            return dictionary[String(key)]
        }
    }
}
