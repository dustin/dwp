-- | The signed calls' rate limit, as live/dwp-api's Limiter: 60 POSTs a
-- minute to /app from one address (X-Real-IP, from haproxy), plenty for an
-- outbox flush. Over it, 429 @{"error": "slow down"}@. Also where a signed
-- call's address is named, for keeping with what it asked ('peer').
module API.Limit
  ( Limiter
  , newLimiter
  , rateLimit
  , admit
  , perMinute
  , peer
  ) where

import           Control.Concurrent.STM (TVar, atomically, newTVarIO, stateTVar)
import           Data.Aeson             (encode, object, (.=))
import           Data.ByteString        (ByteString)
import qualified Data.ByteString        as BS
import qualified Data.ByteString.Char8  as BC
import           Data.Map.Strict        (Map)
import qualified Data.Map.Strict        as M
import           Data.Maybe             (fromMaybe)
import           Data.Text              (Text)
import           GHC.Clock              (getMonotonicTime)
import           Network.HTTP.Types     (hContentType, methodPost, status429)
import qualified Network.Wai            as Wai

-- | Where a signed call came from: haproxy's X-Real-IP, or the peer's
-- address without its port (@1.2.3.4:5678@, @[::1]:5678@).
peer :: Wai.Request -> ByteString
peer req = fromMaybe host (lookup "X-Real-IP" (Wai.requestHeaders req))
  where
    host = BC.dropWhileEnd (== ':') (BC.dropWhileEnd (/= ':') (BC.pack (show (Wai.remoteHost req))))

-- | Each address's calls in the last minute (monotonic seconds).
newtype Limiter = Limiter (TVar (Map ByteString [Double]))

newLimiter :: IO Limiter
newLimiter = Limiter <$> newTVarIO M.empty

perMinute :: Int
perMinute = 60

-- | A call from @addr@ at @t@: whether it's allowed, and the calls kept.
-- Addresses quiet for a minute are forgotten.
admit :: Double -> ByteString -> Map ByteString [Double] -> (Bool, Map ByteString [Double])
admit t addr hits = (length recent <= perMinute, M.insert addr recent (M.filter (any fresh) hits))
  where
    fresh h = t - h < 60
    recent = t : filter fresh (M.findWithDefault [] addr hits)

rateLimit :: Limiter -> Wai.Middleware
rateLimit (Limiter v) next req respond
  | Wai.requestMethod req == methodPost && "/app/" `BS.isPrefixOf` Wai.rawPathInfo req = do
      t <- getMonotonicTime
      atomically (stateTVar v (admit t addr)) >>= \case
        True -> next req respond
        False -> respond (Wai.responseLBS status429 [(hContentType, "application/json")] (encode (object ["error" .= ("slow down" :: Text)])))
  | otherwise = next req respond
  where
    addr = peer req
