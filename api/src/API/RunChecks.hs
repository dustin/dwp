-- | What a phone computed of a run before the server had it (dwp #195):
-- the stats LocalRun worked out from the upload's GPX with
-- runs/run-rules.json. The dwp database sets them beside what the import
-- computed of the same run, so the phones' numbers can be trusted once
-- they agree on real runs, not only on the corpus. The phone sends each
-- once per rules version and build, and again until it's acked.
module API.RunChecks
  ( CheckReq (..)
  , parseChecks
  , maxBody
  , maxBatch
  ) where

import           API.Check
import           Data.Aeson           (Object, Value (..))
import qualified Data.Aeson           as A
import qualified Data.ByteString.Lazy as LBS
import           Data.Char            (isControl, isHexDigit)
import           Data.Text            (Text)
import qualified Data.Text            as T

maxBody, maxBatch :: Int
maxBody = 128 * 1024
maxBatch = 50

-- | A run's stats as one phone build worked them out with one rules version.
data CheckReq = CheckReq
  { upload :: Text -- ^ the upload's id, lower case
  , rules :: Int -- ^ run-rules.json's version
  , app :: Text -- ^ the build, "iphone/1.0.123"
  , stats :: Object -- ^ as LocalRun has them, keyed as runs.json
  }
  deriving stock (Eq, Show)

-- | A signed @POST /app/run-checks@ body's checks.
parseChecks :: Object -> Check [CheckReq]
parseChecks o = do
  cs <- orRefuse ("checks is a list of 1 to " <> T.pack (show maxBatch) <> " checks")
    (field "checks" o >>= asList >>= keep (\l -> not (null l) && length l <= maxBatch))
  traverse checkOf cs

checkOf :: Value -> Check CheckReq
checkOf v = do
  c <- orRefuse "each check is an object" (asObject v)
  u <- orRefuse "upload is the upload's id" (field "upload" c >>= asText >>= keep uuidShaped)
  r <- orRefuse "rules is run-rules.json's version" (field "rules" c >>= asInt >>= keep (>= 1))
  a <- orRefuse "app is the build" (field "app" c >>= asText >>= keep appShaped)
  s <- orRefuse "stats is an object of at most 4 kB" (field "stats" c >>= asObject >>= keep small)
  pure CheckReq {upload = T.toLower u, rules = r, app = a, stats = s}
  where
    uuidShaped t = T.length t == 36 && T.all (\ch -> isHexDigit ch || ch == '-') t
    appShaped t = not (T.null t) && T.length t <= 80 && not (T.any isControl t)
    small s = LBS.length (A.encode s) <= 4096
