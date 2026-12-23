import AVFoundation
import CoreImage
import CryptoKit
import VideoToolbox
import Network
import Security
import os
import SwiftUI
import UIKit

struct H264Picture: Sendable {
    let nals: [Data]
    let sps: Data
    let pps: Data

    var isKeyFrame: Bool { nals.contains { ($0.first ?? 0) & 31 == 5 } }
}

enum BambuRTSPCamera {
    static func pictures(from endpoint: PrinterLANEndpoint, snapshotOnly: Bool = false) throws -> AsyncThrowingStream<H264Picture, Error> {
        let queue = DispatchQueue(label: "PrintLAN.rtsps")
        let parameters = try BambuTLS.parameters(endpoint: endpoint, queue: queue)
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: 322, using: parameters)
        let host = endpoint.host.contains(":") ? "[\(endpoint.host)]" : endpoint.host
        let target = "rtsps://\(host):322/streaming/live/1"
        return pictures(connection: connection, queue: queue, target: target,
                        username: "bblp", password: endpoint.code, snapshotOnly: snapshotOnly)
    }

    static func pictures(from stream: ExternalCameraStream) throws -> AsyncThrowingStream<H264Picture, Error> {
        guard var components = URLComponents(url: stream.url, resolvingAgainstBaseURL: false),
              let host = components.host,
              let scheme = components.scheme?.lowercased(), scheme == "rtsp" || scheme == "rtsps",
              let portNumber = UInt16(exactly: components.port ?? (scheme == "rtsps" ? 322 : 554)),
              let port = NWEndpoint.Port(rawValue: portNumber), portNumber > 0 else { throw RTSPError.response }
        components.fragment = nil
        guard let target = components.url?.absoluteString else { throw RTSPError.response }
        let queue = DispatchQueue(label: "PrintLAN.external.rtsp")
        let parameters: NWParameters
        if scheme == "rtsps" {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            parameters = .tcp
        }
        let connection = NWConnection(host: NWEndpoint.Host(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))),
                                      port: port, using: parameters)
        return pictures(connection: connection, queue: queue, target: target,
                        username: stream.username.isEmpty ? nil : stream.username, password: stream.password)
    }

    private static func pictures(connection: NWConnection, queue: DispatchQueue, target: String,
                                 username: String?, password: String, snapshotOnly: Bool = false)
        -> AsyncThrowingStream<H264Picture, Error> {
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(3)) { continuation in
            connection.start(queue: queue)
            let timeout = DispatchSource.makeTimerSource(queue: queue)
            timeout.setEventHandler {
                continuation.finish(throwing: CameraError.timeout)
                connection.cancel()
            }
            timeout.schedule(deadline: .now() + .seconds(15))
            timeout.activate()
            let task = Task {
                defer { timeout.cancel(); connection.cancel() }
                do {
                    var session = RTSPSession(connection: connection, target: target, username: username, password: password)
                    var video = try await session.start()
                    var keepAlive = Date().addingTimeInterval(20)
                    var hasKeyFrame = false
                    while !Task.isCancelled {
                        let event = try await session.reader.next()
                        if case let .packet(channel, packet) = event, channel == session.videoChannel,
                           let picture = video.ingest(packet) {
                            hasKeyFrame = hasKeyFrame || picture.isKeyFrame
                            guard hasKeyFrame else { continue }
                            timeout.schedule(deadline: .now() + .seconds(15))
                            continuation.yield(picture)
                            if snapshotOnly { break }
                        }
                        if Date() >= keepAlive {
                            try await session.keepAlive()
                            keepAlive = Date().addingTimeInterval(20)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                timeout.cancel()
                task.cancel()
                connection.cancel()
            }
        }
    }
}

private enum RTSPError: LocalizedError {
    case response, unsupportedVideo, authentication, rejected(String, Int)

    var errorDescription: String? {
        switch self {
        case .response: L("De printer gaf geen geldige RTSPS-reactie.")
        case .unsupportedVideo: L("De printer biedt geen H.264-stream via LAN RTSPS.")
        case .authentication: L("Deze camera-authenticatie wordt nog niet ondersteund.")
        case .rejected(let method, let status): String(format: L("De printer weigerde camera-opdracht %@ (%@)."), method, String(status))
        }
    }
}

private struct RTSPSession {
    var reader: RTSPReader
    private(set) var videoChannel: UInt8 = 0
    private let username: String?
    private let password: String
    private let target: String
    private var sequence = 0
    private var sessionID: String?
    private var auth: RTSPAuth?

    init(connection: NWConnection, target: String, username: String?, password: String) {
        self.reader = RTSPReader(connection: connection)
        self.target = target
        self.username = username
        self.password = password
    }

    mutating func start() async throws -> H264Depacketizer {
        let description = try await request("DESCRIBE", url: target, extras: ["Accept: application/sdp"])
        let video = try SDPVideo(description.body)
        guard let origin = URLComponents(string: target) else { throw RTSPError.response }
        guard var base = URLComponents(string: description.headers["content-base"] ?? target) else {
            throw RTSPError.response
        }
        if !base.percentEncodedPath.hasSuffix("/") { base.percentEncodedPath += "/" }
        guard let baseURL = base.url,
              let control = URL(string: video.control, relativeTo: baseURL)?.absoluteURL,
              let controlParts = URLComponents(url: control, resolvingAgainstBaseURL: false),
              !controlParts.path.isEmpty else { throw RTSPError.response }

        // Use the advertised track path on the same connection and authority as DESCRIBE.
        var trackParts = origin
        trackParts.percentEncodedPath = controlParts.percentEncodedPath
        trackParts.percentEncodedQuery = controlParts.percentEncodedQuery
        guard let track = trackParts.url?.absoluteString else { throw RTSPError.response }
        let setup = try await request("SETUP", url: track, extras: ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1"])
        if let channels = setup.headers["transport"]?.split(separator: ";").first(where: {
            $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("interleaved=")
        }) {
            guard let first = channels.split(separator: "=", maxSplits: 1).last?.split(separator: "-").first,
                  let channel = UInt8(first) else { throw RTSPError.response }
            videoChannel = channel
        }
        guard let id = setup.headers["session"]?.split(separator: ";").first,
              id.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil
        else { throw RTSPError.response }
        sessionID = String(id)
        _ = try await request("PLAY", url: target)
        return H264Depacketizer(payloadType: video.payloadType, sps: video.sps, pps: video.pps)
    }

    mutating func keepAlive() async throws {
        try await send("OPTIONS", url: target)
    }

    private mutating func request(_ method: String, url: String, extras: [String] = []) async throws -> RTSPResponse {
        var response = try await exchange(method, url: url, extras: extras)
        if response.status == 401, username != nil, let challenge = response.headers["www-authenticate"] {
            auth = try RTSPAuth(challenge)
            response = try await exchange(method, url: url, extras: extras)
        }
        try response.check(method: method)
        return response
    }

    private mutating func exchange(_ method: String, url: String, extras: [String]) async throws -> RTSPResponse {
        try await send(method, url: url, extras: extras)
        while true {
            if case let .response(response) = try await reader.next() {
                return response
            }
        }
    }

    private mutating func send(_ method: String, url: String, extras: [String] = []) async throws {
        guard url.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { throw RTSPError.response }
        sequence += 1
        var headers = ["\(method) \(url) RTSP/1.0", "CSeq: \(sequence)", "User-Agent: PrintLAN"]
        if let sessionID { headers.append("Session: \(sessionID)") }
        if let auth, let username {
            let authorization = try auth.header(method: method, url: url, username: username,
                                                password: password, sequence: sequence)
            headers.append("Authorization: \(authorization)")
        }
        headers.append(contentsOf: extras)
        let data = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            reader.connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }
}

private enum RTSPAuth {
    case basic
    case digest(realm: String, nonce: String, opaque: String?, qop: Bool)

    init(_ challenge: String) throws {
        if challenge.lowercased().hasPrefix("basic ") { self = .basic; return }
        guard challenge.lowercased().hasPrefix("digest ") else { throw RTSPError.authentication }
        let regex = try NSRegularExpression(pattern: #"([a-zA-Z]+)\s*=\s*(?:"([^"\\]*)"|([^,\s]+))"#)
        var fields: [String: String] = [:]
        for match in regex.matches(in: challenge, range: NSRange(challenge.startIndex..., in: challenge)) {
            guard let key = Range(match.range(at: 1), in: challenge),
                  let value = Range(match.range(at: 2), in: challenge) ?? Range(match.range(at: 3), in: challenge)
            else { continue }
            fields[String(challenge[key]).lowercased()] = String(challenge[value])
        }
        guard let realm = fields["realm"], let nonce = fields["nonce"],
              (fields["algorithm"]?.lowercased() ?? "md5") == "md5",
              fields["qop"] == nil || fields["qop"]?.split(separator: ",").contains(where: {
                  $0.trimmingCharacters(in: .whitespaces) == "auth"
              }) == true,
              [realm, nonce, fields["opaque"] ?? ""].allSatisfy({
                  $0.utf8.allSatisfy { (0x20...0x7e).contains($0) && $0 != 0x22 && $0 != 0x5c }
              }) else { throw RTSPError.authentication }
        self = .digest(realm: realm, nonce: nonce, opaque: fields["opaque"], qop: fields["qop"] != nil)
    }

    func header(method: String, url: String, username: String, password: String, sequence: Int) throws -> String {
        switch self {
        case .basic:
            return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        case let .digest(realm, nonce, opaque, qop):
            guard username.utf8.allSatisfy({ (0x20...0x7e).contains($0) && $0 != 0x22 && $0 != 0x5c }),
                  !url.utf8.contains(0x22), !url.utf8.contains(0x5c) else { throw RTSPError.authentication }
            let a1 = md5("\(username):\(realm):\(password)")
            let a2 = md5("\(method):\(url)")
            var fields = ["username=\"\(username)\"", "realm=\"\(realm)\"", "nonce=\"\(nonce)\"",
                          "uri=\"\(url)\""]
            if qop {
                let nc = String(format: "%08x", UInt32(truncatingIfNeeded: sequence))
                let cnonce = UUID().uuidString
                fields += ["response=\"\(md5("\(a1):\(nonce):\(nc):\(cnonce):auth:\(a2)"))\"",
                           "qop=auth", "nc=\(nc)", "cnonce=\"\(cnonce)\""]
            } else {
                fields.append("response=\"\(md5("\(a1):\(nonce):\(a2)"))\"")
            }
            if qop, let opaque { fields.append("opaque=\"\(opaque)\"") }
            return "Digest " + fields.joined(separator: ", ")
        }
    }

    private func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct RTSPResponse {
    let status: Int
    let headers: [String: String]
    let body: Data

    func check(method: String) throws {
        guard (200...299).contains(status) else { throw RTSPError.rejected(method, status) }
    }
}

private struct RTSPReader {
    enum Event {
        case response(RTSPResponse)
        case packet(UInt8, Data)
    }

    let connection: NWConnection
    private var buffer = Data()
    private static let delimiter = Data([13, 10, 13, 10])

    init(connection: NWConnection) { self.connection = connection }

    mutating func next() async throws -> Event {
        try await fill(1)
        if buffer.first == 0x24 {
            try await fill(4)
            let header = Array(buffer.prefix(4))
            let size = Int(header[2]) * 256 + Int(header[3])
            try await fill(4 + size)
            let packet = Data(buffer.dropFirst(4).prefix(size))
            buffer.removeFirst(4 + size)
            return .packet(header[1], packet)
        }

        while buffer.range(of: Self.delimiter) == nil {
            guard buffer.count < 65_536 else { throw RTSPError.response }
            try await fill(buffer.count + 1)
        }
        guard let range = buffer.range(of: Self.delimiter),
              let text = String(data: buffer[..<range.lowerBound], encoding: .utf8) else {
            throw RTSPError.response
        }
        let lines = text.components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ")
        guard statusLine.count >= 2, statusLine[0].hasPrefix("RTSP/"),
              let status = Int(statusLine[1]) else { throw RTSPError.response }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased()] =
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        guard (0...262_144).contains(length) else { throw RTSPError.response }
        let headerSize = buffer.distance(from: buffer.startIndex, to: range.upperBound)
        try await fill(headerSize + length)
        let body = Data(buffer.dropFirst(headerSize).prefix(length))
        buffer.removeFirst(headerSize + length)
        return .response(RTSPResponse(status: status, headers: headers, body: body))
    }

    private mutating func fill(_ minimum: Int) async throws {
        let connection = self.connection
        while buffer.count < minimum {
            try Task.checkCancellation()
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { content, _, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else if let content, !content.isEmpty { continuation.resume(returning: content) }
                    else { continuation.resume(throwing: CameraError.disconnected) }
                }
            }
            buffer.append(data)
        }
    }
}

private struct SDPVideo {
    let payloadType: UInt8
    let control: String
    let sps: Data?
    let pps: Data?

    init(_ data: Data) throws {
        let description = String(decoding: data, as: UTF8.self)
        var sections: [[String]] = []
        for line in description.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix("m=") { sections.append([line]) }
            else if !sections.isEmpty { sections[sections.count - 1].append(line) }
        }
        for section in sections where section[0].hasPrefix("m=video ") {
            let payloads = section[0].split(separator: " ").dropFirst(3).compactMap { UInt8($0) }
            for payload in payloads {
                guard section.contains(where: { $0.uppercased().hasPrefix("A=RTPMAP:\(payload) H264/") }),
                      let line = section.first(where: { $0.hasPrefix("a=control:") }) else { continue }
                let control = String(line.dropFirst("a=control:".count))
                guard !control.isEmpty, control != "*" else { continue }
                payloadType = payload
                self.control = control
                let fmt = section.first { $0.hasPrefix("a=fmtp:\(payload) ") }
                let sets = fmt?.components(separatedBy: "sprop-parameter-sets=").dropFirst().first?
                    .split(separator: ";").first?.split(separator: ",") ?? []
                sps = sets.first.flatMap { Data(base64Encoded: String($0)) }
                pps = sets.dropFirst().first.flatMap { Data(base64Encoded: String($0)) }
                return
            }
        }
        throw RTSPError.unsupportedVideo
    }
}

private struct H264Depacketizer {
    let payloadType: UInt8
    var sps: Data?
    var pps: Data?
    private var units: [Data] = []
    private var fragment: Data?
    private var lastSequence: UInt16?
    private var timestamp: UInt32?
    private var size = 0
    private var damaged = false

    init(payloadType: UInt8, sps: Data?, pps: Data?) {
        self.payloadType = payloadType
        self.sps = sps
        self.pps = pps
    }

    mutating func ingest(_ packet: Data) -> H264Picture? {
        guard packet.count >= 12 else { return nil }
        let head = Array(packet.prefix(12))
        guard head[0] >> 6 == 2, head[1] & 0x7f == payloadType else { return nil }
        let sequence = UInt16(head[2]) << 8 | UInt16(head[3])
        let time = head[4...7].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        if timestamp != time { reset(); timestamp = time }
        if let previous = lastSequence, sequence != previous &+ 1 {
            damaged = true
            fragment = nil
        }
        lastSequence = sequence

        var offset = 12 + Int(head[0] & 0x0f) * 4
        if head[0] & 0x10 != 0 {
            let extensionHeader = Array(packet.dropFirst(offset).prefix(4))
            guard extensionHeader.count == 4 else { return nil }
            offset += 4 + (Int(extensionHeader[2]) * 256 + Int(extensionHeader[3])) * 4
        }
        let padding = head[0] & 0x20 != 0 ? Int(packet.last ?? 0) : 0
        guard offset < packet.count - padding else { return nil }
        let payload = Data(packet.dropFirst(offset).dropLast(padding))
        appendPayload(payload)

        guard head[1] & 0x80 != 0 else { return nil }
        defer { reset() }
        guard !damaged, fragment == nil, let sps, let pps,
              units.contains(where: { let type = ($0.first ?? 0) & 31; return (1...5).contains(type) })
        else { return nil }
        return H264Picture(nals: units, sps: sps, pps: pps)
    }

    private mutating func appendPayload(_ data: Data) {
        guard let first = data.first else { return }
        switch first & 31 {
        case 1...23:
            add(data)
        case 24:
            let bytes = Array(data)
            var cursor = 1
            while cursor + 2 <= bytes.count {
                let count = Int(bytes[cursor]) * 256 + Int(bytes[cursor + 1])
                cursor += 2
                guard count > 0, cursor + count <= bytes.count else { damaged = true; return }
                add(Data(bytes[cursor..<cursor + count]))
                cursor += count
            }
            if cursor != bytes.count { damaged = true }
        case 28:
            let start = Array(data.prefix(2))
            guard start.count == 2 else { damaged = true; return }
            if start[1] & 0x80 != 0 {
                fragment = Data([(start[0] & 0xe0) | (start[1] & 0x1f)])
            }
            guard let count = fragment?.count, count + data.count <= 4_194_304 else {
                damaged = true
                fragment = nil
                return
            }
            fragment?.append(contentsOf: data.dropFirst(2))
            if start[1] & 0x40 != 0, let unit = fragment {
                fragment = nil
                add(unit)
            }
        default:
            damaged = true
        }
    }

    private mutating func add(_ unit: Data) {
        switch (unit.first ?? 0) & 31 {
        case 7: sps = unit
        case 8: pps = unit
        default:
            size += unit.count
            if size <= 4_194_304 { units.append(unit) }
            else { damaged = true }
        }
    }

    private mutating func reset() {
        units.removeAll(keepingCapacity: true)
        fragment = nil
        size = 0
        damaged = false
    }
}

@MainActor
final class H264CameraDisplay: ObservableObject {
    let layer = AVSampleBufferDisplayLayer()
    private var previousSPS: Data?
    private var previousPPS: Data?
    private var format: CMVideoFormatDescription?
    private var needsKeyFrame = true

    func display(_ picture: H264Picture) {
        if previousSPS != picture.sps || previousPPS != picture.pps {
            format = nil
            format = Self.formatDescription(picture)
            guard format != nil else { return }
            previousSPS = picture.sps
            previousPPS = picture.pps
            layer.sampleBufferRenderer.flush()
            needsKeyFrame = true
        }
        guard let format else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            needsKeyFrame = true
        }
        guard renderer.isReadyForMoreMediaData else {
            needsKeyFrame = true
            return
        }
        guard !needsKeyFrame || picture.isKeyFrame else { return }

        guard let sample = Self.sampleBuffer(picture, format: format) else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           let value = CFArrayGetValueAtIndex(attachments, 0) {
            let dictionary = unsafeBitCast(value, to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        renderer.enqueue(sample)
        needsKeyFrame = false
    }

    nonisolated private static func formatDescription(_ picture: H264Picture) -> CMVideoFormatDescription? {
        var description: CMVideoFormatDescription?
        let status = picture.sps.withUnsafeBytes { sps in
            picture.pps.withUnsafeBytes { pps in
                guard let spsPointer = sps.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPointer = pps.bindMemory(to: UInt8.self).baseAddress else { return OSStatus(-1) }
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: [spsPointer, ppsPointer],
                    parameterSetSizes: [sps.count, pps.count],
                    nalUnitHeaderLength: 4, formatDescriptionOut: &description
                )
            }
        }
        return status == noErr ? description : nil
    }

    nonisolated private static func sampleBuffer(_ picture: H264Picture, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var bytes = Data()
        for nal in picture.nals {
            var size = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
            bytes.append(nal)
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes.count,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes.count, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = bytes.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                          offsetIntoDestination: 0, dataLength: $0.count)
        }
        guard copied == noErr else { return nil }

        var sample: CMSampleBuffer?
        var size = bytes.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }
        return sample
    }

    nonisolated static func stillImage(_ picture: H264Picture) -> UIImage? {
        guard picture.isKeyFrame, let format = formatDescription(picture),
              let sample = sampleBuffer(picture, format: format) else { return nil }
        var decoder: VTDecompressionSession?
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        guard VTDecompressionSessionCreate(allocator: kCFAllocatorDefault,
                                           formatDescription: format, decoderSpecification: nil,
                                           imageBufferAttributes: attributes, outputCallback: nil,
                                           decompressionSessionOut: &decoder) == noErr,
              let decoder else { return nil }
        defer { VTDecompressionSessionInvalidate(decoder) }
        let output = OSAllocatedUnfairLock<CGImage?>(initialState: nil)
        let result = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [],
                                                     infoFlagsOut: nil) { status, _, buffer, _, _ in
            guard status == noErr, let buffer else { return }
            let image = CIImage(cvPixelBuffer: buffer)
            guard image.extent.width > 0 else { return }
            let scale = min(1, 960 / image.extent.width)
            let resized = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let snapshot = CIContext().createCGImage(resized, from: resized.extent)
            output.withLock { $0 = snapshot }
        }
        guard result == noErr, VTDecompressionSessionWaitForAsynchronousFrames(decoder) == noErr else { return nil }
        return output.withLock { $0 }.map { UIImage(cgImage: $0) }
    }

}

struct H264CameraView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.backgroundColor = .black
        surface.video = layer
        layer.videoGravity = .resizeAspect
        surface.layer.addSublayer(layer)
        return surface
    }

    func updateUIView(_ uiView: Surface, context: Context) {}

    final class Surface: UIView {
        var video: AVSampleBufferDisplayLayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            video?.frame = bounds
        }
    }
}
