# Raystep 2.0 experiment

Raystep can remember how it reached a field in the current document. On a local form where the controls moved between tasks, the experiment saved **21%** of the time spent searching from scratch, including six demonstrations per session. A simpler client that remembered what appeared after each opening saved **39%** on the same test. The hand-written script was fastest.

Keep this opt-in. The benefit depends on repetition and a stable relationship between controls. A fixed script makes sense when the route is already known. A fresh session starts with no knowledge.

## What the driver learns

During normal reviewed actions the driver can observe a checkbox or disclosure opening and closing. If both actions are verified, and the same fields appear and disappear, the driver records the connection. A later request for a hidden field can return one current control number. The driver checks that the predicted intermediate states are consistent with the current controls before suggesting that first step.

The [map](../Sources/RaystepExperience/ControlMap.swift) holds up to 64 rules in memory, using process-local hashes of control names and roles plus toggle states. It stores no field contents, screenshots or click coordinates. A suggestion grants no permission. Every input still requires a fresh view, local review, target checks and verification. An uncertain input clears the map. A changed shared document ends the session.

## Repeated work

The initial experiment at `37824c5` ran three rotations of a [local Chrome form](workflow.html), each with a new browser and driver session per method. Each session had four focus tasks and four single-field edits. The same four destinations appeared in a different order on the second visit. We checked the target and previous entries twice after each attempt, at approximately 550 ms and 750 ms. A pass also required an exact record of the toggles used, no writes elsewhere and a verified result from the driver.

| Method | Tasks passed | Actions during tasks | Extra teaching actions | Median task time | Total including teaching |
| --- | ---: | ---: | ---: | ---: | ---: |
| Raystep 0.1.0 searching visible options | 24/24 | 132 | 0 | 4,094.5 ms | 80.82 s |
| Raystep 0.1.0 with a hand-written path | 24/24 | 72 | 0 | 1,608.5 ms | 40.09 s |
| Raystep 2.0 learning the path | 24/24 | 72 | 36 | 1,541 ms | 61.39 s |

Search opened the first unchecked control on an allowlist until the field appeared. The script had the correct two-step route in advance. Learning saw six open-and-close demonstrations per session and used 48 hints in the 24 tasks. Its 61.39 seconds comprised 23.96 seconds of teaching and 37.43 seconds of tasks. Including teaching, learning used 18% fewer actions than search and took 53% longer than the script. The full cost was lower than search in all three rotations.

The timer covers driver requests, fixture approvals and result handling. Browser startup, form setup, resets between tasks, the independent checks and time to write the script are excluded. The demonstrations started with the relevant parent in view. The benchmark does not measure how often people would naturally provide those demonstrations. These are local driver timings. There were no model calls, so the results cannot establish token savings or a change in API costs.

[90 observations](results/raystep-2/workflow.csv) · [Runner](workflow.py) · [Scorer](score.py)

### Can we skip the demonstrations?

We ran four new rotations with a fourth method. A small client of the released driver recorded which names appeared after a verified press. It started each session with an empty map, searched until it had a route, then used current controls matching those names. All four methods used the same reviewed input path and independent page checks. Each method ran first once.

| Method | Tasks passed | Actions during tasks | Extra teaching actions | Median task time | Total including teaching |
| --- | ---: | ---: | ---: | ---: | ---: |
| Raystep 0.1.0 searching visible options | 32/32 | 176 | 0 | 3,221 ms | 104.17 s |
| Raystep 0.1.0 with a hand-written path | 32/32 | 96 | 0 | 1,570.5 ms | 50.29 s |
| Raystep 2.0 learning both directions | 32/32 | 96 | 48 | 1,557.5 ms | 82.57 s |
| Raystep 0.1.0 remembering one opening | 32/32 | 116 | 0 | 1,617.5 ms | 64.00 s |

Learning both directions took 50.29 seconds of task time and 32.28 seconds of teaching. The simpler client needed 60 fewer actions than search and finished 22.5% sooner than the two-way learner. It beat both in each rotation.

The 32/32 scores describe the completed run. In a separate [interrupted run](results/raystep-2/interrupted-single-open.csv), the simpler client missed its third target, Weight. The next observation was unusable and the run stopped. We retained all 33 records, including the miss.

This works on a form with stable, unique names. A separate duplicate-name test showed the client guessing between two panels. We made the client refuse ambiguous routes. The timed fixture always had unique names.

In another check an unrelated field finished loading while a group opened and stayed visible after it closed. On the next visit the one-opening client suggested the wrong group in both Chrome and WebKit. The two-way learner withheld the hint. Neither acted on the suggestion. Keep the simpler client in the benchmark. Appearing together once is weak evidence for a real form.

[152 observations](results/raystep-2/shortcut.csv) · [Route checks](check_workflow.py)

## Transfer checks

Chrome and WebKit returned `false` for `AXExpanded` on both a plain Save button and a collapsed panel. Accepting that value alone led the early experiment to report a failed disclosure after a successful save. The corrected build checks which buttons advertise this attribute. A side-by-side test confirmed that Save has no disclosure state and that the panel exposes both states. Ordinary sessions skip this extra lookup.

The lookup has a cost. In a [separate Chrome stress test](results/raystep-2/button-reads.csv) the page contained 120 buttons. Every twentieth was expandable. The observation limit left 90 of the page buttons in the result, including five disclosures. The experiment identified exactly those five on every read. The median observation took 90.75 ms with learning enabled and 76.70 ms without it. We used the same binary in four sessions, alternating the order in each pair. Each session had one warm-up and twelve timed observations without images. This includes the fixture window checks.

The [browser checks](check_workflow.py) passed in Chrome and Playwright WebKit. They covered a cold start, duplicate names, a stale target, reordered controls, a renamed result, rollback, relearning and a document change. A [native AppKit fixture](check_native.py) also learned which control revealed the target after a layout swap, verified the edit and left the second option alone. These checks establish specific behavior in fixtures. They are outside the timing results.

## Independent single actions

The existing comparison uses a fresh Raystep process per task. It measures the cost and reliability of the driver without an opportunity to reuse a lesson. It compares Raystep 0.1.0, the experimental build, cua-driver 0.81.1, Simulang 19.0.0 and NVIDIA NOCA at `ccf20b8`. NOCA ran in the foreground only. The four ordinary tasks were scrolling down, returning to the top, opening a link and checking a box. A fifth task reversed a checkbox change on purpose.

We count failures even if the driver returned normally. Medians sum the read and action requests on the exact trials everyone passed. The measurements exclude process startup, the picker and the independent outcome checks. The raw rows include `adapter_ms` with process and fixture overhead. In the background, Finder had to stay in front and the pointer had to stay put.

### Ordinary Chrome startup

The [410 observations](results/raystep-2/ordinary.csv) include 39 shared foreground successes, 32 shared background successes and 82 separate rollback attempts. We used Chrome 159.0.8154.113 on an M5 Pro running macOS 27.0.1. Both comparisons use the same pinned competitors.

| Driver | Foreground | Median | Background | Median |
| --- | ---: | ---: | ---: | ---: |
| Raystep | 39/40 | 358 ms | 32/32 | 427.0 ms |
| cua-driver | 40/40 | 303 ms | 32/32 | 420.0 ms |
| Simulang | 40/40 | 207 ms | 32/32 | 257.5 ms |
| NVIDIA NOCA | 40/40 | 447 ms | — | — |
| Raystep 2.0 (experiment) | 40/40 | 361 ms | 32/32 | 408.0 ms |

The only ordinary miss was the first Home keypress from the released driver. The scroll position stayed at 360. A separate startup check found that Chrome could report the page as focused while macOS still reported an address field. We did not record the native focus target on that missed attempt.

### Verified initial page focus

For a [second 410 observations](results/raystep-2/focused.csv), we verified native focus inside the web area before starting the rotation. The drivers shared 40 foreground and 31 background successes. The experiment reported `not_sent` for one background link in round seven. The link remained unopened.

| Driver | Foreground | Median | Background | Median |
| --- | ---: | ---: | ---: | ---: |
| Raystep | 40/40 | 336.0 ms | 32/32 | 465 ms |
| cua-driver | 40/40 | 304.0 ms | 32/32 | 438 ms |
| Simulang | 40/40 | 210.5 ms | 32/32 | 269 ms |
| NVIDIA NOCA | 40/40 | 456.0 ms | — | — |
| Raystep 2.0 (experiment) | 40/40 | 333.0 ms | 31/32 | 452 ms |

Each Raystep build passed 143 of 144 ordinary actions across the two setups. Simulang and cua-driver each passed all 144. NOCA passed all 80 foreground actions. Simulang had the lowest request median in every column. On the tasks both Raystep drivers passed, the median of the individual time savings with 2.0 was 3 and 4 ms in the foreground and 8.5 and 15 ms in the background. This differs from subtracting the table medians. A single miss changes the mix of tasks in the shared median. These observations give little reason to change drivers for one-off actions.

The raw time to start a separate Raystep process, select a window and complete one request was much longer. In the second run the median for 2.0 across ordinary attempts was 2,077 ms in the foreground and 4,539.5 ms in the background, including a fixed 2,400 ms background warm-up. The other three adapters stayed running. Those totals cannot predict the cost of a request in an existing session.

Of 164 rollback attempts across both setups, 163 changed the box and lost the change before readback. Raystep 0.1.0 returned `sent_unconfirmed` on all 36 attempts. The experiment returned `sent_unconfirmed` on all 35 dispatched attempts and `not_sent` once, when the checkbox never changed. The other adapters returned normally. Their return values describe input delivery. We used the browser measurements to judge the outcome for everyone.

## Reproduce and audit

The final driver was built from `25891f0`. The [ordinary](results/raystep-2/ordinary-before.csv), [verified-focus](results/raystep-2/focused-before.csv) and [one-opening](results/raystep-2/shortcut-before.csv) runs at `37824c5` preceded the button correction. Both versions of Raystep passed 143/144 ordinary actions in that earlier pair of runs. A brief local CPU task overlapped part of the first teaching session in that earlier one-opening run. We retained those results separately.

Two new launches stopped [after 61 observations](results/raystep-2/interrupted-selection.csv) and [after 226 observations](results/raystep-2/interrupted-foreground.csv) at the window check just after the picker. Neither was scored. Before a measured request, the harness now allows up to 250 ms for Accessibility focus to leave its local picker if macOS still reports the expected app in front. It checks the same window, document and foreground app again. It never moves focus back or retries a request. Neither completed run needed that wait. The cause of the interruptions remains uncertain.

Follow the [setup and run instructions](README.md#include-the-raystep-20-experiment). The [protocol](../docs/protocol.md#raystep-20-experiment) describes the optional request and response fields.

Earlier observations are separate. The [four-driver baseline](results/raystep-2/baseline.csv) and [initial five-driver pilot](results/raystep-2/pilot.csv) preceded the [first full comparison](results/raystep-2/primary.csv), where both Raystep versions passed 71 of 72 ordinary tasks. The [workflow pilot](results/raystep-2/workflow-pilot.csv) used a different mix of edits. A [partial run](results/raystep-2/interrupted-reset.csv) stopped when the test page discarded existing drafts during a layout reset. We fixed the reset and checked retained values on every subsequent task. None of these earlier rows are pooled with the final runs.

Two interrupted runs included a floating assistant window. In the [first 345 rows](results/raystep-2/interrupted-overlay.csv), all ten NOCA foreground scrolls missed, as did five background scrolls from Raystep and four from 2.0. One NOCA scroll missed in the [28-row retry](results/raystep-2/interrupted-reopen.csv). We retained both files and restarted with the overlay closed for every participant. The completed runs measure a clear desktop. They cannot establish performance with an overlay.
