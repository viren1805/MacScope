# MacScope

A native landscape iPhone dashboard and macOS host for live local system monitoring.

## Run on your iPhone

1. Install the optional Apple Silicon sensor tool with `brew install macmon`. It enables temperature, GPU, power, fan, network and disk I/O readings when your Mac exposes them.
2. Open `MacScope.xcodeproj` in Xcode. Run the **MacScopeHost** scheme on **My Mac**.
3. Connect your iPhone, select the **MacScope** scheme and your iPhone, choose your signing team under Signing & Capabilities, and press **⌘ R**. Enable Developer Mode if prompted.
4. Keep both devices on the same local network. Copy the pairing key in MacScopeHost, open **Link** on the iPhone, paste the key, and select your Mac. Allow local network access.
5. Rotate the phone to landscape. MacScope starts with a connection screen and displays live readings after pairing.

The pairing key is stored in Keychain. The local connection uses authenticated encryption and per-connection keys. Keep the key private. Rotate it on the host to revoke paired connections.

## Live monitoring

- Monitor shows CPU load and history, memory use and pressure, CPU temperature, system thermal state, GPU activity, storage, network rates, power, and battery when available.
- Hardware shows per-core CPU loads, processor tiers and frequencies, swap, uptime, chip and OS information, power, disk I/O, and sensor status.
- Apps lists running applications and read-only system processes. Filter and sort by CPU or memory. Quit and force quit are available for regular applications. Force quit can discard unsaved work.
- Inbox reviews permission requests from configured integrations.

Native macOS APIs provide CPU, memory estimates, swap, disk capacity, system thermal state, and process information. The optional [macmon](https://github.com/vladkens/macmon) reader supplies hardware sensors and additional counters. It uses private macOS interfaces and may lack readings on some hardware or OS versions. Missing values appear as dashes or unavailable. Fans and GPU temperature are often unavailable. No sensor values are simulated.

## Codex usage

MacScopeHost can query the installed Codex CLI through its app-server for live account rate-limit windows. The host looks for Codex in standard Homebrew locations or inside the ChatGPT macOS app. It refreshes every five minutes and sends only percentages and reset times to the phone. Use the host’s **Read Codex account usage** switch to disable this. A signed-in Codex account and network access are required. These readings describe Codex limits and may differ from other ChatGPT limits.

## Claude usage

1. Run **MacScopeHost** on the Mac.
2. Click **Enable Claude usage** and confirm the settings change.
3. Open Claude Code and send a message.
4. Open **Monitor** on the paired iPhone to see the reported limits and reset times.

The host installs a local status-line wrapper and updates `~/.claude/settings.json`. Existing status-line commands are preserved and run with their original input. Disable the integration in the host to restore the previous command. The installer refuses to overwrite invalid settings, symlinks, or a status line changed outside MacScope.

Claude Code provides 5-hour and weekly limits for supported subscription plans after the first API response. Gateway spend limits appear when provided. Values are the most recently reported by a local Claude Code session, with their update time shown. Standalone Claude chat and unsupported plans do not supply these fields. See the [Claude Code status-line documentation](https://code.claude.com/docs/en/statusline).

### Optional permission inbox

To receive Claude Code permission requests, merge the following hook into your Claude Code settings, replacing the path with the absolute path to this checkout. Preserve any existing hooks.

```json
{
  "hooks": {
    "PermissionRequest": [{
      "matcher": "*",
      "hooks": [{"type": "command", "command": "python3 /absolute/path/Integrations/claude_permission.py", "timeout": 90}]
    }]
  }
}
```

Requests wait up to 80 seconds for a decision. On timeout the hook returns no decision so Claude can use its normal permission flow.

## Scope

MacScope cannot intercept arbitrary ChatGPT, Claude Desktop, or VS Code permission dialogs. Codex app-server can support approvals for sessions owned by an integrating client. A Codex adapter and VS Code extension are future integrations. Other ChatGPT subscription usage is available in ChatGPT Settings → Usage. No credentials are scraped. Background push notifications are not implemented.

## Build and verify

```sh
xcodebuild -project MacScope.xcodeproj -scheme MacScopeHost -configuration Debug CODE_SIGNING_ALLOWED=NO build
xcodebuild -project MacScope.xcodeproj -scheme MacScope -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build
Scripts/test_telemetry.sh
swiftc Sources/Mac/ClaudeUsageSetup.swift Tests/ClaudeSetupSmoke.swift -o .build/claude-setup-smoke
.build/claude-setup-smoke
```

The telemetry smoke test requires a Mac with macmon installed and sensor access. It verifies the native CPU and memory sampler and the live sensor reader. The project can be regenerated with `python3 Scripts/generate_project.py` after adding Swift files.
