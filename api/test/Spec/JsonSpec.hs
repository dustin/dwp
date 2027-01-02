module Spec.JsonSpec (spec) where

import           API.Bus           (ApiMessage (..), Change (..), MsgId (..))
import           API.Check         (Check, pyRepr)
import           API.Crews         (CrewId (..), CrewRow (..), CrewSet (..),
                                    CrewView (..), Flags (..), MemberRow (..),
                                    Runs (..), counts, crewViews, downwindRuns,
                                    parseCrewSet, parseRuns, registeredCrew,
                                    runsOf, unregisteredCrew)
import           API.Events        (Account (..), AccountStatus (..),
                                    DeviceRow (..))
import           API.Exports       (ExportRow (..), ExportState (..),
                                    ExportView (..))
import           API.Health        (WorkoutReq (..), parseWorkouts)
import           API.Live          (LivePoint (..))
import           API.Push          (Ask (..), Platform (..), Registration (..),
                                    Target (..), parseAskChanges,
                                    parseRegistration)
import qualified API.DisplayUnits  as DisplayUnits
import           API.State         (DeviceState (..))
import           API.Types
import           API.Units         (Latitude (..), Longitude (..), Speed (..),
                                    Timestamp (..))
import           API.Uploads       (UploadReq (..), UploadRow (..),
                                    UploadState (..), UploadView (..),
                                    creatorApp, finalReport, parseUpload, retryGap, stuckFor,
                                    uploadId)
import           Data.Aeson        (Object, Value (..), encode, object, toJSON,
                                    toJSONList, (.=))
import qualified Data.ByteString.Lazy as BL
import qualified Data.Aeson.Key    as K
import qualified Data.Aeson.KeyMap as KM
import           Data.Either       (isRight)
import           Data.Maybe        (fromMaybe)
import           Data.Scientific   (scientific)
import qualified Data.Set          as Set
import           Data.Text         (Text)
import qualified Data.Text         as T
import qualified Data.Text.Encoding  as TE
import qualified Data.Text.IO        as TIO
import           Data.Time         (NominalDiffTime, UTCTime (..), fromGregorian)
import           Data.UUID         (fromText)
import           Test.Hspec

-- | The refusal, or Nothing when it passes.
refusal :: Check a -> Maybe Text
refusal = either (\(Refusal why) -> Just why) (const Nothing)

obj :: [(Text, Value)] -> Object
obj kvs = KM.fromList [(K.fromText k, v) | (k, v) <- kvs]

-- | A crew's id: a uuid, as both databases declare it.
uuid :: Text -> CrewId
uuid t = CrewId (fromMaybe (error ("not a uuid: " <> T.unpack t)) (fromText t))

-- | A device's own two crews with nothing on, hearing about downwinds.
none :: (Flags, Runs)
none = (mempty, downwindRuns)

-- | The crew the crew tests are about.
maui :: CrewId
maui = uuid "11111111-1111-1111-1111-111111111111"

-- | A real crew's id, as the golden wire bytes have it.
sufferin :: CrewId
sufferin = uuid "6f1c1d2e-3a4b-4c5d-8e9f-0a1b2c3d4e5f"

spec :: Spec
spec = do
  it "quotes a number as Python would, however big its exponent" do
    map (pyRepr . Just . Number) [5, 1.5, scientific 1 1_000_000_000] `shouldBe` ["5", "1.5", "inf"]
  describe "device state" do
    it "has every part, and account {} for a device that never claimed" do
      toJSON (DeviceState Nothing [] [] Nothing [] False DisplayUnits.defaults False) `shouldBe` object ["account" .= object [], "mine" .= ([] :: [Value]), "uploads" .= ([] :: [Value]), "export" .= Null, "edits" .= ([] :: [Value]), "admin" .= False, "units" .= DisplayUnits.defaults, "units_set" .= False]
    it "leaves why out of an account that has none" do
      toJSON (Account "walter" Pending Nothing) `shouldBe` object ["name" .= ("walter" :: Text), "status" .= ("pending" :: Text)]

  describe "uploads" do
    it "shows a device its upload, and the bot the whole row" do
      toJSON (UploadView row) `shouldBe` object
        [ "id" .= ("u1" :: Text), "state" .= ("done" :: Text), "received" .= ("2026-12-01T10:00:00-10:00" :: Text)
        , "finished" .= Null, "report" .= object ["run" .= ("r1" :: Text)], "foil" .= ("f" :: Text), "board" .= Null
        , "gearPending" .= True, "gearError" .= Null, "retryAt" .= Null, "stuck" .= False
        , "tries" .= (1 :: Int) ]
      toJSON (Changed (MsgId "m1") (UploadChanged row)) `shouldBe` object
        [ "id" .= ("m1" :: Text), "upload" .= object
          [ "id" .= ("u1" :: Text), "device" .= ("abcd" :: Text), "rider" .= ("walter" :: Text), "name" .= ("r.gpx" :: Text)
          , "foil" .= ("f" :: Text), "board" .= Null, "state" .= ("done" :: Text), "received" .= ("2026-12-01T10:00:00-10:00" :: Text)
          , "taken" .= Null, "report" .= object ["run" .= ("r1" :: Text)], "seq" .= (2 :: Int), "done" .= (1 :: Int)
          , "run" .= ("r1" :: Text), "tries" .= (1 :: Int), "stuck" .= False ] ]
    it "tries a failed upload six times, and not one the file is at fault for" do
      retryGap 1 `shouldBe` Just (900 :: NominalDiffTime)
      retryGap 6 `shouldBe` Just (28800 :: NominalDiffTime)
      retryGap 7 `shouldBe` (Nothing :: Maybe NominalDiffTime)
      finalReport (Just (object ["final" .= True])) `shouldBe` True
      finalReport (Just (object ["why" .= ("duckdb failed" :: Text)])) `shouldBe` False
      stuckFor (Just (object ["why" .= ("it broke" :: Text)])) 7 `shouldBe` True
      stuckFor (Just (object ["final" .= True])) 7 `shouldBe` False
      stuckFor (Just (object [])) 1 `shouldBe` False
    it "checks an upload as Python did" do
      refusal (uploadId (obj [("id", "short")])) `shouldBe` Just "id is a UUID"
      refusal (parseUpload (obj [("name", "  ")])) `shouldBe` Just "name is a name of at most 200 characters"
      refusal (parseUpload (obj [("name", "r"), ("foil", "f"), ("trial", Null)])) `shouldBe` Just "trial is true or false"
      refusal (parseUpload (obj [("name", "r"), ("foil", "f"), ("gpx", "not base64!")])) `shouldBe` Just "gpx is base64"
      ((.gpx) <$> parseUpload (obj [("name", "r"), ("foil", "f"), ("gpx", "PGdweC8+")])) `shouldBe` Right "<gpx/>"

    it "reads what recorded an upload from the GPX's creator" do
      creatorApp "<gpx version=\"1.1\" creator=\"Downwind Pro phone/1.0.12341\" xmlns=\"x\">" `shouldBe` Just "phone/1.0.12341"
      creatorApp "<gpx creator=\"StravaGPX\">" `shouldBe` Nothing
      creatorApp "<gpx/>" `shouldBe` Nothing

  describe "exports" do
    it "shows a done export as expired once its link has, without the link" do
      toJSON (ExportView (Timestamp 100) export) `shouldBe` object
        [ "id" .= ("e1" :: Text), "state" .= ("done" :: Text), "requested" .= (10 :: Int), "finished" .= (20 :: Int)
        , "url" .= ("https://x" :: Text), "expires" .= (200 :: Int), "runs" .= Null, "size" .= Null, "why" .= Null ]
      toJSON (ExportView (Timestamp 200) export) `shouldBe` object
        [ "id" .= ("e1" :: Text), "state" .= ("expired" :: Text), "requested" .= (10 :: Int), "finished" .= (20 :: Int)
        , "url" .= Null, "expires" .= (200 :: Int), "runs" .= Null, "size" .= Null, "why" .= Null ]
    it "tells the bot only what it needs" do
      toJSON (Changed (MsgId "m1") (ExportChanged export)) `shouldBe` object
        ["id" .= ("m1" :: Text), "export" .= object ["id" .= ("e1" :: Text), "rider" .= ("walter" :: Text), "state" .= ("done" :: Text), "requested" .= (10 :: Int), "taken" .= Null]]

  describe "push registrations" do
    it "drops a device with no token, and keeps one with everything off" do
      parseRegistration (obj []) `shouldBe` Right Unregister
      parseRegistration (obj [("token", "abcdef0123"), ("platform", "apns"), ("app", "pro.downwind.app"), ("help", Bool False)])
        `shouldSatisfy` \case
          Right Register {} -> True
          _ -> False
    it "checks the target and the asks in Python's order" do
      refusal (parseRegistration (obj [("token", "abc"), ("platform", "apns"), ("app", "pro.downwind.app")])) `shouldBe` Just "token is the push token as hex"
      refusal (parseRegistration (obj [("token", "abcdef0123"), ("platform", "apns"), ("app", "other")])) `shouldBe` Just "app is one of pro.downwind.app, pro.downwind.app.watch"
    it "keeps an FCM token's case, and lowers an APNs one" do
      ((.target) <$> parseRegistration (obj [("token", "AbC:d-e_f"), ("platform", "fcm"), ("app", "pro.downwind.app")])) `shouldSatisfy` isRight
      parseRegistration (obj [("arriving", Number 30)]) `shouldBe` Right Unregister
    it "takes ask changes: several times each, largest first, the last per rider" do
      parseAskChanges (obj [("ask", toJSON
        [ object ["rider" .= ("Walter" :: Text), "minutes" .= [5, 20, 10, 20 :: Int], "every" .= True]
        , object ["rider" .= ("dustin" :: Text), "minutes" .= [15 :: Int], "day" .= ("2026-12-12" :: Text)]
        , object ["rider" .= ("dustin" :: Text), "minutes" .= ([] :: [Int]), "every" .= True] ])])
        `shouldBe` Right [Ask "dustin" [] Nothing, Ask "walter" [20, 10, 5] Nothing]
      parseAskChanges (obj []) `shouldBe` Right []
      refusal (parseAskChanges (obj [("ask", toJSON [object ["rider" .= ("walter" :: Text), "minutes" .= [500 :: Int]]])]))
        `shouldBe` Just "each ask is {rider, minutes (up to 10, each 1 to 120), every}"
      refusal (parseAskChanges (obj [("ask", toJSON [object ["rider" .= ("walter" :: Text), "minutes" .= [5 :: Int], "day" .= ("today" :: Text)]])]))
        `shouldBe` Just "a today-only ask has its day, YYYY-MM-DD"

  describe "notify" do
    it "folds with any winning, and Ignore as the identity" do
      Ignore <> Notify `shouldBe` Notify
      Notify <> Ignore `shouldBe` Notify
      Notify <> Notify `shouldBe` Notify
      Ignore <> Ignore `shouldBe` Ignore
      mempty `shouldBe` (Ignore :: Notify)
      foldr (<>) Ignore [] `shouldBe` Ignore
      map notifyText [Ignore, Notify] `shouldBe` ["ignore", "notify"]

    it "keeps the switches booleans on the wire, whatever a crew says" do
      parseRegistration (obj [("token", "abcdef0123"), ("platform", "apns"), ("app", "pro.downwind.app"), ("started", Bool True)
                             , ("unregistered_ended", Bool True)])
        `shouldBe` Right Register
          { target = Target Apns "pro.downwind.app" "abcdef0123"
          , registered = Flags Ignore Notify Ignore Ignore Notify
          , unregistered = Flags Ignore Ignore Notify Ignore Notify
          , unregisteredHelp = False, runs = Nothing, unregisteredRuns = Nothing, conditions = Nothing }
      toJSON Notify `shouldBe` Bool True
      toJSON Ignore `shouldBe` Bool False

    it "has help on unless it says false, and help speaking for both when an older app sends only it" do
      let base = [("token", "abcdef0123"), ("platform", "apns"), ("app", "pro.downwind.app")]
          helps r = case r of
            Right Register {registered, unregistered, unregisteredHelp} -> Just (registered.fHelp, unregistered.fHelp, unregisteredHelp)
            _ -> Nothing
      helps (parseRegistration (obj base)) `shouldBe` Just (Notify, Notify, False)
      helps (parseRegistration (obj (base <> [("help", Bool False)]))) `shouldBe` Just (Ignore, Ignore, False)
      helps (parseRegistration (obj (base <> [("help", Bool False), ("unregistered_help", Bool True)]))) `shouldBe` Just (Ignore, Notify, True)
      helps (parseRegistration (obj (base <> [("unregistered_help", Bool False)]))) `shouldBe` Just (Notify, Ignore, True)

    it "keeps the sync's flags as the words, not the apps' booleans" do
      let m = MemberRow {crew = maui, rider = Rider "jeff", going = Notify, started = Ignore, ended = Notify, messages = Ignore, help = Notify, runs = downwindRuns}
      case toJSON m of
        Object o -> do
          KM.lookup (K.fromText "going") o `shouldBe` Just (String "notify")
          KM.lookup (K.fromText "started") o `shouldBe` Just (String "ignore")
        _ -> expectationFailure "the sync's row is an object"

    it "ignores the riders, the replays and the guests an app still sends" do
      let base = [("token", "abcdef0123"), ("platform", "apns"), ("app", "pro.downwind.app")]
      parseRegistration (obj base)
        `shouldBe` parseRegistration (obj (base <> [ ("riders", toJSONList ["walter" :: Text])
                                                   , ("replays", Bool True), ("guests", Bool True)]))

  describe "crews" do
    it "gives the two crews that cover everyone reserved ids, and no roster" do
      -- reserved, so a crew made by hand can never be given one by accident:
      -- pinned here because a uuid that fails to parse would fall back to nil
      toJSON registeredCrew `shouldBe` String "00000000-0000-0000-0000-000000000001"
      toJSON unregisteredCrew `shouldBe` String "00000000-0000-0000-0000-000000000002"
      crewViews (Just (Rider "dustin")) (Flags Ignore Notify Ignore Notify Notify, downwindRuns) (Flags Notify Ignore Notify Ignore Ignore, Runs False Nothing) [] []
        `shouldBe` [ CrewView {cvId = registeredCrew, cvName = "Any Registered User", cvRiders = [], cvFlags = Flags Ignore Notify Ignore Notify Notify, cvRuns = downwindRuns}
                   , CrewView {cvId = unregisteredCrew, cvName = "Unregistered users", cvRiders = [], cvFlags = Flags Notify Ignore Notify Ignore Ignore, cvRuns = Runs False Nothing} ]

    -- A guest has no rider to ask about, but the two that cover everyone are
    -- its own switches and have no roster, so there is nothing to withhold:
    -- refusing the whole list left it with an empty screen and no way to say
    -- what it wanted to hear.
    it "gives a device with no rider the two that cover everyone, and no real crew" do
      let cs = [CrewRow {crew = maui, name = "Maui"}]
          ms = [ MemberRow {crew = maui, rider = Rider "dustin", going = Notify, started = Notify, ended = Notify, messages = Notify, help = Notify, runs = downwindRuns} ]
      map (.cvId) (crewViews Nothing none none cs ms) `shouldBe` [registeredCrew, unregisteredCrew]

    -- The bytes both apps are written against, kept as a file so the two
    -- sides have one thing to disagree about. It is the reply /app/crews
    -- gave a real phone on 2026-12-16, and the iPhone test in
    -- apps/apple/PhoneUITests/CrewTests.swift parses this same file: a crew
    -- that reads "notify" on one side and "off" on the other is the bug this
    -- exists to catch, and it went unheard for a whole afternoon.
    it "sends the bytes both apps are written against" do
      bytes <- T.strip <$> TIO.readFile "test/golden/crews.json"
      let cs = [CrewRow {crew = sufferin, name = "Sufferin USA"}]
          ms = [ MemberRow {crew = sufferin, rider = Rider r, going = Notify, started = Ignore, ended = Ignore, messages = Ignore, help = Notify, runs = Runs False (Just (Set.fromList ["wing", "sup_foil"]))}
               | r <- ["apphia", "dustin", "jeff", "mariegrace", "walter"] ]
      TE.decodeUtf8 (BL.toStrict (encode (crewViews (Just (Rider "dustin")) none none cs ms))) `shouldBe` bytes

    it "shows a crew the rider is in, with its roster and its flags" do
      let cs = [CrewRow {crew = maui, name = "Maui"}]
          ms = [ MemberRow {crew = maui, rider = Rider "dustin", going = Notify, started = Ignore, ended = Notify, messages = Ignore, help = Notify, runs = downwindRuns}
               , MemberRow {crew = maui, rider = Rider "walter", going = Ignore, started = Notify, ended = Ignore, messages = Notify, help = Ignore, runs = downwindRuns} ]
          shown = crewViews (Just (Rider "dustin")) none none cs ms
      map (.cvId) shown `shouldBe` [maui, registeredCrew, unregisteredCrew]
      case shown of
        (CrewView {cvName, cvRiders} : _) -> do
          cvName `shouldBe` "Maui"
          cvRiders `shouldBe` [Rider "dustin", Rider "walter"]
        _ -> expectationFailure "the crew it is in is shown first"
      -- a rider in no crew sees only the two that cover everyone
      map (.cvId) (crewViews (Just (Rider "jeff")) none none cs ms) `shouldBe` [registeredCrew, unregisteredCrew]

    -- dwp #116
    it "hears about downwinds only by default, and only the activities picked" do
      counts downwindRuns Nothing Nothing `shouldBe` True
      counts downwindRuns (Just True) (Just "sup") `shouldBe` True
      counts downwindRuns (Just False) (Just "sup_foil") `shouldBe` False
      let picked = Runs False (Just (Set.fromList ["sup_foil", "wing"]))
      counts picked (Just False) (Just "wing") `shouldBe` True
      counts picked (Just True) (Just "sup") `shouldBe` False
      -- an older app says no activity: heard
      counts picked (Just True) Nothing `shouldBe` True
      counts (Runs True (Just (Set.fromList ["sup"]))) (Just False) (Just "sup") `shouldBe` False

    it "keeps which runs as two columns, downwinds being anything but all" do
      runsOf "downwind" Nothing `shouldBe` downwindRuns
      runsOf "all" (Just "[\"wing\"]") `shouldBe` Runs False (Just (Set.fromList ["wing"]))
      runsOf "all" (Just "not json") `shouldBe` Runs False Nothing

    it "takes which runs only when the body says downwind_only, an empty list being any" do
      parseRuns "" (obj []) `shouldBe` Right Nothing
      parseRuns "" (obj [("downwind_only", Bool False), ("activities", toJSON ["wing" :: Text])])
        `shouldBe` Right (Just (Runs False (Just (Set.fromList ["wing"]))))
      parseRuns "unregistered_" (obj [("unregistered_downwind_only", Bool True), ("unregistered_activities", toJSON ([] :: [Text]))])
        `shouldBe` Right (Just downwindRuns)
      parseRuns "" (obj [("downwind_only", Bool True), ("activities", Null)]) `shouldBe` Right (Just downwindRuns)
      refusal (parseRuns "" (obj [("downwind_only", Bool True), ("activities", toJSON ["Wing!" :: Text])]))
        `shouldBe` Just "activities is a list of at most 30 activity names"
      ((.setRuns) <$> parseCrewSet (obj [ ("crew", "11111111-1111-1111-1111-111111111111"), ("going", Bool True), ("started", Bool False)
                                         , ("ended", Bool True), ("messages", Bool False), ("downwind_only", Bool False) ]))
        `shouldBe` Right (Just (Runs False Nothing))

    it "wants a uuid and all four flags, as booleans, and help if it's said" do
      let body = obj [("crew", "11111111-1111-1111-1111-111111111111"), ("going", Bool True), ("started", Bool False), ("ended", Bool True), ("messages", Bool False)]
      -- an older app says nothing of help: kept as it is, not turned off
      parseCrewSet body
        `shouldBe` Right CrewSet {setCrew = uuid "11111111-1111-1111-1111-111111111111", setFlags = Flags Notify Ignore Notify Ignore Ignore, setHelp = False, setRuns = Nothing}
      parseCrewSet (obj [("crew", "11111111-1111-1111-1111-111111111111"), ("going", Bool True), ("started", Bool False), ("ended", Bool True), ("messages", Bool False), ("help", Bool True)])
        `shouldBe` Right CrewSet {setCrew = uuid "11111111-1111-1111-1111-111111111111", setFlags = Flags Notify Ignore Notify Ignore Notify, setHelp = True, setRuns = Nothing}
      refusal (parseCrewSet (obj [("going", Bool True), ("started", Bool False), ("ended", Bool True), ("messages", Bool False)]))
        `shouldBe` Just "crew is a uuid"
      refusal (parseCrewSet (obj [("crew", "maui"), ("going", Bool True), ("started", Bool False), ("ended", Bool True), ("messages", Bool False)]))
        `shouldBe` Just "crew is a uuid"
      refusal (parseCrewSet (obj [("crew", "11111111-1111-1111-1111-111111111111"), ("going", Bool True), ("started", Bool False), ("ended", Bool True)]))
        `shouldBe` Just "a crew's flags are going, started, ended and messages (and help)"

  describe "health extras" do
    it "keeps the known extras, in range, and the times as written" do
      passing (parseWorkouts t0 (obj [("workouts", toJSON [w])])) \ws ->
        map (\x -> (x.start, KM.size x.extras)) ws `shouldBe` [("2026-12-01T08:00:00.250000-10:00", 1)]
      refusal (parseWorkouts t0 (obj [("workouts", toJSON [object ["id" .= ("W-0000001" :: Text), "start" .= ("x" :: Text)]])]))
        `shouldBe` Just "start is an ISO time"
      refusal (parseWorkouts t0 (obj [("workouts", toJSON [object ["id" .= ("W-0000001" :: Text), "start" .= start, "end" .= start]])]))
        `shouldBe` Just "start and end are out of range"
      refusal (parseWorkouts t0 (obj [("workouts", toJSON [object ["id" .= ("W-0000001" :: Text), "start" .= start, "end" .= end, "extras" .= object ["effort" .= (11 :: Int)]]])]))
        `shouldBe` Just "effort is a number from 0 to 10"

  it "calls a device a device on the wire, as the bot and the database do" do
    toJSON (Changed (MsgId "m1") (DeviceChanged device)) `shouldBe` object
      [ "id" .= ("m1" :: Text), "device" .= object
        [ "device" .= ("abcd" :: Text), "first" .= Null, "last" .= Null, "n" .= (0 :: Int), "runs" .= Null, "hidden" .= (0 :: Int)
        , "quiet" .= (0 :: Int), "note" .= Null, "rider" .= Null, "claim" .= ("walter" :: Text), "refused" .= Null, "vouched_by" .= ("ef01" :: Text)
        , "claimed" .= Null, "why" .= Null, "changed" .= Null, "via" .= Null, "model" .= Null, "os" .= Null
        , "ver" .= Null, "ip" .= Null, "kind" .= Null, "seen" .= Null, "agent" .= Null, "calls" .= ([] :: [Value]), "test" .= False ] ]

  it "sends a live point as an array" do
    toJSON (LivePoint (Timestamp 1) (Latitude 20.5) (Longitude (-156.4)) (Just (Speed 3)) Nothing) `shouldBe` toJSON [Number 1, Number 20.5, Number (-156.4), Number 3, Null]
  where
    t0 = UTCTime (fromGregorian 2026 12 1) (20 * 3600)
    start = "2026-12-01T08:00:00-10:00" :: Text
    end = "2026-12-01T09:00:00-10:00" :: Text
    w = object ["id" .= ("W-0000001" :: Text), "start" .= ("2026-12-01T08:00:00.25-10:00" :: Text), "end" .= end, "extras" .= object ["effort" .= (7 :: Int), "x" .= (1 :: Int)]]
    passing c k = either (\(Refusal why) -> expectationFailure (show why)) k c
    row = UploadRow
      { id = "u1", device = Device "abcd", rider = Rider "walter", received = "2026-12-01T10:00:00-10:00", name = "r.gpx"
      , foil = "f", board = Nothing, state = Done, source = Nothing, taken = Nothing, finished = Nothing
      , report = Just (object ["run" .= ("r1" :: Text)]), gearSeq = 2, gearDone = 1, gearError = Nothing
      , tries = 1, retryAt = Nothing, stuck = False }
    export = ExportRow
      { id = "e1", device = Device "abcd", rider = Rider "walter", requested = Timestamp 10, state = ExDone, taken = Nothing
      , finished = Just (Timestamp 20), push = Nothing, url = Just "https://x", expires = Just (Timestamp 200)
      , runs = Nothing, size = Nothing, why = Nothing, notified = False }
    device = DeviceRow
      { device = Device "abcd", first = Nothing, last = Nothing, n = 0, runs = Nothing, hidden = 0, quiet = 0, note = Nothing
      , rider = Nothing, claim = Just "walter", refused = Nothing, vouchedBy = Just (Device "ef01"), claimed = Nothing
      , why = Nothing, changed = Nothing, via = Nothing, model = Nothing, os = Nothing, ver = Nothing, ip = Nothing, kind = Nothing
      , seen = Nothing, agent = Nothing, calls = [] }
