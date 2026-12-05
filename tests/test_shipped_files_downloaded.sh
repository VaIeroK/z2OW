#!/bin/sh
# tests/test_shipped_files_downloaded.sh — всё, что лежит в files/fake и
# files/lua, установка обязана скачать из нашего репозитория.
#
# Правило Марка (25.10.2026): неиспользуемого не возим, недостающее тянется
# обязательно и только с нашего репозитория. Неиспользуемое и
# незарегистрированное ловит test_blob_identifiers.sh; этот набор закрывает
# вторую половину — файл есть в репозитории и зарегистрирован, а установщик о
# нём не знает, и на свежей установке движок не находит блоб или модуль.
# Образцы OpenWrt входят в rootfs по карте доставки и регистрируются в OPT_BASE.
# POSIX sh.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
Z2K="$ROOT/z2k.sh"
MAP="$ROOT/lib/release_map.sh"
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '[PASS] %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '[FAIL] %s\n' "$1"; }

missing=""
blob_args=$(
    . "$ROOT/platform/openwrt/optbase.sh"
    Z2K_ZAPRET2_RUNTIME="$ROOT" Z2K_LUA_DIR="$ROOT/files/lua" Z2K_FAKE_DIR="$ROOT/files/fake" z2k_ow_optbase
)
. "$MAP"
for f in "$ROOT"/files/fake/*.bin; do
    [ -f "$f" ] || continue
    b=$(basename "$f")
    case " $blob_args " in
        *":@$f "*) ;;
        *) missing="$missing $b"; continue ;;
    esac
    Z2K_PLATFORM=openwrt z2k_install_paths "files/fake/$b" | grep -Fxq "/usr/lib/z2k/fake/$b" \
        || missing="$missing $b"
done
if [ -z "$missing" ]; then
    ok "все образцы OpenWrt зарегистрированы и входят в rootfs"
else
    no "образцы отсутствуют в регистрации или карте rootfs:$missing"
fi

missing=""
for f in "$ROOT"/files/lua/*.lua; do
    [ -f "$f" ] || continue
    b=$(basename "$f")
    grep -q "$b" "$Z2K" || missing="$missing $b"
done
if [ -z "$missing" ]; then
    ok "каждый модуль из files/lua есть в списке скачивания установки"
else
    no "модули есть в репозитории, но установка их не скачает:$missing"
fi

# Обновление: оба каталога должны быть в карте доставки на роутер.
grep -q 'files/fake/\*)' "$MAP" && ok "обновление знает, куда класть блобы" \
    || no "в release_map нет пути для files/fake"
grep -q 'files/lua/\*)' "$MAP" && ok "обновление знает, куда класть модули" \
    || no "в release_map нет пути для files/lua"

printf '\nPASSED: %d\nFAILED: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
