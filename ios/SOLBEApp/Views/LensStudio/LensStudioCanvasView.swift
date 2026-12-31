import OpticalBokehKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Interactive Tap-to-Focus Canvas

internal struct LensStudioCanvasView: View {
    @Bindable var studioVM: LensStudioViewModel

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var isHoldingOriginal: Bool = false
    @State private var reticlePulse: Bool = false
    @State private var isDraggingFocus: Bool = false
    @State private var isPanningCanvas: Bool = false
    @State private var isPinching: Bool = false
    @State private var dragStartFocusUV: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @State private var localDragFocusUV: CGPoint?
    @GestureState private var isCanvasLongPressing: Bool = false
    /// When the last canvas hold ended: the tap that ends a hold must not move the focus.
    @State private var lastHoldEnded: Date = .distantPast

    /// Eye button held, or press-and-hold anywhere on the canvas (as on the main editor canvas).
    private var isShowingOriginal: Bool {
        isHoldingOriginal || (isCanvasLongPressing && !isDraggingFocus && !isPinching && !isPanningCanvas)
    }

    private var activeImage: UIImage {
        if isShowingOriginal {
            return studioVM.originalImage
        }
        if studioVM.showDepthOverlay, let depthImg = studioVM.depthOverlayImage {
            return depthImg
        }
        return studioVM.renderedImage ?? studioVM.originalImage
    }

    var body: some View {
        GeometryReader { geo in
            let fittedRect = Self.fittedImageRect(
                imageSize: studioVM.originalImage.size,
                in: geo.size
            )

            ZStack {
                DarkroomTheme.background

                Image(uiImage: activeImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .scaleEffect(scale)
                    .offset(offset)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(zoomPanOrFocusDragGesture(in: geo.size, fittedRect: fittedRect))
                    .simultaneousGesture(canvasHoldOriginalGesture)
                    .simultaneousGesture(
                        SpatialTapGesture(count: 1)
                            .onEnded { value in
                                guard studioVM.draft.isActive, !studioVM.isPreparingDepth, !isDraggingFocus,
                                      !isCanvasLongPressing, Date().timeIntervalSince(lastHoldEnded) > 0.35 else { return }
                                if let uv = Self.screenPointToNormalizedUV(
                                    point: value.location,
                                    containerSize: geo.size,
                                    fittedRect: fittedRect,
                                    scale: scale,
                                    offset: offset
                                ) {
                                    DarkroomHaptics.tick()
                                    studioVM.setFocusPoint(uv)
                                    triggerReticlePulse()
                                }
                            }
                    )
                    .simultaneousGesture(
                        TapGesture(count: 2)
                            .onEnded {
                                if scale > 1.02 {
                                    resetZoomAndPan()
                                }
                            }
                    )

                // Focus Reticle Overlay
                if studioVM.draft.isActive && !isShowingOriginal && !studioVM.isPreparingDepth {
                    let pt = Self.normalizedUVToScreenPoint(
                        uv: localDragFocusUV ?? studioVM.draft.focusPoint,
                        containerSize: geo.size,
                        fittedRect: fittedRect,
                        scale: scale,
                        offset: offset
                    )
                    focusReticle
                        .position(pt)
                        .allowsHitTesting(false)
                }

                // HUD Overlays
                VStack {
                    HStack(alignment: .top) {
                        if isShowingOriginal {
                            DarkroomBadge(text: "Original", color: DarkroomTheme.accent)
                                .padding(10)
                        } else if let stage = studioVM.depthStage {
                            DarkroomStatusPill(text: stage == .preparing
                                ? "Preview · \(studioVM.previewModel) · Preparing input…"
                                : "Preview · \(studioVM.previewModel) · Estimating depth…")
                                .padding(10)
                        } else if studioVM.showDepthOverlay && studioVM.depthOverlayImage != nil {
                            DarkroomBadge(text: "Depth Map", color: DarkroomTheme.rawBlue)
                                .padding(10)
                        } else if studioVM.isRendering {
                            DarkroomStatusPill(text: "Preview · Rendering bokeh…")
                                .padding(10)
                        } else if let timing = studioVM.timingLabel, studioVM.draft.isActive {
                            DarkroomTimingPill(text: timing, isRendering: studioVM.isRendering)
                                .padding(10)
                        }
                        Spacer()
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        holdOriginalButton
                        depthOverlayButton
                        Spacer()
                        if scale > 1.02 {
                            Button {
                                resetZoomAndPan()
                            } label: {
                                Text(String(format: "%.1fx", scale))
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    .foregroundStyle(DarkroomTheme.textPrimary)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var focusReticle: some View {
        let boxSize: CGFloat = (reticlePulse || isDraggingFocus) ? 42 : 34
        return ZStack {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(DarkroomTheme.accent, lineWidth: isDraggingFocus ? 1.7 : 1.4)
                .frame(width: boxSize, height: boxSize)
                .shadow(color: .black.opacity(0.65), radius: 2)

            if isDraggingFocus {
                // Fine precision crosshair hairlines while relative-dragging
                Rectangle()
                    .fill(DarkroomTheme.accent.opacity(0.75))
                    .frame(width: 14, height: 0.75)
                Rectangle()
                    .fill(DarkroomTheme.accent.opacity(0.75))
                    .frame(width: 0.75, height: 14)

                if let dist = studioVM.resolvedFocusMeters {
                    Text(String(format: "%.2f m", dist))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(DarkroomTheme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(DarkroomTheme.accent.opacity(0.7), lineWidth: 0.5)
                        )
                        .offset(y: -32)
                }
            } else {
                Circle()
                    .fill(DarkroomTheme.accent)
                    .frame(width: 4, height: 4)
            }
        }
        .animation(.spring(response: 0.20, dampingFraction: 0.72), value: reticlePulse)
        .animation(.easeOut(duration: 0.14), value: isDraggingFocus)
    }

    /// Press-and-hold on the canvas shows the original image; taps, focus drags, pans and pinches do not.
    private var canvasHoldOriginalGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.22, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isCanvasLongPressing) { value, state, _ in
                switch value {
                case .second(true, _):
                    state = true
                default:
                    state = false
                }
            }
            .onEnded { _ in
                lastHoldEnded = Date()
            }
    }

    private func triggerReticlePulse() {
        reticlePulse = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            reticlePulse = false
        }
    }

    private var holdOriginalButton: some View {
        Image(systemName: isHoldingOriginal ? "eye.fill" : "eye")
            .font(.system(size: 11, weight: .medium))
            .frame(width: 28, height: 26)
            .background(
                isHoldingOriginal ? DarkroomTheme.accent : Color.black.opacity(0.62),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
            .foregroundStyle(isHoldingOriginal ? Color.black : DarkroomTheme.textPrimary)
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(
                        isHoldingOriginal ? DarkroomTheme.accent : Color.white.opacity(0.16),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Rectangle())
            .accessibilityLabel("Hold for Original RAW")
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !isHoldingOriginal { isHoldingOriginal = true }
                    }
                    .onEnded { _ in
                        isHoldingOriginal = false
                    }
            )
    }

    private var depthOverlayButton: some View {
        Button {
            DarkroomHaptics.tick()
            studioVM.toggleDepthOverlay()
        } label: {
            Image(systemName: "square.stack.3d.down.right")
                .font(.system(size: 11, weight: .medium))
                .frame(width: 28, height: 26)
                .background(
                    studioVM.showDepthOverlay ? DarkroomTheme.rawBlue.opacity(0.24) : Color.black.opacity(0.62),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .foregroundStyle(studioVM.showDepthOverlay ? DarkroomTheme.rawBlue : DarkroomTheme.textPrimary)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(
                            studioVM.showDepthOverlay ? DarkroomTheme.rawBlue.opacity(0.65) : Color.white.opacity(0.16),
                            lineWidth: 0.5
                        )
                )
        }
        .buttonStyle(.plain)
        .disabled(!studioVM.hasDepth)
        .opacity(studioVM.hasDepth ? 1 : 0.4)
        .accessibilityLabel("Toggle Depth Map")
    }

    private func resetZoomAndPan() {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
            scale = 1.0
            lastScale = 1.0
            offset = .zero
            lastOffset = .zero
        }
    }

    private func zoomPanOrFocusDragGesture(in size: CGSize, fittedRect: CGRect) -> some Gesture {
        let magnify = MagnifyGesture()
            .onChanged { value in
                isPinching = true
                if isDraggingFocus {
                    isDraggingFocus = false
                }
                scale = min(max(lastScale * value.magnification, 1.0), 6.0)
            }
            .onEnded { _ in
                isPinching = false
                lastScale = scale
                if scale <= 1.01 {
                    resetZoomAndPan()
                }
            }

        let drag = DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard !isPinching else { return }

                if !isDraggingFocus && !isPanningCanvas {
                    let reticlePt = Self.normalizedUVToScreenPoint(
                        uv: studioVM.draft.focusPoint,
                        containerSize: size,
                        fittedRect: fittedRect,
                        scale: scale,
                        offset: offset
                    )
                    let distToReticle = hypot(
                        value.startLocation.x - reticlePt.x,
                        value.startLocation.y - reticlePt.y
                    )
                    let hitRadius: CGFloat = (scale <= 1.02) ? 68.0 : 48.0
                    if studioVM.draft.isActive && !studioVM.isPreparingDepth && distToReticle <= hitRadius {
                        isDraggingFocus = true
                        dragStartFocusUV = localDragFocusUV ?? studioVM.draft.focusPoint
                        DarkroomHaptics.tick()
                    } else if scale > 1.0 {
                        isPanningCanvas = true
                    } else {
                        return
                    }
                }

                if isDraggingFocus {
                    // Relative fine-precision reticle drag (0.65x gain so finger never hides exact crosshair target)
                    let fineGain: CGFloat = 0.65
                    let denomW = max(fittedRect.width * scale, 1.0)
                    let denomH = max(fittedRect.height * scale, 1.0)
                    let du = (value.translation.width * fineGain) / denomW
                    let dv = (value.translation.height * fineGain) / denomH
                    localDragFocusUV = CGPoint(
                        x: min(max(dragStartFocusUV.x + du, 0.01), 0.99),
                        y: min(max(dragStartFocusUV.y + dv, 0.01), 0.99)
                    )
                } else if isPanningCanvas {
                    let maxX = size.width * (scale - 1.0) * 0.5
                    let maxY = size.height * (scale - 1.0) * 0.5
                    offset = CGSize(
                        width: min(max(lastOffset.width + value.translation.width, -maxX), maxX),
                        height: min(max(lastOffset.height + value.translation.height, -maxY), maxY)
                    )
                }
            }
            .onEnded { _ in
                if isDraggingFocus {
                    isDraggingFocus = false
                    let finalUV = localDragFocusUV ?? studioVM.draft.focusPoint
                    localDragFocusUV = nil
                    studioVM.setFocusPoint(finalUV)
                    DarkroomHaptics.tick()
                }
                if isPanningCanvas {
                    lastOffset = offset
                    isPanningCanvas = false
                }
            }

        return SimultaneousGesture(magnify, drag)
    }

    // MARK: - Coordinate Mapping

    private static func fittedImageRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let imgAspect = imageSize.width / imageSize.height
        let boxAspect = containerSize.width / containerSize.height
        let fitSize: CGSize
        if imgAspect > boxAspect {
            fitSize = CGSize(width: containerSize.width, height: containerSize.width / imgAspect)
        } else {
            fitSize = CGSize(width: containerSize.height * imgAspect, height: containerSize.height)
        }
        return CGRect(
            x: (containerSize.width - fitSize.width) * 0.5,
            y: (containerSize.height - fitSize.height) * 0.5,
            width: fitSize.width,
            height: fitSize.height
        )
    }

    private static func screenPointToNormalizedUV(
        point: CGPoint,
        containerSize: CGSize,
        fittedRect: CGRect,
        scale: CGFloat,
        offset: CGSize
    ) -> CGPoint? {
        guard fittedRect.width > 0, fittedRect.height > 0 else { return nil }
        let cx = containerSize.width * 0.5
        let cy = containerSize.height * 0.5
        let unscaledX = (point.x - offset.width - cx) / scale + cx
        let unscaledY = (point.y - offset.height - cy) / scale + cy
        let u = (unscaledX - fittedRect.minX) / fittedRect.width
        let v = (unscaledY - fittedRect.minY) / fittedRect.height
        guard u >= -0.02, u <= 1.02, v >= -0.02, v <= 1.02 else { return nil }
        return CGPoint(x: min(max(u, 0.0), 1.0), y: min(max(v, 0.0), 1.0))
    }

    private static func normalizedUVToScreenPoint(
        uv: CGPoint,
        containerSize: CGSize,
        fittedRect: CGRect,
        scale: CGFloat,
        offset: CGSize
    ) -> CGPoint {
        let baseX = fittedRect.minX + uv.x * fittedRect.width
        let baseY = fittedRect.minY + uv.y * fittedRect.height
        let cx = containerSize.width * 0.5
        let cy = containerSize.height * 0.5
        return CGPoint(
            x: (baseX - cx) * scale + cx + offset.width,
            y: (baseY - cy) * scale + cy + offset.height
        )
    }
}
