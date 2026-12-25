-- | Who's an admin, and what admins did ("API.Admin").
module Store.Admin
  ( isAdmin
  , admins
  , setAdmin
  , logAdmin
  ) where

import           API.Admin            (AdminRow (..))
import           API.Check            (Check, refuse)
import           API.Types            (Device, Rider (..))
import           API.Units            (Timestamp)
import           Data.Aeson           (Value, encode)
import           Data.Maybe           (isJust)
import           Data.Text            (Text)
import qualified Data.Text.Encoding   as TE
import qualified Data.ByteString.Lazy as LBS
import           Store.Db

-- | Whether the device is linked to an admin rider.
isAdmin :: Conn -> Device -> IO Bool
isAdmin c who = isJust <$> queryOne c
  "SELECT 1 FROM devices d JOIN admins a ON a.rider = d.rider WHERE d.device = ?" [toField who]

-- | Every admin, by name.
admins :: Conn -> IO [AdminRow]
admins c = map row <$> query c "SELECT rider, added_by, added_at FROM admins ORDER BY rider" []
  where
    row r = AdminRow {rider = col "rider" r, addedBy = col "added_by" r, addedAt = col "added_at" r}

-- | Make a rider an admin (True) or not, as @by@ says. Only a rider with a
-- linked device can be one: that's who can use the app, and it keeps a
-- typo from making an admin of nobody.
setAdmin :: Conn -> Rider -> Bool -> Text -> Timestamp -> IO (Check ())
setAdmin c rider on by at
  | on = do
      known <- isJust <$> queryOne c "SELECT 1 FROM devices WHERE rider = ?" [toField rider]
      if not known
        then pure (refuse (name <> " has no linked device"))
        else Right () <$ execute c "INSERT OR IGNORE INTO admins(rider, added_by, added_at) VALUES (?, ?, ?)"
          [toField rider, toField by, toField at]
  | otherwise = Right () <$ execute c "DELETE FROM admins WHERE rider = ?" [toField rider]
  where
    Rider name = rider

-- | One admin change, as it was asked for: who (a rider, or the bot's
-- sender), from which device (none from the bot), the op and its fields,
-- and how it went (Nothing: done; else why not).
logAdmin :: Conn -> Text -> Maybe Device -> Text -> Value -> Maybe Text -> Timestamp -> IO ()
logAdmin c by device op args why at = execute c
  "INSERT INTO admin_log(at, by, device, op, args, refused) VALUES (?, ?, ?, ?, ?, ?)"
  [toField at, toField by, toField device, toField op, toField (TE.decodeUtf8 (LBS.toStrict (encode args))), toField why]
