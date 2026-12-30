# Invoked by the owner with a trusted PATH. Only root can write state.
if (( EUID != 0 )); then echo 'Run as root.' >&2; exit 1; fi
cd "$state"
umask 077
exec 9<.
flock 9

identity() {
  # The fleet uses the local Nix dataset. Test VMs use volatile tmpfs.
  if [[ $(findmnt -n -T . -o SOURCE) != zroot/local/nix &&
        $(findmnt -n -T . -o FSTYPE) != tmpfs ]]; then
    echo 'Refusing to create keys outside the dedicated local filesystem.' >&2
    exit 1
  fi
  if [[ ! -e keys ]]; then
    tmp=$(mktemp -d .keys.XXXXXXXX)
    trap 'rm -rf -- "$tmp"' EXIT
    for role in client host; do
      ssh-keygen -q -t ed25519 -N "" -C "tower-$host-$role" -f "$tmp/$role"
    done
    # The client identity belongs to this trust level. Only root can
    # replace it. sshd gets its server key via a per-unit credential.
    # Both keys are usable by the agent while the server is running.
    chgrp agent "$tmp/client"
    chmod 0440 "$tmp/client"
    chmod 0711 "$tmp"
    mv -T "$tmp" keys
    trap - EXIT
  fi
  if [[ ! -s keys/host || ! -s keys/host.pub || ! -s keys/client || ! -s keys/client.pub ]]; then
    echo 'Incomplete identity. Keep links off and re-enrol this machine.' >&2
    exit 1
  fi
}

stop_links() {
  rm -f enabled
  systemctl stop tower-ssh-in.socket "tower-ssh-to-${peers[0]}.socket" "tower-ssh-to-${peers[1]}.socket"
}

case "${1:-}" in
  id)
    identity
    printf '%s %s %s\n' "$host" "$(cut -d' ' -f2 keys/client.pub)" "$(cut -d' ' -f2 keys/host.pub)"
    ;;
  pair)
    if [[ $# != 4 || ( $2 != "${peers[0]}" && $2 != "${peers[1]}" ) ]]; then
      echo 'Use the complete tower-ssh-admin id line from the other machine.' >&2
      exit 2
    fi
    identity
    peer=$2
    if [[ -e $peer ]]; then echo 'Already paired. Unpair before replacing keys.' >&2; exit 1; fi
    if [[ $3 == "$4" || ! $3 =~ ^[A-Za-z0-9+/]{68}$ || ! $4 =~ ^[A-Za-z0-9+/]{68}$ ]]; then
      echo 'Expected two distinct public keys from tower-ssh-admin id.' >&2
      exit 2
    fi
    for key in "$3" "$4"; do
      printf 'ssh-ed25519 %s\n' "$key" | ssh-keygen -lf - >/dev/null
      if grep -qF " $key " keys/*.pub; then echo 'Refusing a local key.' >&2; exit 1; fi
    done
    if ! address=$("$resolve" "$peer"); then
      echo "Check Tailscale, the name and tag for $peer and the configured PC addresses." >&2
      exit 1
    fi
    for name in "${peers[@]}"; do
      if [[ -e $name/address && $(<"$name/address") == "$address" ]]; then
        echo 'Address already paired. Check the other registration.' >&2
        exit 1
      fi
    done
    tmp=$(mktemp -d .peer.XXXXXXXX)
    trap 'rm -rf -- "$tmp"' EXIT
    printf '%s\n' "$address" >"$tmp/address"
    printf 'restrict,from="%s" ssh-ed25519 %s\n' "$address" "$3" >"$tmp/authorized"
    printf '%s ssh-ed25519 %s\n' "$peer" "$4" >"$tmp/known"
    chmod 0644 "$tmp/"*
    chmod 0755 "$tmp"
    mv -T "$tmp" "$peer"
    trap - EXIT
    if [[ -f enabled ]]; then
      systemctl start "tower-ssh-to-$peer.socket"
      echo "Paired $peer on this enabled host."
    else
      echo "Paired $peer. Run tower-ssh-admin on to start the links."
    fi
    ;;
  on)
    test -s keys/host && test -s keys/client || { echo 'Run id and pair first.' >&2; exit 1; }
    units=()
    for name in "${peers[@]}"; do
      if [[ -d $name ]]; then units+=("tower-ssh-to-$name.socket"); fi
    done
    (( ${#units[@]} )) || { echo 'Pair a peer first.' >&2; exit 1; }
    test -e /sys/class/net/tailscale0 || { echo 'Tailscale is down.' >&2; exit 1; }
    touch enabled
    if ! systemctl start tower-ssh-in.socket "${units[@]}"; then stop_links; exit 1; fi
    ;;
  off) stop_links ;;
  unpair)
    [[ $# == 2 && ( $2 == "${peers[0]}" || $2 == "${peers[1]}" ) ]] || exit 2
    stop_links
    rm -rf -- "$2"
    echo 'All links off. Use on to resume remaining pairs.'
    ;;
  status)
    if [[ -f enabled ]]; then echo 'Enabled'; else echo 'Disabled'; fi
    for name in "${peers[@]}"; do
      if [[ -d $name ]]; then echo "$name paired"; fi
    done
    systemctl list-units --all --no-pager 'tower-ssh-*.socket' 'tower-ssh-*@*.service'
    ;;
  *) echo 'usage: tower-ssh-admin id|pair HOST CLIENT HOSTKEY|on|off|unpair HOST|status' >&2; exit 2 ;;
esac
