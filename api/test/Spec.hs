module Main (main) where

import Spec.CommandsSpec qualified as Commands
import Spec.FeedSpec qualified as Feed
import Spec.HandlerSpec qualified as Handler
import Spec.JsonSpec qualified as Json
import Spec.LiveLogSpec qualified as LiveLog
import Spec.OutboxSpec qualified as Outbox
import Spec.PushSpec qualified as Push
import Spec.SignedSpec qualified as Signed
import Spec.StreamSpec qualified as Stream
import Spec.StoreDbSpec qualified as StoreDb
import Spec.StoreEventsSpec qualified as StoreEvents
import System.IO (hSetEncoding, stderr, stdout, utf8)
import Test.Hspec (describe, hspec)

main :: IO ()
main = do
  -- Spec names say Hawaiʻi; don't trip on a C locale.
  mapM_ (`hSetEncoding` utf8) [stdout, stderr]
  hspec do
    describe "JSON shapes" Json.spec
    describe "Signed calls" Signed.spec
    describe "Live feed" Feed.spec
    describe "Live log" LiveLog.spec
    describe "HTTP handler" Handler.spec
    describe "Public listener" Stream.spec
    describe "Bot commands" Commands.spec
    describe "MQTT outbox" Outbox.spec
    describe "Push notifications" Push.spec
    describe "SQLite plumbing" StoreDb.spec
    describe "Run events in SQLite" StoreEvents.spec
