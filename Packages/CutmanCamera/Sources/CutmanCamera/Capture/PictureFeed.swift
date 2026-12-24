import AVFoundation
import CoreMedia
import CoreVideo

/// The frames on their way to the layer of the screen. One queue owns it.
public final class PictureFeed {
    private var screen: AVSampleBufferVideoRenderer?
    /// Of the last picture shown: one that comes later than a newer one is not.
    private var lastShown = CMTime.zero

    public init() {}

    /// The layer's renderer; `nil` = nobody looks.
    public func show(on renderer: AVSampleBufferVideoRenderer?) { screen = renderer }

    public func show(_ frame: CVPixelBuffer, at time: CMTime) {
        guard let screen, time > lastShown else { return }
        lastShown = time
        // A failed one shows nothing more until it is emptied.
        if screen.requiresFlushToResumeDecoding || screen.status == .failed { screen.flush() }
        guard screen.isReadyForMoreMediaData else { return }
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: frame, formatDescriptionOut: &description)
        guard let description else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: frame, formatDescription: description, sampleTiming: &timing,
            sampleBufferOut: &sample)
        guard let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
            CFArrayGetCount(attachments) > 0
        {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        screen.enqueue(sample)
    }
}
