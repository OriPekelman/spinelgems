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

For a private preview, keep this forward open in a separate terminal.

```sh
my forward ORG/spinelgems/main spinelgems:8080 --bind 127.0.0.1 --port 24799
```

From the deployed checkout, build a reference catalog with Ruby and
the SQLite CLI. Check the survey count, revision, rake version, search,
escaping and static assets before attaching any domain.

```sh
mkdir -p tmp
ruby exe/spinel-compat build-db --out tmp/preview-reference.db
bin/check-preview.sh http://127.0.0.1:24799 tmp/preview-reference.db
```

Repeat the check against the HTTPS origin to cover routing and TLS.
The forward reaches the application directly.

Keep the old origin available through cutover. Verify TLS for the apex
and www, the www redirect to the apex, and the same checks through
the public hostname. Record the previous DNS targets before switching
so they can be restored if any check fails.
