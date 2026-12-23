# MacScope

A native iPhone dashboard and macOS host for local system monitoring.

## Run

1. Open `MacScope.xcodeproj` in Xcode.
2. Run the **MacScopeHost** scheme on your Mac.
3. Run **MacScope** on an iPhone 15 with your signing team selected. Both devices must share a local network.
4. In the host, copy the pairing key. On iPhone, open Link, paste the key, and select the Mac. Allow local network access.

The phone starts in clearly labeled demo mode. Pairing uses a 256-bit shared key stored in Keychain, per-connection keys, authenticated encryption, and sequence counters. Rotate the key on the host to revoke existing connections. Keep the key private. This prototype is intended for a trusted local network.

## Features

CPU load and history, memory estimates, system thermal state, running applications with quit and force quit, permission review, and AI usage cards. Force quit can discard unsaved work. The app list covers regular GUI applications. Per-app CPU is the macOS ps estimate.

For Celsius readings, optionally install [macmon](https://github.com/vladkens/macmon) in the standard Homebrew location. It uses private system interfaces and may not work on every Mac. Without it, the host displays Apple's thermal state. No administrator privileges are requested.

## Claude Code integration

Add the following to your Claude Code settings, replacing the paths with absolute paths to this checkout. Merge with existing hooks and status line settings as needed.

```json
{
  "hooks": {
    "PermissionRequest": [{
      "matcher": "*",
      "hooks": [{"type": "command", "command": "python3 /absolute/path/Integrations/claude_permission.py", "timeout": 90}]
    }]
  },
  "statusLine": {"type": "command", "command": "python3 /absolute/path/Integrations/claude_usage.py"}
}
```

Requests wait up to 80 seconds for a decision. On timeout the hook returns no decision so Claude can use its normal permission flow. Usage appears when Claude supplies rate-limit data. Some Claude integrations and versions do not expose these hooks or fields.

## Scope

The host cannot intercept arbitrary ChatGPT, Claude Desktop or VS Code permission dialogs. Codex app-server can support approvals for sessions owned by an integrating client. A Codex adapter and VS Code extension are future integrations. ChatGPT subscription usage is not available through the OpenAI API; use ChatGPT Settings → Usage. No credentials are scraped.

## Build

`xcodebuild -project MacScope.xcodeproj -scheme MacScopeHost -configuration Debug CODE_SIGNING_ALLOWED=NO build`

`xcodebuild -project MacScope.xcodeproj -scheme MacScope -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build`

The project can be regenerated with `python3 Scripts/generate_project.py` after adding Swift files.
