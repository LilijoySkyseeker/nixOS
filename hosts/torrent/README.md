# torrent

After a reinstall, or to check it's healthy, run
**`run0 agent-setup`**: it checks every piece the module can't declare (the
logins, the GitHub side) and walks you through only
what's missing. `--check` only reports.

The agent's `~/work` is shared with you at **`~/Agent`** (you're in group `agent`;
setgid plus a default ACL keep everything group-writable). Open, edit and
drop files there; put files for the agent in `~/Agent/inbox/`.

Ordinary agents can improve their web research advice locally after
[a one-time opt-in](../../docs/procedures/tower-methods.md#start-once).
[Inspect the changes or return to the fleet version](../../docs/procedures/tower-methods.md#inspect-or-stop).

## Local ARM builds

Torrent runs `aarch64-linux` build steps through QEMU. Cached packages
still download normally. Large uncached builds can take much longer
than on native hardware.

After booting the new generation, run this from the repo root to check
that Nix can start a 64-bit ARM builder in its sandbox. It uses the
fleet's pinned ARM shell and prints `aarch64`.

```sh
result=$(nix build --no-link --print-out-paths --impure --expr '
  let
    flake = builtins.getFlake (toString ./.);
    arm = flake.inputs.nixpkgs-unstable.legacyPackages.aarch64-linux;
  in derivation {
    name = "arm-check";
    # Force a fresh build even if an earlier check succeeded.
    nonce = toString builtins.currentTime;
    system = "aarch64-linux";
    builder = "${arm.bash}/bin/bash";
    args = [ "-c" "${arm.coreutils}/bin/uname -m > $out" ];
  }
') && cat "$result"
```

To write a compressed SD image, use the installed `caligula burn
path/to/image.img.zst`. Confirm the removable drive by model and size
before writing. The selected drive will be overwritten.
