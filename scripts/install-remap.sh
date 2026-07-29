#!/bin/bash
# Ставит персистентный ремап клавиши диктовки (F5) в F13 через LaunchAgent.
# Без sudo. Идемпотентен: повторный запуск переустанавливает агент начисто.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=remap-common.sh
source "${SCRIPT_DIR}/remap-common.sh"

mkdir -p "$(dirname "${PLIST}")"

cat > "${PLIST}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>${LABEL}</string>
	<key>ProgramArguments</key>
	<array>
		<string>/usr/bin/hidutil</string>
		<string>property</string>
		<string>--set</string>
		<string>${MAPPING_JSON}</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<false/>
</dict>
</plist>
EOF

chmod 644 "${PLIST}"

# plutil ловит битый XML здесь, где ошибка понятна, а не внутри launchctl,
# который на невалидный plist отвечает невнятным кодом.
plutil -lint "${PLIST}" >/dev/null

# bootout законно падает, если агент ещё не загружен — это не ошибка.
launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || true
launchctl bootstrap "${DOMAIN}" "${PLIST}"

# RunAtLoad уже отработал при bootstrap, но kickstart убирает гонку:
# после него маппинг применён детерминированно.
launchctl kickstart "${DOMAIN}/${LABEL}" >/dev/null

if ! agent_loaded; then
    echo "✗ агент не загрузился в ${DOMAIN}" >&2
    exit 1
fi

if ! wait_for_remap; then
    echo "✗ агент загружен, но маппинг не применился за 3 с" >&2
    echo "  проверь вручную: hidutil property --get UserKeyMapping" >&2
    exit 1
fi

echo "✓ ремап установлен"
echo "  plist   : ${PLIST}"
echo "  агент   : загружен в ${DOMAIN}, RunAtLoad — переживёт перезагрузку"
echo "  маппинг : ${SRC_HEX} → ${DST_HEX} на $(remap_device_count) HID-устройствах"
echo
echo "  F5 теперь шлёт F13. fn+F5 осталась обычной F5."
echo "  Откат: ${SCRIPT_DIR}/uninstall-remap.sh"
