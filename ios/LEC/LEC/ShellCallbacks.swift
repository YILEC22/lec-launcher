import UIKit
import UniformTypeIdentifiers

/// Swift side of the bridge callback table (crates/lec-bridge, ABI v2).
///
/// Rust/winit owns the event loop; these are the shell services it may
/// call on the main thread: present the system document picker, hold
/// security-scoped access while the engine reads user files, show the
/// terminal error page, run a background task for the save-on-background
/// window, and clipboard access. Lifecycle is not forwarded: winit
/// receives those notifications itself.
///
/// The instance must outlive the process: `context` is an unretained
/// pointer to it, kept alive by the entry point in main.swift.
extension Notification.Name {
    static let lecEngineReady = Notification.Name("lecEngineReady")
}

final class ShellCallbacks: NSObject {
    static let bookmarkKey = "lec.resourcesFolderBookmark"

    private var picker: UIDocumentPickerViewController?
    private var retainedURL: URL?
    private var backgroundTasks: [UInt64: UIBackgroundTaskIdentifier] = [:]
    private var nextTaskID: UInt64 = 1

    func makeTable() -> lec_shell_callbacks {
        lec_shell_callbacks(
            struct_size: UInt32(MemoryLayout<lec_shell_callbacks>.size),
            abi_version: UInt32(LEC_BRIDGE_ABI_VERSION),
            context: Unmanaged.passUnretained(self).toOpaque(),
            present_resource_picker: { context in
                ShellCallbacks.from(context).presentResourcePicker()
            },
            retain_resource_access: { context, path in
                ShellCallbacks.from(context).retainResourceAccess(path: path)
            },
            release_resource_access: { context in
                ShellCallbacks.from(context).releaseResourceAccess()
            },
            present_error: { context, message in
                ShellCallbacks.from(context).presentError(message: message)
            },
            begin_background_task: { context in
                ShellCallbacks.from(context).beginBackgroundTask()
            },
            end_background_task: { context, taskID in
                ShellCallbacks.from(context).endBackgroundTask(taskID)
            },
            clipboard_read: { context, buffer, capacity in
                ShellCallbacks.from(context).clipboardRead(buffer: buffer, capacity: capacity)
            },
            clipboard_write: { context, text in
                ShellCallbacks.from(context).clipboardWrite(text: text)
            },
            present_launcher: { context in
                ShellCallbacks.from(context).presentLauncher()
            },
            engine_ready: { _ in
                NotificationCenter.default.post(
                    name: .lecEngineReady, object: nil)
            })
    }

    private static func from(_ context: UnsafeMutableRawPointer?) -> ShellCallbacks {
        // The entry point guarantees the instance outlives the process.
        Unmanaged<ShellCallbacks>.fromOpaque(context!).takeUnretainedValue()
    }

    private var presenter: UIViewController? {
        // Topmost, not just root: the launcher is a full-screen
        // modal over the winit window, and presenting from root
        // while it is up silently does nothing.
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        guard var top = (windows.first { $0.isKeyWindow }
            ?? windows.first)?.rootViewController
        else { return nil }
        while let presented = top.presentedViewController,
              !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private func presentResourcePicker() -> Int32 {
        guard let presenter else { return 1 }
        // System-native picker, folder only, no copy (see
        // StatusViewController for why not SwiftUI's importer).
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        self.picker = picker
        presenter.present(picker, animated: true)
        return 0
    }

    private func retainResourceAccess(path: UnsafePointer<CChar>?) -> Int32 {
        guard let path else { return 1 }
        releaseResourceAccess()
        let url = URL(fileURLWithPath: String(cString: path))
        // Keep access open until release: the engine reads user files
        // only while this is held.
        guard url.startAccessingSecurityScopedResource() else { return 1 }
        retainedURL = url
        return 0
    }

    private func releaseResourceAccess() {
        retainedURL?.stopAccessingSecurityScopedResource()
        retainedURL = nil
    }

    private var launcher: LauncherViewController?

    /// Portrait launcher home over the landscape engine window, inside
    /// winit's run loop. Enter dismisses it, revealing the engine.
    private func presentLauncher() -> Int32 {
        guard launcher == nil, let presenter else { return 1 }
        let page = LauncherViewController(onEnter: { [weak self] in
            // Previous launch's error has been seen on the home
            // page; entering clears it so it cannot haunt the
            // next launch as a false failure.
            BootLog.clearLastError()
            // Entering the game: dismiss the portrait shell, then
            // put the touch overlay over the landscape engine window.
            self?.launcher?.dismiss(animated: true) {
                if let window = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .flatMap({ $0.windows })
                    .first(where: { $0.isKeyWindow })
                {
                    TouchControlsOverlay.refreshSettings()
                    TouchControlsOverlay.install(in: window)
                }
            }
            self?.launcher = nil
        })
        page.modalPresentationStyle = .fullScreen
        launcher = page
        presenter.present(page, animated: false)
        return 0
    }

    private func presentError(message: UnsafePointer<CChar>?) {
        let text = message.map { String(cString: $0) } ?? "未知错误"
        guard let presenter else {
            NSLog("LEC terminal error: %@", text)
            return
        }
        // Terminal: one engine start per process, so the only way out is
        // restarting the app. Say so instead of offering a fake retry.
        let alert = UIAlertController(
            title: "LEC 无法继续",
            message: "\(text)\n\n请关闭 App 后重新打开。",
            preferredStyle: .alert)
        presenter.present(alert, animated: true)
    }

    private func beginBackgroundTask() -> UInt64 {
        let id = nextTaskID
        nextTaskID += 1
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "lec-save") { [weak self] in
            self?.backgroundTasks.removeValue(forKey: id)
            UIApplication.shared.endBackgroundTask(task)
        }
        guard task != .invalid else { return 0 }
        backgroundTasks[id] = task
        return id
    }

    private func endBackgroundTask(_ id: UInt64) {
        if let task = backgroundTasks.removeValue(forKey: id) {
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    private func clipboardRead(buffer: UnsafeMutablePointer<CChar>?, capacity: Int) -> Int {
        let bytes = Array((UIPasteboard.general.string ?? "").utf8)
        let needed = bytes.count + 1
        guard let buffer, capacity >= needed else { return needed }
        for (index, byte) in bytes.enumerated() {
            buffer[index] = CChar(bitPattern: byte)
        }
        buffer[bytes.count] = 0
        return needed
    }

    private func clipboardWrite(text: UnsafePointer<CChar>?) -> Int32 {
        guard let text else { return 1 }
        UIPasteboard.general.string = String(cString: text)
        return 0
    }

    private func provideResources(path: String?) {
        #if LEC_BRIDGE_LINKED
        if let path {
            _ = path.withCString { lec_shell_provide_resources($0) }
        } else {
            _ = lec_shell_provide_resources(nil)
        }
        #endif
    }
}

extension ShellCallbacks: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController,
        didPickDocumentsAt urls: [URL]
    ) {
        picker = nil
        guard let url = urls.first else {
            provideResources(path: nil)
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        // No .minimalBookmark: it may not carry the security-scoped
        // access the picker granted.
        if let data = try? url.bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        {
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        provideResources(path: url.path)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        picker = nil
        provideResources(path: nil)
    }
}
