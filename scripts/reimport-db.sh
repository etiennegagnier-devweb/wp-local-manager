#!/usr/bin/env bash
# reimport-db.sh
# Usage: ./reimport-db.sh <site-slug>
# Force reimport db.sql into DDEV and re-run search-replace.

set -euo pipefail

SITE_SLUG="${1:-}"

if [[ -z "$SITE_SLUG" ]]; then
  echo "Usage: $0 <site-slug>"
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
DB_FILE="$SITE_DIR/db.sql"

get_field() {
  jq -r ".[] | select(.slug == \"$SITE_SLUG\") | $1" "$SITES_FILE"
}

DOMAIN=$(get_field '.domain')
TABLE_PREFIX_CONFIGURED=$(get_field '.table_prefix // empty')

if [[ ! -f "$DB_FILE" ]]; then
  echo "❌  No db.sql found for '$SITE_SLUG'"
  echo "    Run: ./scripts/sync-site.sh $SITE_SLUG --db"
  exit 1
fi

echo "🗄️  Reimporting DB for: $SITE_SLUG"

(cd "$SITE_DIR" && ddev import-db --file="$DB_FILE")

ensure_table_prefix() {
  local desired_prefix="$1"
  local wp_config="$SITE_DIR/wp-config.php"
  local wp_config_ddev="$SITE_DIR/wp-config-ddev.php"

  if [[ ! -f "$wp_config" ]]; then
    echo "    ⚠️  wp-config.php not found — cannot set table prefix"
    return 0
  fi

  # Ensure DDEV overrides are actually loaded (many stock wp-config.php files don't include wp-config-ddev.php).
  if ! grep -q "wp-config-ddev.php" "$wp_config" 2>/dev/null; then
    if grep -qE "require_once[[:space:]]+ABSPATH[[:space:]]*\\.[[:space:]]*'wp-settings\\.php'" "$wp_config"; then
      sed -i -E "/require_once[[:space:]]+ABSPATH[[:space:]]*\\.[[:space:]]*'wp-settings\\.php'/i\\\n// Load DDEV overrides (WP_HOME/WP_SITEURL, DB host, etc.) when running inside DDEV.\\\nif ( getenv( 'IS_DDEV_PROJECT' ) === 'true' && file_exists( __DIR__ . '/wp-config-ddev.php' ) ) {\\\n\\trequire_once __DIR__ . '/wp-config-ddev.php';\\\n}\\\n" "$wp_config"
    fi
  fi

  if [[ -z "$desired_prefix" ]]; then
    local options_table
    options_table="$(cd "$SITE_DIR" && ddev mysql -N -e "SHOW TABLES LIKE '%\\_options';" 2>/dev/null | head -n 1 | tr -d '\r' || true)"
    if [[ -n "$options_table" && "$options_table" == *"options" ]]; then
      desired_prefix="${options_table%options}"
    fi
  fi

  if [[ -z "$desired_prefix" ]]; then
    echo "    ⚠️  Could not determine table prefix; leaving wp-config.php unchanged"
    return 0
  fi

  if grep -qE '^[[:space:]]*\$table_prefix[[:space:]]*=' "$wp_config"; then
    sed -i -E "s|^[[:space:]]*\\\$table_prefix[[:space:]]*=.*|\\\$table_prefix = '${desired_prefix}';|" "$wp_config"
  else
    printf "\n\$table_prefix = '%s';\n" "$desired_prefix" >> "$wp_config"
  fi

  # DDEV may set a default prefix in wp-config-ddev.php if it runs before wp-config.php is parsed.
  # Keep it in sync so WP-CLI always sees the correct tables.
  if [[ -f "$wp_config_ddev" ]]; then
    if grep -qE '^[[:space:]]*\$table_prefix[[:space:]]*=' "$wp_config_ddev"; then
      sed -i -E "s|^[[:space:]]*\\\$table_prefix[[:space:]]*=.*|\\\$table_prefix = '${desired_prefix}';|" "$wp_config_ddev"
    fi
  fi

  echo "    🔧 Using table prefix: $desired_prefix"
}

ensure_table_prefix "$TABLE_PREFIX_CONFIGURED"

echo "🔍  Search-replace URLs..."
(cd "$SITE_DIR" && ddev exec wp search-replace \
  "https://$DOMAIN" "https://$SITE_SLUG.ddev.site" \
  --all-tables --allow-root --quiet --skip-plugins --skip-themes)
(cd "$SITE_DIR" && ddev exec wp search-replace \
  "http://$DOMAIN" "https://$SITE_SLUG.ddev.site" \
  --all-tables --allow-root --quiet --skip-plugins --skip-themes)

# Update db_imported timestamp
TMP=$(mktemp)
jq --arg slug "$SITE_SLUG" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  'map(if .slug == $slug then .db_imported = $ts else . end)' \
  "$SITES_FILE" > "$TMP" && cat "$TMP" > "$SITES_FILE" && rm "$TMP"

echo ""
echo "✅  DB reimported: $SITE_SLUG"
echo "    🌐 https://$SITE_SLUG.ddev.site"