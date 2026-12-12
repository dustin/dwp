module Main (main) where

import API.Bus (ApiMessage)
import API.Handler (app, backendOnly)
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
import FX.Live (FeedHandle, Live, newFeedHandle, runLiveSTM, setRiders)
import FX.Store (Store, linkedRiders)
import Live.Effects (observe)
import Live.Feed (emptyFeed)
import Network.Wai.Handler.Warp qualified as Warp
import Store.Db (Db)
import Store.SQLite (openStore, runStoreSQLite)
import System.IO (hPutStrLn, stderr)
import Web.Scotty.Trans (defaultOptions, middleware, scottyAppT)

-- | The effects the server runs in.
type Stack = '[Store, Live, Bus, Clock, IOE]

main :: IO ()
main = do
  cfg <- loadConfig
  token <- maybe (pure "") (fmap (T.strip . T.pack) . readFile) cfg.tokenFile
  db <- openStore (T.pack cfg.dbPath)
  -- TODO: rebuild the feed from the live log
  feed <- newFeedHandle emptyFeed
  outbox <- newTQueueIO
  runner db feed outbox (linkedRiders >>= setRiders)
  serveAll cfg token outbox feed (runner db feed outbox)

-- | The interpreters, for real.
runner :: Db -> FeedHandle -> TQueue ApiMessage -> Eff Stack a -> IO a
runner db feed outbox = runEff . runClockIO . runBusQueue outbox . runLiveSTM feed . runStoreSQLite db

-- | Both listeners, the live feed's observers and the bot's link, until
-- one of them stops.
serveAll :: Config -> Text -> TQueue ApiMessage -> FeedHandle -> (forall a. Eff Stack a -> IO a) -> IO ()
serveAll cfg token outbox feed run =
  link `concurrently_` observers `concurrently_` backend `concurrently_` serve cfg.listenHost cfg.listenPort (app token)
  where
    say = hPutStrLn stderr
    serve host port routes = do
      say ("dwp-api on " <> host <> ":" <> show port)
      a <- scottyAppT defaultOptions run routes
      Warp.runSettings (Warp.setHost (fromString host) (Warp.setPort port Warp.defaultSettings)) a
    onCommand kind body = run (handleCommand kind body) >>= either (say . ("mqtt: bad command: " <>)) pure
    link = for_ cfg.mqtt \uri -> runLink uri cfg.mqttClient outbox onCommand say
    backend = for_ cfg.backendListen \(h, p) -> serve h p (middleware backendOnly >> app token)
    observers = run (observe feed)
