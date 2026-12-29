// The refocus listener of priv/static/assets/phoenix_kit_warehouse.js, run
// against a fake page. LiveView dispatches `phx:<event>` on the window after it
// has patched the page.
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const SOURCE = fs.readFileSync(
  path.join(__dirname, "../../priv/static/assets/phoenix_kit_warehouse.js"),
  "utf8"
);

// A page with the field "f" drawn anew, holding `value`, and the focus on
// `active`.
function page({ active = "body", value = "5" } = {}) {
  const body = {};
  const attributes = new Set(["data-pk-zero-clear"]);
  const field = {
    value,
    focused: 0,
    selected: 0,
    hasAttribute: (name) => attributes.has(name),
    removeAttribute: (name) => attributes.delete(name),
    setAttribute: (name) => attributes.add(name),
    // The core empties a zero on focus while the attribute is there.
    focus() {
      this.focused += 1;
      if (attributes.has("data-pk-zero-clear") && this.value === "0") this.value = "";
    },
    select() { this.selected += 1; },
  };
  const document = {
    body,
    activeElement: active === "body" ? body : active,
    getElementById: (id) => (id === "f" ? field : null),
  };
  const listeners = {};
  const window = {
    addEventListener: (type, fn) => { (listeners[type] ||= []).push(fn); },
  };
  vm.runInNewContext(SOURCE, { window, document });

  const fire = (type, event) => (listeners[type] || []).forEach((fn) => fn(event));
  const press = (key) => fire("keydown", { key, keyCode: key === "Enter" ? 13 : 9 });
  const refocus = (id = "f") =>
    fire("phx:phoenix_kit_warehouse:refocus", { detail: { id } });

  return { field, attributes, fire, press, refocus };
}

test("after Enter the field drawn anew gets the focus, its value selected", () => {
  const { field, press, refocus } = page();
  press("Enter");
  refocus();
  assert.strictEqual(field.focused, 1);
  assert.strictEqual(field.selected, 1);
});

test("a zero stays in the field, and the core clears zeros as before", () => {
  const { field, attributes, press, refocus } = page({ value: "0" });
  press("Enter");
  refocus();
  assert.strictEqual(field.value, "0");
  assert.ok(attributes.has("data-pk-zero-clear"));
});

test("a list gets the focus back after a choice made in it", () => {
  const { field, fire, refocus } = page();
  fire("pointerdown", {});
  fire("change", { target: { tagName: "SELECT" } });
  refocus();
  assert.strictEqual(field.focused, 1);
});

test("after a click or a Tab the focus is left where the person went", () => {
  const leaves = [
    (p) => p.fire("pointerdown", {}),
    (p) => p.press("Tab"),
  ];

  for (const leave of leaves) {
    const p = page();
    p.press("Enter");
    leave(p);
    p.refocus();
    assert.strictEqual(p.field.focused, 0);
  }
});

test("a field left without Enter is not pulled back", () => {
  const { field, fire, refocus } = page();
  fire("change", { target: { tagName: "INPUT" } });
  refocus();
  assert.strictEqual(field.focused, 0);
});

test("a control the person is in keeps the focus", () => {
  const { field, press, refocus } = page({ active: { tagName: "INPUT" } });
  press("Enter");
  refocus();
  assert.strictEqual(field.focused, 0);
});

test("a field that is not on the page is ignored", () => {
  const { field, press, refocus } = page();
  press("Enter");
  refocus("gone");
  assert.strictEqual(field.focused, 0);
});
