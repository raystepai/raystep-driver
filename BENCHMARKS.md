# Check the result in the app

## One TextEdit insertion

```sh
swift build -c release
swift scripts/benchmark.swift
```

This opens a blank file in a new TextEdit instance. Select the named document, choose Background and approve one insertion. The scorer reads the editor's entire value directly through Accessibility on return and again 600 ms later. It requires both values to match and a verified receipt. It exits unsuccessfully on a mismatch, a refusal or an unconfirmed result. Close the disposable document afterwards.

The [browser exercise](docs/protocol.md#try-a-page-that-undoes-an-edit) tests the opposite case. The form deliberately undoes its own edit. The correct next action is to stop before Save.

## What we measured

On 21 December 2026 we ran scripted actions on one Apple silicon Mac with macOS 27.0.1. No planner or model calls were involved. The comparison used the Mac app's checked input path before and after moving that path into the package. It preapproved the synthetic tasks and checked the resulting app state independently. It measures the driver, excluding time spent on manual review. The separate TextEdit and Chrome exercises above use the standalone interfaces.

| Background task | Before | Shared driver |
| --- | ---: | ---: |
| Everyday Chrome, Calculator and TextEdit | 47/48 | 48/48 |
| Browser grid and drawing | 8/16 | 8/16 |
| Insertion around accents, digits and emoji | 20/20 | 20/20 |
| Chrome completely covered | 15/24 | 16/24 |
| **Total** | **90/108** | **92/108** |
| Wrong final state without a warning | 0 | 0 |
| Focus changes / pointer changes | 0 / 0 | 0 / 0 |
| Successful attempts, median / p90 | 565.5 / 1,239 ms | 564.5 / 1,215 ms |

A pass required the app to reach the expected state twice, the driver to report no error, and the foreground and pointer to stay unchanged. Failures with an explicit stop count against completion. The 16 shared-driver stops were eight diagonal canvas strokes, four covered drags and four covered scrolls. The original run also lost a Calculator fixture and stopped on a covered search. The two extra completions do not establish an accuracy improvement. Earlier runs interrupted by foreground activity or pointer movement were excluded from this idle comparison.

In separate trials, both versions completed 8/8 foreground Drive tasks and 24/24 everyday background tasks with the private SkyLight event route disabled. These results cover the tested controls on one Mac. They do not establish universal app compatibility or a general speed advantage.

## Reproducibility and limits

The full 108-attempt comparison uses the app integration harness. This checkout includes the independent TextEdit scorer, the reverting form, and synthetic tests for movement, landing evidence, privacy and session behavior. Run `swift test` for the automated suite. No third-party driver is needed.

The package targets macOS 14. The interactive checks above ran on macOS 27.0.1. Runtime behavior on macOS 14 remains unverified. Please include OS and app versions when reporting differences.
