import Foundation
import Darwin

/// Settings, background recognition and MCP use the same per-login directory.
/// Plain text, never a project/defaults field. Test processes use a disposable root.
struct SpeechSettingsFile {
    static let folder: URL = {
        if CommandLine.arguments.contains("--selftest") {
            return FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        }
        return TanCut.supportDirectory().appendingPathComponent("Speech",isDirectory:true)
    }()
    let directory: URL
    let name: String

    private func openDirectory() -> Int32 {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return -1 }
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_mode & 0o077 == 0 else {
            close(fd)
            return -1
        }
        return fd
    }

    func configured() -> Bool {
        let dir = openDirectory()
        guard dir >= 0 else { return false }
        defer { close(dir) }
        var s = stat()
        return fstatat(dir, name, &s, AT_SYMLINK_NOFOLLOW) == 0 && valid(s)
    }

    private func valid(_ s: stat) -> Bool {
        s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 && s.st_uid == geteuid() &&
            s.st_mode & 0o077 == 0 && (1...8192).contains(s.st_size)
    }

    func read() -> String? {
        let dir = openDirectory()
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        defer { try? file.close() }
        var s = stat()
        guard fstat(fd, &s) == 0, valid(s), let data = try? file.read(upToCount:8193),
              data.count == s.st_size, let value = String(data:data,encoding:.utf8),
              !value.contains(where: { $0.isNewline }) else { return nil }
        return value
    }

    func save(_ input: String) throws {
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...8192).contains(value.utf8.count), !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw DoubaoASRError.requestFailed(ui("请粘贴完整的单行密钥。","Paste a single-line key.")) }
        do {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        } catch { throw DoubaoASRError.settingsFailure }
        let dir = openDirectory()
        guard dir >= 0 else { throw DoubaoASRError.settingsFailure }
        defer { close(dir) }
        let temporary = UUID().uuidString
        let fd = openat(dir,temporary,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw DoubaoASRError.settingsFailure }
        defer { unlinkat(dir,temporary,0) }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do {
            try file.write(contentsOf:Data(value.utf8))
            try file.synchronize()
            try file.close()
        } catch { throw DoubaoASRError.settingsFailure }
        guard renameat(dir,temporary,dir,name) == 0 else { throw DoubaoASRError.settingsFailure }
    }

    func remove() throws {
        let dir = openDirectory()
        guard dir >= 0 else { throw DoubaoASRError.settingsFailure }
        defer { close(dir) }
        guard unlinkat(dir,name,0) == 0 || errno == ENOENT else { throw DoubaoASRError.settingsFailure }
    }
}

let doubaoAPIKeyStore = SpeechSettingsFile(directory:SpeechSettingsFile.folder,name:"doubao.key")
let doubaoUploadTokenStore = SpeechSettingsFile(directory:SpeechSettingsFile.folder,name:"storage.token")
