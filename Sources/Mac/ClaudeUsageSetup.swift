import Foundation
import Darwin

// Changes are made only after the user enables or disables the integration.
struct ClaudeUsageSetup {
    private let fm = FileManager.default
    private let homeOverride: URL?
    private let resourceOverride: URL?
    init(home: URL? = nil, resource: URL? = nil) {
        homeOverride = home; resourceOverride = resource
    }
    private var home: URL { homeOverride ?? fm.homeDirectoryForCurrentUser }
    private var settings: URL { home.appendingPathComponent(".claude/settings.json") }
    private var folder: URL { home.appendingPathComponent("Library/Application Support/MacScope/Claude", isDirectory: true) }
    private var script: URL { folder.appendingPathComponent("claude_usage.py") }
    private var backup: URL { folder.appendingPathComponent("previous-statusline.json") }

    enum SetupError: LocalizedError {
        case invalidSettings, unsupportedStatusLine, changedSettings, missingResource, symlink, missingPython
        var errorDescription: String? {
            switch self {
            case .invalidSettings: return "Claude settings are not a valid JSON object. No changes were made."
            case .unsupportedStatusLine: return "The existing status line cannot be wrapped safely. Use the manual setup in the README."
            case .changedSettings: return "Claude settings changed. Review them before changing the integration."
            case .missingResource: return "The Claude usage script is missing from the host app. Rebuild MacScopeHost."
            case .symlink: return "Claude settings are a symbolic link. Use the manual setup to preserve your link."
            case .missingPython: return "Python 3 was not found. Install Xcode command line tools or Python 3 first."
            }
        }
    }

    private func readObject(_ url: URL) throws -> [String: Any] {
        guard fm.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SetupError.invalidSettings
        }
        return object
    }
    private func writeObject(_ object: [String: Any], to url: URL, permissions: Int = 0o600) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        let temp = url.deletingLastPathComponent().appendingPathComponent(".macscope-\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? fm.removeItem(at: temp) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard chmod(temp.path, mode_t(permissions & 0o777)) == 0,
              rename(temp.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    private func currentBytes() throws -> Data? {
        if (try? fm.destinationOfSymbolicLink(atPath: settings.path)) != nil { throw SetupError.symlink }
        return fm.fileExists(atPath: settings.path) ? try Data(contentsOf: settings) : nil
    }
    private func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private func python() throws -> String {
        let paths = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
        guard let path = paths.first(where: { fm.isExecutableFile(atPath: $0) }) else { throw SetupError.missingPython }
        return path
    }
    func isEnabled() -> Bool {
        guard let metadata = try? readObject(backup), let command = metadata["installedCommand"] as? String,
              let object = try? readObject(settings), let status = object["statusLine"] as? [String: Any] else { return false }
        return status["command"] as? String == command
    }
    func refreshInstalledScript() throws {
        guard isEnabled() else { return }
        guard let resource = resourceOverride ?? Bundle.main.url(forResource: "claude_usage", withExtension: "py") else {
            throw SetupError.missingResource
        }
        let data = try Data(contentsOf: resource)
        if (try? Data(contentsOf: script)) != data {
            try data.write(to: script, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: script.path)
        }
    }
    func enable() throws {
        if isEnabled() { return }
        let bytes = try currentBytes()
        var object = try readObject(settings)
        // Never replace a status line that changed after a previous installation.
        if fm.fileExists(atPath: backup.path) { throw SetupError.changedSettings }
        let original = object["statusLine"]
        if let original {
            guard let line = original as? [String: Any], line["type"] as? String == "command",
                  line["command"] is String else { throw SetupError.unsupportedStatusLine }
        }
        guard let resource = resourceOverride ?? Bundle.main.url(forResource: "claude_usage", withExtension: "py") else {
            throw SetupError.missingResource
        }
        let command = quote(try python()) + " " + quote(script.path) + " --previous " + quote(backup.path)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(contentsOf: resource).write(to: script, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: script.path)
        var metadata: [String: Any] = ["installedCommand": command]
        if let original { metadata["originalStatusLine"] = original }
        try writeObject(metadata, to: backup)
        var installed = false
        defer { if !installed { try? fm.removeItem(at: backup) } }
        guard try currentBytes() == bytes else { throw SetupError.changedSettings }
        var status = original as? [String: Any] ?? [:]
        status["type"] = "command"; status["command"] = command
        object["statusLine"] = status
        let permissions = (try? fm.attributesOfItem(atPath: settings.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
        try writeObject(object, to: settings, permissions: permissions)
        installed = true
    }
    func disable() throws {
        let bytes = try currentBytes()
        let metadata = try readObject(backup)
        var object = try readObject(settings)
        guard let command = metadata["installedCommand"] as? String,
              let status = object["statusLine"] as? [String: Any],
              status["command"] as? String == command else { throw SetupError.changedSettings }
        if let original = metadata["originalStatusLine"] as? [String: Any] {
            var restored = status
            restored["type"] = original["type"]
            restored["command"] = original["command"]
            object["statusLine"] = restored
        } else {
            guard Set(status.keys).isSubset(of: ["type", "command"]) else { throw SetupError.changedSettings }
            object.removeValue(forKey: "statusLine")
        }
        guard try currentBytes() == bytes else { throw SetupError.changedSettings }
        let permissions = (try? fm.attributesOfItem(atPath: settings.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
        try writeObject(object, to: settings, permissions: permissions)
        // Retain recovery metadata locally in case the original configuration needs recovery.
        let archived = folder.appendingPathComponent("previous-statusline-disabled-\(UUID().uuidString).json")
        try? fm.moveItem(at: backup, to: archived)
    }
}
