# Flexisip for Nix

[Flexisip](https://www.linphone.org/en/flexisip-sip-server/) is Belledonne Communications' SIP server suite: a proxy with push notifications, presence, back-to-back calls and voicemail. This flake builds it from source for `x86_64-linux` and `aarch64-linux`, and has a NixOS module.

It isn't made or supported by Belledonne Communications.

## Use it on NixOS

```nix
{
  inputs.flexisip.url = "github:alyyousuf7/flexisip-nix";

  outputs = { nixpkgs, flexisip, ... }: {
    nixosConfigurations.my-server = nixpkgs.lib.nixosSystem {
      modules = [
        flexisip.nixosModules.default
        {
          services.flexisip = {
            enable = true;
            settings = {
              global = {
                aliases = [ "localhost" "sip.example.org" ];
                transports = [ "sip:*:5060" ];
              };
              "module::Registrar".reg-domains = [ "example.org" ];
              "module::MediaRelay".sdp-port-range = "20000-20999"; # audio and video
              "global::flexiapi" = {
                url = "https://flexiapi.example.org";
                api-key = "@FLEXIAPI_KEY@";
              };
            };
            secrets."@FLEXIAPI_KEY@" = "/run/keys/flexiapi-key";
          };
          networking.firewall = {
            allowedTCPPorts = [ 5060 ];
            allowedUDPPorts = [ 5060 ];
            allowedUDPPortRanges = [ { from = 20000; to = 20999; } ];
          };
        }
      ];
    };
  };
}
```

This is only the shape of a configuration: Flexisip's own defaults apply to everything left out, and `reg-domains`, authentication and routing depend on your setup. See [Flexisip's documentation](https://wiki.linphone.org/xwiki/wiki/public/view/Flexisip/).

| Option | |
|---|---|
| `enable` | Runs Flexisip. |
| `package` | The package to run: `flexisip` by default. For the smaller one, set `flexisip.packages.x86_64-linux.flexisip-proxy`. A `pkgs.flexisip` that you changed in an overlay is used only if you set it here. |
| `servers` | Any of `proxy`, `presence`, `regevent`, `b2bua` and `voicemail`; `proxy` by default. Each runs as `flexisip-<server>.service`. |
| `settings` | The contents of `flexisip.conf`, by section. `flexisip --dump-all-default` prints every setting with its description. A setting that is `null` is left out. |
| `secrets` | Placeholders in `settings`, written as `@NAME@`, and the files whose contents replace them when Flexisip starts. Keep passwords and keys here, because `settings` ends up in the Nix store, which every user of the machine can read. |

Flexisip runs as the user `flexisip` and logs to the journal. To have log files in `/var/log/flexisip` too, set `global.log-filename`, for example to `{server}.log`, and rotate them with `services.logrotate`, because Flexisip doesn't: `systemctl reload flexisip-<server>` makes it open a new file. It can write only to `/var/lib/flexisip`, `/var/log/flexisip` and `/tmp`; for another folder, add it to `systemd.services.flexisip-<server>.serviceConfig.ReadWritePaths`. Its DoS protection is off, because it needs root to ban addresses: limit the rate of requests in the firewall instead. For files it reads itself, such as TLS certificates, give that user access. [`tests/push-gateway.nix`](tests/push-gateway.nix) has a complete configuration of a push gateway in front of another SIP server.

`flexisip_pusher`, which sends a test push, writes a log file too: set `FS_LOG_DIR` to a folder you can write to.

## Packages

| Package | |
|---|---|
| `flexisip` (default) | Everything that Belledonne Communications' own packages have, except the G.729 codec. |
| `flexisip-proxy` | Only the proxy, with its push gateway. Smaller, and faster to build. |

To choose the parts yourself, override `flexisip`, for example `flexisip.override { withVoicemail = false; }`. The names are at the top of [`package.nix`](pkgs/flexisip/package.nix).

```bash
nix run github:alyyousuf7/flexisip-nix -- --version
```

### Binary cache

CI uploads both packages to [aliyousuf.cachix.org](https://aliyousuf.cachix.org). To download them instead of compiling, add the cache before you add Flexisip:

```nix
nix.settings = {
  extra-substituters = [ "https://aliyousuf.cachix.org" ];
  extra-trusted-public-keys = [ "aliyousuf.cachix.org-1:VOFCM624yGJ57Yoi854lQZ0CuOj9zS8b9fgx+hJWHz8=" ];
};
```

It only has builds made with the nixpkgs in this repository's `flake.lock`, so don't make this flake's `nixpkgs` follow yours.

### What's bundled

Flexisip is built with the linphone-sdk, sofia-sip, libxsd, mbedTLS, SOCI, libsrtp and decaf that its makers release it with, so fixes to those arrive only with a new version of Flexisip. Everything else comes from nixpkgs.

## Development

```bash
nix flake check --print-build-logs   # builds both packages and runs the tests
nix fmt
pkgs/flexisip/update.sh              # moves to the newest stable version of Flexisip
pkgs/flexisip/update.sh 2.6.2        # or to a given one
```

The tests run NixOS in systemd-nspawn containers, which Nix allows only with these settings:

```
extra-experimental-features = nix-command flakes auto-allocate-uids cgroups
auto-allocate-uids = true
extra-system-features = uid-range
```

CI runs the same check on both systems. Every Monday, the Update workflow opens pull requests for new versions of Flexisip and nixpkgs. It needs `Allow GitHub Actions to create and approve pull requests` in the repository's Actions settings.

## Licence

The Nix code in this repository is under the [MIT licence](LICENSE). Flexisip itself is under the [AGPL-3.0-or-later](https://gitlab.linphone.org/BC/public/flexisip/-/blob/master/COPYING).
