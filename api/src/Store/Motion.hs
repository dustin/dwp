-- | Staged watch motion captures ("API.Motion") and who may send them.
--
-- @motion_switch@ holds the switch: a row for everyone (rider @*@) and one
-- per rider who is the other way. @motion_captures@ is a capture offered
-- and @motion_parts@ its parts as they come. Once the dwp database has a
-- capture (db/motion-sync) it's dropped from both; one never finished goes
-- after 'staleDays'.
module Store.Motion
  ( motionSwitch
  , setMotionSwitch
  , offerMotion
  , storeMotionPart
  , motionReady
  , motionFile
  , motionDone
  ) where

import           API.Check            (Check)
import           API.Motion
import           API.Types            (Device (..), Rider (..))
import           API.Units            (Timestamp (..))
import           Control.Monad        (when)
import           Data.ByteString      (ByteString)
import qualified Data.ByteString      as BS
import qualified Data.Map.Strict      as M
import           Data.Maybe           (isJust)
import           Data.Text            (Text)
import           Store.Db
import           Store.Events         (riderOf)

-- | A capture not finished this long after it was offered is dropped.
staleDays :: Double
staleDays = 14

everyoneKey :: Text
everyoneKey = "*"

motionSwitch :: Conn -> IO Switch
motionSwitch c = do
  rows <- query c "SELECT rider, allowed FROM motion_switch" []
  pure Switch
    { everyone = or [col "allowed" r | r <- rows, col "rider" r == everyoneKey]
    , riders = M.fromList [(Rider (col "rider" r), col "allowed" r) | r <- rows, col "rider" r /= everyoneKey]
    }

-- | Everyone's switch (no rider), or a rider's; a rider's Nothing goes back
-- to everyone's. Answers the switch as it now stands.
setMotionSwitch :: Conn -> Maybe Rider -> Maybe Bool -> Timestamp -> IO Switch
setMotionSwitch c rider on at = do
  case on of
    Just b -> execute c
      "INSERT INTO motion_switch(rider, allowed, changed) VALUES (?, ?, ?)\
      \ ON CONFLICT(rider) DO UPDATE SET allowed = excluded.allowed, changed = excluded.changed"
      [toField key, toField b, toField at]
    Nothing -> execute c "DELETE FROM motion_switch WHERE rider = ?" [toField key]
  motionSwitch c
  where
    key = maybe everyoneKey (\(Rider r) -> r) rider

-- | The answer when a capture is not wanted: the phone drops it.
notWanted :: Text -> MotionReply
notWanted why = MotionReply {accept = False, why = Just why, retry = False, have = [], parts = 0, complete = False}

-- | The answer when it may be later: the phone keeps it and offers again.
notYet :: Text -> MotionReply
notYet why = (notWanted why) {retry = True}

-- | Whether the device's rider may send a capture: their rider, or why not.
mayMotion :: Conn -> Device -> IO (Either MotionReply Rider)
mayMotion c who = do
  rider <- riderOf c who
  sw <- motionSwitch c
  pure case rider of
    Nothing -> Left (notWanted "this device isn't linked to a rider")
    Just r
      | allowed sw (Just r) -> Right r
      | otherwise -> Left (notWanted "motion captures are off")

-- | A capture offered: turned down when the switch is off for the rider,
-- put off until the run's upload is here, otherwise staged (again, if it
-- was offered before with another size) and answered with the parts the
-- server already has. Old unfinished captures are dropped on the way.
offerMotion :: Conn -> Device -> MotionOffer -> Timestamp -> IO (Check MotionReply)
offerMotion c who offer at@(Timestamp now) = do
  execute c "DELETE FROM motion_parts WHERE upload IN (SELECT upload FROM motion_captures WHERE complete IS NULL AND offered < ?)" [toField stale]
  execute c "DELETE FROM motion_captures WHERE complete IS NULL AND offered < ?" [toField stale]
  Right <$> (mayMotion c who >>= either pure \rider -> do
    up <- queryOne c "SELECT rider FROM uploads WHERE id = ?" [toField offer.upload]
    case up >>= col "rider" of
      Nothing -> pure (notYet "send the run first")
      Just owner
        | Rider owner /= rider -> pure (notWanted "that run is another rider's")
        | otherwise -> do
            old <- queryOne c "SELECT bytes FROM motion_captures WHERE upload = ?" [toField offer.upload]
            case old of
              Just r | col "bytes" r == offer.bytes -> pure ()
              _ -> do
                execute c "DELETE FROM motion_parts WHERE upload = ?" [toField offer.upload]
                execute c
                  "INSERT OR REPLACE INTO motion_captures(upload, rider, device, bytes, parts, offered, complete)\
                  \ VALUES (?, ?, ?, ?, ?, ?, NULL)"
                  [ toField offer.upload, toField rider, toField who, toField offer.bytes
                  , toField (partsFor offer.bytes), toField at ]
            progress c offer.upload)
  where
    stale = Timestamp (now - staleDays * 86400)

-- | Where a staged capture stands.
progress :: Conn -> Text -> IO MotionReply
progress c upload = do
  cap <- queryOne c "SELECT parts, complete FROM motion_captures WHERE upload = ?" [toField upload]
  have <- map (col "part") <$> query c "SELECT part FROM motion_parts WHERE upload = ? ORDER BY part" [toField upload]
  pure case cap of
    Nothing -> notYet "offer it first"
    Just r -> MotionReply
      { accept = True, why = Nothing, retry = False, have, parts = col "parts" r
      , complete = isJust (col "complete" r :: Maybe Timestamp) }

-- | One part: kept when the switch is still on for the rider and it's the
-- size that part must be; the capture is complete once every part is in.
-- Switched off since the offer, what was staged is dropped.
storeMotionPart :: Conn -> Device -> MotionPart -> Timestamp -> IO (Check MotionReply)
storeMotionPart c who p at = Right <$> (mayMotion c who >>= \case
  Left no -> do
    dropCapture c p.upload
    pure no
  Right rider -> do
    cap <- queryOne c "SELECT rider, bytes, parts, complete FROM motion_captures WHERE upload = ?" [toField p.upload]
    case cap of
      Nothing -> pure (notYet "offer it first")
      Just r
        | Rider (col "rider" r) /= rider -> pure (notWanted "that run is another rider's")
        | p.part >= col "parts" r -> pure (notWanted "no such part")
        | BS.length p.content /= partSize (col "bytes" r) p.part -> pure (notWanted "that part is the wrong size")
        | otherwise -> do
            execute c "INSERT OR REPLACE INTO motion_parts(upload, part, data) VALUES (?, ?, ?)"
              [toField p.upload, toField p.part, toField p.content]
            n <- length <$> query c "SELECT part FROM motion_parts WHERE upload = ?" [toField p.upload]
            when (n == col "parts" r && not (isJust (col "complete" r :: Maybe Timestamp))) $
              execute c "UPDATE motion_captures SET complete = ? WHERE upload = ?" [toField at, toField p.upload]
            progress c p.upload)

-- | Every complete capture, oldest first, for the dwp database to take.
motionReady :: Conn -> IO [CaptureRow]
motionReady c = map row <$> query c
  "SELECT upload, rider, device, bytes, parts, offered, complete FROM motion_captures\
  \ WHERE complete IS NOT NULL ORDER BY complete" []
  where
    row r = CaptureRow
      { upload = col "upload" r, rider = Rider (col "rider" r), device = col "device" r, bytes = col "bytes" r
      , parts = col "parts" r, offered = col "offered" r, complete = col "complete" r }

-- | A complete capture's file: its parts, joined in order.
motionFile :: Conn -> Text -> IO (Maybe ByteString)
motionFile c upload = do
  cap <- queryOne c "SELECT 1 FROM motion_captures WHERE upload = ? AND complete IS NOT NULL" [toField upload]
  case cap of
    Nothing -> pure Nothing
    Just _ -> Just . BS.concat . map (col "data") <$>
      query c "SELECT data FROM motion_parts WHERE upload = ? ORDER BY part" [toField upload]

-- | The dwp database has it: gone from here. False when there was none.
motionDone :: Conn -> Text -> IO Bool
motionDone c upload = do
  had <- isJust <$> queryOne c "SELECT 1 FROM motion_captures WHERE upload = ?" [toField upload]
  dropCapture c upload
  pure had

dropCapture :: Conn -> Text -> IO ()
dropCapture c upload = do
  execute c "DELETE FROM motion_parts WHERE upload = ?" [toField upload]
  execute c "DELETE FROM motion_captures WHERE upload = ?" [toField upload]
