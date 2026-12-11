module Spec.FeedSpec (spec) where

import API.Types
import Data.Map.Strict qualified as M
import FX.Feed (apply, finishShown, quietAfter, snapshot)
import Test.Hspec

walter :: Rider
walter = Rider "walter"

batch :: [Double] -> Bool -> [QuickMessage] -> LiveBatch
batch ts ended msgs =
  LiveBatch "k" "s1" (Just "maliko") 1000 [Point t 20.9 (-156.2) (Just 4) Nothing | t <- ts] msgs Nothing Nothing Nothing Nothing ended

isStarted, isEnded, isSaid :: LiveEdge -> Bool
isStarted = \case Started _ -> True; _ -> False
isEnded = \case EndedRun _ -> True; _ -> False
isSaid = \case Said _ _ -> True; _ -> False

spec :: Spec
spec = do
  it "starts a session once and keeps a point once per time" do
    let ((l1, e1), s1) = apply walter (batch [1000, 1010] False []) 1010 M.empty
        ((l2, e2), s2) = apply walter (batch [1010, 1020] False []) 1020 s1
    (l1, l2) `shouldBe` (1010, 1020)
    map isStarted e1 `shouldBe` [True]
    e2 `shouldBe` []
    let snap = snapshot 2 Nothing 1020 0 s2
    map (\r -> length r.points) snap.riders `shouldBe` [3]
  it "says each message once, and the end once" do
    let m = QuickMessage "q1" 1015 "Going to be a while" False
        ((_, e1), s1) = apply walter (batch [1010] False [m]) 1010 M.empty
        ((_, e2), s2) = apply walter (batch [1020] True [m]) 1020 s1
        ((_, e3), _) = apply walter (batch [] True []) 1030 s2
    (filter isSaid e1, filter isEnded e1) `shouldSatisfy` \(a, b) -> length a == 1 && null b
    (filter isSaid e2, filter isEnded e2) `shouldSatisfy` \(a, b) -> null a && length b == 1
    e3 `shouldBe` []
  it "shows points after T, quiet runs as quiet, and drops finished ones" do
    let ((_, _), s) = apply walter (batch [1000, 1010, 1020] False []) 1020 M.empty
        riders t after = (snapshot 1 Nothing t after s).riders
    map (\r -> length r.points) (riders 1020 1010) `shouldBe` [1]
    map (.state) (riders (1020 + quietAfter + 1) 0) `shouldBe` [Quiet]
    riders (1020 + finishShown + 1) 0 `shouldBe` []
    (snapshot 1 (Just [Rider "dustin"]) 1020 0 s).riders `shouldBe` []
