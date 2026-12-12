-- | The HTTP surfaces (live/API.md): /public for anyone, /app for signed
-- device calls, /backend for pitrick and the bot with the token. Handlers
-- say what they need as effects; "Main" interprets them for real, the tests
-- with the memory interpreters.
module API.Handler
  ( Api
  , app
  , backendOnly
  , maxBody
  , maxUpload
  , readCapped
  ) where

import API.Signed (verifySigned)
import API.Types
import API.Units (Timestamp (..), timestamp)
import Control.Monad (unless, when)
import Control.Monad.Trans.Class (lift)
import Data.Aeson (FromJSON, ToJSON, object, (.=))
import Data.Aeson qualified as A
import Data.ByteArray qualified as BA
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time (UTCTime, addUTCTime)
import Effectful (Eff, IOE, liftIO, (:>))
import FX.Bus (Bus, send)
import FX.Clock (Clock, now)
import FX.Feed (Feed, applyBatch, snapshotOf)
import FX.Store
import Network.HTTP.Types (Status, hContentType, status200, status400, status401, status404, status413, status501, status503)
import Network.Wai qualified as Wai
import Web.Scotty.Trans (ActionT, ScottyT, bodyReader, finish, get, json, pathParam, post, queryParamMaybe, raw, request, setHeader, status)

type Api es = (Store :> es, Feed :> es, Bus :> es, Clock :> es, IOE :> es)

type Action es = ActionT (Eff es)

-- | Signed bodies are small; an upload carries a whole run's GPX.
maxBody, maxUpload :: Int
maxBody = 64 * 1024
maxUpload = 16 * 1024 * 1024

-- | Every route. @token@ guards /backend; with none, /backend is refused.
app :: Api es => Text -> ScottyT (Eff es) ()
app token = do
  -- /public: from memory, any origin
  get "/public/health" $ public (object ["ok" .= True])
  get "/public/live" liveSnapshot
  -- TODO: Server-Sent Events from the feed (FX.Feed.waitFor); until then the
  -- viewers fall back to polling, as they do when the Python one is busy.
  get "/public/live/stream" do
    status status503
    public (object ["error" .= ("busy, poll instead" :: Text)])

  -- /app: signed, and every reply carries the device's state
  post "/app/events" eventsPost
  post "/app/live" livePost
  post "/app/uploads" uploadsPost
  post "/app/uploads/gear" gearPost
  post "/app/push" pushPost
  post "/app/exports" exportsPost
  post "/app/health-extras" healthPost

  -- /backend: the token, on the tailnet listener
  get "/backend/sync" $ bearer token >> syncGet
  get "/backend/uploads/:id/gpx" $ bearer token >> gpxGet
  get "/backend/people" $ bearer token >> devicesGet
  post "/backend/live/replay" $ bearer token >> replayPost

-- | For the tailnet listener: /backend and nothing else.
backendOnly :: Wai.Middleware
backendOnly next req respond
  | "/backend/" `BS.isPrefixOf` Wai.rawPathInfo req = next req respond
  | otherwise = respond (Wai.responseLBS status404 [(hContentType, "application/json")] "{\"error\":\"not found\"}")

-- * Plumbing

public :: (ToJSON a, IOE :> es) => a -> Action es ()
public a = do
  setHeader "Access-Control-Allow-Origin" "*"
  json a

refuse :: IOE :> es => Status -> Refusal -> Action es a
refuse st (Refusal why) = do
  status st
  json (object ["error" .= why])
  finish

bearer :: IOE :> es => Text -> Action es ()
bearer token = do
  given <- lookup "Authorization" . Wai.requestHeaders <$> request
  unless (not (T.null token) && maybe False (BA.constEq want) given) $ refuse status401 (Refusal "token")
  where
    want = TE.encodeUtf8 ("Bearer " <> token)

-- | A signed device call: the signer and the body, once the signature checks out.
signed :: (FromJSON a, Api es) => Int -> Action es (Device, a)
signed limit = do
  declared <- Wai.requestBodyLength <$> request
  when (tooLong declared) $ refuse status413 tooBig
  next <- bodyReader
  liftIO (readCapped limit next) >>= maybe (refuse status413 tooBig) checked
  where
    tooLong = \case
      Wai.KnownLength n -> n > fromIntegral limit
      Wai.ChunkedBody -> False
    tooBig = Refusal "too big"

-- | A body the size allows: who signed it, and what it says.
checked :: (FromJSON a, IOE :> es) => BS.ByteString -> Action es (Device, a)
checked b = do
  sig <- lookup "X-Signature" . Wai.requestHeaders <$> request
  who <- either (refuse status400) pure (verifySigned b sig)
  req <- either (refuse status400 . Refusal . T.pack) pure (A.eitherDecodeStrict b)
  pure (who, req)

-- | Read a body chunk by chunk; Nothing as soon as it passes the limit, so a
-- client can't make the server hold more than that.
readCapped :: Int -> IO BS.ByteString -> IO (Maybe BS.ByteString)
readCapped limit next = go 0 []
  where
    go n acc = next >>= \case
      chunk
        | BS.null chunk -> pure (Just (BS.concat (reverse acc)))
        | n + BS.length chunk > limit -> pure Nothing
        | otherwise -> go (n + BS.length chunk) (chunk : acc)

-- | Run a store change; a refusal is a 400.
orRefuse :: IOE :> es => Eff es (Either Refusal r) -> Action es r
orRefuse act = lift act >>= either (refuse status400) pure

-- | Answer with the device's state added.
withState :: (ToJSON a, Api es) => Device -> a -> Action es ()
withState who a = do
  t <- lift now
  s <- lift (stateOf who t)
  json (Replied a s)

-- * /public

liveSnapshot :: Api es => Action es ()
liveSnapshot = do
  riders <- queryParamMaybe "riders"
  after <- fmap Timestamp <$> queryParamMaybe "after"
  t <- lift now
  snap <- lift (snapshotOf (ridersParam <$> riders) (timestamp t) after)
  public snap

-- | @riders=a,b@: the riders asked for.
ridersParam :: Text -> [Rider]
ridersParam = map Rider . filter (not . T.null) . T.splitOn ","

-- * /app

eventsPost :: Api es => Action es ()
eventsPost = do
  (who, batch :: EventBatch) <- signed maxBody
  t <- lift now
  acked <- orRefuse (acceptEvents who batch t)
  -- a device asked for a name: the bot posts it
  when (batch.claim /= Nothing) $ lift do
    lookupDevice who >>= mapM_ \p -> send (`DeviceMsg` p)
  withState who (EventsReply acked)

livePost :: Api es => Action es ()
livePost = do
  (who, batch :: LiveBatch) <- signed maxBody
  t <- lift now
  -- TODO: keep the rider map in the feed (it changes only on a link), so a
  -- batch never waits on the store; and write the points to the log behind.
  rider <- lift (fromMaybe (guestName who) <$> riderOf who)
  (lastT, edges) <- lift (applyBatch rider batch (timestamp t))
  lift (mapM_ (\e -> send (`LiveMsg` e)) edges)
  -- TODO: only those within NEAR_M of the session's latest point
  near <- lift (traverse (snapshotOf Nothing (timestamp t) . Just) batch.near)
  withState who (LiveReply lastT (storedIds batch) near)

-- | The ids of the batch's messages, now kept; none is no list.
storedIds :: LiveBatch -> Maybe [Text]
storedIds batch = case [m.id | m <- batch.messages] of
  [] -> Nothing
  ids -> Just ids

-- | A device that isn't linked shows as a made-up name from its key.
-- TODO: the same name as live/app_live.py's guest_name, so it doesn't
-- change when the server does.
guestName :: Device -> Rider
guestName (Device h) = Rider ("guest-" <> T.take 6 h)

uploadsPost :: Api es => Action es ()
uploadsPost = do
  (who, b :: UploadBody) <- signed maxUpload
  t <- lift now
  (v, bot) <- orRefuse (acceptUpload who b t)
  lift (send (`UploadMsg` bot))
  withState who (UploadReply v)

gearPost :: Api es => Action es ()
gearPost = do
  (who, b :: GearBody) <- signed maxBody
  t <- lift now
  (v, bot) <- orRefuse (setGear who b t)
  lift (send (`UploadMsg` bot))
  withState who (UploadReply v)

pushPost :: Api es => Action es ()
pushPost = do
  (who, b :: PushBody) <- signed maxBody
  stored <- orRefuse (registerPush who b)
  -- TODO: wake the push loop: what's due may have changed
  withState who stored

exportsPost :: Api es => Action es ()
exportsPost = do
  (who, b :: ExportBody) <- signed maxBody
  t <- lift now
  (v, bot) <- orRefuse (requestExport who b t)
  lift (send (`ExportMsg` bot))
  withState who (ExportReply v)

healthPost :: Api es => Action es ()
healthPost = do
  (who, b :: HealthBody) <- signed maxUpload
  t <- lift now
  n <- orRefuse (storeHealth who b.workouts t)
  withState who (HealthReply n)

-- * /backend

syncGet :: Api es => Action es ()
syncGet = do
  evs <- fromMaybe 0 <$> queryParamMaybe "events"
  health <- fromMaybe 0 <$> queryParamMaybe "health"
  limit <- max 1 . min 5000 . fromMaybe 1000 <$> queryParamMaybe "limit"
  page <- lift (sync evs health limit)
  json page

gpxGet :: Api es => Action es ()
gpxGet = do
  uid <- pathParam "id"
  lift (uploadGpx uid) >>= \case
    Nothing -> refuse status404 (Refusal "no such upload")
    Just bytes -> do
      status status200
      setHeader "Content-Type" "application/gpx+xml"
      raw (LBS.fromStrict bytes)

devicesGet :: Api es => Action es ()
devicesGet = do
  days <- fromMaybe (7 :: Double) <$> queryParamMaybe "days"
  t <- lift now
  people <- lift (listDevices (daysBefore days t))
  json (object ["people" .= people])

-- | @days@ before @t@; none at all (0 or less) is everyone.
daysBefore :: Double -> UTCTime -> Maybe UTCTime
daysBefore days t
  | days <= 0 = Nothing
  | otherwise = Just (addUTCTime (realToFrac (negate days * 86400)) t)

-- | TODO: dwp-live-replay's batches, through the feed like an app's.
replayPost :: Api es => Action es ()
replayPost = refuse status501 (Refusal "not yet")
