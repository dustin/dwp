-- | What the conditions services on aws1 keep for the dwp database (dwp
-- #182, #184): each run rating round, each change of the surf alerts and
-- each swell forecast, as they made it. They send with POST
-- /backend/records and hold a record until it's acked; the sync copies the
-- table ("Store.Dump"), and a record goes from here a month after it came,
-- once the dwp database has it.
module Store.Records
  ( addRecords
  , recordsKeep
  ) where

import           API.Units            (Timestamp, later)
import qualified Data.Aeson           as A
import qualified Data.ByteString.Lazy as LBS
import           Data.Text            (Text)
import qualified Data.Text.Encoding   as TE
import           Data.Time            (NominalDiffTime, nominalDay)
import           Store.Db
import           Store.Dump           (syncedBefore)

-- | How long a record stays once the dwp database has it.
recordsKeep :: NominalDiffTime
recordsKeep = 30 * nominalDay

-- | Store each (kind, stamp, body) not already here (a resend finds the
-- first), and forget what's old and synced: how many were new.
addRecords :: Conn -> [(Text, Text, A.Value)] -> Timestamp -> IO Int
addRecords c records now = do
  new <- sum <$> traverse insert records
  execute c ("DELETE FROM records WHERE received < ? AND received < " <> syncedBefore ["records"])
    [toField (later (negate recordsKeep) now)]
  pure new
  where
    insert (kind, stamp, body) = do
      execute c "INSERT OR IGNORE INTO records(kind, stamp, received, body) VALUES (?, ?, ?, ?)"
        [toField kind, toField stamp, toField now, toField (TE.decodeUtf8 (LBS.toStrict (A.encode body)))]
      changes c
