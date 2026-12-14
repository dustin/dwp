-- | The durable outbox between dwp-api and the bot (live/mqtt_link.py's
-- @mqtt_outbox@ table): a message is written to the database when it's
-- sent, and leaves it only once the broker has acknowledged it, so nothing
-- is lost while the broker is down or across a restart. Rows go in order.
module Bus.Outbox
  ( Outbox
  , Outgoing (..)
  , newOutbox
  , runBusOutbox
  , topicFor
  , waitOutgoing
  , delivered
  ) where

import           API.Bus                    (ApiMessage, MsgId (..), apiKind)
import           API.Units                  (timestamp)
import           Control.Concurrent.STM     (TVar, atomically, check, newTVarIO,
                                             orElse, readTVar, registerDelay,
                                             writeTVar)
import qualified Data.Aeson                 as A
import           Data.ByteString            (ByteString)
import qualified Data.ByteString.Lazy       as LBS
import           Data.Int                   (Int64)
import           Data.Text                  (Text)
import qualified Data.UUID                  as UUID
import qualified Data.UUID.V4               as UUID4
import           Effectful                  (Eff, IOE, liftIO, (:>))
import           Effectful.Dispatch.Dynamic (interpret)
import           FX.Bus                     (Bus (..))
import           FX.Clock                   (Clock, now)
import           Store.Db                   (Conn, Db, col, execute, query,
                                             reading, toField, writing)

-- | The database the rows are in, and a flag raised when one is added.
data Outbox = Outbox
  { db    :: Db
  , added :: TVar Bool
  }

-- | A row waiting for the broker.
data Outgoing = Outgoing
  { row   :: Int64
  , topic :: Text
  , body  :: ByteString
  }

newOutbox :: Db -> IO Outbox
newOutbox db = Outbox db <$> newTVarIO True

-- | @dwp/api/<kind>@.
topicFor :: ApiMessage -> Text
topicFor m = "dwp/api/" <> apiKind m

-- | Each message into the outbox, with a fresh id.
runBusOutbox :: (Clock :> es, IOE :> es) => Outbox -> Eff (Bus : es) a -> Eff es a
runBusOutbox box = interpret \_ -> \case
  Publish m -> do
    t <- timestamp <$> now
    liftIO do
      writing box.db \c -> enqueue c (topicFor m) (LBS.toStrict (A.encode m)) t
      atomically (writeTVar box.added True)
  NewId -> liftIO (MsgId . UUID.toText <$> UUID4.nextRandom)
  where
    enqueue c topic body t =
      execute c "INSERT INTO mqtt_outbox(topic, body, created) VALUES (?, ?, ?)" [toField topic, toField body, toField t]

-- | The oldest rows still waiting, at most 100. With none, waits for one to
-- be added (or five seconds, then looks again).
waitOutgoing :: Outbox -> IO [Outgoing]
waitOutgoing box = do
  atomically (writeTVar box.added False)
  reading box.db oldest >>= \case
    [] -> do
      late <- registerDelay 5_000_000
      atomically ((readTVar box.added >>= check) `orElse` (readTVar late >>= check))
      waitOutgoing box
    rows -> pure rows

oldest :: Conn -> IO [Outgoing]
oldest c =
  map (\r -> Outgoing (col "id" r) (col "topic" r) (col "body" r))
    <$> query c "SELECT id, topic, body FROM mqtt_outbox ORDER BY id LIMIT 100" []

-- | The broker has it.
delivered :: Outbox -> Outgoing -> IO ()
delivered box o = writing box.db \c -> execute c "DELETE FROM mqtt_outbox WHERE id = ?" [toField o.row]
