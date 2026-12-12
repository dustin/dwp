module Spec.HandlerSpec (spec) where

import API.Handler (backendOnly, maxBody, readCapped)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import API.Types
import Bus.Commands (handleCommand)
import Data.Aeson (Value (..), encode, object, (.=))
import Data.ByteString.Base64 qualified as B64
import Data.Text (Text)
import Data.Text.Encoding qualified as TE
import Data.Time (addUTCTime)
import Network.HTTP.Types (statusCode)
import Network.Wai (Middleware)
import Network.Wai.Test (SResponse, simpleBody, simpleHeaders, simpleStatus)
import Spec.World
import Test.Hspec

code :: SResponse -> Int
code = statusCode . simpleStatus

going :: Int -> Value
going n = object
  [ "seq" .= n, "ts" .= addUTCTime (-60) t0, "cmd" .= ("going" :: Text)
  , "run" .= ("2026-12-01/maliko/10" :: Text), "at" .= ("10:30" :: Text) ]

uploadId :: Text
uploadId = "0F6C2A4E-1111-4111-8111-922233334444"

gpx :: Text
gpx = TE.decodeUtf8 (B64.encode "<gpx/>")

-- | Link device s to walter, as the bot's !link does.
link :: World -> Device -> IO ()
link w (Device h) = do
  r <- runIn w (handleCommand "people" (encode (object ["id" .= ("c1" :: Text), "person" .= h, "action" .= ("link" :: Text), "rider" .= ("walter" :: Text)])))
  r `shouldBe` Right ()

spec :: Spec
spec = do
  describe "/public" do
    it "answers health to anyone, any origin" do
      w <- newWorld
      r <- get w "/public/health"
      code r `shouldBe` 200
      jsonBody r `shouldBe` object ["ok" .= True]
      lookup "Access-Control-Allow-Origin" (simpleHeaders r) `shouldBe` Just "*"

    it "shows a live rider from memory, and tells the bot they started" do
      w <- newWorld
      r <- signedPost w secretA "/app/live"
        [ ("session", "s1"), ("spot", "maliko"), ("started", Number 1000)
        , ("points", toJSONList [object ["t" .= (1000 :: Int), "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)]]) ]
      code r `shouldBe` 200
      at ["last"] (jsonBody r) `shouldBe` Just (Number 1000)
      at ["state", "account"] (jsonBody r) `shouldBe` Just (object [])
      sent <- sentMessages w
      [() | LiveMsg _ (Started _) <- sent] `shouldBe` [()]

  describe "/app" do
    it "takes a signed batch, acks it and answers with the device's state" do
      w <- newWorld
      r <- signedPost w secretA "/app/events" [("events", toJSONList [going 1])]
      code r `shouldBe` 200
      at ["acked"] (jsonBody r) `shouldBe` Just (Number 1)
      at ["state", "mine", "0", "cmd"] (jsonBody r) `shouldBe` Just (String "going")
      -- a resend is a no-op; the plain refresh carries the same state
      r2 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["acked"] (jsonBody r2) `shouldBe` Just (Number 1)
      at ["state", "mine", "0", "at"] (jsonBody r2) `shouldBe` Just (String "10:30")

    it "refuses a bad signature" do
      w <- newWorld
      r <- rawPost w [("X-Signature", "AAAA")] "/app/events" (encode (object ["key" .= keyOf secretA, "events" .= ([] :: [Value])]))
      code r `shouldBe` 400

    it "refuses a body past the limit before reading it all" do
      w <- newWorld
      r <- rawPost w [("X-Signature", "AAAA")] "/app/events" (LBS.replicate (fromIntegral maxBody + 1) 32)
      (code r, at ["error"] (jsonBody r)) `shouldBe` (413, Just (String "too big"))

    it "stops reading a body with no length at the limit" do
      chunks <- newIORef (replicate 5 (BS.replicate 10 32))
      readCapped 25 (nextChunk chunks) `shouldReturn` Nothing
      length <$> readIORef chunks `shouldReturn` 2 -- nothing read past the chunk that went over
      whole <- newIORef (replicate 3 "ab")
      readCapped 6 (nextChunk whole) `shouldReturn` Just "ababab"

    it "passes a claim to the bot and shows it pending" do
      w <- newWorld
      r <- signedPost w secretA "/app/events" [("events", toJSONList []), ("claim", "walter")]
      at ["state", "account", "status"] (jsonBody r) `shouldBe` Just (String "pending")
      sent <- sentMessages w
      [p.claim | DeviceMsg _ p <- sent] `shouldBe` [Just "walter"]

    it "holds an upload until the device is linked, then queues it for the bot" do
      w <- newWorld
      r1 <- signedPost w secretA "/app/uploads" upload
      (code r1, at ["error"] (jsonBody r1)) `shouldBe` (400, Just (String "not linked"))
      _ <- signedPost w secretA "/app/events" [("events", toJSONList []), ("claim", "walter")]
      link w (deviceFor secretA)
      r2 <- signedPost w secretA "/app/uploads" upload
      code r2 `shouldBe` 200
      at ["upload", "state"] (jsonBody r2) `shouldBe` Just (String "queued")
      at ["state", "uploads", "0", "id"] (jsonBody r2) `shouldBe` Just (String uploadId)
      sent <- sentMessages w
      [u.state | UploadMsg _ u <- sent] `shouldBe` [Queued]

  describe "/backend" do
    it "wants the token" do
      w <- newWorld
      code <$> get w "/backend/sync" `shouldReturn` 401
      code <$> getAuth w "/backend/sync" `shouldReturn` 200

    it "pages the sync by event id" do
      w <- newWorld
      _ <- signedPost w secretA "/app/events" [("events", toJSONList [going 1])]
      _ <- signedPost w secretB "/app/events" [("events", toJSONList [going 1])]
      r <- getAuth w "/backend/sync?events=0&limit=1"
      at ["events", "0", "id"] (jsonBody r) `shouldBe` Just (Number 1)
      at ["events", "1"] (jsonBody r) `shouldBe` Nothing
      r2 <- getAuth w "/backend/sync?events=1&limit=1"
      at ["events", "0", "id"] (jsonBody r2) `shouldBe` Just (Number 2)

    it "serves an upload's GPX to the bot" do
      w <- newWorld
      _ <- signedPost w secretA "/app/events" [("events", toJSONList []), ("claim", "walter")]
      link w (deviceFor secretA)
      _ <- signedPost w secretA "/app/uploads" upload
      r <- getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx")
      (code r, simpleBody r) `shouldBe` (200, "<gpx/>")

    it "is all the tailnet listener serves" do
      w <- newWorld
      r <- getOn (only w.application) "/public/health"
      code r `shouldBe` 404
      r2 <- getOn (only w.application) "/backend/sync"
      code r2 `shouldBe` 401
  where
    upload = [("id", String uploadId), ("name", "r.gpx"), ("foil", "f"), ("gpx", String gpx)]
    only = backendOnly :: Middleware
    nextChunk ref = atomicModifyIORef' ref \case [] -> ([], ""); c : cs -> (cs, c)
    toJSONList :: [Value] -> Value
    toJSONList = Array . foldr (\x v -> pure x <> v) mempty
