-- | One HTTPS POST over HTTP/2 (http2-tls), as APNs requires; FCM and
-- Google's token endpoint take it too. A connection per call: the sender
-- sends a few at a time.
module Push.Http
  ( post
  ) where

import           API.Handler              (readCapped)
import           Control.Exception        (throwIO)
import           Data.ByteString          (ByteString)
import           Data.ByteString.Builder  (lazyByteString)
import qualified Data.ByteString.Lazy     as LBS
import           Data.Maybe               (fromMaybe)
import           Network.HTTP.Types       (HeaderName, methodPost, statusCode)
import           Network.HTTP2.Client     (Client, getResponseBodyChunk,
                                           requestBuilder, responseStatus)
import           Network.HTTP2.TLS.Client (defaultSettings, run,
                                           settingsTimeout)
import           System.Timeout           (timeout)

-- | POST to https://host/path: the status, and the reply (at most 64 KiB).
-- Ten seconds in all, as the Python sender's.
post :: String -> ByteString -> [(HeaderName, ByteString)] -> LBS.ByteString -> IO (Int, ByteString)
post host path headers body =
  timeout 10_000_000 (run defaultSettings {settingsTimeout = 10} host 443 client)
    >>= maybe (throwIO (userError ("timed out: " <> host))) pure
  where
    client :: Client (Int, ByteString)
    client send _ = send (requestBuilder methodPost path headers (lazyByteString body)) \rsp -> do
      reply <- readCapped (64 * 1024) (getResponseBodyChunk rsp)
      pure (maybe 0 statusCode (responseStatus rsp), fromMaybe "" reply)
