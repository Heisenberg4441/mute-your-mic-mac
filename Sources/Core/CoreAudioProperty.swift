// CoreAudioProperty.swift — типизированные обёртки над AudioObject*PropertyData.
//
// Смысл слоя: CoreAudio — сишный API с in/out размерами и OSStatus-кодами,
// который легко использовать неправильно молча. Здесь каждый вызов проверяет
// и код возврата, и фактически записанный размер.

import CoreAudio
import Foundation

struct CAError: Error, CustomStringConvertible {
    let status: OSStatus
    let context: String

    var description: String {
        "\(context) — \(CAError.describe(status))"
    }

    /// OSStatus в CoreAudio — это FourCC ('who?', '!siz'), а не порядковый номер.
    /// Печатать голое число бесполезно, поэтому разворачиваем в имя и в символы.
    static func describe(_ status: OSStatus) -> String {
        if status == noErr { return "noErr" }
        let known: [OSStatus: String] = [
            kAudioHardwareNotRunningError: "kAudioHardwareNotRunningError",
            kAudioHardwareUnspecifiedError: "kAudioHardwareUnspecifiedError",
            kAudioHardwareUnknownPropertyError: "kAudioHardwareUnknownPropertyError",
            kAudioHardwareBadPropertySizeError: "kAudioHardwareBadPropertySizeError",
            kAudioHardwareIllegalOperationError: "kAudioHardwareIllegalOperationError",
            kAudioHardwareBadObjectError: "kAudioHardwareBadObjectError",
            kAudioHardwareBadDeviceError: "kAudioHardwareBadDeviceError",
            kAudioHardwareBadStreamError: "kAudioHardwareBadStreamError",
            kAudioHardwareUnsupportedOperationError: "kAudioHardwareUnsupportedOperationError",
            kAudioDeviceUnsupportedFormatError: "kAudioDeviceUnsupportedFormatError",
            kAudioDevicePermissionsError: "kAudioDevicePermissionsError",
        ]
        let name = known[status] ?? "OSStatus \(status)"
        return "\(name) (\(fourCC(status)))"
    }

    static func fourCC(_ status: OSStatus) -> String {
        let v = UInt32(bitPattern: status)
        let bytes = [
            UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF),
            UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF),
        ]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }),
              let ascii = String(bytes: bytes, encoding: .ascii)
        else { return "\(status)" }
        return "'\(ascii)'"
    }
}

enum CAProperty {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func has(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        return AudioObjectHasProperty(objectID, &addr)
    }

    /// Отсутствующее свойство — не ошибка, а «нельзя писать»: возвращаем false,
    /// чтобы вызывающий код не разбирал два разных исхода для одного решения.
    static func isSettable(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        guard AudioObjectHasProperty(objectID, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(objectID, &addr, &settable) == noErr else { return false }
        return settable.boolValue
    }

    // BitwiseCopyable: CoreAudio читает и пишет сырые байты, поэтому в T
    // не должно быть ссылок на объекты. Без ограничения это компилируется,
    // но формировать raw-указатель на такой тип некорректно.
    static func get<T: BitwiseCopyable>(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        initial: T,
        context: String
    ) throws -> T {
        var addr = address
        var value = initial
        let expected = UInt32(MemoryLayout<T>.size)
        var size = expected
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value)
        guard status == noErr else { throw CAError(status: status, context: context) }
        // Устройство может отдать меньше байт, чем мы ждали, и вернуть noErr —
        // тогда часть value осталась мусором из initial.
        guard size == expected else {
            throw CAError(
                status: kAudioHardwareBadPropertySizeError,
                context: "\(context): записано \(size) байт вместо \(expected)"
            )
        }
        return value
    }

    static func set<T: BitwiseCopyable>(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        _ value: T,
        context: String
    ) throws {
        var addr = address
        var v = value
        let status = AudioObjectSetPropertyData(
            objectID, &addr, 0, nil, UInt32(MemoryLayout<T>.size), &v
        )
        guard status == noErr else { throw CAError(status: status, context: context) }
    }

    /// CoreAudio отдаёт CFStringRef с +1 — забираем через takeRetainedValue,
    /// иначе течёт на каждом вызове.
    static func getString(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        context: String
    ) throws -> String {
        var addr = address
        var cfString: Unmanaged<CFString>?
        let expected = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var size = expected
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &cfString)
        guard status == noErr else { throw CAError(status: status, context: context) }
        guard let cfString else {
            throw CAError(status: kAudioHardwareUnspecifiedError, context: "\(context): вернулся NULL")
        }
        return cfString.takeRetainedValue() as String
    }
}
