import AppKit
import Combine
import Foundation
import KeyboardCore
import OSLog
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

struct CodexDeckPress: Identifiable {
    let id = UUID()
    let date: Date
    let key: String
    let action: String
    let detail: String
}

private extension HyperdeckRGBColor {
    static let off = Self(red: 0, green: 0, blue: 0)
    static let attentionRed = Self(red: 255, green: 24, blue: 48)
}

private struct CodexLampFrame: Equatable {
    let button1: HyperdeckRGBColor
    let button2: HyperdeckRGBColor

    static let off = CodexLampFrame(button1: .off, button2: .off)

    var statusLights: [SayoStatusLight] {
        self == .off ? [] : [
            SayoStatusLight(number: 0, red: button1.red, green: button1.green, blue: button1.blue),
            SayoStatusLight(number: 1, red: button2.red, green: button2.green, blue: button2.blue),
        ]
    }
}

enum ScriptPreset: String, CaseIterable, Identifiable {
    case tap
    case repeatWhileHeld
    case codexBlue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tap: "Tap a key"
        case .repeatWhileHeld: "Repeat while held"
        case .codexBlue: "Set LED Codex blue"
        }
    }
}

private struct ExtendedDeviceConfiguration: Equatable {
    var loadedFully = false
    var lighting: [SayoLightingV2Configuration] = []
    var colorTables: [SayoIndexedRecord] = []
    var scriptSlots: [SayoNamedSlot] = []
    var scriptImage: [UInt8] = []
    var passwordSlots: [SayoNamedSlot] = []
    var stringSlots: [SayoIndexedRecord] = []
    var deviceName = ""
    var identity: SayoDeviceIdentityConfiguration?
    var message = "Connect the keyboard to load its full configuration."
}

@MainActor
final class AppModel: ObservableObject {
    let hyperdeck: HyperdeckController
    @Published var deviceSnapshot: SayoDeviceSnapshot?
    @Published var editableButtons: [SayoButtonConfiguration]
    @Published private var extendedDeviceConfiguration = ExtendedDeviceConfiguration()
    private var startingBackups: [String: SayoDeviceBackup] = [:]
    /// Text slots whose last edit did not fit.
    private var shortenedText: Set<Int> = []

    var hasStartingBackup: Bool {
        guard let snapshot = deviceSnapshot else { return false }
        return startingBackups[snapshot.serialNumber] != nil
    }

    @Published var secretsAreLoaded = false
    @Published var includeSecretsInBackup = false
    @Published var selectedPasswordSlot = 0
    @Published var selectedStringSlot = 0
    @Published var selectedScriptSlot = 0
    @Published var selectedScriptPreset = ScriptPreset.tap
    @Published var selectedScriptKey: UInt8 = 0x04
    @Published var activities: [CodexActivity] = []
    @Published var selectedLayer = 0
    @Published var isLoadingDevice = false
    @Published var isSaving = false
    @Published var isLoadingActivities = false
    @Published var deviceMessage = "Looking for the second keyboard…"
    @Published var activityMessage = "Reading local Codex activity…"
    @Published var alertsAuthorized = false
    @Published var notificationAuthorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published var keyboardAccessStatus: SayoKeyboardAccessStatus = .unknown
    @Published var unreadActivityCount = 0
    @Published var activeCodexTaskCount = 0
    @Published var codexTaskWasInterrupted = false
    @Published var deckMessage = "Codex Deck is ready for new activity."
    @Published var selectedCodexReviewActivityID: String?
    @Published private(set) var deckPresses: [CodexDeckPress] = []

    var lightingConfigurations: [SayoLightingV2Configuration] {
        get { extendedDeviceConfiguration.lighting }
        set { setExtendedDeviceConfiguration(\.lighting, to: newValue) }
    }

    var colorTables: [SayoIndexedRecord] {
        get { extendedDeviceConfiguration.colorTables }
        set { setExtendedDeviceConfiguration(\.colorTables, to: newValue) }
    }

    var scriptSlots: [SayoNamedSlot] {
        get { extendedDeviceConfiguration.scriptSlots }
        set { setExtendedDeviceConfiguration(\.scriptSlots, to: newValue) }
    }

    var scriptImage: [UInt8] {
        get { extendedDeviceConfiguration.scriptImage }
        set { setExtendedDeviceConfiguration(\.scriptImage, to: newValue) }
    }

    var passwordSlots: [SayoNamedSlot] {
        get { extendedDeviceConfiguration.passwordSlots }
        set { setExtendedDeviceConfiguration(\.passwordSlots, to: newValue) }
    }

    var stringSlots: [SayoIndexedRecord] {
        get { extendedDeviceConfiguration.stringSlots }
        set { setExtendedDeviceConfiguration(\.stringSlots, to: newValue) }
    }

    var editableDeviceName: String {
        get { extendedDeviceConfiguration.deviceName }
        set { setExtendedDeviceConfiguration(\.deviceName, to: newValue) }
    }

    var deviceIdentityConfiguration: SayoDeviceIdentityConfiguration? {
        get { extendedDeviceConfiguration.identity }
        set { setExtendedDeviceConfiguration(\.identity, to: newValue) }
    }

    var configurationMessage: String {
        get { extendedDeviceConfiguration.message }
        set { setExtendedDeviceConfiguration(\.message, to: newValue) }
    }

    private func setExtendedDeviceConfiguration<Value: Equatable>(
        _ keyPath: WritableKeyPath<ExtendedDeviceConfiguration, Value>,
        to value: Value
    ) {
        guard extendedDeviceConfiguration[keyPath: keyPath] != value else { return }
        extendedDeviceConfiguration[keyPath: keyPath] = value
    }

    private let deviceService: SayoDeviceService
    private let activityService = CodexActivityService()
    private var latestActivityTimestamp: Int64?
    private var hasLoadedActivities = false
    private var hasStarted = false
    private var activityPollingTask: Task<Void, Never>?
    private var runtimeStatus = CodexRuntimeStatus()
    private var appliedLampFrame: CodexLampFrame?
    private var hyperdeckLampOverride: CodexLampFrame?
    private var profileFlashTask: Task<Void, Never>?
    private var studioWindowOpener: (() -> Void)?

    private static let acknowledgedTimestampKey = "codexDeckAcknowledgedAt"
    private static let runtimeAcknowledgedTimestampKey = "codexDeckRuntimeAcknowledgedAt"
    private static let maximumBackupBytes = 1_048_576
    private static let deckLogger = Logger(
        subsystem: "com.lucas.keyboardstudio",
        category: "CodexDeckInput"
    )

    init(deviceService: SayoDeviceService = SayoDeviceService(), startsAutomatically: Bool = true) {
        self.deviceService = deviceService
        hyperdeck = HyperdeckController()
        editableButtons = Self.fallbackButtons
        if UserDefaults.standard.object(forKey: StudioPreferences.statusLampEnabledKey) == nil {
            UserDefaults.standard.set(StudioPreferences.defaultStatusLampEnabled, forKey: StudioPreferences.statusLampEnabledKey)
        }
        configureHyperdeck()
        HyperdeckIntentBridge.install(controller: hyperdeck)
        if startsAutomatically {
            Task { [weak self] in
                await self?.start()
            }
        }
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreLightingBeforeQuit() }
        }
        hyperdeck.start()

        async let deviceLoad: Void = refreshDevice()
        async let activityLoad: Void = refreshActivities(notifyNew: false)
        async let notificationLoad: Void = refreshNotificationAuthorizationStatus()
        _ = await (deviceLoad, activityLoad, notificationLoad)

        activityPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                let storedInterval = UserDefaults.standard.object(forKey: StudioPreferences.activityRefreshIntervalKey) as? Double
                let interval = max(StudioPreferences.minimumActivityRefreshInterval, storedInterval ?? StudioPreferences.defaultActivityRefreshInterval)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                await self.refreshActivities(notifyNew: true, showsLoading: false)
            }
        }
    }

    /// The pad keeps the lamp colors after the app is gone, and the next launch
    /// would read them as the keyboard's own lighting.
    func restoreLightingBeforeQuit() {
        guard supportsRGBLighting, let snapshot = deviceSnapshot else { return }
        // The app ends when this returns, so wait, but not for a keyboard that stopped answering.
        let restored = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { [deviceService] in
            try? await deviceService.setStatusFrame([], expectedDevice: snapshot)
            restored.signal()
        }
        _ = restored.wait(timeout: .now() + 3)
    }

    func refreshDevice() async {
        guard !isLoadingDevice, !isSaving else { return }
        isLoadingDevice = true
        defer { isLoadingDevice = false }

        // Explicit refresh discards staged state, including secrets and export
        // consent, before a different device or a failed read can reuse it.
        extendedDeviceConfiguration = ExtendedDeviceConfiguration()
        shortenedText = []
        secretsAreLoaded = false
        includeSecretsInBackup = false

        deviceSnapshot = nil
        deviceMessage = "Reading keyboard configuration…"
        do {
            let snapshot = try await deviceService.readSnapshot()
            let configuration = await loadExtendedConfiguration(for: snapshot)
            let presence = await deviceService.refreshPresence(for: snapshot)
            guard applyPresence(presence) else { return }

            deviceSnapshot = snapshot
            extendedDeviceConfiguration = configuration
            appliedLampFrame = nil
            editableButtons = snapshot.buttons
            if configuration.loadedFully, startingBackups[snapshot.serialNumber] == nil {
                let backup = stagedBackup(for: snapshot, passwords: nil)
                if (try? backup.validate(for: snapshot)) != nil {
                    startingBackups[snapshot.serialNumber] = backup
                }
            }
            selectedLayer = min(selectedLayer, max(0, availableLayerCount - 1))
            let version = snapshot.firmwareVersion.map { String(format: "0x%04X", $0) } ?? "unknown"
            deviceMessage = "Connected · firmware \(version) · \(snapshot.buttons.count) buttons"
            isLoadingDevice = false
            await synchronizeCodexStatusLamp()
        } catch {
            keyboardAccessStatus = await deviceService.accessStatus()
            deviceMessage = error.localizedDescription
        }
    }

    /// Activation only needs to detect a newly connected or disconnected pad.
    /// A full configuration reload is intentionally reserved for launch and the
    /// explicit Refresh button because it performs dozens of HID transactions.
    func refreshDevicePresence() async {
        guard !isSaving, !isLoadingDevice else { return }
        let snapshot = deviceSnapshot
        let presence = await deviceService.refreshPresence(for: snapshot)
        guard deviceSnapshot == snapshot, !isLoadingDevice else { return }
        _ = applyPresence(presence)
    }

    private func applyPresence(_ presence: SayoDeviceService.Presence) -> Bool {
        switch presence {
        case .accessRequired(let status):
            keyboardAccessStatus = status
            deviceMessage = SayoDeviceServiceError.keyboardAccessRequired.localizedDescription
        case .selected:
            if keyboardAccessStatus != .granted { keyboardAccessStatus = .granted }
            return true
        case .unselected:
            keyboardAccessStatus = .granted
            deviceMessage = "A keyboard is present. Press Refresh to select it and load its configuration."
        case .absent:
            keyboardAccessStatus = .granted
            deviceMessage = "The second keyboard was disconnected."
        }
        deviceSnapshot = nil
        return false
    }

    var canUseDevice: Bool {
        keyboardAccessStatus == .granted && deviceSnapshot != nil && !isLoadingDevice && !isSaving
    }

    var keyboardConnectionLabel: String {
        guard keyboardAccessStatus == .granted else { return "Keyboard access needed" }
        return deviceSnapshot == nil ? "Keyboard not connected" : "Keyboard connected"
    }

    func requestKeyboardAccess() async {
        let granted = await deviceService.requestAccess()
        keyboardAccessStatus = await deviceService.accessStatus()
        if granted || keyboardAccessStatus == .granted {
            deviceMessage = "Keyboard access granted. Reloading the device…"
            await refreshDevice()
        } else {
            openInputMonitoringSettings()
            deviceMessage = "Input Monitoring is open in System Settings. Enable Keyboard Studio there, then quit and reopen the app."
        }
    }

    func openInputMonitoringSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func restartApplication() {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension == "app" else {
            deviceMessage = "Restart is available from the packaged Keyboard Studio app."
            return
        }

        let relauncher = Process()
        relauncher.executableURL = URL(filePath: "/usr/bin/open")
        relauncher.arguments = ["-n", appURL.path]
        do {
            try relauncher.run()
            relauncher.waitUntilExit()
            guard relauncher.terminationStatus == 0 else {
                deviceMessage = "Could not restart Keyboard Studio: /usr/bin/open failed."
                return
            }
            NSApplication.shared.terminate(nil)
        } catch {
            deviceMessage = "Could not restart Keyboard Studio: \(error.localizedDescription)"
        }
    }

    private func commit(
        _ plan: SayoConfigurationPlan, successDeckMessage: String? = nil
    ) async throws -> SayoConfigurationPlan {
        guard let snapshot = deviceSnapshot else { throw SayoDeviceServiceError.deviceSelectionRequired }
        let result = try await deviceService.commitConfiguration(plan, expectedDevice: snapshot)
        if let warning = result.statusLampWarning {
            appliedLampFrame = nil
            deckMessage = "Configuration saved, but the status lamp could not resume: \(warning)"
        } else if let successDeckMessage {
            deckMessage = successDeckMessage
        }
        return result.verified
    }

    func saveDevice() async {
        guard !isSaving, !isLoadingDevice else { return }
        guard deviceSnapshot != nil else {
            deviceMessage = "Connect the SayoDevice before saving."
            return
        }

        isSaving = true
        deviceMessage = "Writing and verifying both buttons…"
        defer { isSaving = false }
        do {
            let verified = try await commit(SayoConfigurationPlan(buttons: editableButtons)).buttons
            editableButtons = verified
            deviceMessage = "Saved to keyboard flash and verified."
            deviceSnapshot?.buttons = verified
        } catch {
            deviceMessage = "Save failed without completing: \(error.localizedDescription)"
        }
    }

    private func saveConfiguration(failure: String, _ write: () async throws -> Void) async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await write()
        } catch {
            configurationMessage = "\(failure): \(error.localizedDescription)"
        }
    }

    func saveLighting() async {
        guard !isSaving, !isLoadingDevice else { return }
        guard supportsRGBLighting else {
            configurationMessage = "This firmware does not advertise Lighting v2."
            return
        }
        await saveConfiguration(failure: "Lighting was not saved") {
            let verified = try await commit(SayoConfigurationPlan(lighting: lightingConfigurations))
            lightingConfigurations = verified.lighting
            configurationMessage = "Lighting effects saved to flash and verified."
        }
    }

    func saveColorTables() async {
        guard !isSaving, !isLoadingDevice else { return }
        await saveConfiguration(failure: "Color tables were not saved") {
            let verified = try await commit(SayoConfigurationPlan(colorTables: colorTables))
            colorTables = verified.colorTables
            configurationMessage = "All six color tables were saved and verified."
        }
    }

    func saveDeviceName() async {
        guard !isSaving, !isLoadingDevice else { return }
        await saveConfiguration(failure: "Device name was not saved") {
            let verified = try await commit(SayoConfigurationPlan(deviceName: editableDeviceName))
            editableDeviceName = verified.deviceName ?? editableDeviceName
            configurationMessage = "Device name saved. Reconnect the keyboard if macOS still shows the old name."
        }
    }

    func loadSecrets() async {
        guard !isSaving, !isLoadingDevice else { return }
        guard deviceSnapshot?.supportedCommands.contains(0x0B) == true else {
            configurationMessage = "This firmware does not advertise password slots."
            return
        }
        isLoadingDevice = true
        defer { isLoadingDevice = false }
        do {
            passwordSlots = try await deviceService.readPasswordSlots()
            secretsAreLoaded = true
            configurationMessage = "Loaded \(passwordSlots.count) password slots. Values stay in this app unless you explicitly include them in a backup."
        } catch {
            configurationMessage = "Password slots could not be loaded: \(error.localizedDescription)"
        }
    }

    func savePasswords() async {
        guard !isSaving, !isLoadingDevice else { return }
        guard secretsAreLoaded else {
            configurationMessage = "Load the password slots before editing them."
            return
        }
        guard passwordSlots.indices.contains(selectedPasswordSlot) else {
            configurationMessage = "Select a password slot before saving."
            return
        }
        await saveConfiguration(failure: "Passwords were not saved") {
            let index = selectedPasswordSlot
            let verified = try await commit(SayoConfigurationPlan(passwords: [passwordSlots[index]]))
            passwordSlots[index] = verified.passwords[0]
            configurationMessage = "Password slot \(index + 1) saved and read back."
        }
    }

    func textValue(for recordIndex: Int) -> String {
        guard stringSlots.indices.contains(recordIndex) else { return "" }
        return stringSlots[recordIndex].textValue
    }

    func setTextValue(_ text: String, for recordIndex: Int) {
        guard stringSlots.indices.contains(recordIndex) else { return }
        // A text field reports the shortened text back once it loses focus.
        guard stringSlots[recordIndex].textValue != text else { return }
        stringSlots[recordIndex].textValue = text
        if stringSlots[recordIndex].textValue == text {
            shortenedText.remove(recordIndex)
        } else {
            shortenedText.insert(recordIndex)
            configurationMessage = "Text slot \(recordIndex + 1) holds \(SayoIndexedRecord.maximumTextBytes) characters. The rest was left out."
        }
    }

    func saveStrings() async {
        guard !isSaving, !isLoadingDevice else { return }
        guard stringSlots.indices.contains(selectedStringSlot) else {
            configurationMessage = "Select a text slot before saving."
            return
        }
        await saveConfiguration(failure: "Text slots were not saved") {
            let index = selectedStringSlot
            let verified = try await commit(SayoConfigurationPlan(strings: [stringSlots[index]]))
            stringSlots[index] = verified.strings[0]
            configurationMessage = shortenedText.remove(index) == nil
                ? "Text slot \(index + 1) saved and verified."
                : "Text slot \(index + 1) saved and verified, shortened to “\(verified.strings[0].textValue)”."
        }
    }

    func saveScripts() async {
        guard !isSaving, !isLoadingDevice else { return }
        await saveConfiguration(failure: "Scripts were not saved") {
            let verified = try await commit(SayoConfigurationPlan(scriptSlots: scriptSlots, scriptImage: scriptImage))
            scriptSlots = verified.scriptSlots
            configurationMessage = "Script names and bytecode saved and verified."
        }
    }

    func applyScriptTemplate(slot: Int, template: ScriptPreset, key: UInt8 = 0x04) {
        guard scriptSlots.indices.contains(slot) else { return }
        scriptImage = switch template {
        case .tap: SayoScriptTemplate.tapKey(key)
        case .repeatWhileHeld: SayoScriptTemplate.repeatWhileHeld(key)
        case .codexBlue: SayoScriptTemplate.setSelectedLED(red: 0, green: 104, blue: 255)
        }
        if scriptSlots[slot].name.isEmpty {
            scriptSlots[slot].name = template.title
        }
        configurationMessage = "\(template.title) staged for the script image. Save Scripts to write it."
    }

    private func stagedBackup(for snapshot: SayoDeviceSnapshot, passwords: [SayoNamedSlot]?) -> SayoDeviceBackup {
        SayoDeviceBackup(
            product: snapshot.product,
            serialNumber: snapshot.serialNumber,
            modelCode: snapshot.modelCode,
            firmwareVersion: snapshot.firmwareVersion,
            buttons: editableButtons,
            lighting: lightingConfigurations,
            colorTables: colorTables,
            scriptNames: scriptSlots,
            scriptImage: scriptImage,
            deviceName: editableDeviceName,
            passwords: passwords,
            strings: stringSlots
        )
    }

    func exportBackup(starting: Bool = false, destination: @MainActor (String) -> URL? = AppModel.backupDestination) {
        guard let snapshot = deviceSnapshot else {
            configurationMessage = "Connect the keyboard before creating a backup."
            return
        }
        let backup: SayoDeviceBackup
        if starting {
            guard let original = startingBackups[snapshot.serialNumber] else {
                configurationMessage = "Refresh the keyboard to load a complete starting configuration."
                return
            }
            backup = original
        } else {
            backup = stagedBackup(for: snapshot, passwords: includeSecretsInBackup && secretsAreLoaded ? passwordSlots : nil)
        }
        do {
            try backup.validate(for: snapshot)
        } catch {
            configurationMessage = "Backup unavailable. Refresh the keyboard and try again. \(error.localizedDescription)"
            return
        }
        guard let url = destination(starting ? snapshot.product + "-starting" : snapshot.product) else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try writePrivateBackup(encoder.encode(backup), to: url)
            configurationMessage = backup.passwords != nil
                ? "Backup exported with password slots. Keep the file private."
                : "Backup exported without password values."
        } catch {
            configurationMessage = "Backup export failed: \(error.localizedDescription)"
        }
    }

    private static func backupDestination(product: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(product.replacingOccurrences(of: " ", with: "-"))-backup.json"
        panel.allowedContentTypes = [.json]
        return panel.runModal() == .OK ? panel.url : nil
    }

    func importBackup() {
        guard let snapshot = deviceSnapshot else {
            configurationMessage = "Connect the keyboard before importing a backup so its identity and capabilities can be checked."
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let backup = try decoder.decode(SayoDeviceBackup.self, from: Self.readBackupData(from: url))
            try backup.validate(for: snapshot)
            editableButtons = backup.buttons
            var importedConfiguration = extendedDeviceConfiguration
            importedConfiguration.lighting = backup.lighting
            importedConfiguration.colorTables = backup.colorTables
            importedConfiguration.scriptSlots = backup.scriptNames
            importedConfiguration.scriptImage = backup.scriptImage
            importedConfiguration.deviceName = backup.deviceName
            importedConfiguration.stringSlots = backup.strings
            if let passwords = backup.passwords {
                importedConfiguration.passwordSlots = passwords
                secretsAreLoaded = true
            } else {
                importedConfiguration.passwordSlots = []
                secretsAreLoaded = false
            }
            importedConfiguration.message = "Backup imported and staged. Review each page, then use its Save button to apply."
            if extendedDeviceConfiguration != importedConfiguration {
                extendedDeviceConfiguration = importedConfiguration
            }
            shortenedText = []
        } catch {
            configurationMessage = "Backup import failed: \(error.localizedDescription)"
        }
    }

    private static func readBackupData(from url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else {
            throw SayoProtocolError.invalidBackup("backup must be a regular file")
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBackupBytes + 1) ?? Data()
        guard data.count <= maximumBackupBytes else {
            throw SayoProtocolError.invalidBackup("backup file is larger than 1 MiB")
        }
        return data
    }

    func installCodexDeck() async {
        guard !isSaving, !isLoadingDevice else { return }
        guard deviceSnapshot != nil else {
            deckMessage = "Enable Input Monitoring and reload the SayoDevice before installing Codex Deck."
            return
        }

        isSaving = true
        deckMessage = "Installing F13/F16 on Layer 1 and verifying the keyboard…"
        defer { isSaving = false }

        do {
            let configured = try CodexDeckProfile.applying(to: editableButtons)
            let verified = try await commit(
                SayoConfigurationPlan(buttons: configured),
                successDeckMessage: "Codex Deck installed. Button 1 opens Codex; Button 2 clears alerts."
            ).buttons
            editableButtons = verified
            deviceSnapshot?.buttons = verified
        } catch {
            deckMessage = "Codex Deck was not installed: \(error.localizedDescription)"
        }
    }

    func refreshActivities(notifyNew: Bool = false, showsLoading: Bool = true) async {
        if showsLoading { isLoadingActivities = true }
        defer {
            if showsLoading { isLoadingActivities = false }
        }

        do {
            let refreshed = try await activityService.recent()
            let refreshedRuntimeStatus = await activityService.runtimeStatus()
            let previousTimestamp = latestActivityTimestamp
            if activities != refreshed { activities = refreshed }
            if runtimeStatus != refreshedRuntimeStatus { runtimeStatus = refreshedRuntimeStatus }
            if activeCodexTaskCount != refreshedRuntimeStatus.activeTaskCount {
                activeCodexTaskCount = refreshedRuntimeStatus.activeTaskCount
            }
            latestActivityTimestamp = refreshed.map(\.updatedAt).max()
            if !hasLoadedActivities,
               UserDefaults.standard.object(forKey: Self.acknowledgedTimestampKey) == nil,
               let latestActivityTimestamp
            {
                setAcknowledgedTimestamp(latestActivityTimestamp)
            }
            if !hasLoadedActivities,
               UserDefaults.standard.object(forKey: Self.runtimeAcknowledgedTimestampKey) == nil,
               let latestRuntimeTimestamp = refreshedRuntimeStatus.lastAttentionAt
            {
                setRuntimeAcknowledgedTimestamp(latestRuntimeTimestamp)
            }
            let refreshedUnreadCount = refreshed.filter { $0.updatedAt > acknowledgedTimestamp }.count
            if unreadActivityCount != refreshedUnreadCount { unreadActivityCount = refreshedUnreadCount }
            let wasInterrupted = (refreshedRuntimeStatus.lastInterruptedAt ?? 0) > runtimeAcknowledgedTimestamp
            if codexTaskWasInterrupted != wasInterrupted { codexTaskWasInterrupted = wasInterrupted }
            let refreshedDeckMessage: String
            if activeCodexTaskCount > 0, hasCodexAttentionWaiting {
                refreshedDeckMessage = "Codex is working on \(activeCodexTaskCount) \(activeCodexTaskCount == 1 ? "task" : "tasks") · another result is waiting."
            } else if activeCodexTaskCount > 0 {
                refreshedDeckMessage = "Codex is working on \(activeCodexTaskCount) \(activeCodexTaskCount == 1 ? "task" : "tasks")."
            } else if codexTaskWasInterrupted {
                refreshedDeckMessage = "A Codex task stopped and needs attention."
            } else if hasCodexAttentionWaiting {
                refreshedDeckMessage = "A Codex result is ready."
            } else {
                refreshedDeckMessage = supportsRGBLighting
                    ? "All caught up. The status lamp is watching Codex."
                    : "All caught up."
            }
            if deckMessage != refreshedDeckMessage { deckMessage = refreshedDeckMessage }
            let refreshedActivityMessage = refreshed.isEmpty
                ? "No local Codex summaries yet."
                : "Watching \(refreshed.count) recent task summaries"
            if activityMessage != refreshedActivityMessage { activityMessage = refreshedActivityMessage }

            if notifyNew, hasLoadedActivities, let previousTimestamp {
                let newActivities = refreshed
                    .filter { $0.updatedAt > previousTimestamp }
                    .sorted { $0.updatedAt < $1.updatedAt }
                for activity in newActivities {
                    await deliverNotification(for: activity)
                }
            }
            hasLoadedActivities = true
            await synchronizeCodexStatusLamp()
        } catch {
            activityMessage = error.localizedDescription
        }
    }

    func requestNotificationAccess() async {
        do {
            _ = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
            await refreshNotificationAuthorizationStatus()
            activityMessage = alertsAuthorized
                ? "macOS alerts enabled; the activity list remains the source of truth."
                : "Notification access is off. You can still use the in-app activity list."
        } catch {
            activityMessage = "Could not enable alerts: \(error.localizedDescription)"
        }
    }

    func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openCodex() {
        let workspace = NSWorkspace.shared
        let url = workspace.urlForApplication(withBundleIdentifier: "com.openai.codex")
            ?? URL(filePath: "/Applications/Codex.app")
        if FileManager.default.fileExists(atPath: url.path) {
            workspace.openApplication(at: url, configuration: .init())
            deckMessage = "Codex brought forward. Press Button 2 when you are caught up."
        } else {
            activityMessage = "Codex.app was not found in Applications."
            deckMessage = activityMessage
        }
    }

    func acknowledgeCodexDeck() async {
        let timestamp = activities.map(\.updatedAt).max()
            ?? Int64(Date().timeIntervalSince1970 * 1000)
        setAcknowledgedTimestamp(timestamp)
        let runtimeTimestamp = runtimeStatus.lastAttentionAt
            ?? Int64(Date().timeIntervalSince1970)
        setRuntimeAcknowledgedTimestamp(runtimeTimestamp)
        unreadActivityCount = 0
        codexTaskWasInterrupted = false
        deckMessage = activeCodexTaskCount > 0
            ? "Caught up. Codex is still working, so Button 1 stays blue."
            : "All caught up. The keyboard's normal lighting is restored."
        await synchronizeCodexStatusLamp(force: true)
    }

    func showKeyboardStudio() {
        studioWindowOpener?()
        NSApplication.shared.activate(ignoringOtherApps: true)
        Task { @MainActor in
            await Task.yield()
            NSApplication.shared.windows.first(where: {
                $0.title.contains("Keyboard Studio") || $0.title == "Hyperdeck"
            })?.makeKeyAndOrderFront(nil)
        }
    }

    func installStudioWindowOpener(_ opener: @escaping () -> Void) {
        studioWindowOpener = opener
    }

    func selectNextCodexReview() {
        let unread = activities.filter { $0.updatedAt > acknowledgedTimestamp }
        let candidates = unread.isEmpty ? activities : unread
        guard !candidates.isEmpty else {
            deckMessage = "No Codex activity is available to review."
            return
        }
        if let selectedCodexReviewActivityID,
           let current = candidates.firstIndex(where: { $0.id == selectedCodexReviewActivityID })
        {
            self.selectedCodexReviewActivityID = candidates[(current + 1) % candidates.count].id
        } else {
            selectedCodexReviewActivityID = candidates[0].id
        }
        UserDefaults.standard.set(StudioSection.activity.rawValue, forKey: StudioPreferences.selectedSectionKey)
        showKeyboardStudio()
        deckMessage = "Selected the next Codex activity for review."
    }

    func previewCodexDeckLight() async {
        guard !isLoadingDevice else { return }
        guard let snapshot = deviceSnapshot else {
            deckMessage = "Connect the SayoDevice before testing its RGB alert."
            return
        }
        guard supportsRGBLighting else {
            deckMessage = "This firmware does not advertise Lighting v2 command 16, so RGB control is unavailable."
            return
        }
        do {
            let preview = CodexLampFrame(button1: .blue, button2: .attentionRed)
            try await deviceService.setStatusFrame(preview.statusLights, expectedDevice: snapshot)
            appliedLampFrame = preview
            deckMessage = "Status lamp preview: Button 1 is working blue; Button 2 is attention red."
        } catch {
            appliedLampFrame = nil
            deckMessage = "RGB preview failed: \(error.localizedDescription)"
        }
    }

    func codexStatusLampSettingChanged() async {
        await synchronizeCodexStatusLamp(force: true)
    }

    var isCodexDeckInstalled: Bool {
        deviceSnapshot != nil && CodexDeckProfile.isInstalled(in: editableButtons)
    }

    var supportsRGBLighting: Bool {
        deviceSnapshot?.supportedCommands.contains(0x10) == true
    }

    var hasCodexAttentionWaiting: Bool {
        unreadActivityCount > 0
            || (runtimeStatus.lastAttentionAt ?? 0) > runtimeAcknowledgedTimestamp
    }

    var availableLayerCount: Int {
        max(1, editableButtons.map(\.layers.count).max() ?? 1)
    }

    func layer(for buttonIndex: Int) -> SayoKeyLayer {
        guard editableButtons.indices.contains(buttonIndex),
              editableButtons[buttonIndex].layers.indices.contains(selectedLayer)
        else {
            return SayoKeyLayer(id: selectedLayer)
        }
        return editableButtons[buttonIndex].layers[selectedLayer]
    }

    func setLayer(_ layer: SayoKeyLayer, for buttonIndex: Int) {
        guard editableButtons.indices.contains(buttonIndex),
              editableButtons[buttonIndex].layers.indices.contains(selectedLayer)
        else { return }
        editableButtons[buttonIndex].layers[selectedLayer] = layer
    }

    func setModifier(_ modifier: HIDModifier, isOn: Bool, for buttonIndex: Int) {
        var value = layer(for: buttonIndex)
        if isOn {
            value.modifier |= modifier.rawValue
        } else {
            value.modifier &= ~modifier.rawValue
        }
        setLayer(value, for: buttonIndex)
    }

    func applyCopyPasteProfile() {
        setKeyboardAction(buttonIndex: 0, modifier: HIDModifier.command.rawValue, primaryKey: 0x06)
        setKeyboardAction(buttonIndex: 1, modifier: HIDModifier.command.rawValue, primaryKey: 0x19)
        deviceMessage = "Copy/Paste staged on Layer \(selectedLayer + 1). Save to apply."
    }

    func applyCodexTriggerProfile() {
        setKeyboardAction(buttonIndex: 0, modifier: 0, primaryKey: CodexDeckProfile.openCodexHIDKey)
        setKeyboardAction(buttonIndex: 1, modifier: 0, primaryKey: CodexDeckProfile.acknowledgeHIDKey)
        deviceMessage = "F13/F16 triggers staged on Layer \(selectedLayer + 1). Save, then bind them in macOS Shortcuts."
    }

    private func setKeyboardAction(buttonIndex: Int, modifier: UInt8, primaryKey: UInt8) {
        var value = layer(for: buttonIndex)
        value.mode = 0
        value.modifier = modifier
        value.keyCodes = [primaryKey, 0, 0]
        setLayer(value, for: buttonIndex)
    }

    private func loadExtendedConfiguration(for snapshot: SayoDeviceSnapshot) async -> ExtendedDeviceConfiguration {
        var loadedConfiguration = ExtendedDeviceConfiguration()
        do {
            if snapshot.supportedCommands.contains(0x10) {
                var lights: [SayoLightingV2Configuration] = []
                for number in 0 ..< SayoO2LRecordBounds.lighting {
                    lights.append(try await deviceService.readLightingV2(number: UInt8(number)))
                }
                loadedConfiguration.lighting = lights
            }
            if snapshot.supportedCommands.contains(0x11) {
                loadedConfiguration.colorTables = try await deviceService.readIndexedRecords(command: 0x11, limit: SayoO2LRecordBounds.colorTables)
            }
            if snapshot.supportedCommands.contains(0x08) {
                loadedConfiguration.deviceName = try await deviceService.readDeviceName()
            }
            if snapshot.supportedCommands.contains(0xFE) {
                loadedConfiguration.identity = try await deviceService.readDeviceIdentityConfiguration()
            }
            if snapshot.supportedCommands.contains(0xF1) {
                loadedConfiguration.scriptSlots = try await deviceService.readNamedSlots(command: 0xF1, limit: SayoO2LRecordBounds.scriptNames)
            }
            if snapshot.supportedCommands.contains(0xF0) {
                loadedConfiguration.scriptImage = try await deviceService.readRawScriptImage()
            }
            if snapshot.supportedCommands.contains(0x0C) {
                loadedConfiguration.stringSlots = try await deviceService.readIndexedRecords(command: 0x0C, limit: SayoO2LRecordBounds.strings)
            }
            loadedConfiguration.loadedFully = true
            loadedConfiguration.message = "Loaded keys, lighting, palettes, scripts, strings, and device settings from the keyboard."
        } catch {
            loadedConfiguration.message = "The basic key map loaded, but an extended feature failed: \(error.localizedDescription)"
        }
        return loadedConfiguration
    }

    private func deliverNotification(for activity: CodexActivity) async {
        guard alertsAuthorized else { return }
        await postNotification(
            identifier: "codex-\(activity.threadID)-\(activity.updatedAt)",
            title: activity.compactSummary ?? "Codex task updated",
            body: activity.summary
        )
    }

    private func postNotification(identifier: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        )
    }

    private func refreshNotificationAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAuthorizationStatus = settings.authorizationStatus
        alertsAuthorized = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            true
        case .denied, .notDetermined:
            false
        @unknown default:
            false
        }
    }

    private var acknowledgedTimestamp: Int64 {
        (UserDefaults.standard.object(forKey: Self.acknowledgedTimestampKey) as? NSNumber)?.int64Value ?? 0
    }

    private func setAcknowledgedTimestamp(_ timestamp: Int64) {
        UserDefaults.standard.set(NSNumber(value: timestamp), forKey: Self.acknowledgedTimestampKey)
    }

    private var runtimeAcknowledgedTimestamp: Int64 {
        (UserDefaults.standard.object(forKey: Self.runtimeAcknowledgedTimestampKey) as? NSNumber)?.int64Value ?? 0
    }

    private func setRuntimeAcknowledgedTimestamp(_ timestamp: Int64) {
        UserDefaults.standard.set(NSNumber(value: timestamp), forKey: Self.runtimeAcknowledgedTimestampKey)
    }

    private func synchronizeCodexStatusLamp(force: Bool = false) async {
        guard !isLoadingDevice, deviceSnapshot != nil, supportsRGBLighting else { return }

        let enabled = UserDefaults.standard.bool(forKey: StudioPreferences.statusLampEnabledKey)
        let desiredFrame = hyperdeckLampOverride ?? (enabled
            ? CodexLampFrame(
                button1: activeCodexTaskCount > 0 ? .blue : .off,
                button2: hasCodexAttentionWaiting ? .attentionRed : .off
            )
            : .off)

        do {
            guard force || appliedLampFrame != desiredFrame, let snapshot = deviceSnapshot else { return }
            try await deviceService.setStatusFrame(desiredFrame.statusLights, expectedDevice: snapshot)
            appliedLampFrame = desiredFrame
        } catch {
            appliedLampFrame = nil
            deckMessage = "Codex status updated, but the lamp could not sync: \(error.localizedDescription)"
        }
    }

    private func recordPhysicalPress(_ event: HyperdeckPhysicalEvent) {
        guard event.phase == .down else { return }
        let press = CodexDeckPress(
            date: Date(),
            key: event.key == .left ? "F13" : "F16",
            action: "Physical press",
            detail: "Hyperdeck received the key; gesture recognition is active."
        )
        deckPresses.insert(press, at: 0)
        if deckPresses.count > 20 {
            deckPresses.removeLast(deckPresses.count - 20)
        }
        Self.deckLogger.notice(
            "Key press key=\(press.key, privacy: .public) action=\(press.action, privacy: .public)"
        )
    }

    private func configureHyperdeck() {
        hyperdeck.onOpenCodex = { [weak self] in self?.openCodex() }
        hyperdeck.onAcknowledgeCodex = { [weak self] in await self?.acknowledgeCodexDeck() }
        hyperdeck.onNextCodexReview = { [weak self] in self?.selectNextCodexReview() }
        hyperdeck.onShowStudio = { [weak self] in self?.showKeyboardStudio() }
        hyperdeck.onNotification = { [weak self] title, body in
            await self?.deliverNotification(title: title, body: body)
        }
        hyperdeck.onRGB = { [weak self] color in await self?.flashHyperdeckColor(color) }
        hyperdeck.onProfileChanged = { [weak self] profile in await self?.flashHyperdeckColor(profile.color) }
        hyperdeck.onFocusChanged = { [weak self] state in await self?.updateFocusLamp(state) }
        hyperdeck.onPhysicalEvent = { [weak self] event in self?.recordPhysicalPress(event) }
    }

    private func deliverNotification(title: String, body: String) async {
        guard alertsAuthorized else {
            activityMessage = "Notification action skipped because macOS alerts are not enabled."
            return
        }
        await postNotification(identifier: "hyperdeck-\(UUID().uuidString)", title: title, body: body)
    }

    private func flashHyperdeckColor(_ color: HyperdeckRGBColor) async {
        guard supportsRGBLighting, !hyperdeck.focusState.isRunning else { return }
        profileFlashTask?.cancel()
        hyperdeckLampOverride = CodexLampFrame(button1: color, button2: color)
        profileFlashTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, let self else { return }
            self.hyperdeckLampOverride = nil
            await self.synchronizeCodexStatusLamp(force: true)
        }
        await synchronizeCodexStatusLamp(force: true)
    }

    private func updateFocusLamp(_ state: HyperdeckFocusState) async {
        profileFlashTask?.cancel()
        if state.isRunning {
            hyperdeckLampOverride = CodexLampFrame(button1: state.remaining <= 60 ? .orange : .green, button2: .off)
            await synchronizeCodexStatusLamp()
        } else if state.remaining <= 0 {
            hyperdeckLampOverride = CodexLampFrame(button1: .off, button2: .attentionRed)
            profileFlashTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                self.hyperdeckLampOverride = nil
                await self.synchronizeCodexStatusLamp(force: true)
            }
            await synchronizeCodexStatusLamp(force: true)
        } else {
            hyperdeckLampOverride = nil
            await synchronizeCodexStatusLamp(force: true)
        }
    }

    private static let fallbackButtons: [SayoButtonConfiguration] = [
        SayoButtonConfiguration(
            number: 0,
            header: [0, 0] + [UInt8](repeating: 0, count: 14),
            layers: (0 ..< 5).map { SayoKeyLayer(id: $0, keyCodes: [0x06, 0, 0]) },
            usesModernKeyMap: true
        ),
        SayoButtonConfiguration(
            number: 1,
            header: [0, 1] + [UInt8](repeating: 0, count: 14),
            layers: (0 ..< 5).map { SayoKeyLayer(id: $0, keyCodes: [0x19, 0, 0]) },
            usesModernKeyMap: true
        ),
    ]
}
