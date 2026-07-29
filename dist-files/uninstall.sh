#!/bin/bash
# Полное удаление MicMute: приложение, ремап клавиши, сохранённое состояние.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "MicMute — удаление"
echo

if pgrep -x MicMute >/dev/null; then
    echo "→ останавливаю приложение"
    pkill -x MicMute || true
    for _ in $(seq 1 30); do
        pgrep -x MicMute >/dev/null || break
        sleep 0.1
    done
fi

echo "→ удаляю /Applications/MicMute.app"
rm -rf /Applications/MicMute.app

echo "→ возвращаю клавише диктовку"
"${HERE}/scripts/uninstall-remap.sh"

echo "→ чищу сохранённое состояние"
defaults delete com.mihailkiselev.micmute.state 2>/dev/null || true

cat <<'TXT'

✓ Удалено. F5 снова вызывает диктовку.

Если включал «Запускать при входе» — запись могла остаться в
Системные настройки → Основные → Элементы входа. Убери её там вручную.

Разрешение в «Универсальном доступе» тоже остаётся в списке как
неработающая запись — можно удалить кнопкой «−».
TXT
