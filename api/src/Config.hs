-- | Runtime configuration, read once at startup ('loadConfig' is the only
-- place the environment is read), as in dustin/loaner.
module Config
  ( Config (..)
  , loadConfig
  ) where

import Data.Maybe (fromMaybe)
import Network.URI (URI, parseURI)
import System.Environment (lookupEnv)
import Text.Read (readMaybe)

data Config = Config
  { listenHost :: String -- ^ haproxy's side: 127.0.0.1
  , listenPort :: Int
  , backendListen :: Maybe (String, Int) -- ^ /backend alone, where only the tailnet reaches
  , tokenFile :: Maybe FilePath -- ^ the bearer token for /backend
  , mqtt :: Maybe URI -- ^ the broker for the bot's messages
  , mqttClient :: String -- ^ stable, for the persistent session
  , dbPath :: FilePath -- ^ the SQLite log (Store.SQLite, next)
  }

-- | DWP_API_LISTEN (127.0.0.1:8484), DWP_API_BACKEND_LISTEN (host:port),
-- DWP_API_TOKEN_FILE, DWP_API_MQTT (mqtt://localhost/), DWP_API_DB.
loadConfig :: IO Config
loadConfig = do
  listen <- hostPort . fromMaybe "127.0.0.1:8484" <$> lookupEnv "DWP_API_LISTEN"
  backend <- (>>= hostPort) <$> lookupEnv "DWP_API_BACKEND_LISTEN"
  tokenFile <- lookupEnv "DWP_API_TOKEN_FILE"
  mqtt <- (>>= parseURI) <$> lookupEnv "DWP_API_MQTT"
  dbPath <- fromMaybe "events.sqlite" <$> lookupEnv "DWP_API_DB"
  let (listenHost, listenPort) = fromMaybe ("127.0.0.1", 8484) listen
  pure Config {listenHost, listenPort, backendListen = backend, tokenFile, mqtt, mqttClient = "dwp-api-bus", dbPath}
  where
    hostPort s = case break (== ':') (reverse s) of
      (p, ':' : h) -> (reverse h,) <$> readMaybe (reverse p)
      _ -> Nothing
