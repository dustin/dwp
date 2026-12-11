-- | Signed device calls (live/API.md, /app): the body holds the device's
-- Ed25519 public key (@key@, base64) and the @X-Signature@ header is the
-- signature of the exact body bytes. No sign-in: a device is known by
-- 'personOf' its key.
module API.Signed
  ( personOf
  , verifySigned
  , signBody
  ) where

import API.Types (Person (..), Refusal (..))
import Crypto.Error (CryptoFailable (..))
import Crypto.Hash (SHA256 (..), hashWith)
import Crypto.PubKey.Ed25519 qualified as Ed
import Data.Aeson qualified as A
import Data.Aeson.Types qualified as A
import Data.ByteArray qualified as BA
import Data.ByteString (ByteString)
import Data.ByteString.Base64 qualified as B64
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE

-- | sha256 of the raw 32-byte key, hex, first 32 digits.
personOf :: ByteString -> Person
personOf raw = Person (T.take 32 (T.pack (show (hashWith SHA256 raw))))

-- | The signer of a body, once its signature checks out.
verifySigned :: ByteString -> Maybe ByteString -> Either Refusal Person
verifySigned body sigHeader = do
  keyText <- maybe (Left (Refusal "body must be a JSON object with the device's key")) Right do
    o <- A.decodeStrict body
    A.parseMaybe (A..: "key") o
  raw <- either (const (Left (Refusal "key must be a 32-byte Ed25519 public key"))) Right
    (B64.decode (TE.encodeUtf8 keyText))
  pk <- case Ed.publicKey raw of
    CryptoPassed pk -> Right pk
    CryptoFailed _ -> Left (Refusal "key must be a 32-byte Ed25519 public key")
  sig <- case B64.decode <$> sigHeader of
    Just (Right s) | CryptoPassed sig <- Ed.signature s -> Right sig
    _ -> Left (Refusal "bad signature")
  if Ed.verify pk body sig then Right (personOf raw) else Left (Refusal "bad signature")

-- | The @X-Signature@ for a body, for tests and tools: (public key base64,
-- signature base64) from a 32-byte secret.
signBody :: ByteString -> ByteString -> Maybe (ByteString, ByteString)
signBody secret body = case Ed.secretKey secret of
  CryptoPassed sk ->
    let pk = Ed.toPublic sk
     in Just (B64.encode (BA.convert pk), B64.encode (BA.convert (Ed.sign sk pk body)))
  CryptoFailed _ -> Nothing
