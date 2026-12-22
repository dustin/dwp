---
title: Sign in
---

```js
import {rider, fetchRiders} from "./components/data.js";
import {supported, deviceKey, linkCode, lastAccount, refresh, signIn, signOut, flush} from "./components/sign-in.js";

const riderName = ((await fetchRiders()).find(r => r.rider === rider)?.name) ?? rider[0].toUpperCase() + rider.slice(1);
// Where to go back to once signed in (the run page's link says).
const back = (() => {
  const b = new URLSearchParams(location.search).get("back") ?? "";
  return /^[a-z]+\.html(\?[\w=&%.-]*)?$/.test(b) ? b : null;
})();
```

# Sign in as ${riderName}

<div class="muted" style="max-width: 640px">Signing in lets this browser change ${riderName}'s runs, starting with the equipment on a run. There's no password: your phone, or an admin in the downwind.pro room, says this browser is you.</div>

```js
const box = display(html`<div class="card" style="max-width: 640px"></div>`);
const canSign = await supported();
let timer = null;

function show(account, k, problem) {
  clearTimeout(timer);
  const status = account?.status;
  const mine = account?.name === rider;
  let body;
  if (!canSign) {
    body = html`<p>This browser can't sign in: it has no Ed25519 in WebCrypto. A current Safari, Chrome or Firefox can.</p>`;
  } else if (k && mine && status === "linked") {
    body = html`<p>✅ This browser is signed in as <b>${riderName}</b>.</p>
      ${back ? html`<p><a href=${back}>Back to where you were</a></p>` : ""}
      <p><button onclick=${forget}>Sign out of this browser</button></p>
      <p class="muted">Signing out forgets this browser's key. It stays listed with your devices until it's unlinked there.</p>`;
  } else if (k && mine && status === "pending") {
    body = html`<p>Link this browser with your phone: in the downwind.pro app, open <b>You</b> → <b>Link a browser</b> and enter</p>
      <p style="font-size: 2.4rem; font-family: var(--monospace); letter-spacing: 0.1em; margin: 0.5rem 0">${linkCode(k.device)}</p>
      <p class="muted">Or wait for an admin to approve it in the downwind.pro room. This page notices by itself.</p>
      <p><button onclick=${forget}>Cancel</button></p>`;
    timer = setTimeout(() => refresh().then(a => show(a, k)), 5000);
  } else {
    const why = k && mine && (status === "refused" || status === "expired") ? account.why : null;
    body = html`${why ? html`<p>Not signed in: ${why}.</p>` : ""}
      ${k && account && !mine ? html`<p>This browser asked to be ${account.name}, not ${riderName}.</p>` : ""}
      <p><button onclick=${ask}>Sign in as ${riderName}</button></p>`;
  }
  box.replaceChildren(body, ...(problem ? [html`<p style="color: var(--theme-foreground-muted)">${problem}</p>`] : []));
}

async function ask() {
  try {
    const account = await signIn(rider);
    show(account, await deviceKey());
  } catch (e) {
    show(lastAccount(), await deviceKey(), `Couldn't reach downwind.pro just now (${e.message}). Try again in a bit.`);
  }
}

async function forget() {
  await signOut();
  show(null, null);
}

// The last known state at once, then the API's.
const k = await deviceKey();
show(k ? lastAccount() : null, k);
if (k) {
  refresh().then(a => show(a, k));
  flush();
}
invalidation.then(() => clearTimeout(timer));
```
