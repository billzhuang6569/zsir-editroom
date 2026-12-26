import AppKit
import AVFoundation
import SwiftUI

/// A CLI check doesn't need the user's Window scene, restoration state,
/// keyboard focus, Dock icon or audio output. Only explicitly interactive
/// window probes instantiate the regular application. Even those are muted.
enum TestRuntime {
    static let speechComparison = CommandLine.arguments.dropFirst().first == "--compare-speech"
    static let silent = CommandLine.arguments.contains("--selftest") || speechComparison
    static let background = speechComparison || (silent &&
        !CommandLine.arguments.contains("--interactive") &&
        !CommandLine.arguments.contains("--content-window"))

    /// Host AppKit and SwiftUI views for layout without ordering a window.
    @MainActor static func mount(_ window:NSWindow) {
        guard background else { window.orderBack(nil); return }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.setFrameOrigin(NSPoint(x:-32700,y:-32700))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// SwiftUI ignores synthetic drag events until its surface has a backing
    /// store. Only the drag fixture needs one. It stays transparent, offscreen,
    /// below other surfaces, and cannot receive any physical pointer events.
    @MainActor static func enableLocalDragEvents(_ window:NSWindow) {
        guard background else { return }
        verify()
        guard window.alphaValue == 0, window.ignoresMouseEvents, !window.canBecomeKey else {
            fputs("Unsafe event fixture. Check stopped.\n",stderr)
            exit(3)
        }
        window.animationBehavior = .none
        // A normal Cocoa window can promote the process to a Dock app when
        // WebKit snapshots it. Only explicitly non-activating panels back drags.
        guard window.styleMask.contains(.nonactivatingPanel) else {
            fputs("Expected a non-activating backing panel.\n",stderr)
            exit(3)
        }
        window.order(.below,relativeTo:0)
        verify()
    }

    /// Set at construction, before the renderer receives its first sample.
    /// The source buffers and the file export pipeline are never silenced.
    static func renderer() -> AVSampleBufferAudioRenderer {
        let r = AVSampleBufferAudioRenderer()
        if silent { r.isMuted = true; r.volume = 0 }
        return r
    }

    @MainActor static func verify() {
        guard background else { return }
        guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive,
              !NSApp.windows.contains(where:{ $0.isVisible && $0.alphaValue > 0 }) else {
            let visible = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 }.map { String(describing:type(of:$0)) }
            fputs("Test app active=\(NSApp.isActive), policy=\(NSApp.activationPolicy().rawValue), visible types=\(visible)\n",stderr)
            fputs("Background check interrupted: unexpected activation or visible window.\n",stderr)
            exit(3)
        }
    }
}

@main
enum TanCutLauncher {
    @MainActor static func main() {
        if !TestRuntime.silent, !CommandLine.arguments.contains("--format-check") {
            TanCut.restoreLegacyPreferences()
        }
        guard TestRuntime.background else { TanCutApp.main(); return }
        let app = NSApplication.shared
        guard app.activationPolicy() == .prohibited || app.setActivationPolicy(.prohibited) else {
            fputs("Background mode unavailable. Check stopped.\n",stderr)
            exit(3)
        }
        // No SwiftUI scene or application delegate. Avoid app-wide restoration,
        // applicationDidBecomeActive and termination when a test view goes away.
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didBecomeMainNotification, NSApplication.didFinishLaunchingNotification] {
            _ = NotificationCenter.default.addObserver(forName:name, object:nil, queue:.main) { _ in
                MainActor.assumeIsolated { TestRuntime.verify() }
            }
        }
        TestRuntime.verify()
        let probe = TestRuntime.renderer()
        guard probe.isMuted && probe.volume == 0 else {
            fputs("Silent renderer unavailable. Check stopped.\n",stderr)
            exit(3)
        }
        fputs("SELFTEST background: prohibited activation, no scene, silent renderer\n",stderr)
        if TestRuntime.speechComparison {
            Task { @MainActor in
                let code = await SpeechComparison.run(Array(CommandLine.arguments.dropFirst(2)))
                TestRuntime.verify()
                exit(code)
            }
        } else {
            SelfTest.runIfRequested()
        }
        app.run()
    }
}
