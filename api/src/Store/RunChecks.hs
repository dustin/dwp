-- | The run_checks table ("API.RunChecks"): what the phones computed of
-- their runs, for the dwp database's sync ("Store.Dump").
module Store.RunChecks
  ( storeChecks
  ) where

import           API.Check
import           API.RunChecks
import           API.Types            (Device)
import           API.Units            (Timestamp)
import           Data.Aeson           (Value (..))
import qualified Data.Aeson           as A
import qualified Data.ByteString.Lazy as LBS
import           Data.Foldable        (for_)
import           Data.Text            (Text)
import qualified Data.Text.Encoding   as TE
import           Store.Db
import           Store.Events         (riderOf)

-- | Keep a device's checks as its rider's: one per upload, device, rules
-- version and build, so a resend changes nothing. Answers every upload
-- sent, so the phone can forget them. Only a linked device sends them.
storeChecks :: Conn -> Device -> [CheckReq] -> Timestamp -> IO (Check [Text])
storeChecks c who cs now = riderOf c who >>= \case
  Nothing -> pure (refuse "this device isn't linked to a rider yet")
  Just rider -> do
    for_ cs \x -> execute c
      "INSERT OR IGNORE INTO run_checks(upload, rider, device, rules, app, stats, received)\
      \ VALUES (?, ?, ?, ?, ?, ?, ?)"
      [ toField x.upload, toField rider, toField who, toField x.rules, toField x.app
      , toField (TE.decodeUtf8 (LBS.toStrict (A.encode (Object x.stats)))), toField now ]
    pure (Right (map (.upload) cs))
