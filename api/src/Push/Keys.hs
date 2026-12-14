-- | The push services' private keys, from PEM: the APNs .p8 (EC P-256)
-- and the private_key of the Firebase service account (RSA).
module Push.Keys
  ( readEcKey
  , readRsaKey
  ) where

import qualified Crypto.PubKey.ECC.ECDSA as ECDSA
import           Crypto.PubKey.ECC.Types (CurveName (..), getCurveByName)
import qualified Crypto.PubKey.RSA       as RSA
import           Data.ByteString         (ByteString)
import           Data.X509               (PrivKey (..), PrivKeyEC (..))
import           Data.X509.Memory        (readKeyFileFromMemory)

readEcKey :: ByteString -> Either String ECDSA.PrivateKey
readEcKey pem = case readKeyFileFromMemory pem of
  [PrivKeyEC (PrivKeyEC_Named SEC_p256r1 d)] -> Right (ECDSA.PrivateKey (getCurveByName SEC_p256r1) d)
  _ -> Left "not one EC P-256 private key"

readRsaKey :: ByteString -> Either String RSA.PrivateKey
readRsaKey pem = case readKeyFileFromMemory pem of
  [PrivKeyRSA k] -> Right k
  _              -> Left "not one RSA private key"
