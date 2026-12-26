-- | Edits to a rider's runs and gear, queued on a device and sent whenever
-- it can (dwp #175).
--
-- Each edit says what it changes a field from and to, and carries an id
-- the device made when the rider asked for it. Sending one again is
-- harmless: an id already here is only acknowledged. dwp-api checks the
-- shape and who asks, keeps the edit, and hands it to the bot on pitrick
-- (@dwp/api/edit@), which reads the field as it is now and reports how it
-- went (@dwp/bot/edit@):
--
-- * applied: the field was @from@, and is now @to@;
-- * same: it was already @to@ (two devices asking the same thing don't
--   conflict);
-- * conflict: it was something else, which @current@ says, and was left
--   alone;
-- * refused: the edit can't be done (not the rider's run, no such
--   activity), with @why@;
-- * failed: it should have worked and didn't, with @why@.
--
-- An object value is compared key by key, only the keys @to@ has, so an
-- edit of one key of a piece of gear leaves the others alone.
--
-- Each edit says what it's of, its subject: a run (with the run's id),
-- the rider's gear, or the rider. dwp-api checks the run id goes with the
-- subject; the bot, which knows the fields, that the field is one of the
-- subject's. The fields (the bot's, live/API.md): @activity@, @downwind@,
-- @gear:\<kind\>@, @trim@, @glitch:\<tsi\>@, @split@, @join@ of a run;
-- @gear-item:\<kind\>@ of the rider's gear; @name@ of the rider.
module API.Edits
  ( EditReq (..)
  , Subject (..)
  , subjectText
  , parseSubject
  , impliedSubject
  , EditState (..)
  , editStateText
  , parseEditState
  , EditRow (..)
  , EditView (..)
  , SyncedEdit (..)
  , editChanged
  , Accepted (..)
  , Outcome (..)
  , parseEdits
  , parseOutcome
  , maxBody
  , maxBatch
  , maxValue
  , recentDays
  , recentCount
  ) where

import           API.Check            (Check, asList, asNumber, asObject,
                                       asText, field, keep, orRefuse, refuse)
import           API.Types            (Device, Rider)
import           API.Units            (Timestamp (..))
import           Data.Aeson           (Object, ToJSON (..), Value (..), object,
                                       (.=))
import qualified Data.Aeson           as A
import qualified Data.Aeson.KeyMap    as KM
import qualified Data.ByteString.Lazy as LBS
import           Data.Char            (isAsciiLower, isAsciiUpper, isControl,
                                       isDigit, isHexDigit, isSpace)
import           Data.Text            (Text)
import           Data.Maybe           (fromMaybe)
import qualified Data.Text            as T
import qualified Data.Text.Encoding   as TE

maxBody :: Int
maxBody = 64 * 1024

-- | Edits in one call.
maxBatch :: Int
maxBatch = 50

-- | A from or a to, as JSON bytes.
maxValue :: Int
maxValue = 2048

-- | How far back a device's state shows its rider's edits, and how many.
recentDays :: Double
recentDays = 30

recentCount :: Int
recentCount = 50

-- | One edit as a device sends it. @from@ and @to@ are any JSON (null is
-- a value: no gear, no trim). No @from@ at all is a device that can't know
-- what the field is (a run's wing, which the published files don't carry):
-- the edit applies whatever it is.
data EditReq = EditReq
  { id      :: Text -- ^ the device's, lower case
  , subject :: Subject
  , run     :: Maybe Text -- ^ the run's id (dwid), lower case; only for a run's edit
  , field :: Text
  , from  :: Maybe Value -- ^ Nothing: not said
  , to    :: Value
  , made  :: Timestamp -- ^ when the rider asked, the device's clock
  }
  deriving stock (Eq, Show)

-- | What an edit is of.
data Subject = OfRun | OfGear | OfRider
  deriving stock (Eq, Show, Enum, Bounded)

subjectText :: Subject -> Text
subjectText = \case
  OfRun -> "run"
  OfGear -> "gear"
  OfRider -> "rider"

parseSubject :: Text -> Maybe Subject
parseSubject t = lookup t [(subjectText s, s) | s <- [minBound ..]]

instance ToJSON Subject where
  toJSON = toJSON . subjectText

-- | The subject of an edit that doesn't say (builds from before it was
-- said, rows from before it was kept): a run's if it names one, the
-- rider's gear for @gear-item@, else the rider's.
impliedSubject :: Maybe Text -> Text -> Subject
impliedSubject (Just _) _ = OfRun
impliedSubject Nothing f
  | T.takeWhile (/= ':') f == "gear-item" = OfGear
  | otherwise = OfRider

data EditState = EdQueued | EdApplied | EdSame | EdConflict | EdRefused | EdFailed
  deriving stock (Eq, Show, Enum, Bounded)

editStateText :: EditState -> Text
editStateText = \case
  EdQueued -> "queued"
  EdApplied -> "applied"
  EdSame -> "same"
  EdConflict -> "conflict"
  EdRefused -> "refused"
  EdFailed -> "failed"

parseEditState :: Text -> Maybe EditState
parseEditState t = lookup t [(editStateText s, s) | s <- [minBound ..]]

instance ToJSON EditState where
  toJSON = toJSON . editStateText

-- | An edits row. Its JSON is the bot's view (the MQTT @edit@ message); a
-- device sees 'EditView'.
data EditRow = EditRow
  { id       :: Text
  , device   :: Device -- ^ the one that sent it
  , rider    :: Rider
  , subject  :: Subject
  , run      :: Maybe Text
  , field    :: Text
  , from     :: Maybe Value -- ^ Nothing: not said
  , to       :: Value
  , made     :: Timestamp
  , received :: Timestamp
  , state    :: EditState
  , current  :: Maybe Value -- ^ for a conflict: what the field is
  , why      :: Maybe Text
  , done     :: Maybe Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON EditRow where
  toJSON e = object $
    [ "id" .= e.id, "device" .= e.device, "rider" .= e.rider, "subject" .= e.subject, "run" .= e.run
    , "field" .= e.field, "to" .= e.to, "made" .= e.made, "received" .= e.received, "state" .= e.state ]
    <> ["from" .= f | Just f <- [e.from]]

-- | What a device sees of an edit: @mine@ if it sent it.
data EditView = EditView Device EditRow

instance ToJSON EditView where
  toJSON (EditView viewer e) = object $
    [ "id" .= e.id, "subject" .= e.subject, "run" .= e.run, "field" .= e.field, "to" .= e.to
    , "made" .= e.made, "received" .= e.received, "state" .= e.state, "current" .= e.current
    , "why" .= e.why, "done" .= e.done, "mine" .= (e.device == viewer) ]
    <> ["from" .= f | Just f <- [e.from]]

-- | An edit as the sync copies it to the dwp database (db/run-events-sync):
-- every column, with @from@, @to@ and @current@ as JSON text (@from_value@
-- null when the device didn't say, @"null"@ when it said null).
newtype SyncedEdit = SyncedEdit EditRow

instance ToJSON SyncedEdit where
  toJSON (SyncedEdit e) = object
    [ "id" .= e.id, "device" .= e.device, "rider" .= e.rider, "subject" .= e.subject, "run" .= e.run
    , "field" .= e.field, "from_value" .= (asJsonText <$> e.from), "to_value" .= asJsonText e.to, "made" .= e.made
    , "received" .= e.received, "state" .= e.state, "current_value" .= (asJsonText <$> e.current)
    , "why" .= e.why, "done" .= e.done, "changed" .= editChanged e ]
    where
      asJsonText = TE.decodeUtf8 . LBS.toStrict . A.encode

-- | When an edit last changed: settled, or else received. The sync reads
-- edits changed at or after a time.
editChanged :: EditRow -> Timestamp
editChanged e = fromMaybe e.received e.done

-- | A batch taken: the ids the device may forget (kept now or before),
-- those it may not send again and why, and the new rows for the bot.
data Accepted = Accepted {acked :: [Text], refused :: [(Text, Text)], new :: [EditRow]}

-- | The edits in a signed body: {edits: [{id, subject?, run?, field, from?, to, made}]}.
-- A bad edit refuses the whole batch, as a bad event does: the device's
-- code is at fault, and sending it again won't help.
parseEdits :: Object -> Check [EditReq]
parseEdits o = do
  vs <- orRefuse ("edits is a list of 1 to " <> tshow maxBatch <> " edits")
    (field "edits" o >>= asList >>= keep (\l -> not (null l) && length l <= maxBatch))
  traverse one (zip [0 :: Int ..] vs)
  where
    one (i, v) = either (\why -> refuse ("edits[" <> tshow i <> "]: " <> why)) Right (editOf v)

-- | One edit, or what's wrong with it.
editOf :: Value -> Either Text EditReq
editOf v = do
  e <- maybe (Left "not an object") Right (asObject v)
  i <- maybe (Left "id is a UUID") Right (field "id" e >>= asText >>= keep idShaped)
  r <- case KM.lookup "run" e of
    Nothing -> Right Nothing
    Just Null -> Right Nothing
    Just x -> maybe (Left "run is a run's id") (Right . Just) (asText x >>= keep runShaped)
  f <- maybe (Left "field is a field's name") Right (field "field" e >>= asText >>= keep fieldShaped)
  s <- case KM.lookup "subject" e of
    Nothing -> Right (impliedSubject r f)  -- a build from before edits said
    Just x -> maybe (Left "subject is run, gear or rider") Right (asText x >>= parseSubject)
  _ <- case (s, r) of
    (OfRun, Nothing) -> Left "a run's edit has the run's id"
    (OfRun, Just _) -> Right ()
    (_, Just _) -> Left ("a " <> subjectText s <> " edit has no run")
    (_, Nothing) -> Right ()
  t <- maybe (Left "to is the value it's changed to (null for none)") Right (KM.lookup "to" e)
  fr <- pure (KM.lookup "from" e)
  _ <- if all small fr && small t then Right () else Left ("from and to are at most " <> tshow maxValue <> " bytes")
  m <- maybe (Left "made is when it was asked for (epoch seconds)") Right (field "made" e >>= asNumber)
  Right EditReq {id = T.toLower i, subject = s, run = T.toLower <$> r, field = f, from = fr, to = t, made = Timestamp m}
  where
    small x = LBS.length (A.encode x) <= fromIntegral maxValue

idShaped :: Text -> Bool
idShaped t = T.length t >= 8 && T.length t <= 64 && T.all (\c -> isAsciiLower c || isAsciiUpper c || isDigit c || c == '-') t

runShaped :: Text -> Bool
runShaped t = T.length t == 36 && T.all (\c -> isHexDigit c || c == '-') t

-- | A name and, after a colon, what it's of: @gear:foil@, @glitch:1766401234@.
fieldShaped :: Text -> Bool
fieldShaped t = not (T.null t) && T.length t <= 120 && not (T.any (\c -> isControl c || isSpace c) t)

-- | The bot's word on an edit (its @edit@ command): @{edit, state, current?, why?}@.
data Outcome = Outcome {edit :: Text, state :: EditState, current :: Maybe Value, why :: Maybe Text}
  deriving stock (Eq, Show)

parseOutcome :: Object -> Check Outcome
parseOutcome o = Outcome
  <$> orRefuse "edit is the edit's id" (T.toLower <$> (field "edit" o >>= asText))
  <*> orRefuse "state is one of applied, same, conflict, refused, failed"
        (field "state" o >>= asText >>= parseEditState >>= keep (/= EdQueued))
  <*> pure (KM.lookup "current" o)
  <*> pure (T.take 500 <$> (field "why" o >>= asText))

tshow :: Show a => a -> Text
tshow = T.pack . show
