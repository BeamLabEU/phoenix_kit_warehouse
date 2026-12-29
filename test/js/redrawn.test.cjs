// A field drawn anew while the person is in the old one: the blur listener of
// priv/static/assets/phoenix_kit_warehouse.js, run against a fake form. The
// patch puts the new field in before it takes the old one out, and the browser
// blurs the old one then.
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const SOURCE = fs.readFileSync(
  path.join(__dirname, "../../priv/static/assets/phoenix_kit_warehouse.js"),
  "utf8"
);

function page() {
  const listeners = {};
  const window = {
    addEventListener: (type, fn) => { (listeners[type] ||= []).push(fn); },
  };
  vm.runInNewContext(SOURCE, { window, document: {} });

  const inputs = [];
  const form = {
    querySelectorAll: () => inputs.filter((i) => i.marked),
  };

  const input = (value, { name = "qty", marked = true } = {}) => {
    const el = {
      name,
      value,
      marked,
      form,
      hasAttribute: (a) => a === "data-pkw-redrawn" && marked,
    };
    inputs.push(el);
    return el;
  };

  const fire = (type, target) => (listeners[type] || []).forEach((fn) => fn({ target }));
  const type = (el, value) => { el.value = value; fire("input", el); };

  return { input, fire, type };
}

test("what was typed in the old field is carried into the new one", () => {
  const { input, fire, type } = page();
  const old = input("7");
  fire("focus", old);
  type(old, "8");
  const drawn = input("7");
  fire("blur", old);
  assert.strictEqual(drawn.value, "8");
});

test("a field the person typed nothing into changes nothing", () => {
  const { input, fire } = page();
  const old = input("7");
  fire("focus", old);
  const drawn = input("9");
  fire("blur", old);
  assert.strictEqual(drawn.value, "9");
});

test("a text already sent is not carried over after coming back", () => {
  const { input, fire, type } = page();
  const old = input("7");
  fire("focus", old);
  type(old, "abc");
  fire("blur", old);
  fire("focus", old);
  const drawn = input("7");
  fire("blur", old);
  assert.strictEqual(drawn.value, "7");
});

test("other fields, and fields of other pages, are left alone", () => {
  const { input, fire, type } = page();

  const old = input("7");
  const other = input("1", { name: "index" });
  fire("focus", old);
  type(old, "8");
  fire("blur", old);
  assert.strictEqual(other.value, "1");

  const tag = input("a", { name: "tags[]", marked: false });
  const second = input("b", { name: "tags[]", marked: false });
  fire("focus", tag);
  type(tag, "c");
  fire("blur", tag);
  assert.strictEqual(second.value, "b");
});
