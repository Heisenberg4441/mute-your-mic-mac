#!/bin/bash
# Установщик MicMute для раздачи. Запускать из распакованной папки архива.
# sudo не нужен, но нужна учётка администратора (для записи в /Applications).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "MicMute — установка"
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

if [[ ! -w /Applications ]]; then
    echo "✗ нет прав на запись в /Applications — нужна учётная запись администратора" >&2
    exit 1
fi

# Приложение подписано ad-hoc, без нотаризации. Скачанный файл помечен
# карантином, и с этой меткой macOS откажется его открывать со словами
# «приложение повреждено». Метку снимаем — это и есть главная причина,
# по которой ставить надо через скрипт, а не перетаскиванием.
echo "→ снимаю карантин"
xattr -dr com.apple.quarantine "${HERE}/MicMute.app" 2>/dev/null || true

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
"${HERE}/scripts/install-remap.sh"

echo "→ запускаю"
open /Applications/MicMute.app

cat <<'TXT'

✓ Установлено.

Остался один шаг, его надо сделать руками — macOS иначе не разрешит
перехватывать нажатие клавиши:

  Системные настройки → Конфиденциальность и безопасность
  → Универсальный доступ → включить MicMute

MicMute сам покажет диалог с кнопкой «Открыть настройки». После включения
перезапускать не нужно, он подхватит разрешение за пару секунд.

Дальше: жми F5 (клавиша с иконкой микрофона). Иконка в строке меню
переключается — микрофон заглушён для всех приложений сразу.
fn+F5 остаётся обычной F5.

Если F5 на твоём маке не клавиша диктовки, а что-то другое (подсветка
клавиатуры, например) — работать не будет, переназначать нечего.

Удалить всё: bash uninstall.sh
TXT
