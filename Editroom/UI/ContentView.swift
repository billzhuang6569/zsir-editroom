import SwiftUI
import AppKit
import WebKit

struct ContentView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var layout = PanelLayout.shared
    @State private var dropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("workspaceInspectorWidth") private var inspectorWidth = 0.0
    @AppStorage("magicEnabled") private var agentsEnabled = true
    /// While Magic works the editor is locked: nothing under the mouse reacts (hover, scrubbing).
    @ObservedObject private var magic = MagicState.shared
    private var locked: Bool { magic.stage != nil }
    @Environment(\.openSettings) private var openSettings
    /// A new theme rebuilds the editor's views, so every colour is read again.
    @ObservedObject private var themes = ThemeStore.shared

    var body: some View {
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            if model.viewerOnly {
                InterviewViewer(model: model)
            } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Group {
                        LibraryView(model: model, media: model.media)
                            .frame(width: layout.libraryWidth)
                            // `--library-width N` (testing): the Media panel that wide.
                            .onAppear {
                                let args = CommandLine.arguments
                                if let k = args.firstIndex(of: "--library-width"), args.count > k + 1, let w = Double(args[k + 1]) {
                                    layout.libraryWidth = min(440, max(190, w))
                                }
                            }
                            .background(MagicAnchor(key: "library"))
                        Splitter(vertical: true) { x in
                            layout.libraryWidth = min(440, max(190, x - frame.minX))
                        }
                        InterviewViewer(model: model)
                    }
                    .allowsHitTesting(!locked)
                    if !layout.inspectorCollapsed {
                        let assistant = agentsEnabled && model.agentPanelOpen
                        let oldKey = assistant ? "agentPanelWidth" : model.inspectorSection == .captions ? "captionPanelWidth" : model.inspectorSection == .content ? "contentPanelWidth" : "detailsPanelWidth"
                        let width = inspectorWidth > 0 ? inspectorWidth : (UserDefaults.standard.object(forKey: oldKey) as? Double ?? 384)
                        let limit = max(320, min(620, geo.size.width - layout.libraryWidth - 400))
                        Splitter(vertical: true) { x in
                            let width = min(limit, max(320, frame.maxX - x))
                            if model.contentExpanded { model.contentExpanded = false }
                            inspectorWidth = width
                        }
                        .allowsHitTesting(!locked)
                        ZStack {
                            // Keep the inspector mounted so searches, scroll position and style tab survive.
                            InspectorView(model: model).opacity(assistant ? 0 : 1)
                                .animation(assistant ? nil : WorkspaceMotion.panel, value:assistant)
                                .allowsHitTesting(!assistant && !locked).accessibilityHidden(assistant)
                                .disabled(assistant)
                            if assistant {
                                AgentPanel(model: model, chat: model.agentChat)
                                    .background(MagicAnchor(key: "agentPanel"))
                                    .modifier(WorkspaceReveal())
                            }
                        }
                            .frame(width: model.contentExpanded ? limit : min(limit, max(320,width)))
                            .onAppear { if inspectorWidth <= 0 { inspectorWidth = min(620,max(320,width)) } }
                            .background(MagicAnchor(key: "inspector"))
                            .transition(.opacity)
                    }
                }
                Splitter(vertical: false) { y in
                    layout.timelineHeight = min(max(200, geo.size.height - 240), max(170, frame.maxY - y))
                }
                .allowsHitTesting(!locked)
                TimelinePanel(model: model)
                    .frame(height: min(layout.timelineHeight, max(170, geo.size.height - 240)))
                    .allowsHitTesting(!locked)
            }
            // A Media item being scrubbed when Magic starts lets the viewer go back.
            .onChange(of: locked) { _, now in if now { model.sourcePreview.clear() } }
            // A hairline under the title bar.
            .overlay(alignment: .top) { Hairline(solid: true) }
            }
        }
        .transaction { if reduceMotion { $0.disablesAnimations = true; $0.animation = nil } }
        .id(themes.look)
        .background(Theme.bg)
        .disabled(model.cutRecoveryPending)
        .overlay {
            if model.cutRecoveryPending {
                VStack(spacing:12) {
                    Text(ui("工程需要核对","Check project before continuing")).font(.headline)
                    Text(ui("写入结果或文件版本需要核对。已暂停编辑，原文件已保留。","The save or file version needs verification. Editing is paused and the original is intact."))
                    HStack {
                        if let url = model.pendingCutURL {
                            Button(ui("在访达中查看","Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            Button(ui("重新读取工程","Reload Project")) { model.recoverCut() }
                        }
                    }
                }.padding(24).background(Theme.panel,in:RoundedRectangle(cornerRadius:12))
            }
        }
        // Files dropped anywhere the timeline or library doesn't handle them are imported.
        // It lights up the Media panel, where they go, rather than the whole window.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard !model.cutRecoveryPending else { return false }
            loadURLs(providers) { model.handleOpen($0) }
            return true
        }
        .onChange(of: agentsEnabled) { _, enabled in
            if !enabled { model.agentPanelOpen = false }
        }
        .onChange(of: model.inspectorSection) { _, section in
            if section == .captions { layout.inspectorCollapsed = false }
        }
        .onChange(of: dropTargeted) { _, on in model.importDropHover = on }
        // Files from other apps are caught here first, so they vanish into Media as they're dropped
        // (the drop above stays as a fallback).
        .overlay { WindowDropCatcher(model: model) }
        .overlay { ContentDragPreview(feedback: model.contentSession.dragFeedback) }
        .preferredColorScheme(Theme.scheme)
        .sheet(isPresented:$model.showCaptionExport) { CaptionExportSheet(model:model) }
        .popover(isPresented: $model.showExport, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            ExportSheet(model: model)
                .frame(width: 860, height: 650)
                .presentationBackground(SheetStyle.background)
        }
        // "Manage AI Agents" (and `--show-agents`): Settings, on its Magic tab.
        .onChange(of: model.showAgents) { _, show in
            guard show else { return }
            // (`--settings-tab shortcuts|magic|updates`, testing: that tab instead.)
            let args = CommandLine.arguments
            let tab = args.firstIndex(of: "--settings-tab").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "magic"
            UserDefaults.standard.set(tab, forKey: "settingsTab")
            openSettings()
            model.showAgents = false
        }
        .alert(ui("导入","Import"), isPresented: Binding(get: { model.importError != nil }, set: { if !$0 { model.importError = nil } })) {
            Button(ui("好","OK"), role: .cancel) {}
        } message: {
            Text(model.importError ?? "")
        }
        .onAppear {
            KeyCommands.install()
            AppDelegate.shared?.model = model
        }
    }
}

/// The window: the tab in front's editor under a title bar of tabs. A new tab in front builds the
/// editor again for its project; the title bar stays.
struct WindowRoot: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var themes = ThemeStore.shared

    var body: some View {
        let model = workspace.active
        Group {
            if workspace.showingHome {
                HomeView(workspace: workspace)
            } else {
                ContentView(model: model)
                    .id(ObjectIdentifier(model))
                    // Keep the viewer and sidebars from painting into the transparent title bar.
                    .clipped()
                    .background(Theme.panel, ignoresSafeAreaEdges: .top)
            }
        }
        .background(Theme.panel, ignoresSafeAreaEdges: .top)
        .background(EditorToolbar(workspace: workspace))
    }
}

/// AppKit sizes the item directly during live resize. Feeding a measured window width back
/// through SwiftUI can leave the item wider than the toolbar and send it into overflow.
private struct EditorToolbar: NSViewRepresentable {
    let workspace: Workspace

    func makeNSView(context: Context) -> Installer { Installer(workspace: workspace) }
    func updateNSView(_ view: Installer, context: Context) {}

    final class Installer: NSView, NSToolbarDelegate {
        private let workspace: Workspace
        private let identifierForRow = NSToolbarItem.Identifier("editorRow")

        init(workspace: Workspace) {
            self.workspace = workspace
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, window.toolbar?.delegate !== self else { return }
            let toolbar = NSToolbar(identifier: "EditroomEditor")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            window.titleVisibility = .hidden
            window.toolbar = toolbar
        }

        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [identifierForRow] }
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [identifierForRow] }

        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            let item = NSToolbarItem(itemIdentifier: id)
            let row = ToolbarHost(rootView: EditorToolbarRow(workspace: workspace))
            row.sizingOptions = []
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(greaterThanOrEqualToConstant: 560),
                row.widthAnchor.constraint(lessThanOrEqualToConstant: 32768),
                row.heightAnchor.constraint(equalToConstant: 32)
            ])
            item.view = row
            item.isNavigational = true
            item.isBordered = false
            return item
        }
    }
}

/// Let SwiftUI handle presses on the tabs even when the window is in the background.
/// Otherwise AppKit can take the mouse down for a title-bar drag before the tab sees it.
private final class ToolbarHost: NSHostingView<EditorToolbarRow> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct EditorToolbarRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var layout = PanelLayout.shared
    @ObservedObject private var themes = ThemeStore.shared
    @AppStorage("magicEnabled") private var magicEnabled = true

    @State private var leadingInset: CGFloat = 0

    var body: some View {
        let model = workspace.active
        // The title bar starts after the traffic lights. The library starts at x = 0.
        let leadingWidth = max(0, layout.libraryWidth - leadingInset)
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                IconButton(symbol: "house", size: 28, help: ui("项目首页","Projects")) {
                    workspace.showHome()
                }
                if workspace.showingHome {
                    Text(ui("项目","Project")).font(.headline).foregroundStyle(Theme.textDim)
                } else {
                    ProjectMenu(workspace: workspace, compact: leadingWidth < 130)
                        .id(model.slot)
                }
            }
            .padding(.leading, 3).padding(.trailing, 5)
            .frame(width: leadingWidth, alignment: .leading)
            if workspace.showingHome {
                Spacer()
            } else {
                Rectangle().fill(Theme.stroke).frame(width: 1, height: 24)
                TabStrip(workspace: workspace)
                    .padding(.leading, 6).padding(.trailing, 14)
                HStack(spacing: 0) {
                    ExportProgressPill(queue: model.exports)
                    if magicEnabled {
                        MagicButton(model: model, chat: model.agentChat)
                            .padding(.trailing, 3)
                    }
                    SidebarToggleButton(collapsed: layout.inspectorCollapsed) {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                        withAnimation(WorkspaceMotion.panel) { layout.inspectorCollapsed.toggle() }
                    }
                    .padding(.trailing, 9)
                    PillButton(title: ui("导出","Export"), prominent: true) { model.showExport = true }
                        .help(ui("导出","Export")+" (\(ShortcutStore.shared.combos(.export).first?.display ?? "⌘E"))")
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.trailing, 8)
        .frame(maxHeight: .infinity)
        .background(ToolbarDragArea(leadingInset: $leadingInset))
        .id(themes.look)
        .environment(\.colorScheme, Theme.scheme)
    }
}

/// The toolbar item spans the window. Pass only the space between its controls to AppKit.
private struct ToolbarDragArea: NSViewRepresentable {
    @Binding var leadingInset: CGFloat
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) { view.inset = $leadingInset }

    final class DragView: NSView {
        var inset: Binding<CGFloat>?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(measure),
                    name: NSWindow.didResizeNotification, object: window)
                measure()
            }
        }
        override func layout() {
            super.layout()
            measure()
        }
        @objc private func measure() {
            // Wait until the native toolbar has positioned its item. Only its origin
            // feeds back into the row, never its size or the window width.
            DispatchQueue.main.async { [weak self] in
                guard let self, let content = window?.contentView, let inset else { return }
                let x = convert(bounds.origin, to: content).x
                if inset.wrappedValue != x { inset.wrappedValue = x }
            }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// Bare-key shortcuts (space, V, C, arrows…) that should work anywhere except while typing.
@MainActor
enum KeyCommands {
    private static var installed = false
    /// The editor window, where the bare-key shortcuts work.
    private static weak var editor: NSWindow?

    static func install() {
        guard !installed else { return }
        installed = true
        // Hand the Dock the icon directly rather than relying on its cache of this bundle path.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain {
                window.backgroundColor = Theme.NS.panel
                window.titlebarAppearsTransparent = true
                // The title bar holds the tabs, which have no labels to show: no "Icon and Text" on a right-click.
                if #available(macOS 15.0, *) { window.toolbar?.allowsDisplayModeCustomization = false }
            }
            ThemeStore.shared.apply()
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { handle(event, Workspace.shared.active) ? nil : event }
        }
    }

    static func performMenu(_ action: ShortcutAction, _ model: EditorModel) {
        guard let window = NSApp.keyWindow else { return }
        performMenu(action,model,in:window)
    }

    static func performMenu(_ action: ShortcutAction, _ model: EditorModel, in window:NSWindow) {
        guard window === model.timelineCanvas?.window, window.attachedSheet == nil,
              !(window.firstResponder is NSText), !(window is NSPanel) else { return }
        if let canvas = window.firstResponder as? AgentRangeCanvas, canvas.handle(action,on:model) { return }
        if let responder = window.firstResponder as? NSView, let web = model.contentSession.webView,
           responder === web || responder.isDescendant(of: web) {
            // The source transcript and filmstrip share a zoom target. Keep
            // editing commands confined to the document while it has focus.
            if model.sourceReviewID != nil, [.zoomIn,.zoomOut,.zoomToFit].contains(action) {
                model.performSource(action)
            }
            return
        }
        perform(action,model)
    }

    private static func handle(_ e: NSEvent, _ model: EditorModel) -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        return route(e,model,in:window)
    }

    static func route(_ e:NSEvent,_ model:EditorModel,in window:NSWindow) -> Bool {
        guard e.window == nil || e.window === window else { return false }
        let keys = ShortcutStore.shared
        // Settings is recording a shortcut: the key is for it.
        if keys.recording != nil { return false }
        // While the magic show runs, keys are handled by the show (any key skips to the end).
        if MagicShow.isRunning { return false }
        if e.keyCode == 53, let card = window.firstResponder as? ContentDragHandle.Handle, card.isTracking {
            card.cancelOperation(nil)
            return true
        }
        if e.keyCode == 53, model.inspectorSection == .content, !model.agentPanelOpen {
            let session = model.contentSession
            if session.shelfOpen { session.shelfOpen = false; return true }
            if session.search, let field = window.firstResponder as? NSTextView, field.hasMarkedText() { return false }
            if session.search { session.search = false; return true }
        }
        if let handle = window.firstResponder as? ContentDragHandle.Handle, handle.model === model,
           model.inspectorSection == .content, !model.agentPanelOpen {
            // The cart and card must never forward Delete to the bin or timeline.
            if e.keyCode == 51 || e.keyCode == 117 { return true }
            if e.keyCode == 53, model.contentSession.selection != nil {
                model.contentSession.clearSelection()
                return true
            }
        }
        let combo = KeyCombo(event: e)
        if let canvas = window.firstResponder as? AgentRangeCanvas, let combo, let action = keys.action(for:combo),
           canvas.handle(action,on:model) { return true }
        // A speech selection is not a timeline or bin selection. Don't let Delete remove the asset.
        if model.inspectorSection == .content, !model.agentPanelOpen, let web = model.contentSession.webView,
           let responder = window.firstResponder as? NSView, responder === web || responder.isDescendant(of: web) {
            let session = model.contentSession
            if let client = responder as? NSTextInputClient, client.hasMarkedText() { return false }
            if e.keyCode == 53 {
                if session.selection != nil || session.caretActive { web.evaluateJavaScript("contentEditor.clear()") }
                else if model.sourceReviewID != nil { model.finishSourceReview() }
                return true
            }
            let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
            if [36,76,51,117].contains(e.keyCode) || (session.caretActive && flags.isEmpty && [123,124].contains(e.keyCode)) {
                guard flags.isEmpty || (flags == .shift && [36,76].contains(e.keyCode)) else { return true }
                let key = [51:"Backspace",117:"Delete",123:"ArrowLeft",124:"ArrowRight"][Int(e.keyCode)] ?? "Enter"
                web.callAsyncJavaScript("contentEditor?.key(k,shift,t)",arguments:[
                    "k":key,"shift":flags == .shift,"t":session.ticket
                ],in:nil,in:.page,completionHandler:nil)
                return true
            }
            if let combo, let action = keys.action(for:combo), action == .undo || action == .redo {
                if action == .undo { model.undo() } else { model.redo() }
                return true
            }
            if flags == .command {
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "a": web.evaluateJavaScript("contentEditor.selectAll()")
                case "b": model.formatContent("bold")
                case "i": model.formatContent("italic")
                case "f": session.search = true
                case "c": session.copyQuote()
                case "x", "v": session.message = ui("原话已锁定，可调整文稿格式","Speech is locked. You can still format the transcript.")
                default:
                    if model.sourceReviewID != nil, let combo, let action = keys.action(for:combo),
                       [.zoomIn,.zoomOut,.zoomToFit].contains(action) { return model.performSource(action) }
                    return false
                }
                return true
            }
            if model.sourceReviewID != nil, session.selection == nil,
               let combo, let action = keys.action(for:combo) {
                return model.performSource(action)
            }
            return false
        }
        if let responder = window.firstResponder, responder is NSText {
            // Plain keys that are also menu shortcuts (S, R, K, ⌫…) would be taken by the menu before the
            // text field sees them, so hand them straight to the window to be typed.
            if let combo, keys.isTypedMenuKey(combo) {
                window.sendEvent(e)
                return true
            }
            return false
        }
        // Only the editor window gets these; sheets, panels and Settings keep their keys. It's remembered from
        // the timeline, which the full-screen viewer takes out of the window.
        if let w = model.timelineCanvas?.window { editor = w }
        else if !model.viewerOnly { return false }
        guard editor === window, window.attachedSheet == nil, window.sheetParent == nil,
              !(window is NSPanel) else {
            // A plain key that's a menu shortcut (⌫, S, K…) would be taken by the menu and act on the timeline behind:
            // it goes to the window in front instead.
            if let combo, keys.isTypedMenuKey(combo) {
                window.sendEvent(e)
                return true
            }
            return false
        }

        if e.keyCode == 53, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if model.captionMove != nil { model.cancelCaptionMove(); return true }
            if model.editingCaptionPosition { model.editingCaptionPosition = false; model.releaseCaptions();return true }
            if let strip = window.firstResponder as? SourceStripView, strip.trackingRange { strip.cancelOperation(nil);return true }
            if model.editorArea == .media { model.finishSourceReview();return true }
            if model.viewerOnly { model.toggleViewerFullScreen(); return true }
            model.selection = []
            model.mediaSelection = []
            model.folderSelection = []
            model.incomingSelection = []
            model.tool = .move
            return true
        }
        if (123...126).contains(e.keyCode), e.modifierFlags.intersection([.command,.control,.option]).isEmpty {
            if model.editorArea == .events { return false }
            if model.editorArea == .timeline, model.nudgeCaption(e.keyCode,far:e.modifierFlags.contains(.shift)) { return true }
        }
        guard let combo, let action = keys.action(for: combo) else { return false }
        if model.performSource(action) { return true }
        // A menu item's own ⌘ shortcut goes to the menu, so it flashes; its others (New's ⌘T) are taken here.
        if action.inMenu, combo.command, combo == keys.combos(action).first { return false }
        perform(action, model)
        return true
    }

    static func perform(_ a: ShortcutAction, _ model: EditorModel) {
        if model.performSource(a) { return }
        switch a {
        case .new: model.newProject()
        case .newTimeline: Workspace.shared.newTab()
        case .open: model.openProject()
        case .save: model.save()
        case .saveAs: model.saveAs()
        case .importMedia: model.showImportPanel()
        case .importTimeline: model.showTimelineImportPanel()
        case .export: model.showExport = true
        case .closeTab: Workspace.shared.closeActive()
        case .previousTab: Workspace.shared.selectPrevious()
        case .nextTab: Workspace.shared.selectNext()
        case .undo: model.undo()
        case .redo: model.redo()
        case .playPause: model.togglePlay()
        case .stepBack: model.step(frames: -1)
        case .stepForward: model.step(frames: 1)
        case .previousEdit: model.jumpToEdit(forward: false)
        case .nextEdit: model.jumpToEdit(forward: true)
        case .goToStart: model.seek(to: 0)
        case .goToEnd: model.seek(to: model.project.duration)
        case .loop: model.loop.toggle()
        case .fullScreenViewer: model.toggleViewerFullScreen()
        case .selectTool: model.tool = .move
        case .cutTool: model.tool = .cut
        case .split: model.splitAtPlayhead()
        case .addDissolve: model.addTransitionAtPlayhead()
        case .detachAudio: model.detachAudio()
        case .duplicate: model.duplicateSelection()
        case .freezeFrame: model.freezeFrame()
        case .reverse: model.reverseSelection()
        case .copyProperties: model.copyProperties()
        case .pasteProperties: model.pasteProperties()
        case .copyGrade: model.copyGrade()
        case .pasteGrade: model.pasteGrade()
        case .delete: model.deleteSelected()
        case .rippleDelete: model.deleteSelected(ripple: true)
        case .rippleTrimStart: model.rippleTrim(head: true)
        case .rippleTrimEnd: model.rippleTrim(head: false)
        case .revealInMedia: model.revealInMedia()
        case .addText: model.addAtPlayhead(.text)
        case .addMarker: model.addMarker()
        case .setIn: model.setInPoint()
        case .setOut: model.setOutPoint()
        case .clearInOut: model.clearRange()
        case .zoomIn: model.zoom(by: 1.4)
        case .zoomOut: model.zoom(by: 1 / 1.4)
        case .zoomToFit: model.zoomToFit()
        case .snapping: model.snapping.toggle()
        case .sticky: model.sticky.toggle()
        case .skimming: model.skimming.toggle()
        case .audioScrubbing: model.audioScrub.toggle()
        }
    }
}

/// The star always toggles the assistant. Stopping a running task is a distinct action.
struct MagicButton: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var chat: AgentConversation
    @ObservedObject var state = MagicState.shared
    @ObservedObject var ai = MagicAgent.shared
    @ObservedObject private var layout = PanelLayout.shared
    @State private var hovering = false

    private var open: Bool { model.agentPanelOpen && !layout.inspectorCollapsed }
    private var working: Bool { ai.running || state.busy || state.stage != nil }

    var body: some View {
        HStack(spacing: 4) {
            if working {
                Button { MagicShow.stopAll() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Theme.accent.opacity(0.13)))
                }
                .buttonStyle(.plain)
                .background(MagicAnchor(key: "magicStop"))
                .help(ui("停止当前任务（Esc）","Stop current task (Esc)")).accessibilityLabel(ui("停止当前任务","Stop current task"))
            }
            Button {
                model.showAgentPanel(!open)
            } label: {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(open ? Theme.accent : Theme.text)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(open ? Theme.accent.opacity(0.14) : (hovering ? Theme.hover : .clear)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel("Agent")
            .overlay(alignment: .topTrailing) {
                if chat.unread && !open { Circle().fill(Theme.accent).frame(width: 6, height: 6).allowsHitTesting(false) }
            }
            .accessibilityValue(open ? ui("已打开","Open") : (chat.unread ? ui("有新回复","New reply") : ui("已关闭","Closed")))
            .help(open ? ui("返回检查器","Return to inspector") : (chat.unread ? ui("查看 Agent 回复","Read Agent reply") : ui("打开 Agent","Open Agent")))
            .background(MagicAnchor(key: "magicButton"))
            .popover(item: $ai.note, arrowEdge: .bottom) { note in
                MagicNoteView(note: note, model: model) { ai.note = nil }
                    .presentationBackground(Theme.panel)
            }
        }
        .fixedSize()
    }
}

private struct SidebarToggleButton: View {
    let collapsed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.right")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering ? Theme.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(collapsed ? ui("打开右侧栏","Show sidebar") : ui("收起右侧栏","Hide sidebar"))
        .accessibilityLabel(collapsed ? ui("打开右侧栏","Show sidebar") : ui("收起右侧栏","Hide sidebar"))
    }
}
