![Raystep Driver — Mac controls with readback](docs/driver.svg)

[![Checks](https://github.com/raystepai/raystep-driver/actions/workflows/checks.yml/badge.svg)](https://github.com/raystepai/raystep-driver/actions/workflows/checks.yml)
[![License](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6.2%2B-f05138)](Package.swift)
[![macOS](https://img.shields.io/badge/macOS-14%2B-162948)](docs/setup.md)

**Give your script, app or agent control of one Mac window.** Raystep Driver reads the controls, checks them again before acting and tells you what it could verify. Use it from Swift, a terminal or an MCP client. No account, model key or Raystep app required.

[First edit](#try-a-real-edit) · [Swift](#use-swift) · [Codex and Claude Code](#connect-an-agent) · [Commands](docs/protocol.md) · [Benchmarks](BENCHMARKS.md) · [Privacy](SECURITY.md)

## Try a real edit

Use an Apple silicon Mac with macOS 14 or later and Swift 6.2 or later. This is a source preview. See [tested configurations](BENCHMARKS.md).

```sh
git clone https://github.com/raystepai/raystep-driver.git
cd raystep-driver
swift build -c release
.build/release/raystep-driver doctor
```

If either permission is missing, follow the [setup guide](docs/setup.md). Then open the disposable document and run the demo.

```sh
file="$(mktemp -d)/Raystep-demo.txt"
touch "$file"
open -a TextEdit "$file"
.build/release/raystep-driver demo
```

1. Select **TextEdit · Raystep-demo.txt** in the local picker. Choose **Background** and click **Share window**.
2. Check the proposed sentence and click **Allow once**.
3. Look in TextEdit for *A small step from Raystep.* The driver checks the value in the editor and ends sharing.

```json
{"reason":"Field value matched. Submission was not checked.","status":"verified"}
```

To have a second process check the document independently, run `swift scripts/benchmark.swift`. [See how it scores an edit.](BENCHMARKS.md)

## What should your agent do next?

| Result | What happened | Next step |
| --- | --- | --- |
| `verified` | The specific effect in the receipt was observed. | Observe again before the next action. |
| `not_sent` | A precondition failed or the person declined. | Read the reason. Discard the old view. |
| `sent_unconfirmed` | Input may have arrived, but the effect is uncertain. | Stop. Inspect the window. A person must clear the pause locally. |

A verified subject line can still disappear if a page resets its form. Raystep checks pending edits again before a follow-up action such as Save. Try the [reverting form](Examples/rollback.html). A button press alone never proves a message was sent.

## Connect an agent

Run either command from the checkout after building. The client starts its own local process over standard input and output.

**Codex**

```sh
codex mcp add raystep -- "$PWD/.build/release/raystep-driver" mcp
```

**Claude Code**

```sh
claude mcp add --transport stdio raystep -- "$PWD/.build/release/raystep-driver" mcp
```

Try asking your agent to do this with a blank TextEdit document open.

> Use Raystep to observe the window I share. Insert “Friday notes” once, report what you verified and stop sharing. Leave the document open.

The server offers three tools. **observe** requests a window and returns a single-use view. **act** proposes one action against that view. **stop** revokes sharing. The [protocol guide](docs/protocol.md) includes JSON examples, coordinate conventions, a terminal session and a browser exercise.

## Use Swift

Add the package and link its library product to your target.

```swift
.package(url: "https://github.com/raystepai/raystep-driver.git", exact: "0.1.0")
```

```swift
.product(name: "RaystepDriver", package: "raystep-driver")
```

From a running AppKit application, call the driver on the main actor.

```swift
import RaystepDriver

@MainActor
func firstEdit() async throws {
  let session = try await DriverSession.selectWindow()
  defer { session.stop() }
  let view = try await session.observe()
  let action = try DriverAction("type Friday notes")
  let result = await session.act(action, on: view.view)
  print(result.status.rawValue, result.reason)
}
```

The [standalone Swift example](Examples/FirstEdit) includes the AppKit event loop. Build and run it with `swift run --package-path Examples/FirstEdit FirstEdit`.

## What stays local

The person at the Mac selects a window. **Observe only** is the default. **Background** targets that window while you work elsewhere. **Drive** uses the foreground window and can move the pointer. A client cannot switch modes. Every standalone input needs local approval.

Press **Escape** or click **Stop sharing** to revoke access. An unanswered proposal expires after 60 seconds. Sharing ends after 30 minutes or when the connection closes.

The driver makes no model calls. A connected client can forward controls or screenshots to its own provider. Share only a window you are comfortable exposing. [Read the privacy and compatibility notes.](SECURITY.md)

## Driver or assistant?

Use this package when you already have a plan, a script or an agent. [Raystep](https://raystep.ai) is the paid Mac assistant for people who want to speak or type a goal and have it plan the work, remember context and run routines. The driver is free to use independently.

[Contribute](CONTRIBUTING.md) · [Report a problem](https://github.com/raystepai/raystep-driver/issues) · [Report a security concern privately](SECURITY.md) · [Apache 2.0](LICENSE) · [Attribution](NOTICE)
