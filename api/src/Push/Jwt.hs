-- | The signed tokens the push services take (RFC 7519, compact form):
-- ES256 for APNs (the .p8 key), RS256 for the Google service account
-- whose assertion buys an FCM access token.
module Push.Jwt
  ( es256
  , rs256
  ) where

import           Crypto.Hash.Algorithms     (SHA256 (..))
import           Crypto.Number.Serialize    (i2ospOf_)
import qualified Crypto.PubKey.ECC.ECDSA    as ECDSA
import qualified Crypto.PubKey.RSA          as RSA
import qualified Crypto.PubKey.RSA.PKCS15   as PKCS15
import           Data.Aeson                 (Value, encode)
import           Data.ByteString            (ByteString)
import qualified Data.ByteString            as BS
import qualified Data.ByteString.Base64.URL as B64
import qualified Data.ByteString.Lazy       as LBS
import           Data.Text                  (Text)
import qualified Data.Text.Encoding         as TE

-- | Header and claims, signed with ECDSA P-256: the signature is r and s,
-- 32 bytes each, not DER.
es256 :: ECDSA.PrivateKey -> Value -> Value -> IO Text
es256 key header claims = do
  sig <- ECDSA.sign key SHA256 input
  pure (compact input (i2ospOf_ 32 (ECDSA.sign_r sig) <> i2ospOf_ 32 (ECDSA.sign_s sig)))
  where
    input = signingInput header claims

-- | Header and claims, signed with RSA PKCS#1 v1.5.
rs256 :: RSA.PrivateKey -> Value -> Value -> IO (Either String Text)
rs256 key header claims =
  either (Left . show) (Right . compact input) <$> PKCS15.signSafer (Just SHA256) key input
  where
    input = signingInput header claims

signingInput :: Value -> Value -> ByteString
signingInput header claims = part (LBS.toStrict (encode header)) <> "." <> part (LBS.toStrict (encode claims))

compact :: ByteString -> ByteString -> Text
compact input sig = TE.decodeUtf8 (input <> "." <> part sig)

part :: ByteString -> ByteString
part = BS.dropWhileEnd (== 61) . B64.encode
