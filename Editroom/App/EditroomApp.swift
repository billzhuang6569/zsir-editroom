import SwiftUI

/// Receives files dropped on the Dock icon or opened with the app from Finder. They can arrive
/// before the editor exists, so they wait until it does.
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var pending: [URL] = []
    /// Files dropped on the icon or opened from Finder while Editroom was quit: it starts on a new
    /// project with them, instead of reopening the last one.
    private(set) var openedAtLaunch = false
    private(set) var launching = true

    @MainActor weak var model: EditorModel? {
        didSet {
            flush()
            if let model, !CommandLine.arguments.contains("--selftest") { MCPServer.shared.attach(model) }
        }
    }

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    /// The very first time Editroom opens, its window fills the screen (less the menu bar and Dock).
    /// After that macOS remembers whatever size the person leaves it at.
    private func fillScreenOnFirstLaunch() {
        let key = "filledScreenOnFirstLaunch"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        var token: NSObjectProtocol?
        let fill: (NSWindow) -> Void = { window in
            guard !UserDefaults.standard.bool(forKey: key),
                  window.identifier?.rawValue.hasPrefix("main") == true,
                  let screen = window.screen ?? NSScreen.main else { return }
            window.setFrame(screen.visibleFrame, display: true, animate: false)
            UserDefaults.standard.set(true, forKey: key)
            if let token { NotificationCenter.default.removeObserver(token) }
        }
        token = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { if let w = note.object as? NSWindow { fill(w) } }
        }
        DispatchQueue.main.async { NSApp.windows.forEach(fill) }
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        var urls: [URL] = []
        let count = list.numberOfItems
        // A single file can come as the item itself rather than a list of one.
        for i in 0..<max(count, 1) {
            let item = count > 0 ? list.atIndex(i + 1) : list
            if let url = item?.fileURLValue { urls.append(url) }
        }
        guard !urls.isEmpty else { return }
        application(NSApp, open: urls)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Files dropped on the Dock icon or opened from Finder once Editroom is running come here directly. Left to
        // SwiftUI, each one presented the window again, fading it out and back in. (Set after SwiftUI's own handler,
        // which replaces one set any earlier; files that open the app still arrive through it, as the window opens.)
        DispatchQueue.main.async {
            NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(self.openDocuments(_:withReply:)),
                                                         forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
        }
        // Files that open the app arrive just before this; any after it are dropped on a running Editroom.
        DispatchQueue.main.async { self.launching = false }
        fillScreenOnFirstLaunch()
        // macOS adds Services to the app menu, and Writing Tools, AutoFill, Start Dictation and Emoji &
        // Symbols to the Edit menu. None of them help with editing video, so they come out once the menus
        // exist, and again whenever they're put back (SwiftUI rebuilds menus as commands change).
        DispatchQueue.main.async { MenuCleanup.removeExtras() }
        if CommandLine.arguments.contains("--dump-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                for top in NSApp.mainMenu?.items ?? [] {
                    NSLog("MENU %@", top.title)
                    for i in top.submenu?.items ?? [] {
                        NSLog("MENU    %@ [%@ %lu] %@%@", i.title, i.keyEquivalent, i.keyEquivalentModifierMask.rawValue, i.action.map { NSStringFromSelector($0) } ?? "-", i.isEnabled ? "" : " (off)")
                    }
                }
            }
        }
        if !CommandLine.arguments.contains("--selftest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Updates.shared.start() }
            Task.detached(priority:.utility) { await DoubaoHTTPSUploadBridge.resumeCleanup() }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            // Tidied once SwiftUI has finished updating the menus, never in the middle of it.
            MainActor.assumeIsolated { MenuCleanup.scheduleTidy() }
        }
        // Entering a field editor can replace titles in place without adding
        // a single menu item. Ignore transient popovers and validation churn.
        NotificationCenter.default.addObserver(forName: NSMenu.didChangeItemNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if let menu = note.object as? NSMenu, menu === NSApp.mainMenu { MenuCleanup.scheduleTidy() }
            }
        }
    }

    /// With Auto-save off, unsaved changes ask Save, Don't Save or Cancel before Editroom quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { Workspace.shared.confirmQuit() } ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            CodexDialog.closeAll()
            Workspace.shared.autosaveAll()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if launching { openedAtLaunch = true }
            pending += urls
            flush()
        }
    }

    @MainActor private func flush() {
        guard model != nil, !pending.isEmpty else { return }
        let urls = pending
        pending = []
        Workspace.shared.openFromOutside(urls, atLaunch: openedAtLaunch && !flushedOnce)
        flushedOnce = true
    }
    private var flushedOnce = false
}

/// Takes macOS's extra menu items back out, found by what they do rather than their titles so it holds in
/// any language, then tidies the separators they leave behind.
@MainActor
enum MenuCleanup {
    private static var tidyPending = false

    /// One tidy of the whole menu bar after the current round of menu changes.
    static func scheduleTidy() {
        guard !tidyPending else { return }
        tidyPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                tidyPending = false
                removeExtras()
            }
        }
    }

    static func removeExtras() {
        // SwiftUI uses the system locale for these AppKit menu headings,
        // even with a different Locale in the window. Leave all document
        // names, recent items and system-provided services untouched.
        let headings = [("文件","File"), ("编辑","Edit"), ("显示","View"),
                        ("窗口","Window"), ("帮助","Help")]
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            if let (zh, en) = headings.first(where: { $0.0 == top.title || $0.1 == top.title }) {
                let title = ui(zh,en)
                if top.title != title { top.title = title }
                if menu.title != title { menu.title = title }
            }
            removeExtras(in: menu)
            for item in menu.items {
                if let title = systemTitle(item), item.title != title { item.title = title }
            }
        }
    }

    /// Translate known AppKit commands, never filenames or arbitrary labels.
    static func systemTitle(_ item:NSMenuItem) -> String? {
        guard let action = item.action else { return nil }
        switch NSStringFromSelector(action) {
        case "hide:": return ui("隐藏 zsir-editroom","Hide zsir-editroom")
        case "hideOtherApplications:": return ui("隐藏其他应用","Hide Others")
        case "unhideAllApplications:": return ui("全部显示","Show All")
        case "terminate:": return ui("退出 zsir-editroom","Quit zsir-editroom")
        case "cut:": return ui("剪切","Cut")
        case "copy:": return ui("拷贝","Copy")
        case "paste:": return ui("粘贴","Paste")
        case "delete:": return ui("删除","Delete")
        case "selectAll:": return ui("全选","Select All")
        case "performMiniaturize:": return ui("最小化","Minimize")
        case "performZoom:": return ui("缩放","Zoom")
        case "arrangeInFront:": return ui("全部置于前台","Bring All to Front")
        case "showHelp:": return ui("zsir-editroom 帮助","zsir-editroom Help")
        case "toggleSidebar:": return ui("切换侧边栏","Toggle Sidebar")
        case "toggleFullScreen:":
            return NSApp.keyWindow?.styleMask.contains(.fullScreen) == true
                ? ui("退出全屏幕","Exit Full Screen") : ui("进入全屏幕","Enter Full Screen")
        case "menuAction:" where item.keyEquivalent == "," && item.keyEquivalentModifierMask == .command:
            return ui("设置…","Settings…")
        default: return nil
        }
    }

    static func removeExtras(in menu: NSMenu) {
        menu.items.filter(isExtra).forEach(menu.removeItem)
        // macOS adds Enter Full Screen to the end of View; it gets a line of its own above it.
        if let i = menu.items.firstIndex(where: { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }),
           i > 0, !menu.items[i - 1].isSeparatorItem {
            menu.insertItem(.separator(), at: i)
        }
        // No separator at either end of a menu, or two in a row.
        while menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        while menu.items.first?.isSeparatorItem == true { menu.removeItem(at: 0) }
        for i in stride(from: menu.items.count - 1, to: 0, by: -1) where menu.items[i].isSeparatorItem && menu.items[i - 1].isSeparatorItem {
            menu.removeItem(at: i)
        }
    }

    private static func isExtra(_ item: NSMenuItem) -> Bool {
        // Close and ⌘W are gone: there's one editor window, and ⌘Q quits.
        let actions: Set<String> = ["startDictation:", "orderFrontCharacterPalette:", "performClose:", "closeAll:"]
        let identifiers: Set<String> = ["__NSTextViewContextSubmenuIdentifierWritingTools", "_NSMenuItemAutoFillIdentifier",
                                        "_NSMenuItemLegacyWritingToolsSeparatorIdentifier"]
        if let services = NSApp.servicesMenu, item.submenu === services { return true }
        return item.identifier.map { identifiers.contains($0.rawValue) } == true
            || item.action.map { actions.contains(NSStringFromSelector($0)) } == true
    }
}

/// Editroom › About Editroom: the standard panel, with one quiet line of credits under the version.
enum AboutPanel {
    @MainActor static func show() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        ]
        let credits = NSMutableAttributedString()
        func add(_ text: String, link: String? = nil) {
            var attributes = base
            if let link { attributes[.link] = URL(string: link) }
            credits.append(NSAttributedString(string: text, attributes: attributes))
        }
        add(ui("使用 ","Uses "))
        add("FFmpeg", link: "https://ffmpeg.org")
        add(ui("，遵循 ",", licensed under the "))
        add("LGPL 2.1", link: "https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html")
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate()
        // Links in the text's own colour (white in Dark, black in Light), underlined, not the system blue.
        func textViews(_ view: NSView) -> [NSTextView] { view.subviews.flatMap { ($0 as? NSTextView).map { [$0] } ?? textViews($0) } }
        for window in NSApp.windows {
            for text in textViews(window.contentView ?? NSView()) where text.string == credits.string {
                text.linkTextAttributes = [.foregroundColor: NSColor.labelColor, .underlineStyle: NSUnderlineStyle.single.rawValue,
                                           .cursor: NSCursor.pointingHand]
            }
        }
    }
}

struct EditroomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workspace = Workspace.shared
    /// The project in the tab in front: the menus act on it.
    private var model: EditorModel { workspace.active }
    @StateObject private var keys = ShortcutStore.shared
    @AppStorage(UIStrings.languageKey) private var language = "system"

    init() {
        // `--mcp`: a go-between for an AI agent, with no window. Never returns.
        MCPBridge.runIfRequested()
        SelfTest.runIfRequested()
        FormatCheck.runIfRequested()
    }

    var body: some Scene {
        Window("zsir-editroom", id: "main") {
            WindowRoot(workspace: workspace)
                .onChange(of: language) { _, _ in MenuCleanup.scheduleTidy() }
                .environment(\.locale, language == "system" ? UIStrings.locale : Locale(identifier:language == "en" ? "en" : "zh-Hans"))
                .frame(minWidth: 1080, minHeight: 680)
        }
        .defaultSize(width: 1480, height: 940)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(ui("关于 zsir-editroom","About zsir-editroom")) { AboutPanel.show() }
                Button(ui("检查更新…","Check for Updates…")) { Updates.shared.check() }
            }
            CommandGroup(replacing: .newItem) {
                Button(ui("新建项目…","New Project…")) { model.newProject() }.keyboardShortcut(keys.menu(.new))
                Button(ui("新建时间线","New Timeline")) { workspace.newTab() }.keyboardShortcut(keys.menu(.newTimeline))
                Button(ui("打开…","Open…")) { model.openProject() }.keyboardShortcut(keys.menu(.open))
                Menu(ui("打开最近项目","Open Recent")) {
                    ForEach(model.recentProjects, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.openRecent(url) }
                    }
                    if !model.recentProjects.isEmpty { Divider() }
                    Button(ui("清除菜单","Clear Menu")) { model.clearRecents() }
                        .disabled(model.recentProjects.isEmpty)
                }
                Divider()
                Button(ui("保存","Save")) { model.save() }.keyboardShortcut(keys.menu(.save))
                Button(ui("另存为…","Save As…")) { model.saveAs() }.keyboardShortcut(keys.menu(.saveAs))
                Divider()
                Button(ui("导入素材…","Import Media…")) { model.showImportPanel() }.keyboardShortcut(keys.menu(.importMedia))
                Button(ui("导入时间线…","Import Timeline…")) { model.showTimelineImportPanel() }.keyboardShortcut(keys.menu(.importTimeline))
                Button(ui("导出…","Export…")) { model.showExport = true }.keyboardShortcut(keys.menu(.export))
                Divider()
                // Always on: with Settings in front it closes Settings.
                Button(ui("关闭","Close")) { workspace.closeActive() }.keyboardShortcut(keys.menu(.closeTab))
            }
            CommandGroup(replacing: .undoRedo) {
                Button(ui("撤销","Undo")) { model.undo() }.keyboardShortcut(keys.menu(.undo))
                Button(ui("重做","Redo")) { model.redo() }.keyboardShortcut(keys.menu(.redo))
            }
            CommandMenu(ui("片段","Clip")) {
                Button(ui("在播放头分割","Split at Playhead")) { model.splitAtPlayhead() }.keyboardShortcut(keys.menu(.split))
                Button(ui("添加叠化","Add Dissolve")) { model.addTransitionAtPlayhead() }.keyboardShortcut(keys.menu(.addDissolve))
                    .disabled(!model.canAddDissolve)
                Button(ui("均衡音量","Even Out Audio Levels")) { model.evenOutLevels() }
                Button(ui("分离音频","Detach Audio")) { model.detachAudio() }.keyboardShortcut(keys.menu(.detachAudio))
                    .disabled(!model.selectionIsLinked)
                Button(ui("制作副本","Duplicate")) { model.duplicateSelection() }.keyboardShortcut(keys.menu(.duplicate))
                    .disabled(!model.canDuplicate)
                Button(ui("定格","Freeze Frame")) { model.freezeFrame() }.keyboardShortcut(keys.menu(.freezeFrame))
                    .disabled(!model.canFreezeFrame)
                Group {
                    Button(ui("倒放","Reverse")) { model.reverseSelection() }.keyboardShortcut(keys.menu(.reverse))
                        .disabled(!model.canReverse)
                    Button(ui("整组倒放","Reverse as Group")) { model.reverseSelection(asGroup: true) }
                        .disabled(!model.canReverseAsGroup)
                }
                Divider()
                Button(ui("复制属性","Copy Properties")) { model.copyProperties() }
                    .keyboardShortcut(keys.menu(.copyProperties))
                    .disabled(!model.canCopyProperties)
                Button(ui("粘贴属性","Paste Properties")) { model.pasteProperties() }
                    .keyboardShortcut(keys.menu(.pasteProperties))
                    .disabled(!model.canPasteProperties)
                Button(ui("复制调色","Copy Grade")) { model.copyGrade() }
                    .keyboardShortcut(keys.menu(.copyGrade))
                    .disabled(!model.canCopyGrade)
                Button(ui("粘贴调色","Paste Grade")) { model.pasteGrade() }
                    .keyboardShortcut(keys.menu(.pasteGrade))
                    .disabled(!model.canPasteGrade)
                Divider()
                Button(ui("按片段匹配序列","Match Sequence to Clip")) { if let a = model.matchableAsset { model.matchSequence(to: a) } }
                    .disabled(model.matchableAsset.map { model.sequenceMatches($0) } ?? true)
                Button(ui("定位到素材","Reveal in Media")) { model.revealInMedia() }.keyboardShortcut(keys.menu(.revealInMedia))
                    .disabled(model.revealableAsset == nil)
                Divider()
                Button(ui("删除","Delete")) { model.deleteSelected() }.keyboardShortcut(keys.menu(.delete))
                    .disabled(!model.canDeleteSelected)
                Button(ui("波纹删除","Ripple Delete")) { model.deleteSelected(ripple: true) }.keyboardShortcut(keys.menu(.rippleDelete))
                    .disabled(!model.canDeleteSelected)
                Button(ui("将开头波纹修剪至播放头","Ripple Trim Start to Playhead")) { model.rippleTrim(head: true) }.keyboardShortcut(keys.menu(.rippleTrimStart))
                    .disabled(!model.canRippleTrim)
                Button(ui("将结尾波纹修剪至播放头","Ripple Trim End to Playhead")) { model.rippleTrim(head: false) }.keyboardShortcut(keys.menu(.rippleTrimEnd))
                    .disabled(!model.canRippleTrim)
                Button(ui("关闭全部间隙","Close All Gaps")) { model.closeAllGaps() }
                Divider()
                Button(ui("添加文字","Add Text")) { model.addAtPlayhead(.text) }.keyboardShortcut(keys.menu(.addText))
                Button(ui("添加纯色","Add Solid")) { model.addAtPlayhead(.solid) }
                Button(model.captionsMenuTitle) { model.captionsFromMenu() }
                    .disabled(!model.canCaption)
                Divider()
                Button(ui("添加视频轨","Add Video Track")) { model.addTrack(.video) }
                Button(ui("添加音频轨","Add Audio Track")) { model.addTrack(.audio) }
            }
            // Plain-key shortcuts (M, I, O, ⇧X) are run by the editor window first (KeyCommands), and
            // typed as text in a text field.
            CommandMenu(ui("标记","Mark")) {
                Button(ui("添加标记","Add Marker")) { model.addMarker() }.keyboardShortcut(keys.menu(.addMarker))
                Button(ui("清除全部标记","Clear All Markers")) { model.clearMarkers() }
                    .disabled((model.project.markers ?? []).isEmpty)
                Divider()
                Button(model.focusedOnBrowser ? ui("标记素材入点","Mark Source In") : ui("标记入点","Mark In")) { KeyCommands.performMenu(.setIn,model) }.keyboardShortcut(keys.menu(.setIn))
                Button(model.focusedOnBrowser ? ui("标记素材出点","Mark Source Out") : ui("标记出点","Mark Out")) { KeyCommands.performMenu(.setOut,model) }.keyboardShortcut(keys.menu(.setOut))
                Button(model.focusedOnBrowser ? ui("清除素材入出点","Clear Source Range") : ui("清除入出点","Clear In and Out")) { KeyCommands.performMenu(.clearInOut,model) }.keyboardShortcut(keys.menu(.clearInOut))
                    .disabled(!model.focusedOnBrowser && model.project.inPoint == nil && model.project.outPoint == nil)
            }
            CommandGroup(after: .toolbar) {
                Button(model.focusedOnBrowser ? ui("放大素材","Zoom In on Source") : ui("放大时间线","Zoom In on Timeline")) { KeyCommands.performMenu(.zoomIn,model) }.keyboardShortcut(keys.menu(.zoomIn))
                Button(model.focusedOnBrowser ? ui("缩小素材","Zoom Out of Source") : ui("缩小时间线","Zoom Out of Timeline")) { KeyCommands.performMenu(.zoomOut,model) }.keyboardShortcut(keys.menu(.zoomOut))
                Button(model.focusedOnBrowser ? ui("适配素材","Fit Source") : ui("适配时间线","Fit Timeline")) { KeyCommands.performMenu(.zoomToFit,model) }.keyboardShortcut(keys.menu(.zoomToFit))
                Divider()
                // The timeline toolbar's toggles, in the same order, ticked when on. Typing in a text
                // field keeps these single keys (see KeyCommands); macOS puts Enter Full Screen after
                // them, and MenuCleanup keeps a line above it.
                Toggle(ui("胶片缩略图","Filmstrips"), isOn: bind(\.thumbnails))
                Toggle(ui("吸附","Snapping"), isOn: bind(\.snapping)).keyboardShortcut(keys.menu(.snapping))
                Toggle(ui("联动修剪","Sticky Edges"), isOn: bind(\.sticky)).keyboardShortcut(keys.menu(.sticky))
                Toggle(ui("掠览","Skimming"), isOn: bind(\.skimming)).keyboardShortcut(keys.menu(.skimming))
                Toggle(ui("音频搓动","Audio Scrubbing"), isOn: bind(\.audioScrub)).keyboardShortcut(keys.menu(.audioScrubbing))
            }
            CommandGroup(before: .windowArrangement) {
                Button(ui("上一条时间线","Show Previous Tab")) { workspace.selectPrevious() }.keyboardShortcut(keys.menu(.previousTab))
                    .disabled(workspace.tabs.count < 2)
                Button(ui("下一条时间线","Show Next Tab")) { workspace.selectNext() }.keyboardShortcut(keys.menu(.nextTab))
                    .disabled(workspace.tabs.count < 2)
                Divider()
            }
        }
        Settings {
            SettingsView(model: model)
        }
    }

    private func bind(_ key: ReferenceWritableKeyPath<EditorModel, Bool>) -> Binding<Bool> {
        let model = model
        return Binding(get: { model[keyPath: key] }, set: { model[keyPath: key] = $0 })
    }
}
