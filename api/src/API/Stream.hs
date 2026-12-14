-- | @GET /public/live/stream@: Server-Sent Events from the live feed, as
-- live/dwp-api's live_stream sends them. No polls, and each batch's points
-- as soon as it's applied, whatever their times.
--
-- A stream outlives the request that opened it, so it's WAI middleware
-- holding the server's runner rather than a scotty route: each snapshot
-- and each wait is an effect run of its own.
module API.Stream
  ( Streams
  , StreamLimits (..)
  , streamLimits
  , newStreams
  , liveStream
  ) where

import           API.Live                 (ridersOf)
import           API.Types                (Rider)
import           API.Units                (timestamp)
import           Control.Concurrent       (threadDelay)
import           Control.Concurrent.STM   (TVar, atomically, modifyTVar',
                                           newTVarIO, readTVar, writeTVar)
import           Control.Exception        (bracket)
import           Control.Monad            (unless)
import           Data.Aeson               (encode, object, (.=))
import           Data.ByteString.Builder  (Builder, lazyByteString)
import           Data.Maybe               (fromMaybe)
import           Data.Text                (Text)
import qualified Data.Text.Encoding       as TE
import qualified Data.Text.Encoding.Error as TE
import           Data.Time                (NominalDiffTime)
import           Effectful                (Eff, (:>))
import           FX.Clock                 (Clock, now)
import           FX.Live                  (Live, snapshotOf, waitFor)
import           GHC.Clock                (getMonotonicTime)
import           Live.Feed                (After (..), Snapshot (..))
import           Network.HTTP.Types       (hContentType, methodGet, status200,
                                           status503)
import qualified Network.Wai              as Wai

data StreamLimits = StreamLimits
  { most    :: Int -- ^ streams open at once (both listeners together)
  , lasting :: NominalDiffTime -- ^ then closed: the browser reconnects with a fresh snapshot
  , ping    :: NominalDiffTime -- ^ between messages with no batch: states, ages and haproxy's idle timer
  , gap     :: NominalDiffTime -- ^ at least this between messages, however many riders post
  }

-- | The Python server's.
streamLimits :: StreamLimits
streamLimits = StreamLimits {most = 200, lasting = 15 * 60, ping = 20, gap = 1}

-- | The limits, and how many streams are open.
data Streams = Streams
  { limits :: StreamLimits
  , open   :: TVar Int
  }

newStreams :: StreamLimits -> IO Streams
newStreams limits = Streams limits <$> newTVarIO 0

-- | Serve the stream; pass everything else on (another method to the
-- routes' 405).
liveStream :: (Live :> es, Clock :> es) => Streams -> (forall a. Eff es a -> IO a) -> Wai.Middleware
liveStream s run next req respond
  | Wai.rawPathInfo req /= "/public/live/stream" || Wai.requestMethod req /= methodGet = next req respond
  | otherwise = bracket claim release \case
      False -> respond (Wai.responseLBS status503 (cors <> [(hContentType, "application/json")]) (encode (object ["error" .= ("busy, poll instead" :: Text)])))
      True -> respond (Wai.responseStream status200 (cors <> streaming) (follow s.limits run riders))
  where
    riders = ridersOf [TE.decodeUtf8With TE.lenientDecode v | ("riders", Just v) <- Wai.queryString req]
    claim = atomically do
      n <- readTVar s.open
      if n < s.limits.most then True <$ writeTVar s.open (n + 1) else pure False
    release = \case
      True -> atomically (modifyTVar' s.open (subtract 1))
      False -> pure ()
    cors = [("Access-Control-Allow-Origin", "*")]
    streaming = [(hContentType, "text/event-stream"), ("Cache-Control", "no-store"), ("X-Accel-Buffering", "no")]

-- | A snapshot of every batch since the last, for as long as the stream
-- lasts. A viewer that goes away ends it with the failed write.
follow :: (Live :> es, Clock :> es) => StreamLimits -> (forall a. Eff es a -> IO a) -> Maybe [Rider] -> (Builder -> IO ()) -> IO () -> IO ()
follow limits run riders write flush = do
  until_ <- (+ secs limits.lasting) <$> getMonotonicTime
  write "retry: 3000\n\n"
  loop until_ 0
  where
    loop until_ seen = do
      snap <- run (now >>= snapshotOf riders (BatchesAfter seen) . timestamp)
      write ("data: " <> lazyByteString (encode snap) <> "\n\n")
      flush
      sent <- getMonotonicTime
      unless (sent >= until_) $ again until_ sent (fromMaybe seen snap.seq)
    -- the next batch (or the ping), but not sooner than the gap
    again until_ sent latest = do
      _ <- run (waitFor latest limits.ping)
      waited <- getMonotonicTime
      threadDelay (round (max 0 (sent + secs limits.gap - waited) * 1_000_000))
      loop until_ latest
    secs = realToFrac :: NominalDiffTime -> Double
