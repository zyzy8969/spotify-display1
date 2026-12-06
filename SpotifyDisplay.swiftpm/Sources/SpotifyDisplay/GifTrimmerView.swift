import SwiftUI
import AVFoundation
import UIKit

/// "Make a GIF from a video": the app's own trimmer (replaces iOS's yellow-handled editor, 2026-12-05).
/// A square preview loops the part picked, stretched to a square like the keychain shows it; a filmstrip
/// with a white bracket window picks the part (at most `AnimationPrep.videoMaxSeconds`). "Make GIF" hands
/// the range back; the page reads the frames and passes `progress` in, shown under the filmstrip.
@MainActor
struct GifTrimmerView: View {
    @Environment(\.uiScale) private var ui
    let url: URL
    /// 0...1 while the GIF is being made; nil before.
    let progress: Double?
    let error: String?
    let onCancel: () -> Void
    let onMake: (_ start: Double, _ length: Double) -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var playback = TrimPlayback()

    @State private var duration: Double?
    @State private var loadFailed = false
    @State private var start: Double = 0
    @State private var length: Double = 0
    @State private var thumbs: [UIImage] = []
    /// The window as it was when the current drag began.
    @State private var dragOrigin: (start: Double, length: Double)?

    private let stripHeight: CGFloat = 56
    private static let thumbCount = 10

    private var maxLength: Double { AnimationPrep.videoMaxSeconds }
    private var minLength: Double { min(0.5, duration ?? 0.5) }
    private var making: Bool { progress != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    preview
                    if let duration {
                        filmstrip(duration: duration)
                        readout
                    } else if loadFailed {
                        Text("Could not read that video.")
                            .themeText(.footnote)
                            .foregroundStyle(theme.destructive)
                    }
                    if let progress { makingSection(progress) }
                    if let error {
                        Text(error)
                            .themeText(.footnote)
                            .foregroundStyle(theme.destructive)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
        .padding(.horizontal, theme.margin + 4)
        .background(theme.background.ignoresSafeArea())
        .interactiveDismissDisabled(making)
        .task { await load() }
        .onDisappear { playback.stop() }
        .onChange(of: making) { isMaking in
            if isMaking { playback.player.pause() }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Button(action: onCancel) {
                Text("Cancel")
                    .themeText(.row)
                    .foregroundStyle(theme.ink)
                    .frame(minHeight: 44 * ui)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(making ? "Stops making the GIF" : "Closes the trimmer without making a GIF")
            Spacer(minLength: 0)
            Button {
                guard duration != nil else { return }
                onMake(start, length)
            } label: {
                Text("Make GIF")
                    .themeText(.button)
                    .foregroundStyle(canMake ? theme.ink : theme.inkFaint)
                    .frame(minHeight: 44 * ui)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canMake)
            .accessibilityHint("Makes a GIF of the part picked and shows it on the display")
        }
        .padding(.top, 12)
    }

    private var canMake: Bool { duration != nil && !making && length > 0 }

    // MARK: Preview

    private var preview: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    theme.artSurface
                    if duration != nil {
                        TrimPlayerLayerView(player: playback.player)
                            .allowsHitTesting(false)
                    } else if !loadFailed {
                        ProgressView()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.artCornerRadius))
            .accessibilityElement()
            .accessibilityLabel("Preview of the part picked, as the display will show it")
    }

    // MARK: Filmstrip

    private func filmstrip(duration: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let x0 = CGFloat(start / duration) * w
            let ww = max(CGFloat(length / duration) * w, 12)
            ZStack(alignment: .topLeading) {
                // Frames across the whole video.
                HStack(spacing: 0) {
                    ForEach(0..<Self.thumbCount, id: \.self) { i in
                        Group {
                            if i < thumbs.count {
                                Image(uiImage: thumbs[i]).resizable()
                            } else {
                                theme.artSurface
                            }
                        }
                        .frame(width: w / CGFloat(Self.thumbCount), height: stripHeight)
                        .clipped()
                    }
                }
                // Outside the window: dimmed.
                Rectangle().fill(Color.black.opacity(0.55))
                    .frame(width: max(0, x0), height: stripHeight)
                Rectangle().fill(Color.black.opacity(0.55))
                    .frame(width: max(0, w - x0 - ww), height: stripHeight)
                    .offset(x: x0 + ww)
                // The window: drag it to move the part, drag a bracket to change its length.
                selectionWindow(width: ww)
                    .offset(x: x0)
                    .gesture(moveGesture(duration: duration, width: w))
                handle(leading: true)
                    .offset(x: x0 - 14)
                    .gesture(edgeGesture(leading: true, duration: duration, width: w))
                handle(leading: false)
                    .offset(x: x0 + ww - 14)
                    .gesture(edgeGesture(leading: false, duration: duration, width: w))
            }
            .frame(width: w, height: stripHeight, alignment: .topLeading)
            .allowsHitTesting(!making)
        }
        .frame(height: stripHeight)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .accessibilityElement()
        .accessibilityLabel("Part of the video")
        .accessibilityValue("From \(seconds(start)) seconds, \(seconds(length)) seconds long, of \(seconds(duration))")
        .accessibilityHint("Swipe up or down to move it")
        .accessibilityAdjustableAction { direction in
            let step = 0.5
            switch direction {
            case .increment: start = min(duration - length, start + step)
            case .decrement: start = max(0, start - step)
            @unknown default: break
            }
            playback.loop(url: url, start: start, length: length)
        }
    }

    /// White square brackets: thin top and bottom, thick sides.
    private func selectionWindow(width: CGFloat) -> some View {
        ZStack {
            Rectangle().stroke(Color.white, lineWidth: 2)
            HStack(spacing: 0) {
                Rectangle().fill(Color.white).frame(width: 5 * ui)
                Spacer(minLength: 0)
                Rectangle().fill(Color.white).frame(width: 5 * ui)
            }
        }
        .frame(width: width, height: stripHeight)
        .contentShape(Rectangle())
    }

    /// An invisible 28 pt touch area over a bracket.
    private func handle(leading: Bool) -> some View {
        Color.clear
            .frame(width: 28 * ui, height: stripHeight)
            .contentShape(Rectangle())
    }

    private func moveGesture(duration: Double, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let origin = beginDrag()
                let delta = Double(value.translation.width / width) * duration
                start = clamp(origin.start + delta, 0, max(0, duration - origin.length))
                playback.scrub(to: start)
            }
            .onEnded { _ in endDrag() }
    }

    private func edgeGesture(leading: Bool, duration: Double, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let origin = beginDrag()
                let delta = Double(value.translation.width / width) * duration
                let end = origin.start + origin.length
                if leading {
                    let newStart = clamp(origin.start + delta, max(0, end - maxLength), max(0, end - minLength))
                    start = newStart
                    length = end - newStart
                    playback.scrub(to: start)
                } else {
                    let newEnd = clamp(end + delta, origin.start + minLength, min(duration, origin.start + maxLength))
                    length = newEnd - origin.start
                    playback.scrub(to: newEnd)
                }
            }
            .onEnded { _ in endDrag() }
    }

    private func beginDrag() -> (start: Double, length: Double) {
        if let dragOrigin { return dragOrigin }
        let origin = (start: start, length: length)
        dragOrigin = origin
        playback.player.pause()
        return origin
    }

    private func endDrag() {
        dragOrigin = nil
        playback.loop(url: url, start: start, length: length)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(v, lo), max(lo, hi))
    }

    // MARK: Readout and progress

    private var readout: some View {
        let frames = AnimationPrep.videoFrameCount(seconds: length)
        let fps = length > 0 ? Double(frames) / length : AnimationPrep.videoFPS
        let fpsText = abs(fps - fps.rounded()) < 0.05
            ? String(format: "%.0f", fps)
            : String(format: "%.1f", fps)
        return HStack {
            Text("\(seconds(length)) s of \(Int(maxLength)) s max")
                .foregroundStyle(theme.ink)
            Spacer(minLength: 8)
            Text("\(frames) frames \u{00B7} \(fpsText) fps")
                .foregroundStyle(theme.inkSoft)
        }
        .themeText(.eyebrow)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    private func makingSection(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Making GIF")
                .themeText(.eyebrow)
                .foregroundStyle(theme.inkFaint)
                .accessibilityAddTraits(.isHeader)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(theme.rule)
                    Rectangle().fill(theme.ink)
                        .frame(width: geo.size.width * CGFloat(min(max(progress, 0), 1)))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)
                }
            }
            .frame(height: 2)
            .accessibilityHidden(true)
            Text("Reading frames\u{2026} \(Int((progress * 100).rounded()))%")
                .themeText(.footnote)
                .foregroundStyle(theme.inkSoft)
                .monospacedDigit()
        }
        .padding(.top, 8)
        .transition(.opacity)
    }

    private func seconds(_ s: Double) -> String { String(format: "%.1f", s) }

    // MARK: Loading

    private func load() async {
        guard duration == nil, !loadFailed else { return }
        guard let d = await AnimationPrep.videoDuration(url: url) else {
            loadFailed = true
            return
        }
        start = 0
        length = min(d, maxLength)
        duration = d
        playback.loop(url: url, start: start, length: length)
        thumbs = await Self.filmstripImages(url: url, duration: d, count: Self.thumbCount)
    }

    /// Small frames spread over the whole video, stretched to squares like the keychain shows them.
    nonisolated static func filmstripImages(url: URL, duration: Double, count: Int) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        let tolerance = CMTime(seconds: duration / Double(count) / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var images: [UIImage] = []
        for i in 0..<count {
            if Task.isCancelled { break }
            let t = CMTime(seconds: (Double(i) + 0.5) * duration / Double(count), preferredTimescale: 600)
            if let result = try? await generator.image(at: t) {
                images.append(UIImage(cgImage: result.image))
            } else if let last = images.last {
                images.append(last)
            }
        }
        return images
    }
}

/// Loops the part picked, muted. Scrubbing pauses it on the frame under the bracket being dragged.
@MainActor
final class TrimPlayback: ObservableObject {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init() {
        player.isMuted = true
    }

    func loop(url: URL, start: Double, length: Double) {
        looper?.disableLooping()
        player.removeAllItems()
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                duration: CMTime(seconds: max(0.1, length), preferredTimescale: 600))
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url), timeRange: range)
        player.play()
    }

    func scrub(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}

/// An `AVPlayerLayer` stretched to fill its square (the keychain stretches every GIF to a square).
struct TrimPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isUserInteractionEnabled = false
        view.playerLayer.videoGravity = .resize
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
