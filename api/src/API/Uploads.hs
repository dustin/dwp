-- | GPX uploads from the apps: a run file shared to
-- the app, with the foil and board picked there, waits until the bot on
-- pitrick imports it, then the bot's report comes back and the app shows it.
--
-- Each upload is a small state machine: queued (stored), importing (the bot
-- took it), done (imported; report @{text, url, run}@) or failed (report
-- @{why}@). Foil and board can change at any time; a change made once the
-- bot has taken the upload is counted (@gear_seq@) and waits until the bot
-- has put it on the run (@gear_done@).
module API.Uploads
  ( -- * Requests
    UploadReq (..)
  , uploadId
  , parseUpload
  , GearReq (..)
  , parseGear
  , maxBody
  , maxGearBody
    -- * Rows
  , UploadState (..)
  , stateText
  , parseState
  , UploadRow (..)
  , UploadView (..)
  , gearPending
  , reportRun
    -- * The bot's moves
  , movesFrom
  ) where

import           API.Check
import           API.Types              (Device, Rider)
import           Data.Aeson             (Object, ToJSON (..), Value (..),
                                         object, (.=))
import qualified Data.Aeson.Key         as K
import qualified Data.Aeson.KeyMap      as KM
import           Data.ByteString        (ByteString)
import qualified Data.ByteString        as BS
import qualified Data.ByteString.Base64 as B64
import           Data.Char              (isAsciiLower, isAsciiUpper, isDigit)
import           Data.Text              (Text)
import qualified Data.Text              as T
import qualified Data.Text.Encoding     as TE

-- | Base64 of a long run's GPX, with room to spare.
maxBody :: Int
maxBody = 12 * 1024 * 1024

maxGearBody :: Int
maxGearBody = 16 * 1024

-- * Requests

-- | A signed @POST /app/uploads@: the run's GPX, decoded.
data UploadReq = UploadReq
  { name   :: Text
  , foil   :: Text
  , board  :: Maybe Text
  , source :: Maybe Text
  , trial  :: Bool -- ^ old watch builds: stored failed, never imported
  , gpx    :: ByteString
  }

-- | The app makes the id (a UUID), so a resend after a lost reply finds the
-- first. Checked before anything else: a resend is answered with the first
-- one's state, whatever the rest of it says.
uploadId :: Object -> Check Text
uploadId o = orRefuse "id is a UUID" (field "id" o >>= asText >>= keep ok)
  where
    ok t = T.length t >= 8 && T.length t <= 64 && T.all (\c -> isAsciiLower c || isAsciiUpper c || isDigit c || c == '-') t

-- | The rest of an upload, checked only once it's known to be new.
parseUpload :: Object -> Check UploadReq
parseUpload o = do
  name <- named "name" 200 o
  foil <- named "foil" 100 o
  board <- optionalName "board" 100 o
  source <- optionalName "source" 40 o
  trial <- if has "trial" o then orRefuse "trial is true or false" (field "trial" o >>= asBool) else Right False
  raw <- maybe (Right "") (orRefuse "gpx is base64" . asText) (field "gpx" o)
  gpx <- either (const (refuse "gpx is base64")) Right (B64.decode (TE.encodeUtf8 raw))
  if "<gpx" `BS.isInfixOf` BS.take 4096 gpx
    then Right UploadReq {name, foil, board, source, trial, gpx}
    else refuse "that isn't a GPX file"

-- | A signed @POST /app/uploads/gear@: new foil and board for an upload.
data GearReq = GearReq {id :: Text, foil :: Text, board :: Maybe Text}

parseGear :: Object -> Check GearReq
parseGear o = GearReq <$> uploadId o <*> named "foil" 100 o <*> optionalName "board" 100 o

-- | A required name of at most @limit@ characters, trimmed.
named :: Text -> Int -> Object -> Check Text
named k limit o = orRefuse (k <> " is a name of at most " <> T.pack (show limit) <> " characters") do
  v <- field k o >>= asText
  keep (\t -> not (T.null (T.strip t)) && T.length t <= limit) v >>= Just . T.strip

-- | The same, or nothing when it's missing (or null).
optionalName :: Text -> Int -> Object -> Check (Maybe Text)
optionalName k limit o
  | Just _ <- field k o = Just <$> named k limit o
  | otherwise = Right Nothing

-- * Rows

-- | Where an upload stands. 'Trial' is only in old rows.
data UploadState = Queued | Importing | Done | Failed | Trial
  deriving stock (Eq, Show, Enum, Bounded)

stateText :: UploadState -> Text
stateText = \case
  Queued -> "queued"
  Importing -> "importing"
  Done -> "done"
  Failed -> "failed"
  Trial -> "trial"

parseState :: Text -> Maybe UploadState
parseState t = lookup t [(stateText s, s) | s <- [minBound ..]]

instance ToJSON UploadState where
  toJSON = toJSON . stateText

-- | An uploads row, without the GPX. Times are HST ISO text, as stored.
-- Its JSON is the bot's view (the MQTT @upload@ message); a device sees
-- 'UploadView'.
data UploadRow = UploadRow
  { id        :: Text
  , device    :: Device
  , rider     :: Rider
  , received  :: Text
  , name      :: Text
  , foil      :: Text
  , board     :: Maybe Text
  , state     :: UploadState
  , source    :: Maybe Text
  , taken     :: Maybe Text
  , finished  :: Maybe Text
  , report    :: Maybe Value
  , gearSeq   :: Int
  , gearDone  :: Int
  , gearError :: Maybe Text
  }
  deriving stock (Eq, Show)

instance ToJSON UploadRow where
  toJSON u = object
    [ "id" .= u.id, "person" .= u.device, "rider" .= u.rider, "name" .= u.name, "foil" .= u.foil
    , "board" .= u.board, "state" .= u.state, "received" .= u.received, "taken" .= u.taken
    , "report" .= u.report, "seq" .= u.gearSeq, "done" .= u.gearDone, "run" .= reportRun u ]

-- | Gear changed after the bot took the upload, not yet on the run.
gearPending :: UploadRow -> Bool
gearPending u = u.state `elem` [Importing, Done] && u.gearSeq > u.gearDone

-- | The run an import made, from its report.
reportRun :: UploadRow -> Maybe Value
reportRun u = case u.report of
  Just (Object o) -> KM.lookup (K.fromText "run") o
  _               -> Nothing

-- | What a device sees of an upload.
newtype UploadView = UploadView UploadRow

instance ToJSON UploadView where
  toJSON (UploadView u) = object
    [ "id" .= u.id, "state" .= u.state, "received" .= u.received, "finished" .= u.finished
    , "report" .= u.report, "foil" .= u.foil, "board" .= u.board, "gearPending" .= gearPending u
    , "gearError" .= u.gearError ]

-- * The bot's moves

-- | The states an upload may move to the given one from: queued, then
-- importing, then done or failed. Nothing for a state the bot can't ask for.
movesFrom :: UploadState -> Maybe [UploadState]
movesFrom = \case
  Importing -> Just [Queued]
  Done -> Just [Importing]
  Failed -> Just [Queued, Importing]
  _ -> Nothing
