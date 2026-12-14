-- | Signed device calls (live/API.md, /app): the body holds the device's
-- Ed25519 public key (@key@, base64) and the @X-Signature@ header is the
-- signature of the exact body bytes. No sign-in: a device is known by
-- 'deviceOf' its key.
module API.Signed
  ( deviceOf
  , verifySigned
  , signBody
  ) where

import           API.Types              (Device (..), Refusal (..))
import           Crypto.Error           (maybeCryptoError)
import           Crypto.Hash            (SHA256 (..), hashWith)
import qualified Crypto.PubKey.Ed25519  as Ed
import qualified Data.Aeson             as A
import qualified Data.Aeson.Types       as A
import qualified Data.ByteArray         as BA
import           Data.ByteString        (ByteString)
import qualified Data.ByteString.Base64 as B64
import           Data.Text              (Text)
import qualified Data.Text              as T
import qualified Data.Text.Encoding     as TE

-- | sha256 of the raw 32-byte key, hex, first 32 digits.
deviceOf :: ByteString -> Device
deviceOf raw = Device (T.take 32 (T.pack (show (hashWith SHA256 raw))))

-- | The signer of a body, and the body as a JSON object, once its
-- signature checks out. @shape@ is the refusal for a body that isn't an
-- object with a base64 key (each route words it as the Python one did).
verifySigned :: Text -> ByteString -> Maybe ByteString -> Either Refusal (Device, A.Object)
verifySigned shape body sigHeader = do
  (o, keyText) <- maybe (Left (Refusal shape)) Right do
    o <- A.decodeStrict body
    (o,) <$> A.parseMaybe (A..: "key") o
  raw <- either (const (Left (Refusal shape))) Right (B64.decode (TE.encodeUtf8 keyText))
  pk <- maybe (Left badKey) Right (maybeCryptoError (Ed.publicKey raw))
  sig <- maybe (Left badSig) Right (sigHeader >>= either (const Nothing) Just . B64.decode >>= maybeCryptoError . Ed.signature)
  if Ed.verify pk body sig then Right (deviceOf raw, o) else Left badSig
  where
    badKey = Refusal "key must be a 32-byte Ed25519 public key"
    badSig = Refusal "bad signature"

-- | The @X-Signature@ for a body, for tests and tools: (public key base64,
-- signature base64) from a 32-byte secret.
signBody :: ByteString -> ByteString -> Maybe (ByteString, ByteString)
signBody secret body = signWith <$> maybeCryptoError (Ed.secretKey secret)
  where
    signWith sk = (B64.encode (BA.convert pk), B64.encode (BA.convert (Ed.sign sk pk body)))
      where
        pk = Ed.toPublic sk
