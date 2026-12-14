-- | dwp-api's link to the bot over MQTT (net-mqtt): QoS 1 both ways, a
-- persistent session (stable client id, clean session off), state messages
-- out on @dwp/api/<kind>@ from the durable outbox, commands in on
-- @dwp/bot/<kind>@. Reconnects forever; a command is acked once its
-- handler returns, and a message leaves the outbox once the broker acks it.
module Bus.MQTT
  ( runLink
  ) where

import           Bus.Outbox               (Outbox, Outgoing (..), delivered,
                                           waitOutgoing)
import           Control.Concurrent       (threadDelay)
import           Control.Concurrent.Async (withAsync)
import           Control.Exception        (SomeAsyncException, SomeException,
                                           fromException, tryJust)
import           Control.Monad            (forever, void)
import qualified Data.ByteString.Lazy     as LBS
import           Data.Foldable            (for_)
import           Data.Maybe               (fromMaybe)
import           Data.Text                (Text)
import qualified Data.Text                as T
import           Network.MQTT.Client
import           Network.MQTT.Topic       (mkFilter, mkTopic, unTopic)
import           Network.URI              (URI (..))

runLink :: URI -> String -> Outbox -> (Text -> LBS.ByteString -> IO ()) -> (String -> IO ()) -> IO ()
runLink uri cid box onCommand say = forever do
  r <- tryJust sync do
    -- connectURI takes the client id from the URI's fragment, never _connID
    c <- connectURI mqttConfig {_msgCB = SimpleCallback received, _cleanSession = False, _protocol = Protocol311} uri {uriFragment = '#' : cid}
    say ("mqtt: connected to " <> show uri)
    void (subscribe c [(fromMaybe (error "filter") (mkFilter "dwp/bot/+"), subOptions {_subQoS = QoS1})] [])
    withAsync (sender c) \_ -> waitForClient c
  say ("mqtt: link down: " <> either show (const "closed") r)
  threadDelay 5_000_000
  where
    received _ t m _ = onCommand (T.takeWhileEnd (/= '/') (unTopic t)) m
    -- in order, one at a time: publishq returns once the broker has it
    sender c = forever do
      waitOutgoing box >>= \os -> for_ os \o -> do
        for_ (mkTopic o.topic) \t -> publishq c t (LBS.fromStrict o.body) False QoS1 []
        delivered box o

-- | A failure the link reconnects after: anything but an async exception
-- (a cancel at shutdown, a kill), which must stop it.
sync :: SomeException -> Maybe SomeException
sync e = maybe (Just e) (const Nothing) (fromException @SomeAsyncException e)
