import AVFoundation
import Darwin
import AppKit
import UniformTypeIdentifiers
import ImageIO
import Accelerate
import Combine

struct MediaAudioStream: Identifiable, Hashable, Sendable {
    let id: Int32
    let language: String?
    let channels: Int
}

/// Loaded AVFoundation objects for one imported file.
final class MediaRuntime: @unchecked Sendable {
    let asset: AVURLAsset
    var videoTrack: AVAssetTrack?
    var audioTrack: AVAssetTrack?
    private(set) var audioStreams: [MediaAudioStream] = []
    private var alternateAudio: [Int32: MediaRuntime] = [:]

    /// The nil selection always resolves to the first decodable track, including for older clips.
    func audioRuntime(_ id: Int32?) -> MediaRuntime? {
        guard let audioTrack else { return nil }
        guard let id, id != audioTrack.trackID else { return self }
        return alternateAudio[id]
    }

    fileprivate func addAudio(_ track: AVAssetTrack, range: CMTimeRange, rate: Double, language: String?, channels: Int) {
        let runtime = audioTrack == nil ? self : MediaRuntime(asset: asset)
        runtime.audioTrack = track
        runtime.audioRange = range
        runtime.audioRate = rate
        if runtime !== self { alternateAudio[track.trackID] = runtime }
        audioStreams.append(MediaAudioStream(id: track.trackID, language: language, channels: channels))
    }
    var videoRange = CMTimeRange.zero
    var audioRange = CMTimeRange.zero
    /// The sound's sample rate (0 unknown), for playing it back without resampling.
    var audioRate = 0.0
    var orientation = CGImagePropertyOrientation.up
    var naturalSize = CGSize.zero
    /// How the picture is encoded: standard, HDR or Log.
    var sourceColor = SourceColor.standard
    /// How a clip of this file is read: an Apple Log clip whose .cube look is made for Log keeps its Log image.
    func color(for clip: Clip) -> SourceColor { sourceColor.isLog && clip.grade?.keepsLog == true ? .standard : sourceColor }
    /// Transparent footage must keep its alpha and the video layers underneath it.
    var hasAlpha = false
    /// The file's sound played backwards, once it's been made.
    var reversedAudio: (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)?
    /// Its sound split for Voice Isolation (the voice, everything else), once it's been made.
    var enhancedAudio: [(asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)]?
    /// Frames for playing the picture backwards.
    lazy var reverseFrames: ReverseFrames? = videoTrack.map {
        ReverseFrames(asset: asset, track: $0, naturalSize: naturalSize, tenBit: !sourceColor.isStandard,
                      readSettings: sourceColor.readSettings)
    }
    /// HDR clips' frames kept in HDR (HLG, Rec.2020), for an HDR project playing them backwards. PQ is
    /// converted to HLG as it's read, so an HDR project has one kind of HDR.
    lazy var hdrFrames: ReverseFrames? = videoTrack.flatMap { track in
        sourceColor == .hlg || sourceColor == .pq
            ? ReverseFrames(asset: asset, track: track, naturalSize: naturalSize, tenBit: true, readSettings: SourceColor.hlgReadSettings)
            : nil
    }
    var generator: FrameGrabber?
    /// Filmstrip frames of an Apple Log file as its original Log image, for a clip whose look is made for Log.
    lazy var logGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 320, height: 120),
                                                        tolerance: CMTime(value: 1, timescale: 4), keepLog: true)
    /// Two independent readers let a fast swipe request the next position
    /// while a long-GOP file is still decoding the previous one.
    lazy var viewerGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 1920, height: 1920), tolerance: .zero)
    lazy var secondViewerGenerator: FrameGrabber = makeGenerator(maximumSize: CGSize(width: 1920, height: 1920), tolerance: .zero)

    init(asset: AVURLAsset) { self.asset = asset }

    /// A frame grabber for this file. HDR and Log frames are converted the same way as in playback,
    /// so library tiles, filmstrips and hover previews look like the timeline.
    func makeGenerator(maximumSize: CGSize, tolerance: CMTime? = nil, keepLog: Bool = false) -> FrameGrabber {
        if !sourceColor.isStandard, let track = videoTrack {
            return ColorFrameGrabber(asset: asset, track: track, naturalSize: naturalSize, orientation: orientation,
                                     color: keepLog && sourceColor.isLog ? .standard : sourceColor, maximumSize: maximumSize)
        }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = maximumSize
        if let tolerance {
            gen.requestedTimeToleranceBefore = tolerance
            gen.requestedTimeToleranceAfter = tolerance
        }
        return gen
    }
}

struct Waveform {
    let peaksPerSecond: Double
    /// Loudest of all channels, for drawing.
    let peaks: [Float]
    /// The first two channels on their own, for left and right meters (the same for mono).
    let left: [Float]
    let right: [Float]
    /// Average loudness (RMS) of each stretch, for drawing: shows the shape of dense music
    /// better than the very top of each peak.
    let rms: [Float]
}

struct ThumbKey: Hashable {
    let asset: UUID
    let ms: Int
    var keepLog = false
}

@MainActor
final class MediaStore: ObservableObject {
    private let audioCacheDirectory: URL?
    private let warmImportedMedia: Bool

    init(audioCacheDirectory: URL? = nil, warmImportedMedia: Bool = true) {
        self.audioCacheDirectory = audioCacheDirectory
        self.warmImportedMedia = warmImportedMedia
    }

    var onTranscriptSource: ((MediaAsset, MediaRuntime, Bool) -> Void)?
    private(set) var runtimes: [UUID: MediaRuntime] = [:]
    @Published private(set) var posters: [UUID: NSImage] = [:]
    private(set) var waveforms: [UUID: Waveform] = [:]
    private var thumbs: [ThumbKey: CGImage] = [:]
    private var pendingThumbs = Set<ThumbKey>()
    private var stills: [UUID: CGImage] = [:]
    private struct AudioKey: Hashable {
        let asset: UUID
        let stream: Int32
    }

    private var streamWaveforms: [AudioKey: Waveform] = [:]
    private var waveformJobs = Set<AudioKey>()
    private var reversedWaveforms: [AudioKey: Waveform] = [:]
    private var reverseJobs: [AudioKey: Task<Void, Never>] = [:]
    private var enhanceJobs: [AudioKey: Task<Void, Never>] = [:]
    /// Files whose sound is being split for Voice Isolation, and how far along (0...1).
    @Published private(set) var enhanceProgress: [UUID: Double] = [:]
    /// Called when a file's enhanced sound is ready, so the timeline can be rebuilt with it.
    var onEnhanceReady: (() -> Void)?
    /// Timestamped frames shared by the media viewer and timeline.
    let scrubCache = ScrubCache()
    /// Called when a file's reversed sound is ready, so the timeline can be rebuilt with it.
    var onReverseReady: (() -> Void)?

    /// Called (coalesced) when thumbnails or waveforms arrive so the timeline can redraw.
    var onVisualUpdate: (() -> Void)?
    var onSourceStripUpdate: (() -> Void)?
    let inlineVisualUpdates = PassthroughSubject<Void,Never>()
    private var visualUpdateScheduled = false

    private func notifyVisual() {
        guard !visualUpdateScheduled else { return }
        visualUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.visualUpdateScheduled = false
                self?.onVisualUpdate?()
                self?.onSourceStripUpdate?()
                self?.inlineVisualUpdates.send()
            }
        }
    }

    // MARK: Import

    /// Probes a file and returns a library asset, converting through ffmpeg when AVFoundation can't read it.
    /// Pass `replacing` to point an existing library item at a new file: it keeps its identity and
    /// name, so every clip made from it follows. The new file must be the same kind of media.
    func importFile(_ url: URL, replacing old: MediaAsset? = nil) async -> MediaAsset? {
        let name = old?.name ?? url.deletingPathExtension().lastPathComponent
        let id = old?.id ?? UUID()
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()), type.conforms(to: .image) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
            var w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            var h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            if let o = props[kCGImagePropertyOrientation] as? UInt32, o >= 5 { swap(&w, &h) }
            guard w > 0, h > 0 else { return nil }
            if let old, old.kind != .image { return nil }
            let asset = MediaAsset(id: id, path: url.path, name: name, kind: .image, duration: 0, width: w, height: h, fps: 0, hasAudio: false)
            forget(id)
            loadStill(asset)
            return asset
        }

        var playable: String?
        var probed = await Self.probe(url)
        if probed == nil, let converted = await FFmpeg.makePlayable(url) {
            probed = await Self.probe(converted)
            playable = converted.path
        }
        guard let (rt, info) = probed else { return nil }
        if let old, old.kind != (rt.videoTrack != nil ? .video : .audio) { return nil }
        forget(id)
        let asset = MediaAsset(id: id, path: url.path, playablePath: playable, name: name,
                               kind: rt.videoTrack != nil ? .video : .audio,
                               duration: info.duration, width: info.width, height: info.height,
                               fps: info.fps, hasAudio: rt.audioTrack != nil,
                               audioStreamID: old == nil ? rt.audioStreams.first?.id : old?.audioStreamID)
        adopt(rt, for: asset, importing:old == nil)
        return asset
    }

    /// Re-attaches runtimes for assets coming from a saved project. When a converted copy has gone
    /// but its original is still there, the original is converted again; the new copies' paths are
    /// returned by asset id so the project can be updated.
    /// Files a project just opened is still loading: not drawn as missing until they turn out to be.
    private(set) var opening = Set<UUID>()

    /// A project's files about to load (marked before its first frame is drawn).
    func expect(_ assets: [MediaAsset]) {
        for a in assets where isOffline(a) { opening.insert(a.id) }
    }

    /// Whether to show a file as missing: not loaded, and not still loading.
    func looksOffline(_ asset: MediaAsset) -> Bool {
        isOffline(asset) && !opening.contains(asset.id)
    }

    /// Done loading a file, found or not: it's shown as it is.
    private func opened(_ id: UUID) {
        guard opening.remove(id) != nil else { return }
        notifyVisual()
    }

    func restore(_ assets: [MediaAsset]) async -> [UUID: String] {
        var reconverted: [UUID: String] = [:]
        expect(assets)
        var pending: [MediaAsset] = []
        for a in assets where runtimes[a.id] == nil {
            if a.kind == .image { loadStill(a) } else { pending.append(a) }
        }
        guard !pending.isEmpty else { return reconverted }
        // Probe media concurrently (bounded to 4 in flight) so large projects open much faster without thrashing disk.
        let concurrency = 4
        await withTaskGroup(of: (MediaAsset, MediaRuntime?, String?).self) { group in
            var next = 0
            func enqueue(_ a: MediaAsset) {
                group.addTask {
                    var asset = a
                    var converted: String?
                    var stale = false
                    if let playable = asset.playablePath, FileManager.default.fileExists(atPath: asset.path) {
                        stale = FileManager.default.fileExists(atPath: playable) ? !(await FFmpeg.soundPlays(URL(fileURLWithPath: playable))) : true
                    }
                    if stale, let again = await FFmpeg.makePlayable(URL(fileURLWithPath: asset.path)) {
                        asset.playablePath = again.path
                        converted = again.path
                    }
                    guard FileManager.default.fileExists(atPath: asset.url.path),
                          let (rt, _) = await Self.probe(asset.url) else { return (asset, nil, converted) }
                    return (asset, rt, converted)
                }
            }
            while next < min(concurrency, pending.count) {
                enqueue(pending[next])
                next += 1
            }
            for await (asset, rt, converted) in group {
                if let converted { reconverted[asset.id] = converted }
                if let rt { adopt(rt, for: asset) }
                opened(asset.id)
                if next < pending.count {
                    enqueue(pending[next])
                    next += 1
                }
            }
        }
        return reconverted
    }

    func isOffline(_ asset: MediaAsset) -> Bool {
        asset.kind == .image ? stills[asset.id] == nil : runtimes[asset.id] == nil
    }

    private var tagURLs: [UUID: URL] = [:]

    // MARK: Files changed on disk

    /// A file as it was when it was opened: its size and when it was last changed.
    struct FileStamp: Codable, Equatable {
        let size: Int64
        let seconds: Int
        let nanos: Int
        let device: dev_t
        let number: ino_t

        init?(_ path: String) {
            // A Foundation attributes dictionary also requests extended attributes.
            // That call can block on a Finder-launched app's pending access prompt.
            // Use just the stat fields that identify the actual file being played.
            var s = stat()
            guard !path.utf8.contains(0),
                  path.withCString({ fstatat(AT_FDCWD, $0, &s, 0) }) == 0 else { return nil }
            size = s.st_size
            seconds = s.st_mtimespec.tv_sec
            nanos = s.st_mtimespec.tv_nsec
            number = s.st_ino
            device = s.st_dev
        }
    }
    private var stamps: [UUID: FileStamp] = [:]
    /// Snapshots of media the player has actually opened. Searching the transcript
    /// must never initiate filesystem reads for the rest of a shared media pool.
    private(set) var playbackStamps: [UUID: FileStamp] = [:]

    /// Items whose file is different now from when it was opened (saved over, re-exported), with how
    /// it is now. A file that's gone is offline instead, not changed.
    func changedOnDisk(_ assets: [MediaAsset]) -> [UUID: FileStamp] {
        var changed: [UUID: FileStamp] = [:]
        for a in assets {
            guard let was = stamps[a.id], let now = FileStamp(a.path), now != was else { continue }
            changed[a.id] = now
        }
        return changed
    }

    /// Opens an item's file again, as it is on disk now: its picture, sound, length and everything made
    /// from it (thumbnails, waveform, scrub frames, what's seen and said in it) come from the new file.
    /// Returns the item as the new file describes it, keeping its identity and name.
    func reload(_ asset: MediaAsset) async -> MediaAsset? {
        let original = URL(fileURLWithPath: asset.path)
        for url in Set([original, asset.url]) {
            SceneTagStore.shared.forget(url)
            Transcripts.shared.forget(url)
            AnalysisWarmer.shared.forget(url)
        }
        // A converted copy is made again from the new original (named for it, so it's a new copy).
        guard let fresh = await importFile(original, replacing: asset) else { return nil }
        notifyVisual()
        return fresh
    }

    /// What a library item shows ("pool", "beach"), once it's been seen.
    func sceneTags(_ id: UUID) -> SceneTags? { tagURLs[id].flatMap { SceneTagStore.shared.tags(for: $0) } }

    /// The file a library item's sound is read from (its converted copy, if it has one).
    func soundURL(_ id: UUID, audioStreamID: Int32? = nil) -> URL? {
        runtimes[id]?.audioRuntime(audioStreamID)?.asset.url
    }

    /// What's said in a library item, if it's been heard yet.
    func transcript(_ id: UUID, audioStreamID: Int32? = nil) -> Transcript? {
        soundURL(id, audioStreamID: audioStreamID).flatMap { Transcripts.shared.transcript(for: $0, audioStreamID: audioStreamID) }
    }

    func forget(_ id: UUID) {
        runtimes[id] = nil
        posters[id] = nil
        waveforms[id] = nil
        streamWaveforms = streamWaveforms.filter { $0.key.asset != id }
        reversedWaveforms = reversedWaveforms.filter { $0.key.asset != id }
        stills[id] = nil
        thumbs = thumbs.filter { $0.key.asset != id }
        pendingThumbs = pendingThumbs.filter { $0.asset != id }
        waveformJobs = waveformJobs.filter { $0.asset != id }
        for (key, task) in reverseJobs where key.asset == id {
            task.cancel()
            reverseJobs[key] = nil
        }
        for (key, task) in enhanceJobs where key.asset == id {
            task.cancel()
            enhanceJobs[key] = nil
        }
        enhanceProgress[id] = nil
        stamps[id] = nil
        playbackStamps[id] = nil
        scrubCache.forget(id)
    }

    private func adopt(_ rt: MediaRuntime, for asset: MediaAsset, importing: Bool = false) {
        runtimes[asset.id] = rt
        Transcripts.shared.registerFirstStream(rt.audioTrack?.trackID, for: rt.asset.url)
        if !warmImportedMedia || CommandLine.arguments.contains("--interview-probe") { return }
        stamps[asset.id] = FileStamp(asset.path)
        playbackStamps[asset.id] = asset.playablePath == nil ? stamps[asset.id] : FileStamp(rt.asset.url.path)
        if rt.videoTrack != nil {
            // Within a quarter second of each tile's time: with no tolerance AVFoundation hands back the
            // nearest keyframe, and in a file with few of them every tile showed the same picture.
            let gen = rt.makeGenerator(maximumSize: CGSize(width: 320, height: 120), tolerance: CMTime(value: 1, timescale: 4))
            rt.generator = gen
            makePoster(asset, rt)
            tagURLs[asset.id] = rt.asset.url
            if rt.sourceColor.isStandard { scrubCache.register(asset.id, url: rt.asset.url, duration: asset.duration) }
            // The background work (all of it reading the file) waits a moment, so the poster and the
            // timeline's frames, which someone is looking at, come first.
            later {
                // What it shows, for Media search and Magic: once, in the background.
                SceneTagStore.shared.make(rt.asset.url, isVideo: true, duration: asset.duration)
                // Its best moments, as Magic scores them: ready before Magic needs them.
                AnalysisWarmer.shared.warm(asset.url, kind: asset.kind, song: false)
            }
        }
        if rt.audioTrack != nil {
            _ = waveform(asset.id, audioStreamID: nil)
            if let stream = asset.audioStreamID { _ = waveform(asset.id, audioStreamID: stream) }
            // A song (sound only, 8 seconds or more): its tempo and beats, ready for Magic.
            if rt.videoTrack == nil, asset.duration >= 8 { AnalysisWarmer.shared.warm(asset.url, kind: asset.kind, song: true) }
            // What's said in it, for Magic and Media search: made once, in the background.
            if let onTranscriptSource, !TestRuntime.silent {
                onTranscriptSource(asset,rt,importing)
            } else {
                if !CommandLine.arguments.contains("--local-check64") { later { Transcripts.shared.make(rt.asset.url, audioStreamID: asset.audioStreamID) } }
            }
        }
    }

    /// Background work on a newly opened file, a few seconds on.
    private func later(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MainActor.assumeIsolated { work() } }
    }

    struct ProbeInfo {
        var duration = 0.0, width = 0, height = 0, fps = 0.0
    }

    nonisolated static func probe(_ url: URL) async -> (MediaRuntime, ProbeInfo)? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let (tracks, playable) = try? await asset.load(.tracks, .isPlayable), playable else { return nil }
        let rt = MediaRuntime(asset: asset)
        var info = ProbeInfo()
        var audioEnd = 0.0
        for t in tracks {
            if t.mediaType == .video, rt.videoTrack == nil {
                guard let (decodable, size, tf, rate, range) = try? await t.load(.isDecodable, .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange),
                      decodable, size.width > 0, range.duration.seconds > 0 else { continue }
                rt.videoTrack = t
                rt.videoRange = range
                rt.naturalSize = size
                let rect = CGRect(origin: .zero, size: size).applying(tf)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
                info.fps = Double(rate)
                rt.orientation = orientation(for: tf)
                rt.sourceColor = SourceColor.of(t)
                rt.hasAlpha = t.hasMediaCharacteristic(.containsAlphaChannel)
            } else if t.mediaType == .audio {
                guard let (decodable, range, scale) = try? await t.load(.isDecodable, .timeRange, .naturalTimeScale),
                      decodable, range.duration.seconds > 0 else { continue }
                let formats = (try? await t.load(.formatDescriptions)) ?? []
                let format = formats.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
                let extended = try? await t.load(.extendedLanguageTag)
                let legacy = try? await t.load(.languageCode)
                let language = [extended, legacy].compactMap { $0 }.first {
                    !$0.isEmpty && $0.lowercased() != "und"
                }
                rt.addAudio(t, range: range, rate: format?.mSampleRate ?? Double(scale), language: language,
                            channels: Int(format?.mChannelsPerFrame ?? 0))
                audioEnd = max(audioEnd, range.end.seconds)
            }
        }
        guard rt.videoTrack != nil || rt.audioTrack != nil else { return nil }
        // A file whose video stream can't be decoded should go through conversion rather than import as audio.
        if rt.videoTrack == nil, tracks.contains(where: { $0.mediaType == .video }) { return nil }
        info.duration = rt.videoTrack == nil ? audioEnd : rt.videoRange.end.seconds
        guard info.duration.isFinite, info.duration > 0 else { return nil }
        return (rt, info)
    }

    nonisolated static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        if abs(t.a) < 0.5 {
            return t.b > 0 ? .right : .left
        }
        return t.a < 0 ? .down : .up
    }

    // MARK: Posters & stills

    /// The Media tile's picture. A frame that doesn't come (the file busy, a slow drive) is asked for
    /// again a few times, a little later each time, rather than leaving the tile blank.
    private func makePoster(_ asset: MediaAsset, _ rt: MediaRuntime, attempt: Int = 0) {
        let gen = rt.makeGenerator(maximumSize: CGSize(width: 480, height: 480))
        let t = CMTime(seconds: min(1, asset.duration * 0.1), preferredTimescale: 600)
        let id = asset.id
        gen.generateCGImageAsynchronously(for: t) { [weak self] cg, _, _ in
            Task { @MainActor in
                guard let self, self.runtimes[id] === rt else { return }
                if let cg {
                    self.posters[id] = NSImage(cgImage: cg, size: .zero)
                } else if attempt < 5 {
                    try? await Task.sleep(nanoseconds: UInt64(0.5 * pow(2, Double(attempt)) * 1e9))
                    self.makePoster(asset, rt, attempt: attempt + 1)
                }
            }
        }
    }

    private func loadStill(_ asset: MediaAsset) {
        let url = asset.url
        let id = asset.id
        stamps[id] = FileStamp(asset.path)
        tagURLs[id] = url
        SceneTagStore.shared.make(url, isVideo: false, duration: 0)
        AnalysisWarmer.shared.warm(url, kind: .image, song: false)
        Task.detached(priority: .userInitiated) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 3840,
            ]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
                await MainActor.run { [weak self] in self?.opened(id) }
                return
            }
            await MainActor.run { [weak self] in
                self?.stills[id] = cg
                self?.playbackStamps[id] = self?.stamps[id]
                self?.posters[id] = NSImage(cgImage: cg, size: .zero)
                self?.onStillLoaded?()
                self?.opening.remove(id)
                self?.notifyVisual()
            }
        }
    }

    var onStillLoaded: (() -> Void)?

    func still(_ id: UUID?) -> CGImage? {
        guard let id else { return nil }
        return stills[id]
    }

    // MARK: Timeline thumbnails

    /// Returns a cached filmstrip thumbnail, kicking off generation when missing.
    func thumbnail(asset id: UUID, time: Double, keepLog: Bool = false) -> CGImage? {
        let key = ThumbKey(asset: id, ms: Int((time * 1000).rounded()), keepLog: keepLog)
        if let img = thumbs[key] { return img }
        guard !pendingThumbs.contains(key), let rt = runtimes[id], let gen = keepLog ? rt.logGenerator : rt.generator else { return nil }
        pendingThumbs.insert(key)
        gen.generateCGImageAsynchronously(for: CMTime(seconds: time, preferredTimescale: 600)) { [weak self] cg, _, _ in
            Task { @MainActor in
                // (Not from a file that has since been opened again.)
                guard let self, self.runtimes[id] === rt else { return }
                self.pendingThumbs.remove(key)
                guard let cg else { return }
                if self.thumbs.count > 1500 { self.thumbs.removeAll() }
                self.thumbs[key] = cg
                self.notifyVisual()
            }
        }
        return nil
    }

    /// A timeline thumbnail only if it's already made (asks for nothing).
    func cachedThumbnail(asset id: UUID, time: Double, keepLog: Bool = false) -> CGImage? {
        thumbs[ThumbKey(asset: id, ms: Int((time * 1000).rounded()), keepLog: keepLog)]
    }

    /// Always finish a request, including when the file changes or a decode is cancelled.
    /// Otherwise the hover queue would never request the next position.
    func viewerFrame(asset id: UUID, time: Double, secondReader: Bool = false, completion: @escaping @MainActor (CGImage?) -> Void) {
        guard let rt = runtimes[id], rt.videoTrack != nil else { return completion(nil) }
        let gen = secondReader ? rt.secondViewerGenerator : rt.viewerGenerator
        gen.cancelAllCGImageGeneration()
        let range = rt.videoRange
        let t = max(range.start.seconds, min(time, range.end.seconds - 1 / Double(CompositionBuilder.timescale)))
        gen.generateCGImageAsynchronously(for: CompositionBuilder.time(t)) { [weak self, weak rt] cg, _, _ in
            Task { @MainActor in
                guard let rt, self?.runtimes[id] === rt, let cg else { return completion(nil) }
                // Match playback's Rec.709 tag rather than CoreMedia's lighter interpretation.
                let shown = (cg.colorSpace?.name as String?) == "kCGColorSpaceCoreMedia709" ? (cg.copy(colorSpace: Self.rec709) ?? cg) : cg
                completion(shown)
            }
        }
    }

    nonisolated static let rec709 = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    /// Resolve a clip's stream before reading it. Asset defaults are only used on new placements.
    func audioRuntime(_ clip: Clip) -> MediaRuntime? {
        clip.assetID.flatMap { runtimes[$0]?.audioRuntime(clip.audioStreamID) }
    }

    /// An explicitly selected stream can disappear after relinking even when its picture is online.
    func missingAudioStream(in project: Project) -> Clip? {
        project.clips.first { clip in
            guard clip.kind == .audio, clip.playsSource, clip.audioStreamID != nil,
                  let track = project.track(clip.trackID), project.isAudible(track) else { return false }
            return audioRuntime(clip) == nil
        }
    }

    private func audioSelection(_ id: UUID, _ stream: Int32?) -> (AudioKey, MediaRuntime)? {
        guard let rt = runtimes[id]?.audioRuntime(stream), let track = rt.audioTrack else { return nil }
        return (AudioKey(asset: id, stream: track.trackID), rt)
    }

    // MARK: Reversed sound

    /// A file's reversed sound, if it's ready. If it isn't, it starts being made.
    func reversedAudio(_ id: UUID, audioStreamID: Int32? = nil) -> (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)? {
        if let r = runtimes[id]?.audioRuntime(audioStreamID)?.reversedAudio { return r }
        _ = prepareReversedAudio(id, audioStreamID: audioStreamID)
        return nil
    }

    @discardableResult
    func prepareReversedAudio(_ id: UUID, audioStreamID: Int32? = nil) -> Task<Void, Never>? {
        guard let (key, rt) = audioSelection(id, audioStreamID), rt.reversedAudio == nil, let track = rt.audioTrack else { return nil }
        if let job = reverseJobs[key] { return job }
        let asset = rt.asset
        let out = ReverseAudio.cacheURL(for: asset.url, audioStreamID: key.stream, directory: audioCacheDirectory)
        let job = Task { [weak self] in
            let ready: Bool = await Task.detached(priority: .userInitiated) {
                if FileManager.default.fileExists(atPath: out.path) { return true }
                do { try ReverseAudio.render(asset: asset, track: track, to: out); return true } catch { return false }
            }.value
            let file = AVURLAsset(url: out, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            var loaded: (AVAssetTrack, CMTimeRange)?
            if ready, let t = try? await file.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { loaded = (t, r) }
            guard !Task.isCancelled, let self, self.runtimes[id]?.audioRuntime(key.stream) === rt else { return }
            self.reverseJobs[key] = nil
            if let (t, r) = loaded {
                rt.reversedAudio = (file, t, r)
                self.onReverseReady?()
            }
        }
        reverseJobs[key] = job
        return job
    }

    // MARK: Enhanced sound

    /// A file's sound split for Voice Isolation (the voice, everything else), if it's ready.
    func enhancedAudio(_ id: UUID, audioStreamID: Int32? = nil) -> [(asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)]? {
        if let e = runtimes[id]?.audioRuntime(audioStreamID)?.enhancedAudio { return e }
        _ = prepareEnhancedAudio(id, audioStreamID: audioStreamID)
        return nil
    }

    @discardableResult
    func prepareEnhancedAudio(_ id: UUID, audioStreamID: Int32? = nil) -> Task<Void, Never>? {
        guard let (key, rt) = audioSelection(id, audioStreamID), rt.enhancedAudio == nil, let track = rt.audioTrack else { return nil }
        if let job = enhanceJobs[key] { return job }
        let asset = rt.asset
        let stems = AudioEnhancer.stems(for: asset.url, audioStreamID: key.stream)
        if !AudioEnhancer.ready(stems) { enhanceProgress[id] = 0 }
        let job = Task { [weak self] in
            let ready: Bool = await Task.detached(priority: .userInitiated) {
                if AudioEnhancer.ready(stems) { return true }
                do {
                    var last = 0.0
                    try AudioEnhancer.render(asset: asset, track: track, to: stems) { p in
                        guard p - last >= 0.01 || p >= 1 else { return }
                        last = p
                        Task { @MainActor [weak self] in
                            guard let self, self.enhanceJobs[key] != nil, self.runtimes[id]?.audioRuntime(key.stream) === rt else { return }
                            self.enhanceProgress[id] = p
                        }
                    }
                    return true
                } catch { return false }
            }.value
            // Each file is retained for as long as its track can be read.
            var loaded: [(asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)] = []
            if ready {
                for url in [stems.voice, stems.rest] {
                    let file = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                    if let t = try? await file.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange) { loaded.append((file, t, r)) }
                }
            }
            guard !Task.isCancelled, let self, self.runtimes[id]?.audioRuntime(key.stream) === rt else { return }
            self.enhanceJobs[key] = nil
            if !self.enhanceJobs.keys.contains(where: { $0.asset == id }) { self.enhanceProgress[id] = nil }
            if loaded.count == 2 {
                rt.enhancedAudio = loaded
                self.onEnhanceReady?()
            }
        }
        enhanceJobs[key] = job
        return job
    }

    /// Waits until each audible clip's selected stream has been enhanced.
    func prepareEnhancedAudio(for project: Project) async {
        for clip in project.clips where Self.enhances(clip, in: project) {
            if let id = clip.assetID { await prepareEnhancedAudio(id, audioStreamID: clip.audioStreamID)?.value }
        }
    }

    func needsEnhancedAudio(_ project: Project) -> Bool {
        project.clips.contains { clip in
            guard Self.enhances(clip, in: project), let rt = audioRuntime(clip) else { return false }
            return rt.enhancedAudio == nil
        }
    }

    private static func enhances(_ clip: Clip, in project: Project) -> Bool {
        guard clip.kind == .audio, !clip.playsBackwards, clip.voiceIsolation?.on == true,
              let track = project.track(clip.trackID) else { return false }
        return project.isAudible(track)
    }

    /// Waits until each audible clip's selected stream has been reversed.
    func prepareReversedAudio(for project: Project) async {
        for clip in project.clips where Self.reverses(clip, in: project) {
            if let id = clip.assetID { await prepareReversedAudio(id, audioStreamID: clip.audioStreamID)?.value }
        }
    }

    func needsReversedAudio(_ project: Project) -> Bool {
        project.clips.contains { clip in
            guard Self.reverses(clip, in: project), let rt = audioRuntime(clip) else { return false }
            return rt.reversedAudio == nil
        }
    }

    private static func reverses(_ clip: Clip, in project: Project) -> Bool {
        guard clip.kind == .audio, clip.playsBackwards, let track = project.track(clip.trackID) else { return false }
        return project.isAudible(track)
    }

    // MARK: Waveforms

    /// The selected stream's waveform in source time. A missing stream never displays the first track's peaks.
    func waveform(_ id: UUID, audioStreamID: Int32?) -> Waveform? {
        guard let (key, rt) = audioSelection(id, audioStreamID) else { return nil }
        if let wf = streamWaveforms[key] { return wf }
        makeWaveform(key, rt)
        return nil
    }

    /// The waveform the way a clip plays it: mirrored for a reversed clip.
    func waveform(_ clip: Clip) -> Waveform? {
        guard let id = clip.assetID, let wf = waveform(id, audioStreamID: clip.audioStreamID) else { return nil }
        guard clip.playsBackwards, let (key, _) = audioSelection(id, clip.audioStreamID) else { return wf }
        if let r = reversedWaveforms[key] { return r }
        let r = Waveform(peaksPerSecond: wf.peaksPerSecond, peaks: wf.peaks.reversed(), left: wf.left.reversed(), right: wf.right.reversed(), rms: wf.rms.reversed())
        reversedWaveforms[key] = r
        return r
    }

    private func makeWaveform(_ key: AudioKey, _ rt: MediaRuntime) {
        guard let track = rt.audioTrack, waveformJobs.insert(key).inserted else { return }
        let asset = rt.asset
        let directory = audioCacheDirectory
        Task.detached(priority: .userInitiated) {
            let cache = WaveformReader.cacheURL(for: asset.url, audioStreamID: key.stream, directory: directory)
            var wf = WaveformReader.load(cache)
            if wf == nil {
                wf = await BlockingWork.run { WaveformReader.read(asset: asset, track: track) }
                if let wf { WaveformReader.save(wf, to: cache) }
            }
            await MainActor.run { [weak self] in
                guard let self, let current = self.runtimes[key.asset], current.audioRuntime(key.stream) === rt else { return }
                self.waveformJobs.remove(key)
                guard let wf else { return }
                self.streamWaveforms[key] = wf
                self.reversedWaveforms[key] = nil
                if current === rt { self.waveforms[key.asset] = wf }
                self.notifyVisual()
            }
        }
    }
}

// MARK: - Waveform extraction

enum WaveformReader {
    static var folder: URL {
        let dir = TanCut.supportDirectory().appendingPathComponent("Waveforms",isDirectory:true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cacheURL(for source: URL, audioStreamID: Int32? = nil, directory: URL? = nil) -> URL {
        (directory ?? folder).appendingPathComponent(ReverseAudio.cacheName(for: source, audioStreamID: audioStreamID) + ".wave")
    }

    // MARK: Cache file: "ERWF", version, peaks per second, count, then peaks, left, right, rms as Float32.

    private static let magic: UInt32 = 0x4657_5245 // "ERWF"
    private static let version: UInt32 = 1

    static func save(_ wf: Waveform, to url: URL) {
        var d = Data()
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(magic); put(version); put(wf.peaksPerSecond); put(UInt32(wf.peaks.count))
        for arr in [wf.peaks, wf.left, wf.right, wf.rms] {
            guard arr.count == wf.peaks.count else { return }
            arr.withUnsafeBytes { d.append(contentsOf: $0) }
        }
        try? d.write(to: url, options: .atomic)
    }

    static func load(_ url: URL) -> Waveform? {
        guard let d = try? Data(contentsOf: url), d.count >= 20 else { return nil }
        return d.withUnsafeBytes { raw -> Waveform? in
            guard raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self) == magic,
                  raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == version else { return nil }
            let pps = raw.loadUnaligned(fromByteOffset: 8, as: Double.self)
            let n = Int(raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
            guard n > 0, d.count == 20 + n * 4 * 4 else { return nil }
            func array(_ k: Int) -> [Float] {
                [Float](unsafeUninitializedCapacity: n) { buf, count in
                    _ = memcpy(buf.baseAddress!, raw.baseAddress! + 20 + k * n * 4, n * 4)
                    count = n
                }
            }
            return Waveform(peaksPerSecond: pps, peaks: array(0), left: array(1), right: array(2), rms: array(3))
        }
    }

    // MARK: Reading

    /// Decodes the sound once and sums it into short stretches. The sums use Accelerate's vector
    /// routines, so they run at full speed whatever the build settings.
    static func read(asset: AVAsset, track: AVAssetTrack, peaksPerSecond: Double = 200) -> Waveform? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        let stall = StallGuard(reader)
        defer { stall.stop() }

        var peaks: [Float] = [], left: [Float] = [], right: [Float] = [], rms: [Float] = []
        // The stretch being filled, which can run across decoded buffers.
        var peak: Float = 0, l: Float = 0, r: Float = 0, squares: Float = 0, fill = 0.0
        var samples = [Float]()
        var loudest = [Float]()

        while let sample = output.copyNextSampleBuffer() {
            stall.tick()
            guard let block = CMSampleBufferGetDataBuffer(sample),
                  let fmt = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { continue }
            let channels = max(1, Int(asbd.mChannelsPerFrame))
            let framesPerBucket = asbd.mSampleRate / peaksPerSecond
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            let frames = count / channels
            guard frames > 0 else { continue }
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            if loudest.count < frames { loudest = [Float](repeating: 0, count: frames) }
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * 4, destination: raw.baseAddress!)
            }
            samples.withUnsafeBufferPointer { s in
                loudest.withUnsafeMutableBufferPointer { m in
                    let src = s.baseAddress!, dst = m.baseAddress!
                    // Loudest channel of each frame.
                    vDSP_vabs(src, vDSP_Stride(channels), dst, 1, vDSP_Length(frames))
                    for ch in 1..<channels {
                        vDSP_vmaxmg(src + ch, vDSP_Stride(channels), dst, 1, dst, 1, vDSP_Length(frames))
                    }
                    let rightChannel = min(1, channels - 1)
                    var pos = 0
                    while pos < frames {
                        let need = max(1, Int((framesPerBucket - fill).rounded(.up)))
                        let take = min(need, frames - pos)
                        let n = vDSP_Length(take)
                        var v: Float = 0
                        vDSP_maxv(dst + pos, 1, &v, n); peak = max(peak, v)
                        vDSP_svesq(dst + pos, 1, &v, n); squares += v
                        vDSP_maxmgv(src + pos * channels, vDSP_Stride(channels), &v, n); l = max(l, v)
                        vDSP_maxmgv(src + pos * channels + rightChannel, vDSP_Stride(channels), &v, n); r = max(r, v)
                        fill += Double(take)
                        pos += take
                        if fill >= framesPerBucket - 1e-6 {
                            peaks.append(peak)
                            rms.append((squares / Float(max(1, fill))).squareRoot())
                            left.append(l)
                            right.append(r)
                            peak = 0; l = 0; r = 0; squares = 0
                            fill -= framesPerBucket
                        }
                    }
                }
            }
        }
        // A read cut short (its file moved mid-read) isn't kept: it's made again next time.
        guard !peaks.isEmpty, reader.status == .completed else { return nil }
        return Waveform(peaksPerSecond: peaksPerSecond, peaks: peaks, left: left, right: right, rms: rms)
    }
}

// MARK: - ffmpeg fallback

enum FFmpeg {
    /// Tan Cut：探咔's own (a small LGPL build in the app, Contents/MacOS/ffmpeg); one installed on the
    /// Mac only if that's missing.
    static var binary: String? {
        ([Bundle.main.url(forAuxiliaryExecutable: "ffmpeg")?.path].compactMap { $0}
            + ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static var cacheDir: URL {
        let dir = TanCut.supportDirectory().appendingPathComponent("Converted",isDirectory:true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Rewraps (or, failing that, transcodes) a file into something AVFoundation decodes.
    static func makePlayable(_ url: URL) async -> URL? {
        guard let bin = binary else { return nil }
        if CommandLine.arguments.contains("--import-test") {
            FileHandle.standardError.write("IMPORT converting with \(bin)\n".data(using: .utf8)!)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\(url.path)|\(attrs?[.size] ?? 0)|\(attrs?[.modificationDate] ?? Date.distantPast)|\(attrs?[.systemFileNumber] ?? 0)"
        // A hash that is the same on every launch, so re-converting a file reuses its copy's name.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in stamp.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let base = url.deletingPathExtension().lastPathComponent + "-" + String(hash, radix: 36)
        let out = cacheDir.appendingPathComponent(base + ".mov")

        // 1. Stream copy into a QuickTime container (instant for H.264/HEVC/AAC inside MKV etc). Some sound copies in
        // but macOS can't play it (DTS, Vorbis): the picture is copied and the sound made AAC instead.
        for tag in [["-tag:v", "hvc1"], []] {
            guard await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a?", "-c", "copy"] + tag + [out.path]),
                  await MediaStore.probe(out) != nil else { continue }
            if await soundPlays(out) { return out }
            if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a?", "-c:v", "copy"] + tag
                                + ["-c:a", "aac", "-b:a", "256k", out.path]),
               await MediaStore.probe(out) != nil, await soundPlays(out) { return out }
            // Sound neither macOS nor Tan Cut：探咔's ffmpeg can read: the picture, as copied, rather than nothing.
            if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a?", "-c", "copy"] + tag + [out.path]),
               await MediaStore.probe(out) != nil { return out }
            break
        }
        // 2. Full transcode with the hardware encoder.
        if await run(bin, ["-y", "-i", url.path, "-map", "0:v:0?", "-map", "0:a?",
                           "-c:v", "h264_videotoolbox", "-q:v", "70", "-pix_fmt", "yuv420p",
                           "-c:a", "aac", "-b:a", "256k", out.path]),
           await MediaStore.probe(out) != nil { return out }
        try? FileManager.default.removeItem(at: out)
        return nil
    }

    /// Whether macOS can decode the file's sound (true when it has none).
    static func soundPlays(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else { return true }
        guard let reader = try? AVAssetReader(asset: asset) else { return false }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
        guard reader.canAdd(out) else { return false }
        reader.add(out)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
        guard reader.startReading() else { return false }
        defer { reader.cancelReading() }
        return out.copyNextSampleBuffer() != nil && reader.status != .failed
    }

    private static func run(_ bin: String, _ args: [String]) async -> Bool {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-hide_banner", "-loglevel", "error", "-nostdin"] + args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus == 0) }
            do { try p.run() } catch { cont.resume(returning: false) }
        }
    }
}
