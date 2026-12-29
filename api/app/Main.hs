module Main (main) where

import           API.Cors                 (cors)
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
import           Control.Exception        (SomeException, displayException,
                                           finally, try)
import           Control.Monad            (when)
import           Control.Monad.Trans.Class (lift)
import           Data.Foldable            (for_)
import           Data.String              (fromString)
import           Data.Text                (Text)
import qualified Data.Text                as T
import qualified Data.Text.Encoding       as TE
import           Data.Time                (getCurrentTime)
import           Effectful                (Eff, IOE, liftIO, runEff)
import           FX.Bus                   (Bus)
import           FX.Clock                 (Clock, runClockIO)
import           FX.Live                  (FeedHandle, Live, newFeedHandle,
                                           runLiveSTM, setRiders)
import           FX.Logging               (LogFX, logErrorL, logInfoL, runLogFX,
                                           tshow)
import           FX.Store                 (Store, linkedRiders, loadFeed)
import           FX.Wake                  (Wake, Waker, newWaker, runWake)
import           Live.Effects             (flush, observe, refreshCrews)
import           Network.HTTP.Types       (status500)
import qualified Network.Wai              as Wai
import qualified Network.Wai.Handler.Warp as Warp
import           Push.Loop                (pushLoop)
import           Push.Senders             (senderFor)
import           Uploads.Loop             (retryLoop)
import           Store.Db                 (Db)
import           Store.SQLite             (openStore, runStoreSQLite)
import           System.Exit              (ExitCode (..))
import           System.Posix.Files       (fileExist)
import           System.Posix.Signals     (Handler (..), installHandler,
                                           sigTERM)
import           Web.Scotty.Trans         (Handler (..), Options (verbose),
                                           ScottyT, defaultHandler,
                                           defaultOptions, request,
                                           scottyAppT, status)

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
  run (linkedRiders >>= setRiders >> refreshCrews feed >> resend)
  sender <- run (senderFor cfg.push)
  -- the kill switch: while this file is there, no notifications go out
  let pushOff = reverse (dropWhile (/= '/') (reverse cfg.dbPath)) <> "push-off"
  -- on SIGTERM, stop serving and write what the feed has taken: an ack
  -- means it's in memory
  me <- myThreadId
  _ <- installHandler sigTERM (Catch (throwTo me ExitSuccess)) Nothing
  serveAll cfg token outbox feed run (for_ sender \send -> run (pushLoop send waker (fileExist pushOff))) `finally` run (flush feed)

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
    `concurrently_` serve cfg.listenHost cfg.listenPort (cors . rateLimit limiter . liveStream streams run)
  where
    -- an import that failed is tried again until it works or can't (dwp #84)
    retries = run retryLoop
    serve host port wrap = run do
      logInfoL ["dwp-api on ", T.pack host, ":", tshow port]
      a <- liftIO (scottyAppT quiet run (logFailures >> app token))
      liftIO (Warp.runSettings (warpSettings host port) (wrap a))
    warpSettings host port = Warp.setOnException warpFailure . Warp.setHost (fromString host) $ Warp.setPort port Warp.defaultSettings
    -- what Warp would print itself (it leaves out client disconnects)
    warpFailure _ e = when (Warp.defaultShouldDisplayException e) $ run (logErrorL ["warp: ", T.pack (displayException e)])
    -- a command that fails is logged; the link goes on
    onCommand kind body = try @SomeException (run (handleCommand kind body)) >>= \case
      Right (Right ()) -> pure ()
      Right (Left why) -> run (logInfoL ["mqtt: bad command: ", T.pack why])
      Left e -> run (logInfoL ["mqtt: command ", kind, " failed: ", tshow e])
    link = for_ cfg.mqtt \uri -> run (runLink uri cfg.mqttClient outbox onCommand)
    backend = for_ cfg.backendListen \(h, p) -> serve h p backendOnly
    observers = run (observe feed)

-- | Scotty without its own printing to stderr: 'logFailures' logs instead.
quiet :: Options
quiet = defaultOptions {verbose = 0}

-- | A request that throws is logged, with its method and path, and is a 500.
-- Nothing in "API.Handler" throws scotty's own errors, so this one handler
-- sees everything.
logFailures :: ScottyT (Eff Stack) ()
logFailures = defaultHandler $ Handler \(e :: SomeException) -> do
  req <- request
  lift (logErrorL [TE.decodeUtf8Lenient (Wai.requestMethod req), " ", TE.decodeUtf8Lenient (Wai.rawPathInfo req), " failed: ", T.pack (displayException e)])
  status status500
