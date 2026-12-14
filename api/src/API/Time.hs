-- | Times as the database and the apps write them: ISO 8601 text with an
-- offset, to the second, the way Python's @isoformat(timespec="seconds")@
-- writes it, and Hawaiʻi time (HST, no daylight saving) for the server's
-- own stamps and for which day a run is on.
module API.Time
  ( hst
  , hstDay
  , hstIso
  , isoSeconds
  , isoFull
  , parseIso
  , IsoProblem (..)
  , isoUtc
  ) where

import           Data.Text                (Text)
import qualified Data.Text                as T
import           Data.Time                (Day, LocalTime (..), TimeZone (..),
                                           UTCTime, ZonedTime (..),
                                           defaultTimeLocale, formatTime,
                                           localDay, localTimeOfDay, todSec,
                                           utcToZonedTime, zonedTimeToLocalTime,
                                           zonedTimeToUTC)
import           Data.Time.Format.ISO8601 (iso8601ParseM)

-- | Hawaiʻi: UTC-10 all year.
hst :: TimeZone
hst = TimeZone (-600) False "HST"

-- | The day it is in Hawaiʻi.
hstDay :: UTCTime -> Day
hstDay = localDay . zonedTimeToLocalTime . utcToZonedTime hst

-- | The server's stamp for a moment: HST, to the second.
hstIso :: UTCTime -> Text
hstIso = isoSeconds . utcToZonedTime hst

-- | To the second, with the offset it has ("+00:00" for UTC).
isoSeconds :: ZonedTime -> Text
isoSeconds = T.pack . formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%Ez"

-- | As Python's plain @isoformat()@: microseconds only when there are some.
isoFull :: ZonedTime -> Text
isoFull z
  | micros == 0 = isoSeconds z
  | otherwise = T.pack (stamp "%Y-%m-%dT%H:%M:%S" <> "." <> pad6 (show micros) <> stamp "%Ez")
  where
    micros = (floor (todSec (localTimeOfDay (zonedTimeToLocalTime z)) * 1_000_000) :: Integer) `mod` 1_000_000
    stamp f = formatTime defaultTimeLocale f z
    pad6 digits = replicate (6 - length digits) '0' <> digits

data IsoProblem = NotIso | NoOffset
  deriving stock (Eq, Show)

-- | An ISO time with its offset ("Z" counts as +00:00).
parseIso :: Text -> Either IsoProblem ZonedTime
parseIso t
  | Just z <- iso8601ParseM s = Right z
  | Just z <- T.stripSuffix "Z" t >>= iso8601ParseM . (<> "+00:00") . T.unpack = Right z
  | Just (_ :: LocalTime) <- iso8601ParseM s = Left NoOffset
  | otherwise = Left NotIso
  where
    s = T.unpack t

-- | A stored ISO time as a moment, for comparing.
isoUtc :: Text -> Maybe UTCTime
isoUtc = either (const Nothing) (Just . zonedTimeToUTC) . parseIso
