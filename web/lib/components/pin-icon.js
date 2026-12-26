// A pin's icon (one emoji; none is 📍), with a few quick picks. The same
// rule as bot/edits.py pin_icon: at most 8 code points, no ASCII, no
// spaces (testcases/pin-edits.json icons).
export const PIN_ICON = '📍';
export const PIN_ICONS = ['📍', '🐋', '🐢', '🐬', '🦈', '🪸', '🌊', '⚠️', '⭐', '🏄'];
export function pinIcon(v) {
  const s = (v ?? '').trim();
  if (!s || s === PIN_ICON) return null;
  return [...s].length <= 8 && !/[\x00-\x7f]/.test(s) && !/\s/.test(s) ? s : undefined; // undefined: not one
}
