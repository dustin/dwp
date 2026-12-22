-- | Dropping a run's top-speed glitch, or putting the dropped readings
-- back, from the rider's site (dwp #112).
--
-- dwp-api only checks who asks and what for: the device's linked rider,
-- the run's id and the action. It hands the request to the bot on pitrick
-- (@dwp/api/glitch@), which checks the run is that rider's, does what
-- @!glitch@ does (for the reading at the time the rider saw) or
-- @!glitch undo@ does, and republishes. The site sees it done when the
-- run's run.json changes; nothing comes back here.
module API.Glitches
  ( GlitchAction (..)
  , GlitchRequest (..)
  , parseGlitch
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

-- | Leave the reading at this time (epoch seconds) out of the run's top
-- speed, or put back every reading left out.
data GlitchAction = GlitchDrop Int | GlitchRestore
  deriving stock (Eq, Show)

instance ToJSON GlitchAction where
  toJSON = \case
    GlitchDrop _ -> String "drop"
    GlitchRestore -> String "restore"

-- | What the bot hears.
data GlitchRequest = GlitchRequest
  { rider     :: Rider
  , run       :: Text -- ^ the run's id (dwid), lower case
  , action    :: GlitchAction
  , device    :: Device -- ^ the one that asked
  , requested :: Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON GlitchRequest where
  toJSON r = object
    (["rider" .= r.rider, "run" .= r.run, "action" .= r.action, "device" .= r.device, "requested" .= r.requested]
     <> reading r.action)
    where
      reading = \case
        GlitchDrop t -> ["at" .= t]
        GlitchRestore -> []

-- | The run and the action from a signed body: {run, action}, and for
-- action drop, {at}: the reading's time in epoch seconds.
parseGlitch :: Object -> Check (Text, GlitchAction)
parseGlitch o = (,)
  <$> orRefuse "run is a run's id" (field "run" o >>= asText >>= runId)
  <*> orRefuse "action is restore, or drop with the reading's time at (epoch seconds)"
        (field "action" o >>= asText >>= actionOf)
  where
    runId t
      | T.length t == 36 && T.all (\c -> isHexDigit c || c == '-') t = Just (T.toLower t)
      | otherwise = Nothing
    actionOf = \case
      "drop" -> GlitchDrop <$> (field "at" o >>= asInt)
      "restore" -> Just GlitchRestore
      _ -> Nothing
