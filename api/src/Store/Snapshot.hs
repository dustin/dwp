-- | A copy of the whole log, for its backup (dwp #180): pitrick's
-- half-hourly job fetches one over the tailnet (GET /backend/snapshot) and
-- keeps it on S3, so the log has a copy that isn't the database's sync,
-- with no credentials of its own on aws1.
module Store.Snapshot
  ( snapshot
  ) where

import           Control.Exception    (onException)
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text            as T
import           Database.SQLite3     (SQLData (..))
import           Store.Db
import           System.Directory     (getTemporaryDirectory, removeFile)
import           System.IO            (hClose, openBinaryTempFile)

-- | The log as one consistent SQLite file (VACUUM INTO, outside any
-- transaction), made on a connection of its own so live batches and app
-- calls go on meanwhile, and read lazily so it's sent as it's read, never
-- held whole (dwp #198). The file is gone from the directory before the
-- first byte goes; the open handle keeps it readable until the end.
snapshot :: Db -> IO LBS.ByteString
snapshot db = do
  dir <- getTemporaryDirectory
  -- VACUUM INTO takes an empty file, and a name of its own lets two run at once
  (path, h) <- openBinaryTempFile dir "dwp-api-snapshot.sqlite"
  hClose h
  (`onException` removeFile path) do
    alongside db \c -> execute c "VACUUM INTO ?" [SQLText (T.pack path)]
    bytes <- LBS.readFile path
    bytes <$ removeFile path
