enum CategoryRefresh {
    static func merge(
        existing: [CategoryResult],
        refreshed: [CategoryResult]
    ) -> [CategoryResult] {
        let refreshedIDs = Set(refreshed.map(\.id))
        return (existing.filter { !refreshedIDs.contains($0.id) } + refreshed)
            .filter { $0.totalSize > 0 || $0.definition.isCommandBased }
            .sorted { $0.totalSize > $1.totalSize }
    }
}
