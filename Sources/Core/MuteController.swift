// MuteController.swift — вся логика глушения микрофона.
// Используется и CLI (Фаза 3), и приложением (Фаза 4) — без дублирования.

import CoreAudio
import Foundation

/// Каким свойством CoreAudio глушим конкретное устройство.
/// Порядок выбора: Mute → VolumeScalar → никак.
enum MuteMechanism: CustomStringConvertible {
    case mute([AudioObjectPropertyElement])
    case volume([AudioObjectPropertyElement])
    case unsupported

    var description: String {
        switch self {
        case .mute(let elements):
            return "kAudioDevicePropertyMute на \(MuteMechanism.describe(elements))"
        case .volume(let elements):
            return "kAudioDevicePropertyVolumeScalar на \(MuteMechanism.describe(elements)) (fallback)"
        case .unsupported:
            return "не поддерживается"
        }
    }

    private static func describe(_ elements: [AudioObjectPropertyElement]) -> String {
        elements
            .map { $0 == kAudioObjectPropertyElementMain ? "Main(0)" : "ch\($0)" }
            .joined(separator: ", ")
    }
}

enum MuteError: Error, CustomStringConvertible {
    case noInputDevice
    case unsupportedDevice(String)
    case verificationFailed(device: String, expected: Bool, mechanism: MuteMechanism)

    var description: String {
        switch self {
        case .noInputDevice:
            return "устройство ввода по умолчанию отсутствует"
        case .unsupportedDevice(let name):
            return """
            устройство «\(name)» не поддерживает ни kAudioDevicePropertyMute, \
            ни kAudioDevicePropertyVolumeScalar — глушить его на уровне HAL нечем
            """
        case .verificationFailed(let device, let expected, let mechanism):
            let want = expected ? "заглушено" : "не заглушено"
            return """
            «\(device)»: запись прошла без ошибки, но перечитывание показало, \
            что состояние не стало «\(want)». Механизм: \(mechanism)
            """
        }
    }
}

/// Результат операции — CLI и меню-бар печатают/показывают его по-разному.
struct MuteOutcome {
    let isMuted: Bool
    let mechanism: MuteMechanism
    /// Состояние уже было целевым, записи не потребовалось.
    let wasAlreadyInState: Bool
    /// Размьютились, но прежняя громкость была неизвестна — поставили значение по умолчанию.
    let restoredWithoutSavedValue: Bool
}

struct MuteController {
    let device: AudioInputDevice
    let mechanism: MuteMechanism

    // Громкость дискретна на многих устройствах, точное 0.0 гарантировать нельзя.
    private static let volumeEpsilon: Float = 0.0001
    /// Куда восстанавливать громкость, если сохранённого значения нет
    /// (например, пользователь сам увёл её в ноль до нас).
    private static let fallbackRestoreVolume: Float = 1.0
    private static let verifyAttempts = 15
    private static let verifyDelayMicroseconds: useconds_t = 20_000

    // Намеренно НЕ равно CFBundleIdentifier приложения: передавать в
    // UserDefaults(suiteName:) собственный bundle ID нельзя, поведение не определено.
    // Отдельный домен ещё и общий для CLI и приложения.
    private static let defaultsSuiteName = "com.mihailkiselev.micmute.state"

    init(device: AudioInputDevice) {
        self.device = device
        self.mechanism = MuteController.detectMechanism(for: device)
    }

    /// nil — устройства ввода нет.
    static func forDefaultInput() throws -> MuteController? {
        guard let device = try AudioInputDevice.defaultInput() else { return nil }
        return MuteController(device: device)
    }

    // MARK: - Определение механизма

    private static func detectMechanism(for device: AudioInputDevice) -> MuteMechanism {
        // MICMUTE_FORCE_VOLUME=1 пропускает ветку Mute. Нужно, чтобы fallback
        // можно было проверить на устройстве, которое Mute поддерживает —
        // иначе этот код исполняется только на чужом железе.
        let forceVolume = ProcessInfo.processInfo.environment["MICMUTE_FORCE_VOLUME"] != nil
        if !forceVolume, let elements = settableElements(kAudioDevicePropertyMute, on: device) {
            return .mute(elements)
        }
        if let elements = settableElements(kAudioDevicePropertyVolumeScalar, on: device) {
            return .volume(elements)
        }
        return .unsupported
    }

    /// Сначала мастер-элемент: если он есть, поканальные трогать не нужно.
    /// Поканальный путь — для устройств без мастера (встречается у гарнитур).
    private static func settableElements(
        _ selector: AudioObjectPropertySelector,
        on device: AudioInputDevice
    ) -> [AudioObjectPropertyElement]? {
        let scope = kAudioDevicePropertyScopeInput

        let main = CAProperty.address(selector, scope: scope, element: kAudioObjectPropertyElementMain)
        if CAProperty.isSettable(device.id, main) {
            return [kAudioObjectPropertyElementMain]
        }

        guard device.inputChannelCount > 0 else { return nil }
        let channels = (1...device.inputChannelCount)
            .map { AudioObjectPropertyElement($0) }
            .filter { CAProperty.isSettable(device.id, CAProperty.address(selector, scope: scope, element: $0)) }
        return channels.isEmpty ? nil : channels
    }

    // MARK: - Чтение состояния

    /// «Заглушено» = микрофон реально молчит, то есть глушение применено ко всем элементам.
    func isMuted() throws -> Bool {
        switch mechanism {
        case .mute(let elements):
            for element in elements {
                if try readMute(element) == false { return false }
            }
            return true
        case .volume(let elements):
            for element in elements {
                if try readVolume(element) > Self.volumeEpsilon { return false }
            }
            return true
        case .unsupported:
            throw MuteError.unsupportedDevice(device.name)
        }
    }

    /// Текущие громкости по элементам — для вывода status.
    func currentVolumes() -> [AudioObjectPropertyElement: Float] {
        guard case .volume(let elements) = mechanism else { return [:] }
        var result: [AudioObjectPropertyElement: Float] = [:]
        for element in elements {
            if let value = try? readVolume(element) { result[element] = value }
        }
        return result
    }

    // MARK: - Запись

    @discardableResult
    func setMuted(_ muted: Bool) throws -> MuteOutcome {
        var usedFallbackVolume = false

        switch mechanism {
        case .unsupported:
            throw MuteError.unsupportedDevice(device.name)

        case .mute(let elements):
            if try isMuted() == muted {
                return outcome(muted, alreadyInState: true, usedFallback: false)
            }
            for element in elements {
                try writeMute(muted, element: element)
            }

        case .volume(let elements):
            if try isMuted() == muted {
                return outcome(muted, alreadyInState: true, usedFallback: false)
            }
            if muted {
                saveVolumes(readAllVolumes(elements))
                for element in elements {
                    try writeVolume(0, element: element)
                }
            } else {
                let saved = loadSavedVolumes()
                for element in elements {
                    if let value = saved?[element] {
                        try writeVolume(value, element: element)
                    } else {
                        usedFallbackVolume = true
                        try writeVolume(Self.fallbackRestoreVolume, element: element)
                    }
                }
                clearSavedVolumes()
            }
        }

        // Известный класс багов: запись вернула noErr, а состояние не изменилось.
        guard try waitForState(muted) else {
            throw MuteError.verificationFailed(
                device: device.name, expected: muted, mechanism: mechanism
            )
        }
        return outcome(muted, alreadyInState: false, usedFallback: usedFallbackVolume)
    }

    private func outcome(_ muted: Bool, alreadyInState: Bool, usedFallback: Bool) -> MuteOutcome {
        MuteOutcome(
            isMuted: muted, mechanism: mechanism,
            wasAlreadyInState: alreadyInState, restoredWithoutSavedValue: usedFallback
        )
    }

    @discardableResult
    func toggle() throws -> MuteOutcome {
        try setMuted(!(try isMuted()))
    }

    /// Состояние может примениться не мгновенно, поэтому не один read-back, а короткое ожидание.
    private func waitForState(_ expected: Bool) throws -> Bool {
        for _ in 0..<Self.verifyAttempts {
            if try isMuted() == expected { return true }
            usleep(Self.verifyDelayMicroseconds)
        }
        return false
    }

    // MARK: - Свойства устройства

    private func address(
        _ selector: AudioObjectPropertySelector,
        _ element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
        CAProperty.address(selector, scope: kAudioDevicePropertyScopeInput, element: element)
    }

    private func readMute(_ element: AudioObjectPropertyElement) throws -> Bool {
        let raw: UInt32 = try CAProperty.get(
            device.id, address(kAudioDevicePropertyMute, element),
            initial: 0, context: "чтение Mute у «\(device.name)»"
        )
        return raw != 0
    }

    private func writeMute(_ muted: Bool, element: AudioObjectPropertyElement) throws {
        try CAProperty.set(
            device.id, address(kAudioDevicePropertyMute, element),
            UInt32(muted ? 1 : 0), context: "запись Mute у «\(device.name)»"
        )
    }

    private func readVolume(_ element: AudioObjectPropertyElement) throws -> Float {
        try CAProperty.get(
            device.id, address(kAudioDevicePropertyVolumeScalar, element),
            initial: Float(0), context: "чтение VolumeScalar у «\(device.name)»"
        )
    }

    private func writeVolume(_ value: Float, element: AudioObjectPropertyElement) throws {
        try CAProperty.set(
            device.id, address(kAudioDevicePropertyVolumeScalar, element),
            value, context: "запись VolumeScalar у «\(device.name)»"
        )
    }

    private func readAllVolumes(
        _ elements: [AudioObjectPropertyElement]
    ) -> [AudioObjectPropertyElement: Float] {
        var result: [AudioObjectPropertyElement: Float] = [:]
        for element in elements {
            if let value = try? readVolume(element) { result[element] = value }
        }
        return result
    }

    // MARK: - Сохранение прежней громкости
    //
    // Ключ — UID устройства, а не AudioDeviceID: последний меняется между
    // перезагрузками и переподключениями. Хранение переживает краш приложения.

    private var defaults: UserDefaults {
        UserDefaults(suiteName: Self.defaultsSuiteName) ?? .standard
    }

    private var savedVolumeKey: String { "savedInputVolume.\(device.uid)" }

    func savedVolumes() -> [AudioObjectPropertyElement: Float]? { loadSavedVolumes() }

    private func loadSavedVolumes() -> [AudioObjectPropertyElement: Float]? {
        guard let stored = defaults.dictionary(forKey: savedVolumeKey) as? [String: NSNumber] else {
            return nil
        }
        var result: [AudioObjectPropertyElement: Float] = [:]
        for (key, value) in stored {
            guard let element = AudioObjectPropertyElement(key) else { continue }
            result[element] = value.floatValue
        }
        return result.isEmpty ? nil : result
    }

    private func saveVolumes(_ volumes: [AudioObjectPropertyElement: Float]) {
        // Нулевую громкость сохранять нельзя: это затрёт точку восстановления,
        // если mute вызвали дважды подряд.
        let restorable = volumes.filter { $0.value > Self.volumeEpsilon }
        guard !restorable.isEmpty else { return }
        var payload: [String: NSNumber] = [:]
        for (element, value) in restorable {
            payload[String(element)] = NSNumber(value: value)
        }
        defaults.set(payload, forKey: savedVolumeKey)
        // Процесс CLI завершается сразу после записи — без явного сброса значение теряется.
        defaults.synchronize()
    }

    private func clearSavedVolumes() {
        defaults.removeObject(forKey: savedVolumeKey)
        defaults.synchronize()
    }
}
