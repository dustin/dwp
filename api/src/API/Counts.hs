-- | What everyone sees of a day's runs (for the watch
-- files live-wind writes): per spot and start hour, who's going
-- when, who went or didn't, and the ratings. Riders count once; devices
-- nobody has linked are counted apart, as @unknown@.
module API.Counts
  ( Latest (..)
  , Tally (..)
  , RunCount (..)
  , SpotCounts (..)
  , tally
  , spotCounts
  ) where

import           API.Events      (Cmd (..), runSpot)
import           Data.Aeson      (Key, ToJSON (..), Value, object, (.=))
import           Data.List       (sortOn)
import qualified Data.Map.Strict as M
import           Data.Ratio      ((%))
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Text.Read       (readMaybe)

-- | One group's latest word on a run, of one kind: known when the group is
-- a linked rider.
data Latest = Latest {known :: Bool, run :: Text, cmd :: Cmd, at :: Maybe Text, score :: Maybe Int}
  deriving stock (Eq, Show)

-- | @{going: [{at, n}], went, didntGo, rated: {n, avg} | null}@
data Tally = Tally {going :: [(Text, Int)], went :: Int, didntGo :: Int, rated :: Maybe (Int, Double)}
  deriving stock (Eq, Show)

-- | @{run, hour, ...the known riders' tally, unknown: tally | null}@
data RunCount = RunCount {run :: Text, hour :: Int, riders :: Tally, unknown :: Maybe Tally}
  deriving stock (Eq, Show)

-- | @{runs: [...]}@, in hour order.
newtype SpotCounts = SpotCounts [RunCount]
  deriving stock (Eq, Show)

instance ToJSON SpotCounts where
  toJSON (SpotCounts rs) = object ["runs" .= rs]

instance ToJSON RunCount where
  toJSON r = object (["run" .= r.run, "hour" .= r.hour, "unknown" .= r.unknown] <> tallyPairs r.riders)

instance ToJSON Tally where
  toJSON = object . tallyPairs

tallyPairs :: Tally -> [(Key, Value)]
tallyPairs t =
  [ "going" .= [object ["at" .= a, "n" .= n] | (a, n) <- t.going]
  , "went" .= t.went
  , "didntGo" .= t.didntGo
  , "rated" .= fmap (\(n, avg) -> object ["n" .= n, "avg" .= avg]) t.rated ]

-- | Count what was said. A rating's average has one decimal, rounded half
-- to even.
tally :: [Latest] -> Tally
tally ss = Tally
  { going = M.toList (M.fromListWith (+) [(a, 1) | s <- ss, s.cmd == Going, Just a <- [s.at]])
  , went = length [() | s <- ss, s.cmd == Went]
  , didntGo = length [() | s <- ss, s.cmd == DidntGo]
  , rated = average [v | s <- ss, s.cmd == Rate, Just v <- [s.score]] }
  where
    average [] = Nothing
    average vs = Just (length vs, fromInteger (round (sum (map toInteger vs) * 10 % toInteger (length vs))) / 10)

-- | A spot's runs, by start hour.
spotCounts :: Text -> [Latest] -> SpotCounts
spotCounts spot ss = SpotCounts (map count (sortOn fst (M.toList byRun)))
  where
    byRun = M.fromListWith (flip (<>)) [((h, s.run), [s]) | s <- ss, runSpot s.run == spot, Just h <- [hourOf s.run]]
    count ((h, r), group) = RunCount
      { run = r
      , hour = h
      , riders = tally (filter (.known) group)
      , unknown = case filter (not . (.known)) group of
          [] -> Nothing
          xs -> Just (tally xs) }
    hourOf r = case T.splitOn "/" r of
      [_, _, h] -> readMaybe (T.unpack h)
      _         -> Nothing

