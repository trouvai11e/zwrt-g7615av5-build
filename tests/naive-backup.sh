#!/usr/bin/env bash
# Verify files/etc/init.d/naive-backup header parsing and runtime/reload behavior.
set -euo pipefail

script=files/etc/init.d/naive-backup
test -x "$script"

# Both openwrt/rpcd (rc.c) and luci-base (sys.uc) require START and USE_PROCD on separate lines.
grep -qx 'START=94' "$script"
grep -qx 'USE_PROCD=1' "$script"

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/bin" "$root/var/run" "$root/usr/share/libubox"
export ROOT="$root" PATH="$root/bin:$PATH"

cat > "$root/bin/logger" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$ROOT/logger.log"
SH
chmod +x "$root/bin/logger"

cat > "$root/usr/share/libubox/jshn.sh" <<'SH'
json_init() { _J_LISTEN=''; _J_PROXY=''; }
json_add_string() {
	case "$1" in
		listen) _J_LISTEN="$2" ;;
		proxy) _J_PROXY="$2" ;;
	esac
}
json_dump() {
	python3 -c 'import json, sys; print(json.dumps({"listen": sys.argv[1], "proxy": sys.argv[2]}))' "$_J_LISTEN" "$_J_PROXY"
}
SH

# Adapt hardcoded system paths to the disposable sandbox.
sed -e "s|/proc/mounts|$root/mounts|g" \
    -e "s|/var/run/naive-backup.json|$root/var/run/naive-backup.json|g" \
    -e "s|/usr/share/libubox/jshn.sh|$root/usr/share/libubox/jshn.sh|g" \
    "$script" > "$root/naive-backup"

run_cmd() {
	local action=$1 enabled=$2 proxy=$3
	MOCK_ENABLED="$enabled" MOCK_PROXY="$proxy" sh -eu -c '
		config_load() { :; }
		config_get_bool() { eval "$1=\${MOCK_ENABLED}"; }
		config_get() { eval "$1=\${MOCK_PROXY}"; }
		procd_open_instance() { : > "$ROOT/procd.log"; }
		procd_set_param() { printf "%s\n" "$*" >> "$ROOT/procd.log"; }
		procd_close_instance() { :; }
		procd_add_reload_trigger() { :; }
		. "$ROOT/naive-backup"
		"$1"
	' _ "$action"
}

run_cfg="$root/var/run/naive-backup.json"

# 1. Initramfs RAM boot skips startup and leaves no runtime config.
printf 'tmpfs / tmpfs rw\n' > "$root/mounts"
rm -f "$root/procd.log" "$run_cfg"
run_cmd start_service 1 'https://user:s3cr3t@naive.example.invalid:443'
test ! -e "$root/procd.log"
test ! -e "$run_cfg"

# 2. Overlay mode with empty proxy skips startup and deletes stale credential file.
printf 'overlayfs / overlay rw\n' > "$root/mounts"
printf '{"stale":true}\n' > "$run_cfg"
rm -f "$root/procd.log"
run_cmd start_service 1 ''
test ! -e "$root/procd.log"
test ! -e "$run_cfg"

# 3. Valid HTTPS URL writes mode 0600 JSON atomically and launches /usr/bin/naive.
rm -f "$root/procd.log" "$root/logger.log"
# Pre-create with overly broad mode to confirm atomic replacement enforces 0600.
printf '{"old":true}\n' > "$run_cfg"
chmod 644 "$run_cfg"
run_cmd start_service 1 'https://user:s3cr3t@naive.example.invalid:443'
test -s "$run_cfg"
test "$(stat -c '%a' "$run_cfg")" = 600
python3 - "$run_cfg" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
assert cfg == {"listen": "socks://127.0.0.1:10808", "proxy": "https://user:s3cr3t@naive.example.invalid:443"}, cfg
PY
grep -qx "command /usr/bin/naive $run_cfg" "$root/procd.log"
grep -qx "file $run_cfg" "$root/procd.log"
grep -qx "stdout 1" "$root/procd.log"
grep -qx "stderr 1" "$root/procd.log"
test ! -e "${run_cfg}.tmp."*

# 4. Reload with enabled=0 clears credential file without invoking service_stopped.
rm -f "$root/procd.log"
run_cmd start_service 0 'https://user:s3cr3t@naive.example.invalid:443'
test ! -e "$run_cfg"
test ! -e "$root/procd.log"

# 5. Whitespace or comma in proxy clears credential file and logs without leaking secret.
printf '{"stale":true}\n' > "$run_cfg"
rm -f "$root/logger.log"
if run_cmd start_service 1 'https://user:s3cr3t,bad@naive.example.invalid:443'; then exit 1; fi
test ! -e "$run_cfg"
test -s "$root/logger.log"
if grep -q 's3cr3t' "$root/logger.log"; then exit 1; fi

printf '{"stale":true}\n' > "$run_cfg"
rm -f "$root/logger.log"
if run_cmd start_service 1 'https://user:s3cr3t bad@naive.example.invalid:443'; then exit 1; fi
test ! -e "$run_cfg"
test -s "$root/logger.log"
if grep -q 's3cr3t' "$root/logger.log"; then exit 1; fi

# 6. Non-HTTPS URL clears credential file and logs without leaking secret.
printf '{"stale":true}\n' > "$run_cfg"
rm -f "$root/logger.log"
if run_cmd start_service 1 'http://user:s3cr3t@naive.example.invalid:80'; then exit 1; fi
test ! -e "$run_cfg"
test -s "$root/logger.log"
if grep -q 's3cr3t' "$root/logger.log"; then exit 1; fi

# 7. service_stopped removes credential file.
printf '{"active":true}\n' > "$run_cfg"
run_cmd service_stopped 1 'https://user:s3cr3t@naive.example.invalid:443'
test ! -e "$run_cfg"

echo "PASS naive-backup init script tests"
