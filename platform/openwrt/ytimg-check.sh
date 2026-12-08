#!/bin/sh
# Временная DNS-запись для i.ytimg.com, подтверждённая загрузкой JPEG по HTTPS.
set -eu
Z2K_ROOT="${Z2K_ROOT:-/usr/lib/z2k}"
# shellcheck disable=SC1091
. "$Z2K_ROOT/platform/openwrt/paths.sh"
# shellcheck disable=SC1091
. "$Z2K_ROOT/platform/openwrt/state.sh"

host=i.ytimg.com
url="https://$host/vi/dQw4w9WgXcQ/mqdefault.jpg"
hosts_dir="${Z2K_YTIMG_HOSTS_DIR:-/tmp/hosts}"
record="$hosts_dir/z2ow-ytimg"
lock="$Z2K_TMP/ytimg-apply"
mode="${1:-check}"
case "$mode" in check|remove) ;; *) exit 2 ;; esac

enabled() {
    [ -f "$Z2K_CORE_READY" ] && [ -r "$Z2K_CONFIG" ] &&
        ! grep -Eq '^(ENABLED|Z2K_CATEGORY_YOUTUBE)=0$' "$Z2K_CONFIG"
}

# В режиме удаления читаем только собственную запись, без DNS и HTTPS.
[ "$mode" = check ] && enabled || mode=remove
[ "$mode" = check ] || [ -e "$record" ] || exit 0
umask 077
mkdir -p "$Z2K_TMP"
work=$(mktemp -d "$Z2K_TMP/ytimg.XXXXXX")
locked=0
cleanup() {
    [ "$locked" -eq 0 ] || _z2k_ow_state_lock_release "$lock"
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

public_v4() {
    awk -F '[.]' 'NF==4 && !seen[$0]++ {
        for (i=1;i<=4;i++) if ($i !~ /^(0|[1-9][0-9]*)$/ || $i>255) next
        if ($1==0 || $1==10 || $1==127 || $1>=224 ||
            ($1==100 && $2>=64 && $2<=127) || ($1==169 && $2==254) ||
            ($1==172 && $2>=16 && $2<=31) || ($1==192 && ($2==0 || $2==168)) ||
            ($1==198 && ($2==18 || $2==19 || ($2==51 && $3==100))) ||
            ($1==203 && $2==0 && $3==113)) next
        print
    }'
}

owned= expires=0
if [ -e "$record" ] || [ -L "$record" ]; then
    [ -f "$record" ] && [ ! -L "$record" ] || exit 0
    if ! awk -v host="$host" '
        NR==1 && NF==3 && $1=="#" && $2=="z2ow-ytimg-v1" && $3~/^[0-9]+$/ { next }
        NR==2 && NF==2 && $2==host { next }
        { invalid=1 }
        END { exit (invalid || NR!=2) }
    ' "$record"; then exit 0; fi
    cp "$record" "$work/original"
    expires=$(awk 'NR==1 {print $3}' "$work/original")
    owned=$(awk 'NR==2 {print $1}' "$work/original" | public_v4)
    [ -n "$owned" ] || exit 0
fi

apply_record() {
    local address="$1" deadline="$2"
    _z2k_ow_state_lock_acquire "$lock" || return 1
    locked=1
    # Пока шли пробы, оператор мог заменить файл или остановить службу.
    if [ -f "$work/original" ]; then
        [ ! -L "$record" ] && cmp -s "$work/original" "$record" || return 0
    else
        [ ! -e "$record" ] && [ ! -L "$record" ] || return 0
    fi
    if [ -n "$address" ]; then
        enabled && dnsmasq_config && ! manual_record || return 0
        printf '# z2ow-ytimg-v1 %s\n%s %s\n' "$deadline" "$address" "$host" > "$work/record"
        chmod 644 "$work/record"
        mv -f "$work/record" "$record"
    else
        rm -f "$record"
    fi
    [ "$address" != "$owned" ] || return 0
    # addn-hosts считывается повторно по SIGHUP. Сервис и UCI остаются нетронутыми.
    if ! ubus call service signal '{"name":"dnsmasq","signal":1}' >/dev/null 2>&1; then
        if [ -z "$address" ] && ! pidof dnsmasq >/dev/null 2>&1; then return 0; fi
        if [ -f "$work/original" ]; then
            chmod 644 "$work/original"
            mv -f "$work/original" "$record"
        else
            rm -f "$record"
        fi
        return 1
    fi
}

if [ "$mode" = remove ]; then
    [ -z "$owned" ] || apply_record "" 0
    exit 0
fi

# Используем уже подключённый OpenWrt каталог hosts. Для нескольких
# экземпляров dnsmasq общая запись неоднозначна, поэтому её не устанавливаем.
dnsmasq_config() {
    local file option path
    set -- "${Z2K_YTIMG_DNSMASQ_CONF_PREFIX:-/var/etc/dnsmasq.conf}".*
    [ "$#" = 1 ] && [ -r "$1" ] && grep -Fxq "addn-hosts=$hosts_dir" "$1" || return 1
    cat "$1" > "$work/config"
    sed -n '/^conf-file=/p; /^conf-dir=/p' "$1" > "$work/includes"
    while IFS= read -r option; do
        path="${option#*=}"
        case "$path" in *,*) return 1 ;; /*) ;; *) return 1 ;; esac
        case "$option" in
            conf-file=*) [ ! -e "$path" ] || cat "$path" >> "$work/config" || return 1 ;;
            conf-dir=*)
                [ -d "$path" ] || continue
                for file in "$path"/*; do
                    [ -f "$file" ] || continue
                    cat "$file" >> "$work/config" || return 1
                done ;;
        esac
    done < "$work/includes"
    # OpenWrt также передаёт динамический список вышестоящих DNS отдельным
    # файлом. Его правила участвуют в проверке конкретной зоны.
    sed -n 's/^servers-file=//p' "$work/config" > "$work/server-files"
    while IFS= read -r path; do
        case "$path" in /*) ;; *) return 1 ;; esac
        [ -r "$path" ] && cat "$path" >> "$work/config" || return 1
    done < "$work/server-files"
}

manual_record() {
    local path file
    # Фиксированный ответ или локальная зона пользователя всегда приоритетны.
    if awk -v host="$host" '
        function domain(s) {
            sub(/^[*]?[.]/,"",s); sub(/[.]$/,"",s); s=tolower(s)
            return s=="#" || s==host || substr(host,length(host)-length(s))=="." s
        }
        /^(host-record|cname)=/ {
            sub(/^[^=]*=/,""); n=split($0,a,",")
            for (i=1;i<=n;i++) if (tolower(a[i])==host || tolower(a[i])==host ".") exit 1
        }
        /^(address|local)=\// || /^server=\/.+\/$/ {
            n=split($0,a,"/"); for (i=2;i<n;i++) if (domain(a[i])) exit 1
        }
    ' "$work/config"; then :; else return 0; fi
    {
        printf '%s\n' "${Z2K_YTIMG_ETC_HOSTS:-/etc/hosts}"
        sed -n 's/^addn-hosts=//p; s/^hostsdir=//p' "$work/config"
    } > "$work/hosts-paths"
    while IFS= read -r path; do
        if [ -d "$path" ]; then set -- "$path"/*; else set -- "$path"; fi
        for file in "$@"; do
            [ "$file" != "$record" ] && [ -f "$file" ] || continue
            if awk -v host="$host" '
                { sub(/#.*/,""); for (i=2;i<=NF;i++) {
                    name=tolower($i); sub(/[.]$/,"",name); if (name==host) found=1
                } }
                END {exit !found}
            ' "$file"; then return 0; fi
        done
    done < "$work/hosts-paths"
    return 1
}

fetch_thumbnail() {
    local status
    if [ -n "${1:-}" ]; then set -- --resolve "$host:443:$1"; else set --; fi
    status=$(curl -q -4 --noproxy '*' -sS --connect-timeout 3 --max-time 7 \
        --max-filesize 262144 "$@" -o "$work/image" -w '%{http_code}' "$url" 2>/dev/null) || return 1
    [ "$status" = 200 ] &&
        head -c 3 "$work/image" | cmp -s - "$work/jpeg-start" &&
        tail -c 2 "$work/image" | cmp -s - "$work/jpeg-end"
}

lookup_v4() {
    local server="${1%#*}" port=53
    if [ "$server" != "$1" ]; then port="${1##*#}"; fi
    case "$server" in ''|*[!0-9a-fA-F.:]*) return 1 ;; esac
    case "$port" in ''|*[!0-9]*) return 1 ;; esac
    [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
    case "$server#$port" in 127.*#53|::1#53) return 1 ;; esac
    "${Z2K_YTIMG_NSLOOKUP_BIN:-nslookup}" -type=A -timeout=2 -retry=1 "-port=$port" "$host" "$server" \
        > "$work/lookup" 2>/dev/null || return 1
    awk '/^Name:/ { answer=1 }
         answer && /^Address([[:space:]]+[0-9]+)?:/ {print ($1=="Address:" ? $2 : $3)}' "$work/lookup"
}

ordinary_dns_works() {
    local resolver ip resolvfile limit
    # Настроенные DNS наиболее конкретной зоны получают приоритет. Запрашиваем
    # их напрямую, пока dnsmasq продолжает отдавать рабочий временный адрес.
    awk -v h="$host" '
        /^server=/ {
            sub(/^server=/,""); n=split($0,a,"/")
            if (n==1 && best==0) server[++count]=a[1]
            for (i=2;i<n;i++) {
                zone=tolower(a[i]); sub(/^[.]/,"",zone); sub(/[.]$/,"",zone)
                if (zone=="#" || h==zone || substr(h,length(h)-length(zone))=="." zone) {
                    rank=length(zone)+1
                    if (rank>best) { best=rank; count=0 }
                    if (rank==best) server[++count]=a[n]
                }
            }
        }
        END {
            if (best==0) print "@resolvfile"
            for (i=1;i<=count;i++) print server[i]
        }
    ' "$work/config" > "$work/upstreams"
    if grep -qx @resolvfile "$work/upstreams"; then
        sed '/^@resolvfile$/d' "$work/upstreams" > "$work/configured"
        if ! grep -qx no-resolv "$work/config"; then
            resolvfile=$(sed -n 's/^resolv-file=//p' "$work/config" | tail -1)
            resolvfile="${resolvfile:-/tmp/resolv.conf.d/resolv.conf.auto}"
            [ ! -r "$resolvfile" ] || awk '$1=="nameserver" {print $2}' "$resolvfile" >> "$work/configured"
        fi
        mv -f "$work/configured" "$work/upstreams"
    fi
    sort -u "$work/upstreams" > "$work/resolvers"
    [ -s "$work/resolvers" ] && [ "$(wc -l < "$work/resolvers")" -le 6 ] || return 1
    : > "$work/addresses"
    while IFS= read -r resolver; do
        lookup_v4 "$resolver" > "$work/answers" && [ -s "$work/answers" ] || return 1
        cat "$work/answers" >> "$work/addresses"
    done < "$work/resolvers"
    sort -u "$work/addresses" > "$work/ordinary"
    public_v4 < "$work/ordinary" > "$work/public"
    cmp -s "$work/public" "$work/ordinary" || return 1
    limit=$(wc -l < "$work/ordinary")
    [ "$limit" -gt 0 ] && [ "$limit" -le 8 ] || return 1
    while IFS= read -r ip; do
        fetch_thumbnail "$ip" && fetch_thumbnail "$ip" || return 1
    done < "$work/ordinary"
}

printf '\377\330\377' > "$work/jpeg-start"
printf '\377\331' > "$work/jpeg-end"
if [ -z "$owned" ] && { fetch_thumbnail || fetch_thumbnail; }; then exit 0; fi
if ! dnsmasq_config || manual_record; then
    [ -z "$owned" ] || apply_record "" 0
    exit 0
fi
now=$("${Z2K_YTIMG_DATE_BIN:-date}" +%s)
if [ -n "$owned" ]; then
    healthy=0
    if fetch_thumbnail "$owned" || fetch_thumbnail "$owned"; then
        if [ "$expires" -gt "$now" ] && [ "$expires" -le "$((now + 21600))" ]; then exit 0; fi
        healthy=1
    fi
    if ordinary_dns_works; then apply_record "" 0; exit 0; fi
    if [ "$healthy" = 1 ]; then apply_record "$owned" "$((now + 21600))"; exit 0; fi
fi

{
    for resolver in 1.1.1.1 8.8.8.8; do lookup_v4 "$resolver" | public_v4 | head -n 2; done
    printf '%s\n' 142.251.154.13 142.251.147.6
} | public_v4 > "$work/candidates"
while IFS= read -r ip; do
    if fetch_thumbnail "$ip" && fetch_thumbnail "$ip"; then
        apply_record "$ip" "$((now + 21600))"
        exit 0
    fi
done < "$work/candidates"
