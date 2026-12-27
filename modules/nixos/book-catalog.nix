# A separate read-only publication directory. No access to the working
# library, personal files or model store from inside the HTTP server.
{
  flake.modules.nixos."book-catalog" =
    {
      agentUnit,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      socket = "/run/book-catalog.sock";
      shelf = "/home/agent/work/projects/book-catalog/public";
      server = pkgs.buildGoModule {
        pname = "book-catalog";
        version = "1";
        src = ./book-catalog;
        vendorHash = null;
        env.CGO_ENABLED = 0;
      };

      # The publisher can rename any parent. Pin the directory without
      # following links, then let Bubblewrap mount that exact descriptor.
      start = pkgs.writeScript "book-catalog-start" ''
        #!${pkgs.python3}/bin/python3 -I
        import os, stat, sys

        check = len(sys.argv) > 1
        try:
            fd = os.open("/", os.O_PATH | os.O_DIRECTORY)
            for name in "${shelf}".strip("/").split("/"):
                next_fd = os.open(name, os.O_PATH | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = next_fd
            info = os.stat("catalog.xml", dir_fd=fd, follow_symlinks=False)
            if not stat.S_ISREG(info.st_mode) or not info.st_size:
                sys.exit(1)
        except OSError:
            if check:
                sys.exit(1)
            raise
        if check:
            sys.exit(0)
        os.set_inheritable(fd, True)
        os.execl("${pkgs.bubblewrap}/bin/bwrap", "bwrap",
                 "--unshare-all", "--die-with-parent", "--new-session", "--clearenv",
                 "--ro-bind", "${server}/bin/book-catalog", "/server",
                 "--ro-bind-fd", str(fd), "/books", "--chdir", "/books",
                 "--dev", "/dev", "--proc", "/proc", "--", "/server")
      '';
    in
    {
      systemd.sockets.book-catalog = {
        description = "Private OPDS HTTP listener";
        wantedBy = [ "sockets.target" ];
        inherit (agentUnit) bindsTo;
        after = agentUnit.bindsTo;
        socketConfig = {
          ListenStream = socket;
          SocketGroup = "agent";
          SocketMode = "0660";
          RemoveOnStop = true;
        };
      };

      systemd.services.book-catalog = {
        description = "Read-only OPDS and audio streaming";
        inherit (agentUnit) wantedBy wants;
        bindsTo = agentUnit.bindsTo ++ [ "book-catalog.socket" ];
        after = agentUnit.after ++ [ "book-catalog.socket" ];
        serviceConfig = agentUnit.serviceConfig // {
          # Resolve the publication directory after dropping privileges.
          ExecCondition = "${start} check";
          ExecStart = start;
          ExecStartPost = "${lib.getExe pkgs.curl} --disable --fail --silent --show-error --head --max-time 10 --noproxy '*' --unix-socket ${socket} http://localhost/catalog.xml -o /dev/null";
          StandardInput = "socket";
          StandardOutput = "journal";
          WorkingDirectory = "/";
          PrivateNetwork = true;
          ProtectHome = "read-only";
          ReadWritePaths = [ ];
          BindPaths = [ ];
          DeviceAllow = [ ];
          SupplementaryGroups = [ ];
          MemoryMax = "256M";
          TasksMax = 64;
          RestartSec = 5;
        };
      };

      # A foreground session goes away with this unit. Leave the other
      # Serve routes alone, including during a restart of this listener.
      systemd.services.book-catalog-serve = {
        description = "Private catalog over Tailscale Serve";
        wantedBy = [ "book-catalog.service" ];
        bindsTo = [ "book-catalog.socket" ];
        after = [
          "book-catalog.service"
          "book-catalog.socket"
          "tailscaled-autoconnect.service"
          "paseo-tailscale-serve.service"
          "radio-planner-serve.service"
        ];
        serviceConfig = {
          ExecCondition = "${pkgs.systemd}/bin/systemctl is-active --quiet book-catalog.service";
          ExecStart = "${lib.getExe' config.services.tailscale.package "tailscale"} serve --https=8443 unix:${socket}";
          Restart = "always";
          RestartSec = 10;
        };
      };
    };
}
