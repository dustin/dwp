-- | The rest of the log, for the dwp database (dwp #179): every table the
-- sync copies that GET /backend/sync doesn't page itself, read a page at a
-- time by GET /backend/table/<name> (db/run-events-sync).
--
-- A keyed table is read in its key's order after the last key the sync
-- has, so nothing is skipped and nothing read twice; a table with no key is
-- small and comes whole every time. For the tables the log deletes from
-- (the live log, push_sent), asking after a key says the database has
-- everything before it, which is what lets 'synced' gate the deletes: a
-- row goes only once the database has it (the upload rule, 2026-12-15).
--
-- Left out: the push tokens (credentials that rotate), replays (copies of
-- runs the database already has), queues (mqtt_outbox), the GPX itself
-- (kept in the originals archive) and admins (admin_log has every change
-- to it, so the database's app_admins view works it out).
module Store.Dump
  ( dumpTable
  , serverNow
  , syncedBefore
  ) where

import           API.Check        (Check, refuse)
import           Data.Aeson       (Value (..), toJSON)
import qualified Data.Aeson.Key   as K
import qualified Data.Aeson.KeyMap as KM
import           Data.Foldable    (for_)
import           Data.Scientific  (toRealFloat)
import           Data.Text        (Text)
import qualified Data.Text        as T
import           Database.SQLite3 (SQLData (..))
import           Store.Db

-- | How a table is read: the rows as a query, its key (none: whole), and
-- whether asking after a key marks the rows before it as synced.
data Spec = Spec {select :: Text, key :: [Text], marks :: Bool}

-- | The tables, by the name the sync asks for. Replays and test runs (the
-- simulator, Test mode) stay out: neither is a run anyone rode.
spec :: Text -> Maybe Spec
spec = \case
  "live_sessions" -> Just (Spec
    "SELECT s.*, coalesce(s.changed, s.last, s.started) AS changed_at FROM live_sessions s WHERE s.replay_of IS NULL AND s.test IS NULL"
    ["changed_at", "id"] True)
  "live_points" -> Just (Spec
    "SELECT p.session, p.t, p.lat, p.lon, p.spd, p.hr, coalesce(p.got, p.t) AS got FROM live_points p\
    \ JOIN live_sessions s ON s.id = p.session WHERE s.replay_of IS NULL AND s.test IS NULL"
    ["got", "session", "t"] True)
  "live_messages" -> Just (Spec
    "SELECT m.session, m.id, m.t, m.text, m.urgent, m.received, coalesce(m.stored, m.received) AS stored, m.extra\
    \ FROM live_messages m JOIN live_sessions s ON s.id = m.session WHERE s.replay_of IS NULL AND s.test IS NULL"
    ["stored", "session", "id"] True)
  "live_hints" -> Just (Spec
    "SELECT h.* FROM live_hints h JOIN live_sessions s ON s.id = h.session WHERE s.replay_of IS NULL AND s.test IS NULL"
    ["stored", "session", "id"] True)
  "live_hint_receipts" -> Just (Spec
    "SELECT r.* FROM live_hint_receipts r JOIN live_sessions s ON s.id = r.session WHERE s.replay_of IS NULL AND s.test IS NULL"
    ["stored", "session", "hint", "state"] True)
  "records" -> Just (Spec "SELECT * FROM records" ["received", "id"] True)
  "run_checks" -> Just (Spec "SELECT * FROM run_checks" ["id"] False)
  "admin_log" -> Just (Spec "SELECT * FROM admin_log" ["id"] False)
  "push_sent" -> Just (Spec "SELECT * FROM push_sent" ["at", "session", "kind"] True)
  "push_devices" -> Just (whole
    "SELECT device, platform, app, started, ended, updated, messages, help, arriving, going,\
    \ unregistered_going, unregistered_started, unregistered_ended, unregistered_messages, unregistered_help,\
    \ runs, activities, unregistered_runs, unregistered_activities, conditions_kihei, conditions_ns FROM push_devices")
  "push_asks" -> Just (whole "SELECT * FROM push_asks")
  "exports" -> Just (whole
    "SELECT id, device, rider, requested, state, taken, finished, platform, app, url, expires, runs, size, why, notified FROM exports")
  "device_calls" -> Just (whole "SELECT * FROM device_calls")
  "display_units" -> Just (whole "SELECT * FROM display_units")
  "uploads" -> Just (whole
    "SELECT id, device, rider, received, name, foil, board, state, taken, finished, report, tries, retry_at, stuck,\
    \ source, gear_seq, gear_done, gear_error, app, gpx IS NOT NULL AS gpx_kept FROM uploads")
  _ -> Nothing
  where
    whole sql = Spec sql [] False

-- | A page of a table: the rows after @after@ (a key, or [] from the
-- start), at most @limit@, as JSON objects. A whole table ignores both.
dumpTable :: Conn -> Text -> [Value] -> Int -> IO (Check [Value])
dumpTable c name after limit = case spec name of
  Nothing -> pure (refuse ("no table " <> name))
  Just s
    | null s.key -> Right . map rowValue <$> query c s.select []
    | null after -> Right . map rowValue <$> query c (paged s "") [toField limit]
    | length after /= length s.key -> pure (refuse ("after is [" <> T.intercalate ", " s.key <> "]"))
    | otherwise -> case traverse sqlOf after of
        Nothing -> pure (refuse "after holds numbers and strings")
        Just ks -> do
          for_ (take 1 ks) \case
            SQLFloat upto | s.marks -> execute c
              "INSERT INTO synced(name, upto) VALUES (?, ?)\
              \ ON CONFLICT(name) DO UPDATE SET upto = max(upto, excluded.upto)" [toField name, toField upto]
            _ -> pure ()
          Right . map rowValue <$> query c (paged s (" WHERE (" <> keys s <> ") > (" <> marksFor s <> ")")) (ks <> [toField limit])
  where
    paged s whereClause = "SELECT * FROM (" <> s.select <> ")" <> whereClause <> " ORDER BY " <> keys s <> " LIMIT ?"
    keys s = T.intercalate ", " s.key
    marksFor s = T.intercalate ", " ("?" <$ s.key)

-- | A key's part as SQLite compares it.
sqlOf :: Value -> Maybe SQLData
sqlOf = \case
  Number n -> Just (SQLFloat (toRealFloat n))
  String t -> Just (SQLText t)
  _ -> Nothing

-- | A row as a JSON object (no table here reads a blob).
rowValue :: Row -> Value
rowValue = Object . KM.fromList . map (\(k, v) -> (K.fromText k, valueOf v)) . rowPairs
  where
    valueOf = \case
      SQLInteger n -> toJSON n
      SQLFloat x -> toJSON x
      SQLText t -> String t
      SQLNull -> Null
      SQLBlob _ -> Null

-- | The server's clock, in SQL, as epoch seconds (the live log's REAL columns).
serverNow :: Text
serverNow = "((julianday('now') - 2440587.5) * 86400.0)"

-- | SQL for the time before which the database has every row of these
-- tables: NULL (nothing is) until the sync has asked after a key in each.
syncedBefore :: [Text] -> Text
syncedBefore names =
  "(SELECT CASE WHEN count(*) = " <> T.pack (show (length names)) <> " THEN min(upto) END FROM synced WHERE name IN ("
    <> T.intercalate ", " ["'" <> n <> "'" | n <- names] <> "))"
