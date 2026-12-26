import AVFoundation
import Foundation

enum AudioEngine70Tests {
    @MainActor
    static func run(_ url: URL) async -> Bool {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tancut-audio-check-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await check(url, directory: directory)
            print("AUDIO ENGINE 70 OK")
            return true
        } catch {
            print("AUDIO ENGINE 70 FAIL: \(error.localizedDescription)")
            return false
        }
    }

    @MainActor
    private static func check(_ url: URL, directory: URL) async throws {
        let media = MediaStore(audioCacheDirectory: directory, warmImportedMedia: false)
        guard let (probe, info) = await MediaStore.probe(url),
              let asset = await media.importFile(url),
              let runtime = media.runtimes[asset.id] else {
            try require(false, "Fixture probe and import")
            return
        }
        let streams = runtime.audioStreams
        try require(streams.count == 2 && streams == probe.audioStreams, "Two persistent track IDs in import order")
        let first = streams[0], second = streams[1]
        try require(first.id != second.id && first.channels > 0 && second.channels > 0, "Distinct track IDs and channel counts")
        try require(["en", "eng"].contains(first.language ?? "") && ["zh", "zho", "chi"].contains(second.language ?? ""),
                    "Reported English and Chinese tags: \(first.language ?? "nil"), \(second.language ?? "nil")")
        try require(abs(info.duration - 24) < 0.2 && abs(info.fps - 30) < 0.2, "Fixture duration and frame rate")
        try require(runtime.audioRuntime(nil) === runtime.audioRuntime(first.id), "Legacy nil picks first decodable stream")
        try require(asset.audioStreamID == first.id, "New import stores default stream ID")

        var project = Project()
        project.assets = [asset]
        let legacy = Clip(trackID: project.audioTracks[0].id, kind: .audio, assetID: asset.id,
                          start: 0, duration: 2, sourceStart: 1)
        var selected = legacy
        selected.audioStreamID = second.id
        var missing = legacy
        missing.audioStreamID = Int32.max
        try require(runtime.audioRuntime(missing.audioStreamID) == nil
                    && media.soundURL(asset.id, audioStreamID: missing.audioStreamID) == nil,
                    "Unavailable stream never falls back")
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let oldProjectClip = try decoder.decode(Clip.self, from: encoder.encode(legacy))
        let newProjectClip = try decoder.decode(Clip.self, from: encoder.encode(selected))
        try require(oldProjectClip.audioStreamID == nil && newProjectClip.audioStreamID == second.id,
                    "Legacy and explicit clip serialization")

        project.clips = [legacy]
        project.assets[0].audioStreamID = second.id
        try require(try tone(project, media: media) == 440, "Existing nil clip ignores the changed asset default")
        project.clips = [selected]
        try require(try tone(project, media: media) == 880, "Timeline composition reads the selected stream")
        for profile in ZsirNLEProfile.allCases {
            let report = ZsirNLEExporters.plan(project, profile: profile)
            try require(report.status == "blocked" && report.issues.contains { $0.code == "audio_stream_selection" },
                        "Handoff reports unsupported multi-stream media (\(profile.rawValue))")
            let output = directory.appendingPathComponent(profile.rawValue)
            do {
                try ZsirNLEExporters.write(project: project, title: "Audio selection", profile: profile,
                                          to: output, acceptWarnings: true)
                try require(false, "Handoff cannot silently write the wrong stream (\(profile.rawValue))")
            } catch ZsirNLEExporters.Failure.blocked {
                try require(!FileManager.default.fileExists(atPath: output.path), "Blocked handoff left no file")
            }
        }

        let scrubber = AudioScrubber()
        scrubber.prepare(project: project, media: media)
        for _ in 0..<100 where !scrubber.ready { try await Task.sleep(for: .milliseconds(20)) }
        try require(scrubber.ready && scrubber.peak(at: 0.5) > 0.01, "Selected stream reaches scrub PCM")
        project.clips = [missing]
        scrubber.prepare(project: project, media: media)
        try require(!scrubber.ready && scrubber.peak(at: 0.5) == 0, "Missing stream clears scrub PCM")
        try require(media.missingAudioStream(in: project)?.id == missing.id, "Missing stream identified")
        try require(try tone(project, media: media) == nil, "Missing stream inserts no timeline audio")

        for stream in streams {
            for _ in 0..<100 where media.waveform(asset.id, audioStreamID: stream.id) == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(media.waveform(asset.id, audioStreamID: stream.id)?.peaks.isEmpty == false, "Waveform for stream \(stream.id)")
        }
        try require(media.waveform(missing) == nil, "Missing stream has no fallback waveform")
        let waveformFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".wave") }
        try require(waveformFiles.count == 2, "Two separate waveform cache entries")

        await media.prepareReversedAudio(asset.id, audioStreamID: first.id)?.value
        await media.prepareReversedAudio(asset.id, audioStreamID: second.id)?.value
        selected.reversed = true
        project.clips = [selected]
        try require(try tone(project, media: media) == 880, "Reverse uses the selected stream, with its own cache")

        let exporter = Exporter()
        let output = directory.appendingPathComponent("selection.wav")
        project.clips = [missing]
        exporter.start(project: project, media: media, settings: ExportSettings(format: .wav), url: output)
        guard case .failed = exporter.state else {
            try require(false, "Missing stream fails export")
            return
        }
        try require(!FileManager.default.fileExists(atPath: output.path), "Missing stream export wrote nothing")
        project.clips = [selected]
        exporter.start(project: project, media: media, settings: ExportSettings(format: .wav), url: output)
        for _ in 0..<150 where exporter.state == .running { try await Task.sleep(for: .milliseconds(20)) }
        try require(exporter.state == .done(output), "Selected-stream WAV was written: \(exporter.state)")
        let exported = AVURLAsset(url: output)
        try require(try tone(exported, mix: nil) == 880, "Exported WAV preserves selected stream")

        await BaseVideo.load()
        let movie = directory.appendingPathComponent("selected.mp4")
        selected.reversed = false
        project.width = 320
        project.height = 180
        project.clips = [selected, Clip(trackID:project.videoTracks[0].id,kind:.video,assetID:asset.id,
                                       start:0,duration:2,sourceStart:1)]
        let done = await SelfTest.export(project, media, ExportSettings(), to:movie)
        try require(done, "Selected-stream MP4 was written")
        let rendered = AVURLAsset(url:movie)
        let picture = try await rendered.loadTracks(withMediaType:.video)
        try require(picture.count == 1, "MP4 contains one video stream")
        try require(try tone(rendered,mix:nil) == 880, "MP4 readback preserves the selected audio")
        print("MP4 and WAV selected-stream readback OK")
    }

    @MainActor
    private static func tone(_ project: Project, media: MediaStore) throws -> Int? {
        guard let built = CompositionBuilder.build(project: project, media: media, renderSize: CGSize(width: 16, height: 16),
                                                   includeVideo: false, includeAudio: true), built.hasAudio else { return nil }
        return try tone(built.composition, mix: built.audioMix)
    }

    private static func tone(_ asset: AVAsset, mix: AVAudioMix?) throws -> Int? {
        let tracks = asset.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let sampleRate = 48000
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = mix
        try require(reader.canAdd(output), "PCM reader accepts mix")
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(value: 1, timescale: 2), duration: CMTime(value: 1, timescale: 2))
        try require(reader.startReading(), "PCM reader starts")
        var crossings = 0
        var total = 0
        var previous: Int16 = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { continue }
            var samples = [Int16](repeating: 0, count: length / MemoryLayout<Int16>.size)
            let status = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            try require(status == kCMBlockBufferNoErr, "PCM samples copied")
            for value in samples {
                if value > 0 && previous <= 0 { crossings += 1 }
                previous = value
            }
            total += samples.count
        }
        try require(total > sampleRate / 4 && reader.status == .completed, "PCM reader finished")
        let measured = Double(crossings * sampleRate) / Double(total)
        return [440, 880].first { abs(Double($0) - measured) < 10 }
    }

    private static func require(_ pass: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !pass() { throw NSError(domain: "AudioEngine70", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
}
