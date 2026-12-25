-- | The run_checks table ("API.RunChecks"): what the phones computed of
-- their runs, for the dwp database's sync ("Store.Dump").
module Store.RunChecks
  ( storeChecks
  ) where

import           API.Check
import           API.RunChecks
import           API.Types            (Device, Rider (..))
import           API.Units            (Timestamp)
import           Data.Aeson           (Value (..))
import qualified Data.Aeson           as A
import qualified Data.ByteString.Lazy as LBS
import           Data.Maybe           (catMaybes)
import           Data.Text            (Text)
import qualified Data.Text.Encoding   as TE
import           Store.Db
import           Store.Events         (riderOf)

-- | Keep a device's checks as its rider's: one per upload, device, rules
-- version and build, so a resend changes nothing. Answers the uploads the
-- phone can forget (dwp #200): those kept, and those that are another
-- rider's, which never will be. A check of an upload not here yet is
-- answered later, once it is, and an unlinked device's are all kept on
-- the phone until it's linked. A check is stored under the upload's own
-- id, as app_uploads has it, whatever case the phone sent.
storeChecks :: Conn -> Device -> [CheckReq] -> Timestamp -> IO (Check [Text])
storeChecks c who cs now = riderOf c who >>= \case
  Nothing -> pure (Right [])
  Just rider -> Right . catMaybes <$> traverse (store rider) cs
  where
    store rider x = queryOne c "SELECT id, rider FROM uploads WHERE lower(id) = ?" [toField x.upload] >>= \case
      Nothing -> pure Nothing
      Just u
        | Rider (col "rider" u) /= rider -> pure (Just x.upload)
        | otherwise -> Just x.upload <$ execute c
            "INSERT OR IGNORE INTO run_checks(upload, rider, device, rules, app, stats, received)\
            \ VALUES (?, ?, ?, ?, ?, ?, ?)"
            [ toField (col "id" u :: Text), toField rider, toField who, toField x.rules, toField x.app
            , toField (TE.decodeUtf8 (LBS.toStrict (A.encode (Object x.stats)))), toField now ]
