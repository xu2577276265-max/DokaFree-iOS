import SwiftUI

struct PortraitPalette: View {
    @ObservedObject var camera: CameraManager
    let photo: CapturedPhoto
    private let film: String
    private let accent = Color(hex: 0x34D399)
    @Environment(\.dismiss) private var dismiss
    @GestureState private var comparing = false
    @State private var selection: PortraitStyle
    @State private var strength: Int
    @State private var prints = [PortraitStyle: UIImage]()
    @State private var busy = true
    @State private var failed = false
    @State private var retry = 0

    init(camera: CameraManager, photo: CapturedPhoto) {
        self.camera = camera
        self.photo = photo
        let original = photo.filterId == "natural" || FilmPreset.byId(photo.filterId).params.mono
        film = original ? "doka_portrait" : photo.filterId
        _selection = State(initialValue: photo.finish.style)
        _strength = State(initialValue: Int((photo.finish.strength * 100).rounded()))
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 15) {
                        preview.frame(height: max(150, min(264, proxy.size.height * 0.35)))
                        if failed {
                            Button("生成失败，点此重试") { retry += 1 }
                                .frame(minHeight: 44)
                        } else {
                            choices
                            intensity
                        }
                        Text("基于\(FilmPreset.byId(film).name)试色，按住大图看原片。应用后可在工作台另存。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 22)
                }
            }
            .navigationTitle("人像试色")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.accessibilityIdentifier("palette.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        let finish = PortraitFinish(style: selection, strength: Double(strength) / 100)
                        camera.regradePhoto(id: photo.id, newFilterId: film, finish: finish)
                        dismiss()
                    }
                    .disabled(busy || failed || prints[selection] == nil || camera.isProcessing)
                    .accessibilityIdentifier("palette.apply")
                }
            }
        }
        .tint(accent)
        .preferredColorScheme(.dark)
        .task(id: "\(strength)-\(retry)") {
            // Don't issue a full-resolution render while browsing or comparing.
            busy = true
            failed = false
            let next = await camera.stylePrints(photo, film: film, strength: Double(strength) / 100)
            guard !Task.isCancelled else { return }
            prints = next
            failed = next.count != PortraitStyle.allCases.count
            busy = false
        }
    }

    private var preview: some View {
        Image(uiImage: comparing ? photo.originalImage : (prints[selection] ?? photo.originalImage))
            .resizable().scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x121214))
            .overlay(alignment: .bottomLeading) {
                Text(comparing ? "原片" : selection.title)
                    .font(.caption.weight(.medium)).padding(8)
                    .background(.black.opacity(0.68), in: Capsule()).padding(10)
            }
            .overlay { if busy { ProgressView().padding(14).background(.thinMaterial, in: Circle()) } }
            .clipShape(RoundedRectangle(cornerRadius: 13))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($comparing) { _, pressed, _ in pressed = true })
            .accessibilityLabel(comparing ? "原片" : selection.title)
            .accessibilityIdentifier("palette.preview")
    }

    private var choices: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 3), spacing: 11) {
            ForEach(PortraitStyle.allCases) { look in
                let active = selection == look
                Button { selection = look } label: {
                    VStack(spacing: 6) {
                        Color(hex: 0x161619).aspectRatio(1.24, contentMode: .fit)
                            .overlay {
                                if let image = prints[look] {
                                    Image(uiImage: image).resizable().scaledToFill()
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(active ? accent : .clear, lineWidth: 2))
                        Text(look.title).font(.caption.weight(active ? .bold : .regular))
                            .foregroundColor(active ? accent : .white)
                    }
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel(look.title)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("palette.style.\(look.id)")
            }
        }
    }

    private var intensity: some View {
        VStack(spacing: 9) {
            Text(selection.caption).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text("强度").font(.subheadline)
                Picker("强度", selection: $strength) {
                    ForEach([40, 60, 80, 100], id: \.self) { value in
                        Text("\(value)%").tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(selection == .classic || busy)
                .accessibilityIdentifier("palette.strength")
            }
        }
    }
}
