-- | The bot's commands (@dwp/bot/<kind>@, live/API.md): each applied to the
-- Store, then answered with the state messages of what it changed and a
-- result for the admin who asked.
module Bus.Commands
  ( handleCommand
  , changeMessage
  ) where

import API.Types
import Data.Aeson qualified as A
import Data.ByteString.Lazy qualified as LBS
import Data.Text (Text)
import Effectful (Eff, (:>))
import FX.Bus (Bus, send)
import FX.Clock (Clock, now)
import FX.Store (StateChange (..), Store, applyCommand)

-- | A command's topic level and body. One that can't be read has no id to
-- answer: Left says why, for the log.
-- TODO: remember the ids done, so a redelivered command isn't applied twice
-- (QoS 1 delivers at least once).
handleCommand :: (Store :> es, Bus :> es, Clock :> es) => Text -> LBS.ByteString -> Eff es (Either String ())
handleCommand kind raw = case A.eitherDecode raw >>= parseCommand kind of
  Left err -> pure (Left err)
  Right c -> do
    t <- now
    applyCommand c t >>= \case
      Left why -> send \i -> ResultMsg i c.id (Left why)
      Right (v, changes) -> do
        mapM_ (send . changeMessage) changes
        send \i -> ResultMsg i c.id (Right v)
    pure (Right ())

changeMessage :: StateChange -> MsgId -> ApiMessage
changeMessage = \case
  ChangedPerson p -> (`PersonMsg` p)
  ChangedUpload u -> (`UploadMsg` u)
  ChangedExport e -> (`ExportMsg` e)
