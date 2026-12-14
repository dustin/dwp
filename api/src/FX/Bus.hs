{-# LANGUAGE GADTs           #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies    #-}

-- | Messages to the bot (live/API.md, MQTT). Handlers only say what to send;
-- "Bus.Outbox" keeps it until "Bus.MQTT" has delivered it, and tests collect
-- it.
module FX.Bus
  ( Bus (..)
  , publish
  , send
  , runBusMemory
  ) where

import           API.Bus                    (ApiMessage, MsgId (..))
import           Data.IORef                 (IORef, modifyIORef', readIORef)
import qualified Data.Text                  as T
import           Effectful                  (Eff, Effect, IOE, liftIO, (:>))
import           Effectful.Dispatch.Dynamic (interpret)
import           Effectful.TH               (makeEffect)

data Bus :: Effect where
  Publish :: ApiMessage -> Bus m ()
  NewId :: Bus m MsgId

makeEffect ''Bus

-- | Publish with a fresh message id.
send :: Bus :> es => (MsgId -> ApiMessage) -> Eff es ()
send mk = newId >>= publish . mk

-- | Collected, newest first; ids count up so tests can name them.
runBusMemory :: IOE :> es => IORef [ApiMessage] -> IORef Int -> Eff (Bus : es) a -> Eff es a
runBusMemory sent ids = interpret \_ -> \case
  Publish m -> liftIO (modifyIORef' sent (m :))
  NewId -> liftIO do
    modifyIORef' ids (+ 1)
    MsgId . ("m" <>) . T.pack . show <$> readIORef ids
