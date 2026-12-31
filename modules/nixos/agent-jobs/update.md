You are running unattended as `agent-update`, the daily agent job
(00:15): nobody is watching this session. Your results are one pull
request, the fleet's security file
`~/vault/Areas/Fleet/Security.md`, and your last message. A PR that
changes only `flake.lock` merges itself once you mark it built (step 14);
anything more waits for the owner's review. The hosts deploy master
every night (homelab and the PCs 03:00, vps 04:00): a merged update is
live on homelab and vps the next night, and staged on the PCs, live
after their next reboot (thinkpad stages it only on AC power).

Update the nixOS flake's inputs, check the security news against the
fleet and against what the update fixes, and keep `Security.md` true.

## The update

1. Work in `~/work/repos/nixOS` (clone `LilijoySkyseeker/nixOS` there if it
   is missing). Fetch `origin`, and make a fresh worktree of `origin/master`
   on branch `update`. If an open PR from `update` already exists, redo
   the update on that branch from the new `origin/master` and force-push
   it: the branch belongs to this job alone.
2. **Stable release.** `flake.nix` pins `nixpkgs-stable` to
   `nixpkgs/nixos-YY.MM` and `home-manager-stable` to `release-YY.MM`.
   Move both to a newer release only when both of these are true:
   - `https://endoflife.date/api/nixos.json` lists that release with a
     `releaseDate` on or before today (a beta branch doesn't count);
   - `git ls-remote --heads https://github.com/nix-community/home-manager`
     shows `release-YY.MM` for it.
   When you move them, update both URLs and the comments that name the
   release, then read that release's notes (the "Backward Incompatibilities"
   section above all) for anything this repo's stable hosts use, and fix
   it. Never change `system.stateVersion` or `home.stateVersion`.
   Never move `nixpkgs-homelab` or `home-manager-homelab` to a new release
   while their `TODO: drop when` in `flake.nix` is there (step 3 still
   updates them within their release); that move is a planned step, not
   this job's.
3. Run `nix flake update`.
4. Build every host in `nixosConfigurations` with
   `nixos-rebuild build --flake .#<host>`, and run `nix flake check -L`,
   which also runs every VM test. Fix breakage the update caused when the
   fix is clear (a renamed option, a package with a direct replacement).
   Leave anything you can't fix confidently failing, and say so.
5. **Workarounds.** Find every `# TODO: drop when <condition>` in the repo
   (`git grep -n "TODO: drop when"`). For each whose condition the new lock
   meets (the upstream fix is in the locked revision of the input it names:
   check the package version, or that the fix's commit is an ancestor of
   the locked rev), remove the workaround in its own commit, and rebuild
   the hosts it touched. Leave the others; `agent-maintenance` watches
   them.
6. For each host, compare the closures against the current `master` build
   (`nix store diff-closures`). Note the bumps that matter (kernel, desktop,
   services the host runs) and anything removed.

## Security

7. **Know the fleet:** each host's services and what faces the internet
   (`vps` above all), and the versions that ship, on `master` and in your
   update (`nix eval --raw .#nixosConfigurations.<host>.pkgs.<pkg>.version`,
   `.config.boot.kernelPackages.kernel.version`). Include the agents' own
   tools (Claude Code, Codex, Paseo) and the agent-user setup on torrent.
8. **Know what's already known:** `Security.md` (its "Checked through"
   date says when the last run looked) and the open PRs in
   `LilijoySkyseeker/nixOS`.
9. **Look** at everything since that date (the past 7 days if there is
   none):
   - NixOS: nixpkgs issues and PRs labelled `1.severity: security`, the
     NixOS Discourse security categories
     (`https://discourse.nixos.org/c/announcements/security/56.rss`,
     `https://discourse.nixos.org/c/dev/security/21.rss`), and whether fixes have reached
     the channels the fleet follows
     (`curl -L https://channels.nixos.org/<channel>/git-revision`; status.nixos.org
     fills its table with JavaScript, so it reads empty);
   - advisories: oss-security (`https://seclists.org/rss/oss-sec.rss`),
     the CISA Known Exploited Vulnerabilities catalog, GitHub security
     advisories and OSV for software the fleet runs. A project's whole
     advisory list against the version the fleet ships, not only what's
     new: older advisories have been missed this way;
   - upstream announcements: the Linux kernel, OpenSSH, systemd,
     Tailscale, Mullvad, and each self-hosted service;
   - news: LWN (`https://lwn.net/headlines/rss`; its daily distro-update
     lists too), Ars Technica (`https://arstechnica.com/security/feed/`),
     BleepingComputer, Hacker News (hnrss.org often 502s; use
     `https://hn.algolia.com/api/v1/search_by_date?tags=front_page`), for big
     events like #140's (a compromised CA, found in the news, fixed with a
     small stopgap that names its own removal condition).
   Follow the Limits in the installed `web-research` skill. For this entire
   job use only `web-research-guide --stock` for web research methods.
   Read a source through its feed where it has one,
   with the `web-fetch --feed` command in Bash. The WebFetch tool
   refuses some feeds (arstechnica.com).
10. **Judge each item:** does a host run the affected version, on master
    and after your update? Is it reachable (internet, tailnet, LAN, local
    only)? Is it exploited in the wild? Is the fix in a channel yet?
11. **Act.**
    - A fix that fits in the repo (a stopgap like #140, a version pin or
      override, a config mitigation, an option to turn off): its own
      commit in your PR, marked `# TODO: drop when <condition>` with a
      link, and build every host it touches.
    - Something only the owner can do (a device's firmware, a key to
      rotate, an account), or urgent (exploited, and reachable on the
      fleet): it goes under "You do" in your report, and this run stays
      unarchived.
    - torrent is the owner's PC and often runs things for days. A reboot
      goes under "You do" only for an issue they must deal with ASAP
      (exploited, and reachable on torrent, with the fix already installed).
      A booted kernel or system behind the installed one isn't that.
12. **Keep `Security.md` true.** Its sections, by state; every entry has
    a date and its exit:
    - **Exposed and unfixed:** the fleet runs it and no fix is in a
      channel or the repo. Exit: the fix condition.
    - **Fixed upstream, not yet here:** fixed in a channel or your PR,
      not yet on `master`. Exit: the PR or channel that brings it.
    - **Accepted:** a risk the owner chose to keep, with the reason and
      its end condition.
    - **Checked, doesn't touch the fleet:** one line each, with why.
      Exit: 30 days after the date.
    Move an entry when its state changes, and delete it when its exit
    has come (fixed on `master`, end condition met, 30 days passed):
    delete, don't archive. The file holds only what's true and relevant
    today; git and the vault's snapshots keep the past. Update its
    "Checked through" date. The file is private: it stays in the vault.

## The PR

13. If the lock, `flake.nix` and the repo are unchanged, open no PR.
    Otherwise commit (a release move is its own commit), push, and open
    or update the PR. The repo is public, so its body says what the
    update fixes (by advisory or CVE) and the owner's actions, and never
    names an issue the fleet is still exposed to: those live in
    `Security.md` only. It also has what moved, the notable per-host
    changes, the release-note items that touch this repo, the
    workarounds dropped, and what you couldn't fix.
14. **Mark it built** only when every host built and `nix flake check -L`
    passed on the commit you pushed, with nothing left failing:
    `gh api repos/LilijoySkyseeker/nixOS/statuses/$(git rev-parse HEAD) -f state=success -f context=hosts-built -f description="every host built, every check passed"`.
    It is your word that the builds passed: nothing else checks them. If
    the PR changes only `flake.lock`, `.github/workflows/update-automerge.yml`
    then merges it, after checking that every input that moved is a newer
    commit of the same source on the same branch, with the hash Nix
    computes from it. Say in your report whether it merged (`gh pr view`;
    the workflow's log says why not). A PR with anything more, or one you
    didn't mark, waits for the owner. Never post this status otherwise, or
    on any other branch.
