#!/bin/bash
# Показывает состояние ремапа. Exit 0 — всё на месте, 1 — что-то не так.
# Основной сценарий: проверка после перезагрузки.
# Без -e: нужно напечатать все пункты, а не упасть на первом же несовпадении.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=remap-common.sh
source "${SCRIPT_DIR}/remap-common.sh"

status=0

echo "label   : ${LABEL}"

if [[ -f "${PLIST}" ]]; then
    echo "plist   : есть — ${PLIST}"
else
    echo "plist   : НЕТ — ${PLIST}"
    status=1
fi

if agent_loaded; then
    last_exit="$(launchctl print "${DOMAIN}/${LABEL}" 2>/dev/null \
        | awk -F' = ' '/last exit code/ {print $2; exit}')"
    echo "агент   : загружен в ${DOMAIN} (last exit code: ${last_exit:-нет данных})"
else
    echo "агент   : НЕ загружен в ${DOMAIN}"
    status=1
fi

count="$(remap_device_count)"
if [[ "${count}" -gt 0 ]]; then
    echo "маппинг : активен на ${count} HID-устройствах"
    echo "          ${SRC_HEX} (Voice Command) → ${DST_HEX} (F13)"
    echo "          decimal: ${SRC_DEC} → ${DST_DEC}"
else
    echo "маппинг : НЕ активен"
    status=1
fi

echo
if [[ "${status}" -eq 0 ]]; then
    echo "✓ всё на месте"
else
    echo "✗ ремап неполон или отсутствует — см. пункты выше"
fi

exit "${status}"
