// Prebuilt LiveView hooks for phoenix_kit_warehouse, hand-written and shipped as
// is. Declared by `js_sources/0` with `scope: :admin`, so `hooks:` there names
// every hook this file exports.
window.PhoenixKitWarehouseHooks = window.PhoenixKitWarehouseHooks || {};

(function () {
  // A plain (or Shift) Enter, outside IME composition. Safari reports the Enter
  // that confirms a composition after `compositionend`, as key code 229.
  // Ctrl/Meta/Alt+Enter are left to the browser, so they may still submit the form.
  function isCommitKey(e) {
    return (
      e.key === "Enter" &&
      !e.isComposing &&
      e.keyCode !== 229 &&
      !e.ctrlKey &&
      !e.metaKey &&
      !e.altKey
    );
  }

  // InvEnterBlur — Enter commits an inline field by leaving it: the blur sends
  // what `phx-debounce` is holding back, through the form's `phx-change`. The
  // browser's implicit submit is cancelled, so the value is not sent a second
  // time through `phx-submit`.
  window.PhoenixKitWarehouseHooks.InvEnterBlur = {
    mounted: function () {
      var el = this.el;

      el.addEventListener("keydown", function (e) {
        if (!isCommitKey(e)) return;
        e.preventDefault();
        el.blur();
      });
    },
  };

  // Whether the person is still where the last value was given: Enter in a field
  // or a choice in a list keeps them there; a click or a Tab takes them away.
  var stayed = false;

  window.addEventListener(
    "keydown",
    function (e) {
      if (isCommitKey(e)) stayed = true;
      else if (e.key === "Tab") stayed = false;
    },
    true
  );
  window.addEventListener("pointerdown", function () { stayed = false; }, true);
  window.addEventListener(
    "change",
    function (e) {
      if (e.target.tagName === "SELECT") stayed = true;
    },
    true
  );

  // A control whose value was refused is drawn anew under a new id, and the
  // keyboard focus is lost with the old one. The server names the new control
  // (`PhoenixKitWarehouse.Web.Refocus`); LiveView dispatches this once the page
  // is patched. It gets the focus only if the person stayed there. The core
  // empties a "0" on a focus of their own: here the value stays, selected, so
  // that typing replaces it.
  window.addEventListener("phx:phoenix_kit_warehouse:refocus", function (e) {
    var el = document.getElementById(e.detail.id);
    var active = document.activeElement;
    if (!stayed || !el || (active && active !== document.body)) return;

    var clearsZero = el.hasAttribute("data-pk-zero-clear");
    if (clearsZero) el.removeAttribute("data-pk-zero-clear");
    el.focus();
    if (el.select) el.select();
    if (clearsZero) el.setAttribute("data-pk-zero-clear", "");
  });

  // A refused field is drawn anew under a new id. When the person is back in the
  // old one and has typed there since it was sent, the patch puts the new field
  // in before it takes the old one out, and the browser blurs the old one on that
  // removal: the form is sent with both, the new one last, and the last wins. So
  // what was typed is written into the new field, and only there: the server
  // marks the field it drew after a refusal. A recovery after a reconnect draws
  // fields to show newer stored numbers, and those are left as drawn.
  window.addEventListener("focus", function (e) { e.target.__pkwTyped = false; }, true);
  window.addEventListener("input", function (e) { e.target.__pkwTyped = true; }, true);
  window.addEventListener(
    "blur",
    function (e) {
      var el = e.target;
      if (!el || !el.__pkwTyped || !el.form) return;
      el.__pkwTyped = false;

      var fields = el.form.querySelectorAll("[data-pkw-refused]");
      Array.prototype.forEach.call(fields, function (other) {
        if (other !== el && other.name === el.name) other.value = el.value;
      });
    },
    true
  );
})();
