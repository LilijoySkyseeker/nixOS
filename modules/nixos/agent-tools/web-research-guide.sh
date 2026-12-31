# Only the ordinary account on Torrent consumes local methods.
repo=/home/agent/work/repos/tower-methods
ref=refs/heads/main
changed=false
if [[ $# == 1 && $1 == --stock ]]; then
  exec cat "$stock"
elif [[ $# == 1 && $1 == --if-changed ]]; then
  changed=true
elif [[ $# == 2 && $1 == --preview && $2 =~ ^[0-9a-f]{40}$ ]]; then
  ref=$2
elif (( $# )); then
  echo 'usage: web-research-guide [--stock | --if-changed | --preview COMMIT]' >&2
  exit 2
fi

fallback() {
  echo "web-research-guide: $1" >&2
  [[ $ref == refs/heads/main ]] || exit 1
  echo 'Using stock methods.' >&2
  if "$changed"; then exit 0; fi
  exec cat "$stock"
}

# The owner's opt-in is outside the replicated home. A rebuilt /nix starts off.
[[ $(id -un) == agent && -f /nix/var/tower-research-allowed ]] || fallback "local methods disabled"
[[ -d $repo/.git && ! -L $repo && ! -L $repo/.git ]] || fallback "no local repository"
[[ $ref != refs/heads/main || -f $repo/.git/tower-enabled ]] || fallback "local methods paused"

# Ignore the caller's Git environment, working tree, replacement refs and remotes.
read_git() {
  env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    git --no-lazy-fetch --no-replace-objects --git-dir="$repo/.git" "$@"
}

rev=$(read_git rev-parse --verify --quiet "$ref^{commit}") || fallback "missing revision"
[[ $ref == refs/heads/main || $ref == "$rev" ]] || fallback "expected a commit"
# A restored checkout or a fleet correction must not silently mask new stock.
base=$(read_git hash-object --no-filters "$stock") || fallback "unreadable stock"
[[ $(read_git rev-parse --verify --quiet "$rev:stock.md") == "$base" ]] || fallback "update the local stock baseline"
entry=$(read_git ls-tree --format='%(objectmode) %(objectname)' "$rev" -- web-research.md) || fallback "missing tree"
[[ $entry == "100644 "* ]] || fallback "expected a regular web-research.md"
blob=${entry#* }
if "$changed" && [[ $blob == "$base" ]]; then
  echo "web-research-guide: $rev matches stock" >&2
  exit 0
fi
size=$(read_git cat-file -s "$blob") || fallback "missing guide"
(( size > 0 && size <= 32768 )) || fallback "expected 1–32768 bytes"
# Preserve trailing newlines and reject NULs stripped by Bash.
export LC_ALL=C
body=$(read_git cat-file blob "$blob" && printf .) || fallback "unreadable guide"
body=${body%.}
(( ${#body} == size )) || fallback "binary guide"
[[ $body =~ [^[:space:]] ]] || fallback "empty guide"
echo "web-research-guide: $rev" >&2
printf '%s' "$body"
