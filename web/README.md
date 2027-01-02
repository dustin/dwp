# Web

Two [Observable Framework](https://observablehq.com/framework/) sites built from one package:

- **rider** (`rider/`, `rider.config.js`): the per-rider dashboard, served for every `<rider>.downwind.pro`. The rider comes from the hostname (`lib/components/data.js`); add `?rider=walter` to view another rider's data anywhere, including locally.
- **hub** (`hub/`, `hub.config.js`): `downwind.pro` itself, with the landing page (conditions and riders), tides and the MagTag cards. Files in `hub-static/` are copied as-is to the hub's root after the build (Framework would hash their names), e.g. the Waterspeed export userscript linked from `import.md`.

Shared code lives in `lib/`: `lib/components/` and `lib/data/islands.json` are symlinked into each site as `components/` and `data/islands.json`, so pages import `./components/…` as usual.

Run data comes from the CDN under `runs/rider=<rider>/` (see `db/publish`). `rider/data/` holds a bundled copy of Dustin's lists for when the CDN can't be reached.

## Setup

```
npm install
```

The map pages import `../token.js` for the Mapbox token. CI writes it; locally, create `rider/token.js` and `hub/token.js` (both gitignored):

```js
export const MAPBOX_TOKEN = '';
```

## Commands

| Command             | Description                                              |
| ------------------- | -------------------------------------------------------- |
| `npm run dev:rider` | Preview the rider site at <http://localhost:3001>        |
| `npm run dev:hub`   | Preview the hub at <http://localhost:3002>               |
| `npm run dev`       | Same as `dev:rider`                                      |
| `npm run build`     | Build both sites into `dist/rider` and `dist/hub`        |
| `npm run build:rider` / `npm run build:hub` | Build one site                   |
| `npm run clean`     | Clear both sites' data loader caches                     |

Pushing to `main` builds both and deploys `dist/hub` to `/var/www/dwp/` and `dist/rider` to `/var/www/dwp-rider/` (`.github/workflows/node.js.yml`).

## Tests

`tests/dashboard-test.js` loads the rider site and follows its links (`BASE_URL`, default `http://localhost:3000`). `runtest.sh` builds, serves `dist/rider` with nginx and runs it. `tests/run-backend-availability-test.js` checks that every run in the CDN's runs.csv has a track there.

`tests/pages-test.mjs` (CI runs it) loads every page in `dist/hub` and `dist/rider` on recorded data, drives each radio, checkbox, select, slider and button once, and fails on errors, drawn error text, or a page that's emptier than when it was recorded (fewer charts, table rows or maps, more "No data"). New pages are picked up from `dist/` by themselves; pages that need a query string are tested with the first link to them. The data is in `tests/fixtures/pages`: re-record it when a page starts reading new files or a file's format changes, with the **Record page fixtures** workflow (it commits the new recording to main) or locally with `RECORD=1 node tests/pages-test.mjs`. `ONLY=run.html` tests one page.

`tests/net-test.mjs` checks `lib/components/net.js`'s timeouts against a local server, and `tests/hung-feeds-test.js` loads the hub's pages with every live source hung (CI runs both).

## When the network fails

Every read goes through `lib/components/net.js` (dwp #177), so none can hang: it gives up after a stretch with nothing arriving (5 s for live files, 15 s for published files). A slow download that keeps moving still finishes. What each read shows when it fails:

| Read | Timeout | On failure |
|------|---------|-----------|
| `live/wind.json` | 5 s | The last copy this page got; stale or missing stations fall back to the published day files. Retried every minute. |
| `live/watch/<spot>.json` (Runs today) | 4 s | The last good counts, or no card. Retried every minute. |
| `live/alerts.json` | 5 s | No surf alert banner. |
| `live/swell.json` | 5 s | No swell heads-up or forecast card. |
| Live API poll (live map) | 8 s | Keeps the riders it has and says "Can't reach the live feed, retrying". Polls every 10 s, never two at once. The stream reconnects by itself. |
| NOAA tide predictions | 8 s | This browser's kept copy for the same days, else no tide card. |
| Day CSVs (wind, buoys, cams) | 15 s | No data for that day, and the next load tries again. |
| `riders.csv`, `activities.csv`, `hub.json`, `beach-lines.json`, `routes.json`, `together.csv`, `gear.csv`, `crashes.csv`, heatmaps, replay | 15 s | Empty: pages draw without them (`hub.json` is rebuilt from the riders' runs.csv). |
| A run's `run.json` | 15 s | No trim or dropped readings; the Edit panels start empty. |
| `runs.csv`, a run's track `data.csv`, `run_buoy.csv` | 15 s | The cells that need it show "No answer in 15 s loading <file>. Reload to try again." Everything else on the page still draws. |
| Page prefetch | 15 s | Nothing prefetched. |
| Sign-in and edits (`sign-in.js`) | 6 s | Edits stay queued in this browser and are sent later. |

`FileAttachment` files (islands, beaches, wind quality, forecast config) come from the site itself, with the page, so they have no timeout of their own.
