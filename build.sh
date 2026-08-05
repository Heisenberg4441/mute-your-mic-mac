#!/bin/bash
# Собирает MicMute.app и CLI micmutectl. Без sudo, без Xcode-проекта.
#
#   ./build.sh             собрать в build/
#   ./build.sh --install   собрать и установить в /Applications
#   ./build.sh --dist      собрать и упаковать dist/MicMute-<версия>.zip для раздачи
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="${ROOT}/build"
APP="${BUILD}/MicMute.app"
DIST="${ROOT}/dist"

# Universal: у друзей могут быть и Intel-маки.
ARCHS=(arm64 x86_64)
# Ниже 13.0 не собирается: SMAppService (автозапуск) появился в macOS 13.
# Тулчейн по умолчанию целится в macOS 28, поэтому версию задаём явно всегда.
MIN_SYSTEM="13.0"

BUNDLE_ID="com.mihailkiselev.micmute"
# Версию можно задать снаружи — CI подставляет её из имени тега.
SHORT_VERSION="${MICMUTE_VERSION:-1.1}"
BUILD_VERSION="${MICMUTE_BUILD:-1}"

usage() {
    echo "использование: build.sh [--install | --dist]"
}

mode="build"
case "${1:-}" in
    "") ;;
    --install) mode="install" ;;
    --dist) mode="dist" ;;
    -h|--help) usage; exit 0 ;;
    *) echo "неизвестный аргумент: ${1}" >&2; usage >&2; exit 2 ;;
esac

command -v swiftc >/dev/null || {
    echo "✗ swiftc не найден — нужны Command Line Tools (xcode-select --install)" >&2
    exit 1
}

# Компилирует один выход под все архитектуры и склеивает через lipo.
build_universal() {
    local out="$1"; shift
    local slices=()
    local arch slice
    for arch in "${ARCHS[@]}"; do
        slice="${out}.${arch}"
        swiftc -O -target "${arch}-apple-macos${MIN_SYSTEM}" "$@" -o "${slice}"
        slices+=("${slice}")
    done
    lipo -create "${slices[@]}" -output "${out}"
    rm -f "${slices[@]}"
}

echo "→ компиляция: ${ARCHS[*]}, min macOS ${MIN_SYSTEM}"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS"

build_universal "${APP}/Contents/MacOS/MicMute" \
    "${ROOT}"/Sources/Core/*.swift "${ROOT}"/Sources/App/*.swift

build_universal "${BUILD}/micmutectl" \
    "${ROOT}"/Sources/Core/*.swift "${ROOT}/Sources/CLI/main.swift"

echo "→ Info.plist"
# NSMicrophoneUsageDescription здесь намеренно НЕТ: приложение не записывает
# звук, а только меняет свойства устройства. Ему нужен Accessibility, не микрофон.
cat > "${APP}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>ru</string>
	<key>CFBundleExecutable</key>
	<string>MicMute</string>
	<key>CFBundleIdentifier</key>
	<string>${BUNDLE_ID}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>MicMute</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${SHORT_VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${BUILD_VERSION}</string>
	<key>LSMinimumSystemVersion</key>
	<string>${MIN_SYSTEM}</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
</dict>
</plist>
EOF

plutil -lint "${APP}/Contents/Info.plist" >/dev/null

echo "→ подпись (ad-hoc)"
codesign --force --sign - "${APP}"
codesign --verify --strict "${APP}"

echo "✓ собрано"
echo "  ${APP}  ($(lipo -archs "${APP}/Contents/MacOS/MicMute"))"
echo "  ${BUILD}/micmutectl"

stop_running_instance() {
    if pgrep -x MicMute >/dev/null; then
        echo "  останавливаю запущенный экземпляр"
        pkill -x MicMute || true
        local _
        for _ in $(seq 1 30); do
            pgrep -x MicMute >/dev/null || break
            sleep 0.1
        done
    fi
}

if [[ "${mode}" == "install" ]]; then
    echo
    echo "→ установка в /Applications"
    # shellcheck source=scripts/accessibility-common.sh
    source "${ROOT}/scripts/accessibility-common.sh"

    # Снимаем подпись ДО замены: по её изменению видно, обесценилось ли
    # выданное разрешение. Пересборка без правок в исходниках даёт побайтово
    # тот же бинарь, и тогда трогать разрешение не надо.
    previous_cdhash="$(app_cdhash /Applications/MicMute.app)"

    stop_running_instance
    # /Applications принадлежит группе admin — sudo не нужен.
    rm -rf /Applications/MicMute.app
    cp -R "${APP}" /Applications/
    codesign --verify --strict /Applications/MicMute.app
    echo "✓ установлено: /Applications/MicMute.app (версия ${SHORT_VERSION})"

    report_accessibility_change "${previous_cdhash}" "$(app_cdhash /Applications/MicMute.app)"

    echo
    # По пути, а не `open -a MicMute`: после замены бандла имя резолвится
    # через кэш LaunchServices и может увести к старой копии.
    echo "  Запуск: open /Applications/MicMute.app"
    echo "  Подробности про сброс Accessibility — в README.md."
fi

if [[ "${mode}" == "dist" ]]; then
    echo
    echo "→ упаковка для раздачи"
    STAGE="${DIST}/MicMute"
    rm -rf "${DIST}"
    mkdir -p "${STAGE}"

    cp -R "${APP}" "${STAGE}/"
    # Скрипты ремапа переиспользуются как есть, без копипасты логики в установщик.
    cp -R "${ROOT}/scripts" "${STAGE}/scripts"
    cp "${ROOT}/dist-files/install.sh" "${STAGE}/install.sh"
    cp "${ROOT}/dist-files/uninstall.sh" "${STAGE}/uninstall.sh"
    cp "${ROOT}/dist-files/INSTALL.txt" "${STAGE}/INSTALL.txt"
    chmod +x "${STAGE}"/*.sh "${STAGE}"/scripts/*.sh

    ARCHIVE="${DIST}/MicMute-${SHORT_VERSION}.zip"
    # ditto, а не zip: сохраняет подпись бандла и расширенные атрибуты.
    ditto -c -k --sequesterRsrc --keepParent "${STAGE}" "${ARCHIVE}"

    echo "✓ готово к отправке: ${ARCHIVE}"
    echo "  архитектуры : $(lipo -archs "${APP}/Contents/MacOS/MicMute")"
    echo "  min macOS   : ${MIN_SYSTEM}"
    echo "  размер      : $(du -h "${ARCHIVE}" | cut -f1)"
    echo
    echo "  Подпись ad-hoc, без нотаризации: друзьям обязательно ставить через"
    echo "  install.sh из архива, иначе Gatekeeper скажет «приложение повреждено»."
fi
