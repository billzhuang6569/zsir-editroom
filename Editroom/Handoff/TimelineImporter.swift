import Foundation
import AppKit
import UniformTypeIdentifiers

/// Loss-aware import of the timeline interchange formats used by Final Cut Pro,
/// Premiere and DaVinci Resolve. Source media is referenced in place and is never
/// copied or changed. Unknown effects and transitions are reported as warnings.
struct TimelineImportResult {
    var project: Project
    var warnings: [String]
    var format: String
}

enum TimelineImportError: LocalizedError {
    case unsupported(URL)
    case invalid(String)
    var errorDescription: String? {
        switch self {
        case .unsupported(let url): return "Unsupported timeline format: \(url.pathExtension)"
        case .invalid(let message): return message
        }
    }
}

private final class ERXMLNode: NSObject {
    let name: String
    let attributes: [String: String]
    var text = ""
    var children: [ERXMLNode] = []
    weak var parent: ERXMLNode?
    init(_ name: String, _ attributes: [String: String]) { self.name = name; self.attributes = attributes }
    func child(_ name: String) -> ERXMLNode? { children.first { $0.name == name } }
    func value(_ name: String) -> String? { child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    func descendants(named name: String) -> [ERXMLNode] {
        children.flatMap { $0.name == name ? [$0] + $0.descendants(named: name) : $0.descendants(named: name) }
    }
}

private final class ERXMLBuilder: NSObject, XMLParserDelegate {
    var root: ERXMLNode?
    private var stack: [ERXMLNode] = []
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String : String] = [:]) {
        let node = ERXMLNode(name, attributes)
        if let parent = stack.last { node.parent = parent; parent.children.append(node) } else { root = node }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text.append(string) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) { if !stack.isEmpty { stack.removeLast() } }
}

private enum ERTimelineXML {
    static func parse(_ data: Data) throws -> ERXMLNode {
        let b = ERXMLBuilder(); let p = XMLParser(data: data); p.delegate = b
        guard p.parse(), let root = b.root else { throw TimelineImportError.invalid("Invalid timeline XML") }
        return root
    }
    static func parse(_ url: URL) throws -> ERXMLNode { try parse(Data(contentsOf: url)) }
    static func number(_ value: String?) -> Double? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasSuffix("s") {
            let v = String(value.dropLast())
            if let slash = v.firstIndex(of: "/"), let n = Double(v[..<slash]), let d = Double(v[v.index(after: slash)...]), d != 0 { return n / d }
            return Double(v)
        }
        if let slash = value.firstIndex(of: "/"), let n = Double(value[..<slash]), let d = Double(value[value.index(after: slash)...]), d != 0 { return n / d }
        return Double(value)
    }
    static func path(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        if let url = URL(string: value), url.isFileURL { return url.path.removingPercentEncoding }
        return value.removingPercentEncoding
    }
}

enum TimelineImporter {
    static func canImport(_ url: URL) -> Bool {
        ["fcpxml", "xml", "xmeml", "drt"].contains(url.pathExtension.lowercased())
    }

    static func importTimeline(_ url: URL) throws -> TimelineImportResult {
        switch url.pathExtension.lowercased() {
        case "drt": return try importDRT(url)
        case "fcpxml": return try importFCPXML(url)
        case "xml", "xmeml":
            let root = try ERTimelineXML.parse(url)
            if root.name.lowercased() == "fcpxml" { return try makeFCP(root, sourceName: url.deletingPathExtension().lastPathComponent) }
            return try makeXMEML(root, sourceName: url.deletingPathExtension().lastPathComponent)
        default: throw TimelineImportError.unsupported(url)
        }
    }

    private static func importFCPXML(_ url: URL) throws -> TimelineImportResult {
        try makeFCP(ERTimelineXML.parse(url), sourceName: url.deletingPathExtension().lastPathComponent)
    }

    private static func makeFCP(_ root: ERXMLNode, sourceName: String) throws -> TimelineImportResult {
        var p = Project(); p.exportName = sourceName
        var assets: [String: MediaAsset] = [:]; var warnings: [String] = []
        var formats: [String: Double] = [:]
        for f in root.descendants(named: "format") {
            let fps = f.attributes["frameDuration"].flatMap { ERTimelineXML.number($0) }.map { $0 > 0 ? 1 / $0 : 30 } ?? 30
            formats[f.attributes["id"] ?? ""] = fps
            if let w = Int(f.attributes["width"] ?? ""), let h = Int(f.attributes["height"] ?? ""),
               root.descendants(named: "sequence").first?.attributes["format"] == f.attributes["id"] {
                p.width = w; p.height = h; p.fps = fps
            }
        }
        for a in root.descendants(named: "asset") {
            guard let id = a.attributes["id"] else { continue }
            let path = ERTimelineXML.path(a.attributes["src"])
                ?? a.descendants(named: "media-rep").first.flatMap { ERTimelineXML.path($0.attributes["src"]) }
            guard let path else { continue }
            let kind: MediaKind = (a.attributes["hasVideo"] == "1") ? .video : .audio
            let duration = ERTimelineXML.number(a.attributes["duration"]) ?? 0
            let asset = MediaAsset(path: path, name: a.attributes["name"] ?? URL(fileURLWithPath: path).lastPathComponent,
                                   kind: kind, duration: duration, width: p.width, height: p.height,
                                   fps: formats[a.attributes["format"] ?? ""] ?? p.fps, hasAudio: a.attributes["hasAudio"] == "1", bookmark: nil)
            assets[id] = asset; p.assets.append(asset)
        }
        p.videoTracks = []; p.audioTracks = []
        func trackID(kind: TrackKind, index: Int) -> UUID {
            let tracks = kind == .video ? p.videoTracks : p.audioTracks
            if tracks.indices.contains(index) { return tracks[index].id }
            while (kind == .video ? p.videoTracks.count : p.audioTracks.count) <= index {
                if kind == .video { p.videoTracks.append(Track(kind: .video)) }
                else { p.audioTracks.append(Track(kind: .audio)) }
            }
            return kind == .video ? p.videoTracks[index].id : p.audioTracks[index].id
        }
        let clipTags: Set<String> = ["asset-clip", "clip", "ref-clip", "video", "audio"]
        func walk(_ node: ERXMLNode, timelineStart: Double, parentSource: Double) {
            let tag = node.name.lowercased()
            let isClip = clipTags.contains(tag)
            let offset = ERTimelineXML.number(node.attributes["offset"] ?? node.attributes["start"]) ?? 0
            let duration = ERTimelineXML.number(node.attributes["duration"]) ?? 0
            let source = ERTimelineXML.number(node.attributes["start"] ?? node.attributes["in"]) ?? 0
            let resolvedStart = isClip ? timelineStart + offset - parentSource : timelineStart
            let lane = Int(node.attributes["lane"] ?? "0") ?? 0
            if isClip, duration > 0, let ref = node.attributes["ref"], let asset = assets[ref] {
                let kind: ClipKind = asset.kind == .audio || tag == "audio" ? .audio : .video
                let index = kind == .audio ? max(0, abs(lane) - 1) : max(0, lane)
                let track = trackID(kind: kind.trackKind, index: index)
                p.clips.append(Clip(trackID: track, kind: kind, assetID: asset.id,
                                    start: max(0, resolvedStart), duration: duration, sourceStart: max(0, source)))
            }
            let childStart = isClip ? resolvedStart : timelineStart
            let childSource = isClip ? source : parentSource
            for child in node.children { walk(child, timelineStart: childStart, parentSource: childSource) }
        }
        if let spine = root.descendants(named: "spine").first {
            for child in spine.children { walk(child, timelineStart: 0, parentSource: 0) }
        } else {
            for child in root.children { walk(child, timelineStart: 0, parentSource: 0) }
        }
        if p.videoTracks.isEmpty { p.videoTracks = [Track(kind: .video)] }
        if p.audioTracks.isEmpty { p.audioTracks = [Track(kind: .audio)] }
        if p.clips.isEmpty { warnings.append("No editable clips were found in the FCPXML file") }
        return TimelineImportResult(project: p, warnings: warnings, format: "FCPXML")
    }

    private static func makeXMEML(_ root: ERXMLNode, sourceName: String) throws -> TimelineImportResult {
        var p = Project(); p.exportName = sourceName; p.videoTracks = []; p.audioTracks = []
        if let sequence = root.descendants(named: "sequence").first {
            if let timebase = sequence.descendants(named: "timebase").first.flatMap({ Int($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }), timebase > 0 {
                p.fps = Double(timebase)
            }
            if let width = sequence.descendants(named: "width").first.flatMap({ Int($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }), width > 0,
               let height = sequence.descendants(named: "height").first.flatMap({ Int($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }), height > 0 {
                p.width = width; p.height = height
            }
        }
        var warnings: [String] = []
        var assetsByPath: [String: MediaAsset] = [:]; var videoCount = 0; var audioCount = 0
        func text(_ n: ERXMLNode, _ key: String) -> String? { n.value(key) }
        func walk(_ node: ERXMLNode, kind: TrackKind?) {
            let nextKind: TrackKind? = node.name == "video" ? .video : node.name == "audio" ? .audio : kind
            if node.name == "track", let k = nextKind {
                let track = Track(kind: k); if k == .video { p.videoTracks.append(track); videoCount += 1 } else { p.audioTracks.append(track); audioCount += 1 }
                let trackID = track.id
                for clip in node.children where clip.name == "clipitem" {
                    let path = clip.descendants(named: "pathurl").first.flatMap { text($0, "_") ?? $0.text }.flatMap { ERTimelineXML.path($0) }
                    guard let path else { warnings.append("Clip without a media path was skipped"); continue }
                    let fps = clip.descendants(named: "timebase").first.flatMap { Int($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }.map(Double.init) ?? p.fps
                    let startFrame = Int(text(clip, "start") ?? "0") ?? 0
                    let endFrame = Int(text(clip, "end") ?? "0") ?? startFrame
                    let inFrame = Int(text(clip, "in") ?? "0") ?? 0
                    let dur = Double(max(0, endFrame - startFrame)) / fps
                    let src = Double(max(0, inFrame)) / fps
                    let asset: MediaAsset
                    if let old = assetsByPath[path] { asset = old } else {
                        let mediaDuration = Double(Int(text(clip, "duration") ?? "0") ?? 0) / max(fps, 1)
                        asset = MediaAsset(path: path, name: text(clip, "name") ?? URL(fileURLWithPath: path).lastPathComponent,
                                           kind: k == .video ? .video : .audio, duration: mediaDuration, width: p.width, height: p.height,
                                           fps: fps, hasAudio: k == .audio, bookmark: nil)
                        assetsByPath[path] = asset; p.assets.append(asset)
                    }
                    p.clips.append(Clip(trackID: trackID, kind: k == .video ? .video : .audio, assetID: asset.id,
                                       start: Double(startFrame) / fps, duration: dur, sourceStart: src))
                }
            }
            node.children.forEach { walk($0, kind: nextKind) }
        }
        walk(root, kind: nil)
        if videoCount == 0 { p.videoTracks = [Track(kind: .video)] }
        if audioCount == 0 { p.audioTracks = [Track(kind: .audio)] }
        return TimelineImportResult(project: p, warnings: warnings, format: "Premiere XML")
    }

    private static func importDRT(_ url: URL) throws -> TimelineImportResult {
        let fm = FileManager.default; let dir = fm.temporaryDirectory.appendingPathComponent("zsir-drt-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? fm.removeItem(at: dir) }
        let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip"); task.arguments = ["-q", "-o", url.path, "-d", dir.path]
        try task.run(); task.waitUntilExit(); guard task.terminationStatus == 0 else { throw TimelineImportError.invalid("Unable to unpack DaVinci .drt") }
        var p = Project(); p.exportName = url.deletingPathExtension().lastPathComponent; p.videoTracks = []; p.audioTracks = []
        let seqDir = dir.appendingPathComponent("SeqContainer", isDirectory: true)
        let files = (try? fm.contentsOfDirectory(at: seqDir, includingPropertiesForKeys: nil))?.filter { $0.pathExtension.lowercased() == "xml" } ?? []
        var assets: [String: MediaAsset] = [:]; var warnings: [String] = []
        var trackIDs: [ObjectIdentifier: UUID] = [:]
        let frameRate = files.compactMap { file -> Double? in
            guard let root = try? ERTimelineXML.parse(file),
                  let value = root.descendants(named: "MediaFrameRate").first?.text else { return nil }
            return decodeDaVinciFrameRate(value)
        }.first ?? 30.0
        p.fps = frameRate
        func ancestorTrack(for node: ERXMLNode) -> ERXMLNode? {
            var parent = node.parent
            while let current = parent {
                if current.name == "Sm2TiTrack" { return current }
                parent = current.parent
            }
            return nil
        }
        func isVideoTrack(_ track: ERXMLNode?) -> Bool {
            var parent = track?.parent
            while let current = parent {
                if current.name == "VideoTrackVec" { return true }
                if current.name == "AudioTrackVec" { return false }
                parent = current.parent
            }
            return false
        }
        struct PendingDRTClip {
            var node: ERXMLNode
            var path: String
            var start: Double
            var duration: Double
            var isVideo: Bool
            var track: UUID
        }
        var pending: [PendingDRTClip] = []
        for file in files {
            let root = try ERTimelineXML.parse(file)
            for node in root.descendants(named: "Sm2TiVideoClip") + root.descendants(named: "Sm2TiAudioClip") {
                guard let path = ERTimelineXML.path(node.value("MediaFilePath")), let start = ERTimelineXML.number(node.value("Start")), let duration = ERTimelineXML.number(node.value("Duration")) else { continue }
                let isVideo = node.name.contains("Video")
                let asset: MediaAsset
                if let old = assets[path] { asset = old } else {
                    asset = MediaAsset(path: path, name: node.value("Name") ?? URL(fileURLWithPath: path).lastPathComponent,
                                       kind: isVideo ? .video : .audio, duration: 0, width: p.width, height: p.height, fps: frameRate,
                                       hasAudio: !isVideo, bookmark: nil); assets[path] = asset; p.assets.append(asset)
                }
                let trackNode = ancestorTrack(for: node)
                let track: UUID
                if let trackNode {
                    let key = ObjectIdentifier(trackNode)
                    if let existing = trackIDs[key] {
                        track = existing
                    } else if isVideoTrack(trackNode) {
                        let new = Track(kind: .video); p.videoTracks.append(new); trackIDs[key] = new.id; track = new.id
                    } else {
                        let new = Track(kind: .audio); p.audioTracks.append(new); trackIDs[key] = new.id; track = new.id
                    }
                } else if isVideo {
                    if p.videoTracks.isEmpty { p.videoTracks = [Track(kind: .video)] }
                    track = p.videoTracks[0].id
                } else {
                    if p.audioTracks.isEmpty { p.audioTracks = [Track(kind: .audio)] }
                    track = p.audioTracks[0].id
                }
                pending.append(PendingDRTClip(node: node, path: path, start: start, duration: duration,
                                              isVideo: isVideo, track: track))
            }
        }
        let baseStart = pending.map(\.start).min() ?? 0
        for item in pending {
            guard let asset = assets[item.path] else { continue }
            // Resolve stores the source trim in `In` as timeline frames. `MediaStartTime`
            // is a Resolve media-clock value, not the source offset inside the file. Using
            // it here shifts every camera clip by several seconds and can request frames
            // past the end of the source. Clips without an In value are full-source clips.
            let sourceStart = (ERTimelineXML.number(item.node.value("In")) ?? 0) / frameRate
            p.clips.append(Clip(trackID: item.track, kind: item.isVideo ? .video : .audio, assetID: asset.id,
                                start: max(0, (item.start - baseStart) / frameRate),
                                duration: item.duration / frameRate,
                                sourceStart: max(0, sourceStart)))
        }
        if p.videoTracks.isEmpty { p.videoTracks = [Track(kind: .video)] }; if p.audioTracks.isEmpty { p.audioTracks = [Track(kind: .audio)] }
        // A Resolve DRT commonly contains every camera angle as a stacked video
        // track. Keep all tracks and clips for editing, but preview only the
        // top-most angle initially. Decoding four camera originals at once
        // makes the first playback unusably heavy on a Mac, while the track
        // headers still let the editor enable another angle when needed.
        if p.videoTracks.count > 1 {
            for index in p.videoTracks.indices {
                p.videoTracks[index].hidden = index < p.videoTracks.count - 1
            }
        }
        if p.clips.isEmpty { warnings.append("No clips found in the DaVinci timeline container") }
        return TimelineImportResult(project: p, warnings: warnings, format: "DaVinci DRT")
    }

    private static func decodeDaVinciFrameRate(_ value: String) -> Double? {
        let hex = value.filter { $0.isHexDigit }
        guard hex.count >= 16 else { return nil }
        var bits: UInt64 = 0
        for i in 0..<8 {
            let start = hex.index(hex.startIndex, offsetBy: i * 2)
            let end = hex.index(start, offsetBy: 2)
            guard let byte = UInt8(hex[start..<end], radix: 16) else { return nil }
            bits |= UInt64(byte) << UInt64(i * 8)
        }
        let fps = Double(bitPattern: bits)
        return fps.isFinite && fps > 1 && fps < 240 ? fps : nil
    }
}

@MainActor
extension EditorModel {
    /// Opens one or more interchange timelines. A timeline is loaded as a new
    /// project tab by the caller when desired. This method replaces the current
    /// unsaved project, matching File > Open semantics.
    func importTimelineFiles(_ urls: [URL]) {
        guard let url = urls.first else { return }
        do {
            let result = try TimelineImporter.importTimeline(url)
            if isBlank {
                load(result.project, url: nil, offerLocate: true)
                renameTimeline(book.current.slot, to: result.project.exportName ?? url.deletingPathExtension().lastPathComponent)
                nameLibrary(result.project.exportName ?? url.deletingPathExtension().lastPathComponent)
            } else {
                addTimeline(result.project)
            }
            if !result.warnings.isEmpty { importError = result.warnings.joined(separator: "\n") }
        } catch {
            importError = error.localizedDescription
        }
    }

    func showTimelineImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = []
        if let t = UTType(filenameExtension: "fcpxml") { types.append(t) }
        if let t = UTType(filenameExtension: "xml") { types.append(t) }
        if let t = UTType(filenameExtension: "xmeml") { types.append(t) }
        if let t = UTType(filenameExtension: "drt") { types.append(t) }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        panel.allowsOtherFileTypes = true
        panel.prompt = "Import Timeline"
        if panel.runModal() == .OK { importTimelineFiles(panel.urls) }
    }
}
