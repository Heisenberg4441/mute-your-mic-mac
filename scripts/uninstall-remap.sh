#!/bin/bash
# Снимает ремап и возвращает клавиатуру в исходное состояние.
# Без sudo. Идемпотентен: отработает и если ничего не установлено.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=remap-common.sh
source "${SCRIPT_DIR}/remap-common.sh"

launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
rm -f "${PLIST}"

# Выгрузка агента сама по себе маппинг не снимает — он живёт в IOKit
# до перезагрузки. Сбрасываем явно.
/usr/bin/hidutil property --set '{"UserKeyMapping":[]}' >/dev/null

failed=0

if agent_loaded; then
    echo "✗ агент всё ещё загружен в ${DOMAIN}" >&2
    failed=1
fi

if [[ -f "${PLIST}" ]]; then
    echo "✗ plist не удалён: ${PLIST}" >&2
    failed=1
fi

if remap_active; then
    echo "✗ маппинг всё ещё активен на $(remap_device_count) устройствах" >&2
    failed=1
fi

if [[ "${failed}" -ne 0 ]]; then
    exit 1
fi

echo "✓ ремап снят"
echo "  агент выгружен, plist удалён, UserKeyMapping сброшен в пустой список."
echo "  F5 снова вызывает диктовку."
