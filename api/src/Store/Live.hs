-- | The live log (live_sessions, live_points, live_messages, live_hints,
-- live_hint_receipts): written
-- behind the feed, read only at startup to rebuild it, and kept for 'liveKeep'.
module Store.Live
  ( loadFeed
  , writeSession
  , pruneLog
  , addWent
  , setBan
  , sessionRow
  , withPoints
  , messageOf
  ) where

import           API.Live              (Destination (..), Escort (..),
                                        Hint (..), LivePoint (..), Replay (..),
                                        Sharer, escortIcon, hintShown,
                                        liveKeep, sharerFrom, sharerKey)
import           API.Units             (Latitude (..), Longitude (..),
                                        Speed (..), Timestamp (..), elapsed,
                                        later)
import           Control.Monad         ((<=<))
import qualified Data.Aeson            as A
import qualified Data.ByteString.Lazy  as LBS
import           Data.Foldable         (for_)
import           Data.Int              (Int64)
import qualified Data.Map.Strict       as M
import           Data.Maybe            (fromMaybe, isJust)
import qualified Data.Set              as S
import           Data.Text             (Text)
import qualified Data.Text.Encoding    as TE
import           Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import           Live.Feed             (Arrived (..), Feed (..), Message (..),
                                        Pending (..), Session (..), active,
                                        emptyFeed)
import           Store.Db
import           Store.Dump            (serverNow, syncedBefore)
import           Store.Events          (went)

-- | The feed as the log has it: every session heard from within
-- 'liveKeep' (or with an urgent message that recent), with its points and
-- messages. A run already quiet (silent for 'active', when the feed
-- tells it) counts as told, so a restart doesn't post about it again. The
-- riders come separately.
loadFeed :: Conn -> Timestamp -> IO Feed
loadFeed c now = do
  rows <- query c
    "SELECT * FROM live_sessions WHERE coalesce(last, started) >= ?\
    \ OR EXISTS (SELECT 1 FROM live_messages m WHERE m.session = live_sessions.id AND m.urgent = 1 AND m.received >= ?)"
    [toField edge, toField edge]
  sessions <- traverse (withMessages <=< withPoints c . sessionRow) rows
  bans <- query c "SELECT who, ends FROM live_bans WHERE ends > ?" [toField now]
  pure emptyFeed
    { sessions = M.fromList [(s.id, s) | s <- sessions]
    , quiet = S.fromList [s.id | s <- sessions, Nothing <- [s.ended], Just l <- [s.last], elapsed l now >= active]
      -- ended by an admin: still refused after a restart (dwp #199)
    , stopped = S.fromList [col "id" r | r <- rows, isJust (col "stopped" r :: Maybe Timestamp)]
    , bans = M.fromList [(sharerFrom (col "who" r), col "ends" r) | r <- bans]
    }
  where
    edge = later (negate liveKeep) now
    withMessages s = do
      messages <- map messageOf <$> query c "SELECT * FROM live_messages WHERE session = ? AND received >= ?" [toField s.id, toField edge]
      -- the hints still showing, and what this rider's device said of them (dwp #209)
      hints <- map hintOf <$> query c "SELECT * FROM live_hints WHERE session = ? AND t >= ?" [toField s.id, toField shownEdge]
      receipts <- query c "SELECT hint, state, said_at FROM live_hint_receipts WHERE session = ? AND said_at >= ?" [toField s.id, toField shownEdge]
      pure s
        { messages = M.fromList [(m.id, m) | m <- messages]
        , hints = M.fromList [(h.id, h) | h <- hints]
        , acked = receiptsIn "acked" receipts
        , taken = receiptsIn "got" receipts
        }
    shownEdge = later (negate hintShown) now
    receiptsIn st rs = M.fromList [(col "hint" r, col "said_at" r) | r <- rs, col "state" r == (st :: Text)]

-- | A live_sessions row, without its points or messages.
sessionRow :: Row -> Session
sessionRow r =
  Session
    { id = col "id" r, device = col "device" r, rider = col "rider" r, spot = col "spot" r, started = col "started" r
    , last = col "last" r, ended = col "ended" r, went = col "went" r
    , replay = Replay <$> col "replay_of" r <*> col "replay_started" r
    , foil = col "foil" r, board = col "board" r, emoji = col "emoji" r
    , destination = case (col "dest" r, col "dest_lat" r, col "dest_lon" r) of
        (name, Just lat, Just lon) -> Just (Destination name (Latitude lat) (Longitude lon))
        _ -> Nothing
    , destSeq = col "dest_seq" r, destAt = col "dest_at" r
    , escort = escortOf <$> col "escort" r <*> pure (col "escort_label" r) <*> pure (col "escort_for" r)
    , points = M.empty
    , messages = M.empty
    , hints = M.empty -- with the messages
    , acked = M.empty
    , taken = M.empty
    , alive = Nothing -- not logged: only the latest matters, and only for a while
    , downwind = col "downwind" r
    , activity = col "activity" r
    , fills = S.empty -- not logged: after a restart a filler's points count as the run's own
    , route = Nothing -- not logged: the app says it again with its next batch
    , strayed = False
    , pins = M.empty -- not logged: the app sends them all with each batch
    , test = fromMaybe False (col "test" r)
    }
  where
    -- an old row's icon column says "escort"
    escortOf icon label for =
      Escort (if icon == "escort" then escortIcon else icon) label (fromMaybe [] (for >>= A.decodeStrict . TE.encodeUtf8))

-- | A session with its track from the log.
withPoints :: Conn -> Session -> IO Session
withPoints c s = do
  points <- map pointOf <$> query c "SELECT t, lat, lon, spd, hr FROM live_points WHERE session = ? ORDER BY t" [toField s.id]
  pure s {points = M.fromList [(p.t, Arrived p 0) | p <- points]}
  where
    pointOf r = LivePoint (col "t" r) (Latitude (col "lat" r)) (Longitude (col "lon" r)) (Speed <$> col "spd" r) (col "hr" r)

messageOf :: Row -> Message
messageOf r = Message (col "id" r) (col "t" r) (col "text" r) (col "urgent" r) (col "received" r)
  (fromMaybe mempty (A.decodeStrict . TE.encodeUtf8 =<< col "extra" r))

-- | A live_hints row (dwp #209). Who has seen it comes from the riders'
-- sessions, so it starts empty here.
hintOf :: Row -> Hint
hintOf r =
  Hint
    { id = col "id" r, t = col "t" r, kind = col "kind" r, text = col "text" r
    , to = fromMaybe [] (A.decodeStrict . TE.encodeUtf8 =<< col "to_riders" r)
    , lat = Latitude <$> col "lat" r, lon = Longitude <$> col "lon" r
    , extra = fromMaybe mempty (A.decodeStrict . TE.encodeUtf8 =<< col "extra" r)
    , seen = M.empty, got = M.empty
    }

-- | Write what a session has taken: its row as it stands, and the points
-- and messages new since the last write. Repeatable: the keys are the
-- ones the feed deduped on.
writeSession :: Conn -> Session -> Pending -> IO ()
writeSession c s p = do
  execute c
    ("INSERT OR REPLACE INTO live_sessions(id, device, rider, spot, started, last, ended, went, replay_of, replay_started,\
    \ foil, board, dest, dest_lat, dest_lon, dest_seq, dest_at, escort, escort_label, escort_for, downwind, emoji, test, activity, changed, stopped)\
    \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, " <> serverNow <> ",\
    \ coalesce((SELECT stopped FROM live_sessions WHERE id = ?), " <> stopAt <> "))")
    [ toField s.id, toField s.device, toField s.rider, toField s.spot, toField s.started, toField s.last, toField s.ended
    , toField s.went, toField ((.of_) <$> s.replay), toField ((.started) <$> s.replay), toField s.foil, toField s.board
    , toField (s.destination >>= (.name)), toField (latOf <$> s.destination), toField (lonOf <$> s.destination)
    , toField s.destSeq, toField s.destAt, toField ((.icon) <$> s.escort), toField (s.escort >>= (.label))
    , toField (TE.decodeUtf8 . LBS.toStrict . A.encode . (.for) <$> s.escort), toField s.downwind, toField s.emoji
    , toField (if s.test then Just True else Nothing), toField s.activity, toField s.id ]
  for_ (M.elems p.newPoints) \pt -> execute c
    ("INSERT OR IGNORE INTO live_points(session, t, lat, lon, spd, hr, got) VALUES (?, ?, ?, ?, ?, ?, " <> serverNow <> ")")
    [toField s.id, toField pt.t, toField (unLat pt.lat), toField (unLon pt.lon), toField (unSpeed <$> pt.spd), toField pt.hr]
  for_ (M.elems p.newMessages) \m -> execute c
    -- stored: when it's written, which is what the sync pages by. received
    -- is when the batch came, and the log is written behind, a session at
    -- a time: paging by it could step past a message not yet written.
    -- extra: its look (emoji, color, ack); none for an older app's, which
    -- the apps show in the neutral look
    ("INSERT OR IGNORE INTO live_messages(session, id, t, text, urgent, received, extra, stored) VALUES (?, ?, ?, ?, ?, ?, ?, " <> serverNow <> ")")
    [ toField s.id, toField m.id, toField m.t, toField m.text, toField m.urgent, toField m.received
    , toField (if null m.extra then Nothing else Just (encoded m.extra)) ]
  -- an escort's hints and what riders' devices said of them (dwp #209)
  for_ (M.elems p.newHints) \(h, came) -> execute c
    ("INSERT OR IGNORE INTO live_hints(session, id, t, kind, text, to_riders, lat, lon, extra, received, stored)\
     \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, " <> serverNow <> ")")
    [ toField s.id, toField h.id, toField h.t, toField h.kind, toField h.text, toField (encoded h.to)
    , toField (unLat <$> h.lat), toField (unLon <$> h.lon), toField (encoded h.extra), toField came ]
  for_ (M.toList p.newReceipts) \((hint, st), at) -> execute c
    ("INSERT OR IGNORE INTO live_hint_receipts(session, hint, state, said_at, stored) VALUES (?, ?, ?, ?, " <> serverNow <> ")")
    [toField s.id, toField hint, toField st, toField at]
  where
    -- the row is replaced whole, so a stop logged before stays (dwp #199)
    stopAt = if p.stopping then serverNow else "NULL"
    encoded :: A.ToJSON a => a -> Text
    encoded = TE.decodeUtf8 . LBS.toStrict . A.encode
    latOf d = unLat d.lat
    lonOf d = unLon d.lon
    unLat (Latitude x) = x
    unLon (Longitude x) = x
    unSpeed (Speed x) = x

-- | Forget sessions nobody has heard from for 'liveKeep', once the dwp
-- database has all of each (dwp #181): until the sync has read past a
-- session's last write, it stays.
pruneLog :: Conn -> Timestamp -> IO ()
pruneLog c now = do
  gone <- map (col "id") <$> query c
    ("SELECT id FROM live_sessions WHERE coalesce(last, started) < ?\
     \ AND (replay_of IS NOT NULL OR coalesce(changed, last, started) < "
       <> syncedBefore ["live_sessions", "live_points", "live_messages", "live_hints", "live_hint_receipts"] <> ")")
    [toField (later (negate liveKeep) now)]
  for_ (gone :: [Text]) \sid -> do
    execute c "DELETE FROM live_points WHERE session = ?" [toField sid]
    execute c "DELETE FROM live_messages WHERE session = ?" [toField sid]
    execute c "DELETE FROM live_hints WHERE session = ?" [toField sid]
    execute c "DELETE FROM live_hint_receipts WHERE session = ?" [toField sid]
    execute c "DELETE FROM live_sessions WHERE id = ?" [toField sid]

-- | A rider's (or guest device's) live sharing off until a time (the bot's
-- !ban), or back on. Bans past their time go too.
setBan :: Conn -> Sharer -> Maybe Timestamp -> IO ()
setBan c who till = do
  execute c ("DELETE FROM live_bans WHERE who = ? OR ends < " <> serverNow) [toField (sharerKey who)]
  for_ till \t -> execute c ("INSERT INTO live_bans(who, ends, at) VALUES (?, ?, " <> serverNow <> ")") [toField (sharerKey who), toField t]

-- | The went a recorded run adds to the run events: its id, or 0 when the
-- rider's group already went to that run.
addWent :: Conn -> Session -> IO Int64
addWent c s = do
  ev <- went c s.device (fromMaybe "" s.spot) s.started (posixSecondsToUTCTime (realToFrac (stamp s.started)))
  execute c "UPDATE live_sessions SET went = ? WHERE id = ?" [toField (fromMaybe 0 ev), toField s.id]
  pure (fromMaybe 0 ev)
  where
    stamp (Timestamp x) = x
