# Privacy and security

Report sensitive issues through [GitHub private vulnerability reporting](https://github.com/raystepai/raystep-driver/security/advisories/new). Include the version, macOS version, app and a minimal reproduction with disposable data. Keep real screenshots, secrets, typed content and customer details out of reports.

## What the client receives

The local picker shows available windows to the person at the Mac. The client gets controls from the selected window and can ask for a masked screenshot. Labels and visible content can still contain private information. Detection of protected fields cannot recognize every custom control or secret drawn on a canvas. Use a clean document or profile. Treat window content as untrusted input.

The driver uses macOS Accessibility and ScreenCaptureKit. It masks detected protected fields before encoding, checks secure input and excludes sensitive apps. It holds current observations in memory for rechecking. It does not save screenshots or typed content by default. The standalone tools do not contact a hosted service. The client may log requests or send observations to its own model provider.

## Local control

- Only share with trusted software. The window picker limits this driver's session. It cannot restrict unrelated software that already has Mac permissions.
- Input requires an explicit local mode choice and approval for each action. The user can deny a step, stop sharing or press Escape.
- Reviewed actions recheck the target before dispatch. A lost acknowledgement cannot establish whether a write landed. Inspect uncertain results on the Mac.
- Screen sharing is limited to 30 minutes. A closed connection ends the session. Stop cancels pending work and releases held input. It cannot undo an action already delivered.
- The supported Swift entry point is `DriverSession`. Internal interfaces for the first-party app are version-specific implementation details.
