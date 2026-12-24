import CoreMedia
import Foundation

/// One channel, as the meter shows it.
public struct AudioLevel: Sendable, Equatable {
    /// The peak in dBFS, `AudioLevel.floor`...0; it comes down slowly.
    public var decibels: Float
    /// Too loud a moment ago: the red.
    public var isClipping: Bool

    public static let floor: Float = -60

    public init(decibels: Float, isClipping: Bool) {
        self.decibels = decibels
        self.isClipping = isClipping
    }

    /// 0...1, for the bar.
    public var fraction: Double { Double((decibels - Self.floor) / -Self.floor).clamped(to: 0...1) }
}

/// Peaks of the sound that goes to the file: only read.
struct AudioMeter {
    /// dB the peak comes down in a second.
    static let fall: Float = 20
    /// From here up it is too loud: at 0 it is already cut.
    static let clip: Float = -0.5
    /// Seconds the red stays.
    static let clipHold = 1.5

    private struct Channel {
        var decibels = AudioLevel.floor
        /// Seconds of red left.
        var red = 0.0
    }

    private var channels: [Channel] = []

    var levels: [AudioLevel] { channels.map { AudioLevel(decibels: $0.decibels, isClipping: $0.red > 0) } }

    mutating func add(_ sample: CMSampleBuffer) {
        let peaks = Self.peaks(sample)
        guard !peaks.isEmpty else { return }
        add(peaks, seconds: CMSampleBufferGetDuration(sample).seconds)
    }

    /// - Parameters:
    ///   - peaks: the loudest sample of each channel, 0...1.
    ///   - seconds: how long the piece of sound lasts.
    mutating func add(_ peaks: [Float], seconds: Double) {
        if channels.count != peaks.count { channels = peaks.map { _ in Channel() } }
        let seconds = seconds.isFinite ? max(0, seconds) : 0
        for (index, peak) in peaks.enumerated() {
            let now = peak > 0 ? max(AudioLevel.floor, min(0, 20 * log10(peak))) : AudioLevel.floor
            let before = channels[index]
            channels[index].decibels = max(now, before.decibels - Self.fall * Float(seconds), AudioLevel.floor)
            channels[index].red = now >= Self.clip ? Self.clipHold : max(0, before.red - seconds)
        }
    }

    /// Whatever the microphone gives (16 or 32 bit, one channel or two, mixed
    /// or apart); empty for a format it does not know.
    static func peaks(_ sample: CMSampleBuffer) -> [Float] {
        guard let description = CMSampleBufferGetFormatDescription(sample),
            let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
            format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
        else { return [] }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        // Each piece of sound: its loudest sample per channel.
        func loudest(_ bytes: UnsafeRawBufferPointer, channels: Int) -> [Float] {
            func peaks<Sample>(_: Sample.Type, _ value: (Sample) -> Float) -> [Float] {
                var found = [Float](repeating: 0, count: channels)
                for (index, sample) in bytes.bindMemory(to: Sample.self).enumerated() {
                    let loud = Swift.abs(value(sample))
                    // Also false for NaN.
                    if loud > found[index % channels] { found[index % channels] = loud }
                }
                return found
            }
            switch (isFloat, format.mBitsPerChannel) {
            case (true, 32): return peaks(Float.self) { $0 }
            case (false, 16): return peaks(Int16.self) { Float($0) / 32768 }
            case (false, 32): return peaks(Int32.self) { Float($0) / 2_147_483_648 }
            default: return []
            }
        }
        let found = try? sample.withAudioBufferList { list, _ in
            list.flatMap { buffer -> [Float] in
                guard let data = buffer.mData, buffer.mNumberChannels > 0 else { return [] }
                return loudest(
                    UnsafeRawBufferPointer(start: data, count: Int(buffer.mDataByteSize)),
                    channels: Int(buffer.mNumberChannels))
            }
        }
        return found ?? []
    }
}

/// The meter between the queue that hears and whoever reads.
final class SharedAudioMeter: @unchecked Sendable {
    // @unchecked: every member is touched only under `lock`.
    private let lock = NSLock()
    /// `nil` = off: the sound is not even looked at.
    private var meter: AudioMeter?
    private var last = Date.distantPast

    func set(_ on: Bool) {
        lock.withLock {
            if on == (meter == nil) { meter = on ? AudioMeter() : nil }
        }
    }

    func hear(_ sample: CMSampleBuffer) {
        lock.withLock {
            guard meter != nil else { return }
            meter?.add(sample)
            last = Date()
        }
    }

    /// Empty when off or when no sound has come for half a second.
    var levels: [AudioLevel] {
        lock.withLock { Date().timeIntervalSince(last) < 0.5 ? meter?.levels ?? [] : [] }
    }
}
