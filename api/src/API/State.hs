-- | A device's whole view of itself, on every signed
-- /app reply, so the apps never ask for it separately:
-- @{account, mine, uploads, export, edits, admin}@.
module API.State
  ( DeviceState (..)
  , recentUploads
  ) where

import           API.DisplayUnits (DisplayUnits)
import           API.Edits   (EditView)
import           API.Events  (Account, Mine)
import           API.Exports (ExportView)
import           API.Uploads (UploadRow, UploadView (..))
import           Data.Aeson  (ToJSON (..), object, (.=))

-- | @account@ is @{}@ for a device that never claimed a name; @uploads@ are
-- the device's own and, linked, its rider's latest; @export@ the rider's
-- latest data export; @edits@ the rider's latest edits and how each went
-- (dwp #175); @units@ the units its person reads numbers in (dwp #255),
-- and @units_set@ whether they made that setting or it's the defaults (#258).
data DeviceState = DeviceState
  { account :: Maybe Account
  , mine    :: [Mine]
  , uploads :: [UploadRow]
  , export  :: Maybe ExportView
  , edits   :: [EditView]
  , admin   :: Bool -- ^ linked to an admin rider: the app shows its admin controls
  , units   :: DisplayUnits
  , unitsSet :: Bool -- ^ the person made a setting (dwp #258): not just the defaults for having none
  }

instance ToJSON DeviceState where
  toJSON s = object
    [ "account" .= maybe (object []) toJSON s.account
    , "mine" .= s.mine
    , "uploads" .= map UploadView s.uploads
    , "export" .= s.export
    , "edits" .= s.edits
    , "admin" .= s.admin
    , "units" .= s.units
    , "units_set" .= s.unitsSet ]

-- | How many uploads the state carries.
recentUploads :: Int
recentUploads = 10
