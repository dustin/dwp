-- | The push sender: when woken, or when
-- the next thing comes due by the clock, it sends what's due to the
-- devices that asked, marks each notice handled, drops tokens the service
-- says are gone, and tells finished exports' devices.
module Push.Loop
  ( Sender
  , pushTick
  , holdTick
  , tellExports
  , pushLoop
  ) where

import           API.Exports         (ExportRow (..))
import           API.Push            (Target (..))
import           API.Types           (Device)
import           API.Units           (Timestamp, elapsed, timestamp)
import           Control.Concurrent  (threadDelay)
import           Control.Monad       (forever, unless, when)
import           Data.Foldable       (for_)
import           Data.IORef          (atomicModifyIORef', newIORef)
import           Data.Aeson          (Value (..))
import qualified Data.Aeson.KeyMap   as KM
import           Data.Maybe          (isNothing)
import           Data.Text           (Text)
import qualified Data.Text           as T
import           Effectful           (Eff, IOE, liftIO, (:>))
import           Effectful.Exception (trySync)
import           API.Bus             (ApiMessage (..))
import           FX.Bus              (Bus)
import qualified FX.Bus              as Bus
import           FX.Clock            (Clock, now)
import           FX.Logging          (LogFX, logErrorL, logInfoL, tshow)
import           FX.Store            (Store, dropDevice, fireArrival,
                                      markPushed, nextPushDue, prunePushed,
                                      pushDevices, pushDue, pushSwitch,
                                      takeFinishedExports)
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
      devices <- filter (wants n) <$> pushDevices t
      length . filter (== Delivered) <$> traverse (one n (alert n)) devices
    one n msg d = do
      r <- send d.device d.target msg
      when (r == Gone) $ dropDevice d.device d.target.token
      -- a today-only ask is used, whatever the send did
      case n.about of
        Arriving s mins _ day -> fireArrival d.device s.rider mins day
        _                     -> pure ()
      pure r

-- | Push is off (the kill switch): mark what's due handled and send
-- nothing, so nothing piles up to go out later. The notices that would
-- have gone out, as they'd have read, and to how many devices (0 too:
-- what was eaten is all listed, so a missing post never needs explaining).
holdTick :: (Store :> es, IOE :> es) => Timestamp -> Eff es [(Alert, Int)]
holdTick t = do
  due <- pushDue t
  devices <- pushDevices t
  for_ due \n -> markPushed n 0 t
  pure [(alert n, reach devices n) | n <- due, not n.skip]

-- | How many devices a notice would go to.
reach :: [PushDevice] -> Notice -> Int
reach devices n = length (filter (wants n) devices)

-- | Of what a tick handled, the messages the rules held back (the same
-- message again, or over a rider's limit) that someone would have got;
-- a replay's are never sent, so they're left out.
heldBack :: [PushDevice] -> [(Notice, Int)] -> [(Alert, Int)]
heldBack devices done =
  [(alert n, k) | (n, _) <- done, n.skip, Said s _ _ <- [n.about], isNothing s.replay, let k = reach devices n, k > 0]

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
-- While it's off (the bot's !push off, or @off@: the push-off file), nothing is sent: what comes due is
-- marked handled ('holdTick') and listed for the bot to post, so it can be
-- seen, and nothing piles up for when it's back on.
pushLoop :: (Store :> es, Bus :> es, Clock :> es, LogFX :> es, IOE :> es) => Sender es -> Waker -> IO Bool -> Eff es ()
pushLoop send waker off = do
  wasOff <- liftIO (newIORef False)
  forever do
    began <- liftIO getMonotonicTime
    switched <- trySync (timestamp <$> now >>= pushSwitch Nothing) >>= \case
      Right (o, _) -> pure o
      Left e -> False <$ logErrorL ["push switch unreadable: ", tshow e]
    file <- liftIO off
    let held = switched || file
    before <- liftIO (atomicModifyIORef' wasOff (held,))
    when (held /= before) $
      logErrorL [if held then "push is off (!push off, or the push-off file): nothing is sent" else "push is back on"]
    wait <- if held then hold else tick
    liftIO do
      _ <- waitWoken waker wait
      done <- getMonotonicTime
      threadDelay (round (max 0 (began + 2 - done) * 1_000_000))
  where
    -- eat what's due, and tell the bot what it was
    hold = do
      trySync (timestamp <$> now >>= holdTick) >>= \case
        Right [] -> pure ()
        Right eaten -> do
          logErrorL ["push is off: held ", tshow (length eaten), " notifications"]
          Bus.send \i -> HeldMsg i (map (heldJson "off") eaten)
        Left e -> logErrorL ["push hold failed: ", tshow e]
      pure (Just tickEvery)
    -- send what's due; how long until the next thing is
    tick = do
      trySync (timestamp <$> now >>= pushTick send) >>= \case
        Right done -> do
          for_ done \(n, k) -> when (k > 0) $ logInfoL ["push ", n.kind, " ", T.take 8 n.session, " to ", tshow k, " devices"]
          when (any (\(n, _) -> n.skip) done) do
            held <- timestamp <$> now
            back <- heldBack <$> pushDevices held <*> pure done
            unless (null back) $ Bus.send \i -> HeldMsg i (map (heldJson "held") back)
        Left e -> logErrorL ["push tick failed: ", tshow e]
      trySync (tellExports send) >>= \case
        Right k -> when (k > 0) $ logInfoL ["push export done"]
        Left e -> logErrorL ["export push failed: ", tshow e]
      t <- timestamp <$> now
      trySync (nextPushDue t) >>= \case
        Right next -> pure (max 0 . elapsed t <$> next)
        Left e -> Just tickEvery <$ logErrorL ["push next due failed: ", tshow e]

-- | What the bot posts of a held notification: why ("off": push is off;
-- "held": the rules kept it back) and how many devices it would have reached.
heldJson :: Text -> (Alert, Int) -> Value
heldJson why (a, k) = Object (KM.insert "why" (String why) (KM.insert "devices" (Number (fromIntegral k))
  (KM.insert "title" (String a.title) (KM.insert "body" (String a.body) (KM.insert "urgent" (Bool a.urgent) a.data_)))))
