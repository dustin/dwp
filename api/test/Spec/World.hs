-- | A whole dwp-api in memory for the handler tests: the real routes over
-- the SQLite store on an in-memory database, the STM feed, a Bus that
-- collects and a pinned clock, behind the rate limit and the live stream.
module Spec.World
  ( World (..)
  , newWorld
  , t0
  , secretA
  , secretB
  , secretC
  , keyOf
  , deviceFor
  , get
  , getOn
  , getAuth
  , signedPost
  , rawPost
  , chunkedPost
  , options
  , signedPostFrom
  , runIn
  , sentMessages
  , observeOnce
  , jsonBody
  , at
  ) where

import           API.Bus                (ApiMessage)
import           API.Handler            (app)
import           API.Cors               (cors)
import           API.Limit              (newLimiter, rateLimit)
import           API.Signed             (signBody)
import qualified API.Signed             as Signed
import           API.Stream             (StreamLimits (..), liveStream,
                                         newStreams, streamLimits)
import           API.Types              (Device)
import           API.Units              (timestamp)
import           Control.Monad          (void)
import           Data.Aeson             (Value, object, (.=))
import qualified Data.Aeson             as A
import qualified Data.Aeson.Key         as K
import qualified Data.Aeson.KeyMap      as KM
import           Data.ByteString        (ByteString)
import qualified Data.ByteString        as BS
import qualified Data.ByteString.Base64 as B64
import qualified Data.ByteString.Lazy   as LBS
import           Data.IORef             (IORef, newIORef, readIORef)
import           Data.Maybe             (fromJust)
import           Data.Text              (Text)
import qualified Data.Text              as T
import qualified Data.Text.Encoding     as TE
import           Data.Time              (UTCTime (..), fromGregorian)
import qualified Data.Vector            as V
import           Effectful              (Eff, IOE, runEff)
import           FX.Bus                 (Bus, runBusMemory)
import           FX.Clock               (Clock, now, runClockFixed)
import           FX.Live                (FeedHandle, Live, newFeedHandle,
                                         runLiveSTM)
import           FX.Store               (Store)
import           FX.Wake                (Wake, Waker, newWaker, runWake)
import           Live.Effects           (tick)
import           Live.Feed              (emptyFeed)
import           Network.HTTP.Types     (Header, Method, methodGet, methodOptions,
                                         methodPost)
import           Network.Wai            (Application, RequestBodyLength (..),
                                         defaultRequest, requestBodyLength,
                                         requestHeaders, requestMethod)
import           Network.Wai.Test       (SRequest (..), SResponse, runSession,
                                         setPath, simpleBody, srequest)
import qualified Network.Wai.Test
import           Store.Db               (Db)
import           Store.SQLite           (openStore, runStoreSQLite)
import           Text.Read              (readMaybe)
import           Web.Scotty.Trans       (defaultOptions, scottyAppT)

data World = World
  { application :: Application
  , db          :: Db
  , feed        :: FeedHandle
  , sent        :: IORef [ApiMessage]
  , clock       :: IORef UTCTime
  , waker       :: Waker
  , run         :: forall a. Eff Stack a -> IO a
  }

type Stack = '[Store, Live, Bus, Wake, Clock, IOE]

-- | 2026-12-01 10:00 HST.
t0 :: UTCTime
t0 = UTCTime (fromGregorian 2026 12 1) (20 * 3600)

newWorld :: IO World
newWorld = do
  db <- openStore ":memory:"
  feed <- newFeedHandle emptyFeed
  sent <- newIORef []
  ids <- newIORef 0
  clock <- newIORef t0
  waker <- newWaker
  limiter <- newLimiter
  -- one snapshot a stream, then it closes
  streams <- newStreams streamLimits {lasting = 0, gap = 0}
  routes <- scottyAppT defaultOptions (runner db feed sent ids clock waker) (app "sekrit")
  pure World {application = cors $ rateLimit limiter (liveStream streams (runner db feed sent ids clock waker) routes), db, feed, sent, clock, waker, run = runner db feed sent ids clock waker}

-- | The interpreters, over the world's state.
runner :: Db -> FeedHandle -> IORef [ApiMessage] -> IORef Int -> IORef UTCTime -> Waker -> Eff Stack a -> IO a
runner db feed sent ids clock waker = runEff . runClockFixed clock . runWake waker . runBusMemory sent ids . runLiveSTM feed . runStoreSQLite db

-- | (A rank-n field can't be read with a dot.)
runIn :: World -> Eff Stack a -> IO a
runIn (World _ _ _ _ _ _ r) = r

-- | One turn of the live feed's observers, without waiting.
-- (No prune: it last pruned now.)
observeOnce :: World -> IO ()
observeOnce w = runIn w (now >>= void . tick w.feed 0 . timestamp)

-- | What went to the bot, oldest first.
sentMessages :: World -> IO [ApiMessage]
sentMessages w = reverse <$> readIORef w.sent

-- | Two devices' secrets. A's is the one live/test vectors use (bytes 0..31).
secretA, secretB :: ByteString
secretA = BS.pack [0 .. 31]
secretB = BS.pack [100 .. 131]

-- | A browser's (dwp #97).
secretC :: ByteString
secretC = BS.pack [50 .. 81]

keyOf :: ByteString -> Text
keyOf s = TE.decodeUtf8 (fst (fromJust (signBody s "")))

deviceFor :: ByteString -> Device
deviceFor s = Signed.deviceOf (either error id (B64.decode (TE.encodeUtf8 (keyOf s))))

request :: Method -> [Header] -> ByteString -> LBS.ByteString -> Application -> IO SResponse
request method headers path body =
  runSession (srequest (SRequest (setPath defaultRequest {requestMethod = method, requestHeaders = headers, requestBodyLength = KnownLength (fromIntegral (LBS.length body))} path) body))

get :: World -> ByteString -> IO SResponse
get w path = request methodGet [] path "" w.application

getOn :: Application -> ByteString -> IO SResponse
getOn a path = request methodGet [] path "" a

getAuth :: World -> ByteString -> IO SResponse
getAuth w path = request methodGet [("Authorization", "Bearer sekrit")] path "" w.application

-- | POST fields as device s, with its key added and the body signed.
signedPost :: World -> ByteString -> ByteString -> [(Text, Value)] -> IO SResponse
signedPost = signedWith []

-- | 'signedPost' from a page: with an @Origin@.
signedPostFrom :: ByteString -> World -> ByteString -> ByteString -> [(Text, Value)] -> IO SResponse
signedPostFrom origin = signedWith [("Origin", origin)]

signedWith :: [Header] -> World -> ByteString -> ByteString -> [(Text, Value)] -> IO SResponse
signedWith headers w s path fields =
  request methodPost (headers <> [("X-Signature", sig), ("Content-Type", "application/json")]) path (LBS.fromStrict body) w.application
  where
    body = LBS.toStrict (A.encode (object (("key" .= keyOf s) : [K.fromText k .= v | (k, v) <- fields])))
    sig = snd (fromJust (signBody s body))

-- | A browser's preflight.
options :: World -> [Header] -> ByteString -> IO SResponse
options w headers path = request methodOptions headers path "" w.application

rawPost :: World -> [Header] -> ByteString -> LBS.ByteString -> IO SResponse
rawPost w headers path body = request methodPost headers path body w.application

-- | A POST that doesn't say its length.
chunkedPost :: World -> ByteString -> IO SResponse
chunkedPost w path = runSession (Network.Wai.Test.request (setPath defaultRequest {requestMethod = methodPost, requestBodyLength = ChunkedBody} path)) w.application

jsonBody :: SResponse -> Value
jsonBody r = fromJust (A.decode (simpleBody r))

-- | A path into a JSON value: object keys, and array indexes as numbers.
at :: [Text] -> Value -> Maybe Value
at [] v                  = Just v
at (k : ks) (A.Object o) = KM.lookup (K.fromText k) o >>= at ks
at (k : ks) (A.Array a)  = readMaybe (T.unpack k) >>= (a V.!?) >>= at ks
at _ _                   = Nothing
