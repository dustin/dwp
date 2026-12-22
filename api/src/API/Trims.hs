-- | Undoing or redoing a run's trim from the apps' run page (dwp #142).
--
-- dwp-api only checks who asks and what for: the device's linked rider,
-- the run's id and the action. It hands the request to the bot on pitrick
-- (@dwp/api/trim@), which checks the run is that rider's, does what
-- @!trim undo@ or @!trim auto@ does, and republishes. The apps see it done
-- when the run's run.json changes; nothing comes back here.
module API.Trims
  ( TrimAction (..)
  , TrimRequest (..)
  , parseTrim
  , maxBody
  ) where

import           API.Check  (Check, asText, field, orRefuse)
import           API.Types  (Device, Rider)
import           API.Units  (Timestamp)
import           Data.Aeson (Object, ToJSON (..), Value (..), object, (.=))
import           Data.Char  (isHexDigit)
import           Data.Text  (Text)
import qualified Data.Text  as T

maxBody :: Int
maxBody = 4 * 1024

-- | Keep the whole run, or trim it again where it starts or ends on land.
data TrimAction = TrimUndo | TrimAuto
  deriving stock (Eq, Show)

instance ToJSON TrimAction where
  toJSON = \case
    TrimUndo -> String "undo"
    TrimAuto -> String "auto"

-- | What the bot hears.
data TrimRequest = TrimRequest
  { rider     :: Rider
  , run       :: Text -- ^ the run's id (dwid), lower case
  , action    :: TrimAction
  , device    :: Device -- ^ the one that asked
  , requested :: Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON TrimRequest where
  toJSON r = object
    ["rider" .= r.rider, "run" .= r.run, "action" .= r.action, "device" .= r.device, "requested" .= r.requested]

-- | The run and the action from a signed body: {run, action}.
parseTrim :: Object -> Check (Text, TrimAction)
parseTrim o = (,)
  <$> orRefuse "run is a run's id" (field "run" o >>= asText >>= runId)
  <*> orRefuse "action is undo or auto" (field "action" o >>= asText >>= actionOf)
  where
    runId t
      | T.length t == 36 && T.all (\c -> isHexDigit c || c == '-') t = Just (T.toLower t)
      | otherwise = Nothing
    actionOf = \case
      "undo" -> Just TrimUndo
      "auto" -> Just TrimAuto
      _ -> Nothing
