-- | What every part of dwp-api shares: who a device is, a rider, and a
-- refusal. The shapes live with what they're about ("API.Events",
-- "API.Uploads", "API.Exports", "API.Health", "API.Push", "API.Live",
-- "API.State", "API.Bus").
module API.Types
  ( -- * Identity
    Device (..)
  , Rider (..)
  , Refusal (..)
  ) where

import           Data.Aeson (FromJSON, ToJSON)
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
