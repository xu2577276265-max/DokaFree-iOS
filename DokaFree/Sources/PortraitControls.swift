import SwiftUI

/// Compact controls float above the finder. The large shutter always means
/// "take it now", even when automatic capture is waiting for a safe moment.
struct PortraitControls: View {
    @ObservedObject var camera: CameraManager
    let compact: Bool
    let onExplain: () -> Void
    private let mint = Color(hex: 0x5CE4B4)

    var body: some View {
        HStack(spacing: 5) {
            if !camera.armed {
                Button(action: onExplain) {
                    HStack(spacing: 5) {
                        Image(systemName: "viewfinder")
                        Text(camera.composition.portraitPlan.isEmpty ? "取景建议" : camera.composition.portraitPlan)
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(mint)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(.black.opacity(0.63), in: Capsule())
                    .frame(minHeight: 39)
                }
                .accessibilityIdentifier("camera.plan")
                .disabled(camera.isProcessing)
            }
            Spacer(minLength: 0)
            if !camera.armed && !compact {
                Button {
                    camera.bestOfThree.toggle()
                    camera.showToast(camera.bestOfThree ? "拍三张选一张 · 工作台可改选" : "已切回单拍")
                } label: {
                    Label(camera.bestOfThree ? "择优" : "单拍", systemImage: camera.bestOfThree ? "square.stack.3d.up.fill" : "square")
                        .foregroundColor(camera.bestOfThree ? mint : .white)
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(.black.opacity(0.63), in: Capsule())
                        .frame(minHeight: 39)
                }
                .accessibilityIdentifier("camera.burst")
                .accessibilityLabel(camera.bestOfThree ? "三连拍择优，已开启" : "三连拍择优，已关闭")
                .disabled(camera.isProcessing || camera.flashMode != .off)
                .opacity(camera.flashMode == .off ? 1 : 0.38)
            }
            Button { camera.toggleAutomatic() } label: {
                Label(camera.armed ? "取消自动" : "稳住拍", systemImage: camera.armed ? "xmark.circle.fill" : "timer")
                    .foregroundColor(camera.armed ? .black : .white)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(camera.armed ? mint : .black.opacity(0.67), in: Capsule())
                    .frame(minHeight: 39)
            }
            .accessibilityIdentifier("camera.autoOnce")
            .accessibilityLabel(camera.armed ? "取消本次自动快门" : "开启一次自动快门")
            .disabled(!camera.canArm && !camera.armed)
            .opacity(camera.canArm || camera.armed ? 1 : 0.5)
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.8)
    }
}

struct PortraitPlanSheet: View {
    let state: CompositionState
    @ObservedObject var camera: CameraManager
    @Environment(\.dismiss) private var dismiss
    private let mint = Color(hex: 0x5CE4B4)

    private var modes: [PortraitPlacement] { [.left, .center, .right] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(state.portraitPlan.isEmpty ? "先让人物入镜" : state.portraitPlan)
                            .font(.title2.bold()).accessibilityIdentifier("plan.title")
                        Text(state.planReason.isEmpty ? "等相机识别到主角，再选取景位置。" : state.planReason)
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        ForEach(modes, id: \.self) { placement in
                            Button {
                                camera.portraitPlacement = placement
                                dismiss()
                            } label: {
                                VStack(spacing: 8) {
                                    illustration(placement)
                                    Text(placement == .left ? "人物靠左" : placement == .right ? "人物靠右" : "居中")
                                        .font(.subheadline)
                                }
                                .foregroundStyle(camera.portraitPlacement == placement ? mint : .white)
                            }
                            .accessibilityIdentifier("plan.\(placement.rawValue)")
                            .disabled(state.portraitFaceCount > 1)
                        }
                    }
                    if state.portraitFaceCount > 1 {
                        Text("合影自动居中。要单独调整某个人的位置，返回取景后长按那个人的脸。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button { camera.portraitPlacement = .automatic; dismiss() } label: {
                        Label("由 Romy 自动选择位置", systemImage: "sparkles")
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(mint.opacity(0.13), in: RoundedRectangle(cornerRadius: 13))
                    }
                    .accessibilityIdentifier("plan.automatic")
                    if !state.poseAdvice.isEmpty {
                        Label(state.poseAdvice, systemImage: "person.fill").accessibilityIdentifier("plan.advice")
                    }
                    if !state.captureWarning.isEmpty {
                        Label(state.captureWarning, systemImage: "eye").foregroundStyle(.yellow)
                    }
                    Text("轻点脸部对焦，长按选择主角。移动手机，让黄点进入彩圈。拍摄前请确认身边空间安全。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .navigationTitle("Romy 取景建议")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark).tint(mint)
        .presentationDetents([.medium, .large])
    }

    private func illustration(_ p: PortraitPlacement) -> some View {
        let chosen = camera.portraitPlacement == p
        let x: CGFloat = p == .left ? 1/3 : p == .right ? 2/3 : 0.5
        return GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.12))
                Path { lines in
                    for n in 1...2 {
                        let t = CGFloat(n)/3
                        lines.move(to: CGPoint(x: geo.size.width*t, y: 0))
                        lines.addLine(to: CGPoint(x: geo.size.width*t, y: geo.size.height))
                        lines.move(to: CGPoint(x: 0, y: geo.size.height*t))
                        lines.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height*t))
                    }
                }.stroke(.white.opacity(0.13), lineWidth: 1)
                Image(systemName: "person.fill")
                    .font(.system(size: 33, weight: .medium))
                    .position(x: geo.size.width*x, y: geo.size.height*0.49)
            }
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(chosen ? mint : Color.clear, lineWidth: 1.5))
        }
        .frame(height: 85)
        .accessibilityHidden(true)
    }
}

struct BurstPicker: View {
    let burst: PortraitBurst
    let select: (Int) -> Void
    private let mint = Color(hex: 0x5CE4B4)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(burst.title).font(.subheadline.bold()).foregroundStyle(mint)
                    .accessibilityIdentifier("burst.recommendation")
                Spacer()
                Text("当前第 \(burst.selected+1) 张").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("burst.selected")
            }
            HStack(spacing: 10) {
                ForEach(burst.frames.indices, id: \.self) { i in
                    let frame = burst.frames[i]
                    Button { select(i) } label: {
                        VStack(spacing: 6) {
                            Color.black.frame(maxWidth: .infinity).frame(height: 105)
                                .overlay { Image(uiImage: frame.preview).resizable().scaledToFit() }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(burst.selected == i ? mint : .white.opacity(0.16), lineWidth: 2)
                                }
                            Text(frame.measurement.note).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                    .foregroundStyle(burst.selected == i ? mint : .white)
                    .accessibilityIdentifier("burst.frame.\(i)")
                    .accessibilityLabel("第 \(i+1) 张，\(frame.measurement.note)")
                    .accessibilityAddTraits(burst.selected == i ? .isSelected : [])
                }
            }
            Text("点小图换原片，保留胶片和风格，清除裁切。其余照片暂存于工作台，喜欢的请另存。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.top, 12)
    }
}
