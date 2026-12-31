-- | The units a person reads numbers in (dwp #255): how they view the site
-- and the apps, never how anyone else's runs look to others. One setting
-- for all of a person's devices. The choices and defaults are
-- testcases/units.json's; the apps and the web convert, dwp-api only keeps
-- the choice.
module API.DisplayUnits
  ( DisplayUnits (..)
  , choices
  , defaults
  , parseUnits
  , cleanUnits
  , decodeUnits
  , encodeUnits
  , maxBody
  ) where

import           API.Check            (Check, asObject, asText, field, refuse)
import           Data.Aeson           (Object, ToJSON (..), decodeStrict, encode)
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Map.Strict      as M
import           Data.Text            (Text)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE

-- | Every kind with its choice, e.g. wind → "mph".
newtype DisplayUnits = DisplayUnits (M.Map Text Text)
  deriving stock (Eq, Show)

instance ToJSON DisplayUnits where
  toJSON (DisplayUnits m) = toJSON m

-- | A body is a key and seven short words.
maxBody :: Int
maxBody = 2 * 1024

-- | Each kind and its choices, the default first.
choices :: [(Text, [Text])]
choices =
  [ ("wind", ["kn", "mph", "kmh", "ms"])
  , ("speed", ["kmh", "mph", "kn"])
  , ("distance", ["km", "mi", "nm"])
  , ("temperature", ["c", "f"])
  , ("height", ["ft", "m"])
  , ("clock", ["24", "12"])
  , ("date", ["iso", "mdy", "dmy"])
  ]

-- | Every kind at its first choice: how the site read before #255.
defaults :: DisplayUnits
defaults = DisplayUnits (M.fromList [(k, d) | (k, d : _) <- choices])

-- | A body's units, @{units: {wind: "mph", ...}}@: each kind it names must
-- be one of its choices; a kind it leaves out is the default.
parseUnits :: Object -> Check DisplayUnits
parseUnits o = case field "units" o >>= asObject of
  Nothing -> refuse "units must be an object"
  Just u -> DisplayUnits . M.fromList <$> traverse (pick u) choices
  where
    pick u (k, opts) = case field k u of
      Nothing -> Right (k, firstOf opts)
      Just v
        | Just t <- asText v, t `elem` opts -> Right (k, t)
        | otherwise -> refuse (k <> " must be one of " <> T.intercalate ", " opts)

-- | Units as kept: a known choice stays, anything else is the default.
cleanUnits :: Object -> DisplayUnits
cleanUnits u = DisplayUnits (M.fromList [(k, pick opts (field k u >>= asText)) | (k, opts) <- choices])
  where
    pick opts = \case
      Just t | t `elem` opts -> t
      _ -> firstOf opts

-- | The stored text back to units (unreadable: the defaults).
decodeUnits :: Text -> DisplayUnits
decodeUnits t = maybe defaults cleanUnits (decodeStrict (TE.encodeUtf8 t) >>= asObject)

-- | Units as stored: a JSON object.
encodeUnits :: DisplayUnits -> Text
encodeUnits = TE.decodeUtf8 . LBS.toStrict . encode

firstOf :: [Text] -> Text
firstOf = \case
  d : _ -> d
  [] -> ""
