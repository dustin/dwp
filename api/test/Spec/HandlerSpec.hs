module Spec.HandlerSpec (spec) where

import           API.Bus                (ApiMessage (..), Change (..), apiKind)
import           API.Cors               (allowedOrigin)
import qualified API.Events             as Events
import           API.Crews               (CrewId (..))
import           API.Handler            (backendOnly, readCapped)
import           API.Types
import           API.Uploads            (UploadRow (..), UploadState (..))
import           Bus.Commands           (handleCommand)
import           Data.Aeson             (Value (..), encode, object, toJSON,
                                         (.=))
import           Data.Aeson.Types       (Pair)
import           Data.ByteString        (ByteString)
import qualified Data.ByteString        as BS
import qualified Data.ByteString.Base64 as B64
import qualified Data.ByteString.Lazy   as LBS
import           Data.IORef             (atomicModifyIORef', newIORef,
                                         readIORef, writeIORef)
import           Data.Foldable          (for_, toList)
import           Data.List              (sortOn)
import           Data.Maybe             (fromMaybe, listToMaybe)
import           Data.Scientific        (Scientific)
import           Data.Text              (Text)
import qualified Data.Text              as T
import qualified Data.Text.Encoding     as TE
import           Data.Time              (addUTCTime)
import           Data.Time.Clock.POSIX  (posixSecondsToUTCTime,
                                         utcTimeToPOSIXSeconds)
import           Data.UUID               (fromText)
import qualified Data.UUID.V4            as UUID4
import           Network.HTTP.Types     (statusCode)
import           Network.Wai            (Middleware)
import           Network.Wai.Test       (SResponse, simpleBody, simpleHeaders,
                                         simpleStatus)
import           Spec.World
import           Store.Db               (execute, toField, writing)
import           Store.Uploads          (settleOld)
import           Test.Hspec
import           Uploads.Loop             (retryTick)

code :: SResponse -> Int
code = statusCode . simpleStatus

going :: Int -> Value
going n = object
  [ "seq" .= n, "ts" .= addUTCTime (-60) t0, "cmd" .= ("going" :: Text)
  , "run" .= ("2026-12-01/maliko/10" :: Text), "at" .= ("10:30" :: Text) ]

rate :: Int -> Int -> Value
rate n v = object
  [ "seq" .= n, "ts" .= addUTCTime (fromIntegral (n - 70)) t0, "cmd" .= ("rate" :: Text)
  , "run" .= ("2026-12-01/maliko/10" :: Text), "score" .= v ]

uploadId :: Text
uploadId = "0F6C2A4E-1111-4111-8111-922233334444"

-- | A second upload: a copy of the first, sent again.
copyId :: Text
copyId = "0F6C2A4E-2222-4222-8222-922233334444"

gpx :: Text
gpx = TE.decodeUtf8 (B64.encode "<gpx/>")

-- | A bot command, as it comes over MQTT.
bot :: World -> Text -> [Pair] -> IO ()
bot w kind fields = runIn w (handleCommand kind (encode (object (("id" .= ("c1" :: Text)) : fields)))) `shouldReturn` Right ()

-- | Device s asks to be walter, and the bot's !link says yes. (The bot
-- finds only a device that has said something.)
link :: World -> ByteString -> IO ()
link w s = do
  _ <- signedPost w s "/app/events" [("events", Array mempty), ("claim", "walter")]
  bot w "devices" ["device" .= h, "action" .= ("link" :: Text), "rider" .= ("walter" :: Text)]
  where
    Device h = deviceFor s

-- | A crew's id: a uuid, as both databases declare it.
uuid :: Text -> CrewId
uuid t = CrewId (fromMaybe (error ("not a uuid: " <> T.unpack t)) (fromText t))

-- | A crew in the log, as it would be made by hand, and its id: an id and a
-- name, and for each rider in it the four kinds *they* want to hear about.
crewIn :: World -> Text -> [(Text, (Notify, Notify, Notify, Notify))] -> IO CrewId
crewIn w name members = do
  cid <- UUID4.nextRandom
  writing w.db \c -> do
    execute c "INSERT INTO crews(id, name) VALUES (?, ?)" [toField (CrewId cid), toField name]
    for_ members \(rider, (g, started, ended, messages)) ->
      execute c "INSERT INTO crew_members(crew, rider, going, started, ended, messages) VALUES (?, ?, ?, ?, ?, ?)"
        [ toField (CrewId cid), toField rider, toField g, toField started
        , toField ended, toField messages ]
  pure (CrewId cid)

-- | The results the bot was sent: ok, or why not.
results :: World -> IO [Either Text Value]
results w = (\ms -> [either (\(Refusal why) -> Left why) Right r | Result _ _ r <- ms]) <$> sentMessages w

spec :: Spec
spec = do
  describe "CORS on /app (dwp #97)" do
    it "answers a rider site's preflight and lets it read the reply, and no one else's" do
      w <- newWorld
      pre <- options w [("Origin", "https://walter.downwind.pro"), ("Access-Control-Request-Method", "POST")] "/app/events"
      code pre `shouldBe` 204
      lookup "Access-Control-Allow-Origin" (simpleHeaders pre) `shouldBe` Just "https://walter.downwind.pro"
      lookup "Access-Control-Allow-Headers" (simpleHeaders pre) `shouldBe` Just "Content-Type, X-Signature"
      other <- options w [("Origin", "https://downwind.pro.example.com")] "/app/events"
      lookup "Access-Control-Allow-Origin" (simpleHeaders other) `shouldBe` Nothing
      r <- signedPostFrom "https://walter.downwind.pro" w secretC "/app/events" [("events", Array mempty)]
      code r `shouldBe` 200
      lookup "Access-Control-Allow-Origin" (simpleHeaders r) `shouldBe` Just "https://walter.downwind.pro"
      map allowedOrigin
        [ "https://walter.downwind.pro", "https://downwind.pro", "http://walter.downwind.pro", "https://a.b.downwind.pro"
        , "https://walter.downwind.pro.example.com", "https://xdownwind.pro", "https://.downwind.pro" ]
        `shouldBe` [True, False, False, False, False, False, False]

  describe "/public" do
    it "answers health to anyone, any origin" do
      w <- newWorld
      r <- get w "/public/health"
      code r `shouldBe` 200
      jsonBody r `shouldBe` object ["ok" .= True]
      lookup "Access-Control-Allow-Origin" (simpleHeaders r) `shouldBe` Just "*"

    it "counts today's runs for everyone: riders once, the rest as unknown" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/events" [("events", toJSONList [going 1, rate 2 7, rate 3 8])]
      _ <- signedPost w secretB "/app/events" [("events", toJSONList [going 1])]
      r <- get w "/public/runs"
      code r `shouldBe` 200
      at ["day"] (jsonBody r) `shouldBe` Just (String "2026-12-01")
      at ["spots", "kihei"] (jsonBody r) `shouldBe` Just (object ["runs" .= ([] :: [Value])])
      at ["spots", "maliko", "runs", "0"] (jsonBody r) `shouldBe` Just (object
        [ "run" .= ("2026-12-01/maliko/10" :: Text), "hour" .= (10 :: Int)
        , "going" .= [object ["at" .= ("10:30" :: Text), "n" .= (1 :: Int)]], "went" .= (0 :: Int), "didntGo" .= (0 :: Int)
        , "rated" .= object ["n" .= (1 :: Int), "avg" .= (8 :: Double)]
        , "who" .= object ["going" .= ["walter" :: Text], "went" .= ([] :: [Text])]
        , "unknown" .= object
            [ "going" .= [object ["at" .= ("10:30" :: Text), "n" .= (1 :: Int)]], "went" .= (0 :: Int), "didntGo" .= (0 :: Int)
            , "rated" .= Null ] ])

    it "shows a live rider from memory, and tells the bot they started" do
      w <- newWorld
      r <- signedPost w secretA "/app/live"
        [ ("session", "s1-00000000"), ("spot", "maliko"), ("started", "2026-12-01T09:50:00-10:00")
        , ("points", toJSONList [object ["t" .= epoch (-60), "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)]])
        , ("messages", toJSONList [object ["id" .= ("m1-00000000" :: Text), "t" .= epoch (-60), "text" .= ("Going to be a while" :: Text)]]) ]
      (code r, at ["error"] (jsonBody r)) `shouldBe` (200, Nothing)
      at ["last"] (jsonBody r) `shouldBe` Just (Number (epochN (-60)))
      at ["messages"] (jsonBody r) `shouldBe` Just (toJSONList [String "m1-00000000"])
      at ["state", "account"] (jsonBody r) `shouldBe` Just (object [])
      s <- get w "/public/live?riders=nobody,other"
      at ["riders"] (jsonBody s) `shouldBe` Just (toJSONList [])
      s2 <- get w "/public/live"
      at ["riders", "0", "rider"] (jsonBody s2) `shouldBe` Just (String "quiet-mahi-590")
      at ["riders", "0", "state"] (jsonBody s2) `shouldBe` Just (String "live")
      at ["riders", "0", "message", "text"] (jsonBody s2) `shouldBe` Just (String "Going to be a while")
      at ["riders", "0", "points", "0", "1"] (jsonBody s2) `shouldBe` Just (Number 20.9)
      map apiKind <$> sentMessages w `shouldReturn` []
      observeOnce w
      sent <- sentMessages w
      map apiKind sent `shouldBe` ["live", "live"]
      [at ["event"] (toJSON m) | m@LiveMsg {} <- sent] `shouldBe` [Just (String "started"), Just (String "message")]

    it "refuses a batch in Python's words, and a session another device has" do
      w <- newWorld
      r <- signedPost w secretA "/app/live" [("session", "s1-00000000"), ("started", "2026-12-01T09:50:00-10:00"), ("points", toJSONList [])]
      code r `shouldBe` 200
      r2 <- signedPost w secretB "/app/live" [("session", "s1-00000000"), ("started", "2026-12-01T09:50:00-10:00"), ("points", toJSONList [])]
      at ["error"] (jsonBody r2) `shouldBe` Just (String "that session is taken")
      code r2 `shouldBe` 403  -- the apps stop sharing this run
      -- a point it can't take is left out, never the batch (dwp #227)
      r3 <- signedPost w secretB "/app/live" [("session", "s2-00000000"), ("started", "2026-12-01T09:50:00-10:00"), ("points", toJSONList [object ["t" .= epoch (-3 * 86400)]])]
      code r3 `shouldBe` 200
      at ["last"] (jsonBody r3) `shouldBe` Just Null
      -- a batch with no session is meaningless: a 400, which the apps try again later
      r4 <- signedPost w secretB "/app/live" [("started", "2026-12-01T09:50:00-10:00"), ("points", toJSONList [])]
      code r4 `shouldBe` 400

    it "replays a run through the feed" do
      w <- newWorld
      r <- rawPost w [("Authorization", "Bearer sekrit")] "/backend/live/replay" $ encode $ object
        [ "session" .= ("r1" :: Text), "rider" .= ("walter" :: Text), "spot" .= ("maliko" :: Text), "started" .= epoch 0
        , "replay" .= object ["of" .= ("s0" :: Text), "started" .= (1000 :: Int)]
        , "points" .= [[epoch 60, Number 20.9, Number (-156.2), Null, Null]] ]
      at ["last"] (jsonBody r) `shouldBe` Just (Number (epochN 60))
      s <- get w "/public/live"
      at ["riders", "0", "replay", "of"] (jsonBody s) `shouldBe` Just (String "s0")
      r2 <- rawPost w [("Authorization", "Bearer sekrit")] "/backend/live/replay" (encode (object []))
      at ["error"] (jsonBody r2) `shouldBe` Just (String "body is {session, rider, spot, started, replay, points, dest, ended}")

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
      r <- rawPost w [("X-Signature", "AAAA")] "/app/events" (LBS.replicate (fromIntegral Events.maxBody + 1) 32)
      (code r, at ["error"] (jsonBody r)) `shouldBe` (413, Just (String "body size"))

    it "refuses a body that doesn't say its length" do
      w <- newWorld
      r <- chunkedPost w "/app/events"
      (code r, at ["error"] (jsonBody r)) `shouldBe` (413, Just (String "body size"))

    it "stops reading a body at the limit, whatever it said" do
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
      [p.claim | Changed _ (DeviceChanged p) <- sent] `shouldBe` [Just "walter"]

    it "holds an upload until the device is linked, then queues it for the bot" do
      w <- newWorld
      r1 <- signedPost w secretA "/app/uploads" upload
      (code r1, at ["error"] (jsonBody r1)) `shouldBe` (400, Just (String "this device isn't linked to a rider yet"))
      link w secretA
      r2 <- signedPost w secretA "/app/uploads" upload
      code r2 `shouldBe` 200
      at ["upload", "state"] (jsonBody r2) `shouldBe` Just (String "queued")
      at ["state", "uploads", "0", "id"] (jsonBody r2) `shouldBe` Just (String uploadId)
      sent <- sentMessages w
      [u.state | Changed _ (UploadChanged u) <- sent] `shouldBe` [Queued]

    it "moves an upload on with the bot, and shows gear changed since as waiting" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      results w `shouldReturn` [Right (object ["device" .= deviceText secretA]), Right (object ["upload" .= uploadId]), Left "it's importing, not queued"]
      r <- signedPost w secretA "/app/uploads/gear" [("id", String uploadId), ("foil", "  new kujira  "), ("board", Null)]
      at ["upload", "foil"] (jsonBody r) `shouldBe` Just (String "new kujira")
      at ["upload", "gearPending"] (jsonBody r) `shouldBe` Just (Bool True)
      bot w "upload" ["upload" .= uploadId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      sent <- sentMessages w
      last [(u.state, u.gearSeq, u.gearDone) | Changed _ (UploadChanged u) <- sent] `shouldBe` (Done, 1, 0)
      bot w "upload" ["upload" .= uploadId, "gear" .= (1 :: Int)]
      r2 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "0", "gearPending"] (jsonBody r2) `shouldBe` Just (Bool False)
      at ["state", "uploads", "0", "report", "run"] (jsonBody r2) `shouldBe` Just (String "r1")
      -- kept after the import, in case the database loses the run (dwp #123)
      code <$> getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx") `shouldReturn` 200

    it "imports a done upload again when the database lost its run, keeping its GPX" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      code <$> authPost w ("/backend/uploads/reimport?id=" <> TE.encodeUtf8 uploadId) `shouldReturn` 400  -- not done
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      k <- getAuth w "/backend/uploads/kept"
      at ["uploads", "0", "id"] (jsonBody k) `shouldBe` Just (String uploadId)
      at ["uploads", "0", "run"] (jsonBody k) `shouldBe` Just (String "r1")
      earlier <- sentMessages w
      r <- authPost w ("/backend/uploads/reimport?id=" <> TE.encodeUtf8 uploadId)
      at ["upload", "state"] (jsonBody r) `shouldBe` Just (String "queued")
      later <- sentMessages w
      [(u.state, u.tries) | Changed _ (UploadChanged u) <- drop (length earlier) later] `shouldBe` [(Queued, 2)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r2" :: Text)]]
      -- users' data is kept (Dustin, 2026-12-22): no drop with time
      writeIORef w.clock (addUTCTime (400 * 86400) t0)
      _ <- runIn w retryTick
      code <$> getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx") `shouldReturn` 200

    it "tries a failed upload again when its try is due, keeping the GPX for it" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("duckdb failed" :: Text)]]
      r <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "0", "retryAt"] (jsonBody r) `shouldBe` Just (String "2026-12-01T10:15:00-10:00")
      at ["state", "uploads", "0", "stuck"] (jsonBody r) `shouldBe` Just (Bool False)
      code <$> getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx") `shouldReturn` 200
      -- a gear change with a try coming doesn't queue it a second time
      rg <- signedPost w secretA "/app/uploads/gear" [("id", String uploadId), ("foil", "kujira"), ("board", Null)]
      at ["upload", "state"] (jsonBody rg) `shouldBe` Just (String "failed")
      runIn w retryTick `shouldReturn` 0  -- not due yet
      earlier <- sentMessages w
      writeIORef w.clock (addUTCTime 900 t0)
      runIn w retryTick `shouldReturn` 1
      later <- sentMessages w
      [(u.state, u.tries, u.retryAt) | Changed _ (UploadChanged u) <- drop (length earlier) later]
        `shouldBe` [(Queued, 2, Nothing)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      r2 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "0", "state"] (jsonBody r2) `shouldBe` Just (String "done")

    it "leaves a failure the file is at fault for alone" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("no trackpoints" :: Text), "final" .= True]]
      r <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "0", "retryAt"] (jsonBody r) `shouldBe` Just Null
      at ["state", "uploads", "0", "stuck"] (jsonBody r) `shouldBe` Just (Bool False)
      writeIORef w.clock (addUTCTime 86400 t0)
      runIn w retryTick `shouldReturn` 0

    it "tries a failure the gear is at fault for again once the gear is changed" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("no such foil" :: Text), "final" .= True]]
      -- the rider changed the foil, so the import is worth having again
      r <- signedPost w secretA "/app/uploads/gear" [("id", String uploadId), ("foil", "kujira"), ("board", Null)]
      at ["upload", "state"] (jsonBody r) `shouldBe` Just (String "queued")
      at ["upload", "retryAt"] (jsonBody r) `shouldBe` Just Null
      at ["upload", "stuck"] (jsonBody r) `shouldBe` Just (Bool False)
      sent <- sentMessages w
      last [(u.state, u.tries, u.foil) | Changed _ (UploadChanged u) <- sent]
        `shouldBe` (Queued, 2, "kujira")
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      r2 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "0", "state"] (jsonBody r2) `shouldBe` Just (String "done")

    it "leaves a trial upload failed when its gear changes: it has no GPX to import" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" (upload <> [("trial", Bool True)])
      r <- signedPost w secretA "/app/uploads/gear" [("id", String uploadId), ("foil", "kujira"), ("board", Null)]
      at ["upload", "state"] (jsonBody r) `shouldBe` Just (String "failed")

    it "settles a failure when a copy of the same file imports, without importing it again" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("no such foil" :: Text), "final" .= True]]
      -- an older app's Try again: the same file, as a new upload
      writeIORef w.clock (addUTCTime 60 t0)
      _ <- signedPost w secretA "/app/uploads" (("id", String copyId) : drop 1 upload)
      bot w "upload" ["upload" .= copyId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= copyId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      r <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "1", "id"] (jsonBody r) `shouldBe` Just (String uploadId)
      at ["state", "uploads", "1", "state"] (jsonBody r) `shouldBe` Just (String "done")
      at ["state", "uploads", "1", "report", "run"] (jsonBody r) `shouldBe` Just (String "r1")
      at ["state", "uploads", "1", "report", "sameAs"] (jsonBody r) `shouldBe` Just (String copyId)
      code <$> getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx") `shouldReturn` 404

    it "tries the same upload again when its device asks" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("it broke" :: Text), "final" .= True]]
      r <- signedPost w secretA "/app/uploads/retry" [("id", String uploadId), ("gpx", String gpx)]
      at ["upload", "state"] (jsonBody r) `shouldBe` Just (String "queued")
      at ["upload", "tries"] (jsonBody r) `shouldBe` Just (Number 2)
      -- asked again once it's on its way: nothing more
      r2 <- signedPost w secretA "/app/uploads/retry" [("id", String uploadId)]
      at ["upload", "tries"] (jsonBody r2) `shouldBe` Just (Number 2)
      code <$> signedPost w secretB "/app/uploads/retry" [("id", String uploadId)] `shouldReturn` 400

    it "gives an old trial build's upload the device's GPX when it asks for a try" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" (upload <> [("trial", Bool True)])
      r <- signedPost w secretA "/app/uploads/retry" [("id", String uploadId), ("gpx", String gpx)]
      at ["upload", "state"] (jsonBody r) `shouldBe` Just (String "queued")
      code <$> getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx") `shouldReturn` 200

    it "settles failures from before retries at startup: a copy that imported, or one more try" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("it broke" :: Text)]]
      -- as an older server left it: no try coming
      writing w.db \c -> execute c "UPDATE uploads SET retry_at = NULL" []
      writing w.db \c -> settleOld c t0
      runIn w retryTick `shouldReturn` 1
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("it broke" :: Text)]]
      writing w.db \c -> execute c "UPDATE uploads SET retry_at = NULL" []
      -- a copy under the same name imported the next day (different bytes:
      -- an older app resent the file it had)
      writeIORef w.clock (addUTCTime 86400 t0)
      _ <- signedPost w secretA "/app/uploads"
        [("id", String copyId), ("name", "r.gpx"), ("foil", "f"), ("gpx", String (TE.decodeUtf8 (B64.encode "<gpx> </gpx>")))]
      bot w "upload" ["upload" .= copyId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= copyId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      -- whatever its tries: one a schedule was still trying is settled too
      writing w.db \c -> execute c "UPDATE uploads SET retry_at = '2026-12-01T12:00:00-10:00'" []
      writing w.db \c -> settleOld c (addUTCTime 90000 t0)
      r <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "1", "state"] (jsonBody r) `shouldBe` Just (String "done")
      at ["state", "uploads", "1", "report", "sameAs"] (jsonBody r) `shouldBe` Just (String copyId)
      runIn w retryTick `shouldReturn` 0

    it "hands an upload that's out of tries to a person" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("it broke" :: Text)]]
      -- six tries come due, each failing on our side; the seventh is the last
      for_ [1 .. (6 :: Int)] \i -> do
        writeIORef w.clock (addUTCTime (fromIntegral i * 86400) t0)
        runIn w retryTick `shouldReturn` 1
        bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
        bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("it broke" :: Text)]]
      r <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "uploads", "0", "state"] (jsonBody r) `shouldBe` Just (String "failed")
      at ["state", "uploads", "0", "retryAt"] (jsonBody r) `shouldBe` Just Null
      at ["state", "uploads", "0", "stuck"] (jsonBody r) `shouldBe` Just (Bool True)
      code <$> getAuth w ("/backend/uploads/" <> TE.encodeUtf8 uploadId <> "/gpx") `shouldReturn` 200
      -- a bot that was away when it got stuck hears of it on hello
      earlier <- length <$> sentMessages w
      bot w "hello" []
      sent <- sentMessages w
      [(u.state, u.stuck) | Changed _ (UploadChanged u) <- drop earlier sent]
        `shouldBe` [(Failed, True)]

    it "answers a resent upload with the first, from any of the rider's devices" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      r <- signedPost w secretB "/app/uploads" upload
      (code r, at ["error"] (jsonBody r)) `shouldBe` (400, Just (String "that id is taken"))
      link w secretB
      r2 <- signedPost w secretB "/app/uploads" [("id", String uploadId)]
      at ["upload", "state"] (jsonBody r2) `shouldBe` Just (String "queued")
      r3 <- signedPost w secretB "/app/uploads" [("id", "1234567890"), ("name", "r.gpx"), ("foil", "f"), ("gpx", String (TE.decodeUtf8 (B64.encode "<kml/>")))]
      at ["error"] (jsonBody r3) `shouldBe` Just (String "that isn't a GPX file")

    it "takes an export request, and shows the link once the bot is done" do
      w <- newWorld
      r0 <- signedPost w secretA "/app/exports" []
      at ["error"] (jsonBody r0) `shouldBe` Just (String "this device isn't linked to a rider yet")
      link w secretA
      r1 <- signedPost w secretA "/app/exports" [("platform", "apns"), ("app", "pro.downwind.app"), ("token", "ABCDEF0123")]
      at ["export", "state"] (jsonBody r1) `shouldBe` Just (String "queued")
      r1' <- signedPost w secretA "/app/exports" [("platform", "nope"), ("token", "ABCDEF0123")]
      at ["error"] (jsonBody r1') `shouldBe` Just (String "platform is one of apns, apns-sandbox, fcm")
      Just (String eid) <- pure (at ["export", "id"] (jsonBody r1))
      bot w "export" ["export" .= eid, "state" .= ("done" :: Text)]
      bot w "export" ["export" .= eid, "state" .= ("building" :: Text)]
      bot w "export" ["export" .= eid, "state" .= ("done" :: Text), "url" .= ("http://x" :: Text), "expires" .= (2e9 :: Double)]
      bot w "export" ["export" .= eid, "state" .= ("done" :: Text), "url" .= ("https://x/e.zip" :: Text), "expires" .= (1.8e9 :: Double), "runs" .= (12 :: Int)]
      drop 1 <$> results w `shouldReturn`
        [Left "it's queued, so it can't be done", Right (object ["export" .= eid]), Left "url is the https link", Right (object ["export" .= eid])]
      r2 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      at ["state", "export", "url"] (jsonBody r2) `shouldBe` Just (String "https://x/e.zip")
      at ["state", "export", "runs"] (jsonBody r2) `shouldBe` Just (Number 12)
      writeIORef w.clock (posixSecondsToUTCTime 1.8e9)
      r3 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      (at ["state", "export", "state"] (jsonBody r3), at ["state", "export", "url"] (jsonBody r3)) `shouldBe` (Just (String "expired"), Just Null)

    it "hands a trim request to the bot for the device's rider (dwp #142)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
      r0 <- signedPost w secretA "/app/trim" [("run", String run), ("action", "undo")]
      at ["error"] (jsonBody r0) `shouldBe` Just (String "this device isn't linked to a rider yet")
      link w secretA
      bad <- signedPost w secretA "/app/trim" [("run", String run), ("action", "cut")]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "action is undo, auto, or set with start before end (epoch seconds)")
      backwards <- signedPost w secretA "/app/trim" [("run", String run), ("action", "set"), ("start", Number 200), ("end", Number 100)]
      at ["error"] (jsonBody backwards) `shouldBe` Just (String "action is undo, auto, or set with start before end (epoch seconds)")
      badRun <- signedPost w secretA "/app/trim" [("run", "../x"), ("action", "auto")]
      at ["error"] (jsonBody badRun) `shouldBe` Just (String "run is a run's id")
      r <- signedPost w secretA "/app/trim" [("run", String run), ("action", "auto")]
      at ["trim", "action"] (jsonBody r) `shouldBe` Just (String "auto")
      trims <- filter ((== "trim") . apiKind) <$> sentMessages w
      map (at ["trim", "run"] . toJSON) trims `shouldBe` [Just (String (T.toLower run))]
      map (at ["trim", "action"] . toJSON) trims `shouldBe` [Just (String "auto")]

    it "sends a trim again on hello until the importer says it's done (dwp #214)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
      link w secretA
      _ <- signedPost w secretA "/app/trim" [("run", String run), ("action", "undo")]
      [rid] <- map (at ["request"] . toJSON) . filter ((== "trim") . apiKind) <$> sentMessages w
      earlier <- length <$> sentMessages w
      bot w "hello" []
      again <- filter ((== "trim") . apiKind) . drop earlier <$> sentMessages w
      map (at ["request"] . toJSON) again `shouldBe` [rid]
      map (at ["trim", "action"] . toJSON) again `shouldBe` [Just (String "undo")]
      bot w "done" ["request" .= rid]
      later <- length <$> sentMessages w
      bot w "hello" []
      map apiKind . filter ((== "trim") . apiKind) . drop later <$> sentMessages w `shouldReturn` []

    it "hands a trim's new ends to the bot (dwp #112)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
      link w secretA
      r <- signedPost w secretA "/app/trim" [("run", String run), ("action", "set"), ("start", Number 1766400000), ("end", Number 1766403600)]
      at ["trim", "action"] (jsonBody r) `shouldBe` Just (String "set")
      trims <- filter ((== "trim") . apiKind) <$> sentMessages w
      map (\m -> (at ["trim", "start"] (toJSON m), at ["trim", "end"] (toJSON m))) trims
        `shouldBe` [(Just (Number 1766400000), Just (Number 1766403600))]

    it "hands a top-speed glitch to the bot for the device's rider (dwp #112)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
      link w secretA
      noAt <- signedPost w secretA "/app/glitch" [("run", String run), ("action", "drop")]
      at ["error"] (jsonBody noAt) `shouldBe` Just (String "action is restore, or drop with the reading's time at (epoch seconds)")
      r <- signedPost w secretA "/app/glitch" [("run", String run), ("action", "drop"), ("at", Number 1766401234)]
      at ["glitch", "action"] (jsonBody r) `shouldBe` Just (String "drop")
      _ <- signedPost w secretA "/app/glitch" [("run", String run), ("action", "restore")]
      gs <- filter ((== "glitch") . apiKind) <$> sentMessages w
      map (\m -> (at ["glitch", "action"] (toJSON m), at ["glitch", "at"] (toJSON m), at ["glitch", "rider"] (toJSON m))) gs
        `shouldBe` [ (Just (String "drop"), Just (Number 1766401234), Just (String "walter"))
                   , (Just (String "restore"), Nothing, Just (String "walter")) ]

    it "hands a gear edit to the bot for the device's rider (dwp #107)" do
      w <- newWorld
      link w secretA
      bad <- signedPost w secretA "/app/gear" [("kind", "foil"), ("name", "F4 Orca 685"), ("retired", "yes")]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "retired is true or false")
      r <- signedPost w secretA "/app/gear" [("kind", "Foil"), ("name", " F4 Orca 685 "), ("to", "F4 Orca 685 v2"),
                                             ("retired", Bool True), ("activities", toJSON ["sup_foil", "wing" :: Text])]
      at ["gear", "name"] (jsonBody r) `shouldBe` Just (String "F4 Orca 685")
      _ <- signedPost w secretA "/app/gear" [("kind", "board"), ("name", "Kalama Gator 95")]
      gs <- filter ((== "gear") . apiKind) <$> sentMessages w
      map (\m -> (at ["gear", "kind"] (toJSON m), at ["gear", "to"] (toJSON m), at ["gear", "retired"] (toJSON m),
                  at ["gear", "activities"] (toJSON m), at ["gear", "rider"] (toJSON m))) gs
        `shouldBe` [ (Just (String "foil"), Just (String "F4 Orca 685 v2"), Just (Bool True),
                      Just (toJSON ["sup_foil", "wing" :: Text]), Just (String "walter"))
                   , (Just (String "board"), Nothing, Nothing, Nothing, Just (String "walter")) ]

    it "hands a split or a join to the bot for the device's rider (dwp #148)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
      link w secretA
      noAt <- signedPost w secretA "/app/split" [("run", String run), ("action", "split")]
      at ["error"] (jsonBody noAt) `shouldBe` Just (String "action is join, or split with where to split at (epoch seconds)")
      r <- signedPost w secretA "/app/split" [("run", String run), ("action", "split"), ("at", Number 1766401234)]
      at ["split", "action"] (jsonBody r) `shouldBe` Just (String "split")
      _ <- signedPost w secretA "/app/split" [("run", String run), ("action", "join")]
      ss <- filter ((== "split") . apiKind) <$> sentMessages w
      map (\m -> (at ["split", "action"] (toJSON m), at ["split", "at"] (toJSON m), at ["split", "run"] (toJSON m))) ss
        `shouldBe` [ (Just (String "split"), Just (Number 1766401234), Just (String (T.toLower run)))
                   , (Just (String "join"), Nothing, Just (String (T.toLower run))) ]

    it "keeps an edit once however often it's sent, and shows how the bot settled it (dwp #175)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
          edit i f from to = object ["id" .= (i :: Text), "run" .= run, "field" .= (f :: Text), "from" .= from, "to" .= to, "made" .= (1766401234 :: Int)]
          e1 = edit "AAAAAAAA-1111-4111-8111-000000000001" "gear:foil" (String "orca 685") (String "spitfire 1180")
          e2 = edit "aaaaaaaa-1111-4111-8111-000000000002" "downwind" (Bool True) (Bool False)
          editsOf r = [(at ["id"] e, at ["state"] e, at ["mine"] e) | Just (Array es) <- [at ["state", "edits"] (jsonBody r)], e <- toList es]
      r0 <- signedPost w secretA "/app/edits" [("edits", toJSONList [e1])]
      at ["error"] (jsonBody r0) `shouldBe` Just (String "this device isn't linked to a rider yet")
      link w secretA
      link w secretB
      bad <- signedPost w secretA "/app/edits" [("edits", toJSONList [e1, object ["id" .= ("x" :: Text)]])]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "edits[1]: id is a UUID")
      empty <- signedPost w secretA "/app/edits" [("edits", toJSONList [])]
      at ["error"] (jsonBody empty) `shouldBe` Just (String "edits is a list of 1 to 50 edits")
      r1 <- signedPost w secretA "/app/edits" [("edits", toJSONList [e1, e2])]
      at ["acked"] (jsonBody r1) `shouldBe` Just (toJSON ["aaaaaaaa-1111-4111-8111-000000000001", "aaaaaaaa-1111-4111-8111-000000000002" :: Text])
      -- again, as an outbox that didn't hear the answer would: acked, and not news
      r2 <- signedPost w secretA "/app/edits" [("edits", toJSONList [e1])]
      at ["acked"] (jsonBody r2) `shouldBe` Just (toJSON ["aaaaaaaa-1111-4111-8111-000000000001" :: Text])
      sent <- filter ((== "edit") . apiKind) <$> sentMessages w
      map (\m -> (at ["edit", "field"] (toJSON m), at ["edit", "to"] (toJSON m), at ["edit", "rider"] (toJSON m), at ["edit", "state"] (toJSON m))) sent
        `shouldBe` [ (Just (String "gear:foil"), Just (String "spitfire 1180"), Just (String "walter"), Just (String "queued"))
                   , (Just (String "downwind"), Just (Bool False), Just (String "walter"), Just (String "queued")) ]
      bot w "edit" ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000001" :: Text), "state" .= ("applied" :: Text)]
      bot w "edit" ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000001" :: Text), "state" .= ("applied" :: Text)]
      bot w "edit" ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000001" :: Text), "state" .= ("same" :: Text)]
      bot w "edit" ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000002" :: Text), "state" .= ("conflict" :: Text), "current" .= Null]
      bot w "edit" ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000003" :: Text), "state" .= ("applied" :: Text)]
      bot w "edit" ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000002" :: Text), "state" .= ("queued" :: Text)]
      drop 2 <$> results w `shouldReturn`
        [ Right (object ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000001" :: Text)])
        , Right (object ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000001" :: Text)])
        , Left "it's applied, so it can't be same"
        , Right (object ["edit" .= ("aaaaaaaa-1111-4111-8111-000000000002" :: Text)])
        , Left "no such edit"
        , Left "state is one of applied, same, conflict, refused, failed" ]
      -- the rider's other device sees them too, as someone else's
      r3 <- signedPost w secretB "/app/events" [("events", toJSONList [])]
      sortOn (\(i, _, _) -> i) (editsOf r3) `shouldBe`
        [ (Just (String "aaaaaaaa-1111-4111-8111-000000000001"), Just (String "applied"), Just (Bool False))
        , (Just (String "aaaaaaaa-1111-4111-8111-000000000002"), Just (String "conflict"), Just (Bool False)) ]
      r4 <- signedPost w secretA "/app/events" [("events", toJSONList [])]
      map (\(_, _, m) -> m) (editsOf r4) `shouldBe` [Just (Bool True), Just (Bool True)]
      -- a hello hears again only what's unsettled: nothing now
      _ <- signedPost w secretA "/app/edits" [("edits", toJSONList [edit "aaaaaaaa-1111-4111-8111-000000000009" "activity" (String "sup") (String "wing")])]
      earlier <- length <$> sentMessages w
      bot w "hello" []
      map apiKind . drop earlier <$> sentMessages w `shouldReturn` ["edit", "result"]
      -- and the sync copies every edit to the dwp database, as it is now
      synced <- jsonBody <$> getAuth w "/backend/sync?edits=0"
      let syncedRow i = [(at ["state"] e, at ["from_value"] e, at ["rider"] e) | Just (Array es) <- [at ["edits"] synced], e <- toList es, at ["id"] e == Just (String i)]
      syncedRow "aaaaaaaa-1111-4111-8111-000000000001" `shouldBe` [(Just (String "applied"), Just (String "\"orca 685\""), Just (String "walter"))]
      syncedRow "aaaaaaaa-1111-4111-8111-000000000002" `shouldBe` [(Just (String "conflict"), Just (String "true"), Just (String "walter"))]
      syncedRow "aaaaaaaa-1111-4111-8111-000000000009" `shouldBe` [(Just (String "queued"), Just (String "\"sup\""), Just (String "walter"))]
      afterAll <- jsonBody <$> getAuth w "/backend/sync?edits=4102444800"
      at ["edits"] afterAll `shouldBe` Just (Array mempty)

    it "says what each edit is of, a run, the rider's gear or the rider, and the run id goes with it" do
      w <- newWorld
      link w secretA
      let run = "919757cb-899e-49de-afa8-300280171ef9" :: Text
          edit i subj r f = object $ ["id" .= (i :: Text), "field" .= (f :: Text), "to" .= String "x", "made" .= (1766401234 :: Int)]
            <> ["subject" .= (s' :: Text) | Just s' <- [subj]] <> ["run" .= run | r]
          refusal e = at ["error"] . jsonBody <$> signedPost w secretA "/app/edits" [("edits", toJSONList [e])]
      refusal (edit "aaaaaaaa-2222-4222-8222-000000000001" (Just "run") False "activity") `shouldReturn` Just (String "edits[0]: a run's edit has the run's id")
      refusal (edit "aaaaaaaa-2222-4222-8222-000000000002" (Just "rider") True "name") `shouldReturn` Just (String "edits[0]: a rider edit has no run")
      refusal (edit "aaaaaaaa-2222-4222-8222-000000000003" (Just "boat") False "name") `shouldReturn` Just (String "edits[0]: subject is run, gear or rider")
      _ <- signedPost w secretA "/app/edits" [("edits", toJSONList
        [ edit "aaaaaaaa-2222-4222-8222-000000000004" (Just "rider") False "name"
        , edit "aaaaaaaa-2222-4222-8222-000000000005" Nothing True "activity"  -- an older build: implied
        , edit "aaaaaaaa-2222-4222-8222-000000000006" Nothing False "gear-item:foil"
        , edit "aaaaaaaa-2222-4222-8222-000000000007" Nothing False "name" ])]
      sent <- filter ((== "edit") . apiKind) <$> sentMessages w
      map (\m -> at ["edit", "subject"] (toJSON m)) sent `shouldBe` map (Just . String) ["rider", "run", "gear", "rider"]
      st <- jsonBody <$> signedPost w secretA "/app/events" [("events", toJSONList [])]
      sortOn fst [(at ["id"] e, at ["subject"] e) | Just (Array es) <- [at ["state", "edits"] st], e <- toList es]
        `shouldBe` [ (Just (String ("aaaaaaaa-2222-4222-8222-00000000000" <> T.pack (show n))), Just (String s')) | (n, s') <- zip [4 :: Int ..] ["rider", "run", "gear", "rider"] ]

    it "hands a run's gear change to the bot for the device's rider (dwp #97)" do
      w <- newWorld
      let run = "919757CB-899E-49DE-AFA8-300280171EF9" :: Text
      r0 <- signedPost w secretA "/app/run-gear" [("run", String run), ("kind", "foil"), ("name", "orca 685")]
      at ["error"] (jsonBody r0) `shouldBe` Just (String "this device isn't linked to a rider yet")
      link w secretA
      badKind <- signedPost w secretA "/app/run-gear" [("run", String run), ("kind", "foil; drop"), ("name", "x")]
      at ["error"] (jsonBody badKind) `shouldBe` Just (String "kind is a kind of gear, like foil or board")
      badName <- signedPost w secretA "/app/run-gear" [("run", String run), ("kind", "foil"), ("name", "  ")]
      at ["error"] (jsonBody badName) `shouldBe` Just (String "name is the gear's name, up to 80 characters")
      r <- signedPost w secretA "/app/run-gear" [("run", String run), ("kind", "Foil"), ("name", " orca 685 ")]
      at ["gear", "name"] (jsonBody r) `shouldBe` Just (String "orca 685")
      gears <- filter ((== "run-gear") . apiKind) <$> sentMessages w
      map (\m -> (at ["gear", "run"] (toJSON m), at ["gear", "kind"] (toJSON m), at ["gear", "rider"] (toJSON m))) gears
        `shouldBe` [(Just (String (T.toLower run)), Just (String "foil"), Just (String "walter"))]

    it "links a browser to the phone's rider by the code it shows, and nothing else (dwp #97)" do
      w <- newWorld
      link w secretA
      let Device browser = deviceFor secretC
          Device app = deviceFor secretB
          shown h = T.toUpper (T.take 4 h) <> "-" <> T.toUpper (T.take 4 (T.drop 4 h))
          linking s h = signedPost w s "/app/link" [("code", String (shown h))]
          refusal r = at ["error"] (jsonBody r)
      -- not asking yet
      refusal <$> linking secretA browser `shouldReturn` Just (String "no browser is asking to be walter with that code; check it, or start again in the browser")
      _ <- signedPost w secretC "/app/events" [("events", Array mempty), ("claim", "walter"), ("kind", "browser"), ("model", "Safari")]
      -- an app asking to be walter isn't linked by a code
      _ <- signedPost w secretB "/app/events" [("events", Array mempty), ("claim", "walter")]
      refusal <$> linking secretA app `shouldReturn` Just (String "no browser is asking to be walter with that code; check it, or start again in the browser")
      -- only a linked device links
      refusal <$> linking secretB browser `shouldReturn` Just (String "this device isn't linked to a rider yet")
      bad <- signedPost w secretA "/app/link" [("code", "12")]
      refusal bad `shouldBe` Just (String "code is the 8 letters and digits the browser shows")
      r <- linking secretA browser
      code r `shouldBe` 200
      at ["linked"] (jsonBody r) `shouldBe` Just (String browser)
      mine <- signedPost w secretC "/app/events" [("events", Array mempty)]
      at ["state", "account"] (jsonBody mine) `shouldBe` Just (object ["name" .= ("walter" :: Text), "status" .= ("linked" :: Text)])
      told <- filter ((== "device") . apiKind) <$> sentMessages w
      (\m -> (at ["device", "rider"] (toJSON m), at ["device", "kind"] (toJSON m), at ["device", "claim"] (toJSON m))) <$> listToMaybe (reverse told)
        `shouldBe` Just (Just (String "walter"), Just (String "browser"), Just Null)

    it "keeps what a phone computed of a run once per rules and build, for the sync" do
      w <- newWorld
      let check rules = object
            [ "upload" .= uploadId, "rules" .= (rules :: Int)
            , "app" .= ("iphone/1.0.200" :: Text), "stats" .= object ["distance_km" .= (17.88 :: Double)] ]
          acked r = at ["acked"] (jsonBody r)
          lower = String (T.toLower uploadId)
      -- not linked yet, or the upload not here yet: nothing acked, so the phone keeps them (dwp #200)
      unlinked <- signedPost w secretA "/app/run-checks" [("checks", toJSONList [check 1])]
      (code unlinked, acked unlinked) `shouldBe` (200, Just (toJSONList []))
      link w secretA
      early <- signedPost w secretA "/app/run-checks" [("checks", toJSONList [check 1])]
      acked early `shouldBe` Just (toJSONList [])
      _ <- signedPost w secretA "/app/uploads" upload
      r <- signedPost w secretA "/app/run-checks" [("checks", toJSONList [check 1])]
      acked r `shouldBe` Just (toJSONList [lower])
      _ <- signedPost w secretA "/app/run-checks" [("checks", toJSONList [check 1, check 2])]
      -- another rider's device: acked, so it stops sending, but never kept
      _ <- signedPost w secretB "/app/events" [("events", Array mempty), ("claim", "kai")]
      bot w "devices" ["device" .= deviceText secretB, "action" .= ("link" :: Text), "rider" .= ("kai" :: Text)]
      other <- signedPost w secretB "/app/run-checks" [("checks", toJSONList [check 3])]
      acked other `shouldBe` Just (toJSONList [lower])
      page <- jsonBody <$> getAuth w "/backend/table/run_checks"
      (at ["rows", "0", "rules"] page, at ["rows", "1", "rules"] page, at ["rows", "2"] page)
        `shouldBe` (Just (Number 1), Just (Number 2), Nothing)
      -- under the upload's own id, as the database's app_uploads has it
      at ["rows", "0", "upload"] page `shouldBe` Just (String uploadId)
      at ["rows", "0", "stats"] page `shouldBe` Just (String "{\"distance_km\":17.88}")
      bad <- signedPost w secretA "/app/run-checks" [("checks", toJSONList [check 0])]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "rules is run-rules.json's version")

    it "stores health extras once, and the sync reads them after a seq" do
      w <- newWorld
      link w secretA
      r <- signedPost w secretA "/app/health-extras" [("workouts", toJSONList [workout])]
      at ["stored"] (jsonBody r) `shouldBe` Just (toJSONList [String "W-0000001"])
      _ <- signedPost w secretA "/app/health-extras" [("workouts", toJSONList [workout])]
      s1 <- getAuth w "/backend/sync?health=0"
      at ["workouts", "0", "extras"] (jsonBody s1) `shouldBe` Just (object ["effort" .= (7 :: Int), "zones" .= [object ["lower" .= Null, "upper" .= (120 :: Int), "seconds" .= (300 :: Int)]]])
      at ["workouts", "0", "start"] (jsonBody s1) `shouldBe` Just (String "2026-12-01T08:00:00-10:00")
      at ["workouts", "1"] (jsonBody s1) `shouldBe` Nothing
      s2 <- getAuth w "/backend/sync?health=1"
      at ["workouts"] (jsonBody s2) `shouldBe` Just (toJSONList [])
      bad <- signedPost w secretA "/app/health-extras" [("workouts", toJSONList [object ["id" .= ("W-0000002" :: Text), "start" .= ("2026-12-01T08:00:00" :: Text)]])]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "start needs an offset")

    it "keeps a workout's kind, events and heart rate gaps, and refuses a bad gap" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/health-extras" [("workouts", toJSONList [withExtras diagExtras])]
      s1 <- getAuth w "/backend/sync?health=0"
      at ["workouts", "0", "extras"] (jsonBody s1) `shouldBe` Just diagExtras
      bad <- signedPost w secretA "/app/health-extras" [("workouts", toJSONList [withExtras (object ["hr_gaps" .= [[2 :: Int, 1]]])])]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "a heart rate gap is [from, to] in epoch seconds")

    it "registers for push, and drops a device with no token" do
      w <- newWorld
      r <- signedPost w secretA "/app/push"
        [ ("platform", "apns"), ("app", "pro.downwind.app"), ("token", "ABCDEF0123"), ("started", Bool True)
        , ("riders", toJSONList ["Walter", "dustin", "walter"]) -- ignored: the crews say who it follows
        , ("guests", Bool True) -- ignored: it is a crew now, with four of its own
        , ("ask", toJSONList [object ["rider" .= ("Walter" :: Text), "minutes" .= [10 :: Int], "every" .= True]]) ]
      at ["riders"] (jsonBody r) `shouldBe` Nothing
      at ["unregistered_started"] (jsonBody r) `shouldBe` Just (Bool False)
      at ["arriving"] (jsonBody r) `shouldBe` Just (toJSONList [object ["rider" .= ("walter" :: Text), "minutes" .= [10 :: Int], "day" .= Null]])
      at ["help"] (jsonBody r) `shouldBe` Just (Bool True)
      at ["unregistered_help"] (jsonBody r) `shouldBe` Just (Bool True)
      at ["state", "account"] (jsonBody r) `shouldBe` Just (object [])
      r2 <- signedPost w secretA "/app/push" [("token", Null)]
      (at ["ok"] (jsonBody r2), at ["riders"] (jsonBody r2)) `shouldBe` (Just (Bool True), Nothing)

    it "lists the crews a device is in, then the two that cover everyone" do
      w <- newWorld
      link w secretA
      _ <- crewIn w "Maui" [("walter", (Notify, Notify, Ignore, Ignore))]
      r <- signedPost w secretA "/app/crews" []
      at ["crews", "0", "name"] (jsonBody r) `shouldBe` Just (String "Maui")
      at ["crews", "0", "riders"] (jsonBody r) `shouldBe` Just (toJSONList ["walter"])
      at ["crews", "0", "started"] (jsonBody r) `shouldBe` Just (Bool True)
      at ["crews", "1", "name"] (jsonBody r) `shouldBe` Just (String "Any Registered User")
      at ["crews", "1", "virtual"] (jsonBody r) `shouldBe` Just (String "registered")
      at ["crews", "2", "name"] (jsonBody r) `shouldBe` Just (String "Unregistered users")
      at ["crews", "2", "virtual"] (jsonBody r) `shouldBe` Just (String "unregistered")
      at ["crews", "0", "virtual"] (jsonBody r) `shouldBe` Just Null -- a real crew says nothing
      at ["crews", "2", "going"] (jsonBody r) `shouldBe` Just (Bool False) -- the same four as any crew
      -- an unlinked device is in no crew, but still gets the two that cover
      -- everyone: those are its own switches and ask nothing of a rider
      r2 <- signedPost w secretB "/app/crews" []
      at ["crews", "0", "virtual"] (jsonBody r2) `shouldBe` Just (String "registered")
      at ["crews", "1", "virtual"] (jsonBody r2) `shouldBe` Just (String "unregistered")
      at ["crews", "2"] (jsonBody r2) `shouldBe` Nothing

    it "changes what its rider says in a crew, and refuses one it isn't in" do
      w <- newWorld
      link w secretA
      cid <- crewIn w "Maui" [("walter", (Ignore, Ignore, Ignore, Ignore))]
      r <- signedPost w secretA "/app/crews/flags"
        [ ("crew", toJSON cid), ("going", Bool True), ("started", Bool False)
        , ("ended", Bool True), ("messages", Bool False) ]
      at ["crews", "0", "going"] (jsonBody r) `shouldBe` Just (Bool True)
      at ["crews", "0", "ended"] (jsonBody r) `shouldBe` Just (Bool True)
      -- help is on unless turned off, and a body without it (an older app) keeps it
      at ["crews", "0", "help"] (jsonBody r) `shouldBe` Just (Bool True)
      -- and it is the log that answered, not the reply: ask again
      r2 <- signedPost w secretA "/app/crews" []
      at ["crews", "0", "ended"] (jsonBody r2) `shouldBe` Just (Bool True)
      off <- signedPost w secretA "/app/crews/flags"
        [ ("crew", toJSON cid), ("going", Bool True), ("started", Bool False)
        , ("ended", Bool True), ("messages", Bool False), ("help", Bool False) ]
      at ["crews", "0", "help"] (jsonBody off) `shouldBe` Just (Bool False)
      refused <- signedPost w secretA "/app/crews/flags"
        [ ("crew", toJSON (uuid "22222222-2222-2222-2222-222222222222")), ("going", Bool True)
        , ("started", Bool False), ("ended", Bool False), ("messages", Bool False) ]
      at ["error"] (jsonBody refused) `shouldBe` Just (String "not in that crew")

  describe "watch motion captures (dwp #265)" do
    let motionSwitch w body = rawPost w [("Authorization", "Bearer sekrit"), ("Content-Type", "application/json")] "/backend/motion-switch" (encode (object body))
        part n bytes = [("upload", String uploadId), ("part", toJSON (n :: Int)), ("data", String (TE.decodeUtf8 (B64.encode bytes)))]
        bigPart = BS.replicate (4 * 1024 * 1024) 65
    it "are turned down before they're sent while the switch is off, then staged in parts until the database has them" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      off <- signedPost w secretA "/app/motion/offer" [("upload", String uploadId), ("bytes", toJSON (4 * 1024 * 1024 + 3 :: Int))]
      code off `shouldBe` 200
      at ["motion", "accept"] (jsonBody off) `shouldBe` Just (Bool False)
      at ["motion", "retry"] (jsonBody off) `shouldBe` Just (Bool False)
      at ["motion", "why"] (jsonBody off) `shouldBe` Just (String "motion captures are off")
      sw <- motionSwitch w ["on" .= True, "rider" .= ("Walter" :: Text)]
      at ["everyone"] (jsonBody sw) `shouldBe` Just (Bool False)
      at ["riders", "walter"] (jsonBody sw) `shouldBe` Just (Bool True)
      -- a run that isn't here yet: later
      early <- signedPost w secretA "/app/motion/offer" [("upload", String copyId), ("bytes", toJSON (10 :: Int))]
      at ["motion", "retry"] (jsonBody early) `shouldBe` Just (Bool True)
      r <- signedPost w secretA "/app/motion/offer" [("upload", String uploadId), ("bytes", toJSON (4 * 1024 * 1024 + 3 :: Int))]
      at ["motion", "accept"] (jsonBody r) `shouldBe` Just (Bool True)
      at ["motion", "parts"] (jsonBody r) `shouldBe` Just (toJSON (2 :: Int))
      p1 <- signedPost w secretA "/app/motion/part" (part 1 "xyz")
      at ["motion", "have"] (jsonBody p1) `shouldBe` Just (toJSON [1 :: Int])
      at ["motion", "complete"] (jsonBody p1) `shouldBe` Just (Bool False)
      wrong <- signedPost w secretA "/app/motion/part" (part 0 "short")
      at ["motion", "why"] (jsonBody wrong) `shouldBe` Just (String "that part is the wrong size")
      none <- getAuth w "/backend/motion"
      at ["captures"] (jsonBody none) `shouldBe` Just (toJSONList [])
      p0 <- signedPost w secretA "/app/motion/part" (part 0 bigPart)
      at ["motion", "have"] (jsonBody p0) `shouldBe` Just (toJSON [0, 1 :: Int])
      at ["motion", "complete"] (jsonBody p0) `shouldBe` Just (Bool True)
      -- offered again, same size: nothing to send
      again <- signedPost w secretA "/app/motion/offer" [("upload", String uploadId), ("bytes", toJSON (4 * 1024 * 1024 + 3 :: Int))]
      at ["motion", "complete"] (jsonBody again) `shouldBe` Just (Bool True)
      ready <- getAuth w "/backend/motion"
      at ["captures", "0", "upload"] (jsonBody ready) `shouldBe` Just (String uploadId)
      at ["captures", "0", "rider"] (jsonBody ready) `shouldBe` Just (String "walter")
      file <- getAuth w ("/backend/motion/" <> TE.encodeUtf8 uploadId <> "/file")
      code file `shouldBe` 200
      simpleBody file `shouldBe` LBS.fromStrict (bigPart <> "xyz")
      done <- rawPost w [("Authorization", "Bearer sekrit")] ("/backend/motion/" <> TE.encodeUtf8 uploadId <> "/done") ""
      at ["dropped"] (jsonBody done) `shouldBe` Just (Bool True)
      gone <- getAuth w "/backend/motion"
      at ["captures"] (jsonBody gone) `shouldBe` Just (toJSONList [])

    it "drops what was staged when the switch goes off partway" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      _ <- motionSwitch w ["on" .= True]
      r <- signedPost w secretA "/app/motion/offer" [("upload", String uploadId), ("bytes", toJSON (4 * 1024 * 1024 + 3 :: Int))]
      at ["motion", "accept"] (jsonBody r) `shouldBe` Just (Bool True)
      _ <- signedPost w secretA "/app/motion/part" (part 1 "xyz")
      -- everyone on, walter off: walter's setting wins
      _ <- motionSwitch w ["on" .= False, "rider" .= ("walter" :: Text)]
      p0 <- signedPost w secretA "/app/motion/part" (part 0 bigPart)
      at ["motion", "accept"] (jsonBody p0) `shouldBe` Just (Bool False)
      -- back to everyone's: on, and it starts over
      sw <- motionSwitch w ["on" .= Null, "rider" .= ("walter" :: Text)]
      at ["riders"] (jsonBody sw) `shouldBe` Just (object [])
      again <- signedPost w secretA "/app/motion/offer" [("upload", String uploadId), ("bytes", toJSON (4 * 1024 * 1024 + 3 :: Int))]
      at ["motion", "have"] (jsonBody again) `shouldBe` Just (toJSONList [])
      -- everyone's switch can't be null
      bad <- motionSwitch w ["on" .= Null]
      code bad `shouldBe` 400

  describe "display units (dwp #255)" do
    it "are the person's: kept for the unlinked device, then its rider, and in every state" do
      w <- newWorld
      r0 <- signedPost w secretA "/app/crews" []
      at ["state", "units", "wind"] (jsonBody r0) `shouldBe` Just (String "kn")
      at ["state", "units", "date"] (jsonBody r0) `shouldBe` Just (String "iso")
      at ["state", "units_set"] (jsonBody r0) `shouldBe` Just (Bool False)
      r <- signedPost w secretA "/app/units" [("units", object ["wind" .= ("mph" :: Text), "distance" .= ("mi" :: Text)])]
      code r `shouldBe` 200
      at ["units", "wind"] (jsonBody r) `shouldBe` Just (String "mph")
      at ["units", "speed"] (jsonBody r) `shouldBe` Just (String "kmh") -- left out: the default
      at ["state", "units", "distance"] (jsonBody r) `shouldBe` Just (String "mi")
      at ["state", "units_set"] (jsonBody r) `shouldBe` Just (Bool True)
      -- linked, the rider has no setting yet: the one made before carries over
      link w secretA
      r2 <- signedPost w secretA "/app/crews" []
      at ["state", "units", "wind"] (jsonBody r2) `shouldBe` Just (String "mph")
      -- a change now is the rider's, so the rider's other devices read it
      _ <- signedPost w secretA "/app/units" [("units", object ["wind" .= ("kmh" :: Text)])]
      link w secretB
      r3 <- signedPost w secretB "/app/crews" []
      at ["state", "units", "wind"] (jsonBody r3) `shouldBe` Just (String "kmh")
      at ["state", "units", "distance"] (jsonBody r3) `shouldBe` Just (String "km")
      -- picking the defaults is a setting too (dwp #258): a browser mustn't replace it
      _ <- signedPost w secretB "/app/units" [("units", object [])]
      r4 <- signedPost w secretA "/app/crews" []
      at ["state", "units", "wind"] (jsonBody r4) `shouldBe` Just (String "kn")
      at ["state", "units_set"] (jsonBody r4) `shouldBe` Just (Bool True)
      page <- jsonBody <$> getAuth w "/backend/table/display_units"
      at ["rows", "0", "kind"] page `shouldBe` Just (String "device")
      at ["rows", "1", "kind"] page `shouldBe` Just (String "rider")
      at ["rows", "1", "owner"] page `shouldBe` Just (String "walter")

    it "refuses a choice that isn't one" do
      w <- newWorld
      r <- signedPost w secretA "/app/units" [("units", object ["wind" .= ("beaufort" :: Text)])]
      code r `shouldBe` 400
      at ["error"] (jsonBody r) `shouldBe` Just (String "wind must be one of kn, mph, kmh, ms")
      bad <- signedPost w secretA "/app/units" [("units", String "mph")]
      at ["error"] (jsonBody bad) `shouldBe` Just (String "units must be an object")

  describe "admin controls in the apps" do
    let makeAdmin w rider = rawPost w [("Authorization", "Bearer sekrit")] "/backend/admins"
          (encode (object ["rider" .= (rider :: Text), "admin" .= True, "by" .= ("@dustin:example.org" :: Text)]))
        change w fields = signedPost w secretA "/app/admin/change" fields

    it "are for admins only, and the state says who is one" do
      w <- newWorld
      link w secretA
      r <- signedPost w secretA "/app/admin" []
      code r `shouldBe` 403
      code <$> makeAdmin w "nobody" `shouldReturn` 400  -- no linked device
      code <$> makeAdmin w "walter" `shouldReturn` 200
      r2 <- signedPost w secretA "/app/admin" []
      code r2 `shouldBe` 200
      at ["state", "admin"] (jsonBody r2) `shouldBe` Just (Bool True)
      at ["push", "off"] (jsonBody r2) `shouldBe` Just (Bool False)
      at ["admins", "0", "rider"] (jsonBody r2) `shouldBe` Just (String "walter")
      -- another device, not linked: no admin
      r3 <- signedPost w secretB "/app/admin" []
      code r3 `shouldBe` 403
      at ["admins", "0", "rider"] . jsonBody <$> getAuth w "/backend/admins" `shouldReturn` Just (String "walter")

    it "turn notifications off, quiet a device, and tell the bot each" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretB "/app/events" [("events", toJSONList [going 1]), ("claim", "kai")]
      _ <- makeAdmin w "walter"
      r <- change w [("op", "push"), ("off", Bool True)]
      code r `shouldBe` 200
      at ["push", "off"] (jsonBody r) `shouldBe` Just (Bool True)
      at ["requests", "0", "claim"] (jsonBody r) `shouldBe` Just (String "kai")
      r2 <- change w [("op", "quiet"), ("target", String (deviceText secretB))]
      code r2 `shouldBe` 200
      [at ["quiet"] d | Just (Array ds) <- [at ["devices"] (jsonBody r2)], d <- toList ds
                      , at ["device"] d == Just (String (deviceText secretB))] `shouldBe` [Just (Number 1)]
      kinds <- map apiKind <$> sentMessages w
      length (filter (== "admin") kinds) `shouldBe` 2
      code <$> change w [("op", "nonsense")] `shouldReturn` 400
      code <$> change w [("op", "quiet"), ("target", "abcd")] `shouldReturn` 400

    it "ban a rider from live sharing, and lift it" do
      w <- newWorld
      link w secretA
      _ <- makeAdmin w "walter"
      r <- change w [("op", "ban"), ("who", "Flying-Ray"), ("minutes", Number 120)]
      code r `shouldBe` 200
      at ["bans", "0", "who"] (jsonBody r) `shouldBe` Just (String "flying-ray")
      code <$> change w [("op", "ban"), ("who", "flying-ray"), ("minutes", Number 0)] `shouldReturn` 400
      r2 <- change w [("op", "unban"), ("who", "flying-ray")]
      at ["bans", "0"] (jsonBody r2) `shouldBe` Nothing

    it "add and remove other admins, never themselves" do
      w <- newWorld
      link w secretA
      _ <- makeAdmin w "walter"
      code <$> change w [("op", "admin-remove"), ("rider", "walter")] `shouldReturn` 400
      code <$> change w [("op", "admin-add"), ("rider", "jeff")] `shouldReturn` 400  -- no device yet
      _ <- signedPost w secretB "/app/events" [("events", Array mempty), ("claim", "jeff")]
      bot w "devices" ["device" .= deviceText secretB, "action" .= ("link" :: Text), "rider" .= ("jeff" :: Text)]
      r <- change w [("op", "admin-add"), ("rider", "jeff")]
      at ["admins", "0", "rider"] (jsonBody r) `shouldBe` Just (String "jeff")
      at ["admins", "0", "added_by"] (jsonBody r) `shouldBe` Just (String "walter")
      r2 <- change w [("op", "admin-remove"), ("rider", "jeff")]
      at ["admins", "1"] (jsonBody r2) `shouldBe` Nothing

    it "hand a link to the bot, for a device it knows" do
      w <- newWorld
      link w secretA
      _ <- makeAdmin w "walter"
      _ <- signedPost w secretB "/app/events" [("events", Array mempty), ("claim", "kai")]
      code <$> change w [("op", "link"), ("target", String (T.replicate 32 "e")), ("rider", "kai")] `shouldReturn` 400
      r <- change w [("op", "link"), ("target", String (deviceText secretB)), ("rider", "kai"), ("new", Bool True)]
      code r `shouldBe` 200
      sent <- sentMessages w
      [toJSON m | m@(AdminMsg {}) <- sent] `shouldSatisfy` \case
        [m] -> at ["op"] m == Just (String "link") && at ["new"] m == Just (Bool True) && at ["by"] m == Just (String "walter")
        _ -> False

    it "make, rename, fill, empty and delete crews, keeping a member's own flags" do
      w <- newWorld
      link w secretA
      _ <- makeAdmin w "walter"
      r <- change w [("op", "crew-new"), ("name", "  Kihei dawn  ")]
      code r `shouldBe` 200
      at ["crews", "0", "name"] (jsonBody r) `shouldBe` Just (String "Kihei dawn")
      at ["crews", "0", "riders"] (jsonBody r) `shouldBe` Just (Array mempty)
      let cid = fromMaybe (error "no crew id") (at ["crews", "0", "id"] (jsonBody r))
      code <$> change w [("op", "crew-new"), ("name", "kihei DAWN")] `shouldReturn` 400 -- taken, whatever its case
      code <$> change w [("op", "crew-new"), ("name", "   ")] `shouldReturn` 400
      code <$> change w [("op", "crew-add"), ("crew", String "not-a-uuid"), ("rider", "jeff")] `shouldReturn` 400
      r2 <- change w [("op", "crew-add"), ("crew", cid), ("rider", "Jeff")]
      at ["crews", "0", "riders"] (jsonBody r2) `shouldBe` Just (toJSONList ["jeff"])
      -- walter, added, hears all four; once he turns one off, adding him again keeps it off
      _ <- change w [("op", "crew-add"), ("crew", cid), ("rider", "walter")]
      mine <- signedPost w secretA "/app/crews" []
      at ["crews", "0", "going"] (jsonBody mine) `shouldBe` Just (Bool True)
      at ["crews", "0", "messages"] (jsonBody mine) `shouldBe` Just (Bool True)
      _ <- signedPost w secretA "/app/crews/flags"
        [ ("crew", cid), ("going", Bool False), ("started", Bool True)
        , ("ended", Bool True), ("messages", Bool True) ]
      _ <- change w [("op", "crew-add"), ("crew", cid), ("rider", "walter")]
      again <- signedPost w secretA "/app/crews" []
      at ["crews", "0", "going"] (jsonBody again) `shouldBe` Just (Bool False)
      r3 <- change w [("op", "crew-rename"), ("crew", cid), ("name", "Kihei")]
      at ["crews", "0", "name"] (jsonBody r3) `shouldBe` Just (String "Kihei")
      r4 <- change w [("op", "crew-remove"), ("crew", cid), ("rider", "jeff")]
      at ["crews", "0", "riders"] (jsonBody r4) `shouldBe` Just (toJSONList ["walter"])
      code <$> change w [("op", "crew-remove"), ("crew", cid), ("rider", "jeff")] `shouldReturn` 400
      r5 <- change w [("op", "crew-delete"), ("crew", cid)]
      at ["crews", "0"] (jsonBody r5) `shouldBe` Nothing
      gone <- signedPost w secretA "/app/crews" []
      at ["crews", "0", "virtual"] (jsonBody gone) `shouldBe` Just (String "registered")
      code <$> change w [("op", "crew-delete"), ("crew", cid)] `shouldReturn` 400
      sent <- sentMessages w
      [at ["crew_name"] (toJSON m) | m@(AdminMsg {}) <- sent, at ["op"] (toJSON m) == Just (String "crew-delete")]
        `shouldBe` [Just (String "Kihei")]

  describe "the bot's hello" do
    it "hears again of open claims, uploads and exports" do
      w <- newWorld
      _ <- signedPost w secretA "/app/events" [("events", toJSONList []), ("claim", "walter")]
      link w secretB
      _ <- signedPost w secretB "/app/uploads" upload
      _ <- signedPost w secretB "/app/exports" []
      earlier <- length <$> sentMessages w
      bot w "hello" []
      map apiKind . drop earlier <$> sentMessages w `shouldReturn` ["device", "upload", "export", "result"]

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

    it "tries a failed upload again when a person asks" do
      w <- newWorld
      link w secretA
      _ <- signedPost w secretA "/app/uploads" upload
      -- one that failed before the schedule was in, or the file is at fault:
      -- either way no try is coming
      bot w "upload" ["upload" .= uploadId, "state" .= ("failed" :: Text), "report" .= object ["why" .= ("no such foil" :: Text), "final" .= True]]
      code <$> authPost w "/backend/uploads/retry?id=nope" `shouldReturn` 400
      r <- authPost w "/backend/uploads/retry"
      (code r, at ["uploads", "0", "state"] (jsonBody r)) `shouldBe` (200, Just (String "queued"))
      sent <- sentMessages w
      last [(u.state, u.tries) | Changed _ (UploadChanged u) <- sent] `shouldBe` (Queued, 2)
      bot w "upload" ["upload" .= uploadId, "state" .= ("importing" :: Text)]
      bot w "upload" ["upload" .= uploadId, "state" .= ("done" :: Text), "report" .= object ["run" .= ("r1" :: Text)]]
      code <$> authPost w "/backend/uploads/retry" `shouldReturn` 400  -- nothing failed left

    it "serves an upload's GPX to the bot" do
      w <- newWorld
      link w secretA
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
    epochN :: Double -> Scientific
    epochN dt = realToFrac (utcTimeToPOSIXSeconds t0) + realToFrac dt
    epoch = Number . epochN
    workout = object
      [ "id" .= ("W-0000001" :: Text), "start" .= ("2026-12-01T08:00:00-10:00" :: Text), "end" .= ("2026-12-01T09:00:00-10:00" :: Text)
      , "extras" .= object ["effort" .= (7 :: Int), "nonsense" .= True, "zones" .= [object ["upper" .= (120 :: Int), "seconds" .= (300 :: Int)]]] ]
    diagExtras = object
      [ "activity" .= ("paddle" :: Text), "events" .= [object ["t" .= (1796140800 :: Int), "type" .= ("pause" :: Text)]]
      , "hr_gaps" .= [[1796140900 :: Int, 1796141000]] ]
    withExtras x = object
      [ "id" .= ("W-0000003" :: Text), "start" .= ("2026-12-01T08:00:00-10:00" :: Text), "end" .= ("2026-12-01T09:00:00-10:00" :: Text)
      , "extras" .= x ]
    deviceText s' = case deviceFor s' of Device h -> h
    upload = [("id", String uploadId), ("name", "r.gpx"), ("foil", "f"), ("gpx", String gpx)]
    only = backendOnly :: Middleware
    authPost w path = rawPost w [("Authorization", "Bearer sekrit")] path ""
    nextChunk ref = atomicModifyIORef' ref \case [] -> ([], ""); c : cs -> (cs, c)
    toJSONList :: [Value] -> Value
    toJSONList = Array . foldr (\x v -> pure x <> v) mempty
