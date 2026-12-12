# The Haskell dwp-api as a nix package (the tests run in GitHub CI,
# .github/workflows/haskell-api.yml). Used by live/dwp-api.nix and
# live/dwp-api-hs.nix.
{ lib, pkgs }:
let
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./dwp-api.cabal ./README.md ./src ./app ./test ];
  };
in
pkgs.haskell.lib.justStaticExecutables
  (pkgs.haskell.lib.dontCheck (pkgs.haskellPackages.callCabal2nix "dwp-api" src { }))
