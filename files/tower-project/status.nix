# One fixed query over a local socket. Callers neither send arguments to the
# API nor get the API key. A clean queue is not proof of a particular file.
{
  server,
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
    connections=$(api system/connections)
    db=$(api 'db/status?folder=fleet-status')
    errors=$(api 'folder/errors?folder=fleet-status')
    # The configured devices include sleeping PCs. Select only names set
    # by our config and query their IDs, independent of connection order.
    peers='{}'
    names=(${if server then "torrent thinkpad" else "homelab"})
    for name in "''${names[@]}"; do
      id=$(xmllint --xpath "string(configuration/device[@name='$name']/@id)" config.xml)
      [[ -n $id ]] || continue
      completion=null
      if jq -e --arg id "$id" '.connections[$id].connected' <<< "$connections" >/dev/null; then
        completion=$(api "db/completion?folder=fleet-status&device=$id")
      fi
      peers=$(jq -c --arg name "$name" --argjson result "$completion" '.[$name] = $result' <<< "$peers")
    done
    printf '%s\n' "$db" "$errors" "$peers" | jq -ces --rawfile skipped skipped '
      if length != 3 then error("incomplete response") else . end |
      .[0] as $db | .[1].errors as $errors | .[2] as $peers |
      def verdict:
        if $db.errors != 0 or ($errors | length) > 0 or ($db.error // "") != "" then "file errors"
        elif . == null then "disconnected"
        elif $db.state != "idle" or $db.needTotalItems != 0 or .completion != 100
          or .needBytes != 0 or .needItems != 0 or .needDeletes != 0 then "pending"
        else "caught up" end;
      ($peers | map_values({status: verdict} + (if . then
        {completion, needBytes, needItems, needDeletes} else {} end))) as $active |
      (reduce ($skipped | split("\n")[] | select(length > 0)) as $name
        ($active; .[$name] = {status: "address changed"})) as $reports |
      {status: (if ($reports | length) == 0 then "unknown"
                else ([$reports[].status | select(. != "caught up")][0] // "caught up") end),
       local: ($db | {state, error, localFiles, needTotalItems}),
       peers: $reports, errors: $errors}'
  '';
}
