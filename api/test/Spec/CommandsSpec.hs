module Spec.CommandsSpec (spec) where

import           API.Bus        (ApiMessage (..), Change (..), apiKind)
import           API.Events     (DeviceRow (..))
import           API.Types
import           Bus.Commands   (handleCommand)
import           Data.Aeson     (Value (..), encode, object)
import qualified Data.Aeson.Key
import           Data.Text      (Text)
import           Spec.World
import           Test.Hspec

command :: World -> Text -> [(Text, Value)] -> IO (Either String ())
command w kind fields = runIn w (handleCommand kind (encode (object [(Data.Aeson.Key.fromText k, v) | (k, v) <- fields])))

spec :: Spec
spec = do
  it "answers a command it can't apply with ok false, in Python's words" do
    w <- newWorld
    command w "devices" [("id", "c1"), ("device", "abcd"), ("action", "link"), ("rider", "walter")] `shouldReturn` Right ()
    command w "devices" [("id", "c2"), ("device", "abcd"), ("action", "wave")] `shouldReturn` Right ()
    command w "nope" [("id", Number 3)] `shouldReturn` Right ()
    sent <- sentMessages w
    [(re, why) | Result _ re (Left (Refusal why)) <- sent] `shouldBe`
      [ (Just "c1", "0 devices match 'abcd'"), (Just "c2", "action is one of hide, unhide, quiet, unquiet, link, unlink, refuse, forget")
      , (Just (Number 3), "no such command nope") ]

  it "sends the new state, then the result" do
    w <- newWorld
    _ <- signedPost w secretA "/app/events" [("events", Array mempty), ("claim", "walter")]
    _ <- command w "devices" [("id", "c2"), ("device", String deviceA), ("action", "link"), ("rider", "walter")]
    sent <- drop 1 <$> sentMessages w -- the claim's own message first
    map apiKind sent `shouldBe` ["device", "result"]
    [p.rider | Changed _ (DeviceChanged p) <- sent] `shouldBe` [Just (Rider "walter")]

  it "says why a body can't be read" do
    w <- newWorld
    r <- runIn w (handleCommand "devices" "[1, 2]")
    r `shouldBe` Left "not a JSON object"
    map apiKind <$> sentMessages w `shouldReturn` []
  where
    Device deviceA = deviceFor secretA
