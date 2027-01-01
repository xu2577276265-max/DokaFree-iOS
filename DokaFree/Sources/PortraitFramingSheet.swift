import SwiftUI

struct PortraitFramingSheet: View {
    @ObservedObject var camera: CameraManager
    let photo: CapturedPhoto
    @Environment(\.dismiss) private var dismiss
    @State private var selected: PortraitCrop?
    @State private var options: [PortraitCrop] = []
    @State private var loading = true
    private let accent = Color(hex: 0x34D399)

    init(camera: CameraManager, photo: CapturedPhoto) {
        self.camera = camera
        self.photo = photo
        _selected = State(initialValue: photo.crop)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                preview
                if loading {
                    ProgressView("正在检查人脸和人物边界…").font(.footnote)
                } else if options.isEmpty {
                    Text("没有找到能安全裁切的人像构图，建议保留原画面。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("根据原片中的人脸和人物位置建议裁切。应用前请检查发顶、手脚和画面边缘。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                HStack(spacing: 7) {
                    choice(nil)
                    ForEach(options) { crop in choice(crop) }
                }
                Text("预览使用未调色原片。应用后会保留胶片和人像风格，原构图可随时恢复。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .navigationTitle("AI 构图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        camera.regradePhoto(id: photo.id, newFilterId: photo.filterId, framing: .replace(selected))
                        dismiss()
                    }
                    .disabled(selected == photo.crop || camera.isProcessing)
                    .accessibilityIdentifier("crop.apply")
                }
            }
        }
        .task {
            let result = await camera.framingOptions(for: photo)
            if !Task.isCancelled {
                options = result
                if let current = photo.crop, !options.contains(where: { $0.id == current.id }) {
                    options.append(current)
                }
                loading = false
            }
        }
        .tint(accent)
        .preferredColorScheme(.dark)
    }

    private var preview: some View {
        let image = photo.source(for: selected) ?? photo.originalImage
        return Image(uiImage: image).resizable().scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x101013), in: RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .bottomLeading) {
                if let cg = image.cgImage {
                    Text("\(cg.width) × \(cg.height)")
                        .font(.caption.monospacedDigit()).padding(7)
                        .background(.black.opacity(0.66), in: Capsule()).padding(9)
                }
            }
            .accessibilityLabel(selected?.shape.rawValue ?? "原构图")
            .accessibilityIdentifier("crop.preview")
    }

    private func choice(_ crop: PortraitCrop?) -> some View {
        let active = selected == crop
        return Button { selected = crop } label: {
            Text(crop?.shape.rawValue ?? "原构图")
                .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                .foregroundColor(active ? accent : .white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(active ? accent.opacity(0.16) : .white.opacity(0.09), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(crop.map { $0.shape == .vertical ? "crop.vertical" : "crop.square" } ?? "crop.original")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
