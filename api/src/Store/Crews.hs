-- | The crews: what each rider wants to hear about in each crew they are in,
-- and what a device is shown and may change of them.
--
-- A crew itself is still made by hand in the log, and the sync carries it to
-- the dwp database (db/run-events-sync); what a device can change is its own
-- rider's flags in a crew it is already in.
module Store.Crews
  ( crewRows
  , memberRows
  , crewViewsFor
  , setCrewFlags
  ) where

import           API.Check       (Check, refuse)
import           API.Crews       (CrewRow (..), CrewSet (..), CrewView (..), Flags (..),
                                  MemberRow (..), crewViews)
import           API.Types       (Device (..), Notify (..), Rider (..))
import           Data.Either     (rights)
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

-- | Every membership: a crew, a rider, and that rider's four flags for it. A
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
-- crew the rider isn't in is refused rather than created — a crew is made by
-- hand, and a device may only say what it already agreed to.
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
        execute c "UPDATE crew_members SET going = ?, started = ?, ended = ?, messages = ? WHERE crew = ? AND rider = ?"
          [ toField f.fGoing, toField f.fStarted, toField f.fEnded, toField f.fMessages
          , toField cs.setCrew, toField r ]
        n <- changes c
        if n == 0
          then pure (refuse "that crew's membership isn't where its id says it is")
          else pure <$> views c who (Just r)

-- | The list both routes answer with: the crews, every membership, and what
-- the device says of its own two. Nothing for a rider means no real crew.
views :: Conn -> Device -> Maybe Rider -> IO [CrewView]
views c who r = do
  cs <- crewRows c
  ms <- memberRows c
  switches <- queryOne c "SELECT * FROM push_devices WHERE device = ?" [toField who]
  pure (crewViews r (registered switches) (unregistered switches) cs ms)
  where
    registered s = flagsOf "going" "started" "ended" "messages" s
    unregistered s = flagsOf "unregistered_going" "unregistered_started" "unregistered_ended" "unregistered_messages" s
    -- push_devices keeps its switches as the 0s and 1s they have always
    -- been; a device that hasn't registered says nothing of its own, and so
    -- is off for both virtual crews
    flagsOf go st en me s = maybe mempty four s
      where
        four row = Flags (asNotify (col go row)) (asNotify (col st row))
                         (asNotify (col en row)) (asNotify (col me row))

asNotify :: Bool -> Notify
asNotify = \case
  True -> Notify
  False -> Ignore