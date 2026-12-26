-- | A rider's request the backend carries out once (dwp #214): a trim,
-- a run's gear, a glitch, a split, a gear change. Each is kept until
-- dwp-importer answers @done@, and sent again at startup and on its
-- @hello@ until then, so a request in the inbox of a host that went dark
-- isn't lost. The importer remembers which it has done, so a resend after
-- it did one (its answer lost) does nothing.
module API.Requests
  ( RequestRow (..)
  , bodyKey
  , resendDays
  ) where

import           Data.Aeson (Value)
import           Data.Text  (Text)

-- | One open request: its id (the importer's answer names it), its kind
-- (the topic's last level) and what the importer hears.
data RequestRow = RequestRow
  { id   :: Text
  , kind :: Text
  , body :: Value
  }
  deriving stock (Eq, Show)

-- | The message's key for the body: run-gear's is "gear", as it was
-- before requests were kept.
bodyKey :: Text -> Text
bodyKey = \case
  "run-gear" -> "gear"
  k -> k

-- | A request nobody answered in this many days isn't sent again.
resendDays :: Double
resendDays = 7
