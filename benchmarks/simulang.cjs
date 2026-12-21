// Runs for one disposable Chrome window only. Inputs are fractions of its bounds.
const path = require("node:path");
const readline = require("node:readline");
const root = path.resolve(process.env.SIMULANG, "node_modules/@simular-ai/simulang-js");
const sim = require(root);
const { Button, Direction, Key } = sim;
const machine = sim.Machine.local();
const [pid, id] = process.argv.slice(2).map(Number);
const win = sim.window(machine, id);
let box;

function request({task, foreground, x, y}) {
  if (win.pid !== pid || win.id !== id || (machine.foregroundApp().pid === pid) !== foreground ||
      (foreground && machine.focusedWindow()?.id !== id)) throw Error("Target changed");
  if (task === "read") {
    box = win.boundingBox();
    const [width, height] = win.screenshot(true).dimensions;
    if (!width || !height) throw Error("No screenshot");
    sim.AccessibilitySnapshot.fromWindow(win).print();
    return require(root + "/package.json").version;
  }
  if (!box || !box.equals(win.boundingBox())) throw Error("Stale view");
  const p = [Math.round(x * box.width), Math.round(y * box.height)];
  if (foreground && machine.windowAtPoint(box.left + p[0], box.top + p[1])?.id !== id)
    throw Error("Covered");
  box = null;
  if (task === "home") {
    if (foreground) machine.key(Key.Home, Direction.Click);
    else win.backgroundKey(Key.Home, Direction.Click);
  } else if (task === "scroll") {
    if (foreground) {
      win.moveMouse(...p);
      win.scroll(0, 6);
    } else {
      win.backgroundMoveMouse(...p);
      win.backgroundScroll(0, 3);
    }
  } else if (["link", "checkbox", "rollback"].includes(task)) {
    if (foreground) win.click(...p, Button.Left, Direction.Click);
    else win.backgroundClick(...p, Button.Left, Direction.Click);
  } else throw Error("Unknown task");
  return "returned";
}

readline.createInterface({input: process.stdin}).on("line", line => {
  try { console.log(JSON.stringify(request(JSON.parse(line)))); }
  catch (error) { console.error(error.message); console.log('"error"'); }
});
