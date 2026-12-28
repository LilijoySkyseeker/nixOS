{
  state,
  peer,
  thinkpad,
  acl,
  gnugrep,
  syncthing,
  tailscale,
  writeShellApplication,
  coreutils,
  util-linux,
  systemd,
  jq,
  socat,
  lib,
}:
writeShellApplication {
  name = "tower-project";
  runtimeInputs = [
    coreutils
    util-linux
    acl
    gnugrep
    systemd
    jq
  ];
  text = ''
    if [[ ''${1:-} == status ]]; then
      if ! report=$(${lib.getExe socat} -T 25 -u UNIX-CONNECT:${state}/status.sock STDOUT) || [[ -z $report ]]; then
        echo "Unknown. Check permissions, pairing and tower-sync on this host." >&2
        exit 1
      fi
      printf '%s\n' "$report"
      jq -e '.status == "caught up"' <<< "$report" >/dev/null
      exit
    fi
    if (( EUID != 0 )); then echo 'Run as root.' >&2; exit 1; fi
    cd ${state}
    device_id() {
      systemctl is-active --quiet tower-identity.service
      runuser -u tower-sync -- ${lib.getExe syncthing} device-id --home=${state}/sync
    }
    case "''${1:-}" in
      id) device_id ;;
      pair)
        if (( $# != 2 )) || [[ ! $2 =~ ^[A-Z2-7]{7}(-[A-Z2-7]{7}){7}$ ]]; then
          echo 'Supply the device ID printed by tower-project id on ${peer}.' >&2
          exit 1
        fi
        if [[ -e peer ]]; then echo 'Already paired. Unpair explicitly first.' >&2; exit 1; fi
        self=$(device_id)
        [[ $2 != "$self" ]] || { echo 'That is the local device.' >&2; exit 1; }
        # Take addresses from the authenticated tailnet, never local DNS.
        if ! ips=$(${lib.getExe' tailscale "tailscale"} status --json | jq -er '
          def ipv4: [.TailscaleIPs[] | select(test("^100[.][0-9]+[.][0-9]+[.][0-9]+$"))]
            | select(length == 1) | .[0];
          select(.BackendState == "Running")
          | (.Self | ipv4) as $local
          | [.Peer[] | select(.DNSName == "${peer}.taila4ae6c.ts.net."
              and (.Tags | index("tag:${peer}"))) | ipv4]
          | select(length == 1)
          | select(${if peer == "thinkpad" then ".[0]" else "$local"} == "${thinkpad}")
          | "\($local) \(.[0])"'); then
          echo 'Check Tailscale, the ${peer} name and tag, and the pinned ThinkPad IP.' >&2
          exit 1
        fi
        umask 077
        tmp=$(mktemp .peer.XXXXXX)
        trap 'rm -f "$tmp"' EXIT
        printf '%s %s\n' "$2" "$ips" > "$tmp"
        ln -T "$tmp" peer
        systemctl --no-block restart tower-sync.service
        echo 'Peer saved. Check tower-project status on both hosts.'
        ;;
      edit)
        shift
        if (( $# == 0 )); then echo 'Supply an editor or a command.' >&2; exit 2; fi
        io=--pipe
        if [[ -t 0 && -t 1 ]]; then io=--pty; fi
        exec systemd-run --quiet --wait --collect "$io" --expand-environment=no --setenv=PATH=/run/current-system/sw/bin \
          -p DynamicUser=yes -p SupplementaryGroups=tower-editors -p UMask=0007 \
          -p PrivateNetwork=yes -p ProtectHome=yes -p ProtectSystem=strict \
          -p ReadWritePaths=/tower/Projects/fleet-status \
          --working-directory=/tower/Projects/fleet-status -- "$@"
        ;;
      deny-agent|allow-agent)
        # This parent gates the socket and the volume, even at quota.
        if [[ $(findmnt -n -T . -o SOURCE) != zroot/local/nix ]]; then
          echo "Access unchanged. Expected private state on zroot/local/nix." >&2
          exit 1
        fi
        if [[ $1 == deny-agent ]]; then
          setfacl -m u:agent:--- .
          getfacl -cp . | grep -Fx 'user:agent:---'
          echo 'New agent access blocked here. Stop existing jobs to close open handles.'
        else
          setfacl -x u:agent .
          echo 'Agent access restored here.'
        fi
        ;;
      unpair)
        rm -f peer
        systemctl stop tower-sync.service
        ;;
      *) echo 'usage: tower-project id | pair PEER-ID | status | edit COMMAND | unpair | deny-agent | allow-agent' >&2; exit 2 ;;
    esac
  '';
}
