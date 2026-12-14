-- | A device's state, read from the store.
module Store.State
  ( stateOf
  ) where

import           API.Exports   (ExportView (..))
import           API.State
import           API.Types     (Device)
import           API.Units     (timestamp)
import           Data.Time     (UTCTime)
import           Store.Db      (Conn)
import           Store.Events  (account, mine, riderOf)
import           Store.Exports (latestExport)
import           Store.Uploads (uploadsOf)

stateOf :: Conn -> Device -> UTCTime -> IO DeviceState
stateOf c who now = do
  rider <- riderOf c who
  DeviceState
    <$> account c who
    <*> mine c who now
    <*> uploadsOf c who rider recentUploads
    <*> (fmap (ExportView (timestamp now)) <$> maybe (pure Nothing) (latestExport c) rider)
