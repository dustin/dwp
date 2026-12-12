module Spec.FeedSpec (spec) where

import API.Types
import API.Units
import Data.Map.Strict qualified as M
import FX.Feed (apply, finishShown, quietAfter, snapshot)
import Test.Hspec

walter :: Rider
walter = Rider "walter"

-- | Seconds into the test's epoch.
sec :: Double -> Timestamp
sec = Timestamp

batch :: [Double] -> Bool -> [QuickMessage] -> LiveBatch
batch ts ended msgs =
  LiveBatch "k" "s1" (Just "maliko") (sec 1000) [Point (sec t) (Latitude 20.9) (Longitude (-156.2)) (Just (Speed 4)) Nothing | t <- ts] msgs Nothing Nothing Nothing Nothing ended

isStarted, isEnded, isSaid :: LiveEdge -> Bool
isStarted = \case Started _ -> True; _ -> False
isEnded = \case EndedRun _ -> True; _ -> False
isSaid = \case Said _ _ -> True; _ -> False

spec :: Spec
spec = do
  it "starts a session once and keeps a point once per time" startsOnce
  it "says each message once, and the end once" saysOnce
  it "shows points after T, quiet runs as quiet, and drops finished ones" showsRecent

startsOnce :: Expectation
startsOnce = do
  (l1, l2) `shouldBe` (sec 1010, sec 1020)
  map isStarted e1 `shouldBe` [True]
  e2 `shouldBe` []
  map (\r -> length r.points) (snapshot 2 Nothing (sec 1020) Nothing s2).riders `shouldBe` [3]
  where
    ((l1, e1), s1) = apply walter (batch [1000, 1010] False []) (sec 1010) M.empty
    ((l2, e2), s2) = apply walter (batch [1010, 1020] False []) (sec 1020) s1

saysOnce :: Expectation
saysOnce = do
  (filter isSaid e1, filter isEnded e1) `shouldSatisfy` \(a, b) -> length a == 1 && null b
  (filter isSaid e2, filter isEnded e2) `shouldSatisfy` \(a, b) -> null a && length b == 1
  e3 `shouldBe` []
  where
    m = QuickMessage "q1" (sec 1015) "Going to be a while" False
    ((_, e1), s1) = apply walter (batch [1010] False [m]) (sec 1010) M.empty
    ((_, e2), s2) = apply walter (batch [1020] True [m]) (sec 1020) s1
    ((_, e3), _) = apply walter (batch [] True []) (sec 1030) s2

showsRecent :: Expectation
showsRecent = do
  map (\r -> length r.points) (riders (sec 1020) (Just (sec 1010))) `shouldBe` [1]
  map (.state) (riders (later (quietAfter + 1) (sec 1020)) Nothing) `shouldBe` [Quiet]
  riders (later (finishShown + 1) (sec 1020)) Nothing `shouldBe` []
  (snapshot 1 (Just [Rider "dustin"]) (sec 1020) Nothing s).riders `shouldBe` []
  where
    (_, s) = apply walter (batch [1000, 1010, 1020] False []) (sec 1020) M.empty
    riders t since = (snapshot 1 Nothing t since s).riders
