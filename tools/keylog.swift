// keylog.swift — одноразовый диагностический логгер клавиатурных событий (Фаза 1).
//
// Сборка: swiftc -O -target arm64-apple-macos27.0 tools/keylog.swift -o build/keylog
// Запуск: ./build/keylog [hid|session]
//
// Задача: эмпирически выяснить, какие события порождает клавиша диктовки (F5)
// до и после hidutil-ремапа 0xC000000CF -> 0x700000068, и какой у них
// виртуальный keyCode и набор флагов.

import AppKit
import CoreGraphics
import Foundation

// MARK: - Глобальное состояние
// Колбэк тапа — C-функция и не может захватывать контекст, поэтому состояние здесь.

var gTap: CFMachPort?
var gSeen: [String: Int] = [:]
var gSeenOrder: [String] = []
let gStart = Date()

// MARK: - Форматирование

func stamp() -> String {
    String(format: "%8.3f", Date().timeIntervalSince(gStart))
}

let flagTable: [(CGEventFlags, String)] = [
    (.maskAlphaShift, "CapsLock"),
    (.maskShift, "Shift"),
    (.maskControl, "Control"),
    (.maskAlternate, "Option"),
    (.maskCommand, "Command"),
    (.maskHelp, "Help"),
    (.maskSecondaryFn, "Fn"),
    (.maskNumericPad, "NumPad"),
    (.maskNonCoalesced, "NonCoalesced"),
]

func describe(_ flags: CGEventFlags) -> String {
    let names = flagTable.filter { flags.contains($0.0) }.map { $0.1 }
    return names.isEmpty ? "—" : names.joined(separator: "+")
}

// Виртуальные keycode'ы (kVK_*), а НЕ HID usage — это разные пространства кодов.
// Таблица нужна, чтобы увидеть, во что превращается HID usage 0x68 после ремапа.
let keyNames: [Int64: String] = [
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
    98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18",
    80: "F19", 90: "F20", 63: "Fn", 114: "Help/Insert", 53: "Escape",
    179: "Fn/Globe(179)",
]

// NX_KEYTYPE_* из IOKit/hidsystem/ev_keymap.h — расшифровка aux-кнопок
// в событиях NSSystemDefined с subtype 8.
let auxKeyNames: [Int32: String] = [
    0: "SOUND_UP", 1: "SOUND_DOWN", 2: "BRIGHTNESS_UP", 3: "BRIGHTNESS_DOWN",
    4: "CAPS_LOCK", 5: "HELP", 6: "POWER", 7: "MUTE", 8: "UP_ARROW",
    9: "DOWN_ARROW", 10: "NUM_LOCK", 11: "CONTRAST_UP", 12: "CONTRAST_DOWN",
    13: "LAUNCH_PANEL", 14: "EJECT", 15: "VIDMIRROR", 16: "PLAY", 17: "NEXT",
    18: "PREVIOUS", 19: "FAST", 20: "REWIND", 21: "ILLUMINATION_UP",
    22: "ILLUMINATION_DOWN", 23: "ILLUMINATION_TOGGLE",
]

func typeName(_ t: CGEventType) -> String {
    switch t.rawValue {
    case 10: return "keyDown"
    case 11: return "keyUp"
    case 12: return "flagsChanged"
    case 14: return "NSSystemDefined"
    default: return "type(\(t.rawValue))"
    }
}

func log(_ line: String) {
    print("[\(stamp())] \(line)")
}

func record(_ signature: String) {
    if gSeen[signature] == nil { gSeenOrder.append(signature) }
    gSeen[signature, default: 0] += 1
}

func printSummary() {
    print("")
    print("─── сводка уникальных событий ───")
    if gSeenOrder.isEmpty {
        print("(ничего не поймано — клавиша не доходит до event tap на этом слое)")
    } else {
        for sig in gSeenOrder {
            print(String(format: "%4d×  %@", gSeen[sig] ?? 0, sig))
        }
    }
    print("─────────────────────────────────")
}

// MARK: - Обработка событий

func handle(type: CGEventType, event: CGEvent) {
    // Система периодически глушит tap. Без ре-энейбла логгер молча оглохнет.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        let reason = type == .tapDisabledByTimeout ? "timeout" : "userInput"
        if let tap = gTap { CGEvent.tapEnable(tap: tap, enable: true) }
        log("!!! TAP DISABLED (\(reason)) — включён обратно")
        return
    }

    let flags = event.flags
    let flagsHex = String(format: "0x%08llX", flags.rawValue)
    let srcPID = event.getIntegerValueField(.eventSourceUnixProcessID)
    let label = typeName(type).padding(toLength: 15, withPad: " ", startingAt: 0)

    switch type.rawValue {
    case 10, 11, 12:  // keyDown / keyUp / flagsChanged
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let named = keyNames[code].map { " (\($0))" } ?? ""
        let auto = event.getIntegerValueField(.keyboardEventAutorepeat)
        let kbType = event.getIntegerValueField(.keyboardEventKeyboardType)
        log("\(label) keyCode=\(code)\(named)  flags=\(flagsHex) [\(describe(flags))]  autorepeat=\(auto) kbType=\(kbType) srcPID=\(srcPID)")
        record("\(typeName(type)) keyCode=\(code)\(named) flags=\(flagsHex)")

    case 14:  // NX_SYSDEFINED — сюда попадают медиа/спец-клавиши верхнего ряда
        guard let ns = NSEvent(cgEvent: event) else {
            log("\(label) (не конвертируется в NSEvent) flags=\(flagsHex) srcPID=\(srcPID)")
            record("NSSystemDefined (нет NSEvent)")
            return
        }
        let subtype = ns.subtype.rawValue
        let d1 = UInt32(truncatingIfNeeded: ns.data1)
        let d2 = UInt32(truncatingIfNeeded: ns.data2)
        var extra = ""
        if subtype == 8 {  // NX_SUBTYPE_AUX_CONTROL_BUTTONS
            let auxCode = Int32(truncatingIfNeeded: (d1 & 0xFFFF_0000) >> 16)
            let keyFlags = d1 & 0x0000_FFFF
            let state = (keyFlags & 0xFF00) >> 8  // 0x0A = down, 0x0B = up
            let isRepeat = keyFlags & 0x1
            let auxName = auxKeyNames[auxCode] ?? "unknown"
            let stateName: String
            switch state {
            case 0x0A: stateName = "down"
            case 0x0B: stateName = "up"
            default: stateName = String(format: "0x%02X", state)
            }
            extra = "  → aux=\(auxCode) (\(auxName)) state=\(stateName) repeat=\(isRepeat)"
            record("NSSystemDefined aux=\(auxCode) (\(auxName))")
        } else {
            record("NSSystemDefined subtype=\(subtype)")
        }
        log("\(label) subtype=\(subtype) data1=\(String(format: "0x%08X", d1)) data2=\(String(format: "0x%08X", d2))\(extra)  flags=\(flagsHex) [\(describe(flags))] srcPID=\(srcPID)")

    default:
        log("\(label) flags=\(flagsHex) [\(describe(flags))] srcPID=\(srcPID)")
        record(typeName(type))
    }
}

func tapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    handle(type: type, event: event)
    // listenOnly: возврат игнорируется системой, событие не удерживаем.
    return Unmanaged.passUnretained(event)
}

// MARK: - Точка входа

setvbuf(stdout, nil, _IOLBF, 0)  // чтобы вывод не терялся при `| tee log.txt`

let arg = CommandLine.arguments.dropFirst().first ?? "hid"
let tapLocation: CGEventTapLocation
switch arg {
case "hid": tapLocation = .cghidEventTap
case "session": tapLocation = .cgSessionEventTap
default:
    FileHandle.standardError.write(Data("использование: keylog [hid|session]\n".utf8))
    exit(2)
}

let trusted = AXIsProcessTrusted()  // без опций — системный диалог не показывается

print("keylog — Фаза 1, диагностика клавиши диктовки")
print("tap location : \(arg == "hid" ? "cghidEventTap (самый ранний слой)" : "cgSessionEventTap")")
print("Accessibility: \(trusted ? "выдан" : "НЕ ВЫДАН")")
print("слушаю       : keyDown, keyUp, flagsChanged, NSSystemDefined(14) — listenOnly, события не перехватываются")
print("выход        : Ctrl+C (напечатает сводку)")
print("")

// tapCreate без Accessibility НЕ возвращает ошибку — tap просто не получает
// клавиатурных событий. Отсутствие вывода читается как «клавиша не ловится»,
// поэтому предупреждаем заранее.
if !trusted {
    print("""
    ⚠️  ВНИМАНИЕ: Accessibility не выдан. Tap создастся, но событий НЕ БУДЕТ —
        пустой вывод в этом случае означает отсутствие разрешения, а не отсутствие клавиши.

        Системные настройки → Конфиденциальность и безопасность → Универсальный доступ
        → добавить свой ТЕРМИНАЛ (Terminal.app / iTerm — разрешение выдаётся
          процессу-родителю, не самому keylog) и включить тумблер.
        Затем перезапустить терминал и запустить keylog заново.

    """)
}

let mask: CGEventMask =
    (CGEventMask(1) << CGEventType.keyDown.rawValue) |
    (CGEventMask(1) << CGEventType.keyUp.rawValue) |
    (CGEventMask(1) << CGEventType.flagsChanged.rawValue) |
    (CGEventMask(1) << 14)

guard let tap = CGEvent.tapCreate(
    tap: tapLocation,
    place: .headInsertEventTap,
    options: .listenOnly,
    eventsOfInterest: mask,
    callback: tapCallback,
    userInfo: nil
) else {
    print("""
    ОШИБКА: не удалось создать event tap.

    Нужен доступ Accessibility для ТЕРМИНАЛА, из которого запущен этот бинарь
    (разрешение выдаётся терминалу-родителю, а не самому keylog):

      Системные настройки → Конфиденциальность и безопасность → Универсальный доступ
      → добавить Terminal.app (или iTerm/тот терминал, что используешь) и включить тумблер

    Затем ПЕРЕЗАПУСТИТЬ терминал и запустить keylog заново.
    """)
    exit(1)
}

gTap = tap
guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
    print("ОШИБКА: CFMachPortCreateRunLoopSource вернул nil")
    exit(1)
}
CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)

// SIGINT перехватываем через dispatch source: обработчик выполняется на main queue,
// а не в контексте сигнала, поэтому print внутри безопасен.
signal(SIGINT, SIG_IGN)
let sigSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigSource.setEventHandler {
    printSummary()
    exit(0)
}
sigSource.resume()

CFRunLoopRun()
