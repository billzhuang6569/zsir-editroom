import SwiftUI
import AppKit

@MainActor
enum LibraryPrompt {
    static func name(_ title: String, value: String) -> String? {
        let dialog = EditroomAlert()
        dialog.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 264, height: 25)
        dialog.accessoryView = field
        dialog.window.initialFirstResponder = field
        dialog.addButton(withTitle: ui("确定","OK"))
        dialog.addButton(withTitle: ui("取消","Cancel"))
        guard dialog.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// The toolbar uses icon-only mode. Keep the editable title out of the menu's
/// Label so AppKit never substitutes a lone icon for the project name.
struct ProjectMenu: View {
    @ObservedObject var workspace: Workspace
    let compact: Bool
    @State private var editing = false
    @State private var hovering = false
    private func edit() { editing = true }

    var body: some View {
        let model = workspace.active
        HStack(spacing: 0) {
            if editing {
                ToolbarNameField(name: model.title, label: ui("项目名称","Project name")) { value in
                    editing = false
                    guard let name = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !name.isEmpty, name != model.title else { return }
                    model.nameLibrary(name)
                }
            } else {
                Button(action: edit) {
                    HStack(spacing: 5) {
                        if !compact {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(Theme.textDim).accessibilityHidden(true)
                        }
                        Text(model.title)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    .padding(.horizontal, 3)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                    .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(ui("\(model.title) · 单击修改项目名称","\(model.title) · Click to rename the project"))
                .accessibilityLabel(ui("项目名称，\(model.title)","Project name, \(model.title)"))
            }
            Menu {
                Button(ui("重命名项目…","Rename Project…"), action: edit)
                Button(ui("新建时间线","New Timeline")) { workspace.newTab() }
                Divider()
                Section(ui("项目中的时间线","Project Timelines")) {
                    ForEach(model.book.timelines, id: \.slot) { item in
                        Button { workspace.select(item) } label: {
                            Label(item.title, systemImage: item.closed ? "plus.rectangle" :
                                    (model.book.current.slot == item.slot ? "checkmark" : "film"))
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 20)
            .help(ui("项目菜单 · 新建或重新打开时间线","Project menu · Create or reopen a timeline"))
            .accessibilityLabel(ui("项目菜单","Project menu"))
        }
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Theme.text)
    }
}

struct ToolbarNameField: View {
    let name: String
    let label: String
    let finish: (String?) -> Void

    var body: some View {
        NativeNameField(name: name, label: label, finish: finish)
            .padding(.horizontal, 5).frame(height: 24)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent))
    }
}

/// A hosted NSToolbar item sits outside the editor's SwiftUI focus scope.
/// Ask its own window for the field editor after the click has finished.
private struct NativeNameField: NSViewRepresentable {
    let name: String
    let label: String
    let finish: (String?) -> Void

    func makeNSView(context: Context) -> Field {
        let field = Field(string: name)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 12.5, weight: .semibold)
        field.textColor = Theme.NS.text
        field.setAccessibilityLabel(label)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.finish = finish
        return field
    }

    func updateNSView(_ field: Field, context: Context) {}

    final class Field: NSTextField, NSTextFieldDelegate {
        var finish: ((String?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, self.finish != nil else { return }
                // selectText acquires the field editor itself. Requesting first responder
                // a second time would end the first editing session.
                self.selectText(nil)
                self.delegate = self
                if CommandLine.arguments.contains("--toolbar-check") {
                    SelfTest.log("TOOLBAR title selected \(self.currentEditor()?.selectedRange.length ?? 0) key \(window.isKeyWindow)")
                }
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            let callback = finish
            finish = nil
            window?.makeFirstResponder(nil)
            callback?(nil)
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if CommandLine.arguments.contains("--toolbar-check") {
                SelfTest.log("TOOLBAR title editing ended")
            }
            let callback = finish
            finish = nil
            callback?(stringValue)
        }
    }
}
