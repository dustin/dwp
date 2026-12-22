-- | The retry loop: an import that failed on our side rather than in the
-- file is tried again on a schedule (API.Uploads' 'retryGap'), until it
-- imports or the tries run out (dwp #84). A try is queued for the bot like
-- any other upload, so the bot is told nothing new; which failures can't
-- work is the bot's to say, and one that's out of tries is left for a
-- person to look at.
module Uploads.Loop
  ( retryTick
  , retryLoop
  ) where

import           API.Bus               (Change (..), changeMessage)
import           Control.Concurrent    (threadDelay)
import           Control.Monad         (forever)
import           Data.Foldable         (for_)
import           Effectful             (Eff, IOE, liftIO, (:>))
import           Effectful.Exception   (trySync)
import           FX.Bus                (Bus, send)
import           FX.Clock              (Clock, now)
import           FX.Logging            (LogFX, logErrorL, logInfoL, tshow)
import           FX.Store              (Store, dropOldGpx, retryUploads)

-- | How often to look for a try that's due. Retries are hours apart, so a
-- minute is close enough and costs one small query.
tickEvery :: Int
tickEvery = 60

-- | Queue what's due for one more try, and tell the bot about each: how
-- many. Imported uploads' GPX past keeping goes too (dwp #123).
retryTick :: (Store :> es, Bus :> es, Clock :> es) => Eff es Int
retryTick = do
  t <- now
  _ <- dropOldGpx t
  due <- retryUploads t
  for_ due (send . changeMessage . UploadChanged)
  pure (length due)

-- | Forever: a tick, then a minute. A failed tick is logged and the next
-- one goes on.
retryLoop :: (Store :> es, Bus :> es, Clock :> es, LogFX :> es, IOE :> es) => Eff es ()
retryLoop = forever do
  trySync retryTick >>= \case
    Right 0 -> pure ()
    Right n -> logInfoL ["requeued ", tshow n, " failed upload", if n == 1 then "" else "s"]
    Left e -> logErrorL ["upload retry failed: ", tshow e]
  liftIO (threadDelay (tickEvery * 1_000_000))