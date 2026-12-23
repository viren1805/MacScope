import Foundation

@main struct ClaudeSetupSmoke {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("MacScope test ' \(UUID().uuidString)")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original: [String: Any] = [
            "model": "test-model",
            "statusLine": ["type": "command", "command": "printf 'original'", "padding": 2]
        ]
        try JSONSerialization.data(withJSONObject: original).write(to: settings)
        let resource = URL(fileURLWithPath: "Integrations/claude_usage.py").standardizedFileURL
        let setup = ClaudeUsageSetup(home: home, resource: resource)
        try setup.enable()
        precondition(setup.isEnabled())
        let enabled = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        precondition(enabled["model"] as? String == "test-model")
        let line = enabled["statusLine"] as! [String: Any]
        precondition(line["padding"] as? Int == 2)
        let command = line["command"] as! String
        // The installed shell command must handle spaces and apostrophes in the home path.
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ProcessInfo.processInfo.environment.merging(["HOME": home.path]) { _, new in new }
        process.standardInput = input; process.standardOutput = output
        try process.run()
        let payload = "{\"model\":{\"display_name\":\"Test\"},\"rate_limits\":{\"five_hour\":{\"used_percentage\":23.5,\"resets_at\":2000000000}}}"
        try input.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try input.fileHandleForWriting.close()
        let rendered = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        precondition(process.terminationStatus == 0 && rendered == "original")
        let usage = home.appendingPathComponent("Library/Application Support/MacScope/Usage/claude-five_hour.json")
        let sample = try JSONSerialization.jsonObject(with: Data(contentsOf: usage)) as! [String: Any]
        precondition(sample["percent"] as? Double == 23.5)
        try setup.disable()
        precondition(!setup.isEnabled())
        let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! NSDictionary
        precondition(restored.isEqual(to: original))
        try setup.enable()
        precondition(setup.isEnabled())
        try setup.disable()

        let emptyHome = home.appendingPathComponent("empty")
        try fm.createDirectory(at: emptyHome, withIntermediateDirectories: true)
        let emptySetup = ClaudeUsageSetup(home: emptyHome, resource: resource)
        try emptySetup.enable()
        try emptySetup.disable()
        let emptySettings = emptyHome.appendingPathComponent(".claude/settings.json")
        let emptyObject = try JSONSerialization.jsonObject(with: Data(contentsOf: emptySettings)) as! [String: Any]
        precondition(emptyObject["statusLine"] == nil)

        try setup.enable()
        var changed = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        changed["statusLine"] = ["type": "command", "command": "echo changed"]
        try JSONSerialization.data(withJSONObject: changed).write(to: settings)
        do {
            try setup.disable()
            fatalError("A changed status line must not be overwritten")
        } catch ClaudeUsageSetup.SetupError.changedSettings {}
        let preserved = try JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as! [String: Any]
        precondition((preserved["statusLine"] as? [String: Any])?["command"] as? String == "echo changed")
        print("Claude setup, status-line forwarding, usage export and restoration passed")
    }
}
