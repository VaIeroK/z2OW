#!/bin/sh
# Перенос ключей хостов и голосового пула перед запуском procd.
. "$(dirname "$0")/helper.sh"

_t_plan "ow-sld-state"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/z2k-ow-sld.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT INT TERM

export Z2K_STATE="$T/etc/z2k/state"
export STATE_FILE="$Z2K_STATE/state.tsv"
export Z2K_TMP="$T/tmp/z2k"
export Z2K_AUTOCIRCULAR_FALLBACK_OVERRIDE="$Z2K_TMP"
export Z2K_AUTOCIRCULAR_LEGACY_FALLBACK_OVERRIDE="$T/legacy/z2k-autocircular-state.tsv"
mkdir -p "$Z2K_STATE" "$Z2K_TMP" "$(dirname "$Z2K_AUTOCIRCULAR_LEGACY_FALLBACK_OVERRIDE")" || exit 1
: > "$Z2K_STATE/domain-sld-v3.done" # p-88.27 уже мигрировал состояние.
. "$REPO/platform/openwrt/state.sh" || exit 1
_tab="$(printf '\t')"
_fallback="$Z2K_TMP/z2k-autocircular-state.tsv"
_cksum_data() { cksum "$1" | awk '{ print $1 " " $2 }'; }

printf 'rkn_tcp\tapi.discord.com|4\t2\t100\tfrozen\tgood.example\nquic\tcdn.discord.com|4\t3\t200\tauto\n' > "$STATE_FILE"
printf 'rkn_tcp\twww.discord.com|4\t6\t150\tfrozen\tnew.example\nrkn_tcp\tapi.discord.com|6\t5\t110\tauto\ndiscord_udp\tnohost\t1\t200\tfrozen\nrkn_tcp\t1.2.3.4|4\t1\t200\tauto\n' > "$_fallback"
printf 'quic\trr1.googlevideo.com|4\t2\t11\tauto\n' >> "$STATE_FILE"
printf 'quic\trr2.googlevideo.com|4\t3\t12\tfrozen\n' >> "$_fallback"
printf 'rkn_tcp\tdiscord.com|4\t3\t80\tfrozen\tkeep.example\n' >> "$STATE_FILE"
printf 'quic\tdiscord.com|4\t2\t90\tfrozen\nquic\t2001:db8::1|6\t4\t88\tauto\n' >> "$STATE_FILE"
printf 'quic\tdiscord.com|4\t2\t90\tauto\ncustom\ta.example.net|4\t2\t10\tfrozen\n' >> "$_fallback"
printf 'yt_tcp\tytimg.com|4\t9\t101\tfrozen\ncustom\tI.YTIMG.COM.|6\t2\t90\tfrozen\n' >> "$STATE_FILE"
printf 'quic\tcdn.ytimg.com\t4\t90\tauto\n' >> "$_fallback"
chmod 640 "$STATE_FILE" "$_fallback"
cp "$STATE_FILE" "$T/original-primary"
cp "$_fallback" "$T/original-fallback"

if z2k_ow_migrate_host_state; then _t_ok; else _t_bad "merge/migration failed"; fi
assert_contains "прежнее закрепление домена важнее нового закрепления поддомена" "$STATE_FILE" "rkn_tcp${_tab}discord.com|4${_tab}3${_tab}80${_tab}frozen${_tab}keep.example"
assert_contains "семейства IP остаются независимыми" "$STATE_FILE" "rkn_tcp${_tab}discord.com|6${_tab}5${_tab}110${_tab}auto"
assert_contains "снятое в резервной копии закрепление не возвращается" "$STATE_FILE" "quic${_tab}discord.com|4${_tab}2${_tab}90${_tab}auto"
assert_contains "nohost untouched" "$STATE_FILE" "discord_udp${_tab}nohost${_tab}1"
assert_contains "IPv4 untouched" "$STATE_FILE" "rkn_tcp${_tab}1.2.3.4|4${_tab}1"
assert_contains "литерал IPv6 сохраняется" "$STATE_FILE" "quic${_tab}2001:db8::1|6${_tab}4"
assert_contains "полное имя в отдельном пуле сохраняется" "$STATE_FILE" "custom${_tab}a.example.net|4${_tab}2"
assert_eq "поддомены объединены внутри пула и семейства" "8" "$(awk '!/^#/ && NF {n++} END {print n+0}' "$STATE_FILE")"
if grep -qi 'ytimg[.]com' "$STATE_FILE" "$_fallback"; then
    _t_bad "сброс ytimg не охватил все пулы и семейства"
else
    _t_ok "сброс ytimg удалил также замки и старые ключи поддоменов"
fi
assert_contains "замок видеокэша не замораживает весь домен" "$STATE_FILE" "quic${_tab}googlevideo.com|4${_tab}3${_tab}12${_tab}auto"
assert_eq "persistent/fallback copies agree" "$(_cksum_data "$STATE_FILE")" "$(_cksum_data "$_fallback")"
assert_eq "primary backup preserved" "$(_cksum_data "$T/original-primary")" "$(_cksum_data "$STATE_FILE.pre-sld-v4")"
assert_eq "fallback backup preserved" "$(_cksum_data "$T/original-fallback")" "$(_cksum_data "$_fallback.pre-sld-v4")"
assert_eq "source mode preserved" "640" "$(stat -c '%a' "$STATE_FILE" 2>/dev/null)"
assert_file "completion marker" "$Z2K_HOST_STATE_MIGRATION_MARKER"

_before="$(cksum "$STATE_FILE")"
if z2k_ow_migrate_host_state; then _t_ok; else _t_bad "repeat migration failed"; fi
assert_eq "repeat is byte-idempotent" "$_before" "$(cksum "$STATE_FILE")"

rm -f "$Z2K_HOST_STATE_MIGRATION_MARKER"
cp "$STATE_FILE" "$T/before-lock"
printf '%s' "$(date +%s)" > "$_fallback.lock"
if z2k_ow_migrate_host_state; then _t_bad "busy fallback lock accepted"; else _t_ok; fi
assert_eq "busy migration leaves primary intact" "$(_cksum_data "$T/before-lock")" "$(_cksum_data "$STATE_FILE")"
assert_eq "busy migration leaves fallback intact" "$(_cksum_data "$T/before-lock")" "$(_cksum_data "$_fallback")"
assert_eq "busy migration writes no marker" "0" "$([ -f "$Z2K_HOST_STATE_MIGRATION_MARKER" ] && echo 1 || echo 0)"
rm -f "$_fallback.lock"

# Повтор после сбоя замены второй копии должен сохранить исходные снимки.
cp "$T/original-primary" "$STATE_FILE"
cp "$T/original-fallback" "$_fallback"
(
    mv() {
        case "$*" in *".sld.$$ $_fallback") return 1 ;; esac
        command mv "$@"
    }
    z2k_ow_migrate_host_state
) && _t_bad "сбой замены второй копии принят за успех"
assert_eq "после неполной замены нет маркера" "0" "$([ -f "$Z2K_HOST_STATE_MIGRATION_MARKER" ] && echo 1 || echo 0)"
z2k_ow_migrate_host_state || _t_bad "повтор после неполной замены"
assert_eq "повтор восстановил обе копии" "$_before" "$(cksum "$STATE_FILE")"
assert_eq "копии совпадают после повтора" "$(_cksum_data "$STATE_FILE")" "$(_cksum_data "$_fallback")"
assert_eq "снимок fallback не перезаписан" "$(_cksum_data "$T/original-fallback")" "$(_cksum_data "$_fallback.pre-sld-v4")"

# Номера изменившихся штатных слотов больше не считаются подтверждёнными.
rm -f "$Z2K_HOST_STATE_MIGRATION_MARKER"
export Z2K_OW_INSTALLED_RELEASE_FILE="$Z2K_STATE/installed-release"
export Z2K_EXTRA_STRATEGIES_RUNTIME="$T/custom"
mkdir -p "$Z2K_EXTRA_STRATEGIES_RUNTIME"
printf 'tag=p-88.27\nseq=205\n' > "$Z2K_OW_INSTALLED_RELEASE_FILE"
printf -- '--filter-tcp=443\n' > "$Z2K_EXTRA_STRATEGIES_RUNTIME/yt_tcp.txt"
printf 'rkn_tcp\tchanged.example|4\t4\t10\tfrozen\nrkn_tcp\tstable.example|4\t3\t11\tfrozen\nyt_tcp\tcustom.example|4\t2\t12\tfrozen\nother\tnotytimg.com|4\t2\t10\tfrozen\n' > "$STATE_FILE"
printf 'quic\tchanged.example|4\t18\t10\tfrozen\n' > "$_fallback"
z2k_ow_migrate_host_state || _t_bad "перенос сохранённых номеров p-88.27"
if grep -q 'changed.example' "$STATE_FILE"; then _t_bad "изменившиеся слоты остались закреплены"; else _t_ok; fi
assert_contains "неизменившийся слот сохранил замок" "$STATE_FILE" "rkn_tcp${_tab}stable.example|4${_tab}3${_tab}11${_tab}frozen"
assert_contains "пользовательский пул сохранил свою нумерацию" "$STATE_FILE" "yt_tcp${_tab}custom.example|4${_tab}2${_tab}12${_tab}frozen"
assert_contains "похожий домен не попал в сброс ytimg" "$STATE_FILE" "other${_tab}notytimg.com|4"
printf 'yt_tcp\tytimg.com|4\t11\t20\tfrozen\n' >> "$STATE_FILE"
z2k_ow_migrate_host_state || _t_bad "повтор после нового автоподбора ytimg"
assert_contains "новое закрепление ytimg пережило повторный старт" "$STATE_FILE" "yt_tcp${_tab}ytimg.com|4${_tab}11"
rm -f "$Z2K_OW_INSTALLED_RELEASE_FILE" "$Z2K_EXTRA_STRATEGIES_RUNTIME/yt_tcp.txt"

# The migration is called only after runtime preflight and before the procd
# core instance, through the existing OpenWrt state adapter.
SVC="$REPO/platform/openwrt/files/etc/init.d/z2k"
assert_contains "state adapter loaded" "$SVC" 'platform/openwrt/state.sh'
assert_contains "SLD migration called" "$SVC" 'z2k_ow_migrate_host_state || return 1'
_pre="$(grep -n 'z2k_ow_runtime_preflight' "$SVC" | head -1 | cut -d: -f1)"
_mig="$(grep -n 'z2k_ow_migrate_host_state || return 1' "$SVC" | head -1 | cut -d: -f1)"
_procd="$(grep -n 'procd_open_instance "z2k"' "$SVC" | head -1 | cut -d: -f1)"
if [ -n "$_pre" ] && [ -n "$_mig" ] && [ -n "$_procd" ] && [ "$_pre" -lt "$_mig" ] && [ "$_mig" -lt "$_procd" ]; then
    _t_ok
else
    _t_bad "lifecycle order must be preflight -> migration -> procd"
fi

# A pre-86.2 install may have only the old /tmp fallback. Migration must seed
# the new canonical persistent path, which the Lua runtime reads after upgrade.
rm -f "$STATE_FILE" "$_fallback" "$Z2K_AUTOCIRCULAR_LEGACY_FALLBACK_OVERRIDE" \
    "$STATE_FILE.pre-sld-v4" "$Z2K_AUTOCIRCULAR_LEGACY_FALLBACK_OVERRIDE.pre-sld-v4" \
    "$Z2K_HOST_STATE_MIGRATION_MARKER"
printf 'rkn_tcp\tlegacy.example.com\t7\t789\tauto\n' \
    > "$Z2K_AUTOCIRCULAR_LEGACY_FALLBACK_OVERRIDE"
if z2k_ow_migrate_host_state; then _t_ok; else _t_bad "legacy-only migration failed"; fi
assert_file "legacy-only migration creates persistent state" "$STATE_FILE"
assert_contains "legacy-only row reaches persistent state" "$STATE_FILE" \
    "rkn_tcp${_tab}example.com${_tab}7${_tab}789${_tab}auto"

# После объединения ручное снятие закрепления не возвращается из старой копии.
printf 'rkn_tcp\tlegacy.example.com\t4\t790\tfrozen\n' > "$Z2K_AUTOCIRCULAR_LEGACY_FALLBACK_OVERRIDE"
z2k_ow_migrate_host_state || _t_bad "повторный перенос"
assert_contains "устаревшая копия не меняет основную запись" "$STATE_FILE" \
    "rkn_tcp${_tab}example.com${_tab}7${_tab}789${_tab}auto"

export Z2K_EXTRA_STRATEGIES_RUNTIME="$T/custom"
mkdir -p "$Z2K_EXTRA_STRATEGIES_RUNTIME"
export NFQWS2_OPT='--lua-desync=circular:key=discord_udp:hostkey=z2k_nohost_key --lua-desync=fake:blob=stun:repeats=3:strategy=3 --lua-desync=udplen:increment=32:min=1200:max=1300:strategy=5 --new'
printf 'discord_udp\tnohost\t11\t8\tfrozen\nquic\trr1.googlevideo.com|4\t2\t11\tauto\n' > "$STATE_FILE"
printf 'discord_udp\tvoice.test|6\t7\t5\tfrozen\nquic\trr2.googlevideo.com|4\t3\t12\tauto\n' > "$_fallback"
printf -- '--filter-udp=1400\n' > "$Z2K_EXTRA_STRATEGIES_RUNTIME/discord_udp.txt"
z2k_ow_migrate_voice_state || _t_bad "перенос при ручной конфигурации"
assert_contains "номер ручной голосовой стратегии сохраняется" "$STATE_FILE" "discord_udp${_tab}nohost${_tab}11"
assert_eq "перенос штатного голоса ещё не выполнен" "0" "$([ -f "$Z2K_VOICE_STATE_MIGRATION_MARKER" ] && echo 1 || echo 0)"
rm -f "$Z2K_EXTRA_STRATEGIES_RUNTIME/discord_udp.txt"
z2k_ow_migrate_voice_state || _t_bad "перенос штатного голосового пула"
assert_contains "закреплённая голосовая стратегия 11 переносится на 2" "$STATE_FILE" \
    "discord_udp${_tab}nohost${_tab}2${_tab}8${_tab}frozen"
assert_contains "снятая голосовая стратегия возвращается в автоподбор" "$_fallback" \
    "discord_udp${_tab}voice.test|6${_tab}1${_tab}5${_tab}auto"
assert_contains "перенос голоса не перезаписывает записи других пулов" "$STATE_FILE" \
    "quic${_tab}rr1.googlevideo.com|4${_tab}2${_tab}11"
assert_contains "перенос голоса сохраняет разные копии остальных значений" "$_fallback" \
    "quic${_tab}rr2.googlevideo.com|4${_tab}3${_tab}12"
assert_file "штатный голосовой пул перенесён" "$Z2K_VOICE_STATE_MIGRATION_MARKER"

_t_done
