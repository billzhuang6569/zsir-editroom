import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

enum Tool { case move, cut }

enum InspectorPanel: String, CaseIterable {
    case details, captions, content
}

enum DragPayload: Equatable {
    case marked(SourcePlacement)
    case asset(UUID)
    case solid
    case text
}

/// Zoom and scroll of the timeline. Kept separate so scrolling doesn't invalidate the whole UI.
@MainActor
final class TimelineViewState: ObservableObject {
    static let minPPS: CGFloat = 0.05
    static let maxPPS: CGFloat = 2400

    @Published var pps: CGFloat = 80
    @Published var scrollX: CGFloat = 0
    @Published var scrollY: CGFloat = 0
    @Published var rowHeight: CGFloat = 62
    @Published var viewWidth: CGFloat = 900
    @Published var viewHeight: CGFloat = 300
    /// Set until the timeline has reported its real size and the tracks have been centred in it.
    var needsInitialCentering = true
    /// Set when a non-empty project is opened so the timeline fits its entire duration once its real width is known.
    var needsInitialFit = false

    static let rowRange: ClosedRange<CGFloat> = 30...110
}

/// Publishes only when the visible frame number changes.
@MainActor
final class Clock: ObservableObject {
    @Published private(set) var frame = 0

    func update(time: Double, fps: Double) {
        let f = Int((time * fps).rounded())
        if f != frame { frame = f }
    }
}

struct SavedDocument: Codable, Equatable {
    static let currentVersion = 2
    var version = Self.currentVersion
    var project: Project
    var library: LibraryBook?
    var edits: CutLedger?
}

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var book = LibraryBook()
    @Published private(set) var eventFilter: EventFilter = .all
    @Published var eventExpanded = true
    private var eventUndo: [LibraryEventChange] = []
    private var eventRedo: [LibraryEventChange] = []
    private var browsing: [String:(EventFilter,Bool)] = [:]
    var eventScroll: [String:[EventFilter:MediaPick]] = [:]
    var eventDrag: (token:String,id:UUID,stamp:CutStamp)?
    weak var timelineCanvas: TimelineCanvas?
    private struct TimelineHistory {
        var undo: [Project]
        var redo: [Project]
        var known: [Set<UUID>]
        var position: Double
        var chat: AgentConversation
        var interview: InterviewSession
        var presets: [CaptionStylePreset]?
        var sourceCaptions: [UUID:SourceCaptions]?
        var sourceBreaks: [UUID:ContentBreak.Map]?
        var audioDefaults: [UUID:Int32]
        var transcriptSources: [UUID:TranscriptSource]?
        var inactiveSourceAudioEditions: [UUID:[Int32:SourceAudioEdition]]?
    }
    private var histories: [String: TimelineHistory] = [:]
    @Published private(set) var edits = CutLedger()
    @Published private(set) var cutInFlight = false
    @Published private(set) var cutRecoveryPending = false
    private(set) var pendingCutURL: URL?
    private var installingCut = false
    private var storageEpoch = 0
    var injectCutFailure: CutInterruption?
    var cutStamp: CutStamp {
        let slot = book.current.slot
        return CutStamp(projectID: edits.projectID, slot: slot, revision: edits.revisions[slot] ?? 0,
                        poolRevision: edits.poolRevision, generation: documentGeneration)
    }
    @Published private(set) var project = Project() {
        didSet {
            captionCache = nil
            sourceDifferenceCache = nil
            recognitionLookup = nil
            lastEdit = Date()
            if !installingCut && oldValue != project {
                if interviewMonitor != nil { stopInterviewPreview() }
                if oldValue.assets != project.assets || oldValue.folders != project.folders ||
                    oldValue.sourceCaptions != project.sourceCaptions || oldValue.sourceBreaks != project.sourceBreaks ||
                    oldValue.captionStylePresets != project.captionStylePresets || oldValue.hiddenMedia != project.hiddenMedia ||
                    oldValue.inactiveSourceAudioEditions != project.inactiveSourceAudioEditions {
                    edits.poolRevision += 1
                }
                edits.advance(book.current.slot)
                if !auditionOnly, oldValue.assets != project.assets {
                    let previous = Self.audioDefaults(in: oldValue)
                    let current = Self.audioDefaults(in: project)
                    if previous != current {
                        for asset in project.assets where previous[asset.id] != current[asset.id] {
                            guard oldValue.asset(asset.id) != nil, let runtime = media.runtimes[asset.id] else { continue }
                            transcriptReuse.open(asset, runtime: runtime, importing: false, on: self)
                        }
                    }
                }
            }
            // A track locked (by its lock, undo or an AI app): its clips are let go of, so nothing on it can be changed
            // from the inspector either. Clips on locked tracks can't be picked in the first place.
            if !selection.isEmpty, project.videoTracks != oldValue.videoTracks || project.audioTracks != oldValue.audioTracks {
                let locked = Set((project.videoTracks + project.audioTracks).filter(\.locked).map(\.id))
                if !locked.isEmpty {
                    let keep = selection.filter { id in project.clip(id).map { !locked.contains($0.trackID) } ?? true }
                    if keep != selection { selection = keep }
                }
            }
        }
    }
    @Published var selection: Set<UUID> = [] {
        didSet {
            if !selection.isEmpty { editingCaptionPosition = false }
            if !selection.isEmpty, !captionSelection.isEmpty || captionsFocused { captionSelection = []; captionsFocused = false }
            // Clips picked on the timeline (a click, ⌘A, a drop): Media lets go of its picks, so Delete is for the clips.
            if !selection.isEmpty, selection != oldValue, !mediaSelection.isEmpty || !folderSelection.isEmpty || !incomingSelection.isEmpty {
                clearMediaPicks()
            }
        }
    }

    /// Captions picked on the caption track (by `CaptionBlock.id`); picking clips clears them.
    @Published var captionSelection: Set<String> = []
    @Published var sourceCaptionSelection: Set<String> = []
    let sourceCaptionCache = SourceCaptionCache()
    let transcriptReuse = TranscriptReuseSession()
    var sourceDifferenceCache:(stamp:CutStamp,list:[SourceCaptionDifference],lookup:[String:Int])?
    /// The caption track's header was clicked: the inspector shows the caption style.
    @Published var captionsFocused = false
    /// A caption to retype: the inspector puts its text field on it.
    @Published var captionEditRequest: String?
    /// Bumped as transcripts become ready, so captions waiting for one appear.
    private var transcriptVersion = 0
    private var captionCache: [UUID:(key:Int,blocks:[CaptionBlock])]?
    @Published var selectedCaptionTrack: UUID?
    @Published var inspectedCaptionDifference: String?
    @Published var referenceDifferences:[CaptionDifference] = []
    @Published var showRecognitionSetup = false
    @Published var recognitionScope: RecognitionScope = .timeline
    @Published var lastRecognitionResult: RecognitionResult?
    var recognitionLookup: RecognitionLookup?
    let captionLocate = PassthroughSubject<Void,Never>()
    @Published var captionMove: CaptionMovement?
    @Published var editingCaptionPosition = false
    var captionDragCancelled = false
    let translation = CaptionTranslation()
    var captionOperation:(CutRequest,String,Task<CutReceipt,Error>)?
    private var recognitionTask:Task<CutReceipt?,Error>?
    private var localRetry:(stamp:CutStamp,scope:RecognitionScope,reference:CaptionReference,expires:Date)?
    var recognitionID = UUID()
    private var transcriptWatch: AnyCancellable?
    private var placementWatch: AnyCancellable?
    /// Caption work is surfaced in the Inspector instead of making the user guess whether a click worked.
    @Published var captionRecognitionActive = false
    @Published var captionRecognitionMessage = ""
    @Published var captionRecognitionProgress: Double?
    /// Items picked in the Media panel (click, ⇧-click for a range, ⌘-click to add or take away).
    /// Delete removes these while there are any; clicking the timeline clears them.
    @Published var mediaSelection: Set<UUID> = []
    /// Folders picked in the Media panel, by path, alongside items: Delete takes them out too.
    @Published var folderSelection: Set<String> = []
    private var mediaAnchor: MediaPick?
    /// Files are being dragged over the window outside the Media panel and timeline: the panel shows they'll land in it.
    @Published var importDropHover = false
    /// Files another app is still writing for a drop (Photos): shown as placeholders at the end of Media.
    @Published var incomingFiles: [UUID] = []
    /// Placeholders picked in Media: Delete cancels them.
    @Published var incomingSelection: Set<UUID> = []
    /// For each drop, how many of its files were cancelled: those are thrown away as they arrive.
    var incomingCancels: [UUID: Int] = [:]
    /// The drop each placeholder belongs to.
    var incomingDrop: [UUID: UUID] = [:]
    /// Something the Media panel should scroll to (what was just imported).
    @Published var mediaReveal: MediaReveal?
    /// The folder open in the Media panel (its path); nil for the top.
    @Published var mediaFolder: String?
    /// Linked folders whose files are coming in, kept while they're still empty.
    private var importingFolders = Set<UUID>()
    /// Files being imported right now, so the same file isn't brought in twice at once.
    private var pendingImports = Set<String>()
    private var syncingFolders = false
    /// Items taken out because their file was deleted from a linked folder: Undo doesn't bring them back.
    private var droppedFromDisk = Set<UUID>()
    /// Files in linked folders that couldn't be imported, left alone from then on.
    private var unreadable = Set<String>()
    @Published var tool: Tool = .move
    /// The track whose name is being typed in its header (the headers' column is wide meanwhile).
    @Published var namingTrack: UUID?
    @Published var snapping = true
    /// Skimming: hovering over the timeline shows that frame in the viewer without moving the playhead.
    @Published var skimming = UserDefaults.standard.object(forKey: "skimming") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(skimming, forKey: "skimming")
            if !skimming { skim(to: nil) }
        }
    }
    /// Clip thumbnails: pictures in video and image clips. Off draws every clip as flat colour by
    /// media type, which reads more clearly on a busy or zoomed-out timeline.
    @Published var thumbnails = UserDefaults.standard.object(forKey: "thumbnails") as? Bool ?? true {
        didSet { UserDefaults.standard.set(thumbnails, forKey: "thumbnails") }
    }
    /// Where the viewer is skimmed to, if anywhere.
    private(set) var skimTime: Double?
    /// Audio scrubbing: hear short snippets while dragging the playhead or skimming. Off unless turned on.
    @Published var audioScrub = UserDefaults.standard.bool(forKey: "audioScrub") {
        didSet {
            UserDefaults.standard.set(audioScrub, forKey: "audioScrub")
            if audioScrub {
                scrubber.warmUp()
                scrubber.prepare(project: project, media: media)
            } else {
                scrubber.shutDown()
            }
        }
    }
    private let scrubber = AudioScrubber()
    /// The last snippet heard, so the meters can show it.
    private var lastScrubSound: (time: Double, at: Double)?

    /// Plays a snippet of the timeline's sound at a time, when audio scrubbing is on.
    func scrubSound(at t: Double) {
        guard audioScrub, !isPlaying else { return }
        scrubber.play(at: t)
        lastScrubSound = (t, CACurrentMediaTime())
    }
    /// Sticky edges: clips touching a clip that changes length move with it, closing or opening up
    /// the space instead of leaving a gap or overlapping.
    @Published var sticky = UserDefaults.standard.bool(forKey: "stickyEdges") {
        didSet { UserDefaults.standard.set(sticky, forKey: "stickyEdges") }
    }
    nonisolated(unsafe) private var gateActive = false
    @Published private(set) var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            gateActive = isPlaying
            if isPlaying { PlaybackGate.beginPlayback() } else { PlaybackGate.endPlayback() }
        }
    }
    @Published private(set) var fileURL: URL?
    @Published private(set) var isDirty = false
    @Published var showExport = false
    @Published var showCaptionExport = false
    /// The right-hand sidebar's top-level panel.
    @Published var inspectorSection: InspectorPanel = .details
    let contentSession = ContentSession()
    @Published var contentExpanded = false
    @Published var agentPanelOpen = false
    @Published private(set) var agentChat = AgentConversation()

    func showAgentPanel(_ open: Bool) {
        if !open { stopInterviewPreview(restoring:true) }
        NSApp.keyWindow?.makeFirstResponder(nil)
        if open { PanelLayout.shared.inspectorCollapsed = false }
        agentPanelOpen = open
    }
    /// Kept for compatibility with older menu actions. The sidebar now owns the caption workspace.
    @Published var showCaptions = false
    @Published var showAgents = false
    /// Playback starts over from the beginning when it reaches the end.
    @Published var loop = UserDefaults.standard.bool(forKey: "loopPlayback") {
        didSet { if !auditionOnly { UserDefaults.standard.set(loop, forKey: "loopPlayback") } }
    }
    /// Only the viewer is shown, full screen.
    @Published private(set) var viewerOnly = false
    @Published private(set) var importCount = 0
    @Published var importError: String?

    let view = TimelineViewState()
    let clock = Clock()
    let media: MediaStore
    @Published private(set) var interview = InterviewSession()
    let externalInterviews = InterviewBridge()
    @Published private(set) var interviewMonitor: EditorModel?
    private var auditionTask: Task<Void,Never>?
    private var resumeAfterAudition = false
    private let auditionOnly: Bool
    /// Each preview has its own monitor. A user seek breaks its coverage even
    /// when the seek is shorter than one poll or happens while paused.
    private var auditionSkipped = false
    let meters = MeterState()
    let sourcePreview = SourcePreviewState()
    let browser = SourceBrowser()
    @Published var editorArea: EditorArea = .timeline
    /// A skim is a viewing context, never a bin selection or a timeline edit.
    var activeAgentPreviewID:UUID?
    @Published var sourceReviewID: UUID?
    var beforeSourceReview: (panel:InspectorPanel, agent:Bool, collapsed:Bool)?
    let engine = PlaybackEngine()
    let exports = ExportQueue()

    private(set) var playhead: Double = 0
    var tickHandlers: [() -> Void] = []
    /// Set while something is being dragged out of the library.
    var dragPayload: DragPayload?

    private var undoStack: [Project] = []
    private var redoStack: [Project] = []
    /// For each redo step, the library items there were before it: so redoing a deletion takes the
    /// items away again, without touching anything imported since.
    private var redoKnown: [Set<UUID>] = []
    private var liveSnapshot: Project?
    private var liveTimer: Timer?
    private var rebuildPending = false
    private var lastRebuild = 0.0

    /// Which tab this is, for what it keeps between launches (its recovery copy, what it reopens).
    /// The first tab's is empty, so a project from before tabs reopens in it.
    let slot: String
    /// A tab that isn't in front: it doesn't play or rebuild, and holds no decoded frames.
    private(set) var isBackground: Bool
    /// What it had open last time is still to be reopened (a tab not looked at since launch waits until it is).
    private(set) var needsRestore: Bool
    private var rebuildOnWake = false

    init(slot: String = "", background: Bool = false, atLaunch: Bool = false, auditionMedia: MediaStore? = nil) {
        media = auditionMedia ?? MediaStore()
        auditionOnly = auditionMedia != nil
        self.slot = slot
        isBackground = background
        let args = CommandLine.arguments
        needsRestore = atLaunch && !args.contains("--selftest") && !args.contains("--open")
        engine.onEnded = { [weak self] in
            guard let self else { return }
            if self.loop, self.project.duration > 0 {
                let start = self.loopSpan.start
                self.playhead = start
                self.engine.seek(to: start)
                self.engine.play()
                return
            }
            self.isPlaying = false
            self.playhead = self.project.duration
        }
        if auditionOnly {
            loop = false
            return
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                // Leaving macOS full screen while the viewer had it: back to the editor.
                if self?.viewerOnly == true, let window = note.object as? NSWindow {
                    self?.viewerOnly = false
                    ViewerScreen.exit(window)
                }
            }
        }
        // Back from another app: any media saved over there is opened again.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A tab behind catches up when it's brought to the front.
                guard self?.isBackground == false else { return }
                self?.reloadChangedMedia()
                Task { await self?.syncFolders() }
            }
        }
        // A transcript ready: captions waiting for it appear.
        placementWatch = Transcripts.shared.$states.dropFirst()
            .debounce(for:.milliseconds(150),scheduler:DispatchQueue.main)
            .sink { [weak self] _ in self?.resolveWaitingCaptions() }
        transcriptWatch = Transcripts.shared.$states.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.project.captions != nil else { return }
                self.transcriptVersion += 1
                self.sourceDifferenceCache = nil
                self.objectWillChange.send()
                self.setNeedsRebuild()
            }
        }
        media.onTranscriptSource = { [weak self] asset, runtime, importing in
            guard let self else { return }
            self.transcriptReuse.open(asset,runtime:runtime,importing:importing,on:self)
        }
        media.onStillLoaded = { [weak self] in self?.setNeedsRebuild() }
        media.onReverseReady = { [weak self] in self?.setNeedsRebuild() }
        media.onEnhanceReady = { [weak self] in self?.setNeedsRebuild() }
        Task {
            await BaseVideo.load()
            self.setNeedsRebuild()
            // New tabs start blank. Only the initial workspace handles launch arguments and restoration.
            guard atLaunch else { return }
            // `--open <project.room>` loads a project at launch.
            if let i = args.firstIndex(of: "--open"), args.count > i + 1 {
                self.open(url: URL(fileURLWithPath: args[i + 1]))
                if let j = args.firstIndex(of: "--seek"), args.count > j + 1, let t = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.seek(to: t)
                }
                // `--pps N` (testing): the timeline zoomed to N points a second.
                if let j = args.firstIndex(of: "--pps"), args.count > j + 1, let v = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.setView(pps: CGFloat(v), scrollX: 0)
                }
                if let j = args.firstIndex(of: "--rows"), args.count > j + 1, let r = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.setView(rowHeight: CGFloat(r))
                    self.centerRows()
                }
                if args.contains("--select-first"), let first = self.project.clips.first {
                    self.selection = self.project.linked([first.id])
                }
                if args.contains("--reverse-first") { self.reverseSelection() }
                if args.contains("--edit-marker"), let m = self.project.markerList.dropFirst().first {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    self.editingMarker = m.id
                }
                // `--scrub-test` (testing): drags the playhead back and forth like a fast scrub, 60 moves a
                // second, and times how far the shown frame falls behind.
                // `--scrub-test [exact]` (testing): drags the playhead like a hand scrub (back and forth across
                // a few seconds, 60 moves a second) and counts how often the viewer's picture changes.
                // `--loop-test` (testing): plays the last two seconds on Loop, three times round, and reports
                // the longest wait between new frames in the viewer at each wrap (a frame is ~17-42 ms).
                if args.contains("--loop-test") {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let d = self.project.duration
                    self.loop = true
                    // `--loop-test inout`: an in/out range in the middle instead of the whole timeline.
                    if args.contains("inout") { self.mutate { $0.inPoint = d * 0.3; $0.outPoint = d * 0.3 + 1.5 } }
                    self.seek(to: args.contains("inout") ? d * 0.3 + 1 : max(0, d - 2))
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self.play()
                    var lastShown = -1.0, lastChange = CACurrentMediaTime(), prevPlayhead = self.playhead
                    var gaps: [(at: Double, gap: Double)] = [], wrapTimes: [Double] = []
                    let t0 = CACurrentMediaTime()
                    while CACurrentMediaTime() - t0 < 7.2 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        let now = CACurrentMediaTime()
                        if self.engine.shownTime != lastShown {
                            if lastShown >= 0 { gaps.append((now, now - lastChange)) }
                            lastShown = self.engine.shownTime
                            lastChange = now
                        }
                        if self.playhead < prevPlayhead - 0.5 {
                            wrapTimes.append(now)
                            // What the viewer shows next, and where the playhead is, right after wrapping.
                            var firstShown = self.engine.shownTime
                            let ph = self.playhead
                            for _ in 0..<50 where firstShown > ph + 0.5 { try? await Task.sleep(nanoseconds: 1_000_000); firstShown = self.engine.shownTime }
                            FileHandle.standardError.write(String(format: "LOOP wrap: playhead %.4f, first frame shown %.4f (loop start %.4f)\n", ph, firstShown, self.loopSpan.start).data(using: .utf8)!)
                        }
                        prevPlayhead = self.playhead
                    }
                    let typical = gaps.map(\.gap).sorted()[gaps.count / 2]
                    let wraps = wrapTimes.map { w in
                        String(format: "%.0f ms", (gaps.filter { abs($0.at - w) < 0.5 }.map(\.gap).max() ?? 0) * 1000)
                    }
                    FileHandle.standardError.write(String(format: "LOOP typical frame %.0f ms\n", typical * 1000).data(using: .utf8)!)
                    self.pause()
                    FileHandle.standardError.write("LOOP wraps=\(wraps.count) longest gap at each: \(wraps.joined(separator: ", "))\n".data(using: .utf8)!)
                    exit(0)
                }
                if args.contains("--scrub-test") {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    // The made-ahead frames for what's on the timeline, unless testing without them.
                    let made = Date()
                    while !args.contains("exact"), self.media.scrubCache.isPreparing, Date().timeIntervalSince(made) < 120 {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    FileHandle.standardError.write(String(format: "SCRUB frames ready after %.1fs\n", Date().timeIntervalSince(made)).data(using: .utf8)!)
                    let d = self.project.duration
                    let exact = args.contains("exact")
                    var last = -1.0, updates = 0
                    let t0 = Date()
                    for i in 0..<240 {
                        let u = Double(i) / 60
                        let t = min(d - 0.1, d * 0.2 + min(2.5, d * 0.35) * (1 - cos(u * 2.2)))
                        if exact { self.seek(to: t) } else { self.scrub(to: t) }
                        try? await Task.sleep(nanoseconds: 16_000_000)
                        if self.engine.shownTime != last { updates += 1; last = self.engine.shownTime }
                    }
                    let secs = Date().timeIntervalSince(t0)
                    let stop = Date()
                    while abs(self.engine.shownTime - self.playhead) > self.engine.frameTolerance, Date().timeIntervalSince(stop) < 3 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }
                    FileHandle.standardError.write(String(format: "SCRUB %@: viewer updated %.0f times a second, exact frame %.0f ms after stopping (shown %.3f, playhead %.3f)\n",
                                                          exact ? "exact" : "fast", Double(updates) / secs, Date().timeIntervalSince(stop) * 1000,
                                                          self.engine.shownTime, self.playhead).data(using: .utf8)!)
                    // The same moment, exact and from scrub frames: how far apart their colours are (0-255).
                    if !exact, let still = self.engine.lastFrame {
                        func mean(_ b: CVPixelBuffer) -> [Double] {
                            CVPixelBufferLockBaseAddress(b, .readOnly)
                            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                            let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
                            guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return [] }
                            var sum = [0.0, 0.0, 0.0], n = 0.0
                            for y in stride(from: 0, to: h, by: 8) { for x in stride(from: 0, to: w, by: 8) {
                                let p = base + y * row + x * 4
                                sum[0] += Double(p[2]); sum[1] += Double(p[1]); sum[2] += Double(p[0]); n += 1 } }
                            return sum.map { $0 / n }
                        }
                        let a = mean(still)
                        _ = self.engine.showScrubFrame(at: self.playhead, cache: self.media.scrubCache)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if let scrubbed = self.engine.lastFrame, scrubbed !== still {
                            let b = mean(scrubbed)
                            FileHandle.standardError.write(String(format: "SCRUB colour exact RGB %.1f %.1f %.1f, scrub frame %.1f %.1f %.1f\n",
                                                                  a[0], a[1], a[2], b[0], b[1], b[2]).data(using: .utf8)!)
                        }
                        self.engine.endScrubFrames()
                    }
                    // One seek at a time, each to somewhere new: how long until its frame is on screen.
                    var waits: [Double] = []
                    for i in 0..<24 {
                        let t = d * (0.1 + 0.8 * Double((i * 7) % 24) / 24)
                        let asked = Date()
                        if exact { self.seek(to: t) } else { self.scrub(to: t) }
                        while abs(self.engine.shownTime - self.playhead) > self.engine.frameTolerance, Date().timeIntervalSince(asked) < 2 {
                            try? await Task.sleep(nanoseconds: 1_000_000)
                        }
                        waits.append(Date().timeIntervalSince(asked) * 1000)
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    waits.sort()
                    FileHandle.standardError.write(String(format: "SEEK %@: median %.0f ms, slowest %.0f ms (shown vs asked: %.3f / %.3f)\n", exact ? "exact" : "fast",
                                                          waits[waits.count / 2], waits.last!, self.engine.shownTime, self.playhead).data(using: .utf8)!)
                }
                if args.contains("--show-export") { self.showExport = true }
                if args.contains("--show-agents") { self.showAgents = true }
                // `--import-test <file>` (testing): imports it and times its Media poster and a timeline frame.
                // `--import-offer`: offering to match the sequence to it, as a drop does.
                if let k = args.firstIndex(of: "--import-test"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let t0 = Date()
                    self.importFiles([url], offerMatch: args.contains("--import-offer")) { assets in
                        guard let a = assets.first else { return }
                        FileHandle.standardError.write(String(format: "IMPORT imported %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                        if args.contains("--to-timeline") {
                            let payload = DragPayload.asset(a.id)
                            self.insert(self.makeClips(payload, at: 0, videoTrack: self.project.videoTracks[0].id, audioTrack: self.project.audioTracks[0].id))
                        }
                        Task { @MainActor in
                            var poster = false, frame = false
                            while Date().timeIntervalSince(t0) < 120, !(poster && frame) {
                                if !poster, self.media.posters[a.id] != nil {
                                    poster = true
                                    FileHandle.standardError.write(String(format: "IMPORT poster %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                                }
                                if !frame, self.media.thumbnail(asset: a.id, time: a.duration / 2) != nil {
                                    frame = true
                                    FileHandle.standardError.write(String(format: "IMPORT frame %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                                }
                                try? await Task.sleep(nanoseconds: 50_000_000)
                            }
                            if !poster { FileHandle.standardError.write("IMPORT poster never\n".data(using: .utf8)!) }
                        }
                    }
                }
                // `--switch-theme light` (testing): change the theme while running, as Settings does.
                if let k = args.firstIndex(of: "--switch-theme"), args.count > k + 1, let theme = AppTheme(rawValue: args[k + 1]) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    ThemeStore.shared.theme = theme
                }
                // Exercise the same preview requests as a fast pass across a media tile.
                if args.contains("--hover-test"), let asset = self.project.assets.first(where: { $0.kind == .video }) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let owner = UUID(), preview = self.sourcePreview
                    var frames = 0, mismatches = 0, target = 0.0
                    for i in 0..<120 {
                        target = asset.duration * Double(i < 60 ? i : 120 - i) / 61
                        preview.hover(asset, at: target, media: self.media, owner: owner) { [weak preview] image in
                            frames += 1
                            if preview?.current?.image !== image { mismatches += 1 }
                        }
                        try? await Task.sleep(nanoseconds: 16_000_000)
                    }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    let landed = preview.current?.time == target
                    preview.endHover(owner: owner)
                    FileHandle.standardError.write(Data("HOVER frames=\(frames) mismatches=\(mismatches) landed=\(landed)\n".utf8))
                }
                // `--media-menu header|empty` (testing): right-click the Media panel's header or the space under its list.
                if let k = args.firstIndex(of: "--media-menu"), args.count > k + 1,
                   let r = MagicAnchors.rect("libraryList"), let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let at = args[k + 1] == "header" ? NSPoint(x: r.minX + 60, y: r.maxY + 22) : NSPoint(x: r.midX, y: r.minY + 30)
                    if let e = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        DispatchQueue.main.async { w.sendEvent(e) }
                    }
                }
                // `--toggle-time` (testing): switch Show time as a few times, as clicking it would.
                if args.contains("--toggle-time") {
                    for _ in 0..<4 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        let before = self.playhead
                        ThemeStore.shared.timeStyle = ThemeStore.shared.timeStyle == .simple ? .timecode : .simple
                        var seen: [Double] = []
                        for _ in 0..<6 { try? await Task.sleep(nanoseconds: 50_000_000); seen.append(self.playhead) }
                        FileHandle.standardError.write("TOGGLE TIME \(ThemeStore.shared.timeStyle) playhead \(before) -> \(seen)\n".data(using: .utf8)!)
                    }
                }
                // `--scenes <file>` (testing): what Vision sees in a video, every label it gives at 0.2 or more.
                if let k = args.firstIndex(of: "--scenes"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 5
                    let tags = await SceneTagStore.seeVideo(url, duration: d)
                    let all = await SceneTagStore.allLabels(url, duration: d)
                    FileHandle.standardError.write("SCENES kept: \(tags?.tags.map { "\($0.name) \($0.confidence)" }.joined(separator: ", ") ?? "-")\nSCENES all: \(all)\n".data(using: .utf8)!)
                }
                // `--transcribe <file>` (testing): hear a file and log its words with their times.
                if let k = args.firstIndex(of: "--transcribe"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let t0 = Date()
                    let heard = await Transcripts.transcribe(url)
                    let t: Transcript? = { if case .heard(let x) = heard { return x } else { return nil } }()
                    let words = t?.words.map { String(format: "%.2f-%.2f %@", $0.start, $0.end, $0.text) }.joined(separator: " | ") ?? "nil"
                    FileHandle.standardError.write("TRANSCRIBE \(String(format: "%.1f", Date().timeIntervalSince(t0)))s [\(t?.language ?? "-")] \(words)\n".data(using: .utf8)!)
                }
                if args.contains("--play") { self.play() }
                // `--captions-test <file> <out.png>` (testing): captions a clip of someone talking, logs the
                // captions once what's said has been heard, and draws one over grey to the PNG.
                if let k = args.firstIndex(of: "--captions-test"), args.count > k + 2 {
                    self.importFiles([URL(fileURLWithPath: args[k + 1])], offerMatch: false) { assets in
                        guard let a = assets.first else { return }
                        let v = self.project.videoTracks[0].id, au = self.project.audioTracks[0].id
                        self.insert(self.makeClips(.asset(a.id), at: 0, videoTrack: v, audioTrack: au))
                        let n = self.addCaptions(to: [])
                        Task { @MainActor in
                            let t0 = CACurrentMediaTime()
                            while self.captionBlocks.isEmpty, CACurrentMediaTime() - t0 < 120 {
                                try? await Task.sleep(nanoseconds: 250_000_000)
                            }
                            let blocks = self.captionBlocks
                            var log = "CAPTIONS clips=\(n) blocks=\(blocks.count) after \(Int(CACurrentMediaTime() - t0))s\n"
                            for b in blocks { log += String(format: "  %.2f-%.2f  ", b.start, b.end) + b.text + "\n" }
                            if let b = blocks.dropFirst().first ?? blocks.first, let track = self.project.captions {
                                let size = CGSize(width: 1920, height: 1080)
                                let layers = CaptionRenderer.layers([b], style: track.style)
                                let t = b.words.count > 1 ? (b.words[1].start + b.words[1].end) / 2 : (b.start + b.end) / 2
                                let grey = CIImage(color: CIColor(red: 0.45, green: 0.5, blue: 0.55)).cropped(to: CGRect(origin: .zero, size: size))
                                let image = layers.first { t >= $0.start && t < $0.end }?.image(output: size).map { $0.composited(over: grey) } ?? grey
                                if let cg = TimelineCompositor.context.createCGImage(image, from: CGRect(origin: .zero, size: size)) {
                                    let rep = NSBitmapImageRep(cgImage: cg)
                                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[k + 2]))
                                }
                            }
                            // The AI's fix: the second caption retyped, the third taken out.
                            if blocks.count >= 3 {
                                let out = try? await MCPTools.call("set_captions", ["edit": [["at": (blocks[1].start + blocks[1].end) / 2, "text": "We made Tan Cut：探咔"],
                                                                                            ["at": blocks[2].start + 0.01, "text": ""]]], model: self, client: nil)
                                let now = self.captionBlocks
                                log += "CAPTIONS edit via set_captions: \(out == nil ? "failed" : "ok")\n"
                                for b in now.prefix(4) { log += String(format: "  %.2f-%.2f  ", b.start, b.end) + b.text + "\n" }
                            }
                            FileHandle.standardError.write(log.data(using: .utf8)!)
                        }
                    }
                }
                // `--handoff-test <file>` (testing): plays two copies of a clip, moves the second while playing,
                // and logs how evenly the playhead kept moving (the longest it stood still).
                if let k = args.firstIndex(of: "--handoff-test"), args.count > k + 1 {
                    self.importFiles([URL(fileURLWithPath: args[k + 1])], offerMatch: false) { assets in
                        guard let a = assets.first else { return }
                        let v = self.project.videoTracks[0].id, au = self.project.audioTracks[0].id
                        let len = min(a.duration, 4)
                        var clips = self.makeClips(.asset(a.id), at: 0, videoTrack: v, audioTrack: au)
                        clips += self.makeClips(.asset(a.id), at: a.duration, videoTrack: v, audioTrack: au)
                        self.insert(clips)
                        // `--handoff-hdr`: in an HDR project.
                        if args.contains("--handoff-hdr") { self.project.hdr = true }
                        Task { @MainActor in
                            // `--handoff-captions`: with the clips captioned (heard first).
                            if args.contains("--handoff-captions") {
                                self.addCaptions(to: [])
                                if let url = self.media.soundURL(a.id, audioStreamID: a.audioStreamID) { _ = await Transcripts.shared.ready(url, audioStreamID: a.audioStreamID) }
                                FileHandle.standardError.write("CAPTIONS \(self.captionBlocks.count)\n".data(using: .utf8)!)
                            }
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if args.contains("--handoff-loop") {
                                self.project.inPoint = 0.5
                                self.project.outPoint = 2.0
                                self.loop = true
                            }
                            self.play()
                            var samples: [(wall: Double, head: Double)] = []
                            let t0 = CACurrentMediaTime()
                            var moved = false, moves = 0
                            var lastShown = -1.0, lastChange = CACurrentMediaTime(), frameGap = 0.0, backward = 0
                            while CACurrentMediaTime() - t0 < 3.5 {
                                if args.contains("--handoff-mute"), !moved, CACurrentMediaTime() - t0 > 1 {
                                    // `--handoff-mute`: mutes and unmutes the first audio track instead.
                                    moved = true
                                    FileHandle.standardError.write("MUTE on\n".data(using: .utf8)!)
                                    self.mutate { $0.audioTracks[0].muted = true }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 700_000_000)
                                        FileHandle.standardError.write("MUTE off\n".data(using: .utf8)!)
                                        self.mutate { $0.audioTracks[0].muted = false }
                                    }
                                }
                                if moves < (args.contains("--handoff-none") ? 0 : 3), CACurrentMediaTime() - t0 > 1 + Double(moves) * 0.8 {
                                    moves += 1
                                    moved = true
                                    let second = self.project.clips.filter { $0.start > 0.5 }.map(\.id)
                                    if args.contains("--handoff-track") {
                                        // `--handoff-track`: the second copy goes up a track instead (V1→V2, A1→A2).
                                        self.mutate { p in
                                            let v2 = p.videoTracks[1].id, a2 = p.audioTracks[1].id
                                            for id in second { if let i = p.index(of: id) { p.clips[i].trackID = p.clips[i].kind == .audio ? a2 : v2 } }
                                        }
                                    } else {
                                        self.mutate { p in for id in second { if let i = p.index(of: id) { p.clips[i].start += 0.5 } } }
                                    }
                                }
                                if CACurrentMediaTime() - t0 > 0.5 { samples.append((CACurrentMediaTime(), self.playhead)) }
                                if CACurrentMediaTime() - t0 > 0.5, self.engine.shownTime != lastShown {
                                    let now = CACurrentMediaTime()
                                    if lastShown >= 0 { frameGap = max(frameGap, now - lastChange); if self.engine.shownTime < lastShown { backward += 1 } }
                                    lastShown = self.engine.shownTime
                                    lastChange = now
                                }
                                try? await Task.sleep(nanoseconds: 2_000_000)
                            }
                            var stall = 0.0, since = samples[0].wall
                            for i in 1..<samples.count {
                                if samples[i].head > samples[i - 1].head + 1e-6 { since = samples[i].wall } else { stall = max(stall, samples[i].wall - since) }
                            }
                            let drift = (samples.last!.head - samples[0].head) - (samples.last!.wall - samples[0].wall)
                            FileHandle.standardError.write(String(format: "HANDOFF longest still %.0f ms, drift %.0f ms, playing=%@ len=%.1f, moves %d, longest between viewer frames %.0f ms, backward %d\n",
                                                                  stall * 1000, drift * 1000, self.isPlaying ? "yes" : "no", len, moves, frameGap * 1000, backward).data(using: .utf8)!)
                        }
                    }
                }
                if args.contains("--magic") {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalMagic.run("", model: self)
                }
                if args.contains("--magic-ask") {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    // `--magic-tab claude|chatgpt|local` picks the tab first.
                    if let k = args.firstIndex(of: "--magic-tab"), args.count > k + 1, let tab = MagicAgent.Tab(rawValue: args[k + 1]) {
                        MagicAgent.shared.tab = tab
                    }
                    self.showAgentPanel(true)
                    // `--magic-reopen` (testing): close the popover and open it again, as after looking around.
                    if args.contains("--magic-reopen") {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        self.showAgentPanel(false)
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        FileHandle.standardError.write("MAGIC REOPEN kept \"\(MagicAgent.shared.prompt)\"\n".data(using: .utf8)!)
                        self.showAgentPanel(true)
                    }
                }
                // `--magic-note` (testing): shows a sample finished note.
                if args.contains("--magic-note") {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    MagicAgent.shared.note = MagicAgent.Note(agent: .chatgpt, text: "I cut it from 12 seconds to 8, took out the repeated shots, and timed the cuts to the music. Your library has no sound effects, so I couldn't add any.", changed: true, detail: "GPT-6.2-Sol · Low · 56s")
                }
                // `--magic-local "request"` (testing): Local Magic with a request, read on this Mac.
                if let k = args.firstIndex(of: "--magic-local"), args.count > k + 1 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalMagic.run(args[k + 1], model: self)
                }
                // `--magic-ai claude|chatgpt "request"` (testing): Magic with an AI, logged to stderr.
                if let k = args.firstIndex(of: "--magic-ai"), args.count > k + 1,
                   let kind = MagicAgent.Kind(rawValue: args[k + 1]) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let request = args.count > k + 2 && !args[k + 2].hasPrefix("--") ? args[k + 2] : ""
                    MagicAgent.shared.start(request: request, with: kind, model: self)
                }
                if args.contains("--curve-menu") {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    let (menu, current) = CurveMenu.menu(selection: .easeIn, rising: true) { _ in }
                    menu.popUp(positioning: current, at: NSPoint(x: 400, y: 600), in: nil)
                }
                // `--queue-exports <dir>`: queues a 4K HEVC and a WAV export, for checking the queue.
                if let k = args.firstIndex(of: "--queue-exports"), args.count > k + 1 {
                    let dir = URL(fileURLWithPath: args[k + 1])
                    var video = ExportSettings()
                    video.height = 2160
                    video.codec = .hevc
                    var audio = ExportSettings()
                    audio.format = .wav
                    self.exports.add(project: self.project, media: self.media, settings: video, url: dir.appendingPathComponent("queued_4k.mp4"))
                    self.exports.add(project: self.project, media: self.media, settings: audio, url: dir.appendingPathComponent("queued.wav"))
                }
                if args.contains("--viewer-fullscreen") {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self.toggleViewerFullScreen()
                }
            } else if !args.contains("--selftest") {
                // Files that opened the app have arrived by the time launching ends.
                for _ in 0..<100 where AppDelegate.shared?.launching == true { try? await Task.sleep(nanoseconds: 20_000_000) }
                if !self.isBackground { self.restoreIfNeeded() }
            }
        }
        if audioScrub, !background { scrubber.warmUp() }
        if !CommandLine.arguments.contains("--selftest") {
            autosaveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autosaveIfIdle() }
            }
        }
    }

    // MARK: Autosave and recovery

    private var autosaveTimer: Timer?
    private(set) var lastEdit = Date.distantPast
    private var lastRecovered: SavedDocument?
    private let autosaveQueue = DispatchQueue(label: "tancut.autosave", qos: .utility)
    private var autosaveInFlight = false

    deinit {
        if gateActive { PlaybackGate.endPlayback() }
    }

    /// Unsaved work on an untitled project is kept here, and reopened on the next launch (one for each tab).
    var recoveryURL: URL {
        let dir = TanCut.supportDirectory().appendingPathComponent("Recovery",isDirectory:true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Test launches (`--open`, `--selftest`) keep theirs apart, so they never touch a real tab's.
        let args = CommandLine.arguments
        if args.contains("--open") || args.contains("--selftest") {
            return dir.appendingPathComponent(slot.isEmpty ? "Untitled (test).room" : "Untitled (test) \(slot).room")
        }
        return dir.appendingPathComponent(slot.isEmpty ? "Untitled.room" : "Untitled \(slot).room")
    }

    /// This tab's own name for a setting it keeps between launches.
    private func slotKey(_ key: String) -> String { slot.isEmpty ? key : key + "." + slot }

    /// What to reopen at launch: a project file's path, or "untitled" for the recovery copy.
    private var lastSession: String? {
        get { UserDefaults.standard.string(forKey: slotKey("lastSession")) }
        set {
            guard !CommandLine.arguments.contains("--open"), !CommandLine.arguments.contains("--selftest") else { return }
            UserDefaults.standard.set(newValue, forKey: slotKey("lastSession"))
        }
    }

    /// The tab is closed for good: what it kept for next time goes.
    func forgetSlot() {
        if cutRecoveryPending && !CommandLine.arguments.contains("--selftest") { return }
        storageEpoch &+= 1
        PreparedCutFile.clearRecovery(recoveryURL)
        lastSession = nil
        recoveryFor = nil
        autosaveTimer?.invalidate()
        autosaveTimer = nil
    }

    /// Settings > General > Auto-save. On (the default), a saved project is written in place as you edit.
    /// Off, the project file changes only on Save; edits still go to the recovery copy, so a crash loses nothing.
    static let autosaveKey = "autosave"
    static var autosaves: Bool { UserDefaults.standard.object(forKey: autosaveKey) as? Bool ?? true }
    /// The project file the recovery copy holds unsaved changes to, when Auto-save is off.
    private var recoveryFor: String? {
        get { UserDefaults.standard.string(forKey: slotKey("recoveryFor")) }
        set {
            guard !CommandLine.arguments.contains("--open"), !CommandLine.arguments.contains("--selftest") else { return }
            UserDefaults.standard.set(newValue, forKey: slotKey("recoveryFor"))
        }
    }

    /// Two seconds after the last change, and never in the middle of a drag: a saved project is
    /// saved in place (or, with Auto-save off, kept in the recovery copy), and untitled work goes to the recovery copy.
    /// Encodes and writes atomically on a background queue so Dropbox/iCloud/disk fsync never stalls playback.
    private func autosaveIfIdle() {
        guard !cutInFlight, !cutRecoveryPending, isDirty, liveSnapshot == nil, !needsRestore, !autosaveInFlight, Date().timeIntervalSince(lastEdit) > 2 else { return }
        if let url = fileURL, Self.autosaves {
            // Copies dropped from Photos while it was unsaved go beside the project first.
            adoptHeldMedia(projectDir: url.deletingLastPathComponent())
            var saved = document
            let snapshot = document
            saved.project.stampRelativePaths(projectDir: url.deletingLastPathComponent())
            let removeRecovery = recoveryFor != nil
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok = (try? PreparedCutFile.save(saved,to:url)) != nil
                if ok && removeRecovery { PreparedCutFile.clearRecovery(recURL) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok, self.fileURL == url else { return }
                        self.recoveryFor = nil
                        self.lastRecovered = nil
                        self.lastSession = url.path
                        if self.document == snapshot {
                            self.isDirty = false
                            self.transcriptReuse.saved(snapshot.project)
                        }
                    }
                }
            }
        } else if let url = fileURL {
            guard lastRecovered != document else { return }
            let snapshot = document
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok = (try? PreparedCutFile.save(snapshot,to:recURL)) != nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok, self.fileURL == url else { return }
                        self.lastRecovered = snapshot
                        self.recoveryFor = url.path
                        self.lastSession = url.path
                    }
                }
            }
        } else if !hasLibraryContent {
            let recURL = recoveryURL
            autosaveQueue.async { PreparedCutFile.clearRecovery(recURL) }
            if lastSession == "untitled" { lastSession = nil }
        } else if lastRecovered != document {
            let snapshot = document
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok = (try? PreparedCutFile.save(snapshot,to:recURL)) != nil
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok, self.fileURL == nil else { return }
                        self.lastRecovered = snapshot
                        self.recoveryFor = nil
                        self.lastSession = "untitled"
                    }
                }
            }
        }
    }

    func autosaveNow() {
        guard !cutRecoveryPending else { return }
        storageEpoch &+= 1
        // Not reopened yet: what it keeps on disk is left as it is.
        guard !needsRestore, isDirty || liveSnapshot != nil else { return }
        autosaveQueue.sync {}
        commitLive()
        if let url = fileURL, Self.autosaves {
            guard isDirty else { return }
            write(to: url)
            lastSession = url.path
        } else if let url = fileURL {
            // Auto-save off: the file is left alone, and the changes wait in the recovery copy.
            guard isDirty, lastRecovered != document else { return }
            if (try? PreparedCutFile.save(document,to:recoveryURL)) != nil {
                lastRecovered = document
                recoveryFor = url.path
                lastSession = url.path
            }
        } else if !hasLibraryContent {
            PreparedCutFile.clearRecovery(recoveryURL)
            if lastSession == "untitled" { lastSession = nil }
        } else if isDirty, lastRecovered != document {
            if (try? PreparedCutFile.save(document,to:recoveryURL)) != nil {
                lastRecovered = document
                recoveryFor = nil
                lastSession = "untitled"
            }
        }
    }

    /// Unsaved changes are let go: the recovery copy is removed, and the project counts as unchanged.
    func dropUnsaved() {
        guard !cutRecoveryPending else { return }
        storageEpoch &+= 1
        PreparedCutFile.clearRecovery(recoveryURL)
        recoveryFor = nil
        lastRecovered = nil
        isDirty = false
        if fileURL == nil, lastSession == "untitled" { lastSession = nil }
    }

    /// Opens whatever was being worked on last time: the project file, or untitled work from the
    /// recovery copy. Nothing to reopen leaves the empty project that's already there.
    func restoreIfNeeded() {
        guard needsRestore else { return }
        needsRestore = false
        restoreLastSession()
    }

    private func restoreLastSession() {
        guard let last = lastSession else { return }
        if last == "untitled" {
            guard let data = try? Data(contentsOf: recoveryURL),
                  let doc = try? JSONDecoder().decode(SavedDocument.self, from: data) else { return }
            restoreRecovery(doc, url: nil)
        } else if FileManager.default.fileExists(atPath: last) {
            let url = URL(fileURLWithPath: last)
            open(url: url)
            // Unsaved changes to it from last time (Auto-save off) come back, still unsaved.
            if recoveryFor == last, let data = try? Data(contentsOf: recoveryURL),
               var doc = try? JSONDecoder().decode(SavedDocument.self, from: data) {
                doc.project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
                restoreRecovery(doc, url: url)
            }
        }
    }

    /// Compare against the normalized in-memory state. Loading a legacy document
    /// creates a default timeline ID and may resolve bookmarks, neither is an edit.
    func restoreRecovery(_ doc: SavedDocument, url: URL?) {
        guard doc.library?.valid != false else {
            importError = ui("恢复文件的时间线索引损坏，未载入该项目。","The recovery file has a damaged timeline index. The project was left closed.")
            return
        }
        load(doc.project, url: url, offerLocate: true, library: doc.library, edits: doc.edits)
        lastRecovered = document
        isDirty = true
    }

    func open(url: URL) {
        do {
            var doc = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url))
            guard doc.library?.valid != false else { throw CocoaError(.fileReadCorruptFile) }
            doc.project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
            load(doc.project, url: url, offerLocate: true, library: doc.library, edits: doc.edits)
            noteRecent(url)
            // Test launches (`--open`, `--selftest`) don't change what opens next time.
            if !CommandLine.arguments.contains("--selftest"), !CommandLine.arguments.contains("--open") { lastSession = url.path }
        } catch {
            importError = "Couldn't open \(url.lastPathComponent)."
        }
    }

    var title: String {
        if needsRestore, let last = lastSession, last != "untitled" { return URL(fileURLWithPath: last).deletingPathExtension().lastPathComponent }
        return book.name ?? fileURL?.deletingPathExtension().lastPathComponent ?? project.exportName ?? ui("未命名","Untitled")
    }
    /// For its tab: unsaved changes, including ones waiting in a tab not reopened yet.
    var showsUnsaved: Bool {
        guard needsRestore, let last = lastSession else { return isDirty }
        return last == "untitled" || recoveryFor == last
    }
    /// The project file open in this tab (or to be, once it's reopened).
    var pendingRecovery: URL? { needsRestore && lastSession == "untitled" ? recoveryURL : nil }
    var openPath: String? {
        if needsRestore, let last = lastSession, last != "untitled" { return last }
        return fileURL?.standardizedFileURL.path
    }
    /// Nothing in it: opening something can use this tab rather than a new one.
    var isBlank: Bool {
        !needsRestore && fileURL == nil && !hasLibraryContent
    }

    // MARK: Tabs in the background

    /// Sent behind another tab: playback stops and the player lets go of its frames and sound.
    func suspend() {
        leaveSource()
        stopInterviewPreview()
        interview.cancel()
        guard !isBackground else { return }
        if isPlaying { pause() }
        commitLive()
        skim(to: nil)
        sourcePreview.clear()
        isBackground = true
        rebuildOnWake = true
        engine.unload()
        scrubber.shutDown()
    }

    /// Brought to the front again: the settings shared by all tabs are read again and the player is rebuilt.
    func resume() {
        let d = UserDefaults.standard
        if let v = d.object(forKey: "skimming") as? Bool, v != skimming { skimming = v }
        if let v = d.object(forKey: "thumbnails") as? Bool, v != thumbnails { thumbnails = v }
        if d.bool(forKey: "stickyEdges") != sticky { sticky = d.bool(forKey: "stickyEdges") }
        if d.bool(forKey: "loopPlayback") != loop { loop = d.bool(forKey: "loopPlayback") }
        if d.bool(forKey: "audioScrub") != audioScrub { audioScrub = d.bool(forKey: "audioScrub") }
        guard isBackground else { return }
        isBackground = false
        if audioScrub { scrubber.warmUp() }
        if AppDelegate.shared?.launching != true { restoreIfNeeded() }
        if rebuildOnWake { rebuildOnWake = false; setNeedsRebuild() }
        reloadChangedMedia()
        Task { await syncFolders() }
    }
    var canUndo: Bool { !eventUndo.isEmpty || !undoStack.isEmpty || liveSnapshot != nil || undoableCut != nil }
    var canRedo: Bool { !eventRedo.isEmpty || !redoStack.isEmpty || redoableCut != nil }

    // MARK: Mutation & undo

    /// One undoable change.
    func mutate(_ body: (inout Project) -> Void) {
        guard !cutRecoveryPending else { return }
        commitLive()
        var p = project
        body(&p)
        refreshPlacedCaptions(in:&p,prior:project)
        p.sanitize()
        guard p != project, captionWriteAllowed(p) else { return }
        // Repair the old one-lane offset on the next captioned insertion.
        // A user scrolled deeper into the A/V tracks keeps that viewport.
        let revealCaptions:Bool = {
            guard view.scrollY > 0, view.scrollY <= lastCaptionSpace + 0.5 else { return false }
            let old = Set(project.captionedClips.map(\.id))
            return p.captionedClips.contains { !old.contains($0.id) }
        }()
        eventRedo.removeAll()
        undoStack.append(project)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        redoKnown.removeAll()
        project = p
        didChange()
        if revealCaptions { setView(scrollY:0) }
    }

    /// A change that belongs to the last undo step (Magic's captions on the cut it just made): one Undo takes
    /// back both. With nothing to undo, it's a step of its own.
    func amendLastStep(_ body: (inout Project) -> Void) {
        guard !cutRecoveryPending else { return }
        commitLive()
        guard !undoStack.isEmpty else { return mutate(body) }
        var p = project
        body(&p)
        refreshPlacedCaptions(in:&p,prior:project)
        p.sanitize()
        guard p != project, captionWriteAllowed(p) else { return }
        redoStack.removeAll()
        redoKnown.removeAll()
        project = p
        didChange()
    }

    /// Continuous change (drag, slider). Coalesces into a single undo step.
    func live(autoCommit: Bool = true, _ body: (inout Project) -> Void) {
        guard !cutRecoveryPending else { return }
        var p = project
        body(&p)
        refreshPlacedCaptions(in:&p,prior:project)
        guard p != project, captionWriteAllowed(p) else { return }
        if liveSnapshot == nil { liveSnapshot = project }
        let gainsChanged = p.audioTracks.count == project.audioTracks.count
            && zip(p.audioTracks, project.audioTracks).contains { $0.gainDB != $1.gainDB }
        project = p
        // Track gain drags take effect immediately on `AudioStream` without waiting for the 30ms rebuild timer.
        if gainsChanged {
            engine.audio.setTrackGains(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, Float(dbToLinear($0.gainDB))) }))
        }
        // So does a drag on an equalizer's curve.
        engine.audio.setEqualizers(project.equalizerSpans)
        isDirty = true
        setNeedsRebuild()
        liveTimer?.invalidate()
        liveTimer = nil
        if autoCommit {
            liveTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.commitLive() }
            }
        }
    }

    /// Throws away a live change that hasn't been committed: back to how it was, with no undo step.
    func discardLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        guard let snapshot = liveSnapshot else { return }
        liveSnapshot = nil
        project = snapshot
        setNeedsRebuild()
    }

    func commitLive() {
        liveTimer?.invalidate()
        liveTimer = nil
        guard let snapshot = liveSnapshot else { return }
        liveSnapshot = nil
        if snapshot != project {
            undoStack.append(snapshot)
            eventRedo.removeAll()
            redoStack.removeAll()
        redoKnown.removeAll()
        }
    }

    func undo() {
        guard !cutInFlight && !cutRecoveryPending else { return }
        commitLive()
        if replayEvent(redo:false) { return }
        if let id = undoableCut { queueCutHistory(id, redo:false); return }
        guard var prev = undoStack.popLast() else { return }
        redoStack.append(project)
        redoKnown.append(Set(prev.assets.map(\.id)))
        // Keep file metadata from the current library; editorial audio defaults follow the edit.
        prev.assets = Self.restoring(prev.assets, into: project.assets)
        // Except items whose file was deleted from a linked folder, unless this step's clips use them.
        let usedThen = Set(prev.clips.compactMap(\.assetID)).union(book.referenced)
        prev.assets.removeAll { droppedFromDisk.contains($0.id) && !usedThen.contains($0.id) }
        Self.keepFolders(&prev, from: project, importing: importingFolders)
        // Magic's prompt history isn't undone either.
        prev.magicHistory = project.magicHistory
        project = prev
        didChange()
    }

    /// Linked folders follow the library: those of either version that still hold something are kept.
    private static func keepFolders(_ p: inout Project, from now: Project, importing: Set<UUID>) {
        var folders = now.folders ?? []
        for f in p.folders ?? [] where !folders.contains(where: { $0.id == f.id }) { folders.append(f) }
        p.folders = folders.isEmpty ? nil : folders
        let hidden = Array(Set((p.hiddenMedia ?? []) + (now.hiddenMedia ?? [])))
        p.hiddenMedia = hidden.isEmpty ? nil : hidden
        p.pruneFolders(keeping: importing)
    }

    /// The library now, with any items from `earlier` that are missing put back where they were.
    private static func audioDefaults(in project: Project) -> [UUID:Int32] {
        Dictionary(uniqueKeysWithValues: project.assets.compactMap { asset in
            asset.audioStreamID.map { (asset.id, $0) }
        })
    }

    private static func restoring(_ earlier: [MediaAsset], into now: [MediaAsset]) -> [MediaAsset] {
        let current = Dictionary(now.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let earlierIDs = Set(earlier.map(\.id))
        return earlier.map { prior in
            var kept = current[prior.id] ?? prior
            kept.audioStreamID = prior.audioStreamID
            return kept
        } + now.filter { !earlierIDs.contains($0.id) }
    }

    func redo() {
        guard !cutInFlight && !cutRecoveryPending else { return }
        commitLive()
        if replayEvent(redo:true) { return }
        if let id = redoableCut { queueCutHistory(id, redo:true); return }
        guard var next = redoStack.popLast() else { return }
        let known = redoKnown.popLast() ?? []
        undoStack.append(project)
        // Items the step deleted go again; everything else in the library stays as it is now.
        let deleted = known.subtracting(next.assets.map(\.id)).subtracting(book.referenced)
        let audioDefaults = Self.audioDefaults(in: next)
        let savedIDs = Set(next.assets.map(\.id))
        next.assets = project.assets.filter { !deleted.contains($0.id) }.map { asset in
            var kept = asset
            if savedIDs.contains(asset.id) { kept.audioStreamID = audioDefaults[asset.id] }
            return kept
        }
        Self.keepFolders(&next, from: project, importing: importingFolders)
        next.magicHistory = project.magicHistory
        project = next
        didChange()
    }

    /// Imported media is retained across Undo. Its initial transcript must follow
    /// it, without creating a late Undo step in the middle of a user's edit.
    func installTranscriptImport(_ draft: TranscriptEdition, id: UUID, source: TranscriptSource) {
        guard project.asset(id) != nil, project.sourceCaptions?[id] == nil,
              !cutInFlight, !cutRecoveryPending else { return }
        func adopt(_ p: inout Project) {
            if p.sourceCaptions?[id] == nil { draft.attach(to:&p,owner:id,source:source,reviewing:false) }
        }
        adopt(&project)
        for i in undoStack.indices { adopt(&undoStack[i]) }
        for i in redoStack.indices { adopt(&redoStack[i]) }
        if liveSnapshot != nil { adopt(&liveSnapshot!) }
        isDirty = true
        if contentSession.document.assetID == id { refreshContent() }
        resolveWaitingCaptions()
    }

    private func didChange() {
        if let source = browser.target, let current = project.asset(source.id),
           source.audioStreamID != current.audioStreamID {
            contentSession.stop()
            browser.open(current, model: self)
            if sourceReviewID == source.id { browser.show(self) }
        }
        if !captionSelection.isEmpty {
            let ids = Set(captionBlocks.map(\.id))
            let valid = captionSelection.intersection(ids)
            if valid != captionSelection { captionSelection = valid }
        }
        if project.captions == nil { captionsFocused = false }
        // Muting, soloing and track gain are heard at once, not after the rebuild.
        engine.audio.setAudible(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, project.isAudible($0)) }))
        engine.audio.setTrackGains(Dictionary(uniqueKeysWithValues: project.audioTracks.map { ($0.id, Float(dbToLinear($0.gainDB))) }))
        engine.audio.setEqualizers(project.equalizerSpans)
        let valid = selection.intersection(Set(project.clips.map(\.id)))
        if valid != selection { selection = valid }
        isDirty = true
        // Preserve the A/V divider on video-track changes, but never scroll
        // a newly created caption lane behind the ruler. This also handles
        // dropping on “+ Video” and creating C1 in the same transaction.
        let above = rowsAbove, space = TimelineLayout.captionSpace(project)
        if lastRowsAbove > 0, above != lastRowsAbove || space != lastCaptionSpace {
            let anchored = view.scrollY + above - lastRowsAbove
            if space > lastCaptionSpace || (space > 0 && view.scrollY <= 0) {
                setView(scrollY:min(0,anchored))
            } else if space < lastCaptionSpace {
                setView(scrollY:max(min(0,view.scrollY),anchored))
            } else {
                setView(scrollY:anchored)
            }
        } else {
            clampView()
        }
        setNeedsRebuild()
    }

    /// Set while the magic show is building a cut, so the player isn't rebuilt every frame.
    var rebuildSuspended = false {
        didSet { if !rebuildSuspended { setNeedsRebuild() } }
    }

    func setNeedsRebuild() {
        if isBackground { rebuildOnWake = true; return }
        guard !rebuildPending, !rebuildSuspended else { return }
        rebuildPending = true
        let wait = max(0, 0.03 - (CACurrentMediaTime() - lastRebuild))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.rebuildNow() }
        }
    }

    /// Applies a change waiting to be rebuilt now, so the viewer shows it before anything else moves (a zoom
    /// dot dragged on its graph: the curve first, then the playhead to the dot).
    func flushRebuild() {
        rebuildNow()
    }

    private func rebuildNow(refreshPlayer: Bool = true) {
        guard rebuildPending else { return }
        rebuildPending = false
        if isBackground { rebuildOnWake = true; return }
        lastRebuild = CACurrentMediaTime()
        engine.rebuild(project: project, media: media, at: playhead, refresh: refreshPlayer)
        // Defer full-timeline AudioScrubber re-rendering while actively playing so mute/solo/live edits
        // don't spin up a background full-length audio decode competing with playback.
        if audioScrub, !isPlaying { scrubber.prepare(project: project, media: media) }
        if isPlaying && engine.isEmpty { isPlaying = false }
    }

    // MARK: Transport

    /// When the viewer last drew (its display link, every screen refresh while the window is on screen).
    private var lastTick = 0.0
    /// Space was pressed while the viewer wasn't drawing (the window just opening, say): the clock starts with
    /// its next tick, so the picture and playhead start with it rather than jumping to catch up.
    private var startOnTick = false

    func tick() {
        lastTick = CACurrentMediaTime()
        if startOnTick {
            startOnTick = false
            if isPlaying { engine.play(from: playhead) }
        }
        if isPlaying {
            let dur = project.duration
            let span = project.playRange ?? (0, dur)
            // Looping: the engine starts over on its own, with no pause, once it's ready to.
            engine.loopSpan = loop && dur > 0 ? span : nil
            engine.serviceLoop()
            playhead = engine.takeWrap() && loop ? span.start : min(engine.currentTime, max(engine.duration, 0))
            // Within a frame of the end, or stopped by the player: start over when looping (with a
            // seek, when the engine isn't ready to loop by itself yet).
            if loop, !engine.loopsItself, span.end > 0, playhead >= span.end - 1 / project.fps || !engine.isPlaying {
                playhead = span.start
                engine.seek(to: span.start)
                engine.play()
            }
        } else if engine.loopSpan != nil {
            engine.loopSpan = nil
        }
        clock.update(time: playhead, fps: project.fps)
        // While scrubbing with sound, the meters show what's being heard.
        if !isPlaying, let s = lastScrubSound, CACurrentMediaTime() - s.at < AudioScrubber.snippet + 0.05 {
            meters.update(project: project, media: media, time: s.time, playing: true, quickRelease: true)
        } else {
            meters.update(project: project, media: media, time: playhead, playing: isPlaying)
        }
        for handler in tickHandlers { handler() }
    }

    /// Shows just the viewer, full screen, or goes back to the editor.
    func toggleViewerFullScreen() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        viewerOnly.toggle()
        if viewerOnly { ViewerScreen.enter(window) } else { ViewerScreen.exit(window) }
        // The viewer is rebuilt in its new place; give it a frame to show while paused.
        if !isPlaying {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                self.engine.seek(to: self.playhead)
            }
        }
    }

    /// What Loop repeats: the in/out range when there is one, otherwise the whole timeline.
    var loopSpan: (start: Double, end: Double) {
        project.playRange ?? (0, project.duration)
    }

    // MARK: Markers and in/out

    /// The marker the timeline is showing its panel for.
    @Published var editingMarker: UUID?

    /// Adds a marker at the playhead, or opens the one already there.
    func addMarker() {
        let t = project.snapFrame(playhead)
        if let here = project.markerList.first(where: { abs($0.time - t) < 0.5 / project.fps }) {
            editingMarker = here.id
            return
        }
        let m = Marker(time: t, name: ui("标记 \((project.markers?.count ?? 0) + 1)","Marker \((project.markers?.count ?? 0) + 1)"))
        mutate { p in p.markers = (p.markers ?? []) + [m] }
    }

    func updateMarker(_ id: UUID, _ change: (inout Marker) -> Void) {
        mutate { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            change(&p.markers![i])
        }
    }

    /// While dragging a flag: one undo step for the whole drag.
    func updateMarkerLive(_ id: UUID, _ change: (inout Marker) -> Void) {
        live(autoCommit: false) { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            change(&p.markers![i])
        }
    }

    /// Typing a marker's name: one undo step per pause in typing.
    func renameMarker(_ id: UUID, to name: String) {
        live { p in
            guard let i = p.markers?.firstIndex(where: { $0.id == id }) else { return }
            p.markers![i].name = name
        }
    }

    func setRangeEdgeLive(isIn: Bool, to t: Double) {
        live(autoCommit: false) { p in
            if isIn { p.inPoint = t } else { p.outPoint = t }
        }
    }

    func deleteMarker(_ id: UUID) {
        if editingMarker == id { editingMarker = nil }
        mutate { p in
            p.markers?.removeAll { $0.id == id }
            if p.markers?.isEmpty == true { p.markers = nil }
        }
    }

    /// Removes every marker (one undo step).
    func clearMarkers() {
        guard !(project.markers ?? []).isEmpty else { return }
        editingMarker = nil
        mutate { p in p.markers = nil }
    }

    func setInPoint() {
        let t = project.snapFrame(playhead)
        mutate { p in
            p.inPoint = t
            if let o = p.outPoint, o <= t { p.outPoint = nil }
        }
    }

    func setOutPoint() {
        let t = project.snapFrame(playhead)
        mutate { p in
            p.outPoint = t
            if let i = p.inPoint, i >= t { p.inPoint = nil }
        }
    }

    func clearRange() {
        guard project.inPoint != nil || project.outPoint != nil else { return }
        mutate { p in p.inPoint = nil; p.outPoint = nil }
    }

    func togglePlay() {
        if performSource(.playPause) { return }
        if let preview = interviewMonitor { preview.togglePlay(); return }
        isPlaying ? pause() : play()
    }

    /// Shows the frame at a time without moving the playhead; nil goes back to the playhead's frame.
    func skim(to t: Double?) {
        guard let t else {
            if skimTime != nil {
                skimTime = nil
                settleWork?.cancel()
                if !isPlaying { engine.returnFromSkim(to: playhead, cache: media.scrubCache) }
            }
            return
        }
        sourcePreview.endHover()
        guard skimming, !isPlaying, project.duration > 0 else { return }
        let time = min(max(0, project.snapFrame(t)), project.duration)
        guard time != skimTime else { return }
        skimTime = time
        previewScrub(at: time)
        scrubSound(at: time)
    }

    /// Space while skimming plays from where the skimmer is (the default, as in Final Cut), or from the
    /// playhead. Set in Settings > Shortcuts, under Play / Pause.
    static let playFromSkimmerKey = "playFromSkimmer"

    func play() {
        captionLocate.send()
        if editorArea != .timeline { focusArea(.timeline) }
        browser.stop()
        stopInterviewPreview()
        sourcePreview.clear()
        if let s = skimTime {
            if UserDefaults.standard.object(forKey: Self.playFromSkimmerKey) as? Bool ?? true {
                playhead = s
            } else {
                // The viewer was showing the skimmed frame: back to the playhead to play from there.
                engine.seek(to: playhead)
            }
        }
        skimTime = nil
        settleWork?.cancel()
        engine.endScrubFrames()
        guard project.duration > 0 else { return }
        rebuildNow()
        guard !engine.isEmpty else { return }
        let span = loopSpan
        if playhead >= project.duration - 1 / project.fps || (loop && project.playRange != nil && (playhead < span.start || playhead >= span.end - 1 / project.fps)) {
            playhead = span.start
            engine.seek(to: span.start)
        }
        // Looping: the start is made ready to follow the end right away.
        engine.loopSpan = loop ? span : nil
        // The window is on screen but the viewer hasn't drawn for a moment (it's only just starting): playing starts
        // on its next frame instead of now. Hidden behind another app, it plays at once, as before.
        let onScreen = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("main") == true && $0.occlusionState.contains(.visible) }
        if onScreen, CACurrentMediaTime() - lastTick > 0.1 {
            startOnTick = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.startOnTick, self.isPlaying else { return }
                self.startOnTick = false
                self.engine.play(from: self.playhead)
            }
        } else {
            engine.play(from: playhead)
        }
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        startOnTick = false
        engine.pause()
        engine.loopSpan = nil
        isPlaying = false
        let raw = engine.currentTime
        playhead = project.snapFrame(raw)
        // Skip a redundant exact seek when the viewer is already showing the paused frame — avoids flushing
        // the hardware decoder and re-decoding from the previous keyframe on large 4K long-GOP files.
        if abs(engine.shownTime - playhead) > engine.frameTolerance || engine.seekInFlight {
            engine.seek(to: playhead)
        } else {
            engine.setPausedTime(playhead)
        }
        engine.prepareScrub(at: playhead, cache: media.scrubCache)
        if audioScrub { scrubber.prepare(project: project, media: media) }
    }

    func seek(to time: Double) {
        if sourceReviewID != nil { focusArea(.timeline) }
        if auditionOnly { auditionSkipped = true }
        defer { clock.update(time:playhead,fps:project.fps);captionLocate.send() }
        stopInterviewPreview()
        sourcePreview.clear()
        skimTime = nil
        settleWork?.cancel()
        engine.endScrubFrames()
        if isPlaying {
            startOnTick = false
            engine.pause()
            isPlaying = false
        }
        playhead = max(0, project.snapFrame(time))
        engine.seek(to: playhead)
        engine.prepareScrub(at: playhead, cache: media.scrubCache)
    }

    /// Only moving drags use the proxy. A click and the end of a drag go directly
    /// to the exact player frame without first presenting a different picture.
    func scrub(to time: Double) {
        if sourceReviewID != nil { focusArea(.timeline) }
        if auditionOnly { auditionSkipped = true }
        defer { clock.update(time:playhead,fps:project.fps);captionLocate.send() }
        sourcePreview.clear()
        skimTime = nil
        if isPlaying {
            startOnTick = false
            engine.pause()
            isPlaying = false
        }
        playhead = max(0, project.snapFrame(time))
        previewScrub(at: playhead)
    }

    private func previewScrub(at time: Double) {
        settleWork?.cancel()
        if engine.showScrubFrame(at: time, cache: media.scrubCache) {
            engine.scheduleAudioPrime(at: time)
            settleSoon()
        } else {
            engine.endScrubFrames()
            engine.seek(to: time, primeAudio: false)
        }
    }

    /// Live-previews a paused edit at `time` (used while dragging keyframe/ramp graph dots): refreshes
    /// `engine.instruction` without kicking off a competing `AVPlayer` seek, and keeps the viewer on a
    /// single rendering pipeline throughout the drag so slow drags never flicker between two values.
    func previewAt(_ time: Double) {
        skimTime = nil
        settleWork?.cancel()
        guard !isPlaying else { return }
        let target = max(0, project.snapFrame(time))
        let moved = abs(target - playhead) > 1e-6
        playhead = target
        rebuildNow(refreshPlayer: false)
        if !engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.endScrubFrames()
            engine.seek(to: playhead, primeAudio: !moved)
        }
    }

    /// Ends a live keyframe/ramp drag and snaps the viewer back to `time` immediately via `ScrubCache`
    /// while the exact `AVPlayer` frame settles seamlessly in the background.
    func endPreview(returningTo time: Double) {
        skimTime = nil
        settleWork?.cancel()
        guard !isPlaying else { return }
        playhead = max(0, project.snapFrame(time))
        rebuildNow(refreshPlayer: false)
        if engine.showScrubFrame(at: playhead, cache: media.scrubCache) {
            engine.settleAfterScrub(to: playhead)
        } else {
            engine.endScrubFrames()
            engine.seek(to: playhead)
        }
    }

    private var settleWork: DispatchWorkItem?

    /// The exact frame once scrubbing or skimming rests (the playhead's, or the skimmer's).
    private func settleSoon() {
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isPlaying else { return }
            self.engine.endScrubFrames()
            self.engine.seek(to: self.skimTime ?? self.playhead)
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    func step(frames: Int) {
        seek(to: playhead + Double(frames) / project.fps)
    }

    func jumpToEdit(forward: Bool) {
        let points = project.editPoints
        let eps = 0.5 / project.fps
        if forward {
            if let t = points.first(where: { $0 > playhead + eps }) { seek(to: t) }
        } else {
            if let t = points.last(where: { $0 < playhead - eps }) { seek(to: t) }
        }
    }

    // MARK: Zoom

    // Every change to zoom or scroll goes through `setView`, so the canvas, the scroll bars and the
    // wheel all agree on one set of limits and nothing can fight over the position.

    /// Seconds of timeline that can be scrolled to: the content plus working room after it.
    var extent: Double { max(30, project.duration * 1.3 + 10) }

    /// Fully zoomed out shows exactly `extent`.
    var minPPS: CGFloat { max(TimelineViewState.minPPS, view.viewWidth / CGFloat(extent)) }
    var maxScrollX: CGFloat { max(0, CGFloat(extent) * view.pps - view.viewWidth) }

    var rowsContent: CGFloat {
        TimelineLayout.fixedHeight + TimelineLayout.captionSpace(project)
            + CGFloat(project.videoTracks.count + project.audioTracks.count) * (view.rowHeight + TimelineLayout.gap)
    }
    var rowsVisible: CGFloat {
        max(40, view.viewHeight - TimelineLayout.trackTop(hasAgentLane: interview.visibleLane(on: self) != nil))
    }

    /// Distance from the top of the tracks to the middle of the gap between video and audio.
    /// That gap is the vertical "home" of the timeline: the centre of the scroll bar.
    var rowsAbove: CGFloat {
        TimelineLayout.captionSpace(project) + TimelineLayout.zone
            + CGFloat(project.videoTracks.count) * (view.rowHeight + TimelineLayout.gap) + TimelineLayout.divider / 2
    }

    /// The vertical bar is a window onto a taller "world" whose middle is the video/audio gap, so a
    /// centred thumb always puts that gap in the middle of the view, however many tracks are on
    /// either side. The world is at least big enough to reach both ends of the tracks, and grows as
    /// rows get taller so the thumb's length shows the zoom.
    var rowsWorld: CGFloat {
        let zoomed = rowsVisible * view.rowHeight / TimelineViewState.rowRange.lowerBound
        return max(rowsVisible, zoomed, 2 * rowsAbove, 2 * (rowsContent - rowsAbove))
    }

    /// Fraction of the vertical bar the thumb covers.
    var rowWindow: CGFloat { rowsVisible / rowsWorld }

    /// The same fraction as it would be at another row height.
    func rowWindow(rowHeight r: CGFloat) -> CGFloat {
        let tracks = CGFloat(project.videoTracks.count + project.audioTracks.count)
        let captions = TimelineLayout.captionSpace(project)
        let above = captions + TimelineLayout.zone + CGFloat(project.videoTracks.count) * (r + TimelineLayout.gap) + TimelineLayout.divider / 2
        let content = TimelineLayout.fixedHeight + captions + tracks * (r + TimelineLayout.gap)
        let zoomed = rowsVisible * r / TimelineViewState.rowRange.lowerBound
        return rowsVisible / max(rowsVisible, zoomed, 2 * above, 2 * (content - above))
    }

    /// `scrollY` is how far the top of the tracks is above the top of the view; it goes negative
    /// when the tracks sit lower than the top.
    var minScrollY: CGFloat { rowsAbove - rowsWorld / 2 }
    var maxScrollY: CGFloat { rowsAbove + rowsWorld / 2 - rowsVisible }
    var centeredScrollY: CGFloat { rowsAbove - rowsVisible / 2 }

    /// A point in the tracks split into fixed-height space above it (ruler zones, gaps, the divider)
    /// and how many rows' worth of height lie above it, so it can be found again at another row height:
    /// `fixed + rows * rowHeight`.
    func rowAnchor(at y: CGFloat) -> (fixed: CGFloat, rows: CGFloat) {
        let r = view.rowHeight
        var segments: [(length: CGFloat, row: Bool)] = [(TimelineLayout.captionSpace(project) + TimelineLayout.zone, false)]
        for _ in project.videoTracks { segments += [(r, true), (TimelineLayout.gap, false)] }
        segments.append((TimelineLayout.divider, false))
        for _ in project.audioTracks { segments += [(r, true), (TimelineLayout.gap, false)] }
        segments.append((TimelineLayout.zone, false))
        var fixed = min(0, y), rows: CGFloat = 0, pos: CGFloat = 0
        for s in segments {
            let take = min(max(y - pos, 0), s.length)
            if s.row { rows += take / r } else { fixed += take }
            pos += s.length
        }
        fixed += max(0, y - pos)
        return (fixed, rows)
    }

    func centerRows() {
        setView(scrollY: centeredScrollY)
    }

    /// How a timeline opens (at launch, and when a project opens): rows as tall as fit the panel with every
    /// track and the add-track zones above and below in view (no taller than usual, no shorter than the
    /// smallest), centred. When they can't all fit, the tracks start at the top (the add-video zone first), with
    /// no empty space above, and the rest are scrolled to.
    func fitRows() {
        // The track headers run on past the timeline, alongside the scroll bar under it: the add-audio zone,
        // only a label on the headers' side, can sit level with the bar.
        let visible = rowsVisible + RangeBarStyle.thickness
        let tracks = CGFloat(max(1, project.videoTracks.count + project.audioTracks.count))
        let room = visible - TimelineLayout.fixedHeight - TimelineLayout.captionSpace(project) - 6
        setView(rowHeight: min(62, room / tracks - TimelineLayout.gap))
        if rowsContent <= visible {
            setView(scrollY: (rowsContent - visible) / 2)
        } else {
            setView(scrollY: 0)
        }
    }

    func setView(pps: CGFloat? = nil, scrollX: CGFloat? = nil, scrollY: CGFloat? = nil, rowHeight: CGFloat? = nil) {
        if let rowHeight {
            let r = min(TimelineViewState.rowRange.upperBound, max(TimelineViewState.rowRange.lowerBound, rowHeight.rounded()))
            if r != view.rowHeight { view.rowHeight = r }
        }
        let p = min(TimelineViewState.maxPPS, max(minPPS, pps ?? view.pps))
        if p != view.pps { view.pps = p }
        let x = min(max(0, scrollX ?? view.scrollX), maxScrollX)
        if x != view.scrollX { view.scrollX = x }
        let y = min(max(minScrollY, scrollY ?? view.scrollY), maxScrollY)
        if y != view.scrollY { view.scrollY = y }
        lastRowsAbove = rowsAbove
        lastCaptionSpace = TimelineLayout.captionSpace(project)
    }

    func clampView() { setView() }

    private var lastRowsAbove: CGFloat = 0
    private var lastCaptionSpace: CGFloat = 0

    /// Zooms around the playhead: it keeps its place on screen, or is brought to the centre if it was off screen.
    func setZoom(_ newPPS: CGFloat) {
        view.needsInitialFit = false
        let old = view.pps
        let pps = min(TimelineViewState.maxPPS, max(minPPS, newPPS))
        guard abs(pps - old) > 1e-9 else { return }
        let px = CGFloat(playhead) * old - view.scrollX
        let anchor = (px >= 0 && px <= view.viewWidth) ? px : view.viewWidth / 2
        setView(pps: pps, scrollX: CGFloat(playhead) * pps - anchor)
    }

    func zoom(by factor: CGFloat) {
        setZoom(view.pps * factor)
    }

    func zoomToFit() {
        let d = max(project.duration, 1)
        setView(pps: (view.viewWidth - 80) / CGFloat(d), scrollX: 0)
    }

    // MARK: Import

    static var importTypes: [UTType] { MediaFolder.types }

    func showImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = Self.importTypes
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    /// `offerMatch` asks about matching the sequence to the first video; off for imports by an agent.
    /// A folder brings in everything in it (and in the folders inside it) and stays linked to it: the Media
    /// panel shows it as a folder, and files added to it later come in too.
    func importFiles(_ urls: [URL], offerMatch offer: Bool = true, then completion: (([MediaAsset]) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        importCount += 1
        let event = selectedEvent?.id
        Task {
            var files: [String] = []
            var linked: [MediaFolder] = []
            var opened: String?
            for url in urls {
                let path = url.standardizedFileURL.path
                let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                if MediaFolder.isFolder(path), !isPackage {
                    let (folder, nested) = linkFolder(path)
                    if let folder { linked.append(folder); importingFolders.insert(folder.id) }
                    if nested { opened = path }
                    files += await Task.detached { MediaFolder.mediaFiles(in: path) }.value.filter { !project.isHidden($0) }
                } else {
                    // Brought in by hand: no longer left out of its folder.
                    project.hiddenMedia?.removeAll { MediaFolder.contains($0, path) }
                    files.append(path)
                }
            }
            importCount += files.count
            importCount -= 1
            var imported: [MediaAsset] = []
            var failed: [String] = []
            var returned = Set<UUID>()
            for path in files {
                defer { importCount -= 1 }
                if let existing = project.assets.first(where: { $0.path == path }) {
                    // Already in the library: if it went missing (or its file was replaced) and the file is
                    // there now, it's opened again.
                    returned.insert(existing.id)
                    imported.append(existing)
                    continue
                }
                guard !pendingImports.contains(path) else { continue }
                pendingImports.insert(path)
                defer { pendingImports.remove(path) }
                if var asset = await media.importFile(URL(fileURLWithPath: path)) {
                    asset.bookmark = Bookmark.make(path)
                    project.assets.append(asset)
                    if let event { assignEvent([asset.id], to: event) }
                    isDirty = true
                    imported.append(asset)
                    if offer { offerMatch(asset) }
                } else {
                    // Not tried again when its folder is next looked at.
                    unreadable.insert(path)
                    failed.append(URL(fileURLWithPath: path).lastPathComponent)
                }
            }
            if !returned.isEmpty {
                await reopenReturned(returned)
                imported = imported.map { a in project.asset(a.id) ?? a }
            }
            for f in linked { importingFolders.remove(f.id) }
            let before = project.folders
            project.pruneFolders(keeping: importingFolders)
            for f in linked where project.folders?.contains(where: { $0.id == f.id }) != true {
                importError = "There's no media in “\(f.name)”."
            }
            if project.folders != before { objectWillChange.send() }
            if !failed.isEmpty {
                let hint = FFmpeg.binary == nil ? " Install ffmpeg to import formats macOS can't decode." : ""
                let shown = failed.prefix(8).joined(separator: ", ") + (failed.count > 8 ? " and \(failed.count - 8) more" : "")
                importError = "Couldn't import " + shown + "." + hint
            }
            // Brought in by hand (not by an agent, or found in a linked folder): shown where it sits in Media,
            // picked and scrolled to, so it's clear what came in.
            if offer, eventFilter == .all { showImported(imported, folders: linked, opened: opened) }
            else if offer {
                let visible = Set(eventAssets.map(\.id))
                let added = imported.filter { visible.contains($0.id) }
                if !added.isEmpty {
                    mediaFolder = nil
                    folderSelection = []
                    mediaSelection = Set(added.map(\.id))
                }
            }
            completion?(imported)
        }
    }

    /// Nothing picked in Media (after a drop on the timeline, say: the new clips there are what's picked).
    func clearMediaPicks() {
        mediaSelection = []
        folderSelection = []
        incomingSelection = []
    }

    /// The library item behind the clip selected on the timeline (the first, if several), for Reveal in Media.
    var revealableAsset: MediaAsset? {
        project.clips.filter { selection.contains($0.id) }.sorted { $0.start < $1.start }
            .lazy.compactMap { $0.assetID.flatMap { self.project.asset($0) } }.first
    }

    /// Reveal in Media (⇧F, as Final Cut's Reveal in Browser): the clip's file is opened in Media, in its folder,
    /// picked and scrolled to. The timeline's selection is left as it is.
    func revealInMedia(_ clipID: UUID? = nil) {
        let asset = clipID.flatMap { project.clip($0)?.assetID }.flatMap { project.asset($0) } ?? revealableAsset
        guard let asset else { return }
        revealMediaAsset(asset)
    }

    func revealMediaAsset(_ asset: MediaAsset) {
        if !eventAssets.contains(where: { $0.id == asset.id }) { filterEvent(.all) }
        mediaFolder = eventFilter == .all ? MediaTree(project).folder(of: asset) : nil
        mediaSelection = [asset.id]
        folderSelection = []
        incomingSelection = []
        mediaAnchor = .asset(asset.id)
        mediaReveal = MediaReveal(target: .asset(asset.id))
    }

    /// Opens the folder an import landed in, picks what came in and asks the Media panel to scroll to it: a new
    /// linked folder's tile, or the files (those in the same folder as the first, when they're spread out).
    private func showImported(_ assets: [MediaAsset], folders: [MediaFolder], opened: String?) {
        // Not while the mouse is down (a file that came in first, grabbed and being dragged while the rest
        // were still coming): opening its folder or scrolling would move it out from under the pointer, and the drag
        // would be lost.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let tree = MediaTree(project)
        if let opened, tree.exists(opened) {
            mediaFolder = opened
            mediaSelection = []
            folderSelection = []
            return
        }
        let roots = folders.filter { f in project.folders?.contains { $0.id == f.id } == true }
        if let first = roots.first {
            mediaFolder = nil
            mediaSelection = Set(assets.filter { tree.folder(of: $0) == nil }.map(\.id))
            folderSelection = Set(roots.map(\.path))
            mediaAnchor = .folder(first.path)
            mediaReveal = MediaReveal(target: .folder(first.path))
            return
        }
        guard let a = assets.first(where: { project.asset($0.id) != nil }) else { return }
        let place = tree.folder(of: a)
        mediaFolder = place
        mediaSelection = Set(assets.filter { tree.folder(of: $0) == place }.map(\.id))
        folderSelection = []
        mediaAnchor = .asset(a.id)
        mediaReveal = MediaReveal(target: .asset(a.id))
    }

    /// Starts following a folder brought in whole. Returns the new linked folder, or nil when it's already
    /// inside one (`nested`). Linked folders inside it become part of it.
    private func linkFolder(_ path: String) -> (MediaFolder?, nested: Bool) {
        // Everything left out of it comes back: it was brought in again on purpose.
        project.hiddenMedia?.removeAll { MediaFolder.contains(path, $0) || MediaFolder.contains($0, path) }
        if project.hiddenMedia?.isEmpty == true { project.hiddenMedia = nil }
        if project.linkedFolder(holding: path) != nil { return (nil, true) }
        let folder = MediaFolder(path: path, bookmark: Bookmark.make(path))
        var list = (project.folders ?? []).filter { !MediaFolder.contains(path, $0.path) }
        list.append(folder)
        project.folders = list
        isDirty = true
        return (folder, false)
    }

    // MARK: Folders on disk

    /// Brings the Media panel up to date with the disk: linked folders and files that were renamed or
    /// moved on their drive are followed, and files added to linked folders come in. Run when Tan Cut：探咔
    /// comes back to the front, when a project opens, and from Reload Folder from Disk.
    func syncFolders() async {
        guard !syncingFolders else { return }
        syncingFolders = true
        defer { syncingFolders = false }
        var p = project
        var moved = Set<UUID>()
        for f in p.folders ?? [] where !MediaFolder.isFolder(f.path) {
            guard let now = Bookmark.resolve(f.bookmark), MediaFolder.isFolder(now) else { continue }
            moved.formUnion(p.assets.filter { MediaFolder.contains(f.path, $0.path) }.map(\.id))
            p.movePaths(from: f.path, to: now)
        }
        for i in p.assets.indices where !FileManager.default.fileExists(atPath: p.assets[i].path) {
            guard let now = Bookmark.resolve(p.assets[i].bookmark), now != p.assets[i].path else { continue }
            // Renamed: the new name shows, unless it was given a name of its own.
            let wasNamed = URL(fileURLWithPath: p.assets[i].path).deletingPathExtension().lastPathComponent
            if p.assets[i].name == wasNamed { p.assets[i].name = URL(fileURLWithPath: now).deletingPathExtension().lastPathComponent }
            p.assets[i].path = now
            moved.insert(p.assets[i].id)
        }
        if p.assets != project.assets || p.folders != project.folders || p.hiddenMedia != project.hiddenMedia {
            commitLive()
            project.assets = p.assets
            project.folders = p.folders
            project.hiddenMedia = p.hiddenMedia
            isDirty = true
            if let open = mediaFolder, !MediaTree(project).exists(open) { mediaFolder = nil }
        }
        if !moved.isEmpty { await reopenMedia(moved) }
        // Replaced with the same name in another format (beach.mp4 deleted, beach.mov saved beside it): the item takes
        // the new file, keeping its clips, as Locate would. Only when that one file is the obvious match.
        await adoptReplacements()
        // Deleted from a linked folder on disk (or put in the Trash) and not used on the timeline: gone from Media too,
        // as from the folder. Used ones stay, shown missing, so the edit doesn't lose a clip without a word. (The
        // folder itself has to be there: a whole linked folder gone is found again with Locate.)
        let used = Set(project.clips.compactMap(\.assetID)).union(book.referenced)
        let gone = Set(project.assets.filter { a in
            !used.contains(a.id) && !FileManager.default.fileExists(atPath: a.path)
                && project.linkedFolder(holding: a.path).map { MediaFolder.isFolder($0.path) } == true
        }.map(\.id))
        if !gone.isEmpty {
            commitLive()
            project.assets.removeAll { gone.contains($0.id) }
            droppedFromDisk.formUnion(gone)
            mediaSelection.subtract(gone)
            isDirty = true
            if let open = mediaFolder, !MediaTree(project).exists(open) {
                let tree = MediaTree(project)
                var up: String? = open
                while let u = up, !tree.exists(u) { up = tree.root(of: u) == nil ? nil : (u as NSString).deletingLastPathComponent }
                mediaFolder = up
            }
        }
        var added: [URL] = []
        for f in project.folders ?? [] where MediaFolder.isFolder(f.path) {
            let path = f.path
            let files = await Task.detached { MediaFolder.mediaFiles(in: path) }.value
            let have = Set(project.assets.map(\.path))
            added += files.filter { !have.contains($0) && !project.isHidden($0) && !pendingImports.contains($0) && !unreadable.contains($0) }
                .map { URL(fileURLWithPath: $0) }
        }
        if !added.isEmpty { importFiles(added, offerMatch: false) }
    }

    /// While another app writes files it promised (Photos fetching from iCloud): the Media spinner shows.
    func beginWaitingForFiles() { importCount += 1 }
    func endWaitingForFiles() { importCount = max(0, importCount - 1) }

    /// A library item's file is somewhere else now (moved by Tan Cut：探咔 itself).
    func repointAsset(at i: Int, to path: String) {
        project.assets[i].path = path
        project.assets[i].bookmark = Bookmark.make(path)
    }

    /// Items whose files were moved by Tan Cut：探咔 itself (held copies going beside a newly saved project).
    func reopenMovedMedia(_ ids: Set<UUID>) async { await reopenMedia(ids) }

    /// Items whose file is gone, with exactly one media file of the same name (another extension) beside where it was,
    /// that nothing else in the project uses: pointed at that file. Undo history is kept (the library isn't undone).
    func adoptReplacements() async {
        let fm = FileManager.default
        let used = Set(project.assets.map(\.path))
        var taken = Set<String>()
        for old in project.assets where !fm.fileExists(atPath: old.path) {
            let gone = URL(fileURLWithPath: old.path)
            let dir = gone.deletingLastPathComponent()
            let stem = gone.deletingPathExtension().lastPathComponent.lowercased()
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let matches = names.map { dir.appendingPathComponent($0) }.filter { u in
                u.deletingPathExtension().lastPathComponent.lowercased() == stem && u.pathExtension.lowercased() != gone.pathExtension.lowercased()
                    && MediaFolder.isMedia(u) && !used.contains(u.standardizedFileURL.path) && !taken.contains(u.standardizedFileURL.path)
            }
            guard matches.count == 1, let url = matches.first,
                  var fresh = await media.importFile(url, replacing: old),
                  let i = project.assets.firstIndex(where: { $0.id == old.id }) else { continue }
            taken.insert(url.standardizedFileURL.path)
            fresh.bookmark = Bookmark.make(fresh.path)
            fresh.relativePath = nil
            commitLive()
            project.assets[i] = fresh
            isDirty = true
            mutate { $0.fitClips(toMedia: [old.id]) }
        }
        objectWillChange.send()
        setNeedsRebuild()
    }

    /// Opens items again at their new place on disk (after a rename or a move).
    private func reopenMedia(_ ids: Set<UUID>) async {
        for id in ids {
            guard let old = project.asset(id), FileManager.default.fileExists(atPath: old.path),
                  var fresh = await media.importFile(URL(fileURLWithPath: old.path), replacing: old),
                  let i = project.assets.firstIndex(where: { $0.id == id }) else { continue }
            fresh.bookmark = Bookmark.make(fresh.path)
            fresh.relativePath = old.relativePath
            project.assets[i] = fresh
        }
        sourcePreview.clear()
        objectWillChange.send()
        setNeedsRebuild()
    }

    /// Asks where a linked folder that's gone missing is now; everything in it is found there.
    func locateFolder(_ id: UUID) {
        guard let f = project.folders?.first(where: { $0.id == id }) else { return }
        let panel = NSOpenPanel()
        panel.message = ui("定位文件夹「\(f.name)」","Locate the folder “\(f.name)”")
        panel.prompt = "Locate"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await relinkFolder(f.path, to: url.standardizedFileURL.path)
            if !missingAssets.isEmpty { offerToLocateMissing() }
        }
    }

    /// Lets the user choose a media root and reconnects every missing asset that can be
    /// matched by filename. When duplicate names exist, the candidate with the longest
    /// matching path suffix wins, which preserves the camera/card folder layout when it
    /// is available on the new volume.
    func locateMissingInFolder() {
        guard !missingAssets.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.message = ui("选择包含丢失素材的文件夹","Choose the folder that contains the missing media")
        panel.prompt = ui("查找丢失素材","Find Missing Media")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await relinkMissingAssets(in: url.standardizedFileURL) }
    }

    private func relinkMissingAssets(in root: URL) async {
        let files = await Task.detached {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isRegularFileKey]
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [URL]() }
            return e.compactMap { item -> URL? in
                guard let file = item as? URL,
                      (try? file.resourceValues(forKeys: Set(keys)).isRegularFile) == true,
                      MediaFolder.isMedia(file) else { return nil }
                return file
            }
        }.value
        let byName = Dictionary(grouping: files) { $0.lastPathComponent.lowercased() }
        var replacements: [(UUID, MediaAsset)] = []
        let missing = missingAssets
        func suffixScore(_ old: String, _ candidate: String) -> Int {
            let a = old.split(separator: "/").map(String.init).reversed()
            let b = candidate.split(separator: "/").map(String.init).reversed()
            var score = 0
            for (left, right) in zip(a, b) where left.caseInsensitiveCompare(right) == .orderedSame { score += 1 }
            return score
        }
        for asset in missing {
            let filename = URL(fileURLWithPath: asset.path).lastPathComponent.lowercased()
            let candidates = byName[filename] ?? []
            guard let candidate = candidates.max(by: { suffixScore(asset.path, $0.path) < suffixScore(asset.path, $1.path) }),
                  var fresh = await media.importFile(candidate, replacing: asset) else { continue }
            fresh.bookmark = Bookmark.make(candidate.path)
            replacements.append((asset.id, fresh))
        }
        guard !replacements.isEmpty else {
            importError = ui("所选文件夹中未找到匹配的素材。","No missing media matched in the selected folder.")
            return
        }
        commitLive()
        let byID = Dictionary(uniqueKeysWithValues: replacements.map { ($0.0, $0.1) })
        for i in project.assets.indices where byID[project.assets[i].id] != nil {
            project.assets[i] = byID[project.assets[i].id]!
        }
        undoStack.removeAll(); redoStack.removeAll(); redoKnown.removeAll()
        didChange()
        setNeedsRebuild()
        let remaining = missingAssets.count
        if remaining > 0 { importError = ui("已找到 \(replacements.count) 个素材，仍缺少 \(remaining) 个。","Located \(replacements.count) assets. \(remaining) still missing.") }
    }

    /// Points a linked folder, and everything in it, at where it is now.
    private func relinkFolder(_ old: String, to new: String) async {
        commitLive()
        let ids = Set(project.assets.filter { MediaFolder.contains(old, $0.path) }.map(\.id))
        project.movePaths(from: old, to: new)
        if let i = project.folders?.firstIndex(where: { $0.path == new }) { project.folders?[i].bookmark = Bookmark.make(new) }
        isDirty = true
        if let open = mediaFolder, MediaFolder.contains(old, open) { mediaFolder = new + open.dropFirst(old.count) }
        await reopenMedia(ids)
        await syncFolders()
    }

    /// Reload Folder from Disk: follows renames and moves, brings in new files, and opens everything in the
    /// folder again as it is on disk now.
    func reloadFolder(_ folder: String) async {
        await syncFolders()
        let ids = Set(MediaTree(project).assets(under: folder, of: project.assets).map(\.id))
        await reloadMedia(ids)
    }

    /// Takes a folder in the Media panel out of the project, with everything in it (the files stay on disk).
    func removeFolder(_ folder: String) { removeAssets([], folders: [folder]) }

    /// Asked once, on the first video brought into a project: adopt its frame size and rate?
    private func offerMatch(_ asset: MediaAsset) {
        guard asset.kind == .video, !project.settingsLocked, asset.width > 0, asset.height > 0 else { return }
        let fps = Self.standardFPS(asset.fps)
        project.settingsLocked = true
        if asset.width == project.width, asset.height == project.height, fps == project.fps { return }
        let alert = TanCutAlert()
        alert.messageText = ui("将时间线设为与「\(asset.name)」相同的规格？","Match the sequence to “\(asset.name)”?")
        alert.informativeText = ui("\(asset.width) × \(asset.height) · \(InspectorView.fpsLabel(fps))\n当前时间线为 \(project.width) × \(project.height) · \(InspectorView.fpsLabel(project.fps))。","\(asset.width) × \(asset.height) · \(InspectorView.fpsLabel(fps))\nThe sequence is currently \(project.width) × \(project.height) · \(InspectorView.fpsLabel(project.fps)).")
        alert.addButton(withTitle: ui("匹配","Match"))
        // Esc keeps the sequence as it is.
        alert.addButton(withTitle: ui("保持当前设置","Keep Current")).keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        mutate { p in
            p.width = asset.width
            p.height = asset.height
            p.fps = fps
        }
    }

    /// Prompts sent with Magic in this project, newest first.
    var magicHistory: [MagicHistory.Entry] { project.magicHistory ?? [] }

    /// Keeps a prompt just sent with Magic in the project. Not an undoable edit.
    func addMagicPrompt(_ text: String, tab: MagicAgent.Tab) {
        guard let list = MagicHistory.adding(text, tab: tab, to: magicHistory) else { return }
        project.magicHistory = list
        isDirty = true
    }

    /// Remembers where exports go. Not an undoable edit.
    func setExportTarget(name: String, directory: String) {
        guard project.exportName != name || project.exportDir != directory else { return }
        project.exportName = name
        project.exportDir = directory
        isDirty = true
    }

    /// Renders the frame under the playhead, for previews.
    func snapshot(at time: Double? = nil) async -> NSImage? {
        await snapshot(of: project, at: time ?? playhead)
    }

    /// Renders a frame of any version of the project (an agent's Magic draft, say).
    func snapshot(of p: Project, at time: Double) async -> NSImage? {
        let scale = min(1, 640 / CGFloat(max(p.width, p.height)))
        let size = CGSize(width: max(2, (CGFloat(p.width) * scale / 2).rounded() * 2),
                          height: max(2, (CGFloat(p.height) * scale / 2).rounded() * 2))
        guard let built = CompositionBuilder.build(project: p, media: media, renderSize: size, includeAudio: false) else { return nil }
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // An HDR project's frame as SDR: these go to AI apps and images, which expect it.
        if p.isHDR, #available(macOS 15, *) { generator.dynamicRangePolicy = .forceSDR }
        let t = min(max(0, time), max(0, built.duration - 1 / p.fps))
        guard let cg = try? await generator.image(at: CompositionBuilder.time(t)).image else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    /// A click on a Media panel item. `order` is the items as shown, for ⇧-click ranges.
    func clickMedia(_ id: MediaPick, in order: [MediaPick]) {
        let flags = NSEvent.modifierFlags
        var picked = Set(mediaSelection.map(MediaPick.asset)).union(folderSelection.map(MediaPick.folder))
            .union(incomingSelection.map(MediaPick.incoming))
        if flags.contains(.shift), let anchor = mediaAnchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            picked = Set(order[min(a, b)...max(a, b)])
        } else if flags.contains(.command) {
            if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
            mediaAnchor = id
        } else {
            picked = [id]
            mediaAnchor = id
        }
        mediaSelection = Set(picked.compactMap { if case .asset(let a) = $0 { a } else { nil } })
        folderSelection = Set(picked.compactMap { if case .folder(let f) = $0 { f } else { nil } })
        incomingSelection = Set(picked.compactMap { if case .incoming(let i) = $0 { i } else { nil } })
        focusArea(.media)
        if let source = selectedSource { showSourceDocument(source) }
        // One thing selected at a time: Delete then means these.
        selection = []
        // Out of the search field, so Delete reaches the editor rather than the text.
        if NSApp.keyWindow?.firstResponder is NSText { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    func removeAsset(_ id: UUID) { removeAssets([id]) }

    /// Takes items out of the project (the files stay where they are), with any clips that use them.
    /// One undo brings them all back. Asks first when that would take clips off the timeline.
    /// `folders`: whole folders in the Media panel going too, with everything in them.
    func removeAssets(_ picked: Set<UUID>, folders: Set<String> = []) {
        let tree = MediaTree(project)
        let inFolders = Set(folders.flatMap { tree.assets(under: $0, of: project.assets).map(\.id) })
        // Items picked on their own (not in a folder that's going).
        let loose = picked.subtracting(inFolders)
        let ids = loose.union(inFolders)
        guard ids.isDisjoint(with: book.referenced) else {
            importError = ui("其他时间线仍在使用选中的素材，请先移除对应片段。","Other timelines still use this media. Remove the related clips first.")
            return
        }
        if ids.isEmpty {
            // Folders with nothing in them (missing ones, say): just let go.
            guard !folders.isEmpty else { return }
            project.folders?.removeAll { folders.contains($0.path) }
            project.pruneFolders(keeping: importingFolders)
            isDirty = true
            folderSelection.subtract(folders)
            objectWillChange.send()
            return
        }
        let used = project.clips.filter { $0.assetID.map(ids.contains) == true }
        // A video and its linked sound count as one clip, as they look on the timeline.
        let clipCount = Set(used.map { $0.linkID ?? $0.id }).count
        if !used.isEmpty {
            let names = project.assets.filter { loose.contains($0.id) }.map(\.name) + folders.map { tree.name($0) }
            let alert = TanCutAlert()
            alert.messageText = names.count == 1
                ? (folders.isEmpty ? ui("删除「\(names[0])」？","Delete “\(names[0])”?") : ui("删除文件夹「\(names[0])」？","Delete the folder “\(names[0])”?"))
                : ui("删除 \(names.count) 项？","Delete \(names.count) items?")
            alert.informativeText = ui("将同时删除时间线上的 \(clipCount) 个相关片段。原文件保留，可撤销。","\(clipCount) clip\(clipCount == 1 ? " on the timeline uses" : "s on the timeline use") \(names.count == 1 ? "it" : "them") and will be deleted too. The files stay on your Mac, and Undo brings everything back.")
            alert.addButton(withTitle: ui("删除","Delete"))
            alert.addButton(withTitle: ui("取消","Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let importing = importingFolders
        mutate { p in
            // Files in a linked folder are left out of it from now on, so they don't come back.
            var hidden = p.hiddenMedia ?? []
            for folder in folders {
                if p.folders?.contains(where: { $0.path == folder }) == true {
                    p.folders?.removeAll { $0.path == folder }
                } else {
                    hidden.append(folder)
                }
            }
            hidden += p.assets.filter { loose.contains($0.id) && p.linkedFolder(holding: $0.path) != nil }.map(\.path)
            p.hiddenMedia = hidden.isEmpty ? nil : hidden
            p.clips.removeAll { $0.assetID.map(ids.contains) == true }
            p.assets.removeAll { ids.contains($0.id) }
            p.pruneFolders(keeping: importing)
        }
        // Do not resurrect unrelated assets on another timeline's next undo.
        for key in Array(histories.keys) {
            guard var history = histories[key] else { continue }
            func rebase(_ stack: inout [Project]) {
                for i in stack.indices {
                    let used = Set(stack[i].clips.compactMap(\.assetID))
                    stack[i].assets.removeAll { ids.contains($0.id) && !used.contains($0.id) }
                }
            }
            rebase(&history.undo)
            rebase(&history.redo)
            histories[key] = history
        }
        mediaSelection.subtract(ids)
        folderSelection = folderSelection.filter { f in !folders.contains { MediaFolder.contains($0, f) } }
        if let open = mediaFolder, !MediaTree(project).exists(open) {
            // Back up to the nearest folder that's still there.
            let tree = MediaTree(project)
            var up: String? = open
            while let u = up, !tree.exists(u) { up = tree.root(of: u) == nil ? nil : (u as NSString).deletingLastPathComponent }
            mediaFolder = up
        }
        selection = selection.filter { project.clip($0) != nil }
    }

    /// Delete: the picked Media panel items if there are any, otherwise what's selected on the timeline.
    func deleteSelected(ripple: Bool = false) {
        // Picked placeholders: their imports are cancelled. Media's picks come before the timeline's, as ever.
        let cancelling = incomingSelection
        if !cancelling.isEmpty { cancelIncoming(cancelling) }
        if !mediaSelection.isEmpty || !folderSelection.isEmpty {
            removeAssets(mediaSelection, folders: folderSelection)
        } else if cancelling.isEmpty {
            deleteSelection(ripple: ripple)
        }
    }

    // MARK: Adding clips

    func payloadDuration(_ payload: DragPayload) -> Double {
        if case .marked(let p) = payload { return validSourcePayload(payload) ? p.length(project.fps) : 0 }
        if case .asset(let id) = payload, let a = project.asset(id), a.kind != .image {
            return max(1 / project.fps, floor(a.duration * project.fps + 1e-6) / project.fps)
        }
        return 5
    }

    /// Builds the clip (or linked video + audio pair) a payload produces.
    func makeClips(_ payload: DragPayload, at start: Double, videoTrack: UUID, audioTrack: UUID) -> [Clip] {
        let dur = payloadDuration(payload)
        switch payload {
        case .marked(let range):
            guard dur > 0 else { return [] }
            return makeClips(.asset(range.id), at:start, videoTrack:videoTrack, audioTrack:audioTrack).map { original in
                var c = original
                c.sourceStart = range.from
                c.duration = dur
                return c
            }
        case .solid:
            return [Clip(trackID: videoTrack, kind: .solid, start: start, duration: dur)]
        case .text:
            return [Clip(trackID: videoTrack, kind: .text, start: start, duration: dur)]
        case .asset(let id):
            guard let a = project.asset(id) else { return [] }
            switch a.kind {
            case .image:
                return [Clip(trackID: videoTrack, kind: .image, assetID: id, start: start, duration: dur)]
            case .audio:
                return [Clip(trackID: audioTrack, kind: .audio, assetID: id,
                             audioStreamID: defaultAudioStreamID(for: a), start: start, duration: dur)]
            case .video:
                var v = Clip(trackID: videoTrack, kind: .video, assetID: id, start: start, duration: dur)
                guard a.hasAudio else { return [v] }
                let link = UUID()
                v.linkID = link
                var au = Clip(trackID: audioTrack, kind: .audio, assetID: id,
                              audioStreamID: defaultAudioStreamID(for: a), start: start, duration: dur)
                au.linkID = link
                return [v, au]
            }
        }
    }

    func insert(_ clips: [Clip]) {
        guard !clips.isEmpty else { return }
        let ids = Set(clips.map(\.id))
        mutate { p in
            p.clips.append(contentsOf: clips)
            p.materializeTokens()
            p.resolveOverlaps(keeping: ids)
            composeSourceCaptions(in:&p,ids:ids)
        }
        guard let first = clips.first, project.clip(first.id) != nil else { return }
        selection = ids
    }

    func addAtPlayhead(_ payload: DragPayload) {
        let dur = payloadDuration(payload)
        // Text and solids never cover anything: the first open video track at the playhead, or else
        // the first gap after it.
        if payload == .text || payload == .solid {
            if let spot = project.firstFreeVideoSpot(from: playhead, duration: dur) {
                insert(makeClips(payload, at: spot.start, videoTrack: spot.track, audioTrack: project.audioTracks.first?.id ?? TrackToken.newAudio))
            } else {
                insert(makeClips(payload, at: playhead, videoTrack: TrackToken.newVideo, audioTrack: TrackToken.newAudio))
            }
            return
        }
        let start = playhead
        let v = project.freeTrack(.video, start: start, duration: dur) ?? TrackToken.newVideo
        let a = project.freeTrack(.audio, start: start, duration: dur) ?? TrackToken.newAudio
        insert(makeClips(payload, at: start, videoTrack: v, audioTrack: a))
    }

    static let frameRates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88, 120]

    static func standardFPS(_ fps: Double) -> Double {
        guard fps > 1 else { return 30 }
        return frameRates.min { abs($0 - fps) < abs($1 - fps) } ?? 30
    }

    // MARK: Editing commands

    func deleteSelection(ripple: Bool = false) {
        if selection.isEmpty, !captionSelection.isEmpty { return deleteSelectedCaptions() }
        guard !selection.isEmpty else { return }
        let ids = project.unlocked(project.linked(selection))
        guard !ids.isEmpty else { return }
        mutate { $0.remove(ids: ids, ripple: ripple) }
    }

    func splitAtPlayhead() {
        let t = playhead
        let under = project.clips.filter { $0.start < t && $0.end > t }
        let selected = under.filter { selection.contains($0.id) }
        let targets = project.unlocked(project.linked(Set((selected.isEmpty ? under : selected).map(\.id))))
        guard !targets.isEmpty else { return }
        mutate { p in _ = p.split(ids: targets, at: t) }
    }

    /// Ripple Trim (Q and W, as in Premiere): takes out the clip under the playhead from its start up to the
    /// playhead (`head`), or from the playhead to its end, and closes the gap. With clips under the playhead
    /// selected, only their tracks (and their linked audio or video) change; otherwise every track does, so
    /// music and other layers stay in sync. After a head trim the playhead lands on the new edit.
    func rippleTrim(head: Bool) {
        // While playing, trim where it's playing now and carry on playing afterwards.
        let wasPlaying = isPlaying
        pause()
        guard let (a, b, tracks) = rippleTrimRange(head: head) else {
            if wasPlaying { play() }
            return
        }
        mutate { $0.rippleRemove(from: a, to: b, tracks: tracks) }
        if head { seek(to: a) }
        if wasPlaying { play() }
    }

    var canRippleTrim: Bool { rippleTrimRange(head: true) != nil || rippleTrimRange(head: false) != nil }

    private func rippleTrimRange(head: Bool) -> (Double, Double, Set<UUID>)? {
        let t = playhead
        let p = project
        let under = p.clips.filter { $0.start < t && $0.end > t && !p.isLocked($0.trackID) }
        let selected = under.filter { selection.contains($0.id) }
        let tracks: Set<UUID>
        if selected.isEmpty {
            tracks = Set((p.videoTracks + p.audioTracks).map(\.id))
        } else {
            let ids = p.linked(Set(selected.map(\.id)))
            tracks = Set(p.clips.filter { ids.contains($0.id) }.map(\.trackID))
        }
        let edges = under.filter { tracks.contains($0.trackID) }
        guard !edges.isEmpty else { return nil }
        // The nearest edit before (or after) the playhead on those tracks.
        let range = head ? (edges.map(\.start).max()!, t) : (t, edges.map(\.end).min()!)
        guard range.1 - range.0 >= 0.5 / p.fps else { return nil }
        return (range.0, range.1, tracks.filter { !p.isLocked($0) })
    }

    // MARK: Zoom

    /// Set while a speed or zoom dot is dragged in the inspector: the playhead, which follows the dot, shows
    /// its time on the timeline as when it's dragged itself.
    @Published var showPlayheadTime = false

    /// The zoom button on Scale: on, the clip moves between the full frame and its Scale over its length
    /// (zoomed to 200% if it was at 100%); off, its Scale stays as a plain size.
    func toggleZoom(_ id: UUID) {
        guard let c = project.clip(id), c.isTransformable else { return }
        if c.transform?.zoom != nil {
            mutate { p in
                guard let i = p.index(of: id) else { return }
                p.clips[i].transform?.zoom = nil
                if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
            }
            return
        }
        mutate { p in
            guard let i = p.index(of: id) else { return }
            var t = p.clips[i].transform ?? ClipTransform()
            if t.scale <= 1.01 { t.scale = 2 }
            t.zoom = .starter(ZoomMove.newMode, length: p.clips[i].duration)
            p.clips[i].transform = t
        }
        showZoomed(id)
    }

    /// Moves the playhead to where a zooming clip is all the way in, so its framing can be set on the
    /// picture it zooms into. Leaves it if it's there already, and never while playing.
    /// Scale's diamond with several clips picked: a zoom on for all of them (each fitted to its own length), or off
    /// for all when they all have one, as one step.
    func toggleZoom(_ ids: [UUID]) {
        guard ids.count > 1 else { if let id = ids.first { toggleZoom(id) }; return }
        let clips = ids.compactMap { project.clip($0) }.filter(\.isTransformable)
        let allOn = clips.allSatisfy { $0.transform?.zoom != nil }
        let set = Set(clips.map(\.id))
        mutate { p in
            for i in p.clips.indices where set.contains(p.clips[i].id) {
                if allOn {
                    p.clips[i].transform?.zoom = nil
                    if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                } else if p.clips[i].transform?.zoom == nil {
                    var t = p.clips[i].transform ?? ClipTransform()
                    if t.scale <= 1.01 { t.scale = 2 }
                    t.zoom = .starter(ZoomMove.newMode, length: p.clips[i].duration)
                    p.clips[i].transform = t
                }
            }
        }
    }

    enum TransformAxis { case x, y }

    /// X or Y's diamond: turns an animated move on for one or several clips (each fitted to its own length),
    /// or off when they all have one, as one undo step. Keeps any existing offset untouched when non-zero;
    /// when centered (0), nudges the target slightly so the curve immediately shows a visible move.
    func toggleAxisMove(_ axis: TransformAxis, _ ids: [UUID]) {
        let clips = ids.compactMap { project.clip($0) }.filter(\.isTransformable)
        guard !clips.isEmpty else { return }
        let has: (Clip) -> Bool = { axis == .x ? $0.transform?.xMove != nil : $0.transform?.yMove != nil }
        let allOn = clips.allSatisfy(has)
        let set = Set(clips.map(\.id))
        mutate { p in
            for i in p.clips.indices where set.contains(p.clips[i].id) {
                if allOn {
                    if axis == .x { p.clips[i].transform?.xMove = nil } else { p.clips[i].transform?.yMove = nil }
                    if p.clips[i].transform?.isIdentity == true { p.clips[i].transform = nil }
                } else if !has(p.clips[i]) {
                    var t = p.clips[i].transform ?? ClipTransform()
                    let cur = axis == .x ? t.x : t.y
                    let reach = t.axisReach
                    // Centered clips get a modest starter offset so turning the keyframe on shows a clear ramp;
                    // already-positioned clips move from 0 to their current offset losslessly.
                    if abs(cur) < 1e-4, reach > 1e-4 {
                        let nudge = t.fills ? -min(0.25, reach * 0.5) : min(0.25, reach * 0.5)
                        if axis == .x { t.x = nudge } else { t.y = nudge }
                    }
                    let move = AxisMove.starter(ZoomMove.newMode, from: 0, length: p.clips[i].duration)
                    if axis == .x { t.xMove = move } else { t.yMove = move }
                    p.clips[i].transform = t
                }
            }
        }
        if !allOn, clips.count == 1 { showAxisTarget(clips[0].id, axis: axis) }
    }

    func showAxisTarget(_ id: UUID, axis: TransformAxis) {
        guard !isPlaying, let c = project.clip(id) else { return }
        let move = axis == .x ? c.transform?.xMove : c.transform?.yMove
        guard let move else {
            if c.transform?.zoom != nil { showZoomed(id) }
            return
        }
        let u = playhead - c.start
        if u >= 0, u < c.duration, move.amount(at: u) > 0.999 { return }
        seek(to: c.start + move.targetTime(length: c.duration))
    }

    func showZoomed(_ id: UUID) {
        guard !isPlaying, let c = project.clip(id), let z = c.transform?.zoom else { return }
        let u = playhead - c.start
        if u >= 0, u < c.duration, z.amount(at: u) > 0.999 { return }
        seek(to: c.start + z.zoomedTime(length: c.duration))
    }

    func split(clip id: UUID, at t: Double) {
        let targets = project.linked([id])
        mutate { p in _ = p.split(ids: targets, at: t) }
    }

    func detachAudio() {
        let ids = selection
        mutate { $0.unlink(ids: ids) }
    }

    var selectionIsLinked: Bool {
        project.clips.contains { selection.contains($0.id) && $0.linkID != nil }
    }

    func selectAll() {
        selection = Set(project.clips.map(\.id))
        // Even when every clip was already picked (so the selection didn't change): Media lets go.
        clearMediaPicks()
        // The timeline has the keys now (out of the Media search, say), so Delete reaches the clips.
        if let timeline = TimelineCanvas.current, let window = timeline.window { window.makeFirstResponder(timeline) }
    }

    // MARK: Captions

    /// The captions as they show: each captioned clip's words, in short phrases where they're said.
    var captionBlocks: [CaptionBlock] {
        guard let track = currentCaptionTrack else { return [] }
        return blocks(on:track.id)
    }
    func blocks(on id:UUID) -> [CaptionBlock] {
        if let cached = captionCache?[id], cached.key == transcriptVersion { return cached.blocks }
        let rows = CaptionLayout.blocks(project,track:id,transcript:contentTranscript)
        if captionCache == nil { captionCache = [:] }
        captionCache?[id] = (transcriptVersion,rows)
        return rows
    }

    /// Clips that will have captions once what's said in them has been heard.
    var captionsWaiting: Bool {
        if captionRecognitionActive { return true }
        return project.captionedClips.contains { c in
            guard c.captionTake == nil else { return false }
            guard let id = c.assetID, let url = media.soundURL(id, audioStreamID: c.audioStreamID) else { return false }
            let state = Transcripts.shared.state(for: url, audioStreamID: c.audioStreamID)
            return state == .waiting || state == .working
        }
    }

    /// Clip › Add Captions: the picked clips' speech, or with nothing picked, every clip of people
    /// talking (sound from video files, and voiceover tracks). Their transcripts are made first if needed.
    /// Returns how many clips were captioned.
    @discardableResult
    func addCaptions(to ids: Set<UUID>? = nil) -> Int {
        let targets = project.captionRequestTargets(ids ?? selection)
        guard !targets.isEmpty, !captionRecognitionActive else { return 0 }
        startCaptionRecognition(targets: targets, retry: false)
        return targets.count
    }

    func recognizeEntireTimeline(reference:CaptionReference = CaptionReference()) {
        guard !captionRecognitionActive else { return }
        let targets = project.mixTargets
        guard !targets.isEmpty else {
            captionRecognitionMessage = ui("请先添加可听见且未锁定的音频。","Add audible, unlocked audio first.")
            return
        }
        startCaptionRecognition(targets: targets, retry: true, reference:reference)
    }

    var canRetryLocalRecognition:Bool {
        guard let f = localRetry, f.expires > Date() else { return false }
        return cutStamp == f.stamp && !captionRecognitionActive && !translation.active
    }
    func retryCaptionRecognition() {
        guard let f = localRetry,canRetryLocalRecognition else { return }
        startRecognition(scope:f.scope,reference:f.reference)
    }
    func stopCaptionRecognition() { recognitionTask?.cancel() }
    func dismissRecognitionStatus() { localRetry = nil;captionRecognitionMessage = "" }
    private func resetCaptionWork() {
        recognitionScope = .timeline
        lastRecognitionResult = nil
        recognitionLookup = nil
        captionOperation?.2.cancel()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionID = UUID()
        captionRecognitionActive = false
        captionRecognitionProgress = nil
        dismissRecognitionStatus()
        translation.reset()
        referenceDifferences = []; inspectedCaptionDifference = nil
    }

    func restorePreviousCaptions() {
        guard let previous = project.previousCaptions, project.canRestore(previous),
              !project.captionedClips.contains(where: { project.isLocked($0.trackID) }) else { return }
        let current = project.captionRevision(transcript: audioOccurrenceTranscript)
        mutate {
            $0.installCaptionRevision(previous)
            $0.previousCaptions = current
        }
        referenceDifferences = []; inspectedCaptionDifference = nil
        captionRecognitionMessage = ""
    }

    private var documentGeneration = 0
    func startCaptionRecognition(targets:Set<UUID>,retry:Bool,reference:CaptionReference = CaptionReference()) {
        guard !captionRecognitionActive, !translation.active else { return }
        startRecognition(scope:retry && targets == project.mixTargets && !targets.isEmpty ? .timeline : .clips(targets),reference:reference)
    }

    func startRecognition(scope:RecognitionScope,reference:CaptionReference = CaptionReference()) {
        guard !captionRecognitionActive, !translation.active else { return }
        _ = beginRecognition(scope:scope,reference:reference,agent:nil,connected:{true})
    }

    @discardableResult func performRecognition(targets:Set<UUID>,retry:Bool,reference:CaptionReference,
                                               agent:CutRequest? = nil,connected:@escaping ()->Bool = {true}) async throws -> CutReceipt? {
        let scope:RecognitionScope = retry && targets == project.mixTargets && !targets.isEmpty ? .timeline : .clips(targets)
        return try await performRecognition(scope:scope,reference:reference,agent:agent,connected:connected)
    }

    @discardableResult func performRecognition(scope:RecognitionScope,reference:CaptionReference,
                                               agent:CutRequest? = nil,connected:@escaping ()->Bool = {true}) async throws -> CutReceipt? {
        guard !captionRecognitionActive, !translation.active else { throw MCPToolError("job_in_progress") }
        if let agent, let cached = try edits.replay(agent) { return cached }
        try Task.checkCancellation()
        let work = beginRecognition(scope:scope,reference:reference,agent:agent,connected:connected)
        return try await withTaskCancellationHandler(operation:{ try await work.value },onCancel:{ work.cancel() })
    }

    /// Caption controls and either agent entry point cancel this very same task.
    /// Capture scope before yielding so a tab switch cannot retarget the work.
    private func beginRecognition(scope:RecognitionScope,reference:CaptionReference,
                                  agent:CutRequest?,connected:@escaping ()->Bool) -> Task<CutReceipt?,Error> {
        let snapshot = project, stamp = cutStamp
        let generation = documentGeneration, ticket = UUID()
        localRetry = nil
        translation.message = ""
        recognitionID = ticket
        lastRecognitionResult = nil
        captionRecognitionActive = true
        captionRecognitionProgress = 0
        let worker = Task { @MainActor in
            defer {
                if ticket == recognitionID { captionRecognitionActive = false; recognitionTask = nil }
            }
            return try await recognizeMix(snapshot,stamp:stamp,generation:generation,ticket:ticket,scope:scope,
                                          reference:reference,agent:agent,connected:connected)
        }
        recognitionTask = worker
        return worker
    }

    private func recognizeMix(_ snapshot:Project,stamp:CutStamp,generation:Int,ticket:UUID,scope:RecognitionScope,
                              reference:CaptionReference,agent:CutRequest?,connected:@escaping ()->Bool) async throws -> CutReceipt? {
        do {
            try Task.checkCancellation()
            let rows:[CaptionBlock]
            if case .cues = scope { rows = CaptionLayout.blocks(snapshot,transcript:contentTranscript) }
            else { rows = [] }
            let plan = try RecognitionPlan.make(scope,in:snapshot,rows:rows)
            let targets = plan.targets
            guard plan.source != nil || !edits.subtitleLocks.contains(book.current.slot) else {
                throw MCPToolError(ui("原声字幕已锁定。","Original captions are locked."))
            }
            let baseline = plan.source.flatMap { snapshot.asset($0) }.map { sourceSheet($0).0 }
            let heard = Set(plan.input.audioTracks.filter(plan.input.isAudible).map(\.id))
            guard plan.input.clips.filter({ c in
                c.kind == .audio && heard.contains(c.trackID) &&
                    plan.ranges.contains(where:{ $0.overlaps(c.start..<c.end) })
            }).allSatisfy({ clip in clip.assetID.flatMap { media.soundURL($0, audioStreamID: clip.audioStreamID) } != nil }) else {
                throw MCPToolError(ui("声音素材尚未就绪，请检查重链接。","Relink unavailable audio before recognizing."))
            }
            let service = reference.service
            let apiKey = service == .device ? nil : doubaoAPIKeyStore.read()?.trimmingCharacters(in:.whitespacesAndNewlines)
            guard service == .device || apiKey?.isEmpty == false else {
                throw doubaoAPIKeyStore.configured() ? DoubaoASRError.keyAccess : DoubaoASRError.missingAPIKey
            }
            guard connected(), stamp == cutStamp else { throw MCPToolError("scope_mismatch") }
            try Task.checkCancellation()
            self.captionRecognitionMessage = ui("正在准备音频…","Preparing audio…")
            let native = try await DoubaoLocalAudioPreparer.withWorkspace { folder -> Transcript in
                let client = apiKey.map { DoubaoASRClient(configuration:DoubaoASRConfiguration(apiKey:$0,language:"",hotwords:reference.hints)) }
                var words:[Transcript.Word] = []
                var language = ""
                for (n,range) in plan.ranges.enumerated() {
                    try Task.checkCancellation()
                    guard connected(), stamp == self.cutStamp else { throw MCPToolError("scope_mismatch") }
                    let prepared = try await DoubaoLocalAudioPreparer.prepare(project:plan.input,media:self.media,in:folder,range:range)
                    let segments = try DoubaoLocalAudioPreparer.segmentsIfNeeded(prepared,in:folder)
                    var local:[Transcript.Word] = []
                    for (index,segment) in segments.enumerated() {
                        try Task.checkCancellation()
                        guard connected(), stamp == self.cutStamp else { throw MCPToolError("scope_mismatch") }
                        self.captionRecognitionProgress = 0.25 + 0.65 * (Double(n) + Double(index)/Double(max(1,segments.count))) / Double(plan.ranges.count)
                        self.captionRecognitionMessage = segments.count == 1
                            ? ui("正在识别字幕…","Transcribing…")
                            : ui("正在识别第 \(index+1) 段，共 \(segments.count) 段","Transcribing part \(index+1) of \(segments.count)")
                        let result:Transcript
                        if let client {
                            if service == .flash {
                                result = try await client.recognize(localAudioURL:segment.url,format:"wav").nativeTranscript
                            } else {
                                guard let endpoint = DoubaoUploadSettings.endpoint else { throw DoubaoUploadError.missingEndpoint }
                                let store = try DoubaoHTTPSUploadBridge(endpoint:endpoint,
                                                                        token:doubaoUploadTokenStore.read(),
                                                                        responseURLKeyPath:DoubaoUploadSettings.responseURLKeyPath)
                                result = try await client.recognize(localAudioURL:segment.url,via:store,
                                                                    format:"wav",timeout:.seconds(1_800)).nativeTranscript
                            }
                        } else {
                            guard case .heard(let heard) = await Transcripts.transcribe(segment.url) else {
                                throw MCPToolError(ui("本机识别暂不可用，请检查语音语言设置或改用豆包。","On-device transcription is unavailable. Check speech language settings or try Doubao."))
                            }
                            result = heard
                        }
                        language = result.language
                        Self.appendSegment(result.words,offset:segment.offset,to:&local)
                    }
                    words += RecognitionPlan.placed(local,in:range)
                }
                return Transcript(words:Self.mergeSegmentWords(words),language:language)
            }
            guard !native.words.isEmpty else {
                throw DoubaoASRError.requestFailed(ui("未识别到可用语音，保留原稿。","No speech found. Original retained."))
            }
            try Task.checkCancellation()
            guard ticket == self.recognitionID, generation == self.documentGeneration, self.project == snapshot else {
                throw DoubaoASRError.requestFailed(ui("识别期间工程已变化，保留原字幕。请重新识别。","Project changed during recognition. Original retained."))
            }
            captionRecognitionProgress = 0.91
            captionRecognitionMessage = ui("正在核对专名和断句…","Checking terms and phrasing…")
            var next = try await Task.detached(priority:.userInitiated) {
                try plan.draft(native.words,reference:reference)
            }.value
            try Task.checkCancellation()
            var note = ""
            if reference.allowReview {
                guard ticket == recognitionID, stamp == cutStamp,connected() else { throw MCPToolError("stale_recognition") }
                captionRecognitionMessage = ui("Codex 正在检查断句…","Codex is checking line breaks…")
                do {
                    let (candidate,count) = try await CaptionReview.run(next,targets:targets,terms:reference.terms)
                    next = candidate
                    if count > 0 { note = ui(" · 已复核 \(count) 条"," · \(count) reviewed") }
                } catch {
                    try Task.checkCancellation()
                    note = ui(" · 复核不可用，保留本机断句"," · Review unavailable, local breaks retained")
                }
            }
            try Task.checkCancellation()
            let proposed = next
            var base = snapshot
            if !plan.gapOnly && plan.source == nil && snapshot.captionedClips.contains(where:{ targets.contains($0.id) && $0.captionSheet == nil }) {
                let legacy = CaptionLayout.blocks(snapshot,joined:false,transcript:contentTranscript)
                base.materialize(legacy.filter { targets.contains($0.clipID) })
            }
            let original = base
            let staged = try await Task.detached(priority:.userInitiated) {
                try plan.stage(proposed,in:original,baseline:baseline,batch:ticket)
            }.value
            next = staged.0
            let report = staged.1
            let checks = plan.source == nil && report.filled > 0
                ? await reference.comparisons(in:next,targets:targets) : []
            try Task.checkCancellation()
            guard ticket == recognitionID, generation == documentGeneration, project == snapshot, stamp == cutStamp, connected() else {
                throw MCPToolError(ui("工程已变化，原字幕保持不变。","Project changed. Captions unchanged."))
            }
            guard captionWriteAllowed(next) else { throw MCPToolError(captionRecognitionMessage) }
            let receipt:CutReceipt?
            if let agent {
                receipt = try await commitAgentEdit(next,stamp:stamp,request:agent,connected:{ connected() && !Task.isCancelled && self.recognitionID == ticket })
            } else {
                try edits.checkLocks(snapshot,next,slot:stamp.slot)
                mutate { $0 = next }; receipt = nil
                guard project.captions == next.captions else { throw MCPToolError("recognition_not_installed") }
            }
            lastRecognitionResult = report
            if plan.source == nil { selectedCaptionTrack = project.captions?.id }
            else if contentSession.document.assetID == plan.source { refreshContent() }
            referenceDifferences = checks; inspectedCaptionDifference = nil
            if !checks.isEmpty { note += ui(" · \(checks.count) 处待核对"," · \(checks.count) to review") }
            captionRecognitionProgress = 1
            transcriptVersion &+= 1
            captionCache = nil
            sourceDifferenceCache = nil
            let hints = reference.hints.count
            if hints > 0 { note += ui(" · 已发送 \(hints) 个参考词"," · \(hints) terms sent") }
            if report.skipped > 0 { note += ui(" · 跳过 \(report.skipped) 段"," · \(report.skipped) skipped") }
            let summary = report.pending > 0
                ? ui("发现 \(report.pending) 处字幕变化，等待确认","\(report.pending) caption changes to review")
                : report.filled > 0 ? ui("已生成 \(report.filled) 条字幕","\(report.filled) captions created")
                : ui("字幕没有变化","No changes to captions")
            captionRecognitionMessage = summary + note
            return receipt
        } catch {
            guard recognitionID == ticket else { throw error }
            if !Task.isCancelled, agent == nil, reference.service == .device, !reference.allowReview, stamp == cutStamp {
                localRetry = (stamp,scope,reference,Date().addingTimeInterval(3600))
            }
            if Task.isCancelled && !(error is DoubaoUploadError) { captionRecognitionMessage = ui("已停止，原稿保持不变。","Stopped. Captions unchanged.") }
            else if let failure = error as? MCPToolError { captionRecognitionMessage = failure.message }
            else if error is DoubaoASRParseError { captionRecognitionMessage = ui("豆包未返回可用字幕，请重试或选择本机识别。","No usable captions from Doubao. Retry or transcribe on this Mac.") }
            else if error is URLError { captionRecognitionMessage = ui("识别服务连接中断，请检查网络后重试。","Speech service unavailable. Check the connection and retry.") }
            else { captionRecognitionMessage = error.localizedDescription }
            throw MCPToolError(captionRecognitionMessage)
        }
    }

    /// The WAV chunks overlap by one second. Use one recognition of that interval,
    /// cutting between words near its centre. If either side is silent, keep the other.
    static func appendSegment(_ words: [Transcript.Word], offset: Double, to result: inout [Transcript.Word]) {
        let next = words.map { original in var w = original; w.start += offset; w.end += offset; return w }
        guard offset > 0, let last = result.last, let first = next.first, last.end > first.start else {
            result.append(contentsOf: next)
            return
        }
        // Prefer a matching token near the seam. Slight timestamp jitter must not drop it
        // from both halves or keep both copies. Match occurrences, not a set of words.
        var best: (old: Int, new: Int, distance: Double)?
        for i in result.indices.reversed() {
            let x = result[i]
            if x.end < offset { break }
            for j in next.indices {
                let y = next[j]
                if y.start > last.end { break }
                guard min(x.end, y.end) > max(x.start, y.start),
                      CaptionText.normalize(x.text) == CaptionText.normalize(y.text) else { continue }
                let distance = abs((x.start + x.end) * 0.5 - offset - 0.5) + abs(x.start - y.start)
                if distance < (best?.distance ?? .infinity) { best = (i, j, distance) }
            }
        }
        if let best {
            result.removeSubrange((best.old + 1)...)
            result.append(contentsOf: next.dropFirst(best.new + 1))
            return
        }
        let cut = min(last.end, max(first.start, offset + 0.5))
        while let word = result.last, (word.start + word.end) * 0.5 >= cut { result.removeLast() }
        result.append(contentsOf: next.filter { ($0.start + $0.end) * 0.5 >= cut })
    }

    private static func mergeSegmentWords(_ words: [Transcript.Word]) -> [Transcript.Word] {
        var merged: [Transcript.Word] = []
        for word in words.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            if let last = merged.last,
               CaptionText.normalize(last.text) == CaptionText.normalize(word.text),
               word.start < last.end, abs(last.start - word.start) < 0.08 {
                merged[merged.count - 1].end = max(last.end, word.end)
            } else {
                merged.append(word)
            }
        }
        return merged
    }

    /// Stage independently. Failed or stale jobs never erase corrections or change the media cache.
    @discardableResult
    func commitCaptionMix(_ words: [Transcript.Word], targets: Set<UUID>, retry: Bool, reference:CaptionReference? = nil) throws -> Int {
        let prior = project.captionRevision(transcript: audioOccurrenceTranscript)
        let (staged,count) = try Self.stageMix(words,targets:targets,retry:retry,reference:reference,base:project,prior:prior)
        guard captionWriteAllowed(staged) else { throw MCPToolError(captionRecognitionMessage) }
        mutate { $0 = staged }
        selectedCaptionTrack = project.captions?.id
        return count
    }

    nonisolated static func stageMix(_ words:[Transcript.Word],targets:Set<UUID>,retry:Bool,reference:CaptionReference?,
                                     base:Project,prior:CaptionRevision) throws -> (Project,Int) {
        var staged = base
        let changed = retry ? targets.union(base.captionedClips.map(\.id)) : targets
        if staged.captions == nil { staged.captions = CaptionTrack() }
        if retry, prior.clips.values.contains(where: { $0.words.isEmpty && prior.fixes?[$0.id]?.isEmpty == false }) {
            throw DoubaoASRError.requestFailed(ui("原稿仍在载入，暂时无法备份校对。请检查素材后重试。","The source is loading. Wait for it to finish before backing up corrections."))
        }
        let count = staged.applyMix(words, targets: changed, prior:prior)
        if let reference {
            var old = base
            if !((prior.fixes ?? [:]).isEmpty && (prior.splits ?? []).isEmpty) {
                old.liftCaptionCorrections(prior)
            }
            staged.prepareSheets(changed,reference:reference,old:old)
        }
        guard count > 0, !CaptionLayout.blocks(staged, transcript: { _ in nil }).isEmpty else {
            throw DoubaoASRError.requestFailed(ui("没有可用字幕，已保留原稿。","No usable captions. The original was kept."))
        }
        if retry && (!prior.clips.values.allSatisfy({ $0.words.isEmpty }) || prior.fixes != nil) {
            // Repeated retries should not evict the last hand-edited draft.
            if prior.sheets?.values.joined().contains(where:{ $0.protectedChange }) == true ||
                prior.fixes?.isEmpty == false || prior.splits?.isEmpty == false ||
                (base.previousCaptions?.fixes?.isEmpty != false && base.previousCaptions?.splits?.isEmpty != false &&
                 base.previousCaptions?.sheets?.values.joined().contains(where:{ $0.protectedChange }) != true) {
                staged.previousCaptions = prior
            }
        }
        return (staged,count)
    }

    /// Clip › Add Captions (and the clip's right-click menu), or Remove Captions once every picked clip has them: with
    /// some captioned and some not, it adds the missing ones first.
    var captionsMenuTitle: String { !selection.isEmpty && allCaptioned(selection) ? ui("移除字幕","Remove Captions") : ui("添加字幕","Add Captions") }

    func captionsFromMenu() {
        if !selection.isEmpty, allCaptioned(selection) { return removeCaptions() }
        let picked = selection
        PanelLayout.shared.inspectorCollapsed = false
        focusCaptions()
        if picked.isEmpty {
            if project.captions == nil { showRecognitionSetup = true }
        } else if addCaptions(to: picked) == 0, !captionRecognitionActive {
            captionRecognitionMessage = ui("请选择有声音、可听见且未锁定的片段。","Select an audible, unlocked clip.")
        }
    }

    /// Takes captions off the picked clips (and what's linked to them).
    func removeCaptions(from ids: Set<UUID>? = nil) {
        let targets = project.captionTargets(ids ?? selection)
        guard !targets.isEmpty else { return }
        mutate { $0.removeCaptions(targets) }
    }

    func removeCaptionTrack() {
        guard let id = currentCaptionTrack?.id, !captionReadOnly else { return }
        captionSelection = []
        mutate { $0.discardTrack(id) }
        selectedCaptionTrack = project.captionTracks.first?.id
    }

    /// Every picked clip with sound has captions.
    func allCaptioned(_ ids: Set<UUID>) -> Bool {
        let targets = project.captionTargets(ids)
        return !targets.isEmpty && !project.clips.contains { targets.contains($0.id) && $0.captioned != true }
    }

    /// Picks captions on the caption track (clips are let go).
    func selectCaptions(_ ids: Set<String>) {
        if !selection.isEmpty { selection = [] }
        captionSelection = ids
        captionsFocused = false
    }

    /// Clicking elsewhere on the timeline lets go of captions.
    func releaseCaptions() {
        editingCaptionPosition = false
        if !captionSelection.isEmpty { captionSelection = [] }
        if captionsFocused { captionsFocused = false }
    }

    /// The caption track's header: shows the caption style in the inspector.
    func focusCaptions() {
        if !selection.isEmpty { selection = [] }
        captionSelection = []
        captionsFocused = true
        inspectorSection = .captions
        showCaptions = true
    }

    /// Leaves the picked captions' words out (the speech isn't touched).
    func deleteSelectedCaptions() {
        let picked = captionBlocks.filter { captionSelection.contains($0.id) }
        guard !picked.isEmpty else { return }
        captionSelection = []
        guard !captionReadOnly else { return }
        let rows = captionBlocks
        mutate { p in p.materialize(rows); for b in picked { p.setCaptionText(b,to:"") } }
    }

    func setCaptionText(_ block: CaptionBlock, to text: String) {
        guard !captionReadOnly, block.trackID == currentCaptionTrack?.id else { return }
        let rows = captionBlocks
        mutate { p in
            p.materialize(rows,limit:block.clipID)
            p.setCaptionText(block,to:text)
            mirrorOriginalEdits([block],in:&p)
        }
    }

    /// Commit both halves together. A Chinese correction may span many original words,
    /// or the provider may have returned a whole sentence as a single token.
    func finishCaptionEdit(_ block: CaptionBlock, text: String, caret: Int) {
        guard caret > 0, caret < text.count else {
            if text != block.text { setCaptionText(block,to:text) }
            return
        }
        if let target = splitCaption(block,value:text,caret:caret) { captionEditRequest = target }
    }

    func splitCaptionRow(_ block: CaptionBlock) {
        splitCaptionRow(block, atCharacter: nil)
    }

    /// Splits at the nearest spoken-word boundary before the text caret. A nil
    /// caret keeps the old end-of-row behavior for callers that only know the row.
    func splitCaptionRow(_ block: CaptionBlock, atCharacter characterOffset: Int?) {
        guard let last = block.words.last else { return }
        var boundary = last
        if let characterOffset, characterOffset > 0 {
            var cursor = 0
            for index in block.words.indices.dropLast() {
                cursor += block.words[index].text.count
                if index + 1 < block.words.count,
                   CaptionText.needsSpace(between: block.words[index].text, and: block.words[index + 1].text) { cursor += 1 }
                if characterOffset <= cursor {
                    boundary = block.words[index]
                    break
                }
            }
        }
        let existing = project.captionSplits ?? []
        guard !existing.contains(where: { $0.clipID == block.clipID && abs($0.afterSource - boundary.source) < 0.0005 }) else { return }
        mutate { project in
            if project.captionSplits == nil { project.captionSplits = [] }
            project.captionSplits?.append(CaptionSplit(clipID: block.clipID, afterSource: boundary.source))
            project.captionSplits?.sort { ($0.clipID.uuidString, $0.afterSource) < ($1.clipID.uuidString, $1.afterSource) }
        }
    }

    /// Adds a new caption row at the next spoken boundary. The button uses the
    /// selected row when possible, otherwise the row at the playhead.
    func addCaptionRow() {
        let blocks = captionBlocks
        guard !blocks.isEmpty else { return }
        let source = blocks.first { captionSelection.contains($0.id) } ?? blocks.first { playhead < $0.end } ?? blocks.last
        guard let source else { return }
        finishCaptionEdit(source, text: source.text, caret: max(1, source.text.count / 2))
        if let next = captionBlocks.first(where: { $0.start > source.start + 0.001 }) {
            selectCaptions([next.id])
        }
    }

    /// Replaces text in the generated caption blocks in one undoable change.
    /// Corrections to original speech reach the source in the same undo step.
    /// Translations and independent text never alter source speech.
    @discardableResult
    func replaceCaptionText(_ find: String, with replacement: String, in ids: Set<String>? = nil, source: UUID? = nil) -> Int {
        let needle = find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return 0 }
        let rows = inspectorRows(source)
        let blocks = rows.filter { block in
            (ids == nil || ids!.contains(block.id)) &&
            block.text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        guard !blocks.isEmpty, source != nil || !captionReadOnly else { return 0 }
        func write(_ project:inout Project) {
            project.materialize(rows)
            for block in blocks {
                let text = block.text.replacingOccurrences(of: needle, with: replacement,
                                                            options: [.caseInsensitive, .diacriticInsensitive])
                project.setCaptionText(block, to: text)
            }
        }
        if let source {
            guard updateSourceCaptions(source,rows:blocks,write) else { return 0 }
        } else { mutate { p in write(&p); mirrorOriginalEdits(blocks,in:&p) } }
        return blocks.count
    }

    /// A caption's words as they're typed, shown at once; one undo step when typing ends (commitLive),
    /// or put back with discardLive. Empty text waits for more typing rather than removing the caption.
    func typeCaptionText(_ block: CaptionBlock, _ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard !captionReadOnly else { return }
        let rows = captionBlocks
        live(autoCommit:false) { p in
            p.materialize(rows,limit:block.clipID)
            p.setCaptionText(block,to:text)
            self.mirrorOriginalEdits([block],in:&p)
        }
    }

    func setCaptionsHidden(_ hidden: Bool) {
        guard let id = currentCaptionTrack?.id, !captionReadOnly else { return }
        mutate { p in p.editTrack(id) { $0.hidden = hidden } }
    }

    /// Style changes; `live` for a slider being dragged.
    /// `settles`: a live change that becomes an undo step by itself once it stops (colour wells).
    func setCaptionStyle(live: Bool = false, settles: Bool = false, _ change: (inout CaptionStyle) -> Void) {
        guard let id = currentCaptionTrack?.id, !captionReadOnly else { return }
        func apply(_ p:inout Project) {
            p.editTrack(id) { track in
                let old = track.style
                change(&track.style)
                if old.x != track.style.x || old.y != track.style.y { track.manuallyPlaced = true }
            }
        }
        if live { self.live(autoCommit:settles,apply) } else { mutate(apply) }
    }

    func saveCaptionStylePreset(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let style = currentCaptionTrack?.style else { return }
        mutate { project in
            if project.captionStylePresets == nil { project.captionStylePresets = [] }
            project.captionStylePresets?.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            project.captionStylePresets?.append(CaptionStylePreset(name: name, style: style))
        }
    }

    func applyCaptionStylePreset(_ preset: CaptionStylePreset) {
        setCaptionStyle { $0 = preset.style }
    }

    func deleteCaptionStylePreset(_ preset: CaptionStylePreset) {
        mutate { project in
            project.captionStylePresets?.removeAll { $0.id == preset.id }
            if project.captionStylePresets?.isEmpty == true { project.captionStylePresets = nil }
        }
    }

    // MARK: Freeze frame

    /// Holds the frame under the playhead for two seconds: the clip splits there, a freeze frame goes
    /// in, and everything after it on the clip's tracks moves along to make room.
    /// The picked video clip under the playhead, which Freeze Frame holds.
    private var freezeTarget: Clip? {
        let t = project.snapFrame(playhead)
        return project.clips.first { selection.contains($0.id) && $0.kind == .video && !$0.isFreeze && !project.isLocked($0.trackID) && t >= $0.start && t < $0.end }
    }

    func freezeFrame(seconds hold: Double = 2) {
        let t = project.snapFrame(playhead)
        guard let c = freezeTarget else { return }
        var source = c.sourceTime(at: t)
        if c.playsBackwards, let length = project.asset(c.assetID)?.duration { source = max(0, length - source - 0.001) }
        var made: UUID?
        mutate { p in
            let group = p.linked([c.id])
            _ = p.split(ids: group, at: t)
            let tracks = Set(p.clips.filter { group.contains($0.id) }.map(\.trackID))
            var shifting = Set(p.clips.filter { tracks.contains($0.trackID) && $0.start >= t - 1e-6 }.map(\.id))
            shifting = p.unlocked(p.linked(shifting))
            for i in p.clips.indices where shifting.contains(p.clips[i].id) { p.clips[i].start += hold }
            var f = Clip(trackID: c.trackID, kind: .video, assetID: c.assetID, start: t, duration: hold, sourceStart: source)
            f.freeze = true
            f.grade = c.grade
            f.transform = c.transform
            p.clips.append(f)
            p.resolveOverlaps(keeping: shifting.union([f.id]))
            made = f.id
        }
        if let made { selection = [made] }
    }

    // MARK: Reverse

    private var reverseTargets: [Clip] {
        let ids = project.unlocked(project.linked(project.unlocked(selection)))
        return project.clips.filter { ids.contains($0.id) && $0.playsSource }
    }

    var reverseTitle: String {
        let clips = reverseTargets
        if clips.isEmpty || clips.allSatisfy({ !$0.isReversed }) { return "Reverse" }
        return clips.allSatisfy(\.isReversed) ? ui("正向播放","Play Forwards") : ui("切换倒放","Toggle Reverse")
    }

    /// Reflect the entire range in time, keeping track assignments, gaps and linked offsets.
    /// Never split a locked pair or overwrite a clip outside the selection.
    private func mirroredSelection() -> [UUID: Clip]? {
        let ids = project.linked(selection)
        guard ids.count > 1, project.unlocked(ids) == ids else { return nil }
        let clips = project.clips.filter { ids.contains($0.id) }
        guard let first = clips.map(\.start).min(), let last = clips.map(\.end).max() else { return nil }
        var changes: [UUID: Clip] = [:]
        var moved = false
        for var clip in clips {
            let start = first + (last - clip.end)
            if abs(start - clip.start) > 1e-6 { moved = true }
            clip.start = start
            changes[clip.id] = clip
        }
        guard moved, project.fits(changes) else { return nil }
        // Keep transitions at the cuts. After reflection an interior cut leads into
        // the former left clip, and a cut at the range start leads into the new first clip.
        for clip in clips where clip.transitionIn != nil { changes[clip.id]?.transitionIn = nil }
        for clip in clips where clip.transitionIn != nil {
            if let before = project.previous(touching: clip), ids.contains(before.id) {
                changes[before.id]?.transitionIn = clip.transitionIn
            } else if let atCut = changes.values.first(where: {
                $0.trackID == clip.trackID && abs($0.start - clip.start) < 1e-6
            }) {
                changes[atCut.id]?.transitionIn = clip.transitionIn
            } else {
                changes[clip.id]?.transitionIn = clip.transitionIn
            }
        }
        return changes
    }

    var canReverseAsGroup: Bool { selection.count > 1 && mirroredSelection() != nil }

    func reverseSelection(asGroup: Bool = false) {
        let targets = reverseTargets
        let changes: [UUID: Clip]
        if asGroup {
            guard let moved = mirroredSelection() else { return }
            changes = moved
        } else {
            guard !targets.isEmpty else { return }
            changes = [:]
        }
        let ids = Set(targets.map(\.id))
        let audio = Set(targets.filter { $0.kind == .audio && !$0.isReversed }.compactMap(\.assetID))
        for id in audio { media.prepareReversedAudio(id) }
        mutate { p in
            for i in p.clips.indices {
                let id = p.clips[i].id
                if let moved = changes[id] { p.clips[i] = moved }
                guard ids.contains(id) else { continue }
                let m = p.clips[i]
                if let from = m.reversedFrom {
                    // Older projects reversed into a copy of the file.
                    p.clips[i].assetID = from.assetID
                    p.clips[i].sourceStart = from.sourceStart
                    p.clips[i].reversedFrom = nil
                } else if let length = p.asset(m.assetID)?.duration {
                    p.clips[i].sourceStart = max(0, length - (m.sourceStart + m.sourceLength))
                    p.clips[i].ramp = m.ramp?.mirrored(length: length)
                    p.clips[i].reversed = m.playsBackwards ? nil : true
                }
            }
        }
    }

    // MARK: Gaps

    func deleteGap(on track: UUID, at t: Double) {
        guard let g = project.gap(on: track, at: t) else { return }
        mutate { $0.pullLeft(on: track, from: g.end, by: g.end - g.start) }
    }

    /// Closes the gaps on the selected clips' tracks, or on every track with nothing selected.
    func closeAllGaps(on tracks: [UUID]? = nil) {
        let chosen = tracks ?? {
            let selected = Set(project.clips.filter { selection.contains($0.id) }.map(\.trackID))
            return selected.isEmpty ? (project.videoTracks + project.audioTracks).map(\.id) : Array(selected)
        }()
        mutate { p in for t in chosen { p.closeAllGaps(on: t) } }
    }

    // MARK: Copy, paste, duplicate

    // MARK: Copy and paste properties

    /// Copying properties, a grade or a single inspector section replaces the previous settings.
    /// Copying timeline clips has its own clipboard.
    private enum InspectorCopy {
        case properties(picture: Clip?, sound: Clip?)
        case section(SectionCopy)
    }
    @Published private var inspectorCopy: InspectorCopy?

    /// The picked clip to copy from: one clip (a video and its own sound count as one).
    private var propertiesSource: (picture: Clip?, sound: Clip?)? {
        let picked = project.clips.filter { selection.contains($0.id) }
        guard Set(picked.map { $0.linkID ?? $0.id }).count == 1, let first = picked.first else { return nil }
        let picture = picked.first { $0.kind != .audio }
        let sound = picked.first { $0.kind == .audio } ?? (picture == nil ? first : nil)
        return (picture, sound)
    }

    var canCopyProperties: Bool { propertiesSource != nil }
    var canPasteProperties: Bool {
        guard case let .properties(picture, sound) = inspectorCopy else { return false }
        return unlockedSelection.contains { $0.kind == .audio ? sound != nil : picture != nil }
    }

    func copyProperties() {
        guard let s = propertiesSource else { return }
        inspectorCopy = .properties(picture: s.picture, sound: s.sound)
    }

    /// Everything about how a clip looks and sounds onto every picked clip it fits, as one undo step: Transform, Color,
    /// Hue/Saturation, Levels, Mask, Green Screen, fades and volume. Not speed (it would change lengths) or transitions.
    func pasteProperties() {
        guard case let .properties(picture, sound) = inspectorCopy else { return }
        let ids = project.unlocked(selection)
        guard !ids.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var c = p.clips[i]
                if c.kind == .audio {
                    guard let s = sound else { continue }
                    c.gainDB = s.gainDB
                    c.fadeIn = min(s.fadeIn, c.duration); c.fadeOut = min(s.fadeOut, c.duration)
                    c.fadeInCurve = s.fadeInCurve; c.fadeOutCurve = s.fadeOutCurve
                    c.voiceIsolation = s.voiceIsolation
                    c.eq = s.eq
                } else if let s = picture {
                    c.fadeIn = min(s.fadeIn, c.duration); c.fadeOut = min(s.fadeOut, c.duration)
                    c.fadeInCurve = s.fadeInCurve; c.fadeOutCurve = s.fadeOutCurve
                    if c.isTransformable, s.isTransformable {
                        c.transform = s.transform
                        c.mask = s.mask
                        c.grain = s.grain
                        c.blend = s.blend
                    }
                    let footage = c.kind == .video || c.kind == .image
                    if footage, s.kind == .video || s.kind == .image {
                        c.grade = s.grade
                        c.hueSaturation = s.hueSaturation
                        c.levels = s.levels
                        c.greenScreen = s.greenScreen
                    }
                }
                p.clips[i] = c
            }
        }
    }

    /// The picked clips that have anything to reset, or an effect to remove.
    var canResetProperties: Bool {
        project.clips.contains { c in
            selection.contains(c.id) && (c.transform.map { !$0.isIdentity } ?? false || c.fadeIn > 0 || c.fadeOut > 0
                || c.gainDB != 0 || c.grade.map { !$0.isNeutral } ?? false || c.hueSaturation.map { !$0.isNeutral } ?? false
                || c.levels.map { !$0.isNeutral } ?? false || c.mask.map { $0 != ClipMask() } ?? false
                || c.greenScreen.map { $0 != ChromaKey() } ?? false || c.grain.map { $0 != FilmGrain() } ?? false || c.blend.map { $0 != ClipBlend() } ?? false || c.voiceIsolation.map { $0 != VoiceIsolation(on: $0.on) } ?? false
                || c.eq.map { $0 != Equalizer() } ?? false)
        }
    }
    var canRemoveEffects: Bool {
        project.clips.contains { c in
            selection.contains(c.id) && (c.grade != nil || c.hueSaturation != nil || c.levels != nil || c.mask != nil
                || c.greenScreen != nil || c.grain != nil || c.blend != nil || c.dropShadow != nil || c.voiceIsolation != nil || c.eq != nil)
        }
    }

    /// Every picked clip back to how a new one starts, keeping the effects it has (at their starting values).
    func resetProperties() {
        let ids = project.unlocked(selection)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var c = p.clips[i]
                c.transform = nil
                c.fadeIn = 0; c.fadeOut = 0
                c.gainDB = 0
                if c.grade != nil { c.grade = ColorGrade() }
                if c.hueSaturation != nil { c.hueSaturation = HueSaturation() }
                if c.levels != nil { c.levels = LevelsAdjust() }
                if c.mask != nil { c.mask = ClipMask() }
                if c.greenScreen != nil { c.greenScreen = ChromaKey() }
                if c.grain != nil { c.grain = FilmGrain() }
                if c.blend != nil { c.blend = ClipBlend() }
                if c.voiceIsolation != nil { c.voiceIsolation = VoiceIsolation() }
                if c.eq != nil { c.eq = Equalizer() }
                p.clips[i] = c
            }
        }
    }

    func removeEffects() {
        let ids = project.unlocked(selection)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].grade = nil
                p.clips[i].hueSaturation = nil
                p.clips[i].levels = nil
                p.clips[i].mask = nil
                p.clips[i].greenScreen = nil
                p.clips[i].grain = nil
                p.clips[i].blend = nil
                p.clips[i].dropShadow = nil
                p.clips[i].voiceIsolation = nil
                p.clips[i].eq = nil
            }
        }
    }

    // MARK: Inspector clipboard

    /// A destination can accept a section even before the effect has been added.
    enum ClipSection: String {
        case grade = "Grade", hueSaturation = "Hue/Saturation", levels = "Levels", grain = "Grain"
        case mask = "Mask", greenScreen = "Green Screen", dropShadow = "Drop Shadow", blend = "Blend"
        case voiceIsolation = "Voice Isolation", equalizer = "Equalizer"
        case playback = "Playback", transform = "Transform", videoFade = "Video fade", audioFade = "Audio fade"
        case solid = "Solid", text = "Text", outline = "Outline", shadow = "Shadow", titlePosition = "Title Position"

        var isEffect: Bool {
            switch self {
            case .grade, .hueSaturation, .levels, .grain, .mask, .greenScreen, .dropShadow, .blend, .voiceIsolation, .equalizer:
                return true
            default: return false
            }
        }

        func accepts(_ clip: Clip) -> Bool {
            switch self {
            case .grade, .hueSaturation, .levels, .greenScreen: clip.kind == .video || clip.kind == .image
            case .grain, .mask, .dropShadow, .blend, .transform: clip.isTransformable
            case .voiceIsolation, .equalizer, .audioFade: clip.kind == .audio
            case .videoFade: clip.kind != .audio
            case .playback: clip.playsSource
            case .solid: clip.kind == .solid
            case .text, .outline, .shadow, .titlePosition: clip.kind == .text
            }
        }
    }

    private struct SectionCopy {
        let section: ClipSection
        let source: Clip
        /// Playback can include the volume of the video's linked sound.
        var volume: Double?
        /// Copy Grade in the Clip menu includes Hue/Saturation and Levels.
        /// Copying just the Grade section leaves those independent sections alone.
        var wholeGrade = false
    }

    private var copiedSection: SectionCopy? {
        guard case let .section(copy) = inspectorCopy else { return nil }
        return copy
    }

    func copySection(_ section: ClipSection, from source: Clip, sound: Clip? = nil) {
        let volume = section == .playback ? (sound ?? (source.kind == .audio ? source : nil))?.gainDB : nil
        inspectorCopy = .section(SectionCopy(section: section, source: source, volume: volume))
    }

    func hasSectionCopy(_ section: ClipSection) -> Bool { copiedSection?.section == section }

    private var unlockedSelection: [Clip] {
        let ids = project.unlocked(selection)
        return project.clips.filter { ids.contains($0.id) }
    }

    var pasteableSection: ClipSection? {
        guard let section = copiedSection?.section, unlockedSelection.contains(where: section.accepts) else { return nil }
        return section
    }

    /// A whole grade may contain only Hue/Saturation or Levels. Reveal the first section that will exist.
    func pastedSections(_ section: ClipSection) -> [ClipSection] {
        guard section == .grade, let copy = copiedSection, copy.wholeGrade else { return [section] }
        var sections: [ClipSection] = []
        if copy.source.grade != nil { sections.append(.grade) }
        if copy.source.hueSaturation != nil { sections.append(.hueSaturation) }
        if copy.source.levels != nil { sections.append(.levels) }
        return sections
    }

    /// Resolve the current selection on paste, including both existing and missing effects.
    func pasteSection(_ section: ClipSection) {
        guard let copy = copiedSection, copy.section == section else { return }
        let ids = Set(unlockedSelection.filter(section.accepts).map(\.id))
        guard !ids.isEmpty else { return }
        let source = copy.source
        if section == .playback {
            let group = project.unlocked(project.linked(ids))
            let sticky = self.sticky
            mutate { p in
                // A ramp belongs to the source footage. Paste the steady speed as the Speed field does.
                p.retime(ids: group, sticky: sticky) { $0.speed = source.speed; $0.ramp = nil }
                if let volume = copy.volume {
                    for i in p.clips.indices where ids.contains(p.clips[i].id) && p.clips[i].kind == .audio {
                        p.clips[i].gainDB = volume
                    }
                }
            }
            return
        }
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                var clip = p.clips[i]
                switch section {
                case .grade:
                    clip.grade = source.grade
                    if copy.wholeGrade {
                        clip.hueSaturation = source.hueSaturation
                        clip.levels = source.levels
                    }
                case .hueSaturation: clip.hueSaturation = source.hueSaturation
                case .levels: clip.levels = source.levels
                case .grain: clip.grain = source.grain
                case .mask: clip.mask = source.mask
                case .greenScreen: clip.greenScreen = source.greenScreen
                case .dropShadow: clip.dropShadow = source.dropShadow
                case .blend: clip.blend = source.blend
                case .voiceIsolation: clip.voiceIsolation = source.voiceIsolation
                case .equalizer: clip.eq = source.eq
                case .transform: clip.transform = source.transform
                case .videoFade, .audioFade:
                    clip.fadeIn = min(source.fadeIn, clip.duration)
                    clip.fadeOut = min(source.fadeOut, clip.duration)
                    clip.fadeInCurve = source.fadeInCurve
                    clip.fadeOutCurve = source.fadeOutCurve
                case .solid: clip.color = source.color
                case .text:
                    clip.text.fontName = source.text.fontName
                    clip.text.bold = source.text.bold
                    clip.text.size = source.text.size
                    clip.text.color = source.text.color
                    clip.text.tracking = source.text.tracking
                case .outline: clip.text.outline = source.text.outline
                case .shadow: clip.text.shadow = source.text.shadow
                case .titlePosition:
                    clip.text.x = source.text.x
                    clip.text.y = source.text.y
                case .playback: break
                }
                p.clips[i] = clip
            }
        }
    }

    /// Copied clips, shared by every open project so they can be pasted into another tab.
    struct Clipboard {
        /// Times measured from the earliest of them.
        var clips: [Clip] = []
        /// The media they play, so a project that hasn't got it can add it.
        var assets: [MediaAsset] = []
        /// Each clip's track by its place (V1 is 0), for pasting into another project.
        var trackIndex: [UUID: Int] = [:]
        /// The project they came from (its editor), where tracks are matched by id.
        weak var source: EditorModel?
    }
    static var clipboard = Clipboard()
    var clipboard: [Clip] { Self.clipboard.clips }

    // MARK: Copy and paste grade

    private var gradableSelection: [Clip] { unlockedSelection.filter(ClipSection.grade.accepts) }

    var canCopyGrade: Bool { gradableSelection.count == 1 }
    var canPasteGrade: Bool { hasSectionCopy(.grade) && !gradableSelection.isEmpty }

    func copyGrade() {
        guard let clip = gradableSelection.first else { return }
        inspectorCopy = .section(SectionCopy(section: .grade, source: clip, wholeGrade: true))
    }

    func pasteGrade() { pasteSection(.grade) }

    private var selectedForCopy: [Clip] {
        let ids = project.unlocked(project.linked(selection))
        return project.clips.filter { ids.contains($0.id) }
    }

    func copySelection() {
        let clips = selectedForCopy
        guard let t0 = clips.map(\.start).min() else { return }
        let used = Set(clips.compactMap(\.assetID) + clips.compactMap { $0.reversedFrom?.assetID })
        var index: [UUID: Int] = [:]
        for c in clips { index[c.id] = project.trackIndex(c.trackID, kind: c.kind.trackKind) }
        Self.clipboard = Clipboard(clips: clips.map { c in var c = c; c.start -= t0; return c },
                                   assets: project.assets.filter { used.contains($0.id) },
                                   trackIndex: index, source: self)
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    /// Pastes at the playhead, on the same tracks, over whatever is there (like Premiere), and moves
    /// the playhead to the end of what was pasted.
    func paste() {
        let board = Self.clipboard
        guard !board.clips.isEmpty else { return }
        if board.source === self {
            let copies = placed(board.clips, at: playhead)
            insert(copies)
            if let end = copies.map(\.end).max() { seek(to: end) }
            return
        }
        // From another project: its media is found here by file, or added to Media (the same files on disk),
        // and its clips go on the tracks in the same places.
        commitLive()
        var map: [UUID: UUID] = [:]
        var added: [MediaAsset] = []
        for a in board.assets {
            if let here = project.assets.first(where: { $0.id == a.id || $0.path == a.path }) {
                map[a.id] = here.id
            } else {
                added.append(a)
                map[a.id] = a.id
            }
        }
        let clips = board.clips.map { original -> Clip in
            var c = original
            if let id = c.assetID { c.assetID = map[id] ?? id }
            if let r = c.reversedFrom { c.reversedFrom?.assetID = map[r.assetID] ?? r.assetID }
            let kind = c.kind.trackKind
            let tracks = project.tracks(kind)
            if let i = board.trackIndex[original.id], i < tracks.count, !tracks[i].locked {
                c.trackID = tracks[i].id
            } else {
                c.trackID = kind == .video ? TrackToken.newVideo : TrackToken.newAudio
            }
            return c
        }
        let copies = placed(clips, at: playhead)
        let ids = Set(copies.map(\.id))
        mutate { p in
            p.assets.append(contentsOf: added)
            p.clips.append(contentsOf: copies)
            p.materializeTokens()
            p.resolveOverlaps(keeping: ids)
        }
        selection = ids
        if let end = copies.map(\.end).max() { seek(to: end) }
        if !added.isEmpty {
            media.expect(added)
            Task {
                _ = await media.restore(added)
                objectWillChange.send()
                setNeedsRebuild()
            }
        }
    }

    /// Puts a copy of the selection straight after it, on the same tracks.
    func duplicateSelection() {
        let clips = selectedForCopy
        guard let t0 = clips.map(\.start).min(), let t1 = clips.map(\.end).max() else { return }
        insert(placed(clips.map { c in var c = c; c.start -= t0; return c }, at: t1))
    }

    /// Fresh copies of clips (times relative to 0) placed at a time, with new ids and links kept
    /// between the copies. Copies whose track has gone or is locked land on an open track of their kind.
    func placed(_ clips: [Clip], at t: Double) -> [Clip] {
        var links: [UUID: UUID] = [:]
        return clips.map { original in
            var c = original
            c.id = UUID()
            if let l = c.linkID {
                if links[l] == nil { links[l] = UUID() }
                c.linkID = links[l]
            }
            c.start += t
            let token = c.trackID == TrackToken.newVideo || c.trackID == TrackToken.newAudio
            if !token, project.track(c.trackID) == nil || project.isLocked(c.trackID) {
                let kind = c.kind.trackKind
                c.trackID = project.tracks(kind).first { !$0.locked }?.id ?? (kind == .video ? TrackToken.newVideo : TrackToken.newAudio)
            }
            return c
        }
    }

    /// Sets every selected audio clip (or every audio clip, with none selected) to the same typical
    /// level, so quiet and loud recordings sit together. Clips without a waveform yet are left alone.
    func evenOutLevels() {
        let chosen = project.clips.filter { selection.contains($0.id) && $0.kind == .audio }
        let clips = (chosen.isEmpty ? project.clips.filter { $0.kind == .audio } : chosen).filter { !project.isLocked($0.trackID) }
        let gains = levelGains(of: clips)
        guard !gains.isEmpty else { return }
        mutate { p in
            for i in p.clips.indices {
                if let g = gains[p.clips[i].id] { p.clips[i].gainDB = g.clamped(to: -24...12) }
            }
        }
    }

    /// The clip gain that brings each audio clip to the same typical level, measured from its waveform
    /// (clips with no sound, or no waveform yet, are left out), clamped to the gain range.
    /// - Plain: every clip to -20 dB.
    /// - `matchOutput`: so they read the same on the output meters, each track's gain counted. The level
    ///   they meet at is the middle of where they play now, so the whole mix stays about as loud and each
    ///   clip moves as little as it can; none is turned up past 1 dB under full scale.
    func levelGains(of clips: [Clip], matchOutput: Bool = false) -> [UUID: Double] {
        var measured: [(clip: Clip, level: Double, peak: Double, track: Double)] = []
        for c in clips {
            guard let level = AudioLevels.envelopeDB(c, media: media) else { continue }
            let track = matchOutput ? project.track(c.trackID)?.gainDB ?? 0 : 0
            measured.append((c, level, AudioLevels.peakDB(c, media: media) ?? level, track))
        }
        guard !measured.isEmpty else { return [:] }
        let target: Double
        if matchOutput {
            let outputs = measured.map { $0.level + $0.clip.gainDB + $0.track }.sorted()
            let n = outputs.count
            target = n % 2 == 1 ? outputs[n / 2] : (outputs[n / 2 - 1] + outputs[n / 2]) / 2
        } else {
            target = -20
        }
        var gains: [UUID: Double] = [:]
        for m in measured {
            var g = target - m.level - m.track
            if matchOutput { g = min(g, -1 - m.peak - m.track) }
            gains[m.clip.id] = ((g * 10).rounded() / 10).clamped(to: -24...12)
        }
        return gains
    }

    /// Turns one audio track down while another has sound (music under a voice); nil stops it.
    func duck(_ track: UUID, under voice: UUID?, amount: Double? = nil) {
        mutate { p in
            p.updateTrack(track) { t in
                t.duckUnder = voice
                if let amount { t.duckDB = amount }
            }
        }
    }

    /// Sets (or with nil removes) the transition into a clip from the one before it.
    /// A change to the transition into each of several clips (unlocked ones), as one step.
    func setTransitions(into ids: Set<UUID>, _ change: @escaping (inout Transition?) -> Void) {
        let ids = project.unlocked(ids)
        mutate { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) { change(&p.clips[i].transitionIn) }
            p.makeRoomForTransitions(into: ids)
        }
    }

    func setTransition(into id: UUID, _ transition: Transition?) {
        mutate { p in
            if let i = p.index(of: id) { p.clips[i].transitionIn = transition }
            p.makeRoomForTransitions(into: [id])
        }
    }

    /// After a transition's length is dragged: room made for it where there isn't enough footage.
    func makeRoomForTransitions(into ids: Set<UUID>) {
        let ids = project.unlocked(ids)
        var p = project
        p.makeRoomForTransitions(into: ids)
        guard p != project else { return }
        mutate { $0.makeRoomForTransitions(into: ids) }
    }

    /// Puts a dissolve on the cut nearest the playhead, looking at selected clips first.
    /// A dissolve on the picked clips' cut nearest the playhead (either end of a picked clip).
    func addTransitionAtPlayhead() {
        guard let best = dissolveTarget else { return }
        setTransition(into: best.id, best.transitionIn ?? Transition())
    }

    private var dissolveTarget: Clip? {
        let cuts = project.clips.filter { c in
            c.kind != .audio && !project.isLocked(c.trackID) && project.previous(touching: c) != nil
        }
        let selected = cuts.filter { c in
            selection.contains(c.id) || project.previous(touching: c).map { selection.contains($0.id) } ?? false
        }
        return selected.min(by: { abs($0.start - playhead) < abs($1.start - playhead) })
    }

    // MARK: What the Clip menu can do with what's picked

    var canAddDissolve: Bool { dissolveTarget != nil }
    var canDuplicate: Bool { !selectedForCopy.isEmpty }
    var canReverse: Bool { project.clips.contains { selection.contains($0.id) && $0.playsSource && !project.isLocked($0.trackID) } }
    var canFreezeFrame: Bool { freezeTarget != nil }
    var canDeleteSelected: Bool { !selection.isEmpty || !mediaSelection.isEmpty || !folderSelection.isEmpty || !incomingSelection.isEmpty || !captionSelection.isEmpty }
    /// Picked clips with sound to caption (or captions to remove).
    var canCaption: Bool { !captionRecognitionActive && (!project.captionTargets(selection).isEmpty || (selection.isEmpty && !project.mixTargets.isEmpty)) }

    /// The Playback section back as it was: 100% with no ramp, and these clips' volume at 0 dB.
    func resetPlayback(volume: Set<UUID>) {
        let ids = project.linked(selection)
        let sticky = self.sticky
        mutate { p in
            p.retime(ids: ids, sticky: sticky) { c in
                c.speed = 1
                c.ramp = nil
            }
            for i in p.clips.indices where volume.contains(p.clips[i].id) { p.clips[i].gainDB = 0 }
        }
    }

    func setSpeed(_ speed: Double) {
        let ids = project.linked(selection)
        let sticky = self.sticky
        mutate { $0.setSpeed(ids: ids, speed: speed, sticky: sticky) }
    }

    func addTrack(_ kind: TrackKind) {
        mutate { p in _ = p.addTrack(kind) }
    }

    func removeTrack(_ id: UUID) {
        mutate { $0.removeTrack(id) }
    }

    func setSequence(width: Int, height: Int) {
        mutate { p in
            p.width = width
            p.height = height
            p.settingsLocked = true
        }
    }

    /// The video a "match sequence" command would use: the selected clip's, if it's a video clip.
    var matchableAsset: MediaAsset? {
        guard let clip = project.clips.first(where: { selection.contains($0.id) && $0.kind == .video }),
              let asset = project.asset(clip.assetID ?? UUID()), asset.width > 0 else { return nil }
        return asset
    }

    /// Whether the sequence already has a video's frame size and rate.
    func sequenceMatches(_ asset: MediaAsset) -> Bool {
        asset.width == project.width && asset.height == project.height && Self.standardFPS(asset.fps) == project.fps
    }

    /// Sets the sequence's frame size and rate to a video's (an undoable edit).
    func matchSequence(to asset: MediaAsset) {
        guard asset.kind == .video, asset.width > 0, asset.height > 0 else { return }
        // Frame size and rate only: HDR is picked by hand (Dynamic range), never by matching an iPhone clip.
        mutate { p in
            p.width = asset.width
            p.height = asset.height
            p.fps = Self.standardFPS(asset.fps)
            p.settingsLocked = true
        }
    }

    /// The sequence in HDR (HLG) or SDR (Rec.709), an undoable edit.
    func setHDR(_ on: Bool) {
        guard project.isHDR != on else { return }
        mutate { p in
            p.hdr = on ? true : nil
            p.settingsLocked = true
        }
    }

    func setFPS(_ fps: Double) {
        mutate { p in
            p.fps = fps
            p.settingsLocked = true
        }
    }

    // MARK: Files

    /// Before the project is closed (another opened, a new one, or quitting). With Auto-save on, a saved project
    /// is already on disk; untitled work asks before it's thrown away. With it off, any unsaved changes ask to be saved.
    func confirmDiscard(quitting: Bool = false) -> Bool {
        if Self.autosaves {
            // Quitting keeps untitled work in the recovery copy, which reopens next time.
            guard !quitting, isDirty, hasLibraryContent else { return true }
            if fileURL != nil { autosaveNow(); return true }
            let alert = TanCutAlert()
            alert.messageText = ui("放弃未保存的更改？","Discard unsaved changes?")
            alert.informativeText = ui("「\(title)」中的更改将丢失。","Your changes to “\(title)” will be lost.")
            alert.addButton(withTitle: ui("放弃更改","Discard"))
            alert.addButton(withTitle: ui("取消","Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            dropUnsaved()
            return true
        }
        commitLive()
        guard isDirty, hasLibraryContent else { return true }
        let alert = TanCutAlert()
        alert.messageText = ui("保存对「\(title)」的更改？","Save changes to “\(title)”?")
        alert.informativeText = ui("未保存的更改将丢失。","Your changes will be lost if you don't save them.")
        alert.addButton(withTitle: ui("保存","Save"))
        alert.addButton(withTitle: ui("取消","Cancel"))
        let dont = alert.addButton(withTitle: ui("不保存","Don't Save"))
        dont.keyEquivalent = "d"
        dont.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !isDirty
        case .alertThirdButtonReturn:
            dropUnsaved()
            return true
        default:
            return false
        }
    }

    /// Projects are saved as `.room`; `.cutplay` is the name from before the app was called Tan Cut：探咔.
    static let projectExtensions = ["room", "cutplay"]
    static func isProjectFile(_ url: URL) -> Bool { projectExtensions.contains(url.pathExtension.lowercased()) }

    /// Files handed to the app from outside: a project opens, anything else is imported.
    /// Files dropped on this tab: a project opens in a tab of its own, anything else is imported here.
    func handleOpen(_ urls: [URL]) {
        for project in urls where Self.isProjectFile(project) { Workspace.shared.open(project) }
        let media = urls.filter { !Self.isProjectFile($0) }
        if !media.isEmpty { importFiles(media) }
        if !TestRuntime.background { NSApp.activate() }
    }

    /// The project is closed, leaving an empty Untitled one in its place (⌘W on the only tab). Unsaved work
    /// asks first, as closing a tab does; returns false if that's cancelled.
    @discardableResult
    func closeProject() -> Bool {
        restoreIfNeeded()
        guard !isBlank else { return true }
        guard confirmDiscard() else { return false }
        load(Project(), url: nil)
        PreparedCutFile.clearRecovery(recoveryURL)
        recoveryFor = nil
        lastRecovered = nil
        lastSession = nil
        return true
    }

    func newProject() { Workspace.shared.newProject() }

    // MARK: Recent projects

    /// Projects opened or saved recently, newest first, as macOS keeps them for this app.
    @Published private(set) var recentProjects: [URL] = NSDocumentController.shared.recentDocumentURLs

    /// Adds a project to Open Recent. Test launches leave the list alone.
    private func noteRecent(_ url: URL) {
        let args = CommandLine.arguments
        guard !args.contains("--selftest"), !args.contains("--open") else { return }
        let paths = UserDefaults.standard.stringArray(forKey: "roomCatalog") ?? []
        let path = url.standardizedFileURL.path
        if !paths.contains(path) { UserDefaults.standard.set(paths + [path], forKey: "roomCatalog") }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        recentProjects = NSDocumentController.shared.recentDocumentURLs
    }

    func openRecent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            importError = "“\(url.lastPathComponent)” can't be found. It may have been moved or deleted."
            return
        }
        Workspace.shared.open(url)
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentProjects = []
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.projectExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Workspace.shared.open(url)
    }

    func save() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        guard let url = fileURL else { return saveAs() }
        write(to: url)
        noteRecent(url)
    }

    func saveAs() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "room") ?? .json]
        panel.nameFieldStringValue = title + ".room"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url)
        noteRecent(url)
    }

    /// Self-tests: saves as Save As would, without its panel.
    func saveForTest(to url: URL) { write(to: url) }

    func saveForAgent(stamp: CutStamp, connected: () -> Bool) async throws {
        try await startCut()
        defer { cutInFlight = false }
        try validateCutStamp(stamp)
        guard connected(), let url = fileURL else { throw MCPToolError(ui("项目尚未保存或连接已关闭。","The project is unsaved or the connection has closed.")) }
        guard write(to:url) else { throw MCPToolError(importError ?? ui("无法保存。","Could not save the project.")) }
    }

    @discardableResult
    private func write(to url: URL) -> Bool {
        guard !cutRecoveryPending else { importError = ui("工程需要重新打开核对，暂时不能覆盖。","Reopen the project before saving changes."); return false }
        storageEpoch &+= 1
        commitLive()
        do {
            // Copies dropped from Photos while it was unsaved go beside the project now.
            adoptHeldMedia(projectDir: url.deletingLastPathComponent())
            var saved = project
            saved.stampRelativePaths(projectDir: url.deletingLastPathComponent())
            autosaveQueue.sync {}
            var savedEdits = edits
            if let fileURL, fileURL.standardizedFileURL != url.standardizedFileURL {
                savedEdits = CutLedger()
                savedEdits.locks = edits.locks
                savedEdits.subtitleLocks = edits.subtitleLocks
            }
            try PreparedCutFile.save(SavedDocument(project:saved, library:book, edits:savedEdits),to:url)
            transcriptReuse.saved(saved)
            edits = savedEdits
            // Keep zsir metadata beside the native .room file. The native project remains authoritative for
            // playback, while the sidecar gives agents and interchange tools stable IDs and integer frames.
            // A destination with an existing valid sidecar keeps its identity. Save As without one starts a
            // separate project identity so two copies cannot collide during later collaboration or handoff.
            let destinationSidecar = ZsirSidecarStore.sidecarURL(for: url)
            let fm = FileManager.default
            var canWriteSidecar = true
            var existingSidecar: ZsirSidecar?
            if fm.fileExists(atPath: destinationSidecar.path) {
                do {
                    existingSidecar = try ZsirSidecarStore.read(from: destinationSidecar)
                } catch {
                    // Never replace a sidecar we cannot understand. A future zsir version may own it.
                    canWriteSidecar = false
                    importError = ui("已保存 \(url.lastPathComponent)，原有项目元数据无法读取，已保留原样。","Saved \(url.lastPathComponent), but its project metadata was left unchanged because it could not be read.")
                }
            }
            do {
                // Save As creates an independent project identity unless the destination already has one.
                if canWriteSidecar {
                    let sidecar = ZsirProjectAdapter.makeSidecar(from: saved, roomURL: url, existing: existingSidecar)
                    try ZsirSidecarStore.write(sidecar, to: destinationSidecar)
                }
            } catch {
                importError = ui("已保存 \(url.lastPathComponent)，但无法保存项目元数据。","Saved \(url.lastPathComponent), but project metadata could not be saved.")
            }
            if fileURL == nil || recoveryFor != nil { PreparedCutFile.clearRecovery(recoveryURL) }
            recoveryFor = nil
            lastRecovered = nil
            fileURL = url
            isDirty = false
            lastSession = url.path
            return true
        } catch {
            importError = ui("无法保存到 \(url.lastPathComponent)。","Could not save \(url.lastPathComponent).")
            return false
        }
    }

    func load(_ p: Project, url: URL?, offerLocate: Bool = false, library: LibraryBook? = nil, edits savedEdits: CutLedger? = nil) {
        browser.close(reset:true)
        sourceReviewID = nil
        beforeSourceReview = nil
        eventUndo = []; eventRedo = []; browsing = [:]; eventExpanded = true; eventScroll = [:]
        editorArea = .timeline
        if let library, !library.valid {
            importError = ui("时间线索引损坏，未载入该项目。","The timeline index is damaged. The project was left closed.")
            return
        }
        storageEpoch &+= 1
        installingCut = true
        defer { installingCut = false }
        cutRecoveryPending = (savedEdits?.version ?? 1) != 1
        pendingCutURL = cutRecoveryPending ? url : nil
        edits = savedEdits ?? CutLedger()
        book = library ?? LibraryBook()
        histories.removeAll()
        eventFilter = .all
        documentGeneration &+= 1
        resetCaptionWork()
        selectedCaptionTrack = nil
        stopInterviewPreview()
        interview.reset()
        externalInterviews.clear()
        contentSession.reset()
        agentChat.reset()
        agentPanelOpen = false
        // Something's open now: what was open last time isn't reopened over it.
        needsRestore = false
        if isPlaying { pause() }
        commitLive()
        undoStack.removeAll()
        redoStack.removeAll()
        redoKnown.removeAll()
        selection = []
        mediaSelection = []
        folderSelection = []
        mediaFolder = nil
        playhead = 0
        // Its files are loading from here: drawn as clips, not as missing, until they're found or aren't.
        media.expect(p.assets)
        // Older projects: bookmarks for files and folders that are where they were.
        var p = p
        for i in p.assets.indices where p.assets[i].bookmark == nil { p.assets[i].bookmark = Bookmark.make(p.assets[i].path) }
        for i in (p.folders ?? []).indices where p.folders![i].bookmark == nil { p.folders![i].bookmark = Bookmark.make(p.folders![i].path) }
        transcriptReuse.reset(p)
        project = p
        fileURL = url
        interview.resumeList(on:self,recoverSavedGroup:true)
        isDirty = false
        if p.duration > 0 {
            // Fit the entire timeline and its contents on open (and re-fit once the window reports its real width).
            view.needsInitialFit = true
            zoomToFit()
        } else {
            view.needsInitialFit = false
            setView(pps: 80, scrollX: 0)
        }
        fitRows()
        setNeedsRebuild()
        Task {
            let reconverted = await media.restore(p.assets)
            for i in self.project.assets.indices {
                if let path = reconverted[self.project.assets[i].id] { self.project.assets[i].playablePath = path }
            }
            self.objectWillChange.send()
            self.setNeedsRebuild()
            await self.syncFolders()
            // Copies held for an unsaved project that's been left behind.
            if !CommandLine.arguments.contains("--selftest") { self.clearUnusedHeldMedia() }
            if offerLocate, !self.missingAssets.isEmpty { self.offerToLocateMissing() }
        }
    }

    // MARK: Missing media

    /// Library items whose file can't be found.
    var missingAssets: [MediaAsset] {
        project.assets.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Points a library item at a new file, then looks in that file's folder for any other missing
    /// items by file name. Returns false when the chosen file can't stand in for the item.
    @discardableResult
    func relink(_ id: UUID, to url: URL) async -> Bool {
        guard let old = project.assets.first(where: { $0.id == id }),
              let fresh = await media.importFile(url, replacing: old),
              let i = project.assets.firstIndex(where: { $0.id == id }) else { return false }
        commitLive()
        var found = fresh
        found.bookmark = Bookmark.make(fresh.path)
        project.assets[i] = found
        // In a linked folder that's gone: the folder is where this file is now, if it's the same place in it.
        if let root = project.linkedFolder(holding: old.path), !MediaFolder.isFolder(root.path) {
            let inside = String(old.path.dropFirst(root.path.count))
            let now = url.standardizedFileURL.path
            if now.hasSuffix(inside) {
                let moved = String(now.dropLast(inside.count))
                if MediaFolder.isFolder(moved) { await relinkFolder(root.path, to: moved) }
            }
        }
        let folder = url.deletingLastPathComponent()
        for other in missingAssets where other.id != id {
            let candidate = folder.appendingPathComponent(URL(fileURLWithPath: other.path).lastPathComponent)
            guard FileManager.default.fileExists(atPath: candidate.path),
                  var found = await media.importFile(candidate, replacing: other),
                  let j = project.assets.firstIndex(where: { $0.id == other.id }) else { continue }
            found.bookmark = Bookmark.make(found.path)
            project.assets[j] = found
        }
        // Undo snapshots still hold the old paths, so they can't be kept.
        undoStack.removeAll()
        redoStack.removeAll()
        redoKnown.removeAll()
        didChange()
        return true
    }

    // MARK: Files changed on disk

    private var checkingDisk = false

    /// Opens again any library files that changed on disk since they were opened (saved over,
    /// re-exported from another app). Run when Tan Cut：探咔 comes back to the front. A file still being
    /// written (its size or date still moving) is waited on, and looked at again a little later.
    func reloadChangedMedia() {
        // Missing files put back while Tan Cut：探咔 was in the background come back too.
        if project.assets.contains(where: { a in
            media.looksOffline(a) && MediaStore.FileStamp(a.path).map { reopenTried[a.id] != $0 } == true
        }) {
            Task { await reopenReturned() }
        }
        guard !checkingDisk, !media.changedOnDisk(project.assets).isEmpty else { return }
        checkingDisk = true
        Task {
            defer { checkingDisk = false }
            for _ in 0..<60 {
                let changed = media.changedOnDisk(project.assets)
                if changed.isEmpty { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let now = media.changedOnDisk(project.assets)
                let settled = Set(changed.filter { now[$0.key] == $0.value }.map(\.key))
                if !settled.isEmpty { await reloadMedia(settled) }
                if settled.count == changed.count { return }
            }
        }
    }

    /// Missing items' files as they were when last tried, so an unreadable one isn't tried over and over.
    private var reopenTried: [UUID: MediaStore.FileStamp] = [:]

    /// Items whose files are back at the same place (put back after being deleted or moved away): opened
    /// again, and their clips show them. With ids (imported again), those that are missing or whose file
    /// isn't the one that was opened (deleted and put back while open); with nil, every missing one.
    func reopenReturned(_ ids: Set<UUID>? = nil) async {
        let back = Set(project.assets.filter { a in
            guard (ids?.contains(a.id) ?? true), let stamp = MediaStore.FileStamp(a.path) else { return false }
            guard media.isOffline(a) || (ids != nil && !media.changedOnDisk([a]).isEmpty) else { return false }
            // Looked for on its own (coming back to Tan Cut：探咔): a file that couldn't be opened isn't tried
            // again until it changes.
            if ids == nil, reopenTried[a.id] == stamp { return false }
            reopenTried[a.id] = stamp
            return true
        }.map(\.id))
        guard !back.isEmpty else { return }
        await reloadMedia(back)
        for i in project.assets.indices where back.contains(project.assets[i].id) && !media.isOffline(project.assets[i]) {
            project.assets[i].bookmark = Bookmark.make(project.assets[i].path)
        }
        setNeedsRebuild()
    }

    /// Opens library items' files again as they are on disk now (Reload from Disk). Clips keep their
    /// places and trims; a clip past the end of a file that got shorter is cut to fit (one undo step).
    func reloadMedia(_ ids: Set<UUID>) async {
        let olds = project.assets.filter { ids.contains($0.id) && FileManager.default.fileExists(atPath: $0.path) }
        guard !olds.isEmpty else { return }
        var reloaded = Set<UUID>()
        var described = false
        for old in olds {
            guard let fresh = await media.reload(old),
                  let i = project.assets.firstIndex(where: { $0.id == old.id }) else { continue }
            reloaded.insert(old.id)
            var a = project.assets[i]
            a.playablePath = fresh.playablePath
            a.duration = fresh.duration
            a.width = fresh.width
            a.height = fresh.height
            a.fps = fresh.fps
            a.hasAudio = fresh.hasAudio
            if a != project.assets[i] {
                commitLive()
                project.assets[i] = a
                described = true
            }
        }
        guard !reloaded.isEmpty else { return }
        sourcePreview.clear()
        if described {
            isDirty = true
            mutate { $0.fitClips(toMedia: reloaded) }
        }
        objectWillChange.send()
        setNeedsRebuild()
    }

    /// Asks where a missing item's file is. With `thenOthers`, keeps asking for whatever is still
    /// missing afterwards until everything is found or the panel is cancelled.
    func locate(_ id: UUID, thenOthers: Bool = false) {
        guard let asset = project.assets.first(where: { $0.id == id }) else { return }
        let original = URL(fileURLWithPath: asset.path)
        let panel = NSOpenPanel()
        panel.message = ui("定位「\(original.lastPathComponent)」","Locate “\(original.lastPathComponent)”")
        panel.prompt = "Locate"
        panel.allowedContentTypes = Self.importTypes
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = original.lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if await relink(id, to: url) {
                if thenOthers, let next = missingAssets.first { locate(next.id, thenOthers: true) }
            } else {
                importError = "“\(url.lastPathComponent)” can't be used in place of “\(original.lastPathComponent)”."
            }
        }
    }

    private func offerToLocateMissing() {
        let missing = missingAssets
        guard let first = missing.first else { return }
        // A linked folder that's gone: located once, for everything in it.
        if let f = project.folders?.first(where: { f in !MediaFolder.isFolder(f.path) && missing.contains { MediaFolder.contains(f.path, $0.path) } }) {
            let n = missing.filter { MediaFolder.contains(f.path, $0.path) }.count
            let alert = TanCutAlert()
            alert.messageText = ui("找不到文件夹「\(f.name)」","The folder “\(f.name)” is missing")
            alert.informativeText = ui("找不到文件夹中的 \(n) 项素材。重新定位文件夹即可恢复关联。","\(n) item\(n == 1 ? " in it can't" : "s in it can't") be found. Locate the folder and everything in it is found again.")
            alert.addButton(withTitle: ui("定位…","Locate…"))
            alert.addButton(withTitle: ui("暂不处理","Not Now"))
            if alert.runModal() == .alertFirstButtonReturn { locateFolder(f.id) }
            return
        }
        let names = missing.prefix(6).map { URL(fileURLWithPath: $0.path).lastPathComponent }
        let alert = TanCutAlert()
        alert.messageText = missing.count == 1 ? ui("找不到 1 个素材文件","1 media file is missing") : ui("找不到 \(missing.count) 个素材文件","\(missing.count) media files are missing")
        alert.informativeText = names.joined(separator: "\n") + (missing.count > names.count ? "\n…" : "")
            + ui("\n\n定位一个素材后，将自动查找同目录下的其他素材。","\n\nLocate one and any others in the same folder are found too.")
        alert.addButton(withTitle: ui("选择文件夹…","Choose Folder…"))
        alert.addButton(withTitle: ui("定位一个文件…","Locate One…"))
        alert.addButton(withTitle: ui("暂不处理","Not Now"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: locateMissingInFolder()
        case .alertSecondButtonReturn: locate(first.id, thenOthers: true)
        default: break
        }
    }
}

// MARK: Project library

extension EditorModel {
    private var document: SavedDocument { SavedDocument(project: project, library: book, edits: edits) }
    var timelineTitle: String { book.current.title }
    var hasLibraryContent: Bool {
        !project.assets.isEmpty || !project.clips.isEmpty || !(project.folders ?? []).isEmpty ||
            book.name != nil || !book.events.isEmpty || book.timelines.count > 1 ||
            !["时间线 1","Timeline 1"].contains(timelineTitle) || !(project.captionStylePresets ?? []).isEmpty
    }
    private func libraryChanged() {
        isDirty = true
        lastEdit = Date()
    }
    func setContentShelf(_ items: [ContentShelfItem]) {
        guard items != contentShelf else { return }
        book.contentShelf = items.isEmpty ? nil : items
        libraryChanged()
    }
    func nameLibrary(_ name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        book.name = clean
        libraryChanged()
    }
    func renameTimeline(_ slot: String, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = book.timelines.firstIndex(where: { $0.slot == slot }),
              name != book.timelines[i].title else { return }
        book.timelines[i].title = name
        libraryChanged()
    }
    func moveTimeline(_ slot: String, beforeSlot target: String) {
        var order = book.timelines
        guard let i = order.firstIndex(where: { $0.slot == slot }),
              let j = order.firstIndex(where: { $0.slot == target }), i != j else { return }
        order.insert(order.remove(at: i), at: j)
        book.timelines = order
        libraryChanged()
    }
    func closeTimeline(_ slot: String) {
        guard let next = book.timelines.first(where: { !$0.closed && $0.slot != slot }),
              let i = book.timelines.firstIndex(where: { $0.slot == slot }) else { return }
        if book.current.slot == slot { switchTimeline(next.slot) }
        book.timelines[i].closed = true
        libraryChanged()
    }
    func addTimeline(_ imported: Project? = nil) {
        if book.name == nil && fileURL == nil { book.name = project.exportName }
        var edit = imported ?? Project()
        if imported == nil {
            edit.fps = project.fps
            edit.width = project.width
            edit.height = project.height
            edit.hdr = project.hdr
        } else {
            // Reuse known files by path when bringing a timeline into this library.
            var ids: [UUID:UUID] = [:]
            for asset in edit.assets {
                if let old = project.assets.first(where: { $0.path == asset.path }) { ids[asset.id] = old.id }
                else { project.assets.append(asset) }
            }
            for i in edit.clips.indices {
                if let id = edit.clips[i].assetID, let known = ids[id] { edit.clips[i].assetID = known }
            }
            media.expect(project.assets)
            let toRestore = project.assets
            Task { _ = await media.restore(toRestore); setNeedsRebuild() }
        }
        edit.usePool(of: Project())
        var n = book.timelines.count + 1
        while book.timelines.contains(where: { $0.title == ui("时间线 \(n)","Timeline \(n)") }) { n += 1 }
        let entry = LibraryBook.Timeline(title: edit.exportName ?? ui("时间线 \(n)","Timeline \(n)"), edit: edit)
        book.timelines.append(entry)
        switchTimeline(entry.slot)
    }
    func switchTimeline(_ slot: String) {
        guard !cutRecoveryPending else { return }
        var next = book
        guard let i = next.timelines.firstIndex(where: { $0.slot == slot }),
              let j = next.timelines.firstIndex(where: { $0.edit == nil }),
              var incoming = next.timelines[i].edit else { return }
        if NSApp.keyWindow?.firstResponder is NSText { NSApp.keyWindow?.makeFirstResponder(nil) }
        let wasBackground = isBackground
        suspend()
        commitLive()
        let old = next.timelines[j].slot
        browsing[old] = (eventFilter,eventExpanded)
        histories[old] = TimelineHistory(undo: undoStack, redo: redoStack, known: redoKnown,
                                         position: playhead, chat: agentChat, interview: interview, presets: project.captionStylePresets,
                                         sourceCaptions: project.sourceCaptions, sourceBreaks: project.sourceBreaks,
                                         audioDefaults: Self.audioDefaults(in: project),
                                         transcriptSources: project.transcriptSources,
                                         inactiveSourceAudioEditions: project.inactiveSourceAudioEditions)
        let history = histories.removeValue(forKey: slot)
        var outgoing = project
        outgoing.usePool(of: Project())
        incoming.usePool(of: project)
        next.timelines[j].edit = outgoing
        next.timelines[i].edit = nil
        next.timelines[i].closed = false
        documentGeneration &+= 1
        resetCaptionWork()
        stopInterviewPreview()
        interview = history?.interview ?? InterviewSession()
        contentSession.reset()
        agentChat = history?.chat ?? AgentConversation()
        selection = []
        captionSelection = []
        captionsFocused = false
        captionEditRequest = nil
        clearMediaPicks()
        captionCache = nil
        book = next
        if let choice = browsing[slot] {
            eventExpanded = choice.1
            eventFilter = choice.0
            if case .event = eventFilter, selectedEvent == nil { eventFilter = .all }
        }
        let prior = installingCut
        installingCut = true
        project = incoming
        installingCut = prior
        undoStack = history?.undo ?? []
        redoStack = history?.redo ?? []
        redoKnown = history?.known ?? []
        // A sibling may have saved a look while this timeline was parked.
        // Its pool must survive undoing a local cut.
        if history?.presets != project.captionStylePresets {
            for i in undoStack.indices { undoStack[i].captionStylePresets = project.captionStylePresets }
            for i in redoStack.indices { redoStack[i].captionStylePresets = project.captionStylePresets }
        }
        // Only rebase assets actually corrected on another timeline. Undo for
        // unrelated sources and this timeline's occurrences stays independent.
        let defaults = Self.audioDefaults(in: project)
        let oldDefaults = history?.audioDefaults ?? defaults
        let changedDefaults = Set(oldDefaults.keys).union(defaults.keys).filter { oldDefaults[$0] != defaults[$0] }
        func rebase<Value:Equatable>(_ field:WritableKeyPath<Project,[UUID:Value]?>,from saved:[UUID:Value]?) {
            let then = saved ?? [:], now = project[keyPath:field] ?? [:]
            let changed = Set(then.keys).union(now.keys).filter { then[$0] != now[$0] }.union(changedDefaults)
            guard !changed.isEmpty else { return }
            func merge(_ p:inout Project) {
                var merged = p[keyPath:field] ?? [:]
                for key in changed { merged[key] = now[key] }
                p[keyPath:field] = merged.isEmpty ? nil : merged
            }
            for i in undoStack.indices { merge(&undoStack[i]) }
            for i in redoStack.indices { merge(&redoStack[i]) }
        }
        rebase(\.sourceCaptions,from:history?.sourceCaptions)
        rebase(\.sourceBreaks,from:history?.sourceBreaks)
        rebase(\.transcriptSources,from:history?.transcriptSources)
        rebase(\.inactiveSourceAudioEditions,from:history?.inactiveSourceAudioEditions)
        if !changedDefaults.isEmpty {
            func rebaseAudioDefaults(_ p: inout Project) {
                for i in p.assets.indices where changedDefaults.contains(p.assets[i].id) {
                    p.assets[i].audioStreamID = defaults[p.assets[i].id]
                }
            }
            for i in undoStack.indices { rebaseAudioDefaults(&undoStack[i]) }
            for i in redoStack.indices { rebaseAudioDefaults(&redoStack[i]) }
        }
        sourceCaptionSelection = []
        playhead = min(history?.position ?? 0, project.duration)
        clock.update(time:playhead,fps:project.fps)
        interview.resumeList(on:self)
        view.needsInitialFit = project.duration > 0
        if project.duration > 0 { zoomToFit() } else { setView(pps: 80, scrollX: 0) }
        fitRows()
        libraryChanged()
        if !wasBackground { resume() }
        setNeedsRebuild()
    }

    var selectedEvent: LibraryBook.Event? {
        guard case .event(let id) = eventFilter else { return nil }
        return book.events.first { $0.id == id }
    }
    func filterEvent(_ filter: EventFilter) {
        clearMediaPicks()
        mediaFolder = nil
        browser.close()
        eventFilter = filter
        focusArea(.events)
    }
    var eventAssets: [MediaAsset] {
        switch eventFilter {
        case .all: return project.assets
        case .unassigned:
            let assigned = Set(book.events.flatMap(\.members))
            return project.assets.filter { !assigned.contains($0.id) }
        case .event:
            let members = selectedEvent?.members ?? []
            return project.assets.filter { members.contains($0.id) }
        }
    }
    private func changeEvents(_ next: [LibraryBook.Event]) {
        guard !cutInFlight, !cutRecoveryPending, book.events != next else { return }
        commitLive()
        var counts = histories.mapValues { $0.undo.count }
        counts[book.current.slot] = undoStack.count
        eventUndo.append(LibraryEventChange(before:book.events,after:next,levels:counts))
        if eventUndo.count > 200 { eventUndo.removeFirst() }
        eventRedo.removeAll()
        installEvents(next)
    }
    private func installEvents(_ next: [LibraryBook.Event]) {
        book.events = next
        edits.poolRevision += 1
        if case .event = eventFilter, selectedEvent == nil { filterEvent(.all) }
        if eventFilter != .all {
            let shown = Set(eventAssets.map(\.id))
            if !mediaSelection.isSubset(of:shown) { clearMediaPicks();leaveSource() }
        }
        libraryChanged()
    }
    private func replayEvent(redo: Bool) -> Bool {
        guard let step = redo ? eventRedo.last : eventUndo.last else { return false }
        let barrier = step.levels[book.current.slot] ?? 0
        if redo ? (undoStack.count < barrier && !redoStack.isEmpty) : undoStack.count > barrier { return false }
        guard let next = step.apply(book.events,forward:redo,assets:Set(project.assets.map(\.id))) else {
            importError = ui("事件已在别处修改，未覆盖最新归类。","Events changed elsewhere. Nothing was overwritten.")
            if redo { eventRedo.removeLast() } else { eventUndo.removeLast() }
            return true
        }
        if redo { eventRedo.removeLast();eventUndo.append(step) }
        else { eventUndo.removeLast();eventRedo.append(step) }
        installEvents(next)
        return true
    }
    func saveEvent(_ raw: String, id: UUID? = nil, includeSelection: Bool = true, members: Set<UUID>? = nil) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if book.events.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame && $0.id != id }) {
            importError = ui("已有同名事件，请换个名称。","An event already has this name.")
            return
        }
        var events = book.events
        if let id {
            guard let i = events.firstIndex(where: { $0.id == id }) else { return }
            events[i].name = name
            changeEvents(events)
        } else {
            let ids = includeSelection ? (members ?? mediaSelection).intersection(project.assets.map(\.id)) : []
            for i in events.indices { events[i].members.subtract(ids) }
            let event = LibraryBook.Event(id:UUID(),name:name,members:ids)
            events.append(event)
            changeEvents(events)
            eventExpanded = true
            filterEvent(.event(event.id))
        }
    }
    func assignEvent(_ ids: Set<UUID>, to event: UUID?) {
        guard !ids.isEmpty, ids.isSubset(of:project.assets.map(\.id)),
              event == nil || book.events.contains(where: { $0.id == event }) else { return }
        var events = book.events
        for i in events.indices {
            if events[i].id == event { events[i].members.formUnion(ids) }
            else { events[i].members.subtract(ids) }
        }
        changeEvents(events)
    }
    func reorderEvent(_ id:UUID, before target:UUID?) {
        guard id != target, let event = book.events.first(where:{ $0.id == id }) else { return }
        var next = book.events.filter { $0.id != id }
        if let target {
            guard let index = next.firstIndex(where:{ $0.id == target }) else { return }
            next.insert(event,at:index)
        } else { next.append(event) }
        changeEvents(next)
    }
    func removeEvent(_ id: UUID) { changeEvents(book.events.filter { $0.id != id }) }
}

// MARK: - Durable Agent transactions. The document, its receipt and its inverse are one snapshot.
extension EditorModel {
    func interviewEvidence(scope: InterviewScope) throws -> InterviewEvidence {
        let speech = project.asset(scope.sourceID).map { sourceSheet($0).0 }
        var heard:[UUID:Waveform] = [:]
        if let a = project.asset(scope.sourceID) {
            heard[a.id] = media.waveform(a.id,audioStreamID:a.audioStreamID)
        } else {
            for clip in CaptionCoverage.audibleClips(in:project) {
                if let id = clip.assetID { heard[clip.id] = media.waveform(id,audioStreamID:clip.audioStreamID) }
            }
        }
        return try InterviewEvidence(project: project, doc: contentDocument(scope.sourceID), scope: scope, stamp: cutStamp, playhead:playhead, waveforms:heard,
                              playbackStamps:media.playbackStamps,sourceSheet:speech)
    }

    /// Text lookup works from the saved document while the movie is opening.
    /// An edit cannot start from a wholly unavailable source. Check other
    /// clips individually once we know exactly which excerpts will be used.
    func requireInterviewSource(_ scope: InterviewScope) throws {
        if let source = scope.sourceID { return try requireInterviewMedia([source]) }
        let audible = Set(project.audioTracks.filter(project.isAudible).map(\.id))
        let ids = Set(project.clips.compactMap { c -> UUID? in
            guard c.kind == .audio, audible.contains(c.trackID) else { return nil }
            if case .range(let a, let b) = scope, c.end <= a || c.start >= b { return nil }
            return c.assetID
        })
        if !ids.isEmpty, !ids.contains(where:{ media.playbackStamps[$0] != nil }) {
            try requireInterviewMedia(ids)
        }
    }

    func requireInterviewMedia(_ ids: Set<UUID>) throws {
        if !media.opening.isDisjoint(with:ids) {
            throw MCPToolError(ui("素材还在载入。请查看 macOS 的文件访问提示，载入后重试。现在仍可以查原话。","Media is loading. Check for macOS file access prompts and retry. You can still search the transcript."))
        }
        for id in ids {
            guard let a = project.asset(id), !media.isOffline(a), media.playbackStamps[id] != nil else {
                throw MCPToolError("offline_media：未读到原片。请在素材面板重新链接或导入文件，再试听。")
            }
        }
    }

    func validateCutStamp(_ expected: CutStamp) throws {
        let actual = cutStamp
        guard actual.projectID == expected.projectID && actual.slot == expected.slot && actual.generation == expected.generation else {
            throw MCPToolError("scope_mismatch：项目或时间线已切换，请重新选择。")
        }
        guard expected == actual, liveSnapshot == nil else {
            throw MCPToolError("stale：工程已从修订 \(expected.revision) 变为 \(actual.revision)。保留当前修改，请重新生成。")
        }
    }

    func validateCut(_ draft: CutDraft) throws {
        let evidence = draft.evidence
        try validateCutStamp(evidence.stamp)
        guard evidence.project == project else { throw MCPToolError("stale：工程已更改。") }
        let current = try interviewEvidence(scope: evidence.scope)
        guard current.resultSet == evidence.resultSet else { throw MCPToolError("stale：文稿已刷新，请重新检索。") }
        // Check player readiness before touching paths. A macOS access panel
        // may still be waiting while the saved transcript is already readable.
        try requireInterviewMedia(Set(draft.plan.clips.compactMap(\.assetID)))
        try evidence.checkFiles(draft.plan.clips)
        try validateInterviewAudio(draft.plan.project)
        if let locked = edits.locks[evidence.stamp.slot], evidence.scope.sourceID == nil {
            for segment in draft.plan.segments {
                for r in segment.intervals where project.clips.contains(where: {
                    locked.contains($0.id) && $0.start < evidence.time.seconds(r.upperBound) && $0.end > evidence.time.seconds(r.lowerBound)
                }) { throw MCPToolError("locked_object：选段中有已锁定的片段。") }
            }
        }
        if edits.subtitleLocks.contains(cutStamp.slot), project.captions != nil {
            throw MCPToolError("locked_object：字幕已锁定。")
        }
    }

    private func startCut() async throws {
        while cutInFlight || autosaveInFlight {
            try await Task.sleep(for: .milliseconds(15))
        }
        guard !cutRecoveryPending else { throw MCPToolError("pending_recovery：请重新打开工程核对。") }
        try Task.checkCancellation()
        cutInFlight = true
    }

    /// Stage on the same queue as autosave. No UI state is installed until the complete file
    /// is readable. A competing manual edit or close invalidates the staged result.
    private func persistCut(_ next: SavedDocument, from original: SavedDocument,
                            check: () throws -> Void, install: () -> Void) async throws {
        let named = fileURL != nil && Self.autosaves
        let url = named ? fileURL! : recoveryURL
        let epoch = storageEpoch
        let stamp = cutStamp
        let interruption = injectCutFailure
        injectCutFailure = nil
        guard let ledger = next.edits, next.library?.valid == true else { throw MCPToolError(ui("无效的项目快照。","Invalid project snapshot.")) }
        let prepared: PreparedCutFile = try await withCheckedThrowingContinuation { continuation in
            autosaveQueue.async {
                do { continuation.resume(returning: try PreparedCutFile.stage(next, url:url, named:named)) }
                catch { continuation.resume(throwing:error) }
            }
        }
        defer { try? FileManager.default.removeItem(at: prepared.temporary) }
        try Task.checkCancellation()
        try validateCutStamp(stamp)
        guard epoch == storageEpoch, original == document, !cutRecoveryPending,
              named == (fileURL != nil && Self.autosaves) else { throw MCPToolError("stale：保存期间工程已变化。") }
        try check()
        if interruption == .beforeReplace { throw MCPToolError("模拟保存前退出") }
        try prepared.replace()
        if interruption == .afterReplace || PreparedCutFile.identity(url) != prepared.stagedIdentity {
            quarantineCut(at:url,named:named)
            throw MCPToolError("pending_recovery：写入结果待核对，请重新打开工程。")
        }
        installingCut = true
        install()
        edits = ledger
        installingCut = false
        guard next == document else {
            quarantineCut(at:url,named:named)
            throw MCPToolError("pending_recovery：工程回读不一致，请重新打开。")
        }
        if named {
            transcriptReuse.saved(next.project)
            if recoveryFor != nil { PreparedCutFile.clearRecovery(recoveryURL) }
            recoveryFor = nil; lastRecovered = nil; lastSession = url.path; isDirty = false
        } else {
            lastRecovered = next; recoveryFor = fileURL?.path; lastSession = fileURL?.path ?? "untitled"; isDirty = true
        }
        lastEdit = Date()
    }

    private func quarantineCut(at url: URL, named: Bool) {
        pendingCutURL = url
        cutRecoveryPending = true
        if !named { recoveryFor = fileURL?.path }
        lastSession = fileURL?.path ?? "untitled"
        stopInterviewPreview()
    }

    func recoverCut() {
        guard cutRecoveryPending, let url = pendingCutURL else { return }
        guard let data = try? Data(contentsOf:url),
              let doc = try? JSONDecoder().decode(SavedDocument.self,from:data),
              let ledger = doc.edits, ledger.version == 1, ledger.projectID == edits.projectID,
              ledger.sequence >= edits.sequence, doc.library?.valid == true else {
            importError = ui("无法核对这个文件，请保留原件，使用兼容版本打开。","Could not verify this file. Keep the original and open it with a compatible version.")
            return
        }
        if url == recoveryURL { restoreRecovery(doc,url:fileURL) }
        else { open(url:url) }
    }

    func changedCutLocation(_ id: String) -> Double? {
        guard let r = edits.rounds[id], r.slot == book.current.slot,
              let expected = try? CutRound.unpack(r.after,pool:project) else { return nil }
        return Set(expected.clips).symmetricDifference(Set(project.clips)).map(\.start).min()
    }

    private func receipt(_ request: CutRequest, in ledger: CutLedger, target: String, project p: Project,
                         count: Int, warnings: [String] = [], draftKey: String? = nil,
                         proof: InterviewProof? = nil) -> CutReceipt {
        CutReceipt(id: UUID().uuidString, author: request.author, tool: request.tool, operation: request.operation,
                   fingerprint: request.fingerprint, sourceSlot: cutStamp.slot, slot: target, before: cutStamp.revision,
                   after: ledger.revisions[target] ?? 0, sequence: ledger.sequence,
                   frames: CutTime(p.fps).frame(p.duration,.toNearestOrAwayFromZero),
                   count: count, warnings: warnings, draftKey: draftKey, recorded: Date(), run: proof)
    }

    func applyShortCut(_ draft: CutDraft, request: CutRequest, proof: InterviewProof? = nil,
                       connected: () -> Bool = { true }) async throws -> CutReceipt {
        try await startCut()
        defer { cutInFlight = false }
        guard connected(), draft.evidence.stamp.projectID == edits.projectID else { throw MCPToolError("scope_mismatch") }
        if let replay = try edits.replay(request) { return replay }
        if let key = edits.applications[draft.key], let landed = edits.results[key] { return landed }
        try validateCut(draft)
        guard draft.plan.canApply else { throw MCPToolError("duration_exceeded：超出 \(draft.plan.total-draft.plan.limit) 帧。") }
        let recomputed = try CutCompiler.compile(draft.recipe, in:draft.evidence)
        guard try draft.matches(recomputed) else { throw MCPToolError("stale：草稿已更新。") }
        let original = document
        let base = book.current.slot
        let fresh = UUID().uuidString
        let new = draft.plan.project
        var index = 1
        while book.timelines.contains(where: { $0.title == ui("采访短版 \(index)","Interview Cut \(index)") }) { index += 1 }
        let name = ui("采访短版 \(index)","Interview Cut \(index)")
        var state = edits
        state.advance(fresh)
        let result = receipt(request,in:state,target:fresh,project:new,count:draft.plan.segments.count,
                             warnings:draft.plan.warnings, draftKey:draft.key, proof:proof)
        let stored = try await Task.detached { try CutRound.pack(new) }.value
        state.results[request.key] = result
        state.applications[draft.key] = request.key
        state.rounds[result.id] = CutRound(id: result.id, newTimeline:true, title:name, slot:fresh, parent:base,
            before:nil, after:stored, guardRevision:1, guardPool: state.poolRevision, lastChange:state.sequence)
        var updated = original.library!
        updated.park(original.project)
        updated.timelines.append(.init(slot:fresh, title:name))
        let next = SavedDocument(project:new, library:updated, edits:state)
        try await persistCut(next, from:original, check: {
            guard connected() else { throw MCPToolError(ui("连接已关闭。","Connection closed.")) }
            try self.validateCut(draft)
        }) {
            self.book.timelines.append(.init(slot:fresh, title:name, edit:new))
            self.switchTimeline(fresh)
        }
        return result
    }

    func commitAgentEdit(_ next: Project, stamp: CutStamp, request: CutRequest,
                         downloads: [MediaAsset] = [], placement: StoredAgentPlacement? = nil, connected: () -> Bool = { true }) async throws -> CutReceipt {
        try await startCut()
        defer { cutInFlight = false }
        guard connected(), stamp.projectID == edits.projectID else { throw MCPToolError("scope_mismatch") }
        if let replay = try edits.replay(request) { return replay }
        try validateCutStamp(stamp)
        let original = document, slot = stamp.slot
        var prior = project
        prior.assets.append(contentsOf: downloads)
        let old = prior
        var p = next
        refreshPlacedCaptions(in:&p,prior:old)
        p.sanitize()
        try edits.checkLocks(old,p,slot:slot)
        let sourceChanged = p.sourceCaptions != old.sourceCaptions
        let captionTool = ["recognize_captions","resolve_caption_change","set_captions"].contains(request.tool)
        guard p.assets == old.assets, p.captionStylePresets == old.captionStylePresets, (!sourceChanged || captionTool), p.sourceBreaks == old.sourceBreaks,
              p.folders == old.folders, p.hiddenMedia == old.hiddenMedia else { throw MCPToolError(ui("不能跨时间线覆盖素材池。","The shared media pool cannot be replaced across timelines.")) }
        var state = edits
        if !downloads.isEmpty || sourceChanged { state.poolRevision += 1 }
        if project != p { state.advance(slot) } else { state.sequence += 1 }
        let changed = Set(old.clips).symmetricDifference(Set(p.clips)).map(\.id)
        let result = receipt(request,in:state,target:slot,project:p,count:Set(changed).count,
                             warnings: downloads.isEmpty ? [] : ["library_import_persists"])
        state.results[request.key] = result
        if old != p {
            let after = p
            let diff = try await Task.detached { try (CutRound.pack(old),CutRound.pack(after)) }.value
            state.rounds[result.id] = CutRound(id:result.id,newTimeline:false,title:timelineTitle,slot:slot,
                parent:slot,before:diff.0,after:diff.1,placement:placement,guardRevision:result.after,guardPool:state.poolRevision,lastChange:state.sequence)
        }
        let file = SavedDocument(project:p,library:original.library,edits:state)
        try await persistCut(file, from:original, check:{
            guard connected() else { throw MCPToolError(ui("连接已关闭。","Connection closed.")) }
            try self.validateCutStamp(stamp)
        }) {
            self.mutate { $0 = p }
        }
        return result
    }
}

extension EditorModel {
    private func visibleRound(redo: Bool) -> String? {
        guard !cutInFlight, !cutRecoveryPending, liveSnapshot == nil else { return nil }
        let stamp = cutStamp
        return edits.rounds.values.filter {
            $0.undone == redo && $0.guardPool == stamp.poolRevision && $0.guardRevision == stamp.revision &&
                ($0.newTimeline && redo ? $0.parent : $0.slot) == stamp.slot &&
                (!$0.newTimeline || redo || $0.title == timelineTitle)
        }.max { $0.lastChange < $1.lastChange }?.id
    }
    var undoableCut: String? { visibleRound(redo:false) }
    var redoableCut: String? { visibleRound(redo:true) }

    func queueCutHistory(_ id: String, redo: Bool) {
        let current = cutStamp
        Task { @MainActor [weak self] in
            guard let self, self.cutStamp == current else { return }
            do { _ = try await self.reverseCut(round:id,redo:redo,request:.local(redo ? "redo":"undo_round",id)) }
            catch { self.importError = (error as? MCPToolError)?.message ?? error.localizedDescription }
        }
    }

    func reverseCut(round id: String, redo: Bool, request: CutRequest,
                    connected: () -> Bool = { true }) async throws -> CutReceipt {
        let initial = cutStamp
        try await startCut()
        defer { cutInFlight = false }
        guard connected(), initial.projectID == edits.projectID else { throw MCPToolError("scope_mismatch") }
        if let replay = try edits.replay(request) { return replay }
        guard var action = edits.rounds[id] else { throw MCPToolError(ui("没有这轮剪辑记录。","No record of this edit.")) }
        if action.undone != redo, let result = edits.results.values.first(where: { $0.sequence == action.lastChange }) {
            return result
        }
        try validateCutStamp(initial)
        let slot = action.slot, parent = action.parent, newLine = action.newTimeline
        let current = newLine && redo ? parent : slot
        guard initial.slot == current, initial.revision == action.guardRevision,
              initial.poolRevision == action.guardPool, !newLine || redo || timelineTitle == action.title else {
            let whereChanged = changedCutLocation(id).map { "首处片段差异在 " + InterviewEvidence.clock($0) + "。" } ?? ""
            throw MCPToolError("locked：请在「\(action.title)」核对。预期修订 \(action.guardRevision)，当前 \(initial.revision)。\(whereChanged)已保留后续修改。")
        }
        let original = document
        var state = edits, updated = book
        let replacement: Project
        let target = newLine && !redo ? parent : slot
        if newLine && !redo {
            guard var prior = book.timelines.first(where: { $0.slot == parent })?.edit,
                  try CutRound.unpack(action.after,pool:project) == project else { throw MCPToolError("locked：短版已有改动。") }
            prior.usePool(of:project)
            replacement = prior
            updated.timelines.removeAll { $0.slot == slot }
            guard let index = updated.timelines.firstIndex(where:{ $0.slot == parent }) else { throw MCPToolError(ui("找不到源时间线。","Source timeline not found.")) }
            updated.timelines[index].edit = nil
            updated.timelines[index].closed = false
        } else if newLine {
            guard !updated.timelines.contains(where: { $0.slot == slot || $0.title == action.title }) else {
                throw MCPToolError(ui("短版名称已使用，请先修改同名时间线。","Another timeline has this name. Rename it first."))
            }
            replacement = try CutRound.unpack(action.after,pool:project)
            updated.park(project)
            updated.timelines.append(.init(slot:slot,title:action.title))
        } else {
            guard let before = action.before,
                  try CutRound.unpack(redo ? before : action.after,pool:project) == project else { throw MCPToolError("locked：已修改，无法跨过后续编辑。") }
            replacement = try CutRound.unpack(redo ? action.after : before,pool:project)
            try edits.checkLocks(project,replacement,slot:slot)
        }
        state.advance(slot)
        let result = receipt(request,in:state,target:target,project:replacement,count:replacement.clips.count)
        action.undone = !redo
        action.guardRevision = state.revisions[target] ?? 0
        action.lastChange = state.sequence
        state.rounds[id] = action
        state.results[request.key] = result
        let file = SavedDocument(project:replacement, library:updated, edits:state)
        try await persistCut(file,from:original,check:{
            guard connected() else { throw MCPToolError(ui("连接已关闭。","Connection closed.")) }
        }) {
            if newLine {
                if redo {
                    self.book.timelines.append(.init(slot:slot,title:action.title,edit:replacement))
                    self.switchTimeline(slot)
                } else {
                    self.switchTimeline(parent)
                    self.book.timelines.removeAll { $0.slot == slot }
                    self.histories[slot] = nil
                }
            } else {
                if redo {
                    if self.redoStack.last == replacement { self.redoStack.removeLast(); _ = self.redoKnown.popLast() }
                    self.undoStack.append(self.project)
                } else {
                    if self.undoStack.last == replacement { self.undoStack.removeLast() }
                    self.redoStack.append(self.project)
                    self.redoKnown.append(Set(replacement.assets.map(\.id)))
                }
                self.project = replacement
                self.didChange()
            }
        }
        if !newLine { interview.restorePlacement(id,redo:redo,on:self) }
        return result
    }

    func toggleAgentLock(subtitles: Bool = false) {
        guard !cutRecoveryPending, !cutInFlight else { return }
        let slot = book.current.slot
        if subtitles {
            if edits.subtitleLocks.contains(slot) { edits.subtitleLocks.remove(slot) }
            else { edits.subtitleLocks.insert(slot) }
        } else {
            let selected = Set(selection.filter { project.clip($0) != nil })
            guard !selected.isEmpty else { return }
            if selected.isSubset(of: edits.locks[slot] ?? []) { edits.locks[slot]?.subtract(selected) }
            else { edits.locks[slot,default:[]].formUnion(selected) }
        }
        edits.advance(slot)
        libraryChanged()
    }
}

// MARK: - Preview. The disposable monitor shares decoded media and the standard player,
// not edit history, registered clients, recovery files, or the main playback cursor.
extension EditorModel {
    /// Track metadata alone is insufficient. A stream can exist with an empty or
    /// shifted time range, leaving a seemingly valid transcript cut without audio.
    func validateInterviewAudio(_ p: Project) throws {
        let heard = Set(p.audioTracks.filter(p.isAudible).map(\.id))
        var found = false
        for clip in p.clips where clip.kind == .audio && heard.contains(clip.trackID) {
            guard let asset = clip.assetID, let file = media.runtimes[asset] else {
                throw MCPToolError("主声未载入，请检查素材是否在线。")
            }
            guard let runtime = file.audioRuntime(clip.audioStreamID), runtime.audioTrack != nil else {
                throw MCPToolError(ui("所选音轨已丢失，请在属性中重新选择。","The selected audio stream is unavailable. Choose a stream in Details."))
            }
            let span = runtime.audioRange
            let a = span.start.seconds, b = span.end.seconds
            let source = clip.sourceStart, end = source + clip.sourceLength
            let slack = 1.0 / p.fps
            guard a.isFinite, b.isFinite, b > a, min(b,end) > max(a,source),
                  a <= source + slack, b >= end - slack else {
                throw MCPToolError("这段原话的音轨没有覆盖剪点，请检查音画同步或改选有效范围。")
            }
            found = true
        }
        guard found else { throw MCPToolError("找不到可播放的采访主声。") }
    }

    func stopInterviewPreview(restoring: Bool = false) {
        let resume = resumeAfterAudition
        resumeAfterAudition = false
        auditionTask?.cancel()
        auditionTask = nil
        guard let preview = interviewMonitor else { return }
        preview.pause()
        preview.engine.unload()
        interviewMonitor = nil
        interview.auditionLabel = ""
        interview.stoppedListening()
        if let id = sourceReviewID, browser.target?.id == id { browser.show(self) }
        if restoring && resume && !isBackground { play() }
    }

    func auditionCut(_ p: Project, range: Range<Double>, label: String, id: String?) throws {
        guard !auditionOnly, range.lowerBound >= 0, range.upperBound <= p.duration+0.001, !range.isEmpty else {
            throw MCPToolError("该片段已无法播放。")
        }
        let resume = isPlaying || resumeAfterAudition
        stopInterviewPreview()
        browser.stop()
        contentSession.stop()
        if isPlaying { pause() }
        skim(to:nil)
        sourcePreview.clear()
        let monitor = EditorModel(slot:UUID().uuidString,auditionMedia:media)
        monitor.installingCut = true
        monitor.project = p
        monitor.installingCut = false
        monitor.playhead = range.lowerBound
        AudioKeepAlive.shared.touch()
        monitor.engine.interviewStartMargin = 0.50
        monitor.engine.rebuild(project:p, media:media, at:range.lowerBound)
        guard !monitor.engine.isEmpty else {
            if resume && !isBackground { play() }
            throw MCPToolError("试听未能建立，请检查原始素材是否在线。")
        }
        resumeAfterAudition = resume
        interviewMonitor = monitor
        interview.auditionLabel = label
        let stamp = cutStamp
        monitor.play()
        auditionTask = Task { [weak self, weak monitor] in
            let began = Date()
            var playing = false, continuous = true, last = range.lowerBound
            let clock = CMClockGetHostTimeClock()
            var priorHost = CMClockGetTime(clock)
            while !Task.isCancelled, let self, let monitor, self.interviewMonitor === monitor {
                do { try await Task.sleep(for:.milliseconds(45)) } catch { break }
                guard !Task.isCancelled, self.interviewMonitor === monitor else { return }
                guard self.cutStamp == stamp else { self.stopInterviewPreview(); return }
                let position = monitor.engine.currentTime
                let host = CMClockGetTime(clock)
                if monitor.auditionSkipped || position < last - 0.12 { continuous = false }
                if position > last + 0.55 {
                    // A busy main queue can miss polls while the renderer plays
                    // continuously. Only bridge that gap with independent sound
                    // clock evidence at BOTH ends, never with a timer alone.
                    let sound = monitor.engine.audio
                    if let lo = sound.timelineTime(atHost:priorHost), let hi = sound.timelineTime(atHost:host) {
                        continuous = continuous && abs(max(lo,range.lowerBound) - last) <= 0.12
                            && abs(hi-position) <= 0.12 && position - last <= (host-priorHost).seconds + 0.12
                    } else {
                        continuous = false
                    }
                }
                priorHost = host
                last = position
                if position > range.lowerBound + min(0.12,(range.upperBound-range.lowerBound)*0.45) {
                    if !playing {
                        playing = true
                        if let id { self.interview.beganPreview(id) }
                    }
                    // Count a finished segment as soon as it is heard. Never
                    // credit a seek, a partial excerpt, or a new draft version.
                    if let id, continuous, position < range.upperBound {
                        self.interview.completedPreview(id,range:range.lowerBound..<position)
                    }
                }
                if position >= range.upperBound - 0.025 || (!monitor.isPlaying && monitor.playhead >= range.upperBound-0.05) {
                    if let id, playing && continuous {
                        self.interview.completedPreview(id, range:range)
                        self.externalInterviews.complete(id,range:range)
                    } else if let id, self.interview.draft?.key == id, !self.interview.canApply {
                        self.interview.problem = ui("试听中断了，请重新播放草稿后再应用。","Playback was interrupted. Replay the draft before applying it.")
                    }
                    self.stopInterviewPreview(restoring:true)
                    return
                }
                if !playing && Date().timeIntervalSince(began) > 12 {
                    self.stopInterviewPreview(restoring:true)
                    self.interview.problem = ui("播放器未能开始试听，请检查音视频是否在线。","Playback could not start. Check that the audio and video are available.")
                    return
                }
            }
        }
    }
}

extension EditorModel {
    /// Scratch document for legacy history and library import. No window, observers,
    /// recovery slot or mutation of the active project's timeline.
    func agentStaging() -> EditorModel {
        let other = EditorModel(slot:UUID().uuidString,background:true,auditionMedia:media)
        other.installingCut = true
        other.book = book
        other.eventFilter = eventFilter
        other.project = project
        other.fileURL = fileURL
        return other
    }

    func commitImportedPool(_ stage: EditorModel, stamp: CutStamp, request: CutRequest,
                            connected: () -> Bool) async throws -> CutReceipt {
        try await startCut()
        defer { cutInFlight = false }
        guard connected(), stamp.projectID == edits.projectID else { throw MCPToolError("scope_mismatch") }
        if let hit = try edits.replay(request) { return hit }
        try validateCutStamp(stamp)
        let original = document
        // Imports persist across undo in the native editor. Never remove original files.
        var p = project, updated = book, state = edits
        p.usePool(of:stage.project)
        updated.events = stage.book.events
        let count = p.assets.count - project.assets.count
        if p != project || updated.events != book.events { state.poolRevision += 1; state.advance(stamp.slot) }
        else { state.sequence += 1 }
        let result = receipt(request,in:state,target:stamp.slot,project:p,count:max(0,count),warnings:["library_import_persists"])
        state.results[request.key] = result
        let next = SavedDocument(project:p,library:updated,edits:state)
        try await persistCut(next,from:original,check:{
            guard connected() else { throw MCPToolError(ui("连接已关闭。","Connection closed.")) }
        }) {
            self.book = updated
            self.project = p
        }
        return result
    }

    func commitPriorHistory(redo: Bool, stamp: CutStamp, request: CutRequest,
                            connected: () -> Bool) async throws -> CutReceipt {
        try await startCut()
        defer { cutInFlight = false }
        guard connected(), stamp.projectID == edits.projectID else { throw MCPToolError("scope_mismatch") }
        if let hit = try edits.replay(request) { return hit }
        try validateCutStamp(stamp)
        guard redo ? !redoStack.isEmpty : !undoStack.isEmpty else { throw MCPToolError("没有可撤销或重做的步骤。") }
        let stage = agentStaging(), original = document
        stage.undoStack = undoStack; stage.redoStack = redoStack; stage.redoKnown = redoKnown
        stage.droppedFromDisk = droppedFromDisk; stage.importingFolders = importingFolders
        if redo { stage.redo() } else { stage.undo() }
        let p = stage.project
        try edits.checkLocks(project,p,slot:stamp.slot)
        var state = edits
        state.advance(stamp.slot)
        if p.assets != project.assets || p.folders != project.folders || p.hiddenMedia != project.hiddenMedia ||
            p.sourceCaptions != project.sourceCaptions || p.sourceBreaks != project.sourceBreaks || p.captionStylePresets != project.captionStylePresets { state.poolRevision += 1 }
        let result = receipt(request,in:state,target:stamp.slot,project:p,count:p.clips.count)
        state.results[request.key] = result
        let next = SavedDocument(project:p,library:book,edits:state)
        try await persistCut(next,from:original,check:{
            guard connected() else { throw MCPToolError(ui("连接已关闭。","Connection closed.")) }
        }) {
            self.undoStack = stage.undoStack; self.redoStack = stage.redoStack; self.redoKnown = stage.redoKnown
            self.project = p
            self.didChange()
        }
        return result
    }
}
