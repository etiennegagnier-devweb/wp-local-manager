#!/usr/bin/env bash
# uploads-proxy.sh
# Usage: ./uploads-proxy.sh <site-slug> [--restart]
# Applies or removes the on-demand uploads proxy for a site, based on the
# site's proxy_uploads flag in sites.json. Idempotent — safe to re-run.

set -euo pipefail

SITE_SLUG="${1:-}"
RESTART=false

for arg in "${@:2}"; do
  case $arg in
    --restart) RESTART=true ;;
  esac
done

if [[ -z "$SITE_SLUG" ]]; then
  echo "Usage: $0 <site-slug> [--restart]"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
source "$ROOT_DIR/.env"

# -------------------------------------------------------
# Resolve which sites file contains this slug
# Supports SITES_FILES (multi-workspace) and SITES_FILE (single)
# -------------------------------------------------------
resolve_sites_file() {
  local slug="$1"
  # Multi-workspace: SITES_FILES is comma-separated list
  if [[ -n "${SITES_FILES:-}" ]]; then
    IFS=',' read -ra FILES <<< "$SITES_FILES"
    for f in "${FILES[@]}"; do
      f="${f// /}"  # trim spaces
      if [[ -f "$f" ]] && jq -e ".[] | select(.slug == \"$slug\")" "$f" > /dev/null 2>&1; then
        echo "$f"
        return 0
      fi
    done
  fi
  # Single workspace: SITES_FILE or default
  local default="${SITES_FILE:-$ROOT_DIR/sites.json}"
  echo "$default"
}

SITES_FILE="$(resolve_sites_file "$SITE_SLUG")"
SITE_DIR="$SITES_PATH/$SITE_SLUG"

get_field() {
  jq -r ".[] | select(.slug == \"$SITE_SLUG\") | $1" "$SITES_FILE"
}

DOMAIN=$(get_field '.domain')
PROXY_UPLOADS=$(get_field '.proxy_uploads // false')

if [[ -z "$DOMAIN" ]]; then
  echo "❌  Site '$SITE_SLUG' not found in sites.json"
  exit 1
fi

# DDEV includes .ddev/nginx/*.conf inside the generated server {} block.
CONF_DIR="$SITE_DIR/.ddev/nginx"
CONF_FILE="$CONF_DIR/uploads-proxy.conf"

# -------------------------------------------------------
# Clean up artifacts from earlier versions of this feature
# -------------------------------------------------------
rm -f "$SITE_DIR/wp-config.ddev.php"      # never loaded — DDEV includes wp-config-ddev.php
rm -f "$SITE_DIR/.ddev/nginx-site.conf"   # not a path DDEV reads

if [[ "$PROXY_UPLOADS" != "true" ]]; then
  if [[ -f "$CONF_FILE" ]]; then
    rm -f "$CONF_FILE"
    echo "    🌐 Proxy uploads disabled — removed nginx config"
  fi
else
  echo "    🌐 Proxy uploads enabled — writing nginx config..."
  mkdir -p "$CONF_DIR"

  cat > "$CONF_FILE" << NGINXEOF
# Managed by wp-local-manager (proxy_uploads) — do not edit by hand.
# Serves wp-content/uploads from disk when the file is present, otherwise
# proxies to production, so the media library never has to be downloaded.
#
# The '^~' modifier makes nginx stop after this prefix match and skip the
# regex locations in DDEV's generated nginx-site.conf — its static-image
# block would otherwise match first and 404 the request through index.php.
location ^~ /wp-content/uploads/ {
    # That same generated config denies PHP under uploads with a regex
    # location, which '^~' bypasses — so re-assert the rule here.
    location ~* \.php\$ { deny all; }

    expires max;
    log_not_found off;
    try_files \$uri @prod_uploads;
}

location @prod_uploads {
    proxy_pass https://$DOMAIN;
    # Explicit Host + SNI: shared hosts serve the wrong vhost without them.
    proxy_set_header Host $DOMAIN;
    proxy_ssl_server_name on;
    proxy_hide_header Set-Cookie;
}
NGINXEOF

  echo "    ✅ Uploads proxy → https://$DOMAIN"
fi

# -------------------------------------------------------
# Restart DDEV so nginx picks up the change (only if running)
# -------------------------------------------------------
if [[ "$RESTART" == "true" ]] && [[ -f "$SITE_DIR/.ddev/config.yaml" ]]; then
  STATUS=$(cd "$SITE_DIR" && ddev describe -j 2>/dev/null | jq -r '.raw.status // empty' || true)
  if [[ "$STATUS" == "running" ]]; then
    echo "    🔄 Restarting DDEV to apply nginx config..."
    (cd "$SITE_DIR" && ddev restart -y >/dev/null)
    echo "    ✅ DDEV restarted"
  fi
fi
