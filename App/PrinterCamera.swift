import AVFoundation
import Foundation
import Network
import Security
import SwiftUI
import UIKit

enum BambuTLS {
    static let certificates: [SecCertificate] = {
        guard let url = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem"),
              let pem = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return certificates(in: pem)
    }()

    static func certificates(in pem: String) -> [SecCertificate] {
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        let blocks = pem.components(separatedBy: begin).dropFirst()
        return blocks.compactMap { block in
            guard let boundary = block.range(of: end) else { return nil }
            let base64 = block[..<boundary.lowerBound].filter { !$0.isWhitespace }
            guard let data = Data(base64Encoded: base64) else { return nil }
            return SecCertificateCreateWithData(nil, data as CFData)
        }
    }

    static func certificateChain(_ trust: SecTrust) -> [Data] {
        let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
        return chain.map { SecCertificateCopyData($0) as Data }
    }

    static func verify(_ chain: [Data], serial: String, intermediates: [Data] = []) -> Bool {
        guard let ca = Bundle.main.url(forResource: "BambuPrinterCA", withExtension: "pem"),
              !chain.isEmpty else { return false }
        let missing = intermediates.filter { !chain.contains($0) }
        return FTPSBridge.verifyPrinter(chain: chain + missing, serial: serial, ca: ca)
    }

    static func parameters(endpoint: PrinterLANEndpoint, queue: DispatchQueue) throws -> NWParameters {
        guard !certificates.isEmpty, FTPSBridge.isAvailable else { throw CameraError.missingCertificate }
        let tls = NWProtocolTLS.Options()
        let settings = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(settings, endpoint.serial)
        sec_protocol_options_set_min_tls_protocol_version(settings, .TLSv12)
        sec_protocol_options_set_verify_block(settings, { _, wrappedTrust, complete in
            let trust = sec_trust_copy_ref(wrappedTrust).takeRetainedValue()
            complete(verify(certificateChain(trust), serial: endpoint.serial,
                            intermediates: endpoint.intermediates))
        }, queue)
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }
}

struct PrinterLANEndpoint: Sendable {
    let host: String
    let serial: String
    let code: String
    let intermediates: [Data]
}

enum CameraError: LocalizedError {
    case missingCertificate, invalidAccessCode, invalidFrame, disconnected, timeout

    var errorDescription: String? {
        switch self {
        case .missingCertificate: L("De Bambu-certificaten konden niet worden geladen.")
        case .invalidAccessCode: L("Deze toegangscode is ongeldig voor de camera.")
        case .invalidFrame: L("De printer stuurt geen herkenbare JPEG-camerabeelden.")
        case .disconnected: L("De camera heeft de verbinding gesloten.")
        case .timeout: L("De camera gaf geen livebeeld binnen 15 seconden.")
        }
    }
}

struct BambuJPEGCamera {
    static func frames(from endpoint: PrinterLANEndpoint, snapshotOnly: Bool = false) throws -> AsyncThrowingStream<Data, Error> {
        let code = Data(endpoint.code.utf8)
        guard (1...32).contains(code.count), code.allSatisfy({ (0x21...0x7e).contains($0) }) else {
            throw CameraError.invalidAccessCode
        }

        let queue = DispatchQueue(label: "PrintLAN.camera")
        let parameters = try BambuTLS.parameters(endpoint: endpoint, queue: queue)
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: 6000, using: parameters)
        var authentication = Data([0x40, 0, 0, 0, 0x00, 0x30, 0, 0] + Array(repeating: 0, count: 8))
        authentication.append(contentsOf: "bblp".utf8)
        authentication.append(Data(repeating: 0, count: 28))
        authentication.append(code)
        authentication.append(Data(repeating: 0, count: 32 - code.count))

        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            connection.stateUpdateHandler = { state in
                if case .failed(let error) = state { continuation.finish(throwing: error) }
            }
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
                    try await send(authentication, on: connection)
                    while !Task.isCancelled {
                        let header = try await receive(16, from: connection)
                        let size = header.prefix(4).enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
                        guard (4...8_388_608).contains(size) else { throw CameraError.invalidFrame }
                        let jpeg = try await receive(size, from: connection)
                        guard jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2).elementsEqual([0xff, 0xd9]) else {
                            throw CameraError.invalidFrame
                        }
                        timeout.schedule(deadline: .now() + .seconds(15))
                        continuation.yield(jpeg)
                        if snapshotOnly { break }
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

    private static func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    private static func receive(_ size: Int, from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: size, maximumLength: size) { content, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else if let content, content.count == size { continuation.resume(returning: content) }
                else { continuation.resume(throwing: CameraError.disconnected) }
            }
        }
    }
}

struct ExternalCameraStream: Codable {
    let url: URL
    let username: String
    let password: String

    init?(_ address: String, username: String = "", password: String = "") {
        guard var components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
              ["rtsp", "rtsps", "http", "https"].contains(scheme),
              components.port.map({ (1...65535).contains($0) }) ?? true
        else { return nil }

        // Preserve credentials from URLs saved by earlier versions.
        self.username = username.isEmpty ? components.user ?? "" : username
        self.password = username.isEmpty && password.isEmpty ? components.password ?? "" : password
        components.user = nil
        components.password = nil
        guard let url = components.url else { return nil }
        self.url = url
    }

    init?(storedValue: String) {
        if let saved = try? JSONDecoder().decode(Self.self, from: Data(storedValue.utf8)) {
            self = saved
        } else {
            self.init(storedValue)
        }
    }

    var usesHTTP: Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }
}

private final class StreamAuthentication: NSObject, AVAssetResourceLoaderDelegate {
    private let stream: ExternalCameraStream

    init(stream: ExternalCameraStream) {
        self.stream = stream
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForResponseTo challenge: URLAuthenticationChallenge) -> Bool {
        let space = challenge.protectionSpace
        let scheme = stream.url.scheme?.lowercased()
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest]
            .contains(space.authenticationMethod),
              !space.isProxy(),
              space.host.lowercased() == stream.url.host?.lowercased(),
              space.protocol?.lowercased() == scheme,
              space.port == (stream.url.port ?? (scheme == "https" ? 443 : 80)),
              let sender = challenge.sender
        else { return false }

        if challenge.previousFailureCount == 0 {
            sender.use(URLCredential(user: stream.username, password: stream.password, persistence: .none),
                       for: challenge)
        } else {
            sender.cancel(challenge)
        }
        return true
    }
}

struct PrinterCameraView: View {
    let endpoint: PrinterLANEndpoint
    let useJPEG: Bool
    var stream: ExternalCameraStream?
    @State private var player: AVPlayer?
    @StateObject private var display = H264CameraDisplay()
    @State private var hasVideo = false
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var attempt = 0

    @State private var fullscreen = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if fullscreen { Color.black } else { feed }
            if hasVideo || image != nil {
                Button(L("Volledig scherm"), systemImage: "arrow.up.left.and.arrow.down.right") {
                    fullscreen = true
                }
                .labelStyle(.iconOnly)
                .font(.headline)
                .foregroundStyle(.white)
                .buttonStyle(.plain)
                .frame(width: 44, height: 44)
                .printLANGlassSurface(in: Circle(), interactive: true,
                                          tint: .black.opacity(0.28), fallback: .black.opacity(0.65))
                    .environment(\.colorScheme, .dark)
                .padding(8)
            }
        }
        .fullScreenCover(isPresented: $fullscreen) {
            FullscreenPrinterVideo {
                feed
            } close: {
                fullscreen = false
            }
        }
        .task(id: attempt) {
            failure = nil
            image = nil
            hasVideo = false
            do {
                if let stream {
                    if stream.usesHTTP {
                        try await playHTTPStream(stream)
                    } else {
                        try await showPictures(BambuRTSPCamera.pictures(from: stream))
                    }
                } else if useJPEG {
                    for try await data in try BambuJPEGCamera.frames(from: endpoint) {
                        if let frame = UIImage(data: data) { image = frame }
                    }
                } else {
                    try await showPictures(BambuRTSPCamera.pictures(from: endpoint))
                }
            } catch {
                if !Task.isCancelled {
                    failure = stream == nil ? L(error.localizedDescription) : L("Kan de camerastream niet afspelen.")
                }
            }
        }
    }

    private func showPictures(_ pictures: AsyncThrowingStream<H264Picture, Error>) async throws {
        for try await picture in pictures {
            display.display(picture)
            hasVideo = true
        }
        try Task.checkCancellation()
        throw CameraError.disconnected
    }

    private func playHTTPStream(_ stream: ExternalCameraStream) async throws {
        let asset = AVURLAsset(url: stream.url)
        let authentication = stream.username.isEmpty ? nil : StreamAuthentication(stream: stream)
        if let authentication {
            asset.resourceLoader.setDelegate(authentication, queue: .main)
        }
        let item = AVPlayerItem(asset: asset)
        let playback = AVPlayer(playerItem: item)
        playback.isMuted = true
        player = playback
        playback.play()
        defer {
            playback.pause()
            playback.replaceCurrentItem(with: nil)
            withExtendedLifetime(authentication) {}
            if player === playback { player = nil }
        }

        let clock = ContinuousClock()
        var deadline = clock.now + .seconds(15)
        var previousTime = playback.currentTime()
        while true {
            try Task.checkCancellation()
            if item.status == .failed { throw CameraError.invalidFrame }
            let time = playback.currentTime()
            if item.status == .readyToPlay, time.isNumeric, time != previousTime {
                previousTime = time
                hasVideo = true
                deadline = clock.now + .seconds(15)
            }
            if clock.now >= deadline { throw CameraError.timeout }
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    private var feed: some View {
        ZStack {
            Color.black
            if let failure {
                VStack(spacing: 8) {
                    Image(systemName: "video.slash")
                    Text(failure).font(.footnote).multilineTextAlignment(.center)
                    Button(L("Probeer opnieuw"), systemImage: "arrow.clockwise") { attempt += 1 }
                        .buttonStyle(.borderless)
                }
                .padding()
            } else if let player, hasVideo {
                StreamPlayerView(player: player)
                    .accessibilityLabel(L("Livebeeld van de printer"))
            } else if hasVideo {
                H264CameraView(layer: display.layer)
                    .accessibilityLabel(L("Livebeeld van de printer"))
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(L("Livebeeld van de printer"))
            } else {
                ProgressView(L("Livebeeld laden…"))
            }
        }
        .environment(\.colorScheme, .dark)
    }

}


private struct StreamPlayerView: UIViewRepresentable {
    let player: AVPlayer

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        let layer = view.layer as? AVPlayerLayer
        layer?.player = player
        layer?.videoGravity = .resizeAspect
    }
}

private struct FullscreenPrinterVideo<Feed: View>: View {
    @ViewBuilder let feed: () -> Feed
    let close: () -> Void
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var translation: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            let zoom = boundedScale(scale * magnification)
            let proposed = CGSize(width: offset.width + translation.width, height: offset.height + translation.height)
            Color.black
                .overlay {
                    feed()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(zoom)
                        .offset(boundedOffset(proposed, scale: zoom, in: proxy.size))
                }
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .updating($magnification) { value, state, _ in state = value.magnification }
                        .onEnded { value in
                            scale = boundedScale(scale * value.magnification)
                            offset = boundedOffset(offset, scale: scale, in: proxy.size)
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .updating($translation) { value, state, _ in
                            if scale > 1 { state = value.translation }
                        }
                        .onEnded { value in
                            guard scale > 1 else { return }
                            let proposed = CGSize(width: offset.width + value.translation.width,
                                                  height: offset.height + value.translation.height)
                            offset = boundedOffset(proposed, scale: scale, in: proxy.size)
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        scale = scale > 1 ? 1 : 2
                        offset = .zero
                    }
                }
                .accessibilityAction(named: Text(L("Zoom herstellen"))) {
                    scale = 1
                    offset = .zero
                }
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .printLANGlassSurface(in: Circle(), interactive: true,
                                          tint: .black.opacity(0.28), fallback: .black.opacity(0.65))
                    .environment(\.colorScheme, .dark)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Sluit volledig scherm"))
            .padding(12)
        }
    }

    private func boundedScale(_ value: CGFloat) -> CGFloat { min(5, max(1, value)) }

    private func boundedOffset(_ value: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let x = size.width * (scale - 1) / 2
        let y = size.height * (scale - 1) / 2
        return CGSize(width: min(x, max(-x, value.width)), height: min(y, max(-y, value.height)))
    }
}
