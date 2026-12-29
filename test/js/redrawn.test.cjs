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

const REFUSED = "data-pkw-refused";

function page() {
  const listeners = {};
  const window = {
    addEventListener: (type, fn) => { (listeners[type] ||= []).push(fn); },
  };
  vm.runInNewContext(SOURCE, { window, document: {} });

  const inputs = [];
  const form = {
    // The one kind of selector the listener uses: "[data-x]".
    querySelectorAll: (selector) =>
      inputs.filter((i) => i.hasAttribute(selector.slice(1, -1))),
  };

  const input = (value, { name = "qty", attributes = [] } = {}) => {
    const el = { name, value, form, hasAttribute: (a) => attributes.includes(a) };
    inputs.push(el);
    return el;
  };
  // A field the server drew anew after refusing what the old one held.
  const refused = (value, options = {}) =>
    input(value, { ...options, attributes: [REFUSED] });

  const fire = (type, target) => (listeners[type] || []).forEach((fn) => fn({ target }));
  const type = (el, value) => { el.value = value; fire("input", el); };

  return { input, refused, fire, type };
}

test("what was typed after sending is carried into the field drawn after a refusal", () => {
  const { input, refused, fire, type } = page();
  const old = input("7");
  fire("focus", old);
  type(old, "8");
  const drawn = refused("7");
  fire("blur", old);
  assert.strictEqual(drawn.value, "8");
});

test("a field drawn anew for another reason shows what it was drawn with", () => {
  // A recovery after a reconnect: the typed text is older than the stored number.
  const { input, fire, type } = page();
  const old = input("35");
  fire("focus", old);
  type(old, "3");
  const drawn = input("10", { attributes: ["data-pk-zero-clear"] });
  fire("blur", old);
  assert.strictEqual(drawn.value, "10");
});

test("a field the person typed nothing into changes nothing", () => {
  const { input, refused, fire } = page();
  const old = input("7");
  fire("focus", old);
  const drawn = refused("9");
  fire("blur", old);
  assert.strictEqual(drawn.value, "9");
});

test("a text already sent is not carried over", () => {
  const { input, refused, fire, type } = page();
  const old = input("7");
  fire("focus", old);
  type(old, "abc");
  fire("blur", old);
  const drawn = refused("7");
  fire("blur", old);
  assert.strictEqual(drawn.value, "7");
});

test("other fields, and fields of other pages, are left alone", () => {
  const { input, refused, fire, type } = page();

  const old = input("7");
  const other = refused("1", { name: "index" });
  fire("focus", old);
  type(old, "8");
  fire("blur", old);
  assert.strictEqual(other.value, "1");

  const tag = input("a", { name: "tags[]" });
  const second = input("b", { name: "tags[]" });
  fire("focus", tag);
  type(tag, "c");
  fire("blur", tag);
  assert.strictEqual(second.value, "b");
});
