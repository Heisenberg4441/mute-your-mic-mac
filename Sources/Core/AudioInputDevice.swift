// AudioInputDevice.swift — устройство ввода по умолчанию и его метаданные.

import CoreAudio
import Foundation

struct AudioInputDevice {
    let id: AudioDeviceID
    /// Стабильный между перезагрузками идентификатор. AudioDeviceID таким не является,
    /// поэтому сохранённая громкость привязывается именно к UID.
    let uid: String
    let name: String
    let inputChannelCount: Int

    /// nil — устройства ввода в системе нет (все отключены).
    /// Это штатная ситуация, а не ошибка: вызывающий код должен её показать, а не упасть.
    static func defaultInput() throws -> AudioInputDevice? {
        let address = CAProperty.address(kAudioHardwarePropertyDefaultInputDevice)
        let deviceID: AudioDeviceID = try CAProperty.get(
            AudioObjectID(kAudioObjectSystemObject),
            address,
            initial: AudioDeviceID(kAudioObjectUnknown),
            context: "чтение kAudioHardwarePropertyDefaultInputDevice"
        )
        guard deviceID != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return try AudioInputDevice(id: deviceID)
    }

    init(id: AudioDeviceID) throws {
        self.id = id
        // Имя и UID информационные: если устройство их не отдаёт, глушить это не мешает.
        self.uid = (try? CAProperty.getString(
            id, CAProperty.address(kAudioDevicePropertyDeviceUID), context: "чтение DeviceUID"
        )) ?? "AudioDeviceID-\(id)"
        self.name = (try? CAProperty.getString(
            id, CAProperty.address(kAudioObjectPropertyName), context: "чтение имени устройства"
        )) ?? "(без имени)"
        self.inputChannelCount = AudioInputDevice.channelCount(of: id)
    }

    private static func channelCount(of id: AudioDeviceID) -> Int {
        var address = CAProperty.address(
            kAudioDevicePropertyStreamConfiguration,
            scope: kAudioDevicePropertyScopeInput
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        // AudioBufferList — структура переменной длины, размер известен только в рантайме.
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
