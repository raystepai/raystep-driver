![Raystep Driver — Mac controls with readback](docs/driver.svg)

[![Checks](https://github.com/raystepai/raystep-driver/actions/workflows/checks.yml/badge.svg)](https://github.com/raystepai/raystep-driver/actions/workflows/checks.yml)
[![License](https://img.shields.io/badge/license-Apache_2.0-blue)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6.2%2B-f05138)](Package.swift)
[![macOS](https://img.shields.io/badge/macOS-14%2B-162948)](docs/setup.md)

**Give your script, app or agent control of one Mac window.** Raystep Driver reads the controls, checks them again before acting and tells you what it could verify. Use it from Swift, a terminal or an MCP client. No account, model key or Raystep app required.

[First edit](#try-a-real-edit) · [Swift](#use-swift) · [Codex and Claude Code](#connect-an-agent) · [Commands](docs/protocol.md) · [Compare drivers](#how-do-the-drivers-compare) · [Privacy](SECURITY.md)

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

## How do the drivers compare?

The Mac app completed **61 of 71** scripted tasks both before and after importing 0.2.0. [See the timings, ten misses and separate form checks](BENCHMARKS.md#mac-app-integration-with-020). The [Research articles](https://raystep.ai/research) cover the experiments behind the driver.

We tested Raystep Driver 0.1.0, cua-driver 0.81.1, Simulang 19.0.0 and NVIDIA NOCA at `ccf20b8` on the same local Chrome page. Each had to scroll down, return to the top, open a link and check a box. We read the page twice after every action. Background trials also required Finder to stay in front and the pointer to stay put.

| Driver | Foreground | Median | Background | Median |
| --- | ---: | ---: | ---: | ---: |
| Raystep | 31/32 | 395 ms | 18/24 | 385 ms |
| cua-driver | 32/32 | 294 ms | 24/24 | 447 ms |
| Simulang | 32/32 | 266 ms | 22/24 | 299 ms |
| NVIDIA NOCA | 30/32 | 454 ms | — | — |

Medians cover reading the window and acting on the 29 foreground and 17 background attempts every participant passed. The timer includes the test harness operating Raystep’s approval panel. It excludes setup. We tested on one Mac. The NOCA adapter uses foreground input.

Raystep missed one Home key and all six background scrolls. It flagged each miss as unconfirmed. Simulang reached the right page state on all 24 background tasks. The pointer moved during two of them, and we couldn’t determine why.

**What if the page undoes a click?** A separate checkbox reset itself after 200 ms. Raystep returned `sent_unconfirmed` on all 14 reversals and `verified` on all 14 ordinary checkbox trials. The other adapters returned normally on the reversals. A normal return can mean the driver sent the click, even if the page later undid it.

<details>
<summary>Earlier comparison across 149 websites in Chrome and Safari</summary>

Each driver attempted the same 659 browser actions. NVIDIA NOCA completed the most. Raystep had the lowest median driver time on the 585 actions all four completed.

| Driver | Passed | Success rate | Median on shared successes |
| --- | ---: | ---: | ---: |
| Raystep | 597/659 | 90.6% | 224 ms |
| cua-driver | 597/659 | 90.6% | 330 ms |
| Simulang | 595/659 | 90.3% | 406 ms |
| NVIDIA NOCA | 599/659 | 90.9% | 420 ms |

This study predates v0.1.0. Raystep ran in the test app and the other drivers used local adapters, which can add overhead. These times cannot predict standalone CLI performance. [See the method and misses](BENCHMARKS.md#earlier-study-across-149-websites).

</details>

[Full results and limits](BENCHMARKS.md) · [Reproduce the test](benchmarks/README.md) · [Download the trials](benchmarks/results/standalone.csv)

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
.package(url: "https://github.com/raystepai/raystep-driver.git", exact: "0.5.4")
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

### Set a switch by its end state

For a request like “Turn on captions”, the switch might already be on. Ask for a single change and read the new state after local approval.

```swift
@MainActor
func enableCaptions(_ session: DriverSession) async throws {
  guard let goal = ToggleRequest("Turn on captions") else { return }
  let before = try await session.observe()
  guard let action = try before.nextToggle(for: goal) else { return } // Already on
  let result = await session.act(action, on: before.view)
  guard result.status == .verified else {
    print(result.reason)
    return
  }
  let after = try await session.observe()
  if try after.nextToggle(for: goal) != nil { print("Check the switch on the Mac.") }
}
```

Each name needs one visible checkbox with a readable state. A missing or ambiguous target throws. The action belongs to the observation that produced it. For several named switches, check the whole request again after each verified change. Stop on an unconfirmed result.

If your planner already knows the control number and the requested result, use `try before.setting(3, checked: true)`. A matching state returns `nil`. Otherwise, pass the returned action and the same view to `session.act`. The driver rechecks the control after review and verifies the requested value after dispatch. A literal press still means one press. Only use an inferred state when you know the user asked for a change.

For a named option use `try before.setting(3, intent: .select)`. For a section use `.expand` or `.collapse`. A missing state is unknown. Only a readable match can produce a no-op. See [the command reference](docs/protocol.md) for the same operations in the CLI and MCP.

## What stays local

The person at the Mac selects a window. **Observe only** is the default. **Background** targets that window while you work elsewhere. **Drive** uses the foreground window and can move the pointer. A client cannot switch modes. Every standalone input needs local approval.

Press **Escape** or click **Stop sharing** to revoke access. An unanswered proposal expires after 60 seconds. Sharing ends after 30 minutes or when the connection closes.

The driver makes no model calls. A connected client can forward controls or screenshots to its own provider. Share only a window you are comfortable exposing. [Read the privacy and compatibility notes.](SECURITY.md)

## Driver or assistant?

Use this package when you already have a plan, a script or an agent. [Raystep](https://raystep.ai) is the paid Mac assistant for people who want to speak or type a goal and have it plan the work, remember context and run routines. The driver is free to use independently.

[Contribute](CONTRIBUTING.md) · [Report a problem](https://github.com/raystepai/raystep-driver/issues) · [Report a security concern privately](SECURITY.md) · [Apache 2.0](LICENSE) · [Attribution](NOTICE)
