# Mac driver benchmarks

[Run the comparison](benchmarks/README.md) · [Standalone CSV](benchmarks/results/standalone.csv) · [Website CSV](benchmarks/results/browser-2026-12.csv) · [Check one TextEdit edit](#one-textedit-insertion)

We ran these studies ourselves. Each measures scripted input on one Mac. No AI planner or model calls were involved. The CSV files include misses and the responses we received.

## Mac app integration with 0.2.0

On 22 December 2026 we compared the Mac app's checked input path before and after it imported [Raystep Driver 0.2.0](https://github.com/raystepai/raystep-driver/releases/tag/v0.2.0). We ran the same scripts on one Apple silicon Mac with macOS 27.0.1. Both builds completed 61/71 tasks. Times below are medians of successful attempts. With one small run per build, we can't infer a speed change from these differences.

| Task | Before | Median | With 0.2.0 | Median |
| --- | ---: | ---: | ---: | ---: |
| Everyday tasks | 12/12 | 549 ms | 12/12 | 564 ms |
| Caret placement | 5/5 | 440 ms | 5/5 | 477 ms |
| Browser with part of the page visible | 6/6 | 696.5 ms | 6/6 | 703 ms |
| Foreground controls | 8/8 | 469 ms | 8/8 | 550.5 ms |
| Background surfaces | 2/4 | 987.5 ms | 2/4 | 932 ms |
| Foreground writing | 14/18 | 370.5 ms | 14/18 | 375.5 ms |
| Background writing | 14/18 | 480 ms | 14/18 | 478.5 ms |

Both builds missed two background drawing tasks and eight suggestion checks. The text arrived, but the pages waited for a key release. A synthetic release can reach another control if focus changes.

We kept 15 adversarial form trials per build separate. In one run, `staleEdit` changed the second field while the app filled the first. The driver test preapproved each individual edit. It saved the requested value over the intervening change, so a matching final value alone would have been a misleading success. We give it no credit. The app's grouped tool path preserved all four intervening changes in [eight separate replays](https://raystep.ai/static/grouped-edits-20261222.csv), filled two blank forms and kept both existing values after we declined replacement.

To check the table, download the [366 observations](https://raystep.ai/static/driver-import-20261222.csv). Use phases `initial` for the original app and `pinned` for `driver-0.2.0`, excluding `local-import` and `forms`. The file includes the intermediate build and additional writing trials. Two interrupted setup attempts produced no action rows. The earlier four-driver comparison below still uses 0.1.0.

## Standalone drivers on a local page

We ran [Raystep Driver 0.1.0](https://github.com/raystepai/raystep-driver/releases/tag/v0.1.0), cua-driver 0.81.1, Simulang 19.0.0 and NVIDIA NOCA at `ccf20b8` on 21 December 2026. The machine was an Apple M5 Pro with macOS 27.0.1 and Chrome 159.0.8154.112. [Driver versions, adapters and commands](benchmarks/README.md#what-the-adapters-do) are available with the data.

The [fixture](benchmarks/fixture.html) ran in a disposable Chrome profile. Four tasks had a reachable goal. We also ran a fifth task designed to undo the input. It tests what a caller learns when an action fails. We report it separately.

| Task | Independent pass condition |
| --- | --- |
| Scroll down | Starting at the top, the page moved down by at least 32 CSS pixels. |
| Return to top | Starting 360 pixels down, the Home key brought the offset to zero. |
| Open a link | The URL fragment changed to `#chapter` and the destination row was fully in view. |
| Check a box | The checkbox stayed checked. |

Playwright prepared each trial, set initial focus in the document and read the result 550 ms and 750 ms after the adapter finished. Both readings had to pass. We also checked the active app. In Background we required Finder to stay in front and the pointer to remain at its original position at both checks. This detects changes at the sampling points. A brief movement between them could go undetected.

The drivers took turns going first. Two rotations gave each driver eight foreground rounds and each background participant six rounds. We changed the horizontal position of the controls across rounds. Each driver received the same coordinates within a round, converted to its own units. The NOCA adapter uses physical foreground input, so we did not run it in Background.

We finished all 160 foreground attempts. The [first background run](benchmarks/results/interrupted.csv) stopped after 12 actions when the foreground check failed during Simulang's Home trial. We could not determine the cause. We excluded all 12 rows, opened a fresh window and ran the background block again. Earlier setup checks tested window selection, page focus and background detection before scoring.

| Driver | Foreground | Median | Background | Median |
| --- | ---: | ---: | ---: | ---: |
| Raystep | 31/32 | 395 ms | 18/24 | 385 ms |
| cua-driver | 32/32 | 294 ms | 24/24 | 447 ms |
| Simulang | 32/32 | 266 ms | 22/24 | 299 ms |
| NVIDIA NOCA | 30/32 | 454 ms | — | — |

The medians compare the 29 foreground and 17 background task and round pairs that every participating driver completed. The runs were short and system load varied. Treat the timings as observations from this setup.

- **Foreground.** Raystep sent Home once without moving the page. It reported the action as unconfirmed. The NOCA adapter reported errors on one scroll and one link. Both count as misses. We could not isolate those adapter errors to the library.
- **Background.** All six Raystep downward scrolls left the page at the top. The CLI reported each one as unconfirmed. The Home trials started from a separately prepared offset, so an unsuccessful scroll could not turn a later Home trial into a pass.
- **Pointer movement.** In the second background round, the pointer moved during Simulang's scroll and Home trials. Both page outcomes were correct. We cannot attribute the movement to the driver. Both count against the strict score. Counting page state alone, Simulang and cua-driver each passed 24/24 and Raystep passed 18/24.

### What the timing covers

Each time combines one window read and one action, measured in the caller. It includes the local process boundary, the driver's own waits and, for Raystep, the command and automated approval in the real review panel. The adapters use different screenshot sizes and accessibility representations. Raystep returns the image over stdio. The Simulang and NOCA helpers capture locally and return a status. These costs matter when choosing an interface.

We warmed the adapters before timing. Each Raystep trial started a new session so an uncertain input could never carry into another test. We excluded process launch, window selection, the initial observation and a 2.4 s background preparation interval for Chrome Accessibility. The other processes stayed open. Including that setup, Raystep’s median elapsed time across all regular trials was 2,153 ms in front and 4,560 ms in the background (see `adapter_ms`). Page preparation and the independent outcome checks are outside the timing. Do not use the medians to estimate cold startup or a full workflow.

### What if the page undoes the action?

The second checkbox resets itself 200 ms after a change. The page records whether it received the change event. We then check whether the box stayed checked and compare that with what the caller heard.

All 50 clicks fired the change event and all 50 boxes reverted. Raystep returned `sent_unconfirmed` in all 14 of its trials. The other adapters returned normally in 36 trials, including 14 each for cua-driver and Simulang and eight for NOCA. On the ordinary checkbox, Raystep returned `verified` in all 14 trials and both readings agreed.

Across the four regular tasks, Raystep verified 22 of its 49 successful outcomes. The other 27 successes and all seven misses were unconfirmed. A caller that treats every unconfirmed result as a failure will undercount completed work. A caller that retries blindly risks repeating it.

A normal return from a mouse or keyboard API describes input delivery. Check the app before continuing.

## Earlier study across 149 websites

In December 2026 we compared scrolling down, returning to the top and opening links across Chrome and Safari. We tried 157 sites. Of 942 possible site, browser and action combinations, 283 had at least one skipped observation. We left those groups out for all four drivers. That left 659 matched actions per driver on 149 sites. The [original report](https://raystep.ai/compare) breaks them down by site.

| Driver | Passed | Success rate | Median on shared successes |
| --- | ---: | ---: | ---: |
| Raystep | 597/659 | 90.6% | 224 ms |
| cua-driver | 597/659 | 90.6% | 330 ms |
| Simulang | 595/659 | 90.3% | 406 ms |
| NVIDIA NOCA | 599/659 | 90.9% | 420 ms |

Times cover the 585 actions all four passed. We rotated the starting order and used a fresh tab per driver. The checked Raystep driver ran inside the test app. The others used local adapters, which can add overhead. We used cua-driver 0.81.1 with direct MCP and `post_action_wait=none`, Simulang 19.0.0 and the NOCA Mac controller at `ccf20b8`. **These timings predate the standalone release.**

The harness tracked moving page landmarks or image regions. Returning to the top had to undo the measured scroll within 24 points. A link needed the expected destination and a changed title or document. We counted a confirmed outcome even when a driver warned. Each combination ran once and the sites can change. The small spread in pass rates gives little reason to rank the drivers by accuracy.

### Where the responses disagreed with the page

| Driver | Misses after a normal return | Passes despite a warning |
| --- | ---: | ---: |
| Raystep | 26 of 62 misses | 15 |
| cua-driver | 61 of 62 misses | 0 |
| Simulang | 64 of 64 misses | 0 |
| NVIDIA NOCA | 60 of 60 misses | 0 |

A normal return and a verification claim are different. On 11 of the 292 matched downward scrolls, Raystep marked the scroll verified and the independent observer could not confirm it. We count those disagreements as misses. The CSV separates the response, the observer's evidence and Raystep's scroll verification flag.

## One TextEdit insertion

```sh
swift build -c release
swift scripts/benchmark.swift
```

This opens a blank file in a new TextEdit instance. Select the named document, choose Background and approve one insertion. The scorer reads the editor's entire value directly through Accessibility on return and again 600 ms later. It requires both values to match and a verified receipt. It exits unsuccessfully on a mismatch, a refusal or an unconfirmed result. Close the disposable document afterwards.

The [browser exercise](docs/protocol.md#try-a-page-that-undoes-an-edit) tests the opposite case. The form deliberately undoes its own edit. The correct next action is to stop before Save.

## Extraction check in the Mac app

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

The 108-attempt extraction check uses the app integration harness. You can run the TextEdit scorer, the reverting form and `swift test` with just this package. To repeat the separate four-driver experiment, follow the [Chrome fixture instructions](benchmarks/README.md).

The package targets macOS 14. The interactive checks above ran on macOS 27.0.1. Runtime behavior on macOS 14 remains unverified. Please include OS and app versions when reporting differences.
