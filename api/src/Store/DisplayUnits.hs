-- | Whose display units a device reads and writes ("API.DisplayUnits"):
-- its rider's, once it's linked, so all of a person's devices agree; until
-- then its group's, kept on the phone that vouched for it (or on itself).
-- A rider with no setting yet reads the one their device made before it
-- was linked.
module Store.DisplayUnits
  ( unitsOf
  , unitsSet
  , setUnits
  ) where

import           API.DisplayUnits (DisplayUnits, decodeUnits, defaults, encodeUnits)
import           API.Types        (Device (..), Rider (..))
import           API.Units        (Timestamp)
import           Data.Maybe       (catMaybes, fromMaybe, isJust, listToMaybe)
import           Data.Text        (Text)
import           Store.Db

-- | Where a device's setting lives: (kind, owner), "rider" or "device".
data Owner = Owner Text Text

-- | The device's rider, and the head of its group: the phone that vouched
-- for it, or itself.
whoseIs :: Conn -> Device -> IO (Maybe Rider, Device)
whoseIs c who = do
  p <- queryOne c "SELECT rider, vouched_by FROM devices WHERE device = ?" [toField who]
  pure (Rider <$> (p >>= col "rider"), fromMaybe who (Device <$> (p >>= col "vouched_by")))

deviceOwner :: Device -> Owner
deviceOwner (Device d) = Owner "device" d

riderOwner :: Rider -> Owner
riderOwner (Rider r) = Owner "rider" r

stored :: Conn -> Owner -> IO (Maybe DisplayUnits)
stored c (Owner kind owner) =
  fmap (decodeUnits . col "units") <$> queryOne c
    "SELECT units FROM display_units WHERE kind = ? AND owner = ?" [toField kind, toField owner]

-- | The units the device shows: its rider's, else its own or its group's
-- (set before it was linked), else the defaults.
unitsOf :: Conn -> Device -> IO DisplayUnits
unitsOf c who = fromMaybe defaults <$> kept c who

-- | Whether the device's person has a setting of their own (dwp #258): the
-- defaults they picked read the same as none, and only none may be
-- replaced by a choice a browser made before it was signed in.
unitsSet :: Conn -> Device -> IO Bool
unitsSet c who = isJust <$> kept c who

-- | The setting the device reads, if anyone made one: its rider's, else its
-- own or its group's.
kept :: Conn -> Device -> IO (Maybe DisplayUnits)
kept c who = do
  (rider, head') <- whoseIs c who
  found <- traverse (stored c) (maybe [] (pure . riderOwner) rider <> map deviceOwner [who, head'])
  pure (listToMaybe (catMaybes found))

-- | Keep the device's choice where it reads it from: its rider's, or its
-- group's head's.
setUnits :: Conn -> Device -> DisplayUnits -> Timestamp -> IO DisplayUnits
setUnits c who u at = do
  (rider, head') <- whoseIs c who
  write (maybe (deviceOwner head') riderOwner rider)
  pure u
  where
    write (Owner kind owner) = execute c
      "INSERT INTO display_units(kind, owner, units, changed) VALUES (?, ?, ?, ?)\
      \ ON CONFLICT(kind, owner) DO UPDATE SET units = excluded.units, changed = excluded.changed"
      [toField kind, toField owner, toField (encodeUnits u), toField at]
