import SwiftUI
import AppKit
import Combine

/// One editor and media store per library. Only this library's timelines appear as tabs.
@MainActor
final class Workspace: ObservableObject {
    static let shared = Workspace()

    @Published private(set) var projects: [EditorModel]
    @Published private(set) var active: EditorModel
    /// The project home is a lightweight route in the same window. Keeping it here means the
    /// existing editor remains the only editing surface and the active tab is never discarded.
    @Published var showingHome = false
    /// The tab in front's changes are passed on, so the menus (which read it) stay current.
    private var activeWatch: AnyCancellable?

    private static let tabsKey = "tabSlots"
    private static let activeKey = "activeTab"
    /// Test launches (`--open`, `--selftest`) open one tab and leave the saved tabs alone.
    private let persists: Bool

    // The Mac self-test mounts the production tab strip on a disposable editor.
    init(testing editor: EditorModel) {
        precondition(CommandLine.arguments.contains("--selftest"))
        persists = false
        projects = [editor]
        active = editor
        watchActive()
    }

    private init() {
        let args = CommandLine.arguments
        persists = !args.contains("--open") && !args.contains("--selftest")
        var slots = persists ? (UserDefaults.standard.stringArray(forKey: Self.tabsKey) ?? [""]) : [""]
        if slots.isEmpty { slots = [""] }
        let front = slots.firstIndex(of: UserDefaults.standard.string(forKey: Self.activeKey) ?? "") ?? 0
        let models = slots.enumerated().map { EditorModel(slot: $0.element, background: $0.offset != front, atLaunch: true) }
        projects = models
        active = models[front]
        watchActive()
    }

    /// While Magic works on the tab in front, it stays in front.
    private var locked: Bool { MagicState.shared.stage != nil || MagicShow.isRunning }

    private func watchActive() {
        activeWatch = active.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func remember() {
        guard persists else { return }
        UserDefaults.standard.set(projects.map(\.slot), forKey: Self.tabsKey)
        UserDefaults.standard.set(active.slot, forKey: Self.activeKey)
    }

    // MARK: Switching

    func activate(_ model: EditorModel) {
        guard projects.contains(where: { $0 === model }), !locked else { return }
        if model === active { showEditor(); return }
        if NSApp.keyWindow?.firstResponder is NSText { NSApp.keyWindow?.makeFirstResponder(nil) }
        active.suspend()
        active = model
        model.resume()
        watchActive()
        AppDelegate.shared?.model = model
        showingHome = false
        remember()
    }

    var tabs: [LibraryBook.Timeline] { active.book.timelines.filter { !$0.closed } }
    var canReorderTabs: Bool { tabs.count > 1 && !locked }
    func select(_ tab: LibraryBook.Timeline) {
        guard !locked else { return }
        active.switchTimeline(tab.slot)
        showingHome = false
    }
    func selectNext() { step(1) }
    func selectPrevious() { step(-1) }
    private func step(_ by: Int) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.slot == active.book.current.slot }) else { return }
        select(tabs[(i + by + tabs.count) % tabs.count])
    }
    func moveTab(_ tab: LibraryBook.Timeline, toSlot target: String) {
        if canReorderTabs { active.moveTimeline(tab.slot, beforeSlot: target) }
    }
    func newTab() {
        guard !locked else { return }
        active.addTimeline()
        showingHome = false
    }
    func newProject() {
        guard !locked, let name = LibraryPrompt.name("新建项目", value: "未命名项目") else { return }
        if !active.isBlank { makeLibrary() }
        active.nameLibrary(name)
        showEditor()
    }
    private func makeLibrary() {
        let model = EditorModel(slot: UUID().uuidString, background: true)
        projects.append(model)
        activate(model)
    }

    /// Shows the project cards without closing or changing the active project.
    /// The editor stays loaded so returning to it preserves the current playhead and selection.
    func showHome() {
        guard !locked else { return }
        active.pause()
        active.leaveSource()
        showingHome = true
    }

    func showEditor() {
        showingHome = false
        active.resume()
    }

    /// Opens a project: in front if it's already open, else in the tab in front when that's empty, else in a new tab.
    func open(_ url: URL) {
        let path = url.standardizedFileURL.path
        if let open = projects.first(where: { $0.openPath == path }) {
            if open === active { showEditor() } else { activate(open) }
            return
        }
        guard FileManager.default.fileExists(atPath: path) else {
            active.importError = "“\(url.lastPathComponent)” can't be found. It may have been moved or deleted."
            return
        }
        guard !locked else { return }
        if !active.isBlank { makeLibrary() }
        active.open(url: url)
        showingHome = false
    }

    /// Files opened from Finder or dropped on the Dock icon. Projects open in tabs; media goes into the tab in
    /// front, or, for files that opened Tan Cut：探咔, into a new tab unless the one in front is empty.
    func openFromOutside(_ urls: [URL], atLaunch: Bool) {
        Task {
            // What the tab in front had open is reopened first, so it's known whether it's empty.
            for _ in 0..<150 where active.needsRestore { try? await Task.sleep(nanoseconds: 20_000_000) }
            for url in urls where EditorModel.isProjectFile(url) { open(url) }
            let media = urls.filter { !EditorModel.isProjectFile($0) }
            if !media.isEmpty {
                if atLaunch, !active.isBlank { makeLibrary() }
                active.importFiles(media)
            }
            if !TestRuntime.background { NSApp.activate() }
        }
    }

    /// Closing a tab only hides it. The library menu can always reopen it.
    func close(_ tab: LibraryBook.Timeline) {
        guard !locked else { return }
        if tabs.count == 1 { showHome() }
        else { active.closeTimeline(tab.slot) }
    }

    /// ⌘W: closes the window in front (Settings, About), or with the editor in front, its tab.
    func closeActive() {
        if let window = NSApp.keyWindow, window.identifier?.rawValue.hasPrefix("main") != true {
            // A sheet on the editor (Export) isn't closed this way; anything else in front is.
            if window.sheetParent == nil, window.styleMask.contains(.closable) { window.performClose(nil) }
            return
        }
        close(active.book.current)
    }

    /// Close Tab does something: there's another tab, or a project in this one.
    var canClose: Bool { tabs.count > 1 || !active.isBlank }

    func closeOthers(than model: LibraryBook.Timeline) {
        select(model)
        for other in tabs where other.slot != model.slot { close(other) }
    }

    // MARK: Quitting

    /// Each tab with unsaved changes that need saving asks, in front, before Tan Cut：探咔 quits.
    func confirmQuit() -> Bool {
        for model in [active] + projects.filter({ $0 !== active }) {
            if !EditorModel.autosaves, model.isDirty { activate(model) }
            guard model.confirmDiscard(quitting: true) else { return false }
        }
        return true
    }

    func autosaveAll() {
        for model in projects { model.autosaveNow() }
    }
}

/// The panels' sizes, the same in every tab.
@MainActor
final class PanelLayout: ObservableObject {
    static let shared = PanelLayout()
    @Published var libraryWidth: CGFloat = UserDefaults.standard.object(forKey:"workspaceLibraryWidth") as? Double ?? 384 {
        didSet {
            if !CommandLine.arguments.contains("--selftest") { UserDefaults.standard.set(libraryWidth, forKey:"workspaceLibraryWidth") }
        }
    }
    @Published var timelineHeight: CGFloat = 360
    @Published var inspectorCollapsed = false
}
