-- | The edits table (dwp #175): a device's edits, kept once, and the bot's
-- word on each.
module Store.Edits
  ( acceptEdits
  , moveEdit
  , recentEdits
  , openEdits
  , editsSince
  ) where

import           API.Check
import           API.Edits
import           API.Types          (Device, Rider)
import           API.Units          (Timestamp (..))
import           Data.Aeson         (Value (..))
import qualified Data.Aeson         as A
import           Data.Foldable      (foldlM)
import           Data.Maybe         (fromMaybe)
import qualified Data.ByteString.Lazy as LBS
import           Data.Text          (Text)
import qualified Data.Text.Encoding as TE
import           Store.Db
import           Store.Events       (riderOf)

-- | Keep a batch for the device's rider. An id kept before is acknowledged
-- again, and isn't news; one another rider's device used can't be this
-- edit, so it's refused (the device makes another).
acceptEdits :: Conn -> Device -> [EditReq] -> Timestamp -> IO (Check Accepted)
acceptEdits c who reqs now = riderOf c who >>= \case
  Nothing -> pure (refuse "this device isn't linked to a rider yet")
  Just rider -> Right . done <$> foldlM (one rider) (Accepted [] [] []) reqs
  where
    done a = Accepted (reverse a.acked) (reverse a.refused) (reverse a.new)
    one rider a e = editRow c e.id >>= \case
      Just old
        | old.rider == rider -> pure (Accepted (e.id : a.acked) a.refused a.new)
        | otherwise -> pure (Accepted a.acked ((e.id, "that id is taken; make the edit again") : a.refused) a.new)
      Nothing -> do
        execute c
          "INSERT INTO edits(id, device, rider, subject, run, field, from_value, to_value, made, received, state)\
          \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'queued')"
          [ toField e.id, toField who, toField rider, toField (subjectText e.subject), toField e.run, toField e.field
          , toField (jsonText <$> e.from), toField (jsonText e.to), toField e.made, toField now ]
        row <- fromMaybe (dbError "edit missing after a write") <$> editRow c e.id
        pure (Accepted (e.id : a.acked) a.refused (row : a.new))

-- | The bot's word on an edit. Only a queued edit moves; the same word
-- again (a command delivered twice) answers the row as it is.
moveEdit :: Conn -> Outcome -> Timestamp -> IO (Check EditRow)
moveEdit c o now = editRow c o.edit >>= \case
  Nothing -> pure (refuse "no such edit")
  Just e
    | e.state == o.state -> pure (Right e)
    | e.state /= EdQueued -> pure (refuse ("it's " <> editStateText e.state <> ", so it can't be " <> editStateText o.state))
    | otherwise -> do
        execute c "UPDATE edits SET state = ?, current_value = ?, why = ?, done = ? WHERE id = ?"
          [toField (editStateText o.state), toField (jsonText <$> o.current), toField o.why, toField now, toField o.edit]
        Right . fromMaybe (dbError "edit missing after a write") <$> editRow c o.edit

-- | A rider's latest edits, newest first: those of the last 'recentDays',
-- at most 'recentCount'.
recentEdits :: Conn -> Rider -> Timestamp -> IO [EditRow]
recentEdits c rider (Timestamp now) = map rowOf <$> query c
  "SELECT * FROM edits WHERE rider = ? AND received >= ? ORDER BY received DESC, made DESC LIMIT ?"
  [toField rider, toField (Timestamp (now - recentDays * 86400)), toField recentCount]

-- | Edits the bot hasn't settled, oldest first, for the resync.
openEdits :: Conn -> IO [EditRow]
openEdits c = map rowOf <$> query c "SELECT * FROM edits WHERE state = 'queued' ORDER BY received, made" []

-- | Edits changed (received or settled) at or after a time, oldest change
-- first, at most limit, for the sync. At or after: the sync asks again from
-- the last change it saw, and keeps each edit by id.
editsSince :: Conn -> Timestamp -> Int -> IO [EditRow]
editsSince c since limit = map rowOf <$> query c
  "SELECT * FROM edits WHERE coalesce(done, received) >= ? ORDER BY coalesce(done, received), id LIMIT ?"
  [toField since, toField limit]

editRow :: Conn -> Text -> IO (Maybe EditRow)
editRow c eid = fmap rowOf <$> queryOne c "SELECT * FROM edits WHERE id = ?" [toField eid]

jsonText :: Value -> Text
jsonText = TE.decodeUtf8 . LBS.toStrict . A.encode

valueOf :: Text -> Value
valueOf = fromMaybe Null . A.decodeStrict . TE.encodeUtf8

rowOf :: Row -> EditRow
rowOf r =
  EditRow
    { id = col "id" r
    , device = col "device" r
    , rider = col "rider" r
    , subject = fromMaybe (impliedSubject runId fieldName) (col "subject" r >>= parseSubject)
    , run = runId
    , field = fieldName
    , from = valueOf <$> col "from_value" r
    , to = valueOf (col "to_value" r)
    , made = col "made" r
    , received = col "received" r
    , state = fromMaybe (dbError ("edit state " <> show st)) (parseEditState st)
    , current = valueOf <$> col "current_value" r
    , why = col "why" r
    , done = col "done" r
    }
  where
    st = col "state" r :: Text
    runId = col "run" r
    fieldName = col "field" r
