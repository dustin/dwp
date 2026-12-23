-- | Adding, renaming, retiring a rider's gear and saying what it's for,
-- from the phone apps' Equipment page (dwp #107).
--
-- dwp-api only checks who asks and the shape of what they ask: the
-- device's linked rider, a gear kind, the gear's name as it is now (or the
-- new one's), and what to change. It hands the request to the bot on
-- pitrick (@dwp/api/gear@), which makes the gear if the rider has none of
-- that kind by that name, applies the changes and republishes. The apps
-- see it done when the rider's gear.csv changes; nothing comes back here.
module API.GearEdits
  ( GearRequest (..)
  , GearChange (..)
  , parseGearEdit
  , maxBody
  ) where

import           API.Check     (Check, asBool, asList, asText, field, keep, orRefuse)
import           API.Types     (Device, Rider)
import           API.Units     (Timestamp)
import           Control.Monad ((>=>))
import           Data.Aeson    (Object, ToJSON (..), Value, object, (.=))
import           Data.Char     (isAsciiLower, isControl)
import           Data.Maybe    (catMaybes)
import           Data.Text     (Text)
import qualified Data.Text     as T

maxBody :: Int
maxBody = 4 * 1024

-- | What to change; Nothing leaves it as it is.
data GearChange = GearChange
  { to         :: Maybe Text -- ^ a new name
  , retired    :: Maybe Bool
  , activities :: Maybe [Text] -- ^ what it's for (activities' slugs); [] is everything
  }
  deriving stock (Eq, Show)

-- | What the bot hears.
data GearRequest = GearRequest
  { rider     :: Rider
  , kind      :: Text -- ^ a gear kind (gear_kinds), which the bot checks
  , name      :: Text -- ^ the gear's name now, or the new gear's
  , change    :: GearChange
  , device    :: Device -- ^ the one that asked
  , requested :: Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON GearRequest where
  toJSON r = object
    ([ "rider" .= r.rider, "kind" .= r.kind, "name" .= r.name
     , "device" .= r.device, "requested" .= r.requested ]
     <> catMaybes
       [ ("to" .=) <$> r.change.to
       , ("retired" .=) <$> r.change.retired
       , ("activities" .=) <$> r.change.activities ])

-- | The kind, the name and the change from a signed body: {kind, name,
-- to?, retired?, activities?}.
parseGearEdit :: Object -> Check (Text, Text, GearChange)
parseGearEdit o = (,,)
  <$> orRefuse "kind is a kind of gear, like foil or board" (field "kind" o >>= asText >>= keep slugShaped . T.toLower)
  <*> orRefuse nameRule (field "name" o >>= asText >>= keep nameShaped . T.strip)
  <*> (GearChange
        <$> optional "to" nameRule (asText >=> keep nameShaped . T.strip)
        <*> optional "retired" "retired is true or false" asBool
        <*> optional "activities" "activities is a list of activities, like sup_foil" (asList >=> traverse (asText >=> keep slugShaped)))
  where
    nameRule = "name is the gear's name, up to 80 characters"
    optional :: Text -> Text -> (Value -> Maybe a) -> Check (Maybe a)
    optional key why parse = maybe (pure Nothing) (fmap Just . orRefuse why . parse) (field key o)
    slugShaped t = not (T.null t) && T.length t <= 20 && T.all (\c -> isAsciiLower c || c == '_') t
    nameShaped t = not (T.null t) && T.length t <= 80 && not (T.any isControl t)
