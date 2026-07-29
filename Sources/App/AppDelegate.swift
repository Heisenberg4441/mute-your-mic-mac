// AppDelegate.swift — иконка в menu bar, перехват клавиши, запрос Accessibility.
// Логика мьюта целиком в Sources/Core, здесь только состояние UI.

import AppKit
import ApplicationServices
import CoreAudio
import Foundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// Виртуальный keyCode F13. Подтверждён замером в Фазе 1 после ремапа
    /// 0xC000000CF → 0x700000068. Это НЕ HID usage 0x68.
    private static let f13KeyCode: Int64 = 105

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let stateItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let deviceItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let problemItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var permissionItem: NSMenuItem!
    private var permissionSeparator: NSMenuItem!
    private var loginItem: NSMenuItem!

    private var controller: MuteController?
    private var watcher: DefaultInputDeviceWatcher?
    private var keyTap: KeyTap?
    private var permissionTimer: Timer?
    private var didShowPermissionAlert = false

    /// Логическое состояние мьюта. При смене устройства ввода переносится на новое.
    private var isMuted = false
    private var problem: String?

    // MARK: - Жизненный цикл

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.menu = menu

        loadController(adoptHardwareState: true)
        startWatchingDeviceChanges()

        keyTap = KeyTap(keyCode: Self.f13KeyCode) { [weak self] in
            self?.toggleMute()
        }
        startKeyTap()

        updateUI()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Состояние mute намеренно не сбрасываем: это системное свойство устройства,
        // и молча его менять при выходе было бы неожиданно.
        keyTap?.stop()
    }

    // MARK: - Меню

    private func buildMenu() {
        menu.delegate = self

        for item in [stateItem, deviceItem, problemItem] {
            item.isEnabled = false
            menu.addItem(item)
        }

        // Разделитель скрывается вместе с пунктом ниже, иначе при выданном
        // доступе в меню оставались бы два разделителя подряд.
        permissionSeparator = .separator()
        menu.addItem(permissionSeparator)

        permissionItem = NSMenuItem(
            title: "Выдать доступ в Универсальный доступ…",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        permissionItem.target = self
        menu.addItem(permissionItem)

        menu.addItem(.separator())

        loginItem = NSMenuItem(
            title: "Запускать при входе",
            action: #selector(toggleLoginItem),
            keyEquivalent: ""
        )
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Выйти", action: #selector(quit), keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Автозапуск
    //
    // SMAppService работает только с бандлом: у голого бинаря нет bundleIdentifier,
    // и регистрировать нечего. Поэтому пункт в таком запуске выключен.

    private var isBundled: Bool { Bundle.main.bundleIdentifier != nil }

    @objc private func toggleLoginItem() {
        guard isBundled else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
            problem = nil
        } catch {
            problem = "автозапуск: \(error.localizedDescription)"
            reportToStderr(error)
        }
        updateUI()
    }

    private func updateLoginItem() {
        guard isBundled else {
            loginItem.title = "Запускать при входе (только для установленного .app)"
            loginItem.state = .off
            loginItem.isEnabled = false
            return
        }
        loginItem.isEnabled = true
        switch SMAppService.mainApp.status {
        case .enabled:
            loginItem.title = "Запускать при входе"
            loginItem.state = .on
        case .requiresApproval:
            // Регистрация прошла, но пользователь должен подтвердить её в настройках.
            loginItem.title = "Запускать при входе (подтвердить в Настройках → Основные)"
            loginItem.state = .mixed
        default:
            loginItem.title = "Запускать при входе"
            loginItem.state = .off
        }
    }

    /// Вызывается перед показом меню — подхватывает изменения mute, сделанные снаружи
    /// (другим приложением или micmutectl).
    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshMuteState()
        updateUI()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    // MARK: - Устройство и мьют

    private func loadController(adoptHardwareState: Bool) {
        do {
            controller = try MuteController.forDefaultInput()
            if controller == nil {
                problem = "\(MuteError.noInputDevice)"
                return
            }
            problem = nil
            if adoptHardwareState {
                // Не навязываем состояние при старте, а принимаем текущее.
                isMuted = (try? controller?.isMuted()) ?? false
            }
        } catch {
            controller = nil
            problem = "\(error)"
        }
    }

    private func refreshMuteState() {
        guard let controller else { return }
        if let actual = try? controller.isMuted() {
            isMuted = actual
            problem = nil
        }
    }

    private func toggleMute() {
        guard let controller else {
            loadController(adoptHardwareState: true)
            updateUI()
            return
        }
        do {
            let outcome = try controller.toggle()
            isMuted = outcome.isMuted
            problem = nil
        } catch {
            problem = "\(error)"
            reportToStderr(error)
        }
        updateUI()
    }

    private func startWatchingDeviceChanges() {
        do {
            watcher = try DefaultInputDeviceWatcher { [weak self] in
                self?.handleDeviceChange()
            }
        } catch {
            // Мьют продолжит работать, просто не переедет автоматически на новое устройство.
            problem = "смена устройства не отслеживается: \(error)"
            reportToStderr(error)
        }
    }

    /// Устройство ввода сменилось — переносим на него текущее логическое состояние.
    private func handleDeviceChange() {
        let intended = isMuted
        loadController(adoptHardwareState: false)
        guard let controller else {
            updateUI()
            return
        }
        do {
            let outcome = try controller.setMuted(intended)
            isMuted = outcome.isMuted
            problem = nil
        } catch {
            problem = "\(error)"
            reportToStderr(error)
        }
        updateUI()
    }

    // MARK: - Accessibility

    private func startKeyTap() {
        guard let keyTap else { return }
        do {
            try keyTap.start()
            stopPermissionPolling()
        } catch KeyTapError.accessibilityDenied {
            startPermissionPolling()
            // Модальный диалог нельзя показывать синхронно: он блокирует
            // остаток инициализации, и до его закрытия иконка в menu bar пустая.
            DispatchQueue.main.async { [weak self] in self?.requestAccessibilityOnce() }
        } catch {
            problem = "перехват клавиши не работает: \(error)"
            reportToStderr(error)
        }
    }

    private func requestAccessibilityOnce() {
        guard !didShowPermissionAlert else { return }
        didShowPermissionAlert = true

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "MicMute нужен доступ в «Универсальный доступ»"
        alert.informativeText = """
        Без этого доступа приложение не может погасить нажатие клавиши, и F5 \
        будет проваливаться в активное приложение как F13.

        Доступ к микрофону при этом не запрашивается: MicMute не записывает звук, \
        а только переключает свойство mute у устройства ввода.

        Системные настройки → Конфиденциальность и безопасность → \
        Универсальный доступ → включить MicMute.
        """
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Позже")

        if alert.runModal() == .alertFirstButtonReturn {
            openAccessibilitySettings()
        }
    }

    @objc private func openAccessibilitySettings() {
        // Этот вызов с prompt=true не только показывает системный диалог,
        // но и регистрирует приложение в списке — иначе его там просто нет,
        // и включать нечего.
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)

        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
            NSWorkspace.shared.open(url)
        }
        startPermissionPolling()
    }

    /// TCC не уведомляет о выдаче права, поэтому опрашиваем.
    private func startPermissionPolling() {
        guard permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) {
            [weak self] _ in
            guard let self else { return }
            guard AXIsProcessTrusted() else { return }
            self.startKeyTap()
            self.updateUI()
        }
    }

    private func stopPermissionPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    // MARK: - Отображение

    private func updateUI() {
        let tapActive = keyTap?.isActive ?? false
        let controllable = controller != nil && !isUnsupported

        let symbolName: String
        if !controllable || !tapActive {
            symbolName = "exclamationmark.triangle.fill"
        } else {
            symbolName = isMuted ? "mic.slash.fill" : "mic.fill"
        }

        if let button = statusItem.button {
            let description = isMuted ? "Микрофон заглушён" : "Микрофон включён"
            if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: description) {
                image.isTemplate = true  // подхватывает светлую/тёмную строку меню
                button.image = image
                button.title = ""
            } else {
                // На случай отсутствия символа в системе — не оставлять пустую кнопку.
                button.image = nil
                button.title = isMuted ? "🔇" : "🎤"
            }
        }

        stateItem.title = controllable
            ? (isMuted ? "Микрофон заглушён" : "Микрофон включён")
            : "Микрофон недоступен"
        deviceItem.title = controller?.device.name ?? "устройство ввода не найдено"

        problemItem.title = problem ?? ""
        problemItem.isHidden = (problem == nil)

        permissionItem.isHidden = tapActive
        permissionSeparator.isHidden = tapActive

        updateLoginItem()
    }

    private var isUnsupported: Bool {
        guard let controller else { return true }
        if case .unsupported = controller.mechanism { return true }
        return false
    }

    private func reportToStderr(_ error: Error) {
        FileHandle.standardError.write(Data("MicMute: \(error)\n".utf8))
    }
}
