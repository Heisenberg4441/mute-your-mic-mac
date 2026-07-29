// DefaultInputDeviceWatcher.swift — уведомления о смене устройства ввода по умолчанию.
//
// Нужен только долгоживущему процессу: у CLI устройство не может поменяться
// посреди одной команды, поэтому им пользуется лишь приложение.

import CoreAudio
import Foundation

final class DefaultInputDeviceWatcher {
    private let objectID = AudioObjectID(kAudioObjectSystemObject)
    private let listener: AudioObjectPropertyListenerBlock
    /// Снятие слушателя требует ту же очередь, что и подписка, — храним её.
    private let queue: DispatchQueue

    /// onChange вызывается на указанной очереди при смене устройства ввода.
    init(queue: DispatchQueue = .main, onChange: @escaping () -> Void) throws {
        self.queue = queue
        // Блок нужно сохранить: AudioObjectRemovePropertyListenerBlock снимает
        // слушателя по идентичности блока, новый эквивалентный не подойдёт.
        listener = { _, _ in onChange() }

        var address = CAProperty.address(kAudioHardwarePropertyDefaultInputDevice)
        let status = AudioObjectAddPropertyListenerBlock(objectID, &address, queue, listener)
        guard status == noErr else {
            throw CAError(
                status: status,
                context: "подписка на kAudioHardwarePropertyDefaultInputDevice"
            )
        }
    }

    deinit {
        var address = CAProperty.address(kAudioHardwarePropertyDefaultInputDevice)
        // В deinit бросать нельзя, а реагировать на ошибку снятия уже нечем.
        _ = AudioObjectRemovePropertyListenerBlock(objectID, &address, queue, listener)
    }
}
