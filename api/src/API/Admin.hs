-- | Admin controls in the apps: what the bot's room admins do with !push,
-- !quiet, !hide, !refuse, !ban, !end and link requests, from a device
-- linked to an admin rider.
--
-- An admin is a rider in the @admins@ table. The bot's !admin adds the
-- first; after that any admin adds or removes others from the app, never
-- themselves, so there's always one left. Every change from the app is
-- logged (@admin_log@, synced to the dwp database) and told to the bot
-- (@dwp/api/admin@), which posts it in the admin room. A link goes to the
-- bot to do, since only it knows the riders (and can add a new one).
module API.Admin
  ( AdminOp (..)
  , AdminNote (..)
  , AdminRow (..)
  , parseAdminOp
  , opName
  , opArgs
  , crewNote
  , maxBody
  ) where

import           API.Check  (Check, asBool, asNumber, asText, field, isTrue,
                             orRefuse, refuse)
import           API.Crews  (CrewChange (..), CrewId (..), CrewRow (..), crewName)
import           API.Events (PeopleAction (..), nameProblem)
import           API.Motion (parseSwitch)
import           API.Types  (Device (..), Rider (..))
import           API.Units  (Timestamp)
import           Data.Aeson (Object, ToJSON (..), object, (.=))
import           Data.Aeson.Types (Pair)
import           Data.Char  (isHexDigit)
import           Data.Text  (Text)
import qualified Data.Text  as T
import           Data.UUID  (fromText)

maxBody :: Int
maxBody = 4 * 1024

-- | One admin change.
data AdminOp
  = PushOff Bool -- ^ notifications off (True) or on, for everyone
  | OnDevice PeopleAction Device -- ^ hide, unhide, quiet, unquiet or refuse a device
  | Ban Rider Double -- ^ no live sharing for so many minutes (0 lifts it)
  | End Rider (Maybe Bool) -- ^ end open sessions: escorts only, runs only, or both
  | LinkTo Device Rider Bool -- ^ link a device to a rider, adding the rider when new (the bot does it)
  | SetAdmin Rider Bool -- ^ make a rider an admin, or not
  | CrewOp CrewChange -- ^ make, rename or delete a crew, or add or take away a rider
  | MotionOp (Maybe Rider) (Maybe Bool) -- ^ motion captures on or off, for everyone or a rider ("API.Motion")
  deriving stock (Eq, Show)

-- | An admin, as the app lists them.
data AdminRow = AdminRow {rider :: Rider, addedBy :: Maybe Text, addedAt :: Maybe Timestamp}
  deriving stock (Eq, Show)

instance ToJSON AdminRow where
  toJSON a = object ["rider" .= a.rider, "added_by" .= a.addedBy, "added_at" .= a.addedAt]

-- | What the bot hears of an admin's change from the app: who, from which
-- device, the change, and (for a link) that it's the bot's to do.
data AdminNote = AdminNote {by :: Rider, device :: Device, op :: AdminOp, at :: Timestamp, extra :: [Pair]}

instance ToJSON AdminNote where
  toJSON n = object (["by" .= n.by, "device" .= n.device, "op" .= opName n.op, "at" .= n.at] <> opArgs n.op <> n.extra)

-- | The op's name, as the app sends it.
opName :: AdminOp -> Text
opName = \case
  PushOff _ -> "push"
  OnDevice a _ -> actionName a
  Ban _ m
    | m > 0 -> "ban"
    | otherwise -> "unban"
  End _ _ -> "end"
  LinkTo {} -> "link"
  SetAdmin _ True -> "admin-add"
  SetAdmin _ False -> "admin-remove"
  CrewOp ch -> crewOpName ch
  MotionOp _ _ -> "motion"

-- | A crew change's op name.
crewOpName :: CrewChange -> Text
crewOpName = \case
  NewCrew _ -> "crew-new"
  RenameCrew _ _ -> "crew-rename"
  DeleteCrew _ -> "crew-delete"
  AddRider _ _ -> "crew-add"
  RemoveRider _ _ -> "crew-remove"

-- | The op's fields, as the app sends them.
opArgs :: AdminOp -> [Pair]
opArgs = \case
  PushOff off -> ["off" .= off]
  OnDevice _ d -> ["target" .= d]
  Ban who m -> ["who" .= who, "minutes" .= m]
  End who kind -> ["who" .= who] <> maybe [] (\e -> ["kind" .= (if e then "escort" else "run" :: Text)]) kind
  LinkTo d r new -> ["target" .= d, "rider" .= r, "new" .= new]
  SetAdmin r _ -> ["rider" .= r]
  CrewOp ch -> crewArgs ch
  MotionOp r on -> ["rider" .= r, "on" .= on]

-- | A crew change's fields.
crewArgs :: CrewChange -> [Pair]
crewArgs = \case
  NewCrew n -> ["name" .= n]
  RenameCrew cid n -> ["crew" .= cid, "name" .= n]
  DeleteCrew cid -> ["crew" .= cid]
  AddRider cid r -> ["crew" .= cid, "rider" .= r]
  RemoveRider cid r -> ["crew" .= cid, "rider" .= r]

-- | What the bot hears of the crew an admin changed: its id (new, for a
-- crew just made) and its name (as it was, for one just deleted).
crewNote :: CrewRow -> [Pair]
crewNote row = ["crew" .= row.crew, "crew_name" .= row.name]

actionName :: PeopleAction -> Text
actionName = \case
  Hide -> "hide"
  Unhide -> "unhide"
  Quiet -> "quiet"
  Unquiet -> "unquiet"
  Link -> "link"
  Unlink -> "unlink"
  Refuse -> "refuse"
  Forget -> "forget"

-- | A signed body's change: @{op, ...}@. @push {off}@; @hide@, @unhide@,
-- @quiet@, @unquiet@, @refuse {target}@ (the whole device hash); @ban
-- {who, minutes}@ (at most 30 days), @unban {who}@; @end {who, kind?}@
-- (escort or run); @link {target, rider, new?}@; @admin-add@,
-- @admin-remove {rider}@; @crew-new {name}@, @crew-rename {crew, name}@,
-- @crew-delete {crew}@, @crew-add@, @crew-remove {crew, rider}@; @motion
-- {on, rider?}@ ("API.Motion").
parseAdminOp :: Object -> Check AdminOp
parseAdminOp o = orRefuse "op is one of push, hide, unhide, quiet, unquiet, refuse, ban, unban, end, link, admin-add, admin-remove, crew-new, crew-rename, crew-delete, crew-add, crew-remove, motion"
  (field "op" o >>= asText) >>= \case
    "push" -> PushOff <$> orRefuse "push is {off: true|false}" (field "off" o >>= asBool)
    "hide" -> onDevice Hide
    "unhide" -> onDevice Unhide
    "quiet" -> onDevice Quiet
    "unquiet" -> onDevice Unquiet
    "refuse" -> onDevice Refuse
    "ban" -> do
      w <- who
      m <- orRefuse "minutes is a number, more than 0 and at most 30 days" (field "minutes" o >>= asNumber)
      if m <= 0 || m > 30 * 24 * 60 then refuse "minutes is a number, more than 0 and at most 30 days" else pure (Ban w m)
    "unban" -> (`Ban` 0) <$> who
    "end" -> End <$> who <*> case field "kind" o >>= asText of
      Nothing -> pure Nothing
      Just "escort" -> pure (Just True)
      Just "run" -> pure (Just False)
      Just _ -> refuse "kind is escort or run"
    "link" -> LinkTo <$> target <*> rider <*> pure (isTrue (field "new" o))
    "admin-add" -> (`SetAdmin` True) <$> rider
    "admin-remove" -> (`SetAdmin` False) <$> rider
    "crew-new" -> CrewOp . NewCrew <$> crewNamed
    "crew-rename" -> CrewOp <$> (RenameCrew <$> crewId <*> crewNamed)
    "crew-delete" -> CrewOp . DeleteCrew <$> crewId
    "crew-add" -> CrewOp <$> (AddRider <$> crewId <*> rider)
    "crew-remove" -> CrewOp <$> (RemoveRider <$> crewId <*> rider)
    "motion" -> uncurry MotionOp <$> parseSwitch o
    other -> refuse ("no such op " <> other)
  where
    onDevice a = OnDevice a <$> target
    target = orRefuse "target is the device's hash" (field "target" o >>= asText >>= deviceHash)
    who = orRefuse "who is a rider or a guest's name" (field "who" o >>= asText >>= nonEmpty)
    rider = do
      r <- orRefuse "rider is a rider's name" (T.toLower <$> (field "rider" o >>= asText))
      maybe (pure (Rider r)) (refuse . ("rider: " <>)) (nameProblem r)
    crewId = orRefuse "crew is a crew's id (a uuid)" (fmap CrewId (field "crew" o >>= asText >>= fromText))
    crewNamed = orRefuse "name is a crew's name, 1 to 40 characters" (field "name" o >>= asText >>= crewName)
    nonEmpty t
      | T.null (T.strip t) || T.length t > 40 = Nothing
      | otherwise = Just (Rider (T.toLower (T.strip t)))
    deviceHash t
      | T.length t == 32 && T.all isHexDigit t = Just (Device (T.toLower t))
      | otherwise = Nothing
