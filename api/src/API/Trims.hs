-- | Undoing or redoing a run's trim from the apps' run page (dwp #142),
-- or setting its ends from the rider's site (dwp #112).
--
-- dwp-api only checks who asks and what for: the device's linked rider,
-- the run's id and the action. It hands the request to the bot on pitrick
-- (@dwp/api/trim@), which checks the run is that rider's, does what
-- @!trim undo@, @!trim auto@ or @!trim start/end@ does, and republishes. The apps see it done
-- when the run's run.json changes; nothing comes back here.
module API.Trims
  ( TrimAction (..)
  , TrimRequest (..)
  , parseTrim
  , maxBody
  ) where

import           API.Check  (Check, asInt, asText, field, keep, orRefuse)
import           API.Types  (Device, Rider)
import           API.Units  (Timestamp)
import           Data.Aeson (Object, ToJSON (..), Value (..), object, (.=))
import           Data.Char  (isHexDigit)
import           Data.Text  (Text)
import qualified Data.Text  as T

maxBody :: Int
maxBody = 4 * 1024

-- | Keep the whole run, trim it again where it starts or ends on land, or
-- keep it from one trackpoint's time to another's (epoch seconds).
data TrimAction = TrimUndo | TrimAuto | TrimSet Int Int
  deriving stock (Eq, Show)

instance ToJSON TrimAction where
  toJSON = \case
    TrimUndo -> String "undo"
    TrimAuto -> String "auto"
    TrimSet {} -> String "set"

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
    (["rider" .= r.rider, "run" .= r.run, "action" .= r.action, "device" .= r.device, "requested" .= r.requested]
     <> ends r.action)
    where
      ends = \case
        TrimSet s e -> ["start" .= s, "end" .= e]
        _ -> []

-- | The run and the action from a signed body: {run, action}, and for
-- action set, {start, end} in epoch seconds, start before end.
parseTrim :: Object -> Check (Text, TrimAction)
parseTrim o = (,)
  <$> orRefuse "run is a run's id" (field "run" o >>= asText >>= runId)
  <*> orRefuse "action is undo, auto, or set with start before end (epoch seconds)"
        (field "action" o >>= asText >>= actionOf)
  where
    runId t
      | T.length t == 36 && T.all (\c -> isHexDigit c || c == '-') t = Just (T.toLower t)
      | otherwise = Nothing
    actionOf = \case
      "undo" -> Just TrimUndo
      "auto" -> Just TrimAuto
      "set" -> TrimSet <$> secs "start" <*> secs "end" >>= keep ordered
      _ -> Nothing
    secs k = field k o >>= asInt
    ordered = \case
      TrimSet s e -> s < e
      _ -> False
