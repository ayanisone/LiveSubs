import AppKit
import Foundation

/// Dev reload: if the source folder's build.json changes,
/// rebuild from source and relaunch. Also backs the "Rebuild from Source" menu item.
final class SelfUpdater {
    let sourceDir: String?
    private var stamp: Date?
    private var timer: Timer?
    private var building = false

    init() {
        sourceDir = Bundle.main.object(forInfoDictionaryKey: "LiveSubsSourceDir") as? String
        stamp = modified()
        if sourceDir != nil {
            timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.check() }
        }
    }

    var canRebuild: Bool {
        guard let dir = sourceDir else { return false }
        return FileManager.default.fileExists(atPath: dir + "/build.sh")
    }

    private func modified() -> Date? {
        guard let dir = sourceDir,
              let attrs = try? FileManager.default.attributesOfItem(atPath: dir + "/build.json") else { return nil }
        return attrs[.modificationDate] as? Date
    }

    private func check() {
        guard !building, let m = modified() else { return }
        if let s = stamp, m > s {
            stamp = m
            rebuild()
        } else if stamp == nil {
            stamp = m
        }
    }

    func rebuild() {
        guard let dir = sourceDir, canRebuild, !building else { return }
        building = true
        Controller.shared.reportStatus("Rebuilding from source…", error: false)
        let quoted = "'" + dir.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "cd \(quoted) && /bin/bash build.sh --from-app"]
        p.terminationHandler = { proc in
            DispatchQueue.main.async {
                self.building = false
                if proc.terminationStatus == 0 {
                    NSApp.terminate(nil)   // build.sh reopens the new copy
                } else {
                    Controller.shared.reportStatus("Rebuild failed: see build.log in the source folder", error: true)
                }
            }
        }
        do {
            try p.run()
        } catch {
            building = false
            Controller.shared.reportStatus("Couldn't run build.sh: \(error.localizedDescription)", error: true)
        }
    }
}
