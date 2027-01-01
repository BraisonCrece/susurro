import AppKit
import AVFoundation
import ApplicationServices
import KeyboardShortcuts
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let recorder = AudioRecorder()
    private let hotkey = HotkeyManager()
    private let pill = GlassPill()
    private let settings = SettingsWindowController()
    private let onboarding = OnboardingWindowController()
    private var config = Config.load()
    private var session = DictationSession()
    private lazy var playbackHold = PlaybackHold(media: MediaRemote()) { [unowned self] in
        config.pauseMediaWhileListening
    }
    private var isQuiet = false
    private lazy var pronouncer = makePronouncer()

    /// Sparkle only works inside an .app bundle; in development runs (`swift build` + bare
    /// binary) it stays unstarted and its menu item is a no-op.
    private let updater = SPUStandardUpdaterController(
        startingUpdater: Bundle.main.bundleIdentifier != nil,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    private lazy var idleIcon = Self.barsImage(color: .black, template: true)
    private lazy var recordingIcon = Self.barsImage(color: .systemRed, template: false)
    private lazy var errorIcon = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                         accessibilityDescription: "Susurro error")
    /// Hidden until a dictation fails; then it tells what happened and when, because the
    /// ⚠️ flash alone is mute and the NSLog detail gets redacted in the unified log.
    private let lastErrorItem = NSMenuItem()
    /// The last text a dictation delivered, in memory only (nothing persists): the safety
    /// net for "pasted over it" / "the app ate the paste".
    private var lastDictation: String?
    private var pendingCommandSelection: CommandSelection?
    /// What streams into the answer card, its ticket (a reply from an older one never lands
    /// in the card) and the questions asked while the card stays open.
    private var answerTask: Task<Void, Never>?
    private var answerTicket = 0
    private var answerThread: AnswerThread?

    private func icon(for state: DictationSession.State) -> NSImage? {
        switch state {
        case .holding, .handsFree: recordingIcon
        case .failed: errorIcon
        case .idle, .processing, .confirmed, .answering: idleIcon
        }
    }

    private func present(_ state: DictationSession.State) {
        statusItem.button?.image = icon(for: state)
        switch state {
        case .idle:
            pill.hide()
            // Whatever ended (dictation, cancel), leave the engine prepared so the
            // next press starts capturing with less cold-start loss.
            prewarmRecorder()
        case .holding(.dictation): pill.showHolding()
        case .handsFree(.dictation): pill.showHandsFree()
        case .holding(.command): pill.showCommandHolding()
        case .handsFree(.command): pill.showCommandHandsFree()
        case .holding(.followUp), .handsFree(.followUp): pill.listenForFollowUp()
        case .processing(.followUp): pill.thinkAboutFollowUp()
        case .answering: pill.cancelFollowUp()
        case .processing: pill.showProcessing()
        case .failed(let reason):
            pill.showError(reason)
            prewarmRecorder()
        case .confirmed(let summary):
            pill.showConfirmation(summary)
            prewarmRecorder()
        }
    }

    /// Prepared ≠ recording: no hardware starts and the mic indicator stays off. Skipped
    /// until the microphone grant exists so the first TCC prompt happens on a real
    /// dictation, not on app launch.
    private func prewarmRecorder() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        recorder.prewarm()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Config.writeTemplateIfMissing()
        setupMainMenu()
        setupStatusItem()

        recorder.onLevel = { @Sendable [pill] level in pill.update(level: level) }
        hotkey.onPress = { [weak self] mode in self?.send(.press(mode)) }
        hotkey.onRelease = { [weak self] in self?.send(.release) }
        hotkey.onLatch = { [weak self] in self?.send(.latch) }
        hotkey.onCancel = { [weak self] in self?.send(.cancel) }
        hotkey.start()
        pill.onCloseAnswer = { [weak self] in self?.send(.answerClosed) }
        pill.onVoiceControl = { [weak self] control in self?.control(control) }
        listenForRecalls()
        listenForCommandMode()
        prewarmRecorder()

        if onboardingNeeded { showOnboarding() }
    }

    /// Reopening the app (from Raycast, Spotlight or the Dock) has no main window to restore,
    /// so we surface the onboarding while setup is incomplete, or the settings otherwise.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if onboardingNeeded {
            showOnboarding()
        } else {
            openSettings()
        }
        return true
    }

    // MARK: - Menu bar

    /// Programmatic AppKit apps have no main menu unless we install one; without an Edit
    /// menu, standard responder shortcuts (⌘V, ⌘C, ⌘X, ⌘A, ⌘Z) are dead in TextField and
    /// SecureField inside Settings and Onboarding.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Cerrar ventana", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Salir de Susurro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edición")
        editMenu.addItem(withTitle: "Deshacer", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Rehacer", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = idleIcon

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let menu = NSMenu()
        menu.addItem(disabled: version.map { "Susurro \($0)" } ?? "Susurro")
        menu.addItem(.separator())
        menu.addItem(disabled: "Mantén ⌥ derecho para dictar; un tap lo deja abierto")
        menu.addItem(disabled: "⌥⇧Espacio responde sobre el texto seleccionado, lo transforma o lo pronuncia (Modo comando)")
        menu.addItem(disabled: "⌥ izquierdo cancela el dictado en curso")
        lastErrorItem.isEnabled = false
        lastErrorItem.isHidden = true
        menu.addItem(lastErrorItem)
        menu.addItem(.separator())
        menu.addItem(action: "Pegar último dictado", #selector(recallLastDictation),
                     target: self, key: "")
            .setShortcut(for: .pasteLastDictation)
        menu.addItem(action: "Copiar último dictado", #selector(copyLastDictation),
                     target: self, key: "")
        menu.addItem(action: "Ajustes…", #selector(openSettings), target: self, key: ",")
        menu.addItem(action: "Buscar actualizaciones…",
                     #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                     target: updater, key: "")
        menu.addItem(.separator())
        menu.addItem(action: "Salir", #selector(NSApplication.terminate(_:)), target: nil, key: "q")
        statusItem.menu = menu
    }

    /// The Susurro equalizer motif rendered as a menu-bar glyph. As a template image it adapts
    /// to a light or dark menu bar; the red, non-template variant signals active recording.
    private static func barsImage(color: NSColor, template: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let heights: [CGFloat] = [0.34, 0.60, 0.90, 0.60, 0.34]
            let barWidth: CGFloat = 2.2
            let gap: CGFloat = 2.0
            let totalWidth = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
            let startX = (rect.width - totalWidth) / 2
            let maxBar = rect.height * 0.82
            let midY = rect.height / 2
            color.setFill()
            for (index, fraction) in heights.enumerated() {
                let height = maxBar * fraction
                let x = startX + CGFloat(index) * (barWidth + gap)
                let bar = NSRect(x: x, y: midY - height / 2, width: barWidth, height: height)
                NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    // MARK: - Onboarding

    /// Everything a fresh install must have before dictation can work.
    private var onboardingNeeded: Bool {
        !config.hasKey
            || !AXIsProcessTrusted()
            || AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
    }

    private func showOnboarding() {
        onboarding.show(hasKey: config.hasKey) { [weak self] key in
            guard let self else { return }
            var updated = self.config
            updated.groqApiKey = key
            do {
                try updated.save()
                self.config = updated
            } catch {
                NSLog("[Susurro] failed to save config: \(error)")
            }
        }
    }

    // MARK: - Recording pipeline

    private func send(_ event: DictationSession.Event) {
        let wasListening = session.state.isListening
        let effects = session.handle(event)
        if session.state.isListening, !wasListening { pronouncer.hush() }
        quietChanged()
        for effect in effects { perform(effect) }
    }

    /// What other apps play pauses while Susurro listens, waits for a command's reply or speaks.
    private func quietChanged() {
        let wantsQuiet = session.state.wantsQuiet || pronouncer.isBusy
        guard wantsQuiet != isQuiet else { return }
        isQuiet = wantsQuiet
        Task {
            if wantsQuiet {
                await playbackHold.quietStarted()
            } else {
                await playbackHold.quietEnded()
            }
        }
    }

    private func send(_ event: DictationSession.Event, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.send(event) }
        }
    }

    private func perform(_ effect: DictationSession.Effect) {
        switch effect {
        case .startMicrophone(let mode): startMicrophone(for: mode)
        case .endGesture: hotkey.endGesture()
        case .stopRecording(let mode): process(recorder.stop(), mode: mode)
        case .discardRecording: discardRecording()
        case .paste(let text): paste(text)
        case .present(let state): present(state)
        case .wake(let event, let delay): send(event, after: delay)
        case .closeAnswer: closeAnswer()
        }
    }

    private func closeAnswer() {
        answerTicket += 1
        answerTask?.cancel()
        answerTask = nil
        answerThread = nil
        pronouncer.silence()
    }

    private func openAnswerCard(asking instruction: String) {
        pronouncer.silence()
        pill.showAnswer(instruction: instruction)
        answerThread?.ask(instruction)
        send(.answerOpened)
    }

    private func openPronunciationCard(_ pronunciation: Pronunciation, asking instruction: String) {
        pill.showPronunciation(pronunciation, instruction: instruction)
        answerThread?.ask(instruction)
        answerThread?.hear(pronunciation.reply)
        pronouncer.pronounce(pronunciation)
        send(.answerOpened)
    }

    private func makePronouncer() -> Pronouncer {
        let pronouncer = Pronouncer(voice: { [unowned self] in GeminiVoice(config: config) }, speaker: SystemSpeaker(),
                                    describe: Self.describe) { [pill] voice, pronunciation in
            pill.showVoice(voice, of: pronunciation)
        }
        pronouncer.onBusyChange = { [unowned self] _ in quietChanged() }
        return pronouncer
    }

    private func control(_ voice: GlassPill.VoiceControl) {
        switch voice {
        case .playback: pronouncer.togglePlayback()
        case .pace: pronouncer.togglePace()
        case .retry: pronouncer.retry()
        }
    }

    private func startMicrophone(for mode: SessionMode) {
        pendingCommandSelection = nil
        if mode == .command {
            if SelectionReader.isFocusedSecureField() {
                send(.reject("Campo protegido"))
                return
            }
            // Technical apps (editors, terminals) and single-line fields are always plain text,
            // so reading directly via Accessibility avoids touching the clipboard. Rich-text
            // apps (Slack, Notion, Mail, browsers…) defer to the clipboard path so HTML
            // structure (lists, bold, inline code, links) survives the round-trip.
            let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let preferDirect = (frontBundle.map(config.technicalApps.contains) ?? false)
                || FocusContext.read(includingText: false).field == .singleLine
            if preferDirect {
                switch SelectionReader.readDirect(maxCharacters: config.maxCommandSelectionCharacters) {
                case .selected(let selection):
                    pendingCommandSelection = selection
                case .none:
                    break
                case .forbidden:
                    send(.reject("Campo protegido"))
                    return
                case .tooLong:
                    send(.reject("Selección demasiado larga"))
                    return
                }
            }
        }
        do {
            try recorder.start()
            send(.microphoneStarted(mode))
        } catch {
            pendingCommandSelection = nil
            NSLog("[Susurro] record start failed: \(error)")
            send(.microphoneFailed)
        }
    }

    private func discardRecording() {
        pendingCommandSelection = nil
        recorder.stop()?.removeFile()
        // A cancelled follow-up leaves the card open with its answer back.
        guard session.state != .answering else { return }
        pill.cancel()
    }

    private func paste(_ text: String) {
        switch TextInjector.inject(text, clipboard: .handedOver) {
        case .pasted: break
        case .clipboardFallback: showOnboarding()
        }
    }

    private func process(_ recording: Recording?, mode: SessionMode) {
        let directSelection = pendingCommandSelection
        pendingCommandSelection = nil

        guard let recording else {
            send(.nothingCaptured)
            return
        }
        guard recording.hasSpeech else {
            discardSpeechless(recording)
            return
        }
        switch mode {
        case .dictation:
            send(.speechCaptured)
            transcribe(recording)
        case .command:
            if let selection = directSelection {
                send(.speechCaptured)
                dispatchCommand(recording, selection: selection,
                                field: FocusContext.read(includingText: false).field)
            } else {
                resolveCommandSelectionAndRun(recording)
            }
        case .followUp:
            send(.speechCaptured)
            followUp(recording)
        }
    }

    private func resolveCommandSelectionAndRun(_ recording: Recording) {
        let limit = config.maxCommandSelectionCharacters
        // Read before the ⌘C fallback, while the caret is still where a saved item would land.
        let field = FocusContext.read(includingText: false).field
        Task { [weak self] in
            var result = await SelectionReader.readViaClipboard(maxCharacters: limit)
            if case .none = result {
                result = SelectionReader.readDirect(maxCharacters: limit)
            }
            guard let self else {
                recording.removeFile()
                return
            }
            guard self.isRecordingCommand else {
                recording.removeFile()
                return
            }
            switch result {
            case .selected(let selection):
                self.send(.speechCaptured)
                self.dispatchCommand(recording, selection: selection, field: field)
            case .none:
                // Nothing selected: the instruction may ask to insert a saved datum/snippet or run an action.
                self.send(.speechCaptured)
                self.dispatchCommand(recording, selection: nil, field: field)
            case .forbidden:
                recording.removeFile()
                self.send(.reject("Campo protegido"))
            case .tooLong:
                recording.removeFile()
                self.send(.reject("Selección demasiado larga"))
            }
        }
    }

    private var isRecordingCommand: Bool {
        session.state == .holding(.command) || session.state == .handsFree(.command)
    }

    private func discardSpeechless(_ recording: Recording) {
        NSLog("[Susurro] discarded speechless recording (%.2fs, peak %.4f, active %.2fs)",
              recording.duration, recording.peakLevel, recording.activeDuration)
        recording.removeFile()
        send(.nothingCaptured)
    }

    private func transcribe(_ recording: Recording) {
        let pipeline = DictationPipeline(config: config)
        // Captured now, while the caret is still where the text will land.
        let focus = FocusContext.read(includingText: config.useCursorContext)
        let frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let technical = frontApp.map(config.technicalApps.contains) ?? false

        Task {
            let outcome = await pipeline.run(recording: recording, context: focus.textBeforeCaret,
                                             technical: technical, field: focus.field)
            await MainActor.run { self.finish(with: outcome) }
        }
    }

    private func runCommand(_ recording: Recording, field: FieldKind) {
        let pipeline = DictationPipeline(config: config)
        Task {
            let outcome = await pipeline.runCommand(recording: recording, field: field)
            await MainActor.run { self.finish(with: outcome) }
        }
    }

    // MARK: - Answer card

    /// The model rewrites the selection, pasted only once the rewrite is whole, or answers
    /// about it in the card as the answer streams in.
    private func ask(_ recording: Recording, about selection: CommandSelection) {
        stream(recording, in: AnswerThread(selection: selection.text), site: selection.site,
               format: selection.format, router: SelectionReply.Router())
    }

    private var configuredAPIMCPServers: [String: MCPServerConfig] {
        guard config.commandProvider != .claudeCode else { return [:] }
        return MCPServerStore.configuredServers(for: config)
    }

    private func dispatchCommand(_ recording: Recording, selection: CommandSelection?, field: FieldKind) {
        if config.commandProvider == .claudeCode {
            runClaudeCommand(recording, selection: selection, field: field)
            return
        }
        let mcpServers = configuredAPIMCPServers
        if !mcpServers.isEmpty {
            runAPICommand(recording, selection: selection, field: field, mcpServers: mcpServers)
        } else if let selection {
            ask(recording, about: selection)
        } else {
            runCommand(recording, field: field)
        }
    }

    /// A question over the open card, about the same selection and the answers so far. It
    /// reads no new selection and is always answered in the card (or confirms a completed action).
    private func followUp(_ recording: Recording) {
        guard let thread = answerThread else {
            recording.removeFile()
            return send(.finished)
        }
        if let sessionID = thread.claudeSessionID {
            followUpClaudeCommand(recording, thread: thread, sessionID: sessionID)
            return
        }
        if config.commandProvider == .claudeCode {
            runClaudeCommand(recording, selection: nil, field: .unknown)
            return
        }
        if thread.usesCommandProtocol {
            followUpAPICommand(recording, thread: thread, mcpServers: configuredAPIMCPServers)
            return
        }
        stream(recording, in: thread, site: .readOnly, format: .plainText, router: SelectionReply.Router(inOpenCard: true))
    }

    private func runAPICommand(_ recording: Recording, selection: CommandSelection?, field: FieldKind,
                               mcpServers: [String: MCPServerConfig]) {
        let pipeline = DictationPipeline(config: config)
        let dataLocale = config.dataLocale
        streamCommand(recording, pipeline: pipeline, selection: selection, field: field,
                      thread: AnswerThread(selection: selection?.text, usesCommandProtocol: true),
                      inOpenCard: false) { instruction in
            let catalog = Self.commandCatalog(forSelection: selection, locale: dataLocale)
            return (catalog, pipeline.runAPICommand(instruction: instruction, selection: selection,
                                                    catalog: catalog, mcpServers: mcpServers))
        }
    }

    private func followUpAPICommand(_ recording: Recording, thread: AnswerThread,
                                    mcpServers: [String: MCPServerConfig]) {
        let pipeline = DictationPipeline(config: config)
        let emptyCatalog = DataCatalog(vault: Vault(), locale: config.dataLocale)
        streamCommand(recording, pipeline: pipeline, selection: nil, field: .unknown,
                      thread: thread, inOpenCard: true) { instruction in
            (emptyCatalog, pipeline.followUpAPICommand(thread: thread, instruction: instruction,
                                                       mcpServers: mcpServers))
        }
    }

    private func runClaudeCommand(_ recording: Recording, selection: CommandSelection?, field: FieldKind) {
        let pipeline = DictationPipeline(config: config)
        let dataLocale = config.dataLocale
        streamCommand(recording, pipeline: pipeline, selection: selection, field: field,
                      thread: AnswerThread(selection: selection?.text), inOpenCard: false) { instruction in
            let catalog = Self.commandCatalog(forSelection: selection, locale: dataLocale)
            return (catalog, pipeline.runClaudeCommand(instruction: instruction, selection: selection, catalog: catalog))
        }
    }

    private func followUpClaudeCommand(_ recording: Recording, thread: AnswerThread, sessionID: String) {
        let pipeline = DictationPipeline(config: config)
        let emptyCatalog = DataCatalog(vault: Vault(), locale: config.dataLocale)
        streamCommand(recording, pipeline: pipeline, selection: nil, field: .unknown,
                      thread: thread, inOpenCard: true) { instruction in
            (emptyCatalog, pipeline.followUpClaudeCommand(sessionID: sessionID, instruction: instruction))
        }
    }

    nonisolated private static func commandCatalog(forSelection selection: CommandSelection?, locale: Locale) -> DataCatalog {
        if selection == nil {
            let vault = (try? KeychainVault().load()) ?? Vault()
            return DataCatalog(vault: vault, locale: locale)
        }
        return DataCatalog(vault: Vault(), locale: locale)
    }

    private func streamCommand(
        _ recording: Recording,
        pipeline: DictationPipeline,
        selection: CommandSelection?,
        field: FieldKind,
        thread: AnswerThread,
        inOpenCard: Bool,
        events: @escaping @Sendable (String) -> (DataCatalog, AsyncThrowingStream<CommandReply.Event, Error>)
    ) {
        answerTask?.cancel()
        answerTicket += 1
        let ticket = answerTicket
        answerTask = Task { [weak self] in
            let instruction: String
            do {
                instruction = try await pipeline.transcribeInstruction(recording)
            } catch {
                self?.failCommand(Self.describe(error), inOpenCard: inOpenCard, of: ticket, error: error)
                return
            }
            guard !instruction.isEmpty else {
                if self?.answerTicket == ticket { self?.send(.finished) }
                return
            }
            let (catalog, stream) = events(instruction)
            var router = CommandReply.Router(catalog: catalog, inOpenCard: inOpenCard)
            var context = CommandReplyContext(pipeline: pipeline, thread: thread, instruction: instruction,
                                              selection: selection, catalog: catalog, field: field)
            do {
                for try await event in stream {
                    let steps = router.handle(event)
                    await self?.followCommand(steps, of: ticket, context: &context)
                }
                await self?.followCommand(router.finish(), of: ticket, context: &context)
            } catch {
                await self?.followCommand(router.fail(Self.describe(error)), of: ticket,
                                          context: &context, error: error)
            }
        }
    }

    private struct CommandReplyContext {
        let pipeline: DictationPipeline
        var thread: AnswerThread
        let instruction: String
        let selection: CommandSelection?
        let catalog: DataCatalog
        let field: FieldKind
    }

    private func followCommand(_ steps: [CommandReply.Router.Step], of ticket: Int,
                               context: inout CommandReplyContext, error: Error? = nil) async {
        guard ticket == answerTicket, !(error is CancellationError) else { return }
        for step in steps {
            switch step {
            case .rememberSession(let sid):
                context.thread.claudeSessionID = sid
                answerThread?.claudeSessionID = sid
            case .openCard:
                continueCommandThread(context.thread)
                openAnswerCard(asking: context.instruction)
            case .appendToCard(let text):
                pill.appendAnswer(text)
                answerThread?.hear(text)
            case .finishCard:
                pill.finishAnswer()
            case .failCard(let reason):
                failCommand(reason, inOpenCard: true, of: ticket, error: error)
            case .pasteReplacement(let text):
                let format = context.selection?.format ?? .plainText
                finish(with: await context.pipeline.deliverReplacement(text, as: format))
            case .pasteSavedItem(let id):
                finish(with: await context.pipeline.deliverSavedItem(id: id, catalog: context.catalog,
                                                                     field: context.field))
            case .pronounce(let pronunciation):
                continueCommandThread(context.thread)
                openPronunciationCard(pronunciation, asking: context.instruction)
            case .confirm(let summary):
                send(.confirmed(summary))
            case .refuse(let reason):
                failCommand(reason, inOpenCard: false, of: ticket, error: error)
            case .noSavedData:
                finish(with: .noSavedData)
            }
        }
    }

    private func continueCommandThread(_ thread: AnswerThread) {
        if answerThread == nil {
            answerThread = thread
        } else {
            answerThread?.claudeSessionID = thread.claudeSessionID ?? answerThread?.claudeSessionID
            if thread.usesCommandProtocol { answerThread?.usesCommandProtocol = true }
        }
    }

    private func failCommand(_ reason: String, inOpenCard: Bool, of ticket: Int, error: Error?) {
        guard ticket == answerTicket, !(error is CancellationError) else { return }
        if inOpenCard {
            NSLog("[Susurro] Command failed: \(error?.localizedDescription ?? reason)")
            pill.failAnswer(reason)
            showLastError(reason)
            send(.failed(reason))
        } else {
            if let error {
                NSLog("[Susurro] Command failed: \(error.localizedDescription)")
                showLastError(reason)
            }
            send(.failed(reason))
        }
    }

    private func stream(_ recording: Recording, in thread: AnswerThread, site: SelectionSite,
                        format: CommandSelection.Format, router: SelectionReply.Router) {
        let pipeline = DictationPipeline(config: config)
        answerTask?.cancel()
        answerTicket += 1
        let ticket = answerTicket
        answerTask = Task { [weak self] in
            var router = router
            let instruction: String
            do {
                instruction = try await pipeline.transcribeInstruction(recording)
            } catch {
                await self?.follow(router.fail(Self.describe(error)), of: ticket, error: error)
                return
            }
            guard !instruction.isEmpty else {
                if self?.answerTicket == ticket { self?.send(.finished) }
                return
            }
            let reply = Reply(pipeline: pipeline, thread: thread, instruction: instruction, format: format)
            do {
                for try await event in pipeline.askAboutSelection(in: thread, instruction: instruction, site: site) {
                    await self?.follow(router.handle(event), of: ticket, reply: reply)
                }
                await self?.follow(router.finish(), of: ticket, reply: reply)
            } catch {
                await self?.follow(router.fail(Self.describe(error)), of: ticket, reply: reply, error: error)
            }
        }
    }

    private struct Reply {
        let pipeline: DictationPipeline
        let thread: AnswerThread
        let instruction: String
        let format: CommandSelection.Format
    }

    /// Only the reply of the latest question reaches the card: a closed card or a newer
    /// question cancels it, and its ticket keeps any word already on its way out.
    private func follow(_ steps: [SelectionReply.Router.Step], of ticket: Int, reply: Reply? = nil,
                        error: Error? = nil) async {
        guard ticket == answerTicket, !(error is CancellationError) else { return }
        for step in steps {
            switch step {
            case .openCard:
                guard let reply else { continue }
                answerThread = reply.thread
                openAnswerCard(asking: reply.instruction)
            case .appendToCard(let text):
                pill.appendAnswer(text)
                answerThread?.hear(text)
            case .finishCard:
                // Unlike a rewrite, an answer is not kept for ⌃⇧V: it was never pasted, the card
                // copies it, and the last dictation stays the safety net it is.
                pill.finishAnswer()
            case .failCard(let reason):
                NSLog("[Susurro] answer failed: \(error?.localizedDescription ?? reason)")
                pill.failAnswer(reason)
                showLastError(reason)
                send(.failed(reason))
            case .paste(let text):
                guard let reply else { continue }
                finish(with: await reply.pipeline.deliverReplacement(text, as: reply.format))
            case .pronounce(let pronunciation):
                guard let reply else { continue }
                answerThread = reply.thread
                openPronunciationCard(pronunciation, asking: reply.instruction)
            case .fail(let reason):
                NSLog("[Susurro] command failed: \(error?.localizedDescription ?? reason)")
                showLastError(reason)
                send(.failed(reason))
            }
        }
    }

    /// The only place a dictation outcome becomes UI.
    @MainActor
    private func finish(with outcome: DictationOutcome) {
        send(Self.event(after: outcome))
        switch outcome {
        case .injected(let text):
            lastDictation = text
        case .empty:
            break
        case .injectedRaw(let text, let error):
            // The words landed (raw), so no alarming flash: the menu explains why the
            // text arrived unpolished, for when the user goes looking.
            lastDictation = text
            showLastError("Refinado caído, se pegó la transcripción tal cual — \(Self.describe(error))")
        case .clipboardOnly(let text):
            // The text survives on the clipboard; the checklist window shows exactly
            // which permission died and fixes it in one click.
            lastDictation = text
            showOnboarding()
        case .failed(let error):
            NSLog("[Susurro] pipeline failed: \(error.localizedDescription)")
            showLastError(Self.describe(error))
        case .insertedSavedItem, .refused:
            break
        case .savedItemOnClipboard:
            showOnboarding()
        case .noSavedData:
            showSettings(on: .myData)
        }
    }

    private static func event(after outcome: DictationOutcome) -> DictationSession.Event {
        switch outcome {
        case .failed(let error): .failed(describe(error))
        case .refused(let reason): .failed(reason)
        case .noSavedData: .failed("Añade tus datos en Ajustes")
        case .injected, .injectedRaw, .empty, .clipboardOnly, .insertedSavedItem, .savedItemOnClipboard: .finished
        }
    }

    private func showLastError(_ description: String) {
        let time = Date().formatted(date: .omitted, time: .shortened)
        lastErrorItem.title = "⚠️ \(time) \(description)"
        lastErrorItem.isHidden = false
    }

    /// The one line of truth a user can act on, in the app's language.
    private static func describe(_ error: Error) -> String {
        switch error {
        case let GroqClient.ClientError.missingApiKey(provider):
            return "Falta la API key de \(provider.displayName)"
        case let GroqClient.ClientError.http(provider, 401, _):
            return "La API key de \(provider.displayName) no es válida"
        case let GroqClient.ClientError.http(provider, 402, _):
            return "Sin saldo en \(provider.displayName)"
        case let GroqClient.ClientError.http(provider, 429, body):
            return body.contains("per day") || body.contains("TPD")
                ? "Cuota diaria de \(provider.displayName) agotada, se recupera sola en unas horas"
                : "\(provider.displayName) saturado, prueba de nuevo en unos segundos"
        case let GroqClient.ClientError.http(provider, code, body):
            if (code == 400 || code == 404), body.lowercased().contains("tool") {
                return "Este modelo no soporta herramientas (MCP)"
            }
            return "\(provider.displayName) devolvió HTTP \(code)"
        case is URLError:
            return "Sin conexión con el servidor"
        case let error as ClaudeCodeError:
            return error.localizedDescription
        default:
            return error.localizedDescription
        }
    }

    private func listenForRecalls() {
        Task { [weak self] in
            for await _ in KeyboardShortcuts.events(.keyUp, for: .pasteLastDictation) {
                self?.recallLastDictation()
            }
        }
    }

    private func listenForCommandMode() {
        Task { [weak self] in
            for await _ in KeyboardShortcuts.events(.keyDown, for: .commandMode) {
                self?.hotkey.commandTrigger(pressed: true)
            }
        }
        Task { [weak self] in
            for await _ in KeyboardShortcuts.events(.keyUp, for: .commandMode) {
                self?.hotkey.commandTrigger(pressed: false)
            }
        }
    }

    @objc private func recallLastDictation() {
        send(.recall(lastDictation))
    }

    /// A deliberate copy the user asked for: a plain write, free to live in clipboard
    /// managers, never auto-restored away.
    @objc private func copyLastDictation() {
        guard let lastDictation else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastDictation, forType: .string)
    }

    // MARK: - Config actions

    @objc private func openSettings() {
        showSettings(on: nil)
    }

    /// Opens on `section`, or on the pane used last. Every change is saved as it happens.
    private func showSettings(on section: SettingsSection?) {
        guard !settings.bringToFront(on: section) else { return }
        let keychain = KeychainVault()
        let loadVault: () -> Vault? = {
            do {
                return try keychain.load()
            } catch {
                NSLog("[Susurro] could not read Mis datos from the Keychain: \(error.localizedDescription)")
                return nil
            }
        }
        let saveConfig: (Config) -> Void = { [weak self] updated in
            do {
                try updated.save()
                self?.config = updated
            } catch {
                NSLog("[Susurro] failed to save config: \(error)")
            }
        }
        let saveVault: (Vault) throws -> Void = { [weak self] vault in
            do {
                try keychain.save(vault)
            } catch {
                NSLog("[Susurro] failed to save Mis datos: \(error.localizedDescription)")
                self?.showLastError("No se pudo guardar Mis datos en el Llavero")
                throw error
            }
        }
        settings.open(on: section, config: config, vault: loadVault(),
                      saveConfig: saveConfig, saveVault: saveVault, loadVault: loadVault)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard playbackHold.isHolding else { return .terminateNow }
        Task {
            await playbackHold.quietEnded()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        settings.flush()
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// Pasting or copying the last dictation stays grayed out until one has delivered text.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(recallLastDictation), #selector(copyLastDictation): lastDictation != nil
        default: true
        }
    }
}

private extension NSMenu {
    func addItem(disabled title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }

    @discardableResult
    func addItem(action title: String, _ selector: Selector, target: AnyObject?, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = target
        addItem(item)
        return item
    }
}
