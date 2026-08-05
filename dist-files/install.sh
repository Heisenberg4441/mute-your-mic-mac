#!/bin/bash
# Установщик MicMute для раздачи. Запускать из распакованной папки архива.
# Он же обновляет уже установленную копию — отдельного update.sh нет намеренно,
# шаги те же, а разница только в сообщениях.
# sudo не нужен, но нужна учётка администратора (для записи в /Applications).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -d /Applications/MicMute.app ]]; then
    installed_version="$(
        defaults read /Applications/MicMute.app/Contents/Info.plist \
            CFBundleShortVersionString 2>/dev/null || echo "неизвестна"
    )"
    echo "MicMute — обновление (установленная версия: ${installed_version})"
else
    echo "MicMute — установка"
fi
echo

macos_major="$(sw_vers -productVersion | cut -d. -f1)"
if [[ "${macos_major}" -lt 13 ]]; then
    echo "✗ нужна macOS 13 (Ventura) или новее, а здесь $(sw_vers -productVersion)" >&2
    exit 1
fi

if [[ ! -d "${HERE}/MicMute.app" ]]; then
    echo "✗ рядом со скриптом нет MicMute.app — распакуй архив целиком" >&2
    exit 1
fi

if [[ ! -d "${HERE}/scripts" ]]; then
    echo "✗ рядом со скриптом нет папки scripts — распакуй архив целиком" >&2
    exit 1
fi

if [[ ! -w /Applications ]]; then
    echo "✗ нет прав на запись в /Applications — нужна учётная запись администратора" >&2
    exit 1
fi

# Только после проверок: в репозитории рядом с dist-files/ папки scripts/ нет,
# и source здесь оборвал бы скрипт сырой ошибкой bash вместо понятного «✗ ...».
# shellcheck source=../scripts/accessibility-common.sh
source "${HERE}/scripts/accessibility-common.sh"

# Приложение подписано ad-hoc, без нотаризации. Скачанный файл помечен
# карантином, и с этой меткой macOS откажется его открывать со словами
# «приложение повреждено». Метку снимаем — это и есть главная причина,
# по которой ставить надо через скрипт, а не перетаскиванием.
echo "→ снимаю карантин"
xattr -dr com.apple.quarantine "${HERE}/MicMute.app" 2>/dev/null || true

# Подпись установленной копии — ДО замены: по её изменению видно, обесценилось
# ли выданное ранее разрешение в «Универсальном доступе».
previous_cdhash="$(app_cdhash /Applications/MicMute.app)"

if pgrep -x MicMute >/dev/null; then
    echo "→ останавливаю запущенную версию"
    pkill -x MicMute || true
    for _ in $(seq 1 30); do
        pgrep -x MicMute >/dev/null || break
        sleep 0.1
    done
fi

echo "→ копирую в /Applications"
rm -rf /Applications/MicMute.app
cp -R "${HERE}/MicMute.app" /Applications/
# cp переносит расширенные атрибуты, поэтому чистим и копию.
xattr -dr com.apple.quarantine /Applications/MicMute.app 2>/dev/null || true

echo "→ переназначаю клавишу диктовки на F13"
# Ремап идемпотентен: при обновлении просто переустанавливается тот же агент.
"${HERE}/scripts/install-remap.sh"

# tccutil резолвит bundle ID через LaunchServices, а после замены бандла запись
# в его кэше может указывать на снесённую копию. Обновляем перед сбросом.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f /Applications/MicMute.app >/dev/null 2>&1 || true

report_accessibility_change "${previous_cdhash}" "$(app_cdhash /Applications/MicMute.app)"

echo
echo "→ запускаю"
open /Applications/MicMute.app

cat <<'TXT'

✓ Готово.

Если доступ в «Универсальный доступ» ещё не выдан, macOS не разрешит
перехватывать нажатие клавиши — это единственный шаг руками:

  Системные настройки → Конфиденциальность и безопасность
  → Универсальный доступ → включить MicMute

MicMute сам покажет диалог с кнопкой «Открыть настройки». После включения
перезапускать не нужно, он подхватит разрешение за пару секунд.

Дальше: жми F5 (клавиша с иконкой микрофона). На экране появляется плашка
с состоянием, в строке меню переключается иконка — микрофон заглушён для
всех приложений сразу. fn+F5 остаётся обычной F5.

Плашку можно выключить в меню MicMute: «Показывать плашку на экране».

Если F5 на твоём маке не клавиша диктовки, а что-то другое (подсветка
клавиатуры, например) — работать не будет, переназначать нечего.

Удалить всё: bash uninstall.sh
TXT
