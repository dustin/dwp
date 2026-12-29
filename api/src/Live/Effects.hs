-- | The observers of the live feed: one thread
-- drains the edges the batches made and, each tick, finds the conditions
-- true of the state and writes the log behind. The request path never
-- waits on any of it, so an ack means "in memory"; the log follows within
-- a tick.
--
-- The observers: the bot's posts (started, ended, a message, quiet; never
-- for an escort), the went a recorded run adds, and the log (then push
-- looks).
module Live.Effects
  ( observe
  , tick
  , flush
  , pruneEvery
  , refreshCrews
  ) where

import           API.Crews              (CrewRoster (..))
import           API.Bus                (ApiMessage (..), Change (..),
                                         changeMessage)
import           API.Units              (Timestamp, elapsed, timestamp)
import           Control.Concurrent.STM (atomically, flushTQueue, readTQueue,
                                         readTVar, readTVarIO, registerDelay,
                                         stateTVar)
import qualified Control.Concurrent.STM as STM
import           Control.Exception      (SomeException)
import           Control.Monad          (unless, when)
import           Data.Foldable          (for_)
import qualified Data.Map.Strict        as M
import           Data.Time              (NominalDiffTime)
import           Effectful              (Eff, IOE, liftIO, (:>))
import           Effectful.Exception    (throwIO, try, trySync)
import           FX.Bus                 (Bus, send)
import           FX.Clock               (Clock, now)
import           FX.Live                (FeedHandle (..))
import           FX.Logging             (LogFX, logErrorL, tshow)
import           FX.Store               (Store, addWent, crewRosters,
                                         forgetStaleTests, linkedRiders,
                                         pruneLog, writeSession)
import           FX.Wake                (Wake, wakePush)
import           Live.Feed              (Edge (..), EdgeKind (..), Feed (..),
                                         Session (..), crewmatesOf, due, facts,
                                         markWent, prune, take_, untake)

-- | How often the feed and the log forget what's older than they keep.
pruneEvery :: NominalDiffTime
pruneEvery = 600

type Observers es = (Store :> es, Bus :> es, Wake :> es, Clock :> es, IOE :> es)

-- | Observe forever, a tick a second. A tick that fails is logged, and
-- the next one finds what it didn't do: went and the log are found again
-- from the state. A cancel (shutdown) isn't a failure: it stops the loop.
observe :: (Observers es, LogFX :> es) => FeedHandle -> Eff es ()
observe h = timestamp <$> now >>= loop
  where
    loop pruned = trySync (tick h 1 pruned) >>= \case
      Right p -> loop p
      Left e -> logErrorL ["live: observer failed: ", tshow e] >> loop pruned

-- | One turn: wait up to the seconds for an edge, act on every edge
-- queued and on what's due, then write the log (and prune it when
-- 'pruneEvery' has passed since @pruned@). The time it last pruned.
tick :: Observers es => FeedHandle -> Int -> Timestamp -> Eff es Timestamp
tick h secs pruned = do
  waited <- liftIO do
    timeout <- registerDelay (secs * 1_000_000)
    atomically ((pure <$> readTQueue h.edges) `STM.orElse` ([] <$ (readTVar timeout >>= STM.check)))
  rest <- liftIO (atomically (flushTQueue h.edges))
  mapM_ (act h) (waited <> rest)
  t <- timestamp <$> now
  mapM_ (act h) =<< liftIO (atomically (stateTVar h.feed (due t)))
  pruneNow <- if elapsed pruned t >= pruneEvery
    then True <$ (liftIO (atomically (STM.modifyTVar' h.feed (prune t))) >> pruneLog t >> forgetTests h >> refreshCrews h)
    else pure False
  flush h
  pure (if pruneNow then t else pruned)

-- | Forget the test devices nobody has used for a while: the bot hears
-- of each (an open request of one is settled), and the feed stops taking
-- them as their riders.
forgetTests :: (Store :> es, Bus :> es, Clock :> es, IOE :> es) => FeedHandle -> Eff es ()
forgetTests h = do
  gone <- forgetStaleTests =<< now
  unless (null gone) do
    mapM_ (send . changeMessage . DeviceChanged) gone
    rs <- linkedRiders
    liftIO (atomically (STM.modifyTVar' h.feed \f -> f {riders = rs}))

-- | Who shares a crew with whom, read again from the crews: at the start,
-- after an admin changes a crew, and with each prune, for rows written by
-- hand. It says whose messages reach whom ("Live.Feed" 'crewFor').
refreshCrews :: (Store :> es, IOE :> es) => FeedHandle -> Eff es ()
refreshCrews h = do
  cs <- crewmatesOf . map (.riders) <$> crewRosters
  liftIO (atomically (STM.modifyTVar' h.feed \f -> f {crews = cs}))

-- | Write what's pending. A failed write puts back what it took, so the
-- next tick tries it again.
flush :: (Store :> es, Wake :> es, IOE :> es) => FeedHandle -> Eff es ()
flush h = do
  taken <- liftIO (atomically (stateTVar h.feed take_))
  write [(sid, s, p) | (sid, Just s, p) <- taken]
  -- what push sends about may have changed
  unless (null taken) wakePush
  where
    write = \case
      [] -> pure ()
      all_@((_, s, p) : rest) -> try @SomeException (writeSession s p) >>= \case
        Right () -> write rest
        Left e -> do
          liftIO (atomically (STM.modifyTVar' h.feed (untake [(sid, p') | (sid, _, p') <- all_])))
          throwIO e

-- | What an edge sets off.
act :: Observers es => FeedHandle -> Edge -> Eff es ()
act h e = case e.kind of
  WentDue -> do
    -- once per run: the feed marks it, and the log row has it
    f <- liftIO (readTVarIO h.feed)
    for_ (M.lookup e.session f.sessions) \s -> when (s.went == Nothing) do
      ev <- addWent s
      liftIO (atomically (STM.modifyTVar' h.feed (markWent e.session ev)))
  DestinationChanged -> pure () -- push reads it from the log
  _ | e.escorting -> pure ()
    | otherwise -> do
        f <- liftIO (atomically (readTVar h.feed))
        send \i -> LiveMsg i (facts e f)
