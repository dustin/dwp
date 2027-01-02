---
title: The downwind.pro bot
toc: true
---

# The downwind.pro bot

The bot lives in the downwind.pro Matrix rooms. It answers questions about
conditions and the forecast, tells the room when a run is shaping up, and
imports and fixes up your runs. Type `!help` in a room to see the commands you
can use there.

You don't have to type a whole command: any start of one that isn't shared
with another command works, so `!c` is `!conditions` and `!l` is `!last`. If
what you typed could be more than one (`!fo` is `!foil` or `!forecast`), the bot
says so.

Times are Hawaii time, 24-hour.

## Who can do what

- **Anyone in the room** can ask for conditions and the forecast, and see what
  the room gets.
- **Riders** (people Dustin has linked to their downwind.pro site) can also
  import and change their own runs.
- **Room admins** can do all of that for any rider, and choose what the room
  gets.

If you try a rider command without being set up as a rider, the bot reacts 🚫.

## Conditions and forecast

| Command | What you get |
| --- | --- |
| `!conditions` | The best bet and run scores, the latest wind at each station, the buoys, and what the Wailea cam sees (sea state and water motion), with the cam frame |
| `!conditions chart` | The same, plus each buoy's spectrum chart |
| `!forecast` | Forecast run picks: best now, best overall, Kīhei and Maliko, and the next few days |

Run scores are out of 10. The forecast looks for rideable daylight stretches
and ranks them by how far the wind is over what's needed for that spot, nudged
by what the stations are reading right now.

## What the room hears without asking

- **Run alerts.** During the day each side is rated about every 10 minutes. The
  room hears once as a side becomes worth considering, again when it's looking
  good, and again when it's really good, then once when everything drops off.
  Before 11:00 it only speaks up for a side that's already looking good.
- **New runs.** At 16:00, 18:00 and 23:00 the bot imports new runs from every
  rider's shared Drive folder and posts them.
- **Live runs.** When someone starts a run with live tracking in the
  Downwind Pro watch app, the room hears 🟢 with a link to follow them on
  [downwind.pro/live.html](https://downwind.pro/live.html), and 🏁 with
  the time and distance when the run ends (or its signal goes quiet for
  15 minutes).
- **Data sources.** If a wind station, buoy, cam or the run rating goes quiet
  during its usual hours, the room hears ⚠️ once (pinned until it's back) and ✅
  once it's back.
- **Pinned conditions.** A pinned message with the current conditions, updated
  quietly through the day, and a fresh one each day.

`!alerts` lists what this room gets and the command to flip each one. Room
admins can change them:

| Command | What it does |
| --- | --- |
| `!alerts ratings off` | Stop run alerts (`on` turns any of these back on) |
| `!alerts runs off` | Stop new-run posts from the scheduled syncs |
| `!alerts live off` | Stop live-run posts |
| `!alerts sources off` | Stop data source alerts |
| `!alerts pinned off` | Stop the pinned conditions message, and unpin it |
| `!alerts buoys pauwela barbers_point` | Which buoys this room's conditions show |
| `!alerts buoys default` | Back to Pauwela and Waimea |

## Adding your runs

### Send a GPX file

Attach a `.gpx` file in the room with the foil as its caption:

- `585`: import it as your run on foil 585.
- `585 board gator`: the same, on board gator. Without a board, it uses your
  latest run's board.
- `wing 585`: the same, on the wing activity. The first word is an activity
  (sup_foil, prone, wing, parawing, kite, foildrive, sup) when it names one;
  otherwise the GPX's own type decides, and a SUP foil downwind is the default.
- No caption: the bot asks which foil. Answer with the foil, or `-` for the last
  one you rode from that beach.
- `new Axis Spitfire 1180`: a foil nobody has ridden yet, by its full name.

The bot replies with a summary of the run (see [`!last`](#your-runs)) and any
records it set: 🏆 a new best, 🤝 matching one, 🎉 events.

If an import fails, fix what it says and send `!retry`, or `!retry 685` to try
another foil. The file waits a day.

### Import a whole archive

`!import <url>` downloads a zip of GPX files (or one GPX) from a link and imports
every run in it. A foil and board can follow the URL, as in
`!import https://example.com/runs.zip 585 board gator`; otherwise each run gets
your usual foil for that beach. The bot posts progress as it goes. See
[Import your runs](./import) for getting a zip out of Waterspeed or Strava.

### From your Drive folder

If you share a Google Drive folder with your runs, new files are picked up by
the scheduled syncs. `!sync` picks them up right away.

## Your runs

Most of these work on your latest run. Put a run's link (from its page on your
site) first to work on another one.

| Command | What it does |
| --- | --- |
| `!last` | Your latest downwind run: from → to, when, km and time on foil, foiling speed, best km, heart rate, dry or not, foil and board, and a link |
| `!last walter` | Someone else's latest downwind run |
| `!foil 585` | Change your latest run's foil |
| `!foil <run link> 585` | Change that run's foil |
| `!board gator` | Change your latest run's board (`new <full name>` for a new one) |
| `!gear wing my wing` | Change your latest run's gear of any kind (foil, tail, board, wing, parawing, kite — `!foil`/`!board` are shortcuts) |
| `!gearfor board gator = sup_foil prone` | Offer that board in the apps only for those activities (`= any` for all again; no `=` says what it's for) |
| `!activity wing` | Change your latest run's activity (an activities slug; a wing downwinder is `wing` with downwind yes) |
| `!downwind no` | Say your latest run wasn't a downwinder: the site lists it, but nothing counts it |
| `!glitch` | Drop your latest run's top speed as a GPS glitch; again drops the next highest |
| `!glitch <run link> undo` | Put that run's readings back |
| `!diag` | How your latest run was recorded: its GPS gaps, the workouts Apple Health had around it, and what the app saw |
| `!diag <run link>` | The same for that run (or `!diag walter` for someone's latest) |
| `!trim start 10:42` | Count your latest run only from 10:42 (or `start 20m`: 20 minutes in) |
| `!trim end 12:05` | The same for its end (or `end 5m`: the last 5 minutes off) |
| `!trim undo` | Put the whole track back |
| `!trim auto` | Drop the trim and cut the ends spent on land again, as an import does |
| `!split 12:45` | Split your latest run in two at 12:45 (or `40m`: 40 minutes in) |
| `!unsplit <run link>` | Join a split run back up (give the first half) |
| `!delete <run link>` | Delete that run for good; react 👍 to confirm |
| `!export` | A zip of all your data: a database file, a GPX per run, and a summary. The link works for 7 days |
| `!maxhr` | Your max heart rate, for the heart rate zones on your run pages. Without one set, it's the highest from your past year of runs |
| `!maxhr 182` | Set it; `!maxhr auto` goes back to working it out from your runs |
| `!name` | Your name, if you've set one. Most places show your username as it is; the hub, compare and replays show your name |
| `!name Dustin Sallings` | Set it, shown exactly as you write it; `!name none` takes it away. The phone app's You page sets it too |

## Ask in plain English

`!ask` answers questions about your runs, and can propose changes.

- `!ask how many km on Sundays?`
- `!ask when did I last go to Ulua?`
- `!ask walter's longest run this year` (name any rider to include them)
- `!ask the 2 runs with an unknown foil were the ART 999`

The bot reacts 👀 while it thinks. A change comes back as a preview of exactly
what it will do; a room admin reacts ✅ to apply it, and the bot shows its
progress on the preview: 👀 applying, 💾 saved, 🌐 published (❌ if it
stopped). Unapproved changes expire after a day.

## Room admins

Admins can do everything above for any rider by naming them first:

| Command | What it does |
| --- | --- |
| a `.gpx` captioned `walter 585` | Import it as Walter's run |
| `!import walter <url>` | Import a zip as Walter's runs |
| `!sync` | Sync every rider (`!sync walter` for one) |
| `!foil walter orca 685` | Change another rider's latest foil (`!board walter gator`, `!gear walter wing my wing` too; `!gearfor walter ...` for their gear) |
| `!glitch walter` | Drop another rider's top speed |
| `!trim walter start 20m` | Trim another rider's latest run |
| `!split walter 12:45` | Split another rider's latest run |
| `!ask walter ...` | Ask about, or change, another rider's runs |
| `!export walter` | A zip of another rider's data |
| `!maxhr walter 182` | Set another rider's max heart rate |
| `!name walter: Walter W` | Set another rider's name (`!name walter: none` takes it away) |
| `!publish` | Publish whatever changed (`--dry-run` to just look) |

### The apps' people

Each install of the watch or phone app is known by a hash of its key until
it's linked to a rider. The app can ask for a name; admins approve it by
linking. A rider's devices count once, and a hidden device still sees its
own plans but nobody else counts it.

| Command | What it does |
| --- | --- |
| `!people` | Who's been using the apps (last 7 days; `!people 30` for more), with when each device last called and its app build |
| `!people dustin` | All of Dustin's devices, ever (`!people dustin 30` for the last 30 days): find the stale ones to `!forget` |
| `!link 2924ab dustin` | That device is Dustin's (approves its claim) |
| `!unlink 2924ab` | Undo a link |
| `!refuse 2924ab` | Turn down the name it asked for |
| `!hide 2924ab app review` | Leave it out of what everyone else sees |
| `!unhide 2924ab` | Count it again |
| `!quiet 2924ab` | Its rider's runs and plans notify only people who get guests' (for test riders) |
| `!unquiet 2924ab` | Notify as usual again |
| `!forget 2924ab` | Start that device again: no name, claim or notifications (its events stay) |
| `!end flying-ray-417` | End their open live sessions now (`!end dustin escort` or `run` for only those): escorts leave the map, runs show as ended, and no more is taken from them. Their app keeps recording |
| `!ban flying-ray-417 2h` | No live sharing from that rider or guest for a while (`30m`, `2h`, `1d`); ends their open sessions too |
| `!unban flying-ray-417` | Let them share live again |
| `!bans` | Who's banned from live sharing, and until when |
| `!push off` | Stop every phone and watch notification at once, Need help included; each is posted to the admin room instead |
| `!push on` | Start notifications again (`!push` alone says which it is) |
| `!motion on\|off` | Let everyone send watch motion captures, or nobody (`!motion` alone says who may) |
| `!motion on\|off\|default <rider>` | The same for one rider; default puts them back on everyone's setting |
| `!admin walter` | Give a rider the admin controls in the apps (they need a linked device); admins can then add others there |
| `!unadmin walter` | Take them away |
| `!admins` | Who has the admin controls in the apps |

What an admin does from the apps (notifications, quiet, hide, refuse, bans,
ending live sessions, links and admins) is posted in the admin room as
"walter (app): …".

When an app asks for a name, the bot posts it in the main room as its own
📱 request. React ✅ to accept the name it asked for, reply with a rider's
name to link that device, `new <name>` to add a new rider under another name,
or react 👎 to refuse. Adding a new rider (a ✅ on a name nobody has, or
`new`) asks once more: ✅ the bot's ➕ question to add them, 👎 to drop it. A
request nobody answers expires after 24 hours and the app can ask again; the
bot edits the request to say how it ended. A new rider's own site
(`<name>.downwind.pro`) still needs adding on the server.

A device is any 4 or more characters of its hash from `!people`. An iPhone
vouches for its paired Apple Watch, so linking the phone links the watch too.

In the main room admins also have `!rooms` (every room the bot is in, with what
each gets), `!room 2 sources off` (`!alerts` for another room, by its `!rooms`
number) and `!room 2 leave`. Inviting the bot to a new room asks the main room
first; an admin's ✅ there lets it join.

The bot can't read encrypted rooms.
