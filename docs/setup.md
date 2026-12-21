# Running on a Mac

Use a signed-in desktop session. The deployment target is macOS 14. This preview was exercised on Apple silicon. A Swift 6.2 or newer toolchain and the macOS SDK are required. Run `xcrun swift --version` and `xcrun --show-sdk-path` before building. Install Xcode or the matching Command Line Tools if either is missing.

## Check the actual host

Build with `swift build -c release`. Run `.build/release/raystep-driver doctor` from the same application you intend to use. It reports the permission state without starting a share.

In **System Settings → Privacy & Security**, allow **Accessibility** and **Screen & System Audio Recording** for the host macOS identifies. The label for screen recording varies by system version. Quit and reopen the host after changing permissions. An MCP client may have different permissions from your terminal. Recheck them after switching clients or rebuilding.

## When the driver stops

| Symptom | What to check |
| --- | --- |
| Empty window list | Open a regular, visible document window on the current desktop. Excluded apps and the host itself are unavailable. |
| No input | Observe only is the default. Stop and select Background or Drive locally. The client cannot change this choice. |
| Stale view | Observe again. Check for a moved window, different tab, changed selection, new dialog or different focus. Start a new session if sharing ended. |
| Unconfirmed write | Inspect the actual field. A rich editor may accept input without exposing readable text. Never assume the write failed. |
| Covered browser | Reveal part of the page. A completely hidden renderer can defer events or paint updates. Check for a delayed effect before doing anything else. |
| Foreground request refused | Choose Drive explicitly, bring the selected window to the front and observe again. |
| No response to an MCP action | Check for the local approval panel on the Mac. A proposal expires after one minute. |

Some Chromium, Electron and native document controls need key-window behavior for background events. [SkyLight.swift](../Sources/RaystepDriver/SkyLight.swift) resolves private macOS symbols at runtime. These interfaces can change. The driver keeps a public event path when they are unavailable. Some controls may then refuse input or lack evidence of delivery. Background never switches itself into Drive.

Build from source and review the [privacy notes](../SECURITY.md) before sharing a real document.
