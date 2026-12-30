{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.flexisip;
  format = pkgs.formats.ini { };
  toValue =
    value:
    if lib.isList value then
      lib.concatMapStringsSep " " toValue (lib.filter (item: item != null) value)
    else
      lib.generators.mkValueStringDefault { } value;
  # A setting that is null is left out, for Flexisip's own default. Flexisip
  # ignores `name=`, but reads `name= ` as empty.
  settings = lib.mapAttrs (
    _: section:
    lib.mapAttrs (
      _: value:
      let
        text = toValue value;
      in
      if text == "" then " " else text
    ) (lib.filterAttrs (_: value: value != null) section)
  ) cfg.settings;
  configFile = format.generate "flexisip.conf" settings;
  has = server: lib.elem server cfg.servers;
in
{
  options.services.flexisip = {
    enable = lib.mkEnableOption "Flexisip, a SIP proxy with push notifications";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/flexisip/package.nix { };
      defaultText = lib.literalMD "the package from this repository";
      description = "The Flexisip package to use.";
    };

    servers = lib.mkOption {
      type = lib.types.nonEmptyListOf (
        lib.types.enum [
          "proxy"
          "presence"
          "regevent"
          "b2bua"
          "voicemail"
        ]
      );
      default = [ "proxy" ];
      description = ''
        The servers to run. Each is a service of its own, named
        `flexisip-<server>`, and all of them read the same settings.
      '';
    };

    settings = lib.mkOption {
      type =
        let
          value = lib.types.nullOr (
            lib.types.oneOf [
              lib.types.bool
              lib.types.int
              lib.types.float
              lib.types.str
            ]
          );
        in
        lib.types.attrsOf (lib.types.attrsOf (lib.types.either value (lib.types.listOf value)));
      default = { };
      example = lib.literalExpression ''
        {
          global = {
            aliases = [ "localhost" "sip.example.org" ];
            transports = [ "sip:*:5060" ];
          };
          "module::Registrar".reg-domains = [ "example.org" ];
          "global::flexiapi".api-key = "@FLEXIAPI_KEY@";
        }
      '';
      description = ''
        The contents of {file}`flexisip.conf`, by section. Lists are joined with
        spaces, and a setting that is null is left out. `flexisip --dump-all-default` prints every setting with its
        description.

        These end up in the Nix store, which everyone on the machine can read:
        see [](#opt-services.flexisip.secrets) for passwords and keys.
      '';
    };

    secrets = lib.mkOption {
      type = lib.types.attrsOf lib.types.externalPath;
      default = { };
      example = {
        "@FLEXIAPI_KEY@" = "/run/keys/flexiapi-key";
      };
      description = ''
        Placeholders in [](#opt-services.flexisip.settings), written as `@NAME@`, and the files whose
        contents replace them when Flexisip starts. Only root has to be able to
        read the files. They can't be in the Nix store.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions =
      map (server: {
        assertion = lib.elem server (cfg.package.servers or cfg.servers);
        message = "services.flexisip.package was built without the ${server} server.";
      }) cfg.servers
      ++ lib.concatMap (name: [
        {
          # The @ on both sides keep one placeholder from being part of another.
          assertion = builtins.match "@[^@]+@" name != null;
          message = "services.flexisip.secrets: ${name} has to be written as @NAME@.";
        }
        {
          assertion = lib.hasInfix name (builtins.toJSON settings);
          message = "services.flexisip.secrets: ${name} isn't in services.flexisip.settings.";
        }
      ]) (lib.attrNames cfg.secrets);

    warnings =
      let
        placeholders = lib.concatLists (
          lib.filter lib.isList (builtins.split "(@[A-Z0-9_]+@)" (builtins.toJSON settings))
        );
      in
      map (name: "services.flexisip.settings has ${name}, but services.flexisip.secrets doesn't.") (
        lib.subtractLists (lib.attrNames cfg.secrets) (lib.unique placeholders)
      );

    services.flexisip.settings = lib.mkMerge [
      {
        # No log file: everything is in the journal.
        global.log-filename = lib.mkDefault "";
        # It bans addresses by running /sbin/iptables as root.
        "module::DoSProtection".enabled = lib.mkDefault false;
      }
      (lib.mkIf (has "b2bua") {
        b2bua-server.data-directory = lib.mkDefault "/var/lib/flexisip/b2bua";
      })
      (lib.mkIf (has "voicemail") {
        voicemail-server.voicemail-storage-path = lib.mkDefault "/var/lib/flexisip/voicemail";
      })
    ];

    environment.systemPackages = [ cfg.package ];

    users.users.flexisip = {
      isSystemUser = true;
      group = "flexisip";
    };
    users.groups.flexisip = { };

    # flexisip_cli.py finds the servers by these.
    systemd.tmpfiles.settings.flexisip = lib.listToAttrs (
      map (
        server:
        lib.nameValuePair "/run/flexisip-${server}.pid" {
          "L+".argument = "flexisip-${server}/pid";
        }
      ) cfg.servers
    );

    systemd.services = lib.listToAttrs (
      map (
        server:
        let
          secrets = lib.attrsToList cfg.secrets;
          runtimeDir = "/run/flexisip-${server}";
          runtimeConfig = "${runtimeDir}/flexisip.conf";
        in
        lib.nameValuePair "flexisip-${server}" {
          description = "Flexisip ${server} server";
          documentation = [ "https://wiki.linphone.org/xwiki/wiki/public/view/Flexisip/" ];
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "mysql.service"
            "postgresql.target"
          ]
          ++ map (name: "redis${lib.optionalString (name != "") "-${name}"}.service") (
            lib.attrNames config.services.redis.servers
          );
          # It exits when an address in `transports` isn't on the machine yet.
          startLimitIntervalSec = 0;
          preStart = ''
            install -m 600 ${configFile} ${runtimeConfig}
          ''
          + lib.concatImapStrings (i: secret: ''
            if ! grep -q '[^[:space:]]' "$CREDENTIALS_DIRECTORY/secret-${toString i}"; then
              echo ${lib.escapeShellArg "The file for ${secret.name} is empty: ${secret.value}"} >&2
              exit 1
            fi
            ${lib.getExe pkgs.replace-secret} ${lib.escapeShellArg secret.name} "$CREDENTIALS_DIRECTORY/secret-${toString i}" ${runtimeConfig}
          '') secrets;
          serviceConfig = {
            Type = "notify";
            ExecStart = "${lib.getExe cfg.package} --server ${server} --config ${runtimeConfig} --pidfile ${runtimeDir}/pid";
            LoadCredential = lib.imap1 (i: secret: "secret-${toString i}:${secret.value}") secrets;
            ExecReload = "${lib.getExe' pkgs.coreutils "kill"} -HUP $MAINPID"; # reopens the log file
            Restart = "always";
            RestartSec = 5;
            WatchdogSec = 10;
            User = "flexisip";
            Group = "flexisip";
            RuntimeDirectory = "flexisip-${server}";
            RuntimeDirectoryMode = "0700";
            StateDirectory = "flexisip";
            StateDirectoryMode = "0750";
            LogsDirectory = "flexisip";
            LogsDirectoryMode = "0750";
            UMask = "0027";
            LimitNOFILE = 524288;

            # For ports below 1024, such as 443.
            AmbientCapabilities = "CAP_NET_BIND_SERVICE";
            CapabilityBoundingSet = "CAP_NET_BIND_SERVICE";
            LockPersonality = true;
            NoNewPrivileges = true;
            PrivateDevices = true;
            # flexisip_cli.py talks to the servers through sockets in /tmp.
            PrivateTmp = false;
            ReadWritePaths = [ "/tmp" ];
            ProtectClock = true;
            ProtectControlGroups = true;
            ProtectHome = true;
            ProtectHostname = true;
            ProtectKernelLogs = true;
            ProtectKernelModules = true;
            ProtectKernelTunables = true;
            ProtectSystem = "strict";
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_NETLINK"
              "AF_UNIX"
            ];
            RestrictNamespaces = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            SystemCallArchitectures = "native";
          };
        }
      ) cfg.servers
    );
  };
}
