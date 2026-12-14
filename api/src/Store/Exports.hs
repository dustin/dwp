-- | The exports table: a device asks, the bot moves
-- the export on, and push tells the device once it's finished.
module Store.Exports
  ( requestExport
  , moveExport
  , exportRow
  , latestExport
  , openExports
  , unnotified
  , markNotified
  ) where

import           API.Check
import           API.Exports
import           API.Push         (Target (..), parsePlatform, platformText)
import           API.Types        (Device, Rider)
import           API.Units        (Timestamp (..))
import           Data.Aeson       (Object)
import           Data.Maybe       (fromMaybe, listToMaybe)
import           Data.Text        (Text)
import qualified Data.Text        as T
import qualified Data.UUID        as UUID
import qualified Data.UUID.V4     as UUID4
import           Database.SQLite3 (SQLData)
import           Store.Db
import           Store.Events     (riderOf)

-- | Ask for an export of the device's rider. Asking again while one is
-- queued or building returns that one, now with this device's push
-- target. Only a linked device can ask, and that's checked before its
-- push fields (@push@).
requestExport :: Conn -> Device -> Check (Maybe Target) -> Timestamp -> IO (Check ExportRow)
requestExport c who push now = riderOf c who >>= \case
  Nothing -> pure (refuse "this device isn't linked to a rider yet")
  Just rider -> case push of
    Left why -> pure (Left why)
    Right t -> do
      old <- listToMaybe . map rowOf <$> query c
        "SELECT * FROM exports WHERE rider = ? AND state IN ('queued', 'building') ORDER BY requested DESC LIMIT 1"
        [toField rider]
      eid <- case old of
        Just e -> e.id <$ execute c "UPDATE exports SET device = ?, platform = ?, app = ?, token = ? WHERE id = ?"
          (toField who : targetFields t <> [toField e.id])
        Nothing -> do
          eid <- T.filter (/= '-') . UUID.toText <$> UUID4.nextRandom
          execute c "INSERT INTO exports(id, device, rider, requested, state, platform, app, token) VALUES (?, ?, ?, ?, 'queued', ?, ?, ?)"
            ([toField eid, toField who, toField rider, toField now] <> targetFields t)
          pure eid
      Right . fromMaybe (dbError "export missing after a write") <$> exportRow c eid

targetFields :: Maybe Target -> [SQLData]
targetFields t = [toField (platformText . (.platform) <$> t), toField ((.app) <$> t), toField ((.token) <$> t)]

-- | The bot moves an export on (its command: @state@, and for done @url@,
-- @expires@, @runs@, @size@, for failed @why@): building, then done or
-- failed.
moveExport :: Conn -> Text -> Object -> Timestamp -> IO (Check ExportRow)
moveExport c eid report now = exportRow c eid >>= \case
  Nothing -> pure (refuse "no such export")
  Just e -> case field "state" report >>= asText >>= parseExportState >>= \to -> (to,) <$> exportMovesFrom to of
    Nothing -> pure (refuse "state is one of building, done, failed")
    Just (to, from)
      | e.state `notElem` from -> pure (refuse ("it's " <> exportStateText e.state <> ", so it can't be " <> exportStateText to))
      | otherwise -> case to of
          ExBuilding -> done [("state = 'building', taken = ?", [toField now])]
          ExDone -> case (field "url" report >>= asText >>= keep https, field "expires" report >>= asNumber) of
            (Nothing, _) -> pure (refuse "url is the https link")
            (_, Nothing) -> pure (refuse "expires is unix seconds")
            (Just url, Just ex) -> done
              [ ( "state = 'done', finished = ?, url = ?, expires = ?, runs = ?, size = ?"
                , [toField now, toField url, toField (Timestamp ex), toField (field "runs" report >>= asInt), toField (field "size" report >>= asInt)] ) ]
          _ -> done [("state = 'failed', finished = ?, why = ?", [toField now, toField (T.take 500 (fromMaybe "it didn't work" (field "why" report >>= asText >>= keep (not . T.null))))])]
  where
    https u = "https://" `T.isPrefixOf` u && T.length u <= 2000
    done sets = do
      mapM_ (\(s, ps) -> execute c ("UPDATE exports SET " <> s <> " WHERE id = ?") (ps <> [toField eid])) sets
      Right . fromMaybe (dbError "export missing after a write") <$> exportRow c eid

exportRow :: Conn -> Text -> IO (Maybe ExportRow)
exportRow c eid = fmap rowOf <$> queryOne c "SELECT * FROM exports WHERE id = ?" [toField eid]

-- | A rider's latest export.
latestExport :: Conn -> Rider -> IO (Maybe ExportRow)
latestExport c rider = fmap rowOf <$> queryOne c "SELECT * FROM exports WHERE rider = ? ORDER BY requested DESC LIMIT 1" [toField rider]

-- | Exports not yet finished, for the resync.
openExports :: Conn -> IO [ExportRow]
openExports c = map rowOf <$> query c "SELECT * FROM exports WHERE state IN ('queued', 'building') ORDER BY requested" []

-- | Finished exports whose device hasn't been told.
unnotified :: Conn -> IO [ExportRow]
unnotified c = map rowOf <$> query c "SELECT * FROM exports WHERE state IN ('done', 'failed') AND notified = 0" []

markNotified :: Conn -> Text -> IO ()
markNotified c eid = execute c "UPDATE exports SET notified = 1 WHERE id = ?" [toField eid]

rowOf :: Row -> ExportRow
rowOf r =
  ExportRow
    { id = col "id" r
    , device = col "device" r
    , rider = col "rider" r
    , requested = col "requested" r
    , state = fromMaybe (dbError ("export state " <> show st)) (parseExportState st)
    , taken = col "taken" r
    , finished = col "finished" r
    , push = Target <$> (col "platform" r >>= parsePlatform) <*> col "app" r <*> col "token" r
    , url = col "url" r
    , expires = col "expires" r
    , runs = col "runs" r
    , size = col "size" r
    , why = col "why" r
    , notified = col "notified" r
    }
  where
    st = col "state" r :: Text
