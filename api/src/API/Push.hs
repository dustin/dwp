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
import           Control.Monad             ((>=>))
import           Data.Aeson                (Object, ToJSON (..), Value (..),
                                            object, (.=))
import           Data.Char                 (isAlphaNum, isAscii)
import           Data.Containers.ListUtils (nubOrdOn)
import           Data.List                 (sortOn)
import           Data.Maybe                (fromMaybe)
import           Data.Ord                  (Down (..))
import qualified Data.Set                  as Set
import           Data.Text                 (Text)
import qualified Data.Text                 as T
import           Data.Time                 (Day, defaultTimeLocale, parseTimeM,
                                            showGregorian)

maxBody :: Int
maxBody = 8 * 1024

maxRiders, maxAsks, maxArriving, maxTimes :: Int
maxRiders = 50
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
data Registration
  = Unregister
  | Register
      { target   :: Target
      , riders   :: Maybe [Text] -- ^ Nothing: everyone
      , started  :: Bool
      , ended    :: Bool
      , messages :: Bool
      , help     :: Bool -- ^ urgent messages from anyone: on unless it says false
      , replays  :: Bool
      , guests   :: Bool
      , going    :: Bool
      }
  deriving stock (Eq, Show)

-- | A signed @POST /app/push@ body's registration. (Its @ask@ changes are
-- 'parseAskChanges'; an old app's @arriving@ list is ignored.)
parseRegistration :: Object -> Check Registration
parseRegistration o =
  if field "token" o == Nothing
    then Right Unregister
    else do
      t <- pushTarget o
      riders <- parseRiders
      pure Register
        { target = t, riders, started, ended, messages, help
        , replays = isTrue (field "replays" o), guests = isTrue (field "guests" o), going }
  where
    started = isTrue (field "started" o)
    ended = isTrue (field "ended" o)
    messages = isTrue (field "messages" o)
    help = field "help" o /= Just (Bool False)
    going = isTrue (field "going" o)
    -- "all", or missing, is everyone; a null isn't
    parseRiders
      | not (has "riders" o) = Right Nothing
      | otherwise = case field "riders" o of
          Just (String "all") -> Right Nothing
          v -> Just . Set.toAscList . Set.fromList . map T.toLower <$> orRefuse
            ("riders is \"all\" or a list of at most " <> T.pack (show maxRiders) <> " names")
            (v >>= asList >>= keep ((<= maxRiders) . length) >>= traverse (asText >=> keep (\r -> T.length r > 0 && T.length r <= 20)))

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
-- the device's group asks now.
registrationReply :: Registration -> [Ask] -> Value
registrationReply reg arriving = case reg of
  Unregister -> reply Null False False False False False False False
  Register {riders, started, ended, messages, help, replays, guests, going} ->
    reply (maybe (String "all") toJSON riders) started ended messages help replays guests going
  where
    reply riders started ended messages help replays guests going = object
      [ "ok" .= True, "riders" .= riders, "started" .= started, "ended" .= ended
      , "messages" .= messages, "help" .= help, "replays" .= replays, "guests" .= guests
      , "arriving" .= arriving, "going" .= going ]

tshow :: Show a => a -> Text
tshow = T.pack . show
