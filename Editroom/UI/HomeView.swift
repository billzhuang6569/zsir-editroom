import SwiftUI
import AppKit

/// A project browser that lives in the editor window. It intentionally stays small for the first
/// slice so the Tan Cut：探咔 workspace remains the primary interaction surface.
struct HomeView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var themes = ThemeStore.shared

    var projectCount: Int { projects.count }

    private var projects: [HomeProject] {
        var result: [HomeProject] = []
        var seen = Set<String>()

        for model in workspace.projects {
            let file = model.openPath.map { URL(fileURLWithPath: $0) }
            let url = file ?? model.pendingRecovery
            if url == nil && (model.needsRestore || model.isBlank) { continue }
            if let file, !seen.insert(file.standardizedFileURL.path).inserted { continue }
            result.append(HomeProject(url: url, model: model))
        }
        if CommandLine.arguments.contains("--selftest") { return result }
        let paths = UserDefaults.standard.stringArray(forKey: "roomCatalog") ?? []
        let known = NSDocumentController.shared.recentDocumentURLs + paths.reversed().map { URL(fileURLWithPath: $0) }
        for url in known where EditorModel.isProjectFile(url) && FileManager.default.fileExists(atPath: url.path) {
            if seen.insert(url.standardizedFileURL.path).inserted {
                result.append(HomeProject(url: url, model: nil))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(ui("项目","Project"))
                        .font(.system(size: WorkspaceTokens.TypeSize.title, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(ui("每个项目内的时间线共享素材和事件。","Timelines in a project share media and events."))
                        .font(.system(size: WorkspaceTokens.TypeSize.control))
                        .foregroundStyle(Theme.textDim)
                }
                Spacer()
                HStack(spacing: 8) {
                    if !workspace.active.isBlank {
                        Button {
                            workspace.showEditor()
                        } label: {
                            Label(ui("返回剪辑","Back to Editor"), systemImage: "arrow.left")
                        }
                        .buttonStyle(HomeButtonStyle(prominent: false))
                    }
                    Button {
                        workspace.newProject()
                    } label: {
                        Label(ui("新建项目","New Project"), systemImage: "plus")
                    }
                    .buttonStyle(HomeButtonStyle(prominent: true))
                    Button {
                        workspace.active.openProject()
                    } label: {
                        Label(ui("打开…","Open…"), systemImage: "folder")
                    }
                    .buttonStyle(HomeButtonStyle(prominent: false))
                }
            }
            .padding(.bottom, 22)

            if projects.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 330), spacing: 14)], spacing: 14) {
                        ForEach(projects) { project in
                            HomeProjectCard(project: project) {
                                if let model = project.model { workspace.activate(model) }
                                else if let url = project.url { workspace.open(url) }
                            }
                        }
                    }
                    .padding(.bottom, 22)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 34)
        .padding(.top, 34)
        .background(Theme.bg)
        .id(themes.look)
        .preferredColorScheme(Theme.scheme)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.stack")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.textFaint)
            Text(ui("暂无项目","No projects yet"))
                .font(.system(size: WorkspaceTokens.TypeSize.reading, weight: .medium))
                .foregroundStyle(Theme.textDim)
            Text(ui("新建项目或打开 .room 文件。","Create a project or open a .room file."))
                .font(.system(size: WorkspaceTokens.TypeSize.support))
                .foregroundStyle(Theme.textFaint)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 100)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.stroke))
    }
}

private struct HomeProject: Identifiable {
    let url: URL?
    let model: EditorModel?
    var id: String { model.map { "slot:" + $0.slot } ?? url?.standardizedFileURL.path ?? "" }
}

private struct HomeProjectCard: View {
    let project: HomeProject
    let open: () -> Void
    @State private var hovering = false
    @State private var disk: Summary?
    @State private var failed = false
    private struct Summary: Sendable {
        let title: String
        let detail: String
        let names: [String]
        nonisolated init(_ p: Project, _ library: LibraryBook?, fallback: String) {
            title = library?.name ?? p.exportName ?? fallback
            let entries = library?.timelines ?? []
            detail = ui("\(max(1, entries.count)) 条时间线  ·  \(p.assets.count) 个素材  ·  \(library?.events.count ?? 0) 个事件","Timelines \(max(1, entries.count))  ·  Media \(p.assets.count)  ·  Events \(library?.events.count ?? 0)")
            names = entries.isEmpty ? [ui("时间线 1","Timeline 1")] : entries.prefix(3).map(\.title)
        }
    }
    private var summary: Summary? {
        if let model = project.model, !model.needsRestore {
            return Summary(model.project, model.book, fallback: model.title)
        }
        return disk
    }
    @MainActor private var location: String {
        if let path = project.model?.openPath { return path }
        if project.model == nil { return project.url?.path ?? "" }
        let url = project.url ?? project.model?.recoveryURL
        if let date = try? url?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            return ui("本机恢复 · ","Recovered · ") + date.formatted(date: .abbreviated, time: .shortened)
        }
        return ui("本机自动恢复","Recovered on this Mac")
    }
    private var fallback: String { project.url?.deletingPathExtension().lastPathComponent ?? ui("未命名","Untitled") }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.raised)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array((summary?.names ?? []).enumerated()), id: \.offset) { _, name in
                            Label(name, systemImage: "film").lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium)).foregroundStyle(Theme.textDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(14)
                    if let model = project.model {
                        Text(model.openPath == nil ? ui("未另存","Unsaved") : ui("已打开","Open"))
                            .font(.system(size: 9, weight: .bold))
                            .kerning(0.8)
                            .foregroundStyle(Theme.onText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Theme.text))
                            .padding(10)
                    }
                }
                .frame(height: 126)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))

                VStack(alignment: .leading, spacing: 5) {
                    Text(summary?.title ?? fallback)
                        .font(.system(size: WorkspaceTokens.TypeSize.control, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(summary?.detail ?? (failed ? ui("无法读取项目，请检查文件位置","Cannot open this project. Check the file location.") : ui("正在读取项目…","Opening project…")))
                        .font(Theme.mono(10.5))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                    Text(location)
                        .font(.system(size: WorkspaceTokens.TypeSize.micro))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.top, 10)
                .padding(.horizontal, 2)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Theme.ink.opacity(hovering ? 0.22 : 0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .task(id: project.url) {
            guard summary == nil, let url = project.url else { return }
            disk = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: url),
                      let d = try? JSONDecoder().decode(SavedDocument.self, from: data) else { return nil as Summary? }
                return Summary(d.project, d.library, fallback: url.deletingPathExtension().lastPathComponent)
            }.value
            failed = disk == nil
        }
        .onHover { hovering = $0 }
        .animation(WorkspaceMotion.control(hovering), value: hovering)
        .help(ui("打开项目","Open Project"))
    }
}

private struct HomeButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium))
            .foregroundStyle(prominent ? Theme.onText : Theme.text)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(prominent ? Theme.text : Theme.raised.opacity(configuration.isPressed ? 0.8 : 1)))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.stroke))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}
