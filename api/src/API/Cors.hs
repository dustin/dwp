-- | CORS for @/app@ (dwp #97): a rider's site (@https://<rider>.downwind.pro@)
-- signs in as a device of its own and calls @/app@ from the browser, so those
-- origins may send the signed POST, with its @X-Signature@ header. Nothing
-- else changes: every call is still signed, and no cookie means anything.
-- @/public@ answers any origin itself.
module API.Cors
  ( cors
  , allowedOrigin
  ) where

import           Data.ByteString       (ByteString)
import qualified Data.ByteString       as BS
import qualified Data.ByteString.Char8 as BC
import           Data.Char             (isAsciiLower, isDigit)
import           Network.HTTP.Types    (Header, methodOptions, status204)
import qualified Network.Wai           as Wai

-- | Answer a rider site's preflight for @/app@ here, and let its calls'
-- replies (refusals included) be read there.
cors :: Wai.Middleware
cors next req respond
  | "/app/" `BS.isPrefixOf` Wai.rawPathInfo req
  , Just origin <- lookup "Origin" (Wai.requestHeaders req)
  , allowedOrigin origin =
      if Wai.requestMethod req == methodOptions
        then respond (Wai.responseLBS status204 (allow origin <> preflight) "")
        else next req (respond . Wai.mapResponseHeaders (<> allow origin))
  | otherwise = next req respond
  where
    allow :: ByteString -> [Header]
    allow origin = [("Access-Control-Allow-Origin", origin), ("Vary", "Origin")]
    preflight =
      [ ("Access-Control-Allow-Methods", "POST")
      , ("Access-Control-Allow-Headers", "Content-Type, X-Signature")
      , ("Access-Control-Max-Age", "86400") ]

-- | @https://<one label>.downwind.pro@, where the label is a rider site's
-- (lower case letters, digits and @-@). Not the hub: it doesn't sign in yet.
allowedOrigin :: ByteString -> Bool
allowedOrigin origin = maybe False label (BS.stripPrefix "https://" origin >>= BS.stripSuffix ".downwind.pro")
  where
    label l = not (BS.null l) && BC.all (\c -> isAsciiLower c || isDigit c || c == '-') l
