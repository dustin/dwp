-- | The Store held in an IORef: the tests' interpreter, and a server that
-- keeps nothing. It applies the same rules ("API.Rules") the SQLite one
-- will, so the handler tests mean something.
module Store.Memory
  ( Mem
  , newMem
  , runStoreMemory
  ) where

import API.Rules
import API.Types
import Control.Monad (unless, when)
import Data.Aeson (Value, object, (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Base64 qualified as B64
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as M
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Ord (Down (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time (UTCTime, addUTCTime)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.UUID qualified as UUID
import Effectful (Eff, IOE, liftIO, (:>))
import Effectful.Dispatch.Dynamic (interpret)
import FX.Store

-- Row fields carry a prefix: the API types' field names are in scope too,
-- and a record update must name one record's fields only.
data PRow = PRow
  { pRider :: Maybe Rider
  , pClaim :: Maybe Text
  , pClaimed :: Maybe UTCTime
  , pRefused :: Maybe Text
  , pHidden :: Bool
  , pNote :: Maybe Text
  , pChanged :: Maybe UTCTime
  , pVouchedBy :: Maybe Person
  }

blankP :: PRow
blankP = PRow Nothing Nothing Nothing Nothing False Nothing Nothing Nothing

data URow = URow
  { uId :: Text
  , uPerson :: Person
  , uRider :: Maybe Rider
  , uName :: Text
  , uFoil :: Text
  , uBoard :: Maybe Text
  , uState :: UploadState
  , uReceived :: UTCTime
  , uFinished :: Maybe UTCTime
  , uTaken :: Maybe UTCTime
  , uReport :: Maybe Value
  , uGearSeq :: Int
  , uGearDone :: Int
  , uGearError :: Maybe Text
  }

data ERow = ERow {eView :: ExportView, eRider :: Rider, eTaken :: Maybe Double}

data Mem = Mem
  { mEvents :: [StoredEvent] -- newest first
  , mPeople :: Map Person PRow
  , mUploads :: Map Text URow
  , mGpx :: Map Text ByteString
  , mExports :: [ERow] -- newest first
  , mWorkouts :: Map Text (Int, Workout, Rider)
  , mHealthSeq :: Int
  , mPush :: Map Person PushBody
  }

newMem :: IO (IORef Mem)
newMem = newIORef (Mem [] M.empty M.empty M.empty [] M.empty 0 M.empty)

runStoreMemory :: forall es a. IOE :> es => IORef Mem -> Eff (Store : es) a -> Eff es a
runStoreMemory ref = interpret \_ -> \case
  AcceptEvents who b now -> change (acceptEventsM who b now)
  StateOf who now -> look (stateM who now)
  LookupPerson who -> look \m -> personView m who <$ M.lookup who m.mPeople
  RiderOf who -> look (riderM who)
  AcceptUpload who b now -> change (acceptUploadM who b now)
  SetGear who b now -> change (setGearM who b now)
  RequestExport who b now -> change (requestExportM who b now)
  StoreHealth who ws now -> change (storeHealthM who ws now)
  RegisterPush who b -> change \m -> (m {mPush = M.insert who b m.mPush}, Right b)
  Sync evs health limit -> look (syncM evs health limit)
  ListPeople since -> look (peopleM since)
  UploadGpx uid -> look (M.lookup uid . (.mGpx))
  ApplyCommand c now -> change (commandM c now)
  where
    look :: (Mem -> b) -> Eff es b
    look f = liftIO (f <$> readIORef ref)
    change :: (Mem -> (Mem, b)) -> Eff es b
    change f = liftIO (atomicModifyIORef' ref f)

-- * Run events

acceptEventsM :: Person -> EventBatch -> UTCTime -> Mem -> (Mem, Either Refusal Int)
acceptEventsM who b now m = case checkBatch now b *> traverse checkName b.claim of
  Left r -> (m, Left r)
  Right claim ->
    let mine = [e | e <- m.mEvents, e.person == who]
        have = map (.seq) mine
        nextId = maybe 1 ((+ 1) . (.id)) (listToMaybe m.mEvents)
        kept = [e | e <- b.events, e.seq `notElem` have, not (ignored e.cmd)]
        stored = zipWith (stored1 now who) [nextId ..] kept
        p0 = M.findWithDefault blankP who m.mPeople
        p1 = case claim of
          Just c | p0.pRider /= Just (Rider c) -> p0 {pClaim = Just c, pClaimed = Just now, pRefused = Nothing, pChanged = Just now}
          _ -> p0
        vouch ps d = M.alter (Just . (\p -> p {pVouchedBy = Just who}) . fromMaybe blankP) d ps
        people = foldl vouch (M.insert who p1 m.mPeople) (concat b.devices)
        ack = acked (maximum (0 : have)) b.events
     in (m {mEvents = reverse stored <> m.mEvents, mPeople = people}, Right ack)
  where
    ignored = \case Ignored _ -> True; _ -> False

stored1 :: UTCTime -> Person -> Int -> Event -> StoredEvent
stored1 now who i e = StoredEvent i who e.seq e.ts now e.cmd e.run e.at e.score

-- * State

riderM :: Person -> Mem -> Maybe Rider
riderM who m = (M.lookup who m.mPeople >>= (.pRider)) `orElse` (M.lookup who m.mPeople >>= (.pVouchedBy) >>= (`riderM` m))
  where
    orElse a b = if isJust a then a else b

stateM :: Person -> UTCTime -> Mem -> DeviceState
stateM who now m =
  DeviceState
    { account = account
    , mine = mineM group now m
    , uploads = take 10 [uploadView u | u <- sortOn (Down . (.uReceived)) (M.elems m.mUploads), ours u]
    , export = (.eView) <$> listToMaybe [e | Just r <- [rider], e <- m.mExports, e.eRider == r]
    }
  where
    rider = riderM who m
    group = case rider of
      Just r -> [p | p <- M.keys m.mPeople, riderM p m == Just r]
      Nothing -> [who]
    ours u = u.uPerson == who || (isJust rider && u.uRider == rider)
    account = case M.lookup who m.mPeople of
      Just p
        | Just r <- p.pRider -> Just (Account (unRider r) Linked Nothing)
        | Just c <- p.pClaim, Just at <- p.pClaimed, addUTCTime claimTtl at < now ->
            Just (Account c Expired (Just "nobody answered; ask again"))
        | Just c <- p.pClaim -> Just (Account c Pending Nothing)
        | Just r <- p.pRefused -> Just (Account r Refused (Just "not a name a room admin knows"))
      _ -> Nothing

-- | The group's latest per run and kind (plan or rating), today and yesterday.
mineM :: [Person] -> UTCTime -> Mem -> [Mine]
mineM group now m =
  [ Mine e.run (cmdText e.cmd) e.at e.score
  | e <- M.elems latest
  ]
  where
    days = recentDays now
    latest = M.fromListWith newer
      [ ((e.run, kind e.cmd), e)
      | e <- m.mEvents, e.person `elem` group, e.run.day `elem` days ]
    newer a b = if a.ts >= b.ts then a else b
    kind :: Cmd -> Text
    kind = \case Going -> "plan"; NotGoing -> "plan"; _ -> "rating"

uploadView :: URow -> UploadView
uploadView u =
  UploadView
    { id = u.uId
    , state = u.uState
    , received = u.uReceived
    , finished = u.uFinished
    , report = u.uReport
    , foil = Just u.uFoil
    , board = u.uBoard
    , gearPending = u.uState `elem` [Importing, Done] && u.uGearSeq > u.uGearDone
    , gearError = u.uGearError
    }

botUpload :: URow -> BotUpload
botUpload u =
  BotUpload
    { id = u.uId, person = u.uPerson, rider = u.uRider, name = u.uName, foil = u.uFoil, board = u.uBoard
    , state = u.uState, taken = u.uTaken, report = u.uReport, seq = u.uGearSeq, done = u.uGearDone, run = Nothing }

personView :: Mem -> Person -> PersonView
personView m who =
  let p = M.findWithDefault blankP who m.mPeople
      evs = [e | e <- m.mEvents, e.person == who]
   in PersonView
        { person = who, rider = p.pRider, claim = p.pClaim, claimed = p.pClaimed, refused = p.pRefused
        , hidden = p.pHidden, note = p.pNote, changed = p.pChanged, vouchedBy = p.pVouchedBy
        , n = length evs, last = (.received) <$> listToMaybe evs }

-- * Uploads

linked :: Person -> Mem -> Either Refusal Rider
linked who m = maybe (Left (Refusal "not linked")) Right (riderM who m)

acceptUploadM :: Person -> UploadBody -> UTCTime -> Mem -> (Mem, Either Refusal (UploadView, BotUpload))
acceptUploadM who b now m = either ((m,) . Left) id do
  r <- linked who m
  unless (isJust (UUID.fromText b.id)) (Left (Refusal "id is a UUID"))
  bytes <- either (const (Left (Refusal "gpx is base64"))) Right (B64.decode (TE.encodeUtf8 b.gpx))
  pure case M.lookup b.id m.mUploads of
    Just u -> (m, Right (uploadView u, botUpload u)) -- a resend: the one already here
    Nothing ->
      let u = URow b.id who (Just r) b.name b.foil b.board Queued now Nothing Nothing Nothing 0 0 Nothing
       in (m {mUploads = M.insert b.id u m.mUploads, mGpx = M.insert b.id bytes m.mGpx}, Right (uploadView u, botUpload u))

setGearM :: Person -> GearBody -> UTCTime -> Mem -> (Mem, Either Refusal (UploadView, BotUpload))
setGearM who b _now m = either ((m,) . Left) id do
  r <- linked who m
  u0 <- maybe (Left (Refusal "no such upload")) Right (M.lookup b.id m.mUploads)
  unless (u0.uRider == Just r) (Left (Refusal "no such upload"))
  let bump = if u0.uState `elem` [Importing, Done] then 1 else 0
      u = u0 {uFoil = b.foil, uBoard = b.board, uGearSeq = u0.uGearSeq + bump, uGearError = Nothing}
  pure (m {mUploads = M.insert b.id u m.mUploads}, Right (uploadView u, botUpload u))

-- * Exports

requestExportM :: Person -> ExportBody -> UTCTime -> Mem -> (Mem, Either Refusal (ExportView, BotExport))
requestExportM who _b now m = either ((m,) . Left) id do
  r <- linked who m
  pure case [e | e <- m.mExports, e.eRider == r, e.eView.state `elem` [ExQueued, ExBuilding]] of
    e : _ -> (m, Right (e.eView, botExport e))
    [] ->
      let t = realToFrac (utcTimeToPOSIXSeconds now)
          v = ExportView ("x" <> T.pack (show (length m.mExports + 1))) ExQueued t Nothing Nothing Nothing Nothing Nothing Nothing
          e = ERow v r Nothing
       in (m {mExports = e : m.mExports}, Right (v, botExport e))

botExport :: ERow -> BotExport
botExport e = BotExport e.eView.id e.eRider e.eView.state e.eView.requested e.eTaken

-- * Health

storeHealthM :: Person -> [Workout] -> UTCTime -> Mem -> (Mem, Either Refusal Int)
storeHealthM who ws _now m = case linked who m of
  Left r -> (m, Left r)
  Right r ->
    let step (n, acc) w = (n + 1, M.insert w.id (n + 1, w, r) acc)
        (sq, kept) = foldl step (m.mHealthSeq, m.mWorkouts) ws
     in (m {mWorkouts = kept, mHealthSeq = sq}, Right (length ws))

-- * Backend

syncM :: Int -> Int -> Int -> Mem -> SyncPage
syncM afterId afterSeq limit m =
  SyncPage
    { events = take limit (reverse [e | e <- m.mEvents, e.id > afterId])
    , workouts = take limit [workoutJson s w r | (s, w, r) <- sortOn (\(s, _, _) -> s) (M.elems m.mWorkouts), s > afterSeq]
    , people = [personView m p | (p, row) <- M.toList m.mPeople, isJust row.pChanged]
    , limit
    }
  where
    workoutJson :: Int -> Workout -> Rider -> Value
    workoutJson s w r = object
      [ "rider" .= r, "workout" .= w.id, "start" .= w.start, "end" .= w.end, "source" .= w.source
      , "extras" .= w.extras, "seq" .= s ]

peopleM :: Maybe UTCTime -> Mem -> [PersonView]
peopleM since m =
  [ personView m p
  | p <- M.keys m.mPeople
  , maybe True (\t -> any (\e -> e.person == p && e.received >= t) m.mEvents) since ]

-- * Bot commands

commandM :: BotCommand -> UTCTime -> Mem -> (Mem, Either Refusal (Value, [StateChange]))
commandM c now m = either ((m,) . Left) id case c of
  People {person = prefix, action, rider, note} -> do
    when (T.length prefix < 4) (Left (Refusal "give at least 4 characters of the device"))
    who <- case [p | p@(Person h) <- M.keys m.mPeople, prefix `T.isPrefixOf` h] of
      [p] -> Right p
      [] -> Left (Refusal ("no device " <> prefix))
      _ -> Left (Refusal (prefix <> " matches more than one device"))
    let p0 = M.findWithDefault blankP who m.mPeople
    p <- case action of
      Link -> do
        r <- maybe (Left (Refusal "link needs a rider")) Right rider
        pure p0 {pRider = Just r, pClaim = Nothing, pRefused = Nothing}
      Unlink -> pure p0 {pRider = Nothing}
      Hide -> pure p0 {pHidden = True, pNote = note}
      Unhide -> pure p0 {pHidden = False}
      Refuse -> pure p0 {pRefused = p0.pClaim, pClaim = Nothing}
    let m' = m {mPeople = M.insert who p {pChanged = Just now} m.mPeople}
        Person h = who
    pure (m', Right (object ["person" .= h], [ChangedPerson (personView m' who)]))
  MoveUpload {upload, to, report} -> do
    u0 <- maybe (Left (Refusal "no such upload")) Right (M.lookup upload m.mUploads)
    let u = u0
          { uState = to
          , uReport = maybe u0.uReport Just report
          , uTaken = if to == Importing then Just now else u0.uTaken
          , uFinished = if to `elem` [Done, Failed] then Just now else u0.uFinished
          }
    pure (m {mUploads = M.insert upload u m.mUploads}, Right (object ["upload" .= upload], [ChangedUpload (botUpload u)]))
  Geared {upload, gear, why} -> do
    u0 <- maybe (Left (Refusal "no such upload")) Right (M.lookup upload m.mUploads)
    let u = u0 {uGearDone = max u0.uGearDone gear, uGearError = why}
    pure (m {mUploads = M.insert upload u m.mUploads}, Right (object ["upload" .= upload], [ChangedUpload (botUpload u)]))
  MoveExport {export, toExport, url, expires, runs, size, why} -> do
    e0 <- maybe (Left (Refusal "no such export")) Right (listToMaybe [e | e <- m.mExports, e.eView.id == export])
    let t = realToFrac (utcTimeToPOSIXSeconds now)
        v0 = e0.eView
        v = ExportView v0.id toExport v0.requested
              (if toExport `elem` [ExDone, ExFailed] then Just t else v0.finished)
              url expires runs size why
        e = e0 {eView = v, eTaken = if toExport == ExBuilding then Just t else e0.eTaken}
        exports = map (\x -> if x.eView.id == export then e else x) m.mExports
    pure (m {mExports = exports}, Right (object ["export" .= export], [ChangedExport (botExport e)]))

unRider :: Rider -> Text
unRider (Rider r) = r
