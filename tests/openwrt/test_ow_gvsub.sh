#!/bin/sh
# Контракт OpenWrt для очереди DNS-наблюдения YouTube и Google Play.
. "$(dirname "$0")/helper.sh"
_t_plan "ow-gvsub"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/z2k-ow-gvsub.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT INT TERM
mkdir -p "$T/bin" "$T/tmp" "$T/run"
export PATH="$T/bin:/usr/bin:/bin"
export Z2K_TMP="$T/tmp" Z2K_RUN="$T/run" Z2K_CONFIG="$T/config"
export Z2K_GVSUB_IPS="$T/tmp/gv-ips.txt" Z2K_GVSUB_STATUS="$T/tmp/gvsub.json"
export Z2K_GVSUB_PID="$T/run/gvsub.pid" Z2K_NFQUEUE_PROC="$T/nfqueue"

cat > "$T/bin/nft" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$NFT_CALLS"
[ "$*" != "-f -" ] || cat >> "$NFT_CALLS"
EOF
cat > "$T/bin/ifstatus" <<'EOF'
#!/bin/sh
[ "$1" = lan ] && printf '{"l3_device":"br-home"}\n'
EOF
cat > "$T/bin/jsonfilter" <<'EOF'
#!/bin/sh
sed -n 's/.*"l3_device":"\([^"]*\)".*/\1/p'
EOF
chmod +x "$T/bin/nft" "$T/bin/ifstatus" "$T/bin/jsonfilter"
export NFT_CALLS="$T/nft.calls"
touch "$NFT_CALLS"
. "$REPO/platform/openwrt/paths.sh"
. "$REPO/platform/openwrt/gvsub.sh"

Z2K_GV_SERVER_REPLY2=0 Z2K_CATEGORY_YOUTUBE=1
export Z2K_GV_SERVER_REPLY2 Z2K_CATEGORY_YOUTUBE INIT_APPLY_FW=1
z2k_ow_gvsub_wanted && _t_bad "выключенный режим считается активным" || _t_ok
z2k_ow_gvsub rules
assert_not_contains "выключенный режим не создаёт очередь" "$NFT_CALLS" 'queue num'

: > "$NFT_CALLS"
Z2K_GV_SERVER_REPLY2=1
z2k_ow_gvsub rules && _t_ok || _t_bad "правила для активного режима"
assert_contains "замена старой таблицы подмены" "$NFT_CALLS" 'delete table inet z2k_gvsub'
assert_contains "наблюдение локальных ответов" "$NFT_CALLS" 'dns oifname { "br-home" }'
assert_contains "транзит только от установленных DNS-обменов" "$NFT_CALLS" \
    'ct direction reply ct state established udp sport 53'
assert_contains "при недоступном демоне DNS проходит" "$NFT_CALLS" 'queue num 210 bypass'
assert_not_contains "нет подмены адресов" "$NFT_CALLS" 'dnat'

: > "$NFT_CALLS"
DISABLE_IPV6=1 z2k_ow_gvsub rules && _t_ok || _t_bad "правила при отключённом IPv6"
assert_contains "IPv4-only применяется в nft" "$NFT_CALLS" 'meta nfproto ipv4 udp sport 53'
Z2K_CATEGORY_YOUTUBE=0 z2k_ow_gvsub_wanted && _t_bad "выключенная категория активна" || _t_ok

Z2K_DETECT_BIN="$T/z2k-detect"
printf '#!/bin/sh\n' > "$Z2K_DETECT_BIN"
chmod +x "$Z2K_DETECT_BIN"
Z2K_LISTS_DIR="$T/lists"; DISABLE_IPV6=1; QNUM=200
export Z2K_DETECT_BIN Z2K_LISTS_DIR DISABLE_IPV6 QNUM
procd_open_instance() { printf 'open:%s\n' "$1" >> "$T/procd.calls"; }
procd_set_param() { printf 'param:%s\n' "$*" >> "$T/procd.calls"; }
procd_close_instance() { printf 'close\n' >> "$T/procd.calls"; }
z2k_ow_gvsub_start_instance && _t_ok || _t_bad "procd instance"
assert_contains "procd запускает наблюдатель без iptables" "$T/procd.calls" \
    "$Z2K_DETECT_BIN gvsub -queue=210 -external-rules -owner="
assert_contains "procd передаёт общий config и собственный ipfile" "$T/procd.calls" \
    "-config=$Z2K_CONFIG -ipfile=$Z2K_GVSUB_IPS"


_t_done
