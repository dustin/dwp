module Main (main) where

import API.Handler (app, backendOnly)
import API.Types (ApiMessage)
import Bus.Commands (handleCommand)
import Bus.MQTT (runLink)
import Config (Config (..), loadConfig)
import Control.Concurrent.Async (concurrently_)
import Control.Concurrent.STM (TQueue, newTQueueIO)
import Data.Foldable (for_)
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as T
import Effectful (Eff, IOE, runEff)
import FX.Bus (Bus, runBusQueue)
import FX.Clock (Clock, runClockIO)
import FX.Feed (Feed, newFeedState, runFeedSTM)
import FX.Store (Store)
import Network.Wai.Handler.Warp qualified as Warp
import Store.Memory (newMem, runStoreMemory)
import System.IO (hPutStrLn, stderr)
import Web.Scotty.Trans (defaultOptions, middleware, scottyAppT)

-- | The effects the server runs in.
type Stack = '[Store, Feed, Bus, Clock, IOE]

main :: IO ()
main = do
  cfg <- loadConfig
  token <- maybe (pure "") (fmap (T.strip . T.pack) . readFile) cfg.tokenFile
  -- TODO: Store.SQLite on cfg.dbPath; the memory store keeps nothing.
  mem <- newMem
  feed <- newFeedState
  outbox <- newTQueueIO
  serveAll cfg token outbox (runEff . runClockIO . runBusQueue outbox . runFeedSTM feed . runStoreMemory mem)

-- | Both listeners and the bot's link, until one of them stops.
serveAll :: Config -> Text -> TQueue ApiMessage -> (forall a. Eff Stack a -> IO a) -> IO ()
serveAll cfg token outbox run =
  link `concurrently_` backend `concurrently_` serve cfg.listenHost cfg.listenPort (app token)
  where
    say = hPutStrLn stderr
    serve host port routes = do
      say ("dwp-api on " <> host <> ":" <> show port)
      a <- scottyAppT defaultOptions run routes
      Warp.runSettings (Warp.setHost (fromString host) (Warp.setPort port Warp.defaultSettings)) a
    onCommand kind body = run (handleCommand kind body) >>= either (say . ("mqtt: bad command: " <>)) pure
    link = for_ cfg.mqtt \uri -> runLink uri cfg.mqttClient outbox onCommand say
    backend = for_ cfg.backendListen \(h, p) -> serve h p (middleware backendOnly >> app token)
