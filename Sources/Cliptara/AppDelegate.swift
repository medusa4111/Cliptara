import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, @unchecked Sendable {
    private let settings = AppSettings.shared
    private let hotkeyManager = HotkeyManager()
    private let launchAtLoginManager = LaunchAtLoginManager()
    private let screenshotController = ScreenshotController()
    private let screenshotThumbnail = ScreenshotThumbnail()
    private var markupWindows: [ScreenshotMarkupWindow] = []
    private var isCapturingScreenshot = false
    private let windowSelectionController = WindowSelectionController()
    private let flashController = ScreenFlashController.shared
    private let screenRecorder = ScreenRecorder()
    private let updateManager = UpdateManager()
    private var automaticUpdateCheck: Task<Void, Never>?
    private var updateCheck: Task<UpdateCheckResult, Error>?
    private var availableUpdate: RemoteUpdateManifest?
    private var isHandlingUpdateAction = false

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var windowScreenshotMenuItem: NSMenuItem?
    private var settingsMenuItem: NSMenuItem?
    private var checkUpdatesMenuItem: NSMenuItem?
    private var openScreenshotsFolderMenuItem: NSMenuItem?
    private var openVideosFolderMenuItem: NSMenuItem?
    private var compressVideoMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?
    private var isStatusMenuOpen = false
    private var pendingStatusMenuHotkeyAction: (@MainActor @Sendable () -> Void)?

    private var settingsWindowController: SettingsWindowController?
    private var videoCompressionWindowController: VideoCompressionWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        settings.ensureMaterialsDirectories()

        buildStatusMenu()
        setupSettingsWindow()
        setupVideoCompressionWindow()
        configureHotkeys()
        applyStoredLaunchAtLoginState()

        screenRecorder.onRecordingStateChanged = { [weak self] state in
            Task { @MainActor in
                self?.setStatusItemRecordingState(state: state)
            }
        }
        screenRecorder.onRecordingFailed = { [weak self] error in
            self?.showErrorAlert(
                title: Localizer.text("Ошибка записи видео", "Video Recording Error"),
                message: error.localizedDescription
            )
        }

        refreshMenuLocalization()
        setStatusItemRecordingState(state: .idle)
        scheduleAutomaticUpdateCheck()
    }

    func applicationWillTerminate(_ notification: Notification) {
        automaticUpdateCheck?.cancel()
        updateCheck?.cancel()
    }

    private func buildStatusMenu() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self

        let windowScreenshotItem = NSMenuItem(
            title: "",
            action: #selector(captureWindowScreenshot),
            keyEquivalent: ""
        )
        windowScreenshotItem.target = self
        menu.addItem(windowScreenshotItem)
        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let checkUpdatesItem = NSMenuItem(title: "", action: #selector(checkForUpdatesAction), keyEquivalent: "")
        checkUpdatesItem.target = self
        menu.addItem(checkUpdatesItem)

        let openScreenshotsFolderItem = NSMenuItem(title: "", action: #selector(openScreenshotsFolder), keyEquivalent: "")
        openScreenshotsFolderItem.target = self
        menu.addItem(openScreenshotsFolderItem)

        let openVideosFolderItem = NSMenuItem(title: "", action: #selector(openVideosFolder), keyEquivalent: "")
        openVideosFolderItem.target = self
        menu.addItem(openVideosFolderItem)

        let compressVideoItem = NSMenuItem(title: "", action: #selector(openVideoCompressor), keyEquivalent: "")
        compressVideoItem.target = self
        menu.addItem(compressVideoItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu

        self.statusItem = statusItem
        self.statusMenu = menu
        self.windowScreenshotMenuItem = windowScreenshotItem
        self.settingsMenuItem = settingsItem
        self.checkUpdatesMenuItem = checkUpdatesItem
        self.openScreenshotsFolderMenuItem = openScreenshotsFolderItem
        self.openVideosFolderMenuItem = openVideosFolderItem
        self.compressVideoMenuItem = compressVideoItem
        self.quitMenuItem = quitItem
    }

    private func setupSettingsWindow() {
        let controller = SettingsWindowController(settings: settings)

        controller.onAreaHotkeyChanged = { [weak self] hotkey in
            guard let self else { return false }
            var config = settings.hotkeys
            config.areaCapture = hotkey
            return tryApplyHotkeys(config)
        }

        controller.onWindowHotkeyChanged = { [weak self] hotkey in
            guard let self else { return false }
            var config = settings.hotkeys
            config.windowCapture = hotkey
            return tryApplyHotkeys(config)
        }

        controller.onFullHotkeyChanged = { [weak self] hotkey in
            guard let self else { return false }
            var config = settings.hotkeys
            config.fullCapture = hotkey
            return tryApplyHotkeys(config)
        }

        controller.onVideoHotkeyChanged = { [weak self] hotkey in
            guard let self else { return false }
            var config = settings.hotkeys
            config.videoToggle = hotkey
            return tryApplyHotkeys(config)
        }

        controller.onVideoPauseResumeHotkeyChanged = { [weak self] hotkey in
            guard let self else { return false }
            var config = settings.hotkeys
            config.videoPauseResume = hotkey
            return tryApplyHotkeys(config)
        }

        controller.onHotkeyCaptureStateChanged = { [weak self] isCapturing in
            self?.hotkeyManager.setEnabled(!isCapturing)
        }

        controller.onLanguageChanged = { [weak self] language in
            guard let self else { return }
            settings.setLanguage(language)
            refreshMenuLocalization()
            settingsWindowController?.refreshLocalization()
        }

        controller.onScreenshotActionChanged = { [weak self] action in
            self?.settings.setScreenshotAction(action)
        }

        controller.onScreenshotFormatChanged = { [weak self] format in
            self?.settings.setScreenshotFileFormat(format)
        }

        controller.onMuteScreenshotSoundChanged = { [weak self] value in
            self?.settings.setMuteScreenshotSound(value)
        }

        controller.onScreenshotMarkupChanged = { [weak self] enabled in
            guard let self else { return }
            settings.setScreenshotMarkupEnabled(enabled)
            if !enabled { screenshotThumbnail.dismiss() }
        }

        controller.onLaunchAtLoginChanged = { [weak self] enabled in
            self?.setLaunchAtLogin(enabled)
        }

        controller.onVideoFileFormatChanged = { [weak self] format in
            self?.settings.setVideoFileFormat(format)
        }

        controller.onVideoCodecChanged = { [weak self] codec in
            self?.settings.setVideoCodec(codec)
        }

        controller.onVideoFrameRateChanged = { [weak self] frameRate in
            self?.settings.setVideoFrameRate(frameRate)
        }

        controller.onVideoQualityPresetChanged = { [weak self] preset in
            self?.settings.setVideoQualityPreset(preset)
            self?.settingsWindowController?.reloadFromSettings()
        }

        controller.onVideoStartDelayChanged = { [weak self] delay in
            self?.settings.setVideoStartDelaySeconds(delay.rawValue)
        }

        controller.onVideoAudioModeChanged = { [weak self] mode in
            self?.settings.setVideoAudioMode(mode)
        }

        controller.onSeparateMicrophoneTrackChanged = { [weak self] value in
            self?.settings.setSeparateMicrophoneTrack(value)
        }

        controller.onVideoShowCursorChanged = { [weak self] value in
            self?.settings.setVideoShowCursor(value)
        }

        controller.onAutoOpenRecordedVideoChanged = { [weak self] value in
            self?.settings.setAutoOpenRecordedVideo(value)
        }

        controller.onChooseScreenshotsDirectory = { [weak self] in
            self?.chooseScreenshotsDirectory()
        }

        controller.onChooseVideosDirectory = { [weak self] in
            self?.chooseVideosDirectory()
        }

        settingsWindowController = controller
    }

    private func setupVideoCompressionWindow() {
        videoCompressionWindowController = VideoCompressionWindowController(settings: settings)
    }

    private func configureHotkeys() {
        hotkeyManager.onAreaCapture = { [weak self] in
            self?.performAfterClosingStatusMenu {
                Task { @MainActor in
                    await self?.handleAreaScreenshotHotkey()
                }
            }
        }

        hotkeyManager.onWindowCapture = { [weak self] in
            self?.performAfterClosingStatusMenu {
                Task { @MainActor in
                    await self?.handleWindowScreenshot()
                }
            }
        }

        hotkeyManager.onFullCapture = { [weak self] in
            self?.performAfterClosingStatusMenu {
                Task { @MainActor in
                    await self?.handleFullScreenshotHotkey()
                }
            }
        }

        hotkeyManager.onVideoToggle = { [weak self] in
            self?.performAfterClosingStatusMenu {
                Task { @MainActor in
                    await self?.handleVideoToggleHotkey()
                }
            }
        }

        hotkeyManager.onVideoPauseResume = { [weak self] in
            self?.performAfterClosingStatusMenu {
                Task { @MainActor in
                    await self?.handleVideoPauseResumeHotkey()
                }
            }
        }

        hotkeyManager.registerHotkeys(configuration: settings.hotkeys)
    }

    private func tryApplyHotkeys(_ configuration: HotkeyConfiguration) -> Bool {
        if let conflictMessage = validateHotkeyConflicts(configuration) {
            showErrorAlert(
                title: Localizer.text("Конфликт горячих клавиш", "Hotkey conflict"),
                message: conflictMessage
            )
            return false
        }

        settings.setHotkeys(configuration)
        hotkeyManager.registerHotkeys(configuration: configuration)
        return true
    }

    private func validateHotkeyConflicts(_ configuration: HotkeyConfiguration) -> String? {
        let windowHotkeyConflicts = [
            configuration.areaCapture,
            configuration.fullCapture,
            configuration.videoToggle,
            configuration.videoPauseResume
        ].contains { configuration.windowCapture.matches($0) }

        if windowHotkeyConflicts {
            return Localizer.text(
                "Горячая клавиша скриншота окна конфликтует с другой горячей клавишей.",
                "Window screenshot hotkey conflicts with another hotkey."
            )
        }

        if configuration.areaCapture.matches(configuration.fullCapture) {
            return Localizer.text(
                "Горячие клавиши для области и полного экрана не должны совпадать.",
                "Area and full-screen hotkeys must be different."
            )
        }

        if configuration.areaCapture.matches(configuration.videoToggle) {
            return Localizer.text(
                "Горячая клавиша области конфликтует с горячей клавишей видео.",
                "Area hotkey conflicts with video hotkey."
            )
        }

        if configuration.fullCapture.matches(configuration.videoToggle) {
            return Localizer.text(
                "Горячая клавиша полного экрана конфликтует с горячей клавишей видео.",
                "Full-screen hotkey conflicts with video hotkey."
            )
        }

        if configuration.videoPauseResume.matches(configuration.areaCapture) {
            return Localizer.text(
                "Горячая клавиша паузы видео конфликтует с горячей клавишей области.",
                "Video pause hotkey conflicts with area hotkey."
            )
        }

        if configuration.videoPauseResume.matches(configuration.fullCapture) {
            return Localizer.text(
                "Горячая клавиша паузы видео конфликтует с горячей клавишей полного экрана.",
                "Video pause hotkey conflicts with full-screen hotkey."
            )
        }

        if configuration.videoPauseResume.matches(configuration.videoToggle) {
            return Localizer.text(
                "Горячие клавиши старт/стоп и пауза/продолжить не должны совпадать.",
                "Start/stop and pause/resume hotkeys must be different."
            )
        }

        return nil
    }

    private func handleWindowScreenshot() async {
        await takeScreenshot {
            hotkeyManager.setEnabled(false)
            defer { hotkeyManager.setEnabled(true) }
            guard let windowID = try await windowSelectionController.selectWindow() else {
                return .cancelled
            }

            return try await screenshotController.captureWindow(
                windowID: windowID,
                action: settings.screenshotAction,
                format: settings.screenshotFileFormat,
                muteSound: settings.muteScreenshotSound,
                directory: settings.screenshotsDirectory
            )
        }
    }

    private func handleAreaScreenshotHotkey() async {
        await takeScreenshot {
            try await Task.sleep(for: .milliseconds(180))
            return try await screenshotController.captureSelectedArea(
                action: settings.screenshotAction,
                format: settings.screenshotFileFormat,
                muteSound: settings.muteScreenshotSound,
                directory: settings.screenshotsDirectory
            )
        }
    }

    private func handleFullScreenshotHotkey() async {
        await takeScreenshot(flash: true) {
            try await screenshotController.captureFullScreen(
                action: settings.screenshotAction,
                format: settings.screenshotFileFormat,
                muteSound: settings.muteScreenshotSound,
                directory: settings.screenshotsDirectory
            )
        }
    }

    private func takeScreenshot(flash: Bool = false, capture: () async throws -> ScreenshotCaptureResult) async {
        guard !isCapturingScreenshot else { return }
        isCapturingScreenshot = true
        defer { isCapturingScreenshot = false }
        screenshotThumbnail.dismiss()
        do {
            guard case .captured(let screenshot) = try await capture() else { return }
            if flash { flashController.flash() }
            guard settings.screenshotMarkupEnabled else { return }
            screenshotThumbnail.show(screenshot) { [weak self] in
                self?.openMarkup(screenshot)
            }
        } catch is CancellationError {
            return
        } catch {
            showErrorAlert(
                title: Localizer.text("Ошибка скриншота", "Screenshot Error"),
                message: error.localizedDescription
            )
        }
    }

    private func openMarkup(_ screenshot: ScreenshotImage) {
        let editor = ScreenshotMarkupWindow(screenshot: screenshot)
        markupWindows.append(editor)
        editor.window?.delegate = self
        editor.showWindow(nil)
        NSApp.activate()
        editor.window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        markupWindows.removeAll { $0.window === window }
    }

    private func handleVideoToggleHotkey() async {
        if screenRecorder.isStopInProgress {
            refreshStatusItemFromRecorderState()
            return
        }

        if screenRecorder.isRecording {
            do {
                let outputURL = try await screenRecorder.stopRecording()
                if settings.autoOpenRecordedVideo {
                    NSWorkspace.shared.open(outputURL)
                }
                refreshStatusItemFromRecorderState()
                if let warning = screenRecorder.audioWarning {
                    showErrorAlert(title: Localizer.text("Звук записи", "Recording Audio"), message: warning)
                }
            } catch {
                if let recorderError = error as? ScreenRecorderError, recorderError == .stopInProgress {
                    refreshStatusItemFromRecorderState()
                    return
                }
                showErrorAlert(
                    title: Localizer.text("Ошибка записи видео", "Video Recording Error"),
                    message: error.localizedDescription
                )
                refreshStatusItemFromRecorderState()
            }
            return
        }

        do {
            let countdown = settings.videoStartDelaySeconds
            if countdown > 0 {
                try? await Task.sleep(nanoseconds: UInt64(countdown) * 1_000_000_000)
            }

            _ = try await screenRecorder.startRecording(
                audioMode: settings.videoAudioMode,
                separateMicrophone: settings.separateMicrophoneTrack,
                targetBitrateKbps: settings.videoQualityPreset.targetBitrateKbps,
                outputDirectory: settings.videosDirectory,
                fileFormat: settings.videoFileFormat,
                codec: settings.videoCodec,
                frameRate: settings.videoFrameRate,
                showCursor: settings.videoShowCursor
            )
            refreshStatusItemFromRecorderState()
        } catch {
            showErrorAlert(
                title: Localizer.text("Ошибка записи видео", "Video Recording Error"),
                message: error.localizedDescription
            )
            refreshStatusItemFromRecorderState()
        }
    }

    private func handleVideoPauseResumeHotkey() async {
        if screenRecorder.isStopInProgress || !screenRecorder.isRecording {
            return
        }

        do {
            if screenRecorder.isPaused {
                try await screenRecorder.resumeRecording()
            } else {
                try await screenRecorder.pauseRecording()
            }
            refreshStatusItemFromRecorderState()
        } catch {
            if let recorderError = error as? ScreenRecorderError, recorderError == .stopInProgress {
                refreshStatusItemFromRecorderState()
                return
            }
            showErrorAlert(
                title: Localizer.text("Ошибка записи видео", "Video Recording Error"),
                message: error.localizedDescription
            )
            refreshStatusItemFromRecorderState()
        }
    }

    private func refreshStatusItemFromRecorderState() {
        setStatusItemRecordingState(state: screenRecorder.recordingState)
    }

    private func setStatusItemRecordingState(state: ScreenRecordingState) {
        guard let button = statusItem?.button else {
            return
        }

        if screenRecorder.isPreparingMicrophone {
            let image = NSImage(
                systemSymbolName: "hourglass",
                accessibilityDescription: Localizer.text("Подготовка микрофона", "Preparing microphone")
            )
            image?.isTemplate = false
            button.image = image
            button.contentTintColor = .systemOrange
            button.title = image == nil ? "…" : ""
            return
        }

        let symbolName: String
        let tintColor: NSColor?
        switch state {
        case .idle:
            symbolName = "camera.viewfinder"
            tintColor = nil
        case .recording:
            symbolName = "record.circle.fill"
            tintColor = .systemRed
        case .paused:
            symbolName = "pause.circle.fill"
            tintColor = .systemOrange
        }

        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            symbol.isTemplate = (state == .idle)
            button.image = symbol
            button.contentTintColor = tintColor
            button.title = ""
        } else {
            button.contentTintColor = nil
            button.image = nil
            button.title = "Cliptara"
        }
    }

    private func refreshMenuLocalization() {
        windowScreenshotMenuItem?.title = Localizer.text("Скриншот окна", "Window screenshot")
        settingsMenuItem?.title = Localizer.text("Настройки", "Settings")
        refreshUpdateMenuTitle()
        openScreenshotsFolderMenuItem?.title = Localizer.text("Открыть папку со скриншотами", "Open screenshots folder")
        openVideosFolderMenuItem?.title = Localizer.text("Открыть папку с видео", "Open videos folder")
        compressVideoMenuItem?.title = Localizer.text("Уменьшить размер видеофайла", "Reduce video file size")
        quitMenuItem?.title = Localizer.text("Выход", "Quit")

        if let button = statusItem?.button {
            button.toolTip = Localizer.text(
                "Cliptara: Ctrl+` область, Ctrl+1 экран, Ctrl+2 старт/стоп, Ctrl+3 пауза/продолжить",
                "Cliptara: Ctrl+` area, Ctrl+1 screen, Ctrl+2 start/stop, Ctrl+3 pause/resume"
            )
        }
    }

    @objc
    private func captureWindowScreenshot() {
        performAfterClosingStatusMenu { [weak self] in
            Task { @MainActor in
                await self?.handleWindowScreenshot()
            }
        }
    }

    @objc
    private func openSettings() {
        settingsWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc
    private func checkForUpdatesAction() {
        Task { @MainActor [weak self] in
            await self?.handleUpdateMenuAction()
        }
    }

    @objc
    private func openScreenshotsFolder() {
        settings.ensureMaterialsDirectories()
        NSWorkspace.shared.open(settings.screenshotsDirectory)
    }

    @objc
    private func openVideosFolder() {
        settings.ensureMaterialsDirectories()
        NSWorkspace.shared.open(settings.videosDirectory)
    }

    @objc
    private func openVideoCompressor() {
        videoCompressionWindowController?.refreshLocalization()
        videoCompressionWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc
    private func quitApp() {
        NSApp.terminate(nil)
    }

    private func showErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: Localizer.text("OK", "OK"))
        alert.runModal()
    }

    private func performAfterClosingStatusMenu(_ action: @escaping @MainActor @Sendable () -> Void) {
        guard isStatusMenuOpen, let menu = statusMenu else {
            action()
            return
        }

        guard pendingStatusMenuHotkeyAction == nil else {
            return
        }
        pendingStatusMenuHotkeyAction = action
        menu.cancelTrackingWithoutAnimation()
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusMenu {
            refreshUpdateMenuTitle()
            isStatusMenuOpen = true
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusMenu {
            isStatusMenuOpen = false
            refreshUpdateMenuTitle()
            let action = pendingStatusMenuHotkeyAction
            pendingStatusMenuHotkeyAction = nil
            if let action {
                DispatchQueue.main.async(execute: action)
            }
        }
    }

    private func chooseScreenshotsDirectory() {
        let panel = NSOpenPanel()
        panel.title = Localizer.text("Выберите папку для скриншотов", "Choose screenshots folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.screenshotsDirectory

        if panel.runModal() == .OK, let url = panel.url {
            settings.setScreenshotsDirectory(url)
            settingsWindowController?.reloadFromSettings()
        }
    }

    private func chooseVideosDirectory() {
        let panel = NSOpenPanel()
        panel.title = Localizer.text("Выберите папку для видео", "Choose videos folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.videosDirectory

        if panel.runModal() == .OK, let url = panel.url {
            settings.setVideosDirectory(url)
            settingsWindowController?.reloadFromSettings()
        }
    }

    private func scheduleAutomaticUpdateCheck(after delay: Duration = .seconds(300)) {
        automaticUpdateCheck = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
                try Task.checkCancellation()
            } catch {
                return
            }
            guard let self else { return }
            self.automaticUpdateCheck = nil
            _ = try? await self.performUpdateCheck()
        }
    }

    private func performUpdateCheck() async throws -> UpdateCheckResult {
        if let updateCheck { return try await updateCheck.value }

        let task = Task {
            let result = try await updateManager.checkForUpdates()
            try Task.checkCancellation()
            switch result {
            case .upToDate:
                availableUpdate = nil
            case .updateAvailable(let update):
                availableUpdate = update
            }
            if !isStatusMenuOpen { refreshUpdateMenuTitle() }
            return result
        }
        updateCheck = task
        defer { updateCheck = nil }
        return try await task.value
    }

    private func refreshUpdateMenuTitle() {
        guard let item = checkUpdatesMenuItem else { return }
        if let update = availableUpdate {
            let format = Localizer.text("Обновить до версии %@", "Update to version %@")
            let title = String(format: format, update.version)
            item.title = title
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.foregroundColor: NSColor.systemGreen]
            )
        } else {
            item.attributedTitle = nil
            item.title = Localizer.text("Проверить обновления…", "Check for updates…")
        }
    }

    private func handleUpdateMenuAction() async {
        guard !isHandlingUpdateAction else { return }
        isHandlingUpdateAction = true
        defer { isHandlingUpdateAction = false }

        automaticUpdateCheck?.cancel()
        automaticUpdateCheck = nil
        if let availableUpdate {
            await promptAndInstall(availableUpdate)
            return
        }

        do {
            let result = try await performUpdateCheck()
            switch result {
            case .upToDate:
                showInfoAlert(
                    title: Localizer.text("Обновления", "Updates"),
                    message: Localizer.text("У вас уже установлена последняя версия.", "You already have the latest version.")
                )
            case .updateAvailable(let update):
                await promptAndInstall(update)
            }
        } catch is CancellationError {
            return
        } catch {
            showErrorAlert(
                title: Localizer.text("Ошибка проверки обновлений", "Update Check Error"),
                message: error.localizedDescription
            )
        }
    }

    private func promptAndInstall(_ update: RemoteUpdateManifest) async {
        let notes = update.releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let message = String(
            format: Localizer.text(
                "Найдена новая версия %@.\nТекущая версия: %@.",
                "A new version %@ is available.\nCurrent version: %@."
            ),
            update.version,
            updateManager.currentAppVersion
        )
        let details = notes.isEmpty ? message : "\(message)\n\n\(notes)"

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = Localizer.text("Доступно обновление", "Update Available")
        alert.informativeText = details
        alert.addButton(withTitle: Localizer.text("Установить обновление", "Install Update"))
        alert.addButton(withTitle: Localizer.text("Позже", "Later"))

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else {
            return
        }

        do {
            try await updateManager.downloadAndInstall(update)
        } catch let updateError as UpdateManagerError {
            switch updateError {
            case .manualInstallRequired(let packageURL):
                NSWorkspace.shared.open(packageURL)
                showInfoAlert(
                    title: Localizer.text("Ручная установка", "Manual Installation"),
                    message: Localizer.text(
                        "Автоустановка недоступна. Открыл пакет обновления, установите приложение вручную.",
                        "Automatic install is unavailable. The update package was opened, install manually."
                    )
                )
            default:
                showErrorAlert(
                    title: Localizer.text("Ошибка обновления", "Update Error"),
                    message: updateError.localizedDescription
                )
            }
        } catch {
            showErrorAlert(
                title: Localizer.text("Ошибка обновления", "Update Error"),
                message: error.localizedDescription
            )
        }
    }

    private func showInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: Localizer.text("OK", "OK"))
        alert.runModal()
    }

    private func applyStoredLaunchAtLoginState() {
        do {
            try launchAtLoginManager.setEnabled(settings.launchAtLogin)
        } catch {
            settings.setLaunchAtLogin(false)
        }
        settings.setLaunchAtLogin(launchAtLoginManager.isEnabled())
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try launchAtLoginManager.setEnabled(enabled)
            settings.setLaunchAtLogin(launchAtLoginManager.isEnabled())
        } catch {
            settings.setLaunchAtLogin(launchAtLoginManager.isEnabled())
            settingsWindowController?.reloadFromSettings()
            showErrorAlert(
                title: Localizer.text("Автозапуск", "Launch at Login"),
                message: error.localizedDescription
            )
        }
    }

}
