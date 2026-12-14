-- | Checking a request body the way the Python server did, with the same
-- refusals: the apps read some of them (an upload that comes back "isn't
-- linked" waits and is sent again), so their words are part of the API.
--
-- Bodies are read as aeson 'Value's and checked field by field, rather than
-- with derived parsers, because a missing key, a null and a wrong type each
-- have their own answer here, and a refusal names the field.
module API.Check
  ( Check
  , refuse
  , orRefuse
  , asObject
  , field
  , has
  , asInt
  , asNumber
  , asText
  , asList
  , asBool
  , isTrue
  , keep
  , pyRepr
  ) where

import           API.Types         (Refusal (..))
import           Data.Aeson        (Object, Value (..))
import qualified Data.Aeson.Key    as K
import qualified Data.Aeson.KeyMap as KM
import           Data.Int          (Int64)
import           Data.Scientific   (toBoundedInteger, toRealFloat)
import           Data.Text         (Text)
import qualified Data.Text         as T
import qualified Data.Vector       as V

-- | A check that passes with a value or refuses with a reason.
type Check = Either Refusal

refuse :: Text -> Check a
refuse = Left . Refusal

-- | A value, or the refusal when there's none.
orRefuse :: Text -> Maybe a -> Check a
orRefuse why = maybe (refuse why) Right

asObject :: Value -> Maybe Object
asObject = \case
  Object o -> Just o
  _ -> Nothing

-- | A key's value; null counts as missing, as Python's @.get@ had it.
field :: Text -> Object -> Maybe Value
field k o = case KM.lookup (K.fromText k) o of
  Just Null -> Nothing
  v         -> v

-- | Whether the key is there at all, null or not.
has :: Text -> Object -> Bool
has k = KM.member (K.fromText k)

-- | A whole number (not a bool, not 1.5).
asInt :: Value -> Maybe Int
asInt = \case
  Number n -> toBoundedInteger n
  _ -> Nothing

-- | Any number, finite.
asNumber :: Value -> Maybe Double
asNumber = \case
  Number n -> Just (toRealFloat n)
  _ -> Nothing

asText :: Value -> Maybe Text
asText = \case
  String t -> Just t
  _ -> Nothing

asList :: Value -> Maybe [Value]
asList = \case
  Array a -> Just (V.toList a)
  _ -> Nothing

asBool :: Value -> Maybe Bool
asBool = \case
  Bool b -> Just b
  _ -> Nothing

-- | Python's @x is True@: only a JSON true.
isTrue :: Maybe Value -> Bool
isTrue = (== Just (Bool True))

-- | The value if it passes the test.
keep :: (a -> Bool) -> a -> Maybe a
keep ok x = if ok x then Just x else Nothing

-- | How Python's @repr@ shows a value, for refusals that quote one.
pyRepr :: Maybe Value -> Text
pyRepr = \case
  Nothing -> "None"
  Just Null -> "None"
  Just (String s)
    | "'" `T.isInfixOf` s && not ("\"" `T.isInfixOf` s) -> "\"" <> s <> "\""
    | otherwise -> "'" <> T.replace "'" "\\'" s <> "'"
  Just (Bool b) -> if b then "True" else "False"
  -- never 'floatingOrInteger': 1e1000000000 would build a billion-digit Integer
  Just (Number n) -> maybe (pyFloat (toRealFloat n)) (T.pack . show @Int64) (toBoundedInteger n)
  Just _ -> "{...}"
  where
    pyFloat x
      | isInfinite x = if x > 0 then "inf" else "-inf"
      | otherwise = T.pack (show (x :: Double))
