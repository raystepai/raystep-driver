# Reproduce the comparison

[Results and limits](../BENCHMARKS.md) · [Standalone observations](results/standalone.csv) · [Earlier website observations](results/browser-2026-12.csv)

## Check the numbers on any computer

From the repository root with Python 3.10 or newer, run the following commands. They only read the checked-in CSV files.

```sh
python3 benchmarks/test_score.py
python3 benchmarks/score.py
```

The [scorer](score.py) pairs attempts before calculating medians. A missing driver or duplicate row fails the comparison. An attempted action stays in the denominator even when the driver returns an error. Each driver gets credit for what actually happened on the page.

## Run a new standalone comparison on a Mac

**This test takes over the pointer and switches between Chrome and Finder.** Use an idle test desktop. The runner creates a disposable Chrome profile and opens only [fixture.html](fixture.html). It uses macOS Accessibility to operate the real Raystep picker and accept the fixed test actions. By running with `--run` you authorize those inputs in the test window. The observer checks the browser PID, unique window title, window number, bounds, local page and foreground application. Press Control-C in the terminal to stop. A switch to an unrelated app interrupts the test. If a background input brings the test window forward, the trial fails and the runner restores Finder before continuing.

Use an Apple silicon Mac with Google Chrome, at least 1,500 × 900 points on the primary screen, Swift 6.2+, Python 3.13, Node.js, npm and Git. Use an English desktop. Grant the terminal [Accessibility and Screen Recording](../docs/setup.md). Close Finder windows so they won't cover Chrome. Keep any unrelated windows with private material closed. Drivers run locally, but installing dependencies and vendor update checks can use the network.

### Prepare the drivers

Run once from a fresh checkout of this repository. The benchmark imports no code from the Raystep assistant. The driver release and the other three projects are installed separately under the ignored `.local` directory. Review each project's licence before use.

```sh
mkdir -p .local/comparison
lab="$PWD/.local/comparison"
python3.13 -m venv "$lab/venv"
"$lab/venv/bin/python" -m pip install -r benchmarks/requirements.txt

git clone --depth 1 --branch v0.1.0 https://github.com/raystepai/raystep-driver.git "$lab/driver"
test "$(git -C "$lab/driver" rev-parse HEAD)" = 7dc6f004f57f99d7741ad01e266f98ae4ea5071f
swift build -c release --package-path "$lab/driver" --product raystep-driver

curl -fL https://github.com/trycua/cua/releases/download/cua-driver-rs-v0.81.1/cua-driver-rs-0.81.1-darwin-universal-binary.tar.gz -o "$lab/cua.tgz"
echo "34c931d2bc803cdc64ecc989844c1ee2775ab1591d4636aa69697b39211ffe67  $lab/cua.tgz" | shasum -a 256 -c - &&
  tar -xzf "$lab/cua.tgz" -C "$lab" cua-driver

npm install --prefix "$lab/sim" --no-save @simular-ai/simulang-js@19.0.0 @simular-ai/simulang-js-darwin-arm64@19.0.0
git clone --filter=blob:none --no-checkout https://github.com/NVIDIA/NOCA.git "$lab/NOCA"
git -C "$lab/NOCA" sparse-checkout set controllers
git -C "$lab/NOCA" checkout --detach ccf20b80fa8633a611d3690a40a612aca763dc09
```

### Run and score

```sh
lab="$PWD/.local/comparison"
export RAYSTEP_DRIVER="$lab/driver/.build/release/raystep-driver"
export CUA_DRIVER="$lab/cua-driver"
export SIMULANG="$lab/sim"
export NOCA="$lab/NOCA"
"$RAYSTEP_DRIVER" doctor
out="$lab/run-$(date +%s).csv"
"$lab/venv/bin/python" benchmarks/run.py --run "$out" &&
  "$lab/venv/bin/python" benchmarks/score.py "$out"
```

Check both permissions in the diagnostic before starting. The run takes several minutes. The output path must be new. A full run rotates each driver through every position twice per mode. For a shorter check use `--blocks 1`. Keep interrupted files separate. To rerun just one mode in a new window, pass `--mode foreground` or `--mode background` with a fresh output path. To compare two complete mode files, keep the header from the first file.

```sh
{ cat foreground.csv; tail -n +2 background.csv; } > both.csv
python3 benchmarks/score.py both.csv
```

The published run uses the completed foreground block from the first launch and a new background block. We retained [the interrupted rows](results/interrupted.csv) separately. They play no part in the scores.

### Include the Raystep 2.0 experiment

Use the same Mac, permissions, pinned drivers and environment variables above. Keep `RAYSTEP_DRIVER` pointed at 0.1.0. Build the second binary from this checkout. The following commands take over the desktop using only local test windows. Use a fresh output path for each run.

```sh
swift build -c release --product raystep-driver
export RAYSTEP_2_DRIVER="$(swift build -c release --show-bin-path)/raystep-driver"
"$RAYSTEP_2_DRIVER" doctor
py="$lab/venv/bin/python"
"$py" benchmarks/run.py --run --raystep-2 "$lab/ordinary.csv"
"$py" benchmarks/run.py --run --raystep-2 --page-focus "$lab/focused.csv"
"$py" benchmarks/check_workflow.py --run
"$py" benchmarks/check_native.py --run
"$py" -m playwright install webkit
"$py" benchmarks/check_workflow.py --run --webkit
"$py" benchmarks/workflow.py --run "$lab/workflow.csv"
"$py" benchmarks/workflow.py --run --shortcut "$lab/shortcut.csv"
for run in ordinary focused workflow shortcut; do
    "$py" benchmarks/score.py "$lab/$run.csv"
done
```

The experiment adds one participant in each mode. Before the first observation, `--page-focus` brings the local page forward, runs its normal setup and verifies that keyboard focus is inside the web area. Keep that run separate. The [workflow experiment](RAYSTEP-2.md) reuses a session within each block, includes teaching costs and checks outcomes directly in [a second local form](workflow.html). Its optional `--shortcut` run adds a client of the released driver that remembers the names revealed by each successful press. It starts without a route and pays for its own search.

## What the adapters do

| Driver | Interface and settings |
| --- | --- |
| [Raystep Driver 0.1.0](https://github.com/raystepai/raystep-driver/releases/tag/v0.1.0) | Unmodified release build, `session` over stdio. Start a fresh share for each independent trial. Select Drive or Background, then request a fresh view with its image. Send a single click, Home or a 240-point downward scroll. [Local review](local_review.py) matches the fixture and proposal before accepting. |
| [cua-driver 0.81.1](https://github.com/trycua/cua/releases/tag/cua-driver-rs-v0.81.1) | Direct MCP over stdio, temporary home, telemetry disabled. Call `get_window_state` then `click`, `press_key` or `scroll` with amount 3 and `post_action_wait=none`. Use foreground delivery in front and the default route in the background. |
| [Simulang 19.0.0](https://github.com/simular-ai/simulang-js/tree/v19.0.0) | [Node adapter](simulang.cjs) reads the screenshot and accessibility snapshot, then uses the window and keyboard APIs. Move the virtual or physical pointer to the target before scrolling. Use 6 wheel units in front and 3 in the background. |
| [NVIDIA NOCA at ccf20b8](https://github.com/NVIDIA/NOCA/tree/ccf20b80fa8633a611d3690a40a612aca763dc09) | [Python adapter](noca.py) uses the Mac visual controller, physical input lease, window checks and Quartz executor. Capture a JPEG, then click, press Home or send a wheel delta of −6. The selected executor uses foreground input, so the background comparison has three participants. |

The [runner](run.py) gives each driver the same target as a fraction of the window and converts it to the driver's units. Playwright prepares the page and measures outcomes. The four drivers send their own input. No model calls, task planning, text entry, purchases or network navigation are part of the fixture.

## Read the data

- Each row is one attempt. `round`, `task` and `mode` identify a matched group. `order` records which driver went first, second, third or fourth.
- `first` and `second` are the scroll offset or a binary page-state check. `changed` records a checkbox change event even if the page later undid it. `focus` and `pointer` compare the foreground app and pointer after the attempt and after the second reading. A value of 1 means unchanged at those checks.
- `response` stores the Raystep receipt or an adapter's return category. `returned` means the call completed normally. A successful input call alone makes no promise about the final page state.
- `read_ms` and `send_ms` measure the two timed requests. `adapter_ms` includes additional fixture checks and, for Raystep, the fresh process, picker, initial share, background preparation and shutdown. The other processes remain open throughout the run. The independent page checks happen afterwards.
- The [earlier website CSV](results/browser-2026-12.csv) uses a different schema. Group by site, browser and action. Exclude a group if any driver has `outcome=skip`. The original sites can change. The archive supports rescoring those observations. The local fixture runs a new controlled experiment.
