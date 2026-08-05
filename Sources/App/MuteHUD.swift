// MuteHUD.swift — плашка «микрофон включён/выключен» по центру экрана.
//
// Зачем своё окно, а не системное уведомление: смысл HUD в том, чтобы быть
// видимым как раз в звонке на весь экран, а баннеры уведомлений поверх чужого
// полноэкранного приложения не показываются (и в «Не беспокоить» — вообще).
//
// Всё здесь обязано вызываться с главной очереди: AppKit не потокобезопасен,
// а единственный источник вызовов — toggleMute() из AppDelegate.

import AppKit

/// Панель, которая ни при каких обстоятельствах не становится ключевой.
/// У borderless + nonactivatingPanel это и так поведение по умолчанию —
/// подкласс страхует от того, что кто-нибудь однажды добавит в styleMask
/// `.titled` и молча отберёт фокус у полноэкранного приложения.
private final class NonFocusablePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class MuteHUD {
    /// Сколько висим на полной непрозрачности до начала затухания.
    /// Уведомление должно быть заметно боковым зрением и не мешать — отсюда доли секунды.
    private static let holdDuration: TimeInterval = 0.75
    private static let fadeDuration: TimeInterval = 0.3

    private static let cornerRadius: CGFloat = 20
    private static let side: CGFloat = 200
    private static let contentInset: CGFloat = 20
    private static let iconPointSize: CGFloat = 68
    /// Коробка под иконку фиксирована: mic.slash.fill шире mic.fill, и без этого
    /// плашка меняла бы размер между двумя состояниями.
    private static let iconBox = NSSize(width: 92, height: 76)
    private static let captionMaxWidth: CGFloat = 260

    private var panel: NSPanel?
    private var iconView: NSImageView?
    private var captionView: NSTextField?
    private var hideWork: DispatchWorkItem?
    /// Рендер SF Symbol с конфигурацией не бесплатен, а путь горячий —
    /// каждое нажатие клавиши. Держим готовые картинки.
    private var symbolCache: [String: NSImage] = [:]

    /// Каждый показ увеличивает счётчик. Отложенное скрытие и completion-хендлер
    /// затухания сверяются с ним и молча выходят, если их показ уже сменился
    /// следующим — иначе быстрое второе нажатие погасило бы свежую плашку.
    /// Одной отмены DispatchWorkItem мало: он мог уже начать исполняться.
    private var generation = 0

    // MARK: - Публичное

    func show(muted: Bool) {
        show(
            symbolName: muted ? "mic.slash.fill" : "mic.fill",
            fallbackText: muted ? "🔇" : "🎤",
            caption: muted ? "Микрофон выключен" : "Микрофон включён"
        )
    }

    func showProblem(_ text: String) {
        show(symbolName: "exclamationmark.triangle.fill", fallbackText: "⚠️", caption: text)
    }

    /// Создать окно заранее. Первый orderFront заводит поверхность в window server,
    /// и без прогрева самая первая плашка появляется заметно рвано — а первая
    /// как раз и есть та, по которой судят, работает ли всё.
    func prewarm() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.orderOut(nil)
    }

    /// Убрать немедленно, без анимации — для выхода из приложения.
    func dismiss() {
        generation &+= 1
        hideWork?.cancel()
        hideWork = nil
        panel?.orderOut(nil)
    }

    // MARK: - Показ

    private func show(symbolName: String, fallbackText: String, caption: String) {
        let panel = self.panel ?? makePanel()
        self.panel = panel

        apply(symbolName: symbolName, fallbackText: fallbackText, caption: caption, in: panel)
        position(panel)

        // Счётчик поднимаем последним из подготовки: если бы выше был ранний
        // выход, идущее затухание осталось бы без своего completion (токен уже
        // не совпадает), и плашка зависла бы на экране полупрозрачной навсегда.
        generation &+= 1
        let token = generation

        // Прерываем возможное затухание предыдущего показа. Прямого присваивания
        // мало: у NSWindow.alphaValue нет разделения на модель и представление,
        // и запущенная анимация просто перезапишет значение на следующем кадре.
        // Вытесняем её анимацией той же цели нулевой длительности.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        // Не makeKeyAndOrderFront: фокус у чужого приложения отбирать нельзя,
        // иначе нажатие клавиши в полноэкранном звонке выдёргивало бы из него.
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fadeOut(token: token) }
        hideWork = work
        // Главная очередь дренится во всех common-режимах run loop. Timer в режиме
        // .default тут вставал бы: своё меню в строке состояния переводит run loop
        // в .eventTracking, и плашка висела бы до закрытия меню.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDuration, execute: work)
    }

    private func fadeOut(token: Int) {
        guard let panel, token == generation else { return }
        hideWork = nil

        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.orderOut(nil)
            return
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Вытесненная анимация свой completion всё равно зовёт, поэтому
            // сверяемся с токеном: показ мог смениться, пока шло затухание.
            guard let self, token == self.generation else { return }
            panel.orderOut(nil)
        })
    }

    // MARK: - Содержимое

    private func apply(symbolName: String, fallbackText: String, caption: String, in panel: NSPanel) {
        if let image = symbol(named: symbolName, description: caption) {
            iconView?.image = image
            iconView?.isHidden = false
            captionView?.stringValue = caption
        } else {
            // Символа в системе нет — рисуем текстом, но плашку не теряем.
            iconView?.image = nil
            iconView?.isHidden = true
            captionView?.stringValue = "\(fallbackText)\n\(caption)"
        }

        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        panel.setContentSize(content.fittingSize)
        // Тень у прозрачного окна считается по альфе содержимого и после смены
        // размера остаётся от прежнего — без этого от длинного текста ошибки
        // оставался бы контур поверх короткой плашки.
        panel.invalidateShadow()
    }

    private func symbol(named name: String, description: String) -> NSImage? {
        if let cached = symbolCache[name] { return cached }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: description) else {
            return nil
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: Self.iconPointSize, weight: .regular)
        let configured = image.withSymbolConfiguration(configuration) ?? image
        symbolCache[name] = configured
        return configured
    }

    private func position(_ panel: NSPanel) {
        // NSScreen.main — экран с окном, получающим события клавиатуры, то есть
        // тот, куда сейчас смотрит пользователь. Бывает nil (все дисплеи спят),
        // поэтому с запасным вариантом. Пересчитываем на каждый показ: объекты
        // NSScreen инвалидируются при смене конфигурации дисплеев, и кэшировать
        // их или их frame нельзя — панель уехала бы за пределы всех экранов.
        guard let screen = NSScreen.main ?? screenUnderMouse() ?? NSScreen.screens.first else {
            return
        }
        // frame, а не visibleFrame: плашка на уровне .screenSaver рисуется и
        // поверх строки меню, так что геометрический центр здесь честнее.
        let bounds = screen.frame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2
        ))
    }

    private func screenUnderMouse() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) }
    }

    // MARK: - Построение окна

    private func makePanel() -> NSPanel {
        let panel = NonFocusablePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        // Набор свойств ниже целиком служит одному: показаться поверх чужого
        // полноэкранного приложения, ничего у него не отобрав. По одному флагу
        // из каждой взаимоисключающей группы collectionBehavior, и выставить
        // их надо до первого orderFront.
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Тень отделяет плашку от фона и корректна по форме, потому что
        // скругление задано maskImage контентной вьюхи, а не обрезкой слоя.
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        // По умолчанию .default: AppKit подмешал бы собственный фейд поверх нашего.
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = false
        panel.isExcludedFromWindowsMenu = true
        // Тёмный HUD читается поверх любого фона одинаково, поэтому оформление
        // фиксируем, а не отдаём системной теме. Именно .darkAqua: .vibrantDark —
        // легаси до 10.14 и даёт неверные системные цвета.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.alphaValue = 0

        let effect = NSVisualEffectView()
        // Не .hudWindow, хотя название и просится: он пропускает больше половины
        // фона, и поверх светлого полноэкранного окна (слайд, документ, яркое
        // видео) плашка выцветает до средне-серой — замер дал контраст с белой
        // подписью 2.55:1 при пороге читаемости 4.5:1. У .underWindowBackground
        // на том же фоне 7.9:1, и при этом на чёрном фоне он не сливается в ноль,
        // в отличие от .hudWindow с затемняющей подложкой.
        effect.material = .underWindowBackground
        effect.blendingMode = .behindWindow
        // .active, а не по активности окна: панель никогда не станет ключевой,
        // и при значении по умолчанию материал рисовался бы «неактивным» —
        // почти сплошным тёмным прямоугольником без размытия.
        effect.state = .active
        // Скругление материала — maskImage: только с ней тень окна получает
        // скруглённую форму, а не прямоугольную с торчащими углами.
        effect.maskImage = Self.roundedMask(radius: Self.cornerRadius)
        // Обводка очерчивает край поверх тёмного фона. Именно на слое и без
        // masksToBounds: обрезка слоя сломала бы тень окна.
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.cornerRadius
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyDown
        // Обязательно: символ приходит template-картинкой и без тинта
        // нарисовался бы чёрным по тёмному.
        icon.contentTintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false

        let caption = NSTextField(labelWithString: "")
        caption.font = .systemFont(ofSize: 13, weight: .medium)
        caption.textColor = .white
        caption.alignment = .center
        caption.lineBreakMode = .byWordWrapping
        caption.maximumNumberOfLines = 3
        caption.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [icon, caption])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(stack)

        let inset = Self.contentInset
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: effect.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(greaterThanOrEqualTo: effect.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: effect.bottomAnchor, constant: -inset),

            icon.widthAnchor.constraint(equalToConstant: Self.iconBox.width),
            icon.heightAnchor.constraint(equalToConstant: Self.iconBox.height),
            caption.widthAnchor.constraint(lessThanOrEqualToConstant: Self.captionMaxWidth),

            effect.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.side),
            effect.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.side),
        ])

        panel.contentView = effect
        self.iconView = icon
        self.captionView = caption
        return panel
    }

    /// Растяжимая маска скруглённого прямоугольника: центр тянется, углы — нет.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
