import AVFoundation
import Speech

enum VoiceTranscription {
    enum Failure: LocalizedError {
        case unavailable, denied, empty
        var errorDescription: String? {
            switch self {
            case .unavailable: "On-device transcription isn't available for this language. Try another language or install it in Settings."
            case .denied: "Allow Speech Recognition for Tricorder in Settings. Your recording is still available."
            case .empty: "No speech detected. Check the language and try again."
            }
        }
    }

    static func transcribe(_ url: URL, language: String, status: @escaping @Sendable (String) -> Void) async throws -> [VoiceLine] {
        let locale = Locale(identifier: language)
        let lines = try await timedLines(url, locale: locale, status: status)
        guard !lines.isEmpty else { throw Failure.empty }
        return lines
    }

    private static func timedLines(_ url: URL, locale: Locale, status: @escaping @Sendable (String) -> Void) async throws -> [VoiceLine] {
        #if compiler(>=6.2)
        if #available(iOS 26, macOS 26, *), SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            return try await analyze(url, locale: supported, status: status)
        }
        #endif
        return try await recognize(url, locale: locale)
    }

    #if compiler(>=6.2)
    @available(iOS 26, macOS 26, *)
    private static func analyze(_ url: URL, locale: Locale, status: @escaping @Sendable (String) -> Void) async throws -> [VoiceLine] {
        let module = SpeechTranscriber(locale: locale, preset: .timeIndexedTranscriptionWithAlternatives)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            status("GETTING LANGUAGE MODEL")
            try await install.downloadAndInstall()
        }
        try Task.checkCancellation()
        status("TRANSCRIBING")
        let analyzer = SpeechAnalyzer(modules: [module])
        let file = try AVAudioFile(forReading: url)
        return try await withTaskCancellationHandler {
            let results = module.results
            let collector = Task {
                var words: [VoiceLine] = []
                for try await result in results where result.isFinal {
                    let text = result.text
                    var chunk: [VoiceLine] = []
                    for (time, range) in text.runs[\.audioTimeRange] {
                        let value = String(text[range].characters)
                        if let time, time.isValid {
                            chunk.append(VoiceLine(start: time.start.seconds, end: time.end.seconds, text: value))
                        } else if !chunk.isEmpty {
                            chunk[chunk.count - 1].text += value
                        }
                    }
                    if chunk.isEmpty {
                        chunk = [VoiceLine(start: result.range.start.seconds, end: result.range.end.seconds,
                                           text: String(text.characters))]
                    }
                    if !words.isEmpty, !["zh", "ja"].contains(locale.language.languageCode?.identifier ?? ""),
                       chunk[0].text.first?.isLetter == true {
                        chunk[0].text = " " + chunk[0].text
                    }
                    words.append(contentsOf: chunk)
                }
                return VoiceLine.group(words)
            }
            do {
                if let end = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return try await collector.value
            } catch {
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    #endif

    // Keep older systems local too. Bound each request and offset segment times
    // by its position in the original recording.
    private static func recognize(_ url: URL, locale: Locale) async throws -> [VoiceLine] {
        guard let recognizer = SFSpeechRecognizer(locale: locale),
              recognizer.supportsOnDeviceRecognition else { throw Failure.unavailable }
        let permission = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard permission == .authorized else { throw Failure.denied }
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        var words: [VoiceLine] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let offset = Double(file.framePosition) / rate
            let frames = min(file.length - file.framePosition, Int64(rate * 45))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames)) else {
                throw Failure.unavailable
            }
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            request.append(buffer)
            request.endAudio()
            let results = AsyncThrowingStream<[VoiceLine], Error> { stream in
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        let list = result.bestTranscription.segments.map { segment in
                            let t = offset + segment.timestamp
                            let prefix = ["zh","ja"].contains(String(locale.identifier.prefix(2))) ? "" : " "
                            return VoiceLine(start: t, end: t + segment.duration, text: prefix + segment.substring)
                        }
                        stream.yield(list)
                        stream.finish()
                    } else if let error { stream.finish(throwing: error) }
                }
                stream.onTermination = { termination in
                    if case .cancelled = termination { task.cancel() }
                }
            }
            for try await part in results { words.append(contentsOf: part) }
        }
        return VoiceLine.group(words)
    }
}
