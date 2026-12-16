-- | Crews: a named set of riders who hear about each other's going, start,
-- end and messages. A crew is an id, a name and a roster; everything that
-- decides who is told lives on the membership, so each rider says for
-- themselves what they want to hear about in each crew they are in.
--
-- What a rider hears is the *any* of the crews in play: 'Flags' is a monoid
-- whose '<>' turns a kind on when either side has it on, and 'mempty' (every
-- kind 'API.Types.Ignore') is what a membership that says nothing about a
-- kind contributes. So folding a device's own switch with its memberships
-- needs no case for "it is in no crew", which a 'Bool' would.
module API.Crews
  ( CrewId (..)
  , Flags (..)
  , CrewRow (..)
  , Member (..)
  , MemberRow (..)
    -- * Who a crew speaks for
  , covered
  , memberships
  ) where

import           API.Types       (Notify (..), Rider (..), notifyText)
import           Data.Aeson      (FromJSON, ToJSON (..), object, (.=))
import qualified Data.Map.Strict as M
import qualified Data.Set        as Set
import           Data.Set        (Set)
import           Data.Text       (Text)

-- | A crew's id: a uuid, as the log keeps it. A crew is known by this and not
-- by its name, so a name can be changed without repointing a membership.
newtype CrewId = CrewId Text
  deriving stock (Eq, Ord, Show)
  deriving newtype (FromJSON, ToJSON)

-- | What a rider wants to hear about in a crew.
data Flags = Flags
  { fGoing    :: Notify -- ^ a rider saying they're going (or not going) to a run
  , fStarted  :: Notify -- ^ a rider starting a run
  , fEnded    :: Notify -- ^ a run finishing, or going quiet
  , fMessages :: Notify -- ^ quick messages from a rider in the crew
  }

instance Semigroup Flags where
  a <> b = Flags (a.fGoing <> b.fGoing) (a.fStarted <> b.fStarted)
                 (a.fEnded <> b.fEnded) (a.fMessages <> b.fMessages)

instance Monoid Flags where
  mempty = Flags Ignore Ignore Ignore Ignore

-- | A rider's membership of a crew: what they want to hear about in it, and
-- the rest of the crew, since a crew only speaks for its own.
data Member = Member
  { crew    :: CrewId -- ^ which crew, by its id rather than its name
  , members :: Set Rider -- ^ everyone in the crew
  , flags   :: Flags
  }

-- | A crews row, as the sync sends it. The id is what 'crew_members' points
-- at; the name is what a person reads, and nothing here decides anything by
-- it.
data CrewRow = CrewRow
  { crew :: CrewId
  , name :: Text
  }

instance ToJSON CrewRow where
  toJSON c = object ["id" .= c.crew, "name" .= c.name]

-- | A crew_members row, as the store reads it and as the sync sends it: the
-- four flags flat, one row per rider in a crew.
data MemberRow = MemberRow
  { crew     :: CrewId
  , rider    :: Rider
  , going    :: Notify
  , started  :: Notify
  , ended    :: Notify
  , messages :: Notify
  }

-- | To the sync, which keeps the flags as the log does — 'ignore' or
-- 'notify', not the booleans the apps are sent. A warehouse full of 1s and 0s
-- is the boolean blindness 'API.Types.Notify' is here to end, and this is the
-- half of it people actually query.
instance ToJSON MemberRow where
  toJSON m = object
    [ "crew" .= m.crew, "rider" .= m.rider, "going" .= notifyText m.going
    , "started" .= notifyText m.started, "ended" .= notifyText m.ended
    , "messages" .= notifyText m.messages ]

-- | Whether a crew has a rider. A crew only speaks for its own: a membership
-- in it says "we want to hear about *our* riders' runs", not about everyone's.
covered :: Rider -> Member -> Bool
covered r m = Set.member r m.members

-- | What a rider says in the crews they are in. A device that isn't linked to
-- a rider is in no crew, and so says nothing anywhere.
memberships :: Maybe Rider -> [MemberRow] -> [Member]
memberships own rows =
  [ Member {crew = r.crew, members = M.findWithDefault Set.empty r.crew rosters, flags = flagsOf r}
  | r <- rows
  , maybe False (\o -> o == r.rider) own ]
  where
    -- the crew's whole roster, so 'covered' can tell whether a crew has a
    -- rider. Crews are small, but reading one off a Map beats reading it off
    -- each of its own rows.
    rosters = M.fromListWith (<>) [(r.crew, Set.singleton r.rider) | r <- rows]
    flagsOf r = Flags r.going r.started r.ended r.messages