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
import FX.Store (Store, linkedRiders, loadFeed)
import API.Units (timestamp)
import Control.Concurrent (myThreadId, throwTo)
import Control.Exception (finally)
import Data.Time (getCurrentTime)
import Live.Effects (flush, observe)
import System.Exit (ExitCode (..))
import System.Posix.Signals (Handler (..), installHandler, sigTERM)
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
  t <- timestamp <$> getCurrentTime
  -- the feed is in memory; the log is read only here, to rebuild it
  feed <- newFeedHandle =<< runEff (runStoreSQLite db (loadFeed t))
  outbox <- newTQueueIO
  runner db feed outbox (linkedRiders >>= setRiders)
  -- on SIGTERM, stop serving and write what the feed has taken: an ack
  -- means it's in memory
  me <- myThreadId
  _ <- installHandler sigTERM (Catch (throwTo me ExitSuccess)) Nothing
  serveAll cfg token outbox feed (runner db feed outbox) `finally` runner db feed outbox (flush feed)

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
    observers = run (observe say feed)
