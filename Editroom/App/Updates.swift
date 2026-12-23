import Combine
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

/// Software updates through Sparkle. Automatic checks stay disabled until this fork has its own signing key and
/// release feed. scripts/release.sh and publish.sh document the release-time signing steps.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()

    /// False while a check is already running.
    @Published private(set) var canCheck = false
#if canImport(Sparkle)
    private let driver = UpdateDriver()
    private let delegate = UpdaterDelegate()
    private var updater: SPUUpdater?
#else
    /// Sparkle is optional in the development build. Release builds can add the package back
    /// without changing the settings UI or the update call sites.
    private var automaticStorage = false
#endif

    /// Test and helper launches (`--open`, `--magic-local`, …) never check: an update alert would stop them.
    private var active: Bool { !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") } }

    /// Started a moment after launch, so a first-run prompt never holds up the editor window.
    func start() {
#if canImport(Sparkle)
        // The fork intentionally ships without the upstream Sparkle public key. Do not start an updater
        // that cannot verify its feed until a release maintainer supplies this fork's key in Info.plist.
        guard active, updater == nil,
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String != nil else { return }
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: delegate)
        driver.updater = u
        do { try u.start() } catch { NSLog("Sparkle didn't start: \(error)"); return }
        updater = u
        u.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
        #if DEBUG
        // Trying an update against a local feed: check straight away.
        if UserDefaults.standard.string(forKey: "UpdateFeedURL") != nil { u.checkForUpdates() }
        #endif
#else
        // Development builds stay update-free until a signed Sparkle release feed is configured.
#endif
    }

    func check() {
#if canImport(Sparkle)
        updater?.checkForUpdates()
#endif
    }

    var automatic: Bool {
        get {
#if canImport(Sparkle)
            return updater?.automaticallyChecksForUpdates ?? false
#else
            return automaticStorage
#endif
        }
        set {
            objectWillChange.send()
#if canImport(Sparkle)
            updater?.automaticallyChecksForUpdates = newValue
#else
            automaticStorage = newValue
#endif
        }
    }

    var lastCheck: Date? {
#if canImport(Sparkle)
        return updater?.lastUpdateCheckDate
#else
        return nil
#endif
    }

    var running: Bool {
#if canImport(Sparkle)
        return updater != nil
#else
        return false
#endif
    }
}
