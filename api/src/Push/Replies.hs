-- | What the push services' answers mean: delivered, a token that's gone (the device is dropped), or
-- failed (this one is lost; the next tick goes on). With why, for the log.
module Push.Replies
  ( Outcome (..)
  , apnsOutcome
  , fcmOutcome
  ) where

import           Data.Aeson        (Value (..), decodeStrict)
import qualified Data.Aeson.Key    as K
import qualified Data.Aeson.KeyMap as KM
import           Data.ByteString   (ByteString)
import           Data.Foldable     (toList)
import           Data.Maybe        (fromMaybe, listToMaybe, mapMaybe)
import           Data.Text         (Text)
import qualified Data.Text         as T

data Outcome = Delivered | Gone | Failed
  deriving stock (Eq, Show)

-- | APNs: 410, or a reason that says the token isn't this app's any more.
apnsOutcome :: Int -> ByteString -> (Outcome, Text)
apnsOutcome status body
  | status == 200 = (Delivered, "")
  | status == 410 || why `elem` ["BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"] = (Gone, why)
  | otherwise = (Failed, why)
  where
    why = fromMaybe "" (decodeStrict body >>= text "reason")

-- | FCM HTTP v1: UNREGISTERED, SENDER_ID_MISMATCH, or an INVALID_ARGUMENT
-- about the registration token. The why is the error code and message.
fcmOutcome :: Int -> ByteString -> (Outcome, Text)
fcmOutcome status body
  | status == 200 = (Delivered, "")
  | code `elem` ["UNREGISTERED", "SENDER_ID_MISMATCH"] = (Gone, why)
  | code == "INVALID_ARGUMENT" && "registration token" `T.isInfixOf` T.toLower message = (Gone, why)
  | otherwise = (Failed, why)
  where
    err = decodeStrict body >>= field "error"
    message = fromMaybe "" (err >>= text "message")
    details = maybe [] toList (err >>= field "details" >>= \case Array a -> Just a; _ -> Nothing)
    code = fromMaybe (fromMaybe "" (err >>= text "status")) (listToMaybe (mapMaybe (text "errorCode") details))
    why = T.strip (code <> " " <> message)

field :: Text -> Value -> Maybe Value
field k = \case
  Object o -> KM.lookup (K.fromText k) o
  _ -> Nothing

text :: Text -> Value -> Maybe Text
text k v = field k v >>= \case
  String s -> Just s
  _ -> Nothing
