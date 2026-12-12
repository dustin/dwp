module Spec.CommandsSpec (spec) where

import API.Types
import Bus.Commands (handleCommand)
import Data.Aeson (Value (..), encode, object)
import Data.Aeson.Key qualified
import Data.Text (Text)
import Spec.World
import Test.Hspec

command :: World -> Text -> [(Text, Value)] -> IO (Either String ())
command w kind fields = runIn w (handleCommand kind (encode (object [(Data.Aeson.Key.fromText k, v) | (k, v) <- fields])))

spec :: Spec
spec = do
  it "answers a command it can't apply with ok false" do
    w <- newWorld
    r <- command w "people" [("id", "c1"), ("person", "abcd"), ("action", "link"), ("rider", "walter")]
    r `shouldBe` Right ()
    sent <- sentMessages w
    [why | ResultMsg _ (MsgId "c1") (Left (Refusal why)) <- sent] `shouldBe` ["no device abcd"]

  it "sends the new state, then the result" do
    w <- newWorld
    _ <- signedPost w secretA "/app/events" [("events", Array mempty), ("claim", "walter")]
    _ <- command w "people" [("id", "c2"), ("person", String deviceA), ("action", "link"), ("rider", "walter")]
    sent <- drop 1 <$> sentMessages w -- the claim's own message first
    map apiKind sent `shouldBe` ["person", "result"]
    [p.rider | DeviceMsg _ p <- sent] `shouldBe` [Just (Rider "walter")]

  it "says why a body can't be read" do
    w <- newWorld
    r <- command w "people" [("id", "c3")]
    r `shouldSatisfy` either (const True) (const False)
  where
    Device deviceA = deviceFor secretA
