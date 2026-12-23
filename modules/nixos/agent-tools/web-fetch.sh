# web-fetch: get a page past bot walls, cheapest way first.
# 1. curl with browser headers; 2. curl-impersonate (Chrome's TLS
# fingerprint); 3. real Chromium driven by nodriver in a virtual display,
# which waits out JavaScript challenges such as Cloudflare's.
usage() {
  echo "usage: web-fetch [--html | --feed | -o FILE] URL" >&2
  echo "  default: the page's main text as markdown; --html: the raw HTML;" >&2
  echo "  --feed: an RSS or Atom feed's entries, or the feed a page links to;" >&2
  echo "  -o FILE: the raw body to FILE (PDFs and other files)" >&2
  exit 2
}
mode="text" out=""
while [ $# -gt 1 ]; do
  case $1 in
  --html) mode="html" ;;
  --feed) mode="feed" ;;
  -o)
    out=$2
    mode="file"
    shift
    ;;
  *) usage ;;
  esac
  shift
done
[ $# -eq 1 ] || usage
# a lone flag (--help, -h, or --feed with no URL) isn't a URL
case $1 in -*) usage ;; esac
url=$1
body=$(mktemp) status=$(mktemp)
trap 'rm -f "$body" "$status"' EXIT
ua='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36'

# a wall: an error status, or a challenge page served with 200 whose title
# starts with a challenge phrase (keep them in step with browser-fetch.py's CHALLENGE)
blocked() {
  case $1 in 2??) ;; *) return 0 ;; esac
  grep -qiE '<title[^>]*>[[:space:]]*(just a moment|attention required|access denied|please wait|verifying( you|\.\.\.|…)|are you a robot|temporarily unavailable|prove your humanity|making sure you.{0,8}not a bot|client challenge|checking your browser|checking if the site)' "$body"
}
# the site's own origin as Referer: some serve PDFs only to their own pages
origin=$(printf '%s' "$url" | grep -oE '^https?://[^/?#]+' || true)

# Fimfiction's "View Mature": see browser-fetch.py
site_cookie=()
case $origin in https://www.fimfiction.net | https://fimfiction.net) site_cookie=(-b view_mature=true) ;; esac

# prints "STATUS TYPE"; 000 when the transfer failed, even after a good status
fetch() {
  local meta
  if meta=$("$@" -sL --compressed --max-time 30 -o "$body" ${origin:+-e "$origin/"} "${site_cookie[@]}" \
    -w '%{http_code} %{content_type}' "$url"); then
    printf '%s\n' "$meta"
  else
    echo 000
  fi
}
read -r code type < <(fetch curl -A "$ua" \
  -H 'Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' \
  -H 'Accept-Language: en-US,en;q=0.9')
# -o of a file (by the URL's extension) that came back as markup: a wall,
# such as an untitled JavaScript challenge, not the file. None of these
# formats starts with "<", so the body's first non-blank byte decides.
page_for_file() {
  [ "$mode" = file ] || return 1
  local path=${url#*://}
  path=${path%%[?#]*}
  [[ $path == */* ]] || return 1
  path=${path#*/}
  case ${path,,} in
  *.pdf | *.epub | *.jpg | *.jpeg | *.png | *.gif | *.webp | *.zip | *.mp3 | *.mp4) ;;
  *) return 1 ;;
  esac
  # skip a UTF-8 byte-order mark and any run of blanks before the first byte
  [[ $(head -c 65536 "$body" | LC_ALL=C sed '1s/^\xef\xbb\xbf//' | LC_ALL=C tr -d ' \t\r\n' | head -c 1 | od -An -tx1) == *3c* ]]
}
tier=curl
if blocked "$code" || page_for_file; then
  read -r code type < <(fetch curl_chrome150)
  tier=curl-impersonate
fi
# a PDF, JSON or plain-text answer is the thing itself, not a page to render
is_page() {
  case ${type:-} in '' | *html* | *xml*) return 0 ;; esac
  return 1
}
# a page that builds itself in JavaScript arrives untitled or near-empty
shell_only() {
  [ "$mode" = file ] || [ "$mode" = feed ] && return 1
  is_page || return 1
  ! grep -qiE '<title>[^<]+' "$body" && return 0
  [ "$(extract-text "$url" < "$body" | wc -c)" -lt 300 ]
}
if blocked "$code" || shell_only || page_for_file; then
  # feeds stay on the curl tiers: Chromium shows XML as a page of its own
  case $mode in feed)
    echo "web-fetch: blocked ($code) at $tier" >&2
    exit 1
    ;;
  esac
  code=200
  # backstop for the browser's own limits: 180s for the lock, 245s of visits
  # at a desktop's size, not xvfb-run's default 640x480; browser-fetch's
  # own exit status, since xvfb-run's can fail in its cleanup after a good page
  # shellcheck disable=SC2016 # expanded by the inner sh
  timeout --kill-after=10 440 xvfb-run -a -s '-screen 0 1920x1080x24' \
    sh -c 'browser-fetch "$1" "$3"; echo $? > "$2"' sh "$url" "$status" \
    "$([ "$mode" = file ] && echo file)" > "$body" || true
  [ "$(cat "$status")" = 0 ] || code=000
  type=text/html
  tier=browser
fi
if blocked "$code" || page_for_file; then
  echo "web-fetch: blocked or failed after every tier (last: $tier, $code)" >&2
  exit 1
fi
echo "web-fetch: $tier" >&2
case $mode in
file) cp "$body" "$out" ;;
html) cat "$body" ;;
text)
  if is_page; then
    extract-text "$url" < "$body"
  else
    # by content: some hosts label PDFs application/octet-stream
    if [ "$(head -c4 "$body")" = %PDF ]; then
      pdftotext -layout "$body" -
    else
      cat "$body"
    fi
  fi
  ;;
feed)
  # a page rather than a feed: follow the feed it links to, once
  if entries=$(read-feed "$url" < "$body"); then
    printf '%s\n' "$entries"
  elif [ $? -eq 3 ] && [ -z "${WEB_FETCH_FOLLOWED:-}" ]; then
    echo "web-fetch: following $entries" >&2
    WEB_FETCH_FOLLOWED=1 exec "$0" --feed "$entries"
  else
    exit 1
  fi
  ;;
esac
