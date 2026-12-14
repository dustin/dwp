{-# LANGUAGE GADTs           #-}
{-# LANGUAGE TemplateHaskell #-}
{-# LANGUAGE TypeFamilies    #-}

-- | Waking the push sender: it sleeps until
-- something it might send about changes (a plan, a registration, the live
-- log written, an export finished) or until the next thing comes due by
-- the clock, so with nothing to send it reads nothing.
module FX.Wake
  ( Wake (..)
  , wakePush
  , Waker
  , newWaker
  , runWake
  , waitWoken
  ) where

import           Control.Concurrent.STM     (TVar, atomically, check, newTVarIO,
                                             orElse, readTVar, registerDelay,
                                             retry, writeTVar)
import           Control.Monad              ((>=>))
import           Data.Time                  (NominalDiffTime)
import           Effectful                  (Eff, Effect, IOE, liftIO, (:>))
import           Effectful.Dispatch.Dynamic (interpret)
import           Effectful.TH               (makeEffect)

data Wake :: Effect where
  WakePush :: Wake m ()

makeEffect ''Wake

-- | Raised by a poke, lowered by the sender when it looks.
newtype Waker = Waker (TVar Bool)

newWaker :: IO Waker
newWaker = Waker <$> newTVarIO False

runWake :: IOE :> es => Waker -> Eff (Wake : es) a -> Eff es a
runWake (Waker v) = interpret \_ WakePush -> liftIO (atomically (writeTVar v True))

-- | Until poked, or the time runs out (Nothing: a poke alone). Whether it
-- was poked.
waitWoken :: Waker -> Maybe NominalDiffTime -> IO Bool
waitWoken (Waker v) wait = do
  late <- traverse (\d -> registerDelay (max 0 (round (realToFrac d * 1_000_000 :: Double)))) wait
  atomically do
    poked <- (True <$ (readTVar v >>= check)) `orElse` (False <$ maybe retry (readTVar >=> check) late)
    poked <$ writeTVar v False
