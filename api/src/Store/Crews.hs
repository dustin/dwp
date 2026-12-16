-- | The crews: what each rider wants to hear about in each crew they are in.
-- Reads only — crews are made by hand in the log for now, and the sync
-- carries them to the dwp database (db/run-events-sync).
module Store.Crews
  ( crewRows
  , memberRows
  ) where

import           API.Crews       (CrewId (..), CrewRow (..), MemberRow (..))
import           API.Types       (Rider (..), notifyOf)
import qualified Data.Text       as T
import           Store.Db        (Conn, col, dbError, query)

-- | Every crew, by its id and its name.
crewRows :: Conn -> IO [CrewRow]
crewRows c = map crewOf <$> query c "SELECT * FROM crews ORDER BY name" []
  where
    crewOf r = CrewRow {crew = CrewId (col "id" r), name = col "name" r}

-- | Every membership: a crew, a rider, and that rider's four flags for it. A
-- crew with nobody in it says nothing and so is not here.
memberRows :: Conn -> IO [MemberRow]
memberRows c = do
  rows <- query c "SELECT * FROM crew_members ORDER BY crew, rider" []
  pure
    [ MemberRow
        { crew = CrewId (col "crew" r)
        , rider = Rider (col "rider" r)
        , going = flag (col "going" r)
        , started = flag (col "started" r)
        , ended = flag (col "ended" r)
        , messages = flag (col "messages" r)
        }
    | r <- rows ]
  where
    flag t = case notifyOf t of
      Just n -> n
      Nothing -> dbError ("crew_members: not ignore or notify: " <> T.unpack t)