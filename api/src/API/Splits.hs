-- | Splitting a run in two, or joining a split run back up, from the
-- rider's site (dwp #148).
--
-- dwp-api only checks who asks and what for: the device's linked rider,
-- the run's id and the action. It hands the request to the bot on pitrick
-- (@dwp/api/split@), which checks the run is that rider's, does what
-- @!split@ does (at the time the rider picked) or @!unsplit@ does (with
-- the run's first part), and republishes. The site sees it done when the
-- rider's runs.csv changes; nothing comes back here.
module API.Splits
  ( SplitAction (..)
  , SplitRequest (..)
  , parseSplit
  , maxBody
  ) where

import           API.Check  (Check, asInt, asText, field, orRefuse)
import           API.Types  (Device, Rider)
import           API.Units  (Timestamp)
import           Data.Aeson (Object, ToJSON (..), Value (..), object, (.=))
import           Data.Char  (isHexDigit)
import           Data.Text  (Text)
import qualified Data.Text  as T

maxBody :: Int
maxBody = 4 * 1024

-- | Split the run at this time (epoch seconds), or join it with the run
-- split off it.
data SplitAction = SplitAt Int | Join
  deriving stock (Eq, Show)

instance ToJSON SplitAction where
  toJSON = \case
    SplitAt _ -> String "split"
    Join -> String "join"

-- | What the bot hears.
data SplitRequest = SplitRequest
  { rider     :: Rider
  , run       :: Text -- ^ the run's id (dwid), lower case; for join, the first part
  , action    :: SplitAction
  , device    :: Device -- ^ the one that asked
  , requested :: Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON SplitRequest where
  toJSON r = object
    (["rider" .= r.rider, "run" .= r.run, "action" .= r.action, "device" .= r.device, "requested" .= r.requested]
     <> at r.action)
    where
      at = \case
        SplitAt t -> ["at" .= t]
        Join -> []

-- | The run and the action from a signed body: {run, action}, and for
-- action split, {at}: where to split, in epoch seconds.
parseSplit :: Object -> Check (Text, SplitAction)
parseSplit o = (,)
  <$> orRefuse "run is a run's id" (field "run" o >>= asText >>= runId)
  <*> orRefuse "action is join, or split with where to split at (epoch seconds)"
        (field "action" o >>= asText >>= actionOf)
  where
    runId t
      | T.length t == 36 && T.all (\c -> isHexDigit c || c == '-') t = Just (T.toLower t)
      | otherwise = Nothing
    actionOf = \case
      "split" -> SplitAt <$> (field "at" o >>= asInt)
      "join" -> Just Join
      _ -> Nothing
