#!/bin/sh
. "$(dirname "$0")/helper.sh"
_t_plan "ow-system-dependencies"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/z2k-ow-system-dependencies.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/bin"
cat > "$T/bin/opkg" <<'EOF_OPKG'
#!/bin/sh
printf '%s\n' "$*" >> "$Z2K_TEST_OPKG_LOG"
EOF_OPKG
chmod 0755 "$T/bin/opkg"
PATH="$T/bin:$PATH"
export PATH
Z2K_TEST_OPKG_LOG="$T/opkg.log"
export Z2K_TEST_OPKG_LOG

. "$REPO/platform/openwrt/release.sh"
z2k_ow_package_manager() { printf 'opkg\n'; }
z2k_ow_pkg_installed() {
    case "$1" in
        lighttpd) return 0 ;;
        tcpdump) [ "${Z2K_TEST_TCPDUMP_INSTALLED:-0}" = 1 ] ;;
        *) return 1 ;;
    esac
}

Z2K_TEST_TCPDUMP_INSTALLED=1
export Z2K_TEST_TCPDUMP_INSTALLED
z2k_ow_system_dependencies
assert_not_contains "уже установленный tcpdump исключает конфликтующий tcpdump-mini" \
    "$Z2K_TEST_OPKG_LOG" '(^|[[:space:]])tcpdump-mini([[:space:]]|$)'

: > "$Z2K_TEST_OPKG_LOG"
Z2K_TEST_TCPDUMP_INSTALLED=0
export Z2K_TEST_TCPDUMP_INSTALLED
z2k_ow_system_dependencies
assert_contains "tcpdump-mini устанавливается при отсутствии tcpdump" \
    "$Z2K_TEST_OPKG_LOG" 'tcpdump-mini'

_t_done
