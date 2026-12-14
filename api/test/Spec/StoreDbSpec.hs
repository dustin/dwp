-- | The SQLite plumbing's own cases: a connection that outlives a
-- transaction that didn't finish. Each of these used to leave the
-- connection holding a transaction, so every BEGIN after it failed for
-- good and the server had to be restarted.
module Spec.StoreDbSpec (spec) where

import           API.Types         (Refusal (..))
import           Control.Exception (SomeException, try)
import           Data.Either       (isLeft)
import           Data.Text         (Text)
import           Store.Db
import           Test.Hspec

-- | How many rows a table holds, read outside any transaction.
count :: Db -> Text -> IO Int
count db table = length <$> reading db \c -> query c ("SELECT id FROM " <> table) []

-- | A database with a table whose key is checked at the COMMIT, so a write
-- gets all the way there and fails: the case where the COMMIT itself is
-- what throws.
withFailingCommit :: (Db -> IO ()) -> IO ()
withFailingCommit k = do
  db <- openDb ":memory:"
  reading db (`script` deferred)
  k db
  where
    deferred = "PRAGMA foreign_keys = ON;\
               \CREATE TABLE parent(id INTEGER PRIMARY KEY);\
               \CREATE TABLE child(pid INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)"

-- | A write that is refused after it has written something.
refused :: Db -> IO (Either Refusal ())
refused db = transaction db \c -> execute c "INSERT INTO t(id) VALUES (1)" [] >> pure (Left (Refusal "no"))

spec :: Spec
spec = do
  it "keeps serving after a transaction whose commit failed" do
    withFailingCommit \db -> do
      -- the row breaks a key checked at the COMMIT, so that is what fails
      isLeft <$> try @SomeException (writing db \c -> execute c "INSERT INTO child(pid) VALUES (999)" [])
        `shouldReturn` True
      -- and the next transaction begins and commits as usual
      writing db \c -> execute c "INSERT INTO parent(id) VALUES (1)" []
      count db "parent" `shouldReturn` 1

  it "keeps serving after a transaction whose action threw" do
    db <- openDb ":memory:"
    reading db (`script` "CREATE TABLE t(id INTEGER PRIMARY KEY)")
    writing db \c -> execute c "INSERT INTO t(id) VALUES (1)" []
    isLeft <$> try @SomeException (writing db \c -> execute c "INSERT INTO t(id) VALUES (1)" [])
      `shouldReturn` True
    -- what it wrote is gone, and the connection is usable
    count db "t" `shouldReturn` 1

  it "leaves nothing behind when a write is refused" do
    db <- openDb ":memory:"
    reading db (`script` "CREATE TABLE t(id INTEGER PRIMARY KEY)")
    refused db `shouldReturn` Left (Refusal "no")
    count db "t" `shouldReturn` 0
    writing db \c -> execute c "INSERT INTO t(id) VALUES (2)" []
    count db "t" `shouldReturn` 1
