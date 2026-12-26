-- | The run events and the devices table: storing a
-- device's batch, its claim and the devices it vouches for; what a device
-- is told about itself; the went a recorded run adds; the bot's devices
-- changes; and the sync's reads.
--
-- Times in these tables are ISO text: @ts@ as the device wrote it,
-- everything the server stamps in HST ('hstIso').
module Store.Events
  ( acceptEvents
  , account
  , mine
  , group
  , went
  , expire
  , after
  , change
  , devices
  , deviceRow
  , riderOf
  , linkedRiders
  , publicDay
  , linkByCode
  , noteCall
  , forgetStaleTests
  ) where

import           API.Check             (Check, refuse)
import           API.Counts            (Latest (..))
import           API.Events
import           API.Time              (hst, hstDay, hstIso, isoUtc)
import           API.Types             (Device (..), Rider (..))
import           API.Units             (Timestamp (..))
import           Control.Applicative   ((<|>))
import           Control.Monad         (unless, when)
import           Data.Foldable         (for_)
import           Data.Int              (Int64)
import           Data.List             (sort)
import qualified Data.Map.Strict       as M
import           Data.Maybe            (fromMaybe, isJust, listToMaybe,
                                        mapMaybe)
import           Data.Text             (Text)
import qualified Data.Text             as T
import           Data.Time             (Day, UTCTime, addDays, addUTCTime,
                                        localTimeOfDay, todHour, todMin,
                                        utcToZonedTime, zonedTimeToLocalTime)
import           Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import           Database.SQLite3      (SQLData (..))
import           Store.Db

-- * A batch

-- | Store a checked batch from a device: its events (the outcomes it may
-- still send are acked, not kept), its claim, the devices it vouches for.
-- @from@ is the address the call came from, kept with a claim so a room
-- admin can see where a name is coming from. The ack is the highest seq the
-- log holds for the device.
acceptEvents :: Conn -> Device -> EventBatch -> Maybe Text -> UTCTime -> IO Int
acceptEvents c who b from now = do
  for_ [e | e <- b.events, fromDevice e.cmd] \e ->
    execute c "INSERT OR IGNORE INTO events(device, seq, ts, received, cmd, run, at, score) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
      [toField who, toField e.seq, toField e.ts, toField received, toField (cmdText e.cmd), toField e.run, toField e.at, toField e.score]
  for_ b.asking \a -> ask c who a from received
  for_ b.devices \d -> vouch c who d received
  expire c now
  held <- queryOne c "SELECT max(seq) AS n FROM events WHERE device = ? AND seq > 0" [toField who]
  pure (maximum (maybe 0 (fromMaybe 0 . col "n") held : [e.seq | e <- b.events, not (fromDevice e.cmd)]))
  where
    received = hstIso now

-- | A name asked for, with what the app said about itself and where the call
-- came from. The name is stored only when it will do; the rest is kept
-- either way, so a name that won't do still tells a room admin what kind of
-- device and network it came from.
ask :: Conn -> Device -> Asking -> Maybe Text -> Text -> IO ()
ask c who a from at = do
  askName c who (T.toLower (T.strip a.name)) at
  -- what it said about itself, kept rather than lost when it said nothing
  execute c
    "UPDATE devices SET via = coalesce(?, via), model = coalesce(?, model), os = coalesce(?, os),\
    \ ver = coalesce(?, ver), ip = coalesce(?, ip), kind = coalesce(?, kind) WHERE device = ?"
    [toField a.via, toField a.model, toField a.os, toField a.ver, toField from, toField (kindName <$> a.kind), toField who]

-- | The name itself: dropped when it's the name the device already has, left
-- as it was when it's the one already asked or turned down (an expired one
-- may be asked again), and otherwise stored as the claim.
askName :: Conn -> Device -> Text -> Text -> IO ()
askName c who name at = do
  p <- queryOne c "SELECT rider, claim, refused, why FROM devices WHERE device = ?" [toField who]
  case p of
    Just row
      -- back to the name it has: drop any other ask
      | Just name == col "rider" row ->
          execute c "UPDATE devices SET claim = NULL, refused = NULL, why = NULL, changed = ? WHERE device = ?" [toField at, toField who]
      -- already asked, or already turned down (an expired one can ask again)
      | Just name == col "claim" row -> pure ()
      | Just name == col "refused" row && null (col @(Maybe Text) "claim" row) && col "why" row /= Just ("expired" :: Text) -> pure ()
    _ ->
      -- a bad name is answered in the account, never by refusing the batch
      execute c
        "INSERT INTO devices(device, claim, claimed, refused, why, changed) VALUES (?, ?, ?, ?, ?, ?)\
        \ ON CONFLICT(device) DO UPDATE SET claim = excluded.claim, claimed = excluded.claimed,\
        \ refused = excluded.refused, why = excluded.why, changed = excluded.changed"
        [toField who, toField (ok name), toField (at <$ ok name), toField (name <$ bad), toField bad, toField at]
  where
    bad = nameProblem name
    ok n = if isJust bad then Nothing else Just n

-- | The device follows the phone's rider from now on, unless a room admin
-- already linked it to someone directly.
vouch :: Conn -> Device -> Device -> Text -> IO ()
vouch c phone device at = unless (device == phone) do
  rider <- (>>= col @(Maybe Text) "rider") <$> queryOne c "SELECT rider FROM devices WHERE device = ?" [toField phone]
  execute c
    "INSERT INTO devices(device, vouched_by, rider, changed) VALUES (?, ?, ?, ?)\
    \ ON CONFLICT(device) DO UPDATE SET vouched_by = excluded.vouched_by, rider = excluded.rider,\
    \ changed = excluded.changed\
    \ WHERE devices.vouched_by = excluded.vouched_by OR devices.rider IS NULL"
    [toField device, toField phone, toField rider, toField at]
  -- linked through the phone: nothing left to ask for
  when (isJust rider) $
    execute c "UPDATE devices SET claim = NULL, refused = NULL WHERE device = ? AND vouched_by = ?" [toField device, toField phone]

-- | A linked device (the rider's phone) links the browser or command line
-- client that shows @code@ to its own rider (dwp #97), as it vouches for its
-- watch: the device must be asking, right now, to be that rider, and be a
-- browser or a command line client, never an app; one that the code names
-- alone. The device linked.
linkByCode :: Conn -> Device -> Text -> UTCTime -> IO (Check Device)
linkByCode c phone code now = do
  expire c now
  riderOf c phone >>= \case
    Nothing -> pure (refuse "this device isn't linked to a rider yet")
    Just r -> do
      found <- map (col "device") <$> query c
        "SELECT device FROM devices WHERE claim = ? AND kind IS NOT NULL AND substr(device, 1, ?) = ?"
        [toField r, toField codeLength, toField code]
      case found of
        [d] -> Right d <$ vouch c phone d (hstIso now)
        [] -> pure (refuse ("no browser is asking to be " <> riderName r <> " with that code; check it, or start again in the browser"))
        _ -> pure (refuse "more than one browser shows that code; start again in the browser")
  where
    riderName (Rider n) = n

-- | Claims nobody answered within 'claimTtl' turn into expired ones.
expire :: Conn -> UTCTime -> IO ()
expire c now =
  execute c "UPDATE devices SET refused = claim, why = 'expired', claim = NULL, changed = ? WHERE claim IS NOT NULL AND claimed < ?"
    [toField (hstIso now), toField (hstIso (addUTCTime (negate claimTtl) now))]

-- * What a device is told

-- | Where the device stands, or Nothing if it never claimed a name.
account :: Conn -> Device -> IO (Maybe Account)
account c who = (>>= accountOf) <$> queryOne c "SELECT rider, claim, refused, why FROM devices WHERE device = ?" [toField who]
  where
    accountOf row
      | Just name <- col "claim" row = Just (Account name Pending Nothing)
      | Just name <- col "refused" row = Just (refusedAs name (col "why" row))
      | Just name <- col "rider" row = Just (Account name Linked Nothing)
      | otherwise = Nothing
    refusedAs name = \case
      Just "expired" -> Account name Expired (Just "nobody answered; ask again")
      why -> Account name Refused (Just (fromMaybe "not approved" (why <|> nameProblem name)))

-- | Every device in the device's group: its rider's devices, or else the
-- phone that vouched for it and the phone's other devices, or else itself
-- and what it vouched for.
group :: Conn -> Device -> IO [Device]
group c who = do
  p <- queryOne c "SELECT rider, vouched_by FROM devices WHERE device = ?" [toField who]
  case p >>= col @(Maybe Text) "rider" of
    Just r -> (\ds -> nubSorted (who : ds)) . map (col "device") <$> query c "SELECT device FROM devices WHERE rider = ?" [toField r]
    Nothing -> do
      ds <- map (col "device") <$> query c "SELECT device FROM devices WHERE vouched_by = ? AND rider IS NULL" [toField head']
      pure (nubSorted (who : head' : ds))
      where
        head' = fromMaybe who (p >>= col "vouched_by")
  where
    nubSorted = M.keys . M.fromList . map (,())

-- | One event row, for working out the latest per run and kind.
data Said = Said {device :: Device, seq :: Int, ts :: Text, cmd :: Text, run :: Text, at :: Maybe Text, score :: Maybe Int}

said :: Row -> Said
said r = Said (col "device" r) (col "seq" r) (col "ts" r) (col "cmd" r) (col "run" r) (col "at" r) (col "score" r)

-- | Whether r replaces old for the same run and kind: within a device the
-- higher seq (rows come in seq order), between devices, or against a went
-- the server made, the later ts.
later :: Said -> Said -> Bool
later old r
  | old.device == r.device && old.seq > 0 && r.seq > 0 = True
  | otherwise = isoUtc r.ts >= isoUtc old.ts

-- | The latest per key, in the rows' order.
latestBy :: Ord k => (Said -> k) -> [Said] -> M.Map k Said
latestBy key = foldl' step M.empty
  where
    step m r = M.alter (Just . maybe r (\old -> if later old r then r else old)) (key r) m

-- | What the device's group said (and the server inferred) about today's
-- and yesterday's runs: one per run and kind, in run order.
mine :: Conn -> Device -> UTCTime -> IO [Mine]
mine c who now = do
  devs <- group c who
  rows <- query c
    ("SELECT device, seq, ts, cmd, run, at, score FROM events WHERE device IN (" <> marks devs
      <> ") AND substr(run, 1, 10) IN (?, ?) ORDER BY device, seq")
    (map toField devs <> [toField (day (-1)), toField (day 0)])
  pure (mapMaybe shown (M.elems (latestBy (\s -> (s.run, kindOfText s.cmd)) (map said rows))))
  where
    day n = T.pack (show (addDays n (hstDay now)))
    shown s = (\cmd -> Mine s.run cmd s.at s.score) <$> parseCmd s.cmd
    kindOfText = fmap kindOf . parseCmd

marks :: [a] -> Text
marks xs = T.intercalate "," ("?" <$ xs)

-- | The went a recorded run adds: for the run the device's group said they
-- were going to that HST day at the spot (the plan nearest the start), or
-- else the run of the hour it started. Its id, or Nothing if the group
-- already went to that run. A negative seq, so it never meets the device's
-- own counter.
went :: Conn -> Device -> Text -> Timestamp -> UTCTime -> IO (Maybe Int64)
went c who spot (Timestamp started) now = do
  devs <- group c who
  plans <- latestBy (.run) . map said <$> query c
    ("SELECT device, seq, ts, cmd, run, at, NULL AS score FROM events WHERE device IN (" <> marks devs
      <> ") AND run LIKE ? AND cmd IN ('going', 'not-going') ORDER BY device, seq")
    (map toField devs <> [toField (startDay <> "/" <> spot <> "/%")])
  wentTo c devs who (pick plans) start now
  where
    start = posixSecondsToUTCTime (realToFrac started)
    local = localTimeOfDay (zonedTimeToLocalTime (utcToZonedTime hst start))
    startDay = T.pack (show (hstDay start))
    minutes = todHour local * 60 + todMin local
    pick plans = maybe (startDay <> "/" <> spot <> "/" <> T.justifyRight 2 '0' (T.pack (show (todHour local)))) snd
      (listToMaybe (sort [(abs (clockMinutes at - minutes), p.run) | p <- M.elems plans, p.cmd == "going", Just at <- [p.at]]))
    clockMinutes at = digits (T.take 2 at) * 60 + digits (T.drop 3 at)
    digits = T.foldl' (\n d -> n * 10 + fromEnum d - fromEnum '0') 0

-- | Add a went for the run, unless the group already has one there.
wentTo :: Conn -> [Device] -> Device -> Text -> UTCTime -> UTCTime -> IO (Maybe Int64)
wentTo c devs who run start now = do
  done <- queryOne c
    ("SELECT 1 AS done FROM events WHERE device IN (" <> marks devs <> ") AND run = ? AND cmd = 'went' AND seq < 0")
    (map toField devs <> [toField run])
  case done of
    Just _ -> pure Nothing
    Nothing -> do
      next <- queryOne c "SELECT coalesce(min(min(seq), 0), 0) - 1 AS seq FROM events WHERE device = ?" [toField who]
      execute c "INSERT INTO events(device, seq, ts, received, cmd, run) VALUES (?, ?, ?, ?, 'went', ?)"
        [toField who, maybe (SQLInteger (-1)) (col "seq") next, toField (hstIso start), toField (hstIso now), toField run]
      Just <$> lastId c

-- * The bot's changes

-- | What a room admin did to a device: hide, unhide, link (to a rider; also
-- approves a claim), unlink, refuse (a claim). A link or unlink carries to
-- the watch the device vouched for. The device, found by a prefix of 4 or
-- more characters.
change :: Conn -> Text -> PeopleAction -> Maybe Text -> Maybe Text -> UTCTime -> IO (Check Device)
change c prefix action rider note now
  | action == Link, maybe True (isJust . nameProblem) rider =
      pure (refuse ("rider: " <> fromMaybe "a name" (nameProblem (fromMaybe "" rider))))
  | T.length prefix < 4 = pure (refuse "give at least 4 characters of the device")
  | otherwise = do
      found <- map (col "device") <$> query c
        "SELECT device FROM events WHERE device LIKE ? || '%' UNION SELECT device FROM devices WHERE device LIKE ? || '%'"
        [toField prefix, toField prefix]
      case found of
        [who] -> Right who <$ apply who
        _ -> pure (refuse (T.pack (show (length found)) <> " devices match " <> pyQuote prefix))
  where
    at = hstIso now
    apply who = case sets of
      Nothing -> forget who
      Just (set, setParams) -> do
        execute c "INSERT OR IGNORE INTO devices(device, changed) VALUES (?, ?)" [toField who, toField at]
        execute c ("UPDATE devices SET " <> set <> ", note = coalesce(?, note), changed = ? WHERE device = ?")
          (setParams <> [toField note, toField at, toField who])
        when (action `elem` [Link, Unlink]) $
          execute c "UPDATE devices SET rider = ?, claim = NULL, refused = NULL, changed = ? WHERE vouched_by = ?"
            [toField (if action == Link then rider else Nothing), toField at, toField who]
    sets = case action of
      Hide -> Just ("hidden = 1", [])
      Unhide -> Just ("hidden = 0", [])
      Quiet -> Just ("quiet = 1", [])
      Unquiet -> Just ("quiet = 0", [])
      Link -> Just ("rider = ?, claim = NULL, refused = NULL, why = NULL", [toField rider])
      Unlink -> Just ("rider = NULL", [])
      Refuse -> Just ("refused = coalesce(claim, refused), claim = NULL, why = 'not approved'", [])
      Forget -> Nothing
    forget who = forgetDevice c who at
    pyQuote t = "'" <> t <> "'"

-- | The device starts again: no name, claim, note or push registration
-- (its events stay in the log), and the watches that followed it are on
-- their own. @at@ is the time, HST ISO.
forgetDevice :: Conn -> Device -> Text -> IO ()
forgetDevice c who at = do
  dropDevice c who
  execute c "UPDATE devices SET vouched_by = NULL, rider = NULL, changed = ? WHERE vouched_by = ?" [toField at, toField who]

-- | The device's own rows go (its events stay in the log); what it vouched
-- for is left as it is.
dropDevice :: Conn -> Device -> IO ()
dropDevice c who = do
  execute c "DELETE FROM devices WHERE device = ?" [toField who]
  execute c "DELETE FROM push_devices WHERE device = ?" [toField who]
  execute c "DELETE FROM push_asks WHERE device = ?" [toField who]

-- | Forget every test device unused for 'testKeep' ('staleTest'): each as
-- it is now. One that comes back asks for a name again, and a test
-- rider's is accepted by itself. What one linked (a browser by its code, a
-- watch) keeps its rider: a simulator may have linked a rider's real
-- browser, and that browser must not be signed out by the sweep. Those
-- that are test devices themselves go in their own sweep.
forgetStaleTests :: Conn -> UTCTime -> IO [DeviceRow]
forgetStaleTests c now = do
  gone <- filter (staleTest (hstIso (addUTCTime (negate testKeep) now))) <$> devices c Nothing
  for_ gone \p -> do
    dropDevice c p.device
    execute c "UPDATE devices SET vouched_by = NULL WHERE vouched_by = ?" [toField p.device]
  pure (map forgotten gone)

-- * Reads

-- | Events after an id, oldest first, for the sync.
after :: Conn -> Int -> Int -> IO [StoredEvent]
after c lastSeen limit = map stored <$> query c "SELECT * FROM events WHERE id > ? ORDER BY id LIMIT ?" [toField lastSeen, toField limit]
  where
    stored r = StoredEvent (col "id" r) (col "device" r) (col "seq" r) (col "ts" r) (col "received" r) (col "cmd" r) (col "run" r) (col "at" r) (col "score" r)

-- | Everyone with events, a signed call, or a row in the devices table,
-- latest first; with a time, only those heard from or changed since.
devices :: Conn -> Maybe Text -> IO [DeviceRow]
devices c since = do
  cs <- M.fromListWith (flip (<>)) . map (\r -> (Device (col "device" r), [callOf r])) <$> query c
    "SELECT device, path, agent, first, last, n FROM device_calls ORDER BY device, last DESC" []
  filter recent . map (deviceRowOf cs) <$> query c
    -- a bare column beside max() comes from the row with the max (SQLite)
    "WITH ev AS (SELECT device, min(received) AS first, max(received) AS last, count(*) AS n,\
    \ group_concat(DISTINCT run) AS runs FROM events GROUP BY device),\
    \ calls AS (SELECT device, agent, max(last) AS seen FROM device_calls GROUP BY device),\
    \ everyone AS (SELECT device FROM ev UNION SELECT device FROM devices UNION SELECT device FROM calls)\
    \ SELECT x.device, ev.first, ev.last, coalesce(ev.n, 0) AS n, ev.runs,\
    \ coalesce(p.hidden, 0) AS hidden, coalesce(p.quiet, 0) AS quiet, p.note, p.rider, p.claim, p.refused, p.vouched_by, p.claimed, p.why,\
    \ p.changed, p.via, p.model, p.os, p.ver, p.ip, p.kind, calls.seen, calls.agent\
    \ FROM everyone x LEFT JOIN ev USING (device) LEFT JOIN devices p USING (device) LEFT JOIN calls USING (device)\
    \ ORDER BY max(coalesce(ev.last, ''), coalesce(calls.seen, ''), coalesce(p.changed, '')) DESC" []
  where
    recent p = maybe True (\t -> maximum (map (fromMaybe "") [p.last, p.changed, p.seen]) >= t) since
    callOf r = DeviceCall
      { path = col "path" r, agent = col "agent" r, first = col "first" r, last = col "last" r, n = col "n" r }

-- | A signed call: which device, to what, with what User-Agent ("" for
-- none). One row per device, path and agent, so a device that calls every
-- few seconds during a run adds no rows, only to its count. A known
-- device's ver follows what the agent says ('agentVer').
noteCall :: Conn -> Device -> Text -> Text -> UTCTime -> IO ()
noteCall c who path agent now = do
  execute c
    "INSERT INTO device_calls(device, path, agent, first, last, n) VALUES (?, ?, ?, ?, ?, 1)\
    \ ON CONFLICT(device, path, agent) DO UPDATE SET last = excluded.last, n = n + 1"
    [toField who, toField path, toField agent, toField at, toField at]
  -- the version it runs now, not only the one it had when it asked for a name
  old <- (>>= col "ver") <$> queryOne c "SELECT ver FROM devices WHERE device = ?" [toField who]
  for_ (agentVer old agent) \v ->
    when (Just v /= old) $ execute c "UPDATE devices SET ver = ? WHERE device = ?" [toField v, toField who]
  where
    at = hstIso now

-- | One device's row, as 'devices' has it.
deviceRow :: Conn -> Device -> IO (Maybe DeviceRow)
deviceRow c who = listToMaybe . filter (\p -> p.device == who) <$> devices c Nothing

deviceRowOf :: M.Map Device [DeviceCall] -> Row -> DeviceRow
deviceRowOf cs r =
  DeviceRow
    { device = col "device" r
    , first = col "first" r
    , last = col "last" r
    , n = col "n" r
    , runs = col "runs" r
    , hidden = col "hidden" r
    , quiet = col "quiet" r
    , note = col "note" r
    , rider = Rider <$> col "rider" r
    , claim = col "claim" r
    , refused = col "refused" r
    , vouchedBy = Device <$> col "vouched_by" r
    , claimed = col "claimed" r
    , why = col "why" r
    , changed = col "changed" r
    , via = col "via" r
    , model = col "model" r
    , os = col "os" r
    , ver = col "ver" r
    , ip = col "ip" r
    , kind = col "kind" r
    , seen = col "seen" r
    , agent = col "agent" r
    , calls = M.findWithDefault [] (Device (col "device" r)) cs
    }

-- | The rider a device is linked to.
riderOf :: Conn -> Device -> IO (Maybe Rider)
riderOf c who = fmap Rider . (>>= col "rider") <$> queryOne c "SELECT rider FROM devices WHERE device = ?" [toField who]

-- | Every linked device's rider.
linkedRiders :: Conn -> IO (M.Map Device Rider)
linkedRiders c = M.fromList . map (\r -> (col "device" r, col "rider" r)) <$> query c "SELECT device, rider FROM devices WHERE rider IS NOT NULL" []

-- | Everyone's latest word on a day's runs, as the public counts take it:
-- hidden devices left out, and a rider's devices (or a phone and the
-- watch that follows it) one group, the latest word between them winning.
publicDay :: Conn -> Day -> IO [Latest]
publicDay c d = do
  rows <- query c
    "SELECT coalesce(p.rider, p.vouched_by, e.device) AS grp, p.rider IS NOT NULL AS known, e.device,\
    \ e.seq, e.ts, e.cmd, e.run, e.at, e.score FROM events e LEFT JOIN devices p USING (device)\
    \ WHERE substr(e.run, 1, 10) = ? AND NOT coalesce(p.hidden, 0) ORDER BY e.device, e.seq"
    [toField (T.pack (show d))]
  pure (mapMaybe latest (M.elems (foldl' step M.empty [(col @Text "grp" r, col @Int "known" r /= 0, said r) | r <- rows])))
  where
    step m x@(g, _, s) = M.alter (Just . maybe x (\old@(_, _, o) -> if later o s then x else old)) (g, s.run, fmap kindOf (parseCmd s.cmd)) m
    latest (g, k, s) = (\cmd -> Latest {known = k, group = g, run = s.run, cmd, at = s.at, score = s.score}) <$> parseCmd s.cmd
