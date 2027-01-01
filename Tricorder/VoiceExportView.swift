import SwiftUI

struct VoiceExportView: View {
    let clip: VoiceClip
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var task: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var result: VoiceExport.Result?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Text("VOICE LOG   /   EXPORT").font(.console(26)).foregroundStyle(Color.apricot)
                Spacer()
                Button("Done") { dismiss() }.disabled(task != nil)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    Text(clip.title + "   ·   " + VoiceClip.clock(clip.duration))
                        .foregroundStyle(Color.lilac)
                    if let result {
                        Text(result.stereo ? "Mix is the default audio track. Select Left or Right in a compatible player."
                             : "This recording has one mono audio track.")
                        if let srt = result.subtitles {
                            ShareLink(items: [result.movie, srt]) {
                                Label("Share movie and SRT", systemImage: "square.and.arrow.up")
                            }.buttonStyle(.borderedProminent)
                            ShareLink(item: srt) { Label("Share SRT only", systemImage: "captions.bubble") }
                        }
                        ShareLink(item: result.movie) { Label("Share movie only", systemImage: "film") }
                        Text("Save or share before tapping Done. The original recording stays in Voice.")
                            .font(.callout).foregroundStyle(Color.lilac)
                    } else if let task {
                        ProgressView(value: progress) {
                            Text("Rendering movie   " + progress.formatted(.percent))
                        }
                        Text("Keep Tricorder open until the movie is ready.")
                        Button("Cancel", role: .cancel) { task.cancel() }.buttonStyle(.bordered)
                    } else {
                        Text("720p MOV with a synchronized spectrum and waveform. Stereo recordings include Mix, Left and Right tracks. Mono recordings keep one track.")
                        if clip.lines.isEmpty {
                            Text("No transcript. To include subtitles, close this sheet and tap Transcribe first.")
                                .foregroundStyle(Color.apricot)
                        } else {
                            Text("The movie includes visible captions. You also get an editable SRT file.")
                        }
                        if let error { Text(error).foregroundStyle(Color.melon) }
                        Button(clip.lines.isEmpty ? "Export without captions" : "Export movie and SRT", action: start)
                            .buttonStyle(.borderedProminent)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24).background(.black).foregroundStyle(Color.ice).tint(Color.iris)
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(width: 460, height: 360)
        #endif
        .interactiveDismissDisabled(task != nil)
        .onChange(of: phase) { _, next in
            if next == .background, task != nil {
                task?.cancel()
                error = "Export stopped in the background. Try again with Tricorder open."
            }
        }
        .onDisappear { task?.cancel(); result?.remove() }
    }

    private func start() {
        guard task == nil else { return }
        progress = 0
        error = nil
        let source = VoiceLibrary().audio(clip.id)
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let output = try await VoiceExport.render(source: source, clip: clip) { fraction in
                    Task { @MainActor in progress = fraction }
                }
                if Task.isCancelled { output.remove() } else { result = output }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
