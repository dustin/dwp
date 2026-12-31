-- | The crews: what each rider wants to hear about in each crew they are in,
-- and what a device is shown and may change of them.
--
-- A crew itself is made by an admin in the app ('changeCrew'), and the sync
-- carries it to the dwp database (db/run-events-sync); what any other device
-- can change is its own rider's flags in a crew it is already in.
module Store.Crews
  ( crewRows
  , memberRows
  , crewViewsFor
  , setCrewFlags
  , crewRosters
  , changeCrew
  ) where

import           API.Check       (Check, refuse)
import           API.Crews       (CrewChange (..), CrewId (..), CrewRoster, CrewRow (..),
                                  CrewSet (..), CrewView (..), Flags (..), MemberRow (..),
                                  Runs, activitiesJson, crewViews, downwindRuns, joined,
                                  nameTaken, rostersOf, runsOf, runsText)
import           API.Types       (Device (..), Notify (..), Rider (..))
import           Data.Either     (rights)
import           Data.Foldable   (for_)
import           Data.Maybe      (fromMaybe)
import           Data.List       (find)
import qualified Data.UUID.V4    as UUID4
import           Data.Text       (Text)
import           Store.Db        (Conn, Row, changes, col, colEither, execute, query, queryOne,
                                  toField)
import           Store.Events    (riderOf)

-- | Every crew, by its id and its name.
--
-- Crews are written by hand, so a row that doesn't read (an id that isn't a
-- uuid) is left out rather than thrown: one typo must not stop the push loop
-- or the sync for everyone (dwp #93, #94).
crewRows :: Conn -> IO [CrewRow]
crewRows c = rights . map crewOf <$> query c "SELECT * FROM crews ORDER BY name" []

-- | One crews row, or why it doesn't read.
crewOf :: Row -> Either String CrewRow
crewOf r = CrewRow <$> colEither "id" r <*> colEither "name" r

-- | Every membership: a crew, a rider, and that rider's five flags for it. A
-- crew with nobody in it says nothing and so is not here.
--
-- A membership that doesn't read (a crew id that isn't a uuid, a flag that
-- isn't @ignore@ or @notify@) is left out, as 'crewRows' leaves out a bad
-- crew: it says nothing, which a crew can always say, and every other device's
-- news, urgent help included, still goes out (dwp #94).
memberRows :: Conn -> IO [MemberRow]
memberRows c = rights . map memberOf <$> query c "SELECT * FROM crew_members ORDER BY crew, rider" []

-- | One crew_members row, or why it doesn't read.
memberOf :: Row -> Either String MemberRow
memberOf r =
  MemberRow
    <$> colEither "crew" r
    <*> colEither "rider" r
    <*> colEither "going" r
    <*> colEither "started" r
    <*> colEither "ended" r
    <*> colEither "messages" r
    <*> colEither "help" r
    <*> (runsOf <$> colEither "runs" r <*> colEither "activities" r)

-- * What a device is shown and may change

notLinked :: Text
notLinked = "this device isn't linked to a rider yet"

-- | What @POST /app/crews@ answers for a device: the crews its rider is in,
-- then the two that cover everyone.
--
-- A device that isn't linked to a rider is not refused here, unlike
-- everywhere else a rider's own data is asked for: the two crews that cover
-- everyone are this device's own switches and have no roster, so there is
-- nothing about a rider to withhold. Refusing the whole list left a guest
-- with an empty screen and no way to say what it wanted to hear.
crewViewsFor :: Conn -> Device -> IO (Check [CrewView])
crewViewsFor c who = riderOf c who >>= \r -> pure <$> views c who r

-- | What @POST /app/crews/flags@ changes, and answers with the list
-- @POST /app/crews@ gives: the crew, as this device's rider now says it. A
-- crew the rider isn't in is refused rather than joined — an admin puts a
-- rider in a crew, and a device may only say what it already agreed to.
setCrewFlags :: Conn -> Device -> CrewSet -> IO (Check [CrewView])
setCrewFlags c who cs = riderOf c who >>= \case
  Nothing -> pure (refuse notLinked)
  Just r -> do
    mine <- memberRows c
    -- The membership is looked for as the uuid it is, so a crew whose id is
    -- written in a form that parses but doesn't print back the same way would
    -- be found here and missed by the UPDATE below, which compares the text
    -- the column holds. 'changes' says which happened: an UPDATE that matched
    -- no row is not a change, and answering with a list that looks like it took
    -- is how that went unheard.
    if not (any (\m -> m.crew == cs.setCrew && m.rider == r) mine)
      then pure (refuse "not in that crew")
      else do
        let f = cs.setFlags
        -- help only when the app said it: an older one sends the four alone,
        -- and leaving it as it was keeps a call for help coming
        execute c "UPDATE crew_members SET going = ?, started = ?, ended = ?, messages = ?,\
                  \ help = CASE WHEN ? THEN ? ELSE help END WHERE crew = ? AND rider = ?"
          [ toField f.fGoing, toField f.fStarted, toField f.fEnded, toField f.fMessages
          , toField cs.setHelp, toField f.fHelp, toField cs.setCrew, toField r ]
        n <- changes c
        if n == 0
          then pure (refuse "that crew's membership isn't where its id says it is")
          else do
            -- which runs only when the app said: an older one doesn't know them
            for_ cs.setRuns \rs -> execute c
              "UPDATE crew_members SET runs = ?, activities = ? WHERE crew = ? AND rider = ?"
              [toField (runsText rs), toField (activitiesJson rs), toField cs.setCrew, toField r]
            pure <$> views c who (Just r)

-- | The list both routes answer with: the crews, every membership, and what
-- the device says of its own two. Nothing for a rider means no real crew.
views :: Conn -> Device -> Maybe Rider -> IO [CrewView]
views c who r = do
  cs <- crewRows c
  ms <- memberRows c
  switches <- queryOne c "SELECT * FROM push_devices WHERE device = ?" [toField who]
  pure (crewViews r (registered switches) (unregistered switches) cs ms)
  where
    registered s = (flagsOf "going" "started" "ended" "messages" "help" s, runsFrom "runs" "activities" s)
    unregistered s = ( flagsOf "unregistered_going" "unregistered_started" "unregistered_ended" "unregistered_messages" "unregistered_help" s
                     , runsFrom "unregistered_runs" "unregistered_activities" s )
    -- a device that hasn't registered is on the default (dwp #116)
    runsFrom :: Text -> Text -> Maybe Row -> Runs
    runsFrom rk ak = maybe downwindRuns \row -> runsOf (col rk row) (col ak row)
    -- push_devices keeps its switches as the 0s and 1s they have always
    -- been; a device that hasn't registered says nothing of its own, and so
    -- is off for both virtual crews (help included: it has nowhere to go)
    flagsOf go st en me he s = maybe mempty five s
      where
        -- unregistered_help is null for a device an older app registered:
        -- as help, as the push loop reads it
        five row = Flags (asNotify (col go row)) (asNotify (col st row))
                         (asNotify (col en row)) (asNotify (col me row))
                         (asNotify (fromMaybe (col "help" row) (col he row)))

asNotify :: Bool -> Notify
asNotify = \case
  True -> Notify
  False -> Ignore

-- * What admins change ("API.Admin")

-- | Every real crew with who is in it, for the admin controls.
crewRosters :: Conn -> IO [CrewRoster]
crewRosters c = rostersOf <$> crewRows c <*> memberRows c

-- | Do one admin change to a crew: the crew as it now stands (as it stood,
-- for a delete), or why not. A rider added who is already in the crew keeps
-- the flags they chose; only a new membership starts from 'joined'.
changeCrew :: Conn -> CrewChange -> IO (Check CrewRow)
changeCrew c = \case
  NewCrew n -> crewRows c >>= \cs ->
    if nameTaken cs Nothing n
      then pure (refuse taken)
      else do
        cid <- CrewId <$> UUID4.nextRandom
        execute c "INSERT INTO crews(id, name) VALUES (?, ?)" [toField cid, toField n]
        pure (Right (CrewRow cid n))
  RenameCrew cid n -> withCrew c cid \cs _ ->
    if nameTaken cs (Just cid) n
      then pure (refuse taken)
      else do
        execute c "UPDATE crews SET name = ? WHERE id = ?" [toField n, toField cid]
        landed (CrewRow cid n)
  DeleteCrew cid -> withCrew c cid \_ row -> do
    execute c "DELETE FROM crew_members WHERE crew = ?" [toField cid]
    execute c "DELETE FROM crews WHERE id = ?" [toField cid]
    landed row
  AddRider cid r -> withCrew c cid \_ row -> Right row <$ execute c
    "INSERT OR IGNORE INTO crew_members(crew, rider, going, started, ended, messages, help) VALUES (?, ?, ?, ?, ?, ?, ?)"
    [ toField cid, toField r, toField joined.fGoing, toField joined.fStarted
    , toField joined.fEnded, toField joined.fMessages, toField joined.fHelp ]
  RemoveRider cid r@(Rider who) -> withCrew c cid \_ row -> do
    execute c "DELETE FROM crew_members WHERE crew = ? AND rider = ?" [toField cid, toField r]
    n <- changes c
    pure (if n == 0 then refuse (who <> " isn't in that crew") else Right row)
  where
    taken = "there's already a crew called that"
    -- the crew is found by the uuid it reads as, but changed by the text the
    -- column holds, as 'setCrewFlags' says: a change that matched no row
    -- didn't happen, and mustn't be answered as if it had
    landed row = changes c >>= \n ->
      pure (if n == 0 then refuse "that crew's id isn't written as it reads" else Right row)

-- | Go on with a real crew (and every crew, for a name check), or refuse.
withCrew :: Conn -> CrewId -> ([CrewRow] -> CrewRow -> IO (Check CrewRow)) -> IO (Check CrewRow)
withCrew c cid k = crewRows c >>= \cs ->
  maybe (pure (refuse "no such crew")) (k cs) (find (\r -> r.crew == cid) cs)
