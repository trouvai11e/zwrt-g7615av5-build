#!/usr/bin/env bash
# Run after defconfig, against a clean ZWRT checkout with the project overlay.
set -euo pipefail
root=${1:-zwrt}
files=$root/files
prism=$files/etc/prism
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$prism"/{core,ui,geodata} "$files/usr/bin" "$files/usr/share/naive-backup"

api() {
    local headers=()
    if [[ -n ${GITHUB_TOKEN:-} ]]; then
        headers=(-H "Authorization: Bearer $GITHUB_TOKEN")
    fi
    curl -fsSL --retry 3 "${headers[@]}" "https://api.github.com/repos/$1"
}

# Require an unambiguous asset and a trusted digest. Older sing-box releases
# may only publish checksums in an accompanying SHA256SUMS file.
fetch_release() {
    local repo=$1 pattern=$2 output=$3 key=$4 release tag name url hash sums
    release=$(api "$repo/releases/latest")
    tag=$(jq -er '.tag_name' <<<"$release")
    name=${pattern/VERSION/$tag}
    name=${name/SEMVER/${tag#v}}
    read -r url hash < <(jq -er --arg name "$name" '
        [.assets[] | select(.name == $name)] | select(length == 1) |
        .[0] | [.browser_download_url, (.digest // "none")] | @tsv' <<<"$release")
    hash=${hash#sha256:}
    if [[ $hash == none && $key == singbox ]]; then
        sums=$(jq -er '.assets[] | select(.name | test("^sha256sums(\\.txt)?$"; "i")) | .browser_download_url' <<<"$release")
        curl -fsSL --retry 3 "$sums" -o "$tmp/checksums"
        hash=$(awk -v f="$name" '{sub(/^\*/, "", $2); sub(/^\.\//, "", $2); if ($2 == f) {print tolower($1); exit}}' "$tmp/checksums")
    fi
    [[ $hash =~ ^[0-9a-f]{64}$ ]] || { echo "Invalid SHA-256 for $name" >&2; exit 1; }
    echo "Downloading $repo $tag ($name)"
    curl -fsSL --retry 3 "$url" -o "$output"
    echo "$hash  $output" | sha256sum -c -
    echo "${key}_tag=$tag" >> "${GITHUB_OUTPUT:-/dev/null}"
}

fetch_release trouvai11e/sing-box-zte 'sing-box-linux-arm64-SEMVER.gz' "$tmp/core.gz" singbox
gzip -dc "$tmp/core.gz" > "$prism/core/sing-box"
chmod 755 "$prism/core/sing-box"
file "$prism/core/sing-box" | grep -q 'ARM aarch64'

# ZX279133 Cortex-A53 lacks ARMv8 FEAT_AES and CRC32 extensions.
# Clang -mcpu=cortex-a53 emits unconditional AES/CRC32C instructions (SIGILL / exit 132),
# so we must bundle openwrt-aarch64_generic-static (baseline ARMv8-A with runtime HWCAP dispatch).
fetch_release klzgrad/naiveproxy 'naiveproxy-VERSION-openwrt-aarch64_generic-static.tar.xz' "$tmp/naive.tar.xz" naive
for item in naive LICENSE; do
    tar -xJOf "$tmp/naive.tar.xz" --wildcards "naiveproxy-*-openwrt-aarch64_generic-static/$item" > "$tmp/$item"
    test -s "$tmp/$item"
done
file "$tmp/naive" | grep -q 'ARM aarch64'
readelf -l -d "$tmp/naive" > "$tmp/elf"
if grep -Eq 'INTERP|NEEDED' "$tmp/elf"; then
    echo "NaiveProxy requires a dynamic loader or shared libraries" >&2
    exit 1
fi
PYTHONDONTWRITEBYTECODE=1 python3 "$(dirname "$0")/check-naive-isa.py" "$tmp/naive"
install -m755 "$tmp/naive" "$files/usr/bin/naive"
install -m644 "$tmp/LICENSE" "$files/usr/share/naive-backup/LICENSE"
chmod 600 "$files/etc/config/naive_backup"

fetch_release MetaCubeX/metacubexd compressed-dist.tgz "$tmp/ui.tgz" metacubexd
tar -xzf "$tmp/ui.tgz" -C "$prism/ui" --no-same-owner
test -s "$prism/ui/index.html"
find "$prism/ui" -type f \( -iname '*.woff2' -o -iname '*.woff' -o -iname '*.ttf' -o -iname '*.otf' \) -delete
cat > "$prism/ui/config.js" <<'EOF'
window.__METACUBEXD_CONFIG__ = {
  defaultBackendURL: window.location.origin,
  githubToken: '',
}
EOF
# MetaCubeXD reads the connection parameters after the hash.
api_js="$root/package/fxfall/luci-app-prism/htdocs/luci-static/resources/prism/api.js"
sed -i "s|'/ui/' + query|'/ui/#/' + query|" "$api_js"
grep -Fq "'/ui/#/' + query" "$api_js"

for db in geoip geosite; do
    name="$db-cn.srs"
    read -r url sha < <(api "SagerNet/sing-$db/contents/$name?ref=rule-set" | jq -er '[.download_url, .sha] | @tsv')
    curl -fsSL --retry 3 "$url" -o "$prism/geodata/$name"
    [[ $sha =~ ^[0-9a-f]{40}$ && $(git hash-object "$prism/geodata/$name") == "$sha" ]]
    test "$(wc -c < "$prism/geodata/$name")" -gt 1024
done

# Keep the visible LuCI preset and fallback in sync with the firmware defaults.
diag="$root/package/fxfall/luci-app-prism/htdocs/luci-static/resources/view/prism/diag.js"
sed -i 's|v62p7w24s9-pixel/sing-box-zte|trouvai11e/sing-box-zte|g' "$diag"
grep -Fq "'trouvai11e/sing-box-zte'" "$diag"

# Patch upstream Prism to auto-bridge native sing-box "type": "naive" outbounds
# to local /usr/bin/naive SOCKS5 listeners when the core lacks with_naive_outbound.
python3 "$(dirname "$0")/patch-prism-naive-bridge.py" "$root"
