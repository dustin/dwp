-- | The 'Store' on SQLite: the file, tables and formats the first (Python)
-- server made, so its log carried over as it was.
module Store.SQLite
  ( runStoreSQLite
  , openStore
  ) where

import           API.Edits                  (SyncedEdit (..))
import           API.Events                 (DeviceRow (..))
import           API.Time                   (hstIso)
import           API.Units                  (timestamp)
import           Data.Maybe                 (isJust)
import           Data.Text                  (Text)
import           Data.Time                  (getCurrentTime)
import           Effectful                  (Eff, IOE, liftIO, (:>))
import           Effectful.Dispatch.Dynamic (interpret)
import           FX.Store
import qualified Store.Admin                as Admin
import qualified Store.Commands             as Commands
import qualified Store.Edits                as Edits
import qualified Store.Crews                as Crews
import           Store.Db
import qualified Store.DisplayUnits         as Units
import qualified Store.Dump                 as Dump
import qualified Store.Events               as Events
import qualified Store.Exports              as Exports
import qualified Store.Motion               as Motion
import qualified Store.Health               as Health
import qualified Store.Live                 as Live
import qualified Store.Push                 as Push
import qualified Store.Records              as Records
import qualified Store.Requests             as Requests
import qualified Store.RunChecks            as RunChecks
import           Store.Schema               (migrate)
import qualified Store.Snapshot             as Snap
import qualified Store.State                as State
import qualified Store.Uploads              as Uploads

-- | Open the file (":memory:" for a database of its own), bring its
-- tables up to date, and settle what older servers left ('Uploads.settleOld').
openStore :: Text -> IO Db
openStore path = do
  db <- openDb path
  t <- getCurrentTime
  db <$ writing db \c -> migrate c >> Uploads.settleOld c t

runStoreSQLite :: IOE :> es => Db -> Eff (Store : es) a -> Eff es a
runStoreSQLite db = interpret \_ -> liftIO . \case
  AcceptEvents who batch from now -> writing db \c -> Events.acceptEvents c who batch from now
  StateOf who now -> reading db \c -> State.stateOf c who now
  DeviceInfo who -> reading db \c -> Events.deviceRow c who
  NoteCall who path agent now -> writing db \c -> Events.noteCall c who path agent now
  RiderOf who -> reading db \c -> Events.riderOf c who
  LinkByCode who code now -> transaction db \c -> Events.linkByCode c who code now
  AcceptUpload who uid req now -> transaction db \c -> Uploads.acceptUpload c who uid req now
  SetGear who g -> transaction db \c -> Uploads.setGear c who g
  RequestExport who push now -> transaction db \c -> Exports.requestExport c who push (timestamp now)
  AcceptEdits who es now -> transaction db \c -> Edits.acceptEdits c who es (timestamp now)
  StoreWorkouts who ws now -> transaction db \c -> Health.storeWorkouts c who ws now
  StoreChecks who cs now -> transaction db \c -> RunChecks.storeChecks c who cs (timestamp now)
  RegisterPush who reg cs now -> writing db \c -> Push.register c who reg cs (timestamp now)
  CrewViews who -> reading db \c -> Crews.crewViewsFor c who
  SetCrewFlags who cs -> transaction db \c -> Crews.setCrewFlags c who cs
  Sync events health edits limit now -> writing db \c -> do
    -- a claim nobody answered expires here too, so the sync sees it
    Events.expire c now
    SyncPage
      <$> Events.after c events limit
      <*> Health.workoutsAfter c health limit
      <*> (map SyncedEdit <$> Edits.editsSince c edits limit)
      <*> (filter (isJust . (.changed)) <$> Events.devices c Nothing)
      <*> Crews.crewRows c
      <*> Crews.memberRows c
      <*> pure limit
  DumpTable name after limit -> writing db \c -> Dump.dumpTable c name after limit
  AddRecords rs now -> writing db \c -> Records.addRecords c rs (timestamp now)
  Snapshot -> Snap.snapshot db
  ListPeople since now -> writing db \c -> do
    Events.expire c now
    Events.devices c (hstIso <$> since)
  UploadGpx uid -> reading db \c -> Uploads.uploadGpx c uid
  RetryUploads now -> writing db \c -> Uploads.requeueDue c now
  RetryFailed mid -> writing db \c -> Uploads.requeueFailed c mid
  RetryMine who uid g -> transaction db \c -> Uploads.retryMine c who uid g
  KeptUploads -> reading db Uploads.keptUploads
  ReimportUpload uid -> transaction db \c -> Uploads.reimportDone c uid
  DropOldGpx now -> writing db \c -> Uploads.dropOldGpx c now
  ApplyCommand cmd now -> transaction db \c -> Commands.applyCommand c cmd now
  OpenRequest kind body now -> writing db \c -> Requests.openRequest c kind body now
  Resync -> reading db Commands.resync
  LinkedRiders -> reading db Events.linkedRiders
  PublicDay d -> reading db \c -> Events.publicDay c d
  LoadFeed now -> reading db \c -> Live.loadFeed c now
  WriteSession s p -> writing db \c -> Live.writeSession c s p
  PruneLog now -> writing db \c -> Live.pruneLog c now
  ForgetStaleTests now -> writing db \c -> Events.forgetStaleTests c now
  AddWent s -> writing db \c -> Live.addWent c s
  SetBan who till -> writing db \c -> Live.setBan c who till
  PushDue now -> reading db \c -> Push.pushDue c now
  NextPushDue now -> reading db \c -> Push.nextPushDue c now
  PushDevices now -> reading db \c -> Push.pushDevices c now
  DropDevice who token -> writing db \c -> Push.dropDevice c who token
  FireArrival who rider minutes day -> writing db \c -> Push.fireArrival c who rider minutes day
  MarkPushed n sent now -> writing db \c -> Push.markPushed c n sent now
  PrunePushed now -> writing db \c -> Push.prunePushed c now
  TakeFinishedExports -> writing db Push.takeFinishedExports
  PushSwitch off now -> writing db \c -> Push.pushSwitch c off now
  IsAdmin who -> reading db \c -> Admin.isAdmin c who
  UnitsOf who -> reading db \c -> Units.unitsOf c who
  MotionSwitch -> reading db Motion.motionSwitch
  SetMotionSwitch rider on at -> writing db \c -> Motion.setMotionSwitch c rider on at
  OfferMotion who o at -> transaction db \c -> Motion.offerMotion c who o at
  StoreMotionPart who p at -> transaction db \c -> Motion.storeMotionPart c who p at
  MotionReady -> reading db Motion.motionReady
  MotionFile u -> alongside db \c -> Motion.motionFile c u
  MotionDone u -> writing db \c -> Motion.motionDone c u
  SetUnits who u at -> writing db \c -> Units.setUnits c who u at
  Admins -> reading db Admin.admins
  ChangeAdmin rider on by at -> transaction db \c -> Admin.setAdmin c rider on by at
  LogAdmin by device op args why at -> writing db \c -> Admin.logAdmin c by device op args why at
  CrewRosters -> reading db Crews.crewRosters
  ChangeCrew ch -> transaction db \c -> Crews.changeCrew c ch
