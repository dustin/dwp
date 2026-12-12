-- | dwp-api's link to the bot over MQTT (net-mqtt): QoS 1 both ways, a
-- persistent session (stable client id, clean session off), state messages
-- out on @dwp/api/<kind>@, commands in on @dwp/bot/<kind>@. Reconnects
-- forever; a command is acked once its handler returns.
--
-- TODO: a durable outbox (the Store), so a message survives a restart
-- between the handler and the broker's PUBACK, as live/mqtt_link.py's does;
-- and the resync at startup of everything still open.
module Bus.MQTT
  ( runLink
  , topicFor
  ) where

import API.Types (ApiMessage, apiKind)
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (withAsync)
import Control.Concurrent.STM (TQueue, atomically, readTQueue)
import Control.Exception (SomeException, try)
import Control.Monad (forever, void)
import Data.Aeson qualified as A
import Data.ByteString.Lazy qualified as LBS
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Network.MQTT.Client
import Network.MQTT.Topic (mkFilter, mkTopic, unTopic)
import Network.URI (URI)

topicFor :: ApiMessage -> Text
topicFor m = "dwp/api/" <> apiKind m

runLink :: URI -> String -> TQueue ApiMessage -> (Text -> LBS.ByteString -> IO ()) -> (String -> IO ()) -> IO ()
runLink uri cid outbox onCommand say = forever do
  r <- try @SomeException do
    c <- connectURI mqttConfig {_msgCB = SimpleCallback received, _cleanSession = False, _connID = cid, _protocol = Protocol311} uri
    say ("mqtt: connected to " <> show uri)
    void (subscribe c [(fromMaybe (error "filter") (mkFilter "dwp/bot/+"), subOptions {_subQoS = QoS1})] [])
    withAsync (sender c) \_ -> waitForClient c
  say ("mqtt: link down: " <> either show (const "closed") r)
  threadDelay 5_000_000
  where
    received _ t m _ = onCommand (T.takeWhileEnd (/= '/') (unTopic t)) m
    sender c = forever do
      m <- atomically (readTQueue outbox)
      publishq c (topicOf m) (A.encode m) False QoS1 []
    topicOf m = fromMaybe (error "topic") (mkTopic (topicFor m))
