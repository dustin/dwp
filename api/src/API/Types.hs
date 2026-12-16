-- | What every part of dwp-api shares: who a device is, a rider, and a
-- refusal. The shapes live with what they're about ("API.Events",
-- "API.Uploads", "API.Exports", "API.Health", "API.Push", "API.Live",
-- "API.State", "API.Bus").
module API.Types
  ( -- * Identity
    Device (..)
  , Rider (..)
  , Refusal (..)
    -- * Whether to tell
  , Notify (..)
  , notifyText
  , notifyOf
  ) where

import           Data.Aeson (FromJSON, ToJSON (..), Value (..))
import           Data.Text  (Text)

-- * Identity

-- | A device: the first 32 hex digits of sha256 of its Ed25519 public key.
-- A rider is a person; a rider carries devices, and one of these is one.
newtype Device = Device Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | A rider's name, as in the dwp database's riders table.
newtype Rider = Rider Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | Why a request was refused: a 400 with @{error}@ on HTTP, @ok: false@ on
-- a bot command's result.
newtype Refusal = Refusal Text
  deriving stock (Eq, Show)

-- * Whether to tell

-- | Whether a source wants to be told about a kind of news. 'Ignore' is the
-- identity of '<>', so a source that says nothing about a kind adds nothing:
-- folding a device's own switch with the crews it is in needs no case for
-- "it is in no crew", which a 'Bool' would.
data Notify = Ignore | Notify
  deriving stock (Eq, Ord, Show, Enum, Bounded)

instance Semigroup Notify where
  Notify <> _ = Notify
  Ignore   <> b = b

instance Monoid Notify where
  mempty = Ignore

-- | As the log and the warehouse keep it: 'ignore' or 'notify'.
notifyText :: Notify -> Text
notifyText = \case
  Ignore -> "ignore"
  Notify -> "notify"

-- | To the apps, which read a switch as a JSON true and everything else as
-- off. The sync does not use this: it sends 'notifyText', so the warehouse
-- keeps the words rather than the booleans.
instance ToJSON Notify where
  toJSON Notify = Bool True
  toJSON Ignore = Bool False

-- | As the log keeps it, for the rows the store reads back.
notifyOf :: Text -> Maybe Notify
notifyOf = \case
  "ignore" -> Just Ignore
  "notify" -> Just Notify
  _ -> Nothing
