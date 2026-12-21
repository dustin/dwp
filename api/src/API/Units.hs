-- | What the API's plain numbers mean. On the wire each is a JSON number,
-- as the apps and the Python server send them; in here each has its own
-- type, so an epoch time can't be passed where a speed or a degree goes.
module API.Units
  ( Timestamp (..)
  , timestamp
  , utcTime
  , elapsed
  , later
  , Latitude (..)
  , Longitude (..)
  , Speed (..)
  ) where

import           Data.Aeson            (FromJSON, ToJSON)
import           Data.Time             (NominalDiffTime, UTCTime)
import           Data.Time.Clock.POSIX (posixSecondsToUTCTime,
                                        utcTimeToPOSIXSeconds)

-- | A moment as Unix epoch seconds (fractions allowed): the live feed's
-- point and message times, a session's start, an export's times. The
-- event log's times are ISO 8601 text and stay 'UTCTime'.
newtype Timestamp = Timestamp Double
  deriving stock (Show)
  deriving newtype (Eq, Ord, FromJSON, ToJSON)

timestamp :: UTCTime -> Timestamp
timestamp = Timestamp . realToFrac . utcTimeToPOSIXSeconds

utcTime :: Timestamp -> UTCTime
utcTime (Timestamp t) = posixSecondsToUTCTime (realToFrac t)

-- | How long from the first to the second.
elapsed :: Timestamp -> Timestamp -> NominalDiffTime
elapsed (Timestamp from) (Timestamp to) = realToFrac (to - from)

-- | A while after a moment.
later :: NominalDiffTime -> Timestamp -> Timestamp
later d (Timestamp t) = Timestamp (t + realToFrac d)

-- | Degrees north.
newtype Latitude = Latitude Double
  deriving stock (Show)
  deriving newtype (Eq, Ord, FromJSON, ToJSON)

-- | Degrees east (Maui's are negative).
newtype Longitude = Longitude Double
  deriving stock (Show)
  deriving newtype (Eq, Ord, FromJSON, ToJSON)

-- | Meters per second, as the devices measure it.
newtype Speed = Speed Double
  deriving stock (Show)
  deriving newtype (Eq, Ord, FromJSON, ToJSON)
