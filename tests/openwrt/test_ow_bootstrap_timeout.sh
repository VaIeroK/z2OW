#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT HUP INT TERM
mkdir -p "$TEMP/bin"

cat > "$TEMP/bin/curl" <<'SH'
#!/bin/sh
[ "$1" != --version ] || exit 0
printf '%s\n' "$*" > "$Z2K_TEST_CURL_ARGS"
[ "${Z2K_TEST_CURL_TRANSFER_FAIL:-0}" != 1 ]
SH
cat > "$TEMP/bin/wget" <<'SH'
#!/bin/sh
printf '%s\n' "$*" > "$Z2K_TEST_WGET_ARGS"
SH
chmod +x "$TEMP/bin/curl" "$TEMP/bin/wget"

grep -qF 'if command -v wget >/dev/null 2>&1; then' "$ROOT/scripts/openwrt/install.sh" \
    || { echo "Bootstrap не проверяет наличие wget перед установкой curl" >&2; exit 1; }
grep -qF 'if [ -z "$_bootstrap_download_tool" ]; then' "$ROOT/scripts/openwrt/install.sh" \
    || { echo "Bootstrap устанавливает curl только при отсутствии загрузчика" >&2; exit 1; }

BLOCK="$(sed -n '/^download() {$/,/^}$/p' "$ROOT/scripts/openwrt/install.sh")"
[ -n "$BLOCK" ] || { echo "Не найдена production-настройка curl downloader" >&2; exit 1; }

PATH="$TEMP/bin:$PATH"
Z2K_TEST_CURL_ARGS="$TEMP/curl-args"
Z2K_TEST_WGET_ARGS="$TEMP/wget-args"
export PATH Z2K_TEST_CURL_ARGS Z2K_TEST_WGET_ARGS
eval "$BLOCK"
download https://example.invalid/openwrt-rootfs.tar.gz "$TEMP/archive"

ARGS="$(cat "$TEMP/curl-args")"
case " $ARGS " in
    *" --connect-timeout 10 "*) ;;
    *) echo "Ожидался DNS/connect timeout curl 10 секунд, получено: $ARGS" >&2; exit 1 ;;
esac
case " $ARGS " in
    *" --max-time 600 "*) ;;
    *) echo "Ожидался общий лимит curl 600 секунд, получено: $ARGS" >&2; exit 1 ;;
esac
[ ! -e "$TEMP/wget-args" ] || { echo "Bootstrap выбрал wget вместо curl" >&2; exit 1; }
download https://example.invalid/UPDATES.json "$TEMP/manifest" 30

ARGS="$(cat "$TEMP/curl-args")"
case " $ARGS " in
    *" --max-time 30 "*) ;;
    *) echo "Ожидался лимит curl 30 секунд для манифеста, получено: $ARGS" >&2; exit 1 ;;
esac
Z2K_TEST_CURL_TRANSFER_FAIL=1 download https://example.invalid/UPDATES.json "$TEMP/fallback" 30
grep -qF "$TEMP/fallback https://example.invalid/UPDATES.json" "$TEMP/wget-args" \
    || { echo "Bootstrap не переключился на wget после сбоя запроса curl" >&2; exit 1; }
echo "SUITE[ow-bootstrap-timeout]: pass=2 fail=0"
