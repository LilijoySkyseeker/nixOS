# Quote each argument once for the destination's Bash login shell.
if (( $# < 2 )) || [[ $1 != "${peers[0]}" && $1 != "${peers[1]}" ]]; then
  echo "usage: tower-ssh {${peers[0]}|${peers[1]}} COMMAND [ARG ...]" >&2
  exit 2
fi
peer=$1
shift
if [[ ! -f $state/enabled || ! -r $state/$peer/known || ! -S /run/tower-ssh-to-$peer.sock ]]; then
  echo "No enabled link to $peer. No command sent." >&2
  exit 255
fi
printf -v cmd ' %q' "$@"
exec ssh -F /dev/null -T -o BatchMode=yes -o ClearAllForwardings=yes \
  -o IdentityAgent=none -o IdentitiesOnly=yes -i "$state/keys/client" \
  -o StrictHostKeyChecking=yes -o GlobalKnownHostsFile=/dev/null \
  -o UserKnownHostsFile="$state/$peer/known" -o UpdateHostKeys=no \
  -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=2 \
  -o "ProxyCommand=$socat STDIO UNIX-CONNECT:/run/tower-ssh-to-$peer.sock" \
  "agent@$peer" "cd /home/agent/work && exec$cmd"
