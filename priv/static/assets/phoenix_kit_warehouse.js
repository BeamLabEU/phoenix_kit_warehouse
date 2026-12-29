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

  // A control whose value was refused is drawn anew under a new id, and the
  // keyboard focus is lost with the old one. The server names the new control
  // (`PhoenixKitWarehouse.Web.Refocus`); LiveView dispatches this once the page
  // is patched. A control the person has gone to meanwhile keeps the focus.
  window.addEventListener("phx:phoenix_kit_warehouse:refocus", function (e) {
    var el = document.getElementById(e.detail.id);
    var active = document.activeElement;
    if (el && (!active || active === document.body)) el.focus();
  });
})();
