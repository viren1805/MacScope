import Foundation

@main struct CodexUsageSmoke {
    static func main() {
        let reader = CodexUsageReader()
        var result: [Usage]?
        var status = "Timed out"
        reader.refresh { usage, message in result = usage; status = message }
        let deadline = Date().addingTimeInterval(35)
        while result == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        print(status)
        guard let result, !result.isEmpty else { exit(1) }
        for window in result {
            print("\(window.provider) · \(window.window) · \(Int(window.percent))%")
        }
        withExtendedLifetime(reader) {}
    }
}
