-- | Health extras from the phone apps: what Apple
-- Health or Health Connect knows about a workout that a GPX doesn't carry
-- (resting heart rate, recovery, energy, water temperature, effort, heart
-- rate zones), and what explains a recording's gaps: the workout's kind,
-- its events (pauses, segments) and where Health's heart rate stops. The phone sends each recent workout's extras, and again when
-- they change; the last send wins. The dwp database matches a workout to
-- the run it overlaps most, so nothing here knows the runs.
module API.Health
  ( WorkoutReq (..)
  , parseWorkouts
  , WorkoutRow (..)
  , maxBody
  , maxWorkouts
  ) where

import           API.Check
import           API.Time          (IsoProblem (..), isoFull, parseIso)
import           Control.Monad     ((>=>))
import           Data.Aeson        (Object, ToJSON (..), Value (..), object,
                                    (.=))
import qualified Data.Aeson.Key    as K
import qualified Data.Aeson.KeyMap as KM
import           Data.Char         (isAsciiLower, isAsciiUpper, isDigit)
import           Data.Maybe        (catMaybes)
import           Data.Text         (Text)
import qualified Data.Text         as T
import           Data.Time         (NominalDiffTime, UTCTime, ZonedTime,
                                    addUTCTime, nominalDay, zonedTimeToUTC)

maxBody, maxWorkouts :: Int
maxBody = 256 * 1024
maxWorkouts = 50

-- | Workouts older than this are refused.
maxAge :: NominalDiffTime
maxAge = 400 * nominalDay

-- | One workout's extras, checked. @start@ and @end@ are kept as the phone
-- wrote them, with their offset; @extras@ holds only the known keys.
data WorkoutReq = WorkoutReq {id :: Text, start :: Text, end :: Text, source :: Maybe Text, extras :: Object}
  deriving stock (Eq, Show)

-- | A signed @POST /app/health-extras@ body's workouts.
parseWorkouts :: UTCTime -> Object -> Check [WorkoutReq]
parseWorkouts now o = do
  ws <- orRefuse ("workouts is a list of at most " <> T.pack (show maxWorkouts))
    (field "workouts" o >>= asList >>= keep ((<= maxWorkouts) . length))
  traverse (workout now) ws

workout :: UTCTime -> Value -> Check WorkoutReq
workout now v = do
  w <- orRefuse "each workout has an id" (asObject v)
  wid <- orRefuse "each workout has an id" (field "id" w >>= asText >>= keep idOk)
  start <- time "start" (field "start" w)
  end <- time "end" (field "end" w)
  require (inRange (zonedTimeToUTC start) (zonedTimeToUTC end)) "start and end are out of range"
  source <- traverse (orRefuse "source is a name" . (asText >=> keep ((<= 60) . T.length))) (field "source" w)
  ex <- extrasOf (field "extras" w)
  pure WorkoutReq {id = wid, start = isoFull start, end = isoFull end, source, extras = ex}
  where
    idOk t = T.length t >= 8 && T.length t <= 80 && T.all (\c -> isAsciiLower c || isAsciiUpper c || isDigit c || c `elem` ("._:-" :: String)) t
    inRange s e = s < e && e <= addUTCTime (12 * 3600) s && s >= addUTCTime (negate maxAge) now
    require ok why = if ok then Right () else refuse why

-- | An ISO time with an offset.
time :: Text -> Maybe Value -> Check ZonedTime
time what v = case parseIso <$> (v >>= asText) of
  Just (Right z)       -> Right z
  Just (Left NoOffset) -> refuse (what <> " needs an offset")
  _                    -> refuse (what <> " is an ISO time")

-- | The extras a workout may carry, each in its range.
extrasOf :: Maybe Value -> Check Object
extrasOf v = do
  x <- orRefuse "extras is an object" (v >>= asObject)
  nums <- traverse (\(k, lo, hi) -> fmap (k,) <$> number lo hi k (field k x)) numbers
  zones <- traverse zonesOf (field "zones" x)
  activity <- traverse (orRefuse "activity is a name" . (asText >=> keep (\a -> not (T.null a) && T.length a <= 40))) (field "activity" x)
  events <- traverse eventsOf (field "events" x)
  gaps <- traverse gapsOf (field "hr_gaps" x)
  pure (KM.fromList [ (K.fromText k, val)
                    | (k, val) <- catMaybes nums
                        <> catMaybes [("zones",) <$> zones, ("activity",) . String <$> activity, ("events",) <$> events, ("hr_gaps",) <$> gaps] ])
  where
    numbers =
      [ ("resting_hr", 20, 150), ("hr_recovery", -50, 150), ("active_kcal", 0, 20000)
      , ("water_temp_c", -5, 45), ("effort", 0, 10) ]

-- | Up to ten zones, each @{lower, upper, seconds}@ (an end may be null).
zonesOf :: Value -> Check Value
zonesOf v = do
  zs <- orRefuse "zones is a list of up to 10 zones" (asList v >>= keep (\l -> not (null l) && length l <= 10))
  zones <- traverse (orRefuse "a zone is an object" . asObject) zs
  Array . foldMap pure <$> traverse zone zones
  where
    zone z = do
      lower <- number 20 250 "a zone's lower" (field "lower" z)
      upper <- number 20 250 "a zone's upper" (field "upper" z)
      seconds <- number 0 (7 * 86400) "a zone's seconds" (field "seconds" z)
      pure (object ["lower" .= lower, "upper" .= upper, "seconds" .= seconds])

-- | Up to 200 workout events, each @{t, type}@: epoch seconds and a name.
eventsOf :: Value -> Check Value
eventsOf v = do
  es <- orRefuse "events is a list of up to 200 events" (asList v >>= keep ((<= 200) . length))
  Array . foldMap pure <$> traverse event es
  where
    event e = do
      o <- orRefuse "an event is an object" (asObject e)
      t <- orRefuse "an event's t is epoch seconds" (field "t" o >>= asNumber >>= keep epochOk)
      kind <- orRefuse "an event's type is a name" (field "type" o >>= asText >>= keep (\k -> not (T.null k) && T.length k <= 40))
      pure (object ["t" .= t, "type" .= kind])

-- | Up to 200 heart rate gaps, each @[from, to]@ in epoch seconds.
gapsOf :: Value -> Check Value
gapsOf v = do
  gs <- orRefuse "hr_gaps is a list of up to 200 gaps" (asList v >>= keep ((<= 200) . length))
  Array . foldMap pure <$> traverse gap gs
  where
    gap g = orRefuse "a heart rate gap is [from, to] in epoch seconds" do
      [a, b] <- asList g
      from <- asNumber a >>= keep epochOk
      to <- asNumber b >>= keep epochOk
      if from <= to then Just (toJSON [from, to]) else Nothing

-- | Epoch seconds from 2000 to 2100.
epochOk :: Double -> Bool
epochOk t = t >= 946684800 && t <= 4102444800

-- | A number in a range, or nothing when it's missing.
number :: Double -> Double -> Text -> Maybe Value -> Check (Maybe Value)
number lo hi what = \case
  Nothing -> Right Nothing
  Just v@(Number _) | Just x <- asNumber v, lo <= x, x <= hi -> Right (Just v)
  Just _ -> refuse (what <> " is a number from " <> shown lo <> " to " <> shown hi)
  where
    shown x = T.pack (show (round x :: Int))

-- | A workout_health row, as the sync sends it.
data WorkoutRow = WorkoutRow
  { rider    :: Text
  , workout  :: Text
  , start    :: Text
  , end      :: Text
  , source   :: Maybe Text
  , extras   :: Value
  , received :: Text
  , seq      :: Int
  }
  deriving stock (Eq, Show)

instance ToJSON WorkoutRow where
  toJSON w = object
    [ "rider" .= w.rider, "workout" .= w.workout, "start" .= w.start, "end" .= w.end, "source" .= w.source
    , "extras" .= w.extras, "received" .= w.received, "seq" .= w.seq ]
