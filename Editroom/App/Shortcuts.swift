import AppKit
import SwiftUI

/// A key and its modifiers, like ⌘⇧S or Space.
struct KeyCombo: Codable, Hashable {
    /// A lowercased character ("s", "=", "\\") or a named key ("space", "delete", "left"…).
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    init(_ key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    static func cmd(_ key: String, shift: Bool = false, option: Bool = false) -> KeyCombo {
        KeyCombo(key, command: true, shift: shift, option: option)
    }

    private static let named: [UInt16: String] = [
        49: "space", 51: "delete", 117: "forwardDelete", 123: "left", 124: "right", 125: "down", 126: "up",
        115: "home", 119: "end", 36: "return", 48: "tab", 116: "pageUp", 121: "pageDown",
    ]

    /// The combo a key press makes (nil for Escape, which always cancels).
    init?(event e: NSEvent) {
        if e.keyCode == 53 { return nil }
        let f = e.modifierFlags
        if let name = Self.named[e.keyCode] {
            key = name
        } else if let c = e.charactersIgnoringModifiers?.lowercased(), !c.isEmpty {
            key = c
        } else {
            return nil
        }
        command = f.contains(.command)
        shift = f.contains(.shift)
        option = f.contains(.option)
        control = f.contains(.control)
    }

    /// Plain keys and ⌥/⇧ ones are typing in a text field; ⌘ and ⌃ ones never are.
    var typesText: Bool { !command && !control }

    var display: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        switch key {
        case "space": s += "Space"
        case "delete": s += "⌫"
        case "forwardDelete": s += "⌦"
        case "left": s += "←"
        case "right": s += "→"
        case "up": s += "↑"
        case "down": s += "↓"
        case "home": s += "Home"
        case "end": s += "End"
        case "return": s += "↩"
        case "tab": s += "⇥"
        case "pageUp": s += "Page Up"
        case "pageDown": s += "Page Down"
        default: s += key.uppercased()
        }
        return s
    }

    /// For a menu item.
    var keyboardShortcut: KeyboardShortcut? {
        let k: KeyEquivalent
        switch key {
        case "space": k = .space
        case "delete": k = .delete
        case "forwardDelete": k = .deleteForward
        case "left": k = .leftArrow
        case "right": k = .rightArrow
        case "up": k = .upArrow
        case "down": k = .downArrow
        case "home": k = .home
        case "end": k = .end
        case "return": k = .return
        case "tab": k = .tab
        case "pageUp": k = .pageUp
        case "pageDown": k = .pageDown
        default:
            guard key.count == 1, let c = key.first else { return nil }
            k = KeyEquivalent(c)
        }
        var m: EventModifiers = []
        if command { m.insert(.command) }
        if shift { m.insert(.shift) }
        if option { m.insert(.option) }
        if control { m.insert(.control) }
        return KeyboardShortcut(k, modifiers: m)
    }
}

/// Everything that has a keyboard shortcut.
enum ShortcutAction: String, CaseIterable, Identifiable, Codable {
    case new, newTimeline, open, save, saveAs, importMedia, importTimeline, export
    case closeTab, previousTab, nextTab
    case undo, redo
    case playPause, stepBack, stepForward, previousEdit, nextEdit, goToStart, goToEnd, loop, fullScreenViewer
    case selectTool, cutTool
    case split, addDissolve, detachAudio, duplicate, freezeFrame, reverse, copyProperties, pasteProperties, copyGrade, pasteGrade, delete, rippleDelete, rippleTrimStart, rippleTrimEnd, addText, revealInMedia
    case addMarker, setIn, setOut, clearInOut
    case zoomIn, zoomOut, zoomToFit, snapping, sticky, skimming, audioScrubbing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .new: ui("新建项目","New Project")
        case .newTimeline: ui("新建时间线","New Timeline")
        case .open: ui("打开…","Open…")
        case .save: ui("保存","Save")
        case .saveAs: ui("另存为…","Save As…")
        case .importMedia: ui("导入素材…","Import Media…")
        case .importTimeline: ui("导入时间线…","Import Timeline…")
        case .export: ui("导出…","Export…")
        case .closeTab: ui("关闭","Close")
        case .previousTab: ui("上一条时间线","Show Previous Tab")
        case .nextTab: ui("下一条时间线","Show Next Tab")
        case .undo: ui("撤销","Undo")
        case .redo: ui("重做","Redo")
        case .playPause: ui("播放或暂停","Play / Pause")
        case .stepBack: ui("后退一帧","Back One Frame")
        case .stepForward: ui("前进一帧","Forward One Frame")
        case .previousEdit: ui("上一个剪辑点","Previous Edit")
        case .nextEdit: ui("下一个剪辑点","Next Edit")
        case .goToStart: ui("回到开头","Go to Start")
        case .goToEnd: ui("前往结尾","Go to End")
        case .loop: ui("循环播放","Loop Playback")
        case .fullScreenViewer: ui("全屏预览","Full Screen Viewer")
        case .selectTool: ui("选择工具","Select Tool")
        case .cutTool: ui("切刀工具","Cut Tool")
        case .split: ui("在播放头分割","Split at Playhead")
        case .addDissolve: ui("添加叠化","Add Dissolve")
        case .detachAudio: ui("分离音频","Detach Audio")
        case .duplicate: ui("制作副本","Duplicate")
        case .freezeFrame: ui("定格","Freeze Frame")
        case .reverse: ui("倒放","Reverse")
        case .copyProperties: ui("复制属性","Copy Properties")
        case .pasteProperties: ui("粘贴属性","Paste Properties")
        case .copyGrade: ui("复制调色","Copy Grade")
        case .pasteGrade: ui("粘贴调色","Paste Grade")
        case .delete: ui("删除","Delete")
        case .rippleDelete: ui("波纹删除","Ripple Delete")
        case .rippleTrimStart: ui("将开头波纹修剪至播放头","Ripple Trim Start to Playhead")
        case .rippleTrimEnd: ui("将结尾波纹修剪至播放头","Ripple Trim End to Playhead")
        case .revealInMedia: ui("定位到素材","Reveal in Media")
        case .addText: ui("添加文字","Add Text")
        case .addMarker: ui("添加标记","Add Marker")
        case .setIn: ui("设置入点","Set In")
        case .setOut: ui("设置出点","Set Out")
        case .clearInOut: ui("清除入出点","Clear In and Out")
        case .zoomIn: ui("放大","Zoom In")
        case .zoomOut: ui("缩小","Zoom Out")
        case .zoomToFit: ui("缩放至适应","Zoom to Fit")
        case .snapping: ui("吸附","Snapping")
        case .sticky: ui("联动修剪","Sticky Edges")
        case .skimming: ui("掠览","Skimming")
        case .audioScrubbing: ui("音频搓动","Audio Scrubbing")
        }
    }

    enum Group: String, CaseIterable {
        case file = "File", tabs = "Tabs", edit = "Edit", playback = "Playback", tools = "Tools", clip = "Clip", mark = "Mark", view = "View"
        var title:String {
            switch self {
            case .file: ui("文件","File")
            case .tabs: ui("时间线标签","Tabs")
            case .edit: ui("编辑","Edit")
            case .playback: ui("播放","Playback")
            case .tools: ui("工具","Tools")
            case .clip: ui("片段","Clip")
            case .mark: ui("标记","Mark")
            case .view: ui("显示","View")
            }
        }
    }

    var group: Group {
        switch self {
        case .new, .open, .save, .saveAs, .importMedia, .importTimeline, .export: .file
        case .newTimeline, .closeTab, .previousTab, .nextTab: .tabs
        case .undo, .redo: .edit
        case .playPause, .stepBack, .stepForward, .previousEdit, .nextEdit, .goToStart, .goToEnd, .loop, .fullScreenViewer: .playback
        case .selectTool, .cutTool: .tools
        case .split, .addDissolve, .detachAudio, .duplicate, .freezeFrame, .reverse, .copyProperties, .pasteProperties, .copyGrade, .pasteGrade, .delete, .rippleDelete, .rippleTrimStart, .rippleTrimEnd, .addText, .revealInMedia: .clip
        case .addMarker, .setIn, .setOut, .clearInOut: .mark
        case .zoomIn, .zoomOut, .zoomToFit, .snapping, .sticky, .skimming, .audioScrubbing: .view
        }
    }

    /// Shown in a menu (which shows the first of its shortcuts).
    var inMenu: Bool {
        switch self {
        case .playPause, .stepBack, .stepForward, .previousEdit, .nextEdit, .goToStart, .goToEnd, .loop, .fullScreenViewer,
             .selectTool, .cutTool: false
        default: true
        }
    }

    var defaults: [KeyCombo] {
        switch self {
        // A new project opens in a tab of its own: ⌘T too, as for a new tab in Safari.
        case .new: [.cmd("n")]
        case .newTimeline: [.cmd("t")]
        case .open: [.cmd("o")]
        case .save: [.cmd("s")]
        case .saveAs: [.cmd("s", shift: true)]
        case .importMedia: [.cmd("i")]
        case .importTimeline: [.cmd("i", shift: true)]
        case .export: [.cmd("e")]
        case .closeTab: [.cmd("w")]
        case .previousTab: [.cmd("[", shift: true)]
        case .nextTab: [.cmd("]", shift: true)]
        case .undo: [.cmd("z")]
        case .redo: [.cmd("z", shift: true)]
        case .playPause: [KeyCombo("space")]
        case .stepBack: [KeyCombo("left")]
        case .stepForward: [KeyCombo("right")]
        case .previousEdit: [KeyCombo("up"), KeyCombo("left", shift: true)]
        case .nextEdit: [KeyCombo("down"), KeyCombo("right", shift: true)]
        case .goToStart: [KeyCombo("home")]
        case .goToEnd: [KeyCombo("end")]
        case .loop: [KeyCombo("l")]
        case .fullScreenViewer: [KeyCombo("f")]
        case .selectTool: [KeyCombo("v"), KeyCombo("a")]
        case .cutTool: [KeyCombo("c")]
        case .split: [.cmd("k")]
        case .addDissolve: [.cmd("d")]
        case .detachAudio: [.cmd("l", shift: true)]
        case .duplicate: [.cmd("d", shift: true)]
        case .freezeFrame: [KeyCombo("f", option: true)]
        case .reverse: [KeyCombo("r", option: true)]
        // As in Final Cut (Paste Attributes); Copy and Paste Grade have no shortcut unless one's set.
        case .copyProperties: [.cmd("c", option: true)]
        case .pasteProperties: [.cmd("v", option: true)]
        case .copyGrade: [.cmd("c", shift: true)]
        case .pasteGrade: [.cmd("v", shift: true)]
        case .delete: [KeyCombo("delete"), KeyCombo("forwardDelete")]
        case .rippleDelete: [KeyCombo("delete", shift: true), KeyCombo("forwardDelete", shift: true)]
        case .rippleTrimStart: [KeyCombo("q")]
        case .rippleTrimEnd: [KeyCombo("w")]
        // As in Final Cut Pro (Reveal in Browser).
        case .revealInMedia: [KeyCombo("f", shift: true)]
        // ⌃T, as in Final Cut Pro (⌘T is New).
        case .addText: [KeyCombo("t", control: true)]
        case .addMarker: [KeyCombo("m")]
        case .setIn: [KeyCombo("i")]
        case .setOut: [KeyCombo("o")]
        case .clearInOut: [KeyCombo("x", shift: true)]
        case .zoomIn: [.cmd("="), .cmd("+", shift:true), .cmd("=", shift:true), .cmd("+"), KeyCombo("="), KeyCombo("+"), KeyCombo("+", shift: true)]
        case .zoomOut: [.cmd("-"), KeyCombo("-")]
        case .zoomToFit: [.cmd("0"), KeyCombo("z", shift: true), KeyCombo("\\")]
        case .snapping: [KeyCombo("s")]
        case .sticky: [KeyCombo("r")]
        case .skimming: [KeyCombo("k")]
        case .audioScrubbing: [KeyCombo("s", shift: true)]
        }
    }
}

/// The shortcuts in use: the defaults, with the person's changes (kept in UserDefaults).
@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    private static let key = "shortcuts"

    @Published private(set) var changed: [ShortcutAction: [KeyCombo]] = [:]
    /// While Settings is recording a shortcut, no shortcut does anything.
    @Published var recording: ShortcutAction?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([String: [KeyCombo]].self, from: data) {
            for (k, v) in saved { if let a = ShortcutAction(rawValue: k) { changed[a] = v } }
        }
    }

    func combos(_ a: ShortcutAction) -> [KeyCombo] { changed[a] ?? a.defaults }
    func isChanged(_ a: ShortcutAction) -> Bool { changed[a] != nil }

    /// For the action's menu item: its first shortcut.
    func menu(_ a: ShortcutAction) -> KeyboardShortcut? {
        guard let c = combos(a).first else { return nil }
        // Space, arrows and the like stay with the editor window (KeyCommands). Delete and Ripple Delete show theirs (⌫,
        // ⇧⌫), so people can find them: typed in a text field, or in Settings or a sheet, those go to it, not the menu
        // (ContentView's key handling), so they never delete clips from there.
        if !c.command, !c.control, !c.option, c.key.count > 1, a != .delete, a != .rippleDelete { return nil }
        return c.keyboardShortcut
    }

    /// The action a combo runs, if any.
    func action(for combo: KeyCombo) -> ShortcutAction? {
        ShortcutAction.allCases.first { combos($0).contains(combo) }
    }

    /// Menu shortcuts a text field would lose to the menu (plain keys like S): these are typed instead.
    func isTypedMenuKey(_ combo: KeyCombo) -> Bool {
        combo.typesText && ShortcutAction.allCases.contains { $0.inMenu && combos($0).first == combo }
    }

    /// Gives an action one shortcut. Another action using it loses it; returns that action.
    @discardableResult
    func set(_ a: ShortcutAction, to combo: KeyCombo) -> ShortcutAction? {
        var taken: ShortcutAction?
        for other in ShortcutAction.allCases where other != a && combos(other).contains(combo) {
            changed[other] = combos(other).filter { $0 != combo }
            taken = other
        }
        changed[a] = [combo]
        save()
        return taken
    }

    func clear(_ a: ShortcutAction) {
        changed[a] = []
        save()
    }

    func reset(_ a: ShortcutAction) {
        changed[a] = nil
        save()
    }

    func resetAll() {
        changed = [:]
        save()
    }

    private func save() {
        var out: [String: [KeyCombo]] = [:]
        for (k, v) in changed { out[k.rawValue] = v }
        if out.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(out) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
