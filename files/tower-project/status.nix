# One fixed query over a local socket. Callers neither send arguments to the
# API nor get the API key. A clean queue is not proof of a particular file.
{
  writeShellApplication,
  coreutils,
  libxml2,
  curl,
  jq,
}:
writeShellApplication {
  name = "tower-sync-status";
  runtimeInputs = [
    coreutils
    libxml2
    curl
    jq
  ];
  text = ''
    exec </dev/null
    trap 'echo "{\"status\":\"unknown\"}"; exit 0' ERR
    read -r available total < <(stat -f -c '%a %b' /tower)
    if (( available * 100 <= total )); then echo '{"status":"low space"}'; exit 0; fi
    if [[ ! -S api.sock ]]; then echo '{"status":"sync inactive"}'; exit 0; fi
    key=$(xmllint --xpath 'string(configuration/gui/apikey)' config.xml)
    api() {
      printf 'X-API-Key: %s\n' "$key" |
        curl -q -fsS --max-time 5 --unix-socket api.sock -H @- "http://localhost/rest/$1"
    }
    peer=$(api system/connections | jq -c '.connections | to_entries | .[0]')
    {
      printf '%s\n' "$peer"
      if jq -e '.value.connected' <<< "$peer" >/dev/null; then
        id=$(jq -r '.key' <<< "$peer")
        api "db/completion?folder=fleet-status&device=$id"
      else
        echo null
      fi
      api 'db/status?folder=fleet-status'
      api 'folder/errors?folder=fleet-status'
    } | jq -es '
      if length != 4 then error("incomplete response") else . end |
      .[0].value.connected as $connected | .[1] as $peer | .[2] as $db | .[3].errors as $errors |
      {status: (
        if $db.errors != 0 or ($errors | length) > 0 or ($db.error // "") != "" then "file errors"
        elif $connected != true then "disconnected"
        elif $db.state != "idle" or $db.needTotalItems != 0 or $peer.completion != 100
          or $peer.needBytes != 0 or $peer.needItems != 0 or $peer.needDeletes != 0 then "pending"
        else "caught up" end),
       connected: $connected, local: ($db | {state, error, localFiles, needTotalItems}),
       peer: (if $peer then $peer | {completion, needBytes, needItems, needDeletes} else null end),
       errors: $errors}'
  '';
}
