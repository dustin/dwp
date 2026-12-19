// The row that chooses what a rider page sums up (dwp #101, #121): the
// activity pills (with All) and the Downwinds only switch, each only when
// it would change something (scope.js). Used by the index, boards.html
// and foils.html, which keep the choice in the URL (?activity=wing,
// ?downwind=0) so links between them carry it.

import {html} from "npm:htl";
import {scopeChoices, pickActivity, pickDownwindOnly, ALL} from "./scope.js";

const comma = n => n.toLocaleString("en-US");

/** An input whose value is {activity, downwindOnly, isDefault,
 *  downwindDefault}, for
 *  view(). runs are the runs it may choose among (foils.html passes only
 *  foil activities'). The activity asked for is kept across the switch. */
export function scopePicker(runs, activityName) {
  const q = new URLSearchParams(location.search);
  const form = html`<form class="scope-picker">`;
  const downwindDefault = pickDownwindOnly(runs);
  let downwindOnly = pickDownwindOnly(runs, q.get("downwind") !== "0");
  let asked = q.get("activity");
  const changed = () => { render(); form.dispatchEvent(new Event("input", {bubbles: true})); };
  function render() {
    const choice = scopeChoices(runs, downwindOnly);
    const activity = pickActivity(asked, choice);
    form.value = {activity, downwindOnly, isDefault: activity === pickActivity(null, choice),
                  downwindDefault: downwindOnly === downwindDefault};
    const counts = new Map(choice.activities.map(a => [a.slug, a.count]));
    const pills = choice.activities.length > 1 ? [...choice.activities.map(a => a.slug), ALL] : [];
    form.replaceChildren(
      ...pills.map(s => html`<button type="button" class=${s === activity ? "scope-pill on" : "scope-pill"}
        onclick=${() => { asked = s; changed(); }}>${s === ALL ? "All" : activityName(s)}<span class="scope-n">${
        comma(s === ALL ? choice.total : counts.get(s))}</span></button>`),
      ...(choice.downwindSwitch ? [html`<label class="scope-dw"><input type="checkbox" checked=${downwindOnly}
        onchange=${e => { downwindOnly = e.target.checked; changed(); }}> Downwinds only</label>`] : []));
  }
  form.onsubmit = e => e.preventDefault();
  render();
  return form;
}

/** The query string for scope ("" for the default), for the URL and for
 *  links to the other pages that follow it. */
export function scopeQuery(scope) {
  const p = new URLSearchParams();
  if (!scope.isDefault) p.set("activity", scope.activity);
  if (!scope.downwindDefault) p.set("downwind", scope.downwindOnly ? "1" : "0");
  return p.size ? `?${p}` : "";
}

/** Keeps scope in this page's URL, other parameters (?rider=) left alone. */
export function keepScopeInUrl(scope) {
  const p = new URLSearchParams(location.search);
  p.delete("activity");
  p.delete("downwind");
  for (const [k, v] of new URLSearchParams(scopeQuery(scope))) p.set(k, v);
  history.replaceState(history.state, "", `${location.pathname}${p.size ? `?${p}` : ""}${location.hash}`);
}

/** Classes on <html> for the parts that don't apply (relevance groups,
 *  see scope.js scopeRelevance): .only-foil, .only-foil-downwind,
 *  .not-all and .no-foil elements hide when they don't. */
export function markScope(show) {
  const root = document.documentElement.classList;
  root.toggle("scope-no-foil", !show.foil);
  root.toggle("scope-foil", show.foil);
  root.toggle("scope-no-foil-downwind", !show.foilDownwind);
  root.toggle("scope-all", show.all);
}

export const scopeStyle = `
  .scope-picker { display: flex; flex-wrap: wrap; align-items: center; gap: 0.35rem; margin: -0.5rem 0 0.5rem; font: 0.85rem var(--sans-serif); }
  .scope-picker:empty { display: none; }
  .scope-pill { font: inherit; border: 1px solid var(--theme-foreground-faint); border-radius: 999px; padding: 0.1rem 0.65rem; background: none; color: inherit; cursor: pointer; }
  .scope-pill.on { background: var(--theme-foreground-focus); border-color: var(--theme-foreground-focus); color: var(--theme-background); }
  .scope-n { margin-left: 0.3rem; font-size: 0.75em; opacity: 0.7; font-variant-numeric: tabular-nums; }
  .scope-dw { display: inline-flex; align-items: center; gap: 0.3rem; color: var(--theme-foreground-muted); cursor: pointer; }
  .scope-dw:not(:first-child) { margin-left: 0.5rem; }
  .scope-no-foil .only-foil, .scope-no-foil-downwind .only-foil-downwind, .scope-all .not-all, .scope-foil .no-foil { display: none; }
`;
document.head.append(Object.assign(document.createElement("style"), {textContent: scopeStyle}));
