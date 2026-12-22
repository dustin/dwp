---
theme: dashboard
title: downwind courses
toc: false
---

```js
// A rider with no runs yet, or a name that isn't a rider, gets its own page.
import {riderGate} from "./components/empty-rider.js";
const gated = await riderGate();
```

# Courses

```js
// Every start → finish the rider has a time on (dwp #147): a course is a
// start beach's start line to an end beach's finish line (#138). Same
// activity picker as the index, so a wing's times don't mix with a SUP
// foil's; it shows only when the timed runs have more than one.
import * as fmt from "./components/formatters.js";
import {fetchMeta, fetchActivities, riderFile} from "./components/data.js";
import {courses, courseHref, clock} from "./components/courses.js";
import {scopeRuns} from "./components/scope.js";
import {scopePicker, scopeQuery, keepScopeInUrl} from "./components/scope-picker.js";

const allRuns = await fetchMeta(() => riderFile('runs.csv'), {all: true});
const timedRuns = allRuns.filter(d => d.course_sec != null);
const activityList = await fetchActivities();
const activityNames = new Map(activityList.map(a => [a.slug, a.name]));
const activityName = s => activityNames.get(s) || s || "Unknown";
```

```js
const scope = view(scopePicker(timedRuns, activityName));
```

```js
keepScopeInUrl(scope);
const list = courses(scopeRuns(timedRuns, scope.activity, scope.downwindOnly));
// The course page keeps the activity choice (its other parameters first).
const href = c => {
  const q = scopeQuery(scope);
  return courseHref(c) + (q ? `&${q.slice(1)}` : "");
};
```

<div class="card">${list.length === 0 ? html`<p>No course times yet. A run gets one when it crosses a beach's start line and then another beach's finish line.</p>` : html`
<table class="courses">
  <thead><tr><th>Course</th><th class="n">Runs</th><th class="n">Best</th><th class="n">Median</th><th class="n">Last ridden</th></tr></thead>
  <tbody>${list.map(c => html`<tr>
    <td><a href=${href(c)}>${c.name}</a></td>
    <td class="n">${fmt.comma(c.runs.length)}</td>
    <td class="n"><a href=${`run.html?id=${c.runs[0].id}`}>${clock(c.best)}</a></td>
    <td class="n">${clock(c.median)}</td>
    <td class="n">${fmt.date(c.last)}</td>
  </tr>`)}</tbody>
</table>`}
<p class="course-note">Times run from the start beach's start line to the end beach's finish line.</p></div>

<style>
  table.courses { width: 100%; max-width: none; border-collapse: collapse; font-variant-numeric: tabular-nums; }
  table.courses th, table.courses td { padding: 0.35rem 0.5rem; border-bottom: 1px solid var(--theme-foreground-faintest); text-align: left; }
  table.courses .n { text-align: right; }
  .course-note { color: var(--theme-foreground-muted); font-size: 0.85rem; margin: 0.5rem 0 0; }
</style>
