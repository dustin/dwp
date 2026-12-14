-- | The uploads table: a device's upload and gear
-- changes, the bot's moves, and the GPX the bot fetches.
module Store.Uploads
  ( acceptUpload
  , setGear
  , moveUpload
  , gearDone
  , uploadRow
  , uploadsOf
  , uploadGpx
  , openUploads
  ) where

import           API.Check
import           API.Time             (hstIso)
import           API.Types            (Device, Rider)
import           API.Uploads
import           Data.Aeson           (Value (..))
import qualified Data.Aeson           as A
import           Data.ByteString      (ByteString)
import qualified Data.ByteString.Lazy as LBS
import           Data.Maybe           (fromMaybe)
import           Data.Text            (Text)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE
import           Data.Time            (UTCTime)
import           Store.Db
import           Store.Events         (riderOf)

-- | A signed upload. A resend (the same id, from any of the rider's
-- devices: the watch sends a run itself and through its phone) is
-- answered with the first one as it stands, before anything else is
-- checked; @req@ is looked at only for a new one.
acceptUpload :: Conn -> Device -> Text -> Check UploadReq -> UTCTime -> IO (Check UploadRow)
acceptUpload c who uid req now = do
  old <- uploadRow c uid
  rider <- riderOf c who
  case old of
    Just u -> pure if mine who rider u then Right u else refuse "that id is taken"
    Nothing -> case (rider, req) of
      (Nothing, _) -> pure (refuse "this device isn't linked to a rider yet")
      (_, Left why) -> pure (Left why)
      (Just r, Right q) -> do
        store r q
        orMissing <$> uploadRow c uid
  where
    at = hstIso now
    store r q
      | q.trial = execute c
          "INSERT OR IGNORE INTO uploads(id, device, rider, received, name, foil, board, state, source, finished, report)\
          \ VALUES (?, ?, ?, ?, ?, ?, ?, 'failed', ?, ?, ?)"
          [ toField uid, toField who, toField r, toField at, toField q.name, toField q.foil, toField q.board
          , toField q.source, toField at, toField (jsonText (A.object ["why" A..= ("trial runs are no longer kept" :: Text)])) ]
      | otherwise = execute c
          "INSERT OR IGNORE INTO uploads(id, device, rider, received, name, foil, board, gpx, state, source)\
          \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?)"
          [ toField uid, toField who, toField r, toField at, toField q.name, toField q.foil, toField q.board
          , toField q.gpx, toField q.source ]

-- | New foil and board from a device of the upload's rider. Queued: the
-- bot takes the gear as it is then. Importing or done: it waits to be put
-- on the run. Failed: nothing to do.
setGear :: Conn -> Device -> GearReq -> IO (Check UploadRow)
setGear c who g = do
  rider <- riderOf c who
  uploadRow c g.id >>= \case
    Just u | mine who rider u -> do
      execute c
        ("UPDATE uploads SET foil = ?, board = ?, gear_seq = gear_seq + 1, gear_done = "
          <> (if u.state `elem` [Queued, Importing, Done] then "gear_done" else "gear_seq + 1")
          <> ", gear_error = NULL WHERE id = ?")
        [toField g.foil, toField g.board, toField g.id]
      orMissing <$> uploadRow c g.id
    _ -> pure (refuse "no such upload")

-- | The bot moves an upload on: queued, importing, then done or failed.
-- Taking it (importing) counts every gear change so far as done; done
-- drops the GPX, which is in the dwp database now.
moveUpload :: Conn -> Text -> Maybe Value -> Maybe Value -> UTCTime -> IO (Check UploadRow)
moveUpload c uid stateV report now = case (target, report) of
  (Nothing, _) -> pure (refuse "state is one of importing, done, failed")
  (_, Just r) | not (isObject r) -> pure (refuse "report is an object")
  (Just (to, from), _) -> uploadRow c uid >>= \case
    Nothing -> pure (refuse "no such upload")
    Just u
      | u.state `notElem` from ->
          pure (refuse ("it's " <> stateText u.state <> ", not " <> T.intercalate " or " (map stateText from)))
      | otherwise -> do
          move to
          orMissing <$> uploadRow c uid
  where
    target = stateV >>= asText >>= parseState >>= \s -> (s,) <$> movesFrom s
    at = hstIso now
    move = \case
      Importing -> execute c "UPDATE uploads SET state = 'importing', taken = ?, gear_done = gear_seq WHERE id = ?" [toField at, toField uid]
      to -> execute c
        ("UPDATE uploads SET state = ?, finished = ?, report = ?" <> (if to == Done then ", gpx = NULL" else "") <> " WHERE id = ?")
        [toField (stateText to), toField at, toField (jsonText (fromMaybe (A.object []) report)), toField uid]
    isObject = \case
      Object _ -> True
      _ -> False

-- | The bot put gear change @seq@ on the run (or couldn't: why). A later
-- change stays pending; one it already had changes nothing.
gearDone :: Conn -> Text -> Maybe Value -> Maybe Value -> IO (Check UploadRow)
gearDone c uid seqV whyV = case (seqV >>= asInt, whyV) of
  (Nothing, _) -> pure (refuse "gear is the change's number")
  (_, Just w) | Nothing <- asText w -> pure (refuse "why is text")
  (Just n, _) -> uploadRow c uid >>= \case
    Nothing -> pure (refuse "no such upload")
    Just u
      | u.gearDone < n && n <= u.gearSeq -> do
          execute c "UPDATE uploads SET gear_done = ?, gear_error = ? WHERE id = ?"
            [toField n, toField (if n == u.gearSeq then whyV >>= asText else Nothing), toField uid]
          orMissing <$> uploadRow c uid
      | otherwise -> pure (Right u)

-- | Whether a device may see an upload: its own, or its rider's.
mine :: Device -> Maybe Rider -> UploadRow -> Bool
mine who rider u = u.device == who || rider == Just u.rider

uploadRow :: Conn -> Text -> IO (Maybe UploadRow)
uploadRow c uid = fmap rowOf <$> queryOne c (selectRow <> " WHERE id = ?") [toField uid]

-- | A device's latest uploads: its own and, linked, its rider's.
uploadsOf :: Conn -> Device -> Maybe Rider -> Int -> IO [UploadRow]
uploadsOf c who rider n = map rowOf <$> query c
  (selectRow <> " WHERE device = ? OR (? IS NOT NULL AND rider = ?) ORDER BY received DESC LIMIT ?")
  [toField who, toField rider, toField rider, toField n]

uploadGpx :: Conn -> Text -> IO (Maybe ByteString)
uploadGpx c uid = (>>= col "gpx") <$> queryOne c "SELECT gpx FROM uploads WHERE id = ?" [toField uid]

-- | Uploads the bot still has to act on: not yet imported, or with gear
-- to put on the run. For the resync.
openUploads :: Conn -> IO [UploadRow]
openUploads c = map rowOf <$> query c
  (selectRow <> " WHERE state IN ('queued', 'importing') OR (state = 'done' AND gear_seq > gear_done) ORDER BY received") []

-- | Every column but the GPX.
selectRow :: Text
selectRow =
  "SELECT id, device, rider, received, name, foil, board, state, source, taken, finished, report,\
  \ gear_seq, gear_done, gear_error FROM uploads"

rowOf :: Row -> UploadRow
rowOf r =
  UploadRow
    { id = col "id" r
    , device = col "device" r
    , rider = col "rider" r
    , received = col "received" r
    , name = col "name" r
    , foil = col "foil" r
    , board = col "board" r
    , state = fromMaybe (dbError ("upload state " <> show stateT)) (parseState stateT)
    , source = col "source" r
    , taken = col "taken" r
    , finished = col "finished" r
    , report = fmap (\t -> fromMaybe (dbError "upload report") (A.decodeStrict (TE.encodeUtf8 t))) (col "report" r)
    , gearSeq = col "gear_seq" r
    , gearDone = col "gear_done" r
    , gearError = col "gear_error" r
    }
  where
    stateT = col "state" r :: Text

-- | A row just written is there: not finding it is a bug.
orMissing :: Maybe UploadRow -> Check UploadRow
orMissing = Right . fromMaybe (dbError "upload missing after a write")

jsonText :: Value -> Text
jsonText = TE.decodeUtf8 . LBS.toStrict . A.encode
