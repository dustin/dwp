-- | The push tables (live/app_push.py): who wants alerts, and about what.
module Store.Push
  ( register
  ) where

import API.Push
import API.Types (Device)
import API.Units (Timestamp)
import Data.Aeson qualified as A
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (for_)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time (showGregorian)
import Store.Db

-- | Store (or drop) a device's registration. An arriving ask that changed
-- can fire again; the same one sent again keeps what it used.
register :: Conn -> Device -> Registration -> Timestamp -> IO ()
register c who reg now = case reg of
  Unregister -> do
    execute c "DELETE FROM push_devices WHERE person = ?" [toField who]
    execute c "DELETE FROM push_arrivals WHERE person = ?" [toField who]
  Register {target = t, riders, started, ended, messages, help, replays, guests, going, arriving} -> do
    execute c
      "INSERT INTO push_devices(person, platform, app, token, riders, started, ended, updated, replays,\
      \ messages, help, guests, arriving, going) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)\
      \ ON CONFLICT(person) DO UPDATE SET\
      \ platform = excluded.platform, app = excluded.app, token = excluded.token, riders = excluded.riders,\
      \ started = excluded.started, ended = excluded.ended, updated = excluded.updated,\
      \ replays = excluded.replays, messages = excluded.messages, help = excluded.help, guests = excluded.guests,\
      \ arriving = excluded.arriving, going = excluded.going"
      [ toField who, toField (platformText t.platform), toField t.app, toField t.token
      , toField (TE.decodeUtf8 . LBS.toStrict . A.encode <$> riders), toField started, toField ended, toField now
      , toField replays, toField messages, toField help, toField guests, toField going ]
    execute c
      ("DELETE FROM push_arrivals WHERE person = ? AND rider NOT IN (" <> T.intercalate "," ("?" <$ arriving) <> ")")
      (toField who : map (toField . (.rider)) arriving)
    for_ arriving \a -> execute c
      "INSERT INTO push_arrivals(person, rider, minutes, day) VALUES (?, ?, ?, ?)\
      \ ON CONFLICT(person, rider) DO UPDATE SET minutes = excluded.minutes, day = excluded.day,\
      \ fired = CASE WHEN minutes = excluded.minutes AND day IS excluded.day THEN fired END"
      [toField who, toField a.rider, toField a.minutes, toField (T.pack . showGregorian <$> a.day)]
