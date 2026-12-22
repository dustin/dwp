-- | Changing a run's gear from a rider's site (dwp #97): the first thing
-- the web signs in for.
--
-- dwp-api only checks who asks and what for: the device's linked rider,
-- the run's id, a gear kind and a name. It hands the request to the bot on
-- pitrick (@dwp/api/run-gear@), which checks the run is that rider's,
-- matches the name as @!gear@ does (a piece of the name, @new <name>@ for
-- gear nobody has yet, @unspecified@ for none) and republishes. The site
-- sees it done when the run's runs.csv changes; nothing comes back here.
module API.RunGear
  ( RunGearRequest (..)
  , parseRunGear
  , maxBody
  ) where

import           API.Check  (Check, asText, field, keep, orRefuse)
import           API.Types  (Device, Rider)
import           API.Units  (Timestamp)
import           Data.Aeson (Object, ToJSON (..), object, (.=))
import           Data.Char  (isAsciiLower, isControl, isHexDigit)
import           Data.Text  (Text)
import qualified Data.Text  as T

maxBody :: Int
maxBody = 4 * 1024

-- | What the bot hears.
data RunGearRequest = RunGearRequest
  { rider     :: Rider
  , run       :: Text -- ^ the run's id (dwid), lower case
  , kind      :: Text -- ^ a gear kind (gear_kinds), which the bot checks
  , name      :: Text -- ^ as the rider wrote or picked it
  , device    :: Device -- ^ the one that asked
  , requested :: Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON RunGearRequest where
  toJSON r = object
    [ "rider" .= r.rider, "run" .= r.run, "kind" .= r.kind, "name" .= r.name
    , "device" .= r.device, "requested" .= r.requested ]

-- | The run, the kind and the name from a signed body: {run, kind, name}.
parseRunGear :: Object -> Check (Text, Text, Text)
parseRunGear o = (,,)
  <$> orRefuse "run is a run's id" (field "run" o >>= asText >>= runId)
  <*> orRefuse "kind is a kind of gear, like foil or board" (field "kind" o >>= asText >>= keep kindShaped . T.toLower)
  <*> orRefuse "name is the gear's name, up to 80 characters" (field "name" o >>= asText >>= keep nameShaped . T.strip)
  where
    runId t
      | T.length t == 36 && T.all (\c -> isHexDigit c || c == '-') t = Just (T.toLower t)
      | otherwise = Nothing
    kindShaped t = not (T.null t) && T.length t <= 20 && T.all (\c -> isAsciiLower c || c == '_') t
    nameShaped t = not (T.null t) && T.length t <= 80 && not (T.any isControl t)
