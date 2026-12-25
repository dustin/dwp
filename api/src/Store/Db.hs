-- | The SQLite file dwp-api keeps everything in (the same file, tables and
-- column formats as the Python server's, so either can run on it): one
-- connection, one writer at a time. Every write is a 'transaction', and a
-- refusal inside one rolls it back, so a request that's turned down leaves
-- nothing behind.
--
-- Rows come back by column name ('Row', 'col'), as the Python code read
-- them, so a query and the code that reads it use the same names.
module Store.Db
  ( Db
  , Conn
  , openDb
  , closeDb
  , transaction
  , writing
  , reading
  , alongside
  , Row
  , rowPairs
  , query
  , queryOne
  , execute
  , script
  , lastId
  , changes
  , FromField (..)
  , ToField (..)
  , col
  , colEither
  , DbError (..)
  , dbError
  , tableColumns
  ) where

import           API.Crews               (CrewId (..))
import           Data.UUID               (fromText, toText)
import           API.Types               (Device (..), Notify (..), Refusal, Rider (..),
                                          notifyText)
import           API.Units               (Timestamp (..))
import           Control.Concurrent.MVar (MVar, newMVar, withMVar)
import           Control.Exception       (Exception, SomeException, bracket,
                                          mask, mask_, onException, throw,
                                          throwIO, try)
import           Data.ByteString         (ByteString)
import           Data.Functor            (void)
import           Data.Int                (Int64)
import           Data.Map.Strict         (Map)
import qualified Data.Map.Strict         as M
import           Data.Maybe              (fromMaybe, listToMaybe)
import           Data.Text               (Text)
import qualified Data.Text               as T
import           Database.SQLite3        (Database, SQLData (..), Statement)
import qualified Database.SQLite3        as S

-- | The connection, behind a lock: SQLite takes one writer at a time, and
-- one connection keeps the reads in step with the writes. The file's path
-- is kept for the long reads that open their own ('alongside').
data Db = Db (MVar Database) Text

-- | Inside 'transaction' or 'reading': the connection, held.
newtype Conn = Conn Database

-- | Something wrong with the database itself, not with a request: a column
-- that isn't what the code expects.
newtype DbError = DbError String
  deriving stock (Show)

instance Exception DbError

-- | Open (or create) the file, in WAL mode with full syncs: an ack means
-- it's on disk. ":memory:" is a database of its own, for the tests.
openDb :: Text -> IO Db
openDb path = do
  d <- S.open path
  mapM_ (S.exec d) ["PRAGMA journal_mode = WAL", "PRAGMA synchronous = FULL", "PRAGMA busy_timeout = 10000"]
  Db <$> newMVar d <*> pure path

closeDb :: Db -> IO ()
closeDb (Db v _) = withMVar v S.close

-- | A write that may be refused: BEGIN IMMEDIATE, then COMMIT on Right,
-- ROLLBACK on Left or on an exception.
transaction :: Db -> (Conn -> IO (Either Refusal a)) -> IO (Either Refusal a)
transaction db = inTransaction db (either (const False) (const True))

-- | A write that can't be refused.
writing :: Db -> (Conn -> IO a) -> IO a
writing db = inTransaction db (const True)

-- | One transaction, and the connection as it was found: whatever the
-- outcome, no transaction is left open on it. A COMMIT that fails (a full
-- disk, an I/O error) would otherwise leave one, and every BEGIN after it
-- would fail for good.
inTransaction :: Db -> (a -> Bool) -> (Conn -> IO a) -> IO a
inTransaction (Db v _) commit act = withMVar v \d -> mask \restore -> do
  S.exec d "BEGIN IMMEDIATE"
  r <- restore (act (Conn d)) `onException` rollback d
  finish d (commit r)
  pure r

-- | Commit when the result says so, or roll back. If either fails, clear
-- what SQLite kept and say what went wrong.
finish :: Database -> Bool -> IO ()
finish d yes = mask_ $
  try @SomeException (S.exec d (if yes then "COMMIT" else "ROLLBACK")) >>= \case
    Right () -> pure ()
    Left e -> rollback d >> throwIO e

-- | Clear any open transaction, so the connection stays usable. Rolling
-- back a transaction that isn't there is not worth reporting.
rollback :: Database -> IO ()
rollback d = mask_ (void (try @SomeException (S.exec d "ROLLBACK")))

-- | Reads, with nothing to commit.
reading :: Db -> (Conn -> IO a) -> IO a
reading (Db v _) act = withMVar v (act . Conn)

-- | A long read on a connection of its own, so nothing waits on it: in WAL
-- mode it reads the file as it stood when it began, beside the writer
-- (dwp #198). A database in memory has no file to open again, so there it
-- takes the shared connection.
alongside :: Db -> (Conn -> IO a) -> IO a
alongside db@(Db _ path) act
  | path == ":memory:" = reading db act
  | otherwise = bracket (S.open path) S.close \d -> do
      S.exec d "PRAGMA busy_timeout = 10000"
      act (Conn d)

-- | A result row, by column name.
newtype Row = Row (Map Text SQLData)
  deriving stock (Show)

-- | A row's columns and values, in column-name order.
rowPairs :: Row -> [(Text, SQLData)]
rowPairs (Row m) = M.toList m

query :: Conn -> Text -> [SQLData] -> IO [Row]
query (Conn d) sql params = withStatement d sql params \st -> do
  n <- S.columnCount st
  names <- traverse (fmap (fromMaybe "") . S.columnName st) [0 .. n - 1]
  rowsOf st (Row . M.fromList . zip names)

queryOne :: Conn -> Text -> [SQLData] -> IO (Maybe Row)
queryOne c sql params = listToMaybe <$> query c sql params

execute :: Conn -> Text -> [SQLData] -> IO ()
execute (Conn d) sql params = withStatement d sql params \st -> () <$ rowsOf st id

-- | Several statements at once, with no parameters (the schema).
script :: Conn -> Text -> IO ()
script (Conn d) = S.exec d

lastId :: Conn -> IO Int64
lastId (Conn d) = S.lastInsertRowId d

-- | Rows the last statement changed.
changes :: Conn -> IO Int
changes (Conn d) = S.changes d

-- | The column names a table has (for adding the ones an older file lacks).
tableColumns :: Conn -> Text -> IO [Text]
tableColumns c table = map (col "name") <$> query c ("PRAGMA table_info(" <> table <> ")") []

withStatement :: Database -> Text -> [SQLData] -> (Statement -> IO a) -> IO a
withStatement d sql params act = bracket (S.prepare d sql) S.finalize \st -> S.bind st params >> act st

rowsOf :: Statement -> ([SQLData] -> a) -> IO [a]
rowsOf st mk = S.step st >>= \case
  S.Row -> (:) . mk <$> S.columns st <*> rowsOf st mk
  S.Done -> pure []

-- | A column of a row, as the type the code expects. A missing column or
-- the wrong type is a bug in the query, so it throws 'DbError'.
col :: FromField a => Text -> Row -> a
col name (Row m) = case M.lookup name m of
  Nothing -> dbError ("no column " <> T.unpack name)
  Just v -> either (\why -> dbError (T.unpack name <> ": " <> why)) id (fromField v)

-- | A column of a row, or why it can't be read as the type the code expects.
-- For tables people write by hand (the crews), where a bad row is theirs to
-- fix and must not stop everything that reads the table.
colEither :: FromField a => Text -> Row -> Either String a
colEither name (Row m) = case M.lookup name m of
  Nothing -> Left ("no column " <> T.unpack name)
  Just v -> either (\why -> Left (T.unpack name <> ": " <> why)) Right (fromField v)

-- | A row that isn't what the code expects: a bug, not a refusal.
dbError :: String -> a
dbError = throw . DbError

class FromField a where
  fromField :: SQLData -> Either String a

instance FromField Text where
  fromField = \case
    SQLText t -> Right t
    v -> Left ("not text: " <> show v)

instance FromField Int where
  fromField = \case
    SQLInteger n -> Right (fromIntegral n)
    v -> Left ("not an integer: " <> show v)

instance FromField Int64 where
  fromField = \case
    SQLInteger n -> Right n
    v -> Left ("not an integer: " <> show v)

-- | REAL columns; an integer stored there (SQLite keeps 5.0 as 5) reads too.
instance FromField Double where
  fromField = \case
    SQLFloat x -> Right x
    SQLInteger n -> Right (fromIntegral n)
    v -> Left ("not a number: " <> show v)

instance FromField Bool where
  fromField = \case
    SQLInteger n -> Right (n /= 0)
    v -> Left ("not a flag: " <> show v)

instance FromField ByteString where
  fromField = \case
    SQLBlob b -> Right b
    v -> Left ("not a blob: " <> show v)

instance FromField a => FromField (Maybe a) where
  fromField = \case
    SQLNull -> Right Nothing
    v -> Just <$> fromField v

instance FromField SQLData where
  fromField = Right

instance FromField Device where
  fromField = fmap Device . fromField

instance FromField Rider where
  fromField = fmap Rider . fromField

instance FromField CrewId where
  fromField = \case
    SQLText t -> case fromText t of
      Just u -> Right (CrewId u)
      Nothing -> Left ("not a uuid: " <> T.unpack t)
    v -> Left ("not a uuid: " <> show v)

-- | A crew's flags, as the words the log keeps them: 'ignore' or 'notify'.
-- Anything else is a column nobody wrote, and says so rather than reading
-- as off.
instance FromField Notify where
  fromField = \case
    SQLText "ignore" -> Right Ignore
    SQLText "notify" -> Right Notify
    SQLText t -> Left ("not ignore or notify: " <> T.unpack t)
    v -> Left ("not ignore or notify: " <> show v)

-- | Epoch seconds, in a REAL column.
instance FromField Timestamp where
  fromField = fmap Timestamp . fromField

class ToField a where
  toField :: a -> SQLData

instance ToField Text where
  toField = SQLText

instance ToField Int where
  toField = SQLInteger . fromIntegral

instance ToField Int64 where
  toField = SQLInteger

instance ToField Double where
  toField = SQLFloat

instance ToField Bool where
  toField b = SQLInteger (if b then 1 else 0)

instance ToField ByteString where
  toField = SQLBlob

instance ToField a => ToField (Maybe a) where
  toField = maybe SQLNull toField

instance ToField SQLData where
  toField = id

instance ToField Device where
  toField (Device d) = SQLText d

instance ToField Rider where
  toField (Rider r) = SQLText r

instance ToField CrewId where
  toField (CrewId u) = SQLText (toText u)

instance ToField Notify where
  toField = SQLText . notifyText

instance ToField Timestamp where
  toField (Timestamp t) = SQLFloat t
