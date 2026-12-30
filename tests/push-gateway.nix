# Flexisip as a push gateway in front of a SIP server that has no push support:
# sip.py plays the server and a phone, and nghttpd the push service.
{ lib, pkgs, ... }:
{
  name = "flexisip-push-gateway";

  containers.machine =
    { config, ... }:
    {
      environment.systemPackages = [
        pkgs.nghttp2
        pkgs.openssl
        config.services.redis.package
      ];

      services.redis.servers.flexisip = {
        enable = true;
        port = 6379;
      };

      environment.etc."flexiapi-key" = {
        text = "the-key";
        mode = "0400";
      };

      services.flexisip = {
        enable = true;
        secrets."@FLEXIAPI_KEY@" = "/etc/flexiapi-key";
        settings = {
          global = {
            aliases = [
              "localhost"
              "example.org"
            ];
            transports = [
              "sip:127.0.0.1:5060;transport=udp"
              "sip:127.0.0.1:443;transport=tcp"
            ];
            log-filename = "{server}.log";
            log-level = "message";
          };
          "global::flexiapi" = {
            url = "https://localhost:8443";
            api-key = "@FLEXIAPI_KEY@";
          };
          "module::Authentication".enabled = false;
          "module::Registrar" = {
            reg-domains = [ "example.org" ];
            reg-on-response = true;
            db-implementation = "redis";
            redis-server-domain = "127.0.0.1";
          };
          "module::ContactRouteInserter" = {
            enabled = true;
            insert-domain = true;
          };
          "module::Router" = {
            filter = "(is_request && request.uri.params contains 'doroute') || is_response";
            use-global-domain = true;
            fork-late = true;
          };
          "module::PushNotification" = {
            enabled = true;
            apple = false;
            firebase = false;
            external-push-flexiapi = true;
          };
          "module::MediaRelay".enabled = false;
          "module::Forward" = {
            enabled = true;
            routes-config-path = toString (
              pkgs.writeText "routes.conf" ''
                <sip:127.0.0.1:5070;transport=udp> is_request && request.uri.domain == 'example.org'
              ''
            );
          };
        };
      };

      systemd.services.push-service = {
        wantedBy = [ "multi-user.target" ];
        path = [
          pkgs.nghttp2
          pkgs.openssl
        ];
        script = ''
          cd "$(mktemp -d)"
          openssl req -x509 -newkey rsa:2048 -nodes -keyout key -out cert -subj /CN=localhost
          # Without stdbuf, its log arrives late.
          stdbuf --output=L nghttpd --verbose --htdocs . 8443 key cert
        '';
      };
    };

  testScript = ''
    from datetime import timedelta

    sip = "${lib.getExe pkgs.python3} ${./sip.py}"

    def pushes():
        log = machine.succeed("journalctl --unit push-service --output cat")
        return log.count(":path: /api/push_notification")

    machine.wait_for_unit("flexisip-proxy.service")
    machine.wait_for_unit("redis-flexisip.service")
    machine.wait_for_open_port(8443)

    with subtest("The key is filled in, where other users can't read it"):
        machine.succeed("grep -qx 'api-key=the-key' /run/flexisip-proxy/flexisip.conf")
        machine.fail("runuser -u nobody -- cat /run/flexisip-proxy/flexisip.conf")

    with subtest("A phone signs in through Flexisip"):
        print(machine.succeed(f"{sip} register"))
        assert "fs:alice@merged" in machine.succeed("redis-cli keys '*'")

    with subtest("The command line tool reaches the server"):
        assert "alice" in machine.succeed("flexisip_cli.py REGISTRAR_GET sip:alice@example.org")

    with subtest("It listens on a port below 1024, and writes a log file when asked to"):
        machine.wait_for_open_port(443, "127.0.0.1")
        machine.succeed("test -s /var/log/flexisip/proxy.log")

    with subtest("It opens a new log file on reload"):
        machine.succeed("mv /var/log/flexisip/proxy.log /var/log/flexisip/proxy.log.1")
        machine.succeed("systemctl reload flexisip-proxy.service")
        # It notices within a second, and opens the file at the next line it logs.
        machine.wait_until_succeeds(
            f"{sip} register && test -e /var/log/flexisip/proxy.log", timeout=timedelta(seconds=30)
        )
        mode = machine.succeed("stat -c %a /var/log/flexisip/proxy.log").strip()
        assert mode == "640", f"the log file has mode {mode}"

    with subtest("A phone that is awake rings"):
        print(machine.succeed(f"{sip} call"))

    with subtest("A phone that is asleep gets a push, and rings once it signs in again"):
        before = pushes()
        print(machine.succeed(f"{sip} call-asleep"))
        assert pushes() > before, "no push was sent"
        assert "x-api-key: the-key" in machine.succeed("journalctl --unit push-service --output cat")

    with subtest("Sign-ins survive a restart"):
        machine.succeed("systemctl restart flexisip-proxy.service")
        # It says it's ready before it has connected to Redis.
        machine.wait_until_succeeds("flexisip_cli.py REGISTRAR_GET sip:alice@example.org | grep alice", timeout=timedelta(seconds=60))
        assert "fs:alice@merged" in machine.succeed("redis-cli keys '*'")
        print(machine.succeed(f"{sip} call-asleep"))

    machine.fail("journalctl --unit flexisip-proxy --output cat | grep -i 'watchdog timeout'")
  '';
}
