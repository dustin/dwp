module Spec.RulesSpec (spec) where

import API.Rules
import API.Types
import Data.Either (isLeft, isRight)
import Data.Text (Text)
import Data.Time (UTCTime, addUTCTime, fromGregorian)
import Spec.World (t0)
import Test.Hspec

ev :: Int -> Cmd -> Event
ev n c = evFull n (addUTCTime (-60) t0) c Nothing Nothing

-- (Built whole: a record update would have to say which of the records
-- with an @at@ it means.)
evFull :: Int -> UTCTime -> Cmd -> Maybe Text -> Maybe Int -> Event
evFull n ts c = Event n ts c (RunKey (fromGregorian 2026 12 1) "maliko" 10)

atT :: Text -> Event
atT a = evFull 1 (addUTCTime (-60) t0) Going (Just a) Nothing

scored :: Int -> Event
scored s = evFull 1 (addUTCTime (-60) t0) Rate Nothing (Just s)

when' :: UTCTime -> Event
when' ts = evFull 1 ts NotGoing Nothing Nothing

batch :: [Event] -> EventBatch
batch es = EventBatch "k" es Nothing Nothing

spec :: Spec
spec = do
  it "wants at for going and a score 0-10 for rate" do
    checkEvent t0 (ev 1 Going) `shouldBe` Left (Refusal "going needs at: HH:MM")
    checkEvent t0 (atT "10:30") `shouldSatisfy` isRight
    checkEvent t0 (atT "24:00") `shouldSatisfy` isLeft
    checkEvent t0 (scored 11) `shouldSatisfy` isLeft
    checkEvent t0 (scored 0) `shouldSatisfy` isRight
  it "refuses old, future and unnumbered events" do
    checkEvent t0 (when' (addUTCTime (-3 * 86400) t0)) `shouldBe` Left (Refusal "ts out of range")
    checkEvent t0 (when' (addUTCTime 3600 t0)) `shouldBe` Left (Refusal "ts out of range")
    checkEvent t0 (ev 0 NotGoing) `shouldSatisfy` isLeft
  it "takes a batch whole or not at all" do
    checkBatch t0 (batch [ev 1 NotGoing, ev 2 Going]) `shouldSatisfy` isLeft
    checkBatch t0 (batch (map (`ev` NotGoing) [1 .. 101])) `shouldSatisfy` isLeft
  it "acks the ignored outcomes too, so the device drains them" do
    acked 2 [ev 3 (Ignored "went")] `shouldBe` 3
    acked 5 [ev 3 NotGoing] `shouldBe` 5
  it "knows a name when it sees one" do
    checkName "walter" `shouldBe` Right "walter"
    checkName "Walter" `shouldSatisfy` isLeft
    checkName "w" `shouldSatisfy` isLeft
  it "counts today and yesterday in Hawaiʻi" do
    recentDays t0 `shouldBe` [fromGregorian 2026 11 30, fromGregorian 2026 12 1]
