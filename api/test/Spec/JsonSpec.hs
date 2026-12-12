module Spec.JsonSpec (spec) where

import API.Types
import API.Units (Latitude (..), Longitude (..), Speed (..), Timestamp (..))
import Data.Aeson (Value, decode, encode, object, toJSON, (.=))
import Data.Aeson qualified as A
import Data.Aeson.Types qualified as A
import Data.Maybe (isJust)
import Data.Time (UTCTime (..), fromGregorian)
import Test.Hspec

run10 :: RunKey
run10 = RunKey (fromGregorian 2026 12 1) "maliko" 10

spec :: Spec
spec = do
  describe "run keys" do
    it "reads and writes YYYY-MM-DD/<spot>/HH" do
      parseRunKey "2026-12-01/maliko/10" `shouldBe` Just run10
      toJSON run10 `shouldBe` A.String "2026-12-01/maliko/10"
    it "refuses a one-digit hour, capitals and a bad day" do
      parseRunKey "2026-12-01/maliko/9" `shouldBe` Nothing
      parseRunKey "2026-12-01/Maliko/10" `shouldBe` Nothing
      parseRunKey "2026-13-01/maliko/10" `shouldBe` Nothing
      parseRunKey "2026-12-01/maliko/24" `shouldBe` Nothing

  describe "commands" do
    it "takes the outcomes as ignored" do
      decode "\"went\"" `shouldBe` Just (Ignored "went")
      decode "\"not-going\"" `shouldBe` Just NotGoing
    it "refuses others" do
      (decode "\"bogus\"" :: Maybe Cmd) `shouldBe` Nothing

  it "reads an event as the apps send it (offset times)" do
    decode "{\"seq\":3,\"ts\":\"2026-12-01T09:59:00-10:00\",\"cmd\":\"going\",\"run\":\"2026-12-01/maliko/10\",\"at\":\"10:30\"}"
      `shouldBe` Just (Event 3 (UTCTime (fromGregorian 2026 12 1) (19 * 3600 + 59 * 60)) Going run10 (Just "10:30") Nothing)

  describe "device state" do
    it "has every part, and account {} for a device that never claimed" do
      toJSON emptyState `shouldBe` object ["account" .= object [], "mine" .= ([] :: [Value]), "uploads" .= ([] :: [Value]), "export" .= A.Null]
      decode (encode emptyState) `shouldBe` Just emptyState
    it "round-trips an account" do
      decode (encode walterPending) `shouldBe` Just walterPending

  it "puts an upload under upload, beside the device's state" do
    (v `at'` "upload" >>= (`at'` "state")) `shouldBe` Just (A.String "queued")
    isJust (v `at'` "state" >>= (`at'` "mine") :: Maybe A.Value) `shouldBe` True

  it "calls a device a person on the wire, as the bot and the database do" do
    (v' `at'` "person", v' `at'` "vouched_by", v' `at'` "device") `shouldBe` (Just (A.String "abcd"), Just (A.String "ef01"), Nothing :: Maybe A.Value)

  it "sends a live point as an array" do
    toJSON (Point (Timestamp 1) (Latitude 20.5) (Longitude (-156.4)) (Just (Speed 3)) Nothing) `shouldBe` toJSON [A.Number 1, A.Number 20.5, A.Number (-156.4), A.Number 3, A.Null]

  describe "bot commands" do
    it "reads each kind" do
      cmd "people" (object ["id" .= ("c1" :: String), "person" .= ("abcd" :: String), "action" .= ("link" :: String), "rider" .= ("walter" :: String)])
        `shouldBe` Right (People (MsgId "c1") "abcd" Link (Just (Rider "walter")) Nothing)
      cmd "upload" (object ["id" .= ("c2" :: String), "upload" .= ("u1" :: String), "gear" .= (3 :: Int)])
        `shouldBe` Right (Geared (MsgId "c2") "u1" 3 Nothing)
      cmd "upload" (object ["id" .= ("c3" :: String), "upload" .= ("u1" :: String), "state" .= ("importing" :: String)])
        `shouldBe` Right (MoveUpload (MsgId "c3") "u1" Importing Nothing)
    it "refuses an unknown kind" do
      (A.parseEither A.parseJSON (object []) >>= parseCommand "nope") `shouldSatisfy` either (const True) (const False)
  where
    v' = toJSON (DeviceView (Device "abcd") Nothing Nothing Nothing Nothing False Nothing Nothing (Just (Device "ef01")) 0 Nothing)
    walterPending = DeviceState (Just (Account "walter" Pending Nothing)) [] [] Nothing
    v = toJSON (Replied (UploadReply queued) emptyState)
    queued = UploadView "u1" Queued (UTCTime (fromGregorian 2026 12 1) 0) Nothing Nothing (Just "f") Nothing False Nothing
    cmd k b = A.parseEither A.parseJSON b >>= parseCommand k
    at' (A.Object o) k = A.parseMaybe (A..: k) o
    at' _ _ = Nothing
