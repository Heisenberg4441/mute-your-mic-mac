// main.swift — CLI поверх MuteController. Вся логика в Sources/Core,
// здесь только разбор аргументов и печать.
//
// Коды возврата: 0 — успех, 1 — ошибка выполнения, 2 — неверное использование.

import CoreAudio
import Foundation

func printUsage() {
    print("""
    micmutectl — управление мьютом устройства ввода по умолчанию (CoreAudio HAL)

      micmutectl status    состояние, устройство и выбранный механизм глушения
      micmutectl mute      заглушить
      micmutectl unmute    снять глушение
      micmutectl toggle    переключить

    Коды возврата: 0 — успех, 1 — ошибка, 2 — неверные аргументы.
    """)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✗ \(message)\n".utf8))
    exit(1)
}

func loadController() -> MuteController {
    do {
        guard let controller = try MuteController.forDefaultInput() else {
            fail("\(MuteError.noInputDevice)")
        }
        return controller
    } catch let error as CAError {
        fail("\(error)")
    } catch {
        fail("\(error)")
    }
}

func formatVolumes(_ volumes: [AudioObjectPropertyElement: Float]) -> String {
    volumes
        .sorted { $0.key < $1.key }
        .map { element, value in
            let name = element == kAudioObjectPropertyElementMain ? "Main(0)" : "ch\(element)"
            return String(format: "%@=%.3f", name, value)
        }
        .joined(separator: ", ")
}

func runStatus() -> Never {
    let controller = loadController()
    let device = controller.device

    print("устройство : \(device.name)")
    print("  id       : \(device.id)")
    print("  uid      : \(device.uid)")
    print("  каналов  : \(device.inputChannelCount)")
    print("механизм   : \(controller.mechanism)")

    if case .unsupported = controller.mechanism {
        print("состояние  : неизвестно — управлять этим устройством нечем")
        FileHandle.standardError.write(
            Data("✗ \(MuteError.unsupportedDevice(device.name))\n".utf8)
        )
        exit(1)
    }

    do {
        let muted = try controller.isMuted()
        print("состояние  : \(muted ? "ЗАГЛУШЕН" : "не заглушен")")
    } catch {
        fail("\(error)")
    }

    if case .volume = controller.mechanism {
        let current = controller.currentVolumes()
        if !current.isEmpty {
            print("громкость  : \(formatVolumes(current))")
        }
        if let saved = controller.savedVolumes() {
            print("сохранено  : \(formatVolumes(saved))  (точка восстановления)")
        } else {
            print("сохранено  : нет")
        }
    }

    exit(0)
}

func report(_ outcome: MuteOutcome) {
    let state = outcome.isMuted ? "заглушен" : "не заглушен"
    if outcome.wasAlreadyInState {
        print("= микрофон и так \(state) (\(outcome.mechanism))")
    } else {
        print("✓ микрофон \(state) (\(outcome.mechanism))")
    }
    if outcome.restoredWithoutSavedValue {
        print("⚠ прежняя громкость не была сохранена — выставлена 1.000")
    }
}

func runSet(_ muted: Bool) -> Never {
    let controller = loadController()
    do {
        report(try controller.setMuted(muted))
        exit(0)
    } catch {
        fail("\(error)")
    }
}

func runToggle() -> Never {
    let controller = loadController()
    do {
        report(try controller.toggle())
        exit(0)
    } catch {
        fail("\(error)")
    }
}

let arguments = CommandLine.arguments.dropFirst()
guard let command = arguments.first, arguments.count == 1 else {
    printUsage()
    exit(2)
}

switch command {
case "status": runStatus()
case "mute": runSet(true)
case "unmute": runSet(false)
case "toggle": runToggle()
case "-h", "--help", "help":
    printUsage()
    exit(0)
default:
    FileHandle.standardError.write(Data("неизвестная команда: \(command)\n\n".utf8))
    printUsage()
    exit(2)
}
