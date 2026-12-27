import Foundation

#if os(macOS)
    import Security
#endif

/// Shared storage is optional. Resolve it once for this process, after
/// verifying that this build has permission to use the configured group.
nonisolated enum GroupContainer {
    static let url: URL? = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "CardstockAppGroup") as? String,
            !group.isEmpty, !group.contains("$"), !group.contains("/")
        else { return nil }
        #if os(macOS)
            // FileManager can construct a plausible path even for an unsigned
            // Mac build. Check membership before attempting any filesystem I/O.
            guard let task = SecTaskCreateFromSelf(nil),
                let groups = SecTaskCopyValueForEntitlement(
                    task, "com.apple.security.application-groups" as CFString, nil) as? [String],
                groups.contains(group)
            else { return nil }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }()
}
