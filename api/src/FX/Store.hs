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
  , lookupDevice
  , riderOf
  , acceptUpload
  , setGear
  , requestExport
  , storeHealth
  , registerPush
  , sync
  , listDevices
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
  = ChangedDevice DeviceView
  | ChangedUpload BotUpload
  | ChangedExport BotExport
  deriving stock (Eq, Show)

data Store :: Effect where
  -- | A signed batch from a device: the seq to ack.
  AcceptEvents :: Device -> EventBatch -> UTCTime -> Store m (Either Refusal Int)
  -- | The device's state, for every /app reply.
  StateOf :: Device -> UTCTime -> Store m DeviceState
  LookupDevice :: Device -> Store m (Maybe DeviceView)
  -- | The rider a device is linked to.
  RiderOf :: Device -> Store m (Maybe Rider)
  AcceptUpload :: Device -> UploadBody -> UTCTime -> Store m (Either Refusal (UploadView, BotUpload))
  SetGear :: Device -> GearBody -> UTCTime -> Store m (Either Refusal (UploadView, BotUpload))
  RequestExport :: Device -> ExportBody -> UTCTime -> Store m (Either Refusal (ExportView, BotExport))
  StoreHealth :: Device -> [Workout] -> UTCTime -> Store m (Either Refusal Int)
  RegisterPush :: Device -> PushBody -> Store m (Either Refusal PushBody)
  -- | pitrick's sync: events after an id, health extras after a seq, at
  -- most limit of each.
  Sync :: Int -> Int -> Int -> Store m SyncPage
  -- | Devices with events since a time (everyone for Nothing), for !people.
  ListDevices :: Maybe UTCTime -> Store m [DeviceView]
  UploadGpx :: Text -> Store m (Maybe ByteString)
  -- | A bot command: its result value and what it changed.
  ApplyCommand :: BotCommand -> UTCTime -> Store m (Either Refusal (Value, [StateChange]))

makeEffect ''Store
