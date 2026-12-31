-- | The live feed in memory, as pure functions on 'Feed':
-- a batch is applied here and answered from here, so a request never waits
-- on the disk, and the follow page's reads never touch it. What changed
-- comes back as 'Edge's, for the observers ("Live.Effects") to act on off
-- the request path: the bot's posts, the went a recorded run adds, and the
-- log written behind.
module Live.Feed
  ( -- * The state
    Feed (..)
  , emptyFeed
  , Session (..)
  , Arrived (..)
  , Message (..)
  , Pending (..)
  , riderFor
    -- * Changes
  , Edge (..)
  , EdgeKind (..)
  , apply
  , endRider
  , ban
  , unban
  , pausedFor
  , due
  , markWent
  , prune
  , take_
  , untake
    -- * Reads
  , After (..)
  , Snapshot (..)
  , RiderRow (..)
  , RunPin (..)
  , EscortRow (..)
  , Eta (..)
  , snapshot
  , near
  , CrewSender (..)
  , crewFor
  , sentFrom
  , crewmatesOf
  , riderIcon
  , LiveFacts (..)
  , facts
  , etaOf
  , etaOver
  , heard
  , trackKm
  , pointNear
    -- * Times
  , active
  , finishShown
  , helpShown
  , messageShown
  , sameWithin
  , wentAfter
  , nearMeters
  , trail
  ) where

import           API.Check                 (Check, refuse)
import           API.Live
import           API.Types                 (Device, Rider (..))
import           API.Units                 (Latitude (..), Longitude (..),
                                            Timestamp (..), elapsed, later)
import           Control.Applicative       ((<|>))
import           Control.Monad             (mfilter)
import           Data.Aeson                (Object, ToJSON (..), Value (..), object, (.=))
import qualified Data.Aeson.KeyMap         as KM
import           Data.Aeson.Types          (Pair)
import           Data.Containers.ListUtils (nubOrd, nubOrdOn)
import           Data.Int                  (Int64)
import           Data.List                 (sortOn)
import           Data.Map.Strict           (Map)
import qualified Data.Map.Strict           as M
import           Data.Maybe                (fromMaybe, isJust, isNothing,
                                            listToMaybe, mapMaybe, maybeToList)
import           Data.Ord                  (Down (..))
import           Data.Set                  (Set)
import qualified Data.Set                  as S
import           Data.Text                 (Text)
import qualified Data.Text                 as T
import           Data.Time                 (NominalDiffTime)

-- * Times

-- | No point for this long: not live any more.
active :: NominalDiffTime
active = 15 * 60

-- | An ended or quiet run stays on the page this long.
finishShown :: NominalDiffTime
finishShown = 60 * 60

-- | A rider whose latest message is urgent stays listed this long.
helpShown :: NominalDiffTime
helpShown = 12 * 3600

-- | A plain quick message shows this long; an urgent one stays.
messageShown :: NominalDiffTime
messageShown = 15 * 60

-- | A message saying what the one before it said, this soon after it, is
-- the same message again (not news): a call for help while it still
-- stands, anything else while it still shows.
sameWithin :: Message -> NominalDiffTime
sameWithin m = if m.urgent then helpShown else messageShown

-- | A recorded run at a spot this long counts as went.
wentAfter :: NominalDiffTime
wentAfter = 10 * 60

-- | Seconds of track the ETA's closing speed comes from.
etaWindow :: NominalDiffTime
etaWindow = 30

-- | Seconds of an escort's track in a first load.
escortTail :: NominalDiffTime
escortTail = 10 * 60

-- | Riders this close come back with a batch that asks for @near@.
nearMeters :: Double
nearMeters = 10_000

-- | Points in a first load.
trail :: Int
trail = 1500

-- | A filler's point goes in only where the session's own device has none
-- this close (dwp #149).
fillGap :: NominalDiffTime
fillGap = 30

-- * The state

-- | A rider's message as the feed keeps it: what the batch said ('QuickMessage',
-- its look in @extra@), and when it came.
data Message = Message {id :: Text, t :: Timestamp, text :: Text, urgent :: Bool, received :: Timestamp, extra :: Object}
  deriving stock (Eq, Show)

-- | A point, and the feed seq of the batch that brought it (0 for one
-- loaded from the log): what a stream has seen.
data Arrived = Arrived {point :: LivePoint, batch :: Int}
  deriving stock (Eq, Show)

-- | One live_sessions row, with its points (each with the feed seq of the
-- batch that brought it; 0 for one loaded from the log) and messages.
data Session = Session
  { id          :: Text
  , device      :: Device
  , rider       :: Rider
  , spot        :: Maybe Text
  , started     :: Timestamp
  , last        :: Maybe Timestamp
  , ended       :: Maybe Timestamp
  , went        :: Maybe Int64 -- ^ the went event it added, 0 when there was one
  , replay      :: Maybe Replay
  , foil        :: Maybe Text
  , board       :: Maybe Text
  , emoji       :: Maybe Text -- ^ the rider's map emoji
  , destination :: Maybe Destination
  , destSeq     :: Maybe Int -- ^ counts changes of destination during the run
  , destAt      :: Maybe Timestamp
  , escort      :: Maybe Escort
  , points      :: Map Timestamp Arrived
  , messages    :: Map Text Message
  , hints       :: Map Text Hint -- ^ an escort's, those within 'hintShown' (logged, dwp #209)
  , acked       :: Map Text Timestamp -- ^ hints this rider acknowledged, and when, within 'hintShown' (dwp #171; logged)
  , taken       :: Map Text Timestamp -- ^ hints this rider's device took to show, and when, within 'hintShown' (logged)
  , alive       :: Maybe Alive -- ^ the latest word from the app with no new fix
  , downwind    :: Maybe Bool -- ^ what the app said the run is; Nothing: a downwind, as before
  , activity    :: Maybe Text -- ^ the activity the app said the run is (sup_foil, wing, …; dwp #116); Nothing: it didn't say
  , fills       :: Set Timestamp -- ^ the times of points a filler brought (dwp #149)
  , route       :: Maybe RouteNow -- ^ the latest guidance on the picked route (dwp #170; not logged)
  , strayed     :: Bool -- ^ gone off the route, and not back on it since (not logged)
  , pins        :: Map Timestamp (Maybe Text) -- ^ the run's pins and their names (dwp #194; not logged: the app sends them all with each batch)
  , test        :: Bool -- ^ a test run: only the rider's own devices hear of it, and only a page asking for the rider by name shows it
  }
  deriving stock (Eq, Show)

-- | When the app last spoke: its latest point, or a newer alive.
heard :: Session -> Maybe Timestamp
heard s = max s.last ((.t) <$> s.alive)

-- | The newer of two alives.
newest :: Maybe Alive -> Maybe Alive -> Maybe Alive
newest (Just a) (Just b) = Just (if a.t >= b.t then a else b)
newest a b = a <|> b

-- | What a session has taken that the log doesn't have yet.
data Pending = Pending
  { newPoints   :: Map Timestamp LivePoint
  , newMessages :: Map Text Message
  , newHints    :: Map Text (Hint, Timestamp) -- ^ an escort's hints, and when they came (dwp #209)
  , newReceipts :: Map (Text, Text) Timestamp -- ^ (hint, got or acked): when this rider's device said so
  , rowChanged  :: Bool
  , stopping    :: Bool -- ^ an admin ended it ('endRider'): the log keeps that, so a restart still refuses it (dwp #199)
  }
  deriving stock (Eq, Show)

instance Semigroup Pending where
  -- the newer (left) wins
  a <> b = Pending
    { newPoints = M.union a.newPoints b.newPoints
    , newMessages = M.union a.newMessages b.newMessages
    , newHints = M.union a.newHints b.newHints
    , newReceipts = M.union a.newReceipts b.newReceipts
    , rowChanged = a.rowChanged || b.rowChanged
    , stopping = a.stopping || b.stopping
    }

instance Monoid Pending where
  mempty = Pending M.empty M.empty M.empty M.empty False False

data Feed = Feed
  { seq      :: Int -- ^ counts batches applied: what a stream has seen
  , sessions :: Map Text Session
  , riders   :: Map Device Rider -- ^ linked devices, from the devices table
  , pending  :: Map Text Pending
  , quiet    :: Set Text -- ^ told went quiet; cleared when they speak again
  , stopped  :: Set Text -- ^ sessions an admin ended: anything more from them is refused (logged: live_sessions.stopped)
  , bans     :: Map Sharer Timestamp -- ^ riders (or guests' devices) whose live sharing is off until a time
  , crews    :: Map Rider (Set Rider) -- ^ each rider's crew-mates (riders who share a crew), from crew_members: who hears their messages
  }

emptyFeed :: Feed
emptyFeed = Feed 0 M.empty M.empty M.empty S.empty S.empty M.empty M.empty

-- | A device's rider, or its guest name.
riderFor :: Feed -> Device -> Rider
riderFor feed who = fromMaybe (guestName who) (M.lookup who feed.riders)

-- * Changes

data EdgeKind = Started | Ended | Said Message | DestinationChanged | WentDue | WentQuiet | OffRoute | BackOnRoute
  deriving stock (Eq, Show)

-- | Something that became true of a session.
data Edge = Edge {kind :: EdgeKind, session :: Text, escorting :: Bool}
  deriving stock (Eq, Show)

-- | Apply a checked batch as a rider at a time: the session as it now
-- stands, and the edges it made. A replay is marked before its started
-- edge goes out. A point is kept once per time, a message once per id.
--
-- A filler (dwp #149: the phone, recording the run its watch sends) adds
-- to the same rider's run from another device: points only where the run's
-- own device has none within 'fillGap', and messages. It never starts,
-- ends or changes the run, so a watch that loses its connection leaves
-- the rider seen from the phone, and the watch's track wins whenever it
-- has one.
--
-- A device's new session ends any other it left open (the app was killed
-- or reinstalled before it could say so), and a new escort ends its
-- rider's other escorts too: one person, one escort. Not for the
-- replayer, which plays several runs at once, nor for a filler. A guest
-- is its device (dwp #201: another device can share its name), so a
-- guest's new escort ends only its own, and a guest never fills.
--
-- A banned rider's (or guest device's) batches are refused until the ban
-- is over, and so are those of a session an admin ended ('endRider'). The
-- apps keep recording either way; only live sharing stops.
apply :: Rider -> Maybe Replay -> Timestamp -> LiveBatch -> Feed -> Check (Session, [Edge], Feed)
apply rider replay now b feed
  | Just till <- banned, till > now = refuse (pausedFor now till)
  | S.member b.session feed.stopped = refuse "this live session was ended"
  | otherwise = applyOpen rider replay now b feed
  where
    banned = max (M.lookup (ByRider rider) feed.bans) (M.lookup (ByDevice b.device) feed.bans)

-- | Why a banned rider's batch is refused.
pausedFor :: Timestamp -> Timestamp -> Text
pausedFor now till = "live sharing is off for " <> T.pack (show mins) <> " more min"
  where
    mins = max 1 (ceiling (realToFrac (elapsed now till) / 60 :: Double)) :: Int

applyOpen :: Rider -> Maybe Replay -> Timestamp -> LiveBatch -> Feed -> Check (Session, [Edge], Feed)
applyOpen rider replay now b feed = case M.lookup b.session feed.sessions of
  Nothing
    | b.filler -> refuse "no such session"
  Just old
    | old.device /= b.device && not (b.filler && not (isGuest rider b) && old.rider == rider && isNothing old.escort && isNothing b.escort) ->
        refuse "that session is taken"
    | isJust old.escort /= isJust b.escort -> refuse "a run can't become an escort, or an escort a run"
  old -> Right (ses, edges <> endedEdges, feed'')
    where
      -- the sessions this one takes over from
      superseded
        | isJust old || b.filler || b.device == replayer = []
        | otherwise =
            [ s.id | s <- M.elems feed.sessions, s.id /= b.session, isNothing s.ended
            , s.device == b.device || (isJust b.escort && isJust s.escort && not (isGuest rider b) && s.rider == rider) ]
      (endedEdges, feed'') = endAll now superseded feed'
      n = feed.seq + 1
      base = fromMaybe (fresh rider replay b) old
      filling = maybe False ((/= b.device) . (.device)) old
      new' = [p | p <- b.points, not (M.member p.t base.points)]
      -- nothing once the run's own device has ended it
      added
        | filling && isJust base.ended = []
        | filling = filter (not . ownNear . (.t)) new'
        | otherwise = new'
      ownNear t = any (`S.notMember` base.fills) (M.keys (around t base.points))
      around t = M.takeWhileAntitone (<= later fillGap t) . M.dropWhileAntitone (< later (negate fillGap) t)
      ended' = b.ended && not filling
      alive' = if filling then Nothing else b.alive
      -- in the batch's order, the first of an id
      said = [Message m.id m.t m.text m.urgent now m.extra | m <- nubOrdOn (.id) b.messages, not (M.member m.id base.messages)]
      new = M.fromList [(m.id, m) | m <- said]
      -- a message saying what the run's message before it said (Need help
      -- again, "I'm OK" again) is the same message: kept, but no edge, so the
      -- bot posts it once
      repeats = S.fromList [m.id | m <- said, maybe False (\x -> (x.text, x.urgent) == (m.text, m.urgent)) (latestBefore m)]
      latestBefore m = listToMaybe (sortOn (\x -> Down (x.t, x.received, x.id)) [x | x <- M.elems base.messages <> said, (x.t, x.received, x.id) < (m.t, m.received, m.id), x.t >= later (negate (sameWithin m)) m.t])
      points = M.union base.points (M.fromList [(p.t, Arrived p n) | p <- added])
      ex = if filling then noExtras else b.extras
      newDest = case ex.destination of
        SetTo d -> d.name
        _       -> Nothing
      changed = isJust newDest && isJust (base.destination >>= (.name)) && newDest /= (base.destination >>= (.name))
      ses =
        Session
          { id = base.id, device = base.device, rider = base.rider, started = base.started, went = base.went
          , replay = base.replay
          , last = fst <$> M.lookupMax points
          , spot = if filling then base.spot else maybe base.spot Just b.spot
          , ended = if ended' && isNothing base.ended then Just now else base.ended
          , escort = maybe base.escort Just b.escort
          , foil = settle base.foil ex.foil
          , board = settle base.board ex.board
          , emoji = settle base.emoji ex.emoji
          , destination = settle base.destination ex.destination
          , destAt = if (ex.foil, ex.board, ex.destination) == (Unsaid, Unsaid, Unsaid) then base.destAt else Just now
          , destSeq = if changed then Just (maybe 1 (+ 1) base.destSeq) else base.destSeq
          , points
          , messages = M.union base.messages new
          , hints = M.filter (\h -> h.t >= later (negate hintShown) now)
              (M.union base.hints (M.fromList [(h.id, h) | h <- b.hints]))
          , acked = M.filter (>= later (negate hintShown) now) (M.union base.acked (M.fromList [(a, now) | a <- b.acks]))
            -- acknowledging one is having it too
          , taken = M.filter (>= later (negate hintShown) now) (M.union base.taken (M.fromList [(a, now) | a <- b.got <> b.acks]))
          , alive = newest alive' base.alive
          , downwind = if filling then base.downwind else b.downwind <|> base.downwind
          , activity = if filling then base.activity else b.activity <|> base.activity
          , fills = if filling then S.union base.fills (S.fromList (map (.t) added)) else base.fills
          , route = route'
          , strayed = stray
          , pins = if filling then base.pins else M.union (M.fromList [(p.t, p.name) | p <- b.pins]) base.pins
            -- once a test, always: a later batch can't make it news
          , test = base.test || (b.test && not filling)
          }
      route' = if filling then base.route else settle base.route b.route
      -- off once, until back on the route (near an edge isn't back), or no route
      routeState = (.state) <$> route'
      stray = case routeState of
        Just "off" -> True
        Just "on"  -> False
        Nothing    -> False
        _          -> base.strayed
      edge k = Edge k b.session (isJust ses.escort)
      edges =
        [edge Started | isNothing old]
          <> [edge (Said m) | m <- said, not (S.member m.id repeats)]
          <> [edge Ended | ended', maybe True (isNothing . (.ended)) old]
          <> [edge DestinationChanged | changed]
          <> [edge OffRoute | stray, not base.strayed]
          <> [edge BackOnRoute | base.strayed, routeState == Just "on"]
      pend = Pending
        { newPoints = M.fromList [(p.t, p) | p <- added]
        , newMessages = new
        , newHints = M.fromList [(h.id, (h, now)) | h <- b.hints, not (M.member h.id base.hints)]
        , newReceipts = M.fromList
            ([((a, "acked"), now) | a <- b.acks, not (M.member a base.acked)]
              <> [((a, "got"), now) | a <- b.got <> b.acks, not (M.member a base.taken)])
        , rowChanged = True
        , stopping = False
        }
      feed' =
        feed
          { seq = n
          , sessions = M.insert b.session ses feed.sessions
          , pending = M.insertWith (<>) b.session pend feed.pending
          , quiet = if null added && isNothing alive' then feed.quiet else S.delete b.session feed.quiet
          }

-- | Whether a batch comes as its device's guest name: a guest, whose
-- device is who it is.
isGuest :: Rider -> LiveBatch -> Bool
isGuest rider b = rider == guestName b.device

-- | Who shares a session: its rider, or a guest's device (dwp #201:
-- two guests can share a name).
sharerOf :: Session -> Sharer
sharerOf s
  | s.rider == guestName s.device = ByDevice s.device
  | otherwise = ByRider s.rider

-- | A session a batch begins.
fresh :: Rider -> Maybe Replay -> LiveBatch -> Session
fresh rider replay b =
  Session
    { id = b.session, device = b.device, rider, spot = b.spot, started = b.started, last = Nothing, ended = Nothing
    , went = Nothing, replay, foil = Nothing, board = Nothing, emoji = Nothing, destination = Nothing, destSeq = Nothing, destAt = Nothing
    , escort = Nothing, points = M.empty, messages = M.empty, hints = M.empty, acked = M.empty, taken = M.empty, alive = Nothing, downwind = Nothing, activity = Nothing
    , fills = S.empty, route = Nothing, strayed = False, pins = M.empty, test = b.test }

-- | The conditions true of the state, found on each tick: a downwind run
-- that has gone on long enough at a spot for its went (until it has one;
-- went counts downwinds only, Dustin 2026-12-19), and a
-- run gone quiet (once, until it speaks again).
due :: Timestamp -> Feed -> ([Edge], Feed)
due now feed = (wents <> quiets, feed {quiet = S.union feed.quiet (S.fromList (map (.session) quiets))})
  where
    runs = filter (isNothing . (.escort)) (M.elems feed.sessions)
    wents =
      [ Edge WentDue s.id False | s <- runs, isNothing s.went, isNothing s.replay, not s.test, isJust s.spot, s.downwind /= Just False
      , elapsed s.started (fromMaybe (Timestamp 0) s.last) >= wentAfter ]
    quiets =
      [ Edge WentQuiet s.id False | s <- runs, isNothing s.ended, Just l <- [heard s]
      , not (S.member s.id feed.quiet), elapsed l now >= active ]

markWent :: Text -> Int64 -> Feed -> Feed
markWent sid ev feed = feed {sessions = M.adjust withWent sid feed.sessions}
  where
    withWent s =
      Session
        { id = s.id, device = s.device, rider = s.rider, spot = s.spot, started = s.started, last = s.last
        , ended = s.ended, went = Just ev, replay = s.replay, foil = s.foil, board = s.board, emoji = s.emoji
        , destination = s.destination, destSeq = s.destSeq, destAt = s.destAt, escort = s.escort
        , points = s.points, messages = s.messages, hints = s.hints, acked = s.acked, taken = s.taken, alive = s.alive, downwind = s.downwind, activity = s.activity
        , fills = s.fills, route = s.route, strayed = s.strayed, pins = s.pins, test = s.test }

-- | End the open sessions among these now, each with its ended edge,
-- written behind like any change.
endAll :: Timestamp -> [Text] -> Feed -> ([Edge], Feed)
endAll now sids feed =
  ( [Edge Ended s.id (isJust s.escort) | s <- open]
  , feed
      { sessions = foldr (\s -> M.insert s.id (endedAt now s)) feed.sessions open
      , pending = foldr (\s -> M.insertWith (<>) s.id (Pending M.empty M.empty M.empty M.empty True False)) feed.pending open
      } )
  where
    open = [s | sid <- sids, Just s <- [M.lookup sid feed.sessions], isNothing s.ended]

-- | A session ended at a time. (Built whole: a record update here would
-- be ambiguous between the session and the rows.)
endedAt :: Timestamp -> Session -> Session
endedAt now s =
  Session
    { id = s.id, device = s.device, rider = s.rider, spot = s.spot, started = s.started, last = s.last
    , ended = Just now, went = s.went, replay = s.replay, foil = s.foil, board = s.board, emoji = s.emoji
    , destination = s.destination, destSeq = s.destSeq, destAt = s.destAt, escort = s.escort
    , points = s.points, messages = s.messages, hints = s.hints, acked = s.acked, taken = s.taken, alive = s.alive, downwind = s.downwind, activity = s.activity
    , fills = s.fills, route = s.route, strayed = s.strayed, pins = s.pins, test = s.test }

-- | An admin ends a rider's open sessions now (escorts only, runs only, or
-- both): off the live maps at once, and anything more from them refused,
-- so the app stops sending. The app keeps recording: a run is never lost.
-- The sessions ended. Only the sessions open now, so a guest that shares
-- the name later isn't stopped by it.
endRider :: Maybe Bool -> Rider -> Timestamp -> Feed -> ([Text], [Edge], Feed)
endRider onlyEscorts who = endWhere onlyEscorts ((== who) . (.rider))

-- | The open sessions that match ended now, and stopped.
endWhere :: Maybe Bool -> (Session -> Bool) -> Timestamp -> Feed -> ([Text], [Edge], Feed)
endWhere onlyEscorts match now feed =
  ( sids
  , es
  , f { stopped = S.union f.stopped (S.fromList sids)
      , pending = foldr (\sid -> M.insertWith (<>) sid (Pending M.empty M.empty M.empty M.empty False True)) f.pending sids
      } )
  where
    sids = [s.id | s <- M.elems feed.sessions, match s, isNothing s.ended, maybe True (== isJust s.escort) onlyEscorts]
    (es, f) = endAll now sids feed

-- | Whom a ban by name is for: the devices sharing live as that guest,
-- when any is (dwp #201: another device can get the same guest name),
-- else the name.
bannedBy :: Rider -> Feed -> [Sharer]
bannedBy who feed = case nubOrd [s.device | s <- M.elems feed.sessions, s.rider == who, s.rider == guestName s.device] of
  [] -> [ByRider who]
  ds -> map ByDevice ds

-- | No live sharing from a rider (or guest) until a time: their open
-- sessions end now and their batches are refused till then. A guest seen
-- live is banned by its device ('bannedBy'). Whom it banned, and the
-- sessions ended.
ban :: Rider -> Timestamp -> Timestamp -> Feed -> ([Sharer], [Text], [Edge], Feed)
ban who till now feed = (targets, sids, es, f {bans = foldr (`M.insert` till) f.bans targets})
  where
    targets = bannedBy who feed
    (sids, es, f) = endWhere Nothing (\s -> any (covers s) targets) now feed
    covers s = \case
      ByRider r  -> s.rider == r
      ByDevice d -> s.device == d

-- | A ban lifted early: the rider's, or every device's that goes by that
-- guest name. The bans lifted (the name's always, for the log to forget).
unban :: Rider -> Feed -> ([Sharer], Feed)
unban who feed = (nubOrd (ByRider who : M.keys gone), feed {bans = kept})
  where
    (gone, kept) = M.partitionWithKey (\k _ -> sharerName k == who) feed.bans

-- | Forget sessions nobody has heard from for 'liveKeep', and bans that are over.
prune :: Timestamp -> Feed -> Feed
prune now feed =
  feed
    { sessions = M.withoutKeys feed.sessions gone
    , pending = M.withoutKeys feed.pending gone
    , quiet = S.difference feed.quiet gone
    , stopped = S.difference feed.stopped gone
    , bans = M.filter (> now) feed.bans
    }
  where
    gone = M.keysSet (M.filter (\s -> fromMaybe s.started (heard s) < later (negate liveKeep) now) feed.sessions)

-- | What's pending, handed over and cleared in one step, with each
-- session as it stands (Nothing once pruned).
take_ :: Feed -> ([(Text, Maybe Session, Pending)], Feed)
take_ feed = ([(sid, M.lookup sid feed.sessions, p) | (sid, p) <- M.toList feed.pending], feed {pending = M.empty})

-- | Put back what a failed write took, under anything newer.
untake :: [(Text, Pending)] -> Feed -> Feed
untake back feed = feed {pending = M.unionWith (<>) feed.pending (M.fromList back)}

-- * Reads

-- | Which points a reader wants: those timed after a time (0: the whole
-- trail, thinned), or those that came in batches after a seq (the stream;
-- 0 likewise).
data After = PointsAfter Timestamp | BatchesAfter Int
  deriving stock (Eq, Show)

data Eta = Eta {km :: Double, kmh :: Maybe Double, minutes :: Maybe Int}
  deriving stock (Eq, Show)

instance ToJSON Eta where
  toJSON e = object ["km" .= e.km, "kmh" .= e.kmh, "minutes" .= e.minutes]

-- | A rider on the follow page.
data RiderRow = RiderRow
  { rider       :: Rider
  , session     :: Text
  , spot        :: Maybe Text
  , started     :: Timestamp
  , last        :: Maybe Timestamp
  , ended       :: Maybe Timestamp
  , state       :: Text -- ^ live, ended or quiet
  , replay      :: Maybe Replay
  , message     :: Maybe Message
  , foil        :: Maybe Text
  , board       :: Maybe Text
  , emoji       :: Maybe Text
  , destination :: Maybe Destination
  , eta         :: Maybe Eta
  , alive       :: Maybe Alive -- ^ heard from since the last point: recording, GPS out
  , route       :: Maybe RouteNow -- ^ the picked route's guidance, while live (dwp #170)
  , pins        :: [RunPin] -- ^ all of them, in every read (dwp #194)
  , test        :: Bool -- ^ a test run, shown only to a page that asks for the rider by name
  , points      :: [LivePoint]
  }
  deriving stock (Eq, Show)

-- | A pin on the follow page: where the run was at its time.
data RunPin = RunPin {t :: Timestamp, name :: Maybe Text, lat :: Latitude, lon :: Longitude}
  deriving stock (Eq, Show)

instance ToJSON RunPin where
  toJSON p = object ["t" .= p.t, "name" .= p.name, "lat" .= p.lat, "lon" .= p.lon]

instance ToJSON RiderRow where
  toJSON r = object
    [ "rider" .= r.rider, "session" .= r.session, "spot" .= r.spot, "started" .= r.started, "last" .= r.last
    , "ended" .= r.ended, "state" .= r.state, "replay" .= r.replay, "message" .= fmap messageJson r.message
    , "foil" .= r.foil, "board" .= r.board, "emoji" .= r.emoji, "destination" .= r.destination, "eta" .= r.eta, "alive" .= r.alive
    , "route" .= r.route, "pins" .= r.pins, "test" .= r.test, "points" .= r.points ]

-- | Its own keys win over any extra of the same name, as a hint's do.
messageJson :: Message -> Value
messageJson m = Object (KM.union own m.extra)
  where
    own = KM.fromList ["id" .= m.id, "t" .= m.t, "text" .= m.text, "urgent" .= m.urgent]

-- | Someone escorting: their points have no heart rate.
data EscortRow = EscortRow
  { name    :: Rider
  , session :: Text
  , label   :: Maybe Text
  , icon    :: Text
  , for     :: [Text]
  , last    :: Maybe Timestamp
  , points  :: [LivePoint]
  , hints   :: [Hint] -- ^ sent within 'hintShown', oldest first (dwp #164)
  }
  deriving stock (Eq, Show)

instance ToJSON EscortRow where
  toJSON e = object
    [ "name" .= e.name, "session" .= e.session, "label" .= e.label, "icon" .= e.icon, "for" .= e.for
    , "last" .= e.last, "points" .= [(p.t, p.lat, p.lon, p.spd) | p <- e.points], "hints" .= e.hints ]

-- | GET /public/live, a @near@ reply, a stream event (with its seq).
data Snapshot = Snapshot {now :: Timestamp, riders :: [RiderRow], escorts :: [EscortRow], seq :: Maybe Int}
  deriving stock (Eq, Show)

instance ToJSON Snapshot where
  toJSON s = object (["now" .= s.now, "riders" .= s.riders, "escorts" .= s.escorts] <> ["seq" .= n | Just n <- [s.seq]])

-- | Each rider's latest session still worth showing: live, finished within
-- 'finishShown', or whose latest message is urgent, within 'helpShown' (any
-- later message, such as "I'm OK", ends that at once).
snapshot :: Maybe [Rider] -> After -> Timestamp -> Feed -> Snapshot
snapshot wanted after now feed =
  Snapshot
    { now
    , riders = pick Nothing [] (sortOn (\s -> (s.rider, sharerOf s, Down (fromMaybe s.started s.last))) (filter (isNothing . (.escort)) (M.elems feed.sessions)))
    , escorts = escorts (case after of PointsAfter t -> t; BatchesAfter _ -> Timestamp 0) False now feed
    , seq = case after of BatchesAfter _ -> Just feed.seq; PointsAfter _ -> Nothing
    }
  where
    -- a rider's (or guest device's) latest session only: once one is
    -- listed, the rest are skipped
    pick _ out [] = reverse out
    pick listed out (s : rest)
      | listed == Just (sharerOf s) = pick listed out rest
      | not (shown s) || maybe False (s.rider `notElem`) wanted = pick listed out rest
      -- a test run only for a page that asks for its rider by name
      | s.test && maybe True (s.rider `notElem`) wanted = pick listed out rest
      | otherwise = pick (Just (sharerOf s)) (row after now s : out) rest
    shown s =
      max (fromMaybe (Timestamp 0) (heard s)) (fromMaybe (Timestamp 0) s.ended) >= later (negate finishShown) now
        || maybe False (\m -> m.urgent && m.received >= later (negate helpShown) now) (latest now s)

row :: After -> Timestamp -> Session -> RiderRow
row after now s =
  RiderRow
    { rider = s.rider, session = s.id, spot = s.spot, started = s.started, last = s.last, ended = s.ended
    , state = st, replay = s.replay, message = latest now s, foil = s.foil, board = s.board, emoji = s.emoji, destination = dest
    , eta = if st == "live" then dest >>= etaOf s else Nothing
    , alive = if st == "live" then mfilter (\a -> Just a.t > s.last) s.alive else Nothing
    , route = if st == "live" then s.route else Nothing
    , pins = runPins s
    , test = s.test
    , points = if full then thin pts else pts }
  where
    st = stateOf now s
    dest = s.destination >>= \d -> d.name >> Just d
    (pts, full) = case after of
      PointsAfter t -> ([a.point | a <- M.elems s.points, a.point.t > t], t == Timestamp 0)
      BatchesAfter n -> ([a.point | a <- M.elems s.points, n == 0 || a.batch > n], n == 0)

-- | A session's pins, each where the run was at its time ('pointNear');
-- one from before any point waits for one.
runPins :: Session -> [RunPin]
runPins s = [RunPin {t, name, lat = p.lat, lon = p.lon} | (t, name) <- M.toList s.pins, Just p <- [pointNear s t]]

stateOf :: Timestamp -> Session -> Text
stateOf now s
  | isJust s.ended = "ended"
  | fromMaybe (Timestamp 0) (heard s) >= later (negate active) now = "live"
  | otherwise = "quiet"

-- | At most 'trail' points: every step-th, and the last.
thin :: [a] -> [a]
thin pts
  | n <= trail = pts
  | otherwise = [p | (i, p) <- zip [0 :: Int ..] pts, i `mod` step == 0] <> [p | (n - 1) `mod` step /= 0, p <- take 1 (reverse pts)]
  where
    n = length pts
    step = (n + trail - 1) `div` trail

-- | The latest message; a plain one past 'messageShown' is gone.
latest :: Timestamp -> Session -> Maybe Message
latest now s = case sortOn (\m -> Down (m.t, m.received)) (M.elems s.messages) of
  m : _ | m.urgent || m.t >= later (negate messageShown) now -> Just m
  _                                                          -> Nothing

-- | km to go from the latest point, and how fast they closed on it over
-- 'etaWindow' (minutes only while they're getting closer).
etaOf :: Session -> Destination -> Maybe Eta
etaOf = etaOver etaWindow

-- | 'etaOf' over another window.
etaOver :: NominalDiffTime -> Session -> Destination -> Maybe Eta
etaOver window s d = etaFrom <$> lastPoint s <*> (lastPoint s >>= \l -> (.point) . snd <$> M.lookupGE (later (negate window) l.t) s.points)
  where
    etaFrom lastP firstP = Eta {km = round2 (toGo / 1000), kmh, minutes}
      where
        toGo = meters (lastP.lat, lastP.lon) (d.lat, d.lon)
        span_ = realToFrac (elapsed firstP.t lastP.t) :: Double
        closing = (meters (firstP.lat, firstP.lon) (d.lat, d.lon) - toGo) / span_
        kmh = if span_ >= 15 then Just (round1 (closing * 3.6)) else Nothing
        minutes = if span_ >= 15 && closing > 0.3 then Just (round (toGo / closing / 60)) else Nothing

-- | Live escorts, one per device (its latest), points after a time (0: the
-- last 'escortTail'); with @latestToo@, one with none after it still
-- comes with its latest point.
escorts :: Timestamp -> Bool -> Timestamp -> Feed -> [EscortRow]
escorts after latestToo now feed =
  sortOn (\e -> T.toLower (fromMaybe (riderName e.name) e.label)) (go S.empty (sortOn (Down . (.last)) live))
  where
    live = [s | s <- M.elems feed.sessions, isJust s.escort, isNothing s.ended, maybe False (>= later (negate active) now) s.last]
    go _ [] = []
    go seen (s : rest)
      | S.member s.device seen = go seen rest
      | otherwise = escortRow s : go (S.insert s.device seen) rest
    escortRow s =
      EscortRow
        { name = s.rider, session = s.id, label = s.escort >>= (.label), icon = maybe escortIcon (.icon) s.escort
        , for = maybe [] (.for) s.escort, last = s.last, points = if null pts && latestToo then maybeToList (lastPoint s) else pts
        , hints = sortOn (.t) [withSeen h | h <- M.elems s.hints, h.t >= later (negate hintShown) now] }
      where
        from = if after == Timestamp 0 then maybe after (later (negate escortTail)) s.last else after
        pts = [a.point | a <- M.elems s.points, a.point.t > from]
    withSeen = receiptsOn feed

-- | A hint with who acknowledged it (dwp #171) and whose device took it to
-- show, from the receivers' sessions.
receiptsOn :: Feed -> Hint -> Hint
receiptsOn feed h = Hint
  { id = h.id, t = h.t, kind = h.kind, text = h.text, to = h.to, lat = h.lat, lon = h.lon, extra = h.extra
  , seen = M.findWithDefault M.empty h.id seenBy, got = M.findWithDefault M.empty h.id gotBy }
  where
    seenBy = by (.acked)
    gotBy = by (.taken)
    by :: (Session -> Map Text Timestamp) -> Map Text (Map Text Timestamp)
    by pick = M.fromListWith (M.unionWith min)
      [(hid, M.singleton (riderName s.rider) at) | s <- M.elems feed.sessions, (hid, at) <- M.toList (pick s)]

riderName :: Rider -> Text
riderName (Rider r) = r

-- * Crew messages

-- | Someone in a rider's crews who sent them something: a rider or an
-- escort, as an escort is listed (an app reads both the same way), with
-- @role@ to tell them apart and just the latest point, for an arrow.
data CrewSender = CrewSender
  { name    :: Rider
  , session :: Text
  , role    :: Text -- ^ rider or escort
  , label   :: Maybe Text
  , icon    :: Text
  , for     :: [Text]
  , last    :: Maybe Timestamp
  , points  :: [LivePoint]
  , hints   :: [Hint] -- ^ what they sent this rider within 'hintShown', oldest first
  }
  deriving stock (Eq, Show)

instance ToJSON CrewSender where
  toJSON c = object
    [ "name" .= c.name, "session" .= c.session, "role" .= c.role, "label" .= c.label, "icon" .= c.icon, "for" .= c.for
    , "last" .= c.last, "points" .= [(p.t, p.lat, p.lon, p.spd) | p <- c.points], "hints" .= c.hints ]

-- | A rider with no map emoji, among the senders.
riderIcon :: Text
riderIcon = "🏄"

-- | What a session's rider has been sent (unified messages, Dustin
-- 2026-12-29): every crew-mate's messages and hints from within
-- 'hintShown', from a run or an escort, wherever they are. The crews decide
-- it, so there is no trusting an escort any more: an escort is in your
-- crews or isn't. An escort's hint goes to the riders it names (@to@), else
-- to those it's with (@for@), else to all its crew-mates; a rider's message
-- to all of theirs. Replays and test runs send nobody anything.
crewFor :: Text -> Timestamp -> Feed -> [CrewSender]
crewFor sid now feed = case M.lookup sid feed.sessions of
  Nothing -> []
  Just me ->
    [ senderOf s hs
    | s <- M.elems feed.sessions, s.id /= sid, s.rider /= me.rider, S.member s.rider (mates me.rider)
    , isNothing s.replay, not s.test
    , hs@(_ : _) <- [filter (forRider me.rider s) (sentBy now feed s)] ]
  where
    mates r = M.findWithDefault S.empty r feed.crews
    senderOf s hs = CrewSender
      { name = s.rider, session = s.id, role = maybe "rider" (const "escort") s.escort
      , label = s.escort >>= (.label), icon = maybe (fromMaybe riderIcon s.emoji) (.icon) s.escort
      , for = maybe [] (.for) s.escort, last = s.last, points = maybeToList (lastPoint s), hints = hs }

-- | Whether a sender's hint is for a rider: as 'crewFor' says.
forRider :: Rider -> Session -> Hint -> Bool
forRider (Rider r) s h
  | not (null h.to) = named h.to
  | otherwise = maybe True (\e -> null e.for || named e.for) s.escort
  where
    named = any ((== T.toLower r) . T.toLower)

-- | What a session sent within 'hintShown', oldest first, with its
-- receipts: an escort's hints, or a rider's messages in a hint's shape.
sentBy :: Timestamp -> Feed -> Session -> [Hint]
sentBy now feed s = sortOn (.t) (map (receiptsOn feed) (filter recent sent))
  where
    recent h = h.t >= later (negate hintShown) now
    sent
      | isJust s.escort = M.elems s.hints
      | otherwise = map messageHint (M.elems s.messages)

-- | A rider's message as a hint: its words, and its look, which an older
-- app's message doesn't have (neutral: 💬 in gray), and a call for help's
-- (🆘 in red, to be acknowledged) unless the app said otherwise.
messageHint :: Message -> Hint
messageHint m = Hint
  { id = m.id, t = m.t, kind = "message", text = Just m.text, to = [], lat = Nothing, lon = Nothing
  , extra = KM.insert "urgent" (Bool m.urgent) (KM.union m.extra look), seen = M.empty, got = M.empty }
  where
    look
      | m.urgent = KM.fromList ["emoji" .= ("🆘" :: Text), "color" .= ("red" :: Text), "ack" .= True]
      | otherwise = KM.fromList ["emoji" .= ("💬" :: Text), "color" .= ("gray" :: Text)]

-- | A session's own recent messages or hints with their receipts, for its
-- batch's reply: how they're doing with the crew.
sentFrom :: Text -> Timestamp -> Feed -> [Hint]
sentFrom sid now feed = maybe [] (sentBy now feed) (M.lookup sid feed.sessions)

-- | Each rider's crew-mates, from the crews' rosters: everyone who shares
-- a crew with them, not themselves.
crewmatesOf :: [[Rider]] -> Map Rider (Set Rider)
crewmatesOf rosters = M.mapWithKey S.delete (M.fromListWith S.union [(r, S.fromList rs) | rs <- rosters, r <- rs])

lastPoint :: Session -> Maybe LivePoint
lastPoint s = (.point) . snd <$> M.lookupMax s.points

-- | The others within 'nearMeters' of a session's latest point, live or
-- asking for help: their points after a time, or just their latest.
near :: Text -> Timestamp -> Timestamp -> Feed -> Snapshot
near sid after now feed = case (M.lookup sid feed.sessions, M.lookup sid feed.sessions >>= lastPoint) of
  (Just me, Just here) ->
    Snapshot
      { now
      , riders = mapMaybe (close me here) (snapshot Nothing (PointsAfter after) now feed).riders
      , escorts = [e | e <- escorts after True now feed, e.session /= sid, Just p <- [lastOf e.points], within here p]
      , seq = Nothing }
  _ -> Snapshot now [] [] Nothing
  where
    close me here r
      | r.rider == me.rider = Nothing
      | not (r.state == "live" || maybe False (.urgent) r.message) = Nothing
      | otherwise = do
          r' <- if null r.points then withPoint r <$> (M.lookup r.session feed.sessions >>= lastPoint) else Just r
          p <- lastOf r'.points
          if within here p then Just r' else Nothing
    withPoint r p =
      RiderRow
        { rider = r.rider, session = r.session, spot = r.spot, started = r.started, last = r.last, ended = r.ended
        , state = r.state, replay = r.replay, message = r.message, foil = r.foil, board = r.board, emoji = r.emoji
        , destination = r.destination, eta = r.eta, alive = r.alive, route = r.route, pins = r.pins, test = r.test, points = [p] }
    within a b = meters (a.lat, a.lon) (b.lat, b.lon) <= nearMeters
    lastOf = listToMaybe . reverse

-- | What the bot hears of a run (the MQTT @live@ message).
data LiveFacts = LiveFacts {event :: Text, session :: Text, ses :: Maybe Session, km :: Double, message :: Maybe Message}

instance ToJSON LiveFacts where
  toJSON f = case f.ses of
    Nothing -> object ["event" .= f.event, "session" .= f.session]
    Just s -> object $
      [ "event" .= f.event, "session" .= s.id, "rider" .= s.rider, "spot" .= s.spot, "started" .= s.started
      , "last" .= s.last, "ended" .= s.ended, "km" .= f.km, "replay" .= s.replay, "route" .= s.route, "test" .= s.test ]
        <> [ "message" .= object
               ([ "rider" .= s.rider, "session" .= s.id, "spot" .= s.spot, "id" .= m.id, "t" .= m.t, "text" .= m.text
                , "urgent" .= m.urgent, "received" .= m.received, "replay" .= s.replay, "test" .= s.test ]
                  <> ["emoji" .= e | Just e <- [KM.lookup "emoji" m.extra]]
                  <> position s m.t)
           | Just m <- [f.message] ]

-- | An edge's facts, from the session as it stands.
facts :: Edge -> Feed -> LiveFacts
facts e feed = LiveFacts {event, session = e.session, ses, km = maybe 0 trackKm ses, message = case e.kind of Said m -> Just m; _ -> Nothing}
  where
    ses = M.lookup e.session feed.sessions
    event = case e.kind of
      Started            -> "started"
      Ended              -> "ended"
      Said _             -> "message"
      DestinationChanged -> "destination"
      WentDue            -> "went-due"
      WentQuiet          -> "quiet"
      OffRoute           -> "off-route"
      BackOnRoute        -> "on-route"

-- | How far the run has gone: its track's length.
trackKm :: Session -> Double
trackKm s = round2 (sum (zipWith (\a b -> meters (a.lat, a.lon) (b.lat, b.lon)) ps (drop 1 ps)) / 1000)
  where
    ps = map (.point) (M.elems s.points)

-- | Where the rider was at a time: the point nearest before it, else the first after.
position :: Session -> Timestamp -> [Pair]
position s t = case pointNear s t of
  Just p -> ["lat" .= p.lat, "lon" .= p.lon]
  Nothing -> ["lat" .= (Nothing :: Maybe Double), "lon" .= (Nothing :: Maybe Double)]

-- | The point nearest before a time, else the first after.
pointNear :: Session -> Timestamp -> Maybe LivePoint
pointNear s t = (.point) . snd <$> (M.lookupLE t s.points <|> M.lookupMin s.points)

-- | Great-circle meters.
meters :: (Latitude, Longitude) -> (Latitude, Longitude) -> Double
meters (Latitude la1', Longitude lo1) (Latitude la2', Longitude lo2) = 2 * 6371e3 * asin (sqrt h)
  where
    la1 = la1' * pi / 180
    la2 = la2' * pi / 180
    h = sin ((la2 - la1) / 2) ^ (2 :: Int) + cos la1 * cos la2 * sin ((lo2 - lo1) * pi / 180 / 2) ^ (2 :: Int)

round1, round2 :: Double -> Double
round1 x = fromIntegral (round (x * 10) :: Integer) / 10
round2 x = fromIntegral (round (x * 100) :: Integer) / 100
