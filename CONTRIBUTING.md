# Contributing

Start with a reproducible task on disposable data. Tell us the macOS and application versions, which mode you chose, what the driver reported and what the application actually did. Leave private content out of issues. Use [private reporting](SECURITY.md) for sensitive findings.

Write the smallest failing test first. Prefer a fix based on a control's capabilities. Try the same interaction in a second app. Explain why any app-specific exception is necessary. Keep input checks and verification in the driver so Swift, the CLI and MCP agree.

This repository owns macOS observation, control matching, input, verification and their tests. Make shared changes here first. Consumers should pin a tested release and keep product-specific decisions such as model selection in their own applications.

Run these checks locally before you submit a pull request. GitHub Actions runs only when maintainers push a release tag such as `v0.5.2`.

```sh
python3 benchmarks/test_score.py
swift test
swift build -c release
python3 scripts/test_stdio.py .build/release/raystep-driver
swift build --package-path Examples/FirstEdit
```

For a change to capture or input, run the [desktop benchmark](BENCHMARKS.md) before and after on the same Mac. Include stops, retries, changed focus, pointer movement and any result that appeared successful but was wrong. Never submit real desktop traces or screenshots.

## Maintainer releases

For changes shared with the Raystep Mac app, carry the work through both repositories. Test and merge the driver first. Update the changelog, MCP server version and Swift installation example together. Tag the tested commit and verify the release checks. Then update the app’s exact package pin and lockfile, run its integration checks and merge them. A local package override or a pushed branch is an intermediate result. If publication is pending, record the outstanding step and its owner. Keep private app data and code out of this repository.

By contributing you agree to license your contribution under [Apache 2.0](LICENSE).
