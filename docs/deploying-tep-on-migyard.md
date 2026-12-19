# SpinelGems on Migyard

Deploy the repository root with `migyard.yaml`. The app serves HTTP on
port 8080. The catalog is generated from the committed survey at build
time. It needs no writable volume, separate database, or production data
import. A new survey requires a new build.

## Build

Use a native ARM64 builder for the cold build. On an emulated ARM64
builder the Ruby bootstrap exhausted the 30-minute step deadline. If
`my env why` reports `build.deadline` during that step, check the build
placement before retrying.

The first three steps have no source inputs. Migyard can reuse the
installed packages, Spinel compiler and Tep helper across site changes.
Update the two Git revisions together. The helper links against Spinel's
runtime, so an unmatched pair can compile individually and fail at link
time. Only the bootstrap compiler skips optimization to keep cold builds
short. The site binary uses Spinel's usual compiler settings.

The last step builds the static pages and SQLite catalog under CRuby,
then compiles `app/serve.rb`. The build must produce an executable
`serve_bin`. The start command always runs it, so a failed native build
cannot silently switch the site to a different server.

## Preview and cutover

Deploy the committed branch into a new project in the intended
organization. Replace ORG with the organization name.

```sh
my deploy --project ORG/spinelgems --env main
```

Check the preview URL before attaching any domain. Compare the survey
count and revision on the homepage with the committed survey, then
check a search, a detail page, an escaped missing name and static files.

```sh
set -eu
: "${PREVIEW_URL:?Set PREVIEW_URL to the preview origin without a trailing slash}"
check() {
  page=$(curl -fsS --max-time 30 "$PREVIEW_URL$1")
  printf '%s\n' "$page" | grep -F "$2" >/dev/null
}
check / 'gems surveyed'
check '/catalog?q=rake' '/gem?name=rake"'
check '/gem?name=rake' '<h1>rake '
check '/gem?name=%3Cmissing%3E' '&lt;missing&gt;'
check /assets/style.css '{'
check /history.html '<html'
check /load-bearing.html '<html'
```

Keep the old origin available through cutover. Verify TLS for the apex
and www, the www redirect to the apex, and the same checks through
the public hostname. Record the previous DNS targets before switching
so they can be restored if any check fails.
