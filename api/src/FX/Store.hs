{-# LANGUAGE GADTs #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies #-}

-- | Everything dwp-api keeps (live/run_events.py, app_uploads.py,
-- app_exports.py, app_health.py, app_push.py), as one effect. Each operation
-- is one transaction and answers once its change is durable (the apps drop
-- a write from their outbox only then).
--
-- Interpreters: "Store.Memory" (tests, and a server with no disk) and,
-- next, Store.SQLite (one writer thread over WAL, synchronous=FULL, reading
-- the existing events.sqlite as it is).
module FX.Store
  ( Store (..)
  , StateChange (..)
  , acceptEvents
  , stateOf
  , lookupPerson
  , riderOf
  , acceptUpload
  , setGear
  , requestExport
  , storeHealth
  , registerPush
  , sync
  , listPeople
  , uploadGpx
  , applyCommand
  ) where

import API.Types
import Data.Aeson (Value)
import Data.ByteString (ByteString)
import Data.Text (Text)
import Data.Time (UTCTime)
import Effectful (Effect)
import Effectful.TH (makeEffect)

-- | What a bot command changed: each goes back to the bot as a state message.
data StateChange
  = ChangedPerson PersonView
  | ChangedUpload BotUpload
  | ChangedExport BotExport
  deriving stock (Eq, Show)

data Store :: Effect where
  -- | A signed batch from a device: the seq to ack.
  AcceptEvents :: Person -> EventBatch -> UTCTime -> Store m (Either Refusal Int)
  -- | The device's state, for every /app reply.
  StateOf :: Person -> UTCTime -> Store m DeviceState
  LookupPerson :: Person -> Store m (Maybe PersonView)
  -- | The rider a device is linked to.
  RiderOf :: Person -> Store m (Maybe Rider)
  AcceptUpload :: Person -> UploadBody -> UTCTime -> Store m (Either Refusal (UploadView, BotUpload))
  SetGear :: Person -> GearBody -> UTCTime -> Store m (Either Refusal (UploadView, BotUpload))
  RequestExport :: Person -> ExportBody -> UTCTime -> Store m (Either Refusal (ExportView, BotExport))
  StoreHealth :: Person -> [Workout] -> UTCTime -> Store m (Either Refusal Int)
  RegisterPush :: Person -> PushBody -> Store m (Either Refusal PushBody)
  -- | pitrick's sync: events after an id, health extras after a seq, at
  -- most limit of each.
  Sync :: Int -> Int -> Int -> Store m SyncPage
  -- | Devices with events since a time (everyone for Nothing), for !people.
  ListPeople :: Maybe UTCTime -> Store m [PersonView]
  UploadGpx :: Text -> Store m (Maybe ByteString)
  -- | A bot command: its result value and what it changed.
  ApplyCommand :: BotCommand -> UTCTime -> Store m (Either Refusal (Value, [StateChange]))

makeEffect ''Store
