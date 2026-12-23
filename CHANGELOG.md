# Raystep Driver releases

## 0.5.5 • 23 December 2026

* A Drive host can ask the browser to scroll to a unique named link in the current document. The driver rechecks the link, page, visibility and masks, then verifies the original link with a fresh frame and a hit test. Scrolling never activates the link. A click requires a separate action.

## 0.5.4 • 23 December 2026

* When a web search replaces its editor during input, suppress the key release and let the existing same-form replacement check verify the new field. A redirect into an unrelated editor stays unconfirmed.
* Provide a bounded reading hint for aligned numeric comparisons in the redacted document. Missing columns suppress the row. The optional fast reader has no role in input, approval or validation.

## 0.5.3 • 23 December 2026

* Drive sends a named web search edit as one text event. Recheck focus and the exact value before releasing the key so a suggestion list can update without sending a release to a redirected editor.
* Verify a search field when its own linked suggestions appear in an attached nonmodal dialog. Other page controls remain outside the dialog. Submission is still a separate action.

## 0.5.2 • 23 December 2026

* Recognise repeated links to the same content when the address contains an item ID, pagination or source information. Keep the selected control and compare the entire destination, including the query.
* Distinguish different content destinations from equivalent links. Names alone cannot choose between different items. Popup, origin, address, visibility and input checks still apply.

## 0.5.1 • 23 December 2026

* When a form redirects the keyboard during an edit, an explicit focus request can still choose the next field. A redirect alone never authorises typing there. Asking again for the same editor still avoids a redundant input.

## 0.5.0 • 23 December 2026

* Request a selected option, an expanded or collapsed section, or a checked or unchecked switch in Swift, the CLI and MCP. Explicit requests check the control before and after input. Literal presses remain literal.
* Recognise native switches, radio segments, selectable list options and disclosures. Drive can click a disclosure with no press action after checking the foreground hit. Background stays within its existing input permissions.
* Matching focus and numbered text replacement requests can finish without repeating input. Insertions and submissions are separate actions.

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
