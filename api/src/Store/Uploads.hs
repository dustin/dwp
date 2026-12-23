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
  , requeueDue
  , requeueFailed
  , keptUploads
  , reimportDone
  , dropOldGpx
  , retryMine
  , settleOld
  ) where

import           API.Check
import           API.Time             (hstIso, isoUtc)
import           API.Types            (Device, Rider)
import           API.Uploads
import           Control.Monad         (when)
import           Data.Aeson           (Value (..))
import qualified Data.Aeson           as A
import qualified Data.Aeson.KeyMap    as KM
import           Data.ByteString      (ByteString)
import qualified Data.ByteString.Lazy as LBS
import           Data.Foldable         (for_)
import           Data.Maybe           (catMaybes, fromMaybe, isJust, listToMaybe)
import           Data.Text            (Text)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE
import           Data.Time            (NominalDiffTime, UTCTime, addUTCTime,
                                       diffUTCTime)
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
          "INSERT OR IGNORE INTO uploads(id, device, rider, received, name, foil, board, gpx, state, source, tries, app)\
          \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'queued', ?, 1, ?)"
          [ toField uid, toField who, toField r, toField at, toField q.name, toField q.foil, toField q.board
          , toField q.gpx, toField q.source, toField q.app ]

-- | New foil and board from a device of the upload's rider. Queued: the
-- bot takes the gear as it is then. Importing or done: it waits to be put
-- on the run. Failed with a try coming: nothing to do, it will take the new
-- gear with it. Failed with no try coming: queued again, since the rider
-- may have changed the very gear the import refused, and a foil named to
-- nobody is the commonest refusal there is (dwp #84). Only one with its
-- GPX, though: an old trial build's upload is stored failed without one,
-- and queuing it would only fail its way to stuck.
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
      when (u.state == Failed && u.retryAt == Nothing) $ execute c
        "UPDATE uploads SET state = 'queued', tries = tries + 1, retry_at = NULL, stuck = 0\
        \ WHERE id = ? AND gpx IS NOT NULL"
        [toField g.id]
      orMissing <$> uploadRow c g.id
    _ -> pure (refuse "no such upload")

-- | The bot moves an upload on: queued, importing, then done or failed.
-- Taking it (importing) counts every gear change so far as done. Done
-- keeps the GPX (dwp #123): the dwp database it went into can
-- lose it again, when it moves between machines or a copy of it older than
-- the import takes over, and the bot can then import it again (dwp #123).
--
-- A failure is not the end of it (dwp #84): unless the bot says the file is
-- at fault, the next try is scheduled ('retryGap'), and one that's out of
-- tries is stuck. The GPX stays until the upload imports, so a retry can
-- fetch it again.
--
-- An import settles every failed upload of the rider's with the very same
-- file too: a copy sent again ("Try again" in an older app, or the file
-- shared twice) is the same run, so the failure it left is done with the
-- run the copy made, rather than imported all over again.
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
          move u to
          orMissing <$> uploadRow c uid
  where
    target = stateV >>= asText >>= parseState >>= \s -> (s,) <$> movesFrom s
    at = hstIso now
    move u = \case
      Importing -> execute c "UPDATE uploads SET state = 'importing', taken = ?, gear_done = gear_seq WHERE id = ?" [toField at, toField uid]
      Failed -> execute c
        ("UPDATE uploads SET state = 'failed', finished = ?, report = ?, retry_at = ?, stuck = ? WHERE id = ?")
        [ toField at, toField (jsonText (fromMaybe (A.object []) report)), toField (nextTry u)
        , toField (stuckFor report u.tries), toField uid ]
      Done -> do
        execute c
          "UPDATE uploads SET state = 'done', finished = ?, report = ?, gpx = NULL, retry_at = NULL, stuck = 0\
          \ WHERE rider = ? AND state = 'failed' AND id <> ? AND gpx IS NOT NULL\
          \ AND gpx = (SELECT gpx FROM uploads WHERE id = ?)"
          [toField at, toField (jsonText (sameRunAs uid report)), toField u.rider, toField uid, toField uid]
        finish Done
      to -> finish to
    finish to = execute c
      "UPDATE uploads SET state = ?, finished = ?, report = ? WHERE id = ?"
      [toField (stateText to), toField at, toField (jsonText (fromMaybe (A.object []) report)), toField uid]
    -- | The try after this one, when the failure is one worth having again:
    -- a file the bot couldn't use won't have become usable by then.
    nextTry u = fmap (\gap -> hstIso (addUTCTime gap now)) (gapOf u)
    gapOf u = if finalReport report then Nothing else retryGap u.tries
    isObject = \case
      Object _ -> True
      _ -> False

-- | The report of an upload another one imported for it: that one's, and
-- which it was.
sameRunAs :: Text -> Maybe Value -> Value
sameRunAs uid = \case
  Just (Object o) -> Object (KM.insert "sameAs" (String uid) o)
  _ -> A.object ["sameAs" A..= uid]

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

-- | Uploads the bot still has to act on: not yet imported, with gear to put
-- on the run, or out of tries and so to be handed to a person (a bot that
-- was away when one got stuck has not said anything about it yet). For the
-- resync.
openUploads :: Conn -> IO [UploadRow]
openUploads c = map rowOf <$> query c
  (selectRow <> " WHERE state IN ('queued', 'importing') OR (state = 'done' AND gear_seq > gear_done)"
    <> " OR (state = 'failed' AND stuck) ORDER BY received") []

-- | Failed uploads whose try is due, queued again for the bot, and
-- returned as they now are. One transaction, so a tick that runs twice
-- doesn't queue one twice: the earliest due first, and at most so many, so
-- a backlog works off over ticks rather than all at once.
requeueDue :: Conn -> UTCTime -> IO [UploadRow]
requeueDue c now = do
  due <- filter (isDue now) . map rowOf <$> query c
    (selectRow <> " WHERE state = 'failed' AND retry_at IS NOT NULL AND stuck = 0 ORDER BY retry_at LIMIT 100") []
  for_ due \r -> execute c
    "UPDATE uploads SET state = 'queued', tries = tries + 1, retry_at = NULL WHERE id = ?" [toField r.id]
  catMaybes <$> mapM (uploadRow c . (.id)) due
  where
    -- The ORDER BY works on the stored text, which is one fixed format and
    -- so orders as the times do; the comparison reads it back, since `now`
    -- is a time and not text.
    isDue t r = maybe True (<= t) (isoUtc =<< r.retryAt)

-- | Queue failed uploads again for the bot by hand: @Just uid@ for the one
-- with that id, Nothing for every one that has failed and is not being
-- tried again. For a person to ask after a fix of ours (dwp #84); the
-- schedule is 'requeueDue'. Stuck ones are fair game -- someone has looked
-- and is asking -- but the GPX has to still be there, which is what tells a
-- real upload from one of the old trial builds, kept failed and never
-- imported.
requeueFailed :: Conn -> Maybe Text -> IO (Check [UploadRow])
requeueFailed c mid = do
  due <- map rowOf <$> query c
    (selectRow <> " WHERE state = 'failed' AND retry_at IS NULL AND gpx IS NOT NULL"
      <> (if isJust mid then " AND id = ?" else "") <> " ORDER BY received")
    (maybe [] (\uid -> [toField uid]) mid)
  case due of
    [] -> pure (refuse "no failed upload with its GPX to try again")
    _ -> do
      for_ due \r -> execute c
        "UPDATE uploads SET state = 'queued', tries = tries + 1, retry_at = NULL, stuck = 0 WHERE id = ?"
        [toField r.id]
      Right . catMaybes <$> mapM (uploadRow c . (.id)) due

-- | Imported uploads whose GPX is kept, oldest first:
-- the bot looks for their runs in the dwp database and has any it lost
-- imported again (dwp #123). A copy another upload imported for (its
-- report says @sameAs@) is left out: its run is that one's.
keptUploads :: Conn -> IO [UploadRow]
keptUploads c = filter (not . sameAs) . map rowOf <$> query c
  (selectRow <> " WHERE state = 'done' AND gpx IS NOT NULL ORDER BY received") []
  where
    sameAs u = case u.report of
      Just (Object o) -> KM.member "sameAs" o
      _ -> False

-- | The bot asks for an imported upload to be imported again: its run
-- isn't in the dwp database any more (dwp #123). Queued again as a new
-- try, so the bot takes it rather than seeing a resend of one it finished.
-- Only one that's done and still has its GPX.
reimportDone :: Conn -> Text -> IO (Check UploadRow)
reimportDone c uid = uploadRow c uid >>= \case
  Just u | u.state == Done -> do
    execute c
      "UPDATE uploads SET state = 'queued', tries = tries + 1, retry_at = NULL, stuck = 0\
      \ WHERE id = ? AND gpx IS NOT NULL"
      [toField uid]
    uploadRow c uid >>= \case
      Just v | v.state == Queued -> pure (Right v)
      _ -> pure (refuse "its GPX is no longer kept")
  Just u -> pure (refuse ("it's " <> stateText u.state <> ", not done"))
  Nothing -> pure (refuse "no such upload")

-- | Drop the GPX of uploads imported longer ago than 'keepGpx': how many.
-- Nothing calls it: Dustin wants users' data kept (2026-12-22).
dropOldGpx :: Conn -> UTCTime -> IO Int
dropOldGpx c now = do
  old <- query c "SELECT id FROM uploads WHERE state = 'done' AND gpx IS NOT NULL AND finished < ?" [toField before]
  execute c "UPDATE uploads SET gpx = NULL WHERE state = 'done' AND gpx IS NOT NULL AND finished < ?" [toField before]
  pure (length old)
  where
    -- stored text in one fixed format, so it orders as the times do
    before = hstIso (addUTCTime (negate keepGpx) now)

-- | How long an imported upload's GPX is kept: long enough for a database
-- that lost the run to be back and the bot to have looked (dwp #123).
keepGpx :: NominalDiffTime
keepGpx = 30 * 86400

-- | Every column but the GPX.
selectRow :: Text
selectRow =
  "SELECT id, device, rider, received, name, foil, board, state, source, taken, finished, report,\
  \ gear_seq, gear_done, gear_error, tries, retry_at, stuck FROM uploads"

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
    , tries = col "tries" r
    , retryAt = col "retry_at" r
    , stuck = col "stuck" r
    }
  where
    stateT = col "state" r :: Text

-- | A row just written is there: not finding it is a bug.
orMissing :: Maybe UploadRow -> Check UploadRow
orMissing = Right . fromMaybe (dbError "upload missing after a write")

jsonText :: Value -> Text
jsonText = TE.decodeUtf8 . LBS.toStrict . A.encode

-- | A device of the upload's rider asks for its failed upload to be tried
-- again ("Try again", dwp #84): queued at once, the same upload rather than
-- a copy, so nothing is imported twice. The device sends its GPX along: it
-- goes in only when the server no longer has one (an upload from before
-- GPX was kept, or an old trial build's). Not failed: nothing to do, and
-- the reply says how it stands.
retryMine :: Conn -> Device -> Text -> Maybe ByteString -> IO (Check UploadRow)
retryMine c who uid sent = do
  rider <- riderOf c who
  uploadRow c uid >>= \case
    Just u | mine who rider u -> do
      when (u.state == Failed) do
        for_ sent \g -> execute c "UPDATE uploads SET gpx = ? WHERE id = ? AND gpx IS NULL" [toField g, toField uid]
        execute c
          "UPDATE uploads SET state = 'queued', tries = tries + 1, retry_at = NULL, stuck = 0\
          \ WHERE id = ? AND gpx IS NOT NULL"
          [toField uid]
      orMissing <$> uploadRow c uid
    _ -> pure (refuse "no such upload")

-- | At startup: failures from before uploads were tried again (dwp #84).
--
-- First the ones a copy imported for since, whatever their tries: the same
-- rider's file under the same name, sent again and done within a few days. Their GPX is kept, as
-- the name is all that ties them. Only before the copies were caught as
-- they import ('moveUpload'), which needs the file itself.
--
-- Then every other failure that still has its GPX and wasn't the file's
-- fault gets one try now, under the schedule. Nothing made since can be
-- left that way, so this finds nothing once they've been tried.
settleOld :: Conn -> UTCTime -> IO ()
settleOld c now = do
  failed <- map rowOf <$> query c (selectRow <> " WHERE state = 'failed'") []
  copies <- map rowOf <$> query c (selectRow <> " WHERE state = 'done' AND received < ? ORDER BY received") [toField copiesBefore]
  for_ failed \u -> case copyOf u copies of
    Just d -> execute c "UPDATE uploads SET state = 'done', finished = ?, report = ?, retry_at = NULL, stuck = 0 WHERE id = ?"
      [toField (hstIso now), toField (jsonText (sameRunAs d.id d.report)), toField u.id]
    Nothing | not (finalReport u.report) && not u.stuck && u.retryAt == Nothing -> execute c
      "UPDATE uploads SET retry_at = ? WHERE id = ? AND gpx IS NOT NULL" [toField (hstIso now), toField u.id]
    Nothing -> pure ()
  where
    copyOf u = listToMaybe . filter \d ->
      d.rider == u.rider && d.name == u.name && u.received < copiesBefore && within u.received d.received
    within a b = case (isoUtc a, isoUtc b) of
      (Just t0, Just t1) -> t1 > t0 && diffUTCTime t1 t0 < 3 * 86400
      _ -> False

-- | When copies began to be caught as they import (dwp #84).
copiesBefore :: Text
copiesBefore = "2026-12-16"
