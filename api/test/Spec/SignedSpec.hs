module Spec.SignedSpec (spec) where

import API.Signed
import API.Types
import Data.ByteString qualified as BS
import Data.Either (isLeft)
import Spec.World (keyOf, secretA)
import Test.Hspec

-- | Made with Python's cryptography from the secret bytes 0..31
-- (live/run_events.py's person_of and verify).
pyKey, pyPerson, pyBody, pySig :: BS.ByteString
pyKey = "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg="
pyPerson = "56475aa75463474c0285df5dbf2bcab7"
pyBody = "{\"key\":\"A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=\",\"events\":[]}"
pySig = "/WEv4jxV1cclD2JDb1zXnvIxIREADVVtHQp5KqgVkPp2+e5zvluWe5TQjECoQCZCYZI3uXadRZY3hHdQpPvxCg=="

spec :: Spec
spec = do
  it "names a device as the Python server does" do
    verifySigned pyBody (Just pySig) `shouldBe` Right (Person "56475aa75463474c0285df5dbf2bcab7")
    keyOf secretA `shouldBe` "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg="
    pyPerson `shouldBe` "56475aa75463474c0285df5dbf2bcab7"
    pyKey `shouldBe` "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg="
  it "signs as Python does (Ed25519 is deterministic)" do
    fmap snd (signBody secretA pyBody) `shouldBe` Just pySig
  it "refuses a changed body, a missing signature and a body with no key" do
    verifySigned (pyBody <> " ") (Just pySig) `shouldSatisfy` isLeft
    verifySigned pyBody Nothing `shouldSatisfy` isLeft
    verifySigned "{\"events\":[]}" (Just pySig) `shouldSatisfy` isLeft
