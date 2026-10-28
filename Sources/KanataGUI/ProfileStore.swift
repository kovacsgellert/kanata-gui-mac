import Foundation
import Observation

/// Finds .kbd profiles and remembers the user's choices about them.
///
/// Profiles come from three places: ~/.config/kanata (plus folders the user
/// added), single files the user added (referenced in place, so `include`
/// paths and later edits keep working), and copies older versions imported
/// into ~/Library/Application Support/kanata-gui/profiles/. Files are never
/// deleted: removing a profile hides it until the user shows it again.
@MainActor
@Observable
final class ProfileStore {
    /// Visible profiles, sorted by name.
    private(set) var profiles: [KanataProfile] = []
    /// Profiles the user removed; listed so they can be shown again.
    private(set) var hiddenProfiles: [KanataProfile] = []
    /// Folders scanned in addition to the default ones.
    var extraFolders: [String] { state.folders }
    let defaultFolders: [URL]

    /// The profile used when kanata is turned on. Follows the daemon's config
    /// once setup has run; persisted for before that.
    var selectedPath: String? {
        get { state.selected }
        set {
            guard newValue != state.selected else { return }
            state.selected = newValue
            save()
        }
    }

    var selectedProfile: KanataProfile? {
        selectedPath.flatMap { profile(at: $0) }
    }

    struct Locations {
        var appSupportDir: URL
        var managedDir: URL
        var defaultFolders: [URL]

        static var standard: Locations {
            Locations(
                appSupportDir: KanataConstants.appSupportDir,
                managedDir: KanataConstants.profilesDir,
                defaultFolders: KanataConstants.defaultConfigDirs
            )
        }
    }

    private struct State: Codable {
        var addedFiles: [String] = []
        var folders: [String] = []
        var hidden: [String] = []
        var selected: String?
    }

    private var state = State()
    private let locations: Locations
    private let fm = FileManager.default
    private var stateFile: URL { locations.appSupportDir.appendingPathComponent("profiles-state.json") }

    init(locations: Locations = .standard) {
        self.locations = locations
        defaultFolders = locations.defaultFolders
        try? fm.createDirectory(at: locations.appSupportDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: stateFile),
           let saved = try? JSONDecoder().decode(State.self, from: data)
        {
            state = saved
            rescan()
        } else {
            migrateLegacyFiles()
        }
    }

    // MARK: - Queries

    func profile(at path: String) -> KanataProfile? {
        let key = Self.canonical(path)
        return profiles.first { Self.canonical($0.path) == key }
    }

    // MARK: - Changes

    /// Re-scans every source. Cheap enough to run on every menu open.
    func rescan() {
        var seen = Set<String>()
        var all: [KanataProfile] = []
        func add(_ url: URL, _ source: ProfileSource) {
            guard seen.insert(Self.canonical(url.path)).inserted else { return }
            all.append(KanataProfile(
                path: url.path,
                name: url.deletingPathExtension().lastPathComponent,
                source: source
            ))
        }
        for url in scanKbdFiles(in: locations.managedDir) { add(url, .managed) }
        let folders = defaultFolders + state.folders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        for folder in folders {
            for url in scanKbdFiles(in: folder) { add(url, .folder) }
        }
        for path in state.addedFiles where fm.fileExists(atPath: path) {
            add(URL(fileURLWithPath: path), .added)
        }

        let hidden = Set(state.hidden.map(Self.canonical))
        all = Self.disambiguated(all)
        profiles = all.filter { !hidden.contains(Self.canonical($0.path)) }
        hiddenProfiles = all.filter { hidden.contains(Self.canonical($0.path)) }
    }

    /// Adds .kbd files in place (no copy). Shows them again if hidden.
    func addFiles(_ urls: [URL]) {
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let key = Self.canonical(url.path)
            state.hidden.removeAll { Self.canonical($0) == key }
            let known = profiles.contains { Self.canonical($0.path) == key }
                || state.addedFiles.contains { Self.canonical($0) == key }
            if !known { state.addedFiles.append(url.path) }
        }
        save()
        rescan()
    }

    func addFolder(_ url: URL) {
        let key = Self.canonical(url.path)
        let known = defaultFolders.contains { Self.canonical($0.path) == key }
            || state.folders.contains { Self.canonical($0) == key }
        if !known { state.folders.append(url.path) }
        save()
        rescan()
    }

    func removeFolder(_ path: String) {
        state.folders.removeAll { $0 == path }
        save()
        rescan()
    }

    /// Takes a profile out of the list without touching its file: an added
    /// file is forgotten, anything found by scanning is hidden.
    func remove(_ profile: KanataProfile) {
        let key = Self.canonical(profile.path)
        if profile.source == .added {
            state.addedFiles.removeAll { Self.canonical($0) == key }
        } else if !state.hidden.contains(where: { Self.canonical($0) == key }) {
            state.hidden.append(profile.path)
        }
        save()
        rescan()
    }

    func unhide(_ profile: KanataProfile) {
        let key = Self.canonical(profile.path)
        state.hidden.removeAll { Self.canonical($0) == key }
        save()
        rescan()
    }

    // MARK: - Scanning

    /// Top-level *.kbd files plus one level of subfolders, skipping hidden
    /// files. Keeps discovery predictable (no deep-tree surprises).
    ///
    /// Symlink-aware: ~/.config/kanata is often a symlink (e.g. GNU stow), and
    /// the URL-based contentsOfDirectory fails with ENOTDIR across symlinked
    /// folders. So traversal uses resolved paths, while returned URLs keep the
    /// original base so displayed and stored paths stay short and stable.
    private func scanKbdFiles(in dir: URL) -> [URL] {
        let resolved = dir.resolvingSymlinksInPath()
        guard fm.fileExists(atPath: resolved.path) else { return [] }
        var found: [URL] = []
        let top = (try? fm.contentsOfDirectory(
            at: resolved, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        for url in top {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let displayURL = dir.appendingPathComponent(url.lastPathComponent)
            if isDir.boolValue {
                let nested = (try? fm.contentsOfDirectory(
                    at: url.resolvingSymlinksInPath(), includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                found += nested.filter { $0.pathExtension.lowercased() == "kbd" }
                    .map { displayURL.appendingPathComponent($0.lastPathComponent) }
            } else if url.pathExtension.lowercased() == "kbd" {
                found.append(displayURL)
            }
        }
        return found
    }

    /// Sorts by name and labels profiles that share a name with their folder.
    static func disambiguated(_ profiles: [KanataProfile]) -> [KanataProfile] {
        let counts = Dictionary(grouping: profiles, by: { $0.name.lowercased() }).mapValues(\.count)
        return profiles.map { p in
            var p = p
            p.detail = counts[p.name.lowercased(), default: 0] > 1
                ? (p.path as NSString).deletingLastPathComponent.abbreviatingHome
                : nil
            return p
        }
        .sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
    }

    /// Identity of a file on disk regardless of symlinks or `..` segments.
    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - Persistence

    private func save() {
        try? fm.createDirectory(at: locations.appSupportDir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// Converts the files versions up to 0.1.4 kept (an index of profiles, a
    /// list of hidden paths and the active profile's *name*), then removes them.
    private func migrateLegacyFiles() {
        let dir = locations.appSupportDir
        let ignoredFile = dir.appendingPathComponent("ignored-profiles.json")
        let activeFile = dir.appendingPathComponent("active-profile.json")
        let indexFile = dir.appendingPathComponent("profiles.json")

        if let data = try? Data(contentsOf: ignoredFile),
           let ignored = try? JSONDecoder().decode([String].self, from: data)
        {
            state.hidden = ignored
        }
        rescan()

        // The index also listed files imported from anywhere; keep the ones
        // scanning does not find.
        struct LegacyProfile: Decodable { var configPath: String }
        if let data = try? Data(contentsOf: indexFile),
           let saved = try? JSONDecoder().decode([LegacyProfile].self, from: data)
        {
            let known = Set((profiles + hiddenProfiles).map { Self.canonical($0.path) })
            state.addedFiles = saved.map(\.configPath).filter {
                fm.fileExists(atPath: $0) && !known.contains(Self.canonical($0))
            }
            rescan()
        }

        if let data = try? Data(contentsOf: activeFile),
           let name = try? JSONDecoder().decode(String.self, from: data)
        {
            state.selected = profiles.first { $0.name == name }?.path
        }
        save()
        for file in [ignoredFile, activeFile, indexFile] {
            try? fm.removeItem(at: file)
        }
    }
}
