{
  description = "Flexisip, the SIP server suite by Belledonne Communications, for Nix and NixOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      forAllSystems =
        f:
        lib.genAttrs [
          "x86_64-linux"
          "aarch64-linux"
        ] (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: rec {
        flexisip = pkgs.callPackage ./pkgs/flexisip/package.nix { };
        # Only the proxy, which includes the push gateway.
        flexisip-proxy = flexisip.override {
          withB2bua = false;
          withExternalAuth = false;
          withOpenIdConnect = false;
          withPostgresql = false;
          withPresence = false;
          withRegevent = false;
          withSnmp = false;
          withTranscoder = false;
          withVoicemail = false;
        };
        default = flexisip;
      });

      overlays.default = final: _: {
        flexisip = final.callPackage ./pkgs/flexisip/package.nix { };
      };

      nixosModules = {
        flexisip =
          { lib, pkgs, ... }:
          {
            # Lets a configuration import this more than once.
            key = "flexisip-nix#nixosModules.flexisip";
            imports = [ ./nixos/flexisip.nix ];
            # The build that CI uploads to the binary cache.
            services.flexisip.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.flexisip;
          };
        default = self.nixosModules.flexisip;
      };

      checks = forAllSystems (
        pkgs:
        let
          packages = self.packages.${pkgs.stdenv.hostPlatform.system};
          test =
            file: package:
            pkgs.testers.runNixOSTest {
              imports = [ file ];
              defaults = {
                imports = [ self.nixosModules.default ];
                services.flexisip = { inherit package; };
              };
            };
        in
        {
          inherit (packages) flexisip flexisip-proxy;
          push-gateway = test ./tests/push-gateway.nix packages.flexisip;
          push-gateway-proxy = test ./tests/push-gateway.nix packages.flexisip-proxy;
          servers = test ./tests/servers.nix packages.flexisip;
          formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
            find ${self} -name '*.nix' -exec nixfmt --check {} +
            touch $out
          '';
        }
      );

      formatter = nixpkgs.lib.genAttrs lib.systems.flakeExposed (
        system: nixpkgs.legacyPackages.${system}.nixfmt-tree
      );
    };
}
