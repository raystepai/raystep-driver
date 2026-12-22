# Raystep Driver releases

## 0.2.0 • 22 December 2026

* Swift clients can request explicit switch states with `ToggleRequest` and `Observation.nextToggle(for:)`. Matching switches need no input. Each proposed change works only on its original view and still requires local approval.
* The checked input path rechecks controls, edits, menus and document selections. It can detect a repeated submission of the same search in an unchanged field.
* Shared macOS support now includes spreadsheet addresses and cell checks, document readback and canvas editing. Host integrations can use these capabilities through the Raystep SPI. SPI is outside the stable API.
* The driver recognises checkout labels from visual and accessible controls and flags sensitive switches for review. Standalone inputs continue to require local approval.

## 0.1.0

Initial Swift package, command-line client, MCP server and local benchmark.
