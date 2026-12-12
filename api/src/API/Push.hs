-- | Push registrations (live/app_push.py): a device says where its alerts
-- go (a push token) and what it wants to hear about. Any device can
-- register; it needn't be linked to a rider.
--
-- The sending side (what's due, APNs and FCM) comes next.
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
  , registrationReply
  , maxBody
  ) where

import API.Check
import Data.Aeson (Object, ToJSON (..), Value (..), object, (.=))
import Control.Monad ((>=>))
import Data.Char (isAlphaNum, isAscii)
import Data.Containers.ListUtils (nubOrdOn)
import Data.List (sortOn)
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (Day, defaultTimeLocale, parseTimeM, showGregorian)

maxBody :: Int
maxBody = 8 * 1024

maxRiders, maxAsks, maxArriving :: Int
maxRiders = 50
maxAsks = 50
maxArriving = 120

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

-- | "Tell me when this rider is nearly there": @day@ is the HST day a
-- today-only ask is for, Nothing for every run.
data Ask = Ask {rider :: Text, minutes :: Int, day :: Maybe Day}
  deriving stock (Eq, Show)

instance ToJSON Ask where
  toJSON a = object ["rider" .= a.rider, "minutes" .= a.minutes, "day" .= fmap showGregorian a.day]

-- | What a device asked for. With no token, or nothing switched on, it's
-- dropped.
data Registration
  = Unregister
  | Register
      { target :: Target
      , riders :: Maybe [Text] -- ^ Nothing: everyone
      , started :: Bool
      , ended :: Bool
      , messages :: Bool
      , help :: Bool -- ^ urgent messages from anyone: on unless it says false
      , replays :: Bool
      , guests :: Bool
      , going :: Bool
      , arriving :: [Ask]
      }
  deriving stock (Eq, Show)

-- | A signed @POST /app/push@ body, checked in the Python server's order.
parseRegistration :: Object -> Check Registration
parseRegistration o = do
  asks <- parseAsks (field "arriving" o)
  if field "token" o == Nothing || not (or [started, ended, messages, help, going, not (null asks)])
    then Right Unregister
    else do
      t <- pushTarget o
      riders <- parseRiders
      pure Register
        { target = t, riders, started, ended, messages, help
        , replays = isTrue (field "replays" o), guests = isTrue (field "guests" o), going, arriving = asks }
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

-- | The arriving asks, one per rider (the last wins), by rider. A number
-- (the old app's one setting for everyone) counts as none.
parseAsks :: Maybe Value -> Check [Ask]
parseAsks = \case
  Nothing -> Right []
  Just v | Just _ <- asInt v -> Right []
  Just v -> do
    xs <- orRefuse ("arriving is a list of at most " <> T.pack (show maxAsks) <> " {rider, minutes, every}")
      (asList v >>= keep ((<= maxAsks) . length))
    asks <- traverse ask xs
    pure (sortOn (.rider) (reverse (nubOrdOn (.rider) (reverse asks))))
  where
    ask v = askOf (fromMaybe mempty (asObject v))
    askOf o = do
      rider <- orRefuse each (field "rider" o >>= asText >>= keep (\r -> T.length r > 0 && T.length r <= 40))
      minutes <- orRefuse each (field "minutes" o >>= asInt >>= keep (\m -> m > 0 && m <= maxArriving))
      day <- if isTrue (field "every" o) then Right Nothing else traverse dayOf (field "day" o)
      pure Ask {rider = T.toLower rider, minutes, day}
    each = "each arriving is {rider, minutes (1 to " <> T.pack (show maxArriving) <> "), every}"
    dayOf d = orRefuse "a today-only arriving has its day, YYYY-MM-DD"
      (asText d >>= parseTimeM False defaultTimeLocale "%Y-%-m-%-d" . T.unpack)

-- | What @POST /app/push@ answers: the registration as stored.
registrationReply :: Registration -> Value
registrationReply = \case
  Unregister -> reply Null False False False False False False ([] :: [Ask]) False
  Register {riders, started, ended, messages, help, replays, guests, arriving, going} ->
    reply (maybe (String "all") toJSON riders) started ended messages help replays guests arriving going
  where
    reply riders started ended messages help replays guests arriving going = object
      [ "ok" .= True, "riders" .= riders, "started" .= started, "ended" .= ended
      , "messages" .= messages, "help" .= help, "replays" .= replays, "guests" .= guests
      , "arriving" .= arriving, "going" .= going ]
