{-# LANGUAGE GADTs           #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies    #-}

-- | The live feed, as an effect: handlers apply batches and read the board
-- from memory ("Live.Feed"), never the disk. Each batch is one STM
-- transaction, so a reader never sees half of one, and its edges go on a
-- queue for the observers ("Live.Effects"), so a batch never waits on them.
module FX.Live
  ( Live (..)
  , applyBatch
  , snapshotOf
  , nearOf
  , crewOf
  , waitFor
  , setRiders
  , setCrews
  , endLive
  , banLive
  , bansNow
  , FeedHandle (..)
  , newFeedHandle
  , runLiveSTM
  ) where

import           API.Check                  (Check)
import           API.Live                   (Hint, LiveBatch (..), Replay,
                                             Sharer)
import           API.Types                  (Device, Rider)
import           API.Units                  (Timestamp)
import           Control.Concurrent.STM     (TQueue, TVar, atomically, check,
                                             modifyTVar', newTQueueIO,
                                             newTVarIO, orElse, readTVar,
                                             readTVarIO, registerDelay,
                                             writeTQueue, writeTVar)
import           Data.Map.Strict            (Map)
import qualified Data.Map.Strict            as M
import           Data.Maybe                 (fromMaybe)
import           Data.Text                  (Text)
import           Data.Time                  (NominalDiffTime)
import           Effectful                  (Eff, Effect, IOE, liftIO, (:>))
import           Effectful.Dispatch.Dynamic (interpret)
import           Effectful.TH               (makeEffect)
import           Data.Set                   (Set)
import           Live.Feed                  (After, CrewSender, Edge, Feed (..),
                                             Session, Snapshot, apply, ban,
                                             crewFor, endRider, near, riderFor,
                                             sentFrom, snapshot, unban)

data Live :: Effect where
  -- | Apply a batch at a time, as the device's rider (or as the one given,
  -- for a replay): the session as it now stands.
  ApplyBatch :: Maybe Rider -> Maybe Replay -> LiveBatch -> Timestamp -> Live m (Check Session)
  -- | The board for these riders (everyone for Nothing).
  SnapshotOf :: Maybe [Rider] -> After -> Timestamp -> Live m Snapshot
  -- | The others near a session, points after a time.
  NearOf :: Text -> Timestamp -> Timestamp -> Live m Snapshot
  -- | What a session's rider was sent by their crew-mates, and how what
  -- the session sent is doing with them (unified messages).
  CrewOf :: Text -> Timestamp -> Live m ([CrewSender], [Hint])
  -- | Block until a batch after this seq is applied, or the time runs out:
  -- the seq now.
  WaitFor :: Int -> NominalDiffTime -> Live m Int
  -- | Linked devices' riders changed.
  SetRiders :: Map Device Rider -> Live m ()
  -- | Who shares a crew with whom changed.
  SetCrews :: Map Rider (Set Rider) -> Live m ()
  -- | An admin ends a rider's open sessions (escorts only, runs only, or
  -- both for Nothing): the sessions ended.
  EndLive :: Maybe Bool -> Rider -> Timestamp -> Live m [Text]
  -- | No live sharing from a rider (or guest) until a time (Nothing: lift
  -- the ban): whom it banned or lifted, for the log, and the sessions it
  -- ended.
  BanLive :: Rider -> Maybe Timestamp -> Timestamp -> Live m ([Sharer], [Text])
  -- | The bans not over yet.
  BansNow :: Timestamp -> Live m (Map Sharer Timestamp)

makeEffect ''Live

-- | The feed and the queue of edges its observers drain.
data FeedHandle = FeedHandle {feed :: TVar Feed, edges :: TQueue Edge}

newFeedHandle :: Feed -> IO FeedHandle
newFeedHandle f = FeedHandle <$> newTVarIO f <*> newTQueueIO

runLiveSTM :: IOE :> es => FeedHandle -> Eff (Live : es) a -> Eff es a
runLiveSTM h = interpret \_ -> liftIO . \case
  ApplyBatch rider replay b now -> atomically do
    f <- readTVar h.feed
    case apply (fromMaybe (riderFor f b.device) rider) replay now b f of
      Left why -> pure (Left why)
      Right (s, es, f') -> do
        writeTVar h.feed f'
        mapM_ (writeTQueue h.edges) es
        pure (Right s)
  SnapshotOf wanted after now -> snapshot wanted after now <$> readTVarIO h.feed
  NearOf sid after now -> near sid after now <$> readTVarIO h.feed
  CrewOf sid now -> (\f -> (crewFor sid now f, sentFrom sid now f)) <$> readTVarIO h.feed
  WaitFor n secs -> do
    timeout <- registerDelay (round (realToFrac secs * 1_000_000 :: Double))
    atomically do
      ((readTVar h.feed >>= \f -> check (f.seq /= n)) `orElse` (readTVar timeout >>= check))
      (.seq) <$> readTVar h.feed
  SetRiders rs -> atomically (modifyTVar' h.feed \f -> f {riders = rs})
  SetCrews cs -> atomically (modifyTVar' h.feed \f -> f {crews = cs})
  EndLive onlyEscorts who now -> changeFeed h (endRider onlyEscorts who now)
  BanLive who (Just till) now -> atomically do
    (targets, sids, es, f') <- ban who till now <$> readTVar h.feed
    writeTVar h.feed f'
    mapM_ (writeTQueue h.edges) es
    pure (targets, sids)
  BanLive who Nothing _ -> atomically do
    (lifted, f') <- unban who <$> readTVar h.feed
    writeTVar h.feed f'
    pure (lifted, [])
  BansNow now -> M.filter (> now) . (.bans) <$> readTVarIO h.feed

-- | A change to the feed in one transaction, its edges queued for the
-- observers: the sessions it names.
changeFeed :: FeedHandle -> (Feed -> ([Text], [Edge], Feed)) -> IO [Text]
changeFeed h step = atomically do
  (sids, es, f') <- step <$> readTVar h.feed
  writeTVar h.feed f'
  mapM_ (writeTQueue h.edges) es
  pure sids
