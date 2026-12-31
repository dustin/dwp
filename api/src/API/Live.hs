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
  , messagesLeftOut
  , Replay (..)
    -- * Names
  , guestName
  , Sharer (..)
  , sharerName
  , sharerKey
  , sharerFrom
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
import           API.Types                 (Device (..), Refusal (..), Rider (..))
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
  , activity :: Maybe Text -- ^ the run's activity slug (dwp #116); unsaid: as before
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

-- | A signed @POST /app/live@ body, at a time. Only what leaves the batch
-- meaningless refuses it: no session, no start, no list of points (or too
-- many), an escort filling a run. Anything else that can't be taken is
-- fitted or left out, and the rest goes (dwp #227): an app stops sharing
-- for the run when it's refused, and a rider leaving every map is far
-- worse than a field missing from one batch. So a point out of range is
-- left out (a heart rate or speed out of range is just not said); a
-- message is fitted to one line of 'maxText' ('messagesOf'); gear, a
-- destination, a route, @alive@, @near@, @downwind@ or @activity@ that can't be read
-- says nothing; an escort's messages, gear and route, and a rider's
-- hints, are left out.
parseLive :: Timestamp -> Device -> Object -> Check LiveBatch
parseLive now who o = do
  session <- orRefuse "session is a UUID" (field "session" o >>= asText >>= keep uuidLike)
  started <- orRefuse "started is an ISO time with its offset" (field "started" o >>= asText >>= epochOf)
  ps <- orRefuse ("points is a list of at most " <> tshow maxPoints) (field "points" o >>= asList >>= keep ((<= maxPoints) . length))
  require (not (isJust escort && isTrue (field "filler" o))) "an escort fills no one's run"
  pure LiveBatch
    { session, device = who, spot, started, points = mapMaybe (taken . point now) ps
    , messages = if isJust escort then [] else fst (messagesOf now o)
    , extras = if isJust escort then noExtras else extrasOf o
    , escort
    , hints = if isJust escort then mapMaybe (taken . hint now) (listOf "hints") else []
    , acks = nubOrd (hintIdsOf "acks"), got = nubOrd (hintIdsOf "got")
    , pins = take maxPins (mapMaybe (taken . pin now) (listOf "pins"))
    , ended = isTrue (field "ended" o), near, alive = field "alive" o >>= aliveOf now
    , downwind = field "downwind" o >>= asBool
    , activity = field "activity" o >>= asText >>= keep (\a -> not (T.null a) && T.length a <= 40)
    , route = if isJust escort then Unsaid else routeOf o
    , filler = isTrue (field "filler" o), test = isTrue (field "test" o) }
  where
    taken :: Check a -> Maybe a
    taken = either (const Nothing) Just
    escort = escortOf <$> field "escort" o
    spot = field "spot" o >>= asText >>= keep (`elem` spots)
    listOf k = maybe [] (take maxMessages) (field k o >>= asList)
    -- receipts only: an id that isn't one, or past the cap, is left out
    hintIdsOf k = fromMaybe [] (field k o >>= hintIds)
    near = Timestamp <$> (field "near" o >>= asNumber >>= keep (finiteIn 0 (unstamp (later maxAhead now))))

-- | A batch's messages, at most 'maxMessages' of them: those taken, each
-- fitted ('message'), and those left out with why, by their ids.
messagesOf :: Timestamp -> Object -> ([QuickMessage], [(Text, Text)])
messagesOf now o = foldr one ([], []) (maybe [] (take maxMessages) (field "messages" o >>= asList))
  where
    one v (ok, out) = case message now v of
      Right m -> (m : ok, out)
      Left (Refusal why) -> (ok, maybe out (\i -> (i, why) : out) (asObject v >>= field "id" >>= asText))

-- | The messages of a batch that couldn't be taken, with why: the reply
-- names them, so the app stops sending them (dwp #227).
messagesLeftOut :: Timestamp -> Object -> [(Text, Text)]
messagesLeftOut now o
  | isJust (field "escort" o) = []
  | otherwise = snd (messagesOf now o)

-- | An ISO time as epoch seconds. One with no offset counts as UTC (the
-- Python server read it in the server's zone, which is UTC).
epochOf :: Text -> Maybe Timestamp
epochOf t = case parseIso t of
  Right z -> Just (stamp (zonedTimeToUTC z))
  Left _ -> stamp . localTimeToUTC utc <$> (iso8601ParseM (T.unpack t) :: Maybe LocalTime)
  where
    stamp = Timestamp . realToFrac . utcTimeToPOSIXSeconds

-- | A point, if it has a time and a place in range; a heart rate or speed
-- out of range (a sensor's glitch) is just not said.
point :: Timestamp -> Value -> Check LivePoint
point now v = do
  p <- orRefuse "a point is an object" (asObject v)
  t <- number (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) "t" (field "t" p)
  lat <- number (-90) 90 "lat" (field "lat" p)
  lon <- number (-180) 180 "lon" (field "lon" p)
  pure LivePoint {t = Timestamp t, lat = Latitude lat, lon = Longitude lon, spd = Speed <$> within 0 60 (field "spd" p), hr = truncate <$> within 20 250 (field "hr" p)}

-- | A number in a range, or nothing.
within :: Double -> Double -> Maybe Value -> Maybe Double
within lo hi v = v >>= asNumber >>= keep (finiteIn lo hi)

aliveOf :: Timestamp -> Value -> Maybe Alive
aliveOf now v = do
  a <- asObject v
  t <- within (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) (field "t" a)
  pure Alive {t = Timestamp t, hr = truncate <$> within 20 250 (field "hr" a)}

-- | A batch's route: unsaid when the key isn't there, or it can't be read;
-- cleared by null.
routeOf :: Object -> Setting RouteNow
routeOf o
  | not (has "route" o) = Unsaid
  | otherwise = maybe Cleared (maybe Unsaid SetTo . one) (field "route" o)
  where
    one v = do
      r <- asObject v
      rid <- field "id" r >>= asText >>= keep short
      st <- field "state" r >>= asText >>= keep (`elem` ["on", "near", "off"])
      e <- within 0 1000000 (field "edge_m" r)
      pure RouteNow
        { id = rid, name = fromMaybe rid (field "name" r >>= asText >>= keep short . T.strip), state = st
        , side = field "side" r >>= asText >>= keep (`elem` ["left", "right"]), edge = e }
    short x = not (T.null x) && T.length x <= maxName

-- | A rider's message, fitted rather than refused (dwp #227): its words on
-- one line, cut to 'maxText' code points (a call for help with no words
-- left says Need help), and a time outside what's kept (a clock far off)
-- is when it came. Only one with no id, or no words at all, is left out.
message :: Timestamp -> Value -> Check QuickMessage
message now v = do
  m <- orRefuse "a message is an object" (asObject v)
  mid <- orRefuse "a message's id is a UUID" (field "id" m >>= asText >>= keep uuidLike)
  text <- orRefuse "a message has words" (wordsOf m)
  pure QuickMessage {id = mid, t = Timestamp (fromMaybe (unstamp now) (timeOf m)), text, urgent = urgentOf m, extra = look m}
  where
    urgentOf m = isTrue (field "urgent" m)
    wordsOf m = fitLine maxText (fromMaybe "" (field "text" m >>= asText)) <|> (if urgentOf m then Just "Need help" else Nothing)
    timeOf m = within (unstamp (later (negate liveKeep) now)) (unstamp (later maxAhead now)) (field "t" m)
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
  text <- (>>= fitLine maxHintText) <$> orRefuse "a hint's text is text" (traverse asText (field "text" h))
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

-- | Text on one line (control characters as spaces), stripped and cut to n
-- code points (the apps count what they show, so an emoji can make it
-- longer here); nothing left is none.
fitLine :: Int -> Text -> Maybe Text
fitLine n x = case T.take n (T.strip (T.map (\c -> if control c then ' ' else c) x)) of
  "" -> Nothing
  f -> Just (T.stripEnd f)
  where
    control c = ord c < 32 || (ord c >= 0x7f && ord c < 0xa0)

-- | A rider's acks or receipts: the hint ids in a list, at most
-- 'maxMessages'; anything else in it is left out.
hintIds :: Value -> Maybe [Text]
hintIds v = take maxMessages . filter uuidLike . mapMaybe asText <$> asList v

-- | The gear and destination keys the batch has. One that can't be read
-- (a name too long, a destination with no place) says nothing, as a key
-- that isn't there: the batch, and the rider's track, still go (dwp #227).
extrasOf :: Object -> Extras
extrasOf o = Extras {foil = gear "foil", board = gear "board", destination = whenHas "destination" destinationOf, emoji = emojiOf}
  where
    -- a key that isn't there says nothing; null clears
    whenHas :: Text -> (Value -> Maybe a) -> Setting a
    whenHas k f
      | not (has k o) = Unsaid
      | otherwise = maybe Cleared (maybe Unsaid SetTo . f) (field k o)
    gear what = whenHas what name
    destinationOf d = do
      x <- asObject d
      lat <- within (-90) 90 (field "lat" x)
      lon <- within (-180) 180 (field "lon" x)
      pure Destination {name = field "name" x >>= name, lat = Latitude lat, lon = Longitude lon}
    -- one this server doesn't take (an app whose list of escort icons
    -- differs) says nothing: the batch, and the rider's track, still go
    emojiOf
      | not (has "emoji" o) = Unsaid
      | otherwise = case field "emoji" o of
          Nothing -> Cleared
          Just v -> maybe Unsaid (SetTo . T.strip) (asText v >>= keep (riderEmojiOk . T.strip))
    name v = T.strip <$> (asText v >>= keep (\x -> not (T.null (T.strip x)) && T.length (T.strip x) <= maxName))

-- | An escort: what of it can't be read is left as if unsaid (the usual
-- icon, no label, the riders whose names can be), never refused.
escortOf :: Value -> Escort
escortOf v = Escort
  { icon = maybe escortIcon T.strip (field "icon" e >>= asText >>= keep iconOk)
  , label = T.strip <$> (field "label" e >>= asText >>= keep labelOk)
  , for = nubOrd (take maxFor (mapMaybe (asText >=> keep (\r -> T.length r > 0 && T.length r <= maxText)) (fromMaybe [] (field "for" e >>= asList)))) }
  where
    e = fromMaybe KM.empty (asObject v)
    iconOk i = T.length (T.strip i) > 0 && T.length (T.strip i) <= maxIcon && T.all ((>= 128) . ord) (T.strip i)
    labelOk l = T.length (T.strip l) > 0 && T.length (T.strip l) <= maxText && not (T.any ((< 32) . ord) l)

-- | A finite number in a range.
number :: Double -> Double -> Text -> Maybe Value -> Check Double
number lo hi what v = orRefuse (what <> " out of range") (v >>= asNumber >>= keep (finiteIn lo hi))

finiteIn :: Double -> Double -> Double -> Bool
finiteIn lo hi x = not (isNaN x || isInfinite x) && lo <= x && x <= hi

-- | The same, or nothing for a null.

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

-- | A name for a device not linked to a rider: adjective-animal-number
-- from its hash, the same every time, and with hyphens no real rider's
-- name has. A million or so of them (dwp #201: 1,024 was too few, and two
-- guests that share a name share a place on the live map and a crew).
guestName :: Device -> Rider
guestName (Device h) = Rider (T.filter (/= '\'') (pick adjectives n <> "-" <> pick animals (n `div` 32) <> "-" <> tshow ((n `div` 1024) `mod` 1000)))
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

-- | Who shares live: a rider by name, or a guest by its device, since
-- another device can get the same guest name (dwp #201). What a ban is
-- for; a ban names a guest only when it wasn't seen live to be told apart.
data Sharer = ByRider Rider | ByDevice Device
  deriving stock (Eq, Ord, Show)

-- | The name a sharer goes by: the rider's, or the guest's.
sharerName :: Sharer -> Rider
sharerName = \case
  ByRider r  -> r
  ByDevice d -> guestName d

-- | How live_bans keeps whom a ban is for: a rider's name, or @device:@ and the
-- device's hash (no rider's name has a colon).
sharerKey :: Sharer -> Text
sharerKey = \case
  ByRider (Rider r)   -> r
  ByDevice (Device h) -> "device:" <> h

sharerFrom :: Text -> Sharer
sharerFrom t = maybe (ByRider (Rider t)) (ByDevice . Device) (T.stripPrefix "device:" t)

-- | The follow page's @riders=a,b@ (or repeated): the riders asked for;
-- none is everyone.
ridersOf :: [Text] -> Maybe [Rider]
ridersOf given = case concatMap (filter (not . T.null) . T.splitOn ",") given of
  [] -> Nothing
  rs -> Just (map Rider rs)
