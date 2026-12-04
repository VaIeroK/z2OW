#!/bin/sh
# DNS-наблюдение для YouTube и Google Play. Правила принадлежат OpenWrt;
# демон под procd публикует адреса для профилей nfqws2.

Z2K_GVSUB_QUEUE="${Z2K_GVSUB_QUEUE:-210}"
Z2K_GVSUB_STATUS="${Z2K_GVSUB_STATUS:-$Z2K_TMP/gvsub.json}"
Z2K_GVSUB_IPS="${Z2K_GVSUB_IPS:-$Z2K_TMP/gv-ips.txt}"
Z2K_GVSUB_PID="${Z2K_GVSUB_PID:-${Z2K_RUN:-/tmp/z2k/runtime}/gvsub.pid}"
Z2K_GVSUB_TABLE="${Z2K_GVSUB_TABLE:-z2k_gvsub}"

z2k_ow_gvsub_wanted() {
    [ "${Z2K_GV_SERVER_REPLY2:-0}" = 1 ] && [ "${Z2K_CATEGORY_YOUTUBE:-1}" != 0 ]
}

z2k_ow_gvsub_remove() {
    if nft list table inet "$Z2K_GVSUB_TABLE" >/dev/null 2>&1; then
        nft delete table inet "$Z2K_GVSUB_TABLE"
    fi
}

z2k_ow_gvsub_rules() {
    local _lan _dev _devices="" _family="" _replace=0
    if ! z2k_ow_gvsub_wanted; then
        z2k_ow_gvsub_remove
        return $?
    fi
    [ "${INIT_APPLY_FW:-1}" = 1 ] || return 1
    case "$Z2K_GVSUB_QUEUE" in ''|*[!0-9]*) return 1 ;; esac
    [ "$Z2K_GVSUB_QUEUE" -gt 0 ] && [ "$Z2K_GVSUB_QUEUE" -le 65535 ] || return 1
    for _lan in ${OPENWRT_LAN:-lan}; do
        _dev=$(ifstatus "$_lan" 2>/dev/null | jsonfilter -e '@.l3_device')
        case "$_dev" in ''|*[!a-zA-Z0-9_.:-]*) continue ;; esac
        _devices="${_devices:+$_devices, }\"$_dev\""
    done
    [ "${DISABLE_IPV6:-0}" != 1 ] || _family="meta nfproto ipv4"
    nft list table inet "$Z2K_GVSUB_TABLE" >/dev/null 2>&1 && _replace=1
    {
        # Заменяем старую таблицу DNAT одной nft-транзакцией.
        [ "$_replace" -eq 0 ] || printf 'delete table inet %s\n' "$Z2K_GVSUB_TABLE"
        printf 'add table inet %s\n' "$Z2K_GVSUB_TABLE"
        printf 'add chain inet %s dns { type filter hook output priority mangle; policy accept; }\n' "$Z2K_GVSUB_TABLE"
        printf 'add chain inet %s forward { type filter hook forward priority mangle; policy accept; }\n' "$Z2K_GVSUB_TABLE"
        if [ -n "$_devices" ]; then
            # Бит QR в заголовке DNS, после восьми байт UDP.
            printf 'add rule inet %s dns oifname { %s } %s udp sport 53 @th,80,16 & 0x8000 != 0 counter queue num %s bypass\n' \
                "$Z2K_GVSUB_TABLE" "$_devices" "$_family" "$Z2K_GVSUB_QUEUE"
            printf 'add rule inet %s forward oifname { %s } %s ct direction reply ct state established udp sport 53 @th,80,16 & 0x8000 != 0 counter queue num %s bypass\n' \
                "$Z2K_GVSUB_TABLE" "$_devices" "$_family" "$Z2K_GVSUB_QUEUE"
        fi
    } | nft -f -
}

_z2k_ow_gvsub_owner_ready() {
    local _pid="$1" _qnum _owner _rest
    [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null || return 1
    while read -r _qnum _owner _rest; do
        [ "$_qnum" = "$Z2K_GVSUB_QUEUE" ] && [ "$_owner" = "$_pid" ] && return 0
    done < "${Z2K_NFQUEUE_PROC:-/proc/net/netfilter/nfnetlink_queue}" 2>/dev/null
    return 1
}

z2k_ow_gvsub_running() {
    local _pid
    _pid=$(cat "$Z2K_GVSUB_PID" 2>/dev/null)
    _z2k_ow_gvsub_owner_ready "$_pid"
}

z2k_ow_gvsub_stop() {
    local _pid
    _pid=$(cat "$Z2K_GVSUB_PID" 2>/dev/null)
    if command -v procd_running >/dev/null 2>&1 && command -v procd_kill >/dev/null 2>&1 \
        && procd_running z2k gvsub >/dev/null 2>&1; then
        procd_kill z2k gvsub >/dev/null 2>&1 || true
    fi
    if _z2k_ow_gvsub_owner_ready "$_pid"; then
        kill "$_pid" 2>/dev/null || true
    fi
    z2k_ow_gvsub_remove || return 1
    rm -f "$Z2K_GVSUB_PID" 2>/dev/null || true
}

z2k_ow_gvsub_start_instance() {
    [ -x "$Z2K_DETECT_BIN" ] || return 1
    [ "${INIT_APPLY_FW:-1}" = 1 ] || return 1
    mkdir -p "$(dirname "$Z2K_GVSUB_PID")" "$Z2K_TMP" || return 1
    procd_open_instance "gvsub" || return 1
    procd_set_param command "$Z2K_DETECT_BIN" gvsub \
        "-queue=$Z2K_GVSUB_QUEUE" -external-rules -owner= \
        "-status=$Z2K_GVSUB_STATUS" "-config=$Z2K_CONFIG" \
        "-ipfile=$Z2K_GVSUB_IPS" "-whitelist=$Z2K_LISTS_DIR/whitelist.txt"
    procd_set_param pidfile "$Z2K_GVSUB_PID"
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}

z2k_ow_gvsub_verify() {
    z2k_ow_gvsub_wanted || return 0
    z2k_ow_gvsub_running || {
        echo "z2k-openwrt: gvsub_verify: очередь DNS не зарегистрирована" >&2
        return 1
    }
    nft list table inet "$Z2K_GVSUB_TABLE" >/dev/null 2>&1 || {
        echo "z2k-openwrt: gvsub_verify: нет таблицы $Z2K_GVSUB_TABLE" >&2
        return 1
    }
}

z2k_ow_gvsub() {
    case "${1:-}" in
        1)
            z2k_ow_gvsub_wanted || return 0
            z2k_ow_gvsub_start_instance
            ;;
        0) z2k_ow_gvsub_stop ;;
        rules) z2k_ow_gvsub_rules ;;
        cleanup)
            z2k_ow_gvsub_remove || return 1
            rm -f "$Z2K_GVSUB_STATUS" "$Z2K_GVSUB_STATUS.neutral" "$Z2K_GVSUB_IPS" "$Z2K_GVSUB_PID"
            ;;
        *) return 2 ;;
    esac
}
