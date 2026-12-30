# Runs with the task's ordinary permissions. On host shutdown, give a VM
# time to flush its disks even when guest SSH is broken.
[[ ${1:-} =~ ^vm-([a-z][a-z0-9-]{0,30})$ && -n ${MAINPID:-} ]] || exit 0
socket=/home/agent/.local/state/agent-vm/${BASH_REMATCH[1]}/power.sock
[[ -S $socket ]] || exit 0
printf '%s\n' '{"execute":"qmp_capabilities"}' '{"execute":"system_powerdown"}' |
  timeout 2s socat -t 0.2 - "UNIX-CONNECT:$socket" >/dev/null || exit 0
for _ in {1..50}; do
  kill -0 "$MAINPID" 2>/dev/null || exit 0
  sleep 0.2
done
echo 'Guest did not power off in time. Terminating the task.' >&2
