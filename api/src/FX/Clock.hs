{-# LANGUAGE GADTs           #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies    #-}

-- | The time, as an effect, so tests can pin it.
module FX.Clock
  ( Clock (..)
  , now
  , runClockIO
  , runClockFixed
  ) where

import           Data.IORef                 (IORef, readIORef)
import           Data.Time                  (UTCTime, getCurrentTime)
import           Effectful                  (Eff, Effect, IOE, liftIO, (:>))
import           Effectful.Dispatch.Dynamic (interpret)
import           Effectful.TH               (makeEffect)

data Clock :: Effect where
  Now :: Clock m UTCTime

makeEffect ''Clock

runClockIO :: IOE :> es => Eff (Clock : es) a -> Eff es a
runClockIO = interpret \_ Now -> liftIO getCurrentTime

-- | A clock the test moves by writing the IORef.
runClockFixed :: IOE :> es => IORef UTCTime -> Eff (Clock : es) a -> Eff es a
runClockFixed ref = interpret \_ Now -> liftIO (readIORef ref)
