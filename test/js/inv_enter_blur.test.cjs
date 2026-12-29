// The `InvEnterBlur` hook of priv/static/assets/phoenix_kit_warehouse.js, run
// against a fake input. `node --test test/js/*.cjs`; the Elixir suite runs it
// too (test/phoenix_kit_warehouse/web/js_hooks_test.exs) when node is installed.
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const SOURCE = fs.readFileSync(
  path.join(__dirname, "../../priv/static/assets/phoenix_kit_warehouse.js"),
  "utf8"
);

function hooks(window = {}) {
  window.addEventListener = () => {};
  vm.runInNewContext(SOURCE, { window });
  return window.PhoenixKitWarehouseHooks;
}

// An input with the hook mounted on it, counting its blurs.
function mounted() {
  const listeners = [];
  const el = {
    blurs: 0,
    addEventListener: (type, fn) => listeners.push({ type, fn }),
    blur() { this.blurs += 1; },
  };

  const hook = Object.create(hooks().InvEnterBlur);
  hook.el = el;
  hook.mounted();

  const keydown = (props) => {
    const event = {
      key: "Enter",
      keyCode: 13,
      isComposing: false,
      defaultPrevented: false,
      preventDefault() { this.defaultPrevented = true; },
      ...props,
    };
    listeners.filter((l) => l.type === "keydown").forEach((l) => l.fn(event));
    return event;
  };

  return { el, keydown };
}

test("the bundle exports InvEnterBlur and nothing else", () => {
  assert.deepStrictEqual(Object.keys(hooks()), ["InvEnterBlur"]);
});

test("the bundle keeps hooks already in its global", () => {
  const exported = hooks({ PhoenixKitWarehouseHooks: { Other: {} } });
  assert.deepStrictEqual(Object.keys(exported).sort(), ["InvEnterBlur", "Other"]);
});

test("Enter blurs the field once and cancels the implicit submit", () => {
  const input = mounted();
  const event = input.keydown({});

  assert.strictEqual(input.el.blurs, 1);
  assert.strictEqual(event.defaultPrevented, true);
});

test("Shift+Enter, which submits a single-line field too, does the same", () => {
  const input = mounted();
  const event = input.keydown({ shiftKey: true });

  assert.strictEqual(input.el.blurs, 1);
  assert.strictEqual(event.defaultPrevented, true);
});

test("other keys are left alone", () => {
  const input = mounted();

  for (const key of ["a", "1", ",", "Tab", "Escape", "ArrowDown", "Backspace", " "]) {
    const event = input.keydown({ key, keyCode: 0 });
    assert.strictEqual(event.defaultPrevented, false, key);
  }

  assert.strictEqual(input.el.blurs, 0);
});

test("Enter with Ctrl, Meta or Alt is left alone", () => {
  const input = mounted();

  for (const modifier of ["ctrlKey", "metaKey", "altKey"]) {
    const event = input.keydown({ [modifier]: true });
    assert.strictEqual(event.defaultPrevented, false, modifier);
  }

  assert.strictEqual(input.el.blurs, 0);
});

test("the Enter that confirms an IME composition is left alone", () => {
  const input = mounted();

  const composing = input.keydown({ isComposing: true });
  // Safari fires that keydown after compositionend: only the key code tells.
  const afterComposition = input.keydown({ keyCode: 229 });

  assert.strictEqual(composing.defaultPrevented, false);
  assert.strictEqual(afterComposition.defaultPrevented, false);
  assert.strictEqual(input.el.blurs, 0);
});
