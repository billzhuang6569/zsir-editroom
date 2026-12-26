import SwiftUI

/// The menu shows its write scope before a track is chosen. Audition is a
/// separate action and does not affect the selection or undo history.
struct AudioStreamMenu: View {
    let model: EditorModel
    @ObservedObject private var browser: SourceBrowser
    let asset: MediaAsset
    let occurrences: [Clip]?
    let compact: Bool
    @State private var message: String?

    init(model: EditorModel, asset: MediaAsset, occurrences: [Clip]? = nil, compact: Bool = false) {
        self.model = model
        self.browser = model.browser
        self.asset = asset
        self.occurrences = occurrences
        self.compact = compact
    }

    private var scope: String {
        if occurrences != nil {
            let count = editableIDs.count
            return count == 0
                ? ui("所选片段已锁定","Selected clips are locked")
                : ui("更改所选的 \(count) 个音频片段","Change \(count) selected audio clips")
        }
        return ui("用于素材预览和新入轨片段","Use in source preview and future clips")
    }
    private var editableIDs: Set<UUID> {
        Set((occurrences ?? []).filter(model.audioOccurrenceIsEditable).map(\.id))
    }

    var body: some View {
        if let runtime = model.media.runtimes[asset.id] {
            let streams = runtime.audioStreams
            let ids = occurrences.map { $0.map(\.audioStreamID) } ?? [asset.audioStreamID]
            let activeIDs = Set(ids.map { runtime.audioRuntime($0)?.audioTrack?.trackID })
            let missing = activeIDs.contains(nil) && (asset.hasAudio || ids.contains(where: { $0 != nil }) || occurrences != nil)
            let current = activeIDs.count == 1 ? activeIDs.first.flatMap { $0 } : nil
            let auditioning = browser.auditionAssetID == asset.id && browser.auditionStreamID != nil
            if streams.count > 1 || missing {
                let currentText = current.flatMap { id in streams.firstIndex { $0.id == id } }
                    .map { title(streams[$0], index: $0) }
                    ?? (missing ? ui("音轨不可用","Audio stream unavailable") : ui("多种音轨","Mixed audio streams"))
                let summary = ui("音轨","Audio stream") + " · " + currentText
                let targets = editableIDs
                Menu {
                    Text(scope)
                    if let message { Text(message) }
                    if let occurrences, occurrences.contains(where: { $0.captioned == true || $0.captionDubs != nil }) {
                        Text(ui("保留已有字幕","Keep existing captions"))
                    }
                    if missing {
                        Text(ui("所选音轨已丢失，请选择可用音轨。","The saved audio stream is missing. Choose an available stream."))
                    }
                    if !streams.isEmpty { Divider() }
                    ForEach(Array(streams.enumerated()), id: \.element.id) { index, stream in
                        Button {
                            let success = occurrences == nil
                                ? model.setSourceAudioStream(stream.id, assetID: asset.id)
                                : model.setSelectedAudioStream(stream.id, assetID: asset.id, expectedClips: targets)
                            message = success ? nil : ui("无法切换，请检查选择、锁定和音轨覆盖范围。",
                                                       "Unable to switch. Check the selection, locks, and stream coverage.")
                        } label: {
                            if current == stream.id {
                                Label(title(stream, index: index), systemImage: "checkmark")
                            } else {
                                Text(title(stream, index: index))
                            }
                        }
                        .disabled(!model.canChangeAudioStream || (occurrences != nil && targets.isEmpty))
                    }
                    if !streams.isEmpty {
                        Divider()
                        Menu(ui("试听 3 秒","Audition 3 seconds")) {
                            ForEach(Array(streams.enumerated()), id: \.element.id) { index, stream in
                                Button(title(stream, index: index)) {
                                    let range = auditionRange()
                                    let ok = model.browser.audition(model, asset: asset, streamID: stream.id, range: range)
                                    message = ok ? nil : ui("此音轨在当前选段内无可试听声音。","This stream has no audio in this range.")
                                }
                            }
                        }
                    }
                    if auditioning {
                        Button(ui("停止试听","Stop audition")) { model.browser.stop() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: missing || message != nil
                              ? "exclamationmark.triangle" : (auditioning ? "speaker.wave.2" : "waveform"))
                        if !compact {
                            Text(currentText).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                        }
                    }
                    .font(.system(size: WorkspaceTokens.TypeSize.support))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, compact ? 0 : 8)
                    .frame(minWidth: 28, minHeight: 28)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 5))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help([summary, scope, message].compactMap { $0 }.joined(separator: "\n"))
                .accessibilityLabel(summary)
                .accessibilityHint(message ?? scope)
            }
        }
    }

    private func title(_ stream: MediaAudioStream, index: Int) -> String {
        let tag = stream.language?.trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = Locale(identifier: UIStrings.english ? "en" : "zh-Hans")
        let language = tag.flatMap { code in
            code.isEmpty || code == "und" ? nil
                : locale.localizedString(forIdentifier: code) ?? code
        } ?? ui("语言未标记","Language untagged")
        let channels = stream.channels == 0 ? ui("声道未知","Channels unknown")
            : ui("\(stream.channels) 声道","\(stream.channels) ch")
        return ui("轨 \(index + 1) · \(language) · \(channels)", "Track \(index + 1) · \(language) · \(channels)")
    }

    private func auditionRange() -> Range<Double> {
        if let clip = occurrences?.first(where: { model.playhead >= $0.start && model.playhead < $0.end })
                     ?? occurrences?.first {
            let length = clip.sourceLength
            var start = clip.sourceStart
            if clip.playsBackwards { start = asset.duration - start - length }
            let end = start + length
            return max(0, start)..<max(0, end)
        }
        let range = browser.range
        let start = range.time >= range.lower && range.time + 0.1 < range.upper ? range.time : range.lower
        return start..<range.upper
    }
}
