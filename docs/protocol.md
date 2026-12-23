# Window protocol

Both transports keep one session in a local subprocess. Send one request per line and wait for its response. Stop can interrupt a pending request. Start a new process to share a different window or change modes.

## Terminal

Run `.build/release/raystep-driver session`. Enter the following lines one at a time, replacing the example UUID with the latest returned view.

```json
{"tool":"observe"}
{"tool":"act","view":"7051D149-54E6-44D1-BBF8-96F578975673","command":"type Friday notes"}
{"tool":"stop"}
```

The first observation opens the picker on the Mac. An observation contains a UUID in `view`, the chosen `mode`, `needsReview` and an array of `controls`. Each control has a one-based ID, its label, focus and editability flags, a center point and optional `checked`, `selected` and `expanded` values. Missing values mean unknown. IDs can change between observations. Set `"image":true` to include a base64 JPEG under `jpeg`. Screenshots are off in responses by default. The driver still uses masked images locally to check targets.

An explicit selection or setting requires a named, unique control with readable state. Matching results, including exact numbered replacements and focus requests, can return `verified` without a new approval or input. Check the reason before counting an action. A disclosure with no press action can use a checked foreground click in Drive. This can move the pointer. A verified state says nothing about a later submission or navigation.

A new observation invalidates the previous one. An accepted action request consumes its view even if the user denies it. Handle an `error` response or any outcome other than `verified` by stopping the sequence. After uncertain input the user can inspect the result and click **I checked the result**. Get a new view after that. Never replay the previous command automatically.

## MCP

Start `raystep-driver mcp` as a stdio subprocess. Standard output carries JSON-RPC messages only. The server negotiates MCP versions through 2025-11-25. Use `tools/list` for the schemas. The following are the arguments to `tools/call` after initialization.

```json
{"name":"observe","arguments":{"image":true}}
{"name":"act","arguments":{"view":"7051D149-54E6-44D1-BBF8-96F578975673","command":"focus #3"}}
{"name":"stop","arguments":{}}
```

The first content block is JSON text. An optional second block is an MCP image. The result sets `isError` for tool errors and any action without verification. The server has no network listener. It never accepts approval, mode or window selection from a tool call.

## Commands

Use coordinates from 0 through 999 on each axis, relative to the top-left corner of the window. For an image point, multiply each coordinate by 1000, divide by the corresponding image dimension and round down. Scroll distances are signed event deltas. A negative vertical delta scrolls down.

| Example | Action |
| --- | --- |
| `focus #3` | Request keyboard focus and check it. |
| `type Friday notes` | Insert into the observed selection. |
| `type #3 Friday notes` | Replace the whole value in control 3. |
| `select #4` | Select a radio option, tab, segment or accessible list option. |
| `expand #4`, `collapse #4` | Set a section with a readable disclosure state. |
| `check #4`, `uncheck #4` | Set a checkbox or switch. |
| `press #4` | Invoke an accessible control. A checkbox can report its new state. |
| `key cmd+a` | Request a keyboard shortcut. |
| `menu View > Zoom In` | Choose the exact enabled menu path in the selected document. |
| `click 250 500` | Click a point. Also supports `double`, `right` and `move`. |
| `scroll 500 500 0 -240` | Scroll the pane under the center of the window. |
| `drag 100 100 700 700` | Drag between two points. Background checks for a visible change along the path. |

Text after the separator is literal, including spaces and quotes. A leading `#number ` targets a control. Each command is one line. Text is limited to 1,000 characters. Use a fresh observation for every step. There is no multi-step command, global key hold or launch tool.

## Try a page that undoes an edit

Open [the local form](../Examples/rollback.html) in Chrome. Use the file from the checkout. It never submits data to a server.

1. Call `observe`. Select the form window in Background and find the Subject field's ID.
2. Call `act` with `type #3 Friday notes`, substituting that ID and the view UUID. Review it on the Mac.
3. The page clears the value after 300 ms. Observe again. If the first action was uncertain, stop here.
4. After a verified edit, request `press #4` with the actual Save ID and the new UUID. Approve only on the disposable form. The expected result is `not_sent`. Check that the page still says Save was never pressed.

A field readback checks the value at that moment. A later save, a page load and a submission each need their own evidence.
