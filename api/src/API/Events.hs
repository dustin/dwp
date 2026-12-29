-- | Run plans and ratings from the apps: what a signed
-- @POST /app/events@ carries, how it's checked, and what a device is told
-- back about itself.
--
-- A run is @YYYY-MM-DD/<spot>/HH@: the HST day, the spot and the hour it
-- starts. Each device has its own counter (@seq@); the state of a run is,
-- per device and kind, the event with the highest seq, and between a
-- rider's devices the latest @ts@.
module API.Events
  ( -- * Commands
    Cmd (..)
  , cmdText
  , parseCmd
  , Kind (..)
  , kindOf
  , fromDevice
    -- * Runs
  , spots
  , checkRun
  , runSpot
  , runDay
    -- * A batch
  , Event (..)
  , EventBatch (..)
  , Asking (..)
  , parseBatch
  , maxBody
  , maxBatch
  , maxDevices
  , maxAge
  , maxAhead
  , wentAfter
    -- * Linking by code
  , DeviceKind (..)
  , deviceKind
  , kindName
  , linkCode
  , codeLength
    -- * Names
  , nameProblem
  , agentVer
    -- * What a device is told
  , AccountStatus (..)
  , Account (..)
  , Mine (..)
    -- * The log
  , StoredEvent (..)
  , DeviceRow (..)
  , DeviceCall (..)
  , PeopleAction (..)
  , parseAction
  , claimTtl
    -- * Test devices
  , testDevice
  , staleTest
  , forgotten
  , testKeep
  ) where

import           API.Check
import           API.Time   (IsoProblem (..), isoSeconds, parseIso)
import           API.Types  (Device (..), Rider (..))
import           Data.Aeson (Object, ToJSON (..), Value, object, (.=))
import           Data.Char  (isAsciiLower, isDigit)
import           Data.Maybe (catMaybes, fromMaybe, isJust)
import           Data.Text  (Text)
import qualified Data.Text  as T
import           Data.Time  (NominalDiffTime, UTCTime, addUTCTime, nominalDay,
                             zonedTimeToUTC)

-- * Commands

-- | Everything an event can say. A device may send all of them, but the
-- outcomes ('Went', 'DidntGo', 'ClearOutcome') are the server's alone now
-- (a recorded run says went): from a device they're acked and dropped.
data Cmd = Going | NotGoing | Went | DidntGo | Rate | ClearOutcome | ClearRate
  deriving stock (Eq, Show, Enum, Bounded)

cmdText :: Cmd -> Text
cmdText = \case
  Going -> "going"
  NotGoing -> "not-going"
  Went -> "went"
  DidntGo -> "didnt-go"
  Rate -> "rate"
  ClearOutcome -> "clear-outcome"
  ClearRate -> "clear-rate"

parseCmd :: Text -> Maybe Cmd
parseCmd t = lookup t [(cmdText c, c) | c <- [minBound ..]]

instance ToJSON Cmd where
  toJSON = toJSON . cmdText

-- | What a command is about: one state per run and kind.
data Kind = Plan | Outcome | Rating
  deriving stock (Eq, Ord, Show)

kindOf :: Cmd -> Kind
kindOf = \case
  Going -> Plan
  NotGoing -> Plan
  Went -> Outcome
  DidntGo -> Outcome
  ClearOutcome -> Outcome
  Rate -> Rating
  ClearRate -> Rating

-- | Whether a device's event is kept (outcomes from devices are not).
fromDevice :: Cmd -> Bool
fromDevice = (`notElem` [Went, DidntGo, ClearOutcome])

-- * Runs

spots :: [Text]
spots = ["kihei", "maliko"]

-- | @YYYY-MM-DD/<spot>/HH@ with a known spot.
checkRun :: Text -> Bool
checkRun t = case T.splitOn "/" t of
  [d, s, h] -> isDay d && s `elem` spots && T.length h == 2 && T.all isDigit h
  _         -> False
  where
    isDay d = T.length d == 10 && and (zipWith ok "dddd-dd-dd" (T.unpack d))
    ok 'd' c  = isDigit c
    ok want c = want == c

runSpot :: Text -> Text
runSpot t = T.splitOn "/" t !! 1

-- | The run's day, as text (YYYY-MM-DD).
runDay :: Text -> Text
runDay = T.take 10

-- * A batch

-- | A signed batch's body.
maxBody :: Int
maxBody = 64 * 1024

maxBatch, maxDevices :: Int
maxBatch = 100
maxDevices = 4

-- | Older signed events are refused; device clocks run a little fast.
maxAge, maxAhead :: NominalDiffTime
maxAge = 2 * nominalDay
maxAhead = 10 * 60

-- | How long a recorded run goes on before it counts as went.
wentAfter :: NominalDiffTime
wentAfter = 10 * 60

-- | One checked event: @ts@ kept as the device wrote it (to the second,
-- with its offset).
data Event = Event {seq :: Int, ts :: Text, cmd :: Cmd, run :: Text, at :: Maybe Text, score :: Maybe Int}
  deriving stock (Eq, Show)

-- | @{key, events, claim?, devices?}@: a claim is a name the device asks
-- for, with what it says about itself ('Asking'); devices are the ones a
-- phone vouches for (its watch).
data EventBatch = EventBatch {events :: [Event], asking :: Maybe Asking, devices :: [Device]}
  deriving stock (Eq, Show)

-- | Asking for a name, and what the app says about itself alongside it, so
-- a room admin can see who is turning up and on what. Everything but the
-- name is optional and old apps don't send it.
data Asking = Asking
  { name  :: Text        -- ^ the name asked for, as the app wrote it
  , via   :: Maybe Text -- ^ how they heard about downwind.pro
  , model :: Maybe Text -- ^ the device's model
  , os    :: Maybe Text -- ^ its OS version
  , ver   :: Maybe Text -- ^ the app's version
  , kind  :: Maybe DeviceKind -- ^ a browser or a command line client (dwp #97); the apps say nothing
  }
  deriving stock (Eq, Show)

-- | Check a whole batch: one bad event refuses all of it.
parseBatch :: UTCTime -> Value -> Check EventBatch
parseBatch now v = do
  o <- orRefuse "body must be {key, events}" (asObject v)
  evs <- orRefuse ("events must be a list of at most " <> tshow maxBatch)
    (field "events" o >>= asList >>= keep ((<= maxBatch) . length))
  events <- traverse (parseEvent now) evs
  asking <- case field "claim" o of
    -- what the app says about itself never refuses a batch: a model string
    -- that's too long or not text is left out rather than costing the name
    Nothing -> Right Nothing
    Just raw -> Just . askingOf o <$> orRefuse "claim is a name" (asText raw)
  devices <- orRefuse ("devices is a list of at most " <> tshow maxDevices <> " device hashes")
    (maybe (Just []) (\d -> asList d >>= traverse device >>= keep ((<= maxDevices) . length)) (field "devices" o))
  pure EventBatch {events, asking, devices}
  where
    askingOf o name = Asking
      { name, via = brief "via" 200 o, model = brief "model" 80 o, os = brief "os" 40 o, ver = brief "ver" 40 o
      , kind = field "kind" o >>= asText >>= deviceKind }
    brief k limit o = fmap (T.take limit) (field k o >>= asText)
    device d = Device <$> (asText d >>= keep (\t -> T.length t == 32 && T.all isHex t))
    isHex c = isDigit c || c `elem` ("abcdef" :: String)

parseEvent :: UTCTime -> Value -> Check Event
parseEvent now v = do
  o <- orRefuse "an event is an object" (asObject v)
  cmd <- orRefuse ("unknown cmd " <> pyRepr (field "cmd" o)) (field "cmd" o >>= asText >>= parseCmd)
  run <- orRefuse ("bad run " <> pyRepr (field "run" o)) (field "run" o >>= asText >>= keep checkRun)
  counter <- orRefuse "seq must be a positive integer" (field "seq" o >>= asInt >>= keep (>= 1))
  zoned <- either problem Right . parseIso =<< orRefuse "bad ts" (field "ts" o >>= asText)
  inRange (zonedTimeToUTC zoned)
  at <- if cmd == Going then Just <$> orRefuse "going needs at: HH:MM" (field "at" o >>= asText >>= clock) else Right Nothing
  score <- if cmd == Rate then Just <$> orRefuse "rate needs score 0-10" (field "score" o >>= asInt >>= keep (\s -> s >= 0 && s <= 10)) else Right Nothing
  pure Event {seq = counter, ts = isoSeconds zoned, cmd, run, at, score}
  where
    problem = \case
      NoOffset -> refuse "ts needs an offset"
      NotIso -> refuse "bad ts"
    inRange t
      | addUTCTime (negate maxAge) now <= t && t <= addUTCTime maxAhead now = Right ()
      | otherwise = refuse "ts out of range"
    clock t = case T.splitOn ":" t of
      [h, m]
        | T.length h == 2, T.length m == 2, T.all isDigit (h <> m), digits h < 24, digits m < 60 -> Just t
      _ -> Nothing
    digits = T.foldl' (\n c -> n * 10 + fromEnum c - fromEnum '0') (0 :: Int)

-- * Linking by code

-- | What a device that isn't one of the apps says it is when it asks for a
-- name (dwp #97): a browser on a rider's site, or a command line client.
-- Shown in the bot's @!people@ and its claim posts.
data DeviceKind = Browser | Cli
  deriving stock (Eq, Show, Enum, Bounded)

instance ToJSON DeviceKind where
  toJSON = toJSON . kindName

-- | As it's stored and sent.
kindName :: DeviceKind -> Text
kindName = \case
  Browser -> "browser"
  Cli -> "cli"

-- | A kind by its name; anything else is no kind at all (an app).
deviceKind :: Text -> Maybe DeviceKind
deviceKind = \case
  "browser" -> Just Browser
  "cli" -> Just Cli
  _ -> Nothing

-- | How many hex digits of a device's hash its link code is.
codeLength :: Int
codeLength = 8

-- | The code a linked phone was given to link a browser or command line
-- client with (@POST /app/link {key, code}@): the first 'codeLength' hex
-- digits of that device's hash, as the browser shows them. Spaces and dashes
-- are left out and case doesn't matter, so @A3F9-12BC@ will do.
linkCode :: Object -> Check Text
linkCode o = orRefuse ("code is the " <> tshow codeLength <> " letters and digits the browser shows")
  (field "code" o >>= asText >>= keep shaped . T.toLower . T.filter (`notElem` (" -" :: String)))
  where
    shaped t = T.length t == codeLength && T.all (\c -> isDigit c || c `elem` ("abcdef" :: String)) t

-- * Names

-- | Why a name can't be claimed or linked, or Nothing: 2-20 lowercase
-- letters, digits or -, starting with a letter, and not one of the names
-- that are (or may become) downwind.pro hosts.
-- | The app version a call's User-Agent says, in the form the apps give it
-- when they ask for a name ("1.0.1941"): from our apps' own
-- "DownwindPro-phone/1.0.1941 (...)", or from iOS's default
-- "DwpPhone/41 CFNetwork/... Darwin/...", which carries only the build and
-- so keeps the version before it (@old@'s, "1.0" with none). Nothing from
-- any other agent (a browser, an old Android build's "Dalvik/2.1.0").
agentVer :: Maybe Text -> Text -> Maybe Text
agentVer old agent
  | Just rest <- T.stripPrefix "DownwindPro-" lead
  , ver <- T.drop 1 (T.dropWhile (/= '/') rest)
  , not (T.null ver) = Just ver
  | " CFNetwork/" `T.isInfixOf` agent
  , build <- snd (T.breakOnEnd "/" lead)
  , not (T.null build) && T.all isDigit build = Just (short <> "." <> build)
  | otherwise = Nothing
  where
    lead = T.takeWhile (/= ' ') agent
    short = case T.dropWhileEnd (== '.') (T.dropWhileEnd (/= '.') (fromMaybe "" old)) of
      "" -> "1.0"
      s -> s

nameProblem :: Text -> Maybe Text
nameProblem name
  | not shaped = Just "2-20 letters, digits or -, starting with a letter"
  | name `elem` reserved = Just "that name is reserved"
  | otherwise = Nothing
  where
    shaped = case T.uncons name of
      Just (c, rest) -> isAsciiLower c && T.length rest >= 1 && T.length rest <= 19 && T.all (\x -> isAsciiLower x || isDigit x || x == '-') rest
      Nothing -> False
    reserved =
      [ "api", "www", "hub", "admin", "root", "mail", "live", "cams", "cam", "db", "cdn", "static", "app", "apps"
      , "dwp", "downwind", "help", "status", "login", "auth", "account", "support", "test", "dev", "staging"
      , "ns", "ns1", "ns2", "smtp", "imap", "ftp", "bot", "matrix" ]

-- | A claim nobody answers expires; the app can ask again.
claimTtl :: NominalDiffTime
claimTtl = nominalDay

-- * What a device is told

data AccountStatus = Pending | Linked | Refused | Expired
  deriving stock (Eq, Show)

instance ToJSON AccountStatus where
  toJSON = toJSON @Text . \case
    Pending -> "pending"
    Linked -> "linked"
    Refused -> "refused"
    Expired -> "expired"

-- | Where a device stands: @{name, status, why?}@ ('Nothing' is @{}@).
data Account = Account {name :: Text, status :: AccountStatus, why :: Maybe Text}
  deriving stock (Eq, Show)

instance ToJSON Account where
  toJSON a = object (["name" .= a.name, "status" .= a.status] <> catMaybes [("why" .=) <$> a.why])

-- | The latest a device's group said (or the server inferred) about a run,
-- per kind, for today and yesterday.
data Mine = Mine {run :: Text, cmd :: Cmd, at :: Maybe Text, score :: Maybe Int}
  deriving stock (Eq, Show)

instance ToJSON Mine where
  toJSON m = object ["run" .= m.run, "cmd" .= m.cmd, "at" .= m.at, "score" .= m.score]

-- * The log

-- | An events row, as the sync reads it.
data StoredEvent = StoredEvent
  { id       :: Int
  , device   :: Device
  , seq      :: Int
  , ts       :: Text
  , received :: Text
  , cmd      :: Text
  , run      :: Text
  , at       :: Maybe Text
  , score    :: Maybe Int
  }
  deriving stock (Eq, Show)

instance ToJSON StoredEvent where
  toJSON e = object
    [ "id" .= e.id, "device" .= e.device, "seq" .= e.seq, "ts" .= e.ts, "received" .= e.received
    , "cmd" .= e.cmd, "run" .= e.run, "at" .= e.at, "score" .= e.score ]

-- | A device as the bot's @!people@ and the sync see it (a devices row with
-- what its events say). @via@, @model@, @os@, @ver@ and @ip@ are what the
-- device said about itself when it asked for a name. @seen@ and @agent@ are
-- its latest signed call and the User-Agent it came with; @calls@ says what
-- each kind of call was made with ('DeviceCall').
data DeviceRow = DeviceRow
  { device    :: Device
  , first     :: Maybe Text
  , last      :: Maybe Text
  , n         :: Int
  , runs      :: Maybe Text
  , hidden    :: Int
  , quiet     :: Int
  , note      :: Maybe Text
  , rider     :: Maybe Rider
  , claim     :: Maybe Text
  , refused   :: Maybe Text
  , vouchedBy :: Maybe Device
  , claimed   :: Maybe Text
  , why       :: Maybe Text
  , changed   :: Maybe Text
  , via       :: Maybe Text
  , model     :: Maybe Text
  , os        :: Maybe Text
  , ver       :: Maybe Text
  , ip        :: Maybe Text
  , kind      :: Maybe Text -- ^ browser or cli, for a device that isn't an app (dwp #97)
  , seen      :: Maybe Text -- ^ its latest signed call, HST ISO
  , agent     :: Maybe Text -- ^ that call's User-Agent: the app, its build, the OS
  , calls     :: [DeviceCall]
  }
  deriving stock (Eq, Show)

-- | One kind of signed call from a device, with one User-Agent: when it was
-- first and last made that way, and how many times.
data DeviceCall = DeviceCall
  { path  :: Text
  , agent :: Text -- ^ "" when it sent none
  , first :: Text
  , last  :: Text
  , n     :: Int
  }
  deriving stock (Eq, Show)

instance ToJSON DeviceCall where
  toJSON d = object ["path" .= d.path, "agent" .= d.agent, "first" .= d.first, "last" .= d.last, "n" .= d.n]

instance ToJSON DeviceRow where
  toJSON p = object
    [ "device" .= p.device, "first" .= p.first, "last" .= p.last, "n" .= p.n, "runs" .= p.runs
    , "hidden" .= p.hidden, "quiet" .= p.quiet, "note" .= p.note, "rider" .= p.rider, "claim" .= p.claim, "refused" .= p.refused
    , "vouched_by" .= p.vouchedBy, "claimed" .= p.claimed, "why" .= p.why, "changed" .= p.changed
    , "via" .= p.via, "model" .= p.model, "os" .= p.os, "ver" .= p.ver, "ip" .= p.ip, "kind" .= p.kind
    , "seen" .= p.seen, "agent" .= p.agent, "calls" .= p.calls, "test" .= testDevice p ]

-- * Test devices

-- | A device for trying the apps, not a rider's own phone or watch: one
-- linked to (or asking for) a test rider, or a simulator or emulator by
-- its model or any User-Agent it called with. Old installs that gave
-- neither can't be told from a real device, so they never are.
testDevice :: DeviceRow -> Bool
testDevice p = any testRider (catMaybes [riderName <$> p.rider, p.claim])
  || any simulated (catMaybes [p.model, p.agent] <> map (\c -> c.agent) p.calls)
  where
    riderName (Rider r) = r

-- | The bot's test riders (app_people.TEST_RIDERS: test-user*, testrider*).
testRider :: Text -> Bool
testRider r = any (`T.isPrefixOf` r) ["test-user", "testrider", "testuser", "test-rider"]

-- | A model or User-Agent that says simulator or emulator: Apple's
-- simulators give the Mac's CPU where a device gives "iPhone18,1", and
-- Android's emulators are "sdk_gphone64_arm64", "sdk_gwear_x86_64",
-- "Android SDK built for x86" and the like.
simulated :: Text -> Bool
simulated t = l `elem` ["arm64", "x86_64", "i386"]
  || any (`T.isInfixOf` l) ["; arm64)", "; x86_64)", "; i386)", "sdk_g", "google_sdk", "android sdk built for", "emulator"]
  where
    l = T.toLower (T.strip t)

-- | How long a test device may sit unused before it's forgotten (Dustin
-- 2026-12-26). Everyone else's devices are never forgotten by themselves:
-- a rider's only device may sit idle for months.
testKeep :: NominalDiffTime
testKeep = 14 * nominalDay

-- | A test device with a devices row (something to forget) whose latest
-- event, call, claim or change is before the time (HST ISO, as they are).
staleTest :: Text -> DeviceRow -> Bool
staleTest before p = testDevice p && isJust p.changed
  && maximum (catMaybes [p.last, p.seen, p.claimed, p.changed]) < before

-- | A device as it is once forgotten: its events and calls stay, its
-- devices row (name, claim, note, what it said about itself) is gone.
forgotten :: DeviceRow -> DeviceRow
forgotten p = DeviceRow
  { device = p.device, first = p.first, last = p.last, n = p.n, runs = p.runs
  , hidden = 0, quiet = 0, note = Nothing, rider = Nothing, claim = Nothing, refused = Nothing
  , vouchedBy = Nothing, claimed = Nothing, why = Nothing, changed = Nothing, via = Nothing
  , model = Nothing, os = Nothing, ver = Nothing, ip = Nothing, kind = Nothing
  , seen = p.seen, agent = p.agent, calls = p.calls }

-- | What a room admin can do to a device (the bot's devices command).
data PeopleAction = Hide | Unhide | Quiet | Unquiet | Link | Unlink | Refuse | Forget
  deriving stock (Eq, Show, Enum, Bounded)

parseAction :: Maybe Value -> Check PeopleAction
parseAction v = orRefuse "action is one of hide, unhide, quiet, unquiet, link, unlink, refuse, forget" (v >>= asText >>= (`lookup` names))
  where
    names = [("hide", Hide), ("unhide", Unhide), ("quiet", Quiet), ("unquiet", Unquiet), ("link", Link), ("unlink", Unlink), ("refuse", Refuse), ("forget", Forget)]

tshow :: Show a => a -> Text
tshow = T.pack . show
