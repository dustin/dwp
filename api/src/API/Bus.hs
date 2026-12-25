-- | dwp-api's messages to and from the bot over MQTT.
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

import           API.Admin            (AdminNote)
import           API.Check            (Check)
import           API.Edits            (EditRow)
import           API.Events           (DeviceRow)
import           API.Exports          (ExportRow)
import           API.RunGear          (RunGearRequest)
import           API.GearEdits        (GearRequest)
import           API.Glitches         (GlitchRequest)
import           API.Splits           (SplitRequest)
import           API.Trims            (TrimRequest)
import           API.Types            (Refusal (..))
import           API.Uploads          (UploadRow)
import           Data.Aeson           (Object, ToJSON (..), Value (..), object,
                                       (.=))
import qualified Data.Aeson           as A
import qualified Data.Aeson.KeyMap    as KM
import qualified Data.ByteString.Lazy as LBS
import           Data.Text            (Text)
import           Live.Feed            (LiveFacts)

-- | Every message carries one.
newtype MsgId = MsgId Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (ToJSON)

-- | Something a request or a command changed, that the bot hears about.
data Change
  = DeviceChanged DeviceRow
  | UploadChanged UploadRow
  | ExportChanged ExportRow
  | EditChanged EditRow -- ^ a rider's edit, new or settled (dwp #175)
  deriving stock (Eq, Show)

-- | dwp-api → bot.
data ApiMessage
  = Changed MsgId Change
  | LiveMsg MsgId LiveFacts -- ^ a run started, ended, said something or went quiet
  | TrimMsg MsgId TrimRequest -- ^ a rider wants a run's trim undone or redone (dwp #142)
  | RunGearMsg MsgId RunGearRequest -- ^ a rider changes a run's gear from their site (dwp #97)
  | GlitchMsg MsgId GlitchRequest -- ^ a rider drops a top-speed glitch or puts it back (dwp #112)
  | SplitMsg MsgId SplitRequest -- ^ a rider splits a run in two or joins it back up (dwp #148)
  | GearMsg MsgId GearRequest -- ^ a rider adds, renames or retires gear, or says what it's for (dwp #107)
  | Result MsgId (Maybe Value) (Check Value) -- ^ the command's id, as it sent it
  | HeldMsg MsgId [Value] -- ^ notifications push-off kept from going out, each {title, body, kind, rider, urgent}
  | AdminMsg MsgId AdminNote -- ^ an admin changed something from the app: the bot posts it (and does a link)

-- | The topic's last level.
apiKind :: ApiMessage -> Text
apiKind = \case
  Changed _ (DeviceChanged _) -> "device"
  Changed _ (UploadChanged _) -> "upload"
  Changed _ (ExportChanged _) -> "export"
  Changed _ (EditChanged _) -> "edit"
  LiveMsg {} -> "live"
  TrimMsg {} -> "trim"
  RunGearMsg {} -> "run-gear"
  GlitchMsg {} -> "glitch"
  SplitMsg {} -> "split"
  GearMsg {} -> "gear"
  Result {} -> "result"
  HeldMsg {} -> "push-held"
  AdminMsg {} -> "admin"

changeMessage :: Change -> MsgId -> ApiMessage
changeMessage = flip Changed

instance ToJSON ApiMessage where
  toJSON = \case
    Changed i (DeviceChanged p) -> object ["id" .= i, "device" .= p]
    Changed i (UploadChanged u) -> object ["id" .= i, "upload" .= u]
    Changed i (ExportChanged e) -> object ["id" .= i, "export" .= e]
    Changed i (EditChanged e) -> object ["id" .= i, "edit" .= e]
    LiveMsg i f -> case toJSON f of
      Object o -> Object (KM.insert "id" (toJSON i) o)
      v        -> v
    TrimMsg i t -> object ["id" .= i, "trim" .= t]
    RunGearMsg i g -> object ["id" .= i, "gear" .= g]
    GlitchMsg i g -> object ["id" .= i, "glitch" .= g]
    SplitMsg i s -> object ["id" .= i, "split" .= s]
    GearMsg i g -> object ["id" .= i, "gear" .= g]
    Result i re (Left (Refusal why)) -> object ["id" .= i, "re" .= re, "ok" .= False, "why" .= why]
    Result i re (Right v) -> object ["id" .= i, "re" .= re, "ok" .= True, "value" .= v]
    HeldMsg i held -> object ["id" .= i, "held" .= held]
    AdminMsg i n -> case toJSON n of
      Object o -> Object (KM.insert "id" (toJSON i) o)
      v        -> v

-- | bot → dwp-api: the topic's last level and the body, read as the
-- Python server read it (each command checks its own fields).
data BotCommand = BotCommand {kind :: Text, re :: Maybe Value, body :: Object}
  deriving stock (Eq, Show)

-- | Nothing for a body that isn't a JSON object: there's nothing to answer.
parseCommand :: Text -> LBS.ByteString -> Maybe BotCommand
parseCommand kind raw = case A.decode raw of
  Just (Object o) -> Just BotCommand {kind, re = KM.lookup "id" o, body = o}
  _               -> Nothing
