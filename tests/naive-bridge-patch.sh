#!/usr/bin/env bash
# Verify scripts/patch-prism-naive-bridge.py forwards stdout/stderr on every naive_bridge_* instance.
set -euo pipefail

repo_root=$(pwd)
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

mkdir -p \
	"$root/package/fxfall/luci-app-prism/root/usr/libexec/prism" \
	"$root/package/fxfall/luci-app-prism/root/etc/init.d" \
	"$root/bin" \
	"$root/run/naive-bridge"

# Minimal mock prism-ctl and init.d/prism matching the exact upstream anchors.
cat > "$root/package/fxfall/luci-app-prism/root/usr/libexec/prism/prism-ctl" <<'SH'
#!/bin/sh
singbox_supports_gvisor() {
	printf '%s\n%s\n' "$sig" "$has_gv" > "${cache_file}.tmp.$$" 2>/dev/null && \
		mv -f "${cache_file}.tmp.$$" "$cache_file" 2>/dev/null || true
	[ "$has_gv" = "1" ]
}

write_runtime_singbox_json_to() {
	local out="${dst_json}.next.$$"
	synth_err="$(
		PRISM_SRC_PROFILE="$src_profile" \
		PRISM_DST_JSON="$out" \
		ucode "$JSON_SYNTH_TOOL" 2>&1
	)" || {
		rm -f "$out"
		SYNTH_JSON_ERR="$synth_err"
		return 1
	}
	mv -f "$out" "$dst_json"
	if [ "$record_err" = "1" ]; then
		return 0
	fi
}
SH

cat > "$root/package/fxfall/luci-app-prism/root/etc/init.d/prism" <<'SH'
#!/bin/sh
start_service() {
	config_load prism
	config_get_bool enabled config enabled 0
	if [ "$enabled" -ne 1 ]; then
		"$PROG_CTL" down >/dev/null 2>&1 || true
		return 0
	fi
	config_get core_type config core_type "mihomo"
	procd_open_instance "core"
	procd_set_param command "$PROG_RUN" "$core_type" "$core_bin"
	procd_set_param stdout 1
	procd_set_param stderr 1
	procd_close_instance
}

service_stopped() {
	wait_core_stopped
	"$PROG_CTL" flush-mem >/dev/null 2>&1 || true
}
SH

PYTHONDONTWRITEBYTECODE=1 python3 "$repo_root/scripts/patch-prism-naive-bridge.py" "$root"

printf '#!/bin/sh\nexit 0\n' > "$root/bin/naive"
chmod +x "$root/bin/naive"
printf '#!/bin/sh\nexit 0\n' > "$root/bin/prism-ctl"
chmod +x "$root/bin/prism-ctl"
printf '{"listen":"socks://127.0.0.1:10810","proxy":"https://a.example.invalid:443"}\n' > "$root/run/naive-bridge/0.json"
printf '{"listen":"socks://127.0.0.1:10811","proxy":"https://b.example.invalid:443"}\n' > "$root/run/naive-bridge/1.json"

sed -e "s|/usr/bin/naive|$root/bin/naive|g" \
	"$root/package/fxfall/luci-app-prism/root/etc/init.d/prism" > "$root/init-prism.sh"

ROOT="$root" sh -eu -c '
	RUNTIME_DIR="$ROOT/run"
	PROG_CTL="$ROOT/bin/prism-ctl"
	PROG_RUN="$ROOT/bin/prism-ctl"
	core_bin="$ROOT/bin/prism-ctl"
	CUR_INST=""
	config_load() { :; }
	config_get_bool() { eval "$1=1"; }
	config_get() { eval "$1=singbox"; }
	procd_open_instance() { CUR_INST="$1"; : > "$ROOT/inst_${CUR_INST}.log"; }
	procd_set_param() { printf "%s\n" "$*" >> "$ROOT/inst_${CUR_INST}.log"; }
	procd_close_instance() { CUR_INST=""; }
	. "$ROOT/init-prism.sh"
	start_service
	wait
'

for id in 0 1; do
	log="$root/inst_naive_bridge_${id}.log"
	test -s "$log"
	grep -qx "command $root/bin/naive $root/run/naive-bridge/${id}.json" "$log"
	grep -qx "file $root/run/naive-bridge/${id}.json" "$log"
	grep -qx "respawn 3600 5 5" "$log"
	grep -qx "stdout 1" "$log"
	grep -qx "stderr 1" "$log"
done

echo "PASS naive-bridge-patch tests"
