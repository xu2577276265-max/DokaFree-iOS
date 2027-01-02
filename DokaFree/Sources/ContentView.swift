import PhotosUI
import SwiftUI
import UIKit
import AVFoundation

/// Keep both gestures in the exact coordinate space of the visible image.
/// A long press never fires the ordinary focus action on release.
private struct FinderTouches: UIViewRepresentable {
    let canSelect: Bool
    let tap: (CGPoint) -> Void
    let select: (CGPoint) -> Void

    func makeCoordinator() -> Handler { Handler(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let handler = context.coordinator
        let tap = UITapGestureRecognizer(target: handler, action: #selector(Handler.focus(_:)))
        let hold = UILongPressGestureRecognizer(target: handler, action: #selector(Handler.choose(_:)))
        hold.minimumPressDuration = 0.42
        hold.allowableMovement = 18
        tap.require(toFail: hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "camera.viewfinder"
        view.accessibilityTraits = .image
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.actions = self
        view.accessibilityLabel = canSelect ? "取景画面，点按对焦，长按人脸选主角" : "取景画面，点按对焦"
    }

    final class Handler: NSObject {
        var actions: FinderTouches
        init(_ actions: FinderTouches) { self.actions = actions }
        @objc func focus(_ gesture: UITapGestureRecognizer) {
            actions.tap(gesture.location(in: gesture.view))
        }
        @objc func choose(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, actions.canSelect else { return }
            actions.select(gesture.location(in: gesture.view))
        }
    }
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

struct ContentView: View {
    private struct StudioRoute: Identifiable {
        let id = UUID()
        let photoID: String?
    }

    private struct PlanRoute: Identifiable {
        let id = UUID()
        let snapshot: CompositionState
    }

    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var studio: StudioRoute?
    @State private var showSettings = false
    @State private var plan: PlanRoute?
    @State private var pickedItem: PhotosPickerItem?
    @State private var importing = false
    @State private var focusPoint: CGPoint?

    private let accent = Color(hex: 0x34D399)
    private let bg = Color(hex: 0x08080A)

    var body: some View {
        ZStack(alignment: .top) {
            bg.ignoresSafeArea()
            VStack(spacing: 8) {
                topBar
                viewfinderSection
                controlDock
            }
            // The studio presents this same feedback above the photo. Keep a
            // single set of actions in the accessibility tree of the active UI.
            if studio == nil {
                CameraFeedback(camera: camera).padding(.top, 52)
            }
        }
        .preferredColorScheme(.dark)
        .tint(accent)
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if let encoded = ProcessInfo.processInfo.environment["DOKA_UI_TEST_PHOTO"],
               let data = Data(base64Encoded: encoded), let original = UIImage(data: data) {
                if let sample = ProcessInfo.processInfo.environment["DOKA_GUIDE_SAMPLE"] {
                    if sample == "burst" { camera.showBurstSample(original) }
                    else { camera.showPortraitSample(original, framing: sample == "full" ? .full : .half) }
                } else if camera.album.isEmpty {
                    camera.processImportedImage(original)
                }
                return
            }
            #endif
            updateSession()
        }
        .onDisappear { camera.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { camera.cancelAutomatic() }
            updateSession()
        }
        .onChange(of: studio?.id) { _ in updateSession() }
        .onChange(of: showSettings) { _ in updateSession() }
        .onChange(of: camera.album.first?.id) { id in
            // Open imported photos directly. Keep the shutter available after shooting.
            if let id, camera.album.first?.isImported == true, studio == nil {
                presentStudio(id)
            }
        }
        .task(id: pickedItem) {
            guard let pickedItem else { return }
            importing = true
            defer {
                if self.pickedItem == pickedItem {
                    importing = false
                    self.pickedItem = nil
                }
            }
            do {
                let data = try await pickedItem.loadTransferable(type: Data.self)
                try Task.checkCancellation()
                guard let data, let image = UIImage(data: data) else {
                    camera.showToast("无法读取图片，请另选一张")
                    return
                }
                camera.processImportedImage(image)
            } catch {
                if !Task.isCancelled { camera.showToast("导入失败，请确认照片已下载到本机") }
            }
        }
        .sheet(item: $studio) { route in
            AlbumSheetView(camera: camera, initialPhotoID: route.photoID)
        }
        .sheet(isPresented: $showSettings) { SettingsSheetView(camera: camera) }
        .sheet(item: $plan) { route in PortraitPlanSheet(state: route.snapshot, camera: camera) }
    }

    private func updateSession() {
        #if DEBUG && targetEnvironment(simulator)
        // UI tests send only their own fixture through the normal import path.
        // They never access a developer's camera roll or fake Vision results.
        if ProcessInfo.processInfo.environment["DOKA_UI_TEST_PHOTO"] != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        if scenePhase == .background || studio != nil || showSettings {
            camera.stop()
        } else if scenePhase == .active {
            camera.start()
        }
    }

    private func presentStudio(_ id: String?) {
        camera.cancelAutomatic()
        studio = StudioRoute(photoID: id)
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(accent).frame(width: 8, height: 8)
                Text("Doka Free")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 2)
            pillButton(title: "AR 构图", active: camera.showAR) { camera.showAR.toggle() }
                .accessibilityIdentifier("camera.ar")
                .accessibilityValue(camera.showAR ? "开启" : "关闭")
            pillButton(title: camera.aspectRatio.rawValue, active: false) {
                camera.aspectRatio = camera.aspectRatio.next()
            }
            .accessibilityLabel("画幅 \(camera.aspectRatio.rawValue)")
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Image(systemName: "photo.badge.plus")
                    .frame(width: 38, height: 44)
            }
            .accessibilityLabel("导入照片分析")
            .accessibilityIdentifier("camera.import")
            .disabled(importing || camera.isProcessing || camera.armed)
            Button { camera.cancelAutomatic(); showSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 38, height: 44)
            }
            .accessibilityLabel("相机设置")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
    }

    private var hasViewfinder: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if camera.sampleFrame != nil { return true }
        #endif
        return camera.isReady
    }

    @ViewBuilder private var viewfinderImage: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let image = camera.sampleFrame {
            Image(uiImage: image)
                .resizable()
                .overlay(alignment: .bottomLeading) {
                    Text("模拟器 · 静态样片")
                        .font(.system(size: 10, weight: .medium))
                        .padding(6).background(.black.opacity(0.68), in: Capsule()).padding(10)
                }
        } else { MetalPreviewView(camera: camera) }
        #else
        MetalPreviewView(camera: camera)
        #endif
    }

    private var viewfinderSection: some View {
        GeometryReader { geo in
            let ratio = CGFloat(camera.aspectRatio.widthOverHeight)
            let width = min(max(0, geo.size.width - 14), max(0, geo.size.height * ratio))
            let height = width / ratio
            ZStack {
                if hasViewfinder {
                    viewfinderImage
                        .contentShape(Rectangle())
                    FinderTouches(canSelect: camera.showAR && camera.selectedPhotographerId == "romy") { point in
                        guard width > 0, height > 0 else { return }
                        focusPoint = point
                        camera.focus(at: CGPoint(
                            x: max(0, min(1, point.y / height)),
                            y: max(0, min(1, 1 - point.x / width))
                        ))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                            if focusPoint == point { focusPoint = nil }
                        }
                    } select: { point in
                        guard width > 0, height > 0 else { return }
                        camera.pinPortrait(at: CGPoint(x: point.x / width, y: point.y / height))
                    }
                    AROverlayView(state: camera.composition, showGrid: camera.showGrid, showAR: camera.showAR)
                    if let point = focusPoint {
                        Circle().stroke(.yellow, lineWidth: 1.5)
                            .frame(width: 58, height: 58)
                            .position(point)
                            .allowsHitTesting(false)
                    }
                    if camera.shutterFlash { Color.white.opacity(0.82).allowsHitTesting(false) }
                    viewfinderControls(height: height)
                } else {
                    cameraPlaceholder
                }
                if importing || (camera.isProcessing && studio == nil) {
                    ProgressView(importing ? "正在导入" : camera.burstProgress.isEmpty ? "正在冲洗" : camera.burstProgress)
                        .font(.caption)
                        .padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .frame(width: hasViewfinder ? width : max(0, geo.size.width - 28),
                   height: hasViewfinder ? height : max(0, geo.size.height))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.white.opacity(0.08)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var cameraPlaceholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(accent)
            Text(camera.cameraError ?? "正在启动相机…")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if camera.cameraError != nil {
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    Label("导入照片进行 AI 分析", systemImage: "photo")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(accent, in: Capsule())
                        .foregroundColor(.black)
                }
                .disabled(importing || camera.isProcessing)
                Button(camera.permissionDenied ? "前往设置" : "重试相机") {
                    if camera.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    } else {
                        camera.start()
                    }
                }
                .font(.subheadline).frame(minHeight: 44)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x111116))
    }

    private var portraitMode: some View {
        Menu {
            ForEach(PortraitFraming.allCases, id: \.self) { mode in
                Button { camera.portraitFraming = mode } label: {
                    if camera.portraitFraming == mode {
                        Label(mode.rawValue, systemImage: "checkmark")
                    } else {
                        Text(mode.rawValue)
                    }
                }
                .accessibilityIdentifier("portrait.\(mode.rawValue)")
            }
            Section("主角位置") {
                ForEach(PortraitPlacement.allCases, id: \.self) { placement in
                    Button { camera.portraitPlacement = placement } label: {
                        if camera.portraitPlacement == placement {
                            Label(placement.rawValue, systemImage: "checkmark")
                        } else {
                            Text(placement.rawValue)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "person.crop.rectangle")
                Text(camera.portraitFraming.rawValue + placementLabel)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundColor(.white).padding(.horizontal, 11).frame(height: 31)
            .background(.black.opacity(0.64), in: Capsule())
            .frame(minHeight: 42)
        }
        .accessibilityLabel("人像构图，\(camera.portraitFraming.rawValue)，\(camera.portraitPlacement.rawValue)")
        .accessibilityIdentifier("camera.portraitMode")
    }

    private var placementLabel: String {
        switch camera.portraitPlacement {
        case .automatic: return ""
        case .center: return " · 中"
        case .left: return " · 左"
        case .right: return " · 右"
        }
    }

    private func portraitStatus(_ state: CompositionState) -> String {
        if state.portraitFaceCount > 1 { return "\(state.portraitFaceCount) 人合影" }
        if state.portraitTracksEyes { return "双眼定位" }
        return state.scene.rawValue
    }

    private func viewfinderControls(height: CGFloat) -> some View {
        let state = camera.composition
        let portrait = camera.selectedPhotographerId == "romy"
        return VStack(spacing: 0) {
            if (portrait || state.hasSubject) && camera.showAR {
                HStack {
                    Text(state.hasSubject ? "\(portraitStatus(state)) · 构图 \(state.score)" : "人像引导")
                        .foregroundColor(state.locked ? accent : .white)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(.black.opacity(0.6), in: Capsule())
                        .accessibilityIdentifier(state.hasSubject ? "camera.guidance.result" : "camera.guidance.searching")
                        .accessibilityValue(fullLengthStatus(state))
                    Spacer(minLength: 2)
                    if portrait {
                        if camera.hasPortraitPin {
                            Button("取消") { camera.clearPortraitPin() }
                                .padding(.horizontal, 9).frame(height: 30)
                                .foregroundStyle(.yellow)
                                .background(.black.opacity(0.65), in: Capsule())
                                .frame(minHeight: 42)
                                .accessibilityLabel("取消主角锁定")
                                .accessibilityIdentifier("camera.unpin")
                        }
                        portraitMode
                            .disabled(camera.armed || camera.isProcessing)
                    } else if state.recommendedFilterId != camera.selectedFilterId {
                        let film = FilmPreset.byId(state.recommendedFilterId)
                        Button {
                            camera.selectedFilterId = film.id
                        } label: {
                            Label(film.name, systemImage: "sparkles")
                                .padding(.horizontal, 10).frame(height: 30)
                                .background(.black.opacity(0.6), in: Capsule())
                        }
                        .accessibilityLabel("推荐 \(film.name)，轻点应用")
                    }
                }
                .font(.system(size: 12, weight: .medium))
                if portrait && height > 248 {
                    PortraitControls(camera: camera, compact: height < 345) {
                        plan = PlanRoute(snapshot: camera.composition)
                    }
                    .disabled(importing)
                }
            }
            Spacer(minLength: 0)
            if camera.selectedFilterId != "natural" && height > 380 && !camera.armed {
                HStack {
                    Spacer()
                    VStack(spacing: 4) {
                        Text("EV")
                        Slider(value: $camera.exposureEV, in: -0.6...0.6)
                            .accessibilityLabel("曝光补偿")
                            .tint(.yellow)
                            .frame(width: 96).rotationEffect(.degrees(-90))
                            .frame(width: 30, height: 96)
                        Text(String(format: "%+.1f", camera.exposureEV))
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .padding(.vertical, 9)
                    .padding(.horizontal, 3)
                    .background(Color.black.opacity(0.48), in: Capsule())
                }
                Spacer(minLength: 0)
            }
            if camera.showAR {
                if portrait && camera.showPoseAdvice && !state.poseAdvice.isEmpty && height > 395 &&
                    state.poseAdvice != (camera.armed ? camera.automaticCue : state.cue) &&
                    (!camera.armed || state.subjectClutter) {
                    Label(state.poseAdvice, systemImage: state.subjectClutter ? "exclamationmark.circle" : "person.fill")
                        .font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.78)
                        .foregroundStyle(state.subjectClutter ? Color.yellow : Color.white)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(.black.opacity(0.56), in: Capsule()).padding(.bottom, 3)
                        .accessibilityIdentifier("camera.advice")
                }
                Text(camera.armed ? camera.automaticCue : state.cue)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundColor(state.locked ? accent : .white)
                    .padding(.horizontal, 12).frame(height: 27)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(.bottom, 6)
                    .accessibilityIdentifier("camera.guidance.cue")
            }
            if camera.availableZoomSteps.count > 1 {
                HStack(spacing: 2) {
                    if portrait && camera.showAR {
                        Button(camera.autoPortraitZoom ? "自动" : "手动") {
                            camera.autoPortraitZoom.toggle()
                            camera.savePrefs()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(camera.autoPortraitZoom ? accent : .white)
                        .frame(width: 38, height: 34)
                        .accessibilityLabel(camera.autoPortraitZoom ? "关闭自动变焦" : "开启自动变焦")
                    }
                    ForEach(camera.availableZoomSteps, id: \.self) { factor in
                        let active = abs(camera.zoomDisplayFactor - factor) < 0.05
                        Button {
                            camera.applyZoom(factor)
                        } label: {
                            Text(factor.rounded() == factor ? "\(Int(factor))×" : "\(factor)×")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(active ? accent : .white)
                                .frame(minWidth: 30, maxWidth: 38, minHeight: 34)
                                .background(active ? Color.white.opacity(0.16) : .clear, in: Capsule())
                                .overlay(alignment: .topTrailing) {
                                    if camera.showAR && state.hasSubject && state.recommendedZoom == factor {
                                        Circle().fill(accent).frame(width: 4, height: 4).padding(4)
                                    }
                                }
                        }
                    }
                }
                .padding(3)
                .background(.black.opacity(0.66), in: Capsule())
                .disabled(camera.armed)
            }
        }
        .padding(10)
    }

    private func fullLengthStatus(_ state: CompositionState) -> String {
        guard camera.selectedPhotographerId == "romy", camera.portraitFraming == .full,
              state.hasSubject else { return "" }
        if state.portraitFeetVisible { return "双踝可见" }
        return state.portraitSilhouette ? "全身轮廓，需检查鞋尖" : "尚未确认双踝"
    }

    // MARK: - Bottom Control Dock
    private var controlDock: some View {
        VStack(spacing: 10) {
            // AI Photographers Row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(AIPhotographer.all) { p in
                        let active = p.id == camera.selectedPhotographerId
                        Button {
                            camera.selectPhotographer(p.id)
                        } label: {
                            HStack(spacing: 7) {
                                Text(p.initial)
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(.black)
                                    .frame(width: 24, height: 24)
                                    .background(Color(hex: p.accentHex))
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text(p.role)
                                        .font(.system(size: 9.5))
                                        .foregroundColor(active ? accent : .gray)
                                }
                            }
                            .padding(.leading, 6)
                            .padding(.trailing, 11)
                            .padding(.vertical, 5)
                            .background(active ? accent.opacity(0.14) : Color(hex: 0x141418))
                            .overlay(
                                Capsule().stroke(active ? accent.opacity(0.6) : Color.white.opacity(0.1), lineWidth: 1)
                            )
                            .clipShape(Capsule())
                        }
                        .accessibilityIdentifier("camera.person.\(p.id)")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 14)
            }

            // Classic Film Filter Strip
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(FilmPreset.all) { f in
                            let active = f.id == camera.selectedFilterId
                            let aiPick = camera.showAR && camera.composition.hasSubject && f.id == camera.composition.recommendedFilterId
                            Button {
                                camera.selectedFilterId = f.id
                            } label: {
                                VStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [Color(hex: f.swatchHex.0), Color(hex: f.swatchHex.1)],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 28, height: 16)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.2), lineWidth: 0.7)
                                        )
                                    Text(f.name)
                                        .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? .white : .gray)
                                }
                                .frame(minWidth: 64)
                                .padding(.vertical, 6)
                                .padding(.horizontal, 7)
                                .background(active ? Color(hex: 0x1E1E26) : Color(hex: 0x141418))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(active ? Color.white.opacity(0.72) : Color.clear, lineWidth: 1)
                                )
                                .overlay(alignment: .topTrailing) {
                                    if aiPick {
                                        Text("AI")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundColor(accent)
                                            .padding(.top, 3)
                                            .padding(.trailing, 5)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .accessibilityIdentifier("camera.film.\(f.id)")
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .onChange(of: camera.selectedFilterId) { id in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }

            // Shutter Row
            HStack(spacing: 0) {
                // Built-in Album Thumbnail
                Button { presentStudio(camera.album.first?.id) } label: {
                    ZStack(alignment: .bottomTrailing) {
                        if let latest = camera.album.first {
                            Image(uiImage: latest.finalImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            Text("AI 分析")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 4)
                                .background(Color.black.opacity(0.75))
                                .clipShape(Capsule())
                                .padding(3)
                        } else {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color(hex: 0x1A1A22))
                                .frame(width: 46, height: 46)
                                .overlay(
                                    Text("工作台")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                )
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.22), lineWidth: 1.2))
                }
                .accessibilityLabel(camera.album.isEmpty ? "工作台" : "分析最近的照片")
                .accessibilityIdentifier("camera.studio")
                .disabled(importing || camera.isProcessing)

                Spacer(minLength: 1)
                if camera.selectedPhotographerId == "romy" {
                    portraitStyles.disabled(camera.armed)
                } else {
                    Color.clear.frame(width: 46, height: 46).allowsHitTesting(false)
                }
                Spacer(minLength: 1)

                // Shutter
                Button {
                    camera.capturePhoto()
                } label: {
                    ZStack {
                        Circle()
                            .stroke(camera.composition.locked ? accent : .white, lineWidth: 3.2)
                            .frame(width: 72, height: 72)
                            .shadow(color: camera.composition.locked ? accent.opacity(0.55) : .clear, radius: 14)
                        Circle()
                            .fill(camera.composition.locked ? Color(hex: 0xECFDF5) : .white)
                            .frame(width: 58, height: 58)
                        if let number = camera.countdown {
                            Text("\(number)").font(.system(size: 30, weight: .bold, design: .rounded))
                                .foregroundStyle(.black)
                        } else if camera.burstEnabled {
                            Image(systemName: "square.stack.3d.up.fill")
                                .foregroundStyle(.black).font(.system(size: 20))
                        }
                    }
                }
                .accessibilityLabel("拍照")
                .accessibilityIdentifier("camera.shutter")
                .disabled(!camera.isReady || camera.isProcessing || camera.isSaving || importing)
                .opacity(camera.isReady ? 1 : 0.4)

                Spacer(minLength: 1)
                flashOptions.disabled(camera.armed)
                Spacer(minLength: 1)

                // Flip Front/Back Camera
                Button {
                    camera.flipCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .background(Color(hex: 0x141418))
                        .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
                        .clipShape(Circle())
                }
                .accessibilityLabel("切换前后摄像头")
                .disabled(!camera.isReady || camera.isProcessing)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
    }

    private var portraitStyles: some View {
        let active = camera.effectiveFinish
        return Menu {
            Section("人像风格") {
                ForEach(PortraitStyle.allCases) { style in
                    Button { camera.choosePortraitStyle(style) } label: {
                        if active.style == style { Label(style.title, systemImage: "checkmark") }
                        else { Text(style.title) }
                    }
                }
            }
            if active.style != .classic {
                Section("风格强度") {
                    ForEach([40, 60, 80, 100], id: \.self) { level in
                        Button { camera.setPortraitStrength(Double(level) / 100) } label: {
                            if Int((active.amount * 100).rounded()) == level {
                                Label("\(level)%", systemImage: "checkmark")
                            } else { Text("\(level)%") }
                        }
                    }
                }
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: "camera.filters").font(.system(size: 19))
                Text(active.style == .classic ? "人像风格" : active.style.title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundColor(active.style == .classic ? .white : accent)
            .frame(width: 46, height: 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("人像风格，\(active.style.title)")
        .accessibilityIdentifier("camera.styles")
    }

    private var flashOptions: some View {
        let flash = camera.flashMode
        let supported = camera.availableFlashModes.count > 1
        return Menu {
            ForEach(camera.availableFlashModes, id: \.rawValue) { mode in
                let title = mode == .off ? "关闭" : mode == .on ? "开启" : "自动"
                Button { camera.flashMode = mode } label: {
                    if flash == mode { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: flash == .off ? "bolt.slash" : "bolt.fill").font(.system(size: 18))
                Text(flash == .off ? "闪光灯" : flash == .on ? "已开启" : "自动闪光")
                    .font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(width: 46, height: 48)
            .foregroundColor(flash == .off ? .white : .yellow)
            .opacity(supported ? 1 : 0.34)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(supported ? "闪光灯" : "当前镜头没有可用闪光灯")
        .accessibilityIdentifier("camera.flash")
        .disabled(!supported || camera.isProcessing)
    }

    private func pillButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(active ? accent : .white)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(active ? accent.opacity(0.16) : Color.white.opacity(0.1))
                .overlay(Capsule().stroke(active ? accent.opacity(0.55) : Color.white.opacity(0.1), lineWidth: 1))
                .clipShape(Capsule())
        }
    }
}

struct CameraFeedback: View {
    @ObservedObject var camera: CameraManager
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let issue = camera.saveIssue {
            HStack(spacing: 4) {
                Text(issue.message)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                if issue == .permission, let url = URL(string: UIApplication.openSettingsURLString) {
                    Button {
                        openURL(url)
                    } label: {
                        Text("设置").font(.footnote.bold())
                            .foregroundStyle(Color(hex: 0x34D399))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("save.settings")
                }
                Button {
                    camera.dismissSaveIssue()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭未保存提示")
                .accessibilityIdentifier("save.dismiss")
            }
            .buttonStyle(.plain)
            .padding(.leading, 14)
            .padding(.vertical, 4)
            .background(.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.orange.opacity(0.5)))
            .padding(.horizontal, 12)
        } else if let toast = camera.toastMessage {
            CameraToast(message: toast)
        }
    }
}

struct CameraToast: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.black.opacity(0.88), in: Capsule())
            .overlay(Capsule().stroke(Color(hex: 0x34D399).opacity(0.4)))
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

// MARK: - Settings Sheet
struct SettingsSheetView: View {
    @ObservedObject var camera: CameraManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("拍摄与直出") {
                    Toggle("拍完自动 AI 摄影师精修", isOn: $camera.autoRetouch)
                    Toggle("三连拍择优", isOn: $camera.bestOfThree)
                        .accessibilityIdentifier("portrait.bestOfThree")
                    Text("Romy 单次连拍三张，只自动保存推荐的一张。开闪光或机身过热时单拍。其余可在工作台改选另存。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Romy 人像引导") {
                    Toggle("自动变焦", isOn: $camera.autoPortraitZoom)
                        .accessibilityIdentifier("portrait.autoZoom")
                    Toggle("语音提示", isOn: $camera.spokenGuidance)
                        .accessibilityIdentifier("portrait.voice")
                    Toggle("姿态与背景建议", isOn: $camera.showPoseAdvice)
                        .accessibilityIdentifier("portrait.pose")
                    Picker("取景方式", selection: $camera.portraitFraming) {
                        ForEach(PortraitFraming.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    Text("轻点对焦，长按人脸选主角。选「稳住拍」只尝试一次，双眼清楚并保持绿圈后倒数。点「取消自动」或等 20 秒退出。也能随时手动拍。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("自动精修会按人脸明暗调整光影和色偏，原图直出不调色。手动切倍率后点「手动」恢复自动。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("快门左边选人像风格，右边控制闪光灯。CCD 闪感只改变成片风格，不会自动打开闪光灯。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("取景与交互") {
                    Toggle("显示三分构图参考网格", isOn: $camera.showGrid)
                    Toggle("绿圈锁定与快门触觉震动", isOn: $camera.enableHaptics)
                }
                Section("关于") {
                    Text("相机与照片分析均在本机运行。无水印，无内购。拍摄后轻点左下角的 AI 分析，也可导入已有照片。美学评分需 iOS 18。")
                        .font(.footnote)
                        .foregroundColor(.gray)
                }
            }
            .onChange(of: camera.autoRetouch) { _ in camera.savePrefs() }
            .onChange(of: camera.autoPortraitZoom) { _ in camera.savePrefs() }
            .onChange(of: camera.spokenGuidance) { _ in camera.savePrefs() }
            .onChange(of: camera.showGrid) { _ in camera.savePrefs() }
            .onChange(of: camera.enableHaptics) { _ in camera.savePrefs() }
            .navigationTitle("拍照设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
