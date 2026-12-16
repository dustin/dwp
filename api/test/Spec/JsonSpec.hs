module Spec.JsonSpec (spec) where

import           API.Bus           (ApiMessage (..), Change (..), MsgId (..))
import           API.Check         (Check, pyRepr)
import           API.Crews         (CrewId (..), MemberRow (..))
import           API.Events        (Account (..), AccountStatus (..),
                                    DeviceRow (..))
import           API.Exports       (ExportRow (..), ExportState (..),
                                    ExportView (..))
import           API.Health        (WorkoutReq (..), parseWorkouts)
import           API.Live          (LivePoint (..))
import           API.Push          (Ask (..), Platform (..), Registration (..),
                                    Target (..), parseAskChanges,
                                    parseRegistration)
import           API.State         (DeviceState (..))
import           API.Types
import           API.Units         (Latitude (..), Longitude (..), Speed (..),
                                    Timestamp (..))
import           API.Uploads       (UploadReq (..), UploadRow (..),
                                    UploadState (..), UploadView (..),
                                    finalReport, parseUpload, retryGap, stuckFor,
                                    uploadId)
import           Data.Aeson        (Object, Value (..), object, toJSON, toJSONList,
                                    (.=))
import qualified Data.Aeson.Key    as K
import qualified Data.Aeson.KeyMap as KM
import           Data.Either       (isRight)
import           Data.Scientific   (scientific)
import           Data.Text         (Text)
import           Data.Time         (NominalDiffTime, UTCTime (..), fromGregorian)
import           Test.Hspec

-- | The refusal, or Nothing when it passes.
refusal :: Check a -> Maybe Text
refusal = either (\(Refusal why) -> Just why) (const Nothing)

obj :: [(Text, Value)] -> Object
obj kvs = KM.fromList [(K.fromText k, v) | (k, v) <- kvs]

spec :: Spec
spec = do
  it "quotes a number as Python would, however big its exponent" do
    map (pyRepr . Just . Number) [5, 1.5, scientific 1 1_000_000_000] `shouldBe` ["5", "1.5", "inf"]
  describe "device state" do
    it "has every part, and account {} for a device that never claimed" do
      toJSON (DeviceState Nothing [] [] Nothing) `shouldBe` object ["account" .= object [], "mine" .= ([] :: [Value]), "uploads" .= ([] :: [Value]), "export" .= Null]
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
      parseRegistration (obj [("token", "abcdef0123"), ("platform", "apns"), ("app", "pro.downwind.app"), ("started", Bool True)])
        `shouldBe` Right Register {target = Target Apns "pro.downwind.app" "abcdef0123", started = Notify, ended = Ignore, messages = Ignore, help = True, replays = False, guests = False, going = Ignore}
      toJSON Notify `shouldBe` Bool True
      toJSON Ignore `shouldBe` Bool False

    it "keeps the sync's flags as the words, not the apps' booleans" do
      let m = MemberRow {crew = CrewId "maui", rider = Rider "jeff", going = Notify, started = Ignore, ended = Notify, messages = Ignore}
      case toJSON m of
        Object o -> do
          KM.lookup (K.fromText "going") o `shouldBe` Just (String "notify")
          KM.lookup (K.fromText "started") o `shouldBe` Just (String "ignore")
        _ -> expectationFailure "the sync's row is an object"

    it "ignores the riders an app still sends" do
      let base = [("token", "abcdef0123"), ("platform", "apns"), ("app", "pro.downwind.app")]
      parseRegistration (obj base)
        `shouldBe` parseRegistration (obj (base <> [("riders", toJSONList ["walter" :: Text])]))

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
        , "ver" .= Null, "ip" .= Null ] ]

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
      , why = Nothing, changed = Nothing, via = Nothing, model = Nothing, os = Nothing, ver = Nothing, ip = Nothing }
