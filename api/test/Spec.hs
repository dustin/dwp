module Main (main) where

import qualified Spec.CommandsSpec    as Commands
import qualified Spec.FeedSpec        as Feed
import qualified Spec.HandlerSpec     as Handler
import qualified Spec.JsonSpec        as Json
import qualified Spec.LiveLogSpec     as LiveLog
import qualified Spec.OutboxSpec      as Outbox
import qualified Spec.PushSpec        as Push
import qualified Spec.SignedSpec      as Signed
import qualified Spec.StoreDbSpec     as StoreDb
import qualified Spec.StoreSchemaSpec as StoreSchema
import qualified Spec.StoreEventsSpec as StoreEvents
import qualified Spec.StreamSpec      as Stream
import           System.IO            (hSetEncoding, stderr, stdout, utf8)
import           Test.Hspec           (describe, hspec)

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
    describe "The schema, brought up to date" StoreSchema.spec
    describe "Run events in SQLite" StoreEvents.spec
