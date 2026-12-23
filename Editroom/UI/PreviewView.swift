import SwiftUI
import AppKit
import AVFoundation

/// Displays decoded frames straight from the player's video output. The last frame stays up while
/// a new composition is swapped in, so edits never flash black.
final class PreviewSurface: NSView {
    private let model: EditorModel
    private var link: CADisplayLink?
    private var current: CVPixelBuffer?
    /// During live playback let AVPlayerLayer consume the player's video clock
    /// directly. AVPlayerItemVideoOutput is still used for paused frames and
    /// scrubbing, but on some long-GOP camera originals its host-time polling
    /// can keep presenting the first buffer while the player continues to run.
    private var playbackLayer: AVPlayerLayer?

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resize
        layer?.minificationFilter = .trilinear
        let playback = AVPlayerLayer(player: model.engine.player)
        playback.videoGravity = .resizeAspect
        playback.isHidden = true
        layer?.addSublayer(playback)
        playbackLayer = playback
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        // A viewer that has just appeared (full screen, say) starts on the frame already showing.
        if current == nil, let last = model.engine.lastFrame {
            current = last
            show(last)
        }
        let l = displayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// Whether a frame has the viewer's shape. A frame made for the sequence's old shape (it went from vertical to
    /// wide, say) would be stretched to fill: it isn't shown, so the viewer is black for that moment instead.
    private func fits(_ buffer: CVPixelBuffer) -> Bool {
        let w = CGFloat(CVPixelBufferGetWidth(buffer)), h = CGFloat(CVPixelBufferGetHeight(buffer))
        guard w > 0, h > 0, bounds.width > 0, bounds.height > 0 else { return true }
        return abs((w / h) / (bounds.width / bounds.height) - 1) < 0.02
    }

    private func show(_ buffer: CVPixelBuffer?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let surface = buffer.flatMap { fits($0) ? CVPixelBufferGetIOSurface($0)?.takeUnretainedValue() : nil }
        if let buffer, let surface { prepareHDR(buffer, surface) }
        layer?.contents = surface
        CATransaction.commit()
    }

    private static let hlgSpace = CGColorSpace(name: CGColorSpace.itur_2100_HLG)!.copyPropertyList()

    /// An HDR project's frame (HLG): shown with the screen's extra brightness above white (EDR), as Photos and
    /// QuickTime show HDR, on any Mac that has some. SDR frames are shown as they always were.
    private func prepareHDR(_ buffer: CVPixelBuffer, _ surface: IOSurface) {
        let hlg = (CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String)
            == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
        if layer?.wantsExtendedDynamicRangeContent != hlg { layer?.wantsExtendedDynamicRangeContent = hlg }
        guard hlg, let space = Self.hlgSpace else { return }
        // What the frame's values mean, on the surface the layer shows.
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space)
    }

    // Resized to a new shape: the frame showing is hidden if it no longer fits (the new one follows).
    override func layout() {
        super.layout()
        playbackLayer?.frame = bounds
        if let current, !fits(current) { show(nil) }
    }

    private func updatePlaybackLayer(isPlaying: Bool, empty: Bool) {
        guard let playbackLayer else { return }
        let player = model.engine.player
        if playbackLayer.player !== player { playbackLayer.player = player }
        let live = isPlaying && !empty
        playbackLayer.isHidden = !live
        if live {
            // The AVPlayerLayer is the source of truth while playing. Clear the
            // paused pixel-buffer contents so the two render paths never stack.
            layer?.contents = nil
        }
    }

    @objc private func step(_ sender: CADisplayLink) {
        let empty = model.engine.isEmpty
        let isPlaying = model.engine.isPlaying
        updatePlaybackLayer(isPlaying: isPlaying, empty: empty)
        if isPlaying && !empty {
            model.tick()
            return
        }
        let buffer = empty ? nil : model.engine.pullFrame()
        if let buffer {
            current = buffer
            show(buffer)
        } else if empty, current != nil {
            current = nil
            show(nil)
        }
        if model.sourcePreview.waitingForTimelineFrame, buffer != nil || empty || !model.isPlaying {
            model.sourcePreview.clear()
        }
        model.tick()
    }
}

struct PreviewSurfaceView: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> PreviewSurface { PreviewSurface(model: model) }
    func updateNSView(_ nsView: PreviewSurface, context: Context) {}
}

struct PreviewView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var source: SourcePreviewState
    @State private var moveStart: (x: Double, y: Double)?
    @State private var moveEditStart: (x: Bool, y: Bool) = (false, false)
    /// Viewer magnification; nil fits the frame to the space available.
    @State private var zoom: Double?

    init(model: EditorModel) {
        self.model = model
        self.source = model.sourcePreview
    }

    /// The one visual clip in the selection, which dragging in the viewer moves.
    private var target: Clip? {
        let visual = model.selection.compactMap { model.project.clip($0) }.filter { $0.kind != .audio }
        return visual.count == 1 ? visual[0] : nil
    }

    private func setTransform(_ id: UUID, _ body: @escaping (inout ClipTransform) -> Void) {
        model.live(autoCommit: false) { p in
            guard let i = p.index(of: id) else { return }
            var t = p.clips[i].transform ?? ClipTransform()
            body(&t)
            p.clips[i].transform = t.isIdentity ? nil : t
        }
    }

    var body: some View {
        GeometryReader { bounds in
            preview(size:bounds.size)
        }
        .background(model.viewerOnly ? Color.black : Theme.bg)
    }

    private func preview(size:CGSize) -> some View {
        let short = size.height < 355
        let stripHeight:CGFloat = short ? 79 : 96
        let available = max(1,size.width - 32)
        let pictureHeight = max(1,size.height - 16 - stripHeight - 14)
        let width = min(available,max(480,pictureHeight * model.project.aspect))
        return VStack(spacing: 0) {
            GeometryReader { geo in
                let aspect = model.project.aspect
                let fit = min(geo.size.width, geo.size.height * aspect)
                // 100% is one frame pixel per screen pixel.
                let scale = NSScreen.main?.backingScaleFactor ?? 2
                let w = zoom.map { CGFloat(Double(model.project.width) * $0) / scale } ?? fit
                let h = w / aspect
                let viewer = picture(w: w, h: h)
                if w <= geo.size.width + 0.5 && h <= geo.size.height + 0.5 {
                    viewer.background(MagicAnchor(key: "viewer")).position(x: geo.size.width / 2, y: geo.size.height / 2)
                } else {
                    // Zoomed past the space: Magic's glow follows what's in view, not the whole picture.
                    ScrollView([.horizontal, .vertical]) {
                        viewer.frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    }
                    .scrollIndicators(.visible)
                    .background(MagicAnchor(key: "viewer"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            if model.sourceReviewID != nil {
                SourceShelf(model:model,browser:model.browser,width:width,short:short,zoom:$zoom)
                    .frame(maxWidth:.infinity,alignment:.center)
                    .frame(height:stripHeight).padding(.horizontal,16).padding(.top,6).padding(.bottom,8)
            } else {
                TransportBar(browser:model.browser, model: model, clock: model.clock, meters: model.meters, zoom: $zoom)
            }
        }
    }

    @ViewBuilder private func picture(w: CGFloat, h: CGFloat) -> some View {
                let clip = target
                ZStack(alignment: .topLeading) {
                    PreviewSurfaceView(model: model)
                        .frame(width: w, height: h)
                        // Square, as the export is, with its faint edge drawn just outside the picture, not over it.
                        .overlay(Rectangle().inset(by: -0.5).stroke(Theme.ink.opacity(0.05), lineWidth: 1))
                    if !model.isPlaying, source.current == nil, !model.project.captionTracks.isEmpty {
                        CaptionSelection(model:model,clock:model.clock,frame:CGSize(width:w,height:h))
                    }
                    // A hovered media frame replaces the import prompt even on an empty timeline.
                    if model.project.clips.isEmpty, source.current == nil {
                        EmptyViewerPrompt(hasMedia: !model.project.assets.isEmpty) { model.showImportPanel() }
                            .frame(width: w, height: h)
                    }
                    // A library item being hover-scrubbed shows here, labelled so it isn't mistaken for the edit.
                    if let s = source.current {
                        SourceFrame(current: s).frame(width: w, height: h)
                    }
                    // The picked clip's mask, to size, move and turn, while it's stopped.
                    if let c = clip, c.isTransformable, let m = c.mask, m.on, !model.isPlaying, source.current == nil {
                        MaskHandles(model: model, clip: c, mask: m, w: w, h: h)
                    }
                }
                .frame(width: w, height: h, alignment: .topLeading)
                .coordinateSpace(name: "viewer")
                .onTapGesture {
                    if model.sourceReviewID != nil { model.focusSourceControls() }
                    else { model.focusArea(.timeline) }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("viewer"))
                        .onChanged { v in
                            guard model.captionMove == nil, source.current == nil, model.sourceReviewID == nil, let c = target else { return }
                            if c.kind == .text {
                                if moveStart == nil { moveStart = (c.text.x, c.text.y) }
                                guard let s = moveStart else { return }
                                let nx = min(1, max(0, s.x + Double(v.translation.width / w)))
                                let ny = min(1, max(0, s.y + Double(v.translation.height / h)))
                                model.live(autoCommit: false) { p in
                                    if let i = p.index(of: c.id) {
                                        p.clips[i].text.x = nx
                                        p.clips[i].text.y = ny
                                    }
                                }
                            } else if c.isTransformable {
                                let tf = c.transform ?? ClipTransform()
                                if moveStart == nil {
                                    let u = model.playhead - c.start
                                    let atStartX = tf.xMove.map { u >= -1e-3 && u <= c.duration + 1e-3 && $0.amount(at: u) <= 0.001 } ?? false
                                    let atStartY = tf.yMove.map { u >= -1e-3 && u <= c.duration + 1e-3 && $0.amount(at: u) <= 0.001 } ?? false
                                    moveEditStart = (atStartX, atStartY)
                                    // If parked on the start plateau of an X/Y move, dragging sets its Start framing;
                                    // otherwise jump to the zoomed/target framing and edit the target X/Y.
                                    if !atStartX && !atStartY {
                                        if tf.zoom != nil { model.showZoomed(c.id) }
                                        else if tf.xMove != nil { model.showAxisTarget(c.id, axis: .x) }
                                        else if tf.yMove != nil { model.showAxisTarget(c.id, axis: .y) }
                                    }
                                    let sx = atStartX ? (tf.xMove?.from ?? tf.zoomedOffset.x) : tf.zoomedOffset.x
                                    let sy = atStartY ? (tf.yMove?.from ?? tf.zoomedOffset.y) : tf.zoomedOffset.y
                                    moveStart = (sx, sy)
                                }
                                guard let s = moveStart else { return }
                                var nx = s.x + Double(v.translation.width / w)
                                var ny = s.y + Double(v.translation.height / h)
                                // Snap back to centre within a few points.
                                if abs(nx) * Double(w) < 5 { nx = 0 }
                                if abs(ny) * Double(h) < 5 { ny = 0 }
                                // Zoomed in, the picture can't be pulled past the frame's edge.
                                if tf.fills {
                                    let m = (tf.scale - 1) / 2
                                    nx = min(max(nx, -m), m); ny = min(max(ny, -m), m)
                                }
                                let width = Double(model.project.width), height = Double(model.project.height)
                                let rx = (nx * width).rounded() / width
                                let ry = (ny * height).rounded() / height
                                let editStart = moveEditStart
                                setTransform(c.id) {
                                    if editStart.x, $0.xMove != nil { $0.xMove?.from = rx } else { $0.x = rx }
                                    if editStart.y, $0.yMove != nil { $0.yMove?.from = ry } else { $0.y = ry }
                                }
                            }
                        }
                        .onEnded { _ in
                            moveStart = nil
                            moveEditStart = (false, false)
                            model.commitLive()
                        }
                )
    }
}

/// A clip's mask in the viewer: its outline, a dot on each edge to size it (from its middle, snapping to a square),
/// and a dot in the middle to move it over the picture. They follow the clip as Transform places it.
private struct MaskHandles: View {
    let model: EditorModel
    let clip: Clip
    let mask: ClipMask
    let w: CGFloat
    let h: CGFloat
    @State private var start: ClipMask?

    /// Where the clip's picture is placed now: its scale, and its offset as a fraction of the frame.
    private var placed: (scale: CGFloat, dx: CGFloat, dy: CGFloat) {
        guard let t = clip.transform?.at(model.playhead - clip.start) else { return (1, 0, 0) }
        return (CGFloat(t.scale), CGFloat(t.x) * w, CGFloat(t.y) * h)
    }

    /// A point on the clip's picture (fractions of the frame) where it shows in the viewer.
    private func view(_ px: Double, _ py: Double) -> CGPoint {
        let p = placed
        return CGPoint(x: w / 2 + (CGFloat(px) * w - w / 2) * p.scale + p.dx,
                       y: h / 2 + (CGFloat(py) * h - h / 2) * p.scale + p.dy)
    }

    /// A point in the mask's own frame (unturned, from its centre, in viewer points at the picture's size) where it shows.
    private func local(_ lx: CGFloat, _ ly: CGFloat) -> CGPoint {
        let a = mask.rotation * .pi / 180
        let rx = lx * cos(a) - ly * sin(a), ry = lx * sin(a) + ly * cos(a)
        let c = view(mask.x, mask.y), s = placed.scale
        return CGPoint(x: c.x + rx * s, y: c.y + ry * s)
    }

    var body: some View {
        let hw = CGFloat(mask.width) * w / 2, hh = CGFloat(mask.height) * h / 2
        let square = abs(hw - hh) < 0.25
        let corners = [local(-hw, -hh), local(hw, -hh), local(hw, hh), local(-hw, hh)]
        ZStack(alignment: .topLeading) {
            // A perfect square: solid, in the timeline's snapping yellow.
            Path { p in p.addLines(corners); p.closeSubpath() }
                .stroke(square ? snap : Color.white.opacity(0.9), style: StrokeStyle(lineWidth: square ? 1.5 : 1, dash: square ? [] : [4, 3]))
                .allowsHitTesting(false)
            // Sizing: each edge from the middle, the opposite edge moving with it.
            dot(local(hw, 0)) { d in resize(d, dx: 1, dy: 0) }
            dot(local(-hw, 0)) { d in resize(d, dx: -1, dy: 0) }
            dot(local(0, hh)) { d in resize(d, dx: 0, dy: 1) }
            dot(local(0, -hh)) { d in resize(d, dx: 0, dy: -1) }
            // Moving it over the picture.
            dot(local(0, 0), ring: true) { d in
                guard let s = start else { return }
                let k = placed.scale
                set { $0.x = s.x + Double(d.width / k / w); $0.y = s.y + Double(d.height / k / h) }
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }

    /// An edge dragged: the mask grows or shrinks across that way (both edges, from its middle).
    private func resize(_ d: CGSize, dx: CGFloat, dy: CGFloat) {
        guard let s = start else { return }
        let a = s.rotation * .pi / 180, k = placed.scale
        // The drag in the mask's own (unturned) frame.
        let lx = (d.width * cos(a) + d.height * sin(a)) / k
        let ly = (-d.width * sin(a) + d.height * cos(a)) / k
        // Within 6 points on screen of a square, it's a square (so 100% corners makes a circle).
        set {
            if dx != 0 {
                var nw = min(2, max(0.02, s.width + Double(2 * lx * dx / w)))
                let square = s.height * Double(h / w)
                if abs(nw - square) * Double(w * k) < 6 { nw = square }
                $0.width = nw
            }
            if dy != 0 {
                var nh = min(2, max(0.02, s.height + Double(2 * ly * dy / h)))
                let square = s.width * Double(w / h)
                if abs(nh - square) * Double(h * k) < 6 { nh = square }
                $0.height = nh
            }
        }
    }

    private func set(_ body: @escaping (inout ClipMask) -> Void) {
        model.live(autoCommit: false) { p in
            guard let i = p.index(of: clip.id), var m = p.clips[i].mask else { return }
            body(&m)
            p.clips[i].mask = m
        }
    }

    private let snap = Color(nsColor: Theme.NS.snap)

    private func dot(_ at: CGPoint, ring: Bool = false, drag: @escaping (CGSize) -> Void) -> some View {
        let square = abs(CGFloat(mask.width) * w - CGFloat(mask.height) * h) < 0.5
        return ZStack {
            if ring {
                Circle().stroke(Color.white, lineWidth: 2).frame(width: 11, height: 11)
                    .shadow(color: .black.opacity(0.5), radius: 2)
            } else {
                RoundedRectangle(cornerRadius: 2).fill(square ? snap : Color.white).frame(width: 9, height: 9)
                    .shadow(color: .black.opacity(0.5), radius: 2)
            }
        }
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
        .position(at)
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("viewer"))
                .onChanged { v in
                    if start == nil { start = mask }
                    drag(v.translation)
                }
                .onEnded { _ in
                    start = nil
                    model.commitLive()
                })
    }
}

struct TransportBar: View {
    @ObservedObject var browser: SourceBrowser
    @ObservedObject var model: EditorModel
    let clock: Clock
    /// Redraws the times when Show time as changes.
    @ObservedObject private var themes = ThemeStore.shared
    let meters: MeterState
    @Binding var zoom: Double?

    private static let zooms: [(String, Double?)] = [(ui("适应","Fit"), nil), ("25%", 0.25), ("50%", 0.5), ("100%", 1), ("200%", 2)]

    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < 790
            let compact = geo.size.width < 620
            HStack(spacing:8) {
                times(stacked:narrow)
                Spacer(minLength:0)
                if compact {
                    transport(compact:true)
                    Spacer(minLength:0)
                    Menu {
                        Button(ui("上一个剪辑点","Previous edit")) { if !model.performSource(.goToStart) { model.jumpToEdit(forward:false) } }
                        Button(ui("下一个剪辑点","Next edit")) { if !model.performSource(.goToEnd) { model.jumpToEdit(forward:true) } }
                        Toggle(ui("循环播放","Loop"),isOn:$model.loop)
                        Menu(ui("预览缩放","Viewer zoom")) {
                            ForEach(Self.zooms,id:\.0) { item in Button(item.0) { zoom = item.1 } }
                        }
                        Button(model.viewerOnly ? ui("退出全屏","Exit full screen") : ui("全屏预览","Full screen")) { model.toggleViewerFullScreen() }
                    } label: { Image(systemName:"ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(ui("播放和缩放选项","Playback and zoom options"))
                } else {
                    options
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .overlay { if !compact { transport(compact:false) } }
            .padding(.horizontal,compact ? 10 : 16)
        }
        .frame(height:76)
    }

    private func times(stacked: Bool) -> some View {
        let fps = model.project.fps
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:1))
                             : AnyLayout(HStackLayout(alignment:.firstTextBaseline,spacing:10))
        return layout {
            if model.editorArea == .media, let a = browser.target {
                Text(Timecode.string(browser.range.time, fps:a.fps > 0 ? a.fps : fps))
                    .font(Theme.mono(16,.medium)).foregroundStyle(Theme.text)
                WorkspaceLabel(text:ui("源素材","Source"))
            } else {
            LiveTimecodeField(clock:clock,fps:fps) { model.seek(to:$0) }
            Text((stacked ? "" : "/ ") + Timecode.string(model.project.duration,fps:fps))
                .font(Theme.mono(11.5,.regular)).foregroundStyle(Theme.textFaint)
                .accessibilityLabel(ui("总时长 ","Duration ") + Timecode.string(model.project.duration,fps:fps))
            }
        }
    }

    private var options: some View {
        HStack(spacing:10) {
            IconButton(symbol: "repeat", active: model.loop, size: 28, help: ui("循环播放 (L)","Loop (L)")) { model.loop.toggle() }
            // Output level, left and right.
            HStack(spacing: 2) {
                LevelMeter(meters: meters, side: .left).frame(width: 4)
                LevelMeter(meters: meters, side: .right).frame(width: 4)
            }
            .frame(height: 24)
            .padding(.horizontal, 4)
            .help(ui("左右声道电平","Stereo levels"))
            Menu {
                ForEach(Self.zooms, id: \.0) { item in
                    Button(item.0) { zoom = item.1 }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(Self.zooms.first { $0.1 == zoom }?.0 ?? ui("适应","Fit"))
                        .font(.system(size: 11.5, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold))
                }
                .foregroundStyle(Theme.textDim)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.field))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(ui("预览缩放","Viewer zoom"))
            IconButton(symbol: model.viewerOnly ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       size: 28, help: model.viewerOnly ? ui("退出全屏（F 或 Esc）","Exit Full Screen (F or Esc)") : ui("全屏预览 (F)","Full screen (F)")) {
                model.toggleViewerFullScreen()
            }
        }
    }

    private func transport(compact: Bool) -> some View {
        HStack(alignment: .center, spacing: 4) {
            if !compact { IconButton(symbol: "backward.end.fill", size: 32, help: ui("上一个剪辑点 (↑ 或 ⇧←)","Previous edit (↑ or ⇧←)")) { model.jumpToEdit(forward:false) } }
            IconButton(symbol: "backward.frame.fill", size: 32, help: ui("后退一帧 (←)","Previous frame (←)")) { KeyCommands.perform(.stepBack,model) }
            PlayButton(playing: model.editorArea == .media ? browser.playing : model.isPlaying) { model.togglePlay() }
                .padding(.horizontal,compact ? 0 : 10)
            IconButton(symbol: "forward.frame.fill", size: 32, help: ui("前进一帧 (→)","Next frame (→)")) { KeyCommands.perform(.stepForward,model) }
            if !compact { IconButton(symbol: "forward.end.fill", size: 32, help: ui("下一个剪辑点 (↓ 或 ⇧→)","Next edit (↓ or ⇧→)")) { model.jumpToEdit(forward:true) } }
        }
    }
}

/// A library item's frame filling the viewer, with its name and source time in the corner.
private struct SourceFrame: View {
    let current: SourcePreviewState.Current
    @ObservedObject private var themes = ThemeStore.shared

    var body: some View {
        let a = current.asset
        let fps = a.fps > 1 ? a.fps : 30
        ZStack(alignment: .topLeading) {
            // Cached trims use the player underneath and only need a time label here.
            if let img = current.image {
                Color.black
                Image(decorative: img, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if a.kind == .audio {
                Color.black
                Image(systemName:"waveform").font(.system(size:40,weight:.light))
                    .foregroundStyle(.white.opacity(0.5)).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            HStack(spacing: 6) {
                // Trimming a clip's edge: just the time (the clip is the one being dragged).
                if current.note == nil || current.note == ui("源素材","Source") { Text(a.name).font(.system(size: 11.5, weight: .semibold)) }
                Text(Timecode.string(current.time, fps: fps)).font(Theme.mono(11.5, .regular))
                    .foregroundStyle(Color(hex: current.note == nil ? 0x9A9A96 : 0xF2F2F0))
            }
            // On the picture, so light type in every theme.
            .foregroundStyle(Color(hex: 0xF2F2F0))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.65)))
            .padding(10)
        }
        // The whole viewer, label in its top-left corner, also when the picture is drawn underneath by the
        // player (scrub frames) rather than here.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }
}

/// What the viewer shows on an empty timeline: a dashed drop area with a film frame and an arrow.
private struct EmptyViewerPrompt: View {
    let hasMedia: Bool
    let onImport: () -> Void
    @State private var hovering = false

    /// The viewer is black in every theme, so on Light this uses Dark's colours, not Light's dark ones.
    private var p: Palette { Theme.current.isLight ? AppTheme.dark.palette : Theme.p }

    var body: some View {
        let text = Color(hex: p.text), faint = Color(hex: p.textFaint)
        GeometryReader { g in
            VStack(spacing: 16) {
                Canvas { ctx, size in
                    let s = size.width / 74
                    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x * s, y: y * s, width: w * s, height: h * s) }
                    var frame = Path(roundedRect: r(1, 9, 58, 40), cornerRadius: 5 * s)
                    for y: CGFloat in [17, 41] { frame.move(to: CGPoint(x: 1 * s, y: y * s)); frame.addLine(to: CGPoint(x: 59 * s, y: y * s)) }
                    for x: CGFloat in [9, 19, 29, 39, 49] {
                        frame.move(to: CGPoint(x: x * s, y: 9 * s)); frame.addLine(to: CGPoint(x: x * s, y: 17 * s))
                        frame.move(to: CGPoint(x: x * s, y: 41 * s)); frame.addLine(to: CGPoint(x: x * s, y: 49 * s))
                    }
                    let style = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
                    ctx.stroke(frame, with: .color(faint), style: style)
                    var arrow = Path()
                    arrow.move(to: CGPoint(x: 66 * s, y: 4 * s)); arrow.addLine(to: CGPoint(x: 66 * s, y: 24 * s))
                    arrow.move(to: CGPoint(x: 59 * s, y: 17 * s)); arrow.addLine(to: CGPoint(x: 66 * s, y: 24 * s)); arrow.addLine(to: CGPoint(x: 73 * s, y: 17 * s))
                    ctx.stroke(arrow, with: .color(text), style: style)
                }
                .frame(width: 96, height: 70)
                // Centred when they wrap (a vertical frame is narrow), and kept off the dashed edge.
                Text(hasMedia ? ui("将素材拖到时间线","Drag media from the library to the timeline") : ui("在这里放入视频、音频或图片","Drop video, audio or images anywhere"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(text)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(hasMedia ? ui("或双击素材，将它加到播放头处","or double-click it to add it at the playhead")
                              : ui("或按 ⌘I 导入  ·  MP4、MOV、MKV、WebM、WAV、MP3、JPG、PNG","or press ⌘I to import  ·  MP4, MOV, MKV, WebM, WAV, MP3, JPG, PNG"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(faint)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22)
            .frame(width: g.size.width * 0.62, height: g.size.height * 0.58)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(hovering ? Color(hex: p.ink).opacity(0.3) : Color(hex: p.outline))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(WorkspaceMotion.control(hovering), value: hovering)
            .onTapGesture { if !hasMedia { onImport() } }
            .frame(width: g.size.width, height: g.size.height)
        }
    }
}

/// Isolates per-frame `Clock` observation so playback only re-evaluates the timecode text, not `PreviewView` or `TransportBar`.
private struct LiveTimecodeField: View {
    @ObservedObject var clock: Clock
    let fps: Double
    let onJump: (Double) -> Void

    var body: some View {
        TimecodeField(time: Double(clock.frame) / fps, fps: fps, onJump: onJump)
    }
}

/// The current time. Click it to type a time to jump to: Return or clicking away goes there, Esc cancels.
private struct TimecodeField: View {
    let time: Double
    let fps: Double
    let onJump: (Double) -> Void
    @ObservedObject private var themes = ThemeStore.shared
    @State private var editing = false
    @State private var text = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused, editing { commit() }
                    }
            } else {
                Text(Timecode.string(time, fps: fps))
            }
        }
        .font(Theme.mono(20, .medium))
        .kerning(0.4)
        .foregroundStyle(Theme.text)
        .fixedSize()
        .padding(.horizontal, 7)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(editing || hovering ? Theme.field : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.text.opacity(editing ? 0.85 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(WorkspaceMotion.control(hovering), value: hovering)
        .onTapGesture {
            guard !editing else { return }
            text = Timecode.string(time, fps: fps)
            editing = true
            focused = true
        }
        .padding(.leading, -7)
        .help(ui("点击输入时间码","Click to enter timecode"))
    }

    private func commit() {
        if let t = Timecode.parse(text, fps: fps) { onJump(t) }
        editing = false
    }
}

private struct PlayButton: View {
    let playing: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "pause.fill" : "play.fill")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.onText)
                .offset(x: playing ? 0 : 1.5)
                .frame(width: 46, height: 46)
                .background(Circle().fill(hovering ? Theme.ink : Theme.text))
                // A dark ring sets it off from the bar.
                .padding(5)
                .background(Circle().fill(Theme.transport).overlay(Circle().strokeBorder(Theme.ink.opacity(0.05))))
                .scaleEffect(hovering ? 1.05 : 1)
                .animation(WorkspaceMotion.control(hovering), value: hovering)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(WorkspaceMotion.control(hovering), value: hovering)
        .help(ui("播放或暂停（空格）","Play or pause (Space)"))
    }
}
