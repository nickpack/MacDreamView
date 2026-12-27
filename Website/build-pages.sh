#!/bin/bash
# Builds the documentation site in .build/pages: static guides from the repository's
# Markdown, and a DocC reference for each library.
set -euo pipefail

work="$(mktemp -d "${TMPDIR:-/tmp}/macdreamview-pages.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
base_path="${DOCS_BASE_PATH:-}"
base_path="${base_path%/}"
site="$work/site"
mkdir -p "$site/api"

# Build the guides first, since a broken link is quicker to find than a Swift error.
python3 Website/site.py "$site" --base-path "$base_path"
# Trim the transparent margin so the icon fills its space in the header.
sips -c 980 980 Packaging/Branding/MacDreamView.png --out "$site/icon.png" > /dev/null
sips -Z 256 "$site/icon.png" > /dev/null

if ! "$SWIFT" package "$@" dump-symbol-graph --minimum-access-level public --skip-synthesized-members > "$work/symbols.log" 2>&1; then
    cat "$work/symbols.log" >&2
    exit 1
fi
cat "$work/symbols.log"
graphs="$(sed -n 's/^Files written to //p' "$work/symbols.log")"

# DocC expects one primary module per archive. Include that module's extension graphs.
for module in GoveeKit CaptureKit ColourEngine SyncEngine; do
    catalog="$work/$module.docc"
    mkdir "$catalog"
    cp "Website/API/$module.md" Website/API/theme-settings.json "$catalog/"
    sed "s~{{base}}~$base_path~g" Website/API/header.html > "$catalog/header.html"
    cp "$graphs/$module.symbols.json" "$catalog/"
    for graph in "$graphs"/"$module"@*.symbols.json; do
        if [[ -f "$graph" ]]; then cp "$graph" "$catalog/"; fi
    done
    xcrun docc convert "$catalog" --experimental-enable-custom-templates \
        --fallback-display-name "$module" --fallback-bundle-identifier "org.macdreamview.$module" \
        --hosting-base-path "$base_path/api/$module" --output-path "$site/api/$module"
done

# Replace the generated tree only after every section has built.
mkdir -p .build
rm -rf .build/pages
mv "$site" .build/pages
printf '%s\n' "$PWD/.build/pages"
