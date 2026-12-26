import AVFoundation
import SwiftUI

/// Bounded I/O for a folder drop. Hashing several long interviews concurrently
/// thrashes rotating drives and would hold up playback.
private actor TranscriptReader {
    static let shared = TranscriptReader()
    func identify(_ file: URL, audio: String, language: String) throws -> TranscriptSource {
        try TranscriptSource.identify(file,audio:audio,language:language)
    }
}

@MainActor
final class TranscriptReuseSession: ObservableObject {
    @Published private(set) var options: [UUID:[TranscriptEdition]] = [:]
    private var keys: [UUID:TranscriptSource] = [:]
    private var verified: [UUID:MediaStore.FileStamp] = [:]
    private var savedBase = Project()
    private let testArchive: TranscriptArchive?

    init(testArchive: TranscriptArchive? = nil) { self.testArchive = testArchive }

    func canRead(_ asset: MediaAsset, in p: Project) -> Bool {
        guard let expected = p.transcriptSources?[asset.id] else { return true }
        guard keys[asset.id] == expected, let stamp = verified[asset.id] else { return false }
        return stamp == MediaStore.FileStamp(asset.path)
    }

    private var initial: [UUID:TranscriptEdition] = [:]
    private var jobs: [UUID:Task<Void,Never>] = [:]
    private var publication: Task<Void,Never>?

    func reset(_ p: Project) {
        for task in jobs.values { task.cancel() }
        jobs.removeAll()
        options.removeAll()
        keys.removeAll()
        verified.removeAll()
        initial.removeAll()
        savedBase = p
    }

    func open(_ asset: MediaAsset, runtime: MediaRuntime, importing: Bool, on model: EditorModel) {
        let id = asset.id, file = URL(fileURLWithPath:asset.path), url = runtime.asset.url
        let audio = "track:\(runtime.audioRuntime(asset.audioStreamID)?.audioTrack?.trackID ?? 0):all"
        let stamp = MediaStore.FileStamp(file.path)
        let pinned = model.project.transcriptSources?[id]
        jobs[id]?.cancel()
        keys[id] = nil
        verified[id] = nil
        options[id] = nil
        initial[id] = nil
        guard runtime.audioRuntime(asset.audioStreamID) != nil else { return }
        jobs[id] = Task(priority:.utility) { [weak self, weak model, weak runtime] in
            let resolved = await Transcripts.resolve()
            let selected = Transcripts.chosenLanguage
            let language = pinned?.language ?? resolved.locale?.identifier ?? (selected.isEmpty ? Locale.current.identifier : selected)
            guard let key = try? await TranscriptReader.shared.identify(file,audio:audio,language:language),
                  !Task.isCancelled, stamp == MediaStore.FileStamp(file.path), pinned == nil || pinned == key else { return }
            await self?.publication?.value
            let found = await TranscriptArchive.shared.lookup(key)
            guard !Task.isCancelled, let self, let runtime, let model,
                  model.media.runtimes[id] === runtime, model.project.asset(id)?.path == asset.path, model.project.asset(id)?.audioStreamID == asset.audioStreamID,
                  stamp == MediaStore.FileStamp(file.path) else { return }
            self.keys[id] = key
            self.verified[id] = stamp
            let existing = TranscriptEdition(model.project,owner:id)
            // Corrections from a different project are opt-in. Only the
            // original timed words hydrate a fresh project automatically.
            var candidate = found.preferred.flatMap { draft -> TranscriptEdition? in
                guard let raw = draft.sheet.original, !raw.isEmpty else { return nil }
                return TranscriptEdition(SourceCaptions.make(raw,partial:false,preserving:nil),owner:id,breaks:nil)
            }
            if let existing, found.preferred == nil, found.alternatives.isEmpty,
               pinned == key, let named = model.fileURL, !model.isDirty {
                // Recover an absent or unreadable index from an already saved document.
                await TranscriptArchive.shared.rebuild(existing,for:key,owner:id,from:named)
                guard !Task.isCancelled, model.media.runtimes[id] === runtime else { return }
            }
            if let draft = existing ?? candidate {
                Transcripts.shared.reuse(draft,for:url,language:key.language,audioStreamID:asset.audioStreamID)
            } else if found.alternatives.isEmpty {
                // A valid old path-cache hit avoids re-recognition. The migration
                // is promoted only after the document itself has been saved.
                Transcripts.shared.validate(url,source:key,audioStreamID:asset.audioStreamID)
                if let raw = await Transcripts.shared.ready(url,limit:3600,soon:false,audioStreamID:asset.audioStreamID), !raw.isEmpty,
                   Locale(identifier:raw.language).identifier(.bcp47) == key.language {
                    candidate = await Task.detached(priority:.utility) {
                        TranscriptEdition(SourceCaptions.make(raw.words,partial:false,preserving:nil),owner:id,breaks:nil)
                    }.value
                }
            }
            while model.cutInFlight && !Task.isCancelled { try? await Task.sleep(nanoseconds:100_000_000) }
            guard !Task.isCancelled, model.media.runtimes[id] === runtime,
                  stamp == MediaStore.FileStamp(file.path), model.project.asset(id)?.path == asset.path, model.project.asset(id)?.audioStreamID == asset.audioStreamID else { return }
            if let candidate, importing, model.project.sourceCaptions?[id] == nil {
                self.initial[id] = candidate
                model.installTranscriptImport(candidate,id:id,source:key)
            }
            let current = TranscriptEdition(model.project,owner:id)
            let drafts = found.alternatives.isEmpty ? [found.preferred ?? candidate].compactMap { $0 } : found.alternatives
            self.options[id] = drafts.filter { $0 != current }
            self.jobs[id] = nil
        }
    }

    /// Called only on successful named saves, never on recovery snapshots or
    /// speculative edits. Keep saves ordered even if the app switches projects.
    func saved(_ p: Project) {
        guard !TestRuntime.silent || testArchive != nil else { return }
        let base = savedBase, previous = publication, first = initial
        // An offline edit still belongs to the original bytes that were verified
        // at import. Never bind it to a replacement mounted at the same path.
        let keys = (p.transcriptSources ?? [:]).merging(self.keys) { pinned,_ in pinned }
        savedBase = p
        guard !keys.isEmpty else { return }
        let archive = testArchive ?? TranscriptArchive.shared
        publication = Task.detached(priority:.utility) {
            await previous?.value
            for (id,key) in keys {
                guard p.asset(id) != nil, let value = TranscriptEdition(p,owner:id) else { continue }
                let parent = base.asset(id)?.audioStreamID == p.asset(id)?.audioStreamID ? TranscriptEdition(base,owner:id) ?? first[id] : first[id]
                let automatic = parent == value
                _ = try? await archive.publish(value,for:key,parent:parent,
                    origin:automatic ? "speech" : "project",automatic:automatic)
            }
        }
    }

    func waitForPublication() async { await publication?.value }

    func accept(_ value: TranscriptEdition, for id: UUID, on model: EditorModel) {
        guard let key = keys[id], options[id]?.contains(value) == true,
              !model.cutInFlight, !model.cutRecoveryPending, model.project.asset(id) != nil else { return }
        model.mutate { value.attach(to:&$0,owner:id,source:key,reviewing:true) }
        guard TranscriptEdition(model.project,owner:id) == value else { return }
        options[id] = nil
        if model.contentSession.document.assetID == id { model.refreshContent() }
        model.resolveWaitingCaptions()
    }
}

/// Reuse the existing, compact source inspector. No global switching of old
/// projects. A timeline still reviews each occurrence after source acceptance.
struct TranscriptReuseReview: View {
    let model: EditorModel
    let asset: MediaAsset
    @ObservedObject private var session: TranscriptReuseSession

    init(model: EditorModel, asset: MediaAsset) {
        self.model = model
        self.asset = asset
        session = model.transcriptReuse
    }

    var body: some View {
        let drafts = session.options[asset.id] ?? []
        if !drafts.isEmpty {
            Menu {
                ForEach(drafts.indices,id:\.self) { index in
                    let draft = drafts[index]
                    let old = model.project.sourceCaptions?[asset.id]?.cues ?? []
                    let first = draft.sheet.cues.enumerated().first { i,c in !old.indices.contains(i) || c.canonical != old[i].canonical }
                    let text = first?.element.canonical ?? ui("分行或分段已调整","Breaks changed")
                    Button("\(index+1) · \(String(text.prefix(44)))") {
                        session.accept(draft,for:asset.id,on:model)
                    }
                }
            } label: {
                Label(ui("采用其他项目的校对稿","Use corrections from another project"),systemImage:"text.badge.checkmark")
                    .font(.system(size:WorkspaceTokens.TypeSize.support,weight:.medium))
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }
}
