{-# LANGUAGE DeriveAnyClass #-}

-- | Every shape on dwp-api's wire (live/API.md): the /app request bodies and
-- replies, the device's 'DeviceState' that rides on every /app reply, the
-- live feed, the /backend pages and the MQTT messages to and from the bot.
--
-- JSON field names are the Haskell field names (NoFieldSelectors keeps names
-- like @id@ and @last@ from clashing with the Prelude; read them with record
-- dot syntax). Where the wire isn't a plain record (a point as an array,
-- @account: {}@ for nobody, the command strings) the instances are by hand.
module API.Types
  ( -- * Identity
    Device (..)
  , Rider (..)
  , Refusal (..)
    -- * Runs
  , RunKey (..)
  , parseRunKey
  , Cmd (..)
  , cmdText
  , Event (..)
  , EventBatch (..)
  , StoredEvent (..)
    -- * The device's state
  , AccountStatus (..)
  , Account (..)
  , Mine (..)
  , UploadState (..)
  , UploadView (..)
  , ExportState (..)
  , ExportView (..)
  , DeviceState (..)
  , emptyState
    -- * /app bodies and replies
  , Replied (..)
  , EventsReply (..)
  , UploadBody (..)
  , GearBody (..)
  , UploadReply (..)
  , ExportBody (..)
  , ExportReply (..)
  , PushBody (..)
  , Workout (..)
  , HealthBody (..)
  , HealthReply (..)
    -- * Live
  , Point (..)
  , QuickMessage (..)
  , Destination (..)
  , LiveBatch (..)
  , LiveReply (..)
  , LiveState (..)
  , RiderView (..)
  , Snapshot (..)
    -- * /backend
  , DeviceView (..)
  , SyncPage (..)
    -- * MQTT
  , MsgId (..)
  , BotUpload (..)
  , BotExport (..)
  , LiveEdge (..)
  , ApiMessage (..)
  , apiKind
  , PeopleAction (..)
  , BotCommand (..)
  , parseCommand
  ) where

import API.Units (Latitude, Longitude, Speed, Timestamp)
import Data.Aeson (FromJSON (..), ToJSON (..), Value, object, withObject, withText, (.:), (.:?), (.=))
import Data.Aeson qualified as A
import Data.Aeson.Types (Pair, Parser, parseEither)
import Data.Char (isAsciiLower, isDigit)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (Day, UTCTime)
import Data.Time.Format.ISO8601 (iso8601ParseM)
import GHC.Generics (Generic)
import Text.Read (readMaybe)

-- * Identity

-- | A device: the first 32 hex digits of sha256 of its Ed25519 public key.
-- The Python server, the bot and the database call it a person.
newtype Device = Device Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | Field names as the Python server, the bot and the database spell them:
-- a device is a @person@ there.
onWire :: A.Options
onWire = A.defaultOptions {A.fieldLabelModifier = \case "device" -> "person"; "vouchedBy" -> "vouched_by"; f -> f}

-- | A rider's name, as in the dwp database's riders table.
newtype Rider = Rider Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | Why a request was refused: a 400 with @{error}@ on HTTP, @ok: false@ on
-- a bot command's result.
newtype Refusal = Refusal Text
  deriving stock (Eq, Show)

-- * Runs

-- | @YYYY-MM-DD/<spot>/HH@: the HST day, the spot and the start hour.
data RunKey = RunKey {day :: Day, spot :: Text, hour :: Int}
  deriving stock (Eq, Ord, Show)

parseRunKey :: Text -> Maybe RunKey
parseRunKey t = case T.splitOn "/" t of
  [d, s, h]
    | T.length h == 2, T.all isDigit h, Just day <- iso8601ParseM (T.unpack d)
    , not (T.null s), T.all (\c -> isAsciiLower c || c == '_') s
    , Just hour <- readMaybe (T.unpack h), hour < 24 -> Just RunKey {day, spot = s, hour}
  _ -> Nothing

instance ToJSON RunKey where
  toJSON r = toJSON (T.pack (show r.day) <> "/" <> r.spot <> "/" <> T.justifyRight 2 '0' (T.pack (show r.hour)))

instance FromJSON RunKey where
  parseJSON = withText "run" \t -> maybe (fail ("bad run " <> show t)) pure (parseRunKey t)

-- | What a device may say about a run. The outcomes (went, didnt-go,
-- clear-outcome) are the server's now: they're acked and dropped.
data Cmd = Going | NotGoing | Rate | ClearRate | Ignored Text
  deriving stock (Eq, Show)

cmdText :: Cmd -> Text
cmdText = \case
  Going -> "going"
  NotGoing -> "not-going"
  Rate -> "rate"
  ClearRate -> "clear-rate"
  Ignored t -> t

instance ToJSON Cmd where toJSON = toJSON . cmdText

instance FromJSON Cmd where
  parseJSON = withText "cmd" \case
    "going" -> pure Going
    "not-going" -> pure NotGoing
    "rate" -> pure Rate
    "clear-rate" -> pure ClearRate
    t | t `elem` ["went", "didnt-go", "clear-outcome"] -> pure (Ignored t)
      | otherwise -> fail ("bad cmd " <> show t)

-- | One event in a signed batch. @at@ (HH:MM) is for going, @score@ (0-10)
-- for rate; "API.Rules" checks them.
data Event = Event
  { seq :: Int
  , ts :: UTCTime
  , cmd :: Cmd
  , run :: RunKey
  , at :: Maybe Text
  , score :: Maybe Int
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | POST /app/events. No events is the plain refresh: the reply's state.
data EventBatch = EventBatch
  { key :: Text
  , events :: [Event]
  , claim :: Maybe Text
  , devices :: Maybe [Device]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

instance FromJSON EventBatch where
  parseJSON = withObject "batch" \o ->
    EventBatch <$> o .: "key" <*> o .: "events" <*> o .:? "claim" <*> o .:? "devices"

-- | An event as the log keeps it, for the sync.
data StoredEvent = StoredEvent
  { id :: Int
  , device :: Device
  , seq :: Int
  , ts :: UTCTime
  , received :: UTCTime
  , cmd :: Cmd
  , run :: RunKey
  , at :: Maybe Text
  , score :: Maybe Int
  }
  deriving stock (Eq, Show, Generic)

instance FromJSON StoredEvent where
  parseJSON = A.genericParseJSON onWire

instance ToJSON StoredEvent where
  toJSON = A.genericToJSON onWire

-- * The device's state

data AccountStatus = Pending | Linked | Refused | Expired
  deriving stock (Eq, Show)

instance ToJSON AccountStatus where
  toJSON = toJSON @Text . \case
    Pending -> "pending"
    Linked -> "linked"
    Refused -> "refused"
    Expired -> "expired"

instance FromJSON AccountStatus where
  parseJSON = withText "status" \case
    "pending" -> pure Pending
    "linked" -> pure Linked
    "refused" -> pure Refused
    "expired" -> pure Expired
    t -> fail ("bad status " <> show t)

data Account = Account {name :: Text, status :: AccountStatus, why :: Maybe Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | The latest a rider's devices said about a run, per kind (plan, outcome,
-- rating), today and yesterday.
data Mine = Mine {run :: RunKey, cmd :: Text, at :: Maybe Text, score :: Maybe Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data UploadState = Queued | Importing | Done | Failed
  deriving stock (Eq, Show, Enum, Bounded)

instance ToJSON UploadState where
  toJSON = toJSON @Text . \case
    Queued -> "queued"
    Importing -> "importing"
    Done -> "done"
    Failed -> "failed"

instance FromJSON UploadState where
  parseJSON = withText "state" \t ->
    maybe (fail ("bad upload state " <> show t)) pure (lookup t [(T.toLower (T.pack (show s)), s) | s <- [minBound ..]])

-- | What a device sees of an upload.
data UploadView = UploadView
  { id :: Text
  , state :: UploadState
  , received :: UTCTime
  , finished :: Maybe UTCTime
  , report :: Maybe Value
  , foil :: Maybe Text
  , board :: Maybe Text
  , gearPending :: Bool
  , gearError :: Maybe Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data ExportState = ExQueued | ExBuilding | ExDone | ExExpired | ExFailed
  deriving stock (Eq, Show, Enum, Bounded)

instance ToJSON ExportState where
  toJSON = toJSON . T.toLower . T.drop 2 . T.pack . show

instance FromJSON ExportState where
  parseJSON = withText "state" \t ->
    maybe (fail ("bad export state " <> show t)) pure (lookup t [(T.toLower (T.drop 2 (T.pack (show s))), s) | s <- [minBound ..]])

-- | A rider's latest data export. Times are epoch seconds, as the apps keep them.
data ExportView = ExportView
  { id :: Text
  , state :: ExportState
  , requested :: Timestamp
  , finished :: Maybe Timestamp
  , url :: Maybe Text
  , expires :: Maybe Timestamp
  , runs :: Maybe Int
  , size :: Maybe Int
  , why :: Maybe Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | The device's whole view of itself, on every /app reply: the apps never
-- ask for status separately. @account@ is @{}@ for a device that never
-- claimed a name.
data DeviceState = DeviceState
  { account :: Maybe Account
  , mine :: [Mine]
  , uploads :: [UploadView]
  , export :: Maybe ExportView
  }
  deriving stock (Eq, Show)

emptyState :: DeviceState
emptyState = DeviceState Nothing [] [] Nothing

instance ToJSON DeviceState where
  toJSON s = object
    [ "account" .= maybe (object []) toJSON s.account
    , "mine" .= s.mine
    , "uploads" .= s.uploads
    , "export" .= s.export
    ]

instance FromJSON DeviceState where
  parseJSON = withObject "state" \o -> do
    acct <- o .: "account"
    account <- if acct == object [] then pure Nothing else Just <$> parseJSON acct
    DeviceState account <$> o .: "mine" <*> o .: "uploads" <*> o .:? "export"

-- * /app bodies and replies

-- | Anything an /app route answers, with the device's state added.
data Replied a = Replied a DeviceState

instance ToJSON a => ToJSON (Replied a) where
  toJSON (Replied a s) = case toJSON a of
    A.Object o -> A.Object (o <> objectOf ["state" .= s])
    v -> object ["value" .= v, "state" .= s]
    where objectOf kvs = case object kvs of A.Object o -> o; _ -> mempty

newtype EventsReply = EventsReply {acked :: Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | POST /app/uploads (linked): a run's GPX, base64.
data UploadBody = UploadBody
  { key :: Text
  , id :: Text
  , name :: Text
  , foil :: Text
  , board :: Maybe Text
  , source :: Maybe Text
  , gpx :: Text
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | POST /app/uploads/gear (linked).
data GearBody = GearBody {key :: Text, id :: Text, foil :: Text, board :: Maybe Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | Under @upload@: its own @state@ would clash with the device's.
newtype UploadReply = UploadReply {upload :: UploadView}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | POST /app/exports (linked), with a push target for the "ready" alert.
data ExportBody = ExportBody {key :: Text, platform :: Maybe Text, app :: Maybe Text, token :: Maybe Text}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

newtype ExportReply = ExportReply {export :: ExportView}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | POST /app/push: where and what to alert this device about (app_push.py).
data PushBody = PushBody
  { key :: Text
  , platform :: Text
  , app :: Text
  , token :: Text
  , riders :: Maybe [Rider]
  , started :: Bool
  , ended :: Bool
  , messages :: Bool
  , help :: Bool
  , replays :: Bool
  , guests :: Bool
  , arriving :: [Value]
  , going :: Bool
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | One workout's health extras (app_health.py): what GPX doesn't carry.
data Workout = Workout {id :: Text, start :: UTCTime, end :: UTCTime, source :: Text, extras :: Value}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data HealthBody = HealthBody {key :: Text, workouts :: [Workout]}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

newtype HealthReply = HealthReply {stored :: Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- * Live

-- | A live point: epoch seconds, degrees, m/s, bpm. An object coming in, an
-- array @[t, lat, lon, spd, hr]@ going out in the feed (smaller).
data Point = Point {t :: Timestamp, lat :: Latitude, lon :: Longitude, spd :: Maybe Speed, hr :: Maybe Int}
  deriving stock (Eq, Show)

instance FromJSON Point where
  parseJSON = withObject "point" \o -> Point <$> o .: "t" <*> o .: "lat" <*> o .: "lon" <*> o .:? "spd" <*> o .:? "hr"

instance ToJSON Point where
  toJSON p = toJSON (toJSON p.t, toJSON p.lat, toJSON p.lon, toJSON p.spd, toJSON p.hr)

data QuickMessage = QuickMessage {id :: Text, t :: Timestamp, text :: Text, urgent :: Bool}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

data Destination = Destination {name :: Text, lat :: Latitude, lon :: Longitude}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | POST /app/live: the points since the server's @last@, every 10 s.
data LiveBatch = LiveBatch
  { key :: Text
  , session :: Text
  , spot :: Maybe Text
  , started :: Timestamp
  , points :: [Point]
  , messages :: [QuickMessage]
  , foil :: Maybe Text
  , board :: Maybe Text
  , destination :: Maybe Destination
  , near :: Maybe Timestamp -- ^ riders near me, points after this
  , ended :: Bool
  }
  deriving stock (Eq, Show)

instance FromJSON LiveBatch where
  parseJSON = withObject "live batch" \o ->
    LiveBatch
      <$> o .: "key" <*> o .: "session" <*> o .:? "spot" <*> o .: "started" <*> o .: "points"
      <*> (concat <$> o .:? "messages") <*> o .:? "foil" <*> o .:? "board" <*> o .:? "destination"
      <*> o .:? "near" <*> (or <$> o .:? "ended")

data LiveReply = LiveReply {last :: Timestamp, messages :: Maybe [Text], near :: Maybe Snapshot}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

data LiveState = Live | Ended | Quiet
  deriving stock (Eq, Show)

instance ToJSON LiveState where
  toJSON = toJSON . T.toLower . T.pack . show

instance FromJSON LiveState where
  parseJSON = withText "state" \case
    "live" -> pure Live
    "ended" -> pure Ended
    "quiet" -> pure Quiet
    t -> fail ("bad live state " <> show t)

-- | One rider on the live board.
data RiderView = RiderView
  { rider :: Rider
  , session :: Text
  , spot :: Maybe Text
  , started :: Timestamp
  , last :: Timestamp
  , state :: LiveState
  , foil :: Maybe Text
  , board :: Maybe Text
  , destination :: Maybe Destination
  , message :: Maybe QuickMessage
  , points :: [Point]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- | GET /public/live: from memory, never the disk. @seq@ moves on with
-- every change, for the stream.
data Snapshot = Snapshot {now :: Timestamp, seq :: Int, riders :: [RiderView]}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- * /backend

-- | A device as the bot and the sync see it.
data DeviceView = DeviceView
  { device :: Device
  , rider :: Maybe Rider
  , claim :: Maybe Text
  , claimed :: Maybe UTCTime
  , refused :: Maybe Text
  , hidden :: Bool
  , note :: Maybe Text
  , changed :: Maybe UTCTime
  , vouchedBy :: Maybe Device
  , n :: Int
  , last :: Maybe UTCTime
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON DeviceView where
  toJSON = A.genericToJSON onWire

-- | GET /backend/sync?events=N&health=M&limit=L.
data SyncPage = SyncPage {events :: [StoredEvent], workouts :: [Value], people :: [DeviceView], limit :: Int}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- * MQTT

-- | Every message carries one; a receiver treats a repeat as done.
newtype MsgId = MsgId Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | An upload as the bot needs it to import.
data BotUpload = BotUpload
  { id :: Text
  , device :: Device
  , rider :: Maybe Rider
  , name :: Text
  , foil :: Text
  , board :: Maybe Text
  , state :: UploadState
  , taken :: Maybe UTCTime
  , report :: Maybe Value
  , seq :: Int
  , done :: Int
  , run :: Maybe Text
  }
  deriving stock (Eq, Show, Generic)

instance ToJSON BotUpload where
  toJSON = A.genericToJSON onWire

data BotExport = BotExport {id :: Text, rider :: Rider, state :: ExportState, requested :: Timestamp, taken :: Maybe Timestamp}
  deriving stock (Eq, Show, Generic)
  deriving anyclass (ToJSON)

-- | A change on the live board the bot posts about.
data LiveEdge
  = Started RiderView
  | EndedRun RiderView
  | WentQuiet RiderView
  | Said RiderView QuickMessage
  deriving stock (Eq, Show)

-- | dwp-api → bot, on @dwp/api/<kind>@: state messages, each the whole item
-- as it stands now, so a repeat or a late one settles the same way.
data ApiMessage
  = DeviceMsg MsgId DeviceView
  | UploadMsg MsgId BotUpload
  | ExportMsg MsgId BotExport
  | LiveMsg MsgId LiveEdge
  | ResultMsg MsgId MsgId (Either Refusal Value)
  deriving stock (Eq, Show)

apiKind :: ApiMessage -> Text
apiKind = \case
  DeviceMsg {} -> "person"
  UploadMsg {} -> "upload"
  ExportMsg {} -> "export"
  LiveMsg {} -> "live"
  ResultMsg {} -> "result"

instance ToJSON ApiMessage where
  toJSON = \case
    DeviceMsg i p -> object ["id" .= i, "person" .= p]
    UploadMsg i u -> object ["id" .= i, "upload" .= u]
    ExportMsg i e -> object ["id" .= i, "export" .= e]
    LiveMsg i e -> object (("id" .= i) : edge e)
    ResultMsg i re (Left (Refusal why)) -> object ["id" .= i, "re" .= re, "ok" .= False, "why" .= why]
    ResultMsg i re (Right v) -> object ["id" .= i, "re" .= re, "ok" .= True, "value" .= v]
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

data PeopleAction = Link | Unlink | Hide | Unhide | Refuse
  deriving stock (Eq, Show, Enum, Bounded)

-- | bot → dwp-api, on @dwp/bot/<kind>@: each answered with a 'ResultMsg'
-- and, when it changed something, the item's new state message.
data BotCommand
  = People {id :: MsgId, device :: Text, action :: PeopleAction, rider :: Maybe Rider, note :: Maybe Text}
  | MoveUpload {id :: MsgId, upload :: Text, to :: UploadState, report :: Maybe Value}
  | Geared {id :: MsgId, upload :: Text, gear :: Int, why :: Maybe Text}
  | MoveExport {id :: MsgId, export :: Text, toExport :: ExportState, url :: Maybe Text, expires :: Maybe Timestamp, runs :: Maybe Int, size :: Maybe Int, why :: Maybe Text}
  deriving stock (Eq, Show)

-- | A command from its topic's last level and its body.
parseCommand :: Text -> Value -> Either String BotCommand
parseCommand kind = parseEither \v -> case kind of
  "people" -> flip (withObject "people") v \o ->
    People <$> o .: "id" <*> o .: "person" <*> (o .: "action" >>= action) <*> o .:? "rider" <*> o .:? "note"
  "upload" -> flip (withObject "upload") v \o -> do
    o .:? "gear" >>= \case
      Just g -> Geared <$> o .: "id" <*> o .: "upload" <*> pure g <*> o .:? "why"
      Nothing -> MoveUpload <$> o .: "id" <*> o .: "upload" <*> o .: "state" <*> o .:? "report"
  "export" -> flip (withObject "export") v \o ->
    MoveExport <$> o .: "id" <*> o .: "export" <*> o .: "state" <*> o .:? "url" <*> o .:? "expires"
      <*> o .:? "runs" <*> o .:? "size" <*> o .:? "why"
  _ -> fail ("no such command " <> T.unpack kind)
  where
    action :: Text -> Parser PeopleAction
    action t = maybe (fail ("bad action " <> show t)) pure (lookup t [(T.toLower (T.pack (show a)), a) | a <- [minBound ..]])
