{-# LANGUAGE GADTs #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies #-}

-- | Everything dwp-api keeps, as one effect. Each change is one
-- transaction and answers once it's durable (the apps drop a write from
-- their outbox only then); a refusal leaves nothing behind.
--
-- Where Python checked a request in several steps around the database
-- (an upload's id, then whether the device is linked, then the rest), the
-- operation takes the pure checks' results and refuses in the same order.
--
-- The interpreter is "Store.SQLite", on the Python server's file (tests
-- use an in-memory database).
module FX.Store
  ( Store (..)
  , acceptEvents
  , stateOf
  , deviceInfo
  , riderOf
  , acceptUpload
  , setGear
  , requestExport
  , storeWorkouts
  , registerPush
  , sync
  , listPeople
  , uploadGpx
  , applyCommand
  , resync
  , linkedRiders
  , SyncPage (..)
  ) where

import API.Bus (BotCommand, Change)
import API.Check (Check)
import API.Events (DeviceRow, EventBatch, StoredEvent)
import API.Exports (ExportRow)
import API.Health (WorkoutReq, WorkoutRow)
import API.Push (Registration, Target)
import API.State (DeviceState)
import API.Types (Device, Rider)
import API.Uploads (GearReq, UploadReq, UploadRow)
import Data.Aeson (ToJSON (..), Value, object, (.=))
import Data.ByteString (ByteString)
import Data.Map.Strict (Map)
import Data.Text (Text)
import Data.Time (UTCTime)
import Effectful (Effect)
import Effectful.TH (makeEffect)

-- | GET /backend/sync: events after an id and workouts after a seq, at
-- most @limit@ of each, and every device with a people row.
data SyncPage = SyncPage {events :: [StoredEvent], workouts :: [WorkoutRow], people :: [DeviceRow], limit :: Int}

instance ToJSON SyncPage where
  toJSON p = object ["events" .= p.events, "workouts" .= p.workouts, "people" .= p.people, "limit" .= p.limit]

data Store :: Effect where
  -- | A checked batch: the seq to ack.
  AcceptEvents :: Device -> EventBatch -> UTCTime -> Store m Int
  StateOf :: Device -> UTCTime -> Store m DeviceState
  -- | A device as the bot sees it.
  DeviceInfo :: Device -> Store m (Maybe DeviceRow)
  RiderOf :: Device -> Store m (Maybe Rider)
  -- | An upload's id, and the rest of it as checked.
  AcceptUpload :: Device -> Text -> Check UploadReq -> UTCTime -> Store m (Check UploadRow)
  SetGear :: Device -> GearReq -> Store m (Check UploadRow)
  -- | The push target for the "ready" alert, as checked (none without a token).
  RequestExport :: Device -> Check (Maybe Target) -> UTCTime -> Store m (Check ExportRow)
  -- | The workouts as checked: the ids stored.
  StoreWorkouts :: Device -> Check [WorkoutReq] -> UTCTime -> Store m (Check [Text])
  RegisterPush :: Device -> Registration -> UTCTime -> Store m ()
  -- | Events after an id, workouts after a seq, at most so many of each.
  Sync :: Int -> Int -> Int -> UTCTime -> Store m SyncPage
  -- | Devices heard from or changed since a time (everyone for Nothing).
  ListPeople :: Maybe UTCTime -> UTCTime -> Store m [DeviceRow]
  UploadGpx :: Text -> Store m (Maybe ByteString)
  ApplyCommand :: BotCommand -> UTCTime -> Store m (Check (Value, [Change]))
  -- | Everything still open, for the bot to hear again.
  Resync :: Store m [Change]
  -- | Every linked device's rider, for the live feed.
  LinkedRiders :: Store m (Map Device Rider)

makeEffect ''Store
