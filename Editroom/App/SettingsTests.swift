import AppKit
import SwiftUI

extension SelfTest {
    @MainActor static func checkSettings(_ dir:URL) async throws {
        guard TestRuntime.background, CommandLine.arguments.contains("--selftest") else { throw MCPToolError("Background test only") }
        let folder = SpeechSettingsFile.folder
        defer { try? FileManager.default.removeItem(at:folder) }
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        for item in SettingsView.Tab.allCases {
            try await studioSnapshot(SettingsView(model:m,previewTab:item),width:744,height:568,
                                     url:dir.appendingPathComponent(item.key+".jpg"))
        }
        let key = doubaoAPIKeyStore, token = doubaoUploadTokenStore
        try verifyStudio(!key.configured() && key.read() == nil,"empty settings")
        try key.save(" test-only ")
        try token.save("storage-only")
        let copy = SpeechSettingsFile(directory:folder,name:key.name)
        let path = folder.appendingPathComponent(key.name)
        let attrs = try FileManager.default.attributesOfItem(atPath:path.path)
        try verifyStudio(attrs[.posixPermissions] as? Int == 0o600 && copy.read() == "test-only","private settings read after save")
        try key.save("different")
        let invalid = (try? key.save("a\nb")) == nil
        try verifyStudio(invalid && copy.read() == "different" && token.read() == "storage-only","separate token and atomic replacement")
        try await studioSnapshot(SettingsView(model:m,previewTab:.speech),width:744,height:568,
                                 url:dir.appendingPathComponent("speech-saved.jpg"))
        try key.remove()
        try FileManager.default.createSymbolicLink(at:path,withDestinationURL:folder.appendingPathComponent(token.name))
        try verifyStudio(!copy.configured() && copy.read() == nil,"ignore symbolic links")
        try key.remove()
        try token.remove()
        try verifyStudio(!key.configured() && !token.configured(),"remove settings")
        TestRuntime.verify()
    }
}
