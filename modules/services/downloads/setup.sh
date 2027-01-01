set -euo pipefail
umask 077
cd /var/lib/downloads-config
if (( EUID != 0 )); then echo "Run as root on Homelab" >&2; exit 1; fi

case "${1:-install}" in
  install)
    if [[ -t 0 ]]; then echo "Pass the Mullvad WireGuard configuration on stdin" >&2; exit 1; fi
    tmp=$(mktemp ./profile.XXXXXX)
    trap 'rm -f "$tmp"' EXIT
    age -R /etc/ssh/ssh_host_ed25519_key.pub > "$tmp"
    age -d -i /etc/ssh/ssh_host_ed25519_key "$tmp" | python3 -I "$NETWORK" check
    mv -fT "$tmp" mullvad.age
    ;;
  password) ;;
  *) echo 'Usage: downloads-setup < mullvad.conf  or  downloads-setup password' >&2; exit 1 ;;
esac
if [[ ! -s password.sha256 || ${1:-} == password ]]; then
    password=$(python3 -I -c 'import secrets; print(secrets.token_urlsafe(24))')
    printf '%s' "$password" | sha256sum | cut -d' ' -f1 > password.new
    mv -fT password.new password.sha256
    printf 'Save in your password manager. User: downloads  Password: %s\n' "$password"
fi
systemctl restart downloads-net.service downloads.service downloads-serve.service
