-- | The workout_health table: a rider's workouts'
-- extras, each change numbered (@seq@) for the sync.
module Store.Health
  ( storeWorkouts
  , workoutsAfter
  ) where

import           API.Check
import           API.Health
import           API.Time             (hstIso)
import           API.Types            (Device)
import           Control.Monad        (unless)
import           Data.Aeson           (Value (..))
import qualified Data.Aeson           as A
import qualified Data.ByteString.Lazy as LBS
import           Data.Foldable        (for_)
import           Data.Maybe           (fromMaybe)
import           Data.Text            (Text)
import qualified Data.Text.Encoding   as TE
import           Data.Time            (UTCTime)
import           Store.Db
import           Store.Events         (riderOf)

-- | Store a device's workouts, as its rider's. Answers every id sent, so
-- the app can forget them, changed or not; an unchanged one keeps its seq.
-- Only a linked device sends them, and that's checked before the workouts.
storeWorkouts :: Conn -> Device -> Check [WorkoutReq] -> UTCTime -> IO (Check [Text])
storeWorkouts c who ws now = riderOf c who >>= \case
  Nothing -> pure (refuse "this device isn't linked to a rider yet")
  Just rider -> case ws of
    Left why -> pure (Left why)
    Right workouts -> do
      for_ workouts \w -> do
        old <- queryOne c "SELECT start, \"end\", source, extras FROM workout_health WHERE rider = ? AND workout = ?"
          [toField rider, toField w.id]
        unless (fmap same old == Just (w.start, w.end, w.source, extrasText w)) do
          next <- maybe (1 :: Int) (col "next") <$> queryOne c "SELECT coalesce(max(seq), 0) + 1 AS next FROM workout_health" []
          execute c
            "INSERT OR REPLACE INTO workout_health(rider, workout, person, start, \"end\", source, extras, received, seq)\
            \ VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
            [ toField rider, toField w.id, toField who, toField w.start, toField w.end, toField w.source
            , toField (extrasText w), toField (hstIso now), toField next ]
      pure (Right (map (.id) workouts))
  where
    same r = (col "start" r, col "end" r, col "source" r, col "extras" r)

-- | The extras as stored: compact JSON, keys sorted, so the same extras
-- sent again are the same text.
extrasText :: WorkoutReq -> Text
extrasText w = TE.decodeUtf8 (LBS.toStrict (A.encode (Object w.extras)))

-- | For the sync: workouts changed after a seq, oldest change first.
workoutsAfter :: Conn -> Int -> Int -> IO [WorkoutRow]
workoutsAfter c after limit = map rowOf <$> query c "SELECT * FROM workout_health WHERE seq > ? ORDER BY seq LIMIT ?" [toField after, toField limit]
  where
    rowOf r =
      WorkoutRow
        { rider = col "rider" r
        , workout = col "workout" r
        , start = col "start" r
        , end = col "end" r
        , source = col "source" r
        , extras = fromMaybe (dbError "workout extras") (A.decodeStrict (TE.encodeUtf8 (col "extras" r)))
        , received = col "received" r
        , seq = col "seq" r
        }
