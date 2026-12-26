-- | The run events and devices in SQLite: the cases the first server's tests
-- covers, against the same SQL.
module Spec.StoreEventsSpec (spec) where

import           API.Check             (Check)
import           API.Counts            (RunCount (..), SpotCounts (..),
                                        Tally (..), Who (..), spotCounts)
import           API.Events
import           API.Time              (hst, isoSeconds)
import           API.Types             (Device (..), Refusal (..), Rider (..))
import           API.Units             (Timestamp (..))
import           Data.Aeson            (Value (..), object, toJSON, (.=))
import qualified Data.Aeson.Key        as K
import           Data.Either           (isRight)
import           Data.List             (sort)
import           Data.Text             (Text)
import           Data.Time             (NominalDiffTime, UTCTime (..),
                                        addUTCTime, fromGregorian,
                                        utcToZonedTime)
import           Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import           Store.Db
import           Store.Events

import           Store.Schema          (migrate)
import           Test.Hspec            hiding (after)

-- | 2026-12-01 08:00 HST.
now :: UTCTime
now = UTCTime (fromGregorian 2026 12 1) (18 * 3600)

phone, watch, other :: Device
phone = Device "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
watch = Device "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
other = Device "cccccccccccccccccccccccccccccccc"

hex :: Device -> Text
hex (Device d) = d

run10 :: Text
run10 = "2026-12-01/kihei/10"

newDb :: IO Db
newDb = do
  db <- openDb ":memory:"
  reading db migrate
  pure db

-- | A write that isn't refused, for the tests.
write :: Db -> (Conn -> IO a) -> IO a
write db f = either (error . show) id <$> transaction db (fmap Right . f)

-- | An event as the apps send it, from @ago@ before now.
evAt :: NominalDiffTime -> Int -> Text -> Text -> [(Text, Value)] -> Value
evAt ago n cmd run extra =
  object (["seq" .= n, "ts" .= isoSeconds (utcToZonedTime hst (addUTCTime (negate ago) now)), "cmd" .= cmd, "run" .= run] <> pairs extra)

ev :: Int -> Text -> Text -> [(Text, Value)] -> Value
ev = evAt 60

at' :: Text -> (Text, Value)
at' t = ("at", String t)

score :: Int -> (Text, Value)
score n = ("score", toJSON n)

pairs :: [(Text, Value)] -> [(K.Key, Value)]
pairs kvs = [(K.fromText k, v) | (k, v) <- kvs]

batchOf :: [Value] -> [(Text, Value)] -> Check EventBatch
batchOf evs extra = parseBatch now (object (["key" .= ("k" :: Text), "events" .= evs] <> pairs extra))

-- | Send a batch as a device: the ack.
send :: Db -> Device -> [Value] -> [(Text, Value)] -> IO Int
send db who evs extra = either (error . show) (\b -> write db \c -> acceptEvents c who b from now) (batchOf evs extra)

-- | The address a test batch comes from.
from :: Maybe Text
from = Just "203.0.113.9"

claimAs :: Db -> Device -> Text -> IO (Maybe Account)
claimAs db who name = send db who [] [("claim", String name)] >> accountOf db who

accountOf :: Db -> Device -> IO (Maybe Account)
accountOf db who = reading db (`account` who)

deviceOf :: Db -> Device -> IO DeviceRow
deviceOf db who = reading db (`deviceRow` who) >>= maybe (error "no row") pure

mineOf :: Db -> Device -> IO [Mine]
mineOf db who = reading db \c -> mine c who now

admin :: Db -> Text -> PeopleAction -> Maybe Text -> IO (Check Device)
admin db prefix action rider = transaction db \c -> change c prefix action rider (Just "a note") now

refusal :: Check a -> Maybe Text
refusal = either (\(Refusal r) -> Just r) (const Nothing)

linked, waiting :: Text -> Maybe Account
linked name = Just (Account name Linked Nothing)
waiting name = Just (Account name Pending Nothing)

spec :: Spec
spec = do
  it "keeps when a device last called, and with what, per path" do
    db <- newDb
    let later = addUTCTime 3600 now
    write db \c -> noteCall c other "/app/live" "DwpPhone/41 CFNetwork/1568 Darwin/24.0.0" now
    write db \c -> noteCall c other "/app/live" "DwpPhone/41 CFNetwork/1568 Darwin/24.0.0" now
    write db \c -> noteCall c other "/app/events" "DwpPhone/42 CFNetwork/1568 Darwin/24.0.0" later
    p <- deviceOf db other
    (p.seen, p.agent) `shouldBe` (Just (isoSeconds (utcToZonedTime hst later)), Just "DwpPhone/42 CFNetwork/1568 Darwin/24.0.0")
    map (\d -> (d.path, d.n)) p.calls `shouldBe` [("/app/events", 1), ("/app/live", 2)]
  it "keeps the latest plan and the rating, and acks the highest seq" do
    db <- newDb
    send db phone [ev 1 "going" run10 [at' "10:30"]] [] `shouldReturn` 1
    send db phone [ev 2 "going" run10 [at' "11:00"], ev 3 "rate" run10 [score 8]] [] `shouldReturn` 3
    mineOf db phone `shouldReturn` [Mine run10 Going (Just "11:00") Nothing, Mine run10 Rate Nothing (Just 8)]
    mineOf db other `shouldReturn` []

  it "settles the same whatever the order, and acks a resend" do
    db <- newDb
    _ <- send db phone [ev 2 "not-going" run10 []] []
    send db phone [ev 1 "going" run10 [at' "13:00"], ev 2 "not-going" run10 []] [] `shouldReturn` 2
    map (.cmd) <$> mineOf db phone `shouldReturn` [NotGoing]

  it "acks the outcomes a device still sends, and keeps none of them" do
    db <- newDb
    send db phone [ev 1 "going" run10 [at' "13:00"], ev 2 "didnt-go" run10 [], ev 3 "went" run10 [], ev 4 "clear-outcome" run10 []] []
      `shouldReturn` 4
    map (.cmd) <$> mineOf db phone `shouldReturn` [Going]

  it "refuses a whole batch for one bad event, in Python's words" do
    refusal (batchOf [ev 1 "going" run10 []] []) `shouldBe` Just "going needs at: HH:MM"
    refusal (batchOf [ev 1 "going" run10 [at' "25:00"]] []) `shouldBe` Just "going needs at: HH:MM"
    refusal (batchOf [ev 1 "rate" run10 [score 11]] []) `shouldBe` Just "rate needs score 0-10"
    refusal (batchOf [ev 1 "went" "2026-12-01/hookipa/10" []] []) `shouldBe` Just "bad run '2026-12-01/hookipa/10'"
    refusal (batchOf [ev 1 "jump" run10 []] []) `shouldBe` Just "unknown cmd 'jump'"
    refusal (batchOf [ev 0 "rate" run10 [score 5]] []) `shouldBe` Just "seq must be a positive integer"
    refusal (batchOf [evAt (3 * 86400) 1 "rate" run10 [score 5]] []) `shouldBe` Just "ts out of range"
    refusal (batchOf [ev 1 "rate" run10 [score 5, ("ts", "2026-12-01T07:59:00")]] []) `shouldBe` Just "ts needs an offset"
    refusal (batchOf [] [("claim", toJSON (7 :: Int))]) `shouldBe` Just "claim is a name"
    refusal (batchOf [] [("devices", toJSON ["nope" :: Text])]) `shouldBe` Just "devices is a list of at most 4 device hashes"
    isRight (batchOf [ev 1 "rate" run10 [score 5, ("ts", "2026-12-01T17:59:00Z")]] []) `shouldBe` True

  it "pages the log by id for the sync" do
    db <- newDb
    _ <- send db phone [ev h "rate" ("2026-12-01/kihei/" <> h2) [score 5] | (h, h2) <- zip [1 ..] ["08", "09", "10", "11"]] []
    map (.id) <$> reading db (\c -> after c 2 1000) `shouldReturn` [3, 4]

  it "takes a claim, links it, and keeps a refused one refused" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] []
    accountOf db phone `shouldReturn` Nothing
    claimAs db phone "Dustin " `shouldReturn` waiting "dustin"
    admin db (hex phone) Link (Just "dustin") `shouldReturn` Right phone
    claimAs db phone "dustin" `shouldReturn` linked "dustin"
    -- a new claim while linked waits for approval; refusing it keeps the link
    claimAs db phone "dustin2" `shouldReturn` waiting "dustin2"
    _ <- admin db (hex phone) Refuse Nothing
    accountOf db phone `shouldReturn` Just (Account "dustin2" Refused (Just "not approved"))
    claimAs db phone "dustin2" `shouldReturn` Just (Account "dustin2" Refused (Just "not approved"))
    claimAs db phone "dustin" `shouldReturn` linked "dustin"

  it "reads the app's version from a call's User-Agent" do
    agentVer Nothing "DownwindPro-wear/1.0.2162 (Android 15; Google Pixel Watch 3)" `shouldBe` Just "1.0.2162"
    agentVer (Just "1.0.41") "DwpPhone/57 CFNetwork/1568.200.51 Darwin/24.1.0" `shouldBe` Just "1.0.57"
    agentVer Nothing "DwpWatch/57 CFNetwork/1568 Darwin/24.1.0" `shouldBe` Just "1.0.57"
    agentVer (Just "1.0.1001") "Dalvik/2.1.0 (Linux; U; Android 15; Pixel Watch 3 Build/BW1A)" `shouldBe` Nothing
    agentVer Nothing "Mozilla/5.0 (Macintosh) Version/18.2 Safari/605.1.15" `shouldBe` Nothing

  it "keeps a device's ver to what it calls with now" do
    db <- newDb
    _ <- send db phone [] [("claim", String "walter"), ("ver", "1.0.1001")]
    write db \c -> noteCall c phone "/app/events" "DownwindPro-phone/1.0.1941 (Android 17; Google Pixel 7)" now
    ((.ver) <$> deviceOf db phone) `shouldReturn` Just "1.0.1941"
    write db \c -> noteCall c phone "/app/events" "Dalvik/2.1.0 (Linux; U; Android 17)" now
    ((.ver) <$> deviceOf db phone) `shouldReturn` Just "1.0.1941"

  it "keeps what a claim said about itself, and where it came from" do
    db <- newDb
    _ <- send db phone [] [("claim", String "walter"), ("via", "a friend"), ("model", "Pixel Watch 3"),
                           ("os", "Android 15 (SDK 35)"), ("ver", "1.0.2")]
    row <- deviceOf db phone
    (row.via, row.model, row.os, row.ver, row.ip)
      `shouldBe` (Just "a friend", Just "Pixel Watch 3", Just "Android 15 (SDK 35)", Just "1.0.2", from)
    -- a name that won't do still says what it was
    db2 <- newDb
    _ <- send db2 watch [] [("claim", "api")]
    row2 <- deviceOf db2 watch
    (row2.refused, row2.ip) `shouldBe` (Just "api", from)

  it "lets a claim nobody answers expire, and ask again" do
    db <- newDb
    _ <- claimAs db phone "walter"
    write db (`expire` addUTCTime (23 * 3600) now)
    accountOf db phone `shouldReturn` waiting "walter"
    write db (`expire` addUTCTime (25 * 3600) now)
    accountOf db phone `shouldReturn` Just (Account "walter" Expired (Just "nobody answered; ask again"))
    claimAs db phone "walter" `shouldReturn` waiting "walter"

  it "answers a bad name in the account, and keeps the events" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] [("claim", "api")]
    accountOf db phone `shouldReturn` Just (Account "api" Refused (Just "that name is reserved"))
    send db phone [ev 2 "going" run10 [at' "10:30"]] [("claim", "x")] `shouldReturn` 2
    accountOf db phone `shouldReturn` Just (Account "x" Refused (Just "2-20 letters, digits or -, starting with a letter"))
    refusal <$> admin db (hex phone) Link (Just "www") `shouldReturn` Just "rider: that name is reserved"

  it "links a watch through the phone that vouches for it" do
    db <- newDb
    _ <- send db watch [ev 1 "going" run10 [at' "10:30"]] [("claim", "dustin")]
    _ <- send db phone [] [("claim", "dustin"), ("devices", toJSON [hex watch])]
    accountOf db watch `shouldReturn` waiting "dustin"
    _ <- admin db (hex phone) Link (Just "dustin")
    accountOf db watch `shouldReturn` linked "dustin"
    -- vouching again is a no-op; a stranger can't take it over
    _ <- send db other [] [("devices", toJSON [hex watch])]
    reading db (`riderOf` watch) `shouldReturn` Just (Rider "dustin")
    _ <- admin db (hex phone) Unlink Nothing
    accountOf db watch `shouldReturn` Nothing

  it "counts a phone and the watch it vouches for once, and leaves hidden devices out" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] [("devices", toJSON [hex watch])]
    _ <- send db watch [evAt 30 1 "going" run10 [at' "11:00"]] []
    _ <- send db other [ev 1 "going" run10 [at' "10:30"]] []
    _ <- admin db (hex other) Hide Nothing
    spotCounts "kihei" <$> reading db (`publicDay` utctDay now) `shouldReturn`
      SpotCounts [RunCount run10 10 (Tally [] 0 0 Nothing) (Who [] []) (Just (Tally [("11:00", 1)] 0 0 Nothing))]

  it "forgets a device: no name, no claim, no push, its watch on its own, its events kept" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] [("claim", "dustin"), ("devices", toJSON [hex watch])]
    _ <- admin db (hex phone) Link (Just "dustin")
    writing db (\c -> execute c "INSERT INTO push_devices(device, platform, app, token, started, ended, updated) VALUES (?, 'apns', 'a', 't', 1, 1, 0)" [toField phone])
    accountOf db watch `shouldReturn` linked "dustin"
    refusal <$> admin db (hex phone) Forget Nothing `shouldReturn` Nothing
    accountOf db phone `shouldReturn` Nothing
    accountOf db watch `shouldReturn` Nothing
    reading db (`riderOf` watch) `shouldReturn` Nothing
    reading db (\c -> length <$> query c "SELECT 1 FROM push_devices" []) `shouldReturn` 0
    reading db (\c -> length <$> query c "SELECT 1 FROM events WHERE device = ?" [toField phone]) `shouldReturn` 1
    -- it can ask again
    claimAs db phone "walter" `shouldReturn` waiting "walter"

  it "forgets test devices unused for two weeks, and nobody else's" do
    db <- newDb
    _ <- claimAs db phone "dustin"
    _ <- admin db (hex phone) Link (Just "dustin")
    write db \c -> noteCall c phone "/app/state" "DownwindPro-phone/1.0.57 (iOS 26.1; iPhone18,1)" now
    -- a simulator linked to a real rider, and a device asking for a test rider
    _ <- claimAs db other "dustin"
    _ <- admin db (hex other) Link (Just "dustin")
    write db \c -> noteCall c other "/app/state" "DownwindPro-phone/1.0.57 (iOS 26.1; arm64)" now
    _ <- claimAs db watch "test-user7"
    sort . map (\p -> (p.device, testDevice p)) <$> reading db (`devices` Nothing)
      `shouldReturn` [(phone, False), (watch, True), (other, True)]
    write db (`forgetStaleTests` addUTCTime (13 * 86400) now) `shouldReturn` []
    gone <- write db (`forgetStaleTests` addUTCTime (15 * 86400) now)
    sort (map (\p -> (p.device, p.rider, p.claim)) gone) `shouldBe` [(watch, Nothing, Nothing), (other, Nothing, Nothing)]
    accountOf db phone `shouldReturn` linked "dustin"
    accountOf db other `shouldReturn` Nothing
    accountOf db watch `shouldReturn` Nothing
    -- nothing left to forget: the next sweep finds nothing
    write db (`forgetStaleTests` addUTCTime (16 * 86400) now) `shouldReturn` []

  it "keeps what a forgotten test device linked: a simulator's browser stays signed in" do
    db <- newDb
    -- a simulator linked to a real rider links a real browser by its code
    _ <- claimAs db other "dustin"
    _ <- admin db (hex other) Link (Just "dustin")
    write db \c -> noteCall c other "/app/state" "DownwindPro-phone/1.0.57 (iOS 26.1; arm64)" now
    _ <- send db other [] [("devices", toJSON [hex watch])]
    write db \c -> noteCall c watch "/app/events" "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15" (addUTCTime (20 * 86400) now)
    accountOf db watch `shouldReturn` linked "dustin"
    gone <- write db (`forgetStaleTests` addUTCTime (15 * 86400) now)
    map (\p -> p.device) gone `shouldBe` [other]
    accountOf db other `shouldReturn` Nothing
    accountOf db watch `shouldReturn` linked "dustin"
    reading db (`riderOf` watch) `shouldReturn` Just (Rider "dustin")

  it "links a watch at once when the phone already is" do
    db <- newDb
    _ <- send db phone [] [("claim", "dustin")]
    _ <- admin db (hex phone) Link (Just "dustin")
    _ <- send db phone [] [("devices", toJSON [hex watch])]
    accountOf db watch `shouldReturn` linked "dustin"

  it "shows each of a rider's devices what any of them said" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] [("devices", toJSON [hex watch])]
    _ <- send db watch [evAt 0 1 "rate" run10 [score 8]] []
    mineOf db watch `shouldReturn` [Mine run10 Going (Just "10:30") Nothing, Mine run10 Rate Nothing (Just 8)]
    mineOf db phone `shouldReturn` [Mine run10 Going (Just "10:30") Nothing, Mine run10 Rate Nothing (Just 8)]
    mineOf db other `shouldReturn` []

  it "lets the later ts win between devices, whatever their seqs" do
    db <- newDb
    _ <- send db phone [] [("devices", toJSON [hex watch])]
    _ <- send db watch [ev 50 "going" run10 [at' "10:45"]] []
    _ <- send db phone [evAt 0 1 "not-going" run10 []] []
    map (.cmd) <$> mineOf db watch `shouldReturn` [NotGoing]

  it "adds a went for the run the group planned, once, with a seq of its own" do
    db <- newDb
    _ <- send db phone [ev 1 "going" "2026-12-01/kihei/07" [at' "07:00"], ev 2 "going" "2026-12-01/kihei/14" [at' "14:00"]]
      [("devices", toJSON [hex watch])]
    write db (\c -> went c watch "kihei" (startedAt 7 20) now) >>= (`shouldSatisfy` (/= Nothing))
    write db (\c -> went c watch "kihei" (startedAt 7 30) now) `shouldReturn` Nothing
    _ <- write db \c -> went c watch "maliko" (startedAt 7 20) now -- no plan there: the hour it started
    ms <- mineOf db phone
    ms `shouldContain` [Mine "2026-12-01/kihei/07" Went Nothing Nothing]
    ms `shouldContain` [Mine "2026-12-01/maliko/07" Went Nothing Nothing]
    send db watch [] [] `shouldReturn` 0 -- the watch's own counter is untouched

  it "hides, notes and lists devices, and finds them by a prefix" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] []
    _ <- send db other [ev 1 "going" run10 [at' "10:30"]] []
    refusal <$> admin db "aa" Hide Nothing `shouldReturn` Just "give at least 4 characters of the device"
    refusal <$> admin db "dddd" Hide Nothing `shouldReturn` Just "0 devices match 'dddd'"
    admin db "aaaaaa" Hide Nothing `shouldReturn` Right phone
    listed <- reading db (`devices` Just "2026-11-30")
    [(p.hidden, p.note) | p <- listed, p.device == phone] `shouldBe` [(1, Just "a note")]
    length listed `shouldBe` 2
    reading db (`devices` Just "2026-12-02") `shouldReturn` []

  it "quiets a device and lets it speak again" do
    db <- newDb
    _ <- send db phone [ev 1 "going" run10 [at' "10:30"]] []
    admin db "aaaaaa" Quiet Nothing `shouldReturn` Right phone
    quiet db `shouldReturn` [1]
    admin db "aaaaaa" Unquiet Nothing `shouldReturn` Right phone
    quiet db `shouldReturn` [0]
  where
    quiet db = (\ps -> [p.quiet | p <- ps, p.device == phone]) <$> reading db (`devices` Nothing)
    startedAt :: Int -> Int -> Timestamp
    startedAt h m = Timestamp (realToFrac (utcTimeToPOSIXSeconds (UTCTime (fromGregorian 2026 12 1) (fromIntegral ((h + 10) * 3600 + m * 60)))))
