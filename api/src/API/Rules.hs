-- | What dwp-api accepts, as pure functions (live/run_events.py's rules), so
-- every interpreter of the Store applies the same ones and the tests can
-- check them without a server.
module API.Rules
  ( maxBatch
  , maxDevices
  , maxAge
  , maxAhead
  , claimTtl
  , hst
  , hstDay
  , checkBatch
  , checkEvent
  , checkName
  , acked
  , recentDays
  ) where

import API.Types
import Data.Char (isAsciiLower, isDigit)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time
  ( Day
  , NominalDiffTime
  , TimeZone
  , UTCTime
  , addDays
  , addUTCTime
  , hoursToTimeZone
  , localDay
  , utcToLocalTime
  )

maxBatch, maxDevices :: Int
maxBatch = 100
maxDevices = 4

-- | Signed events older than this, or further ahead than 'maxAhead' (device
-- clocks run a little fast), are refused.
maxAge, maxAhead :: NominalDiffTime
maxAge = 2 * 86400
maxAhead = 10 * 60

-- | A claim nobody answers expires; the app can ask again.
claimTtl :: NominalDiffTime
claimTtl = 24 * 3600

-- | Run keys and "today" are Hawaiʻi days.
hst :: TimeZone
hst = hoursToTimeZone (-10)

hstDay :: UTCTime -> Day
hstDay = localDay . utcToLocalTime hst

-- | A batch is taken whole or not at all.
checkBatch :: UTCTime -> EventBatch -> Either Refusal ()
checkBatch now b = do
  check (length b.events <= maxBatch) ("events must be a list of at most " <> tshow maxBatch)
  check (maybe True ((<= maxDevices) . length) b.devices)
    ("devices is a list of at most " <> tshow maxDevices <> " person hashes")
  mapM_ (checkEvent now) b.events

checkEvent :: UTCTime -> Event -> Either Refusal ()
checkEvent now e = do
  check (e.seq > 0) "seq must be a positive integer"
  check (addUTCTime (negate maxAge) now <= e.ts && e.ts <= addUTCTime maxAhead now) "ts out of range"
  case e.cmd of
    Going -> check (maybe False clock e.at) "going needs at: HH:MM"
    Rate -> check (maybe False (\s -> s >= 0 && s <= 10) e.score) "rate needs score 0-10"
    _ -> pure ()
  where
    clock t = case T.splitOn ":" t of
      [h, m] | T.length h == 2, T.length m == 2, T.all isDigit (h <> m) ->
        read (T.unpack h) < (24 :: Int) && read (T.unpack m) < (60 :: Int)
      _ -> False

-- | A name a device may claim: a riders-table name.
checkName :: Text -> Either Refusal Text
checkName t
  | T.length t >= 2, T.length t <= 20, Just (c, rest) <- T.uncons t, isAsciiLower c
  , T.all (\x -> isAsciiLower x || isDigit x || x == '-') rest = Right t
  | otherwise = Left (Refusal "a name is 2-20 lowercase letters, digits or -")

-- | What to ack: the highest seq the log holds for the device, counting the
-- ignored outcomes, so a device drains them from its outbox.
acked :: Int -> [Event] -> Int
acked stored evs = maximum (stored : map (.seq) evs)

-- | The days whose runs are in 'DeviceState' mine: today and yesterday.
recentDays :: UTCTime -> [Day]
recentDays now = [addDays (-1) d, d]
  where
    d = hstDay now

check :: Bool -> Text -> Either Refusal ()
check ok why = if ok then Right () else Left (Refusal why)

tshow :: Show a => a -> Text
tshow = T.pack . show
