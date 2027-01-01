import SwiftUI

struct AlbumSheetView: View {
    @ObservedObject var camera: CameraManager
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhotoID: String?

    init(camera: CameraManager, initialPhotoID: String?) {
        self.camera = camera
        _selectedPhotoID = State(initialValue: initialPhotoID)
    }

    private var selection: CapturedPhoto? {
        camera.album.first { $0.id == selectedPhotoID }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let photo = selection {
                    PhotoStudio(camera: camera, photo: photo) {
                        camera.album.removeAll { $0.id == photo.id }
                        selectedPhotoID = nil
                    }
                    .id(photo.id)
                } else {
                    contactSheet
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x08080A).ignoresSafeArea())
            .navigationTitle(selection == nil ? "最近照片" : "胶片工作台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if selection != nil {
                        Button { selectedPhotoID = nil } label: {
                            Label("最近照片", systemImage: "square.grid.2x2")
                        }
                        .accessibilityIdentifier("studio.recent")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("studio.close")
                }
            }
            .overlay(alignment: .top) {
                if let message = camera.toastMessage {
                    CameraToast(message: message).padding(.top, 8)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Color(hex: 0x34D399))
    }

    @ViewBuilder private var contactSheet: some View {
        if camera.album.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle.angled").font(.largeTitle)
                Text("拍一张或导入照片，查看 AI 分析")
                    .font(.subheadline)
                Button("返回相机") { dismiss() }.frame(minHeight: 44)
            }
            .foregroundStyle(.secondary)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 6)], spacing: 8) {
                    ForEach(camera.album) { photo in
                        Button { selectedPhotoID = photo.id } label: {
                            Color.clear
                                .aspectRatio(0.8, contentMode: .fit)
                                .overlay {
                                    Image(uiImage: photo.finalImage).resizable().scaledToFill()
                                }
                                .overlay(alignment: .bottomLeading) {
                                    Text(FilmPreset.byId(photo.filterId).name)
                                        .font(.caption2).foregroundStyle(.white)
                                        .padding(5).background(.black.opacity(0.65), in: Capsule())
                                        .padding(5)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("\(FilmPreset.byId(photo.filterId).name)，查看照片分析")
                    }
                }
                .padding(12)
                Text("工作台仅临时保留最近照片。需要保留的调色结果，请保存到系统相册。")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct PhotoStudio: View {
    @ObservedObject var camera: CameraManager
    let photo: CapturedPhoto
    let remove: () -> Void

    @GestureState private var comparing = false
    @State private var confirmRemoval = false
    @State private var showPalette = false
    @State private var showFraming = false

    private let accent = Color(hex: 0x34D399)
    private var currentFilm: FilmPreset { FilmPreset.byId(photo.filterId) }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                preview
                    .frame(height: min(340, max(140, geometry.size.height * 0.39)))
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                ScrollView {
                    if let burst = photo.burst {
                        BurstPicker(burst: burst) { index in
                            camera.selectBurstFrame(photoID: photo.id, index: index)
                        }
                        .disabled(camera.isProcessing || camera.isSaving)
                    }
                    PhotoAnalysisPanel(original: photo.originalImage) { scene in
                        recommendations(for: scene)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
                .accessibilityIdentifier("studio.analysis")
                Divider()
                actionBar
            }
        }
        .sheet(isPresented: $showPalette) {
            PortraitPalette(camera: camera, photo: photo)
        }
        .sheet(isPresented: $showFraming) {
            PortraitFramingSheet(camera: camera, photo: photo)
        }
        .confirmationDialog("从临时工作台移除这张照片？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移出工作台", role: .destructive, action: remove)
            Button("取消", role: .cancel) {}
        } message: {
            Text("未保存的修改会丢失。系统相册中的照片不受影响。")
        }
    }

    private var preview: some View {
        VStack(spacing: 6) {
            Image(uiImage: comparing ? photo.originalImage : photo.finalImage)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(hex: 0x101013), in: RoundedRectangle(cornerRadius: 14))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($comparing) { _, isPressed, _ in isPressed = true })
                .accessibilityLabel(comparing ? "原片" : "预览，\(currentFilm.name)")
                .accessibilityIdentifier("studio.preview")
                .overlay {
                    if camera.isProcessing {
                        ProgressView().padding(14).background(.thinMaterial, in: Circle())
                    }
                }
            HStack(spacing: 4) {
                Button { showFraming = true } label: {
                    Label(photo.crop?.shape.rawValue ?? "AI 构图", systemImage: "crop")
                        .font(.caption.weight(.medium)).padding(.horizontal, 9)
                        .frame(height: 30).background(accent.opacity(0.13), in: Capsule())
                        .frame(minHeight: 40)
                }
                .foregroundStyle(accent)
                .accessibilityIdentifier("studio.crop")
                .disabled(camera.isProcessing || camera.isSaving)
                Spacer()
                if comparing {
                    Text("原片")
                } else if photo.finish.style != .classic {
                    Text("\(photo.finish.style.title) \(Int((photo.finish.strength * 100).rounded()))%")
                } else if photo.isImported {
                    Text("按住看原片")
                } else {
                    Text(AIPhotographer.byId(photo.photographerId).name)
                    if photo.score > 0 { Text("· 构图 \(photo.score)") }
                }
                Spacer()
                Button { showPalette = true } label: {
                    Label("人像试色", systemImage: "square.grid.3x2.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 9).frame(height: 30)
                        .background(accent.opacity(0.13), in: Capsule())
                        .frame(minHeight: 40)
                }
                .foregroundStyle(accent)
                .accessibilityIdentifier("studio.palette")
                .disabled(camera.isProcessing || camera.isSaving)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func recommendations(for scene: PhotoScene) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(scene == .unknown ? "通用胶片建议" : "AI 滤镜推荐")
                .font(.subheadline.weight(.medium))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) {
                ForEach(scene.suggestedFilms) { film in
                    let active = film.id == photo.filterId
                    Button {
                        camera.regradePhoto(id: photo.id, newFilterId: film.id)
                    } label: {
                        HStack(spacing: 9) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(LinearGradient(
                                    colors: [Color(hex: film.swatchHex.0), Color(hex: film.swatchHex.1)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                ))
                                .frame(width: 24, height: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(film.name).font(.subheadline.weight(.semibold))
                                Text(film.tag).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if active {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.footnote).foregroundStyle(accent)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                        .background(active ? accent.opacity(0.12) : .white.opacity(0.075),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12)
                            .stroke(active ? accent : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(camera.isProcessing)
                    .accessibilityLabel("推荐 \(film.name)，\(film.tag)")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("ai.film.\(film.id)")
                }
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("全部胶片", selection: Binding(
                    get: { photo.filterId },
                    set: { camera.regradePhoto(id: photo.id, newFilterId: $0) }
                )) {
                    ForEach(FilmPreset.all) { film in Text(film.name).tag(film.id) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(currentFilm.name)
                    Image(systemName: "chevron.up.chevron.down").font(.caption)
                }
                .font(.subheadline.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.white.opacity(0.09), in: Capsule())
                .foregroundStyle(.white)
            }
            .accessibilityLabel("全部胶片，当前 \(currentFilm.name)")
            .accessibilityIdentifier("studio.films")
            .disabled(camera.isProcessing)

            Button {
                camera.saveToPhotosLibrary(photo.finalImage)
            } label: {
                Text(camera.isSaving ? "保存中…" : "保存到相册")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(accent, in: Capsule())
                    .foregroundStyle(.black)
            }
            .accessibilityIdentifier("studio.save")
            .disabled(camera.isProcessing || camera.isSaving)
            Button {
                confirmRemoval = true
            } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("移出工作台")
            .disabled(camera.isProcessing || camera.isSaving)
        }
        .padding(.vertical, 10).padding(.horizontal, 16)
    }
}
