# remap-common.sh — общие константы и предикаты для скриптов ремапа.
# Не исполняется напрямую, только source из install/uninstall/status.

LABEL="com.mihailkiselev.micmute.remap"
PLIST="${HOME}/Library/LaunchAgents/${LABEL}.plist"
DOMAIN="gui/$(id -u)"

# Src: HID Consumer page 0x0C, usage 0xCF (Voice Command) — клавиша диктовки.
# Dst: HID Keyboard page 0x07, usage 0x68 (F13).
# hidutil принимает hex на вход, но печатает обратно десятичные — поэтому
# держим оба представления: hex для --set, decimal для проверок вывода --get.
SRC_HEX="0xC000000CF"
DST_HEX="0x700000068"
SRC_DEC="51539607759"
DST_DEC="30064771176"

MAPPING_JSON="{\"UserKeyMapping\":[{\"HIDKeyboardModifierMappingSrc\":${SRC_HEX},\"HIDKeyboardModifierMappingDst\":${DST_HEX}}]}"

# Сколько HID-устройств несут наш маппинг. hidutil применяет UserKeyMapping
# ко всем устройствам сразу, поэтому счётчик — это не 0/1, а десятки.
remap_device_count() {
    hidutil property --get UserKeyMapping 2>/dev/null \
        | grep -c "HIDKeyboardModifierMappingSrc = ${SRC_DEC};" \
        || true
}

remap_active() {
    [[ "$(remap_device_count)" -gt 0 ]]
}

agent_loaded() {
    launchctl print "${DOMAIN}/${LABEL}" >/dev/null 2>&1
}

# hidutil запускается launchd асинхронно — сразу после bootstrap маппинга
# может ещё не быть. Ждём до 3 секунд, вместо того чтобы гадать.
wait_for_remap() {
    local i
    for i in $(seq 1 30); do
        remap_active && return 0
        sleep 0.1
    done
    return 1
}
