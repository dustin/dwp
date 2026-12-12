module Main (main) where

import API.Handler (app, backendOnly)
import API.Limit (newLimiter, rateLimit)
import API.Stream (liveStream, newStreams, streamLimits)
import Bus.Commands (handleCommand, resend)
import Bus.MQTT (runLink)
import Bus.Outbox (Outbox, newOutbox, runBusOutbox)
import Config (Config (..), loadConfig)
import Control.Concurrent.Async (concurrently_)
import Data.Foldable (for_)
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as T
import Effectful (Eff, IOE, runEff)
import FX.Bus (Bus)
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
import Web.Scotty.Trans (defaultOptions, scottyAppT)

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
  outbox <- newOutbox db
  runner db feed outbox (linkedRiders >>= setRiders >> resend)
  -- on SIGTERM, stop serving and write what the feed has taken: an ack
  -- means it's in memory
  me <- myThreadId
  _ <- installHandler sigTERM (Catch (throwTo me ExitSuccess)) Nothing
  serveAll cfg token outbox feed (runner db feed outbox) `finally` runner db feed outbox (flush feed)

-- | The interpreters, for real.
runner :: Db -> FeedHandle -> Outbox -> Eff Stack a -> IO a
runner db feed outbox = runEff . runClockIO . runBusOutbox outbox . runLiveSTM feed . runStoreSQLite db

-- | Both listeners (the public one rate limited, with the live stream), the live feed's observers and the bot's link, until
-- one of them stops.
serveAll :: Config -> Text -> Outbox -> FeedHandle -> (forall a. Eff Stack a -> IO a) -> IO ()
serveAll cfg token outbox feed run = do
  limiter <- newLimiter
  streams <- newStreams streamLimits
  link `concurrently_` observers `concurrently_` backend
    `concurrently_` serve cfg.listenHost cfg.listenPort (rateLimit limiter . liveStream streams run)
  where
    say = hPutStrLn stderr
    serve host port wrap = do
      say ("dwp-api on " <> host <> ":" <> show port)
      a <- scottyAppT defaultOptions run (app token)
      Warp.runSettings (Warp.setHost (fromString host) (Warp.setPort port Warp.defaultSettings)) (wrap a)
    onCommand kind body = run (handleCommand kind body) >>= either (say . ("mqtt: bad command: " <>)) pure
    link = for_ cfg.mqtt \uri -> runLink uri cfg.mqttClient outbox onCommand say
    backend = for_ cfg.backendListen \(h, p) -> serve h p backendOnly
    observers = run (observe say feed)
