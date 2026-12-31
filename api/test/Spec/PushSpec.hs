-- | Live run notifications: what's due, who hears
-- it, what it says, and what the push services' answers mean.
module Spec.PushSpec (spec) where

import           API.Crews                  (CrewId (..))
import           API.Types                  (Device, Notify (..))
import           API.Units                  (Timestamp (..), later, timestamp)
import           Bus.Commands               (handleCommand)
import           Control.Monad              (void)
import           Data.Foldable              (for_)
import           Crypto.Hash.Algorithms     (SHA256 (..))
import           Crypto.Number.Serialize    (os2ip)
import qualified Crypto.PubKey.ECC.ECDSA    as ECDSA
import           Crypto.PubKey.ECC.Generate (generate)
import           Crypto.PubKey.ECC.Types    (CurveName (..), getCurveByName)
import           Data.Aeson                 (Value (..), encode, object,
                                             toJSON, toJSONList, (.=))
import qualified Data.Aeson.KeyMap          as KM
import           Data.Aeson.Types           (Pair)
import           Data.ByteString            (ByteString)
import qualified Data.ByteString            as BS
import qualified Data.ByteString.Base64.URL as B64
import           Data.IORef                 (IORef, modifyIORef', newIORef,
                                             readIORef)
import qualified Data.Map.Strict            as M
import           Data.Text                  (Text)
import qualified Data.Text                  as T
import qualified Data.Text.Encoding         as TE
import           Data.Time                  (addUTCTime)
import           Data.Time.Clock.POSIX      (utcTimeToPOSIXSeconds)
import qualified Data.UUID.V4               as UUID4
import           Effectful                  (IOE, liftIO, (:>))
import           FX.Store                   (pushDevices)
import           FX.Wake                    (waitWoken)
import           Push.Jwt                   (es256)
import           Push.Loop                  (Sender, pushTick, tellExports)
import           Push.Conditions            (Announce (..), Kind (..), Rating (..),
                                             Side (..),
                                             announcements)
import           Push.Notice
import           Push.Replies               (Outcome (..), apnsOutcome,
                                             fcmOutcome)
import           Spec.World
import           Store.Db                   (col, execute, query, reading, toField,
                                             writing)
import           Test.Hspec

spec :: Spec
spec = do
  describe "runs" do
    it "tells followers a run started and finished, once, never the rider" do
      w <- newWorld
      walter w secretA
      register w fan []
      register w secretA []
      live w secretA [-60, -30] []
      ticks w now0 `shouldReturn` [(deviceFor fan, "walter started a run at Maliko")]
      ticks w now0 `shouldReturn` []
      live w secretA [-10] [("ended", Bool True)]
      -- waits to see whether he carries on
      ticks w now0 `shouldReturn` []
      ticks w (later restart now0) `shouldReturn` [(deviceFor fan, "walter finished a run at Maliko")]

    it "skips news older than half an hour" do
      w <- newWorld
      walter w secretA
      register w fan []
      live w secretA [-60, -30] []
      ticks w (later 3600 now0) `shouldReturn` []

  -- dwp #139
  describe "conditions" do
    it "climbs through the levels once each, quietly back after a drop, and drops off once" do
      let r t k n = Rating (later (t * 60) noon) False (M.fromList [(Kihei, k), (NorthShore, n)])
          told = map (\a -> (a.kind, map fst a.sides)) . announcements
      told [r 0 1.6 0, r 10 1.7 0, r 20 2.9 0, r 30 3.9 0, r 40 3.5 0, r 50 0.5 0]
        `shouldBe` [(Consider, [Kihei]), (Good, [Kihei]), (Really, [Kihei]), (Off, [Kihei])]
      -- back within the hour: quietly, and no second dropping off
      told [r 0 2.9 0, r 10 0.5 0, r 20 2.9 0, r 30 0.5 0]
        `shouldBe` [(Good, [Kihei]), (Off, [Kihei])]
      -- both at once, in one alert
      told [r 0 3.0 3.1] `shouldBe` [(Good, [Kihei, NorthShore])]
      -- nightfall ends the day without a dropping off
      told [r 0 3.0 0, Rating (later 600 noon) True M.empty] `shouldBe` [(Good, [Kihei])]

    it "tells only a looking good in the morning, and worth considering once it's over" do
      let morning = timestamp t0 -- 10:00 HST
          r t k = Rating (later (t * 60) morning) False (M.fromList [(Kihei, k), (NorthShore, 0)])
      map (.kind) (announcements [r 0 1.6, r 30 1.6, r 70 1.6]) `shouldBe` [Consider]
      map (.at) (announcements [r 0 1.6, r 30 1.6, r 70 1.6]) `shouldBe` [later 4200 morning]
      map (.kind) (announcements [r 0 2.9, r 10 0.2]) `shouldBe` [Good]

    it "tells each device what it picked, from the rating rounds dwp-api keeps" do
      w <- newWorld
      register w fan [("started", Bool False), ("ended", Bool False), ("conditions", object ["kihei" .= ("good" :: Text)])]
      register w secretB [("started", Bool False), ("ended", Bool False), ("conditions", object ["ns" .= ("consider" :: Text)])]
      rating w "2026-12-01T10:00:00-10:00" 3.0 0
      ticks w now0 `shouldReturn` [(deviceFor fan, "🤙 Kīhei is looking good (8/10)")]
      ticks w now0 `shouldReturn` []
      rating w "2026-12-01T10:10:00-10:00" 4.0 1.6
      -- the north shore's worth considering waits for the morning to end
      ticks w (later 600 now0) `shouldReturn` [(deviceFor fan, "🔥 Kīhei is really good now (10/10)")]


    it "tells who follows plans once a going has settled, once" do
      w <- newWorld
      walter w secretA
      register w fan [("started", Bool False), ("ended", Bool False), ("going", Bool True)]
      plan w "going" "14:30"
      ticks w (later 10 now0) `shouldReturn` []
      ticks w (later 61 now0) `shouldReturn` [(deviceFor fan, "walter is going to Kīhei at 14:30")]
      ticks w (later 90 now0) `shouldReturn` []

    it "wakes the sender" do
      w <- newWorld
      walter w secretA
      _ <- waitWoken w.waker (Just 0)
      plan w "going" "14:30"
      waitWoken w.waker (Just 0) `shouldReturn` True
      waitWoken w.waker (Just 0) `shouldReturn` False

  describe "messages" do
    it "lets a call for help reach everyone with help on, time sensitive" do
      w <- newWorld
      walter w secretA
      register w fan [("started", Bool False), ("ended", Bool False)]
      live w secretA [-60] [("messages", toJSONList [object ["id" .= ("m1-00000000" :: Text), "t" .= epoch (-30), "text" .= ("Need help" :: Text), "urgent" .= True]])]
      alerts <- sending w (later 1 now0)
      map (\(_, a) -> a.title) alerts `shouldBe` ["walter: Need help"]
      case alerts of
        [(_, a)] -> do
          a.urgent `shouldBe` True
          T.isPrefixOf "09:59 at Maliko. Last position 20.90000, -156.20000." a.body `shouldBe` True
          apnsBody a `shouldSatisfy` \case
            Object o -> fmap (\case Object aps -> KM.lookup "interruption-level" aps; _ -> Nothing) (KM.lookup "aps" o) == Just (Just (String "time-sensitive"))
            _ -> False
        _ -> expectationFailure "one alert"

    it "alerts once for a message sent again and again, and again after another message" do
      w <- newWorld
      walter w secretA
      register w fan [("started", Bool False), ("ended", Bool False)]
      let msg i t text urgent = object ["id" .= (i :: Text), "t" .= epoch t, "text" .= (text :: Text), "urgent" .= urgent]
      live w secretA [-60] [("messages", toJSONList [msg "m1-00000000" (-40) "Need help" True, msg "m2-00000000" (-40) "Need help" True])]
      live w secretA [-30] [("messages", toJSONList [msg "m3-00000000" (-30) "Need help" True])]
      map (\(_, a) -> a.title) <$> sending w (later 1 now0) `shouldReturn` ["walter: Need help"]
      live w secretA [-20] [("messages", toJSONList [msg "m4-00000000" (-20) "I'm OK" False, msg "m5-00000000" (-10) "Need help" True])]
      map (\(_, a) -> a.title) <$> sending w (later 2 now0) `shouldReturn` ["walter: I'm OK", "walter: Need help"]
      live w secretA [-5] [("messages", toJSONList [msg "m6-00000000" (-8) "I'm OK" False, msg "m7-00000000" (-7) "I'm OK" False])]
      map (\(_, a) -> a.title) <$> sending w (later 3 now0) `shouldReturn` ["walter: I'm OK"]

    it "sends a test run's messages only to the rider's other devices, marked as a test" do
      w <- newWorld
      walter w secretA
      walter w secretB
      register w fan [("started", Bool True)]
      register w secretB []
      live w secretA [-60] [("test", Bool True), ("messages", toJSONList [object ["id" .= ("m1-00000000" :: Text), "t" .= epoch (-30), "text" .= ("Need help" :: Text), "urgent" .= True]])]
      map (\(d, a) -> (d, a.title)) <$> sending w (later 1 now0) `shouldReturn` [(deviceFor secretB, "Test: walter: Need help")]

    it "holds a crew-mate's quick message on a device that is out live itself (#249)" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      -- the crew they are both in, each hearing the other's messages
      crew w "maui" [("walter", talking), ("jeff", talking)]
      -- jeff is out on the water, sharing this run live
      register w secretB [("started", Bool False), ("ended", Bool False)]
      live w secretB [-60, -30] []
      -- walter, his crew-mate, says something that isn't a call for help, then one that is
      let msg i t text urgent = object ["id" .= (i :: Text), "t" .= epoch t, "text" .= (text :: Text), "urgent" .= urgent]
      liveAs w secretA "s2-00000000" [-60]
        [("messages", toJSONList [msg "m8-00000000" (-45) "Going to be a while" False, needHelp])]
      -- a device nobody is out live on hears both
      register w fan [("started", Bool False), ("ended", Bool False), ("messages", Bool True)]
      map (\(d, a) -> (d, a.title)) <$> sending w (later 1 now0)
        `shouldReturn` [ (deviceFor fan, "walter: Going to be a while")
                       , (deviceFor secretB, "walter: Need help")
                       , (deviceFor fan, "walter: Need help") ]

  describe "crews" do
    it "tells the crew about each other's runs, never their own" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      nobody w secretA
      nobody w secretB
      crew w "maui" [("walter", silent), ("jeff", (Ignore, Notify, Ignore, Ignore))]
      live w secretA [-60, -30] []
      ticks w now0 `shouldReturn` [(deviceFor secretB, "walter started a run at Maliko")]

    it "hears the any of the crews a rider is in" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      nobody w secretA
      nobody w secretB
      -- jeff wants the starts in one crew and the ends in the other
      crew w "one" [("walter", silent), ("jeff", (Ignore, Notify, Ignore, Ignore))]
      crew w "two" [("walter", silent), ("jeff", (Ignore, Ignore, Notify, Ignore))]
      live w secretA [-60, -30] []
      ticks w now0 `shouldReturn` [(deviceFor secretB, "walter started a run at Maliko")]
      live w secretA [-10] [("ended", Bool True)]
      ticks w (later restart now0) `shouldReturn` [(deviceFor secretB, "walter finished a run at Maliko")]

    it "hears what each rider says, not what the crew says" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      nobody w secretA
      nobody w secretB
      -- maui is made to hear the starts, but jeff has turned it off for maui
      crew w "maui" [("walter", (Ignore, Notify, Ignore, Ignore)), ("jeff", silent)]
      live w secretA [-60, -30] []
      ticks w now0 `shouldReturn` []

    -- dwp #116
    it "hears only about downwinds unless the crew says otherwise, and always a call for help" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      nobody w secretA
      nobody w secretB
      crew w "maui" [("walter", silent), ("jeff", (Ignore, Notify, Ignore, Notify))]
      liveAs w secretA "s1-00000000" [-60, -30]
        [("downwind", Bool False), ("activity", "sup"), ("messages", toJSONList [needHelp])]
      map (\(d, a) -> (d, a.title)) <$> sending w (later 1 now0)
        `shouldReturn` [(deviceFor secretB, "walter: Need help")]

    it "hears about the activities a crew picked, downwinds or not" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      nobody w secretA
      nobody w secretB
      crew w "maui" [("walter", silent), ("jeff", (Ignore, Notify, Ignore, Ignore))]
      cid <- crewIdOf w "maui"
      void $ signedPost w secretB "/app/crews/flags"
        [ ("crew", toJSON cid), ("going", Bool False), ("started", Bool True), ("ended", Bool False), ("messages", Bool False)
        , ("downwind_only", Bool False), ("activities", toJSONList ["wing" :: Text]) ]
      liveAs w secretA "s1-00000000" [-60, -30] [("downwind", Bool False), ("activity", "wing")]
      liveAs w secretA "s2-00000000" [-60, -30] [("activity", "sup_foil")]
      ticks w now0 `shouldReturn` [(deviceFor secretB, "walter started a run at Maliko")]

    it "cannot silence a device that wants to hear" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      void $ signedPost w secretB "/app/push"
        (target <> [("started", Bool True), ("ended", Bool False), ("messages", Bool False), ("going", Bool False)])
      crew w "maui" [("walter", silent), ("jeff", silent)]
      live w secretA [-60, -30] []
      ticks w now0 `shouldReturn` [(deviceFor secretB, "walter started a run at Maliko")]

    it "skips a crew row typed wrong rather than stopping everyone's news" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      register w fan []
      nobody w secretB
      crew w "maui" [("walter", silent), ("jeff", (Ignore, Notify, Ignore, Ignore))]
      -- by hand, as a crew is made: a flag that isn't ignore or notify, and a
      -- crew id that isn't a uuid (dwp #93, #94)
      writing w.db \c -> do
        execute c "INSERT INTO crews(id, name) VALUES ('maui', 'typo')" []
        execute c "INSERT INTO crew_members(crew, rider, going, started, ended, messages)\
                  \ VALUES ('maui', 'jeff', 'ignore', 'Notify', 'ignore', 'ignore')" []
      live w secretA [-60, -30] []
      got <- ticks w now0
      got `shouldMatchList`
        [ (deviceFor fan, "walter started a run at Maliko")
        , (deviceFor secretB, "walter started a run at Maliko") ]

    it "lets a crew's help reach a device that turned its own help off" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      helpless w secretB
      -- a membership made without a word about help has it on
      crew w "maui" [("walter", silent), ("jeff", silent)]
      live w secretA [-60] [("messages", toJSONList [needHelp])]
      map (\(d, a) -> (d, a.title)) <$> sending w (later 1 now0) `shouldReturn` [(deviceFor secretB, "walter: Need help")]

    it "hears no help once it is off in every crew covering the rider" do
      w <- newWorld
      link w secretA "walter"
      link w secretB "jeff"
      helpless w secretB
      crew w "maui" [("walter", silent), ("jeff", silent)]
      writing w.db \c -> execute c "UPDATE crew_members SET help = 'ignore' WHERE rider = 'jeff'" []
      live w secretA [-60] [("messages", toJSONList [needHelp])]
      ticks w (later 1 now0) `shouldReturn` []

    it "hears help from an unregistered rider by the unregistered crew's own help" do
      w <- newWorld
      link w secretB "jeff"
      void $ signedPost w secretB "/app/push" (target <> [("help", Bool True), ("unregistered_help", Bool False)])
      -- an older app's device: help speaks for both
      register w fan []
      -- secretA is no one we know
      live w secretA [-60] [("messages", toJSONList [needHelp])]
      map fst <$> sending w (later 1 now0) `shouldReturn` [deviceFor fan]

    it "leaves a device outside the crew alone" do
      w <- newWorld
      link w secretA "walter"
      nobody w secretB -- unlinked, so in no crew
      crew w "maui" [("walter", (Ignore, Notify, Ignore, Ignore))]
      live w secretA [-60, -30] []
      ticks w now0 `shouldReturn` []

  describe "nearly there asks" do
    it "shares a group's asks: asking on the watch is asking on the phone" do
      w <- newWorld
      walter w secretA
      walter w secretB
      r <- signedPost w secretA "/app/push" (target <> [("ask", asking [20, 10])])
      at ["arriving"] (jsonBody r) `shouldBe` Just (toJSONList [dustin [20, 10]])
      r2 <- signedPost w secretB "/app/push" target
      at ["arriving"] (jsonBody r2) `shouldBe` Just (toJSONList [dustin [20, 10]])
      map (\d -> length d.asks) <$> runIn w (pushDevices now0) `shouldReturn` [2, 2]
      r3 <- signedPost w secretB "/app/push" (target <> [("ask", asking [])])
      at ["arriving"] (jsonBody r3) `shouldBe` Just (toJSONList ([] :: [Value]))
      map (\d -> length d.asks) <$> runIn w (pushDevices now0) `shouldReturn` [0, 0]

  describe "devices" do
    it "drops a device whose token is gone" do
      w <- newWorld
      walter w secretA
      register w fan []
      live w secretA [-60] []
      observeOnce w
      void (runIn w (pushTick (\_ _ _ -> pure Gone) now0))
      length <$> runIn w (pushDevices now0) `shouldReturn` 0

    it "tells a finished export's device, once" do
      w <- newWorld
      walter w secretA
      r <- signedPost w secretA "/app/exports" [("platform", "apns"), ("app", "pro.downwind.app"), ("token", "ABCDEF0123")]
      Just (String eid) <- pure (at ["export", "id"] (jsonBody r))
      bot w "export" ["export" .= eid, "state" .= ("building" :: Text)]
      bot w "export" ["export" .= eid, "state" .= ("done" :: Text), "url" .= ("https://x/e.zip" :: Text), "expires" .= (2e9 :: Double), "runs" .= (1234 :: Int), "size" .= (2_500_000 :: Int)]
      got <- newIORef []
      runIn w (tellExports (collect got)) `shouldReturn` 1
      map (\(_, a) -> (a.title, a.body)) <$> readIORef got
        `shouldReturn` [("Your data export is ready", "1,234 runs, 2.5 MB. Open the You page to copy the download link.")]
      runIn w (tellExports (collect got)) `shouldReturn` 0

  describe "text" do
    it "rounds as Python formats" do
      map (fixed 1) [1.25, 1.35, 0.05, -0.04] `shouldBe` ["1.2", "1.4", "0.1", "0.0"]
      fixed 5 (-156.2) `shouldBe` "-156.20000"

    it "sends FCM data only, as strings" do
      fcmBody "tok" (Alert "T" "B" (KM.fromList [("kind", String "started"), ("session", String "s1"), ("replay", Bool False)]) False)
        `shouldBe` object
          [ "message" .= object
              [ "token" .= ("tok" :: Text)
              , "data" .= object ["title" .= ("T" :: Text), "body" .= ("B" :: Text), "kind" .= ("started" :: Text), "session" .= ("s1" :: Text), "replay" .= ("0" :: Text)]
              , "android" .= object ["priority" .= ("high" :: Text), "ttl" .= ("1800s" :: Text), "collapse_key" .= ("s1-started" :: Text)] ] ]

  describe "the services' answers" do
    it "drops gone tokens and keeps the rest" do
      fst (apnsOutcome 200 "") `shouldBe` Delivered
      apnsOutcome 400 "{\"reason\":\"BadDeviceToken\"}" `shouldBe` (Gone, "BadDeviceToken")
      fst (apnsOutcome 410 "") `shouldBe` Gone
      fst (apnsOutcome 500 "{\"reason\":\"InternalServerError\"}") `shouldBe` Failed
      fcmOutcome 404 (body "NOT_FOUND" "Requested entity was not found." [object ["errorCode" .= ("UNREGISTERED" :: Text)]])
        `shouldBe` (Gone, "UNREGISTERED Requested entity was not found.")
      fst (fcmOutcome 400 (body "INVALID_ARGUMENT" "The registration token is not a valid FCM registration token" [])) `shouldBe` Gone
      fst (fcmOutcome 400 (body "INVALID_ARGUMENT" "Invalid JSON payload" [])) `shouldBe` Failed

    it "signs an ES256 token that verifies" do
      (public, private) <- generate (getCurveByName SEC_p256r1)
      jwt <- es256 private (object ["alg" .= ("ES256" :: Text)]) (object ["iss" .= ("TEAM" :: Text)])
      case T.splitOn "." jwt of
        [h, c, s] | Right sig <- B64.decodeUnpadded (TE.encodeUtf8 s), BS.length sig == 64 ->
          ECDSA.verify SHA256 public (ECDSA.Signature (os2ip (BS.take 32 sig)) (os2ip (BS.drop 32 sig))) (TE.encodeUtf8 (h <> "." <> c))
            `shouldBe` True
        _ -> expectationFailure (T.unpack jwt)
  where
    fan = BS.pack [200 .. 231]
    target = [("platform", "apns"), ("app", "pro.downwind.app"), ("token", String (T.replicate 32 "cd"))]
    asking ms = toJSONList [object ["rider" .= ("dustin" :: Text), "minutes" .= (ms :: [Int]), "every" .= True]]
    dustin ms = object ["rider" .= ("dustin" :: Text), "minutes" .= (ms :: [Int]), "day" .= Null]
    now0 = timestamp t0
    body status message details = BS.toStrict (encode (object ["error" .= object ["status" .= (status :: Text), "message" .= (message :: Text), "details" .= (details :: [Value])]]))

-- | Each alert's device and title, from a tick at a time (the log written first).
ticks :: World -> Timestamp -> IO [(Device, Text)]
ticks w t = map (\(d, a) -> (d, a.title)) <$> sending w t

sending :: World -> Timestamp -> IO [(Device, Alert)]
sending w t = do
  observeOnce w
  got <- newIORef []
  void (runIn w (pushTick (collect got) t))
  readIORef got

collect :: forall es. IOE :> es => IORef [(Device, Alert)] -> (Sender es)
collect got who _ a = Delivered <$ liftIO (modifyIORef' got (<> [(who, a)]))

-- | Device s is walter: it claims, the bot links it.
walter :: World -> ByteString -> IO ()
walter w s = link w s "walter"

-- | Device s is that rider: it claims, the bot links it.
link :: World -> ByteString -> Text -> IO ()
link w s rider = do
  _ <- signedPost w s "/app/events" [("events", toJSONList ([] :: [Value])), ("claim", toJSON rider)]
  bot w "devices" ["device" .= deviceFor s, "action" .= ("link" :: Text), "rider" .= rider]

-- | A device with every switch off, so only a crew can make it hear
-- anything.
nobody :: World -> ByteString -> IO ()
nobody w s = void $ signedPost w s "/app/push" $
  [ ("platform", "apns"), ("app", "pro.downwind.app"), ("token", String (T.replicate 32 "ab"))
  , ("started", Bool False), ("ended", Bool False), ("messages", Bool False)
  , ("going", Bool False) ]

-- | 'nobody', with help off too: only a crew's help can reach it.
helpless :: World -> ByteString -> IO ()
helpless w s = void $ signedPost w s "/app/push" $
  [ ("platform", "apns"), ("app", "pro.downwind.app"), ("token", String (T.replicate 32 "ab"))
  , ("started", Bool False), ("ended", Bool False), ("messages", Bool False)
  , ("going", Bool False), ("help", Bool False), ("unregistered_help", Bool False) ]

-- | A call for help, sent 30 s before now0.
needHelp :: Value
needHelp = object ["id" .= ("m1-00000000" :: Text), "t" .= epoch (-30), "text" .= ("Need help" :: Text), "urgent" .= True]

-- | A membership that says nothing about any of the four kinds (help is
-- left to the column's default: on).
silent :: (Notify, Notify, Notify, Notify)
silent = (Ignore, Ignore, Ignore, Ignore)

-- | A membership that hears the quick messages and nothing else.
talking :: (Notify, Notify, Notify, Notify)
talking = (Ignore, Ignore, Ignore, Notify)

-- | A crew in the log, as it would be made by hand: an id and a name, and for
-- each rider in it the four kinds *they* want to hear about (going, start,
-- end, messages). Each rider says their own piece; the crew says nothing.
crew :: World -> Text -> [(Text, (Notify, Notify, Notify, Notify))] -> IO ()
crew w name members = do
  -- a uuid, as both databases declare one under; the tests never name a crew
  -- by its id, so a fresh one each time is all any of them needs
  cid <- UUID4.nextRandom
  writing w.db \c -> do
    execute c "INSERT INTO crews(id, name) VALUES (?, ?)" [toField (CrewId cid), toField name]
    for_ members \(rider, (going, started, ended, messages)) ->
      execute c "INSERT INTO crew_members(crew, rider, going, started, ended, messages) VALUES (?, ?, ?, ?, ?, ?)"
        [ toField (CrewId cid), toField rider, toField going, toField started
        , toField ended, toField messages ]

-- | A crew's id, by its name.
crewIdOf :: World -> Text -> IO CrewId
crewIdOf w name = do
  rows <- reading w.db \c -> query c "SELECT id FROM crews WHERE name = ?" [toField name]
  case rows of
    (r : _) -> pure (col "id" r)
    [] -> fail ("no crew " <> T.unpack name)

-- | A rating round, as live/rating sends it: Kīhei's and the north shore's
-- scores (0 to 4) at a stamp.
rating :: World -> Text -> Double -> Double -> IO ()
rating w stamp k n = void $ rawPost w [("Authorization", "Bearer sekrit")] "/backend/records" $ encode $ object
  [ "records" .= [object [ "kind" .= ("rating" :: Text), "stamp" .= stamp
                         , "body" .= object ["rating" .= object ["stamp" .= stamp, "kihei" .= k, "ns" .= n, "rec" .= ("kihei" :: Text)]] ]] ]

-- | Noon HST on the tests' day: past the morning.
noon :: Timestamp
noon = later 7200 (timestamp t0)

bot :: World -> Text -> [Pair] -> IO ()
bot w kind fields = runIn w (handleCommand kind (encode (object (("id" .= ("c1" :: Text)) : fields)))) `shouldReturn` Right ()

-- | Device s wants started and ended for everyone, unless the fields say.
register :: World -> ByteString -> [(Text, Value)] -> IO ()
register w s fields = void $ signedPost w s "/app/push" $
  [("platform", "apns"), ("app", "pro.downwind.app"), ("token", String (T.replicate 32 "ab")), ("started", Bool True), ("ended", Bool True)] <> fields

-- | Points at seconds from t0, in one session at Maliko.
live :: World -> ByteString -> [Double] -> [(Text, Value)] -> IO ()
live w s ts extra = liveAs w s "s1-00000000" ts extra

-- | 'live', for a session with a name of its own: the log keys a session by
-- its id alone, so two riders live at once can't share one.
liveAs :: World -> ByteString -> Text -> [Double] -> [(Text, Value)] -> IO ()
liveAs w s sid ts extra = void $ signedPost w s "/app/live" $
  [ ("session", String sid), ("spot", "maliko"), ("started", "2026-12-01T09:50:00-10:00")
  , ("points", toJSONList [object ["t" .= epoch dt, "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)] | dt <- ts]) ] <> extra

-- | Walter's plan for 14:00 at Kīhei today.
plan :: World -> Text -> Text -> IO ()
plan w cmd clock = void $ signedPost w secretA "/app/events"
  [ ("events", toJSONList [object ["seq" .= (1 :: Int), "ts" .= addUTCTime (-60) t0, "cmd" .= cmd, "run" .= ("2026-12-01/kihei/14" :: Text), "at" .= clock]]) ]

epoch :: Double -> Value
epoch dt = Number (realToFrac (utcTimeToPOSIXSeconds t0) + realToFrac dt)
