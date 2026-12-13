-- | The push services: each
-- device's alert goes by its platform's sender; a platform with no sender
-- set up fails, and the device stays registered.
module Push.Senders
  ( senderFor
  ) where

import           API.Push                (Platform (..), Target (..))
import           API.Types               (Device (..))
import           Config                  (PushKeys (..))
import           Control.Exception       (SomeException)
import           Control.Monad           ((>=>))
import qualified Crypto.PubKey.ECC.ECDSA as ECDSA
import qualified Crypto.PubKey.RSA       as RSA
import           Data.Aeson              (Value (..), decodeStrict, encode,
                                          object, (.=))
import qualified Data.Aeson.Key          as K
import qualified Data.Aeson.KeyMap       as KM
import qualified Data.ByteString         as BS
import qualified Data.ByteString.Char8   as BC
import           Data.IORef              (IORef, newIORef, readIORef,
                                          writeIORef)
import           Data.Maybe              (fromMaybe)
import           Data.Scientific         (toRealFloat)
import           Data.Text               (Text)
import qualified Data.Text               as T
import qualified Data.Text.Encoding      as TE
import           Data.Time.Clock.POSIX   (getPOSIXTime)
import           Effectful
import           Effectful.Exception     (try)
import           FX.Logging              (LogFX, logErrorL, logInfoL, tshow)
import           GHC.Clock               (getMonotonicTime)
import           Network.HTTP.Types      (renderSimpleQuery)
import           Network.URI             (URI (..), URIAuth (..), parseURI)
import           Push.Http               (post)
import           Push.Jwt                (es256, rs256)
import           Push.Keys               (readEcKey, readRsaKey)
import           Push.Loop               (Sender)
import           Push.Notice             (apnsBody, collapseKey, fcmBody)
import           Push.Replies            (Outcome (..), apnsOutcome, fcmOutcome)

-- | A sender for the keys there are; Nothing with none (no push at all).
senderFor :: (LogFX :> es, IOE :> es) => PushKeys -> Eff es (Maybe (Sender es))
senderFor keys = do
  apns <- traverse (liftIO . readKey readEcKey >=> apnsSender keys.apnsKeyId keys.apnsTeamId) keys.apnsKeyFile
  fcm <- traverse (\f -> liftIO (BS.readFile f) >>= fcmSender) keys.fcmKeyFile
  pure case (apns, fcm) of
    (Nothing, Nothing) -> Nothing
    _ -> Just \who t msg -> case (t.platform, apns, fcm) of
      (Fcm, _, Just send)         -> send who t msg
      (Apns, Just send, _)        -> send who t msg
      (ApnsSandbox, Just send, _) -> send who t msg
      _                           -> pure Failed
  where
    readKey parse f = BS.readFile f >>= either (ioError . userError . ((f <> ": ") <>)) pure . parse

-- * APNs

-- | Token-based auth (a .p8 key): a JWT kept for 40 minutes (Apple wants
-- a new one at most every 20, at least every 60).
apnsSender :: forall es. (LogFX :> es, IOE :> es) => Text -> Text -> ECDSA.PrivateKey -> Eff es (Sender es)
apnsSender keyId teamId key = do
  cached <- liftIO $ newIORef Nothing
  pure \who t msg -> do
    jwt <- liftIO $ token cached
    r <- try @SomeException (liftIO (post (host t.platform) ("/3/device/" <> TE.encodeUtf8 t.token)
      [ ("authorization", "bearer " <> TE.encodeUtf8 jwt), ("apns-topic", TE.encodeUtf8 t.app)
      , ("apns-push-type", "alert"), ("apns-priority", "10"), ("apns-collapse-id", TE.encodeUtf8 (collapseKey msg)) ]
      (encode (apnsBody msg))))
    outcome who apnsOutcome r
  where
    host = \case
      ApnsSandbox -> "api.sandbox.push.apple.com"
      _ -> "api.push.apple.com"
    token :: IORef (Maybe (Text, Double)) -> IO Text
    token cached = do
      t <- getMonotonicTime
      readIORef cached >>= \case
        Just (jwt, made) | t - made < 40 * 60 -> pure jwt
        _ -> do
          iat <- (floor <$> getPOSIXTime) :: IO Integer
          jwt <- es256 key (object ["alg" .= ("ES256" :: Text), "kid" .= keyId]) (object ["iss" .= teamId, "iat" .= iat])
          jwt <$ writeIORef cached (Just (jwt, t))

-- * FCM

-- | FCM HTTP v1 with a Firebase service account key (the JSON file): an
-- OAuth token from Google, kept until five minutes before it ends.
fcmSender :: (LogFX :> es, IOE :> es) => BS.ByteString -> Eff es (Sender es)
fcmSender file = case decodeStrict file of
  Just (Object sa)
    | Just email <- str "client_email" sa
    , Just project <- str "project_id" sa
    , Just pem <- str "private_key" sa
    , Right key <- readRsaKey (TE.encodeUtf8 pem)
    , tokenUri <- fromMaybe "https://oauth2.googleapis.com/token" (str "token_uri" sa)
    , Just uri <- parseURI (T.unpack tokenUri)
    , Just auth <- uriAuthority uri -> do
        access <- liftIO (newIORef Nothing)
        pure (send access (accessToken access email key tokenUri (uriRegName auth) (uriPath uri)) project)
  _ -> liftIO (ioError (userError "the FCM key file isn't a service account key"))
  where
    str k o = case KM.lookup (K.fromText k) o of
      Just (String s) -> Just s
      _               -> Nothing
    send access fetch project who t msg = do
      r <- try @SomeException (liftIO (do
        bearer <- fetch
        post "fcm.googleapis.com" ("/v1/projects/" <> TE.encodeUtf8 project <> "/messages:send")
          [("authorization", "Bearer " <> TE.encodeUtf8 bearer), ("content-type", "application/json")]
          (encode (fcmBody t.token msg))))
      -- a 401: take a new access token next time
      case r of
        Right (401, _) -> liftIO (writeIORef access Nothing)
        _              -> pure ()
      outcome who fcmOutcome r

-- | The access token, bought with a signed assertion when there's none.
accessToken :: IORef (Maybe (Text, Double)) -> Text -> RSA.PrivateKey -> Text -> String -> String -> IO Text
accessToken cached email key tokenUri host path = do
  t <- realToFrac <$> getPOSIXTime
  readIORef cached >>= \case
    Just (bearer, until_) | t < until_ -> pure bearer
    _ -> do
      assertion <- rs256 key (object ["alg" .= ("RS256" :: Text), "typ" .= ("JWT" :: Text)])
        (object ["iss" .= email, "scope" .= scope, "aud" .= tokenUri, "iat" .= (floor t :: Integer), "exp" .= (floor t + 3600 :: Integer)])
        >>= either (ioError . userError) pure
      (status, reply) <- post host (BC.pack path) [("content-type", "application/x-www-form-urlencoded")]
        (BS.fromStrict (renderSimpleQuery False [("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer"), ("assertion", TE.encodeUtf8 assertion)]))
      case decodeStrict reply of
        Just (Object o) | status == 200, Just (String bearer) <- KM.lookup "access_token" o ->
          bearer <$ writeIORef cached (Just (bearer, t + expiresIn o - 300))
        _ -> ioError (userError ("token: " <> show status))
  where
    expiresIn o = case KM.lookup "expires_in" o of
      Just (Number n) -> toRealFloat n
      _               -> 3600
    scope = "https://www.googleapis.com/auth/firebase.messaging" :: Text

-- | Log a failure; network trouble loses this one, and the next tick goes on.
outcome :: (LogFX :> es, IOE :> es) => Device -> (Int -> BS.ByteString -> (Outcome, Text)) -> Either SomeException (Int, BS.ByteString) -> Eff es Outcome
outcome (Device who) judge = \case
  Left e -> Failed <$ logErrorL ["push to ", T.take 8 who, " failed: ", tshow e]
  Right (status, reply) -> case judge status reply of
    (Delivered, _) -> pure Delivered
    (o, why) -> o <$ logInfoL [T.strip ("push to " <> T.take 8 who <> ": " <> tshow status <> " " <> why)]
