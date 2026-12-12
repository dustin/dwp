{-# LANGUAGE DeriveAnyClass #-}

-- | The shapes shared across dwp-api: who a device is, a refusal, and the
-- live feed's points, batches and board (live/API.md). The rest live with
-- what they're about ("API.Events", "API.Uploads", "API.Exports",
-- "API.Health", "API.Push", "API.State", "API.Bus").
module API.Types
  ( -- * Identity
    Device (..)
  , Rider (..)
  , Refusal (..)
    -- * Live
  , Point (..)
  , QuickMessage (..)
  , Destination (..)
  , LiveBatch (..)
  , LiveReply (..)
  , LiveState (..)
  , RiderView (..)
  , Snapshot (..)
  , LiveEdge (..)
  ) where

import API.Units (Latitude, Longitude, Speed, Timestamp)
import Data.Aeson (FromJSON (..), ToJSON (..), withObject, withText, (.:), (.:?))
import Data.Text (Text)
import Data.Text qualified as T
import GHC.Generics (Generic)

-- * Identity

-- | A device: the first 32 hex digits of sha256 of its Ed25519 public key.
-- The Python server, the bot and the database call it a person.
newtype Device = Device Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | A rider's name, as in the dwp database's riders table.
newtype Rider = Rider Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | Why a request was refused: a 400 with @{error}@ on HTTP, @ok: false@ on
-- a bot command's result.
newtype Refusal = Refusal Text
  deriving stock (Eq, Show)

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

-- | A change on the live board the bot posts about.
data LiveEdge
  = Started RiderView
  | EndedRun RiderView
  | WentQuiet RiderView
  | Said RiderView QuickMessage
  deriving stock (Eq, Show)

