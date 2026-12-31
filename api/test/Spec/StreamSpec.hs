-- | The public listener's plumbing: the live stream, the rate limit, and a
-- known path asked with the wrong method.
module Spec.StreamSpec (spec) where

import           API.Limit             (admit, perMinute)
import           API.Stream            (StreamLimits (..), liveStream,
                                        newStreams, streamLimits)
import           Data.Aeson            (Value (..), object, toJSONList, (.=))
import qualified Data.Aeson            as A
import qualified Data.ByteString       as BS
import qualified Data.ByteString.Lazy  as LBS
import qualified Data.Map.Strict       as M
import           Data.Text             (Text)
import           Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import           Network.HTTP.Types    (statusCode)
import           Network.Wai.Test      (SResponse, simpleBody, simpleHeaders,
                                        simpleStatus)
import           Spec.World
import           Test.Hspec

spec :: Spec
spec = do
  describe "/public/live/stream" do
    it "sends the retry, then a snapshot of every batch so far" do
      w <- newWorld
      _ <- signedPost w secretA "/app/live"
        [ ("session", "s1-00000000"), ("started", "2026-12-01T09:50:00-10:00")
        , ("points", toJSONList [object ["t" .= (t - 60), "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)]]) ]
      r <- get w "/public/live/stream?riders=quiet-mahi-590"
      code r `shouldBe` 200
      lookup "Content-Type" (simpleHeaders r) `shouldBe` Just "text/event-stream"
      lookup "Access-Control-Allow-Origin" (simpleHeaders r) `shouldBe` Just "*"
      (retry, snap) <- pure (events (LBS.toStrict (simpleBody r)))
      retry `shouldBe` "retry: 3000\n\n"
      (at ["seq"] =<< snap) `shouldBe` Just (Number 1)
      (at ["riders", "0", "rider"] =<< snap) `shouldBe` Just (String "quiet-mahi-590")

    it "says it's busy when the streams are all taken" do
      w <- newWorld
      full <- newStreams streamLimits {most = 0}
      r <- getOn (liveStream full (runIn w) w.application) "/public/live/stream"
      (code r, jsonBody r) `shouldBe` (503, object ["error" .= ("busy, poll instead" :: Text)])

  it "refuses a known path with another method" do
    w <- newWorld
    r <- get w "/app/events"
    (code r, jsonBody r) `shouldBe` (405, object ["error" .= ("method" :: Text)])
    r2 <- rawPost w [] "/public/live" "{}"
    code r2 `shouldBe` 405
    code <$> get w "/nowhere" `shouldReturn` 404

  describe "the rate limit" do
    it "allows 60 calls a minute from an address" do
      w <- newWorld
      rs <- mapM (const (rawPost w [("X-Real-IP", "10.0.0.1")] "/app/events" "")) [1 .. perMinute + 1]
      map code rs `shouldBe` replicate perMinute 413 <> [429]
      jsonBody (last rs) `shouldBe` object ["error" .= ("slow down" :: Text)]
      code <$> rawPost w [("X-Real-IP", "10.0.0.2")] "/app/events" "" `shouldReturn` 413
      code <$> get w "/public/health" `shouldReturn` 200

    it "forgets calls a minute old, and quiet addresses" do
      fst (admit 30 "a" hits) `shouldBe` False
      ok `shouldBe` True
      M.keys later `shouldBe` ["a", "b"]
      M.keys (snd (admit 200 "b" later)) `shouldBe` ["b"]
  where
    t = realToFrac (utcTimeToPOSIXSeconds t0) :: Double
    -- a call from "a" each second for a minute, then one from "b"
    hits = foldl (\m i -> snd (admit i "a" m)) M.empty (map fromIntegral [1 .. perMinute])
    (ok, later) = admit 62 "b" hits

-- | The stream's opening (the retry) and its one message, decoded.
events :: BS.ByteString -> (BS.ByteString, Maybe Value)
events body = (retry, A.decodeStrict =<< (BS.stripPrefix "data: " rest >>= BS.stripSuffix "\n\n"))
  where
    (retry, rest) = BS.breakSubstring "data: " body

code :: SResponse -> Int
code = statusCode . simpleStatus
