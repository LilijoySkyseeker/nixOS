# Exercise the actual packaged server and socket. Only the tailnet transport
# is a stand-in, so the VM never needs the operator's Tailscale credentials.
{
  pkgs,
  agentUserModule,
  bookCatalogModule,
}:
pkgs.testers.runNixOSTest {
  name = "book-catalog";
  node.pkgsReadOnly = false;
  defaults.nixpkgs.config.allowUnfree = true;
  nodes.machine = {
    imports = [
      agentUserModule
      bookCatalogModule
    ];
    users.users.lilijoy.isNormalUser = true;
    networking.nftables.enable = false;
    environment.systemPackages = [ pkgs.curl ];
    services.tailscale.package = pkgs.writeShellScriptBin "tailscale" ''
      echo "$@" > /run/serve-args
      exec ${pkgs.coreutils}/bin/sleep infinity
    '';
  };

  testScript = ''
    import hashlib
    import shlex

    root = "/home/agent/work/projects/book-catalog/public"
    sock = "/run/book-catalog.sock"
    media = hashlib.sha256(b"0123456789").hexdigest()
    def agent(cmd):
        machine.succeed("su agent -s /bin/sh -c " + shlex.quote(cmd))

    def request(name="", code=200, args=""):
        cmd = f"curl -sS --max-time 10 --path-as-is --unix-socket {sock} -i {args} http://localhost/{name}"
        body = machine.succeed(cmd)
        assert f" {code} " in body.splitlines()[0], body[:300]
        return body

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("book-catalog.socket")
    with subtest("no shelf on first boot"):
        machine.fail("systemctl is-active book-catalog-serve")
        machine.succeed(f"test $(stat -c '%U:%G:%a' {sock}) = root:agent:660")
        machine.fail(f"su nobody -s /bin/sh -c 'curl --unix-socket {sock} http://localhost/'")
        agent(f"mkdir -p {root}")
        machine.succeed("systemctl start book-catalog")
        machine.fail("systemctl is-active book-catalog")
        machine.fail("systemctl is-active book-catalog-serve")
        agent(f"cd {root}; echo catalog > catalog.xml; echo books > books.xml")
    with subtest("a substituted publication parent cannot change the worker mount"):
        parent = root.rsplit("/",1)[0]
        agent(f"mv {parent} {parent}.real; ln -s {parent}.real {parent}")
        machine.succeed("systemctl start book-catalog")
        machine.fail("systemctl is-active book-catalog")
        machine.fail("systemctl is-active book-catalog-serve")
        agent(f"unlink {parent}; mv {parent}.real {parent}")
    with subtest("serve the staged directory"):
        agent(f"cd {root}; for ext in mp3 m4b epub jpg; do printf 0123456789 > {media}.$ext; done")
        agent(f"cd {root}; ln -s private.xml {'a'*64}.epub; echo hidden > private.xml; mkfifo {'b'*64}.mp3")
        machine.succeed("systemctl start book-catalog.service")
        machine.wait_for_unit("book-catalog-serve.service")
        machine.wait_until_succeeds(f"grep -Fx 'serve --https=8443 unix:{sock}' /run/serve-args")
        machine.succeed("test $(systemctl show -P User book-catalog) = agent")
        machine.succeed("test $(systemctl show -P PrivateNetwork book-catalog) = yes")
    with subtest("the local socket needs no credentials from the reading app"):
        assert request().endswith("catalog\n")
        assert "kind=acquisition" in request("books.xml")
        assert request(args="-H 'Tailscale-User-Login: account@example.invalid'").endswith("catalog\n")
    with subtest("stage covers at the existing shelf URLs"):
        agent(f"cd {root}; echo hidden > covers-catalog.xml; echo hidden > cover.jpg; echo hidden > {media}.svg")
        assert request().endswith("catalog\n")
        conditional = "-H 'If-Modified-Since: Sun, 06 Nov 1994 08:49:37 GMT'"
        for name in ["books.xml", "read-along.xml", "audiobooks.xml"]:
            agent(f"cd {root}; echo fallback > {name}; touch -d @2 {name}; echo {media}.jpg > covers-{name}; touch -d @3 covers-{name}")
            assert request(name, args=conditional).endswith(f"{media}.jpg\n")
            request(f"covers-{name}",404)
            agent(f"cd {root}; touch -r {name} covers-{name}")
            assert request(name).endswith("fallback\n")
            agent(f"cd {root}; touch -d @1 covers-{name}")
            assert request(name).endswith("fallback\n")
            agent(f"cd {root}; touch -d @3 covers-{name}")
            assert request(name).endswith(f"{media}.jpg\n")
            agent(f"cd {root}; rm covers-{name}")
            assert request(name, args=conditional).endswith("fallback\n")
            agent(f"cd {root}; ln -s private.xml covers-{name}")
            assert request(name).endswith("fallback\n")
            agent(f"cd {root}; rm covers-{name}; echo {media}.jpg > covers-{name}")
        agent(f"cd {root}; rm read-along.xml; ln -s private.xml {'a'*64}.jpg; mkfifo {'b'*64}.jpg")
        for name in ["read-along.xml", "cover.jpg", f"{media}.svg", "a"*64+".jpg", "b"*64+".jpg"]:
            request(name,404)
        assert request(f"{media}.jpg").endswith("0123456789")
        request(f"{media}.jpg",405,args="-X PUT -d unwanted")
    with subtest("no listing, parent traversal, symlinks, special files or writes"):
        for p in ["private.xml","unpublished","%2e%2e/other.xml","a/../catalog.xml","%2Fcatalog.xml","a"*64+".epub","b"*64+".mp3","c"*64+".epub","old.mp3"]:
            request(p,404)
        request("catalog.xml",405,args="-X PUT -d unwanted")
        assert "Allow: GET, HEAD" in request(code=405,args="-X OPTIONS --request-target '*'")
        assert request().endswith("catalog\n")
    with subtest("download and bounded seeking"):
        for ext, mime in [("epub","application/epub+zip"),("m4b","audio/mp4"),("mp3","audio/mpeg"),("jpg","image/jpeg")]:
            p = f"{media}.{ext}"
            head=request(p,args="-I").lower()
            assert f"content-type: {mime}" in head and "accept-ranges: bytes" in head
            assert f'etag: "{p}"' in head and "x-content-type-options: nosniff" in head
            assert "content-length: 10" in head and "0123456789" not in head
            piece=request(p,206,args="--range 2-4")
            assert "content-range: bytes 2-4/10" in piece.lower() and piece.endswith("234")
            assert request(p,206,args="--range -3").endswith("789")
            assert request(p,args="--range 1-2 -H 'If-Range: \"stale\"'").endswith("0123456789")
            request(p,416,args="--range 15-20")
    with subtest("reboot with a published catalog"):
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("book-catalog-serve")
        assert request("books.xml").endswith(f"{media}.jpg\n")
        assert request(f"{media}.jpg").endswith("0123456789")
        machine.succeed("systemctl stop book-catalog.socket")
        machine.fail("systemctl is-active book-catalog-serve")
        machine.succeed("systemctl start book-catalog.service")
        machine.wait_for_unit("book-catalog-serve.service")
        assert request(f"{media}.mp3",206,args="--range 4-5").endswith("45")
  '';
}
