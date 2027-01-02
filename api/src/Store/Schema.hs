-- | The tables, as the first (Python) server made them, and the columns
-- added to them since: 'migrate' brings a file of any age up to date.
module Store.Schema
  ( migrate
  ) where

import           Control.Monad (unless, when)
import           Data.Foldable (for_)
import           Data.Text     (Text)
import qualified Data.Text     as T
import           Store.Db      (Conn, script, tableColumns)

-- | Create what's missing, add the columns older files lack, drop the ones
-- that are gone, and move tables that were replaced. Renames come first, so
-- the tables below are only ever made under the names they have now.
migrate :: Conn -> IO ()
migrate c = do
  for_ renamedColumns \(table, column) -> do
    have <- tableColumns c table
    when (column `elem` have) $
      script c ("ALTER TABLE " <> table <> " RENAME COLUMN " <> column <> " TO device")
  for_ renamedTables \(old, new) -> do
    have <- tableColumns c old
    taken <- tableColumns c new
    unless (null have || not (null taken)) $
      script c ("ALTER TABLE " <> old <> " RENAME TO " <> new)
  script c (T.unlines tables)
  -- whether crew_members had help before this: a file from before help was a
  -- crew's flag gets it below, and then keepHelpOff
  helpWas <- elem "help" <$> tableColumns c "crew_members"
  -- likewise whether messages had their look: a file from before gets the
  -- crews' messages turned on, once (crewMessagesOn)
  lookWas <- elem "extra" <$> tableColumns c "live_messages"
  for_ added \(table, cols) -> do
    have <- tableColumns c table
    for_ [new | new@(name, _) <- cols, name `notElem` have] \(name, kind) ->
      script c ("ALTER TABLE " <> table <> " ADD COLUMN " <> name <> " " <> kind)
  for_ dropped \(table, column) -> do
    have <- tableColumns c table
    when (column `elem` have) $
      script c ("ALTER TABLE " <> table <> " DROP COLUMN " <> column)
  for_ replaced \(old, move) -> do
    have <- tableColumns c old
    unless (null have) (script c (move <> "; DROP TABLE " <> old))
  -- Uploads from before tries were counted are on their first: 0 would
  -- leave them no tries at all, and stuck on their first failure (dwp #84).
  script c "UPDATE uploads SET tries = 1 WHERE tries < 1"
  unless helpWas (script c keepHelpOff)
  unless lookWas (script c crewMessagesOn)

-- | When riders' messages became the crew's way to reach each other (with
-- the escorts' look, and delivered as escorts' are), a crew's messages
-- became on unless turned off (Dustin 2026-12-29), for the riders already in
-- one too. Runs once, as live_messages gets its extra column. A file made
-- before this keeps the column's old default, 'ignore', but nothing adds a
-- membership without saying its flags (Store.Crews 'joined').
crewMessagesOn :: Text
crewMessagesOn = "UPDATE crew_members SET messages = 'notify'"

-- | When help became a crew's flag, on for every membership by default: a
-- rider who had turned "help requests from any rider" off on every device
-- they have keeps it off in their crews too, rather than having it come back
-- on through them. Runs once, as the column is added.
keepHelpOff :: Text
keepHelpOff =
  "UPDATE crew_members SET help = 'ignore' WHERE rider IN\
  \ (SELECT d.rider FROM devices d JOIN push_devices p USING (device)\
  \ WHERE d.rider IS NOT NULL GROUP BY d.rider HAVING max(p.help) = 0)"

-- | An older file's name for a table. SQLite renames it where it stands, so
-- the rows stay put; one already renamed is left alone.
renamedTables :: [(Text, Text)]
renamedTables = [("people", "devices")]

-- | The column every table used for a device — the hash of its public key —
-- under the names older files gave the tables. 'device' is what the code,
-- and the Device type, have always called it.
renamedColumns :: [(Text, Text)]
renamedColumns =
  [ ("events", "person")
  , ("people", "person")
  , ("uploads", "person")
  , ("live_sessions", "person")
  , ("push_devices", "person")
  , ("push_asks", "person")
  , ("exports", "person")
  , ("workout_health", "person")
  ]

-- | Columns removed once they shipped, by table: gone from an older file
-- too, since nothing reads them. The crews' memberships say who a device
-- follows now, so push_devices keeps no list of its own; a replay is not
-- news, so it keeps no switch of its own either; and the two crews that
-- cover everyone each say the four kinds, so one guest switch is not enough
-- for either of them.
dropped :: [(Text, Text)]
dropped = [ ("push_devices", "riders"), ("push_devices", "replays"), ("push_devices", "guests") ]

-- | Tables that were replaced, and how their rows move to the new one.
replaced :: [(Text, Text)]
replaced =
  [ ( "push_arrivals" -- one time per device and rider, until 2026-12
    , "INSERT OR IGNORE INTO push_asks(device, rider, minutes, day, fired)\
      \ SELECT person, rider, minutes, day, fired FROM push_arrivals" )
  ]

tables :: [Text]
tables =
  [ "CREATE TABLE IF NOT EXISTS events("
  , "  id INTEGER PRIMARY KEY AUTOINCREMENT,  -- log order; the sync reads after its last id"
  , "  device TEXT NOT NULL,                  -- hash of the device's public key"
  , "  seq INTEGER NOT NULL,                  -- the device's own counter"
  , "  ts TEXT NOT NULL,                      -- when the device made it (its clock)"
  , "  received TEXT NOT NULL,                -- when the server stored it"
  , "  cmd TEXT NOT NULL,"
  , "  run TEXT NOT NULL,"
  , "  at TEXT,                               -- going: HH:MM"
  , "  score INTEGER,                         -- rate: 0-10"
  , "  UNIQUE(device, seq)"
  , ");"
  , "CREATE INDEX IF NOT EXISTS events_run ON events(run);"
  , "CREATE TABLE IF NOT EXISTS devices(       -- what we know about a device (the bot's !people)"
  , "  device TEXT PRIMARY KEY,"
  , "  hidden INTEGER NOT NULL DEFAULT 0,     -- 1: left out of the public counts"
  , "  note TEXT,"
  , "  changed TEXT,"
  , "  rider TEXT,                            -- the dwp rider this device is linked to"
  , "  claim TEXT,                            -- the name the app asked for, until linked or refused"
  , "  refused TEXT,                          -- a claim that was turned down"
  , "  vouched_by TEXT,                       -- the phone that said this is its watch; links follow it"
  , "  claimed TEXT,                          -- when the claim came in; it expires after CLAIM_TTL"
  , "  why TEXT,                              -- why refused: \"not approved\", \"expired\""
  , "  quiet INTEGER NOT NULL DEFAULT 0       -- 1: its group's news notifies only as a guest's would (!quiet)"
  , ");"
  , "CREATE TABLE IF NOT EXISTS uploads(      -- GPX files from the phone app"
  , "  id TEXT PRIMARY KEY,                   -- the app's UUID, so a resend finds the first"
  , "  device TEXT NOT NULL,"
  , "  rider TEXT NOT NULL,                   -- the device's rider when it came in"
  , "  received TEXT NOT NULL,"
  , "  name TEXT NOT NULL,                    -- the file's name"
  , "  foil TEXT NOT NULL,                    -- as picked in the app; \"new <name>\" for a new one,"
  , "                                         -- \"unspecified\" for none; changed by POST /app/uploads/gear"
  , "  board TEXT,"
  , "  gpx BLOB,                              -- dropped once imported"
  , "  state TEXT NOT NULL,                   -- queued, importing, done, failed (old rows: trial)"
  , "  taken TEXT,                            -- when the bot started importing it"
  , "  finished TEXT,"
  , "  report TEXT,                           -- JSON: {text, url, run} or {why, final?}"
  , "  tries INTEGER NOT NULL DEFAULT 1,      -- times queued for the bot: 1 unless it was"
  , "                                         -- tried again after failing (dwp #84)"
  , "  retry_at TEXT,                         -- when the next try is due, if one is"
  , "  stuck INTEGER NOT NULL DEFAULT 0       -- 1: out of tries, for a person to look at"
  , ");"
  , "CREATE INDEX IF NOT EXISTS uploads_state ON uploads(state);"
  , "CREATE TABLE IF NOT EXISTS live_sessions(  -- a run the watch is recording"
  , "  id TEXT PRIMARY KEY,                     -- the app's UUID for the run"
  , "  device TEXT NOT NULL,"
  , "  rider TEXT NOT NULL,"
  , "  spot TEXT,"
  , "  started REAL NOT NULL,                   -- epoch seconds, the device's clock"
  , "  last REAL,                               -- the latest point's t"
  , "  ended REAL                               -- when the last batch said so (server clock)"
  , ");"
  , "CREATE INDEX IF NOT EXISTS live_sessions_rider ON live_sessions(rider, last);"
  , "CREATE TABLE IF NOT EXISTS live_points("
  , "  session TEXT NOT NULL,"
  , "  t REAL NOT NULL,"
  , "  lat REAL NOT NULL,"
  , "  lon REAL NOT NULL,"
  , "  spd REAL,"
  , "  hr INTEGER,"
  , "  PRIMARY KEY(session, t)"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS live_messages(  -- quick messages sent from a live run"
  , "  session TEXT NOT NULL,"
  , "  id TEXT NOT NULL,                        -- the app's id for the message"
  , "  t REAL NOT NULL,                         -- when it was sent, the device's clock"
  , "  text TEXT NOT NULL,"
  , "  urgent INTEGER NOT NULL,                 -- 1: alerts everyone, stays on the map"
  , "  received REAL NOT NULL,                  -- server clock"
  , "  PRIMARY KEY(session, id)"
  , ") WITHOUT ROWID;"
  , "CREATE INDEX IF NOT EXISTS live_messages_received ON live_messages(received);"
  , "CREATE TABLE IF NOT EXISTS live_hints(     -- an escort's hints to its riders (dwp #164, #209)"
  , "  session TEXT NOT NULL,                   -- the escort's session"
  , "  id TEXT NOT NULL,                        -- the escort app's id for it"
  , "  t REAL NOT NULL,                         -- when it was sent, the device's clock"
  , "  kind TEXT NOT NULL,"
  , "  text TEXT,"
  , "  to_riders TEXT NOT NULL,                 -- JSON list of riders; empty: everyone the escort is with"
  , "  lat REAL,"
  , "  lon REAL,"
  , "  extra TEXT NOT NULL,                     -- JSON: the hint's other keys (emoji, aim, ack...)"
  , "  received REAL NOT NULL,                  -- server clock"
  , "  stored REAL NOT NULL,                    -- server clock: when it was written, for the sync"
  , "  PRIMARY KEY(session, id)"
  , ") WITHOUT ROWID;"
  , "CREATE INDEX IF NOT EXISTS live_hints_stored ON live_hints(stored);"
  , "CREATE TABLE IF NOT EXISTS live_hint_receipts( -- a rider's device took a hint to show, or they acknowledged it (dwp #171, #209)"
  , "  session TEXT NOT NULL,                   -- the rider's session"
  , "  hint TEXT NOT NULL,                      -- live_hints.id"
  , "  state TEXT NOT NULL,                     -- got or acked"
  , "  said_at REAL NOT NULL,                   -- server clock: when the device said so"
  , "  stored REAL NOT NULL,                    -- server clock: when it was written, for the sync"
  , "  PRIMARY KEY(session, hint, state)"
  , ") WITHOUT ROWID;"
  , "CREATE INDEX IF NOT EXISTS live_hint_receipts_stored ON live_hint_receipts(stored);"
  , "CREATE TABLE IF NOT EXISTS live_bans(      -- no live sharing from a rider until a time (the bot's !ban)"
  , "  who TEXT PRIMARY KEY,                    -- the rider, or a guest's name"
  , "  ends REAL NOT NULL,                      -- epoch seconds, server clock"
  , "  at REAL NOT NULL                         -- when it was set"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS push_devices(   -- who wants live run notifications"
  , "  device TEXT PRIMARY KEY,                 -- the device (hash of its key)"
  , "  platform TEXT NOT NULL,                  -- apns, apns-sandbox, fcm"
  , "  app TEXT NOT NULL,                       -- bundle id: the APNs topic"
  , "  token TEXT NOT NULL,"
  , "  started INTEGER NOT NULL,"
  , "  ended INTEGER NOT NULL,"
  , "  updated REAL NOT NULL,"
  , "  replays INTEGER NOT NULL DEFAULT 0,      -- 1: replays notify too"
  , "  messages INTEGER NOT NULL DEFAULT 0,     -- 1: quick messages from other riders"
  , "  help INTEGER NOT NULL DEFAULT 1,         -- 1: urgent messages from anyone"
  , "  arriving INTEGER NOT NULL DEFAULT 0,     -- minutes: a rider that close to their destination (0: off)"
  , "  going INTEGER NOT NULL DEFAULT 0,        -- 1: riders saying they're going to a run"
    -- "any registered user" is the four above; "unregistered users" is the same
    -- four for a rider we don't know, and neither has a crew_members row.
  , "  unregistered_going INTEGER NOT NULL DEFAULT 0, "
  , "  unregistered_started INTEGER NOT NULL DEFAULT 0, "
  , "  unregistered_ended INTEGER NOT NULL DEFAULT 0, "
  , "  unregistered_messages INTEGER NOT NULL DEFAULT 0,"
  , "  unregistered_help INTEGER,               -- 1: urgent messages from an unregistered rider; null: as help (an older app)"
    -- which runs each of the two crews hears about (dwp #116), as crew_members keeps them
  , "  runs TEXT NOT NULL DEFAULT 'downwind',"
  , "  activities TEXT,"
  , "  unregistered_runs TEXT NOT NULL DEFAULT 'downwind',"
  , "  unregistered_activities TEXT,"
    -- the conditions alerts it wants (dwp #139): the lowest level per side, 0 off
  , "  conditions_kihei INTEGER NOT NULL DEFAULT 0,"
  , "  conditions_ns INTEGER NOT NULL DEFAULT 0"
  , ");"
  , "CREATE TABLE IF NOT EXISTS push_asks(     -- \"tell me when they're close\" (dwp #75): a device's group asks"
  , "  device TEXT NOT NULL,                    -- the device that asked (its group shares the ask)"
  , "  rider TEXT NOT NULL,"
  , "  minutes INTEGER NOT NULL,                -- one row per time asked for"
  , "  day TEXT,                                -- HST date a today-only request is for; null: every run"
  , "  fired TEXT,                              -- HST date a today-only request was used"
  , "  PRIMARY KEY(device, rider, minutes)"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS push_switch(    -- the bot's !push off: no notifications go out (one row, or none: on)"
  , "  id INTEGER PRIMARY KEY CHECK (id = 1),"
  , "  since REAL NOT NULL                       -- server clock: when it went off"
  , ");"
  , "CREATE TABLE IF NOT EXISTS admins(         -- riders who can use the apps' admin controls (API.Admin)"
  , "  rider TEXT PRIMARY KEY,"
  , "  added_by TEXT,                           -- the admin (or bot sender) who made them one"
  , "  added_at REAL                            -- server clock"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS admin_log(      -- every admin change from the apps or the bot's !admin (API.Admin)"
  , "  id INTEGER PRIMARY KEY AUTOINCREMENT,    -- the sync's key"
  , "  at REAL NOT NULL,                        -- server clock"
  , "  by TEXT NOT NULL,                        -- the admin rider, or the bot's sender"
  , "  device TEXT,                             -- the admin's device; null from the bot"
  , "  op TEXT NOT NULL,                        -- push, hide, quiet, ban, end, link, admin-add, ..."
  , "  args TEXT NOT NULL,                      -- JSON: the op's fields"
  , "  refused TEXT                             -- why it was refused; null: done"
  , ");"
  , "CREATE TABLE IF NOT EXISTS push_sent(      -- each (session, kind) is handled once"
  , "  session TEXT NOT NULL,                   -- a live session, or plan:<run>:<rider or device>"
  , "  kind TEXT NOT NULL,                      -- started, ended, message:<id>, plan:<event id>"
  , "  at REAL NOT NULL,"
  , "  sent INTEGER NOT NULL,                   -- devices it went to (0: skipped)"
  , "  PRIMARY KEY(session, kind)"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS exports(        -- data exports from the apps"
  , "    id TEXT PRIMARY KEY,"
  , "    device TEXT NOT NULL,                  -- the device that asked"
  , "    rider TEXT NOT NULL,"
  , "    requested REAL NOT NULL,               -- unix seconds"
  , "    state TEXT NOT NULL,                   -- queued | building | done | failed"
  , "    taken REAL,"
  , "    finished REAL,"
  , "    platform TEXT, app TEXT, token TEXT,   -- where the notification goes"
  , "    url TEXT, expires REAL, runs INTEGER, size INTEGER, why TEXT,"
  , "    notified INTEGER NOT NULL DEFAULT 0"
  , ");"
  , "CREATE INDEX IF NOT EXISTS exports_rider ON exports(rider, requested);"
  , "CREATE INDEX IF NOT EXISTS exports_state ON exports(state);"
  , "CREATE TABLE IF NOT EXISTS edits(         -- run and gear edits from the apps and the site (dwp #175)"
  , "  id TEXT PRIMARY KEY,                     -- the device's id for it: sending it again changes nothing"
  , "  device TEXT NOT NULL,                    -- the device that sent it"
  , "  rider TEXT NOT NULL,"
  , "  subject TEXT,                            -- run | gear | rider: what it's of (null: before it was kept, see impliedSubject)"
  , "  run TEXT,                                -- the run's id; null unless it's a run's"
  , "  field TEXT NOT NULL,                     -- activity, downwind, gear:<kind>, trim, glitch:<tsi>, split, join, gear-item:<kind>"
  , "  from_value TEXT,                         -- JSON: what the device saw; null when it can't know"
  , "  to_value TEXT NOT NULL,                  -- JSON: what it's to be"
  , "  made REAL NOT NULL,                      -- unix seconds, the device's clock: when the rider asked"
  , "  received REAL NOT NULL,                  -- unix seconds, server clock"
  , "  state TEXT NOT NULL,                     -- queued | applied | same | conflict | refused | failed"
  , "  current_value TEXT,                      -- JSON: for a conflict, what the field was"
  , "  why TEXT,"
  , "  done REAL                                -- when the bot settled it"
  , ");"
  , "CREATE INDEX IF NOT EXISTS edits_rider ON edits(rider, received);"
  , "CREATE INDEX IF NOT EXISTS edits_state ON edits(state);"
  , "CREATE TABLE IF NOT EXISTS workout_health(  -- health extras per workout"
  , "  rider TEXT NOT NULL,"
  , "  workout TEXT NOT NULL,                 -- the workout's id on the phone"
  , "  device TEXT NOT NULL,                  -- the device that sent it last"
  , "  start TEXT NOT NULL,"
  , "  \"end\" TEXT NOT NULL,"
  , "  source TEXT,"
  , "  extras TEXT NOT NULL,                  -- JSON, as checked by _extras"
  , "  received TEXT NOT NULL,"
  , "  seq INTEGER NOT NULL,                  -- bumped on every change; the sync reads after it"
  , "  PRIMARY KEY (rider, workout)"
  , ");"
  , "CREATE INDEX IF NOT EXISTS workout_health_seq ON workout_health(seq);"
  , "CREATE TABLE IF NOT EXISTS crews(        -- a named set of riders who hear about each other"
  , "  id TEXT PRIMARY KEY,                    -- a uuid, as exports.id; what crew_members points at"
  , "  name TEXT NOT NULL                      -- as it's shown: the key is not a name"
  , ");"
  , "CREATE TABLE IF NOT EXISTS crew_members( -- who's in a crew, and what that rider wants in it"
  , "  crew TEXT NOT NULL,                     -- crews.id"
  , "  rider TEXT NOT NULL,"
  , "  going TEXT NOT NULL DEFAULT 'ignore',    -- ignore | notify: a rider saying they're going"
  , "  started TEXT NOT NULL DEFAULT 'ignore',  -- a rider starting a run"
  , "  ended TEXT NOT NULL DEFAULT 'ignore',    -- a run finishing, or going quiet"
  , "  messages TEXT NOT NULL DEFAULT 'notify', -- messages from a rider in the crew: on unless turned off (crewMessagesOn)"
  , "  help TEXT NOT NULL DEFAULT 'notify',     -- a rider in the crew asking for help: on unless turned off"
  , "  runs TEXT NOT NULL DEFAULT 'downwind',   -- downwind | all: which of their runs it hears about (dwp #116)"
  , "  activities TEXT,                         -- JSON list of activity slugs it hears about; null: any"
  , "  PRIMARY KEY(crew, rider)"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS device_calls(  -- what each device's signed calls were made with"
  , "  device TEXT NOT NULL,"
  , "  path TEXT NOT NULL,                      -- /app/events, /app/live, ..."
  , "  agent TEXT NOT NULL,                     -- the User-Agent header (\"\" for none): app, build, OS"
  , "  first TEXT NOT NULL,                     -- HST ISO, as events.received"
  , "  last TEXT NOT NULL,"
  , "  n INTEGER NOT NULL,                      -- calls this way"
  , "  PRIMARY KEY(device, path, agent)"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS records(      -- what the conditions services keep for the dwp database (Store.Records)"
  , "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  , "  kind TEXT NOT NULL,                     -- rating, alerts, swell"
  , "  stamp TEXT NOT NULL,                    -- the service's own stamp for it: a resend finds the first"
  , "  received REAL NOT NULL,                 -- server clock"
  , "  body TEXT NOT NULL,                     -- JSON, as sent"
  , "  UNIQUE(kind, stamp)"
  , ");"
  , "CREATE TABLE IF NOT EXISTS run_checks(  -- what the phones computed of their runs (Store.RunChecks, dwp #195)"
  , "  id INTEGER PRIMARY KEY AUTOINCREMENT,   -- the sync's key"
  , "  upload TEXT NOT NULL,                   -- the upload's id: app_uploads says the run it became"
  , "  rider TEXT NOT NULL,"
  , "  device TEXT NOT NULL,"
  , "  rules INTEGER NOT NULL,                 -- run-rules.json's version"
  , "  app TEXT NOT NULL,                      -- the build"
  , "  stats TEXT NOT NULL,                    -- JSON, as sent"
  , "  received REAL NOT NULL,                 -- server clock"
  , "  UNIQUE(upload, device, rules, app)"
  , ");"
  , "CREATE TABLE IF NOT EXISTS display_units( -- the units a person reads numbers in (dwp #255, Store.DisplayUnits)"
  , "  kind TEXT NOT NULL,                     -- rider: a linked person's; device: an unlinked group's, on its head"
  , "  owner TEXT NOT NULL,                    -- the rider, or the device"
  , "  units TEXT NOT NULL,                    -- JSON: {wind, speed, distance, temperature, height, clock, date}"
  , "  changed REAL NOT NULL,                  -- server clock"
  , "  PRIMARY KEY(kind, owner)"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS synced(       -- how far the dwp database has each table (Store.Dump)"
  , "  name TEXT PRIMARY KEY,                  -- the table"
  , "  upto REAL NOT NULL                      -- every row stored before this (server clock) is in it"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS mqtt_outbox(  -- messages not yet acknowledged by the broker (mqtt_link.py)"
  , "  id INTEGER PRIMARY KEY,"
  , "  topic TEXT NOT NULL,"
  , "  body BLOB NOT NULL,"
  , "  created REAL NOT NULL"
  , ");"
  , "CREATE TABLE IF NOT EXISTS bot_requests(  -- trims, gear, glitches, splits until dwp-importer has done them (dwp #214)"
  , "  id TEXT PRIMARY KEY,                    -- the importer's done names it"
  , "  kind TEXT NOT NULL,                     -- trim | run-gear | glitch | split | gear"
  , "  body TEXT NOT NULL,                     -- what the importer hears (JSON)"
  , "  made REAL NOT NULL,                     -- unix seconds"
  , "  done REAL                               -- unix seconds, once the importer says so"
  , ");"
  , "CREATE INDEX IF NOT EXISTS bot_requests_open ON bot_requests(done, made);"
  , "CREATE TABLE IF NOT EXISTS motion_switch(  -- who may send watch motion captures (dwp #265, Store.Motion)"
  , "  rider TEXT PRIMARY KEY,                 -- a rider, or * for everyone"
  , "  allowed INTEGER NOT NULL,               -- 1 on, 0 off; a rider's row wins over everyone's"
  , "  changed REAL NOT NULL                   -- server clock"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS motion_captures( -- a watch motion capture offered, until the dwp database has it (dwp #265)"
  , "  upload TEXT PRIMARY KEY,                -- the run's upload id"
  , "  rider TEXT NOT NULL,"
  , "  device TEXT NOT NULL,                   -- the device that offered it"
  , "  bytes INTEGER NOT NULL,                 -- the gzipped CSV's size"
  , "  parts INTEGER NOT NULL,                 -- how many parts it comes in (API.Motion.partBytes each)"
  , "  offered REAL NOT NULL,                  -- server clock"
  , "  complete REAL                           -- server clock: every part is in"
  , ") WITHOUT ROWID;"
  , "CREATE TABLE IF NOT EXISTS motion_parts(   -- a staged capture's parts, as sent"
  , "  upload TEXT NOT NULL,"
  , "  part INTEGER NOT NULL,                  -- from 0: bytes part*partBytes on"
  , "  data BLOB NOT NULL,"
  , "  PRIMARY KEY(upload, part)"
  , ");                                      -- with rowids: SQLite keeps big rows better in them"
  ]

-- | Columns added after a table first shipped, by table.
added :: [(Text, [(Text, Text)])]
added =
  [ ("uploads", [("source", "TEXT"), ("gear_seq", "INTEGER NOT NULL DEFAULT 0"), ("gear_done", "INTEGER NOT NULL DEFAULT 0"), ("gear_error", "TEXT")
                , ("tries", "INTEGER NOT NULL DEFAULT 1"), ("retry_at", "TEXT"), ("stuck", "INTEGER NOT NULL DEFAULT 0")
                , ("app", "TEXT")]) -- what recorded it: the GPX's creator, "phone/1.0.123"
  , ("live_sessions", [("replay_of", "TEXT"), ("replay_started", "REAL"), ("foil", "TEXT"), ("board", "TEXT"), ("dest", "TEXT"), ("dest_lat", "REAL"), ("dest_lon", "REAL"), ("dest_seq", "INTEGER"), ("dest_at", "REAL"), ("escort", "TEXT"), ("escort_label", "TEXT"), ("escort_for", "TEXT"), ("went", "INTEGER"), ("downwind", "INTEGER"), ("emoji", "TEXT")
                     , ("activity", "TEXT") -- what the app said the run is (sup_foil, wing, …; dwp #116); null: it didn't say
                     , ("changed", "REAL") -- server clock: the last write, for the sync (dwp #181)
                     , ("stopped", "REAL") -- server clock: an admin ended it, so more from it is refused (dwp #199)
                     , ("test", "INTEGER")]) -- 1: a test run (simulator, Test mode): only the rider's own devices hear of it
  , ("live_points", [("got", "REAL")]) -- server clock: when it was stored, for the sync
  , ("live_messages", [ ("stored", "REAL") -- server clock: when it was written, for the sync (received is when it came)
                      , ("extra", "TEXT")]) -- JSON: its look (emoji, color, ack); null: an older app's, shown neutral. See crewMessagesOn
  , ("push_devices", [("replays", "INTEGER NOT NULL DEFAULT 0"), ("messages", "INTEGER NOT NULL DEFAULT 0"), ("help", "INTEGER NOT NULL DEFAULT 1"), ("guests", "INTEGER NOT NULL DEFAULT 0"), ("arriving", "INTEGER NOT NULL DEFAULT 0"), ("going", "INTEGER NOT NULL DEFAULT 0")
                    , ("unregistered_going", "INTEGER NOT NULL DEFAULT 0"), ("unregistered_started", "INTEGER NOT NULL DEFAULT 0")
                    , ("unregistered_ended", "INTEGER NOT NULL DEFAULT 0"), ("unregistered_messages", "INTEGER NOT NULL DEFAULT 0")
                    , ("unregistered_help", "INTEGER") -- null: as help, for a device an older app registered
                    , ("runs", "TEXT NOT NULL DEFAULT 'downwind'"), ("activities", "TEXT") -- dwp #116: existing devices hear downwinds only
                    , ("unregistered_runs", "TEXT NOT NULL DEFAULT 'downwind'"), ("unregistered_activities", "TEXT")
                    , ("conditions_kihei", "INTEGER NOT NULL DEFAULT 0"), ("conditions_ns", "INTEGER NOT NULL DEFAULT 0")]) -- dwp #139
  , ("crew_members", [ ("help", "TEXT NOT NULL DEFAULT 'notify'") -- see keepHelpOff
                     , ("runs", "TEXT NOT NULL DEFAULT 'downwind'"), ("activities", "TEXT")]) -- dwp #116: existing crews hear downwinds only
  , ("edits", [("subject", "TEXT")]) -- what an edit is of (dwp #175)
  , ("devices", [("rider", "TEXT"), ("claim", "TEXT"), ("refused", "TEXT"), ("vouched_by", "TEXT"), ("claimed", "TEXT"), ("why", "TEXT")
                , ("quiet", "INTEGER NOT NULL DEFAULT 0")
                , ("via", "TEXT"), ("model", "TEXT"), ("os", "TEXT"), ("ver", "TEXT"), ("ip", "TEXT")
                , ("kind", "TEXT")])
  ]
