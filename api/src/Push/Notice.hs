-- | Live run notifications, the pure part: what's due
-- ('Notice'), who hears it ('wants') and what it says ('alert'). The store
-- finds the notices ("Store.Push"); "Push.Loop" sends them.
--
-- Each (session, kind) is handled once, whatever the sends do. Never for
-- escorts, never to the rider's own devices, and never for a replay: a run
-- playing again is not news.
module Push.Notice
  ( -- * What's due
    Notice (..)
  , About (..)
  , PlanNote (..)
  , noticeKind
    -- * Who hears it
  , PushDevice (..)
  , AskRow (..)
  , wants
  , subject
    -- * What it says
  , Alert (..)
  , alert
  , exportAlert
  , apnsBody
  , fcmBody
  , collapseKey
    -- * Rules
  , restart
  , late
  , arriveSteady
  , settle
  , planDays
  , tickEvery
    -- * Text
  , fixed
  ) where

import           API.Crews            (Flags (..), Member (..), Runs, counts, covered)
import           API.Events           (runDay, runSpot)
import           API.Exports          (ExportRow (..), ExportState (..))
import           API.Live             (Destination (..), LivePoint (..),
                                       guestName)
import           API.Push             (Target (..))
import           API.Time             (hst, hstDay)
import           API.Types            (Device (..), Notify (..), Rider (..))
import           API.Units            (Latitude (..), Longitude (..),
                                       Timestamp (..), elapsed, utcTime)
import           Data.Aeson           (Object, Value (..), encode, object, (.=))
import qualified Data.Aeson.Key       as K
import qualified Data.Aeson.KeyMap    as KM
import qualified Data.ByteString.Lazy as LBS
import           Data.List            (intercalate)
import           Data.Maybe           (fromMaybe, isJust, isNothing)
import           Data.Text            (Text)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE
import           Data.Time            (Day, NominalDiffTime, addDays,
                                       defaultTimeLocale, formatTime,
                                       showGregorian, utcToLocalTime)
import           Live.Feed            (Eta (..), Message (..), Session (..),
                                       etaOf, pointNear, trackKm)
import           Push.Conditions      (Announce (..), Kind (..), Picks, heard,
                                       kindKey, outOf10, sideKey, sideName,
                                       sideSpot, allSides)
import qualified Data.Map.Strict      as M

-- | A new session this soon after the rider's last one carries the run on.
restart :: NominalDiffTime
restart = 5 * 60

-- | Older news than this is never sent (and an FCM message expires then).
late :: NominalDiffTime
late = 30 * 60

-- | The longer window the arriving ETA must agree with.
arriveSteady :: NominalDiffTime
arriveSteady = 120

-- | A plan must stand this long before it notifies.
settle :: NominalDiffTime
settle = 60

-- | Plans received this recently are looked at.
planDays :: Integer
planDays = 2

-- | How often the sender looks with nothing to wake it.
tickEvery :: NominalDiffTime
tickEvery = 15

-- | Something to tell, or (skip) to mark handled without telling.
data Notice = Notice
  { session :: Text -- ^ push_sent's session: a live session, or @plan:<run>:<who>@
  , kind    :: Text -- ^ push_sent's kind: started, ended, message:<id>, …
  , at      :: Timestamp -- ^ when it happened
  , skip    :: Bool
  , about   :: About
  , quiet   :: Bool -- ^ whose news it is is quiet (!quiet): it goes out as a guest's would
  }

data About
  = Started Session
  | Ended Session Timestamp -- ^ when the run it ends began (sessions that carried it on)
  | Said Session Message Bool -- ^ and whether the message before it was urgent
  | Heading Session -- ^ a new destination
  | Arriving Session Int Eta Day -- ^ within the minutes asked, by this ETA, on this HST day
  | Plan PlanNote
  | Conditions Announce -- ^ a side worth considering, looking good, really good, or dropping off (dwp #139)

-- | A rider's (or an unlinked device's) going or not going.
data PlanNote = PlanNote
  { rider  :: Rider
  , device :: Device
  , run    :: Text
  , going  :: Bool -- ^ False: not going any more
  , clock  :: Text -- ^ HH:MM they're going at (or were, for not going)
  , moved  :: Bool -- ^ a going that changes the time
  , also   :: Maybe Text -- ^ who else is going: "dustin, walter and 2 more"
  }

-- | The kind the data and push_sent's kind start with.
noticeKind :: About -> Text
noticeKind = \case
  Started _ -> "started"
  Ended {} -> "ended"
  Said {} -> "message"
  Heading _ -> "destination"
  Arriving {} -> "arriving"
  Plan p -> if p.going then "going" else "not-going"
  Conditions _ -> "conditions"

-- | A push_devices row, with the rider it's linked to, its group's arriving
-- asks, and what its rider says in the crews it is in. A crew says the five
-- kinds as 'Notify's, so a membership joins with them.
--
-- The two crews that cover everyone are the device's own: 'registered' for a
-- rider we know, 'unregistered' for one we don't. Neither has a roster or a
-- row of its own ('API.Crews' names them both).
data PushDevice = PushDevice
  { device       :: Device
  , target       :: Target
  , registered   :: Flags
  , unregistered :: Flags
    -- | Which runs each of those two hears about (dwp #116).
  , registeredRuns   :: Runs
  , unregisteredRuns :: Runs
  , own          :: Maybe Rider
  , asks         :: [AskRow]
  , crews        :: [Member]
    -- | Whether this device's rider is sharing a run live right now.
  , liveRun      :: Bool
    -- | The conditions alerts it picked, per side (dwp #139).
  , conditions   :: Picks
  }

-- | A push_asks row: a today-only ask (day) is used once fired.
data AskRow = AskRow {rider :: Rider, minutes :: Int, day :: Maybe Day, fired :: Maybe Day}

-- | Whether a device asked for this: never the rider's own; an arriving goes
-- to who asked about that rider by name; the rest by the crews, help (and the
-- message after it) as any other kind. There is no list of riders a device
-- follows: a crew membership says that now, and it can only add — so help
-- turned off in one crew still comes through any other crew (virtual or real)
-- that covers the rider and has it on. Help is on by default everywhere.
--
-- A quiet rider's news goes out as a guest's would, through the unregistered
-- crew: their call for help too, which that crew's help (on unless turned
-- off) lets through.
--
-- One more holds back (dwp #249): a quick message that isn't a call for help,
-- from a crew-mate of a rider who is out sharing a run live. That rider's app
-- is given the message with every batch anyway ("Live.Feed" 'crewFor'), and a
-- banner sitting over the run's own message page only gets in its way. A call
-- for help, and the message after one, go out whatever.
wants :: Notice -> PushDevice -> Bool
wants n d
  -- the conditions are no rider's news: each device's own picks say (dwp #139)
  | Conditions a <- n.about = heard d.conditions a
  -- a test run's messages go to the rider's other devices only; the rest of it to no one
  | Just s <- tested n.about = case n.about of
      Said {} -> d.own == Just s.rider && d.device /= s.device
      _       -> False
  | d.own == Just rider || d.device == whose = False
  | heldCrewMate = False
  | Arriving _ minutes _ day <- n.about = any (asked minutes day) d.asks
  | otherwise = crewsSay
  where
    (rider, whose) = subject n.about
    -- What the crews that cover this rider say, joined. A crew can add; it can
    -- never take away, and a rider in no crew folds to Ignore, so it is just
    -- whichever of the two that covers everyone speaks for them.
    crewsSay = (hear everyone <> crew) == Notify
    everyone = if unknown then (d.unregistered, d.unregisteredRuns) else (d.registered, d.registeredRuns)
    crew = foldr (<>) Ignore [hear (m.flags, m.runs) | m <- d.crews, covered rider m]
    -- a crew says nothing of a run it doesn't hear about (dwp #116)
    hear (fs, rs) = if taken rs n.about then says n.about fs else Ignore
    -- dwp #249: the message this device is already given with its next batch.
    -- "Live.Feed" 'crewFor' says which senders those are, down to the same
    -- crew-mates 'mates' picks out, so holding one here holds a duplicate.
    heldCrewMate = case n.about of
      Said _ m False | not m.urgent -> d.liveRun && mates rider
      _ -> False
    mates r = any (covered r) d.crews
    -- the unregistered crew: a quiet rider, or one under a made-up name
    unknown = n.quiet || rider == guestName whose
    asked minutes day a = a.rider == rider && a.minutes == minutes && maybe True (\d' -> d' == day && isNothing a.fired) a.day

-- | What a membership says of a kind. 'Ignore' for the kinds a membership
-- says nothing about: a destination rides the device's own 'messages', and
-- an arriving is answered by an ask, not by a crew. A call for help is
-- help's; the message after one goes to both help and messages; any other
-- message is messages'.
says :: About -> Flags -> Notify
says about fs = case about of
  Started _   -> fs.fStarted
  Ended {}    -> fs.fEnded
  Said _ m after
    | m.urgent -> fs.fHelp
    | after -> fs.fHelp <> fs.fMessages
    | otherwise -> fs.fMessages
  Plan _      -> fs.fGoing
  Heading {}  -> Ignore
  Arriving {} -> Ignore
  Conditions _ -> Ignore

-- | Whether a crew that hears about these runs hears this (dwp #116). A call
-- for help, and the message after one, always; a plan says no activity, and
-- an arriving is answered by an ask: those too. The rest go by the run.
taken :: Runs -> About -> Bool
taken rs = \case
  Started s -> run s
  Ended s _ -> run s
  Said s m after -> m.urgent || after || run s
  Heading s -> run s
  Arriving {} -> True
  Plan _ -> True
  Conditions _ -> True
  where
    run s = counts rs s.downwind s.activity

-- | The test run a notice is about, if it is one.
tested :: About -> Maybe Session
tested = \case
  Started s -> pick s
  Ended s _ -> pick s
  Said s _ _ -> pick s
  Heading s -> pick s
  Arriving s _ _ _ -> pick s
  Plan _ -> Nothing
  Conditions _ -> Nothing
  where
    pick s = if s.test then Just s else Nothing

-- | Whose news it is: the rider, and the device that said it.
subject :: About -> (Rider, Device)
subject = \case
  Plan p -> (p.rider, p.device)
  Started s -> of_ s
  Ended s _ -> of_ s
  Said s _ _ -> of_ s
  Heading s -> of_ s
  Arriving s _ _ _ -> of_ s
  -- nobody's: 'wants' answers for it before asking whose it is
  Conditions _ -> (Rider "", Device "")
  where
    of_ s = (s.rider, s.device)

-- | What a notification says, and the data the apps act on.
data Alert = Alert {title :: Text, body :: Text, data_ :: Object, urgent :: Bool}

spotNames :: [(Text, Text)]
spotNames = [("kihei", "Kīhei"), ("maliko", "Maliko")]

follow :: Text
follow = "https://downwind.pro/live.html"

-- | What a notice says.
alert :: Notice -> Alert
alert n = case n.about of
  Plan p -> planAlert n.session n.at p
  Conditions a -> conditionsAlert n.session a
  -- a replay is never sent (Store.Push.runs leaves it out), so none of the
  -- wording for one is here
  Started s -> plain s (who s <> " started a run" <> where_ s) "Tap to follow live."
  Ended s began -> plain s (endTitle s) (if isJust s.ended then how s began else "No signal for 15 min (" <> how s began <> ").")
  Said s m after ->
    (base s ([("text", String m.text), ("urgent", Bool m.urgent)] <> [("emoji", String e) | Just e <- [emojiOf m]]))
      { title = (if s.test then "Test: " else "") <> maybe "" (<> " ") (emojiOf m) <> who s <> ": " <> m.text
      , body = hhmm m.t <> where_ s <> "." <> said s m after <> " Tap for the map."
      , urgent = m.urgent }
  Heading s ->
    (base s [("destination", toText (s.destination >>= (.name)))])
      { title = who s <> " is heading to " <> destName s
      , body = maybe "" hhmm s.destAt <> where_ s <> "." <> heading s <> " Tap for the map." }
  Arriving s minutes e _ ->
    (base s [("destination", toText (s.destination >>= (.name)))])
      { title = who s <> " is about " <> tshow (max 1 (fromMaybe minutes e.minutes)) <> " min from " <> destName s
      , body = fixed 1 e.km <> " km to go at " <> fixed 1 (fromMaybe 0 e.kmh) <> " km/h. Tap for the map." }
  where
    -- the message's own emoji, when its app gave it one
    emojiOf :: Message -> Maybe Text
    emojiOf m = case KM.lookup "emoji" m.extra of
      Just (String e) -> Just e
      _ -> Nothing
    plain s title body = (base s []) {title, body}
    base s extra = Alert {title = "", body = "", data_ = common s <> KM.fromList extra, urgent = False}
    common s = KM.fromList
      [ ("kind", String (noticeKind n.about)), ("rider", String (riderText s.rider)), ("session", String s.id)
      , ("replay", Bool (isJust s.replay)), ("test", Bool s.test), ("url", String (follow <> "?riders=" <> riderText s.rider)) ]
    endTitle s
      | isJust s.ended = who s <> " finished a run" <> where_ s
      | otherwise = who s <> "'s run" <> where_ s <> " went quiet"
    -- how long and how far, from the run's first session
    how s began = if km > 0 then took <> ", " <> fixed 1 km <> " km" else took
      where
        end = maybe s.started (\l -> maybe l (min l) s.ended) s.last
        mins = max 0 (round (realToFrac (elapsed began end) / 60 :: Double)) :: Int
        took
          | mins >= 60 = tshow (mins `div` 60) <> " h " <> T.justifyRight 2 '0' (tshow (mins `mod` 60)) <> " min"
          | otherwise = tshow mins <> " min"
        km = trackKm s
    said s m after
      | m.urgent, Just p <- pointNear s m.t = " Last position " <> fixed 5 (lat p.lat) <> ", " <> fixed 5 (lon p.lon) <> "."
      | after = " After asking for help."
      | otherwise = ""
    heading s = case s.destination >>= etaOf s of
      Just e | Just m <- e.minutes -> " " <> fixed 1 e.km <> " km, about " <> tshow m <> " min at the current speed."
      Just e -> " " <> fixed 1 e.km <> " km away."
      Nothing -> ""
    destName s = fromMaybe "" (s.destination >>= (.name))
    lat (Latitude x) = x
    lon (Longitude x) = x

-- | A going or not going.
planAlert :: Text -> Timestamp -> PlanNote -> Alert
planAlert sid received p =
  Alert
    { title = if p.going
        then who' <> " is going to " <> spotName <> " " <> (if p.moved then "now " else "") <> when
        else who' <> " isn't going to " <> spotName <> " " <> when <> " anymore"
    , body = case p.also of
        Just too | p.going -> "Also going: " <> too <> "."
        _                  -> "Tap to see who's going."
    , data_ = KM.fromList
        [ ("kind", String (if p.going then "going" else "not-going")), ("rider", String (riderText p.rider))
        , ("session", String sid), ("replay", Bool False), ("url", String ("https://downwind.pro/" <> spot <> ".html"))
        , ("spot", String spot), ("run", String p.run), ("at", String p.clock) ]
    , urgent = False }
  where
    who' = riderText p.rider
    spot = runSpot p.run
    spotName = fromMaybe spot (lookup spot spotNames)
    day = runDay p.run
    today = hstDay (utcTime received)
    when
      | day == T.pack (showGregorian today) = "at " <> p.clock
      | day == T.pack (showGregorian (addDays 1 today)) = "tomorrow at " <> p.clock
      | otherwise = "on " <> day <> " at " <> p.clock

-- | A conditions alert, as the bot says it: "🤙 Kīhei is looking good
-- (6/10)", and every side's score. Tapping opens the first side's page.
conditionsAlert :: Text -> Announce -> Alert
conditionsAlert sid a =
  Alert
    { title = case a.kind of
        Off -> names <> " " <> verb <> " dropping off"
        Consider -> "🤔 " <> names <> " " <> verb <> " worth considering (" <> told <> ")"
        Good -> "🤙 " <> names <> " " <> verb <> " looking good (" <> told <> ")"
        Really -> "🔥 " <> names <> " " <> verb <> " really good now (" <> told <> ")"
    , body = T.intercalate ", " [sideName s <> " " <> outOf10 (score s) | s <- allSides] <> ". Tap for conditions."
    , data_ = KM.fromList
        [ ("kind", String "conditions"), ("conditions", String (kindKey a.kind)), ("session", String sid)
        , ("replay", Bool False), ("sides", String (T.intercalate "," (map (sideKey . fst) a.sides)))
        , ("spot", String spot), ("url", String ("https://downwind.pro/" <> spot <> ".html")) ]
    , urgent = False }
  where
    ss = map fst a.sides
    names = T.intercalate " and " (zipWith (\i s -> if i == (0 :: Int) then sideName s else T.toLower (sideName s)) [0 ..] ss)
    verb = if length ss == 1 then "is" else "are"
    told = T.intercalate ", " (map (outOf10 . score) ss)
    score s = M.findWithDefault 0 s a.scores
    spot = maybe "kihei" sideSpot (case ss of
      s : _ -> Just s
      [] -> Nothing)

-- | A finished export, to the device that asked.
exportAlert :: ExportRow -> Alert
exportAlert e = case e.state of
  ExDone ->
    Alert
      { title = "Your data export is ready"
      , body = runs <> "Open the You page to copy the download link."
      , data_ = dat "done", urgent = False }
  _ ->
    Alert
      { title = "Your data export didn't work"
      , body = T.take 200 (fromMaybe "Try again from the You page." (e.why >>= nonEmpty))
      , data_ = dat "failed", urgent = False }
  where
    dat st = KM.fromList [("kind", String "export"), ("session", String e.id), ("state", String st)]
    size = case e.size of
      Just b | b /= 0 -> ", " <> fixed 1 (fromIntegral b / 1e6) <> " MB"
      _               -> ""
    runs = case e.runs of
      Just r | r /= 0 -> thousands r <> " runs" <> size <> ". "
      _               -> ""
    nonEmpty t = if T.null t then Nothing else Just t

-- | The APNs payload: the alert, the thread (the session) and the data.
apnsBody :: Alert -> Value
apnsBody a = Object (KM.insert "aps" aps a.data_)
  where
    aps = object $
      [ "alert" .= object ["title" .= a.title, "body" .= a.body], "sound" .= ("default" :: Text)
      , "thread-id" .= KM.lookup "session" a.data_ ]
        <> ["interruption-level" .= ("time-sensitive" :: Text) | a.urgent]

-- | The FCM v1 message: data only (strings), high priority, gone once
-- it's old news. The Android app builds the alert itself.
fcmBody :: Text -> Alert -> Value
fcmBody token a =
  object
    [ "message" .= object
        [ "token" .= token
        , "data" .= Object (KM.insert "title" (String a.title) (KM.insert "body" (String a.body) (KM.map asString a.data_)))
        , "android" .= object
            [ "priority" .= ("high" :: Text), "ttl" .= (tshow (round late :: Int) <> "s")
            , "collapse_key" .= collapseKey a ] ] ]
  where
    asString = \case
      Bool b -> String (if b then "1" else "0")
      String s -> String s
      v -> String (TE.decodeUtf8 (LBS.toStrict (encode v)))

-- | One alert per session and kind on a device's screen.
collapseKey :: Alert -> Text
collapseKey a = T.take 40 (str "session") <> "-" <> str "kind"
  where
    str k = case KM.lookup (K.fromText k) a.data_ of
      Just (String s) -> s
      _               -> ""

-- * Text

-- | Python's @f"{x:.Nf}"@: the double's exact value, rounded half to even.
fixed :: Int -> Double -> Text
fixed n x = sign <> T.pack (show whole) <> (if n > 0 then "." <> T.justifyRight n '0' (T.pack (show frac)) else "")
  where
    scaled = round (abs (toRational x) * 10 ^ n) :: Integer
    (whole, frac) = scaled `divMod` (10 ^ n)
    sign = if x < 0 && scaled /= 0 then "-" else ""

-- | Python's @f"{n:,}"@.
thousands :: Int -> Text
thousands n = (if n < 0 then "-" else "") <> T.pack (intercalate "," (reverse (map reverse (chunks (reverse (show (abs n)))))))
  where
    chunks [] = []
    chunks s  = take 3 s : chunks (drop 3 s)

tshow :: Show a => a -> Text
tshow = T.pack . show

riderText :: Rider -> Text
riderText (Rider r) = r

-- | Who a notice is about: their username as it is, never re-cased (dwp
-- #213). A guest's generated name (swift-honu) is shown as it was made.
who :: Session -> Text
who s = riderText s.rider

where_ :: Session -> Text
where_ s = maybe "" (" at " <>) (s.spot >>= (`lookup` spotNames))

toText :: Maybe Text -> Value
toText = maybe Null String

hhmm :: Timestamp -> Text
hhmm t = T.pack (formatTime defaultTimeLocale "%H:%M" (utcToLocalTime hst (utcTime t)))
