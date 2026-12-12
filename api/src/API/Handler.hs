-- | The HTTP surfaces (live/API.md): /public for anyone, /app for signed
-- device calls, /backend for pitrick and the bot with the token. Handlers
-- say what they need as effects; "Main" interprets them for real, the tests
-- on an in-memory database.
--
-- Refusals are the Python server's, word for word: the apps match some.
module API.Handler
  ( Api
  , app
  , backendOnly
  , readCapped
  ) where

import API.Bus (ApiMessage (..), Change (..), changeMessage)
import API.Check (Check, field)
import API.Events (EventBatch (..), parseBatch)
import API.Events qualified as Events
import API.Exports (ExportView (..))
import API.Exports qualified as Exports
import API.Health (parseWorkouts)
import API.Health qualified as Health
import API.Push (parseRegistration, registrationReply, pushTarget)
import API.Push qualified as Push
import API.Signed (verifySigned)
import API.Types
import API.Units (Timestamp (..), timestamp)
import API.Uploads (UploadView (..), parseGear, parseUpload, uploadId)
import API.Uploads qualified as Uploads
import Control.Monad (unless, when)
import Control.Monad.Trans.Class (lift)
import Data.Aeson (FromJSON (..), Object, ToJSON (..), Value (..), object, (.=))
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Pair, parseEither)
import Data.ByteArray qualified as BA
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Maybe (fromMaybe, maybeToList)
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
import Text.Read (readMaybe)
import Web.Scotty.Trans (ActionT, ScottyT, bodyReader, finish, get, json, notFound, pathParam, post, queryParamMaybe, raw, request, setHeader, status)

type Api es = (Store :> es, Feed :> es, Bus :> es, Clock :> es, IOE :> es)

type Action es = ActionT (Eff es)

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
  get "/backend/people" $ bearer token >> peopleGet
  post "/backend/live/replay" $ bearer token >> replayPost

  notFound $ refuse status404 "not found"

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

-- | Answer @{error}@ with a status, and stop.
refuse :: IOE :> es => Status -> Text -> Action es a
refuse st why = do
  status st
  json (object ["error" .= why])
  finish

-- | A check's value, or its refusal as a 400.
checked :: IOE :> es => Check a -> Action es a
checked = either (\(Refusal why) -> refuse status400 why) pure

-- | Run a store change; a refusal is a 400.
orRefuse :: IOE :> es => Eff es (Check r) -> Action es r
orRefuse act = lift act >>= checked

bearer :: IOE :> es => Text -> Action es ()
bearer token = do
  given <- lookup "Authorization" . Wai.requestHeaders <$> request
  unless (not (T.null token) && maybe False (BA.constEq want) given) $ refuse status401 "token"
  where
    want = TE.encodeUtf8 ("Bearer " <> token)

-- | A signed device call's signer and body. The body must say its length,
-- and no more than @limit@ (a 413 otherwise, before any of it is read);
-- @shape@ is the refusal for a body that isn't an object with a key.
signed :: Api es => Int -> Text -> Action es (Device, Object)
signed limit shape = do
  declared <- Wai.requestBodyLength <$> request
  unless (fits declared) $ refuse status413 "body size"
  next <- bodyReader
  body <- liftIO (readCapped limit next) >>= maybe (refuse status413 "body size") pure
  sig <- lookup "X-Signature" . Wai.requestHeaders <$> request
  checked (verifySigned shape body sig)
  where
    fits = \case
      Wai.KnownLength n -> n > 0 && n <= fromIntegral limit
      Wai.ChunkedBody -> False

-- | The usual shape refusal.
withKey :: Text
withKey = "body must be a JSON object with the device's key"

-- | Read a body chunk by chunk; Nothing as soon as it passes the limit, so a
-- client that says less than it sends can't make the server hold more.
readCapped :: Int -> IO BS.ByteString -> IO (Maybe BS.ByteString)
readCapped limit next = go 0 []
  where
    go n acc = next >>= \case
      chunk
        | BS.null chunk -> pure (Just (BS.concat (reverse acc)))
        | n + BS.length chunk > limit -> pure Nothing
        | otherwise -> go (n + BS.length chunk) (chunk : acc)

-- | Answer with the device's state added.
withState :: Api es => Device -> [Pair] -> Action es ()
withState who pairs = do
  t <- lift now
  s <- lift (stateOf who t)
  json (object (pairs <> ["state" .= s]))

-- | Tell the bot.
tell :: Bus :> es => Change -> Eff es ()
tell = send . changeMessage

-- * /public

liveSnapshot :: Api es => Action es ()
liveSnapshot = do
  riders <- queryParamMaybe "riders"
  after <- queryParamMaybe "after" >>= traverse \a ->
    maybe (refuse status400 "after is a number") (pure . Timestamp) (readMaybe (T.unpack a))
  t <- lift now
  snap <- lift (snapshotOf (ridersParam <$> riders) (timestamp t) after)
  public snap

-- | @riders=a,b@: the riders asked for.
ridersParam :: Text -> [Rider]
ridersParam = map Rider . filter (not . T.null) . T.splitOn ","

-- * /app

eventsPost :: Api es => Action es ()
eventsPost = do
  (who, o) <- signed Events.maxBody "body must be {key, events}"
  t <- lift now
  batch <- checked (parseBatch t (Object o))
  acked <- lift (acceptEvents who batch t)
  -- a device asked for a name: the bot posts it
  when (batch.claim /= Nothing) $ lift do
    deviceInfo who >>= mapM_ (tell . DeviceChanged)
  withState who ["acked" .= acked]

livePost :: Api es => Action es ()
livePost = do
  (who, o) <- signed liveMaxBody withKey
  batch :: LiveBatch <- either (refuse status400 . T.pack) pure (parseEither parseJSON (Object o))
  t <- lift now
  -- TODO: keep the rider map in the feed (it changes only on a link), so a
  -- batch never waits on the store; and write the points to the log behind.
  rider <- lift (fromMaybe (guestName who) <$> riderOf who)
  (lastT, edges) <- lift (applyBatch rider batch (timestamp t))
  lift (mapM_ (\e -> send (`LiveMsg` e)) edges)
  -- TODO: only those within NEAR_M of the session's latest point
  near <- lift (traverse (snapshotOf Nothing (timestamp t) . Just) batch.near)
  withState who (["last" .= lastT] <> ["messages" .= ids | ids <- [kept batch], not (null ids)] <> map ("near" .=) (maybeToList near))
  where
    liveMaxBody = 256 * 1024
    kept batch = [m.id | m <- batch.messages]

-- | A device that isn't linked shows as a made-up name from its key.
-- TODO: the same name as live/app_live.py's guest_name, so it doesn't
-- change when the server does.
guestName :: Device -> Rider
guestName (Device h) = Rider ("guest-" <> T.take 6 h)

uploadsPost :: Api es => Action es ()
uploadsPost = do
  (who, o) <- signed Uploads.maxBody withKey
  uid <- checked (uploadId o)
  t <- lift now
  u <- orRefuse (acceptUpload who uid (parseUpload o) t)
  lift (tell (UploadChanged u))
  withState who ["upload" .= UploadView u]

gearPost :: Api es => Action es ()
gearPost = do
  (who, o) <- signed Uploads.maxGearBody withKey
  g <- checked (parseGear o)
  u <- orRefuse (setGear who g)
  lift (tell (UploadChanged u))
  withState who ["upload" .= UploadView u]

pushPost :: Api es => Action es ()
pushPost = do
  (who, o) <- signed Push.maxBody withKey
  reg <- checked (parseRegistration o)
  t <- lift now
  lift (registerPush who reg t)
  -- TODO: wake the push loop: what's due may have changed
  withState who (pairsOf (registrationReply reg))

exportsPost :: Api es => Action es ()
exportsPost = do
  (who, o) <- signed Exports.maxBody withKey
  t <- lift now
  -- the push fields only when there's a token
  e <- orRefuse (requestExport who (if truthy (field "token" o) then Just <$> pushTarget o else Right Nothing) t)
  lift (tell (ExportChanged e))
  withState who ["export" .= ExportView (timestamp t) e]

healthPost :: Api es => Action es ()
healthPost = do
  (who, o) <- signed Health.maxBody withKey
  t <- lift now
  stored <- orRefuse (storeWorkouts who (parseWorkouts t o) t)
  withState who ["stored" .= stored]

-- | Python's truth: no value, null, false, 0, "" and empties are false.
truthy :: Maybe Value -> Bool
truthy = \case
  Nothing -> False
  Just Null -> False
  Just (Bool b) -> b
  Just (Number n) -> n /= 0
  Just (String s) -> not (T.null s)
  Just (Array a) -> not (null a)
  Just (Object m) -> not (KM.null m)

-- | An object's pairs, to add the state to.
pairsOf :: Value -> [Pair]
pairsOf = \case
  Object m -> KM.toList m
  _ -> []

-- * /backend

-- | A query parameter as a number, or the refusal.
numberParam :: (Read a, IOE :> es) => Text -> a -> Text -> Action es a
numberParam name def why = queryParamMaybe name >>= \case
  Nothing -> pure def
  Just v -> maybe (refuse status400 why) pure (readMaybe (T.unpack v))

syncGet :: Api es => Action es ()
syncGet = do
  evs <- numberParam "events" 0 ints
  health <- numberParam "health" 0 ints
  limit <- max 1 . min 5000 <$> numberParam "limit" 1000 ints
  t <- lift now
  page <- lift (sync evs health limit t)
  json page
  where
    ints = "events, health and limit are integers"

gpxGet :: Api es => Action es ()
gpxGet = do
  uid <- pathParam "id"
  lift (uploadGpx uid) >>= \case
    Nothing -> refuse status404 "no such upload"
    Just bytes -> do
      status status200
      setHeader "Content-Type" "application/gpx+xml"
      raw (LBS.fromStrict bytes)

peopleGet :: Api es => Action es ()
peopleGet = do
  days <- numberParam "days" (7 :: Double) "days is a number"
  t <- lift now
  people <- lift (listPeople (daysBefore days t) t)
  json (object ["people" .= people])

-- | @days@ before @t@; none at all (0 or less) is everyone.
daysBefore :: Double -> UTCTime -> Maybe UTCTime
daysBefore days t
  | days <= 0 = Nothing
  | otherwise = Just (addUTCTime (realToFrac (negate days * 86400)) t)

-- | TODO: dwp-live-replay's batches, through the feed like an app's.
replayPost :: Api es => Action es ()
replayPost = refuse status501 "not yet"
