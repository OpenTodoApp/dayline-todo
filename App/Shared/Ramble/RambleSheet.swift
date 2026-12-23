import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Ramble on iPhone, iPad and Mac (issue #11, docs/ramble.md): say or type what there is to do,
/// correct the note, then edit and pick the tasks found in it. The microphone is off until
/// **Start Recording**, and nothing is written before **Add**.
struct RambleSheet: View {
    @State private var model: RambleModel
    @State private var isConfirmingDiscard = false
    /// Counts the times **Add** left something out: each one shows its problem.
    @State private var failedSaves = 0
    @AccessibilityFocusState private var spoken: RambleModel.ReviewStart?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.appearsActive) private var appearsActive
    @State private var presence = RambleMacPresence()
    #endif

    /// The sheet at the stage `model` is in.
    init(model: RambleModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            page
                .navigationTitle(Text("Ramble", tableName: "Ramble"))
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    if isReviewing {
                        ToolbarItem(placement: .confirmationAction) {
                            ConfirmingBarButton(title: Text("Add", tableName: "Ramble"), action: save)
                                .disabled(!model.canSave)
                                .accessibilityIdentifier("ramble-add")
                        }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 620)
        #endif
        // A swipe must not drop a note or tasks, or hide a write that failed.
        .interactiveDismissDisabled(model.hasWork)
        .task {
            await model.load(preferred: Locale.preferredLanguages.map(Locale.init(identifier:)))
            // Nothing to ask or explain without speech: straight to the note.
            if !model.offersSpeech { model.typeInstead() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            // The microphone may have been allowed in Settings.
            case .active: model.readPermission()
            case .background: model.pause()
            default: break
            }
        }
        #if os(macOS)
        // Back from System Settings.
        .onChange(of: appearsActive) { if appearsActive { model.readPermission() } }
        // Locked, asleep or behind another app: the scene phase alone doesn't say so.
        .onAppear { presence.follow(model, isActive: NSApplication.shared.isActive) }
        #endif
        #if os(iOS)
        // Talking doesn't touch the screen, and locking it ends the recording.
        .onChange(of: model.stage == .recording) { _, isRecording in
            UIApplication.shared.isIdleTimerDisabled = isRecording
        }
        #endif
        // The button that led to the list is gone, and VoiceOver's place with it.
        .task(id: isReviewing) {
            guard isReviewing else { return }
            // A focus set while the rows come in is overwritten.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            spoken = model.reviewStart
        }
        .onDisappear {
            model.end()
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = false
            #else
            presence.stop()
            #endif
        }
    }

    /// The list is shown; it stays while its tasks are saved.
    private var isReviewing: Bool { model.stage == .review || model.stage == .saving }

    @ViewBuilder
    private var page: some View {
        switch model.stage {
        case .start:
            Form { RambleStart(model: model) }.formStyle(.grouped)
        case .preparing, .recording, .finishing:
            RambleRecordingPage(model: model)
        case .transcript:
            Form { RambleNote(model: model) }.formStyle(.grouped)
        case .proposing:
            Form { proposing }.formStyle(.grouped)
        case .review, .saving:
            ScrollViewReader { proxy in
                Form { RambleReview(model: model, spoken: $spoken) }
                    .formStyle(.grouped)
                    // Add is in the bar, so the list can be scrolled past the problem above it.
                    .onChange(of: failedSaves) { proxy.scrollTo(RambleReview.problemID, anchor: .top) }
            }
        }
    }

    private var cancelButton: some View {
        Button(role: .cancel) {
            // It doesn't listen while it asks; the words so far stay for Keep Editing.
            model.pause()
            if model.hasWork { isConfirmingDiscard = true } else { dismiss() }
        } label: {
            barButtonLabel(Text("Cancel", tableName: "Ramble"), systemImage: "xmark")
        }
        .disabled(model.stage == .saving)
        .accessibilityIdentifier("ramble-cancel")
        .confirmationDialog(
            Text("Discard this note?", tableName: "Ramble"), isPresented: $isConfirmingDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                dismiss()
            } label: {
                Text("Discard", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-discard")
            Button(role: .cancel) {
            } label: {
                Text("Keep Editing", tableName: "Ramble")
            }
        } message: {
            Text("The note and the tasks you haven’t added will be lost.", tableName: "Ramble")
        }
    }

    private var proposing: some View {
        Section {
            RambleProgress(text: Text("Looking for tasks…", tableName: "Ramble"))
            Button {
                model.cancelProposing()
            } label: {
                Text("Stop", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-stop-proposing")
        }
    }

    private func save() {
        let before = model.savedCount
        Task {
            if await model.save() {
                let count = model.savedCount - before
                ActionAnnouncement.success(
                    String(localized: "Tasks added: \(count)", table: "Ramble", locale: locale)
                ).post()
                dismiss()
            } else if let problem = model.problem {
                failedSaves += 1
                ActionAnnouncement.failure(RambleWording.problem(problem, locale: locale)).post()
            }
        }
    }
}

/// What Ramble does and what happens to the voice, before anything is asked or recorded.
private struct RambleStart: View {
    let model: RambleModel

    var body: some View {
        Section {
            Text(
                "Say everything you have to do in one go. Ramble finds the tasks in it, and you check them before they’re added.",
                tableName: "Ramble"
            )
            .fixedSize(horizontal: false, vertical: true)
            fact(
                "lock",
                Text(
                    "Your speech becomes text on this device. The recording isn’t kept or sent anywhere.",
                    tableName: "Ramble"))
            fact(
                "mic",
                Text(
                    "Dayline needs the microphone for this and asks you first. It’s only on while you record.",
                    tableName: "Ramble"))
        }
        if let problem = model.speechProblem {
            Section { RambleSpeechProblemRow(problem: problem) }
        }
        Section {
            RambleLanguagePicker(model: model)
            Button {
                model.record()
            } label: {
                Label {
                    Text("Start Recording", tableName: "Ramble")
                } icon: {
                    Image(systemName: "mic.fill")
                }
            }
            .disabled(!model.canRecord)
            // VoiceOver would talk into the recording.
            .accessibilityAddTraits(.startsMediaSession)
            .accessibilityIdentifier("ramble-record")
            Button {
                model.typeInstead()
            } label: {
                Label {
                    Text("Type Instead", tableName: "Ramble")
                } icon: {
                    Image(systemName: "keyboard")
                }
            }
            .accessibilityIdentifier("ramble-type")
        } footer: {
            RambleReadinessNote(model: model)
        }
    }

    private func fact(_ symbol: String, _ text: Text) -> some View {
        Label {
            text
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
        }
    }
}

/// The language that is spoken, when there is more than one to choose from.
private struct RambleLanguagePicker: View {
    let model: RambleModel

    @Environment(\.locale) private var locale

    var body: some View {
        if model.languages.count > 1 {
            Picker(selection: language) {
                if model.language == nil {
                    Text("Choose", tableName: "Ramble").tag(Locale?.none)
                }
                ForEach(choices, id: \.language) { choice in
                    Text(verbatim: choice.name).tag(Locale?.some(choice.language))
                }
            } label: {
                Text("Spoken Language", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-language")
        }
    }

    private var language: Binding<Locale?> {
        Binding {
            model.language
        } set: { language in
            guard let language else { return }
            Task { await model.choose(language) }
        }
    }

    private var choices: [(language: Locale, name: String)] {
        model.languages
            .map { (language: $0, name: locale.localizedString(forIdentifier: $0.identifier) ?? $0.identifier) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// What recording in the chosen language takes first.
private struct RambleReadinessNote: View {
    let model: RambleModel

    var body: some View {
        switch model.readiness {
        case .needsDownload:
            Text(
                "Recording starts after Apple’s speech model for this language has been downloaded.",
                tableName: "Ramble")
        case .unsupported:
            Text("This device can’t transcribe this language.", tableName: "Ramble")
        case .ready, nil:
            EmptyView()
        }
    }
}

/// Why there is no recording, with the way to Settings where only that helps.
private struct RambleSpeechProblemRow: View {
    let problem: RambleModel.SpeechProblem

    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    var body: some View {
        RambleMessage(text: RambleWording.speechProblem(problem, locale: locale), isProblem: true)
            .accessibilityIdentifier("ramble-speech-problem")
        if problem == .permissionDenied {
            Button {
                if let url = Self.microphoneSettingsURL { openURL(url) }
            } label: {
                Text("Open Settings", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-open-settings")
        }
    }

    /// The app's page in the system Settings (iPhone), or Privacy & Security › Microphone (Mac).
    private static var microphoneSettingsURL: URL? {
        #if os(iOS)
        URL(string: UIApplication.openSettingsURLString)
        #else
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        #endif
    }
}

/// The words as they are heard. **Stop** and **Cancel Recording** stay on screen below them,
/// however long the text gets.
private struct RambleRecordingPage: View {
    let model: RambleModel

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        ScrollView {
            Text(words)
                .font(.title3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.l)
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityIdentifier("ramble-live-text")
        }
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Spacing.m) {
                status
                    .frame(maxWidth: .infinity)
                let layout =
                    textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: Spacing.m)) : AnyLayout(HStackLayout(spacing: Spacing.m))
                layout {
                    cancelButton
                    stopButton
                }
                .controlSize(.large)
            }
            .padding(Spacing.l)
            .background(.bar)
        }
    }

    /// The guess is lighter: it can still change.
    private var words: AttributedString {
        var guess = AttributedString(model.guess)
        guess.foregroundColor = .secondary
        return AttributedString(model.heard) + guess
    }

    @ViewBuilder
    private var status: some View {
        switch model.stage {
        case .recording:
            HStack {
                Image(systemName: "record.circle")
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                Text("Recording", tableName: "Ramble")
                if let start = model.recordingStart {
                    Text(
                        timerInterval: start...start.addingTimeInterval(RambleModel.maximumRecording / .seconds(1)),
                        countsDown: false
                    )
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("ramble-recording")
        case .finishing:
            RambleProgress(text: Text("Finishing the text…", tableName: "Ramble"))
        default:
            RambleProgress(
                text: model.readiness == .needsDownload
                    ? Text("Downloading the speech model…", tableName: "Ramble")
                    : Text("Getting the microphone ready…", tableName: "Ramble"))
        }
    }

    private var cancelButton: some View {
        Button(role: .cancel) {
            model.cancelRecording()
        } label: {
            Text("Cancel Recording", tableName: "Ramble")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("ramble-cancel-recording")
    }

    private var stopButton: some View {
        Button {
            model.stopRecording()
        } label: {
            Label {
                Text("Stop", tableName: "Ramble")
            } icon: {
                Image(systemName: "stop.fill")
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.stage != .recording)
        .accessibilityIdentifier("ramble-stop")
    }
}

/// The note, spoken or typed, to correct before tasks are looked for in it.
private struct RambleNote: View {
    @Bindable var model: RambleModel

    @FocusState private var isEditing: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        // Looking for tasks came back here without a list.
        if let problem = model.problem {
            Section {
                RambleMessage(text: RambleWording.problem(problem, locale: locale), isProblem: true)
                    .accessibilityIdentifier("ramble-problem")
            }
        }
        if let problem = model.speechProblem {
            Section { RambleSpeechProblemRow(problem: problem) }
        }
        Section {
            TextEditor(text: $model.transcript)
                .frame(minHeight: 140, maxHeight: 320)
                .focused($isEditing)
                .accessibilityLabel(Text("Note", tableName: "Ramble"))
                .accessibilityIdentifier("ramble-note")
        } header: {
            Text("Note", tableName: "Ramble")
        } footer: {
            if model.isTranscriptTooLong {
                Text(
                    "The note is too long. Use up to \(RambleProposals.textLimit) characters.", tableName: "Ramble"
                )
                .foregroundStyle(StatusTint(.attention))
            } else {
                Text("Say or write what there is to do, with its day and time. Correct it here.", tableName: "Ramble")
            }
        }
        Section {
            Button {
                isEditing = false
                model.propose()
            } label: {
                Text("Find Tasks", tableName: "Ramble")
            }
            .disabled(!model.canPropose)
            .accessibilityIdentifier("ramble-propose")
            if model.unavailable == nil {
                Button {
                    isEditing = false
                    model.propose(usingModel: false)
                } label: {
                    Text("Split into Lines and Sentences", tableName: "Ramble")
                }
                .disabled(!model.canPropose)
                .accessibilityIdentifier("ramble-split")
            }
        } footer: {
            if model.unavailable == nil {
                Text(
                    "Apple Intelligence finds the tasks on this device. The note isn’t sent anywhere, and nothing is added yet.",
                    tableName: "Ramble")
            } else {
                Text(
                    "Each line or sentence becomes a task. The note isn’t sent anywhere, and nothing is added yet.",
                    tableName: "Ramble")
            }
        }
        if model.offersSpeech {
            Section {
                RambleLanguagePicker(model: model)
                Button {
                    isEditing = false
                    model.record()
                } label: {
                    Label {
                        Text("Record More", tableName: "Ramble")
                    } icon: {
                        Image(systemName: "mic")
                    }
                }
                .disabled(!model.canRecord)
                .accessibilityAddTraits(.startsMediaSession)
                .accessibilityIdentifier("ramble-record-more")
            } footer: {
                RambleReadinessNote(model: model)
            }
        } else {
            Section {
            } footer: {
                Text("This device can’t turn speech into text, so Ramble reads what you type.", tableName: "Ramble")
            }
        }
    }
}

/// A spinner with its reason, as one element.
private struct RambleProgress: View {
    let text: Text

    var body: some View {
        HStack {
            ProgressView()
                #if os(macOS)
                .controlSize(.small)
                #endif
            text.foregroundStyle(.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ramble-progress")
    }
}

/// A sentence the user has to know about, with a symbol so colour isn't the only sign.
struct RambleMessage: View {
    let text: String
    let isProblem: Bool

    var body: some View {
        Label {
            Text(verbatim: text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isProblem ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(isProblem ? AnyShapeStyle(StatusTint(.attention)) : AnyShapeStyle(.secondaryText))
                .accessibilityHidden(true)
        }
    }
}
