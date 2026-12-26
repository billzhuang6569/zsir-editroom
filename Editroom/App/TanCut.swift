import Foundation

enum TanCut {
    static let displayName = "Tan Cut：探咔"
    static let legacyDisplayName = "Edit" + "room"
    static let legacyServer = "zsir-" + legacyDisplayName.lowercased()
    static let bundleID = "com.billzhuang.tancut"
    static let legacyBundleID = "com.billzhuang.zsir." + legacyDisplayName.lowercased()

    /// Keep a previous installation's recovery files, credential files and cached media
    /// in place. Some on-disk projects reference media in that directory by absolute path.
    static func supportDirectory(home:URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let support = home.appendingPathComponent("Library/Application Support",isDirectory:true)
        let legacy = support.appendingPathComponent(legacyServer,isDirectory:true)
        if FileManager.default.fileExists(atPath:legacy.path) { return legacy }
        return support.appendingPathComponent("tancut",isDirectory:true)
    }

    static func restoreLegacyPreferences(defaults:UserDefaults = .standard, bundle:String? = Bundle.main.bundleIdentifier) {
        guard let bundle, bundle == bundleID || bundle == bundleID + ".dev" else { return }
        let previous = legacyBundleID + (bundle.hasSuffix(".dev") ? ".dev" : "")
        let copied = "didRestoreLegacyPreferences"
        let current = defaults.persistentDomain(forName:bundle) ?? [:]
        guard current[copied] == nil else { return }
        let old = defaults.persistentDomain(forName:previous) ?? [:]
        for (key,value) in old where current[key] == nil {
            defaults.set(value,forKey:key)
        }
        defaults.set(true,forKey:copied)
    }
}
