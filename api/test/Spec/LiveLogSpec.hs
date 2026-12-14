-- | The live log behind the feed: written within a tick, read back the
-- same at startup, and the went a recorded run adds.
module Spec.LiveLogSpec (spec) where

import           API.Bus                (apiKind)
import           API.Live               (Escort (..), liveKeep)
import           API.Units              (Timestamp (..), later, timestamp)
import           Control.Concurrent.STM (readTVarIO)
import           Data.Aeson             (Value (..), object, (.=))
import           Data.IORef             (readIORef, writeIORef)
import qualified Data.Map.Strict        as M
import qualified Data.Set               as S
import           Data.Text              (Text)
import           Data.Time              (addUTCTime)
import           Data.Time.Clock.POSIX  (utcTimeToPOSIXSeconds)
import           FX.Live                (FeedHandle (..))
import           FX.Store               (loadFeed)
import           Live.Effects           (tick)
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
      , ("escort", object ["label" .= ("Support" :: Text), "icon" .= ("⛵" :: Text), "for" .= ["walter" :: Text]]) ]
    _ <- live w secretA "s1-00000000" [-30] [("messages", toList [object ["id" .= ("m1-00000000" :: Text), "t" .= epoch (-30), "text" .= ("OK" :: Text)]])]
    observeOnce w
    feed <- readTVarIO w.feed.feed
    t <- clockNow w
    loaded <- runIn w (loadFeed t)
    asLogged loaded `shouldBe` asLogged feed
    (.escort) <$> M.lookup "e1-00000000" loaded.sessions `shouldBe` Just (Just (Escort "⛵" (Just "Support") ["walter"]))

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

  it "forgets what's older than it keeps, in the feed and the log" do
    w <- newWorld
    _ <- live w secretA "s1-00000000" [-30] []
    observeOnce w
    t <- clockNow w
    writeIORef w.clock (addUTCTime (liveKeep + 60) t0)
    _ <- runIn w (tick w.feed 0 (Timestamp 0))
    readTVarIO w.feed.feed >>= \f -> M.keys f.sessions `shouldBe` []
    runIn w (loadFeed t) >>= \f -> M.keys f.sessions `shouldBe` []
  where
    started = String "2026-12-01T09:40:00-10:00"
    live w s sid ts extra = signedPost w s "/app/live" ([("session", String sid), ("spot", "maliko"), ("started", started), ("points", points ts)] <> extra)
    points ts = toList [object ["t" .= epoch dt, "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)] | dt <- ts]
    epoch :: Double -> Value
    epoch dt = Number (realToFrac (utcTimeToPOSIXSeconds t0) + realToFrac dt)
    toList = Array . foldr (\x v -> pure x <> v) mempty
    clockNow w = timestamp <$> readIORef w.clock
