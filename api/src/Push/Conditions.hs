-- | Conditions alerts (dwp #139): the bot's run alerts (bot/run_alerts.py)
-- for the apps. The run rating rates each side about every 10 minutes
-- during the day (0 to 4: 0 not a downwinder, 2 doable, 3 good, 4 really
-- good) and sends each round to dwp-api as a record ("Store.Records"). A
-- day's rounds, folded in order ('announcements'), say what to tell, as the
-- bot tells its room:
--
-- * each side climbs through levels: worth considering at 1.5, looking good
--   at 2.8 and really good at 3.8, told once per level it reaches;
-- * levels drop back with some slack (below 1.0, 2.0 and 3.0), so a score
--   wobbling around a threshold says nothing new;
-- * a side that comes back within 'cooldown' of dropping to nothing does so
--   quietly, so a flapping afternoon is one alert, not five;
-- * when every side that was told about has dropped to nothing, one
--   "dropping off";
-- * before 'morningEnd' only a side already looking good is told (no worth
--   considering, no dropping off);
-- * nightfall (a dark round) ends the day quietly.
--
-- Each HST day starts from nothing, so yesterday's run never drops off the
-- next morning. All of it is pure: the store hands in the day's rounds.
-- Who hears it is each device's own pick per side ('heard').
module Push.Conditions
  ( Side (..)
  , allSides
  , sideKey
  , sideName
  , sideSpot
  , Rating (..)
  , ratingOf
  , Kind (..)
  , kindKey
  , Announce (..)
  , announcements
  , Picks
  , parsePicks
  , picksJson
  , heard
  , outOf10
  ) where

import           API.Check       (Check, asObject, asText, field, orRefuse)
import           API.Time        (hst, isoUtc)
import           API.Units       (Timestamp (..), elapsed, timestamp, utcTime)
import           Control.Monad   ((>=>))
import           Data.Aeson      (Object, Value (..), (.=))
import           Data.Aeson.Key  (fromText)
import           Data.Aeson.Types (Pair)
import qualified Data.Aeson.KeyMap as KM
import qualified Data.Map.Strict as M
import           Data.Maybe      (fromMaybe)
import           Data.Scientific (toRealFloat)
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Data.Time       (LocalTime (..), NominalDiffTime, TimeOfDay (..),
                                  utcToLocalTime)

-- | The two sides the rating rates.
data Side = Kihei | NorthShore
  deriving stock (Eq, Ord, Show, Enum, Bounded)

allSides :: [Side]
allSides = [minBound ..]

-- | As the rating and the apps name it.
sideKey :: Side -> Text
sideKey = \case
  Kihei -> "kihei"
  NorthShore -> "ns"

-- | As a person reads it.
sideName :: Side -> Text
sideName = \case
  Kihei -> "Kīhei"
  NorthShore -> "North shore"

-- | The conditions page a side's alert opens.
sideSpot :: Side -> Text
sideSpot = \case
  Kihei -> "kihei"
  NorthShore -> "maliko"

-- | One round of the rating: when, whether it's dark, and each side's score.
data Rating = Rating
  { at     :: Timestamp
  , dark   :: Bool
  , scores :: M.Map Side Double
  }
  deriving stock (Eq, Show)

-- | A rating record's body as live/rating keeps it: @{rating: {stamp, dark?,
-- kihei, ns, …}, …}@. Nothing for one that doesn't read.
ratingOf :: Value -> Maybe Rating
ratingOf = asObject >=> \o -> do
  r <- field "rating" o >>= asObject
  t <- field "stamp" r >>= asText >>= isoUtc
  pure Rating
    { at = timestamp t
    , dark = field "dark" r == Just (Bool True)
    , scores = M.fromList [(s, fromMaybe 0 (field (sideKey s) r >>= number)) | s <- allSides] }
  where
    number = \case
      Number n -> Just (toRealFloat n)
      _ -> Nothing

-- | What an alert says.
data Kind = Consider | Good | Really | Off
  deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | As push_sent's kind, the data and the apps' picks have it.
kindKey :: Kind -> Text
kindKey = \case
  Consider -> "consider"
  Good -> "good"
  Really -> "really"
  Off -> "off"

-- | The level a kind is (1 to 3; dropping off is no level).
levelOf :: Kind -> Int
levelOf = \case
  Consider -> 1
  Good -> 2
  Really -> 3
  Off -> 0

-- | Something to tell: of these sides, at a round's time. For a rise, each
-- side's level is the kind's; for dropping off it's the highest level that
-- side was told at, so a device that never heard of it isn't told it's
-- gone. The scores are every side's, for the body.
data Announce = Announce
  { at     :: Timestamp
  , kind   :: Kind
  , sides  :: [(Side, Int)]
  , scores :: M.Map Side Double
  }
  deriving stock (Eq, Show)

-- | Scores to reach level 1, 2 and 3, and below which each drops a level.
up, down :: [Double]
up = [1.5, 2.8, 3.8]
down = [1.0, 2.0, 3.0]

-- | A side back within this long of dropping to nothing comes back quietly.
cooldown :: NominalDiffTime
cooldown = 60 * 60

-- | Before this HST hour only a side already looking good is told.
morningEnd :: Int
morningEnd = 11

-- | Where each side stands: its level now, the highest told since it was
-- last nothing, when it dropped to nothing, and whether it came back quietly.
data SideState = SideState {level :: Int, said :: Int, offAt :: Maybe Timestamp, hushed :: Bool}

nothing :: SideState
nothing = SideState 0 0 Nothing False

-- | What one HST day's rounds tell, in order. The rounds must all be of the
-- one day; they're taken in time order, and one no later than the last is
-- left out, as the bot does.
announcements :: [Rating] -> [Announce]
announcements = reverse . snd . foldl' step (initial, []) . ordered
  where
    initial = (Nothing, M.fromList [(s, nothing) | s <- allSides])
    ordered = M.elems . M.fromList . map (\r -> (stamp r.at, r))
    stamp (Timestamp t) = t
    step ((lastAt, st), out) r
      | maybe False (r.at <=) lastAt = ((lastAt, st), out)
      | r.dark = ((Just r.at, M.map (\s -> s {level = 0, said = 0, hushed = False}) st), out)
      | otherwise = ((Just r.at, st'), reverse told <> out)
      where
        (st', told) = round_ r st

-- | One round: the new states and what it tells.
round_ :: Rating -> M.Map Side SideState -> (M.Map Side SideState, [Announce])
round_ r st = (st', rises <> offs)
  where
    morning = todHour (localTimeOfDay (utcToLocalTime hst (utcTime r.at))) < morningEnd
    -- sides told about (not ones that came back quietly), before this round
    wasOn = [(s, x.said) | (s, x) <- M.toList st, x.said > 0, not x.hushed]
    moved = M.mapWithKey (\s x -> side (M.findWithDefault 0 s r.scores) x) st
    st' = M.map fst moved
    rose = [(s, l) | (s, (_, Just l)) <- M.toList moved]
    rises =
      [ Announce {at = r.at, kind = k, sides = [(s, l) | (s, l) <- rose, l == levelOf k], scores = r.scores}
      | k <- [Consider, Good, Really], any ((== levelOf k) . snd) rose ]
    offs =
      [ Announce {at = r.at, kind = Off, sides = wasOn, scores = r.scores}
      | not (null wasOn), not morning, all (\x -> x.said == 0) (M.elems st') ]
    -- a side's new state, and the level to tell, if any
    side score x = (x' {said = said', hushed = hushed', offAt = offAt'}, tell)
      where
        lifted = length (filter (score >=) up)
        level' = if lifted > x.level then lifted else dropTo x.level
        dropTo l
          | l > 0 && score < down !! (l - 1) = dropTo (l - 1)
          | otherwise = l
        x' = x {level = level'}
        -- a morning worth considering isn't told, nor marked told, so it's
        -- told once the morning is over
        rising = level' > x.said && not (morning && level' == 1)
        back = rising && x.said == 0 && maybe False (\o -> elapsed o r.at < cooldown) x.offAt
        (said', hushed', offAt', tell)
          | rising = (level', back, x.offAt, if back then Nothing else Just level')
          | level' == 0 && x.said > 0 = (0, False, Just r.at, Nothing)
          | otherwise = (x.said, x.hushed, x.offAt, Nothing)

-- | What a device picked for each side: the lowest level it wants to hear
-- (1 worth considering, 2 looking good, 3 really good); a side not here is
-- off.
type Picks = M.Map Side Int

-- | A body's @conditions@: @{kihei: "good", ns: "off"}@ (consider, good,
-- really or off). Nothing when it says none (an older app): kept as it is.
parsePicks :: Object -> Check (Maybe Picks)
parsePicks o = case field "conditions" o of
  Nothing -> Right Nothing
  Just v -> do
    c <- orRefuse shape (asObject v)
    Just . M.fromList . concat <$> traverse (pick c) allSides
  where
    shape = "conditions is {kihei, ns}, each consider, good, really or off"
    pick c s = case field (sideKey s) c of
      Nothing -> Right []
      Just v -> do
        k <- orRefuse shape (asText v >>= (`lookup` [(kindKey k', k') | k' <- [minBound ..]]))
        pure [(s, levelOf k) | levelOf k > 0]

-- | To the apps, as they send it: every side, off when not picked.
picksJson :: Picks -> [Pair]
picksJson ps =
  [ "conditions" .= Object (KM.fromList [(fromText (sideKey s), String (word (M.lookup s ps))) | s <- allSides]) ]
  where
    word = \case
      Just 1 -> "consider"
      Just 2 -> "good"
      Just 3 -> "really"
      _ -> "off"

-- | Whether a device that picked these hears an alert: a rise at or above
-- the level it picked for one of the alert's sides; dropping off, for a side
-- it was told about (told at a level at or above its pick).
heard :: Picks -> Announce -> Bool
heard ps a = any wants a.sides
  where
    wants (s, l) = maybe False (\p -> p > 0 && l >= p) (M.lookup s ps)

-- | The rating's 0 to 4 as people read it: out of 10.
outOf10 :: Double -> Text
outOf10 x = T.pack (show (round (x * 2.5) :: Int)) <> "/10"
