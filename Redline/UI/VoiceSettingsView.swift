@preconcurrency import AVFoundation
import SwiftUI

/// Pick the guidance voice. Best available is the default and follows whatever better voice gets downloaded.
/// Tapping a voice chooses it and plays a sample line.
struct VoiceSettingsView: View {
    @Environment(\.cockpit) private var palette
    @AppStorage(VoiceChoice.key) private var chosen = ""
    @State private var voices: [AVSpeechSynthesisVoice] = VoiceChoice.choices()
    @State private var personal = AVSpeechSynthesizer.personalVoiceAuthorizationStatus
    @State private var sampler = VoiceSampler()

    var body: some View {
        Form {
            Section {
                row(title: "Best available",
                    detail: VoiceChoice.best().map { "\($0.name), \(VoiceChoice.qualityName($0))" } ?? "",
                    selected: chosen.isEmpty) {
                    chosen = ""
                    sampler.play(VoiceChoice.best())
                }
                .accessibilityIdentifier("settings.voice.best")
            }
            .listRowBackground(palette.surface)

            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.voices, id: \.identifier) { voice in
                        row(title: voice.name, detail: region(voice), selected: chosen == voice.identifier) {
                            chosen = voice.identifier
                            sampler.play(voice)
                        }
                    }
                }
                .listRowBackground(palette.surface)
            }

            if personal == .notDetermined {
                Section {
                    Button {
                        AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                            Task { @MainActor in
                                personal = status
                                voices = VoiceChoice.choices()
                            }
                        }
                    } label: {
                        Label("Use my Personal Voice", systemImage: "person.wave.2")
                            .foregroundStyle(palette.ink)
                    }
                    .accessibilityIdentifier("settings.voice.personal")
                }
                .listRowBackground(palette.surface)
            }

            if !voices.contains(where: { $0.quality == .premium }) {
                Section {
                    Text("Premium voices: iPhone Settings > Accessibility > Spoken Content > Voices")
                        .font(.footnote)
                        .foregroundStyle(palette.inkSoft)
                }
                .listRowBackground(palette.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 16, for: .scrollContent)
        .background(palette.backdrop)
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        // Voices downloaded in iPhone Settings show up on return.
        .onAppear { voices = VoiceChoice.choices() }
        .onDisappear { sampler.stop() }
    }

    private struct Group { let title: String; let voices: [AVSpeechSynthesisVoice] }

    private var groups: [Group] {
        let order = ["Personal Voice", "Premium", "Enhanced", "Standard"]
        let byQuality = Dictionary(grouping: voices, by: VoiceChoice.qualityName)
        return order.compactMap { title in byQuality[title].map { Group(title: title, voices: $0) } }
    }

    private func region(_ voice: AVSpeechSynthesisVoice) -> String {
        Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
    }

    private func row(title: String, detail: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(palette.ink)
                    if !detail.isEmpty {
                        Text(detail).font(.subheadline).foregroundStyle(palette.inkSoft)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(palette.ink)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Plays one sample line in the voice just chosen. Speech runs on its own queue, so a voice that is still
/// loading never freezes the list (the same reason guidance speaks off the main thread).
private final class VoiceSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "redline.voice.sample", qos: .userInitiated)
    private lazy var synthesizer = AVSpeechSynthesizer()

    func play(_ voice: AVSpeechSynthesisVoice?) {
        let identifier = voice?.identifier
        queue.async { [self] in
            synthesizer.stopSpeaking(at: .immediate)
            let chosen = identifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            synthesizer.speak(VoiceChoice.utterance(for: "In a quarter mile, turn right onto N Main St.", voice: chosen))
        }
    }

    func stop() { queue.async { [self] in synthesizer.stopSpeaking(at: .immediate) } }
}
