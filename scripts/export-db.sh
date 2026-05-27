#!/usr/bin/env bash
# export-db.sh
# Usage: ./export-db.sh <site-slug> <output-path>
# Export the site's database via DDEV into the given path.

set -euo pipefail

SITE_SLUG="${1:-}"
OUTPUT_PATH="${2:-}"

if [[ -z "$SITE_SLUG" || -z "$OUTPUT_PATH" ]]; then
  echo "Usage: $0 <site-slug> <output-path>" >&2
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

if [[ ! -d "$SITE_DIR" ]]; then
  echo "❌  Site directory not found for '$SITE_SLUG'" >&2
  exit 1
fi

if [[ ! -f "$SITE_DIR/.ddev/config.yaml" ]]; then
  echo "❌  DDEV not set up for '$SITE_SLUG'" >&2
  exit 1
fi

echo "🗄️  Exporting DB for: $SITE_SLUG"

# Ensure directory for output exists
mkdir -p "$(dirname "$OUTPUT_PATH")"

(cd "$SITE_DIR" && ddev export-db --file="$OUTPUT_PATH" --gzip=false)

echo "✅  DB export complete: $OUTPUT_PATH"

