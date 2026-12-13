import SwiftUI
import AppKit
import Vision
import Photos

struct PhotoFile: Identifiable {
    let id = UUID()
    let url: URL
    let size: Int64
    let date: Date
    let pixels: Int
    var selected: Bool
    /// zdjęcie z biblioteki Zdjęć (PHAsset.localIdentifier); url jest wtedy tylko identyfikatorem
    var assetId: String? = nil
    var title: String { assetId == nil ? url.lastPathComponent : Fmt.date(date) }
}

struct PhotoGroup: Identifiable {
    let id = UUID()
    var photos: [PhotoFile]
}

@MainActor
final class SimilarPhotosVM: ObservableObject {
    @Published var root: URL = FS.h("Pictures")
    /// 0 = prawie identyczne … 2 = luźno podobne
    @Published var strictness = 1
    /// 0 = folder, 1 = biblioteka Zdjęć
    @Published var source = 0
    @Published var groups: [PhotoGroup] = []
    @Published var scanning = false
    @Published var progress = ""
    @Published var scannedOnce = false
    @Published var message: String?
    private var token = CancelToken()

    var selected: [PhotoFile] { groups.flatMap { $0.photos.filter(\.selected) } }
    var selectedSize: Int64 { selected.reduce(0) { $0 + $1.size } }

    func cancel() { token.cancelled = true; scanning = false }

    func scan() {
        if source == 1 { scanLibrary(); return }
        token.cancelled = true
        let t = CancelToken()
        token = t
        scanning = true
        groups = []
        message = nil
        let root = self.root
        let threshold: Float = [0.25, 0.4, 0.55][max(0, min(2, strictness))]
        let report: @Sendable (String) -> Void = { [weak self] s in DispatchQueue.main.async { if !t.cancelled { self?.progress = s } } }

        Task.detached(priority: .userInitiated) {
            let exts: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp"]
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
            var files: [(URL, Int64, Date)] = []
            if let en = FS.fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { _, _ in true }) {
                while let u = en.nextObject() as? URL {
                    if t.cancelled { return }
                    guard exts.contains(u.pathExtension.lowercased()),
                          let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                    files.append((u, Int64(v.fileSize ?? 0), v.creationDate ?? v.contentModificationDate ?? .distantPast))
                }
            }
            // podobne zdjęcia to zwykle seria zrobiona w krótkim czasie – porównujemy sąsiadów w czasie
            files.sort { $0.2 < $1.2 }
            var prints: [VNFeaturePrintObservation?] = []
            var pixels: [Int] = []
            for (i, f) in files.enumerated() {
                if t.cancelled { return }
                if i % 10 == 0 { report(String(localized: "Analiza zdjęć: \(i) / \(files.count)")) }
                autoreleasepool {
                    let req = VNGenerateImageFeaturePrintRequest()
                    let h = VNImageRequestHandler(url: f.0, options: [:])
                    try? h.perform([req])
                    prints.append(req.results?.first)
                    let src = CGImageSourceCreateWithURL(f.0 as CFURL, nil)
                    let props = src.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                    pixels.append(((props?[kCGImagePropertyPixelWidth] as? Int) ?? 0) * ((props?[kCGImagePropertyPixelHeight] as? Int) ?? 0))
                }
            }
            report(String(localized: "Grupowanie…"))
            var parent = Array(0..<files.count)
            func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
            let window = 25
            for i in 0..<files.count {
                guard let a = prints[i] else { continue }
                for j in (i + 1)..<min(files.count, i + 1 + window) {
                    guard let b = prints[j] else { continue }
                    var d: Float = 0
                    if (try? a.computeDistance(&d, to: b)) != nil, d < threshold {
                        parent[find(j)] = find(i)
                    }
                }
            }
            var buckets: [Int: [Int]] = [:]
            for i in 0..<files.count { buckets[find(i), default: []].append(i) }
            var result: [PhotoGroup] = []
            for (_, idx) in buckets where idx.count > 1 {
                // zostaw zdjęcie o najwyższej rozdzielczości (potem największy plik), resztę zaznacz
                let best = idx.max { (pixels[$0], files[$0].1) < (pixels[$1], files[$1].1) }!
                let photos = idx.map { PhotoFile(url: files[$0].0, size: files[$0].1, date: files[$0].2, pixels: pixels[$0], selected: $0 != best) }
                result.append(PhotoGroup(photos: photos))
            }
            result.sort { $0.photos[0].date > $1.photos[0].date }
            let final = result
            DispatchQueue.main.async {
                guard !t.cancelled else { return }
                self.groups = final
                self.scanning = false
                self.scannedOnce = true
                self.progress = ""
            }
        }
    }

    nonisolated static func group(count: Int, prints: [VNFeaturePrintObservation?], threshold: Float) -> [[Int]] {
        var parent = Array(0..<count)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        for i in 0..<count {
            guard let a = prints[i] else { continue }
            for j in (i + 1)..<min(count, i + 26) {
                guard let b = prints[j] else { continue }
                var d: Float = 0
                if (try? a.computeDistance(&d, to: b)) != nil, d < threshold { parent[find(j)] = find(i) }
            }
        }
        var buckets: [Int: [Int]] = [:]
        for i in 0..<count { buckets[find(i), default: []].append(i) }
        return buckets.values.filter { $0.count > 1 }.map { $0.sorted() }
    }

    /// Biblioteka Zdjęć (PhotoKit): miniatury lokalne, bez pobierania z iCloud.
    func scanLibrary() {
        token.cancelled = true
        let t = CancelToken()
        token = t
        scanning = true; groups = []; message = nil
        let threshold: Float = [0.25, 0.4, 0.55][max(0, min(2, strictness))]
        let report: @Sendable (String) -> Void = { [weak self] s in DispatchQueue.main.async { if !t.cancelled { self?.progress = s } } }
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard status == .authorized || status == .limited else {
                self.scanning = false
                self.message = String(localized: "Brak dostępu do Zdjęć – zezwól w Ustawieniach systemowych → Prywatność i ochrona → Zdjęcia.")
                return
            }
            let result: [PhotoGroup] = await Task.detached(priority: .userInitiated) {
                let fo = PHFetchOptions()
                fo.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
                let res = PHAsset.fetchAssets(with: .image, options: fo)
                var assets: [PHAsset] = []
                res.enumerateObjects { a, _, _ in assets.append(a) }
                let mgr = PHImageManager.default()
                let ro = PHImageRequestOptions()
                ro.isSynchronous = true; ro.deliveryMode = .highQualityFormat; ro.resizeMode = .fast; ro.isNetworkAccessAllowed = false
                var prints: [VNFeaturePrintObservation?] = []
                for (i, a) in assets.enumerated() {
                    if t.cancelled { return [] }
                    if i % 20 == 0 { report(String(localized: "Analiza zdjęć: \(i) / \(assets.count)")) }
                    autoreleasepool {
                        var cg: CGImage?
                        mgr.requestImage(for: a, targetSize: CGSize(width: 360, height: 360), contentMode: .aspectFit, options: ro) { img, _ in
                            cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                        }
                        guard let cg else { prints.append(nil); return }
                        let req = VNGenerateImageFeaturePrintRequest()
                        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
                        prints.append(req.results?.first)
                    }
                }
                report(String(localized: "Grupowanie…"))
                var out: [PhotoGroup] = []
                for idx in SimilarPhotosVM.group(count: assets.count, prints: prints, threshold: threshold) {
                    let items = idx.map { i -> PhotoFile in
                        let a = assets[i]
                        let size = (PHAssetResource.assetResources(for: a).first?.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0
                        return PhotoFile(url: URL(fileURLWithPath: "/photos-library/" + a.localIdentifier), size: size,
                                         date: a.creationDate ?? .distantPast, pixels: a.pixelWidth * a.pixelHeight, selected: true, assetId: a.localIdentifier)
                    }
                    let best = items.indices.max { (items[$0].pixels, items[$0].size) < (items[$1].pixels, items[$1].size) }!
                    var g = items
                    g[best].selected = false
                    out.append(PhotoGroup(photos: g))
                }
                return out.sorted { $0.photos[0].date > $1.photos[0].date }
            }.value
            guard !t.cancelled else { return }
            self.groups = result
            self.scanning = false
            self.scannedOnce = true
            self.progress = ""
        }
    }

    /// Usuwanie z biblioteki Zdjęć – system pyta o potwierdzenie, zdjęcia trafiają do „Ostatnio usunięte” (30 dni).
    func deleteFromLibrary() {
        var ids: [String] = [], freed: Int64 = 0
        for gi in groups.indices {
            if groups[gi].photos.allSatisfy(\.selected), let best = groups[gi].photos.indices.max(by: { groups[gi].photos[$0].pixels < groups[gi].photos[$1].pixels }) {
                groups[gi].photos[best].selected = false
            }
            for p in groups[gi].photos where p.selected { if let id = p.assetId { ids.append(id); freed += p.size } }
        }
        guard !ids.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(assets) }) { ok, err in
            DispatchQueue.main.async {
                if ok {
                    let gone = Set(ids)
                    for gi in self.groups.indices { self.groups[gi].photos.removeAll { gone.contains($0.assetId ?? "") } }
                    self.groups.removeAll { $0.photos.count < 2 }
                    self.message = String(localized: "Przeniesiono do „Ostatnio usunięte” w Zdjęciach: \(ids.count) (\(Fmt.bytes(freed))).")
                } else if let err, (err as NSError).code != 3072 {
                    self.message = err.localizedDescription
                }
            }
        }
    }

    func trashSelected() {
        if source == 1 { deleteFromLibrary(); return }
        var freed: Int64 = 0
        for gi in groups.indices {
            // zawsze zostaje co najmniej jedno zdjęcie z grupy (najlepsze)
            if groups[gi].photos.allSatisfy(\.selected), let best = groups[gi].photos.indices.max(by: { groups[gi].photos[$0].pixels < groups[gi].photos[$1].pixels }) {
                groups[gi].photos[best].selected = false
            }
            for p in groups[gi].photos where p.selected {
                if (try? FS.trash(p.url)) != nil { freed += p.size }
            }
            groups[gi].photos.removeAll { $0.selected && !FS.exists($0.url) }
        }
        groups.removeAll { $0.photos.count < 2 }
        message = String(localized: "Przeniesiono do Kosza \(Fmt.bytes(freed)).")
    }
}

struct SimilarPhotosView: View {
    @ObservedObject var vm: SimilarPhotosVM
    @Local private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: String(localized: "Podobne zdjęcia"), subtitle: String(localized: "Serie, prawie identyczne ujęcia i zrzuty – zostaw najlepsze, resztę usuń.")) {
                if vm.scanning {
                    Button("Zatrzymaj") { vm.cancel() }.controlSize(.large)
                } else {
                    Button { vm.scan() } label: { Label("Szukaj podobnych", systemImage: "magnifyingglass") }.controlSize(.large)
                }
            }
            HStack(spacing: 16) {
                Picker("", selection: $vm.source) {
                    Text("Folder").tag(0)
                    Text("Biblioteka Zdjęć").tag(1)
                }
                .pickerStyle(.segmented).frame(width: 240)
                .onChange(of: vm.source) { _, _ in vm.cancel(); vm.groups = []; vm.scannedOnce = false }
                if vm.source == 0 { FolderPicker(url: $vm.root) }
                Picker("Podobieństwo", selection: $vm.strictness) {
                    Text("Prawie identyczne").tag(0)
                    Text("Bardzo podobne").tag(1)
                    Text("Podobne").tag(2)
                }
                .frame(width: 280)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.bottom, 6)
            Text(vm.source == 1 ? String(localized: "Zdjęcia usunięte z biblioteki trafiają do albumu „Ostatnio usunięte” (30 dni). Analizowane są lokalne miniatury – nic nie jest pobierane z iCloud.")
                 : String(localized: "Biblioteka Zdjęć nie jest skanowana w trybie folderu – wybierz „Biblioteka Zdjęć” powyżej."))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach($vm.groups) { $g in
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(g.photos.count) podobne · \(Fmt.date(g.photos.first?.date))").font(.headline)
                            ScrollView(.horizontal) {
                                HStack(spacing: 10) {
                                    ForEach($g.photos) { $p in PhotoThumb(photo: $p) }
                                }
                            }
                        }
                        Divider()
                    }
                }
                .padding(20)
            }
            .overlay {
                if vm.scanning { ProgressView(vm.progress.isEmpty ? String(localized: "Szukanie zdjęć…") : vm.progress) }
                else if vm.groups.isEmpty {
                    Text(vm.scannedOnce ? String(localized: "Nie znaleziono podobnych zdjęć.") : String(localized: "Wybierz folder ze zdjęciami i kliknij „Szukaj podobnych”."))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()
            HStack {
                if let m = vm.message { Text(m).foregroundStyle(.secondary) }
                Spacer()
                Text("Zaznaczono \(vm.selected.count) · \(Fmt.bytes(vm.selectedSize))")
                Button(vm.source == 1 ? String(localized: "Usuń z biblioteki") : String(localized: "Przenieś do Kosza")) { confirm = true }
                    .buttonStyle(.glassProminent).tint(.red).disabled(vm.selected.isEmpty)
            }
            .padding(14)
        }
        .alert(vm.source == 1 ? String(localized: "Usunąć \(vm.selected.count) zdjęć z biblioteki?") : String(localized: "Przenieść \(vm.selected.count) zdjęć do Kosza?"), isPresented: $confirm) {
            Button(vm.source == 1 ? String(localized: "Usuń") : String(localized: "Przenieś"), role: .destructive) { vm.trashSelected() }
            Button("Anuluj", role: .cancel) {}
        } message: { Text("W każdej grupie zostaje co najmniej jedno zdjęcie, jeśli go nie zaznaczysz.") }
    }
}

struct PhotoThumb: View {
    @Binding var photo: PhotoFile
    @Local private var image: NSImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let image { Image(nsImage: image).resizable().scaledToFill() }
                    else { Rectangle().fill(Color.secondary.opacity(0.15)) }
                }
                .frame(width: 150, height: 112).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(photo.selected ? Color.red : Color.green, lineWidth: 3))
                Toggle("", isOn: $photo.selected).labelsHidden().toggleStyle(.checkbox).padding(6)
            }
            .onTapGesture(count: 2) { if photo.assetId == nil { NSWorkspace.shared.open(photo.url) } }
            Text(photo.title).font(.caption).lineLimit(1).truncationMode(.middle).frame(width: 150)
            Text(photo.selected ? String(localized: "usuń · \(Fmt.bytes(photo.size))") : String(localized: "zostaw · \(Fmt.bytes(photo.size))"))
                .font(.caption2).foregroundStyle(photo.selected ? .red : .green)
        }
        .contextMenu { if photo.assetId == nil { Button("Pokaż w Finderze") { FS.reveal([photo.url]) } } }
        .task(id: photo.url) {
            if let id = photo.assetId {
                image = await withCheckedContinuation { (c: CheckedContinuation<NSImage?, Never>) in
                    guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { c.resume(returning: nil); return }
                    let o = PHImageRequestOptions(); o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = false
                    PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 320, height: 320), contentMode: .aspectFill, options: o) { img, _ in c.resume(returning: img) }
                }
                return
            }
            let url = photo.url
            let img = await Task.detached { () -> NSImage? in
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                           kCGImageSourceThumbnailMaxPixelSize: 320,
                                                                           kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
                else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
            image = img
        }
    }
}
