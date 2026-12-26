import AVFoundation
import Foundation
#if canImport(Speech)
import Speech
#endif

/// What's said in a file: each word with its time in the file. Made once per file on this Mac (Apple's
/// on-device speech recognition), in the background after import, and kept on disk, so Magic and Media
/// search can use it at once and nothing is sent anywhere.
struct Transcript: Codable, Equatable {
    struct Word: Codable, Hashable {
        var start: Double
        var end: Double
        var text: String
        /// Original source anchor across unambiguous ASR refinements. Never a seek time.
        var identityUs: Int64? = nil
        var speaker: String? = nil
        var confidence: Double? = nil
        var uncertainSource: Bool? = nil
        var sourceUs: Int64? {
            guard start.isFinite, abs(start) < 1e10 else { return nil }
            return Int64((start * 1e6).rounded())
        }
    }

    /// Match only within one source and one time neighbourhood. A repeated syllable
    /// never borrows the identity of a different occurrence. The actual timing is
    /// always that of the latest recognition, invalidating proposals made before it.
    static func carryingAnchors(_ next: [Word], from old: [Word]) -> [Word] {
        guard !old.isEmpty, !next.isEmpty else { return next }
        var index = [Int64:[Int]]()
        for (i,w) in old.enumerated() {
            if let us = w.sourceUs { index[us / 150000,default:[]].append(i) }
        }
        var out = next
        var proposals = [Int:Int](), uses = [Int:Int]()
        func neighbour(_ words: [Word], _ i: Int) -> String? { words.indices.contains(i) ? words[i].text : nil }
        for (n,w) in next.enumerated() {
            guard let us = w.sourceUs, w.end.isFinite else { continue }
            let k = us / 150000
            let near = (k-1...k+1).flatMap { index[$0] ?? [] }.filter {
                abs(old[$0].start-w.start) <= 0.15 && abs(old[$0].end-w.end) <= 0.25 && old[$0].text == w.text
            }
            var choices = near
            if choices.count > 1 {
                choices = choices.filter { i in
                    neighbour(old,i-1) == neighbour(next,n-1) && neighbour(old,i+1) == neighbour(next,n+1)
                }
            }
            if choices.count == 1 {
                proposals[n] = choices[0]
                uses[choices[0],default:0] += 1
            } else if !near.isEmpty {
                out[n].identityUs = -abs(us)-1
            }
        }
        for (n,i) in proposals {
            if uses[i] == 1 {
                let original = old[i].identityUs ?? old[i].sourceUs
                out[n].identityUs = original == next[n].sourceUs ? nil : original
            } else if let us = next[n].sourceUs { out[n].identityUs = -abs(us)-1 }
        }
        return out
    }

    var words: [Word]
    var language: String
    var sourceIdentity: TranscriptSource? = nil

    var isEmpty: Bool { words.isEmpty }
    var text: String { words.map(\.text).joined(separator: " ") }

    /// Stretches of talking: words closer than `gap` seconds run together.
    func speech(gap: Double = 0.45) -> [(start: Double, end: Double)] {
        var out: [(Double, Double)] = []
        for w in words {
            if let last = out.last, w.start - last.1 < gap {
                out[out.count - 1].1 = max(last.1, w.end)
            } else {
                out.append((w.start, w.end))
            }
        }
        return out.map { (start: $0.0, end: $0.1) }
    }

    /// Sentences (or runs of talking, if there's no punctuation), with their times.
    func sentences(gap: Double = 0.8) -> [(start: Double, end: Double, text: String)] {
        var out: [(Double, Double, [String])] = []
        for w in words {
            let ends = out.last?.2.last.map { $0.hasSuffix(".") || $0.hasSuffix("?") || $0.hasSuffix("!") } ?? true
            if let last = out.last, !ends, w.start - last.1 < gap {
                out[out.count - 1].1 = w.end
                out[out.count - 1].2.append(w.text)
            } else {
                out.append((w.start, w.end, [w.text]))
            }
        }
        return out.map { (start: $0.0, end: $0.1, text: $0.2.joined(separator: " ")) }
    }

    /// Whether they say these words, in this order (case and punctuation aside). With `typing`, the last
    /// word can be the start of one ("gu" finds "guys"), for searching as it's typed.
    func says(_ phrase: String, typing: Bool = false) -> Bool {
        let want = Self.tokens(phrase)
        guard !want.isEmpty else { return false }
        let have = Self.tokens(text)
        guard have.count >= want.count else { return false }
        for i in 0...(have.count - want.count) {
            let run = have[i..<(i + want.count)]
            let whole = zip(run.dropLast(), want.dropLast()).allSatisfy { $0 == $1 }
            let last = typing ? run.last!.hasPrefix(want.last!) : run.last! == want.last!
            if whole && last { return true }
        }
        return false
    }

    /// A few words either side of where they say this, for showing why a clip matched:
    /// ("okay", "guys,", "we're on the way…").
    func snippet(_ phrase: String, typing: Bool = false) -> (before: String, match: String, after: String)? {
        let want = Self.tokens(phrase)
        guard !want.isEmpty, words.count >= want.count else { return nil }
        let have = words.map { Self.tokens($0.text).first ?? "" }
        for i in 0...(words.count - want.count) {
            let run = have[i..<(i + want.count)]
            let whole = zip(run.dropLast(), want.dropLast()).allSatisfy { $0 == $1 }
            let last = typing ? run.last!.hasPrefix(want.last!) : run.last! == want.last!
            guard whole && last else { continue }
            let from = max(0, i - 3), to = min(words.count, i + want.count + 4)
            let before = words[from..<i].map(\.text).joined(separator: " ")
            let match = words[i..<(i + want.count)].map(\.text).joined(separator: " ")
            let after = words[(i + want.count)..<to].map(\.text).joined(separator: " ")
            return ((from > 0 ? "…" : "") + before, match, after + (to < words.count ? "…" : ""))
        }
        return nil
    }

    /// Every place they say these words, with their times in the file and a few words around.
    func occurrences(_ phrase: String) -> [(start: Double, end: Double, context: String)] {
        let want = Self.tokens(phrase)
        guard !want.isEmpty, words.count >= want.count else { return [] }
        let have = words.map { Self.tokens($0.text).first ?? "" }
        var out: [(Double, Double, String)] = []
        for i in 0...(words.count - want.count) where Array(have[i..<(i + want.count)]) == want {
            let from = max(0, i - 4), to = min(words.count, i + want.count + 5)
            out.append((words[i].start, words[i + want.count - 1].end, words[from..<to].map(\.text).joined(separator: " ")))
        }
        return out.map { (start: $0.0, end: $0.1, context: $0.2) }
    }

    static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }
}

/// Transcripts for the library: made in the background, one file at a time, and kept on disk by file.
@MainActor
final class Transcripts: ObservableObject {
    static let shared = Transcripts()

    enum State: Equatable {
        /// `unsupported`: the speech language (Settings › General, or the Mac's) can't be heard on this Mac.
        case waiting, working, ready, failed, unsupported
    }

    /// The speech language Settings › General picked ("" for Automatic: the Mac's own).
    nonisolated static let languageKey = "speechLanguage"
    nonisolated static var chosenLanguage: String { UserDefaults.standard.string(forKey: languageKey) ?? "" }

    /// The language transcripts are being made in (its identifier), once worked out; saved transcripts in another
    /// are made again.
    private(set) var currentLanguage: String?
    /// The language's name when it can't be heard on this Mac (Vietnamese, say), for saying so.
    @Published private(set) var unsupportedLanguage: String?

    private init() {
        Task { await self.resolveLanguage() }
    }

    private func resolveLanguage() async {
        let r = await Self.resolve()
        currentLanguage = r.locale?.identifier
        unsupportedLanguage = r.locale == nil ? r.name : nil
    }

    /// The speech language: the one picked in Settings, or the Mac's; nil when this Mac can't hear it.
    nonisolated static func resolve() async -> (locale: Locale?, name: String) {
        let chosen = chosenLanguage
        let target = chosen.isEmpty ? Locale.current : Locale(identifier: chosen)
        let name = Locale.current.localizedString(forLanguageCode: target.language.languageCode?.identifier ?? "") ?? target.identifier
        #if canImport(Speech)
        if #available(macOS 26, *) {
            return (await SpeechTranscriber.supportedLocale(equivalentTo: target), name)
        }
        #endif
        return (nil, name)
    }

    /// The languages this Mac can hear, for Settings.
    nonisolated static func supportedLanguages() async -> [Locale] {
        #if canImport(Speech)
        if #available(macOS 26, *) { return await SpeechTranscriber.supportedLocales }
        #endif
        return []
    }

    /// The speech language was changed in Settings: what was heard in another language is heard again.
    func languageChanged() {
        Task {
            await resolveLanguage()
            let known = Set(made.keys).union(states.keys)
            queue.removeAll()
            if let working { stale.insert(working) }
            made.removeAll()
            identities.removeAll()
            for path in known { states[path] = nil }
            for input in known { make(input.url, audioStreamID: input.stream) }
        }
    }

    /// Raw speech belongs to an audio stream, never to an edit or a project.
    /// The first stream retains the legacy nil identity for old clips.
    struct Input: Hashable, Sendable {
        let url: URL
        let stream: Int32?
        let language: String
    }
    private var firstStreams: [URL:Int32] = [:]
    func registerFirstStream(_ id: Int32?, for url: URL) { firstStreams[url] = id }

    private func input(_ url: URL, _ id: Int32?) -> Input {
        let chosen = Self.chosenLanguage
        let language = (chosen.isEmpty ? Locale.current : Locale(identifier:chosen)).identifier(.bcp47)
        return Input(url:url, stream:id == firstStreams[url] ? nil : id, language:language)
    }
    @Published private(set) var states: [Input: State] = [:]
    private var made: [Input: Transcript] = [:]
    private var identities: [Input: TranscriptSource] = [:]
    private var queue: [Input] = []
    private var working: Input?
    private var waiters: [Input: [UUID: CheckedContinuation<Transcript?, Never>]] = [:]
    /// Being heard from a file that has since changed: thrown away when done, and heard again.
    private var stale = Set<Input>()

    /// A file changed on disk: what was heard in it goes (its saved transcript is named for the old file).
    func forget(_ url: URL) {
        let all = Set(made.keys).union(states.keys).union(identities.keys)
        for key in all where key.url == url { discard(key) }
        firstStreams[url] = nil
    }

    private func discard(_ url: Input) {
        identities[url] = nil
        made[url] = nil
        states[url] = nil
        if working == url { stale.insert(url) }
    }

    /// Speech recognition on this Mac needs macOS 26.
    static var available: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    func transcript(for fileURL: URL, audioStreamID: Int32? = nil) -> Transcript? {
        let url = input(fileURL, audioStreamID)
        return made[url] ?? load(url)
    }

    /// Installs a transcript produced by an external recognizer such as Doubao into the same
    /// cache used by captions, search and MCP planning. The source media remains untouched.
    func install(_ transcript: Transcript, for fileURL: URL, audioStreamID: Int32? = nil) {
        let url = input(fileURL, audioStreamID)
        guard !transcript.words.isEmpty else { return }
        var anchored = transcript
        anchored.words = Transcript.carryingAnchors(transcript.words,from:self.transcript(for:fileURL,audioStreamID:audioStreamID)?.words ?? [])
        made[url] = anchored
        states[url] = .ready
        save(anchored, for: url)
    }

    /// Replaces a cached transcript, including with an empty result. Caption recognition uses this
    /// when one mixed timeline pass proves that a source clip has no speech in its audible range.
    func replace(_ transcript: Transcript, for fileURL: URL, audioStreamID: Int32? = nil) {
        let url = input(fileURL, audioStreamID)
        var anchored = transcript
        anchored.words = Transcript.carryingAnchors(transcript.words,from:self.transcript(for:fileURL,audioStreamID:audioStreamID)?.words ?? [])
        made[url] = anchored
        states[url] = .ready
        save(anchored, for: url)
    }

    func state(for fileURL: URL, audioStreamID: Int32? = nil) -> State? {
        let url = input(fileURL, audioStreamID)
        return made[url] != nil ? .ready : states[url]
    }

    /// Queues a file. `soon` puts it first (Magic is asking for it now).
    func make(_ fileURL: URL, soon: Bool = false, audioStreamID: Int32? = nil) {
        let url = input(fileURL, audioStreamID)
        guard Self.available, made[url] == nil else { return }
        if working == url, stale.contains(url) { states[url] = .waiting; return }
        if let t = load(url) {
            made[url] = t
            states[url] = .ready
            return
        }
        guard working != url else { return }
        if let i = queue.firstIndex(of: url) {
            guard soon else { return }
            queue.remove(at: i)
        }
        if soon { queue.insert(url, at: 0) } else { queue.append(url) }
        states[url] = .waiting
        next()
    }

    func validate(_ fileURL: URL, source: TranscriptSource, audioStreamID: Int32? = nil) {
        let url = input(fileURL, audioStreamID)
        guard identities[url] != source else { return }
        if let old = identities[url], old != source { discard(url) }
        identities[url] = source
        if let t = made[url], !matches(t,url,source) { made[url] = nil }
    }

    private func matches(_ t: Transcript, _ url: Input, _ key: TranscriptSource) -> Bool {
        guard !t.language.isEmpty, Locale(identifier:t.language).identifier(.bcp47) == key.language else { return false }
        if let identity = t.sourceIdentity { return key == identity }
        // A legacy entry is already addressed by path, inode, size and date.
        // Reject a re-stamped in-place rewrite newer than the recognition file.
        var media = stat(), cache = stat()
        guard stat(url.url.path,&media) == 0, stat(readableFile(url).path,&cache) == 0 else { return false }
        return (media.st_ctimespec.tv_sec, media.st_ctimespec.tv_nsec) <=
               (cache.st_mtimespec.tv_sec, cache.st_mtimespec.tv_nsec)
    }

    /// A hit can hydrate search and MCP with the immutable original. Never put
    /// a project's corrections (or a partial mix) into the raw speech cache.
    func reuse(_ draft: TranscriptEdition, for fileURL: URL, language: String, audioStreamID: Int32? = nil) {
        let url = input(fileURL, audioStreamID)
        guard let raw = draft.sheet.original, !raw.isEmpty else { return }
        made[url] = Transcript(words:raw,language:language)
        queue.removeAll { $0 == url }
        states[url] = .ready
        for (_,c) in waiters.removeValue(forKey:url) ?? [:] { c.resume(returning:made[url]) }
    }

    /// Cancellation and deadlines belong to the caller, never the shared job.
    func ready(_ fileURL: URL, limit: Double = 90, soon: Bool = true, audioStreamID: Int32? = nil) async -> Transcript? {
        let url = input(fileURL, audioStreamID)
        if let t = transcript(for:fileURL,audioStreamID:audioStreamID) { return t }
        guard Self.available, states[url] != .failed else { return nil }
        make(fileURL, soon:soon, audioStreamID:audioStreamID)
        if let t = made[url] { return t }
        let ticket = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                waiters[url,default:[:]][ticket] = cont
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(limit * 1e9))
                    self.cancelWait(url,ticket)
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelWait(url,ticket) }
        }
    }

    private func cancelWait(_ path: Input, _ ticket: UUID) {
        waiters[path]?.removeValue(forKey:ticket)?.resume(returning:nil)
        if waiters[path]?.isEmpty == true { waiters[path] = nil }
    }

    private func next() {
        guard working == nil, !queue.isEmpty else { return }
        let url = queue.removeFirst()
        working = url
        states[url] = .working
        let urgent = !(waiters[url]?.isEmpty ?? true)
        Task.detached(priority: urgent ? .utility : .background) {
            if !urgent { await PlaybackGate.waitUntilIdle() }
            let heard = await Self.transcribe(url.url, audioStreamID:url.stream)
            await MainActor.run {
                let t = Transcripts.shared
                t.working = nil
                var result: Transcript?
                switch heard {
                case .heard(let transcript): result = transcript
                case .unsupported(let name):
                    // Not a transcript in the wrong language: none, and said why.
                    t.unsupportedLanguage = name
                    t.states[url] = .unsupported
                    for (_,c) in t.waiters[url] ?? [:] { c.resume(returning: nil) }
                    t.waiters[url] = nil
                    t.next()
                    return
                case .failed: result = nil
                }
                if t.stale.remove(url) != nil {
                    // Heard from the old file; the new one goes to the back of the line.
                    if t.states[url] == .waiting {
                        t.queue.append(url)
                        t.next()
                        return
                    }
                    t.states[url] = nil
                    result = nil
                } else if let result {
                    t.made[url] = result
                    t.states[url] = .ready
                    t.save(result, for: url)
                } else {
                    t.states[url] = .failed
                }
                for (_,c) in t.waiters[url] ?? [:] { c.resume(returning: result) }
                t.waiters[url] = nil
                t.next()
            }
        }
    }

    // MARK: On disk

    nonisolated static var folder: URL {
        if TestRuntime.background, let path = ProcessInfo.processInfo.environment["EDITROOM_TEST_AUDIO_CACHE"] {
            return URL(fileURLWithPath:path,isDirectory:true)
        }
        let dir = TanCut.supportDirectory().appendingPathComponent("Transcripts",isDirectory:true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func file(for url: Input) -> URL {
        let name = ReverseAudio.cacheName(for:url.url, audioStreamID:url.stream)
        return Self.folder.appendingPathComponent(name + ".speech-v2." + url.language + ".json")
    }

    private func readableFile(_ url: Input) -> URL {
        let path = file(for:url)
        guard url.stream == nil, !FileManager.default.fileExists(atPath:path.path) else { return path }
        return Self.folder.appendingPathComponent(ReverseAudio.cacheName(for:url.url) + ".json")
    }

    private func load(_ url: Input) -> Transcript? {
        guard let data = try? Data(contentsOf: readableFile(url)), let t = try? JSONDecoder().decode(Transcript.self, from: data) else { return nil }
        // Heard in another language than the one now set (or the Mac's): heard again.
        if let key = identities[url], !matches(t,url,key) { return nil }
        if !t.language.isEmpty, let now = currentLanguage, Locale(identifier: t.language).identifier(.bcp47) != Locale(identifier: now).identifier(.bcp47) { return nil }
        made[url] = t
        return t
    }

    private func save(_ t: Transcript, for url: Input) {
        var stored = t
        stored.sourceIdentity = identities[url]
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: file(for: url), options: .atomic) }
    }

    // MARK: Listening

    enum Heard { case heard(Transcript), unsupported(String), failed }

    /// Every word in the file's sound, with its time, in the speech language. Empty if nothing's said.
    nonisolated static func transcribe(_ url: URL, audioStreamID: Int32? = nil) async -> Heard {
        #if canImport(Speech)
        if #available(macOS 26, *) {
            let language = await resolve()
            guard let locale = language.locale else { return .unsupported(language.name) }
            return (try? await SpeechReader.read(url, locale:locale, audioStreamID:audioStreamID)).flatMap { .heard($0) } ?? .failed
        }
        #endif
        return .failed
    }
}

#if canImport(Speech)
@available(macOS 26, *)
private enum SpeechReader {
    static func read(_ url: URL, locale: Locale, audioStreamID: Int32?) async throws -> Transcript? {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first(where: { audioStreamID == nil || $0.trackID == audioStreamID }) else {
            if audioStreamID != nil { return nil }
            return Transcript(words: [], language: "")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        // The language's model, once per Mac.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        guard let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let format = AVAudioFormat(commonFormat: best.commonFormat, sampleRate: best.sampleRate,
                                         channels: best.channelCount, interleaved: true) else { return nil }

        // The file's sound, decoded to what the recogniser wants.
        let reader = try AVAssetReader(asset: asset)
        let isFloat = format.commonFormat == .pcmFormatFloat32
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: isFloat ? 32 : 16,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collect = Task { () -> [Transcript.Word] in
            var words: [Transcript.Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let text = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    words.append(Transcript.Word(start: range.start.seconds, end: range.end.seconds, text: text))
                }
            }
            return words
        }
        try await analyzer.start(inputSequence: inputs)
        let stall = StallGuard(reader)
        defer { stall.stop() }
        while let sample = output.copyNextSampleBuffer() {
            stall.tick()
            if let buffer = pcm(sample, format: format) { feed.yield(AnalyzerInput(buffer: buffer)) }
        }
        feed.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let words = try await collect.value.sorted { $0.start < $1.start }
        return Transcript(words: words, language: locale.identifier)
    }

    /// A decoded chunk of sound as the buffer the recogniser reads.
    private static func pcm(_ sample: CMSampleBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}
#endif
