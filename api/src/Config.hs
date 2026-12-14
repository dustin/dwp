-- | Runtime configuration, read once at startup ('loadConfig' is the only
-- place the environment is read).
module Config
  ( Config (..)
  , PushKeys (..)
  , loadConfig
  ) where

import           Data.Maybe         (fromMaybe)
import           Data.Text          (Text)
import qualified Data.Text          as T
import           Network.URI        (URI, parseURI)
import           System.Environment (lookupEnv)
import           Text.Read          (readMaybe)

data Config = Config
  { listenHost    :: String -- ^ haproxy's side: 127.0.0.1
  , listenPort    :: Int
  , backendListen :: Maybe (String, Int) -- ^ /backend alone, where only the tailnet reaches
  , tokenFile     :: Maybe FilePath -- ^ the bearer token for /backend
  , mqtt          :: Maybe URI -- ^ the broker for the bot's messages
  , mqttClient    :: String -- ^ stable, for the persistent session
  , dbPath        :: FilePath -- ^ the SQLite file (the log)
  , push          :: PushKeys
  }

-- | The push services' keys; with neither file, no notifications are sent.
data PushKeys = PushKeys
  { apnsKeyFile :: Maybe FilePath -- ^ the .p8
  , apnsKeyId   :: Text
  , apnsTeamId  :: Text
  , fcmKeyFile  :: Maybe FilePath -- ^ the Firebase service account's JSON
  }

-- | DWP_API_LISTEN (127.0.0.1:8484), DWP_API_BACKEND_LISTEN (host:port),
-- DWP_API_TOKEN_FILE, DWP_API_MQTT (mqtt://localhost/), DWP_API_DB,
-- DWP_API_APNS_KEY_FILE, DWP_API_APNS_KEY_ID, DWP_API_APNS_TEAM_ID and
-- DWP_API_FCM_KEY_FILE.
loadConfig :: IO Config
loadConfig = do
  (listenHost, listenPort) <- fromMaybe ("127.0.0.1", 8484) . (>>= hostPort) <$> lookupEnv "DWP_API_LISTEN"
  backend <- (>>= hostPort) <$> lookupEnv "DWP_API_BACKEND_LISTEN"
  tokenFile <- lookupEnv "DWP_API_TOKEN_FILE"
  mqtt <- (>>= parseURI) <$> lookupEnv "DWP_API_MQTT"
  dbPath <- fromMaybe "events.sqlite" <$> lookupEnv "DWP_API_DB"
  push <- PushKeys
    <$> lookupEnv "DWP_API_APNS_KEY_FILE"
    <*> (maybe "" T.pack <$> lookupEnv "DWP_API_APNS_KEY_ID")
    <*> (maybe "" T.pack <$> lookupEnv "DWP_API_APNS_TEAM_ID")
    <*> lookupEnv "DWP_API_FCM_KEY_FILE"
  pure Config {listenHost, listenPort, backendListen = backend, tokenFile, mqtt, mqttClient = "dwp-api-bus", dbPath, push}
  where
    hostPort s = case break (== ':') (reverse s) of
      (p, ':' : h) -> (reverse h,) <$> readMaybe (reverse p)
      _            -> Nothing
