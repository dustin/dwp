-- | The push tables: who wants alerts and about what,
-- what's due, and what was handled (push_sent).
module Store.Push
  ( register
  , pushDue
  , nextPushDue
  , pushDevices
  , dropDevice
  , fireArrival
  , markPushed
  , prunePushed
  , takeFinishedExports
  , pushSwitch
  ) where

import           API.Crews            (Flags (..), Runs, activitiesJson, downwindRuns,
                                       memberships, runsOf, runsText)
import           API.Events           (checkRun, runDay)
import           API.Exports          (ExportRow (..))
import           API.Live             (guestName)
import           API.Push
import           API.Time             (hst, hstDay, hstIso, isoUtc)
import           API.Types            (Device (..), Notify (..), Rider (..))
import           API.Units            (Timestamp (..), later, timestamp, utcTime)
import           Control.Applicative  ((<|>))
import           Control.Monad        (foldM)
import           Data.Foldable        (for_)
import           Data.Int             (Int64)
import           Data.List            (sort)
import qualified Data.Map.Strict      as M
import           Data.Maybe           (catMaybes, fromMaybe, isJust, isNothing,
                                       mapMaybe)
import qualified Data.Aeson           as A
import           Data.Text            (Text)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE
import           Data.Time            (Day, NominalDiffTime, addUTCTime,
                                       defaultTimeLocale, localTimeToUTC,
                                       nominalDay, parseTimeM, showGregorian)
import           Data.Traversable     (for)
import           Database.SQLite3     (SQLData)
import           Live.Feed            (Eta (..), Message (..), Session (..),
                                       active, etaOf, etaOver, sameWithin)
import           Push.Conditions      (Announce (..), Picks, Rating (..), Side (..),
                                       announcements, kindKey,
                                       ratingOf)
import           Push.Notice
import           Store.Crews          (memberRows)
import           Store.Db
import           Store.Dump           (syncedBefore)
import           Store.Events         (group)
import           Store.Exports        (markNotified, unnotified)
import           Store.Live           (messageOf, sessionRow, withPoints)

-- | Store (or drop) a device's registration, apply its changes to its
-- group's asks, and answer what the group asks now. A change replaces what
-- any device in the group asked about that rider; a time asked again keeps
-- what it used today. Today-only asks from past days go.
register :: Conn -> Device -> Registration -> [Ask] -> Timestamp -> IO [Ask]
register c who reg cs now = do
  case reg of
    Unregister -> execute c "DELETE FROM push_devices WHERE device = ?" [toField who]
    Register {target = t, registered, unregistered, unregisteredHelp, runs = rs, unregisteredRuns, conditions} -> execute c
      "INSERT INTO push_devices(device, platform, app, token, started, ended, updated,\
      \ messages, help, arriving, going, unregistered_going, unregistered_started,\
      \ unregistered_ended, unregistered_messages, unregistered_help,\
      \ runs, activities, unregistered_runs, unregistered_activities, conditions_kihei, conditions_ns)\
      \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)\
      \ ON CONFLICT(device) DO UPDATE SET\
      \ platform = excluded.platform, app = excluded.app, token = excluded.token,\
      \ started = excluded.started, ended = excluded.ended, updated = excluded.updated,\
      \ messages = excluded.messages, help = excluded.help, arriving = excluded.arriving,\
      \ going = excluded.going, unregistered_going = excluded.unregistered_going,\
      \ unregistered_started = excluded.unregistered_started,\
      \ unregistered_ended = excluded.unregistered_ended,\
      \ unregistered_messages = excluded.unregistered_messages,\
      \ unregistered_help = coalesce(excluded.unregistered_help, unregistered_help),\
      \ runs = CASE WHEN ? THEN excluded.runs ELSE push_devices.runs END,\
      \ activities = CASE WHEN ? THEN excluded.activities ELSE push_devices.activities END,\
      \ unregistered_runs = CASE WHEN ? THEN excluded.unregistered_runs ELSE push_devices.unregistered_runs END,\
      \ unregistered_activities = CASE WHEN ? THEN excluded.unregistered_activities ELSE push_devices.unregistered_activities END,\
      \ conditions_kihei = CASE WHEN ? THEN excluded.conditions_kihei ELSE push_devices.conditions_kihei END,\
      \ conditions_ns = CASE WHEN ? THEN excluded.conditions_ns ELSE push_devices.conditions_ns END"
      -- in the columns' order: the registered four, help, going, then the
      -- unregistered four and their help (arriving is the 0 in the VALUES
      -- above). An older app says nothing of the unregistered help: null,
      -- which reads as help, and an update keeps what a newer one said.
      ( [ toField who, toField (platformText t.platform), toField t.app, toField t.token
        , toField (asFlag registered.fStarted), toField (asFlag registered.fEnded)
        , toField now, toField (asFlag registered.fMessages), toField (asFlag registered.fHelp)
        , toField (asFlag registered.fGoing) ]
          <> map (toField . asFlag) [ unregistered.fGoing, unregistered.fStarted
                                    , unregistered.fEnded, unregistered.fMessages ]
          <> [ toField (if unregisteredHelp then Just (asFlag unregistered.fHelp) else Nothing) ]
          -- which runs (dwp #116): a new device not saying is on the
          -- default; an update not saying keeps what it had
          <> runsFields rs <> runsFields unregisteredRuns
          -- the conditions picks (dwp #139): off for a new device not saying
          <> [toField (picked conditions Kihei), toField (picked conditions NorthShore)]
          <> map (toField . isJust) [rs, rs, unregisteredRuns, unregisteredRuns]
          <> map (toField . isJust) [conditions, conditions] )
  execute c "DELETE FROM push_asks WHERE day < ?" [toField (dayText (hstDay (utcTime now)))]
  devices <- group c who
  for_ cs (change devices)
  asksOf c devices
  where
    change devices a = do
      used <- query c
        ("SELECT minutes, fired FROM push_asks WHERE rider = ? AND day IS ? AND fired IS NOT NULL AND device IN (" <> marks devices <> ")")
        ([toField a.rider, toField day] <> map toField devices)
      execute c ("DELETE FROM push_asks WHERE rider = ? AND device IN (" <> marks devices <> ")")
        (toField a.rider : map toField devices)
      for_ a.minutes \m -> execute c
        "INSERT INTO push_asks(device, rider, minutes, day, fired) VALUES (?, ?, ?, ?, ?)"
        [toField who, toField a.rider, toField m, toField day, toField (lookup m [(col "minutes" r, col "fired" r) | r <- used] :: Maybe Text)]
      where
        day = dayText <$> a.day

-- | A side's conditions pick as push_devices keeps it: 0 off, also when unsaid.
picked :: Maybe Picks -> Side -> Int
picked ps s = maybe 0 (M.findWithDefault 0 s) ps

-- | The two columns a crew's runs are kept in, the default when unsaid.
runsFields :: Maybe Runs -> [SQLData]
runsFields rs = [toField (runsText r), toField (activitiesJson r)]
  where
    r = fromMaybe downwindRuns rs

-- | What a group asks, a rider at a time.
asksOf :: Conn -> [Device] -> IO [Ask]
asksOf c devices = do
  rows <- query c
    ("SELECT rider, minutes, day FROM push_asks WHERE device IN (" <> marks devices <> ") ORDER BY rider, day, minutes DESC")
    (map toField devices)
  pure (M.foldrWithKey (\(rider, day) ms -> (Ask {rider, minutes = ms, day = day >>= dayOf} :)) [] (M.fromListWith (flip (<>)) (map key rows)))
  where
    key r = ((col "rider" r, col "day" r), [col "minutes" r])

-- * What's due

-- | The notifications to send now, each once: runs started and ended,
-- quick messages, new destinations, riders nearly there, and plans.
-- Marks nothing.
pushDue :: Conn -> Timestamp -> IO [Notice]
pushDue c now = (<>)
  <$> (concat <$> sequence [runs c now, said c now, heading c now, nearlyThere c now, plans c now] >>= traverse (hush c))
  -- nobody's news, so nobody to hush
  <*> conditionsDue c now

-- | Mark a notice quiet when any device in its subject's group is quiet
-- (!quiet): a test rider's news then goes only where a guest's would.
hush :: Conn -> Notice -> IO Notice
hush c n = do
  devices <- group c whose
  q <- exists c ("SELECT 1 FROM devices WHERE quiet AND device IN (" <> marks devices <> ")") (map toField devices)
  pure n {quiet = q}
  where
    (_, whose) = subject n.about

-- | The conditions alerts today's rating rounds tell (dwp #139), each once:
-- the day's rounds folded from the start ("Push.Conditions"), so nothing but
-- push_sent is kept. One whose round is older than 'late' is marked, not sent.
conditionsDue :: Conn -> Timestamp -> IO [Notice]
conditionsDue c now = do
  rows <- query c "SELECT body FROM records WHERE kind = 'rating' AND received >= ?"
    [toField (later (negate (2 * nominalDay)) now)]
  let rounds = [r | Just r <- map (\x -> A.decodeStrict (TE.encodeUtf8 (col "body" x)) >>= ratingOf) rows
                  , hstDay (utcTime r.at) == today]
  catMaybes <$> for (announcements rounds) \a -> do
    let kind = "conditions:" <> kindKey a.kind <> ":" <> tshow (stampOf a.at)
    done <- exists c "SELECT 1 FROM push_sent WHERE session = ? AND kind = ?" [toField sid, toField kind]
    pure if done then Nothing else Just (Notice sid kind a.at (a.at < later (negate late) now) (Conditions a) False)
  where
    today = hstDay (utcTime now)
    sid = "conditions:" <> dayText today
    stampOf :: Timestamp -> Int
    stampOf (Timestamp t) = round t

-- | Started and ended. A rider who starts again within 'restart' of their
-- last session ending is carrying on: no second started, and the first
-- one's end waits to see. A replay is not news and is not here at all.
runs :: Conn -> Timestamp -> IO [Notice]
runs c now = do
  rows <- query c
    "SELECT s.* FROM live_sessions s WHERE s.last IS NOT NULL AND s.escort IS NULL AND s.replay_of IS NULL AND\
    \ (NOT EXISTS (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'started')\
    \  OR NOT EXISTS (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'ended'))\
    \ ORDER BY s.started" []
  concat <$> traverse (each . sessionRow) rows
  where
    each s = do
      handled <- map (col "kind") <$> query c "SELECT kind FROM push_sent WHERE session = ?" [toField s.id]
      st <- if "started" `elem` (handled :: [Text]) then pure [] else started s
      en <- if "ended" `elem` handled then pure [] else ended s
      pure (st <> en)
    started s = do
      carries <- exists c
        "SELECT 1 FROM live_sessions WHERE rider = ? AND id != ? AND replay_of IS NULL AND started < ?\
        \ AND coalesce(ended, last, started) >= ?"
        [toField s.rider, toField s.id, toField s.started, toField (later (negate restart) s.started)]
      pure [Notice s.id "started" s.started (carries || stale s.started) (Started s) False]
    ended s = case endOf s of
      Just end | now >= later restart end -> do
        carried <- exists c
          "SELECT 1 FROM live_sessions WHERE rider = ? AND id != ? AND replay_of IS NULL AND started > ? AND started <= ?"
          [toField s.rider, toField s.id, toField s.started, toField (later restart end)]
        let skip = carried || stale end
        about <- if skip then pure (Ended s s.started) else Ended <$> withPoints c s <*> chainStart c s
        pure [Notice s.id "ended" end skip about False]
      -- still going, or waiting to see whether it carries on
      _ -> pure []
    -- the app ended it, or it went quiet
    endOf s = s.ended <|> (s.last >>= \l -> if l < later (negate active) now then Just l else Nothing)
    stale t = t < later (negate late) now

-- | When the run a session carries on began: back through the rider's
-- sessions that each started within 'restart' of the last one ending.
chainStart :: Conn -> Session -> IO Timestamp
chainStart c s = go [s.id] s.started
  where
    go seen start = queryOne c
      ( "SELECT id, started FROM live_sessions WHERE rider = ? AND replay_of IS NULL AND id NOT IN (" <> marks seen
          <> ") AND started < ? AND coalesce(ended, last, started) >= ? ORDER BY started DESC LIMIT 1" )
      ([toField s.rider] <> map toField seen <> [toField start, toField (later (negate restart) start)])
      >>= \case
        Nothing -> pure start
        Just r -> go (col "id" r : seen) (col "started" r)

-- | Each quick message once; replays send none. Guards against a device
-- that floods (2026-12-25: one test sent Need help 30 times in a second,
-- and each alerted everyone):
--
-- * A message that says what the rider's message before it said (in any
--   of their runs: Need help after Need help, "I'm OK" after "I'm OK") is
--   the same message: never sent again. After a different message, it's
--   news again.
-- * A rider's messages reach anyone at most 'saidCap' times in
--   'saidWindow'; the rest are skipped. A call for help has its own, higher
--   cap ('helpCap'), so a rider's chatter never holds one back.
said :: Conn -> Timestamp -> IO [Notice]
said c now = do
  rows <- query c
    "SELECT * FROM live_messages m WHERE NOT EXISTS (SELECT 1 FROM push_sent p\
    \ WHERE p.session = m.session AND p.kind = 'message:' || m.id) ORDER BY received, t, id" []
  reverse . snd <$> foldM each (M.empty, []) rows
  where
    -- passed: what this pass already lets through, per rider (messages, calls for help)
    each (passed, out) r = sessionById c (col "session" r) >>= \case
      Nothing -> pure (passed, out)
      Just s -> do
        after <- exists c
          "SELECT 1 FROM (SELECT urgent FROM live_messages WHERE session = ? AND (t < ? OR (t = ? AND id != ?))\
          \ ORDER BY t DESC LIMIT 1) WHERE urgent"
          [toField s.id, toField m.t, toField m.t, toField m.id]
        again <- saidAgain c s m
        recent <- recentSaid c s.rider (later (negate saidWindow) now)
        let ok = allowed s m again (plus recent (M.findWithDefault (0, 0) s.rider passed))
        s' <- if ok && m.urgent then withPoints c s else pure s
        pure
          ( if ok then M.insertWith plus s.rider (1, fromEnum m.urgent) passed else passed
          , Notice s.id ("message:" <> m.id) m.received (not ok) (Said s' m after) False : out )
      where
        m = messageOf r
    allowed :: Session -> Message -> Bool -> (Int, Int) -> Bool
    allowed s m again (plain, calls)
      | isJust s.replay || m.received < later (negate late) now || again = False
      | m.urgent = calls < helpCap
      | otherwise = plain < saidCap
    plus :: (Int, Int) -> (Int, Int) -> (Int, Int)
    plus (a, b) (x, y) = (a + x, b + y)

-- | A rider's quick messages reach anyone at most this many times (calls
-- for help: 'helpCap') in this long.
saidWindow :: NominalDiffTime
saidWindow = 10 * 60

saidCap, helpCap :: Int
saidCap = 6
helpCap = 3

-- | Whether a message says what the rider's message before it said, in
-- any of their sessions: the same message again ('sameWithin'). Ties in
-- time go by id.
saidAgain :: Conn -> Session -> Message -> IO Bool
saidAgain c s m = exists c
  "SELECT 1 FROM (SELECT ms.text, ms.urgent FROM live_messages ms JOIN live_sessions ss ON ss.id = ms.session\
  \ WHERE ss.rider = ? AND ss.replay_of IS NULL AND (ms.t < ? OR (ms.t = ? AND ms.id < ?)) AND ms.t >= ?\
  \ ORDER BY ms.t DESC, ms.id DESC LIMIT 1) WHERE text = ? AND urgent = ?"
  [toField s.rider, toField m.t, toField m.t, toField m.id, toField (later (negate (sameWithin m)) m.t), toField m.text, toField m.urgent]

-- | How many of a rider's messages, and of those calls for help, reached
-- anyone since a time.
recentSaid :: Conn -> Rider -> Timestamp -> IO (Int, Int)
recentSaid c rider since = do
  r <- queryOne c
    "SELECT count(*) AS n, coalesce(sum(m.urgent), 0) AS h FROM push_sent p\
    \ JOIN live_messages m ON p.session = m.session AND p.kind = 'message:' || m.id\
    \ JOIN live_sessions s ON s.id = p.session WHERE s.rider = ? AND p.sent > 0 AND p.at >= ?"
    [toField rider, toField since]
  pure (maybe (0, 0) (\x -> (col "n" x, col "h" x)) r)

-- | A destination set or changed during a run: the latest change only,
-- none once the run has ended.
heading :: Conn -> Timestamp -> IO [Notice]
heading c now = do
  rows <- query c
    "SELECT * FROM live_sessions s WHERE s.replay_of IS NULL AND dest_seq IS NOT NULL AND dest IS NOT NULL AND NOT EXISTS\
    \ (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'destination:' || s.dest_seq)" []
  traverse (each . sessionRow) rows
  where
    each s = do
      s' <- if skip then pure s else withPoints c s
      pure (Notice s.id ("destination:" <> maybe "" tshow s.destSeq) at skip (Heading s') False)
      where
        at = fromMaybe s.started s.destAt
        skip = isJust s.ended || at < later (negate late) now

-- | Live riders within the minutes someone asked for of their destination,
-- by the ETA over both the usual window and 'arriveSteady' (so a burst of
-- speed isn't enough): once per session, destination and minutes.
nearlyThere :: Conn -> Timestamp -> IO [Notice]
nearlyThere c now = do
  rows <- query c "SELECT * FROM live_sessions WHERE replay_of IS NULL AND ended IS NULL AND dest IS NOT NULL AND last >= ?"
    [toField (later (negate active) now)]
  concat <$> traverse (each . sessionRow) rows
  where
    today = hstDay (utcTime now)
    each s = do
      asked <- map (col "minutes") <$> query c
        "SELECT DISTINCT minutes FROM push_asks WHERE rider = ? AND (day IS NULL OR\
        \ (day = ? AND fired IS NULL)) ORDER BY 1"
        [toField s.rider, toField (T.pack (showGregorian today))]
      if null asked then pure [] else do
        s' <- withPoints c s
        case s'.destination of
          Nothing -> pure []
          Just d -> case (etaOf s' d, etaOver arriveSteady s' d) of
            (Just quick, Just steady)
              | Just q <- quick.minutes, Just st <- steady.minutes ->
                  concat <$> traverse (notice s' quick (max q st)) asked
            _ -> pure []
    notice s quick mins n = do
      done <- exists c "SELECT 1 FROM push_sent WHERE session = ? AND kind = ?" [toField s.id, toField kind]
      pure [Notice s.id kind now False (Arriving s n (Eta quick.km quick.kmh (Just mins)) today) False | mins <= n, not done]
      where
        kind = "arriving:" <> tshow (fromMaybe 0 s.destSeq) <> ":" <> tshow n

-- | Going and not going: each rider's (or unlinked device's) latest plan
-- per run, once it has stood for 'settle'. A quick undo, or a few taps on
-- the time, sends one or none; nothing once its start has passed.
plans :: Conn -> Timestamp -> IO [Notice]
plans c now = do
  rows <- query c
    "SELECT e.*, p.rider, p.vouched_by FROM events e LEFT JOIN devices p USING (device)\
    \ WHERE e.cmd IN ('going', 'not-going') AND e.received >= ? AND NOT coalesce(p.hidden, 0)\
    \ ORDER BY e.device, e.seq"
    [toField (hstIso (addUTCTime (negate (fromInteger planDays * nominalDay)) (utcTime now)))]
  concat <$> traverse each (M.toList (foldl' keep M.empty rows))
  where
    who r = fromMaybe (col "device" r) (col "rider" r <|> col "vouched_by" r) :: Text
    -- within a device the highest seq, between devices the latest ts
    keep m r = M.alter (Just . maybe r (\old -> if col "device" old == (col "device" r :: Text) || ts r >= ts old then r else old)) (who r, col "run" r :: Text) m
    ts r = isoUtc (col "ts" r)
    each ((whom, run), e) = case isoUtc (col "received" e) of
      Just recv | checkRun run, timestamp recv <= later (negate settle) now -> do
        done <- exists c "SELECT 1 FROM push_sent WHERE session = ? AND kind = ?" [toField sid, toField kind]
        if done then pure [] else do
          prev <- queryOne c
            "SELECT e.cmd, e.at FROM push_sent s JOIN events e ON s.kind = 'plan:' || e.id\
            \ WHERE s.session = ? ORDER BY s.at DESC, e.id DESC LIMIT 1" [toField sid]
          noticeFor (timestamp recv) (prev >>= \p -> if col "cmd" p == ("going" :: Text) then col "at" p else Nothing)
      _ -> pure []
      where
        sid = "plan:" <> run <> ":" <> whom
        kind = "plan:" <> tshow (col "id" e :: Int64)
        device = col "device" e :: Device
        rider = fromMaybe (guestName device) (col "rider" e)
        going = col "cmd" e == ("going" :: Text)
        -- what it was before (a going's time), and what it is now
        noticeFor received was = do
          also <- if going && not skip then alsoGoing c run rider device else pure Nothing
          pure [ Notice sid kind received skip
                   (Plan PlanNote {rider, device, run, going, clock = fromMaybe "" at, moved = going && isJust was, also}) False ]
          where
            at = if going then col "at" e else was
            -- the same plan again from another device, or nothing to take back
            quiet = if going then at == was else isNothing was
            skip = quiet || received < later (negate late) now || maybe True (< now) (at >>= startOf run)

-- | When a run's plan starts: its HST day at HH:MM.
startOf :: Text -> Text -> Maybe Timestamp
startOf run clock =
  timestamp . localTimeToUTC hst <$> parseTimeM False defaultTimeLocale "%Y-%m-%dT%H:%M" (T.unpack (runDay run <> "T" <> clock))

-- | Who else is going to a run, for the body: "dustin, walter and 2 more".
-- Hidden devices never; a group's devices count once.
alsoGoing :: Conn -> Text -> Rider -> Device -> IO (Maybe Text)
alsoGoing c run rider device = do
  rows <- query c
    "SELECT coalesce(p.rider, p.vouched_by, e.device) AS who, p.rider IS NOT NULL AS known,\
    \ e.device AS device, e.seq, e.ts, e.cmd FROM events e LEFT JOIN devices p USING (device)\
    \ WHERE e.run = ? AND e.cmd IN ('going', 'not-going') AND NOT coalesce(p.hidden, 0) ORDER BY e.device, e.seq"
    [toField run]
  pure (names [r | r <- M.elems (foldl' keep M.empty rows), col "cmd" r == ("going" :: Text), col "who" r `notElem` mine])
  where
    mine = [riderText rider, deviceText device]
    keep m r = M.alter (Just . maybe r (\old -> if replaces old r then r else old)) (col "who" r :: Text) m
    replaces old r
      | col "device" old == (col "device" r :: Text) && col "seq" old > (0 :: Int) && col "seq" r > (0 :: Int) = True
      | otherwise = isoUtc (col "ts" r) >= isoUtc (col "ts" old)
    names rs = case sort [col "who" r | r <- rs, col "known" r] <> [tshow others <> " more" | others > 0] of
      []    -> Nothing
      [one] -> Just one
      ns    -> Just (T.intercalate ", " (init ns) <> " and " <> last ns)
      where
        others = length [() | r <- rs, not (col "known" r)]

-- | When something already in the log comes due by the clock alone: a
-- run's end once 'restart' has passed, a plan once it has stood for
-- 'settle'. Arrivals come with the batches that move riders closer.
nextPushDue :: Conn -> Timestamp -> IO (Maybe Timestamp)
nextPushDue c now = do
  ends <- query c
    "SELECT s.ended, s.last FROM live_sessions s WHERE s.last IS NOT NULL AND s.escort IS NULL AND s.replay_of IS NULL\
    \ AND NOT EXISTS (SELECT 1 FROM push_sent p WHERE p.session = s.id AND p.kind = 'ended')" []
  planned <- query c "SELECT received FROM events WHERE cmd IN ('going', 'not-going') AND received >= ?"
    [toField (hstIso (utcTime (later (negate (settle + 60)) now)))]
  pure case filter (> now) (mapMaybe endAt ends <> mapMaybe planAt planned) of
    [] -> Nothing
    -- a tick just ran: what was due then is handled
    ts -> Just (later 1 (minimum ts))
  where
    endAt r = case (col "ended" r, col "last" r) of
      (Just e, _) -> fresh (later restart e)
      (Nothing, Just l) -> fresh (later active l)
      _ -> Nothing
    fresh t = if t >= later (negate late) now then Just t else Nothing
    planAt r = later settle . timestamp <$> isoUtc (col "received" r)

-- * Who hears it

-- | Every registered device, with its rider, its group's arriving asks, what
-- its rider says in the crews it is in, and whether that rider is out sharing
-- a run live now (dwp #249).
pushDevices :: Conn -> Timestamp -> IO [PushDevice]
pushDevices c now = do
  asks <- M.fromListWith (flip (<>)) . map (\r -> (col "device" r :: Device, [askOf r])) <$> query c "SELECT * FROM push_asks" []
  members <- memberRows c
  live <- liveRunners c now
  rows <- query c "SELECT d.*, p.rider AS own FROM push_devices d LEFT JOIN devices p USING (device)" []
  catMaybes <$> for rows \r -> do
    devices <- group c (col "device" r)
    pure (deviceOf live (concatMap (\d -> M.findWithDefault [] d asks) devices) members r)
  where
    askOf r = AskRow {rider = col "rider" r, minutes = col "minutes" r, day = col "day" r >>= dayOf, fired = col "fired" r >>= dayOf}
    -- one crew's four, by the columns they're kept in
    flagsOf go st en me he r =
      Flags (asNotify (col go r)) (asNotify (col st r)) (asNotify (col en r)) (asNotify (col me r)) (asNotify he)
    deviceOf live asks cs r = do
      platform <- parsePlatform (col "platform" r)
      let own = col "own" r :: Maybe Rider
      pure PushDevice
        { device = col "device" r
        , target = Target {platform, app = col "app" r, token = col "token" r}
        , registered = flagsOf "going" "started" "ended" "messages" (col "help" r) r
        , registeredRuns = runsOf (col "runs" r) (col "activities" r)
        , unregisteredRuns = runsOf (col "unregistered_runs" r) (col "unregistered_activities" r)
        , conditions = M.fromList [(s, n) | (s, n) <- [(Kihei, col "conditions_kihei" r), (NorthShore, col "conditions_ns" r)], n > 0]
          -- null: an older app said only help, which speaks for both
        , unregistered = flagsOf "unregistered_going" "unregistered_started" "unregistered_ended" "unregistered_messages"
                                 (fromMaybe (col "help" r) (col "unregistered_help" r)) r
        , own
        , asks
        , crews = memberships own cs
          -- a device with no rider of its own is out on no run of its own
        , liveRun = maybe False (`elem` live) own }

-- | The riders sharing a run live right now: a session that hasn't ended and
-- has been heard from within 'active'. A replay is not a run anyone is out on.
liveRunners :: Conn -> Timestamp -> IO [Rider]
liveRunners c now =
  map (col "rider") <$> query c
    "SELECT DISTINCT rider FROM live_sessions WHERE replay_of IS NULL AND ended IS NULL AND last >= ?"
    [toField (later (negate active) now)]

-- | A token the push service says is gone.
dropDevice :: Conn -> Device -> Text -> IO ()
dropDevice c who token = execute c "DELETE FROM push_devices WHERE device = ? AND token = ?" [toField who, toField token]

-- | A today-only arriving ask is used, whatever the send did: that rider
-- and time, for the device's whole group.
fireArrival :: Conn -> Device -> Rider -> Int -> Day -> IO ()
fireArrival c who rider minutes day = do
  devices <- group c who
  execute c
    ("UPDATE push_asks SET fired = ? WHERE rider = ? AND minutes = ? AND day = ? AND device IN (" <> marks devices <> ")")
    ([toField d, toField rider, toField minutes, toField d] <> map toField devices)
  where
    d = dayText day

-- | Handled: sent to this many devices (0: skipped).
markPushed :: Conn -> Notice -> Int -> Timestamp -> IO ()
markPushed c n sent now =
  execute c "INSERT OR IGNORE INTO push_sent(session, kind, at, sent) VALUES (?, ?, ?, ?)"
    [toField n.session, toField n.kind, toField now, toField sent]

-- | Forget what was handled a week ago, once the dwp database has it
-- (dwp #185). Never while its session is still in the live log, which now
-- waits for the sync too: without the row, the run would be news again.
prunePushed :: Conn -> Timestamp -> IO ()
prunePushed c now = execute c
  ("DELETE FROM push_sent WHERE at < ? AND at < " <> syncedBefore ["push_sent"]
     <> " AND session NOT IN (SELECT id FROM live_sessions)")
  [toField (later (negate (7 * nominalDay)) now)]

-- | The bot's !push: off (True) or on (False), or just ask (Nothing).
-- Whether notifications are off, and since when.
pushSwitch :: Conn -> Maybe Bool -> Timestamp -> IO (Bool, Maybe Timestamp)
pushSwitch c turn now = do
  case turn of
    Just True -> execute c "INSERT OR IGNORE INTO push_switch(id, since) VALUES (1, ?)" [toField now]
    Just False -> execute c "DELETE FROM push_switch" []
    Nothing -> pure ()
  r <- queryOne c "SELECT since FROM push_switch" []
  pure (maybe (False, Nothing) (\x -> (True, Just (col "since" x))) r)

-- | Finished exports nobody has told yet, marked told.
takeFinishedExports :: Conn -> IO [ExportRow]
takeFinishedExports c = do
  rows <- unnotified c
  rows <$ for_ rows (\e -> markNotified c e.id)

sessionById :: Conn -> Text -> IO (Maybe Session)
sessionById c sid = fmap sessionRow <$> queryOne c "SELECT * FROM live_sessions WHERE id = ?" [toField sid]

exists :: Conn -> Text -> [SQLData] -> IO Bool
exists c sql params = isJust <$> queryOne c sql params

marks :: [a] -> Text
marks xs = T.intercalate ", " ("?" <$ xs)

-- | A switch push_devices keeps as an INTEGER, as a 'Notify'.
asNotify :: Bool -> Notify
asNotify = \case
  True -> Notify
  False -> Ignore

-- | The other way, for storing one back.
asFlag :: Notify -> Bool
asFlag = (== Notify)

tshow :: Show a => a -> Text
tshow = T.pack . show

riderText :: Rider -> Text
riderText (Rider r) = r

deviceText :: Device -> Text
deviceText (Device d) = d

dayText :: Day -> Text
dayText = T.pack . showGregorian

dayOf :: Text -> Maybe Day
dayOf = parseTimeM False defaultTimeLocale "%Y-%m-%d" . T.unpack
