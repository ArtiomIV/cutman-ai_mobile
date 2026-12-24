import Foundation

/// «Crea il tuo LUT».
extension CameraController {
    /// Shows a recipe on the right half, at every move of a slider. Computed
    /// away from the main thread; when they come faster than they are made, the
    /// ones in between are skipped and the last one is always shown.
    /// - Parameter lutID: the LUT to start from; `nil` = from zero.
    public func preview(_ recipe: LUTRecipe, from lutID: String?) {
        wantedRecipe = (recipe, lutID.flatMap(environment.table))
        guard cooking == nil else { return }
        cooking = Task { [weak self] in
            while let next = self?.wantedRecipe {
                self?.wantedRecipe = nil
                let table = await Self.cook(next.recipe, from: next.base)
                guard !Task.isCancelled else { return }
                self?.show(candidate: table)
            }
            self?.cooking = nil
        }
    }

    /// «Salva e usa». The preview goes away when it is saved; when it is
    /// refused (the name) everything stays as it is.
    @discardableResult
    public func save(
        _ recipe: LUTRecipe, from lutID: String?, named name: String, use: Bool = true
    ) async throws(LUTError) -> LUTItem {
        let table = await Self.cook(recipe, from: lutID.flatMap(environment.table))
        let item = try await saveLUT(table, named: name, origin: .created, use: use)
        preview(nil)
        return item
    }

    /// A recipe still being made must not come back.
    func stopCooking() {
        cooking?.cancel()
        cooking = nil
        wantedRecipe = nil
    }

    private nonisolated static func cook(_ recipe: LUTRecipe, from base: CubeLUT?) async -> CubeLUT {
        await Task.detached(priority: .userInitiated) { recipe.table(from: base) }.value
    }
}
