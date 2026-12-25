-- | The push sender: when woken, or when
-- the next thing comes due by the clock, it sends what's due to the
-- devices that asked, marks each notice handled, drops tokens the service
-- says are gone, and tells finished exports' devices.
module Push.Loop
  ( Sender
  , pushTick
  , tellExports
  , pushLoop
  ) where

import           API.Exports         (ExportRow (..))
import           API.Push            (Target (..))
import           API.Types           (Device)
import           API.Units           (Timestamp, elapsed, timestamp)
import           Control.Concurrent  (threadDelay)
import           Control.Monad       (forever, when)
import           Data.Foldable       (for_)
import           Data.IORef          (atomicModifyIORef', newIORef)
import qualified Data.Text           as T
import           Effectful           (Eff, IOE, liftIO, (:>))
import           Effectful.Exception (trySync)
import           FX.Clock            (Clock, now)
import           FX.Logging          (LogFX, logErrorL, logInfoL, tshow)
import           FX.Store            (Store, dropDevice, fireArrival,
                                      markPushed, nextPushDue, prunePushed,
                                      pushDevices, pushDue, takeFinishedExports)
import           FX.Wake             (Waker, waitWoken)
import           GHC.Clock           (getMonotonicTime)
import           Live.Feed           (Session (..))
import           Push.Notice
import           Push.Replies        (Outcome (..))

-- | One alert to one device's token. "Gone" drops the device.
type Sender es = Device -> Target -> Alert -> Eff es Outcome

-- | Send what's due at a time. Each notice is marked handled with the
-- devices it reached, whatever the sends did.
pushTick :: (Store :> es, IOE :> es) => Sender es -> Timestamp -> Eff es [(Notice, Int)]
pushTick send t = do
  done <- pushDue t >>= traverse \n -> do
    sent <- if n.skip then pure 0 else deliver n
    markPushed n sent t
    pure (n, sent)
  prunePushed t
  pure done
  where
    deliver n = do
      devices <- filter (wants n) <$> pushDevices
      length . filter (== Delivered) <$> traverse (one n (alert n)) devices
    one n msg d = do
      r <- send d.device d.target msg
      when (r == Gone) $ dropDevice d.device d.target.token
      -- a today-only ask is used, whatever the send did
      case n.about of
        Arriving s mins _ day -> fireArrival d.device s.rider mins day
        _                     -> pure ()
      pure r

-- | Tell each finished export's device, once: how many heard.
tellExports :: (Store :> es, IOE :> es) => Sender es -> Eff es Int
tellExports send = do
  rows <- takeFinishedExports
  length . filter (== Delivered) <$> traverse tell [(e, t) | e <- rows, Just t <- [e.push]]
  where
    tell (e, t) = send e.device t (exportAlert e)

-- | Forever: a tick, then sleep until poked or the next thing is due (at
-- least two seconds apart, so a burst of pokes is one tick). A failed
-- tick is logged and the next one goes on; a cancel (shutdown) stops it.
-- While @off@ says so (the kill switch), nothing is sent: what comes due
-- waits, and goes once it's back on if it isn't old news by then ('late').
pushLoop :: (Store :> es, Clock :> es, LogFX :> es, IOE :> es) => Sender es -> Waker -> IO Bool -> Eff es ()
pushLoop send waker off = do
  wasOff <- liftIO (newIORef False)
  forever do
    began <- liftIO getMonotonicTime
    held <- liftIO off
    before <- liftIO (atomicModifyIORef' wasOff (held,))
    when (held /= before) $
      logErrorL [if held then "push is off: nothing is sent until push-off is removed" else "push is back on"]
    wait <- if held then pure (Just tickEvery) else tick
    liftIO do
      _ <- waitWoken waker wait
      done <- getMonotonicTime
      threadDelay (round (max 0 (began + 2 - done) * 1_000_000))
  where
    -- send what's due; how long until the next thing is
    tick = do
      trySync (timestamp <$> now >>= pushTick send) >>= \case
        Right done -> for_ done \(n, k) -> when (k > 0) $ logInfoL ["push ", n.kind, " ", T.take 8 n.session, " to ", tshow k, " devices"]
        Left e -> logErrorL ["push tick failed: ", tshow e]
      trySync (tellExports send) >>= \case
        Right k -> when (k > 0) $ logInfoL ["push export done"]
        Left e -> logErrorL ["export push failed: ", tshow e]
      t <- timestamp <$> now
      trySync (nextPushDue t) >>= \case
        Right next -> pure (max 0 . elapsed t <$> next)
        Left e -> Just tickEvery <$ logErrorL ["push next due failed: ", tshow e]
