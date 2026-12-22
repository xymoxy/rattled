// record WINDOW_OWNER_PID SECONDS OUT.mov : records one window at 60 frames per second and prints the time of the first frame.
import ScreenCaptureKit
import AVFoundation
import AppKit
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let writer: AVAssetWriter, input: AVAssetWriterInput
    var first: CMTime?, frames = 0, dropped = 0
    init(_ url: URL, _ w: Int, _ h: Int) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 90_000_000, AVVideoExpectedSourceFrameRateKey: 60]])
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        super.init()
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let a = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]], let s = a.first?[.status] as? Int, s == SCFrameStatus.complete.rawValue else { return }
        let t = CMSampleBufferGetPresentationTimeStamp(b)
        if first == nil {
            first = t
            writer.startWriting(); writer.startSession(atSourceTime: t)
            let age = CMTimeGetSeconds(CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), t))
            print(String(format: "FIRST %.3f", Date().timeIntervalSince1970 - age))
        }
        if input.isReadyForMoreMediaData { input.append(b); frames += 1 } else { dropped += 1 }
    }
    func stream(_ stream: SCStream, didStopWithError e: Error) { print("STOPPED \(e)") }
}
let args = CommandLine.arguments
_ = NSApplication.shared
Task {
    do {
        // With ten million enemies the window takes a while to open.
        var found: SCWindow?
        for _ in 0..<100 {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            found = content.windows.first(where: { $0.owningApplication?.processID == pid_t(args[1])! && $0.frame.width > 600 })
            if found != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let window = found else { print("no window"); exit(2) }
        let c = SCStreamConfiguration()
        c.width = Int(window.frame.width) * 2; c.height = Int(window.frame.height) * 2
        c.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        c.showsCursor = false; c.queueDepth = 8; c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        c.colorSpaceName = CGColorSpace.sRGB; c.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        print("WINDOW \(c.width)x\(c.height)")
        let r = try Recorder(URL(fileURLWithPath: args[3]), c.width, c.height)
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: c, delegate: r)
        try stream.addStreamOutput(r, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
        try await stream.startCapture()
        try await Task.sleep(nanoseconds: UInt64(Double(args[2])! * 1e9))
        try await stream.stopCapture()
        r.input.markAsFinished()
        await r.writer.finishWriting()
        print("FRAMES \(r.frames) DROPPED \(r.dropped)")
        exit(0)
    } catch { print("ERROR \(error)"); exit(1) }
}
RunLoop.main.run()
