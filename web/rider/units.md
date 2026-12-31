---
title: Units
---

# Units

<div class="muted" style="max-width: 640px">How numbers read for you, on every downwind.pro page: wind, speeds, distances, heights, temperatures, times and dates. Everyone picks their own; the riders' pages don't change for anyone else. Best km is always a kilometer. Kept in this browser, and once you're signed in, for you on all your devices.</div>

```js
import {unitsForm} from "./components/units-page.js";
import {saveUnits} from "./components/sign-in.js";
display(unitsForm({onSave: saveUnits}));
```
