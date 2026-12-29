-- | Live tracking from the apps: while a run records,
-- the app posts the points since the server's @last@ every 10 s, signed,
-- and the follow page reads who's live. This module is the batch as it
-- arrives and its checks, with the Python server's refusals.
--
-- A batch may carry quick messages (@messages@: short texts picked on the
-- watch or phone, one urgent: "Need help"), gear (@foil@, @board@), a
-- @destination@ and the rider's map @emoji@ (shown inside their dot on the
-- live maps), each kept from the latest batch that has the key; @near@,
-- the newest point time the app has of the riders around it; or @escort@,
-- for someone sharing their position from a support boat, who sends no
-- messages, gear or destination and never shows among the riders; or
-- @alive@, the app still recording with no new GPS fix (its time and the
-- heart rate then), so followers see a rider whose GPS is out isn't gone.
-- An escort's batch may carry @hints@ (dwp #164): one-tap guidance for the
-- riders it escorts ("go wider", a hazard at a place). A rider's messages
-- and an escort's hints go the same way: to the sender's crew-mates, in the
-- @crew@ of their own batches' replies, for 'hintShown' ("Live.Feed"
-- 'crewFor').
module API.Live
  ( -- * A batch
    LivePoint (..)
  , QuickMessage (..)
  , Destination (..)
  , Escort (..)
  , Hint (..)
  , hintKinds
  , Alive (..)
  , RouteNow (..)
  , LivePin (..)
  , Setting (..)
  , settle
  , Extras (..)
  , noExtras
  , LiveBatch (..)
  , parseLive
  , Replay (..)
    -- * Names
  , guestName
  , ridersOf
  , replayer
    -- * Limits
  , maxBody
  , maxPoints
  , liveKeep
  , maxAhead
  , escortIcon
  , riderEmojiOk
  , hintShown
  , spots
  ) where

import           API.Check
import           API.Time                  (parseIso)
import           API.Types                 (Device (..), Rider (..))
import           API.Units                 (Latitude (..), Longitude (..),
                                            Speed (..), Timestamp (..), later)
import           Control.Applicative       ((<|>))
import           Control.Monad             ((>=>))
import           Crypto.Hash               (SHA256 (..), hashWith)
import           Data.Aeson                (Object, ToJSON (..), Value (..),
                                            encode, object, (.=))
import qualified Data.Aeson.Key            as Key
import qualified Data.Aeson.KeyMap         as KM
import qualified Data.ByteString.Lazy      as BL
import           Data.Char                 (isAsciiLower, isAsciiUpper, isDigit,
                                            ord)
import           Data.Containers.ListUtils (nubOrd)
import           Data.Map.Strict           (Map)
import qualified Data.Map.Strict           as M
import           Data.Maybe                (fromMaybe, isJust, mapMaybe)
import           Data.Text                 (Text)
import qualified Data.Text                 as T
import qualified Data.Text.Encoding        as TE
import           Data.Time                 (LocalTime, NominalDiffTime,
                                            nominalDay, utc, zonedTimeToUTC)
import           Data.Time.Clock.POSIX     (utcTimeToPOSIXSeconds)
import           Data.Time.Format.ISO8601  (iso8601ParseM)
import           Data.Time.LocalTime       (localTimeToUTC)
import           Numeric                   (readHex)

maxBody, maxPoints, maxMessages, maxText, maxName, maxIcon, maxFor, maxPins :: Int
maxBody = 256 * 1024
maxPoints = 900
maxMessages = 20
maxText = 40
maxName = 100
maxIcon = 16
maxFor = 20
maxPins = 200

-- | Points are dropped after this; a batch's points must be newer.
liveKeep :: NominalDiffTime
liveKeep = 2 * nominalDay

-- | Device clocks run a little fast.
maxAhead :: NominalDiffTime
maxAhead = 120

-- | An escort's hint, or a crew-mate's message, is shown this long after
-- it's sent.
hintShown :: NominalDiffTime
hintShown = 10 * 60

-- | What a hint says: go wider (further out), come in, a hazard at a
-- place, head to a place, come to the escort, wait or regroup; or
-- @message@, the escort's own words (dwp #171: its @text@, with whatever
-- else the apps put with it, such as an emoji, a color, @ack@).
hintKinds :: [Text]
hintKinds = ["wider", "in", "hazard", "here", "boat", "wait", "message"]

-- | A hint's own words are this long at most, so they fit a watch in big
-- type; the rest of what an app puts with a hint, this many bytes as JSON.
maxHintText, maxHintExtra :: Int
maxHintText = 40
maxHintExtra = 1024

-- | An escort that picked no icon.
escortIcon :: Text
escortIcon = "🛥️"

-- | A rider's map emoji: one emoji (at most 'maxIcon' code points, none of
-- them ASCII or a control), that doesn't begin like an escort's icon or a
-- marker escorts put on the map, so a rider never reads as a boat or a
-- hazard. Its variants count too: 🏄‍♀️ is 🏄.
riderEmojiOk :: Text -> Bool
riderEmojiOk e =
  not (T.null e) && T.length e <= maxIcon && T.all ((>= 128) . ord) e
    && maybe False ((`notElem` escortMarks) . fst) (T.uncons e)

-- | The first code point of each escort icon the apps offer (DwpFeed
-- Escorts.swift choices, feed/Escorts.kt) and of the markers escorts place
-- (⚠️ hazard, 📍 head here, ✋ stop).
escortMarks :: [Char]
escortMarks = "\x1F6E5\x1F6A4\x26F5\x1F6F6\x1F6A3\x1F3C4\x1FA81\x1F681\x1F9BA\x1F6A9\x1F4F7\x1F422\x1F6FB\x1F69A\x1F690\x1F68C\x1F699\x1F697\x26A0\x1F4CD\x270B"

spots :: [Text]
spots = ["kihei", "maliko"]

-- * A batch

-- | Epoch seconds, degrees, m/s, bpm. On the wire, going out, an array
-- @[t, lat, lon, spd, hr]@.
data LivePoint = LivePoint {t :: Timestamp, lat :: Latitude, lon :: Longitude, spd :: Maybe Speed, hr :: Maybe Int}
  deriving stock (Eq, Show)

instance ToJSON LivePoint where
  toJSON p = toJSON (p.t, p.lat, p.lon, p.spd, p.hr)

-- | A rider's message: its words, whether it's a call for help, and since
-- the messages took the escorts' look (dwp unified messages) whatever else
-- the app puts with it (@extra@: an emoji, a color, @ack@), kept as it is
-- within 'maxHintExtra' and passed on, as a hint's is.
data QuickMessage = QuickMessage {id :: Text, t :: Timestamp, text :: Text, urgent :: Bool, extra :: Object}
  deriving stock (Eq, Show)

-- | Where a rider means to finish.
data Destination = Destination {name :: Maybe Text, lat :: Latitude, lon :: Longitude}
  deriving stock (Eq, Show)

instance ToJSON Destination where
  toJSON d = object ["name" .= d.name, "lat" .= d.lat, "lon" .= d.lon]

-- | Someone sharing their position, not riding: a name, an emoji, and the
-- riders they're with.
data Escort = Escort {icon :: Text, label :: Maybe Text, for :: [Text]}
  deriving stock (Eq, Show)

-- | Guidance from an escort (dwp #164): a kind from 'hintKinds', the
-- riders it's for (none: all the escort is with), and for a hazard or a
-- place to head for, where. Since dwp #171 an escort writes its own
-- (kind @message@ and its @text@), and messages grow: whatever else an app
-- puts in one is kept as it is (@extra@, within 'maxHintExtra') and passed
-- on, so newer apps can add to them without a new server. @seen@ is who
-- acknowledged it and when, and @got@ whose device took it to show
-- (dwp #171 receipts), both filled in for the escort's listing.
data Hint = Hint
  { id    :: Text
  , t     :: Timestamp
  , kind  :: Text
  , text  :: Maybe Text
  , to    :: [Text]
  , lat   :: Maybe Latitude
  , lon   :: Maybe Longitude
  , extra :: Object
  , seen  :: Map Text Timestamp
  , got   :: Map Text Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON Hint where
  -- its own keys win over any extra of the same name
  toJSON h = Object (KM.union own h.extra)
    where
      own = KM.fromList
        [ "id" .= h.id, "t" .= h.t, "kind" .= h.kind, "text" .= h.text, "to" .= h.to, "lat" .= h.lat, "lon" .= h.lon
        , "seen" .= h.seen, "got" .= h.got ]

-- | A hint's own keys; the others are its extra.
hintKeys :: [Text]
hintKeys = ["id", "t", "kind", "text", "to", "lat", "lon", "seen", "got"]

-- | The app recording with no new fix: when it last spoke, and the heart
-- rate then.
data Alive = Alive {t :: Timestamp, hr :: Maybe Int}
  deriving stock (Eq, Show)

instance ToJSON Alive where
  toJSON a = object ["t" .= a.t, "hr" .= a.hr]

-- | Where a rider is against the route they picked (dwp #170), as their
-- app works it out: on it, near an edge, or off; which side; how far from
-- the edge (meters).
data RouteNow = RouteNow {id :: Text, name :: Text, state :: Text, side :: Maybe Text, edge :: Double}
  deriving stock (Eq, Show)

instance ToJSON RouteNow where
  toJSON r = object ["id" .= r.id, "name" .= r.name, "state" .= r.state, "side" .= r.side, "edge_m" .= r.edge]

-- | A pin the rider dropped (the watch's Action button), or an escort's
-- message the app pinned where the run was then (its @name@) (dwp #194).
data LivePin = LivePin {t :: Timestamp, name :: Maybe Text}
  deriving stock (Eq, Show)

-- | What a batch says about a setting: nothing (the key isn't there),
-- clear it (null), or set it.
data Setting a = Unsaid | Cleared | SetTo a
  deriving stock (Eq, Show)

-- | The setting as it now stands.
settle :: Maybe a -> Setting a -> Maybe a
settle old = \case
  Unsaid -> old
  Cleared -> Nothing
  SetTo x -> Just x

-- | Gear and destination.
data Extras = Extras {foil :: Setting Text, board :: Setting Text, destination :: Setting Destination, emoji :: Setting Text}
  deriving stock (Eq, Show)

noExtras :: Extras
noExtras = Extras Unsaid Unsaid Unsaid Unsaid

-- | A checked batch, from a device or from dwp-live-replay.
data LiveBatch = LiveBatch
  { session  :: Text
  , device   :: Device
  , spot     :: Maybe Text
  , started  :: Timestamp
  , points   :: [LivePoint]
  , messages :: [QuickMessage]
  , extras   :: Extras
  , escort   :: Maybe Escort
  , hints    :: [Hint] -- ^ an escort's guidance for its riders (dwp #164)
  , acks     :: [Text] -- ^ the hints the rider acknowledged (dwp #171)
  , got      :: [Text] -- ^ the hints the rider's device took to show (dwp #171 receipts)
  , pins     :: [LivePin] -- ^ every pin of the run so far, sent again with each batch (dwp #194)
  , ended    :: Bool
  , near     :: Maybe Timestamp -- ^ the riders around me, points after this
  , alive    :: Maybe Alive -- ^ recording, but no new fix
  , downwind :: Maybe Bool -- ^ whether the run is a downwind (dwp #92); unsaid: as before
  , route    :: Setting RouteNow -- ^ the picked route's guidance (dwp #170); null: none picked now
    -- | Another device of the same rider recording the same run (the phone,
    -- beside its watch: dwp #149): its points go into the session only
    -- where the session's own device has none for a while.
  , filler   :: Bool
    -- | A test (dwp: the simulator, or the app's Test mode): its messages
    -- alert only the rider's own devices, marked as a test, and the run
    -- stays off everyone else's maps and the bot.
  , test     :: Bool
  }
  deriving stock (Eq, Show)

-- | A replay plays again a session (or a GPX file, @gpx:<name>@) that
-- started at @started@.
data Replay = Replay {of_ :: Text, started :: Timestamp}
  deriving stock (Eq, Show)

instance ToJSON Replay where
  toJSON r = object ["of" .= r.of_, "started" .= r.started]

-- | A signed @POST /app/live@ body, at a time, checked in the Python
-- server's order: all or nothing.
parseLive :: Timestamp -> Device -> Object -> Check LiveBatch
parseLive now who o = do
  session <- orRefuse "session is a UUID" (field "session" o >>= asText >>= keep uuidLike)
  spot <- case field "spot" o of
    Nothing -> Right Nothing
    Just v -> Just <$> orRefuse ("spot is one of " <> T.intercalate ", " spots <> " or null") (asText v >>= keep (`elem` spots))
  started <- orRefuse "started is an ISO time with its offset" (field "started" o >>= asText >>= epochOf)
  ps <- orRefuse ("points is a list of at most " <> tshow maxPoints) (field "points" o >>= asList >>= keep ((<= maxPoints) . length))
  points <- traverse (point now) ps
  ms <- orRefuse ("messages is a list of at most " <> tshow maxMessages)
    (maybe (Just []) (asList >=> keep ((<= maxMessages) . length)) (lookupRaw "messages"))
  messages <- traverse (message now) ms
  extras <- extrasOf o
  escort <- traverse escortOf (field "escort" o)
  require (not (isJust escort && (not (null messages) || extras /= noExtras))) "an escort sends no messages, gear or destination"
  hs <- orRefuse ("hints is a list of at most " <> tshow maxMessages)
    (maybe (Just []) (asList >=> keep ((<= maxMessages) . length)) (field "hints" o))
  require (null hs || isJust escort) "only an escort sends hints"
  -- a hint that can't be taken is left out, never the batch: an escort's
  -- app stops sharing on a refusal, and the boat would leave every map
  -- (dwp #204)
  let hints = mapMaybe (either (const Nothing) Just . hint now) hs
  -- receipts only: an id that isn't one, or past the cap, is left out, so
  -- a rider's track never stops over them
  acks <- orRefuse "acks is a list of hint ids" (maybe (Just []) hintIds (field "acks" o))
  got <- orRefuse "got is a list of hint ids" (maybe (Just []) hintIds (field "got" o))
  -- likewise a pin that can't be taken is left out, never the batch
  pins <- orRefuse "pins is a list of {t, name}" (maybe (Just []) (fmap (take maxPins . mapMaybe (either (const Nothing) Just . pin now)) . asList) (field "pins" o))
  near <- traverse (\v -> Timestamp <$> number 0 (unstamp (later maxAhead now)) "near" (Just v)) (field "near" o)
  alive <- traverse (aliveOf now) (field "alive" o)
  downwind <- traverse (orRefuse "downwind is true or false" . asBool) (field "downwind" o)
  route <- routeOf o
  require (not (isJust escort && route /= Unsaid)) "an escort follows no route"
  require (not (isJust escort && isTrue (field "filler" o))) "an escort fills no one's run"
  pure LiveBatch {session, device = who, spot, started, points, messages, extras, escort, hints, acks = nubOrd acks, got = nubOrd got, pins, ended = isTrue (field "ended" o), near, alive, downwind, route, filler = isTrue (field "filler" o), test = isTrue (field "test" o)}
  where
    -- Python's req.get("messages", []): a null is refused
    lookupRaw k = if has k o then Just (fromMaybe Null (field k o)) else Nothing

-- | An ISO time as epoch seconds. One with no offset counts as UTC (the
-- Python server read it in the server's zone, which is UTC).
epochOf :: Text -> Maybe Timestamp
epochOf t = case parseIso t of
  Right z -> Just (stamp (zonedTimeToUTC z))
  Left _ -> stamp . localTimeToUTC utc <$> (iso8601ParseM (T.unpack t) :: Maybe LocalTime)
  where
    stamp = Timestamp . realToFrac . utcTimeToPOSIXSeconds

point :: Timestamp -> Value -> Check LivePoint
point now v = do
  p <- orRefuse "a point is an object" (asObject v)
  t <- number (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) "t" (field "t" p)
  hr <- nullable 20 250 "hr" (field "hr" p)
  lat <- number (-90) 90 "lat" (field "lat" p)
  lon <- number (-180) 180 "lon" (field "lon" p)
  spd <- nullable 0 60 "spd" (field "spd" p)
  pure LivePoint {t = Timestamp t, lat = Latitude lat, lon = Longitude lon, spd = Speed <$> spd, hr = truncate <$> hr}

aliveOf :: Timestamp -> Value -> Check Alive
aliveOf now v = do
  a <- orRefuse "alive is {t, hr}" (asObject v)
  t <- number (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) "alive t" (field "t" a)
  hr <- nullable 20 250 "alive hr" (field "hr" a)
  pure Alive {t = Timestamp t, hr = truncate <$> hr}

-- | A batch's route: unsaid when the key isn't there, cleared by null.
routeOf :: Object -> Check (Setting RouteNow)
routeOf o
  | not (has "route" o) = Right Unsaid
  | otherwise = maybe (Right Cleared) (fmap SetTo . one) (field "route" o)
  where
    one v = do
      r <- orRefuse "route is {id, name, state, side, edge_m}" (asObject v)
      rid <- orRefuse ("a route's id is 1 to " <> tshow maxName <> " characters") (field "id" r >>= asText >>= keep short)
      nm <- traverse (orRefuse ("a route's name is 1 to " <> tshow maxName <> " characters") . (asText >=> keep short . T.strip)) (field "name" r)
      st <- orRefuse "a route's state is on, near or off" (field "state" r >>= asText >>= keep (`elem` ["on", "near", "off"]))
      sd <- traverse (orRefuse "a route's side is left or right" . (asText >=> keep (`elem` ["left", "right"]))) (field "side" r)
      e <- number 0 1000000 "route edge_m" (field "edge_m" r)
      pure RouteNow {id = rid, name = fromMaybe rid nm, state = st, side = sd, edge = e}
    short x = not (T.null x) && T.length x <= maxName

message :: Timestamp -> Value -> Check QuickMessage
message now v = do
  m <- orRefuse "a message is an object" (asObject v)
  mid <- orRefuse "a message's id is a UUID" (field "id" m >>= asText >>= keep uuidLike)
  text <- orRefuse ("a message's text is 1 to " <> tshow maxText <> " characters on one line")
    (field "text" m >>= asText >>= keep (\x -> not (T.null (T.strip x)) && T.length (T.strip x) <= maxText && not (T.any control x)))
  t <- number (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) "message t" (field "t" m)
  pure QuickMessage {id = mid, t = Timestamp t, text = T.strip text, urgent = isTrue (field "urgent" m), extra = look m}
  where
    control c = ord c < 32 || (ord c >= 0x7f && ord c < 0xa0)
    -- too much of it is left out, never the message: the words still go
    look = keepSmall . KM.filterWithKey (\k _ -> Key.toText k `notElem` messageKeys)
    keepSmall x = if BL.length (encode x) <= fromIntegral maxHintExtra then x else KM.empty

-- | A message's own keys; the others are its extra.
messageKeys :: [Text]
messageKeys = ["id", "t", "text", "urgent"]

-- | A pin: its time (as a point's may be) and any name, on one line, cut
-- to 'maxName'.
pin :: Timestamp -> Value -> Check LivePin
pin now v = do
  p <- orRefuse "a pin is an object" (asObject v)
  t <- number (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) "pin t" (field "t" p)
  name <- orRefuse "a pin's name is text" (traverse asText (field "name" p))
  pure LivePin {t = Timestamp t, name = name >>= fit}
  where
    fit x = case T.take maxName (T.strip (T.map (\c -> if ord c < 32 then ' ' else c) x)) of
      "" -> Nothing
      f -> Just (T.stripEnd f)

hint :: Timestamp -> Value -> Check Hint
hint now v = do
  h <- orRefuse "a hint is an object" (asObject v)
  hid <- orRefuse "a hint's id is a UUID" (field "id" h >>= asText >>= keep uuidLike)
  t <- number (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) "hint t" (field "t" h)
  kind <- orRefuse ("a hint's kind is one of " <> T.intercalate ", " hintKinds)
    (maybe (Just "message") (asText >=> keep (`elem` hintKinds)) (field "kind" h))
  text <- (>>= fitText) <$> orRefuse "a hint's text is text" (traverse asText (field "text" h))
  require (kind /= "message" || isJust text) "a message has its text"
  require (BL.length (encode (extraOf h)) <= fromIntegral maxHintExtra) ("the rest of a hint is at most " <> tshow maxHintExtra <> " bytes")
  to <- orRefuse ("a hint's to is a list of at most " <> tshow maxFor <> " rider names")
    (maybe (Just []) (asList >=> keep ((<= maxFor) . length) >=> traverse (asText >=> keep (\r -> T.length r > 0 && T.length r <= maxText))) (field "to" h))
  lat <- traverse (\x -> number (-90) 90 "hint lat" (Just x)) (field "lat" h)
  lon <- traverse (\x -> number (-180) 180 "hint lon" (Just x)) (field "lon" h)
  require (isJust lat == isJust lon) "a hint has both lat and lon, or neither"
  require (kind `notElem` ["hazard", "here"] || isJust lat) "a hazard or a place to head for has lat and lon"
  pure Hint {id = hid, t = Timestamp t, kind, text, to = nubOrd to, lat = Latitude <$> lat, lon = Longitude <$> lon, extra = extraOf h, seen = M.empty, got = M.empty}
  where
    extraOf = KM.filterWithKey (\k _ -> Key.toText k `notElem` hintKeys)
    -- one line, cut to 'maxHintText' code points (the apps count what they
    -- show, so an emoji can make it longer here); nothing left is none
    fitText x = case T.take maxHintText (T.strip (T.map (\c -> if ord c < 32 then ' ' else c) x)) of
      "" -> Nothing
      f -> Just (T.stripEnd f)

-- | A rider's acks or receipts: the hint ids in a list, at most
-- 'maxMessages'; anything else in it is left out.
hintIds :: Value -> Maybe [Text]
hintIds v = take maxMessages . filter uuidLike . mapMaybe asText <$> asList v

-- | The gear and destination keys the batch has.
extrasOf :: Object -> Check Extras
extrasOf o = do
  foil <- gear "foil"
  board <- gear "board"
  destination <- whenHas "destination" \d -> case asObject d of
    Nothing -> refuse "destination is {name, lat, lon} or null"
    Just x -> do
      n <- traverse (name "destination name") (field "name" x)
      lat <- number (-90) 90 "destination lat" (field "lat" x)
      lon <- number (-180) 180 "destination lon" (field "lon" x)
      pure Destination {name = n, lat = Latitude lat, lon = Longitude lon}
  pure Extras {foil, board, destination, emoji = emojiOf}
  where
    -- a key that isn't there says nothing; null clears
    whenHas :: Text -> (Value -> Check a) -> Check (Setting a)
    whenHas k f
      | not (has k o) = Right Unsaid
      | otherwise = maybe (Right Cleared) (fmap SetTo . f) (field k o)
    gear what = whenHas what (name what)
    -- one this server doesn't take (an app whose list of escort icons
    -- differs) says nothing: the batch, and the rider's track, still go
    emojiOf
      | not (has "emoji" o) = Unsaid
      | otherwise = case field "emoji" o of
          Nothing -> Cleared
          Just v -> maybe Unsaid (SetTo . T.strip) (asText v >>= keep (riderEmojiOk . T.strip))
    name what v = T.strip <$> orRefuse (what <> " is a name of at most " <> tshow maxName <> " characters, or null")
      (asText v >>= keep (\x -> not (T.null (T.strip x)) && T.length (T.strip x) <= maxName))

escortOf :: Value -> Check Escort
escortOf v = do
  e <- orRefuse "escort is {label, icon, for}" (asObject v)
  icon <- traverse (orRefuse "an escort's icon is an emoji, or null" . (asText >=> keep iconOk)) (field "icon" e)
  label <- traverse (orRefuse ("an escort's label is 1 to " <> tshow maxText <> " characters, or null") . (asText >=> keep labelOk)) (field "label" e)
  who <- orRefuse ("an escort's for is a list of at most " <> tshow maxFor <> " rider names")
    (maybe (Just []) (asList >=> keep ((<= maxFor) . length) >=> traverse (asText >=> keep (\r -> T.length r > 0 && T.length r <= maxText))) (field "for" e))
  pure Escort {icon = maybe escortIcon T.strip icon, label = T.strip <$> label, for = nubOrd who}
  where
    iconOk i = T.length (T.strip i) > 0 && T.length (T.strip i) <= maxIcon && T.all ((>= 128) . ord) (T.strip i)
    labelOk l = T.length (T.strip l) > 0 && T.length (T.strip l) <= maxText && not (T.any ((< 32) . ord) l)

-- | A finite number in a range.
number :: Double -> Double -> Text -> Maybe Value -> Check Double
number lo hi what v = orRefuse (what <> " out of range") (v >>= asNumber >>= keep (\x -> not (isNaN x || isInfinite x) && lo <= x && x <= hi))

-- | The same, or nothing for a null.
nullable :: Double -> Double -> Text -> Maybe Value -> Check (Maybe Double)
nullable lo hi what = maybe (Right Nothing) (fmap Just . number lo hi what . Just)

-- | 8 to 64 letters, digits and hyphens: a UUID, or near enough.
uuidLike :: Text -> Bool
uuidLike t = T.length t >= 8 && T.length t <= 64 && T.all (\c -> c == '-' || isAsciiUpper c || isAsciiLower c || isDigit c) t

require :: Bool -> Text -> Check ()
require ok why = if ok then Right () else refuse why

unstamp :: Timestamp -> Double
unstamp (Timestamp x) = x

tshow :: Show a => a -> Text
tshow = T.pack . show

-- * Names

-- | dwp-live-replay's batches come from this device.
replayer :: Device
replayer = Device "replay"

-- | A name for a device not linked to a rider: adjective-animal from its
-- hash, the same every time, and with a hyphen no real rider's name has.
guestName :: Device -> Rider
guestName (Device h) = Rider (T.filter (/= '\'') (pick adjectives n <> "-" <> pick animals (n `div` 32)))
  where
    -- a device that isn't hex (the replayer) is hashed first
    n = fromMaybe 0 (hexPrefix h <|> hexPrefix (T.pack (show (hashWith SHA256 (TE.encodeUtf8 h)))))
    hexPrefix t = case readHex (T.unpack (T.take 8 t)) of
      [(x, "")] -> Just (x :: Int)
      _         -> Nothing
    pick xs i = xs !! (i `mod` length xs)
    adjectives =
      [ "swift", "salty", "lucky", "sunny", "breezy", "steady", "bold", "quiet", "happy", "wild", "brave", "calm"
      , "eager", "flying", "gliding", "rolling", "misty", "golden", "silver", "teal", "coral", "sandy", "stormy", "windy"
      , "zippy", "jolly", "clever", "nimble", "plucky", "mellow", "frothy", "glassy" ]
    animals =
      [ "honu", "nai'a", "mano", "kohola", "ulua", "opihi", "iwa", "nene", "pueo", "moa", "heron", "tern"
      , "petrel", "gull", "otter", "seal", "dolphin", "orca", "marlin", "tuna", "wahoo", "mahi", "squid", "crab"
      , "ray", "eel", "shark", "whale", "puffin", "pelican", "albatross", "osprey" ]

-- | The follow page's @riders=a,b@ (or repeated): the riders asked for;
-- none is everyone.
ridersOf :: [Text] -> Maybe [Rider]
ridersOf given = case concatMap (filter (not . T.null) . T.splitOn ",") given of
  [] -> Nothing
  rs -> Just (map Rider rs)
