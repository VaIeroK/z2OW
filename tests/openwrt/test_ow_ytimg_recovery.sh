#!/bin/sh
# Проверяет реальный запуск адаптера с подменёнными DNS, HTTPS и procd.
. "$(dirname "$0")/helper.sh"
_t_plan "ow-ytimg-recovery"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT HUP INT TERM
export Z2K_ROOT="$REPO" Z2K_ETC="$T/etc" Z2K_TMP="$T/tmp"
export Z2K_CONFIG="$T/etc/config" Z2K_CORE_READY="$T/ready"
export Z2K_YTIMG_HOSTS_DIR="$T/hosts" Z2K_YTIMG_DNSMASQ_CONF_PREFIX="$T/dnsmasq.conf"
export Z2K_YTIMG_ETC_HOSTS="$T/etc/hosts" PROBE_LOG="$T/probes" SIGNAL_LOG="$T/signals"
export Z2K_YTIMG_NSLOOKUP_BIN="$T/bin/nslookup" Z2K_YTIMG_DATE_BIN="$T/bin/date"
export NOW=1000000 DIRECT=bad PIN=8.8.4.4 ORDINARY=bad
mkdir -p "$T/etc" "$T/bin" "$T/tmp" "$T/hosts" "$T/dns.d"
printf 'ENABLED=1\nZ2K_CATEGORY_YOUTUBE=1\n' > "$Z2K_CONFIG"
printf 'addn-hosts=%s\nconf-dir=%s\nno-resolv\nserver=10.10.10.1\n' "$T/hosts" "$T/dns.d" > "$T/dnsmasq.conf.cfg"
printf 'servers-file=%s\n' "$T/dns-upstreams" > "$T/dns.d/forward"
printf 'server=/ytimg.com/127.0.0.1#5453\n' > "$T/dns-upstreams"
: > "$Z2K_CORE_READY"
: > "$SIGNAL_LOG"
: > "$PROBE_LOG"

cat > "$T/bin/curl" <<'STUB'
#!/bin/sh
ip= output=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --resolve) ip=${2##*:}; shift 2 ;;
        -o) output=$2; shift 2 ;;
        *) shift ;;
    esac
done
printf 'HTTPS %s\n' "${ip:-DNS}" >> "$PROBE_LOG"
case "${ip:-DNS}" in
    "$PIN") ;;
    DNS) [ "$DIRECT" = ok ] || exit 7 ;;
    9.9.9.9) [ "$ORDINARY" = ok ] || exit 7 ;;
    1.0.0.1) printf 'тело HTML' > "$output"; printf '200'; exit 0 ;;
    *) exit 7 ;;
esac
printf '\377\330\377JPEG\377\331' > "$output"
printf '200'
STUB
cat > "$T/bin/nslookup" <<'STUB'
#!/bin/sh
printf 'DNS %s\n' "$*" >> "$PROBE_LOG"
case "$*" in
    *-port=5453*" 127.0.0.1") ips='9.9.9.9'
        [ "${ORDINARY:-}" != mixed ] || ips='9.9.9.9 192.168.0.4' ;;
    *' 1.1.1.1') ips='1.0.0.1 8.8.4.4' ;;
    *) exit 1 ;;
esac
printf 'Server: 1.1.1.1\nAddress: 1.1.1.1:53\n\nName: i.ytimg.com\n'
for ip in $ips; do printf 'Address: %s\n' "$ip"; done
STUB
cat > "$T/bin/ubus" <<'STUB'
#!/bin/sh
[ "$*" = 'call service signal {"name":"dnsmasq","signal":1}' ] || exit 2
printf 'HUP\n' >> "$SIGNAL_LOG"
[ "${SIGNAL_FAIL:-0}" = 0 ]
STUB
printf '#!/bin/sh\nprintf "%%s\\n" "$NOW"\n' > "$T/bin/date"
chmod 755 "$T/bin/"*
PATH="$T/bin:$PATH"; export PATH
record="$T/hosts/z2ow-ytimg"
run() { sh "$REPO/platform/openwrt/ytimg-check.sh" "$@"; }

DIRECT=ok run
assert_eq "рабочий DNS не меняет конфиг и не перезапускает dnsmasq" "0" "$(wc -l < "$SIGNAL_LOG")"
assert_eq "на исправной сети один HTTPS-запрос" "1" "$(wc -l < "$PROBE_LOG")"

run
assert_contains "временный адрес подтверждён JPEG" "$record" '8.8.4.4 i.ytimg.com'
assert_eq "установка отправила dnsmasq один SIGHUP" "1" "$(wc -l < "$SIGNAL_LOG")"
assert_eq "альтернативный адрес проверен дважды" "2" "$(grep -c '^HTTPS 8.8.4.4$' "$PROBE_LOG")"

NOW=1021600 run
assert_contains "адрес продлён при нерабочем обычном DNS" "$record" '# z2ow-ytimg-v1 1043200'
assert_contains "проверен настроенный DNS нужной зоны" "$PROBE_LOG" '-port=5453 i.ytimg.com 127.0.0.1'
assert_eq "продление не требует SIGHUP" "1" "$(wc -l < "$SIGNAL_LOG")"
NOW=1043200 ORDINARY=mixed run
assert_contains "смешанный ответ DNS не снимает запись" "$record" '8.8.4.4 i.ytimg.com'
NOW=1064800 ORDINARY=ok run
[ ! -e "$record" ] && _t_ok "восстановившийся DNS снял запись" || _t_bad "pin остался после восстановления"
assert_eq "снятие записи отправило SIGHUP" "2" "$(wc -l < "$SIGNAL_LOG")"

printf '192.0.2.1 i.ytimg.com\n' > "$T/hosts/user"
run
[ ! -e "$record" ] && _t_ok "ручная запись защищена" || _t_bad "ручная запись перекрыта"
assert_contains "ручной файл остался прежним" "$T/hosts/user" '192.0.2.1 i.ytimg.com'
rm -f "$T/hosts/user"

if SIGNAL_FAIL=1 run; then _t_bad "отказ SIGHUP замаскирован"; else _t_ok; fi
[ ! -e "$record" ] && _t_ok "отказ SIGHUP откатил запись" || _t_bad "после отказа осталась запись"
run
printf 'ENABLED=1\nZ2K_CATEGORY_YOUTUBE=0\n' > "$Z2K_CONFIG"
run
[ ! -e "$record" ] && _t_ok "отключение YouTube убрало собственную запись" || _t_bad "отключение оставило запись"
printf 'ENABLED=1\nZ2K_CATEGORY_YOUTUBE=1\n' > "$Z2K_CONFIG"
run
rm -f "$Z2K_CORE_READY"
run remove
[ ! -e "$record" ] && _t_ok "остановка службы убрала собственную запись" || _t_bad "остановка оставила запись"

_t_done
