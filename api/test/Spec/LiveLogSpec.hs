-- | The live log behind the feed: written within a tick, read back the
-- same at startup, and the went a recorded run adds.
module Spec.LiveLogSpec (spec) where

import           API.Bus                (apiKind)
import           API.Live               (Escort (..), Sharer (..), guestName,
                                         liveKeep)
import           API.Types              (Rider (..))
import           API.Units              (Timestamp (..), later, timestamp)
import           Control.Concurrent.STM (readTVarIO)
import           Data.Aeson             (Value (..), encode, object, (.=))
import           Data.IORef             (readIORef, writeIORef)
import qualified Data.ByteString.Lazy   as LBS
import qualified Data.Map.Strict        as M
import qualified Data.Set               as S
import           Data.Text              (Text)
import           Data.Time              (addUTCTime)
import           Data.Time.Clock.POSIX  (utcTimeToPOSIXSeconds)
import           FX.Live                (FeedHandle (..))
import           FX.Store               (loadFeed)
import           Live.Effects           (tick)
import           Network.HTTP.Types     (statusCode)
import           Network.Wai.Test       (simpleBody, simpleStatus)
import           Live.Feed              (Arrived (..), Feed (..), Session (..),
                                         active)
import           Spec.World
import           Test.Hspec

-- | The feed as the log would rebuild it: points' batch seqs are the log's 0.
asLogged :: Feed -> M.Map Text Session
asLogged f = M.map (\s -> s {points = M.map (\a -> Arrived a.point 0) s.points}) f.sessions

spec :: Spec
spec = do
  it "writes what a batch took within a tick, and reads it back the same" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-120, -60] [("destination", object ["name" .= ("Kanaha" :: Text), "lat" .= (20.9 :: Double), "lon" .= (-156.4 :: Double)])]
    _ <- signedPost w secretB "/app/live"
      [ ("session", "e1-00000000"), ("started", started), ("points", points [-30])
      , ("escort", object ["label" .= ("Support" :: Text), "icon" .= ("⛵" :: Text), "for" .= ["walter" :: Text]])
        -- an escort's message, with its other keys (dwp #209: logged too)
      , ("hints", toList [object ["id" .= ("h1-00000000" :: Text), "t" .= epoch (-30), "kind" .= ("message" :: Text), "text" .= ("Take a breath" :: Text), "color" .= ("green" :: Text), "to" .= ["walter" :: Text]]]) ]
    _ <- live w secretA "s1-00000000" [-30] [ ("messages", toList [object ["id" .= ("m1-00000000" :: Text), "t" .= epoch (-30), "text" .= ("OK" :: Text)]])
                                            , ("acks", toList [String "h1-00000000"]) ]
    observeOnce w
    feed <- readTVarIO w.feed.feed
    t <- clockNow w
    loaded <- runIn w (loadFeed t)
    asLogged loaded `shouldBe` asLogged feed
    (.escort) <$> M.lookup "e1-00000000" loaded.sessions `shouldBe` Just (Just (Escort "⛵" (Just "Support") ["walter"]))
    M.keys . (.hints) <$> M.lookup "e1-00000000" loaded.sessions `shouldBe` Just ["h1-00000000"]
    M.keys . (.acked) <$> M.lookup "s1-00000000" loaded.sessions `shouldBe` Just ["h1-00000000"]

  it "adds a went once a run at a spot has gone on ten minutes, once" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-660, -30] []
    observeOnce w
    observeOnce w
    feed <- readTVarIO w.feed.feed
    ((.went) <$> M.lookup "s1-00000000" feed.sessions) `shouldBe` Just (Just 1)
    s <- getAuth w "/backend/sync"
    [at ["cmd"] e | Just (Array es) <- [at ["events"] (jsonBody s)], e <- foldr (:) [] es] `shouldBe` [Just (String "went")]
    map apiKind <$> sentMessages w `shouldReturn` ["live"]

  it "counts a run that went quiet before a restart as told already" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    observeOnce w
    t <- clockNow w
    -- quiet past 'active', well short of the hour an ended run stays shown
    runIn w (loadFeed (later (active + 60) t)) >>= \f -> f.quiet `shouldBe` S.fromList ["s1-00000000"]

  it "keeps an old session in the log until the dwp database has it" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    observeOnce w
    t <- clockNow w
    writeIORef w.clock (addUTCTime (liveKeep + 60) t0)
    _ <- runIn w (tick w.feed 0 (Timestamp 0))
    readTVarIO w.feed.feed >>= \f -> M.keys f.sessions `shouldBe` []
    runIn w (loadFeed t) >>= \f -> M.keys f.sessions `shouldBe` ["s1-00000000"]

  it "serves the log a page at a time for the sync" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30, -20] []
    observeOnce w
    page <- jsonBody <$> getAuth w "/backend/table/live_points?limit=1"
    (at ["rows", "0", "session"] page, at ["rows", "1"] page) `shouldBe` (Just (String "s1-00000000"), Nothing)
    sessions <- jsonBody <$> getAuth w "/backend/table/live_sessions"
    at ["rows", "0", "id"] sessions `shouldBe` Just (String "s1-00000000")
    nope <- jsonBody <$> getAuth w "/backend/table/mqtt_outbox"
    at ["error"] nope `shouldBe` Just (String "no table mqtt_outbox")

  it "keeps the conditions services' records for the sync, once each" do
    w <- newWorld
    let post = rawPost w [("Authorization", "Bearer sekrit")] "/backend/records" (encode (object ["records" .= [rec]]))
        rec = object ["kind" .= ("rating" :: Text), "stamp" .= ("2026-12-24T07:00:00-10:00" :: Text), "body" .= object ["kihei" .= (7 :: Int)]]
    (at ["new"] . jsonBody <$> post) `shouldReturn` Just (Number 1)
    (at ["new"] . jsonBody <$> post) `shouldReturn` Just (Number 0)
    page <- jsonBody <$> getAuth w "/backend/table/records"
    (at ["rows", "0", "kind"] page, at ["rows", "1"] page) `shouldBe` (Just (String "rating"), Nothing)

  it "hands its backup the whole log as an SQLite file" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    r <- getAuth w "/backend/snapshot"
    (statusCode (simpleStatus r), LBS.take 16 (simpleBody r)) `shouldBe` (200, "SQLite format 3\0")
    (statusCode . simpleStatus <$> get w "/backend/snapshot") `shouldReturn` 401

  it "ends a rider's sessions and bans them for a while, through a restart" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    r <- rawPost w [("Authorization", "Bearer sekrit")] "/backend/live/ban" (encode (object ["who" .= who, "minutes" .= (10 :: Double)]))
    (statusCode (simpleStatus r), at ["ended"] (jsonBody r)) `shouldBe` (200, Just (toList [String "s1-00000000"]))
    r2 <- live w secretA "s2-00000000" [-10] []
    (statusCode (simpleStatus r2), at ["error"] (jsonBody r2)) `shouldBe` (403, Just (String "live sharing is off for 10 more min"))
    observeOnce w
    t <- clockNow w
    runIn w (loadFeed t) >>= \f -> do
      -- a guest seen live is banned by its device (dwp #201)
      M.keys f.bans `shouldBe` [ByDevice (deviceFor secretA)]
      (.ended) <$> M.lookup "s1-00000000" f.sessions `shouldBe` Just (Just t)
    _ <- rawPost w [("Authorization", "Bearer sekrit")] "/backend/live/ban" (encode (object ["who" .= who, "minutes" .= (0 :: Double)]))
    runIn w (loadFeed t) >>= \f -> M.keys f.bans `shouldBe` []
    (statusCode . simpleStatus <$> live w secretA "s2-00000000" [-10] []) `shouldReturn` 200

  it "keeps refusing a session an admin ended, through a restart (dwp #199)" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    observeOnce w
    r <- rawPost w [("Authorization", "Bearer sekrit")] "/backend/live/end" (encode (object ["who" .= who]))
    (statusCode (simpleStatus r), at ["ended"] (jsonBody r)) `shouldBe` (200, Just (toList [String "s1-00000000"]))
    observeOnce w
    t <- clockNow w
    runIn w (loadFeed t) >>= \f -> f.stopped `shouldBe` S.fromList ["s1-00000000"]

  it "forgets what's older than it keeps, in the feed and the log" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    observeOnce w
    t <- clockNow w
    synced w
    writeIORef w.clock (addUTCTime (liveKeep + 60) t0)
    _ <- runIn w (tick w.feed 0 (Timestamp 0))
    readTVarIO w.feed.feed >>= \f -> M.keys f.sessions `shouldBe` []
    runIn w (loadFeed t) >>= \f -> M.keys f.sessions `shouldBe` []
  where
    who = (\(Rider r) -> r) (guestName (deviceFor secretA))
    started = String "2026-12-01T09:40:00-10:00"
    live w s sid ts extra = signedPost w s "/app/live" ([("session", String sid), ("spot", "maliko"), ("started", started), ("points", points ts)] <> extra)
    points ts = toList [object ["t" .= epoch dt, "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)] | dt <- ts]
    epoch :: Double -> Value
    epoch dt = Number (realToFrac (utcTimeToPOSIXSeconds t0) + realToFrac dt)
    toList = Array . foldr (\x v -> pure x <> v) mempty
    clockNow w = timestamp <$> readIORef w.clock
    -- the sync asking after keys past everything: the database has it all
    synced w = mapM_ (getAuth w)
      [ "/backend/table/live_sessions?after=%5B4102444800%2C%22%22%5D"
      , "/backend/table/live_points?after=%5B4102444800%2C%22%22%2C0%5D"
      , "/backend/table/live_messages?after=%5B4102444800%2C%22%22%2C%22%22%5D"
      , "/backend/table/live_hints?after=%5B4102444800%2C%22%22%2C%22%22%5D"
      , "/backend/table/live_hint_receipts?after=%5B4102444800%2C%22%22%2C%22%22%2C%22%22%5D" ]
