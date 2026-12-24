#if DEBUG
    import SwiftUI
    import UmbrafoldCore

    /// Takes the pictures for the README, with real syncs of made-up folders. Only in debug builds.
    @MainActor
    enum Screenshots {
        static func takeIfAsked() -> Bool {
            let arguments = CommandLine.arguments
            guard let index = arguments.firstIndex(of: "--screenshots"), index + 1 < arguments.count else {
                return false
            }
            Task {
                do { try await take(into: URL(filePath: arguments[index + 1])) } catch { print(error) }
                NSApp.terminate(nil)
            }
            return true
        }

        private static func take(into folder: URL) async throws {
            let files = FileManager.default
            let root = "/private/tmp/Umbrafold", drive = root + "/CloudStorage/CloudDrive"
            try? files.removeItem(atPath: root)
            defer { try? files.removeItem(atPath: root) }
            for path in ["Projects", "Photos", "Notes"] {
                try files.createDirectory(atPath: "\(root)/\(path)", withIntermediateDirectories: true)
                files.createFile(atPath: "\(root)/\(path)/file", contents: Data())
            }
            for path in ["Projects", "Notes"] {
                try files.createDirectory(atPath: "\(drive)/\(path)", withIntermediateDirectories: true)
            }
            for number in 0..<612 { files.createFile(atPath: "\(drive)/Notes/\(number)", contents: Data()) }

            var settings = Settings()
            settings.pairs = [
                SyncPair(source: root + "/Projects", destination: drive + "/Projects"),
                SyncPair(source: root + "/Photos", destination: "/Volumes/Backup Disk/Photos"),
                SyncPair(source: root + "/Notes", destination: drive + "/Notes"),
            ]
            let store = SettingsStore(file: URL(filePath: root + "/settings.json"))
            try store.save(settings)
            let model = AppModel(store: store)
            model.start()
            try await Task.sleep(for: .seconds(2))

            let panel = PanelView(model: model, opened: settings.pairs[0].id)
            try await picture(of: panel, dark: false, to: folder.appending(path: "panel-light.png"))
            try await picture(of: panel, dark: true, to: folder.appending(path: "panel-dark.png"))
            NSApp.appearance = NSAppearance(named: .aqua)
            SettingsWindow.show(model)
            try await Task.sleep(for: .seconds(1))
            if let window = NSApp.windows.first(where: { $0.title == "Umbrafold Settings" }) {
                try save(window.contentView!.superview!, to: folder.appending(path: "settings.png"))
            }
            model.stop()
        }

        private static func picture(of view: some View, dark: Bool, to file: URL) async throws {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: 100, y: 100), size: host.fittingSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFrontRegardless()
            try await Task.sleep(for: .seconds(1))
            try save(host, to: file)
            window.close()
        }

        private static func save(_ view: NSView, to file: URL) throws {
            // Always at double resolution, whatever the display.
            guard
                let image = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(view.bounds.width) * 2,
                    pixelsHigh: Int(view.bounds.height) * 2,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            else { return }
            image.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: file)
        }
    }
#endif
