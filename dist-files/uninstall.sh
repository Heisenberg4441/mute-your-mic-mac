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

# Строго до rm -rf: tccutil резолвит bundle ID через LaunchServices, а после
# удаления бандла резолвить нечего — он ответит «No such bundle identifier»
# и не сделает ничего.
echo "→ снимаю запись из «Универсального доступа»"
tcc_removed=0
if tccutil reset Accessibility com.mihailkiselev.micmute >/dev/null 2>&1; then
    tcc_removed=1
fi

echo "→ удаляю /Applications/MicMute.app"
rm -rf /Applications/MicMute.app

echo "→ возвращаю клавише диктовку"
"${HERE}/scripts/uninstall-remap.sh"

echo "→ чищу сохранённое состояние"
# .state — сохранённая громкость для fallback-механизма,
# без суффикса — настройки приложения (плашка на экране, автозапуск).
defaults delete com.mihailkiselev.micmute.state 2>/dev/null || true
defaults delete com.mihailkiselev.micmute 2>/dev/null || true

cat <<'TXT'

✓ Удалено. F5 снова вызывает диктовку.

Если включал «Запускать при входе» — запись могла остаться в
Системные настройки → Основные → Элементы входа. Убери её там вручную.
TXT

if [[ "${tcc_removed}" -eq 0 ]]; then
    cat <<'TXT'
Запись MicMute в «Универсальном доступе» снять автоматически не вышло —
она осталась в списке как неработающая. Удаляется кнопкой «−».
TXT
fi
