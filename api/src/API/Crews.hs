-- | Crews: a named set of riders who hear about each other's going, start,
-- end, messages and calls for help. A crew is an id, a name and a roster; everything that
-- decides who is told lives on the membership, so each rider says for
-- themselves what they want to hear about in each crew they are in.
--
-- What a rider hears is the *any* of the crews in play: 'Flags' is a monoid
-- whose '<>' turns a kind on when either side has it on, and 'mempty' (every
-- kind 'API.Types.Ignore') is what a membership that says nothing about a
-- kind contributes. So folding a device's own switch with its memberships
-- needs no case for "it is in no crew", which a 'Bool' would.
--
-- Two crews cover the riders no real crew has, each with the same five flags:
-- "any registered user", which is a device's own switches, and "unregistered
-- users", which is the same five for a rider we don't know. Neither has a row
-- or a roster, so both are made here.
module API.Crews
  ( CrewId (..)
  , Flags (..)
  , CrewRow (..)
  , Member (..)
  , MemberRow (..)
    -- * Which runs a crew hears about
  , Runs (..)
  , downwindRuns
  , counts
  , runsText
  , runsOf
  , activitiesJson
  , runsJson
  , parseRuns
    -- * Who a crew speaks for
  , covered
  , memberships
    -- * The crews that cover everyone
  , registeredCrew
  , unregisteredCrew
    -- * What the apps are shown
  , CrewView (..)
  , crewViews
    -- * Changing a real crew
  , CrewSet (..)
  , parseCrewSet
  , maxBody
    -- * Admins' changes to crews
  , CrewChange (..)
  , CrewRoster (..)
  , rostersOf
  , crewName
  , nameTaken
  , joined
  , rosterRiders
  ) where

import           API.Check       (Check, asList, asText, field, has, isTrue, keep, orRefuse,
                                  refuse)
import           API.Types       (Notify (..), Rider (..), notifyText)
import           Control.Monad   ((>=>))
import           Data.Aeson      (FromJSON (..), Object, ToJSON (..), Value (..), decodeStrict,
                                  encode, object, (.=))
import           Data.Aeson.Types (Pair, typeMismatch)
import qualified Data.ByteString.Lazy as LBS
import           Data.Char       (isAsciiLower, isDigit)
import qualified Data.Map.Strict as M
import qualified Data.Set        as Set
import           Data.Maybe      (fromMaybe)
import           Data.Set        (Set)
import           Data.Text       (Text)
import qualified Data.Text       as T
import qualified Data.Text.Encoding as TE
import           Data.UUID       (UUID, fromText, nil, toText)

-- | A crew's body is small: a crew and five flags.
maxBody :: Int
maxBody = 4 * 1024

-- | A crew's id: a uuid, as both databases declare it, and as a crew is known
-- by rather than by its name — so a name can be changed without repointing a
-- membership.
newtype CrewId = CrewId UUID
  deriving stock (Eq, Ord, Show)

instance ToJSON CrewId where
  toJSON (CrewId u) = String (toText u)

instance FromJSON CrewId where
  parseJSON v = case v of
    String t -> case fromText t of
      Just u -> pure (CrewId u)
      Nothing -> typeMismatch "a uuid" v
    _ -> typeMismatch "a uuid" v

-- | What a rider wants to hear about in a crew.
data Flags = Flags
  { fGoing    :: Notify -- ^ a rider saying they're going (or not going) to a run
  , fStarted  :: Notify -- ^ a rider starting a run
  , fEnded    :: Notify -- ^ a run finishing, or going quiet
  , fMessages :: Notify -- ^ quick messages from a rider in the crew
  , fHelp     :: Notify -- ^ a rider in the crew asking for help (and their message after it)
  }
  deriving stock (Eq, Show)

instance Semigroup Flags where
  a <> b = Flags (a.fGoing <> b.fGoing) (a.fStarted <> b.fStarted)
                 (a.fEnded <> b.fEnded) (a.fMessages <> b.fMessages) (a.fHelp <> b.fHelp)

instance Monoid Flags where
  mempty = Flags Ignore Ignore Ignore Ignore Ignore

-- | A rider's membership of a crew: what they want to hear about in it, and
-- the rest of the crew, since a crew only speaks for its own.
data Member = Member
  { crew    :: CrewId -- ^ which crew, by its id rather than its name
  , members :: Set Rider -- ^ everyone in the crew
  , flags   :: Flags
  , runs    :: Runs -- ^ which of their runs it hears about (dwp #116)
  }

-- | A crews row, as the sync sends it. The id is what 'crew_members' points
-- at; the name is what a person reads, and nothing here decides anything by
-- it.
data CrewRow = CrewRow
  { crew :: CrewId
  , name :: Text
  }

instance ToJSON CrewRow where
  toJSON c = object ["id" .= c.crew, "name" .= c.name]

-- | A crew_members row, as the store reads it and as the sync sends it: the
-- five flags flat, one row per rider in a crew.
data MemberRow = MemberRow
  { crew     :: CrewId
  , rider    :: Rider
  , going    :: Notify
  , started  :: Notify
  , ended    :: Notify
  , messages :: Notify
  , help     :: Notify
  , runs     :: Runs
  }

-- | To the sync, which keeps the flags as the log does — 'ignore' or
-- 'notify', not the booleans the apps are sent. A warehouse full of 1s and 0s
-- is the boolean blindness 'API.Types.Notify' is here to end, and this is the
-- half of it people actually query.
instance ToJSON MemberRow where
  toJSON m = object
    [ "crew" .= m.crew, "rider" .= m.rider, "going" .= notifyText m.going
    , "started" .= notifyText m.started, "ended" .= notifyText m.ended
    , "messages" .= notifyText m.messages, "help" .= notifyText m.help
    , "runs" .= runsText m.runs, "activities" .= fmap Set.toList m.runs.activities ]

-- * Which runs a crew hears about

-- | Which of its riders' runs a crew hears about (dwp #116): downwinds only,
-- or any run, and of those only some activities, or any. It narrows starts,
-- finishes, new destinations and quick messages; never a call for help or
-- the message after one, and never a plan, which says no activity.
--
-- A run whose app said nothing of being a downwind counts as one, as the
-- went count has it; one whose app said no activity is any activity's, so
-- an older app's runs are still heard.
data Runs = Runs
  { downwindOnly :: Bool
  , activities   :: Maybe (Set Text) -- ^ activity slugs (sup_foil, wing, …); Nothing: any
  }
  deriving stock (Eq, Show)

-- | What a crew hears about until its rider says otherwise: downwinds of any
-- kind (Dustin 2026-12-30), the existing crews too.
downwindRuns :: Runs
downwindRuns = Runs {downwindOnly = True, activities = Nothing}

-- | Whether a run (whether it's a downwind, and its activity, as its app
-- said them) is one these runs take in.
counts :: Runs -> Maybe Bool -> Maybe Text -> Bool
counts rs downwind activity = downwindOk && activityOk
  where
    downwindOk = not rs.downwindOnly || downwind /= Just False
    activityOk = case (rs.activities, activity) of
      (Just as, Just a) -> Set.member a as
      _                 -> True

-- | As the log and the warehouse keep the downwind half: @downwind@ or @all@.
runsText :: Runs -> Text
runsText rs = if rs.downwindOnly then "downwind" else "all"

-- | The activities half as the log keeps it: a JSON list, or null for any.
activitiesJson :: Runs -> Maybe Text
activitiesJson rs = TE.decodeUtf8 . LBS.toStrict . encode . Set.toList <$> rs.activities

-- | Back from the two columns. Anything but @all@ is downwinds only, the
-- default; a list that doesn't read is any activity.
runsOf :: Text -> Maybe Text -> Runs
runsOf r as = Runs
  { downwindOnly = r /= "all"
  , activities = Set.fromList <$> (as >>= decodeStrict . TE.encodeUtf8) }

-- | To the apps: @downwind_only@ and @activities@ (null: any).
runsJson :: Runs -> [Pair]
runsJson rs = ["downwind_only" .= rs.downwindOnly, "activities" .= fmap Set.toList rs.activities]

-- | A body's runs under a prefix ("" or @unregistered_@): Nothing when it
-- says no @downwind_only@ (an older app), which leaves them as they are.
-- @activities@ is a list of at most 'maxActivities' slugs, or null (or
-- missing) for any; an empty list is any too, since none would hear nothing.
parseRuns :: Text -> Object -> Check (Maybe Runs)
parseRuns prefix o
  | not (has (prefix <> "downwind_only") o) = Right Nothing
  | otherwise = do
      as <- case field (prefix <> "activities") o of
        Nothing -> Right Nothing
        Just Null -> Right Nothing
        Just v -> Just <$> orRefuse (prefix <> "activities is a list of at most " <> T.pack (show maxActivities) <> " activity names")
          (asList v >>= keep ((<= maxActivities) . length) >>= traverse (asText >=> keep slug))
      pure (Just Runs
        { downwindOnly = isTrue (field (prefix <> "downwind_only") o)
        , activities = case as of
            Just xs@(_ : _) -> Just (Set.fromList xs)
            _               -> Nothing })
  where
    slug t = not (T.null t) && T.length t <= 40 && T.all (\ch -> ch == '_' || isAsciiLower ch || isDigit ch) t

-- | More activities than there are would be a mistake.
maxActivities :: Int
maxActivities = 30

-- | Whether a crew has a rider. A crew only speaks for its own: a membership
-- in it says "we want to hear about *our* riders' runs", not about everyone's.
covered :: Rider -> Member -> Bool
covered r m = Set.member r m.members

-- | What a rider says in the crews they are in. A device that isn't linked to
-- a rider is in no crew, and so says nothing anywhere.
memberships :: Maybe Rider -> [MemberRow] -> [Member]
memberships own rows =
  [ Member {crew = r.crew, members = M.findWithDefault Set.empty r.crew rosters, flags = flagsOf r, runs = r.runs}
  | r <- rows
  , maybe False (\o -> o == r.rider) own ]
  where
    -- the crew's whole roster, so 'covered' can tell whether a crew has a
    -- rider. Crews are small, but reading one off a Map beats reading it off
    -- each of its own rows.
    rosters = M.fromListWith (<>) [(r.crew, Set.singleton r.rider) | r <- rows]
    flagsOf r = Flags r.going r.started r.ended r.messages r.help

-- * The crews that cover everyone

-- | Every rider we know who is in no real crew. It is what a device says for
-- itself, so its flags are the device's own five switches; it has no row and
-- no roster.
registeredCrew :: CrewId
registeredCrew = reserved "00000000-0000-0000-0000-000000000001"

-- | A rider we don't know: a device that hasn't named itself, or one live
-- under a made-up name. A crew like the rest, with the same five flags, but
-- no roster to write one for; its id is reserved as 'registeredCrew's is.
unregisteredCrew :: CrewId
unregisteredCrew = reserved "00000000-0000-0000-0000-000000000002"

-- | A reserved id: nil but for the last digit, which a uuid made at random
-- never picks, so a crew made by hand can never be given one by accident.
-- Written as text because "Data.UUID" has no way to build one from words.
reserved :: Text -> CrewId
reserved t = CrewId (fromMaybe nil (fromText t))

-- * What the apps are shown

-- | A crew as the app is shown it: the real ones and the two virtual ones in
-- one list, so the screen has one thing to lay out. The riders are the
-- crew's roster, empty for a virtual crew, which has none to give.
data CrewView = CrewView
  { cvId     :: CrewId
  , cvName   :: Text
  , cvRiders :: [Rider]
  , cvFlags  :: Flags
  , cvRuns   :: Runs
  }
  deriving stock (Eq, Show)

-- | Every crew says which of the two it is that covers everyone, or nothing
-- at all if it is real, so an app can describe it without knowing the
-- reserved ids.
instance ToJSON CrewView where
  toJSON c = object $
    [ "id" .= c.cvId, "name" .= c.cvName, "riders" .= c.cvRiders, "virtual" .= virtual c.cvId ]
      <> [ "going" .= c.cvFlags.fGoing, "started" .= c.cvFlags.fStarted
         , "ended" .= c.cvFlags.fEnded, "messages" .= c.cvFlags.fMessages, "help" .= c.cvFlags.fHelp ]
      <> runsJson c.cvRuns
    where
      virtual cid
        | cid == registeredCrew = Just ("registered" :: Text)
        | cid == unregisteredCrew = Just "unregistered"
        | otherwise = Nothing

-- | The crews to show a device: the ones its rider is in, then the two that
-- cover everyone. 'own' is the device's own switches, which are the
-- registered crew's, and 'unknown' is the unregistered crew's.
--
-- Nothing is the device's rider: it is a guest, in no real crew, and gets
-- only the two. Those are the device's own switches and ask nothing of a
-- rider, so refusing the whole list left a guest with no way to say what it
-- wanted to hear at all.
crewViews :: Maybe Rider -> (Flags, Runs) -> (Flags, Runs) -> [CrewRow] -> [MemberRow] -> [CrewView]
crewViews own (ownFlags, ownRuns) (unknown, unknownRuns) crews members =
  [ CrewView {cvId = m.crew, cvName = named m.crew, cvRiders = Set.toList m.members, cvFlags = m.flags, cvRuns = m.runs}
  | m <- memberships own members ]
    <> [ CrewView {cvId = registeredCrew, cvName = "Any Registered User", cvRiders = [], cvFlags = ownFlags, cvRuns = ownRuns}
       , CrewView {cvId = unregisteredCrew, cvName = "Unregistered users", cvRiders = [], cvFlags = unknown, cvRuns = unknownRuns} ]
  where
    names = M.fromList [(r.crew, r.name) | r <- crews]
    named cid = M.findWithDefault "?" cid names

-- * Changing a real crew

-- | What @POST /app/crews/flags@ changes: one real crew's flags. The two
-- virtual crews are not here — they are this device's own switches, which
-- @POST /app/push@ carries and the registration reply echoes.
--
-- 'setHelp' says whether the body said @help@ at all. An app from before help
-- was a crew's flag sends only the four, and that must leave the crew's help
-- as it was (on, unless the rider turned it off) rather than turn it off:
-- then 'setFlags'' 'fHelp' is not used.
data CrewSet = CrewSet
  { setCrew  :: CrewId
  , setFlags :: Flags
  , setHelp  :: Bool
  , setRuns  :: Maybe Runs -- ^ which runs, when the app said (dwp #116); Nothing keeps them
  }
  deriving stock (Eq, Show)

-- | A signed @POST /app/crews/flags@ body: the crew, and all four flags as
-- the booleans the apps send. All four, so a body that meant to turn one off
-- doesn't turn the rest off with it. @help@, the fifth, may be left out (an
-- older app): it is then kept as it is.
parseCrewSet :: Object -> Check CrewSet
parseCrewSet o = do
  cid <- orRefuse "crew is a uuid" (fmap CrewId (field "crew" o >>= asText >>= fromText))
  _ <- traverse must kinds
  runs <- parseRuns "" o
  pure CrewSet
    { setCrew = cid
    , setFlags = Flags (switchOf o "going") (switchOf o "started") (switchOf o "ended") (switchOf o "messages") (switchOf o "help")
    , setHelp = has "help" o
    , setRuns = runs }
  where
    kinds = ["going", "started", "ended", "messages"]
    -- as API.Push.switchOf has it: a JSON true, missing or anything else off
    switchOf body k = if isTrue (field k body) then Notify else Ignore
    must k = if has k o then Right () else refuse "a crew's flags are going, started, ended and messages (and help)"

-- * Admins' changes to crews

-- | What an admin does to a real crew from the app ("API.Admin"): make one,
-- rename it, delete it, or add or take away a rider. The two virtual crews
-- have no row, so none of these can reach them.
data CrewChange
  = NewCrew Text -- ^ a crew with this name and nobody in it
  | RenameCrew CrewId Text
  | DeleteCrew CrewId -- ^ the crew and every membership of it
  | AddRider CrewId Rider -- ^ with 'joined' flags; a rider already in keeps their own
  | RemoveRider CrewId Rider
  deriving stock (Eq, Show)

-- | A real crew as the admin controls list it: its id, its name, and who is
-- in it. What each rider hears is theirs to say, so it isn't here.
data CrewRoster = CrewRoster
  { crew   :: CrewId
  , name   :: Text
  , riders :: [Rider]
  }
  deriving stock (Eq, Show)

instance ToJSON CrewRoster where
  toJSON r = object ["id" .= r.crew, "name" .= r.name, "riders" .= r.riders]

-- | Every crew with its roster, by name. A crew with nobody in it is listed
-- too: an admin has to see it to fill it.
rostersOf :: [CrewRow] -> [MemberRow] -> [CrewRoster]
rostersOf crews members =
  [ CrewRoster {crew = c.crew, name = c.name, riders = Set.toList (M.findWithDefault Set.empty c.crew byCrew)}
  | c <- crews ]
  where
    byCrew = M.fromListWith (<>) [(m.crew, Set.singleton m.rider) | m <- members]

-- | A crew's name as an admin typed it: trimmed, 1 to 40 characters.
crewName :: Text -> Maybe Text
crewName t
  | T.null n || T.length n > 40 = Nothing
  | otherwise = Just n
  where
    n = T.strip t

-- | Whether another crew (not the one named, when renaming) already has this
-- name, whatever its case: two crews shown the same way can't be told apart
-- on a phone.
nameTaken :: [CrewRow] -> Maybe CrewId -> Text -> Bool
nameTaken crews self n = any clash crews
  where
    clash c = T.toCaseFold c.name == T.toCaseFold n && Just c.crew /= self

-- | What a rider an admin adds to a crew hears in it: all four. They were
-- put in it to hear about it, and they turn off what they don't want on the
-- crew's own page.
joined :: Flags
joined = Flags Notify Notify Notify Notify Notify

-- | Who is in each crew, crew by crew: whose messages reach whom
-- ("Live.Feed" 'crewmatesOf').
rosterRiders :: [CrewRoster] -> [[Rider]]
rosterRiders = map (.riders)
