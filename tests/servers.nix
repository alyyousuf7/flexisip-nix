# Each server that isn't the proxy starts, with only the settings it can't do without.
{ pkgs, ... }:
{
  name = "flexisip-servers";

  containers.machine = {
    services.flexisip = {
      enable = true;
      servers = [
        "presence"
        "regevent"
        "b2bua"
        "voicemail"
      ];
      settings = {
        presence-server.long-term-enabled = true;
        "module::Authentication".file-path = toString (
          pkgs.writeText "users" ''
            version:1
            alice@example.org clrtxt:secret ;
          ''
        );
        # For voicemail.
        "global::flexiapi" = {
          url = "https://localhost:8443";
          api-key = "key";
        };
      };
    };
  };

  testScript = ''
    from datetime import timedelta

    for server in ["presence", "regevent", "b2bua", "voicemail"]:
        with subtest(server):
            machine.wait_for_unit(f"flexisip-{server}.service", timeout=timedelta(minutes=2))

    with subtest("There are no log files unless asked for"):
        machine.fail("journalctl --unit 'flexisip-*' --output cat | grep 'Writing logs in'")
        machine.succeed("test -z \"$(ls -A /var/log/flexisip)\"")

    with subtest("It looks for plugins where they are"):
        machine.succeed(
            "ls $(flexisip --dump-all-default | sed -n 's/^#*plugins-dir=//p')/libexternal-auth.so"
        )

    machine.sleep(15)
    for server in ["presence", "regevent", "b2bua", "voicemail"]:
        with subtest(f"{server} keeps running"):
            machine.succeed(f"systemctl is-active flexisip-{server}.service")
            assert "NRestarts=0" in machine.succeed(f"systemctl show -p NRestarts flexisip-{server}.service")
  '';
}
