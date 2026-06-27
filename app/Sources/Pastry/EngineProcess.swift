import Foundation

/// Launches and supervises the Python engine, or adopts one already running.
///
/// On `start()` it first pings the socket: if the engine is already up (e.g. the
/// user ran it by hand) we adopt it and leave it alone on quit. Otherwise we
/// spawn it ourselves and tear it down when the app exits. Which interpreter we
/// spawn depends on the layout:
///   • a shipped DMG embeds Python + the engine + its deps under
///     `Contents/Resources`, so we run that self-contained interpreter — no
///     virtualenv, no network, no Command Line Tools required;
///   • running from the source checkout, we prefer the project's
///     `.venv/bin/python` (falling back to `uv run`).
/// Spawning directly (rather than via a shell) means a plain `terminate()`
/// delivers SIGTERM straight to the engine.
@MainActor
final class EngineProcess {
    enum Status {
        case starting
        case running
        case stopped

        var menuLabel: String {
            switch self {
            case .starting: return "Engine: starting…"
            case .running: return "Engine: running"
            case .stopped: return "Engine: not running"
            }
        }
    }

    let client: EngineClient

    private(set) var status: Status = .stopped {
        didSet { onStatusChange?(status) }
    }
    var onStatusChange: ((Status) -> Void)?

    private let projectRoot: URL
    private var process: Process?
    private var ownsProcess = false
    private var readiness: Task<Void, Never>?

    init() {
        self.projectRoot = Self.resolveProjectRoot()
        self.client = EngineClient(socketPath: Self.socketURL.path)
    }

    func start() {
        status = .starting
        readiness?.cancel()
        readiness = Task { await self.bringUp() }
    }

    func stop() {
        readiness?.cancel()
        if ownsProcess, let process, process.isRunning {
            process.terminate()
        }
        process = nil
        status = .stopped
    }

    /// Stop the engine and bring a fresh one up, so config changes (e.g.
    /// retention limits) take effect. The short delay lets the old process
    /// release its socket before we re-probe and respawn.
    func restart() {
        stop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.start()
        }
    }

    private func bringUp() async {
        if await client.ping() {
            ownsProcess = false
            status = .running
            return
        }
        spawn()
        await waitUntilReady()
    }

    private func spawn() {
        let process = Process()
        process.standardOutput = logHandle()
        process.standardError = process.standardOutput

        if let bundled = Self.bundledEngine() {
            // Self-contained app: run the embedded interpreter against the
            // bundled engine + deps, and point it at the shipped model so the
            // first search needs no download.
            process.currentDirectoryURL = bundled.resources
            process.executableURL = bundled.python
            process.arguments = ["-m", "engine", "run"]
            var env = ProcessInfo.processInfo.environment
            env["PYTHONPATH"] = "\(bundled.sitePackages.path):\(bundled.resources.path)"
            env["PASTRY_BUNDLED_MODEL"] = bundled.model.path
            process.environment = env
        } else {
            process.currentDirectoryURL = projectRoot
            let venvPython = projectRoot.appendingPathComponent(".venv/bin/python")
            if FileManager.default.isExecutableFile(atPath: venvPython.path) {
                process.executableURL = venvPython
                process.arguments = ["-m", "engine", "run"]
            } else {
                // Fall back to uv via a login shell so PATH resolves it.
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-lc", "exec uv run python -m engine run"]
            }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.handleExit() }
        }

        do {
            try process.run()
            self.process = process
            ownsProcess = true
        } catch {
            NSLog("Pastry: failed to launch engine: \(error)")
            status = .stopped
        }
    }

    private func waitUntilReady() async {
        // The engine needs a couple of seconds to import ChromaDB before its
        // socket comes up; poll until it answers or we give up.
        for _ in 0..<60 {
            if Task.isCancelled { return }
            if await client.ping() {
                status = .running
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if status == .starting { status = .stopped }
    }

    private func handleExit() {
        process = nil
        if status != .stopped { status = .stopped }
    }

    private func logHandle() -> FileHandle? {
        let url = Self.socketURL.deletingLastPathComponent().appendingPathComponent("engine.log")
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        return try? FileHandle(forWritingTo: url)
    }

    // MARK: - Locations

    static var socketURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pastry/engine.sock")
    }

    /// Paths to the engine embedded in a shipped app bundle, or nil when running
    /// from a source checkout (where the engine lives in the repo beside `.venv`).
    private struct BundledEngine {
        let python: URL
        let resources: URL
        let sitePackages: URL
        let model: URL
    }

    private static func bundledEngine() -> BundledEngine? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let python = resources.appendingPathComponent("python/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: python.path) else { return nil }
        return BundledEngine(
            python: python,
            resources: resources,
            sitePackages: resources.appendingPathComponent("site-packages"),
            model: resources.appendingPathComponent("model/onnx")
        )
    }

    private static func resolveProjectRoot() -> URL {
        if let override = UserDefaults.standard.string(forKey: "EngineProjectRoot") {
            return URL(fileURLWithPath: override)
        }
        // Pastry.app is built into <root>/app/, so the engine project root is
        // the bundle's grandparent directory.
        return Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
