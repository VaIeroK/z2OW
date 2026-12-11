#!/bin/sh
# OpenWrt: запуск обновления после релиза, повтор и наблюдение DNS-вопросов LAN.
Z2K_ROOT="${Z2K_ROOT:-/usr/lib/z2k}"
# shellcheck disable=SC1091
. "$Z2K_ROOT/platform/openwrt/paths.sh" || exit 1
. "$Z2K_ROOT/platform/openwrt/insta-ip.sh" || exit 1
. "$Z2K_ROOT/platform/openwrt/release_state.sh" || exit 1

meta_enabled() {
    [ -r "$Z2K_CONFIG" ] || return 1
    awk -F= '/^Z2K_INSTA_(DNS|IP_REFRESH)=/ {gsub(/[" ]/, "", $2); flag[$1]=$2}
        END {exit (flag["Z2K_INSTA_DNS"]=="0" || flag["Z2K_INSTA_IP_REFRESH"]=="0")}' "$Z2K_CONFIG"
}

refresh() {
    mkdir -p "$Z2K_LOG" || return 1
    Z2K_PLATFORM=openwrt ZAPRET2_DIR="$Z2K_ROOT" CONFIG_FILE="$Z2K_CONFIG" \
        LOG_FILE="$Z2K_LOG/z2k-insta-refresh.log" sh "$Z2K_ROOT/z2k-insta-ip-refresh.sh" "$1"
}

check() {
    local tag checked last delay now pending_at next marker="$Z2K_STATE/meta-dns-release" retry="$Z2K_RUN/meta-dns-retry"
    tag=$(z2k_ow_release_state_payload_tag) || return 0
    [ ! -e "${Z2K_OW_INSTALL_LOCK:-/usr/lib/.z2k-install.lock}" ] || return 0
    mkdir -p "$Z2K_RUN" || return 1
    checked=$(cat "$marker" 2>/dev/null)
    if [ "$tag" != "$checked" ]; then
        refresh refresh || return 1
        printf '%s\n' "$tag" > "$marker.new" && mv -f "$marker.new" "$marker" || return 1
        rm -f "$retry"
        return 0
    fi
    [ -s "$Z2K_META_PENDING" ] || { rm -f "$retry"; return 0; }
    now=$(date +%s) || return 1
    pending_at=$(date -r "$Z2K_META_PENDING" +%s 2>/dev/null) || return 1
    last=0 delay=1800
    if [ -r "$retry" ]; then read -r last delay < "$retry"; fi
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    case "$delay" in 1800|3600|7200|14400|28800|57600|86400) ;; *) delay=1800 ;; esac
    if [ "$last" -lt "$pending_at" ]; then last=$pending_at; delay=1800; fi
    [ "$((now - last))" -ge "$delay" ] || return 0
    next=$((delay * 2))
    [ "$next" -le 86400 ] || next=86400
    refresh retry || return 1
    printf '%s %s\n' "$(date +%s)" "$next" > "$retry.new" && mv -f "$retry.new" "$retry"
}

# Берём адреса только назначенных netifd LAN-интерфейсов. Учитываем запросы
# к самому роутеру, включая IPv6 и DNS поверх TCP.
lan_filter() {
    local network device
    for network in ${OPENWRT_LAN:-lan}; do
        case "$network" in *[!a-zA-Z0-9_-]*) continue ;; esac
        device=$(ubus call "network.interface.$network" status 2>/dev/null | jsonfilter -e '@.l3_device')
        [ -n "$device" ] || continue
        ip addr show dev "$device" 2>/dev/null
    done | awk '$1=="inet" || $1=="inet6" {
        split($2, address, "/"); ip=address[1]
        if (ip ~ /^[0-9a-fA-F:.]+$/ && !seen[ip]++) {printf "%sdst host %s", sep, ip; sep=" or "}
    }'
}

dns_records() {
    LC_ALL=C awk -v dir="$Z2K_META_DNS_EVENTS_DIR" -v session="$1" '
        $1 ~ /^[0-9]+[.][0-9]+$/ && match($0, /[[:space:]](A|AAAA)[?] /) {
            name=tolower(substr($0, RSTART+RLENGTH))
            sub(/[[:space:]].*$/, "", name); sub(/[.]$/, "", name)
            if (length(name)>253 || name !~ /[.](instagram[.]com|cdninstagram[.]com|fbcdn[.]net|whatsapp[.](com|net))$/) next
            n=split(name, label, ".")
            for (i=1;i<=n;i++)
                if (length(label[i])>63 || label[i] !~ /^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) next
            if (seq%128==0) {
                if (file!="") close(file)
                file=dir "/events." (int(seq/128)%2)
            }
            print session, ++seq, name > file
            fflush(file)
        }'
}

stop_capture() {
    [ -z "$capture" ] || kill "$capture" 2>/dev/null || true
    [ -z "$reader" ] || wait "$reader" 2>/dev/null || true
    [ -z "$capture" ] || wait "$capture" 2>/dev/null || true
    rm -f "$fifo" "$Z2K_META_DNS_EVENTS_DIR/session.$$"
    capture='' reader=''
}

observe() {
    local filter active='' capture='' reader='' pause='' session generation=0
    command -v tcpdump >/dev/null 2>&1 || return 0
    [ -d "$Z2K_META_DNS_EVENTS_DIR" ] && [ ! -L "$Z2K_META_DNS_EVENTS_DIR" ] || return 1
    local fifo="$Z2K_META_DNS_EVENTS_DIR/capture.$$"
    umask 022
    trap '[ -z "$pause" ] || kill "$pause" 2>/dev/null; stop_capture' EXIT
    trap 'exit 0' HUP INT TERM
    while meta_enabled; do
        filter=$(lan_filter)
        if [ "$filter" != "$active" ] || { [ -n "$capture" ] && ! kill -0 "$capture" 2>/dev/null; }; then
            stop_capture
            active=$filter
            if [ -n "$active" ]; then
                generation=$((generation + 1))
                session="$(date +%s)-$$-$generation"
                printf '%s\n' "$session" > "$Z2K_META_DNS_EVENTS_DIR/session.$$" &&
                    mv -f "$Z2K_META_DNS_EVENTS_DIR/session.$$" "$Z2K_META_DNS_EVENTS_DIR/session" || return 1
                mkfifo "$fifo" || return 1
                dns_records "$session" < "$fifo" &
                reader=$!
                tcpdump -i any -Q in -nn -l -tt -s 1024 \
                    "dst port 53 and (udp or tcp) and ($active)" > "$fifo" 2>/dev/null &
                capture=$!
            fi
        fi
        sleep 30 &
        pause=$!
        wait "$pause"
        pause=''
    done
}

case "${1:-check}" in
    check) if meta_enabled; then check; fi ;;
    observe) observe ;;
    *) exit 2 ;;
esac
