#!/usr/bin/env bash
# Serves this checkout, a worktree or the main one, as the one dev server: port 4025, on
# the dev database every checkout shares (sarduty_dev), with watchers and live reload. Stop any other server
# on 4025 first.
#
#   tools/dev-server.sh            # in the foreground
#   tools/dev-server.sh --detach   # in the background, log in tmp/dev-server.log
#
# It prints the URL to open, https://sd.dev.gshaw.ca, which Caddy forwards to 4025 for the
# Mac and the phone. DEV_URL_HOST in .mise.local.toml overrides the host in that URL, QR
# codes, and emailed links.
set -euo pipefail
cd "$(dirname "$0")/.."

# awk reads every line: exiting early closes the pipe, and git's SIGPIPE fails the script.
main=$(git worktree list --porcelain | awk '/^worktree / && !found {print $2; found = 1}')
export DEV_DB=${DEV_DB:-sarduty_dev}
[ -e .mise.local.toml ] || cp "$main/.mise.local.toml" .
[ -d priv/static/assets ] || mise exec -- mix assets.setup

if lsof -nP -iTCP:4025 -sTCP:LISTEN >/dev/null; then
  echo "Something already serves 4025. Stop it first." >&2
  exit 1
fi

serve=(mise exec -- mix run --no-halt --no-start -e '
  repo = Application.get_env(:sarduty, App.Repo)
  Application.put_env(:sarduty, App.Repo, Keyword.put(repo, :database, System.fetch_env!("DEV_DB")))

  if host = System.get_env("DEV_URL_HOST") do
    endpoint = Application.get_env(:sarduty, Web.Endpoint)
    url = [host: host, scheme: "https", port: 443]
    Application.put_env(:sarduty, Web.Endpoint, Keyword.put(endpoint, :url, url))
  end

  Application.put_env(:phoenix, :serve_endpoints, true)
  {:ok, _} = Application.ensure_all_started(:sarduty)
')

host=$(mise exec -- printenv DEV_URL_HOST || true)
url=https://${host:-sd.dev.gshaw.ca}

if [ "${1:-}" = "--detach" ]; then
  mkdir -p tmp
  nohup "${serve[@]}" > tmp/dev-server.log 2>&1 < /dev/null &
  echo "Serving $url on 4025, pid $!, log tmp/dev-server.log"
else
  echo "Serving $url on 4025"
  exec "${serve[@]}"
fi
