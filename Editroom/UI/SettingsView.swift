import AppKit
import SwiftUI

/// Keep the stored section keys compatible with existing menu deep links.
struct SettingsView: View {
    @ObservedObject var model: EditorModel

    enum Tab: String, CaseIterable, Identifiable {
        case general = "General", speech = "Speech", shortcuts = "Shortcuts", magic = "Magic", updates = "Updates"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .general: "slider.horizontal.3"
            case .speech: "waveform"
            case .shortcuts: "keyboard"
            case .magic: "sparkles"
            case .updates: "arrow.down.circle"
            }
        }
        /// The tab's name kept in UserDefaults ("general", "shortcuts", "magic", "updates").
        var key: String { rawValue.lowercased() }
        var label:String {
            switch self {
            case .general: ui("通用","General")
            case .speech: ui("语音转写","Transcription")
            case .shortcuts: ui("快捷键","Shortcuts")
            case .magic: "Agent"
            case .updates: ui("更新","Updates")
            }
        }
    }

    @AppStorage("settingsTab") private var tabKey = "general"
    @State private var hovered: Tab?
    /// A new theme rebuilds these views, so every colour is read again.
    @ObservedObject private var themes = ThemeStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var previewTab: Tab?
    private var tab: Tab { previewTab ?? Tab.allCases.first { $0.key == tabKey } ?? .general }

    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:4) {
                ForEach(Tab.allCases) { item in
                    if item == .updates { Divider().overlay(Theme.stroke).padding(8) }
                    tabButton(item)
                }
                Spacer()
                Text("Editroom").font(.system(size:WorkspaceTokens.TypeSize.support,weight:.medium))
                    .foregroundStyle(Theme.textDim).padding(.leading,12).padding(.bottom,4)
            }
            .padding(.horizontal,12).padding(.vertical,20).frame(width:172)
            .background(Theme.bg)
            Rectangle().fill(Theme.stroke).frame(width:1)
            VStack(alignment:.leading,spacing:0) {
                Text(tab.label).font(.system(size:18,weight:.semibold))
                    .foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal,24).frame(height:56)
                Divider().overlay(Theme.stroke)
                Group {
                    switch tab {
                    case .general: GeneralSettings()
                    case .speech: SpeechSettings()
                    case .shortcuts: ShortcutSettings()
                    case .magic: MagicSettings(model:model)
                    case .updates: UpdateSettings()
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }
        }
        .id(themes.look)
        .frame(width:744,height:568)
        .background(Theme.panel)
        .font(.system(size:WorkspaceTokens.TypeSize.control))
        .foregroundStyle(Theme.text)
        .navigationTitle(ui("设置","Settings"))
        .preferredColorScheme(Theme.scheme)
    }

    private func tabButton(_ item:Tab) -> some View {
        let selected = tab == item
        return Button { tabKey = item.key } label: {
            HStack(spacing:8) {
                Image(systemName:item.symbol).font(.system(size:14,weight:.medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.textDim)
                    .frame(width:20).accessibilityHidden(true)
                Text(item.label).font(.system(size:WorkspaceTokens.TypeSize.control,weight:selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.textDim)
                Spacer(minLength:0)
            }
            .padding(.horizontal,10).frame(height:36)
            .background(selected ? Theme.button : hovered == item ? Theme.hover : .clear,
                        in:RoundedRectangle(cornerRadius:6,style:.continuous))
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:hovered)
            .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:selected)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SpeechSettings: View {
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                SettingsSection(ui("本机识别","On this Mac")) { SpeechLanguageRow() }
                ZsirDoubaoSection()
                SettingsSection(ui("字幕断句","Caption phrasing")) {
                    SettingsRow(ui("自动断句","Automatic breaks"),detail:ui(
                        "根据停顿、词组和画面宽度在本机分行。识别时可另选 Codex 复核。",
                        "Pauses, phrases and frame width guide local breaks. Codex review is optional when transcribing.")) {
                        Label(ui("本机","Local"),systemImage:"macbook").font(.system(size:WorkspaceTokens.TypeSize.support))
                            .foregroundStyle(Theme.textDim).fixedSize()
                    }
                }
            }.padding(.horizontal,24).padding(.vertical,20)
        }
    }
}

private struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: WorkspaceTokens.TypeSize.support, weight:.semibold)).foregroundStyle(Theme.textDim).accessibilityAddTraits(.isHeader)
    }
}

// MARK: General

/// The themes, each shown as a small picture of the editor in its colours; how media and times are shown;
/// and whether projects save themselves.
private struct GeneralSettings: View {
    @ObservedObject var themes = ThemeStore.shared
    @AppStorage(MediaLayout.key) private var mediaLayout = MediaLayout.thumbnails
    @AppStorage(EditorModel.autosaveKey) private var autosave = true
    @AppStorage(FCPXMLExporter.enabledKey) private var fcpxmlExport = false

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(ui("外观","Theme")) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(AppTheme.allCases) { theme in
                        ThemeChoice(theme: theme, selected: themes.theme == theme) { themes.theme = theme }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            SettingsSection(ui("显示","View")) {
                SettingsRow(ui("界面语言","Interface language")) {
                    SegmentedChoice(options: [("system", ui("跟随系统","System")), ("zh", "简体中文"), ("en", "English")],
                                    selection: $themes.language)
                }
                Divider().overlay(Theme.stroke)
                SettingsRow(ui("素材","Media")) {
                    SegmentedChoice(options: MediaLayout.allCases.map { ($0, $0.name) }, selection: $mediaLayout)
                }
                Divider().overlay(Theme.stroke)
                SettingsRow(ui("时间显示","Show time as")) {
                    SegmentedChoice(options: [(TimeStyle.timecode, "00:00:05:15"), (TimeStyle.simple, "0:05.50")],
                                    selection: $themes.timeStyle, mono: true)
                }
            }
            SettingsSection(ui("项目","Projects")) {
                SettingsRow(ui("自动保存","Auto-save"), detail: autosave ? ui("编辑时会自动保存已命名的项目。","Edits to saved projects are saved automatically.")
                                                          : ui("按 ⌘S 时才会保存至项目文件。","Projects change only when you save (⌘S).")) {
                    Toggle("", isOn: $autosave)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .tint(Theme.accent)
                }
                Divider().overlay(Theme.stroke)
                SettingsRow(ui("FCPXML 时间线","FCPXML timeline"), detail: ui("可导出至 Final Cut Pro 和 DaVinci Resolve。","Export timelines to Final Cut Pro or DaVinci Resolve.")) {
                    Toggle("", isOn: $fcpxmlExport)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .tint(Theme.accent)
                }
            }
        }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        }
    }
}

/// The language what's said in clips is heard in (captions, cutting by what's said, search, AI apps): the Mac's
/// own by default, or one picked here. Languages this Mac can't hear are said, not guessed at.
private struct SpeechLanguageRow: View {
    @AppStorage(Transcripts.languageKey) private var chosen = ""
    @State private var languages: [Locale] = []
    @State private var unavailable: [String] = []

    private static func name(_ l: Locale) -> String { UIStrings.locale.localizedString(forIdentifier: l.identifier) ?? l.identifier }
    private var macLanguage: String {
        UIStrings.locale.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "") ?? ui("系统语言","your Mac's")
    }

    private var detail: String {
        var lines = [chosen.isEmpty ? ui("自动模式使用系统语言（\(macLanguage)）。","Automatic uses your Mac's language (\(macLanguage)).") : ui("本机生成字幕和搜索原话时使用此语言。","Captions and search hear speech in this language.")]
        if !unavailable.isEmpty {
            lines.append(ui("这台 Mac 暂不支持转写" + unavailable.joined(separator:"、"), "Unavailable on this Mac · " + unavailable.joined(separator:", ")))
        }
        return lines.joined(separator: " ")
    }

    var body: some View {
        SettingsRow(ui("语音语言","Speech language"), detail: detail) {
            Picker("", selection: $chosen) {
                Text(ui("自动","Automatic")).tag("")
                Divider()
                ForEach(languages, id: \.identifier) { l in Text(Self.name(l)).tag(l.identifier) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        .task {
            let supported = await Transcripts.supportedLanguages()
            languages = supported.sorted { Self.name($0).localizedCompare(Self.name($1)) == .orderedAscending }
            // The Mac's other languages that can't be heard (Vietnamese, say), so it's clear before captions are tried.
            let codes = Set(supported.compactMap { $0.language.languageCode?.identifier })
            var seen = Set<String>()
            unavailable = Locale.preferredLanguages.compactMap { id -> String? in
                guard let code = Locale(identifier: id).language.languageCode?.identifier, !codes.contains(code), seen.insert(code).inserted else { return nil }
                return UIStrings.locale.localizedString(forLanguageCode: code)
            }
        }
        .onChange(of: chosen) { _, _ in Transcripts.shared.languageChanged() }
    }
}

/// A small grey label over a rounded box of settings, like the inspector's section names.
private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel(text:title)
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
        }
    }
}

/// One setting: its name (and a line on what it does) on the left, its control on the right.
private struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.text)
                if let detail { Text(detail).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true) }
            }
            Spacer(minLength: 0)
            control.accessibilityLabel(title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

/// A segmented switch in Editroom's own greys (the system one is drawn in the system's colours).
private struct SegmentedChoice<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var mono = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { selection = value } label: {
                    Text(name)
                        .font(mono ? Theme.mono(11.5) : .system(size: WorkspaceTokens.TypeSize.support))
                        .foregroundStyle(selection == value ? Theme.text : Theme.textDim)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selection == value ? Theme.ink.opacity(0.16) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(0.06)))
        .fixedSize()
    }
}

private struct ThemeChoice: View {
    let theme: AppTheme
    let selected: Bool
    let pick: () -> Void
    @State private var hovering = false

    /// Auto: Light on the left, Dark on the right.
    @ViewBuilder private var preview: some View {
        if theme == .auto {
            ZStack {
                ThemePreview(palette: AppTheme.light.palette)
                ThemePreview(palette: AppTheme.dark.palette).mask(RightHalf())
            }
        } else {
            ThemePreview(palette: theme.palette)
        }
    }

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 7) {
                preview
                    .frame(height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : (hovering ? Theme.ink.opacity(0.25) : .clear), lineWidth: 2))
                Text(theme.name)
                    .font(.system(size: WorkspaceTokens.TypeSize.support, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.textDim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The right half of a box: Auto's Dark half.
private struct RightHalf: Shape {
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height))
    }
}

/// The editor in miniature, in a theme's colours: Media, viewer and inspector over the timeline.
private struct ThemePreview: View {
    let palette: Palette

    private func c(_ hex: UInt32, _ a: Double = 1) -> Color { Color(hex: hex, alpha: a) }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let top = h * 0.11, split = h * 0.56
            ZStack(alignment: .topLeading) {
                c(palette.bg)
                // Title bar, with the Export pill.
                c(palette.panel).frame(width: w, height: top)
                Capsule().fill(c(palette.text)).frame(width: w * 0.12, height: top * 0.5)
                    .offset(x: w * 0.84, y: top * 0.25)
                // Media, with a few items.
                c(palette.panel).frame(width: w * 0.22, height: split - top).offset(y: top)
                ForEach(0..<3) { i in
                    RoundedRectangle(cornerRadius: 1.5).fill(c(palette.video))
                        .frame(width: w * 0.08, height: h * 0.07)
                        .offset(x: w * 0.025, y: top + h * 0.06 + CGFloat(i) * h * 0.11)
                    Capsule().fill(c(palette.textDim, 0.7)).frame(width: w * 0.08, height: 2)
                        .offset(x: w * 0.12, y: top + h * 0.085 + CGFloat(i) * h * 0.11)
                }
                // The viewer: black, in every theme.
                Color.black.frame(width: w * 0.42, height: split - top - h * 0.12)
                    .offset(x: w * 0.29, y: top + h * 0.05)
                Circle().fill(c(palette.text)).frame(width: h * 0.05, height: h * 0.05)
                    .offset(x: w * 0.5 - h * 0.025, y: split - h * 0.065)
                // Inspector.
                c(palette.panel).frame(width: w * 0.22, height: split - top).offset(x: w * 0.78, y: top)
                ForEach(0..<3) { i in
                    Capsule().fill(c(palette.ink, 0.12)).frame(width: w * 0.16, height: 2)
                        .offset(x: w * 0.81, y: top + h * 0.08 + CGFloat(i) * h * 0.09)
                }
                // Timeline: ruler, lanes and clips, and the playhead.
                c(palette.panel).frame(width: w, height: h * 0.07).offset(y: split)
                ForEach(0..<3) { i in
                    c(palette.lane).frame(width: w, height: h * 0.1).offset(y: split + h * 0.09 + CGFloat(i) * h * 0.12)
                }
                ForEach(Array([(0.04, 0.2), (0.25, 0.28), (0.54, 0.16)].enumerated()), id: \.offset) { _, clip in
                    RoundedRectangle(cornerRadius: 2).fill(c(palette.video))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                        .frame(width: w * clip.1, height: h * 0.1)
                        .offset(x: w * clip.0, y: split + h * 0.09)
                    RoundedRectangle(cornerRadius: 2).fill(c(palette.audio))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                        .frame(width: w * clip.1, height: h * 0.1)
                        .offset(x: w * clip.0, y: split + h * 0.21)
                }
                RoundedRectangle(cornerRadius: 2).fill(c(palette.audio))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                    .frame(width: w * 0.66, height: h * 0.1)
                    .offset(x: w * 0.04, y: split + h * 0.33)
                c(palette.accent).frame(width: 1.5, height: h - split).offset(x: w * 0.36, y: split)
            }
        }
    }
}

// MARK: Shortcuts

/// Listens for the next key press while a shortcut is being changed.
@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published var note: String?
    private var monitor: Any?
    private var noteTimer: Timer?

    func start(_ action: ShortcutAction) {
        stop()
        ShortcutStore.shared.recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let action = ShortcutStore.shared.recording else { return e }
                // Escape cancels.
                if let combo = KeyCombo(event: e) {
                    if let taken = ShortcutStore.shared.set(action, to: combo) {
                        self.show(ui("\(combo.display) 已从「\(taken.title)」移至当前操作。","\(combo.display) was \(taken.title)'s shortcut, so \(taken.title) no longer has it."))
                    }
                }
                self.stop()
                return nil
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ShortcutStore.shared.recording = nil
    }

    private func show(_ s: String) {
        note = s
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.note = nil }
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var keys = ShortcutStore.shared
    @StateObject private var recorder = ShortcutRecorder()
    @State private var search = ""

    /// The skimming choice under Play / Pause shows with it, and for searches about skimming.
    private var showsSkim: Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return matches(.playPause) || (!q.isEmpty && ["skim", "playhead", "space"].contains { $0.hasPrefix(q) || q.hasPrefix($0) })
    }

    private func matches(_ a: ShortcutAction) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return a.title.lowercased().contains(q) || keys.combos(a).contains { $0.display.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
                    TextField(ui("搜索快捷键","Search shortcuts"), text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: WorkspaceTokens.TypeSize.control))
                        .foregroundStyle(Theme.text)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName:"xmark.circle.fill").foregroundStyle(Theme.textDim).frame(width:24,height:24)
                        }.buttonStyle(.plain).accessibilityLabel(ui("清空搜索","Clear search"))
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                .padding(.bottom, 16)
                if !showsSkim && !ShortcutAction.allCases.contains(where:matches) {
                    Text(ui("没有匹配的快捷键","No matching shortcuts")).foregroundStyle(Theme.textDim)
                        .frame(maxWidth:.infinity).padding(.vertical,32)
                }
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(ShortcutAction.Group.allCases, id: \.self) { group in
                        let actions = ShortcutAction.allCases.filter { $0.group == group && matches($0) }
                        let skim = group == .playback && showsSkim
                        if !actions.isEmpty || skim {
                            VStack(alignment: .leading, spacing: 4) {
                                SectionLabel(text: group.title).padding(.leading, 10)
                                VStack(spacing: 0) {
                                    if skim && !actions.contains(.playPause) { SkimPlayRow() }
                                    ForEach(actions) { a in
                                        ShortcutRow(action: a, keys: keys, recorder: recorder)
                                        if a == .playPause, skim { SkimPlayRow() }
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
                            }
                        }
                    }
                }
              }
              .padding(.horizontal, 24)
              .padding(.vertical, 16)
            }

            Divider().overlay(Theme.stroke)
            HStack {
                Text(recorder.note ?? (keys.recording != nil ? ui("按下新快捷键，或按 Esc 取消。","Press the new shortcut, or Esc to cancel.") : ui("单击修改快捷键，右键查看更多选项。","Click a shortcut to change it. Right-click for more.")))
                    .font(.system(size: WorkspaceTokens.TypeSize.support))
                    .foregroundStyle(recorder.note != nil ? Theme.text : Theme.textDim)
                    .lineLimit(2)
                Spacer()
                PillButton(title: ui("恢复默认","Restore Defaults"), prominent: false) {
                    recorder.stop()
                    keys.resetAll()
                }
                .disabled(keys.changed.isEmpty)
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
        }
        .onDisappear { recorder.stop() }
    }
}

/// Under Play / Pause: where space plays from while skimming.
private struct SkimPlayRow: View {
    @AppStorage(EditorModel.playFromSkimmerKey) private var fromSkimmer = true

    var body: some View {
        HStack(spacing: 8) {
            Text(ui("↳  掠览时从这里播放","↳  While skimming, play from"))
                .font(.system(size: WorkspaceTokens.TypeSize.support))
                .foregroundStyle(Theme.textDim)
            Spacer()
            SegmentedChoice(options: [(false, ui("播放头","Playhead")), (true, ui("掠览头","Skimmer"))], selection: $fromSkimmer)
        }
        .padding(.leading, 24)
        .padding(.trailing, 12)
        .frame(height: 34)
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    @ObservedObject var keys: ShortcutStore
    @ObservedObject var recorder: ShortcutRecorder
    @State private var hovering = false

    private var recording: Bool { keys.recording == action }

    var body: some View {
        HStack(spacing: 8) {
            Text(action.title)
                .font(.system(size: WorkspaceTokens.TypeSize.control))
                .foregroundStyle(Theme.text)
            if keys.isChanged(action) {
                Circle().fill(Theme.accent).frame(width: 5, height: 5).help(ui("已自定义","Changed from the default"))
            }
            Spacer()
            if recording {
                Text(ui("按下快捷键…","Press keys…"))
                    .font(.system(size: WorkspaceTokens.TypeSize.support, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Capsule().fill(Theme.accent.opacity(0.25)))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.8)))
            } else if keys.combos(action).isEmpty {
                Text(ui("未设置","None")).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textFaint)
            } else {
                HStack(spacing: 4) {
                    ForEach(keys.combos(action), id: \.self) { KeyCap(text: $0.display) }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering || recording ? 0.05 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { recording ? recorder.stop() : recorder.start(action) }
        .contextMenu {
            Button(ui("修改快捷键","Change Shortcut")) { recorder.start(action) }
            Button(ui("移除快捷键","Remove Shortcut")) { keys.clear(action) }
                .disabled(keys.combos(action).isEmpty)
            Button(ui("恢复默认设置","Restore Default")+" (\(action.defaults.map(\.display).joined(separator: ", ")))") { keys.reset(action) }
                .disabled(!keys.isChanged(action))
        }
    }
}

private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.ink.opacity(0.1)))
    }
}

// MARK: Magic

private struct MagicSettings: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var server = MCPServer.shared
    @ObservedObject var connect = AgentConnect.shared
    @AppStorage("magicEnabled") private var magicEnabled = true


    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: ui("编辑器","Editor"))
                    ToggleRow(title:ui("在剪辑窗口显示 Agent","Show Agent in the editor"),
                        note:ui("使用本机 Codex CLI 选段、剪辑和处理字幕。","Use Codex CLI on this Mac to select clips, edit and create captions."),
                        isOn:$magicEnabled)
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: ui("从其他应用剪辑","Editing from other apps"))
                    ToggleRow(title: ui("允许本机 AI 应用剪辑","Let AI apps edit in Editroom"),
                              note: server.enabled
                                ? ui("已连接的本机应用可以直接修改时间线，修改可检查、可撤销。","Connected apps on this Mac can edit directly. Review and undo their changes in the timeline.")
                                : ui("已关闭外部剪辑。内置 Agent 仍可使用。","External editing is off. The built-in Agent stays available."),
                              isOn: $server.enabled)
                    VStack(spacing:0) {
                        ForEach(MagicAgent.Tab.allCases.filter { $0.kind != nil },id:\.self) { tab in
                            AIRow(tab:tab,connect:connect)
                        }
                    }.background(Theme.field,in:RoundedRectangle(cornerRadius:9))
                    OwnAgentRow(enabled: server.enabled)
                    if let problem = server.problem, server.enabled {
                        Text(problem).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.accentLabel)
                    }
                    // Only agents that have done something in the last minute.
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        let active = server.clients.values.filter { context.date.timeIntervalSince($0.lastSeen) < 60 }
                        if !active.isEmpty {
                            HStack(spacing: 10) {
                                Text(ui("正在工作","Working now:")).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                                ForEach(active.sorted { $0.lastSeen > $1.lastSeen }) { c in
                                    HStack(spacing: 5) {
                                        Circle().fill(Color(nsColor: MCPTools.color(for: c.name))).frame(width: 7, height: 7)
                                        Text(c.name).font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium)).foregroundStyle(Theme.text)
                                    }
                                }
                            }
                        }
                    }
                }

                ZsirBridgeSection(server: server)
            }
          }
          .padding(.horizontal, 24)
          .padding(.vertical, 16)
        }
        .onAppear {
            guard !TestRuntime.silent else { return }
            connect.followMove(fromSettings:true)
            connect.refresh()
        }
        .onChange(of:server.running) { _, running in
            if running && !TestRuntime.silent {
                connect.followMove(fromSettings:true)
                connect.refresh()
            }
        }
        // Back from Claude or ChatGPT: see what changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !TestRuntime.silent { connect.refresh() }
        }
    }
}

/// A small, non-invasive status entry for zsir-editroom. It reflects the existing local MCP server and
/// gives the user the address needed by the headless bridge without changing the editor layout.
private struct ZsirBridgeSection: View {
    @ObservedObject var server: MCPServer
    @State private var copied = false

    private func statusText(at now: Date) -> String {
        if !server.enabled { return ui("MCP 已关闭","MCP disabled") }
        if !server.running { return server.problem != nil ? ui("MCP 不可用","MCP unavailable") : ui("MCP 正在启动…","MCP starting…") }
        let active = server.clients.values.filter { now.timeIntervalSince($0.lastSeen) < 60 }
        if active.count == 1 { return ui("MCP 已连接 1 个客户端","MCP connected · 1 client") }
        if active.count > 1 { return ui("MCP 已连接 \(active.count) 个客户端","MCP connected · \(active.count) clients") }
        return ui("MCP 就绪，等待连接","MCP ready · waiting for an Agent")
    }

    private var statusColor: Color {
        if !server.enabled { return Theme.textFaint }
        if server.problem != nil { return Theme.accentLabel }
        if server.running { return Theme.textDim }
        return Theme.review
    }

    private var endpoint: String { server.localEndpoint ?? MCPServer.endpoint }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: ui("连接详情","Connection details"))
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        HStack(spacing: 7) {
                            Circle().fill(statusColor).frame(width: 7, height: 7)
                            Text(statusText(at: context.date))
                                .font(.system(size: WorkspaceTokens.TypeSize.control, weight: .semibold))
                                .foregroundStyle(Theme.text)
                        }
                    }
                    Text(ui("其他应用可通过本机 MCP 连接剪辑时间线。","Local MCP bridge for the zsir-editroom timeline handoff."))
                        .font(.system(size: WorkspaceTokens.TypeSize.support))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(endpoint)
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.textFaint)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 10)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(endpoint, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    ZStack {
                        Text(ui("复制地址","Copy address")).hidden()
                        Text(copied ? ui("已复制","Copied") : ui("复制地址","Copy address"))
                    }
                }
                .controlSize(.small)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
        }
    }
}

/// Shared by Settings and the inline recognition sheet. Never prefill saved credentials.
struct ZsirDoubaoSection: View {
    var onConnected:(()->Void)? = nil
    @State private var showStorage = false
    @State private var key = ""
    @State private var configured = false
    @State private var uploadEndpoint = ""
    @State private var uploadResponseKey = DoubaoUploadSettings.defaultResponseURLKey
    @State private var uploadToken = ""
    @State private var uploadTokenConfigured = false
    @State private var pendingCleanup = false
    @State private var checkingCleanup = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if onConnected == nil { SectionLabel(text:ui("豆包识别","Doubao")) }
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text(ui("API 密钥","Speech API key")).fontWeight(.medium)
                    Spacer()
                    Label(configured ? ui("已保存","Saved") : ui("未设置","Not set"),
                          systemImage:configured ? "checkmark.circle" : "circle.dashed")
                        .foregroundStyle(Theme.textDim).font(.system(size:WorkspaceTokens.TypeSize.support))
                }
                HStack(spacing:8) {
                    SecureField(configured ? ui("输入新密钥以替换","Enter a replacement key") : ui("粘贴豆包语音密钥","Paste your Doubao Speech API key"),text:$key)
                        .textFieldStyle(.plain).padding(.horizontal,10).frame(height:32)
                        .background(Theme.bg,in:RoundedRectangle(cornerRadius:8))
                        .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(Theme.stroke))
                        .accessibilityLabel(ui("豆包语音密钥","Doubao Speech API key"))
                        .onSubmit { if !key.isEmpty { save() } }
                    PillButton(title:configured ? ui("替换","Replace") : ui("保存","Save"),prominent:true) { save() }
                        .disabled(key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
                Text(ui("仅在选择豆包时发送音频。密钥以明文保存在当前用户的本机配置中，不随项目分享。",
                        "Only Doubao transcription sends audio to Doubao. The key is stored as plain text in your local user settings, outside projects."))
                    .font(.system(size:WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal:false,vertical:true)
                if configured {
                    Button(ui("移除密钥","Remove key")) { remove() }.controlSize(.small)
                }
                if onConnected == nil {
                    Divider().overlay(Theme.stroke)
                    DisclosureGroup(ui("高级设置 · 自有音频存储","Advanced · Your audio storage"),isExpanded:$showStorage) {
                        storageSettings.padding(.top,6)
                    }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
                }
                if pendingCleanup && onConnected == nil {
                    HStack {
                        Text(ui("还有临时音频尚未确认删除。","Some temporary audio still needs deletion confirmation."))
                            .fixedSize(horizontal:false,vertical:true)
                        Spacer()
                        Button(ui("重试清理","Retry cleanup")) {
                            checkingCleanup = true
                            Task {
                                let done = await DoubaoHTTPSUploadBridge.resumeCleanup()
                                pendingCleanup = !done
                                checkingCleanup = false
                                message = done ? ui("已核验临时音频删除结果。","Temporary audio deletion verified.") :
                                    ui("尚有录音在处理中或待核验，请稍后重试。","An upload is active or awaiting verification. Retry later.")
                            }
                        }.controlSize(.small).disabled(checkingCleanup)
                    }
                }
                if let message { Text(message).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true) }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius:10, style:.continuous).strokeBorder(Theme.stroke))
        }
        .onAppear {
            configured = doubaoAPIKeyStore.configured()
            uploadEndpoint = UserDefaults.standard.string(forKey: DoubaoUploadSettings.endpointKey) ?? ""
            uploadResponseKey = DoubaoUploadSettings.responseURLKeyPath
            uploadTokenConfigured = doubaoUploadTokenStore.configured()
            pendingCleanup = DoubaoHTTPSUploadBridge.hasPending()
        }
    }

    private var storageSettings:some View {
        VStack(alignment:.leading,spacing:9) {
            Text(ui("自有存储须支持删除并核验临时音频。令牌以明文保存在本机。","Storage must support verified audio deletion. Tokens are stored locally as plain text."))
                .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
            TextField(ui("存储地址（https://）","Storage address (https://)"),text:$uploadEndpoint)
            TextField(ui("音频链接字段（默认 url）","Audio link field (default url)"),text:$uploadResponseKey)
            HStack(spacing:8) {
                SecureField(uploadTokenConfigured ? ui("输入新令牌以替换","Replace saved token") : ui("访问令牌（选填）","Access token (optional)"),text:$uploadToken)
                if uploadTokenConfigured { Button(ui("移除令牌","Remove token")) { removeBridgeToken() }.controlSize(.small).disabled(pendingCleanup) }
            }
            HStack(spacing:8) {
                Button(ui("保存设置","Save settings")) { saveBridge() }
                    .disabled(uploadEndpoint.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ||
                              (pendingCleanup && uploadEndpoint != DoubaoUploadSettings.endpoint?.absoluteString))
                if DoubaoUploadSettings.endpoint != nil {
                    Button(ui("移除存储","Remove storage")) { removeBridge() }.disabled(pendingCleanup)
                }
            }.controlSize(.small)
        }.textFieldStyle(.roundedBorder)
    }

    private func save() {
        do {
            try doubaoAPIKeyStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines))
            key = ""
            configured = true
            message = ui("密钥已保存。","Key saved.")
            onConnected?()
        } catch {
            message = error.localizedDescription
        }
    }

    private func remove() {
        do { try doubaoAPIKeyStore.remove() } catch { message = error.localizedDescription; return }
        key = ""
        configured = false
        message = ui("已移除本机密钥。","Local key removed.")
    }

    private func saveBridge() {
        do {
            let address = uploadEndpoint.trimmingCharacters(in:.whitespacesAndNewlines)
            if uploadTokenConfigured && address != (DoubaoUploadSettings.endpoint?.absoluteString ?? "") {
                message = ui("更换存储地址前，请先移除原令牌。","Remove the old token before changing storage addresses.")
                return
            }
            try DoubaoUploadSettings.setEndpoint(address)
            DoubaoUploadSettings.setResponseURLKey(uploadResponseKey)
            let token = uploadToken.trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                try doubaoUploadTokenStore.save(token)
                uploadToken = ""
                uploadTokenConfigured = true
            }
            pendingCleanup = DoubaoHTTPSUploadBridge.hasPending()
            message = ui("已保存音频存储设置。","Audio storage settings saved.")
        } catch {
            message = error.localizedDescription
        }
    }

    private func removeBridgeToken() {
        do { try doubaoUploadTokenStore.remove() } catch { message = error.localizedDescription; return }
        uploadToken = ""
        uploadTokenConfigured = false
        message = ui("已移除存储服务的访问令牌。","Storage access token removed.")
    }

    private func removeBridge() {
        do {
            try DoubaoUploadSettings.setEndpoint("")
            DoubaoUploadSettings.setResponseURLKey("")
            uploadEndpoint = ""
            uploadResponseKey = DoubaoUploadSettings.defaultResponseURLKey
            pendingCleanup = false
            message = ui("已移除音频存储设置。","Audio storage settings removed.")
        } catch {
            message = error.localizedDescription
        }
    }
}

/// For AI apps without a Connect button: one prompt to paste into them, which they follow to connect and start.
private struct OwnAgentRow: View {
    let enabled: Bool
    @State private var copied = false

    private var prompt: String {
        let launcher = Bundle.main.executablePath ?? "/Applications/zsir-editroom.app/Contents/MacOS/zsir-editroom"
        return """
        Connect to zsir-editroom, the video editor on my Mac, and edit only through its MCP tools (never screenshots or clicks). \
        Its MCP server runs as the command "\(launcher)" with the argument --mcp (stdio; it opens zsir-editroom when needed), \
        or at \(MCPServer.endpoint) (Streamable HTTP) while zsir-editroom is open. Add it to your MCP settings as "zsir-editroom" \
        (or use the entry if it's already there). Until its tools appear in a new session, call the address directly. \
        Then call get_project and list_media, and follow the instructions zsir-editroom sends when you connect.
        """
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ui("连接其他 AI 应用","Connect another AI app")).font(.system(size: WorkspaceTokens.TypeSize.control, weight: .semibold)).foregroundStyle(Theme.text)
                Text(ui("复制以下提示词，粘贴到你的 AI 应用即可指导它连接并开始剪辑。","Using a different AI app? Copy this prompt and paste it in, and it connects itself and can start editing."))
                    .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                // Always as wide as "Copy Prompt", so the note beside it doesn't rewrap when it says "Copied".
                ZStack {
                    Text(ui("复制提示词","Copy Prompt")).hidden()
                    Text(copied ? ui("已复制","Copied") : ui("复制提示词","Copy Prompt"))
                }
            }
            .controlSize(.small)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

private struct ToggleRow: View {
    let title: String
    let note: String
    @Binding var isOn: Bool
    /// In its own box; false when it shares one with other rows.
    var boxed = true

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: WorkspaceTokens.TypeSize.control, weight: .semibold)).foregroundStyle(Theme.text)
                Text(note)
                    .font(.system(size: WorkspaceTokens.TypeSize.support))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                // Small, like the rest of Editroom's controls (the standard switch looks oversized here).
                .controlSize(.small)
                .tint(Theme.accent)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(boxed ? Theme.field : .clear))
    }
}

/// An AI (or Local): whether it's connected, said by its name with a link to change it, and whether the Magic
/// button shows it. Shown and not yet connected, its tab in the Magic button walks through connecting.
private struct AIRow: View {
    let tab: MagicAgent.Tab
    @ObservedObject var connect: AgentConnect

    private var state: AgentConnect.State {
        guard let kind = tab.kind else { return .connected }
        // Claude through the Claude app or Claude Code: connected either way.
        if kind == .claude, connect.states[.claudeCode] == .connected, connect.states[.claude] != .connected,
           connect.states[.claude] != .waiting { return .connected }
        return connect.states[kind.app] ?? .ready
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let kind = tab.kind {
                    AppLogo(kind: kind, size: 32).opacity(state == .missing ? 0.5 : 1)
                } else {
                    Image(systemName: "apple.logo").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.well))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tab.name).font(.system(size: WorkspaceTokens.TypeSize.control, weight: .semibold)).foregroundStyle(Theme.text)
                    if tab.kind != nil { badge }
                }
                detail
            }
            Spacer(minLength: 12)

        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    /// Connected: a green dot. Otherwise a quiet word or two.
    @ViewBuilder private var badge: some View {
        if state == .connected {
            Circle().fill(Theme.textDim).frame(width: 7, height: 7).help(ui("已连接","Connected"))
        } else {
            Text(state == .missing ? ui("尚未安装","Not on this Mac") : ui("未连接","Not connected"))
                .font(.system(size: WorkspaceTokens.TypeSize.micro, weight: .semibold))
                .foregroundStyle(Theme.textDim)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.ink.opacity(0.07)))
        }
    }

    /// What it goes through, and the one thing to do about its connection, as a link.
    @ViewBuilder private var detail: some View {
        if let kind = tab.kind {
            let via = kind == .claude ? ui("Claude 应用","the Claude app") : kind == .gemini ? "Antigravity" : ui("ChatGPT 应用","the ChatGPT app")
            HStack(spacing: 4) {
                switch state {
                case .missing:
                    link(ui("获取 \(kind.app.title)","Get the \(kind.app.title) app")) { if let url = kind.app.download { NSWorkspace.shared.open(url) } }
                case .working:
                    note(ui("请稍候…","One moment…"))
                case .waiting:
                    note(ui("请在 Claude 中点安装 ·","Click Install in the Claude app to finish ·"))
                    link(ui("取消","Cancel")) { connect.cancelWaiting() }
                case .failed(let why):
                    Text(why).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.accentLabel).lineLimit(2)
                    link(ui("重试","Try again")) { connect.connect(kind.app) }
                case .connected:
                    note(ui("经 \(via) ·","Through \(via) ·"))
                    link(ui("断开","Disconnect")) { connect.disconnect(kind == .claude && connect.states[.claude] != .connected ? .claudeCode : kind.app) }
                case .ready:
                    note(ui("通过 \(via) 连接","Via \(via)"))
                    link(ui("连接","Connect")) {
                        // Connecting an app means letting AI apps in.
                        if !MCPServer.shared.enabled { MCPServer.shared.enabled = true }
                        connect.connect(kind.app)
                    }
                }
            }
        } else {
            note(ui("本机 Apple 智能","Apple Intelligence, on this Mac"))
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).lineLimit(1)
    }

    private func link(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium)).foregroundStyle(Theme.text).underline()
        }
        .buttonStyle(.plain)
    }
}

// MARK: Updates

/// Which version this is, and checking for new ones (Updates).
private struct UpdateSettings: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ui("开发版","Development") }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }
    @ObservedObject private var updates = Updates.shared
    private var checked: String {
        guard let d = updates.lastCheck else { return ui("从未","Never") }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSection(ui("软件更新","Software Update")) {
                    SettingsRow(ui("当前版本","Installed version"),detail:updates.running ? ui("上次检查  ","Last checked  ")+checked : ui("开发版不支持自动更新。","Automatic updates are unavailable for this build.")) {
                        Text("\(version) (\(build))").font(Theme.mono(12)).textSelection(.enabled)
                    }
                    if updates.running {
                        Divider().overlay(Theme.stroke)
                        SettingsRow(ui("自动检查更新","Automatically check for updates")) {
                            Toggle("",isOn:Binding(get:{ updates.automatic },set:{ updates.automatic = $0 }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Theme.accent)
                        }
                        SettingsRow(ui("手动检查","Manual check")) {
                            PillButton(title:ui("检查更新…","Check for Updates…"),prominent:true) { updates.check() }.disabled(!updates.canCheck)
                        }
                    }
                }
                SettingsSection(ui("更新说明","Release Notes")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(ui("每次安装前会显示更新内容。全部版本说明可在 GitHub 查看。","Each update lists what's new before you install it. Every version's notes are on GitHub."))
                            .font(.system(size: WorkspaceTokens.TypeSize.support))
                            .foregroundStyle(Theme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                        PillButton(title: ui("在 GitHub 查看版本","View GitHub Releases"), prominent: false) {
                            NSWorkspace.shared.open(URL(string: "https://github.com/billzhuang6569/zsir-editroom/releases")!)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(14)
                }
            }
          }
          .padding(.horizontal, 24)
          .padding(.vertical, 16)
        }
    }

}
