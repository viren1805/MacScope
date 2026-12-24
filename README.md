# MacScope

A native landscape iPhone dashboard and macOS host for live local system monitoring.

## Run on your iPhone

1. Install the optional Apple Silicon sensor tool with `brew install macmon`. It enables temperature, GPU, power, fan, network and disk I/O readings when your Mac exposes them.
2. Open `MacScope.xcodeproj` in Xcode. Run the **MacScopeHost** scheme on **My Mac**.
3. Connect your iPhone, select the **MacScope** scheme and your iPhone, choose your signing team under Signing & Capabilities, and press **⌘ R**. Enable Developer Mode if prompted.
4. Keep both devices on the same local network. Copy the pairing key in MacScopeHost, open **Link** on the iPhone, paste the key, and select your Mac. Allow local network access.
5. Rotate the phone to landscape. MacScope starts with a connection screen and displays live readings after pairing.

The pairing key is stored in Keychain. The local connection uses authenticated encryption and per-connection keys. Keep the key private. Rotate it on the host to revoke paired connections.

## Connect from outside home

1. Install [Tailscale](https://tailscale.com/download) on your Mac and iPhone. Sign in to the same tailnet and connect both devices.
2. Find the Mac’s Tailscale IPv4 address in the Tailscale menu or Machines page.
3. In **MacScopeHost → Remote access**, enter that address and select **Enable remote access**. The host should show that it is listening on port 47831.
4. In **MacScope → Link**, enter the pairing key and the Mac’s Tailscale IPv4 address, then tap **Connect remotely**.

Keep MacScopeHost running, the Mac awake and online, and Tailscale connected on both devices. The remote listener accepts Tailscale IPv4 peers and still requires the MacScope pairing key. No router port forwarding is needed. Tailnet access policies or university network rules may restrict connectivity. Use the host’s disable button to close remote access. See [Tailscale connection guidance](https://tailscale.com/docs/how-to/connect-to-devices).

## Screen sharing and control

In MacScopeHost, enable **Share main display with paired devices**. Grant Screen Recording permission in macOS System Settings if prompted, then restart MacScopeHost if macOS requests it. Open **Screen** on the iPhone to view the main display. Frames refresh approximately once per second while the tab is open.

For interaction, enable **Allow remote mouse and keyboard** on the Mac and grant Accessibility permission. Tap or drag on the display, use the right-click and scroll controls, and open the keyboard for text and common shortcuts. Both switches start off when the host launches. Anyone with the pairing key and network access can view or control the screen while the corresponding switch is enabled. Private windows may be visible. Screen control is manual and does not grant Codex autonomous screen control.

Use **End session** in the Screen tab to stop sharing and disable control on the Mac for all paired devices. Sharing must be enabled again on the Mac to start another session.

## Mac Siri

Enable Siri in macOS System Settings. In MacScopeHost, enable **Allow paired devices to open Siri**. The **Siri** tab on the phone opens the installed Siri app on the Mac. Open the Screen tab to see the Siri interface and type a request with remote control enabled. Screen viewing and control require their own permissions. MacScope does not relay microphone audio or Siri responses directly.

## Live monitoring

- Monitor shows CPU load and history, memory use and pressure, CPU temperature, system thermal state, GPU activity, storage, network rates, power, and battery when available.
- Hardware shows per-core CPU loads, processor tiers and frequencies, swap, uptime, chip and OS information, power, disk I/O, and sensor status.
- Apps lists running applications and read-only system processes. Filter and sort by CPU or memory. Quit and force quit are available for regular applications. Force quit can discard unsaved work.
- Inbox reviews permission requests from configured integrations.

Native macOS APIs provide CPU, memory estimates, swap, disk capacity, system thermal state, and process information. The optional [macmon](https://github.com/vladkens/macmon) reader supplies hardware sensors and additional counters. It uses private macOS interfaces and may lack readings on some hardware or OS versions. Missing values appear as dashes or unavailable. Fans and GPU temperature are often unavailable. No sensor values are simulated.

## Codex usage

MacScopeHost can query the installed Codex CLI through its app-server for live account rate-limit windows. The host looks for Codex in standard Homebrew locations or inside the ChatGPT macOS app. It refreshes every five minutes and sends only percentages and reset times to the phone. Use the host’s **Read Codex account usage** switch to disable this. A signed-in Codex account and network access are required. These readings describe Codex limits and may differ from other ChatGPT limits.

## Agent workspace

The phone can start Codex or Claude Code in the project selected on the Mac. Enable the corresponding task switch in MacScopeHost. Claude must be installed and signed in and runs in `acceptEdits` permission mode. Both providers use their configured model services. Task history and output appear in Agents.

Enable **Task completion alerts** in Agents to receive local alerts for phone tasks observed completing while MacScope is connected. iOS may suspend the app in the background, so alerts are not guaranteed when the app is closed.

## Git and project files

Choose the repository root in MacScopeHost and enable **Allow paired devices to access project Git and files**. The Git tab shows the branch, changed files, recent commits, and staged and working tree diffs. Tap a changed file to inspect its diff. The Files tab lets you browse the selected project and save or share files on the phone. Upload creates a new file and preserves existing files. Transfers are limited to 500 KB. Hidden files and symbolic links are excluded from the file browser.

## Home Screen widget

In Xcode, select your signing team for both **MacScope** and **MacScopeWidget**. Both targets need the same App Group, `group.dev.macscope.shared`, enabled in Signing & Capabilities and registered to your team. If you choose a different group identifier, update the two Swift references and the shared entitlements file as well. App Groups require a provisioning profile that supports the capability.

Run MacScope on the iPhone, connect to your Mac, then touch and hold the Home Screen, choose **Edit → Add Widget**, and search for **MacScope**. The widget displays the last reading received by the app. iOS schedules widget refreshes and can show older readings. Open MacScope to receive fresh data.

## Session previews and Codex tasks

In MacScopeHost, enable **Share recent Claude and Codex activity** to share previews of recent local session logs with paired devices. These previews can contain prompts and code. The Agents tab shows the latest recorded activity and its update time. It reads Claude Code and Codex CLI session files when available. It cannot inspect standalone cloud chats or guarantee that a session is still running.

To start Codex tasks, choose a project folder in MacScopeHost and enable **Allow phone to start Codex tasks**. Open **Agents** on the phone, tap **New task**, enter a prompt, and start it. The host keeps a local Codex app-server process warm and sends each task over local stdin and stdout. It starts a separate thread in the selected folder with the workspace-write sandbox and approvals set to never. Tasks can modify project files. Operations requiring approval cannot be approved in this mode. The phone shows progress and the latest response, and can request a stop. The CLI must be installed and signed in. Phone tasks do not join an existing Codex conversation. Changing the project disables phone task access until you enable it again. File operations run on the Mac. Model inference uses the configured Codex provider and normally requires internet access. MacScope does not send tasks through the ChatGPT app interface. A standalone Codex CLI is preferred, with the CLI bundled in ChatGPT for Mac available as a fallback.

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

MacScope cannot intercept arbitrary ChatGPT, Claude Desktop, or VS Code permission dialogs. Interactive Codex approvals and a VS Code extension are future integrations. Other ChatGPT subscription usage is available in ChatGPT Settings → Usage. No credentials are scraped. Background push notifications are not implemented.

## Build and verify

```sh
xcodebuild -project MacScope.xcodeproj -scheme MacScopeHost -configuration Debug CODE_SIGNING_ALLOWED=NO build
xcodebuild -project MacScope.xcodeproj -scheme MacScope -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build
Scripts/test_telemetry.sh
swiftc Sources/Mac/ClaudeUsageSetup.swift Tests/ClaudeSetupSmoke.swift -o .build/claude-setup-smoke
.build/claude-setup-smoke
```

The telemetry smoke test requires a Mac with macmon installed and sensor access. It verifies the native CPU and memory sampler and the live sensor reader. The project can be regenerated with `python3 Scripts/generate_project.py` after adding Swift files.
