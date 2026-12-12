{
  description = "dwp api";

  inputs = {
    flake-utils.url = "github:numtide/flake-utils";
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem
      (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          devShells.default = pkgs.mkShell {
            buildInputs = with pkgs; [
              ghc
              ghcid
              cabal-install
              hpack
              haskell-language-server
              stylish-haskell
              hlint
              pgformatter
              nixpkgs-fmt
              zlib
            ];
            shellHook = ''
              # echo "Haskell + PostgreSQL development environment ready"
            '';
          };
        }
      );
}
