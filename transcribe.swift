#!/usr/bin/env swift
// Live microphone transcription using Apple's built-in SFSpeechRecognizer
// Progressively writes to a file as you speak.
//
// Usage:  swift transcribe.swift [output-file]
//         Default output: transcript.txt

import Speech
import AVFoundation
import Foundation

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "transcript.txt"

// — Authorization —
let sema = DispatchSemaphore(value: 0)
var authorized = false
SFSpeechRecognizer.requestAuthorization { status in
    authorized = (status == .authorized)
    sema.signal()
}
sema.wait()
guard authorized else {
    fputs("❌ Speech recognition not authorized. Grant permission in System Settings → Privacy & Security → Speech Recognition.\n", stderr)
    exit(1)
}

guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
      recognizer.isAvailable else {
    fputs("❌ Speech recognizer unavailable.\n", stderr)
    exit(1)
}
recognizer.supportsOnDeviceRecognition = true

// — Audio engine + recognition request —
let audioEngine = AVAudioEngine()
let request = SFSpeechAudioBufferRecognitionRequest()
request.shouldReportPartialResults = true
request.requiresOnDeviceRecognition = true
// addsPunctuation is available on macOS 13+
if #available(macOS 13, *) {
    request.addsPunctuation = true
}

let inputNode = audioEngine.inputNode
let recordingFormat = inputNode.outputFormat(forBus: 0)
inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { buffer, _ in
    request.append(buffer)
}

audioEngine.prepare()
do {
    try audioEngine.start()
} catch {
    fputs("❌ Audio engine failed: \(error)\n", stderr)
    exit(1)
}

// — File handle for progressive writes —
FileManager.default.createFile(atPath: outputPath, contents: nil)
guard let fileHandle = FileHandle(forWritingAtPath: outputPath) else {
    fputs("❌ Cannot open \(outputPath) for writing.\n", stderr)
    exit(1)
}

print("🎙  Listening… (Ctrl+C to stop)")
print("📄 Writing to: \(outputPath)\n")

var finalizedText = ""  // Completed segments
var lastPartial = ""    // Current in-progress partial

let task = recognizer.recognitionTask(with: request) { result, error in
    if let result = result {
        let full = result.bestTranscription.formattedString

        // Show live partial on the terminal (overwrite line)
        let display = full.suffix(80)
        fputs("\r\u{1B}[K💬 \(display)", stdout)
        fflush(stdout)

        // Write full current state to file (finalized + latest partial)
        let content = full
        if let data = (content + "\n").data(using: .utf8) {
            fileHandle.seek(toFileOffset: 0)
            fileHandle.write(data)
            fileHandle.truncateFile(atOffset: UInt64(data.count))
        }

        if result.isFinal {
            finalizedText = full + "\n"
            lastPartial = ""
            print("\n✅ Segment finalized.")
        }
    }

    if let error = error {
        // Speech recognition auto-stops after ~1 min of silence; 
        // this is normal, not a real error in most cases.
        fputs("\n⚠️  Recognition ended: \(error.localizedDescription)\n", stderr)
    }
}

// — Ctrl+C handler for clean shutdown —
let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
signal(SIGINT, SIG_IGN)  // Let dispatch source handle it
source.setEventHandler {
    print("\n\n🛑 Stopping…")
    audioEngine.stop()
    inputNode.removeTap(onBus: 0)
    request.endAudio()
    fileHandle.closeFile()
    print("📄 Transcript saved to: \(outputPath)")
    exit(0)
}
source.resume()

// Keep alive
RunLoop.main.run()
