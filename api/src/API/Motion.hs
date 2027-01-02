-- | Watch motion captures (dwp #235, #265): a run's raw motion, a gzipped
-- CSV the phone has from its watch, staged here in parts until the dwp
-- database takes it (db/motion-sync) and then dropped.
--
-- A capture is offered first, a small call that says which upload it
-- belongs to and its size, so a switched-off rider (or everyone, with the
-- switch off) is told no before any of it is sent, and the phone goes on
-- as if it had never recorded one. Then each part is sent: part @i@ is
-- bytes @[i * partBytes, (i + 1) * partBytes)@ of the file, the last one
-- shorter. The parts are stored as sent and only ever joined in order, so
-- a part is just bytes: the file is gzip members, not split at them.
module API.Motion
  ( partBytes
  , maxBytes
  , maxPartBody
  , MotionOffer (..)
  , parseOffer
  , MotionPart (..)
  , parsePart
  , partsFor
  , partSize
  , Switch (..)
  , allowed
  , parseSwitch
  , MotionReply (..)
  , CaptureRow (..)
  ) where

import           API.Check
import           API.Types              (Rider (..))
import           API.Units              (Timestamp)
import           API.Uploads            (uploadId)
import           Data.Aeson             (Object, ToJSON (..), Value (..), object, (.=))
import qualified Data.Aeson.Key         as K
import qualified Data.Aeson.KeyMap      as KM
import           Data.ByteString        (ByteString)
import qualified Data.ByteString        as BS
import qualified Data.ByteString.Base64 as B64
import           Data.Map.Strict        (Map)
import qualified Data.Map.Strict        as M
import           Data.Maybe             (fromMaybe)
import           Data.Text              (Text)
import qualified Data.Text              as T
import qualified Data.Text.Encoding     as TE

-- | Each part's bytes (the last one's at most): 4 MiB, under 6 MB as base64.
partBytes :: Int
partBytes = 4 * 1024 * 1024

-- | The biggest capture taken: 256 MiB, over ten hours at about 20 MB an hour.
maxBytes :: Int
maxBytes = 256 * 1024 * 1024

-- | A part's signed body: the part as base64 and a little more.
maxPartBody :: Int
maxPartBody = (partBytes `div` 3 + 1) * 4 + 4096

-- | @{upload, bytes}@: the upload (the run's id, as sent to /app/uploads)
-- the capture belongs to, and its size.
data MotionOffer = MotionOffer {upload :: Text, bytes :: Int}
  deriving stock (Eq, Show)

parseOffer :: Object -> Check MotionOffer
parseOffer o = do
  upload <- either (const (refuse "upload is the run's upload id")) Right (uploadId (uploadKey o))
  n <- orRefuse ("bytes is the file's size, at most " <> T.pack (show maxBytes))
    (field "bytes" o >>= asInt >>= keep (\x -> x >= 1 && x <= maxBytes))
  Right MotionOffer {upload, bytes = n}

-- | @{upload, part, data}@: one part, its bytes as base64.
data MotionPart = MotionPart {upload :: Text, part :: Int, content :: ByteString}
  deriving stock (Eq, Show)

parsePart :: Object -> Check MotionPart
parsePart o = do
  upload <- either (const (refuse "upload is the run's upload id")) Right (uploadId (uploadKey o))
  n <- orRefuse "part is a number from 0" (field "part" o >>= asInt >>= keep (>= 0))
  raw <- orRefuse "data is base64" (field "data" o >>= asText)
  content <- either (const (refuse "data is base64")) Right (B64.decode (TE.encodeUtf8 raw))
  if BS.null content then refuse "data is empty" else Right MotionPart {upload, part = n, content}

-- | The body with @upload@ as its @id@, for 'uploadId'.
uploadKey :: Object -> Object
uploadKey o = maybe mempty (KM.singleton "id") (field "upload" o)

-- | How many parts a file of so many bytes is sent in.
partsFor :: Int -> Int
partsFor n = (n + partBytes - 1) `div` partBytes

-- | Part @i@'s size in a file of @n@ bytes: 'partBytes', the last one less.
partSize :: Int -> Int -> Int
partSize n i = min partBytes (n - i * partBytes)

-- | Who may send captures: everyone or no one, and riders who are the
-- other way. A rider's own setting wins; with none, everyone's does.
data Switch = Switch {everyone :: Bool, riders :: Map Rider Bool}
  deriving stock (Eq, Show)

instance ToJSON Switch where
  toJSON s = object ["everyone" .= s.everyone, "riders" .= object [K.fromText r .= on | (Rider r, on) <- M.toList s.riders]]

allowed :: Switch -> Maybe Rider -> Bool
allowed s = maybe False \r -> fromMaybe s.everyone (M.lookup r s.riders)

-- | A switch change, @{on, rider?}@: everyone's without a rider (@on@ true
-- or false), or the rider's (@on@ true, false, or null to go back to
-- everyone's).
parseSwitch :: Object -> Check (Maybe Rider, Maybe Bool)
parseSwitch o = do
  rider <- traverse (\v -> Rider . T.toLower <$> orRefuse "rider is a rider's name" (asText v >>= keep (\t -> not (T.null t) && T.length t <= 40)))
    (field "rider" o)
  on <- case (field "on" o, rider) of
    (Just (Bool b), _) -> Right (Just b)
    (Nothing, Just _) | has "on" o -> Right Nothing  -- null: back to everyone's
    _ -> refuse "on is true or false (or null, for a rider: everyone's setting)"
  pure (rider, on)

-- | What an offer or a part is answered with: whether to go on, why not,
-- whether to try again later, the parts the server has, and whether it has
-- them all.
data MotionReply = MotionReply {accept :: Bool, why :: Maybe Text, retry :: Bool, have :: [Int], parts :: Int, complete :: Bool}
  deriving stock (Eq, Show)

instance ToJSON MotionReply where
  toJSON r = object
    [ "accept" .= r.accept, "why" .= r.why, "retry" .= r.retry, "have" .= r.have, "parts" .= r.parts
    , "part_bytes" .= partBytes, "complete" .= r.complete ]

-- | A staged capture, as the dwp database's sync lists them.
data CaptureRow = CaptureRow
  { upload   :: Text
  , rider    :: Rider
  , device   :: Text
  , bytes    :: Int
  , parts    :: Int
  , offered  :: Timestamp
  , complete :: Maybe Timestamp
  }
  deriving stock (Eq, Show)

instance ToJSON CaptureRow where
  toJSON c = object
    [ "upload" .= c.upload, "rider" .= c.rider, "device" .= c.device, "bytes" .= c.bytes, "parts" .= c.parts
    , "offered" .= c.offered, "complete" .= c.complete ]
