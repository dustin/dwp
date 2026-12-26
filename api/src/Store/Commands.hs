-- | The bot's commands, applied to the store: each
-- answers a value for its result and the items it changed.
module Store.Commands
  ( applyCommand
  , resync
  ) where

import           API.Bus        (BotCommand (..), Change (..))
import           API.Check
import           API.Edits      (Outcome (..), parseOutcome)
import           API.Events     (DeviceRow (..), parseAction)
import           API.Units      (timestamp)
import           Data.Aeson     (Value, object, (.=))
import qualified Data.Aeson.Key as K
import           Data.Maybe     (fromMaybe)
import           Data.Text      (Text)
import           Data.Time      (UTCTime)
import           Store.Db
import           Store.Edits    (moveEdit, openEdits)
import           Store.Events   (change, deviceRow, devices)
import           Store.Exports  (moveExport, openExports)
import           Store.Requests (closeRequest, openRequests)
import           Store.Uploads  (gearDone, moveUpload, openUploads)

-- | One command, as one transaction: a refusal changes nothing.
--
-- @devices {device, action, rider?, note?}@, @upload {upload, state,
-- report?}@ or @{upload, gear, why?}@, @export {export, state, ...}@,
-- @edit {edit, state, current?, why?}@ (dwp #175), @done {request}@ (a
-- trim, gear, glitch or split carried out: dwp #214), and
-- @hello@: the bot (re)connected, so everything still open is sent again.
applyCommand :: Conn -> BotCommand -> UTCTime -> IO (Check (Value, [Change]))
applyCommand c cmd now = case cmd.kind of
  "devices" -> case parseAction (field "action" o) of
    Left why -> pure (Left why)
    Right action -> change c (text "device") action (field "rider" o >>= asText) (field "note" o >>= asText) now >>= \case
      Left why -> pure (Left why)
      Right who -> do
        -- a forgotten device with no events has no row: the bot still hears it's gone
        row <- fromMaybe (blank who) <$> deviceRow c who
        pure (Right (object ["device" .= who], [DeviceChanged row]))
  "upload" -> fmap (done "upload" (text "upload") . UploadChanged) <$>
    if has "gear" o
      then gearDone c (text "upload") (field "gear" o) (field "why" o)
      else moveUpload c (text "upload") (field "state" o) (field "report" o) now
  "export" -> fmap (done "export" (text "export") . ExportChanged) <$> moveExport c (text "export") o (timestamp now)
  "edit" -> case parseOutcome o of
    Left why -> pure (Left why)
    Right out -> fmap (done "edit" out.edit . EditChanged) <$> moveEdit c out (timestamp now)
  "done" -> fmap (\r -> (object ["request" .= r], [])) <$> closeRequest c (text "request") now
  "hello" -> Right . (object [],) <$> resync c
  k -> pure (refuse ("no such command " <> k))
  where
    o = cmd.body
    -- a missing or non-text field is ""
    text k = fromMaybe "" (field k o >>= asText)
    blank who = DeviceRow
      { device = who, first = Nothing, last = Nothing, n = 0, runs = Nothing, hidden = 0, quiet = 0, note = Nothing, rider = Nothing
      , claim = Nothing, refused = Nothing, vouchedBy = Nothing, claimed = Nothing, why = Nothing, changed = Nothing
      , via = Nothing, model = Nothing, os = Nothing, ver = Nothing, ip = Nothing, kind = Nothing
      , seen = Nothing, agent = Nothing, calls = [] }
    done :: Text -> Text -> Change -> (Value, [Change])
    done k i ch = (object [K.fromText k .= i], [ch])

-- | Everything still open, for the bot to hear again: open claims, uploads
-- not yet imported or with gear pending, exports not yet finished, edits
-- not yet settled, requests not yet done.
resync :: Conn -> IO [Change]
resync c = do
  claims <- filter (\p -> p.claim /= Nothing) <$> devices c Nothing
  uploads <- openUploads c
  exports <- openExports c
  edits <- openEdits c
  requests <- openRequests c
  pure (map DeviceChanged claims <> map UploadChanged uploads <> map ExportChanged exports <> map EditChanged edits
        <> map RequestOpen requests)
