// KeyTap.swift — перехват одной клавиши через CGEventTap с гашением события.
//
// Матчинг только по keyCode. Флаги игнорируются полностью: замер в Фазе 1 показал,
// что после ремапа F13 приходит с kCGEventFlagMaskSecondaryFn, причём ровно с теми
// же флагами (0x00800100), что и fn+F5 — различает эти нажатия только keyCode.

import ApplicationServices
import CoreGraphics
import Foundation

enum KeyTapError: Error, CustomStringConvertible {
    case accessibilityDenied
    case tapCreationFailed
    case runLoopSourceFailed

    var description: String {
        switch self {
        case .accessibilityDenied:
            return "не выдан доступ в Универсальный доступ (Accessibility)"
        case .tapCreationFailed:
            return "CGEvent.tapCreate вернул nil"
        case .runLoopSourceFailed:
            return "CFMachPortCreateRunLoopSource вернул nil"
        }
    }
}

final class KeyTap {
    private let keyCode: Int64
    private let onTrigger: () -> Void
    private var machPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var isActive: Bool { machPort != nil }

    init(keyCode: Int64, onTrigger: @escaping () -> Void) {
        self.keyCode = keyCode
        self.onTrigger = onTrigger
    }

    deinit {
        stop()
    }

    func start() throws {
        guard !isActive else { return }
        // Гасящий tap (.defaultTap) без Accessibility не создаётся — проверяем
        // заранее, чтобы отличить отказ в правах от прочих причин отказа.
        guard AXIsProcessTrusted() else { throw KeyTapError.accessibilityDenied }

        let mask: CGEventMask =
            (CGEventMask(1) << CGEventType.keyDown.rawValue) |
            (CGEventMask(1) << CGEventType.keyUp.rawValue)

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: keyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            throw KeyTapError.tapCreationFailed
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            throw KeyTapError.runLoopSourceFailed
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        machPort = port
        runLoopSource = source
    }

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        if let machPort {
            CGEvent.tapEnable(tap: machPort, enable: false)
            CFMachPortInvalidate(machPort)
        }
        // CF-объекты созданы Swift'ом с +1 и освобождаются ARC при обнулении.
        runLoopSource = nil
        machPort = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Систему периодически глушит наш же tap: по таймауту или по вводу
        // пользователя. Без включения обратно приложение тихо перестаёт работать.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let machPort { CGEvent.tapEnable(tap: machPort, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown || type == .keyUp,
              event.getIntegerValueField(.keyboardEventKeycode) == keyCode
        else {
            return Unmanaged.passUnretained(event)
        }

        // Автоповтор гасим, но не действуем: удержание клавиши не должно
        // превращаться в дребезг мьюта.
        if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            // Работа с CoreAudio уводится из колбэка: долго думающий tap
            // система отключает по таймауту. Возврат nil при этом мгновенный.
            DispatchQueue.main.async { [weak self] in self?.onTrigger() }
        }

        // Гасим и keyDown, и keyUp: иначе фронтовое приложение получит
        // осиротевший keyUp от F13 (в Фазе 1 терминал печатал '^[[25~').
        return nil
    }
}

private func keyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    // passUnretained в userInfo: KeyTap владеет портом и рвёт его в deinit,
    // поэтому колбэк не может выстрелить после смерти объекта.
    let tap = Unmanaged<KeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type: type, event: event)
}
