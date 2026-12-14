-- | The durable outbox: messages wait in the database, in order, until the
-- broker has them, and outlive a restart.
module Spec.OutboxSpec (spec) where

import           API.Bus           (ApiMessage (..), apiKind)
import           Bus.Commands      (resend)
import           Bus.Outbox        (Outbox, Outgoing (..), delivered, newOutbox,
                                    runBusOutbox, waitOutgoing)
import           Control.Exception (bracket)
import           Data.Aeson        (Value (..), object, toJSONList)
import           Data.IORef        (newIORef)
import qualified Data.Text         as T
import           Effectful         (Eff, IOE, runEff)
import           FX.Bus            (Bus, send)
import           FX.Clock          (Clock, runClockFixed)
import           Spec.World        (newWorld, runIn, secretA, sentMessages,
                                    signedPost, t0)
import           Store.SQLite      (openStore)
import           System.Directory  (removeFile)
import           System.IO         (hClose, openTempFile)
import           Test.Hspec

spec :: Spec
spec = do
  it "keeps messages in order until the broker has them" do
    box <- newOutbox =<< openStore ":memory:"
    sending box (mapM_ result ["a", "b", "c"])
    first <- waitOutgoing box
    map (.topic) first `shouldBe` ["dwp/api/result", "dwp/api/result", "dwp/api/result"]
    mapM_ (delivered box) (take 1 first)
    map (.row) <$> waitOutgoing box `shouldReturn` map (.row) (drop 1 first)

  it "outlives a restart" do
    bracket temp removeFile \path -> do
      box <- newOutbox =<< openStore (T.pack path)
      sending box (result "a")
      again <- newOutbox =<< openStore (T.pack path)
      length <$> waitOutgoing again `shouldReturn` 1

  it "sends what's still open at startup" do
    w <- newWorld
    _ <- signedPost w secretA "/app/events" [("events", toJSONList ([] :: [Value])), ("claim", "walter")]
    earlier <- length <$> sentMessages w
    runIn w resend
    map apiKind . drop earlier <$> sentMessages w `shouldReturn` ["person"]
  where
    result v = send \i -> Result i Nothing (Right (object [("v", String v)]))
    temp = openTempFile "/tmp" "outbox.sqlite" >>= \(p, h) -> p <$ hClose h

sending :: Outbox -> Eff '[Bus, Clock, IOE] () -> IO ()
sending box act = do
  clock <- newIORef t0
  runEff (runClockFixed clock (runBusOutbox box act))
