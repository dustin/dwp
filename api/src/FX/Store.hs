{-# LANGUAGE GADTs           #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies    #-}

-- | Everything dwp-api keeps, as one effect. Each change is one
-- transaction and answers once it's durable (the apps drop a write from
-- their outbox only then); a refusal leaves nothing behind.
--
-- Where Python checked a request in several steps around the database
-- (an upload's id, then whether the device is linked, then the rest), the
-- operation takes the pure checks' results and refuses in the same order.
--
-- The interpreter is "Store.SQLite", on the log's file (tests
-- use an in-memory database).
module FX.Store
  ( Store (..)
  , acceptEvents
  , stateOf
  , deviceInfo
  , noteCall
  , riderOf
  , linkByCode
  , acceptUpload
  , setGear
  , requestExport
  , acceptEdits
  , storeWorkouts
  , storeChecks
  , registerPush
  , crewViews
  , setCrewFlags
  , sync
  , dumpTable
  , addRecords
  , snapshot
  , listPeople
  , uploadGpx
  , retryUploads
  , retryFailed
  , retryMine
  , keptUploads
  , reimportUpload
  , dropOldGpx
  , applyCommand
  , openRequest
  , resync
  , linkedRiders
  , publicDay
  , loadFeed
  , writeSession
  , pruneLog
  , forgetStaleTests
  , addWent
  , setBan
  , pushDue
  , nextPushDue
  , pushDevices
  , dropDevice
  , fireArrival
  , markPushed
  , prunePushed
  , takeFinishedExports
  , pushSwitch
  , isAdmin
  , unitsOf
  , setUnits
  , admins
  , changeAdmin
  , logAdmin
  , crewRosters
  , changeCrew
  , motionSwitch
  , setMotionSwitch
  , offerMotion
  , storeMotionPart
  , motionReady
  , motionFile
  , motionDone
  , SyncPage (..)
  ) where

import           API.Admin       (AdminRow)
import           API.Bus         (BotCommand, Change)
import           API.Check       (Check)
import           API.Counts      (Latest)
import           API.Edits       (Accepted, EditReq, SyncedEdit)
import           API.DisplayUnits (DisplayUnits)
import           API.Crews       (CrewChange, CrewRoster, CrewRow, CrewSet, CrewView,
                                  MemberRow)
import           API.Events      (DeviceRow, EventBatch, StoredEvent)
import           API.Exports     (ExportRow)
import           API.Health      (WorkoutReq, WorkoutRow)
import           API.Live        (Sharer)
import           API.Motion      (CaptureRow, MotionOffer, MotionPart, MotionReply, Switch)
import           API.Push        (Ask, Registration, Target)
import           API.Requests    (RequestRow)
import           API.RunChecks   (CheckReq)
import           API.State       (DeviceState)
import           API.Types       (Device, Rider)
import           API.Units       (Timestamp)
import           API.Uploads     (GearReq, UploadReq, UploadRow)
import           Data.Aeson      (ToJSON (..), Value, object, (.=))
import           Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as LBS
import           Data.Int        (Int64)
import           Data.Map.Strict (Map)
import           Data.Text       (Text)
import           Data.Time       (Day, UTCTime)
import           Effectful       (Effect)
import           Effectful.TH    (makeEffect)
import           Live.Feed       (Feed, Pending, Session)
import           Push.Notice     (Notice, PushDevice)

-- | GET /backend/sync: events after an id, workouts after a seq and edits
-- changed at or after a time, at most @limit@ of each, every device with a
-- devices row, and every crew with the memberships of it.
data SyncPage = SyncPage {events :: [StoredEvent], workouts :: [WorkoutRow], edits :: [SyncedEdit], devices :: [DeviceRow], crews :: [CrewRow], members :: [MemberRow], limit :: Int}

instance ToJSON SyncPage where
  toJSON p = object ["events" .= p.events, "workouts" .= p.workouts, "edits" .= p.edits, "devices" .= p.devices, "crews" .= p.crews, "members" .= p.members, "limit" .= p.limit]

data Store :: Effect where
  -- | A checked batch and the address it came from: the seq to ack.
  AcceptEvents :: Device -> EventBatch -> Maybe Text -> UTCTime -> Store m Int
  StateOf :: Device -> UTCTime -> Store m DeviceState
  -- | A device as the bot sees it.
  DeviceInfo :: Device -> Store m (Maybe DeviceRow)
  -- | A signed call: the device, its path and its User-Agent.
  NoteCall :: Device -> Text -> Text -> UTCTime -> Store m ()
  RiderOf :: Device -> Store m (Maybe Rider)
  -- | A linked device links the browser or command line client showing a
  -- code to its rider (dwp #97): the device linked.
  LinkByCode :: Device -> Text -> UTCTime -> Store m (Check Device)
  -- | An upload's id, and the rest of it as checked.
  AcceptUpload :: Device -> Text -> Check UploadReq -> UTCTime -> Store m (Check UploadRow)
  SetGear :: Device -> GearReq -> Store m (Check UploadRow)
  -- | The push target for the "ready" alert, as checked (none without a token).
  RequestExport :: Device -> Check (Maybe Target) -> UTCTime -> Store m (Check ExportRow)
  -- | The workouts as checked: the ids stored.
  -- | A batch of edits as checked (dwp #175): which to forget, which not
  -- to send again, and which are new.
  AcceptEdits :: Device -> [EditReq] -> UTCTime -> Store m (Check Accepted)
  StoreWorkouts :: Device -> Check [WorkoutReq] -> UTCTime -> Store m (Check [Text])
  -- | What a phone computed of its runs (dwp #195): the uploads kept.
  StoreChecks :: Device -> [CheckReq] -> UTCTime -> Store m (Check [Text])
  -- | A registration and changes to the device's group's arriving asks:
  -- what the group asks now.
  RegisterPush :: Device -> Registration -> [Ask] -> UTCTime -> Store m [Ask]
  -- | The crews this device is shown: its rider's, then the two that cover
  -- everyone. A device with no rider gets only the two, which need no rider.
  CrewViews :: Device -> Store m (Check [CrewView])
  -- | What this device's rider says in one crew, and the list after it.
  SetCrewFlags :: Device -> CrewSet -> Store m (Check [CrewView])
  -- | Events after an id, workouts after a seq, at most so many of each.
  -- | Events after an id, workouts after a seq, edits changed since a time, the most of each.
  Sync :: Int -> Int -> Timestamp -> Int -> UTCTime -> Store m SyncPage
  -- | A page of one of the other tables the sync copies ("Store.Dump"):
  -- the rows after a key, at most so many, or the whole of a small table.
  DumpTable :: Text -> [Value] -> Int -> Store m (Check [Value])
  -- | Records from the conditions services, (kind, stamp, body): how many were new.
  AddRecords :: [(Text, Text, Value)] -> UTCTime -> Store m Int
  -- | The whole log as one SQLite file, for its backup ("Store.Snapshot").
  Snapshot :: Store m LBS.ByteString
  -- | Devices heard from or changed since a time (everyone for Nothing).
  ListPeople :: Maybe UTCTime -> UTCTime -> Store m [DeviceRow]
  UploadGpx :: Text -> Store m (Maybe ByteString)
  -- | Failed uploads whose try is due, queued again for the bot (once).
  RetryUploads :: UTCTime -> Store m [UploadRow]
  -- | Failed uploads queued again by hand: the one an id names, or every
  -- one not being tried again.
  RetryFailed :: Maybe Text -> Store m (Check [UploadRow])
  -- | A device of the rider's asks for its failed upload to be tried again
  -- now, with the GPX it holds in case the server has none.
  RetryMine :: Device -> Text -> Maybe ByteString -> Store m (Check UploadRow)
  -- | Imported uploads whose GPX is still kept, for the bot to look for
  -- their runs (dwp #123).
  KeptUploads :: Store m [UploadRow]
  -- | An imported upload whose run the database lost, queued again.
  ReimportUpload :: Text -> Store m (Check UploadRow)
  -- | Drop the GPX of uploads imported long enough ago: how many.
  DropOldGpx :: UTCTime -> Store m Int
  ApplyCommand :: BotCommand -> UTCTime -> Store m (Check (Value, [Change]))
  -- | A request for the importer (its kind and body), kept until it's
  -- done (dwp #214).
  OpenRequest :: Text -> Value -> UTCTime -> Store m RequestRow
  -- | Everything still open, for the bot to hear again.
  Resync :: Store m [Change]
  -- | Everyone's latest word on a day's runs, for the public counts.
  PublicDay :: Day -> Store m [Latest]
  -- | Every linked device's rider, for the live feed.
  LinkedRiders :: Store m (Map Device Rider)
  -- | The live feed as the log has it, at a time.
  LoadFeed :: Timestamp -> Store m Feed
  -- | Write what a live session has taken since the last write.
  WriteSession :: Session -> Pending -> Store m ()
  -- | Forget live sessions nobody has heard from for a while.
  PruneLog :: Timestamp -> Store m ()
  -- | Forget the test devices unused for a while: each, as it is now.
  ForgetStaleTests :: UTCTime -> Store m [DeviceRow]
  -- | The went a recorded run adds: its event's id, 0 if there was one.
  AddWent :: Session -> Store m Int64
  -- | A rider's (or guest device's) live sharing off until a time, or back
  -- on (Nothing).
  SetBan :: Sharer -> Maybe Timestamp -> Store m ()
  -- | The push notifications due now (each once).
  PushDue :: Timestamp -> Store m [Notice]
  -- | When something in the log comes due by the clock alone.
  NextPushDue :: Timestamp -> Store m (Maybe Timestamp)
  -- | Every device registered for push, as of a time.
  PushDevices :: Timestamp -> Store m [PushDevice]
  -- | A device whose token the push service says is gone.
  DropDevice :: Device -> Text -> Store m ()
  -- | A today-only arriving ask (that rider and time), used.
  FireArrival :: Device -> Rider -> Int -> Day -> Store m ()
  -- | A notification handled, and how many devices it went to.
  MarkPushed :: Notice -> Int -> Timestamp -> Store m ()
  -- | Forget notifications handled long ago.
  PrunePushed :: Timestamp -> Store m ()
  -- | Exports finished that nobody has told yet, marked told.
  TakeFinishedExports :: Store m [ExportRow]
  -- | The bot's !push: turn notifications off (True) or on (False), or just
  -- ask (Nothing). Whether they're off, and since when.
  PushSwitch :: Maybe Bool -> Timestamp -> Store m (Bool, Maybe Timestamp)
  -- | Whether the device is linked to an admin rider ("API.Admin").
  IsAdmin :: Device -> Store m Bool
  -- | The units the device's person reads numbers in (dwp #255).
  UnitsOf :: Device -> Store m DisplayUnits
  -- | Keep them, for the device's rider or, unlinked, its group.
  SetUnits :: Device -> DisplayUnits -> Timestamp -> Store m DisplayUnits
  -- | Every admin.
  Admins :: Store m [AdminRow]
  -- | Make a rider an admin (True) or not, as someone says.
  ChangeAdmin :: Rider -> Bool -> Text -> Timestamp -> Store m (Check ())
  -- | Log an admin change: who, from which device, the op, its fields, why
  -- it was refused (Nothing: done).
  LogAdmin :: Text -> Maybe Device -> Text -> Value -> Maybe Text -> Timestamp -> Store m ()
  -- | Every real crew with who is in it, for the admin controls.
  CrewRosters :: Store m [CrewRoster]
  -- | An admin's change to a crew: the crew as it now stands (as it stood,
  -- for a delete), or why not.
  ChangeCrew :: CrewChange -> Store m (Check CrewRow)
  -- | Who may send watch motion captures ("API.Motion", dwp #265).
  MotionSwitch :: Store m Switch
  -- | Everyone's switch, or a rider's (Nothing: back to everyone's).
  SetMotionSwitch :: Maybe Rider -> Maybe Bool -> Timestamp -> Store m Switch
  -- | A capture offered: whether to send it, and the parts already here.
  OfferMotion :: Device -> MotionOffer -> Timestamp -> Store m (Check MotionReply)
  -- | One part of an offered capture.
  StoreMotionPart :: Device -> MotionPart -> Timestamp -> Store m (Check MotionReply)
  -- | The complete captures, for the dwp database.
  MotionReady :: Store m [CaptureRow]
  -- | A complete capture's file.
  MotionFile :: Text -> Store m (Maybe ByteString)
  -- | The dwp database has it: drop it. False: there was none.
  MotionDone :: Text -> Store m Bool

makeEffect ''Store
