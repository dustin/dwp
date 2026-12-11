{-# LANGUAGE GADTs #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies #-}

-- | The live feed, held in memory (live/feed.py): a batch is applied here and
-- answered from here, and GET /public/live never touches the disk. Writing
-- the log behind it is the Store's job, off the request path.
--
-- One 'TVar' holds every session; a batch is one STM transaction, so a
-- snapshot never sees half of one. 'waitFor' blocks until the feed moves
-- past a seq, for the stream.
module FX.Feed
  ( Feed (..)
  , applyBatch
  , snapshotOf
  , waitFor
  , FeedState
  , newFeedState
  , runFeedSTM
    -- * The pure parts, for tests
  , Session (..)
  , apply
  , snapshot
  , finishShown
  , quietAfter
  ) where

import API.Types
import Control.Concurrent.STM (STM, TVar, atomically, check, newTVarIO, readTVar, readTVarIO, stateTVar)
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as M
import Data.Maybe (isNothing)
import Data.Ord (Down (..))
import Data.Text (Text)
import Effectful (Eff, Effect, IOE, liftIO, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.TH (makeEffect)

data Feed :: Effect where
  -- | Apply a device's batch as rider at time now: the session's last
  -- point time, and what changed that the bot posts about.
  ApplyBatch :: Rider -> LiveBatch -> Double -> Feed m (Double, [LiveEdge])
  -- | The board for these riders (all for Nothing), points after t.
  SnapshotOf :: Maybe [Rider] -> Double -> Double -> Feed m Snapshot
  -- | Block until the feed's seq passes this one (or the seconds run out).
  WaitFor :: Int -> Double -> Feed m ()

makeEffect ''Feed

-- | A finished or quiet run stays on the board this long after its last point.
finishShown :: Double
finishShown = 2 * 3600

-- | No point for this long and a live run shows as quiet.
quietAfter :: Double
quietAfter = 120

data Session = Session
  { rider :: Rider
  , session :: Text
  , spot :: Maybe Text
  , started :: Double
  , points :: Map Double Point
  , ended :: Bool
  , foil :: Maybe Text
  , board :: Maybe Text
  , destination :: Maybe Destination
  , message :: Maybe QuickMessage
  , heard :: [Text]
  }
  deriving stock (Eq, Show)

data FeedState = FeedState {seq :: Int, sessions :: Map Text Session}

newFeedState :: IO (TVar FeedState)
newFeedState = newTVarIO (FeedState 0 M.empty)

lastOf :: Session -> Double
lastOf s = maybe s.started fst (M.lookupMax s.points)

view :: Double -> Double -> Session -> RiderView
view now after s =
  RiderView
    { rider = s.rider
    , session = s.session
    , spot = s.spot
    , started = s.started
    , last = lastOf s
    , state = if s.ended then Ended else if now - lastOf s > quietAfter then Quiet else Live
    , foil = s.foil
    , board = s.board
    , destination = s.destination
    , message = s.message
    , points = M.elems (snd (M.split after s.points))
    }

-- | A batch into the sessions: points kept once per time, messages once per
-- id, gear and destination from the latest batch that has them.
apply :: Rider -> LiveBatch -> Double -> Map Text Session -> ((Double, [LiveEdge]), Map Text Session)
apply who b now sessions =
  let old = M.lookup b.session sessions
      base = case old of
        Just s -> s
        Nothing -> Session who b.session b.spot b.started M.empty False Nothing Nothing Nothing Nothing []
      fresh = [m | m <- b.messages, m.id `notElem` base.heard]
      s =
        Session
          { rider = who
          , session = base.session
          , spot = maybe base.spot Just b.spot
          , started = base.started
          , points = M.union base.points (M.fromList [(p.t, p) | p <- b.points])
          , ended = base.ended || b.ended
          , foil = maybe base.foil Just b.foil
          , board = maybe base.board Just b.board
          , destination = maybe base.destination Just b.destination
          , message = case reverse (sortOn (.t) fresh) of m : _ -> Just m; [] -> base.message
          , heard = map (.id) fresh <> base.heard
          }
      v = view now 0 s
      edges =
        [Started v | isNothing old]
          <> [Said v m | m <- fresh]
          <> [EndedRun v | s.ended, maybe True (not . (.ended)) old]
   in ((lastOf s, edges), M.insert b.session s sessions)

-- | Each rider's latest session still worth showing.
snapshot :: Int -> Maybe [Rider] -> Double -> Double -> Map Text Session -> Snapshot
snapshot n wanted now after sessions =
  let shown s = now - lastOf s <= finishShown && maybe True (s.rider `elem`) wanted
      latest = M.elems (M.fromListWith newer [(s.rider, s) | s <- M.elems sessions, shown s])
      newer a b = if a.started >= b.started then a else b
   in Snapshot {now, seq = n, riders = map (view now after) (sortOn (Down . lastOf) latest)}

runFeedSTM :: IOE :> es => TVar FeedState -> Eff (Feed : es) a -> Eff es a
runFeedSTM var = interpret \_ -> \case
  ApplyBatch who b now -> liftIO . atomically . stateTVar var $ \st ->
    let (out, sessions) = apply who b now st.sessions
     in (out, FeedState (st.seq + 1) sessions)
  SnapshotOf wanted now after -> liftIO do
    st <- readTVarIO var
    pure (snapshot st.seq wanted now after st.sessions)
  WaitFor n _secs -> liftIO (atomically (waitSeq var n))

-- TODO: give up after the seconds (registerDelay), for the stream's pings.
waitSeq :: TVar FeedState -> Int -> STM ()
waitSeq var n = readTVar var >>= \st -> check (st.seq > n)
