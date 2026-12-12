-- | The observers of the live feed (live/feed.py's Effects): one thread
-- drains the edges the batches made and, each tick, finds the conditions
-- true of the state (a run gone quiet). The request path never waits on
-- any of it.
--
-- Observers now: the bot's posts (started, ended, a message, quiet; never
-- for an escort).
module Live.Effects
  ( observe
  , tick
  ) where

import API.Bus (ApiMessage (..))
import API.Units (timestamp)
import Control.Concurrent.STM (atomically, flushTQueue, readTQueue, readTVar, registerDelay, stateTVar)
import Control.Concurrent.STM qualified as STM
import Control.Monad (forever)
import Effectful (Eff, IOE, liftIO, (:>))
import FX.Bus (Bus, send)
import FX.Clock (Clock, now)
import FX.Live (FeedHandle (..))
import Live.Feed (Edge (..), EdgeKind (..), due, facts)

-- | Observe forever, a tick a second.
observe :: (Bus :> es, Clock :> es, IOE :> es) => FeedHandle -> Eff es ()
observe h = forever (tick h 1)

-- | One turn: wait up to the seconds for an edge, act on every edge
-- queued, then on what's due.
tick :: (Bus :> es, Clock :> es, IOE :> es) => FeedHandle -> Int -> Eff es ()
tick h secs = do
  waited <- liftIO do
    timeout <- registerDelay (secs * 1_000_000)
    atomically ((pure <$> readTQueue h.edges) `STM.orElse` ([] <$ (readTVar timeout >>= STM.check)))
  rest <- liftIO (atomically (flushTQueue h.edges))
  mapM_ (act h) (waited <> rest)
  t <- timestamp <$> now
  dueNow <- liftIO (atomically (stateTVar h.feed (due t)))
  mapM_ (act h) dueNow

-- | What an edge sets off.
act :: (Bus :> es, IOE :> es) => FeedHandle -> Edge -> Eff es ()
act h e = case e.kind of
  WentDue -> pure () -- TODO: the went a recorded run adds (with the live log)
  DestinationChanged -> pure () -- push reads it from the log
  _ | e.escorting -> pure ()
    | otherwise -> do
        f <- liftIO (atomically (readTVar h.feed))
        send \i -> LiveMsg i (facts e f)
