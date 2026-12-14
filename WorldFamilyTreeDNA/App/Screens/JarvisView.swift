import SwiftUI
import WorldTreeKit
import Speech
import AVFoundation
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ChatMessage: Identifiable {
    let id = UUID()
    let fromUser: Bool
    var text: String
    var reply: JarvisReply?
}

struct JarvisView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var voice = VoiceInput()
    @State private var input = ""
    @State private var messages: [ChatMessage] = []
    @State private var thinking = false
    @State private var speak = false
    @FocusState private var inputFocused: Bool
    private let synth = AVSpeechSynthesizer()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        intro
                        ForEach(messages) { m in bubble(m).id(m.id) }
                        if thinking { HStack { ProgressView(); Text("Working on it…").font(.caption).foregroundStyle(.secondary) }.padding(.leading) }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.count) { _, _ in if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
            }
            inputBar
        }
        .screenBackground()
        .navigationTitle("J.A.R.V.I.S.")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Toggle(isOn: $speak) { Image(systemName: speak ? "speaker.wave.2.fill" : "speaker.slash") }.toggleStyle(.button)
                .accessibilityLabel("Speak replies")
        }
        .onChange(of: voice.transcript) { _, t in if !t.isEmpty { input = t } }
    }

    var intro: some View {
        Card {
            HStack { Image(systemName: "sparkles").foregroundStyle(Theme.gold); Text("J.A.R.V.I.S. — your genealogy research assistant").font(.headline) }
            Text("Answers come from your own records and the research engines on this device. Every fact links back to a record; nothing is made up. Research that needs outside sources is queued as a mission.")
                .font(.footnote).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(Jarvis.examples.prefix(8), id: \.self) { ex in
                        Button(ex) { input = ex.replacingOccurrences(of: "<name>", with: "").replacingOccurrences(of: "<person>", with: ""); if !ex.contains("<") { send() } }
                            .font(.caption).buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    func bubble(_ m: ChatMessage) -> some View {
        HStack {
            if m.fromUser { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 8) {
                Text(m.text).font(.callout).textSelection(.enabled)
                if let r = m.reply {
                    if !r.facts.isEmpty {
                        Divider()
                        ForEach(r.facts.prefix(12)) { f in
                            if f.refType == "person", let id = f.refId {
                                NavigationLink(value: Route.person(id)) { Label(f.statement, systemImage: "person.text.rectangle").font(.caption) }
                            } else if f.refType == "famous", let id = f.refId {
                                NavigationLink(value: Route.famous(id)) { Label(f.statement, systemImage: "star").font(.caption) }
                            } else {
                                Label(f.statement, systemImage: "doc.text").font(.caption)
                            }
                        }
                    }
                    if !r.links.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack { ForEach(Array(r.links.prefix(8).enumerated()), id: \.offset) { _, l in linkChip(l) } }
                        }
                    }
                    if !r.missionsCreated.isEmpty {
                        Text("\(r.missionsCreated.count) research mission(s) queued.").font(.caption2).foregroundStyle(Theme.emerald)
                    }
                }
            }
            .padding(12)
            .background(m.fromUser ? Theme.gold.opacity(0.22) : Theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.cardBorder))
            if !m.fromUser { Spacer(minLength: 40) }
        }
    }

    @ViewBuilder
    func linkChip(_ l: JarvisReply.Link) -> some View {
        switch l {
        case .person(let id): NavigationLink("Open person", value: Route.person(id)).font(.caption).buttonStyle(.bordered)
        case .famous(let id): NavigationLink("Open famous profile", value: Route.famous(id)).font(.caption).buttonStyle(.bordered)
        case .match(let id): NavigationLink("Open DNA match", value: Route.match(id)).font(.caption).buttonStyle(.bordered)
        case .mission(let id): NavigationLink("Open mission", value: Route.mission(id)).font(.caption).buttonStyle(.bordered)
        case .evidence: NavigationLink("Evidence Center", value: Route.screen(.evidence)).font(.caption).buttonStyle(.bordered)
        case .discovery: NavigationLink("Discovery Center", value: Route.screen(.discoveryCenter)).font(.caption).buttonStyle(.bordered)
        }
    }

    var inputBar: some View {
        HStack(spacing: 8) {
            Button {
                if voice.recording { voice.stop() } else { voice.start() }
            } label: {
                Image(systemName: voice.recording ? "stop.circle.fill" : "mic.circle.fill").font(.title2)
                    .foregroundStyle(voice.recording ? .red : Theme.gold)
            }
            .accessibilityLabel(voice.recording ? "Stop listening" : "Speak a question")
            TextField("Ask J.A.R.V.I.S.…", text: $input, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .focused($inputFocused)
                .onSubmit(send)
                .accessibilityIdentifier("jarvis.input")
            Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || thinking)
                .accessibilityLabel("Send")
        }
        .padding(10)
        .background(.bar)
        .overlay(alignment: .top) {
            if let e = voice.error { Text(e).font(.caption2).foregroundStyle(.red).padding(4) }
        }
    }

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        voice.stop()
        input = ""
        inputFocused = false
        messages.append(ChatMessage(fromUser: true, text: text))
        thinking = true
        let jarvis = model.jarvis
        let rephrase = model.store.boolSetting("jarvis.rephrase")
        Task {
            var msg: ChatMessage
            do {
                let reply = try await jarvis.handle(text)
                var shown = reply.text
                if rephrase, let better = await OnDeviceLanguageModel.rephrase(reply.text) { shown = better }
                msg = ChatMessage(fromUser: false, text: shown, reply: reply)
            } catch {
                msg = ChatMessage(fromUser: false, text: model.describe(error))
            }
            thinking = false
            messages.append(msg)
            model.refresh()
            if speak {
                let u = AVSpeechUtterance(string: msg.text)
                u.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier)
                synth.speak(u)
            }
            if !(msg.reply?.missionsCreated.isEmpty ?? true) && model.onlineResearch { model.startResearch() }
        }
    }
}

/// Speech-to-text for questions. On-device recognition is required when the device supports it, so audio
/// does not leave the phone; otherwise the user is told that Apple's server recognition would be used.
@MainActor
final class VoiceInput: ObservableObject {
    @Published var transcript = ""
    @Published var recording = false
    @Published var error: String?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale.current)

    func start() {
        error = nil
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in
                guard status == .authorized else { self.error = "Speech recognition permission was not granted."; return }
                self.begin()
            }
        }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else { error = "Speech recognition is not available right now."; return }
        guard recognizer.supportsOnDeviceRecognition else {
            error = "This device cannot recognise speech offline, so voice input is turned off to keep audio on your iPhone. Type your question instead."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.requiresOnDeviceRecognition = true
            request = req
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in req.append(buffer) }
            engine.prepare()
            try engine.start()
            recording = true
            task = recognizer.recognitionTask(with: req) { [weak self] result, err in
                Task { @MainActor in
                    if let result { self?.transcript = result.bestTranscription.formattedString }
                    if err != nil || (result?.isFinal ?? false) { self?.stop() }
                }
            }
        } catch {
            self.error = "Could not start the microphone: \(error.localizedDescription)"
            stop()
        }
    }

    func stop() {
        guard recording || task != nil else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil; request = nil
        recording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Apple's on-device foundation model (iOS 26+ with Apple Intelligence). It is only asked to reword J.A.R.V.I.S.'s
/// deterministic answer; it never adds facts, and the original facts and links are always shown underneath.
enum OnDeviceLanguageModel {
    static var statusDescription: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return "Available on this device"
            case .unavailable(let reason): return "Unavailable: \(String(describing: reason))"
            }
        }
        return "Requires iOS 26 or later"
        #else
        return "Not included in this build (built with an SDK earlier than iOS 26)"
        #endif
    }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    static func rephrase(_ text: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let session = LanguageModelSession(instructions: "Rewrite the user's text so it reads naturally and warmly. Keep every name, number, date, relationship and evidence label exactly as written. Do not add any information, speculation or claims.")
            do {
                let response = try await session.respond(to: text)
                let out = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                return out.isEmpty ? nil : out
            } catch { return nil }
        }
        #endif
        return nil
    }
}
