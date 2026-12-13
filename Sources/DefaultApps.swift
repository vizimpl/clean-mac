import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Domyślne aplikacje dla typów plików i odnośników (jak w App Cleaner & Uninstaller).
struct DefaultAppRow: Identifiable {
    enum Target { case type(UTType), scheme(String) }
    var id: String { label }
    let label: String
    let detail: String
    let target: Target
    var current: URL?
    var candidates: [URL]
}

enum DefaultApps {
    static func type(_ ext: String, _ fallback: UTType? = nil) -> UTType? {
        UTType(filenameExtension: ext) ?? fallback
    }

    static func groups() -> [(String, [DefaultAppRow])] {
        func row(_ label: String, _ detail: String, _ t: UTType?) -> DefaultAppRow? {
            guard let t else { return nil }
            return DefaultAppRow(label: label, detail: detail, target: .type(t),
                                 current: NSWorkspace.shared.urlForApplication(toOpen: t),
                                 candidates: NSWorkspace.shared.urlsForApplications(toOpen: t))
        }
        func scheme(_ label: String, _ s: String) -> DefaultAppRow? {
            guard let u = URL(string: "\(s):x") else { return nil }
            return DefaultAppRow(label: label, detail: "\(s):", target: .scheme(s),
                                 current: NSWorkspace.shared.urlForApplication(toOpen: u),
                                 candidates: NSWorkspace.shared.urlsForApplications(toOpen: u))
        }
        let g: [(String, [DefaultAppRow?])] = [
            (String(localized: "Internet"), [scheme(String(localized: "Przeglądarka"), "https"), scheme(String(localized: "Poczta"), "mailto")]),
            (String(localized: "Dokumenty"), [
                row("PDF", ".pdf", .pdf), row(String(localized: "Tekst"), ".txt", .plainText),
                row("Markdown", ".md", type("md")), row("RTF", ".rtf", .rtf),
                row("Word", ".docx", type("docx")), row("Excel", ".xlsx", type("xlsx")), row("PowerPoint", ".pptx", type("pptx")),
                row("CSV", ".csv", .commaSeparatedText), row("JSON", ".json", .json), row("HTML", ".html", .html),
            ]),
            (String(localized: "Obrazy"), [
                row("JPEG", ".jpg", .jpeg), row("PNG", ".png", .png), row("HEIC", ".heic", .heic), row("GIF", ".gif", .gif),
                row("WebP", ".webp", .webP), row("SVG", ".svg", .svg), row("TIFF", ".tiff", .tiff), row("PSD", ".psd", type("psd")),
            ]),
            (String(localized: "Wideo i audio"), [
                row("MP4", ".mp4", .mpeg4Movie), row("MOV", ".mov", .quickTimeMovie), row("MKV", ".mkv", type("mkv")),
                row("AVI", ".avi", .avi), row("MP3", ".mp3", .mp3), row("M4A", ".m4a", .mpeg4Audio), row("WAV", ".wav", .wav),
                row("FLAC", ".flac", type("flac")),
            ]),
            (String(localized: "Archiwa i kod"), [
                row("ZIP", ".zip", .zip), row("RAR", ".rar", type("rar")), row("7-Zip", ".7z", type("7z")),
                row("Swift", ".swift", .swiftSource), row("Python", ".py", .pythonScript), row("JavaScript", ".js", .javaScript),
                row("PHP", ".php", type("php")), row(String(localized: "Skrypt powłoki"), ".sh", .shellScript),
            ]),
        ]
        return g.map { ($0.0, $0.1.compactMap { $0 }.filter { !$0.candidates.isEmpty }) }.filter { !$0.1.isEmpty }
    }

    static func set(_ row: DefaultAppRow, app: URL) async throws {
        switch row.target {
        case .type(let t): try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: t)
        case .scheme(let s):
            // przeglądarkę macOS zmienia po potwierdzeniu w systemowym oknie
            try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: s)
            if s == "https" { try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: "http") }
        }
    }
}

@MainActor
final class DefaultAppsVM: ObservableObject {
    @Published var groups: [(String, [DefaultAppRow])] = []
    @Published var message: String?

    func load() { groups = DefaultApps.groups() }

    func set(_ row: DefaultAppRow, _ app: URL) {
        Task {
            do {
                try await DefaultApps.set(row, app: app)
                message = String(localized: "\(row.label): otwiera teraz \(Self.name(app)).")
            } catch {
                message = String(localized: "Nie udało się zmienić: \(row.label).")
            }
            load()
        }
    }

    nonisolated static func name(_ u: URL) -> String { FS.fm.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "") }
}

struct DefaultAppsView: View {
    @ObservedObject var vm: DefaultAppsVM

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PaneHeader(title: String(localized: "Domyślne aplikacje"),
                           subtitle: String(localized: "Czym otwierają się pliki i odnośniki. Zmiana działa od razu w całym systemie.")) {
                    Button { vm.load() } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.controlSize(.large)
                }
                .padding(.horizontal, -24)
                if let m = vm.message { Text(m).foregroundStyle(.secondary) }
                ForEach(vm.groups, id: \.0) { g in
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(g.0).font(.headline)
                            ForEach(g.1) { r in
                                HStack(spacing: 10) {
                                    Text(r.label).frame(width: 120, alignment: .leading)
                                    Text(r.detail).font(.caption).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                                    Spacer()
                                    if let c = r.current { Image(nsImage: Icons.of(c.path)).resizable().frame(width: 18, height: 18) }
                                    Menu(r.current.map(DefaultAppsVM.name) ?? String(localized: "brak")) {
                                        ForEach(r.candidates.sorted { DefaultAppsVM.name($0).lowercased() < DefaultAppsVM.name($1).lowercased() }, id: \.self) { app in
                                            Button { vm.set(r, app) } label: {
                                                Text(DefaultAppsVM.name(app) + (app == r.current ? " ✓" : ""))
                                            }
                                        }
                                    }
                                    .frame(width: 220)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .scrollContentBackground(.hidden)
        .onAppear { if vm.groups.isEmpty { vm.load() } }
    }
}
