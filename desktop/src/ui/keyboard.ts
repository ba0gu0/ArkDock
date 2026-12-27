import { requestRender, state } from "../state";

function focusOption(id: string, key: string): void {
  const trigger = document.getElementById(id);
  const menu = trigger?.closest(".cselect");
  const entries = Array.from(menu?.querySelectorAll<HTMLButtonElement>('[role="option"]') ?? []);
  if (!entries.length) return;
  const current = entries.findIndex(entry => entry === document.activeElement);
  let next = entries.findIndex(entry => entry.classList.contains("selected"));
  if (current !== -1) {
    next = (current + (key === "ArrowUp" ? -1 : 1) + entries.length) % entries.length;
  }
  if (key === "Home") next = 0;
  if (key === "End") next = entries.length - 1;
  entries[Math.max(next, 0)].focus();
}

export function bindSelectKeys(): void {
  document.querySelectorAll<HTMLElement>("[data-cselect-root]").forEach(menu => {
    const id = menu.dataset.cselectRoot;
    if (!id) return;
    menu.onkeydown = event => {
      if (event.key === "Tab" && state.openDropdown === id) {
        state.openDropdown = null;
        requestRender();
        document.getElementById(id)?.focus({ preventScroll: true });
        return;
      }
      if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(event.key)) return;
      event.preventDefault();
      if (state.openDropdown !== id) {
        state.openDropdown = id;
        requestRender();
      }
      focusOption(id, event.key);
    };
  });
}

// Rendering replaces the workspace. Restore the same control rather than its old DOM position.
export function rememberFocus(): () => void {
  const active = document.activeElement;
  if (!(active instanceof HTMLElement)) return () => {};
  const inQr = Boolean(active.closest("#lanQrBackdrop"));
  const inPin = Boolean(active.closest("#lanPinBackdrop"));
  const input = active instanceof HTMLInputElement || active instanceof HTMLTextAreaElement;
  const start = input ? active.selectionStart : null;
  const end = input ? active.selectionEnd : null;
  const selectId = active.dataset.cselectId || active.dataset.cselectToggle;
  const key = ["data-theme-pick", "data-tab", "data-device-filter",
    "data-store-quick", "data-store-cat"]
    .find(name => active.hasAttribute(name));
  const value = key ? active.getAttribute(key) : null;
  return () => {
    const pin = document.getElementById("lanPinBackdrop");
    if (pin) {
      const previous = inPin ? document.getElementById(active.id) : null;
      const firstEmpty = Array.from(pin.querySelectorAll<HTMLInputElement>("#lanPinCells .pin-cell"))
        .find((el) => !el.value) || pin.querySelector<HTMLElement>("#lanPinCell-0");
      (previous || firstEmpty)?.focus({ preventScroll: true });
      return;
    }
    const qr = document.getElementById("lanQrBackdrop");
    if (qr || inQr) {
      const previous = qr && inQr ? document.getElementById(active.id) : null;
      const fallback = document.getElementById(qr ? "btnCloseQrModal" : "btnToggleQrPair");
      (previous || fallback)?.focus({ preventScroll: true });
      return;
    }
    if (selectId && state.openDropdown === selectId) {
      const index = active.dataset.cselectVal;
      const matching = Array.from(document.querySelectorAll<HTMLButtonElement>("[data-cselect-id]"))
        .find(el => el.dataset.cselectId === selectId && el.dataset.cselectVal === index);
      if (matching) matching.focus({ preventScroll: true });
      else focusOption(selectId, "");
      return;
    }
    const next = document.getElementById(selectId || active.id) ||
      (key && value && document.querySelector<HTMLElement>(`[${key}="${CSS.escape(value)}"]`));
    if (!next || next.matches(":disabled")) return;
    if (document.querySelector(".modal-backdrop.open") && !next.closest(".modal-backdrop.open")) {
      return;
    }
    next.focus({ preventScroll: true });
    if (start === null || end === null) return;
    if (next instanceof HTMLInputElement || next instanceof HTMLTextAreaElement) {
      next.setSelectionRange(start, end);
    }
  };
}
