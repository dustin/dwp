-- | Push registrations: a device says where its alerts
-- go (a push token) and what it wants to hear about. Any device can
-- register; it needn't be linked to a rider. The sending side is
-- "Push.Loop".
module API.Push
  ( -- * Where an alert goes
    Platform (..)
  , platformText
  , parsePlatform
  , Target (..)
  , pushTarget
    -- * A registration
  , Registration (..)
  , Ask (..)
  , parseRegistration
  , parseAskChanges
  , registrationReply
  , maxBody
  ) where

import           API.Check
import           API.Crews                 (Flags (..), Runs, parseRuns, runsJson)
import           API.Types                 (Notify (..))
import           Push.Conditions           (Picks, parsePicks, picksJson)
import           Control.Monad             ((>=>))
import           Data.Aeson                (Object, ToJSON (..), Value (..),
                                            object, (.=))
import           Data.Char                 (isAlphaNum, isAscii)
import           Data.Containers.ListUtils (nubOrdOn)
import           Data.List                 (sortOn)
import           Data.Maybe                (fromMaybe, isJust)
import           Data.Ord                  (Down (..))
import qualified Data.Set                  as Set
import           Data.Text                 (Text)
import qualified Data.Text                 as T
import           Data.Time                 (Day, defaultTimeLocale, parseTimeM,
                                            showGregorian)

maxBody :: Int
maxBody = 8 * 1024

maxAsks, maxArriving, maxTimes :: Int
maxAsks = 50
maxArriving = 120
maxTimes = 10

-- * Where an alert goes

-- | APNs (a debug build's token goes to the sandbox) or FCM (Android).
data Platform = Apns | ApnsSandbox | Fcm
  deriving stock (Eq, Show, Enum, Bounded)

platformText :: Platform -> Text
platformText = \case
  Apns -> "apns"
  ApnsSandbox -> "apns-sandbox"
  Fcm -> "fcm"

parsePlatform :: Text -> Maybe Platform
parsePlatform t = lookup t [(platformText p, p) | p <- [minBound ..]]

-- | A push token and the app it belongs to (the APNs topic).
data Target = Target {platform :: Platform, app :: Text, token :: Text}
  deriving stock (Eq, Show)

apps :: [Text]
apps = ["pro.downwind.app", "pro.downwind.app.watch"]

-- | A request's @platform@, @app@ and @token@. An APNs token is hex, kept
-- lower case; an FCM one keeps its case and may have @:-_@.
pushTarget :: Object -> Check Target
pushTarget o = do
  platform <- orRefuse ("platform is one of " <> T.intercalate ", " (map platformText [minBound ..]))
    (field "platform" o >>= asText >>= parsePlatform)
  token <- case platform of
    Fcm -> orRefuse "token is the FCM registration token" (tokenOf (\c -> isAscii c && (isAlphaNum c || c `elem` (":-_" :: String))))
    _ -> T.toLower <$> orRefuse "token is the push token as hex" (tokenOf isAlphaNum)
  app <- orRefuse ("app is one of " <> T.intercalate ", " apps) (field "app" o >>= asText >>= keep (`elem` apps))
  pure Target {platform, app, token}
  where
    tokenOf ok = field "token" o >>= asText >>= keep (\t -> T.length t >= 8 && T.length t <= 400 && T.all ok t)

-- * A registration

-- | "Tell me when this rider is nearly there", at each of these minutes
-- from their destination (largest first): @day@ is the HST day a
-- today-only ask is for, Nothing for every run. Asks belong to the
-- device's group (its rider's devices, or its phone and that phone's
-- watches), so asking on the watch or the phone does the same. As a
-- change, no minutes stops asking about the rider.
data Ask = Ask {rider :: Text, minutes :: [Int], day :: Maybe Day}
  deriving stock (Eq, Show)

instance ToJSON Ask where
  toJSON a = object ["rider" .= a.rider, "minutes" .= a.minutes, "day" .= fmap showGregorian a.day]

-- | Where a device's alerts go and which switches it has on. With no
-- token it's dropped. One with every switch off stays: its group's
-- arriving asks still reach it.
--
-- There is no list of riders a device follows: its rider's memberships of
-- crews say that now ('API.Crews'), and an app's @riders@ is ignored. A
-- replay is not news, so an app's @replays@ is too.
--
-- The two crews that cover everyone are the device's own: 'registered' is
-- "any registered user", the four flat switches, and 'unregistered' is
-- "unregistered users", the same four under @unregistered_@. Each is 'Notify's,
-- which the apps still send as booleans.
--
-- Help is the fifth flag of each, and on unless it says false: @help@ for the
-- registered crew, @unregistered_help@ for the other. An app from before
-- help was a crew's flag sends only @help@, which then speaks for both
-- ('unregisteredHelp' False: the store keeps the column null, "as help").
data Registration
  = Unregister
  | Register
      { target           :: Target
      , registered       :: Flags
      , unregistered     :: Flags
      , unregisteredHelp :: Bool -- ^ whether the body said @unregistered_help@
        -- | Which runs each of the two hears about (dwp #116), when the body
        -- said (@downwind_only@, @activities@, and the same under
        -- @unregistered_@): Nothing keeps what's stored.
      , runs             :: Maybe Runs
      , unregisteredRuns :: Maybe Runs
        -- | The conditions alerts it wants, per side (dwp #139), when the
        -- body said @conditions@: Nothing keeps what's stored.
      , conditions       :: Maybe Picks
      }
  deriving stock (Eq, Show)

-- | A signed @POST /app/push@ body's registration. (Its @ask@ changes are
-- 'parseAskChanges'; an old app's @arriving@ list is ignored.)
parseRegistration :: Object -> Check Registration
parseRegistration o | field "token" o == Nothing = Right Unregister
parseRegistration o = do
    t <- pushTarget o
    runs <- parseRuns "" o
    unregisteredRuns <- parseRuns "unregistered_" o
    conditions <- parsePicks o
    pure Register
      { target = t, registered, unregistered, unregisteredHelp = isJust (field "unregistered_help" o)
      , runs, unregisteredRuns, conditions }
  where
    registered = Flags (switchOf "going") (switchOf "started") (switchOf "ended") (switchOf "messages") (helpOf "help")
    unregistered = Flags (switchOf "unregistered_going") (switchOf "unregistered_started")
                         (switchOf "unregistered_ended") (switchOf "unregistered_messages")
                         (if isJust (field "unregistered_help" o) then helpOf "unregistered_help" else helpOf "help")
    -- as API.Crews.switchOf has it: a JSON true, missing or anything else off
    switchOf k = if isTrue (field k o) then Notify else Ignore
    -- help is the other way round: on unless it says false
    helpOf k = if field k o == Just (Bool False) then Ignore else Notify

-- | A body's @ask@: changes to the group's asks, one per rider (the last
-- wins), each @{rider, minutes: [..], every}@ or with @day@ for today
-- only; @minutes: []@ stops asking about the rider.
parseAskChanges :: Object -> Check [Ask]
parseAskChanges o = case field "ask" o of
  Nothing -> Right []
  Just v -> do
    xs <- orRefuse ("ask is a list of at most " <> tshow maxAsks <> " {rider, minutes, every}")
      (asList v >>= keep ((<= maxAsks) . length))
    asks <- traverse ask xs
    pure (sortOn (.rider) (reverse (nubOrdOn (.rider) (reverse asks))))
  where
    ask v = askOf (fromMaybe mempty (asObject v))
    askOf a = do
      rider <- orRefuse each (field "rider" a >>= asText >>= keep (\r -> T.length r > 0 && T.length r <= 40))
      minutes <- orRefuse each (field "minutes" a >>= asList >>= keep ((<= maxTimes) . length) >>= traverse minute)
      day <- if isTrue (field "every" a) then Right Nothing else traverse dayOf (field "day" a)
      pure Ask {rider = T.toLower rider, minutes = sortOn Down (Set.toList (Set.fromList minutes)), day}
    minute = asInt >=> keep (\m -> m > 0 && m <= maxArriving)
    each = "each ask is {rider, minutes (up to " <> tshow maxTimes <> ", each 1 to " <> tshow maxArriving <> "), every}"
    dayOf d = orRefuse "a today-only ask has its day, YYYY-MM-DD"
      (asText d >>= parseTimeM False defaultTimeLocale "%Y-%-m-%-d" . T.unpack)

-- | What @POST /app/push@ answers: the registration as stored, and what
-- the device's group asks now. The switches go back as the booleans the
-- apps sent, whatever a crew says of them. There is no @riders@ and no
-- @guests@: the device's rider's crews say who it follows now.
registrationReply :: Registration -> [Ask] -> Value
registrationReply reg arriving = case reg of
  Unregister -> reply mempty mempty []
  Register {registered, unregistered, runs, unregisteredRuns, conditions} ->
    reply registered unregistered
      (maybe [] runsJson runs <> maybe [] (prefixed . runsJson) unregisteredRuns <> maybe [] picksJson conditions)
  where
    -- which runs only as the app said them: an older app has none to show
    prefixed = map (\(k, v) -> ("unregistered_" <> k, v))
    reply r u extra = object $ extra <>
      [ "ok" .= True, "help" .= r.fHelp, "arriving" .= arriving
      , "unregistered_help" .= u.fHelp
      , "going" .= r.fGoing, "started" .= r.fStarted
      , "ended" .= r.fEnded, "messages" .= r.fMessages
      , "unregistered_going" .= u.fGoing, "unregistered_started" .= u.fStarted
      , "unregistered_ended" .= u.fEnded, "unregistered_messages" .= u.fMessages ]

tshow :: Show a => a -> Text
tshow = T.pack . show
