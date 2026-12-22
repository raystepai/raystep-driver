# Window protocol

Both transports keep one session in a local subprocess. Send one request per line and wait for its response. Stop can interrupt a pending request. Start a new process to share a different window or change modes.

## Terminal

Run `.build/release/raystep-driver session`. Enter the following lines one at a time, replacing the example UUID with the latest returned view.

```json
{"tool":"observe"}
{"tool":"act","view":"7051D149-54E6-44D1-BBF8-96F578975673","command":"type Friday notes"}
{"tool":"stop"}
```

The first observation opens the picker on the Mac. An observation contains a UUID in `view`, the chosen `mode`, `needsReview` and an array of `controls`. Each control has a one-based ID, its label, focus and editability flags, a center point and an optional checkbox value. IDs can change between observations. Set `"image":true` to include a base64 JPEG under `jpeg`. Screenshots are off in responses by default. The driver still uses masked images locally to check targets.

A new observation invalidates the previous one. An accepted action request consumes its view even if the user denies it. Handle an `error` response or any outcome other than `verified` by stopping the sequence. After uncertain input the user can inspect the result and click **I checked the result**. Get a new view after that. Never replay the previous command automatically.

## Raystep 2.0 experiment

Start `raystep-driver session-2` to enable a temporary map for one shared document. You can ask for a named field in an observation.

```json
{"tool":"observe","seek":"Postal code"}
```

If the requested field is hidden, the optional `reveal` number points to one current control. For example, the driver may have seen that expanding “Delivery options” revealed the field and collapsing it hid the field again. This hint describes a past observation. It carries no permission to act. A checkbox can change a real setting. Ask before changing it, submit a separate reviewed action using the latest view, and observe the result again.

The map learns from checked actions that the driver verified in both directions. It can suggest the first step of a longer path and will reconsider on each observation. It stays silent on a missing prerequisite, a duplicate name or competing routes. Stopping the session discards the map. Normal `session` and MCP reject `seek`.

In Swift use `DriverSession.selectWindow(learning: true)` and `session.observe(seeking: "Postal code")`. See [measurement and limits](../benchmarks/RAYSTEP-2.md).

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
