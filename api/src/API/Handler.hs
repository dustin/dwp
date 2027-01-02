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

import           API.Admin                 (AdminNote (..), AdminOp (..),
                                            crewNote, opArgs, opName, parseAdminOp)
import qualified API.Admin                 as Admin
import           API.Bus                   (ApiMessage (AdminMsg),
                                            BotCommand (..), Change (..),
                                            changeMessage)
import           API.Edits                 (Accepted (..), parseEdits)
import qualified API.Edits                 as Edits
import           API.Check                 (Check, asBool, asList, asNumber, asObject,
                                            asText, field, isTrue)
import           API.Counts                (spotCounts)
import           API.Crews                 (parseCrewSet, rosterRiders)
import qualified API.DisplayUnits          as DisplayUnits
import qualified API.Crews                 as Crews
import           API.Events                (DeviceRow (..), EventBatch (..),
                                            linkCode, parseBatch, spots)
import qualified API.Events                as Events
import           API.Exports               (ExportView (..))
import qualified API.Exports               as Exports
import           API.GearEdits             (GearRequest (..), parseGearEdit)
import qualified API.GearEdits             as GearEdits
import           API.Glitches              (GlitchRequest (..), parseGlitch)
import qualified API.Glitches              as Glitches
import           API.Health                (parseWorkouts)
import           API.RunChecks             (parseChecks)
import qualified API.RunChecks             as RunChecks
import qualified API.Limit                 as Limit
import qualified API.Health                as Health
import           API.RunGear               (RunGearRequest (..), parseRunGear)
import qualified API.RunGear               as RunGear
import           API.Splits                (SplitRequest (..), parseSplit)
import qualified API.Splits                as Splits
import           API.Trims                 (TrimRequest (..), parseTrim)
import qualified API.Trims                 as Trims
import           API.Live                  (Destination (..), LiveBatch (..),
                                            LivePoint (..), Replay (..),
                                            Setting (..), Sharer, noExtras,
                                            parseLive, replayer, ridersOf,
                                            sharerName)
import qualified API.Live                  as Live
import qualified API.Motion                as Motion
import           API.Push                  (parseAskChanges, parseRegistration,
                                            pushTarget, registrationReply)
import qualified API.Push                  as Push
import           API.Signed                (verifySigned)
import           API.Time                  (hstDay)
import           API.Types
import           API.Units                 (Latitude (..), Longitude (..),
                                            Speed (..), Timestamp (..), later,
                                            timestamp)
import           API.Uploads               (UploadView (..), parseGear,
                                            parseRetry, parseUpload, uploadId)
import qualified API.Uploads               as Uploads
import           Control.Monad             (unless, when, (>=>))
import           Control.Monad.Trans.Class (lift)
import           Data.Aeson                (Object, ToJSON (..), Value (..),
                                            decodeStrict, object, (.=))
import qualified Data.Aeson.Key            as K
import qualified Data.Aeson.KeyMap         as KM
import           Data.Map.Strict           (Map)
import qualified Data.Map.Strict           as M
import           Data.Aeson.Types          (Pair)
import qualified Data.ByteArray            as BA
import qualified Data.ByteString           as BS
import qualified Data.ByteString.Lazy      as LBS
import           Data.Foldable             (for_)
import           Data.Maybe                (fromMaybe, isJust, maybeToList)
import           Data.Text                 (Text)
import qualified Data.Text                 as T
import qualified Data.Text.Encoding        as TE
import           Data.Time                 (UTCTime, addUTCTime)
import           Effectful                 (Eff, IOE, liftIO, (:>))
import           FX.Bus                    (Bus, send)
import           FX.Clock                  (Clock, now)
import           FX.Live                   (Live, applyBatch, banLive, bansNow,
                                            crewOf, endLive, nearOf, setCrews,
                                            setRiders, snapshotOf)
import           FX.Store
import           FX.Wake                   (Wake, wakePush)
import           Live.Feed                 (After (..), Session (..), crewmatesOf)
import           Network.HTTP.Types        (Status, StdMethod (..),
                                            hContentType, status200, status400,
                                            status401, status403, status404, status405,
                                            status413, status503)
import qualified Network.Wai               as Wai
import           Text.Read                 (readMaybe)
import           Web.Scotty.Trans          (ActionT, RoutePattern, ScottyT,
                                            addroute, bodyReader, finish, json,
                                            matchAny, notFound, pathParam,
                                            queryParamMaybe, queryParams, raw,
                                            request, setHeader, status)

type Api es = (Store :> es, Live :> es, Bus :> es, Wake :> es, Clock :> es, IOE :> es)

type Action es = ActionT (Eff es)

-- | Every route. @token@ guards /backend; with none, /backend is refused.
app :: Api es => Text -> ScottyT (Eff es) ()
app token = do
  for_ table \(m, p, act) -> addroute m p act
  -- a path that's here, with another method
  for_ table \(_, p, _) -> matchAny p (refuse status405 "method")
  notFound $ refuse status404 "not found"
  where
    table = routes token

routes :: Api es => Text -> [(StdMethod, RoutePattern, Action es ())]
routes token =
  -- /public: from memory, any origin
  [ (GET, "/public/health", public (object ["ok" .= True]))
  , (GET, "/public/live", liveSnapshot)
  , (GET, "/public/runs", runCounts)
  -- the stream is "API.Stream"'s, ahead of these; without it, poll
  , (GET, "/public/live/stream", status status503 >> public (object ["error" .= ("busy, poll instead" :: Text)]))
  -- /app: signed, rate limited ("API.Limit"), and every reply carries the
  -- device's state
  , (POST, "/app/events", eventsPost)
  , (POST, "/app/live", livePost)
  , (POST, "/app/uploads", uploadsPost)
  , (POST, "/app/uploads/gear", gearPost)
  , (POST, "/app/uploads/retry", retryMinePost)
  , (POST, "/app/push", pushPost)
  , (POST, "/app/crews", crewsPost)
  , (POST, "/app/crews/flags", crewFlagsPost)
  , (POST, "/app/units", unitsPost)
  , (POST, "/app/exports", exportsPost)
  , (POST, "/app/health-extras", healthPost)
  , (POST, "/app/trim", trimPost)
  , (POST, "/app/link", linkPost)
  , (POST, "/app/run-gear", runGearPost)
  , (POST, "/app/glitch", glitchPost)
  , (POST, "/app/gear", gearEditPost)
  , (POST, "/app/split", splitPost)
  , (POST, "/app/edits", editsPost)
  , (POST, "/app/run-checks", runChecksPost)
  , (POST, "/app/admin", adminPost)
  , (POST, "/app/admin/change", adminChangePost)
  , (POST, "/app/motion/offer", motionOfferPost)
  , (POST, "/app/motion/part", motionPartPost)
  -- /backend: the token, on the tailnet listener
  , (GET, "/backend/sync", bearer token >> syncGet)
  , (GET, "/backend/table/:name", bearer token >> tableGet)
  , (POST, "/backend/records", bearer token >> recordsPost)
  , (GET, "/backend/snapshot", bearer token >> snapshotGet)
  , (GET, "/backend/uploads/:id/gpx", bearer token >> gpxGet)
  , (GET, "/backend/devices", bearer token >> devicesGet)
  , (POST, "/backend/uploads/retry", bearer token >> retryPost)
  , (GET, "/backend/uploads/kept", bearer token >> keptGet)
  , (POST, "/backend/uploads/reimport", bearer token >> reimportPost)
  , (POST, "/backend/live/replay", bearer token >> replayPost)
  , (POST, "/backend/live/end", bearer token >> liveEndPost)
  , (POST, "/backend/live/ban", bearer token >> liveBanPost)
  , (GET, "/backend/live/bans", bearer token >> liveBansGet)
  , (GET, "/backend/push", bearer token >> pushSwitchAt Nothing)
  , (POST, "/backend/push", bearer token >> pushSwitchPost)
  , (GET, "/backend/admins", bearer token >> adminsGet)
  , (POST, "/backend/admins", bearer token >> adminsPost)
  , (GET, "/backend/motion", bearer token >> motionReadyGet)
  , (GET, "/backend/motion/:id/file", bearer token >> motionFileGet)
  , (POST, "/backend/motion/:id/done", bearer token >> motionDonePost)
  , (GET, "/backend/motion-switch", bearer token >> (lift motionSwitch >>= json))
  , (POST, "/backend/motion-switch", bearer token >> motionSwitchPost)
  ]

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

-- | A signed device call's signer and body ('bounded'); @shape@ is the
-- refusal for a body that isn't an object with a key.
signed :: Api es => Int -> Text -> Action es (Device, Object)
signed limit shape = do
  body <- bounded limit
  req <- request
  (who, o) <- checked (verifySigned shape body (lookup "X-Signature" (Wai.requestHeaders req)))
  -- what it was made with, so stale devices and old builds show (!people)
  lift (noteCall who (TE.decodeLatin1 (Wai.rawPathInfo req)) (userAgent req) =<< now)
  pure (who, o)

-- | The call's User-Agent, at most 200 characters; "" for none.
userAgent :: Wai.Request -> Text
userAgent = T.take 200 . maybe "" TE.decodeLatin1 . lookup "User-Agent" . Wai.requestHeaders

-- | The body, which must say its length, and no more than @limit@ (a 413
-- otherwise, before any of it is read).
bounded :: IOE :> es => Int -> Action es BS.ByteString
bounded limit = do
  declared <- Wai.requestBodyLength <$> request
  unless (fits declared) $ refuse status413 "body size"
  next <- bodyReader
  liftIO (readCapped limit next) >>= maybe (refuse status413 "body size") pure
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
  s <- lift (stateOf who =<< now)
  json (object (pairs <> ["state" .= s]))

-- | Tell the bot.
tell :: Bus :> es => Change -> Eff es ()
tell = send . changeMessage

-- | A request for the importer (a trim, a run's gear, a glitch, a split, a
-- gear change), kept and sent until it says it's done (dwp #214).
askImporter :: (Store :> es, Bus :> es) => Text -> Value -> UTCTime -> Eff es ()
askImporter k v t = openRequest k v t >>= tell . RequestOpen

-- * /public

liveSnapshot :: Api es => Action es ()
liveSnapshot = do
  riders <- ridersParam
  after <- numberParam "after" 0 "after is a number"
  public =<< lift do
    t <- now
    snapshotOf riders (PointsAfter (Timestamp after)) (timestamp t)

-- | Today's (HST) runs as everyone sees them, per spot: live-wind puts
-- them in the watch files.
runCounts :: Api es => Action es ()
runCounts = do
  d <- hstDay <$> lift now
  said <- lift (publicDay d)
  public (object ["day" .= show d, "spots" .= object [K.fromText s .= spotCounts s said | s <- spots]])

-- | 'ridersOf' the query.
ridersParam :: IOE :> es => Action es (Maybe [Rider])
ridersParam = ridersOf . map snd . filter ((== "riders") . fst) <$> queryParams

-- * /app

eventsPost :: Api es => Action es ()
eventsPost = do
  (who, o) <- signed Events.maxBody "body must be {key, events}"
  addr <- Limit.peer <$> request
  t <- lift now
  batch <- checked (parseBatch t (Object o))
  acked <- lift (acceptEvents who batch (Just (TE.decodeUtf8 addr)) t)
  lift do
    -- a phone vouched for its devices: their rider may have changed
    unless (null batch.devices) $ (linkedRiders >>= setRiders)
    -- a plan: push looks once it has settled
    when (any ((== Events.Plan) . Events.kindOf . (.cmd)) batch.events) $ wakePush
    -- a device asked for a name: the bot posts it
    when (batch.asking /= Nothing) $ (deviceInfo who >>= mapM_ (tell . DeviceChanged))
  withState who ["acked" .= acked]

livePost :: Api es => Action es ()
livePost = do
  (who, o) <- signed Live.maxBody withKey
  t <- timestamp <$> lift now
  batch <- checked (parseLive t who o)
  -- a ban, a session an admin ended, one another device has: a 403, which
  -- the apps take as "stop sharing this run"; anything else they try again
  -- later (dwp #227)
  ses <- lift (applyBatch Nothing Nothing batch t) >>= either (\(Refusal why) -> refuse status403 why) pure
  near <- lift (traverse (\after -> nearOf batch.session after t) batch.near)
  -- what crew-mates sent this rider, and how what it sent is doing
  (crew, sent) <- lift (crewOf batch.session t)
  withState who $
    ["last" .= ses.last]
      <> ["messages" .= map (.id) batch.messages | not (null batch.messages)]
      <> leftOutOf (Live.messagesLeftOut t o)
      <> map ("near" .=) (maybeToList near)
      <> ["crew" .= crew | not (null crew)]
      <> ["sent" .= sent | not (null sent)]
  where
    -- messages that can't be taken (no words): named, so the app stops sending them
    leftOutOf :: [(Text, Text)] -> [Pair]
    leftOutOf = \case
      [] -> []
      l -> ["left_out" .= [object ["id" .= mid, "why" .= why] | (mid, why) <- l]]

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

-- | "Try again" on a failed upload (dwp #84): the same upload, queued at
-- once, rather than a copy that would leave the failure behind.
retryMinePost :: Api es => Action es ()
retryMinePost = do
  (who, o) <- signed Uploads.maxBody withKey
  uid <- checked (uploadId o)
  g <- checked (parseRetry o)
  u <- orRefuse (retryMine who uid g)
  lift (tell (UploadChanged u))
  withState who ["upload" .= UploadView u]

pushPost :: Api es => Action es ()
pushPost = do
  (who, o) <- signed Push.maxBody withKey
  reg <- checked (parseRegistration o)
  changes <- checked (parseAskChanges o)
  asks <- lift do
    t <- now
    registerPush who reg changes t <* wakePush
  withState who (pairsOf (registrationReply reg asks))

-- | The crews this device is shown: its rider's, then the two that cover
-- everyone.
crewsPost :: Api es => Action es ()
crewsPost = do
  (who, _) <- signed Crews.maxBody withKey
  cs <- orRefuse (crewViews who)
  withState who ["crews" .= cs]

-- | What this device's rider says in one crew, and the list after it. The
-- two virtual crews are not set here: they are this device's own switches,
-- which /app/push carries.
crewFlagsPost :: Api es => Action es ()
crewFlagsPost = do
  (who, o) <- signed Crews.maxBody withKey
  cs <- checked (parseCrewSet o)
  views <- orRefuse (setCrewFlags who cs)
  withState who ["crews" .= views]

-- | The units the device's person reads numbers in (dwp #255): kept for
-- their rider, or the unlinked group, and in every reply's state after.
unitsPost :: Api es => Action es ()
unitsPost = do
  (who, o) <- signed DisplayUnits.maxBody withKey
  u <- checked (DisplayUnits.parseUnits o)
  t <- lift now
  kept <- lift (setUnits who u (timestamp t))
  withState who ["units" .= kept]

exportsPost :: Api es => Action es ()
exportsPost = do
  (who, o) <- signed Exports.maxBody withKey
  t <- lift now
  -- the push fields only when there's a token
  e <- orRefuse (requestExport who (if truthy (field "token" o) then Just <$> pushTarget o else Right Nothing) t)
  lift (tell (ExportChanged e))
  withState who ["export" .= ExportView (timestamp t) e]

-- | Undo a run's trim, or trim it again on land (dwp #142): the bot does it.
trimPost :: Api es => Action es ()
trimPost = do
  (who, o) <- signed Trims.maxBody withKey
  (run, action) <- checked (parseTrim o)
  rider <- lift (riderOf who) >>= checked . maybe (Left (Refusal "this device isn't linked to a rider yet")) Right
  t <- lift now
  lift (askImporter "trim" (toJSON TrimRequest {rider, run, action, device = who, requested = timestamp t}) t)
  withState who ["trim" .= object ["run" .= run, "action" .= action]]

-- | A linked device (the rider's phone) links the browser or command line
-- client that shows a code (dwp #97). The bot hears the device is linked,
-- as it would from its own link, and edits the device's claim post.
linkPost :: Api es => Action es ()
linkPost = do
  (who, o) <- signed Events.maxBody withKey
  code <- checked (linkCode o)
  t <- lift now
  linked <- orRefuse (linkByCode who code t)
  lift do
    linkedRiders >>= setRiders
    deviceInfo linked >>= mapM_ (tell . DeviceChanged)
  withState who ["linked" .= linked]

-- | A run's gear, from the rider's site (dwp #97): the bot does it.
runGearPost :: Api es => Action es ()
runGearPost = do
  (who, o) <- signed RunGear.maxBody withKey
  (run, kind, name) <- checked (parseRunGear o)
  rider <- lift (riderOf who) >>= checked . maybe (Left (Refusal "this device isn't linked to a rider yet")) Right
  t <- lift now
  lift (askImporter "run-gear" (toJSON RunGearRequest {rider, run, kind, name, device = who, requested = timestamp t}) t)
  withState who ["gear" .= object ["run" .= run, "kind" .= kind, "name" .= name]]

-- | Drop a run's top-speed glitch, or put the dropped readings back, from
-- the rider's site (dwp #112): the bot does it.
glitchPost :: Api es => Action es ()
glitchPost = do
  (who, o) <- signed Glitches.maxBody withKey
  (run, action) <- checked (parseGlitch o)
  rider <- lift (riderOf who) >>= checked . maybe (Left (Refusal "this device isn't linked to a rider yet")) Right
  t <- lift now
  lift (askImporter "glitch" (toJSON GlitchRequest {rider, run, action, device = who, requested = timestamp t}) t)
  withState who ["glitch" .= object ["run" .= run, "action" .= action]]

-- | Add, rename or retire a rider's gear, or say what it's for, from the
-- phone apps (dwp #107): the bot does it.
gearEditPost :: Api es => Action es ()
gearEditPost = do
  (who, o) <- signed GearEdits.maxBody withKey
  (kind, name, change) <- checked (parseGearEdit o)
  rider <- lift (riderOf who) >>= checked . maybe (Left (Refusal "this device isn't linked to a rider yet")) Right
  t <- lift now
  lift (askImporter "gear" (toJSON GearRequest {rider, kind, name, change, device = who, requested = timestamp t}) t)
  withState who ["gear" .= object ["kind" .= kind, "name" .= name]]

-- | Split a run in two, or join a split run back up, from the rider's site
-- (dwp #148): the bot does it.
splitPost :: Api es => Action es ()
splitPost = do
  (who, o) <- signed Splits.maxBody withKey
  (run, action) <- checked (parseSplit o)
  rider <- lift (riderOf who) >>= checked . maybe (Left (Refusal "this device isn't linked to a rider yet")) Right
  t <- lift now
  lift (askImporter "split" (toJSON SplitRequest {rider, run, action, device = who, requested = timestamp t}) t)
  withState who ["split" .= object ["run" .= run, "action" .= action]]

-- | Run and gear edits, queued on the device and sent until they're
-- acknowledged (dwp #175): a new one goes to the bot, which applies it if
-- the field is still what it changes from. How each went comes back in the
-- state's edits.
editsPost :: Api es => Action es ()
editsPost = do
  (who, o) <- signed Edits.maxBody "body must be {key, edits}"
  reqs <- checked (parseEdits o)
  t <- lift now
  got <- orRefuse (acceptEdits who reqs t)
  lift (mapM_ (tell . EditChanged) got.new)
  withState who ["acked" .= got.acked, "refused" .= [object ["id" .= i, "error" .= why] | (i, why) <- got.refused]]

-- | What a phone computed of its runs (dwp #195): @{key, checks: [{upload,
-- rules, app, stats}]}@, answered with the uploads kept.
runChecksPost :: Api es => Action es ()
runChecksPost = do
  (who, o) <- signed RunChecks.maxBody "body must be {key, checks}"
  cs <- checked (parseChecks o)
  t <- lift now
  kept <- orRefuse (storeChecks who cs t)
  withState who ["acked" .= kept]

-- * Admin controls ("API.Admin")

-- | The admin controls' view for a device linked to an admin rider:
-- @{key, days?}@ answered with push, requests, recent devices, bans and
-- admins (and the state).
adminPost :: Api es => Action es ()
adminPost = do
  (who, o) <- signed Admin.maxBody withKey
  _ <- adminRider who
  v <- lift (adminView (daysOf o))
  withState who (pairsOf v)

-- | One admin change, @{key, op, ...}@ ("API.Admin"): done, logged and
-- told to the bot, then answered with the view as it now stands.
adminChangePost :: Api es => Action es ()
adminChangePost = do
  (who, o) <- signed Admin.maxBody withKey
  by@(Rider byName) <- adminRider who
  op <- checked (parseAdminOp o)
  t <- lift now
  result <- lift (applyAdmin by op t)
  lift (logAdmin byName (Just who) (opName op) (object (opArgs op)) (either (\(Refusal why) -> Just why) (const Nothing) result) (timestamp t))
  extra <- checked result
  v <- lift do
    send \i -> AdminMsg i AdminNote {by, device = who, op, at = timestamp t, extra}
    adminView (daysOf o)
  withState who (pairsOf v)

-- | The device's rider, if it's an admin; a 403 otherwise.
adminRider :: Api es => Device -> Action es Rider
adminRider who = do
  ok <- lift (isAdmin who)
  unless ok $ refuse status403 "admins only"
  lift (riderOf who) >>= maybe (refuse status403 "admins only") pure

-- | A body's @days@ for the recent devices: 7 when it says none.
daysOf :: Object -> Double
daysOf o = fromMaybe 7 (field "days" o >>= asNumber)

-- | What the admin controls show: notifications, the open requests (all of
-- them), devices heard from in the last days, bans, admins and every real
-- crew with who is in it.
adminView :: (Store :> es, Live :> es, Clock :> es) => Double -> Eff es Value
adminView days = do
  t <- now
  (off, since) <- pushSwitch Nothing (timestamp t)
  recent <- listPeople (daysBefore days t) t
  claims <- filter (isJust . (.claim)) <$> listPeople Nothing t
  bans <- bansNow (timestamp t)
  as <- admins
  roster <- crewRosters
  motion <- motionSwitch
  pure (object
    [ "push" .= object ["off" .= off, "since" .= since]
    , "requests" .= claims
    , "devices" .= recent
    , "bans" .= bansJson bans
    , "admins" .= as
    , "crews" .= roster
    , "motion" .= motion
    , "days" .= days ])

-- | Do one admin change: the fields the bot hears with it, or the refusal.
-- A link is the bot's to do (it knows the riders, and adds a new one), so
-- here it only has to be a device we know.
applyAdmin :: (Store :> es, Live :> es, Bus :> es, Wake :> es) => Rider -> AdminOp -> UTCTime -> Eff es (Check [Pair])
applyAdmin by@(Rider byName) op t = case op of
  PushOff off -> do
    _ <- pushSwitch (Just off) ts
    wakePush
    pure (Right [])
  OnDevice action d -> onDevice action d
  Ban who minutes -> do
    ended <- banFor who minutes ts
    pure (Right ["until" .= banUntil minutes ts, "ended" .= ended])
  End who kind -> do
    ended <- endLive kind who ts
    pure (Right ["ended" .= ended])
  LinkTo d _ _ -> deviceInfo d >>= \case
    Nothing -> pure (Left (Refusal "no such device"))
    Just _ -> pure (Right [])
  SetAdmin r on
    | not on && r == by -> pure (Left (Refusal "you can't remove yourself as an admin"))
    | otherwise -> fmap (const []) <$> changeAdmin r on byName ts
  MotionOp rider on -> do
    _ <- setMotionSwitch rider on ts
    pure (Right [])
  CrewOp ch -> do
    done <- changeCrew ch
    -- whose messages reach whom changed with it
    crewRosters >>= setCrews . crewmatesOf . rosterRiders
    pure (crewNote <$> done)
  where
    ts = timestamp t
    onDevice action (Device h) = applyCommand (deviceCommand action h) t >>= \case
      Left why -> pure (Left why)
      Right (_, changed) -> do
        mapM_ tell changed
        linkedRiders >>= setRiders
        pure (Right [])
    deviceCommand action h = BotCommand
      { kind = "devices", re = Nothing
      , body = KM.fromList [("device", String h), ("action", String (opName (OnDevice action (Device h))))] }

-- * Watch motion captures ("API.Motion", dwp #265)

-- | @{key, upload, bytes}@: whether to send the capture, before any of it
-- is sent, and which parts are already here.
motionOfferPost :: Api es => Action es ()
motionOfferPost = do
  (who, o) <- signed 4096 withKey
  offer <- checked (Motion.parseOffer o)
  t <- lift now
  r <- orRefuse (offerMotion who offer (timestamp t))
  withState who ["motion" .= r]

-- | @{key, upload, part, data}@: one part, its bytes as base64.
motionPartPost :: Api es => Action es ()
motionPartPost = do
  (who, o) <- signed Motion.maxPartBody withKey
  p <- checked (Motion.parsePart o)
  t <- lift now
  r <- orRefuse (storeMotionPart who p (timestamp t))
  withState who ["motion" .= r]

-- | The complete captures, for db/motion-sync.
motionReadyGet :: Api es => Action es ()
motionReadyGet = do
  cs <- lift motionReady
  json (object ["captures" .= cs])

-- | A complete capture's gzipped CSV, its parts joined.
motionFileGet :: Api es => Action es ()
motionFileGet = do
  uid <- pathParam "id"
  lift (motionFile uid) >>= \case
    Nothing -> refuse status404 "no such capture"
    Just bytes -> do
      status status200
      setHeader "Content-Type" "application/gzip"
      raw (LBS.fromStrict bytes)

-- | The dwp database has the capture: drop it here.
motionDonePost :: Api es => Action es ()
motionDonePost = do
  uid <- pathParam "id"
  had <- lift (motionDone uid)
  json (object ["dropped" .= had])

-- | The bot's !motion: @{on, rider?, by?}@ ("API.Motion.parseSwitch"),
-- logged like an admin's change; answered with the switch.
motionSwitchPost :: Api es => Action es ()
motionSwitchPost = do
  body <- bounded 4096
  o <- maybe (refuse status400 "body is {on, rider?}") pure (decodeStrict body >>= asObject)
  (rider, on) <- checked (Motion.parseSwitch o)
  t <- timestamp <$> lift now
  sw <- lift (setMotionSwitch rider on t)
  lift (logAdmin (fromMaybe "bot" (field "by" o >>= asText)) Nothing "motion" (object ["rider" .= rider, "on" .= on]) Nothing t)
  json sw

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
  edits <- Timestamp <$> numberParam "edits" 0 "edits is a time, epoch seconds"
  limit <- max 1 . min 5000 <$> numberParam "limit" 1000 ints
  json =<< lift (sync evs health edits limit =<< now)
  where
    ints = "events, health and limit are integers"

-- | A page of one of the other tables the sync copies (dwp #179,
-- "Store.Dump"): @after@ is the last key the database has, as a JSON array.
tableGet :: Api es => Action es ()
tableGet = do
  name <- pathParam "name"
  after <- queryParamMaybe "after" >>= \case
    Nothing -> pure []
    Just a -> maybe (refuse status400 "after is a JSON array") pure (decodeStrict (TE.encodeUtf8 a) >>= asList)
  limit <- max 1 . min 5000 <$> numberParam "limit" 1000 "limit is an integer"
  rows <- orRefuse (dumpTable name after limit)
  json (object ["rows" .= rows, "limit" .= limit])

-- | Records from the conditions services on aws1 (dwp #182, #184):
-- {records: [{kind, stamp, body}]}. Acked once stored; a resend is harmless.
recordsPost :: Api es => Action es ()
recordsPost = do
  body <- bounded (1024 * 1024)
  rs <- maybe (refuse status400 shape) pure (decodeStrict body >>= asObject >>= field "records" >>= asList >>= traverse recordOf)
  new <- lift (addRecords rs =<< now)
  -- a new rating round may tell the apps about the conditions (dwp #139)
  when (new > 0 && any (\(kind, _, _) -> kind == "rating") rs) (lift wakePush)
  json (object ["acked" .= length rs, "new" .= new])
  where
    shape = "body is {records: [{kind, stamp, body}]}, kind one of rating, alerts, swell"
    recordOf v = do
      o <- asObject v
      kind <- field "kind" o >>= asText
      stamp <- field "stamp" o >>= asText
      b <- field "body" o
      if kind `elem` ["rating", "alerts", "swell"] then Just (kind, stamp, b) else Nothing

-- | The whole log as one SQLite file, for its backup (dwp #180,
-- "Store.Snapshot").
snapshotGet :: Api es => Action es ()
snapshotGet = do
  bytes <- lift snapshot
  status status200
  setHeader "Content-Type" "application/vnd.sqlite3"
  raw bytes

gpxGet :: Api es => Action es ()
gpxGet = do
  uid <- pathParam "id"
  lift (uploadGpx uid) >>= \case
    Nothing -> refuse status404 "no such upload"
    Just bytes -> do
      status status200
      setHeader "Content-Type" "application/gpx+xml"
      raw (LBS.fromStrict bytes)

-- | Queue a failed upload again for the bot, by hand: every one that has
-- failed with no try coming, or the one @id@ names. For asking after a fix
-- of ours, once the schedule has run out or never applied (dwp #84).
retryPost :: Api es => Action es ()
retryPost = do
  uid <- queryParamMaybe "id"
  us <- orRefuse (retryFailed uid)
  lift (mapM_ (tell . UploadChanged) us)
  json (object ["uploads" .= map UploadView us])

-- | Imported uploads whose GPX is still kept, as the bot hears them over
-- MQTT: on start it looks for each one's run in the dwp database (dwp #123).
keptGet :: Api es => Action es ()
keptGet = do
  us <- lift keptUploads
  json (object ["uploads" .= us])

-- | Import again an upload whose run the dwp database lost (dwp #123): the
-- one @id@ names, queued for the bot as a new try.
reimportPost :: Api es => Action es ()
reimportPost = do
  uid <- queryParamMaybe "id" >>= maybe (refuse status400 "id is the upload's") pure
  u <- orRefuse (reimportUpload uid)
  lift (tell (UploadChanged u))
  json (object ["upload" .= UploadView u])

devicesGet :: Api es => Action es ()
devicesGet = do
  days <- numberParam "days" (7 :: Double) "days is a number"
  devices <- lift do
    t <- now
    listPeople (daysBefore days t) t
  json (object ["devices" .= devices])

-- | @days@ before @t@; none at all (0 or less) is everyone.
daysBefore :: Double -> UTCTime -> Maybe UTCTime
daysBefore days t
  | days <= 0 = Nothing
  | otherwise = Just (addUTCTime (realToFrac (negate days * 86400)) t)

-- | The bot's !end: a rider's (or guest's) open live sessions end now, off
-- the live maps, and anything more from them is refused. Body {who, kind}
-- with kind "escort" or "run" to end only those. The sessions ended.
liveEndPost :: Api es => Action es ()
liveEndPost = do
  body <- bounded 4096
  (who, kind) <- maybe (refuse status400 shape) pure (decodeStrict body >>= asObject >>= endOf)
  ended <- lift (endLive kind who . timestamp =<< now)
  json (object ["ended" .= ended])
  where
    shape = "body is {who, kind: escort or run}"
    endOf o = do
      who <- field "who" o >>= asText
      kind <- case field "kind" o >>= asText of
        Nothing       -> Just Nothing
        Just "escort" -> Just (Just True)
        Just "run"    -> Just (Just False)
        Just _        -> Nothing
      pure (Rider (T.toLower who), kind)

-- | The bot's !ban: no live sharing from a rider (or guest) for @minutes@,
-- their open sessions ended now; 0 lifts it. Kept in the log so a restart
-- keeps it. Body {who, minutes}: until when, and the sessions ended.
liveBanPost :: Api es => Action es ()
liveBanPost = do
  body <- bounded 4096
  (who, minutes) <- maybe (refuse status400 shape) pure (decodeStrict body >>= asObject >>= banOf)
  t <- timestamp <$> lift now
  ended <- lift (banFor who minutes t)
  json (object ["until" .= banUntil minutes t, "ended" .= ended])
  where
    shape = "body is {who, minutes}"
    banOf o = do
      who <- field "who" o >>= asText
      minutes <- field "minutes" o >>= asNumber
      if minutes < 0 || minutes > 30 * 24 * 60 then Nothing else Just (Rider (T.toLower who), minutes)

-- | Ban a rider or guest by name for so many minutes from a time (0
-- lifts it), in the feed and the log: the sessions it ended. A guest seen
-- live is banned by its device (dwp #201).
banFor :: (Store :> es, Live :> es) => Rider -> Double -> Timestamp -> Eff es [Text]
banFor who minutes t = do
  (banned, ended) <- banLive who (banUntil minutes t) t
  for_ banned \b -> setBan b (banUntil minutes t)
  pure ended

-- | The bans not over yet, by the names they go by: [{who, until}].
bansJson :: Map Sharer Timestamp -> [Value]
bansJson bans = [object ["who" .= sharerName b, "until" .= till] | (b, till) <- M.toList bans]

-- | When a ban of so many minutes from a time is over; Nothing for 0 (lifted).
banUntil :: Double -> Timestamp -> Maybe Timestamp
banUntil minutes t
  | minutes > 0 = Just (later (realToFrac (minutes * 60)) t)
  | otherwise = Nothing

-- | The bans not over yet: [{who, until}].
liveBansGet :: Api es => Action es ()
liveBansGet = do
  bans <- lift (bansNow . timestamp =<< now)
  json (object ["bans" .= bansJson bans])

-- | The bot's !push: {off: true|false} turns notifications off or on (off:
-- none go out, and the bot posts what each would have said). The answer,
-- and GET's: {off, since}.
pushSwitchPost :: Api es => Action es ()
pushSwitchPost = do
  body <- bounded 4096
  off <- maybe (refuse status400 "body is {off: true|false}") pure (decodeStrict body >>= asObject >>= field "off" >>= asBool)
  pushSwitchAt (Just off)

pushSwitchAt :: Api es => Maybe Bool -> Action es ()
pushSwitchAt turn = do
  t <- timestamp <$> lift now
  (off, since) <- lift (pushSwitch turn t)
  lift wakePush
  json (object ["off" .= off, "since" .= since])

-- | The bot's !admins: every admin.
adminsGet :: Api es => Action es ()
adminsGet = do
  as <- lift admins
  json (object ["admins" .= as])

-- | The bot's !admin and !unadmin: {rider, admin: true|false, by} (by: the
-- room admin who asked). A room admin may remove anyone, themselves
-- included: the bot is how the first admin is made, and how a lost one is
-- put back.
adminsPost :: Api es => Action es ()
adminsPost = do
  body <- bounded 4096
  (rider, on, by) <- maybe (refuse status400 shape) pure (decodeStrict body >>= asObject >>= adminOf)
  t <- timestamp <$> lift now
  done <- lift (changeAdmin rider on by t)
  lift (logAdmin by Nothing (if on then "admin-add" else "admin-remove") (object ["rider" .= rider]) (either (\(Refusal why) -> Just why) (const Nothing) done) t)
  _ <- checked done
  json . (\as -> object ["admins" .= as]) =<< lift admins
  where
    shape = "body is {rider, admin: true|false, by}"
    adminOf o = do
      rider <- T.toLower <$> (field "rider" o >>= asText)
      on <- field "admin" o >>= asBool
      by <- field "by" o >>= asText
      pure (Rider rider, on, by)

-- | dwp-live-replay's batches: through the feed like an app's, so the
-- follow page, the apps, the bot and the log all see them.
replayPost :: Api es => Action es ()
replayPost = do
  body <- bounded Live.maxBody
  t <- timestamp <$> lift now
  (rider, replay, batch) <- maybe (refuse status400 shape) pure (decodeStrict body >>= asObject >>= replayBatch)
  ses <- orRefuse (applyBatch (Just rider) replay batch t)
  json (object ["last" .= ses.last])
  where
    shape = "body is {session, rider, spot, started, replay, points, dest, ended}"

-- | A replay's batch: points as arrays, a destination, what it replays.
replayBatch :: Object -> Maybe (Rider, Maybe Replay, LiveBatch)
replayBatch o = do
  session <- field "session" o >>= asText
  rider <- field "rider" o >>= asText
  started <- field "started" o >>= asNumber
  points <- maybe (Just []) (asList >=> traverse pointOf) (field "points" o)
  dest <- traverse destOf (field "dest" o)
  replay <- traverse replayOf (field "replay" o >>= asObject >>= \r -> r <$ field "of" r)
  pure
    ( Rider rider
    , replay
    , LiveBatch
        { session, device = replayer, spot = field "spot" o >>= asText, started = Timestamp started, points
        , messages = [], extras = noExtras {Live.destination = maybe Unsaid SetTo dest}, escort = Nothing, hints = [], acks = [], got = [], pins = []
        , ended = isTrue (field "ended" o), near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid, filler = False, test = False } )
  where
    pointOf v = asList v >>= \case
      [t, lat, lon, spd, hr] -> do
        t' <- asNumber t
        la <- asNumber lat
        lo <- asNumber lon
        pure LivePoint {t = Timestamp t', lat = Latitude la, lon = Longitude lo, spd = Speed <$> asNumber spd, hr = round <$> asNumber hr}
      _ -> Nothing
    destOf v = do
      d <- asObject v
      Destination <$> fmap Just (field "name" d >>= asText) <*> fmap Latitude (field "lat" d >>= asNumber) <*> fmap Longitude (field "lon" d >>= asNumber)
    replayOf r = Replay <$> (field "of" r >>= asText) <*> fmap Timestamp (field "started" r >>= asNumber)
