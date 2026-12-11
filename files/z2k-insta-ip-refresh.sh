#!/bin/sh
# /opt/zapret2/z2k-insta-ip-refresh.sh — refresh ip host records from a fresh
# DNS lookup on the EU-egress VPS.
#
# Background: Keenetic users get Instagram via ndmc `ip host` static
# overrides (provider DNS pollutes A records). install.sh bakes in a
# snapshot of edge IPs from the install date, but Meta rotates these
# edges constantly — within weeks the cached IPs drift to dead nodes.
# Dead IPs cause TLS-handshake timeouts on background app connections,
# which the autocircular failure detector reads as "strategy not
# bypassing DPI" and rotates a perfectly working strategy needlessly.
#
# This script: hits the VPS /resolve endpoint (HMAC-authenticated),
# rewrites `ip host` entries for known Meta hostnames and flushes stale
# conntrack so apps reconnect through new IPs.
#
# Honors:
#  - Z2K_INSTA_IP_REFRESH=0 in /opt/zapret2/config  →  skip
#  - zero existing ndmc records for instagram/cdninstagram (= user
#    pressed [I] Clear in menu)                      →  skip
#
# Called from z2k-update-lists.sh after the geosite refresh, and once
# from install.sh on fresh install (to replace the previously-baked-in
# defaults with live edges).

# Z2K_STUB_PATH — только для тестов: каталог со стабами встаёт перед системным
# PATH (так же, как в S51z2k-warp). В проде переменной нет.
export PATH="${Z2K_STUB_PATH:+$Z2K_STUB_PATH:}/opt/sbin:/opt/bin:/sbin:/usr/sbin:/bin:/usr/bin"

LOG="${LOG_FILE:-/tmp/z2k-log/z2k-insta-refresh.log}"
# CWE-59: root-owned 0700 log dir
# CWE-59: /tmp/z2k-log должен быть чистым root-owned каталогом. symlink /
# не-каталог / чужой владелец = возможная подмена атакующим (с planted
# symlink'ами внутри) → снести и создать заново. busybox `stat -c` нет —
# владельца берём из `ls -ld`.
if [ -L /tmp/z2k-log ] || { [ -e /tmp/z2k-log ] && [ ! -d /tmp/z2k-log ]; } || \
   { [ -d /tmp/z2k-log ] && [ "$(ls -ld /tmp/z2k-log 2>/dev/null | awk '{print $3}')" != root ]; }; then
    rm -rf /tmp/z2k-log 2>/dev/null
fi
mkdir -p /tmp/z2k-log 2>/dev/null && chown root /tmp/z2k-log 2>/dev/null
chmod 700 /tmp/z2k-log 2>/dev/null
CONFIG="${CONFIG_FILE:-${Z2K_CONFIG:-/opt/zapret2/config}}"
mode="${1:-refresh}"
case "$mode" in refresh|retry) ;; *) exit 2 ;; esac
refresh_lock=
probe_dir=
agh_sync_on_exit() {
    [ -z "$probe_dir" ] || rm -rf "$probe_dir"
    [ -z "$refresh_lock" ] || rm -f "$refresh_lock"
    _agh_dir="${ZAPRET2_DIR:-$(dirname "$CONFIG")}"
    if [ "${INSTA_BACKEND:-keenetic}" != openwrt ] && [ -r "$_agh_dir/z2k-agh-sync.sh" ]; then
        ZAPRET2_DIR="$_agh_dir" sh "$_agh_dir/z2k-agh-sync.sh" sync || \
            log "AGH sync failed (see agh-sync/last-result)"
    fi
    if [ "${Z2K_AGH_LOCK_PARENT:-}" = "$$" ]; then rm -rf "$_agh_state/lock"; fi
}
trap agh_sync_on_exit EXIT
trap 'exit 1' HUP INT TERM

# Новый адрес узла проверяется с прежним именем сертификата, без запроса к DNS.
RELAY_HOST="85.192.60.175.nip.io"
RELAY_URL="https://${RELAY_HOST}/resolve"
RELAY_IP="109.120.146.246"
# Dedicated /resolve secret, DECOUPLED from the tunnel secret (Mark 2026-06-20).
# Rotating the tunnel credential must not break Instagram IP refresh, and this
# low-value secret — it only gates a public DNS A-record lookup, not the Telegram
# relay — living here in a public shell file must NOT grant tunnel access. The VPS
# validates it via the relay's --resolve-secret. Override via Z2K_RESOLVE_SECRET
# in /opt/zapret2/config to rotate without editing this file.
SECRET=$(awk -F= '/^Z2K_RESOLVE_SECRET=/ {gsub(/[" ]/,"",$2); print $2; exit}' "$CONFIG" 2>/dev/null)
[ -z "$SECRET" ] && SECRET="57745177a4b883471a4ddc6124a1df6fec77e790729e074ed34dc434f7cdb6f2"

# Hosts we manage. Must match the VPS-side whitelist (insta apex +
# *.instagram.com / *.cdninstagram.com suffixes).
# WhatsApp здесь по той же причине, что и Instagram: блокировка идёт по
# диапазону адресов, а не по имени. Замер 2026-08-05: всё, что резолвится в
# 157.240.x, из РФ глухо, а 57.144/57.145/3.33/15.197 отвечают, и Мета отдаёт
# то один диапазон, то другой. Чинится этим ВЕБ-клиент: мобильное приложение
# SNI не использует и ходит по голым адресам, ему такой пин не поможет.
#
# Витринные домены (wa.me, whatsapp.cc/.info/.org/.tv, whatsappbrand.com из
# списка v2fly) намеренно не берём: в работе клиента они не участвуют, а каждая
# запись — это статический DNS на роутере, где потолок 256 и его уже однажды
# съели пинами Discord.
#
# Здесь НЕТ хостов, которые install.sh уводит на наш VPS (whatsapp.com,
# whatsapp.net, g/static/mmg/pps/dit/v.whatsapp.net, crashlogs). Иначе два
# механизма перепишут записи друг друга по кругу: обновление адресов снимет пин
# на релей, а следующая переустановка вернёт его обратно.
#
# 4pda.to здесь БЫЛ 19.08.2026 и снят в тот же день. Блокировка по адресу
# продержалась несколько часов: до неё те же 8.6.112.0 и 8.47.69.0 давали
# tls_handshake_timeout, после — отвечают за 100 мс. Держать домен на
# зарубежном резолве ради временного блока незачем, а прошитые адреса
# Cloudflare ротирует, и через недели они стали бы мёртвыми.
# Снятие уже прошитых записей — миграция в lib/install.sh.
HOSTS="instagram.com www.instagram.com graph.instagram.com api.instagram.com instagram.c10r.instagram.com static.cdninstagram.com scontent.cdninstagram.com static.xx.fbcdn.net scontent.xx.fbcdn.net web.whatsapp.com www.whatsapp.com scontent.whatsapp.net graph.whatsapp.com v.whatsapp.com"

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >>"$LOG"
}

# Rotate log if it grew over 64KB.
if [ -f "$LOG" ] && [ "$(wc -c <"$LOG" 2>/dev/null)" -gt 65536 ]; then
    mv -f "$LOG" "${LOG}.old" 2>/dev/null
fi

log "=== refresh start ==="

# 1. Explicit user disable wins.
#    Z2K_INSTA_DNS=0 — юзер убрал статические записи через меню [I] (issue #39).
#    Это его решение, записанное в конфиг, а не догадка по «ноль записей»;
#    оно переживает реинсталл, и ни рефреш, ни установка его не перебивают.
if [ -f "$CONFIG" ]; then
    flag=$(awk -F= '/^Z2K_INSTA_IP_REFRESH=/ {gsub(/[" ]/,"",$2); flag=$2} END {print flag}' "$CONFIG")
    if [ "$flag" = "0" ]; then
        log "Z2K_INSTA_IP_REFRESH=0 — disabled by user, exit"
        exit 0
    fi
    flag=$(awk -F= '/^Z2K_INSTA_DNS=/ {gsub(/[" ]/,"",$2); flag=$2} END {print flag}' "$CONFIG")
    if [ "$flag" = "0" ]; then
        log "Z2K_INSTA_DNS=0 — static records removed by user via [I], exit"
        exit 0
    fi
fi

# 2. Адреса запрашивает общий резолвер upstream. OpenWrt использует
# dnsmasq для записей и прямой DoH как резерв. Keenetic использует ndmc.
INSTA_BACKEND="keenetic"
if [ "${Z2K_PLATFORM:-keenetic}" = openwrt ]; then
    _insta_adapter="${Z2K_INSTA_ADAPTER:-${Z2K_ROOT:-$ZAPRET2_DIR}/platform/openwrt/insta-ip.sh}"
    if [ ! -r "$_insta_adapter" ]; then
        log "OpenWrt dnsmasq adapter is unavailable: $_insta_adapter"
        exit 1
    fi
    # shellcheck disable=SC1090,SC1091
    . "$_insta_adapter" || exit 1
    if [ "$mode" = retry ]; then
        [ -s "$Z2K_META_PENDING" ] && [ ! -L "$Z2K_META_PENDING" ] || exit 0
    fi
    # Ночной запуск, cron и диагностика могут совпасть. Берём общий lock до UCI.
    _lock="${Z2K_RUN:-${Z2K_INSTA_HOSTS_FILE%/*}}/meta-refresh.lock"
    mkdir -p "${_lock%/*}" || exit 1
    if command -v flock >/dev/null 2>&1; then
        exec 9>"$_lock.flock"
        flock -n 9 || exit 1
    else
        if ! (set -C; printf '%s\n' "$$" > "$_lock") 2>/dev/null; then
            log "обновление DNS Meta уже выполняется"
            exit 1
        fi
        refresh_lock=$_lock
    fi
    if ! z2k_ow_insta_prepare; then
        log "OpenWrt dnsmasq host-record backend is unavailable"
        exit 1
    fi
    INSTA_BACKEND="openwrt"
    static_hosts="$HOSTS i.instagram.com"
    observed_hosts=''
    if [ -f "$Z2K_META_HOSTS_FILE" ] && [ ! -L "$Z2K_META_HOSTS_FILE" ]; then
        observed_hosts=$(head -c 4096 "$Z2K_META_HOSTS_FILE" | z2k_ow_meta_names | head -n 14)
    fi
    if [ "$mode" = retry ]; then
        HOSTS=$(head -c 4096 "$Z2K_META_PENDING" | z2k_ow_meta_names |
            awk -v pool="$static_hosts $observed_hosts" '
                BEGIN {n=split(pool,h,/[[:space:]]+/); for(i=1;i<=n;i++) eligible[h[i]]=1}
                $1 in eligible' | head -n 29)
        [ -n "$HOSTS" ] || exit 0
    else
        HOSTS=$(printf '%s\n' $static_hosts $observed_hosts | awk '
            BEGIN {bytes=12}
            !seen[$0]++ && n<32 && bytes+length($0)+2+(n>0)<=2048 {
                print; bytes+=length($0)+2+(n>0); n++
            }')
    fi
elif ! command -v ndmc >/dev/null 2>&1; then
    log "ndmc not found — not on Keenetic, exit"
    exit 0
fi

insta_show_running_config() {
    if [ "$INSTA_BACKEND" = openwrt ]; then
        z2k_ow_insta_show_running_config
    else
        LD_LIBRARY_PATH= ndmc -c "show running-config" 2>/dev/null
    fi
}
insta_remove_host() {
    if [ "$INSTA_BACKEND" = openwrt ]; then
        z2k_ow_insta_remove_host "$1" "$2"
    else
        LD_LIBRARY_PATH= ndmc -c "no ip host $1 $2"
    fi
}
insta_add_host() {
    if [ "$INSTA_BACKEND" = openwrt ]; then
        z2k_ow_insta_add_host "$1" "$2"
    else
        LD_LIBRARY_PATH= ndmc -c "ip host $1 $2"
    fi
}

# 3. Сторожа «ноль записей = пользователь сам всё вычистил» здесь больше НЕТ.
#
# Он появился, когда отказ через меню [I] ещё нигде не записывался, и был
# единственным способом не воскрешать удалённое. С 23.08.2026 (issue #39) отказ
# пишется флагом Z2K_INSTA_DNS=0, и его проверка стоит выше — это решение
# пользователя, а не догадка. Установка к тому моменту уже прошивала записи
# заново при их отсутствии; рефреш остался последним местом со старой догадкой.
#
# Цена догадки — поле 15.09.2026: у человека записи пропали (не через [I]:
# флаг остался 1), и рефреш каждый раз выходил на первом шаге, не обращаясь к
# VPS. Instagram не открывался, а вернуть адреса могла только ручная затравка.
# Теперь пропавшие записи прописываются заново при первом удачном обращении.
existing=$(insta_show_running_config \
    | awk '/^ip host/ && ($3 ~ /(^|\.)instagram\.com$/ || $3 ~ /(^|\.)cdninstagram\.com$/ || $3 == "static.xx.fbcdn.net" || $3 == "scontent.xx.fbcdn.net" || $3 ~ /(^|\.)whatsapp\.(com|net)$/) {print}')
if [ -z "$existing" ]; then
    log "для управляемых доменов нет записей. Новые записи появятся после проверки адресов"
else
    log "found existing ip host records: $(printf '%s\n' "$existing" | wc -l | tr -d ' ')"
fi

# 4–7. Запрашиваем адреса по HMAC-контракту upstream.
insta_resolve_via_vps() {
    local body='{"hosts":[' separator='' h sig response meta_host meta_answer
    for h in $HOSTS; do
        body="${body}${separator}\"${h}\""
        separator=,
    done
    body="${body}]}"
    if [ "$INSTA_BACKEND" = openwrt ]; then
        meta_host="$RELAY_IP.nip.io"
        response=$(curl -fsS --noproxy '*' --max-time 15 --max-filesize 65536 \
            --resolve "$meta_host:9443:$RELAY_IP" -H 'Content-Type: application/json' \
            --data "$body" "https://$meta_host:9443/resolve" 2>>"$LOG") || response=
        if [ -n "$response" ]; then
            meta_answer=$(decode_meta_response "$response") && [ -n "$meta_answer" ] && { printf '%s\n' "$meta_answer"; return 0; }
        fi
    fi
    sig=$(printf '%s' "$body" | openssl dgst -sha256 -hmac "$SECRET" -hex 2>/dev/null | awk '{print $NF}')
    [ -n "$sig" ] || return 1

    response=$(curl -fsS --noproxy '*' --max-time 15 --max-filesize 65536 --resolve "$RELAY_HOST:443:$RELAY_IP" -X POST "$RELAY_URL" \
        -H "Content-Type: application/json" -H "X-Z2K-Auth: $sig" \
        --data "$body" 2>>"$LOG") || return 1
    if [ "$INSTA_BACKEND" = openwrt ]; then
        decode_meta_response "$response"
    else
        decode_resolver_response "$response"
    fi
}

decode_meta_response() {
    # Проверяем весь JSON-конверт до публикации результатов. Массивы содержат строки IPv4.
    printf '%s\n' "$1" | awk -v hosts="$HOSTS" '
        BEGIN {n=split(hosts,h,/[[:space:]]+/); for(i=1;i<=n;i++) requested[h[i]]=1}
        {json=json $0}
        END {
            n=split(json,parts,"\""); json=""
            for(i=1;i<=n;i++) {
                if(i%2) gsub(/[[:space:]]/,"",parts[i])
                json=json (i==1 ? "" : "\"") parts[i]
            }
            if (!sub(/^\{"results":\{/,"",json) || !sub(/\}\}$/,"",json)) exit 1
            while (json!="") {
                if (!match(json,/^"[a-zA-Z0-9.-]+":(\[("[^"\\]*"(,"[^"\\]*")*)?\]|null)/)) exit 1
                entry=substr(json,1,RLENGTH); json=substr(json,RLENGTH+1)
                if (json!="" && (!sub(/^,/,"",json) || json=="")) exit 1
                n=split(entry,fields,"\""); host=fields[2]
                if (!(host in requested)) continue
                for(i=4;i<=n;i+=2) {
                    if (split(fields[i],p,".")!=4) continue
                    for (j=1;j<=4;j++) if (p[j] !~ /^(0|[1-9][0-9]?[0-9]?)$/ || p[j]>255) break
                    if (j==5 && !seen[host SUBSEP fields[i]]++ && count[host]++<8) print host, fields[i]
                }
            }
        }'
}

decode_resolver_response() {
    printf '%s' "$1" | grep -q '"results"[[:space:]]*:[[:space:]]*{' || return 1

    # В ответе results содержит по одному массиву IPv4-адресов на домен.
    printf '%s' "$1" | tr -d '\r\n' \
        | sed -e 's/.*"results"[[:space:]]*:[[:space:]]*{//' -e 's/\][[:space:]]*,/\n/g' \
        | awk -v hosts="$HOSTS" '
        BEGIN { n = split(hosts, names, /[[:space:]]+/); for (i=1; i<=n; i++) allowed[names[i]]=1 }
        {
            n1 = index($0, "\"")
            if (n1 == 0) next
            rest = substr($0, n1+1)
            n2 = index(rest, "\"")
            if (n2 == 0) next
            host = substr(rest, 1, n2-1)
            if (!allowed[host] || !match(rest, /\[[^]]*/)) next
            ips = substr(rest, RSTART + 1, RLENGTH - 1)
            gsub(/["[:space:]]/, "", ips)
            n = split(ips, arr, ",")
            for (i=1; i<=n; i++) {
                if (arr[i] !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) continue
                split(arr[i], octets, ".")
                if (octets[1] < 256 && octets[2] < 256 && octets[3] < 256 && octets[4] < 256)
                    print host "\t" arr[i]
            }
        }'
}

# 7b. Отсеять адреса вне диапазонов Meta.
#
# До этого единственной проверкой ответа было «строка похожа на IPv4» — то есть
# кто владеет VPS, тот и решал, куда резолвится instagram.com у всех, кто включил
# эту функцию (issue #28). Теперь адрес обязан лежать внутри блока, выделенного
# Meta; иначе он просто не применяется, а прежняя запись остаётся нетронутой.
#
# Список — выделения RIR (AS32934), а не отдельные анонсы: они меняются годами,
# поэтому список не протухает между релизами. Сравнение без побитовых операций —
# busybox awk их не гарантирует, поэтому делим на 2^(32-len).
# Проверка по диапазонам ВЛАДЕЛЬЦА домена. Разбивка по семействам заведена
# 19.08.2026 под 4pda (Cloudflare) и осталась после его снятия: сейчас семейство
# одно, но структура нужная — общий список на всех разрешил бы увести
# instagram.com на чужой диапазон, то есть снял бы ровно ту защиту, ради которой
# проверка и делалась (issue #28).
META_RANGES="${ZAPRET2_DIR:-/opt/zapret2}/lists/meta-ranges.txt"
CF_RANGES="${ZAPRET2_DIR:-/opt/zapret2}/lists/cloudflare-ranges.txt"

# Какой файл диапазонов сторожит этот хост. Новый домен вне Meta — добавить
# сюда ветку и завести его список в lists/, а не расширять общий.
ranges_for_host() {
    case "$1" in
        *) printf '%s' "$META_RANGES" ;;
    esac
}

probe_dir=$(mktemp -d) || exit 1
: > "$probe_dir/failed"

filter_by_ranges() {
    # $1 - строки "хост адрес", $2 - файл диапазонов
    printf '%s\n' "$1" | awk -v rf="$2" -v failures="${3:-}" '
        function ip2n(s,  a) { split(s, a, "."); return ((a[1]*256+a[2])*256+a[3])*256+a[4] }
        BEGIN {
            # Не все сборки BusyBox awk поддерживают оператор степени.
            width[32] = 1
            for (i=31; i>=0; i--) width[i] = width[i+1]*2
            n = 0
            while ((getline line < rf) > 0) {
                if (line ~ /^[[:space:]]*#/ || line ~ /^[[:space:]]*$/) continue
                if (split(line, p, "/") != 2 || p[2] !~ /^[0-9]+$/ || p[2]>32) continue
                n++; net[n] = ip2n(p[1]); span[n] = width[p[2]+0]
            }
            close(rf)
        }
        NF == 2 {
            v = ip2n($2); ok = 0
            for (i = 1; i <= n; i++) {
                d = span[i]
                if (int(v / d) == int(net[i] / d)) { ok = 1; break }
            }
            if (ok) print
            else {
                print "REJECT\t" $1 "\t" $2 > "/dev/stderr"
                if (failures != "") print $1, $2 >> failures
            }
        }' 2>>"$LOG"
}

parsed=$(insta_resolve_via_vps) || parsed=
if [ -n "$parsed" ]; then
    log "источник адресов: VPS upstream ($RELAY_IP)"
fi
if [ "$INSTA_BACKEND" = openwrt ]; then
    [ -s "$META_RANGES" ] || { log "нет списка диапазонов Meta"; exit 1; }
    # Резервный DoH нужен только именам без подходящего ответа VPS.
    covered=$(filter_by_ranges "$parsed" "$META_RANGES")
    missing_hosts=$(printf '%s\n' $HOSTS | awk -v covered="$covered" '
        BEGIN {
            n=split(covered, fields, /[[:space:]]+/)
            for(i=1;i<=n;i+=2) have[fields[i]]=1
        }
        !($1 in have)')
    if [ -n "$missing_hosts" ]; then
        fallback=$(z2k_ow_insta_resolve_hosts $missing_hosts 2>>"$LOG") || fallback=
        parsed="$(printf '%s\n%s\n' "$parsed" "$fallback" | grep .)"
    fi
elif [ -z "$parsed" ]; then
    log "FAIL: источники не вернули адреса для проверки"
    exit 1
fi

filtered=""
checked=0
for _rf in "$META_RANGES" "$CF_RANGES"; do
    [ -s "$_rf" ] || { log "WARN: $_rf отсутствует — хосты этого семейства не применяются"; continue; }
    checked=1
    # read без IFS= режет по ЛЮБОМУ пробельному: строки приходят разделёнными
    # табом, и срез по пробелу (${line%% *}) оставлял бы в имени хоста весь
    # остаток строки — тогда ни один case не совпадал и всё уходило в проверку
    # по диапазонам Meta, где адреса Cloudflare законно отбраковывались.
    _subset=$(printf '%s\n' "$parsed" | while read -r _h _ip _rest; do
        [ -n "$_h" ] && [ -n "$_ip" ] || continue
        [ "$(ranges_for_host "$_h")" = "$_rf" ] && printf '%s %s\n' "$_h" "$_ip"
    done)
    [ -n "$_subset" ] || continue
    _keep=$(filter_by_ranges "$_subset" "$_rf" "$probe_dir/failed")
    [ -n "$_keep" ] && filtered=$(printf '%s\n%s' "$filtered" "$_keep")
done
filtered=$(printf '%s\n' "$filtered" | grep -c . >/dev/null 2>&1 && printf '%s\n' "$filtered" | grep . || true)

if [ "$checked" = 1 ]; then
    rejected=$(printf '%s\n' "$parsed" | awk 'NF {n++} END {print n+0}')
    kept=$(printf '%s\n' "$filtered" | awk 'NF {n++} END {print n+0}')
    if [ "$kept" = 0 ] && [ "$INSTA_BACKEND" != openwrt ]; then
        log "FAIL: ни один адрес не попал в разрешённые диапазоны — ответ подозрительный, записи не трогаем"
        exit 1
    fi
    [ "$kept" -lt "$rejected" ] && log "часть адресов вне разрешённых диапазонов отброшена ($kept из $rejected принято)"
    parsed="$filtered"
else
    log "WARN: файлов диапазонов нет — адреса применяются без проверки принадлежности"
fi

# --- Живая проба адреса ------------------------------------------------------
#
# Резолвер отдаёт и рабочие адреса, и заблокированные, вперемешку. Больше того,
# даже внутри рабочего диапазона не каждый адрес обслуживает нужный SNI: из
# шести проверенных 2026-08-05 ответили два. Значит прописывать то, что вернул
# DNS, нельзя — пин мёртвого адреса ХУЖЕ отсутствия пина, потому что своим
# резолвом человек мог бы получить рабочий.
#
# Проба идёт с самого роутера, мимо обхода. Это проверено: вердикт совпал с тем,
# что видит клиент (57.144.245.32 и 57.145.5.32 — ответ, 57.144.249.32 и
# 157.240.253.60 — тишина), то есть проба не врёт в ту сторону, где мы отбросили
# бы годный адрес.
# 3 с, а не 6. Замерено на живой сети: отвечающий узел Meta укладывается в
# 0,3 с, а молчащий адрес (157.240.0.60, 57.144.249.32 — TCP не соединяется
# вовсе, time_connect=0) выбирает таймаут целиком, сколько его ни поставь.
# То есть лишние секунды покупают только ожидание на мёртвом адресе. Запас
# десятикратный: роутер медленнее ноутбука, но не в двадцать раз.
#
# Если адрес всё же не успел — не страшно: он просто не попадёт в пин, а
# прежние записи останутся нетронутыми (см. filter_alive ниже).
PROBE_TIMEOUT="${Z2K_IP_PROBE_TIMEOUT:-3}"
PROBE_MAX_TRY="${Z2K_IP_PROBE_MAX_TRY:-0}"

# У c10r сертификат *.instagram.com не покрывает две метки перед доменом.
# Только для этого имени проверяем доступность без проверки сертификата,
# и только при наличии списка Meta, через который адреса уже отфильтрованы.
# Для остальных имён и загрузки ответа резолвера проверка TLS остаётся строгой.
probe_ip_alive() {   # host ip
    [ "${Z2K_IP_PROBE:-1}" = 1 ] || return 0
    local host="$1" ip="$2" path=/ expected='' marker='' digest='' result
    set --
    case "$host" in
        static.xx.fbcdn.net)
            path=/rsrc.php/y1/r/ay1hV6OlegS.ico
            digest=8924f44d76426a340b105cbdc5b93678c6b772e847b393f2568d94847c0d8d80 ;;
        static.cdninstagram.com)
            path=/rsrc.php/yr/r/rzWiSjZRxk5.webp
            digest=5ea73220ab5bda046e21d3f0cba26eafadeb3cc2bbd07a91978774048c84b6ee ;;
        scontent.*)
            # The media handler recognises an unsigned object request.
            path=/z2k-media-probe; expected=403; marker='Unsigned URL' ;;
        graph.instagram.com) expected=400; marker='"IGApiException"' ;;
        i.instagram.com) expected=any ;;
        graph.whatsapp.com) expected=500; marker='"WAApiException"' ;;
        instagram.com) expected='301 https://www.instagram.com/' ;;
        api.instagram.com) path=/robots.txt; expected='301 https://api.instagram.com/robots.txt/' ;;
        www.instagram.com) path=/robots.txt; expected=200; marker='data on Instagram' ;;
        web.whatsapp.com) path=/robots.txt; expected=200; marker='Allow: /accept' ;;
        www.whatsapp.com|v.whatsapp.com) expected=200; marker="https://$host" ;;
        instagram.c10r.instagram.com)
            [ ! -s "$META_RANGES" ] || set -- -k
            expected=404; marker='<title>4xx Client Error</title>' ;;
        *) [ "$INSTA_BACKEND" = openwrt ] || return 1; expected=any ;;
    esac
    result=$(curl -s --noproxy '*' "$@" -m "$PROBE_TIMEOUT" --max-filesize 4194304 \
        --resolve "$host:443:$ip" -o "$probe_dir/body" -w '%{http_code} %{redirect_url}' \
        "https://$host$path") || {
        case "$?" in 7|28|35|52|55|56) return 2 ;; *) return 1 ;; esac
    }
    result=${result% }
    if [ "$expected" = any ]; then
        # Для нового CDN проверяем TLS имени и наличие ответа HTTP.
        case "$result" in [1-5][0-9][0-9]*) return 0 ;; *) return 1 ;; esac
    elif [ -n "$digest" ]; then
        [ "$result" = 200 ] && [ "$(sha256sum "$probe_dir/body" | cut -d' ' -f1)" = "$digest" ]
    else
        [ "$result" = "$expected" ] && { [ -z "$marker" ] || grep -Fq "$marker" "$probe_dir/body"; }
    fi
}

: > "$probe_dir/working"
: > "$probe_dir/tried"
# First collect directly verified pairs for every name, including later donors.
filter_alive() {
    local host="$1" ip verdict
    while read -r ip; do
        if probe_ip_alive "$host" "$ip"; then
            printf '%s %s\n' "$host" "$ip" >> "$probe_dir/working"
        else
            verdict=$?
            printf '%s %s\n' "$host" "$ip" >> "$probe_dir/failed"
            log "проба не прошла: $host $ip"
            # A transport failure says nothing about which service the IP hosts.
            # Retry it in pass two if another host independently confirms the IP.
            [ "$verdict" != 2 ] || continue
        fi
        printf '%s %s\n' "$host" "$ip" >> "$probe_dir/tried"
    done
}
for h in $HOSTS; do
    printf '%s\n' "$parsed" | awk -v h="$h" -v limit="$PROBE_MAX_TRY" \
        '$1==h && !seen[$2]++ && (!limit || n++ < limit) {print $2}' | filter_alive "$h"
done

# Only verified, range-checked donors may fill vacant slots.
changes=0
touched_ips=""
INSTA_UPDATED_HOSTS=""
INSTA_NEW_RECORDS=""
INSTA_HOSTS_BACKUP=""
: > "$probe_dir/pending"
renewed_observed=0
if [ "$INSTA_BACKEND" = openwrt ]; then
    INSTA_HOSTS_BACKUP="${Z2K_INSTA_HOSTS_FILE}.z2k-backup.$$"
    cp -p "$Z2K_INSTA_HOSTS_FILE" "$INSTA_HOSTS_BACKUP" || {
        log "FAIL: не удалось сохранить текущие dnsmasq записи перед refresh"
        exit 1
    }
fi
for h in $HOSTS; do
    dynamic=0
    if [ "$INSTA_BACKEND" = openwrt ]; then
        case " $static_hosts " in *" $h "*) ;; *) dynamic=1 ;; esac
    fi
    new_ips=$(awk -v h="$h" '$1==h {print $2}' "$probe_dir/working")
    if [ "${Z2K_IP_PROBE:-1}" != 1 ]; then
        # Preserve the old limit only in the explicit, unverified mode.
        new_ips=$(printf '%s\n' "$new_ips" | head -n "${Z2K_IP_PROBE_KEEP:-2}")
    fi
    missing=$(awk -v h="$h" '$1==h && !seen[$2]++ {n++} END {print n+0}' "$probe_dir/failed")
    # Если резолвер не вернул адрес, для восстановления имени нужен один рабочий адрес.
    if [ -z "$new_ips" ] && [ "$missing" -eq 0 ]; then missing=1; fi
    if [ "$dynamic" = 0 ] && [ "$missing" -gt 0 ] && [ "${Z2K_IP_PROBE:-1}" = 1 ] && [ -s "$(ranges_for_host "$h")" ]; then
        candidates=$(awk -v h="$h" 'FILENAME==ARGV[1] {if ($1==h) seen[$2]=1; next}
            !seen[$2]++ {print h, $2}' "$probe_dir/tried" "$probe_dir/working")
        for ip in $(filter_by_ranges "$candidates" "$(ranges_for_host "$h")" | awk '{print $2}'); do
            probe_ip_alive "$h" "$ip" || continue
            # The c10r alias has a mismatched certificate and a generic 404.
            # Also require a strictly verified Instagram service on a borrowed IP.
            if [ "$h" = instagram.c10r.instagram.com ]; then
                probe_ip_alive www.instagram.com "$ip" || continue
            fi
            new_ips="${new_ips:+$new_ips }$ip"
            log "резерв: $h $ip"
            missing=$((missing - 1))
            [ "$missing" -gt 0 ] || break
        done
    fi
    if [ -z "$new_ips" ]; then
        printf '%s\n' "$h" >> "$probe_dir/pending"
        log "skip $h: нет проверенной замены — прежние записи оставлены"
        continue
    fi
    old_ips=$(insta_show_running_config \
        | awk -v host="$h" '/^ip host/ && $3==host {print $4}')

    suffix=''
    if [ "$dynamic" = 1 ]; then
        # В динамическом окне заменяем и снимаем только записи с нашей отметкой.
        if awk -v h="$h" '$2==h && !(NF==4 && $3=="#" && $4=="z2ow-meta-observed") {found=1} END {exit !found}' \
            "$Z2K_INSTA_HOSTS_FILE"; then continue; fi
        suffix=' # z2ow-meta-observed'
        renewed_observed=1
    fi
    if [ "$(printf '%s\n' $new_ips | sort -u)" = "$(printf '%s\n' "$old_ips" | sort -u)" ]; then
        log "unchanged $h"
        continue
    fi

    if [ "$INSTA_BACKEND" = openwrt ]; then
        INSTA_UPDATED_HOSTS="$INSTA_UPDATED_HOSTS $h"
        for ip in $new_ips; do
            INSTA_NEW_RECORDS="${INSTA_NEW_RECORDS}${INSTA_NEW_RECORDS:+
}$ip $h$suffix"
            log "  + $h $ip"
        done
        for ip in $old_ips; do touched_ips="$touched_ips $ip"; done
        changes=$((changes + 1))
        continue
    fi

    old_list=$(printf '%s\n' "$old_ips" | tr '\n' ' ')
    new_list=$(printf '%s ' $new_ips)
    # Install missing replacements first. At the Keenetic record limit an add
    # can fail; keep the previous entries and retry on the next refresh.
    added_ok=1
    for ip in $new_ips; do
        case " $old_list" in *" $ip "*) continue ;; esac
        if insta_add_host "$h" "$ip" >/dev/null 2>&1; then
            log "  + $h $ip"
            changes=$((changes + 1))
        else
            log "  FAIL add $h $ip"
            added_ok=0
        fi
    done
    [ "$added_ok" = 1 ] || continue
    for ip in $old_ips; do
        case " $new_list" in *" $ip "*) continue ;; esac
        if insta_remove_host "$h" "$ip" >/dev/null 2>&1; then
            log "  - $h $ip"
            changes=$((changes + 1))
            touched_ips="$touched_ips $ip"
        else
            log "  FAIL remove $h $ip"
        fi
    done
done

if [ "$INSTA_BACKEND" = openwrt ] && [ "$mode" = refresh ] && [ "$renewed_observed" = 1 ]; then
    retired=$(awk -v keep="$observed_hosts" '
        BEGIN {n=split(keep, names, /[[:space:]]+/); for(i=1;i<=n;i++) retained[names[i]]=1}
        NF==4 && $3=="#" && $4=="z2ow-meta-observed" && !retained[$2] {print $2, $1}
    ' "$Z2K_INSTA_HOSTS_FILE")
    if [ -n "$retired" ]; then
        INSTA_UPDATED_HOSTS="$INSTA_UPDATED_HOSTS $(printf '%s\n' "$retired" | awk '!seen[$1]++ {print $1}')"
        touched_ips="$touched_ips $(printf '%s\n' "$retired" | awk '{print $2}')"
        changes=$((changes + 1))
    fi
fi

# 9. Persist & flush conntrack on dropped IPs so apps don't ride dead paths.
if [ "$changes" -gt 0 ]; then
    if [ "$INSTA_BACKEND" = openwrt ]; then
        if z2k_ow_insta_replace_hosts "$INSTA_UPDATED_HOSTS" "$INSTA_NEW_RECORDS" \
            && z2k_ow_insta_commit >/dev/null 2>&1; then
            log "dnsmasq host records atomically replaced and reloaded"
        else
            if z2k_ow_insta_restore_hosts "$INSTA_HOSTS_BACKUP"; then
                z2k_ow_insta_commit >/dev/null 2>&1 || true
                log "FAIL: dnsmasq refresh failed; previous host records restored"
            else
                log "FAIL: dnsmasq refresh failed and previous host records could not be restored"
                exit 1
            fi
            printf '%s\n' $HOSTS > "$probe_dir/pending"
            changes=0
        fi
    elif LD_LIBRARY_PATH= ndmc -c "system configuration save" >/dev/null 2>&1; then
        log "ndmc config saved"
    else
        log "WARN: ndmc config save failed"
    fi
    current=$(insta_show_running_config) || current=
    for ip in $(printf '%s\n' $touched_ips | sort -u); do
        [ -n "$current" ] || break
        if printf '%s\n' "$current" | awk -v ip="$ip" '$1=="ip" && $2=="host" && $4==ip {used=1} END {exit !used}'; then
            continue
        fi
        if [ "$INSTA_BACKEND" = openwrt ]; then
            z2k_ow_insta_flush_ip "$ip" >/dev/null 2>&1 || true
        else
            conntrack -D -d "$ip" >/dev/null 2>&1 || true
        fi
    done
    log "conntrack flushed for old IPs"
fi

if [ "$INSTA_BACKEND" = openwrt ] && [ -n "$INSTA_HOSTS_BACKUP" ]; then
    rm -f "$INSTA_HOSTS_BACKUP"
    if [ ! -s "$probe_dir/pending" ]; then
        rm -f "$Z2K_META_PENDING" || exit 1
    elif [ "$mode" = refresh ] || ! cmp -s "$probe_dir/pending" "$Z2K_META_PENDING"; then
        _pending_tmp=$(mktemp "${Z2K_META_PENDING}.XXXXXX") || exit 1
        if ! cat "$probe_dir/pending" > "$_pending_tmp" || ! mv -f "$_pending_tmp" "$Z2K_META_PENDING"; then
            rm -f "$_pending_tmp"
            exit 1
        fi
    fi
fi

if [ "$INSTA_BACKEND" = openwrt ] && [ -x "$ZAPRET2_DIR/z2k-agh-sync.sh" ]; then
    Z2K_ROOT="$ZAPRET2_DIR" Z2K_STATE="${Z2K_STATE:-/etc/z2k/state}" \
        sh "$ZAPRET2_DIR/z2k-agh-sync.sh" sync >/dev/null 2>&1 || \
        log "WARN: не удалось синхронизировать принадлежащие z2ow rewrites AdGuard Home"
fi

log "=== refresh done: $changes host(s) updated ==="
exit 0
