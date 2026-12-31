{-# LANGUAGE OverloadedStrings #-}

-- | The schema's own cases: a file an older server wrote, brought up to
-- date. Every other spec starts from an empty database, so none of them
-- ever runs a rename; these do, against a file that really has the old
-- names — a migration only ever tested on a fresh database is a migration
-- nobody has tested.
module Spec.StoreSchemaSpec (spec) where

import Control.Exception (SomeException, try)
import Data.Either (isLeft)
import Data.Text (Text)
import qualified Data.Text as T
import Store.Db
import Store.Schema (migrate)
import Test.Hspec

-- | A file as the server before the rename left it: the devices table
-- called people, and the key every table shares called person. Without
-- @claim@ and the rest, which the devices table grew later.
oldFile :: Text
oldFile = T.unlines
  [ "CREATE TABLE events("
  , "  id INTEGER PRIMARY KEY AUTOINCREMENT,"
  , "  person TEXT NOT NULL,"
  , "  seq INTEGER NOT NULL,"
  , "  ts TEXT NOT NULL,"
  , "  received TEXT NOT NULL,"
  , "  cmd TEXT NOT NULL,"
  , "  run TEXT NOT NULL,"
  , "  at TEXT,"
  , "  score INTEGER,"
  , "  UNIQUE(person, seq)"
  , ");"
  , "CREATE TABLE people("
  , "  person TEXT PRIMARY KEY,"
  , "  hidden INTEGER NOT NULL DEFAULT 0,"
  , "  note TEXT,"
  , "  changed TEXT"
  , ");"
  , "INSERT INTO events(person, seq, ts, received, cmd, run)"
  , "  VALUES ('abcd', 1, 't', 't', 'going', '2026-12-01/kihei/10');"
  , "INSERT INTO people(person, note) VALUES ('abcd', 'a note');"
  ]

-- | A file as the server left push_devices before the crews: it kept its own
-- list of the riders a device followed.
oldPush :: Text
oldPush = T.unlines
  [ "CREATE TABLE push_devices("
  , "  device TEXT PRIMARY KEY,"
  , "  platform TEXT NOT NULL,"
  , "  app TEXT NOT NULL,"
  , "  token TEXT NOT NULL,"
  , "  riders TEXT,"
  , "  started INTEGER NOT NULL,"
  , "  ended INTEGER NOT NULL,"
  , "  updated REAL NOT NULL"
  , ");"
  , "INSERT INTO push_devices(device, platform, app, token, riders, started, ended, updated)"
  , "  VALUES ('abcd', 'apns', 'pro.downwind.app', 'tok', '[\"walter\"]', 1, 1, 0);"
  ]

-- | A file from before help was a crew's flag: jeff had help off on both his
-- devices, walter on one of his two, and dustin has no device at all.
oldCrews :: Text
oldCrews = T.unlines
  [ "CREATE TABLE devices(device TEXT PRIMARY KEY, hidden INTEGER NOT NULL DEFAULT 0, note TEXT, changed TEXT, rider TEXT);"
  , "INSERT INTO devices(device, rider) VALUES ('j1', 'jeff'), ('j2', 'jeff'), ('w1', 'walter'), ('w2', 'walter');"
  , "CREATE TABLE push_devices(device TEXT PRIMARY KEY, platform TEXT NOT NULL, app TEXT NOT NULL, token TEXT NOT NULL,"
  , "  started INTEGER NOT NULL, ended INTEGER NOT NULL, updated REAL NOT NULL, help INTEGER NOT NULL DEFAULT 1);"
  , "INSERT INTO push_devices(device, platform, app, token, started, ended, updated, help) VALUES"
  , "  ('j1', 'apns', 'a', 't', 0, 0, 0, 0), ('j2', 'apns', 'a', 't', 0, 0, 0, 0),"
  , "  ('w1', 'apns', 'a', 't', 0, 0, 0, 0), ('w2', 'apns', 'a', 't', 0, 0, 0, 1);"
  , "CREATE TABLE crew_members(crew TEXT NOT NULL, rider TEXT NOT NULL, going TEXT NOT NULL DEFAULT 'ignore',"
  , "  started TEXT NOT NULL DEFAULT 'ignore', ended TEXT NOT NULL DEFAULT 'ignore', messages TEXT NOT NULL DEFAULT 'ignore',"
  , "  PRIMARY KEY(crew, rider)) WITHOUT ROWID;"
  , "INSERT INTO crew_members(crew, rider) VALUES ('c', 'dustin'), ('c', 'jeff'), ('c', 'walter');"
  ]

-- | The columns a table has. A table that isn't there has none.
columns :: Db -> Text -> IO [Text]
columns db table = reading db \c -> tableColumns c table

-- | One column of every row of a table.
column :: FromField a => Db -> Text -> Text -> IO [a]
column db table name =
  reading db \c -> map (col name) <$> query c ("SELECT " <> name <> " FROM " <> table) []

spec :: Spec
spec = do
  it "renames the table and the key column, and keeps the rows" do
    db <- openDb ":memory:"
    reading db (`script` oldFile)
    reading db migrate
    columns db "events" `shouldReturn`
      ["id", "device", "seq", "ts", "received", "cmd", "run", "at", "score"]
    columns db "devices" `shouldReturn`
      ["device", "hidden", "note", "changed", "rider", "claim"
      , "refused", "vouched_by", "claimed", "why", "quiet", "via", "model", "os", "ver", "ip", "kind"]
    -- the old table is gone, not left standing beside the new one
    columns db "people" `shouldReturn` []
    -- and what was in it came along
    column db "events" "device" `shouldReturn` (["abcd"] :: [Text])
    column db "devices" "note" `shouldReturn` (["a note"] :: [Text])

  it "keeps the seq constraint, under the new name" do
    db <- openDb ":memory:"
    reading db (`script` oldFile)
    reading db migrate
    -- UNIQUE(person, seq) became UNIQUE(device, seq), so a repeat is still
    -- refused rather than quietly stored twice
    isLeft <$> try @SomeException (writing db \c -> execute c "INSERT INTO events(device, seq, ts, received, cmd, run) VALUES ('abcd', 1, 't', 't', 'going', 'r')" [])
      `shouldReturn` True
    column db "events" "seq" `shouldReturn` [1 :: Int]

  it "makes the crew tables, with each rider's flags as ignore or notify" do
    db <- openDb ":memory:"
    reading db migrate
    columns db "crews" `shouldReturn` ["id", "name"]
    columns db "crew_members" `shouldReturn` ["crew", "rider", "going", "started", "ended", "messages", "help", "runs", "activities"]

  it "gives help to every crew membership, but keeps it off for a rider who had it off everywhere" do
    db <- openDb ":memory:"
    reading db (`script` oldCrews)
    reading db migrate
    column db "crew_members" "help" `shouldReturn` (["notify", "ignore", "notify"] :: [Text])
    -- and only the once: turned back on, it stays on
    writing db \c -> execute c "UPDATE crew_members SET help = 'notify'" []
    reading db migrate
    column db "crew_members" "help" `shouldReturn` (["notify", "notify", "notify"] :: [Text])

  -- dwp #116 (Dustin 2026-12-30): the crews there were hear about downwinds only
  it "has every crew membership there was hear about downwinds of any kind" do
    db <- openDb ":memory:"
    reading db (`script` oldCrews)
    reading db migrate
    column db "crew_members" "runs" `shouldReturn` (["downwind", "downwind", "downwind"] :: [Text])
    column db "push_devices" "runs" `shouldReturn` (replicate 4 "downwind" :: [Text])

  it "drops the riders, the replays and the guests a device used to have, and keeps the rows" do
    db <- openDb ":memory:"
    reading db (`script` oldPush)
    reading db migrate
    columns db "push_devices" `shouldReturn`
      [ "device", "platform", "app", "token", "started", "ended", "updated"
      , "messages", "help", "arriving", "going"
      , "unregistered_going", "unregistered_started", "unregistered_ended", "unregistered_messages"
      , "unregistered_help", "runs", "activities", "unregistered_runs", "unregistered_activities"
      , "conditions_kihei", "conditions_ns" ]
    column db "push_devices" "token" `shouldReturn` (["tok"] :: [Text])

  it "is a no-op on a file that is already up to date" do
    db <- openDb ":memory:"
    reading db migrate
    reading db migrate
    reading db migrate
    columns db "devices" `shouldReturn`
      [ "device", "hidden", "note", "changed", "rider", "claim"
      , "refused", "vouched_by", "claimed", "why", "quiet", "via", "model", "os", "ver", "ip", "kind" ]
    columns db "people" `shouldReturn` []
    column db "devices" "device" `shouldReturn` ([] :: [Text])