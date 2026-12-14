-- | The bot's commands (@dwp/bot/<kind>@, live/API.md): each applied to the
-- store, then answered with the state messages of what it changed and a
-- result for the admin who asked.
--
-- A command delivered twice (QoS 1 is at least once) is applied twice, as
-- the Python server did: each is safe to repeat (a move already made is
-- refused, a devices change sets the same thing again).
module Bus.Commands
  ( handleCommand
  , resend
  ) where

import           API.Bus              (ApiMessage (..), BotCommand (..),
                                       changeMessage, parseCommand)
import           Control.Monad        (when)
import qualified Data.ByteString.Lazy as LBS
import           Data.Text            (Text)
import           Effectful            (Eff, (:>))
import           FX.Bus               (Bus, send)
import           FX.Clock             (Clock, now)
import           FX.Live              (Live, setRiders)
import           FX.Store             (Store, applyCommand, linkedRiders,
                                       resync)
import           FX.Wake              (Wake, wakePush)

-- | A command's topic level and body. A body that isn't a JSON object has
-- no id to answer: Left says so, for the log.
handleCommand :: (Store :> es, Live :> es, Bus :> es, Wake :> es, Clock :> es) => Text -> LBS.ByteString -> Eff es (Either String ())
handleCommand kind raw = case parseCommand kind raw of
  Nothing -> pure (Left "not a JSON object")
  Just c -> do
    t <- now
    applyCommand c t >>= \case
      Left why -> send \i -> Result i c.re (Left why)
      Right (v, changes) -> do
        mapM_ (send . changeMessage) changes
        send \i -> Result i c.re (Right v)
        -- a link or unlink: the live feed's riders follow
        when (c.kind == "devices") $ linkedRiders >>= setRiders
        -- an export done or failed: push tells its device
        when (c.kind == "export") wakePush
    pure (Right ())

-- | Everything still open, to the bot again: at startup, since what was
-- sent before a crash may never have reached the outbox.
resend :: (Store :> es, Bus :> es) => Eff es ()
resend = resync >>= mapM_ (send . changeMessage)
