-- | The bot_requests table (dwp #214): requests kept until dwp-importer
-- says it has done them ("API.Requests").
module Store.Requests
  ( openRequest
  , openRequests
  , closeRequest
  ) where

import           API.Check
import           API.Requests
import           Data.Aeson           (Value (..))
import qualified Data.Aeson           as A
import qualified Data.ByteString.Lazy as LBS
import           Data.Maybe           (fromMaybe)
import           Data.Text            (Text)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE
import qualified Data.UUID            as UUID
import qualified Data.UUID.V4         as UUID4
import           Data.Time            (UTCTime)
import           Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import           Store.Db

-- | Keep a new request; it, to send.
openRequest :: Conn -> Text -> Value -> UTCTime -> IO RequestRow
openRequest c k v now = do
  rid <- T.filter (/= '-') . UUID.toText <$> UUID4.nextRandom
  execute c "INSERT INTO bot_requests(id, kind, body, made) VALUES (?, ?, ?, ?)"
    [toField rid, toField k, toField (jsonText v), toField (seconds now)]
  pure RequestRow {id = rid, kind = k, body = v}

-- | Requests not yet done, oldest first.
openRequests :: Conn -> IO [RequestRow]
openRequests c = map rowOf <$> query c "SELECT id, kind, body FROM bot_requests WHERE done IS NULL ORDER BY made" []

-- | The importer has done one. Done again is fine (an answer resent).
closeRequest :: Conn -> Text -> UTCTime -> IO (Check Text)
closeRequest c rid now
  | T.null rid = pure (refuse "request is a request's id")
  | otherwise = do
      execute c "UPDATE bot_requests SET done = ? WHERE id = ? AND done IS NULL" [toField (seconds now), toField rid]
      pure (Right rid)

seconds :: UTCTime -> Double
seconds = realToFrac . utcTimeToPOSIXSeconds

jsonText :: Value -> Text
jsonText = TE.decodeUtf8 . LBS.toStrict . A.encode

rowOf :: Row -> RequestRow
rowOf r = RequestRow {id = col "id" r, kind = col "kind" r, body = valueOf (col "body" r)}
  where
    valueOf = fromMaybe Null . A.decodeStrict . TE.encodeUtf8
