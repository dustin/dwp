-- | A copy of the whole log, for its backup (dwp #180): pitrick's
-- half-hourly job fetches one over the tailnet (GET /backend/snapshot) and
-- keeps it on S3, so the log has a copy that isn't the database's sync,
-- with no credentials of its own on aws1.
module Store.Snapshot
  ( snapshot
  ) where

import           Control.Exception (bracket_)
import           Control.Monad     (when)
import           Data.ByteString   (ByteString)
import qualified Data.ByteString   as BS
import qualified Data.Text         as T
import           Database.SQLite3  (SQLData (..))
import           Store.Db
import           System.Directory  (doesFileExist, getTemporaryDirectory, removeFile)

-- | The log as one consistent SQLite file (VACUUM INTO, outside any
-- transaction). The caller holds the connection, so one runs at a time.
snapshot :: Conn -> IO ByteString
snapshot c = do
  path <- (<> "/dwp-api-snapshot.sqlite") <$> getTemporaryDirectory
  bracket_ (clear path) (clear path) do
    execute c "VACUUM INTO ?" [SQLText (T.pack path)]
    BS.readFile path
  where
    clear p = doesFileExist p >>= \e -> when e (removeFile p)
