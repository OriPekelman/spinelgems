#!/bin/sh
# Compare a running Tep site to a catalog built from the intended checkout.
set -eu
origin=${1:?usage: check-preview.sh ORIGIN LOCAL_CATALOG_DB}
db=${2:?expected a local catalog built with spinel-compat build-db}
test -s "$db" || { echo "Missing catalog: $db" >&2; exit 1; }

count=$(sqlite3 -readonly "$db" 'SELECT count(*) FROM catalog')
rev=$(sqlite3 -readonly "$db" "SELECT value FROM catalog_meta WHERE key='rev'")
version=$(sqlite3 -readonly "$db" "SELECT version FROM catalog WHERE gem='rake'")
test -n "$rev" && test -n "$version" || { echo 'Incomplete reference catalog' >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -f "$tmp/page"; rmdir "$tmp"' EXIT
check() {
  path=$1
  shift
  status=$(curl -sS --max-time 30 -o "$tmp/page" -w '%{http_code}' "${origin%/}$path")
  if [ "$status" != 200 ]; then
    echo "$path returned HTTP $status" >&2
    exit 1
  fi
  # A UTF-8 length undercount can truncate a 200 response after its title.
  case "$path" in
    /assets/style.css) ;;
    *) set -- "$@" "</html>" ;;
  esac
  for expected do
    if ! grep -Fq -- "$expected" "$tmp/page"; then
      echo "$path missing $expected" >&2
      exit 1
    fi
  done
  echo "OK $path"
}
check / "<b>$count</b><span>gems surveyed" "<code>$rev</code>"
check '/catalog?q=rake' '/gem?name=rake"'
check '/gem?name=rake' "<h1>rake <span class=muted>$version</span>"
check '/gem?name=%3Cmissing%3E' '&lt;missing&gt;'
check /assets/style.css ':root {'
check /history.html '<h1>How the catalog has changed</h1>'
check /load-bearing.html '<h1>Load-bearing gems</h1>'
