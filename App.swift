import SwiftUI
import AVKit
import ReplayKit
import Photos
import AppIntents
import UniformTypeIdentifiers

@main
struct CLIPApp: App {
    @StateObject private var clips = ClipManager.shared

    var body: some Scene {
        WindowGroup {
            ClipHomeView()
                .environmentObject(clips)
                .tint(ClipStyle.purple)
        }
    }
}

// MARK: - Theme

enum ClipStyle {
    static let purple = Color(red: 0.66, green: 0.31, blue: 0.91)
    static let lavender = Color(red: 0.947, green: 0.934, blue: 1.0)
    static let ink = Color(red: 0.105, green: 0.105, blue: 0.13)
    static let muted = Color(red: 0.55, green: 0.55, blue: 0.60)
    static let line = Color(red: 0.90, green: 0.89, blue: 0.93)
    static let green = Color(red: 0.05, green: 0.68, blue: 0.48)
}

enum ClipSection: String, CaseIterable, Identifiable {
    case library = "All Clips"
    case favorites = "Favorites"
    case settings = "Settings"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .library: return "square.stack.3d.up"
        case .favorites: return "heart"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - Clip model and manager

struct ClipItem: Identifiable {
    let id: UUID
    let url: URL
    let createdAt: Date

    var title: String {
        "Clip - " + createdAt.formatted(date: .abbreviated, time: .shortened)
    }

    var dateLabel: String {
        createdAt.formatted(date: .abbreviated, time: .shortened)
    }
}

@MainActor
final class ClipManager: ObservableObject {
    static let shared = ClipManager()

    @Published private(set) var isBuffering = false
    @Published private(set) var isSaving = false
    @Published private(set) var clips: [ClipItem] = []
    @Published var status = "Ready when you are"

    private let recorder = RPScreenRecorder.shared()
    private let clipDuration: TimeInterval = 30

    private init() {
        loadClips()
    }

    func startBuffering() {
        guard !isBuffering else { return }
        guard recorder.isAvailable else {
            status = "Screen recording is unavailable"
            return
        }

        status = "Requesting screen recording…"
        recorder.startClipBuffering { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.status = "Couldn't start: \(error.localizedDescription)"
                    self.isBuffering = false
                } else {
                    self.isBuffering = true
                    self.status = "Buffering the latest 30 seconds"
                }
            }
        }
    }

    func saveLast30Seconds() {
        guard isBuffering else {
            status = "Start buffering before saving a clip"
            return
        }
        guard !isSaving else { return }

        isSaving = true
        status = "Saving your moment…"

        let destination = clipsDirectory()
            .appendingPathComponent("CLIP-\(Int(Date().timeIntervalSince1970)).mp4")

        recorder.exportClip(to: destination, duration: clipDuration) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.isSaving = false

                if let error {
                    self.status = "Export failed: \(error.localizedDescription)"
                    return
                }

                self.addToPhotos(destination)
            }
        }
    }

    private func addToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] permission in
            guard let self else { return }
            guard permission == .authorized || permission == .limited else {
                Task { @MainActor in
                    self.finishSaving(url, message: "Clip saved in CLIP. Photos permission not granted.")
                }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                Task { @MainActor in
                    if success {
                        self.finishSaving(url, message: "Clip saved to Photos")
                    } else {
                        self.finishSaving(url, message: "Saved in CLIP. Photos: \(error?.localizedDescription ?? "unavailable")")
                    }
                }
            }
        }
    }

    private func finishSaving(_ url: URL, message: String) {
        let item = ClipItem(id: UUID(), url: url, createdAt: Date())
        clips.insert(item, at: 0)
        status = message
    }

    func delete(_ clip: ClipItem) {
        try? FileManager.default.removeItem(at: clip.url)
        clips.removeAll { $0.id == clip.id }
    }

    private func clipsDirectory() -> URL {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func loadClips() {
        let directory = clipsDirectory()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        clips = urls
            .filter { $0.pathExtension.lowercased() == "mp4" }
            .sorted {
                let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return a > b
            }
            .map { ClipItem(id: UUID(), url: $0, createdAt: (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()) }
    }
}

// MARK: - Shortcuts integration

@MainActor
struct SaveLastClipIntent: AppIntent {
    static var title: LocalizedStringResource = "Save Last 30 Seconds"
    static var description = IntentDescription("Save the last 30 seconds currently held in CLIP's recording buffer.")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        ClipManager.shared.saveLast30Seconds()
        return .result(dialog: "CLIP is saving your last 30 seconds.")
    }
}

struct CLIPShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SaveLastClipIntent(),
            phrases: [
                "Save my last 30 seconds with \(.applicationName)",
                "Clip that with \(.applicationName)"
            ],
            shortTitle: "Save Last 30s",
            systemImageName: "record.circle"
        )
    }
}

// MARK: - Main interface

struct ClipHomeView: View {
    @EnvironmentObject private var clips: ClipManager
    @State private var selectedSection: ClipSection = .library
    @State private var showingShare = false
    @State private var selectedClip: ClipItem?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 290)
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .background(ClipStyle.lavender)
        .preferredColorScheme(.light)
        .sheet(item: $selectedClip) { clip in
            ClipDetailView(clip: clip)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11).fill(ClipStyle.purple)
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 36, height: 36)
                Text("CLIP")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(ClipStyle.ink)
                Spacer()
                Button {} label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(ClipStyle.purple)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 12)

            VStack(alignment: .leading, spacing: 9) {
                Text("LIBRARY")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(ClipStyle.muted)
                    .padding(.horizontal, 10)

                ForEach([ClipSection.library, ClipSection.favorites], id: \.self) { section in
                    sidebarButton(section)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                Text("PREFERENCES")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(ClipStyle.muted)
                    .padding(.horizontal, 10)
                sidebarButton(.settings)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(clips.isBuffering ? ClipStyle.green : ClipStyle.muted)
                        .frame(width: 8, height: 8)
                    Text(clips.isBuffering ? "BUFFER ACTIVE" : "BUFFER INACTIVE")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(ClipStyle.muted)
                }
                Text("Your moments. Saved.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ClipStyle.muted)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.72), in: RoundedRectangle(cornerRadius: 15))
        }
        .padding(18)
        .background(Color(red: 0.965, green: 0.958, blue: 0.98))
    }

    private func sidebarButton(_ section: ClipSection) -> some View {
        Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                selectedSection = section
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: section.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(selectedSection == section ? ClipStyle.purple : ClipStyle.muted)
                Text(section.rawValue)
                    .font(.system(size: 14, weight: selectedSection == section ? .semibold : .medium))
                    .foregroundStyle(ClipStyle.ink)
                Spacer()
                if section == .library {
                    Text("\(clips.clips.count)")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(ClipStyle.muted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background {
                if selectedSection == section {
                    RoundedRectangle(cornerRadius: 11).fill(Color(red: 0.89, green: 0.87, blue: 0.93))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var detail: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedSection == .library ? "Your Clips" : selectedSection.rawValue)
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                        .foregroundStyle(.black)
                    Text(selectedSection == .library ? "Keep the moments worth replaying." : "Make CLIP work your way.")
                        .font(.system(size: 13))
                        .foregroundStyle(ClipStyle.muted)
                }
                Spacer()
                Button {} label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(ClipStyle.purple)
                        .frame(width: 40, height: 40)
                        .background(.white, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 18)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    capturePanel
                    if selectedSection == .settings {
                        settingsPanel
                    } else {
                        clipsPanel
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 30)
            }
        }
        .background(ClipStyle.lavender)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
    }

    private var capturePanel: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().fill(.white.opacity(0.16)).frame(width: 58, height: 58)
                Image(systemName: clips.isBuffering ? "record.circle.fill" : "record.circle")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, isActive: clips.isBuffering)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(clips.isBuffering ? "You're rolling" : "Ready to capture?")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                Text(clips.status)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button {
                if clips.isBuffering {
                    clips.saveLast30Seconds()
                } else {
                    clips.startBuffering()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: clips.isBuffering ? "bookmark.fill" : "play.fill")
                    Text(clips.isBuffering ? "Save Clip" : "Start")
                }
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(ClipStyle.purple)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(clips.isSaving)
            .opacity(clips.isSaving ? 0.65 : 1)
        }
        .padding(20)
        .background {
            LinearGradient(
                colors: [ClipStyle.purple, Color(red: 0.48, green: 0.25, blue: 0.78)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: ClipStyle.purple.opacity(0.18), radius: 15, y: 8)
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: clips.isBuffering)
    }

    private var clipsPanel: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("RECENT CLIPS")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(ClipStyle.muted)
                Spacer()
                Text("\(clips.clips.count) ITEMS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(ClipStyle.muted)
            }

            if clips.clips.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "film.stack")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(ClipStyle.purple.opacity(0.8))
                    Text("No clips yet")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ClipStyle.ink)
                    Text("Start buffering, then hit Save Clip when something happens.")
                        .font(.system(size: 12))
                        .foregroundStyle(ClipStyle.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 42)
                .background(.white, in: RoundedRectangle(cornerRadius: 17))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(clips.clips) { clip in
                        Button {
                            selectedClip = clip
                        } label: {
                            ClipRow(clip: clip)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            ShareLink(item: clip.url) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            Button(role: .destructive) {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                    clips.delete(clip)
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.86), value: clips.clips.count)
    }

    private var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            settingRow("Clip length", detail: "30 seconds", symbol: "timer")
            Divider().padding(.leading, 48)
            settingRow("Save destination", detail: "CLIP Library + Photos", symbol: "photo.on.rectangle")
            Divider().padding(.leading, 48)
            settingRow("Quick trigger", detail: "Shortcuts app", symbol: "command")
        }
        .padding(.horizontal, 16)
        .background(.white, in: RoundedRectangle(cornerRadius: 17))
    }

    private func settingRow(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(ClipStyle.purple)
                .frame(width: 25)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(ClipStyle.ink)
                Text(detail).font(.system(size: 12)).foregroundStyle(ClipStyle.muted)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ClipStyle.muted.opacity(0.7))
        }
        .padding(.vertical, 16)
    }

    private var bottomBar: some View {
        HStack {
            Label("CLIP", systemImage: "record.circle.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ClipStyle.purple)
            Spacer()
            Text("30-SECOND BUFFER")
                .font(.system(size: 10, weight: .bold))
                .tracking(1)
                .foregroundStyle(ClipStyle.muted)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(ClipStyle.line).frame(height: 0.7) }
    }
}

struct ClipRow: View {
    let clip: ClipItem

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11)
                    .fill(ClipStyle.lavender)
                Image(systemName: "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ClipStyle.purple)
            }
            .frame(width: 72, height: 58)

            VStack(alignment: .leading, spacing: 6) {
                Text(clip.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ClipStyle.ink)
                    .lineLimit(1)
                HStack(spacing: 7) {
                    Text("00:30")
                    Circle().frame(width: 3, height: 3)
                    Text(clip.dateLabel)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ClipStyle.muted)
            }
            Spacer()
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(ClipStyle.muted)
                .padding(.horizontal, 8)
        }
        .padding(12)
        .background(.white, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct ClipDetailView: View {
    let clip: ClipItem
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let player {
                    VideoPlayer(player: player)
                        .frame(maxHeight: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding(.horizontal)
                } else {
                    Image(systemName: "film")
                        .font(.system(size: 54, weight: .light))
                        .foregroundStyle(ClipStyle.purple)
                }
                Text(clip.title)
                    .font(.system(size: 18, weight: .bold))
                Text("Your 30-second moment is saved.")
                    .font(.system(size: 13))
                    .foregroundStyle(ClipStyle.muted)
                ShareLink(item: clip.url) {
                    Label("Share Clip", systemImage: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 13)
                        .background(ClipStyle.purple, in: Capsule())
                }
                Spacer()
            }
            .padding(.top, 24)
            .frame(maxWidth: .infinity)
            .background(ClipStyle.lavender)
            .onAppear {
                let newPlayer = AVPlayer(url: clip.url)
                player = newPlayer
                newPlayer.play()
            }
            .onDisappear {
                player?.pause()
            }
            .navigationTitle("Clip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
