import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

/// Records from one specific CoreAudio input device straight to a 16 kHz,
/// 16-bit WAV file.
///
/// Unlike `AVAudioRecorder`, which always records from the *system default*
/// input, this binds the capture unit to an explicit device. That means picking
/// a microphone takes effect immediately (no app restart), and recording never
/// has to touch the user's system-wide default input.
final class DeviceAudioCapture {
    static let outputSampleRate: Double = 16000

    let url: URL
    let channelCount: AVAudioChannelCount

    private let engine: AVAudioEngine
    private let writer: Writer

    /// Seconds of audio written to the file so far.
    var duration: TimeInterval { writer.duration }

    init(deviceID: AudioDeviceID?, url: URL) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode

        if let deviceID {
            guard let unit = input.audioUnit else {
                throw CaptureError.noAudioUnit
            }
            var device = deviceID
            let status = AudioUnitSetProperty(
                unit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &device,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            guard status == noErr else {
                throw CaptureError.cannotSelectDevice(status)
            }
        }

        // The hardware-side format of the (now selected) device.
        let deviceFormat = input.inputFormat(forBus: 0)
        guard deviceFormat.sampleRate > 0, deviceFormat.channelCount > 0 else {
            throw CaptureError.invalidDeviceFormat
        }

        let channels = deviceFormat.channelCount
        let layout = AVAudioChannelLayout(
            layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        )!
        var fileSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: Self.outputSampleRate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        if channels > 2 {
            fileSettings[AVChannelLayoutKey] = Data(
                bytes: layout.layout,
                count: MemoryLayout<AudioChannelLayout>.size
            )
        }

        let file = try AVAudioFile(
            forWriting: url,
            settings: fileSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        // Tap in the device's own channel count at its native rate, then
        // resample to 16 kHz while writing. All channels are kept; the
        // transcription engine already drops silent ones and mixes the rest.
        let tapFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: deviceFormat.sampleRate,
            interleaved: false,
            channelLayout: layout
        )
        guard let converter = AVAudioConverter(from: tapFormat, to: file.processingFormat) else {
            throw CaptureError.cannotConvert
        }

        let writer = Writer(file: file, converter: converter)
        input.installTap(onBus: 0, bufferSize: 4096, format: tapFormat) { buffer, _ in
            writer.append(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }

        self.url = url
        self.channelCount = channels
        self.engine = engine
        self.writer = writer
    }

    /// Stops capturing and closes the file. Safe to call more than once.
    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writer.close()
    }

    enum CaptureError: Error {
        case noAudioUnit
        case cannotSelectDevice(OSStatus)
        case invalidDeviceFormat
        case cannotConvert
    }

    private final class Writer {
        private let lock = NSLock()
        private var file: AVAudioFile?
        private let converter: AVAudioConverter
        private let outputFormat: AVAudioFormat
        private var framesWritten: AVAudioFramePosition = 0

        init(file: AVAudioFile, converter: AVAudioConverter) {
            self.file = file
            self.converter = converter
            self.outputFormat = file.processingFormat
        }

        var duration: TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            return Double(framesWritten) / outputFormat.sampleRate
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            defer { lock.unlock() }
            guard let file, buffer.frameLength > 0 else { return }

            let ratio = outputFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

            var supplied = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if supplied {
                    // .noDataNow (not .endOfStream) keeps resampler state
                    // across buffers so there are no clicks at boundaries.
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }

            if let error {
                print("DeviceAudioCapture: conversion failed: \(error)")
                return
            }
            guard output.frameLength > 0 else { return }

            do {
                try file.write(from: output)
                framesWritten += AVAudioFramePosition(output.frameLength)
            } catch {
                print("DeviceAudioCapture: write failed: \(error)")
            }
        }

        func close() {
            lock.lock()
            defer { lock.unlock() }
            // Releasing the AVAudioFile finalizes the WAV header.
            file = nil
        }
    }
}
