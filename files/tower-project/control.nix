{
  state,
  host,
  pins,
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
      if (( $# > 2 )); then echo 'usage: tower-project status [PEER]' >&2; exit 2; fi
      if (( $# == 2 )); then
        report=$(jq -c --arg name "$2" '
          if .peers then
            .status = (.peers[$name].status // "not paired") | .target = $name
          else . end' <<< "$report")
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
    host=${host}
    pc_pin() {
      case "$1" in
        torrent) echo "${pins.torrent}" ;;
        thinkpad) echo "${pins.thinkpad}" ;;
        *) echo 'Expected torrent or thinkpad.' >&2; exit 2 ;;
      esac
    }
    # Root owns this directory. Serialize edits and replace the entire
    # pairing list atomically, even when both PCs enroll at once.
    lock_peers() {
      exec 9<.
      flock 9
      umask 077
      tmp=$(mktemp .peer.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
    }
    case "''${1:-}" in
      id) device_id ;;
      pair)
        if [[ $host == homelab ]]; then
          # Keep the original two-argument ThinkPad command working.
          if (( $# == 2 )); then set -- pair thinkpad "$2"; fi
          peerName=''${2:-}
          pin=$(pc_pin "$peerName")
          shift
        else
          peerName=homelab
          pin=$(pc_pin "$host")
        fi
        if (( $# != 2 )) || [[ ! $2 =~ ^[A-Z2-7]{7}(-[A-Z2-7]{7}){7}$ ]]; then
          echo "Supply the device ID printed by tower-project id on $peerName." >&2
          exit 1
        fi
        id=$2
        lock_peers
        self=$(device_id)
        [[ $id != "$self" ]] || { echo 'That is the local device.' >&2; exit 1; }
        # Take addresses from the authenticated tailnet, never local DNS.
        if ! ips=$(${lib.getExe' tailscale "tailscale"} status --json | jq -er --arg peerName "$peerName" --arg pin "$pin" '
          def ipv4: [.TailscaleIPs[] | select(test("^100[.][0-9]+[.][0-9]+[.][0-9]+$"))]
            | select(length == 1) | .[0];
          select(.BackendState == "Running")
          | (.Self | ipv4) as $local
          | [.Peer[] | select(.DNSName == ($peerName + ".taila4ae6c.ts.net.")
              and (.Tags | index("tag:" + $peerName))) | ipv4]
          | select(length == 1)
          | select((if $peerName == "homelab" then $local else .[0] end) == $pin)
          | "\($local) \(.[0])"'); then
          echo "Check Tailscale, the $peerName name and tag, and the pinned PC address." >&2
          exit 1
        fi
        read -r localIP peerIP <<< "$ips"
        if [[ -e peer ]]; then
          while read -r oldId oldLocal oldPeer oldName; do
            if [[ $host != homelab || ''${oldName:-thinkpad} == "$peerName" || $oldId == "$id" || $oldPeer == "$peerIP" ]]; then
              echo 'Already paired. Unpair explicitly first.' >&2
              exit 1
            fi
            [[ $oldLocal == "$localIP" ]] || { echo 'Local address changed. Review all pairings.' >&2; exit 1; }
          done < peer
          cat peer > "$tmp"
        fi
        # Keep the original three fields for the ThinkPad and both PC
        # clients. Mark the additional row so revocation survives a new pin.
        if [[ $peerName == torrent ]]; then ips+=' torrent'; fi
        printf '%s %s\n' "$id" "$ips" >> "$tmp"
        mv -T "$tmp" peer
        systemctl --no-block restart tower-sync.service
        echo "Saved $peerName. Check tower-project status on both hosts."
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
        lock_peers
        if (( $# == 2 )) && [[ $host == homelab ]]; then
          pc_pin "$2" >/dev/null
          matched=no
          while read -r row; do
            read -r _ _ _ name <<< "$row"
            if [[ ''${name:-thinkpad} == "$2" ]]; then
              matched=yes
            else
              printf '%s\n' "$row" >> "$tmp"
            fi
          done < peer
          [[ $matched == yes ]] || { echo "No pairing for $2." >&2; exit 1; }
        elif (( $# != 1 )); then
          echo 'Use unpair on a PC or unpair [PC] on Homelab.' >&2
          exit 2
        fi
        if [[ -s $tmp ]]; then
          mv -T "$tmp" peer
          systemctl try-restart tower-sync.service
        else
          rm -f peer
          systemctl stop tower-sync.service
        fi
        ;;
      *) echo 'usage: tower-project id | pair [PC] PEER-ID | status [PEER] | edit COMMAND | unpair [PC] | deny-agent | allow-agent' >&2; exit 2 ;;
    esac
  '';
}
