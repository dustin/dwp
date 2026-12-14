-- | Data exports asked for from the apps' You page:
-- the app asks, the bot on pitrick builds the zip and reports the link
-- back, and the device that asked gets a push when it's done or failed.
--
-- Each export is a small state machine: queued (asked for), building (the
-- bot took it), done (a link, good until it expires) or failed (why).
-- Times are epoch seconds, as the table keeps them.
module API.Exports
  ( ExportState (..)
  , exportStateText
  , parseExportState
  , ExportRow (..)
  , ExportView (..)
  , shownState
  , exportMovesFrom
  , maxBody
  ) where

import           API.Push   (Target)
import           API.Types  (Device, Rider)
import           API.Units  (Timestamp)
import           Data.Aeson (ToJSON (..), object, (.=))
import           Data.Text  (Text)

maxBody :: Int
maxBody = 8 * 1024

data ExportState = ExQueued | ExBuilding | ExDone | ExFailed
  deriving stock (Eq, Show, Enum, Bounded)

exportStateText :: ExportState -> Text
exportStateText = \case
  ExQueued -> "queued"
  ExBuilding -> "building"
  ExDone -> "done"
  ExFailed -> "failed"

parseExportState :: Text -> Maybe ExportState
parseExportState t = lookup t [(exportStateText s, s) | s <- [minBound ..]]

instance ToJSON ExportState where
  toJSON = toJSON . exportStateText

-- | An exports row. Its JSON is the bot's view (the MQTT @export@
-- message); a device sees 'ExportView'.
data ExportRow = ExportRow
  { id        :: Text
  , device    :: Device -- ^ the one that asked, and hears when it's ready
  , rider     :: Rider
  , requested :: Timestamp
  , state     :: ExportState
  , taken     :: Maybe Timestamp
  , finished  :: Maybe Timestamp
  , push      :: Maybe Target
  , url       :: Maybe Text
  , expires   :: Maybe Timestamp
  , runs      :: Maybe Int
  , size      :: Maybe Int
  , why       :: Maybe Text
  , notified  :: Bool
  }
  deriving stock (Eq, Show)

instance ToJSON ExportRow where
  toJSON e = object ["id" .= e.id, "rider" .= e.rider, "state" .= e.state, "requested" .= e.requested, "taken" .= e.taken]

-- | A done export past its expiry shows as expired.
shownState :: Timestamp -> ExportRow -> Text
shownState now e
  | e.state == ExDone, Just x <- e.expires, x <= now = "expired"
  | otherwise = exportStateText e.state

-- | What a device sees, as of a time: the link only while it's good.
data ExportView = ExportView Timestamp ExportRow

instance ToJSON ExportView where
  toJSON (ExportView now e) = object
    [ "id" .= e.id, "state" .= st, "requested" .= e.requested, "finished" .= e.finished
    , "url" .= if st == "done" then e.url else Nothing, "expires" .= e.expires
    , "runs" .= e.runs, "size" .= e.size, "why" .= e.why ]
    where
      st = shownState now e

-- | The states an export may move to the given one from.
exportMovesFrom :: ExportState -> Maybe [ExportState]
exportMovesFrom = \case
  ExBuilding -> Just [ExQueued]
  ExDone -> Just [ExBuilding]
  ExFailed -> Just [ExQueued, ExBuilding]
  ExQueued -> Nothing
