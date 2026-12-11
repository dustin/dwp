{-# LANGUAGE GADTs #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies #-}

-- | Messages to the bot (live/API.md, MQTT). Handlers only say what to send;
-- "Bus.MQTT" delivers it (QoS 1, from a durable outbox), and tests collect
-- it.
module FX.Bus
  ( Bus (..)
  , publish
  , send
  , runBusQueue
  , runBusMemory
  ) where

import API.Types (ApiMessage, MsgId (..))
import Control.Concurrent.STM (TQueue, atomically, writeTQueue)
import Data.IORef (IORef, modifyIORef', readIORef)
import Data.Text qualified as T
import Data.UUID qualified as UUID
import Data.UUID.V4 qualified as UUID4
import Effectful (Eff, Effect, IOE, liftIO, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import Effectful.TH (makeEffect)

data Bus :: Effect where
  Publish :: ApiMessage -> Bus m ()
  NewId :: Bus m MsgId

makeEffect ''Bus

-- | Publish with a fresh message id.
send :: Bus :> es => (MsgId -> ApiMessage) -> Eff es ()
send mk = newId >>= publish . mk

-- | Into the queue the MQTT link drains.
runBusQueue :: IOE :> es => TQueue ApiMessage -> Eff (Bus : es) a -> Eff es a
runBusQueue q = interpret \_ -> \case
  Publish m -> liftIO (atomically (writeTQueue q m))
  NewId -> liftIO (MsgId . UUID.toText <$> UUID4.nextRandom)

-- | Collected, newest first; ids count up so tests can name them.
runBusMemory :: IOE :> es => IORef [ApiMessage] -> IORef Int -> Eff (Bus : es) a -> Eff es a
runBusMemory sent ids = interpret \_ -> \case
  Publish m -> liftIO (modifyIORef' sent (m :))
  NewId -> liftIO do
    modifyIORef' ids (+ 1)
    MsgId . ("m" <>) . T.pack . show <$> readIORef ids
