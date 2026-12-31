-- | The live feed's pure parts: the cases about the feed rather than the HTTP.
module Spec.FeedSpec (spec) where

import           API.Live
import           API.Types
import           API.Units
import           Data.Aeson      (Object, Value (Null, String), object, toJSON, (.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import qualified Data.Map.Strict as M
import           Data.Maybe      (listToMaybe)
import           Data.Text       (Text)
import qualified Data.Text       as T
import           Live.Feed
import           Test.Hspec

walter, dustin :: Rider
walter = Rider "walter"
dustin = Rider "dustin"

-- | Seconds into the test's epoch.
sec :: Double -> Timestamp
sec = Timestamp

pointAt :: Double -> Double -> LivePoint
pointAt t lat = LivePoint (sec t) (Latitude lat) (Longitude (-156.2)) (Just (Speed 4)) Nothing

batch :: Text -> [Double] -> Bool -> [QuickMessage] -> LiveBatch
batch sid ts = batchOf sid (Device ("d-" <> sid)) [pointAt t 20.9 | t <- ts] noExtras Nothing

-- | A batch with everything given. (Built whole: a record update here
-- would be ambiguous between the batch and the session.)
batchOf :: Text -> Device -> [LivePoint] -> Extras -> Maybe Escort -> Bool -> [QuickMessage] -> LiveBatch
batchOf sid who points extras escort ended msgs =
  LiveBatch
    { session = sid, device = who, spot = Just "maliko", started = sec 1000
    , points, messages = msgs, extras, escort, hints = [], acks = [], got = [], pins = [], ended, near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid
    , filler = False, test = False }

-- | A SUP outing (not a downwind): built whole, as 'batchOf' says.
sup :: LiveBatch
sup =
  LiveBatch
    { session = "s1", device = Device "d-s1", spot = Just "maliko", started = sec 1000
    , points = [pointAt 1000 20.9, pointAt 1700 20.9], messages = [], extras = noExtras, escort = Nothing, hints = [], acks = [], got = [], pins = []
    , ended = False, near = Nothing, alive = Nothing, downwind = Just False, activity = Nothing, route = Unsaid, filler = False, test = False }

-- | The rider's phone filling the watch's run (dwp #149): built whole, as
-- 'batchOf' says.
fill :: Text -> [Double] -> Bool -> LiveBatch
fill sid ts ended =
  LiveBatch
    { session = sid, device = Device "phone", spot = Nothing, started = sec 1000
    , points = [pointAt t 21.0 | t <- ts], messages = [], extras = noExtras, escort = Nothing, hints = [], acks = [], got = [], pins = []
    , ended, near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid, filler = True, test = False }

-- | Apply batches in turn, as walter unless the batch says another
-- device; the feed and each batch's edges.
run :: [(Rider, Timestamp, LiveBatch)] -> (Feed, [[EdgeKind]])
run = foldl step (emptyFeed, [])
  where
    step (f, out) (r, t, b) = case apply r Nothing t b f of
      Right (_, es, f') -> (f', out <> [map (.kind) es])
      Left why          -> error (show why)

spec :: Spec
spec = do
  it "starts a session once and keeps a point once per time" do
    given (run [(walter, sec 1010, batch "s1" [1000, 1010] False []), (walter, sec 1020, batch "s1" [1010, 1020] False [])]) \(f, es) -> do
      es `shouldBe` [[Started], []]
      map (\r -> length r.points) (snapshot Nothing (PointsAfter (sec 0)) (sec 1020) f).riders `shouldBe` [3]
      map (\r -> length r.points) (snapshot Nothing (PointsAfter (sec 1010)) (sec 1020) f).riders `shouldBe` [1]

  it "keeps each pin once, where the run was then (dwp #194)" do
    given (run [ (walter, sec 1010, pinned [(1000, 20.90), (1010, 20.91)] [(1005, Nothing)])
               , (walter, sec 1020, pinned [(1020, 20.92)] [(1005, Nothing), (1015, Just "📤 Sent: Going to be a while")]) ]) \(f, _) ->
      map (map (\p -> (p.t, p.name, p.lat))) (map (.pins) (snapshot Nothing (PointsAfter (sec 0)) (sec 1030) f).riders)
        `shouldBe` [[(sec 1005, Nothing, Latitude 20.90), (sec 1015, Just "📤 Sent: Going to be a while", Latitude 20.91)]]

  it "says each message once, and the end once" do
    given (run [(walter, sec 1010, batch "s1" [1010] False [m]), (walter, sec 1020, batch "s1" [1020] True [m, m2]), (walter, sec 1030, batch "s1" [] True [])]) \(_, es) ->
      es `shouldBe` [[Started, Said (said m 1010)], [Said (said m2 1020), Ended], []]

  it "refuses a session another device has, and a run turning escort" do
    given (run [(walter, sec 1010, batch "s1" [1010] False [])]) \(f, _) -> do
      fmap (const ()) (apply walter Nothing (sec 1020) (batchOf "s1" (Device "other") [] noExtras Nothing False []) f) `shouldBe` Left (Refusal "that session is taken")
      fmap (const ()) (apply walter Nothing (sec 1020) (batchOf "s1" (Device "d-s1") [] noExtras (Just (Escort escortIcon Nothing [])) False []) f)
        `shouldBe` Left (Refusal "a run can't become an escort, or an escort a run")

  it "lets the rider's phone fill the watch's run where the watch has nothing" do
    -- the watch to 1020, the phone all along; the watch quiet from 1020 to 1100
    given (run [ (walter, sec 1020, batch "s1" [1000, 1010, 1020] False [])
               , (walter, sec 1040, fill "s1" [1000 .. 1040] False)
               , (walter, sec 1100, fill "s1" [1041 .. 1100] True)
               , (walter, sec 1110, batch "s1" [1100, 1110] False []) ]) \(f, es) -> do
      es `shouldBe` [[Started], [], [], []]
      given (f.sessions M.! "s1") \s -> do
        -- the phone's from 1051 (over 30 s after the watch's last) to 1100,
        -- before the watch's own 1100 came
        M.keys s.points `shouldBe` map sec ([1000, 1010, 1020] <> [1051 .. 1100] <> [1110])
        s.device `shouldBe` Device "d-s1"
        s.ended `shouldBe` Nothing -- a filler never ends the run
      map (.session) (snapshot Nothing (PointsAfter (sec 0)) (sec 1110) f).riders `shouldBe` ["s1"]

  it "lets a filler add nothing to a run that isn't there, or another rider's, or one ended" do
    fmap (const ()) (apply walter Nothing (sec 1020) (fill "s1" [1010] False) emptyFeed) `shouldBe` Left (Refusal "no such session")
    given (run [(walter, sec 1010, batch "s1" [1010] False [])]) \(f, _) ->
      fmap (const ()) (apply dustin Nothing (sec 1020) (fill "s1" [1060] False) f) `shouldBe` Left (Refusal "that session is taken")
    given (run [(walter, sec 1010, batch "s1" [1010] True []), (walter, sec 1100, fill "s1" [1050 .. 1100] False)]) \(f, _) ->
      M.keys (f.sessions M.! "s1").points `shouldBe` [sec 1010]

  it "shows a run live, then quiet, then ended, and drops it after an hour" do
    given (run [(walter, sec 1020, batch "s1" [1000, 1010, 1020] False [])]) \(f, _) -> do
      map (.state) (riders f (sec 1020)) `shouldBe` ["live"]
      map (.state) (riders f (later (active + 1) (sec 1020))) `shouldBe` ["quiet"]
      riders f (later (finishShown + 1) (sec 1020)) `shouldBe` []
      (snapshot (Just [dustin]) (PointsAfter (sec 0)) (sec 1020) f).riders `shouldBe` []

  it "keeps a run whose GPS is out live, with when it last spoke and its heart rate" do
    given (run [(walter, sec 1020, batch "s1" [1000, 1010, 1020] False [])]) \(f, _) -> do
      case apply walter Nothing (later active (sec 1020)) noFix f of
        Left why -> expectationFailure (show why)
        Right (_, es, f') -> do
          es `shouldBe` []
          map (.state) (riders f' quietAt) `shouldBe` ["live"]
          map (fmap (.hr) . (.alive)) (riders f' quietAt) `shouldBe` [Just (Just 150)]
          fst (due quietAt f') `shouldBe` []
      map (.alive) (riders f (sec 1020)) `shouldBe` [Nothing]

  it "keeps a rider asking for help listed, and drops a plain message after a while" do
    given (run [(walter, sec 1010, batch "s1" [1010] False [help]), (dustin, sec 1010, batch "s2" [1010] False [m])]) \(f, _) -> do
      map (.rider) (riders f (later (2 * 3600) (sec 1010))) `shouldBe` [walter]
      map (fmap (.text) . (.message)) (riders f (later 600 (sec 1010))) `shouldBe` [Just "Going to be a while", Just "Need help"]
      map (fmap (.text) . (.message)) (riders f (later 1000 (sec 1010))) `shouldBe` [Nothing, Just "Need help"]

  it "says Need help again only after another message, and stops listing a rider once they say more" do
    given (run [ (walter, sec 1010, batch "s1" [1010] False [help])
               , (walter, sec 1020, batch "s1" [1020] False [helpAt "q4" 1020, helpAt "q5" 1021])
               , (walter, sec 1030, batch "s1" [1030] False [okAt 1030])
               , (walter, sec 1040, batch "s1" [1040] False [helpAt "q6" 1040]) ]) \(f, es) -> do
      map (length . filter isSaid) es `shouldBe` [1, 0, 1, 1]
      map (fmap (.text) . (.message)) (riders f (later (2 * 3600) (sec 1040))) `shouldBe` [Just "Need help"]
    given (run [(walter, sec 1010, batch "s1" [1010] False [help]), (walter, sec 1030, batch "s1" [1030] False [okAt 1030])]) \(f, _) ->
      map (.rider) (riders f (later (2 * 3600) (sec 1030))) `shouldBe` []

  it "shows a test run only to a page asking for its rider, and gives it no went" do
    given (run [(walter, sec 1700, tested)]) \(f, _) -> do
      map (.rider) (riders f (sec 1700)) `shouldBe` []
      map (\r -> (r.rider, r.test)) (snapshot (Just [walter]) (PointsAfter (sec 0)) (sec 1700) f).riders `shouldBe` [(walter, True)]
      map (.kind) (fst (due (later active (sec 1700)) f)) `shouldBe` [WentQuiet]

  it "shows each rider's latest session only" do
    given (run [(walter, sec 1010, batch "s1" [1010] True []), (walter, sec 1100, batchOf "s2" (Device "d-s1") [pointAt 1100 20.9] noExtras Nothing False [])]) \(f, _) ->
      map (.session) (riders f (sec 1100)) `shouldBe` ["s2"]

  it "ends a session its device left open when the device starts another" do
    given (run [ (walter, sec 1010, batchOf "s1" (Device "phone") [pointAt 1010 20.9] noExtras Nothing False [])
               , (walter, sec 1100, batchOf "s2" (Device "phone") [pointAt 1100 20.9] noExtras Nothing False []) ]) \(f, es) -> do
      es `shouldBe` [[Started], [Started, Ended]]
      (f.sessions M.! "s1").ended `shouldBe` Just (sec 1100)
      (f.sessions M.! "s2").ended `shouldBe` Nothing

  it "ends a rider's other escort when they start a new one, from any device" do
    given (run [ (dustin, sec 1010, batchOf "e1" (Device "old") [pointAt 1010 20.9] noExtras (Just boat) False [])
               , (dustin, sec 1100, batchOf "e2" (Device "new") [pointAt 1100 20.9] noExtras (Just boat) False []) ]) \(f, es) -> do
      es `shouldBe` [[Started], [Started, Ended]]
      map (.session) (snapshot Nothing (PointsAfter (sec 0)) (sec 1100) f).escorts `shouldBe` ["e2"]

  it "lets an admin end a rider's sessions, and refuses anything more from them" do
    given (run [(walter, sec 1010, batch "s1" [1010] False [])]) \(f, _) -> do
      given (endRider Nothing walter (sec 1020) f) \(sids, es, f') -> do
        sids `shouldBe` ["s1"]
        map (.kind) es `shouldBe` [Ended]
        map (.state) (riders f' (sec 1020)) `shouldBe` ["ended"]
        fmap (const ()) (apply walter Nothing (sec 1030) (batch "s1" [1030] False []) f') `shouldBe` Left (Refusal "this live session was ended")
      -- escorts only leaves the run alone
      given (endRider (Just True) walter (sec 1020) f) \(none, _, _) -> none `shouldBe` []

  it "refuses a banned rider's batches until the ban is over" do
    given (run [(walter, sec 1010, batch "s1" [1010] False [])]) \(f, _) -> do
      given (ban walter (sec 1610) (sec 1010) f) \(banned, sids, _, f') -> do
        (banned, sids) `shouldBe` ([ByRider walter], ["s1"])
        fmap (const ()) (apply walter Nothing (sec 1020) (batch "s2" [1020] False []) f') `shouldBe` Left (Refusal "live sharing is off for 10 more min")
        fmap (const ()) (apply dustin Nothing (sec 1020) (batch "s3" [1020] False []) f') `shouldBe` Right ()
        fmap (const ()) (apply walter Nothing (sec 1611) (batch "s2" [1611] False []) f') `shouldBe` Right ()
        fmap (const ()) (apply walter Nothing (sec 1020) (batch "s2" [1020] False []) (snd (unban walter f'))) `shouldBe` Right ()
        (prune (sec 1611) f').bans `shouldBe` M.empty

  it "tells guests that share a name apart by their devices (dwp #201)" do
    guestName guestB `shouldBe` guest
    -- a guest's new escort leaves the other guest's alone
    given (run [ (guest, sec 1010, batchOf "e1" guestA [pointAt 1010 20.9] noExtras (Just boat) False [])
               , (guest, sec 1100, batchOf "e2" guestB [pointAt 1100 20.9] noExtras (Just boat) False []) ]) \(f, es) -> do
      es `shouldBe` [[Started], [Started]]
      map (.session) (snapshot Nothing (PointsAfter (sec 0)) (sec 1100) f).escorts `shouldBe` ["e2", "e1"]
    -- a ban by the name is for the device seen live as it, not the other
    given (run [(guest, sec 1010, batchOf "s1" guestA [pointAt 1010 20.9] noExtras Nothing False [])]) \(f, _) ->
      given (ban guest (sec 1610) (sec 1010) f) \(banned, sids, _, f') -> do
        (banned, sids) `shouldBe` ([ByDevice guestA], ["s1"])
        fmap (const ()) (apply guest Nothing (sec 1020) (batchOf "s2" guestA [pointAt 1020 20.9] noExtras Nothing False []) f')
          `shouldBe` Left (Refusal "live sharing is off for 10 more min")
        fmap (const ()) (apply guest Nothing (sec 1020) (batchOf "s3" guestB [pointAt 1020 20.9] noExtras Nothing False []) f') `shouldBe` Right ()
        map (sharerName . fst) (M.toList f'.bans) `shouldBe` [guest]
        given (unban guest f') \(lifted, f'') -> do
          lifted `shouldBe` [ByRider guest, ByDevice guestA]
          f''.bans `shouldBe` M.empty
    -- a guest not seen live is banned by its name
    fst4 (ban guest (sec 1610) (sec 1010) emptyFeed) `shouldBe` [ByRider guest]
    map (sharerFrom . sharerKey) [ByRider walter, ByDevice guestA] `shouldBe` [ByRider walter, ByDevice guestA]

  it "thins a first load to the trail, keeping the last point" do
    given (run [(walter, sec 3000, batch "s1" [1 .. 3001] False [])]) \(f, _) -> do
      map (\r -> (length r.points, (.t) <$> lastOf r.points)) (riders f (sec 3001)) `shouldBe` [(1001, Just (sec 3001))]

  it "counts a destination changed during the run, and gives its ETA" do
    given (run [ (walter, sec 1000, batchOf "s1" (Device "d-s1") [pointAt 1000 20.9] (dest "Kanaha" 20.95) Nothing False [])
              , (walter, sec 1060, batchOf "s1" (Device "d-s1") [pointAt 1040 20.91, pointAt 1060 20.92] (dest "Kahului" 21.0) Nothing False []) ]) \(f, es) -> do
      es `shouldBe` [[Started], [DestinationChanged]]
      map (\r -> ((.name) <$> r.destination, r.eta)) (riders f (sec 1060))
        `shouldBe` [(Just (Just "Kahului"), Just (Eta {km = 8.9, kmh = Just 200.2, minutes = Just 3}))]

  it "lists escorts apart, and finds who's near" do
    given (run [ (walter, sec 1000, batch "s1" [1000] False [])
              , (dustin, sec 1000, batchOf "s2" (Device "d-s2") [pointAt 1000 21.0] noExtras Nothing False [])
              , (Rider "boat", sec 1000, batchOf "e1" (Device "d-e1") [pointAt 1000 20.9] noExtras (Just (Escort "⛵" (Just "Support") ["walter"])) False []) ]) \(f, _) -> do
      map (.rider) (riders f (sec 1000)) `shouldBe` [dustin, walter]
      map (\e -> (e.icon, e.label)) (snapshot Nothing (PointsAfter (sec 0)) (sec 1000) f).escorts `shouldBe` [("⛵", Just "Support")]
      given (near "s1" (sec 2000) (sec 1000) f) \n ->
        (map (.rider) n.riders, map (.session) n.escorts) `shouldBe` ([], ["e1"])
      map (\r -> length r.points) (near "s2" (sec 2000) (sec 1000) f).riders `shouldBe` []

  it "brings a rider what crew-mates sent, from a run or an escort, and nobody else's (unified messages)" do
    given (run [ (Rider "boat", sec 1000, hinted [wider 1000, hazard 1010])
               , (dustin, sec 1005, batchOf "s2" (Device "d-s2") [pointAt 1005 20.8] noExtras Nothing False [pickUp, help])
               , (Rider "jeff", sec 1005, batchOf "s3" (Device "d-s3") [pointAt 1005 20.8] noExtras Nothing False [okAt 1005])
               , (walter, sec 1012, receiving ["q9"] []) ]) \(f0, _) ->
      given f0 {crews = crewmatesOf [[walter, dustin, Rider "boat"], [Rider "jeff"]]} \f -> do
        map (\c -> (c.name, c.role, map (.id) c.hints)) (crewFor "s1" (sec 1020) f)
          `shouldBe` [(Rider "boat", "escort", ["h1", "h2"]), (dustin, "rider", ["q9", "q3"])]
        -- a rider's message in a hint's shape, with its look; an older app's
        -- call for help in the look help has
        [(h.kind, h.text, KM.lookup "emoji" h.extra, KM.lookup "color" h.extra) | c <- crewFor "s1" (sec 1020) f, c.name == dustin, h <- c.hints]
          `shouldBe` [ ("message", Just "Pick me up", Just (String "🚙"), Just (String "yellow"))
                     , ("message", Just "Need help", Just (String "🆘"), Just (String "red")) ]
        -- the escort is with walter only, and walter sent nothing
        crewFor "s2" (sec 1020) f `shouldBe` []
        -- jeff's crew has nobody else in it
        crewFor "s3" (sec 1020) f `shouldBe` []
        -- the sender hears whose device took it
        [(h.id, h.got) | h <- sentFrom "s2" (sec 1020) f] `shouldBe` [("q9", M.fromList [("walter", sec 1012)]), ("q3", M.empty)]
        -- gone after 'hintShown'
        crewFor "s1" (later hintShown (sec 1011)) f `shouldBe` []

  it "gives a message no look an older app didn't send; what it sent comes with it" do
    map (\m -> KM.lookup "color" m.extra) . (.messages)
      <$> parseLive (sec 1000) (Device "d-s1") (KM.insert "messages" (toJSON [plain, looked]) (body False []))
      `shouldBe` Right [Nothing, Just (String "yellow")]

  it "carries an escort's hints for 'hintShown'" do
    given (run [(Rider "boat", sec 1000, hinted [wider 1000, hazard 1010])]) \(f, _) -> do
      map (map (.kind) . (.hints)) (snapshot Nothing (PointsAfter (sec 0)) (sec 1020) f).escorts
        `shouldBe` [["wider", "hazard"]]
      -- the first has gone stale by the next batch; the same id isn't kept twice
      given (run' f (later hintShown (sec 1005)) (hinted [hazard 1010])) \f' ->
        map (map (.id) . (.hints)) (snapshot Nothing (PointsAfter (sec 0)) (later hintShown (sec 1005)) f').escorts
          `shouldBe` [["h2"]]

  it "takes hints from an escort only; one it can't take is left out, not the batch" do
    map (.kind) . (.hints) <$> parseLive (sec 1000) (Device "d-e1") (body True [hintJson "wider" False])
      `shouldBe` Right ["wider"]
    -- a rider's hints are left out, not the batch (dwp #227)
    map (.kind) . (.hints) <$> parseLive (sec 1000) (Device "d-s1") (body False [hintJson "wider" False])
      `shouldBe` Right []
    -- a hazard without its place is left out; the escort's batch still goes (dwp #204)
    map (.kind) . (.hints) <$> parseLive (sec 1000) (Device "d-e1") (body True [hintJson "hazard" False, hintJson "wider" False])
      `shouldBe` Right ["wider"]
    map (.lat) . (.hints) <$> parseLive (sec 1000) (Device "d-e1") (body True [hintJson "hazard" True])
      `shouldBe` Right [Just (Latitude 20.95)]

  it "fits or leaves out what it can't take, and the batch still goes (dwp #227)" do
    let msgs = [ object ["id" .= ("m1-00000000" :: Text), "t" .= (1000 :: Double), "text" .= ("  Going\nin \x7f" <> T.replicate 50 "a" :: Text)]
               , object ["id" .= ("m2-00000000" :: Text), "t" .= (999999 :: Double), "text" .= ("\x00A0" :: Text), "urgent" .= True]
               , object ["id" .= ("m3-00000000" :: Text), "t" .= (1000 :: Double), "text" .= (" " :: Text)]
               , object ["id" .= ("no" :: Text), "t" .= (1000 :: Double), "text" .= ("I'm OK" :: Text)] ]
        pts = [ object ["t" .= (1000 :: Double), "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double), "hr" .= (300 :: Double), "spd" .= (-1 :: Double)]
              , object ["t" .= (1001 :: Double), "lat" .= (200 :: Double), "lon" .= (-156.2 :: Double)]
              , object ["t" .= (999999 :: Double), "lat" .= (20.9 :: Double), "lon" .= (-156.2 :: Double)] ]
        o = KM.insert "route" (object ["id" .= ("x" :: Text)]) (KM.insert "foil" (String (T.replicate 200 "f"))
              (KM.insert "messages" (toJSON msgs) (KM.insert "points" (toJSON pts) (body False []))))
    given (parseLive (sec 1000) (Device "d-s1") o) \case
      Left why -> expectationFailure (show why)
      Right b -> do
        -- one line, cut to 40; a call for help with no words says so, at the time it came
        map (\q -> (q.id, q.text, q.t)) b.messages
          `shouldBe` [("m1-00000000", "Going in  " <> T.replicate 30 "a", sec 1000), ("m2-00000000", "Need help", sec 1000)]
        -- a heart rate or speed out of range isn't said; a point out of range is left out
        map (\p -> (p.t, p.hr, p.spd)) b.points `shouldBe` [(sec 1000, Nothing, Nothing)]
        (b.extras.foil, b.route) `shouldBe` (Unsaid, Unsaid)
    messagesLeftOut (sec 1000) o `shouldBe` [("m3-00000000", "a message has words"), ("no", "a message's id is a UUID")]

  it "takes a rider's map emoji; text or an escort's icon says nothing, and the batch still goes" do
    map riderEmojiOk ["🦈", "\x1F3C4\x200D\x2640\xFE0F", "🛥️", "⚠️", "D", "🦈 shark", ""] `shouldBe` [True, False, False, False, False, False, False]
    (.emoji) . (.extras) <$> parseLive (sec 1000) (Device "d-s1") (withEmoji " 🦈 ") `shouldBe` Right (SetTo "🦈")
    (.emoji) . (.extras) <$> parseLive (sec 1000) (Device "d-s1") (withEmoji "⛵") `shouldBe` Right Unsaid
    (.emoji) . (.extras) <$> parseLive (sec 1000) (Device "d-s1") (KM.insert "emoji" Null (body False [])) `shouldBe` Right Cleared

  it "keeps an escort's own words, what else comes with them, and who acknowledged them" do
    fmap (map (\h -> (h.kind, h.text, KM.lookup "color" h.extra)) . (.hints))
      (parseLive (sec 1000) (Device "d-e1") (body True [written [("text", "Take a breath"), ("color", "green")]]))
      `shouldBe` Right [("message", Just "Take a breath", Just "green")]
    map (.text) . (.hints) <$> parseLive (sec 1000) (Device "d-e1") (body True [written [("color", "green")]])
      `shouldBe` Right []
    -- 40 characters as the phone shows them, more code points here: cut, not refused
    map (.text) . (.hints) <$> parseLive (sec 1000) (Device "d-e1")
        (body True [written [("text", T.replicate 38 "a" <> " \x1F44D\x1F3FD\nok")]])
      `shouldBe` Right [Just (T.replicate 38 "a" <> " \x1F44D")]
    given (run [(Rider "boat", sec 1000, hinted [wider 1000]), (walter, sec 1010, acking ["h1"])]) \(f, _) ->
      map (map (.seen) . (.hints)) (snapshot Nothing (PointsAfter (sec 0)) (sec 1020) f).escorts
        `shouldBe` [[M.fromList [("walter", sec 1010)]]]

  it "says whose device took a hint to show, and counts an acknowledgement as having it" do
    given (run [(Rider "boat", sec 1000, hinted [wider 1000, hazard 1000]), (walter, sec 1010, receiving ["h2"] ["h1"])]) \(f, _) ->
      map (map (\h -> (h.id, h.got, h.seen)) . (.hints)) (snapshot Nothing (PointsAfter (sec 0)) (sec 1020) f).escorts
        `shouldBe` [[ ("h1", M.fromList [("walter", sec 1010)], M.fromList [("walter", sec 1010)])
                    , ("h2", M.fromList [("walter", sec 1010)], M.empty) ]]
    fmap (.got) (parseLive (sec 1000) (Device "d-s1") (KM.insert "got" (toJSON ["h1-00000000" :: Text]) (body False [])))
      `shouldBe` Right ["h1-00000000"]
    -- one that isn't a hint's id is left out; the batch still goes
    fmap (.got) (parseLive (sec 1000) (Device "d-s1") (KM.insert "got" (toJSON ["h1-00000000", "not one" :: Text]) (body False [])))
      `shouldBe` Right ["h1-00000000"]

  it "logs an escort's hints once, and what riders' devices said of them (dwp #209)" do
    given (run [(Rider "boat", sec 1000, hinted [wider 1000]), (Rider "boat", sec 1005, hinted [wider 1000, hazard 1005])
               , (walter, sec 1010, receiving ["h2"] ["h1"]), (walter, sec 1015, receiving ["h2"] ["h1"])]) \(f, _) ->
      given (take_ f) \(taken, _) ->
        [(sid, M.keys p.newHints, M.toList p.newReceipts) | (sid, _, p) <- taken]
          `shouldBe` [ ("e1", ["h1", "h2"], [])
                     , ("s1", [], [(("h1", "acked"), sec 1010), (("h1", "got"), sec 1010), (("h2", "got"), sec 1010)]) ]

  it "says once that a rider went off their route, and when they're back on it" do
    given (run [(walter, sec (1000 + 10 * fromIntegral i), routed i st) | (i, st) <- zip [0 ..] ["on", "near", "off", "near", "off", "on", "off"]]) \(f, es) -> do
      es `shouldBe` [[Started], [], [OffRoute], [], [], [BackOnRoute], [OffRoute]]
      map (fmap (.state) . (.route)) (riders f (sec 1060)) `shouldBe` [Just "off"]
      -- a route dropped while off: no back on, and nothing listed
      given (run' f (sec 1070) (routedAs 7 Cleared)) \f' ->
        map (.route) (riders f' (sec 1070)) `shouldBe` [Nothing]

  it "finds a run gone quiet once, and one long enough for its went" do
    given (run [(walter, sec 1700, batch "s1" [1000, 1700] False [])]) \(f, _) -> do
      given (due (later active (sec 1700)) f) \(es, f') -> do
        map (.kind) es `shouldBe` [WentDue, WentQuiet]
        map (.kind) (fst (due (later active (sec 1800)) f')) `shouldBe` [WentDue]
        map (.kind) (fst (due (later active (sec 1800)) (markWent "s1" 7 f'))) `shouldBe` []

  it "gives no went to a run that isn't a downwind" do
    given (run [(walter, sec 1700, sup)]) \(f, _) ->
      map (.kind) (fst (due (later active (sec 1700)) f)) `shouldBe` [WentQuiet]

  it "takes what's pending once, and forgets old sessions" do
    given (run [(walter, sec 1000, batch "s1" [1000, 1010] False [m])]) \(f, _) -> do
      given (take_ f) \(taken, f') -> do
        map (\(sid, _, p) -> (sid, M.size p.newPoints, M.size p.newMessages)) taken `shouldBe` [("s1", 2, 1)]
        map (\(sid, _, _) -> sid) (fst (take_ f')) `shouldBe` []
      M.keys (prune (later (liveKeep + 1) (sec 1010)) f).sessions `shouldBe` []

  it "names a guest from its device, the same every time" do
    map guestName [Device "56475aa75463474c0285df5dbf2bcab7", Device "replay", Device "0000000a"]
      `shouldBe` [Rider "quiet-mahi-590", Rider "zippy-ulua-111", Rider "brave-honu-0"]
  where
    m = QuickMessage "q1" (sec 1015) "Going to be a while" False KM.empty
    m2 = QuickMessage "q2" (sec 1016) "I'm OK" False KM.empty
    help = QuickMessage "q3" (sec 1010) "Need help" True KM.empty
    helpAt i at = QuickMessage i (sec at) "Need help" True KM.empty
    pickUp = QuickMessage "q9" (sec 1005) "Pick me up" False (KM.fromList ["emoji" .= ("🚙" :: Text), "color" .= ("yellow" :: Text)])
    plain = object ["id" .= ("m1-00000000" :: Text), "t" .= (1000 :: Double), "text" .= ("I'm OK" :: Text)]
    looked = object ["id" .= ("m2-00000000" :: Text), "t" .= (1000 :: Double), "text" .= ("Pick me up" :: Text), "color" .= ("yellow" :: Text)]
    okAt at = QuickMessage ("ok" <> T.pack (show (round at :: Int))) (sec at) "I'm OK" False KM.empty
    isSaid = \case
      Said _ -> True
      _ -> False
    said q at = Message q.id q.t q.text q.urgent (sec at) q.extra
    riders f t = (snapshot Nothing (PointsAfter (sec 0)) t f).riders
    boat = Escort escortIcon Nothing []
    -- two guests' devices that get the same name
    guestA = Device "00000000aaaa"
    guestB = Device "000fa000bbbb"
    guest = guestName guestA
    fst4 (a, _, _, _) = a
    -- past 'active' since the last point, heard from a minute before
    quietAt = later (active + 60) (sec 1020)
    noFix =
      LiveBatch
        { session = "s1", device = Device "d-s1", spot = Just "maliko", started = sec 1000, points = [], messages = []
        , extras = noExtras, escort = Nothing, hints = [], acks = [], got = [], pins = [], ended = False, near = Nothing, alive = Just (Alive (later active (sec 1020)) (Just 150)), downwind = Nothing, activity = Nothing, route = Unsaid, filler = False, test = False }
    dest name lat = Extras Unsaid Unsaid (SetTo (Destination (Just name) (Latitude lat) (Longitude (-156.2)))) Unsaid
    lastOf = listToMaybe . reverse
    given x k = k x
    wider at = Hint "h1" (sec at) "wider" Nothing [] Nothing Nothing KM.empty M.empty M.empty
    hazard at = Hint "h2" (sec at) "hazard" Nothing ["walter"] (Just (Latitude 20.95)) (Just (Longitude (-156.3))) KM.empty M.empty M.empty
    -- an escort's batch with hints, built whole, as 'batchOf' says
    hinted hs =
      LiveBatch
        { session = "e1", device = Device "d-e1", spot = Nothing, started = sec 1000, points = [pointAt 1000 20.9]
        , messages = [], extras = noExtras, escort = Just (Escort "⛵" (Just "Support") ["walter"]), hints = hs, acks = [], got = [], pins = []
        , ended = False, near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid, filler = False, test = False }
    routed i st = routedAs i (SetTo (RouteNow "pailolo" "Pailolo Channel" st (Just "left") 120))
    -- a run's batch with its route, built whole, as 'batchOf' says
    routedAs :: Int -> Setting RouteNow -> LiveBatch
    routedAs i r =
      LiveBatch
        { session = "s1", device = Device "d-s1", spot = Just "maliko", started = sec 1000
        , points = [pointAt (1000 + 10 * fromIntegral i) 20.9], messages = [], extras = noExtras, escort = Nothing
        , hints = [], acks = [], got = [], pins = [], ended = False, near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = r, filler = False, test = False }
    -- a test run's batch (the simulator, Test mode), built whole
    tested =
      LiveBatch
        { session = "s1", device = Device "d-s1", spot = Just "maliko", started = sec 1000
        , points = [pointAt 1000 20.9, pointAt 1700 20.9], messages = [], extras = noExtras, escort = Nothing, hints = [], acks = [], got = [], pins = []
        , ended = False, near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid, filler = False, test = True }
    -- a rider's batch with its pins (dwp #194), built whole
    pinned :: [(Double, Double)] -> [(Double, Maybe Text)] -> LiveBatch
    pinned pts ps =
      LiveBatch
        { session = "s1", device = Device "d-s1", spot = Just "maliko", started = sec 1000
        , points = [pointAt t lat | (t, lat) <- pts], messages = [], extras = noExtras, escort = Nothing
        , hints = [], acks = [], got = [], pins = [LivePin (sec t) n | (t, n) <- ps], ended = False, near = Nothing
        , alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid, filler = False, test = False }
    -- a rider's batch acknowledging hints, built whole
    acking as = receiving [] as
    -- a rider's batch saying which hints its device took, and which it acknowledged
    receiving gs as =
      LiveBatch
        { session = "s1", device = Device "d-s1", spot = Just "maliko", started = sec 1000
        , points = [pointAt 1010 20.9], messages = [], extras = noExtras, escort = Nothing
        , hints = [], acks = as, got = gs, pins = [], ended = False, near = Nothing, alive = Nothing, downwind = Nothing, activity = Nothing, route = Unsaid, filler = False, test = False }
    written :: [(Text, Text)] -> Value
    written kvs = object (["id" .= ("h1-00000000" :: Text), "t" .= (1000 :: Double)] <> [Key.fromText k .= v | (k, v) <- kvs])
    withEmoji :: Value -> Object
    withEmoji e = KM.insert "emoji" e (body False [])
    body :: Bool -> [Value] -> Object
    body escorting hs =
      KM.fromList
        ( [ ("session", "e1-00000000"), ("started", "1970-01-01T00:16:40Z"), ("points", toJSON ([] :: [Value]))
          , ("hints", toJSON hs) ]
            <> [("escort", object ["label" .= ("Support" :: Text), "icon" .= ("⛵" :: Text)]) | escorting] )
    hintJson :: Text -> Bool -> Value
    hintJson kind placed =
      object (["id" .= ("h1-00000000" :: Text), "t" .= (1000 :: Double), "kind" .= kind]
        <> concat [["lat" .= (20.95 :: Double), "lon" .= (-156.3 :: Double)] | placed])
    run' f t b = either (error . show) (\(_, _, f') -> f') (apply (Rider "boat") Nothing t b f)
