import FileProvider
import SwiftUI

@MainActor
enum AttachmentDomains {
    // Serialize registration with logout and account switches. Re-read the desired
    // domain after each suspension so an old login cannot replace a newer one.
    private static var pending: Task<Void, Error>?

    @discardableResult
    static func reconcile() -> Task<Void, Error> {
        let previous = pending
        let task = Task {
            _ = await previous?.result
            for domain in try await NSFileProviderManager.domains() {
                let key = domain.identifier.rawValue
                if key.hasPrefix("photos-"), key != AppGroup.loadAccess()?.filesDomain {
                    try await NSFileProviderManager.remove(domain)
                }
            }
            if let key = AppGroup.loadAccess()?.filesDomain {
                let domain = NSFileProviderDomain(identifier: .init(key), displayName: "HomeRoll")
                try await NSFileProviderManager.add(domain)
                try await NSFileProviderManager(for: domain)?.signalEnumerator(for: .workingSet)
            }
        }
        pending = task
        return task
    }
}

struct AttachmentSettings: View {
    @State private var enabled = AppGroup.loadAccess()?.filesDomain != nil
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { enabled }, set: change)) {
                Label(String(localized: "Show HomeRoll in Files", table: "Attachments"), systemImage: "folder")
            }
            .disabled(busy)
            if failed {
                Text(String(localized: "Couldn’t update Files.", table: "Attachments")).foregroundStyle(.secondary)
                Button(String(localized: "Retry", table: "Attachments")) { change(enabled) }
            }
        } footer: {
            Text(String(localized: "Browse photos in Files and Mail. Selected photos are saved as JPEG copies without location data. Files may cache copies.", table: "Attachments"))
        }
    }

    private func change(_ value: Bool) {
        WidgetFeeder.syncAccess()
        guard var access = AppGroup.loadAccess() else { failed = true; return }
        enabled = value
        busy = true
        failed = false
        access.filesDomain = value ? (access.filesDomain ?? "photos-" + UUID().uuidString) : nil
        AppGroup.saveAccess(access)
        Task {
            defer { busy = false }
            do {
                guard AppGroup.loadAccess() == access else { throw CocoaError(.fileWriteUnknown) }
                try await AttachmentDomains.reconcile().value
            } catch {
                failed = true
                enabled = AppGroup.loadAccess()?.filesDomain != nil
            }
        }
    }
}
