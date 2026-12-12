-- | dwp-api's messages to and from the bot over MQTT (live/api_bus.py).
--
-- dwp-api tells the bot about everything it acts on as state messages on
-- @dwp/api/<kind>@, each the whole item as it now stands, so the bot never
-- asks and a repeat or a late one settles the same way. The bot sends
-- commands on @dwp/bot/<kind>@, each answered with a @result@ and, when it
-- changed something, the item's new state message.
module API.Bus
  ( MsgId (..)
  , Change (..)
  , ApiMessage (..)
  , apiKind
  , changeMessage
  , BotCommand (..)
  , parseCommand
  ) where

import API.Check (Check)
import API.Events (DeviceRow)
import API.Exports (ExportRow)
import API.Types (LiveEdge (..), Refusal (..), RiderView (..))
import API.Uploads (UploadRow)
import Data.Aeson (Object, ToJSON (..), Value (..), object, (.=))
import Data.Aeson qualified as A
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Pair)
import Data.ByteString.Lazy qualified as LBS
import Data.Text (Text)

-- | Every message carries one.
newtype MsgId = MsgId Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (ToJSON)

-- | Something a request or a command changed, that the bot hears about.
data Change
  = DeviceChanged DeviceRow
  | UploadChanged UploadRow
  | ExportChanged ExportRow
  deriving stock (Eq, Show)

-- | dwp-api → bot.
data ApiMessage
  = Changed MsgId Change
  | LiveMsg MsgId LiveEdge
  | Result MsgId (Maybe Value) (Check Value) -- ^ the command's id, as it sent it
  deriving stock (Eq, Show)

-- | The topic's last level.
apiKind :: ApiMessage -> Text
apiKind = \case
  Changed _ (DeviceChanged _) -> "person"
  Changed _ (UploadChanged _) -> "upload"
  Changed _ (ExportChanged _) -> "export"
  LiveMsg {} -> "live"
  Result {} -> "result"

changeMessage :: Change -> MsgId -> ApiMessage
changeMessage = flip Changed

instance ToJSON ApiMessage where
  toJSON = \case
    Changed i (DeviceChanged p) -> object ["id" .= i, "person" .= p]
    Changed i (UploadChanged u) -> object ["id" .= i, "upload" .= u]
    Changed i (ExportChanged e) -> object ["id" .= i, "export" .= e]
    LiveMsg i e -> object (("id" .= i) : edge e)
    Result i re (Left (Refusal why)) -> object ["id" .= i, "re" .= re, "ok" .= False, "why" .= why]
    Result i re (Right v) -> object ["id" .= i, "re" .= re, "ok" .= True, "value" .= v]
    where
      edge = \case
        Started r -> ride "started" r
        EndedRun r -> ride "ended" r
        WentQuiet r -> ride "quiet" r
        Said r m -> ("message" .= m) : ride "message" r
      ride :: Text -> RiderView -> [Pair]
      ride ev r =
        [ "event" .= ev, "session" .= r.session, "rider" .= r.rider, "spot" .= r.spot
        , "started" .= r.started, "last" .= r.last ]

-- | bot → dwp-api: the topic's last level and the body, read as the
-- Python server read it (each command checks its own fields).
data BotCommand = BotCommand {kind :: Text, re :: Maybe Value, body :: Object}
  deriving stock (Eq, Show)

-- | Nothing for a body that isn't a JSON object: there's nothing to answer.
parseCommand :: Text -> LBS.ByteString -> Maybe BotCommand
parseCommand kind raw = case A.decode raw of
  Just (Object o) -> Just BotCommand {kind, re = KM.lookup "id" o, body = o}
  _ -> Nothing
