module Main (main) where

import           API.Handler              (app, backendOnly)
import           API.Limit                (newLimiter, rateLimit)
import           API.Stream               (liveStream, newStreams, streamLimits)
import           API.Units                (timestamp)
import           Bus.Commands             (handleCommand, resend)
import           Bus.MQTT                 (runLink)
import           Bus.Outbox               (Outbox, newOutbox, runBusOutbox)
import           Config                   (Config (..), loadConfig)
import           Control.Concurrent       (myThreadId, throwTo)
import           Control.Concurrent.Async (concurrently_)
import           Control.Exception        (SomeException, finally, try)
import           Data.Foldable            (for_)
import           Data.String              (fromString)
import           Data.Text                (Text)
import qualified Data.Text                as T
import           Data.Time                (getCurrentTime)
import           Effectful                (Eff, IOE, liftIO, runEff)
import           FX.Bus                   (Bus)
import           FX.Clock                 (Clock, runClockIO)
import           FX.Live                  (FeedHandle, Live, newFeedHandle,
                                           runLiveSTM, setRiders)
import           FX.Logging               (LogFX, logInfoL, runLogFX, tshow)
import           FX.Store                 (Store, linkedRiders, loadFeed)
import           FX.Wake                  (Wake, Waker, newWaker, runWake)
import           Live.Effects             (flush, observe)
import qualified Network.Wai.Handler.Warp as Warp
import           Push.Loop                (pushLoop)
import           Push.Senders             (senderFor)
import           Uploads.Loop             (retryLoop)
import           Store.Db                 (Db)
import           Store.SQLite             (openStore, runStoreSQLite)
import           System.Exit              (ExitCode (..))
import           System.Posix.Signals     (Handler (..), installHandler,
                                           sigTERM)
import           Web.Scotty.Trans         (defaultOptions, scottyAppT)

-- | The effects the server runs in.
type Stack = '[Store, Live, Bus, Wake, Clock, LogFX, IOE]

main :: IO ()
main = do
  cfg <- loadConfig
  token <- maybe (pure "") (fmap (T.strip . T.pack) . readFile) cfg.tokenFile
  db <- openStore (T.pack cfg.dbPath)
  t <- timestamp <$> getCurrentTime
  -- the feed is in memory; the log is read only here, to rebuild it
  feed <- newFeedHandle =<< runEff (runStoreSQLite db (loadFeed t))
  outbox <- newOutbox db
  waker <- newWaker
  let run :: Eff Stack a -> IO a
      run = runner db feed outbox waker
  run (linkedRiders >>= setRiders >> resend)
  sender <- run (senderFor cfg.push)
  -- on SIGTERM, stop serving and write what the feed has taken: an ack
  -- means it's in memory
  me <- myThreadId
  _ <- installHandler sigTERM (Catch (throwTo me ExitSuccess)) Nothing
  serveAll cfg token outbox feed run (for_ sender \send -> run (pushLoop send waker)) `finally` run (flush feed)

-- | The interpreters, for real.
runner :: Db -> FeedHandle -> Outbox -> Waker -> Eff Stack a -> IO a
runner db feed outbox waker = runEff . runLogFX True . runClockIO . runWake waker . runBusOutbox outbox . runLiveSTM feed . runStoreSQLite db

-- | Both listeners (the public one rate limited, with the live stream),
-- the live feed's observers, the push sender and the bot's link, until one
-- of them stops.
serveAll :: Config -> Text -> Outbox -> FeedHandle -> (forall a. Eff Stack a -> IO a) -> IO () -> IO ()
serveAll cfg token outbox feed run pusher = do
  limiter <- newLimiter
  streams <- newStreams streamLimits
  link `concurrently_` observers `concurrently_` pusher `concurrently_` retries `concurrently_` backend
    `concurrently_` serve cfg.listenHost cfg.listenPort (rateLimit limiter . liveStream streams run)
  where
    -- an import that failed is tried again until it works or can't (dwp #84)
    retries = run retryLoop
    serve host port wrap = run do
      logInfoL ["dwp-api on ", T.pack host, ":", tshow port]
      a <- liftIO (scottyAppT defaultOptions run (app token))
      liftIO (Warp.runSettings (Warp.setHost (fromString host) (Warp.setPort port Warp.defaultSettings)) (wrap a))
    -- a command that fails is logged; the link goes on
    onCommand kind body = try @SomeException (run (handleCommand kind body)) >>= \case
      Right (Right ()) -> pure ()
      Right (Left why) -> run (logInfoL ["mqtt: bad command: ", T.pack why])
      Left e -> run (logInfoL ["mqtt: command ", kind, " failed: ", tshow e])
    link = for_ cfg.mqtt \uri -> run (runLink uri cfg.mqttClient outbox onCommand)
    backend = for_ cfg.backendListen \(h, p) -> serve h p backendOnly
    observers = run (observe feed)
