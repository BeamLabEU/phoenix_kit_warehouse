// The refocus listener of priv/static/assets/phoenix_kit_warehouse.js, run
// against a fake document. LiveView dispatches `phx:<event>` on the window
// after it has patched the page.
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const SOURCE = fs.readFileSync(
  path.join(__dirname, "../../priv/static/assets/phoenix_kit_warehouse.js"),
  "utf8"
);

// A page with the field "f" drawn anew, and the focus on `active`.
function page(active) {
  const body = {};
  const field = { focused: 0, focus() { this.focused += 1; } };
  const document = {
    body,
    activeElement: active === "body" ? body : active,
    getElementById: (id) => (id === "f" ? field : null),
  };
  const listeners = {};
  const window = { addEventListener: (type, fn) => { listeners[type] = fn; } };
  vm.runInNewContext(SOURCE, { window, document });

  const refocus = (id) =>
    listeners["phx:phoenix_kit_warehouse:refocus"]({ detail: { id } });

  return { field, refocus };
}

test("the field drawn anew gets the focus when nothing else has it", () => {
  for (const active of ["body", null]) {
    const { field, refocus } = page(active);
    refocus("f");
    assert.strictEqual(field.focused, 1);
  }
});

test("a control the person has gone to keeps the focus", () => {
  const { field, refocus } = page({ tagName: "INPUT" });
  refocus("f");
  assert.strictEqual(field.focused, 0);
});

test("a field that is not on the page is ignored", () => {
  const { field, refocus } = page("body");
  refocus("gone");
  assert.strictEqual(field.focused, 0);
});
