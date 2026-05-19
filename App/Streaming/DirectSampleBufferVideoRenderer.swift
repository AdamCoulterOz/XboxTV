import Foundation
import UIKit
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
@preconcurrency import WebRTC

final class DirectSampleBufferVideoView: UIView {
    override class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.backgroundColor = UIColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

final class DirectSampleBufferVideoRenderer: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private struct PendingVideoFrame {
        let sampleBuffer: CMSampleBuffer
        let metadata: VideoFrameMetadata
    }

    private static let reportedDecodeTimeMs = 10.0
    private static let expectedDisplayLeadTimeMs = 16.0

    private let stateLock = NSLock()
    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var frameIndex: Int64 = 0
    private var receivedFrameCount = 0
    private var enqueuedFrameCount = 0
    private var pendingFrame: PendingVideoFrame?
    private var enqueueDrainScheduled = false
    private var droppedPendingFrameCount = 0
    private var didReportFirstFrame = false
    private var didReportFirstEnqueue = false
    private var didReportBufferType = false
    private var lastReportedFrameDimensions: StreamDimensions?

    var onDiagnosticEvent: ((String, [String: String]) -> Void)?
    var onFirstFrameDisplayed: (() -> Void)?
    var onFrameMetadata: ((VideoFrameMetadata) -> Void)?

    @MainActor
    func bind(to view: DirectSampleBufferVideoView) {
        stateLock.withLock {
            displayLayer = view.displayLayer
        }
    }

    func reset() {
        let layer = stateLock.withLock { () -> AVSampleBufferDisplayLayer? in
            frameIndex = 0
            receivedFrameCount = 0
            enqueuedFrameCount = 0
            pendingFrame = nil
            enqueueDrainScheduled = false
            droppedPendingFrameCount = 0
            didReportFirstFrame = false
            didReportFirstEnqueue = false
            didReportBufferType = false
            lastReportedFrameDimensions = nil
            return displayLayer
        }
        guard let layer else { return }
        DispatchQueue.main.async {
            layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    func setSize(_ size: CGSize) {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0 else { return }
        onDiagnosticEvent?("webrtc.directRenderer.sizeChanged", [
            "width": "\(width)",
            "height": "\(height)"
        ])
    }

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }

        let frameNumber = stateLock.withLock { () -> Int in
            receivedFrameCount += 1
            return receivedFrameCount
        }

        guard let pixelBuffer = (frame.buffer as? RTCCVPixelBuffer)?.pixelBuffer else {
            if frameNumber == 1 || frameNumber % 120 == 0 {
                onDiagnosticEvent?("webrtc.directRenderer.unsupportedBuffer", [
                    "frame": "\(frameNumber)",
                    "rtpTimestamp": "\(UInt32(bitPattern: frame.timeStamp))",
                    "type": String(describing: Swift.type(of: frame.buffer)),
                    "width": "\(frame.width)",
                    "height": "\(frame.height)"
                ])
                logLumaSample(frame: frame, label: frameNumber == 1 ? "first" : "frame\(frameNumber)")
            }
            return
        }

        reportFrameIfNeeded(frame: frame, pixelBuffer: pixelBuffer, frameNumber: frameNumber)

        guard let sampleBuffer = makeSampleBuffer(from: pixelBuffer) else {
            onDiagnosticEvent?("webrtc.directRenderer.sampleBufferFailed", [
                "frame": "\(frameNumber)",
                "width": "\(frame.width)",
                "height": "\(frame.height)"
            ])
            return
        }
        enqueue(sampleBuffer, metadata: makeMetadata(for: frame))
    }

    private func reportFrameIfNeeded(frame: RTCVideoFrame, pixelBuffer: CVPixelBuffer, frameNumber: Int) {
        let shouldReportBufferType = stateLock.withLock { () -> Bool in
            guard didReportBufferType == false else { return false }
            didReportBufferType = true
            return true
        }
        if shouldReportBufferType {
            onDiagnosticEvent?("webrtc.directRenderer.bufferType", [
                "type": "RTCCVPixelBuffer",
                "pixelFormat": pixelFormatName(CVPixelBufferGetPixelFormatType(pixelBuffer)),
                "width": "\(CVPixelBufferGetWidth(pixelBuffer))",
                "height": "\(CVPixelBufferGetHeight(pixelBuffer))"
            ])
        }

        let dimensions = StreamDimensions(width: Int(frame.width), height: Int(frame.height))
        let report = stateLock.withLock { () -> (event: String, previous: StreamDimensions?)? in
            let previous = lastReportedFrameDimensions
            if previous != dimensions {
                lastReportedFrameDimensions = dimensions
                return (
                    previous == nil ? "webrtc.directRenderer.firstFrame" : "webrtc.directRenderer.frameDimensionsChanged",
                    previous
                )
            }
            guard frameNumber == 120 || frameNumber % 600 == 0 else { return nil }
            return ("webrtc.directRenderer.frameProbe", previous)
        }
        guard let report else { return }

        var fields = [
            "frame": "\(frameNumber)",
            "rtpTimestamp": "\(UInt32(bitPattern: frame.timeStamp))",
            "width": "\(frame.width)",
            "height": "\(frame.height)",
            "pixelWidth": "\(CVPixelBufferGetWidth(pixelBuffer))",
            "pixelHeight": "\(CVPixelBufferGetHeight(pixelBuffer))",
            "pixelFormat": pixelFormatName(CVPixelBufferGetPixelFormatType(pixelBuffer))
        ]
        if let previous = report.previous, report.event == "webrtc.directRenderer.frameDimensionsChanged" {
            fields["previousWidth"] = "\(previous.width)"
            fields["previousHeight"] = "\(previous.height)"
        }
        fields.merge(lumaSample(frame: frame), uniquingKeysWith: { current, _ in current })
        onDiagnosticEvent?(report.event, fields)
    }

    private func makeSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        applySDRColorAttachments(to: pixelBuffer)

        var formatDescription: CMFormatDescription?
        let descriptionStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard descriptionStatus == noErr, let formatDescription else { return nil }

        let presentationTimeStamp = nextPresentationTimeStamp()
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 60),
            presentationTimeStamp: presentationTimeStamp,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else { return nil }

        if let attachments = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate) {
            CMSetAttachments(
                sampleBuffer,
                attachments: attachments,
                attachmentMode: kCMAttachmentMode_ShouldPropagate
            )
        }
        CMSetAttachment(
            sampleBuffer,
            key: kCMSampleAttachmentKey_DisplayImmediately,
            value: kCFBooleanTrue,
            attachmentMode: kCMAttachmentMode_ShouldNotPropagate
        )
        return sampleBuffer
    }

    private func nextPresentationTimeStamp() -> CMTime {
        stateLock.withLock {
            let timestamp = CMTime(value: frameIndex, timescale: 60)
            frameIndex += 1
            return timestamp
        }
    }

    private func makeMetadata(for frame: RTCVideoFrame) -> VideoFrameMetadata {
        let decodedTimeMs = Self.monotonicMilliseconds()
        let submittedTimeMs = decodedTimeMs - Self.reportedDecodeTimeMs
        return VideoFrameMetadata(
            serverDataKey: UInt32(bitPattern: frame.timeStamp),
            firstFramePacketArrivalTimeMs: submittedTimeMs,
            frameSubmittedTimeMs: submittedTimeMs,
            frameDecodedTimeMs: decodedTimeMs,
            frameRenderedTimeMs: decodedTimeMs + Self.expectedDisplayLeadTimeMs
        )
    }

    private static func monotonicMilliseconds() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000.0
    }

    private func enqueue(_ sampleBuffer: CMSampleBuffer, metadata: VideoFrameMetadata) {
        let shouldScheduleDrain = stateLock.withLock { () -> Bool in
            if pendingFrame != nil {
                droppedPendingFrameCount += 1
            }
            pendingFrame = PendingVideoFrame(sampleBuffer: sampleBuffer, metadata: metadata)
            guard enqueueDrainScheduled == false else { return false }
            enqueueDrainScheduled = true
            return true
        }
        guard shouldScheduleDrain else { return }
        DispatchQueue.main.async { [weak self] in
            self?.drainPendingSampleBuffers()
        }
    }

    private func drainPendingSampleBuffers() {
        dispatchPrecondition(condition: .onQueue(.main))

        while true {
            let next = stateLock.withLock { () -> (PendingVideoFrame?, AVSampleBufferDisplayLayer?, Int) in
                guard let pendingFrame else {
                    enqueueDrainScheduled = false
                    return (nil, nil, droppedPendingFrameCount)
                }
                self.pendingFrame = nil
                return (pendingFrame, displayLayer, droppedPendingFrameCount)
            }
            guard let frame = next.0, let layer = next.1 else {
                stateLock.withLock {
                    enqueueDrainScheduled = false
                }
                onDiagnosticEvent?("webrtc.directRenderer.displayLayerMissing", [:])
                return
            }

            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed {
                let message = renderer.error?.localizedDescription ?? "unknown"
                onDiagnosticEvent?("webrtc.directRenderer.displayLayerFailed", ["error": message])
                renderer.flush(removingDisplayedImage: true, completionHandler: nil)
            }

            renderer.enqueue(frame.sampleBuffer)
            onFrameMetadata?(frame.metadata)
            let shouldReportFirstEnqueue = stateLock.withLock { () -> Bool in
                enqueuedFrameCount += 1
                guard didReportFirstEnqueue == false else { return false }
                didReportFirstEnqueue = true
                return true
            }

            if shouldReportFirstEnqueue {
                onDiagnosticEvent?("webrtc.directRenderer.firstEnqueue", [
                    "droppedPendingFrames": "\(next.2)"
                ])
                onFirstFrameDisplayed?()
            }
        }
    }

    private func applySDRColorAttachments(to pixelBuffer: CVPixelBuffer) {
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let is8BitBiPlanar = pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard is8BitBiPlanar else { return }

        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            .shouldPropagate
        )
    }

    private func lumaSample(frame: RTCVideoFrame) -> [String: String] {
        let i420Frame = frame.newI420()
        let buffer = i420Frame.buffer.toI420()
        let width = max(1, Int(buffer.width))
        let height = max(1, Int(buffer.height))
        let strideY = Int(buffer.strideY)
        let dataY = buffer.dataY
        let sampleCols = 16
        let sampleRows = 9
        var values: [Int] = []
        values.reserveCapacity(sampleCols * sampleRows)

        for row in 0..<sampleRows {
            let y = min(height - 1, (row * height) / sampleRows)
            for col in 0..<sampleCols {
                let x = min(width - 1, (col * width) / sampleCols)
                values.append(Int(dataY[y * strideY + x]))
            }
        }

        guard values.isEmpty == false else { return [:] }
        let minY = values.min() ?? 0
        let maxY = values.max() ?? 0
        let avgY = values.reduce(0, +) / values.count
        return [
            "lumaAvg": "\(avgY)",
            "lumaMin": "\(minY)",
            "lumaMax": "\(maxY)"
        ]
    }

    private func logLumaSample(frame: RTCVideoFrame, label: String) {
        var fields = lumaSample(frame: frame)
        fields["label"] = label
        onDiagnosticEvent?("webrtc.directRenderer.lumaProbe", fields)
    }

    private func pixelFormatName(_ format: OSType) -> String {
        var bigEndian = format.bigEndian
        let data = Data(bytes: &bigEndian, count: MemoryLayout<OSType>.size)
        if let string = String(data: data, encoding: .ascii),
           string.allSatisfy({ $0.isASCII && $0.isWhitespace == false }) {
            return string
        }
        return "\(format)"
    }
}
