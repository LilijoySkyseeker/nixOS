# Runs as agent inside agent-task. Its working directory holds the VM's disks.
[[ $(id -un) == agent && -c /dev/kvm ]] || {
  echo 'This task needs KVM access as agent.' >&2; exit 1
}
restrict=on
if [[ ${1:-} == --agent-network ]]; then restrict=off; fi
umask 077
rt=$(mktemp -d /dev/shm/agentvm.XXXXXXXX)
trap 'rm -f -- ssh_config power.sock; rm -rf -- "$rt"' EXIT
trap 'exit 143' TERM
ssh-keygen -q -t ed25519 -N '' -C workshop -f "$rt/client"
cat >ssh_config.new <<CONFIG
Host workshop.invalid
    User root
    IdentityAgent none
    IdentitiesOnly yes
    IdentityFile $rt/client
    BatchMode yes
    ClearAllForwardings yes
    StrictHostKeyChecking accept-new
    UserKnownHostsFile $rt/known_hosts
    GlobalKnownHostsFile /dev/null
    ProxyCommand nc -U $rt/ssh.sock
    ConnectTimeout 4
CONFIG
mv -Tf ssh_config.new ssh_config
# Only a public key enters the VM. The power socket stays in the private
# host state directory. Bound serial output even if a guest floods it.
qemu-system-x86_64 -nodefaults -no-user-config -display none -monitor none \
  -qmp unix:power.sock,server=on,wait=off -serial stdio \
  -machine q35,accel=kvm -cpu host,vmx=off,svm=off -m 768 -smp 1 -no-reboot \
  -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
  -device virtio-rng-pci -fw_cfg "name=opt/workshop,file=$rt/client.pub" \
  -drive file=os/root.qcow2,format=qcow2,if=virtio,werror=report,discard=unmap \
  -drive file=data.raw,format=raw,if=virtio,werror=report,discard=unmap \
  -netdev "user,id=net0,ipv6=off,restrict=$restrict,hostfwd=unix:$rt/ssh.sock-:22" \
  -device virtio-net-pci,netdev=net0 \
  > >(head -c 131072 >boot.log; cat >/dev/null) &
wait "$!"
