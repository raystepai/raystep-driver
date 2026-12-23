# Raystep Driver releases

## 0.4.0 • 23 December 2026

* Swift clients can request the final value of a named checkbox with `Observation.setting(_:checked:)`. An already satisfied request produces no action.
* Each change stays bound to the original view. The driver rechecks the control before pressing and verifies the requested value afterwards. Existing local approval still applies.
* `ToggleRequest` also understands “enable” and “disable” followed by exact control names.
* When a page replaces controls during a read, the driver can try a fresh observation sooner. It never repeats input during this recovery.

## 0.3.0 • 23 December 2026

* The driver checks the visible page and its scroll area before offering a link. Browsers sometimes report offscreen links as one-pixel strips.
* Host apps can ask for suggestions near a point or a newly visible edge. The driver checks which control actually occupies the point. A suggestion alone never sends input.
* Navigation checks distinguish same-name links using their destinations, the active tab and the starting page. Readback can keep a visible passage alongside headings and navigation labels.
* The new page helpers use the Raystep SPI. Standalone actions still require local approval.
* The MCP server now reports the package release on initialization.

## 0.2.0 • 22 December 2026

* Swift clients can request explicit switch states with `ToggleRequest` and `Observation.nextToggle(for:)`. Matching switches need no input. Each proposed change works only on its original view and still requires local approval.
* The checked input path rechecks controls, edits, menus and document selections. It can detect a repeated submission of the same search in an unchanged field.
* Shared macOS support now includes spreadsheet addresses and cell checks, document readback and canvas editing. Host integrations can use these capabilities through the Raystep SPI. SPI is outside the stable API.
* The driver recognises checkout labels from visual and accessible controls and flags sensitive switches for review. Standalone inputs continue to require local approval.

## 0.1.0

Initial Swift package, command-line client, MCP server and local benchmark.
