import AVFoundation
import SwiftUI

/// All marks are half-open and on the media's own clock. Project seconds are
/// only produced when committing a clip. Time in a strip is never project I/O.
struct SourceGrid: Equatable {
    var duration: Double
    var unit: CMTime
    var points: [Double] = []

    init(duration: Double, rate: Double, timestamps: [Double] = []) {
        self.duration = duration
        let hz = rate.isFinite && rate > 0 ? min(rate, 1_000_000) : 30
        if let n = [24000, 30000, 48000, 60000, 120000].first(where: { abs(Double($0)/1001 - hz) < 0.001 }) {
            unit = CMTime(value: 1001, timescale: CMTimeScale(n))
        } else if abs(hz.rounded()-hz) < 0.000001 {
            unit = CMTime(value: 1, timescale: max(1, CMTimeScale(hz.rounded())))
        } else {
            unit = CMTime(value: 100000, timescale: CMTimeScale(min(Double(Int32.max), (hz*100000).rounded())))
        }
        points = timestamps
    }

    /// Walk compressed presentation samples without decoding images. Use the
    /// actual last sample end, e.g. when a camera's audio tail is longer.
    static func read(_ track: AVAssetTrack, duration: Double, rate: Double) async -> SourceGrid? {
        guard let segments = try? await track.load(.segments), !segments.isEmpty else { return nil }
        var values: [Double] = []
        let fallback = SourceGrid(duration:duration,rate:rate).unit
        var end = 0.0
        // The cursor reports timestamps in compressed media time, while
        // AVPlayer, I/O and exported ranges all use asset time. A B-frame
        // preroll, a trim or an empty leading edit can separate these clocks.
        for segment in segments where !segment.isEmpty {
            let map = segment.timeMapping
            let source = map.source, target = map.target
            guard source.start.isNumeric, source.duration.isNumeric, source.duration > .zero,
                  target.start.isNumeric, target.duration.isNumeric, target.duration > .zero,
                  let cursor = track.makeSampleCursor(presentationTimeStamp:source.start) else { return nil }
            let sourceEnd = source.end
            let direct = source.duration == target.duration
            let offset = target.start - source.start
            func assetTime(_ t:CMTime) -> CMTime {
                direct ? t + offset : CMTimeMapTimeFromRangeToRange(t,fromRange:source,toRange:target)
            }
            repeat {
                if values.count.isMultiple(of:512), Task.isCancelled { return nil }
                let pts = cursor.presentationTimeStamp
                guard pts.isNumeric else { continue }
                if pts >= sourceEnd { break }
                let length = cursor.currentSampleDuration
                let sampleEnd = pts + (length.isNumeric && length > .zero ? length : fallback)
                if sampleEnd <= source.start { continue }
                let t = assetTime(max(source.start,pts)).seconds
                guard t.isFinite, t >= 0, t < duration else { continue }
                if let last = values.last, t <= last { continue }
                let until = assetTime(min(sampleEnd,sourceEnd)).seconds
                guard until.isFinite, until > t else { continue }
                values.append(t)
                end = until
            } while cursor.stepInPresentationOrder(byCount:1) > 0
        }
        guard !values.isEmpty, end > 0 else { return nil }
        return SourceGrid(duration: min(duration, end), rate: rate, timestamps: values)
    }

    var count: Int { points.isEmpty ? max(1, Int(ceil(duration / unit.seconds - 0.000001))) : points.count }
    func time(_ index: Int) -> Double {
        if index >= count { return duration }
        if !points.isEmpty { return points[max(0, index)] }
        return CMTime(value: Int64(max(0,index)) * unit.value, timescale: unit.timescale).seconds
    }
    func index(_ time: Double) -> Int {
        let t = min(duration, max(0, time))
        if points.isEmpty { return min(count - 1, max(0, Int(floor(t / unit.seconds + 0.000001)))) }
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = (lo+hi)/2
            if points[mid] <= t + 1e-9 { lo = mid + 1 } else { hi = mid }
        }
        return max(0, lo - 1)
    }
}

struct SourceRange: Equatable {
    var grid: SourceGrid
    var cursor = 0
    var start: Int?
    var end: Int?
    var zoom = 1.0
    var offset = 0.0
    var time: Double { grid.time(cursor) }
    var lower: Double { grid.time(start ?? 0) }
    var upper: Double { grid.time(end ?? grid.count) }
    var marked: Bool { start != nil || end != nil }
    var span: Double { grid.duration/zoom }
    var lastOffset: Double { max(0, grid.duration-span) }
    mutating func mark(_ isIn: Bool) {
        if isIn {
            start = cursor
            if let e = end, e <= cursor { end = nil }
        } else {
            end = cursor+1
            if let s = start, s > cursor { start = nil }
        }
    }
    mutating func setZoom(_ factor: Double, pointer: Double?) {
        let at = pointer.map { offset + $0 * span } ?? time
        let anchor = min(1, max(0, (at-offset) / span))
        zoom = factor == 0 ? 1 : min(max(1, min(262144, grid.duration / max(0.04, 2 * grid.unit.seconds))), max(1, zoom * factor))
        offset = min(lastOffset, max(0, at-anchor*span))
    }
    mutating func reveal() {
        if time < offset || time > offset + span { offset = min(lastOffset, max(0, time-0.5*span)) }
    }
    mutating func remap(to g: SourceGrid) {
        let t = time, lo = lower, hi = grid.time(max(0, (end ?? grid.count) - 1))
        grid = g
        cursor = g.index(t)
        if start != nil { start = g.index(lo) }
        if end != nil { end = g.index(hi)+1 }
        offset = min(offset, lastOffset)
    }
}

struct SourcePlacement: Equatable {
    let id: UUID
    let from: Double
    let until: Double
    let stamp: CutStamp
    let file: MediaStore.FileStamp?
    let path: String

    func length(_ fps: Double) -> Double {
        guard fps > 0, from.isFinite, until.isFinite, from >= 0, until > from else { return 0 }
        return floor((until-from)*fps+1e-7) / fps
    }
}

/// Transient browser state, private to an editor. Large arrays never enter a .room.
@MainActor
final class SourceBrowser: ObservableObject {
    struct Key: Hashable { let library: String; let slot: String; let asset: UUID }
    struct Page {
        var range: SourceRange
        let path: String
        let file: MediaStore.FileStamp?
        let duration: Double
        let rate: Double
    }
    @Published private(set) var target: MediaAsset?
    @Published var range = SourceRange(grid: .init(duration: 1, rate: 30))
    @Published private(set) var playing = false
    @Published private(set) var auditionStreamID: Int32?
    private(set) var auditionAssetID: UUID?
    @Published var message = ""
    var pointer: Double?
    private var pages: [Key: Page] = [:]
    private var active: Key?
    private var page: Page?
    private var scan: Task<Void, Never>?
    private var player: AVPlayer?
    private var observer: Any?
    private var completion: NSObjectProtocol?
    private var playbackID = UUID()
    private weak var boundRuntime: MediaRuntime?
    var frozen: (token: String, payloads: [DragPayload], ids: [UUID], stamp: CutStamp)?
    var onRedraw: (() -> Void)?

    func current(_ asset: MediaAsset, _ stamp: CutStamp, _ media: MediaStore) -> SourceRange? {
        let key = Key(library: stamp.projectID, slot: stamp.slot, asset: asset.id)
        guard let record = key == active ? page : pages[key], record.path == asset.url.path,
              record.file == media.playbackStamps[asset.id], record.duration == asset.duration,
              record.rate == asset.fps else { return nil }
        return key == active ? range : record.range
    }
    func close(reset: Bool = false) {
        stop()
        scan?.cancel()
        scan = nil
        if let key = active, var old = page {
            old.range = range
            pages[key] = old
        }
        active = nil
        pointer = nil
        boundRuntime = nil
        page = nil
        if target != nil { target = nil }
        if reset { pages.removeAll(); frozen = nil }
    }

    func open(_ asset: MediaAsset, model: EditorModel) {
        guard asset.kind != .image, asset.duration.isFinite, asset.duration > 0,
              let rt = model.media.runtimes[asset.id] else { close(); return }
        let stamp = model.cutStamp
        let key = Key(library: stamp.projectID, slot: stamp.slot, asset: asset.id)
        if active == key && boundRuntime === rt && target?.audioStreamID == asset.audioStreamID { return }
        close()
        let saved = current(asset,stamp,model.media)
        let audioRate = rt.audioRuntime(asset.audioStreamID)?.audioRate ?? 0
        let rate = asset.kind == .audio ? (audioRate > 0 ? audioRate : 48000) : asset.fps
        let grid = SourceGrid(duration: asset.duration, rate: rate)
        range = saved ?? SourceRange(grid: grid)
        if asset.kind == .audio && range.grid.unit != grid.unit { range.remap(to: grid) }
        page = Page(range: range, path: asset.url.path, file: model.media.playbackStamps[asset.id], duration: asset.duration, rate: asset.fps)
        message = ""
        active = key
        target = asset
        boundRuntime = rt
        guard asset.kind == .video, range.grid.points.isEmpty, let track = rt.videoTrack else { return }
        let index = Task.detached(priority: .utility) { await SourceGrid.read(track, duration: asset.duration, rate: asset.fps) }
        scan = Task { [weak self] in
            let grid = await withTaskCancellationHandler(operation: { await index.value }, onCancel: { index.cancel() })
            guard let self, !Task.isCancelled, self.active == key, let grid else { return }
            self.range.remap(to: grid)
            self.onRedraw?()
        }
    }

    func stop() {
        playbackID = UUID()
        if let observer { player?.removeTimeObserver(observer) }
        observer = nil
        if let completion { NotificationCenter.default.removeObserver(completion) }
        completion = nil
        auditionAssetID = nil
        if auditionStreamID != nil { auditionStreamID = nil }
        player?.pause()
        player = nil
        if playing { playing = false }
    }
    func seek(_ time:Double,reveal:Bool) {
        guard time.isFinite, target != nil else { return }
        var next = range
        next.cursor = next.grid.index(time)
        if reveal { next.reveal() }
        if next.cursor != range.cursor || next.offset != range.offset { range = next }
    }

    func show(_ model: EditorModel) {
        guard let asset = target, boundRuntime === model.media.runtimes[asset.id] else { return }
        let text = ui("源素材","Source")
        if asset.kind == .audio {
            model.sourcePreview.label(asset, at: range.time, note: text)
        } else {
            model.sourcePreview.show(asset, at: range.time, media: model.media, note: text)
        }
    }
    func toggle(_ model: EditorModel) {
        if playing || auditionStreamID != nil { stop(); return }
        guard let asset = target, let rt = boundRuntime, rt === model.media.runtimes[asset.id] else { return }
        model.pause()
        model.stopInterviewPreview()
        let start = range.time >= range.upper - range.grid.unit.seconds * 0.25 ? range.lower : range.time
        let sound = SourceAudioPlayback.item(rt, streamID: asset.audioStreamID, duration: asset.duration)
        if asset.kind == .audio && sound == nil { return }
        let player = AVPlayer(playerItem: sound ?? AVPlayerItem(asset: rt.asset))
        if TestRuntime.silent || sound == nil { player.isMuted = true }
        player.actionAtItemEnd = .pause
        let ticket = UUID()
        self.player = player
        self.playbackID = ticket
        playing = true
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600000), toleranceBefore: .zero, toleranceAfter: .zero)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self,weak model,weak player] t in
            MainActor.assumeIsolated {
                guard let self, let model, let player, self.playbackID == ticket else { return }
                guard player.status != .failed, player.currentItem?.status != .failed,
                      t.seconds.isFinite, t.seconds + 0.001 < self.range.upper else { self.stop(); return }
                self.range.cursor = self.range.grid.index(t.seconds)
                if self.range.time > self.range.offset + self.range.span { self.range.reveal() }
                self.show(model)
            }
        }
        player.play()
    }

    /// Compare a track without changing the source range or making a project edit.
    @discardableResult
    func audition(_ model: EditorModel, asset: MediaAsset, streamID: Int32,
                  range requested: Range<Double>) -> Bool {
        guard let runtime = model.media.runtimes[asset.id], let sound = runtime.audioRuntime(streamID),
              let item = SourceAudioPlayback.item(runtime, streamID: streamID, duration: asset.duration) else { return false }
        let start = max(0, requested.lowerBound, sound.audioRange.start.seconds)
        let end = min(start + 3, requested.upperBound, asset.duration, sound.audioRange.end.seconds)
        guard end > start else { return false }
        stop()
        model.pause()
        model.stopInterviewPreview()
        model.contentSession.stop()
        let player = AVPlayer(playerItem: item)
        if TestRuntime.silent { player.isMuted = true }
        player.actionAtItemEnd = .pause
        self.player = player
        auditionAssetID = asset.id
        auditionStreamID = streamID
        let ticket = playbackID
        completion = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                             object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.playbackID == ticket { self?.stop() }
            }
        }
        item.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 600_000)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 24), queue: .main) { [weak self, weak player] time in
            MainActor.assumeIsolated {
                guard let self, self.playbackID == ticket else { return }
                if player?.currentItem?.status == .failed || time.seconds + 0.01 >= end { self.stop() }
            }
        }
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600_000), toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + (end - start + 2)) { [weak self] in
            if self?.playbackID == ticket { self?.stop() }
        }
        return true
    }
}
