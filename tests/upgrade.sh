#!/usr/bin/env bash
# Exercise the actual first-boot scripts in a disposable filesystem with fake UCI.
set -euo pipefail
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
core="$root/etc/prism/core/sing-box"
mkdir -p "$root"/{bin,etc/config,etc/prism/core,rom/etc/prism/core}
touch "$root/etc/config/prism"
printf 'bundle\n' > "$root/rom/etc/prism/core/sing-box"
chmod +x "$root/rom/etc/prism/core/sing-box"
printf 'old\n' > "$core"
export PATH="$root/bin:$PATH" root
cat > "$root/bin/uci" <<'UCI'
#!/bin/sh
[ "$1" != -q ] || shift
case "$1" in
	get) cat "$root/etc/config/$2" 2>/dev/null ;;
	set) printf '%s\n' "${2#*=}" > "$root/etc/config/${2%%=*}" ;;
	commit|delete|del_list|add_list) : ;;
	*) exit 1 ;;
esac
UCI
chmod +x "$root/bin/uci"
for script in files/etc/uci-defaults/99z-*; do
    sed -e "s|/proc/mounts|$root/mounts|g" -e "s|/etc/|$root/etc/|g" \
        -e "s|rom=/rom.*|rom=$root/rom/etc/prism/core/sing-box|" "$script" > "$root/${script##*/}"
done

uci set 'system.@system[0].trouvai11e_defaults=1'
uci set prism.config.enabled=1
uci set prism.config.core_type=singbox
uci set prism.config.active_profile_singbox=/etc/prism/profiles/working.json
uci set prism.config.singbox_github_repo=v62p7w24s9-pixel/sing-box-zte
printf 'tmpfs / tmpfs rw\n' > "$root/mounts"
migrate() {
    sh "$root/99z-prism-core"
    sh "$root/99z-trouvai11e-defaults"
}
migrate
test "$(cat "$core")" = old
test "$(uci get prism.config.singbox_github_repo)" = v62p7w24s9-pixel/sing-box-zte
printf 'overlayfs / overlay rw\n' > "$root/mounts"
uci set prism.config.core_mode=custom
migrate
test "$(cat "$core")" = old
uci set prism.config.core_mode=github
uci set prism.config.singbox_core_path=/opt/custom
migrate
test "$(cat "$core")" = old
uci set "prism.config.singbox_core_path=$core"
# A failed atomic replacement must leave both the old core and marker intact.
printf '#!/bin/sh\nexit 1\n' > "$root/bin/mv"
chmod +x "$root/bin/mv"
if sh "$root/99z-prism-core" 2>/dev/null; then exit 1; fi
test "$(cat "$core")" = old
test ! -e "$root/etc/config/system.@system[0].prism_bundle_sha256"
rm "$root/bin/mv"
migrate
test -x "$core"
test "$(cat "$core")" = bundle
test "$(uci get prism.config.singbox_github_repo)" = trouvai11e/sing-box-zte
printf 'updated\n' > "$core.new"
mv -f "$core.new" "$core"
migrate
test "$(cat "$core")" = updated
test "$(uci get prism.config.enabled)" = 1
test "$(uci get prism.config.core_type)" = singbox
test "$(uci get prism.config.active_profile_singbox)" = /etc/prism/profiles/working.json
uci set prism.config.core_type=mihomo
uci set prism.config.singbox_github_repo=custom/repo
migrate
test "$(uci get prism.config.core_type)" = mihomo
test "$(uci get prism.config.singbox_github_repo)" = custom/repo
uci set 'system.@system[0].trouvai11e_defaults=0'
migrate
test "$(uci get prism.config.enabled)" = 0
test "$(uci get prism.config.core_type)" = singbox
test "$(uci get prism.config.ui_type)" = metacubexd
echo "PASS Prism first boot and sysupgrade"
