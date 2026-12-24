import SwiftUI

/// The question before the movies only the regia has leave the phone.
struct MoviesToFree {
    var isOpen = false
    /// Those it is about: more may come while it is open.
    private(set) var ids: [UUID] = []

    @MainActor
    mutating func ask(_ host: CameraHost) {
        ids = host.waitingForCopy
        isOpen = true
    }
}

extension View {
    func freesMovies(_ host: CameraHost, _ movies: Binding<MoviesToFree>) -> some View {
        let ids = movies.wrappedValue.ids
        return confirmationDialog(
            CameraWords.freeTitle(ids.count), isPresented: movies.isOpen, titleVisibility: .visible
        ) {
            Button("Cancella dal telefono", role: .destructive) { Task { await host.freeWaitingForCopy(ids) } }
            Button("Tienili sul telefono", role: .cancel) {}
        } message: {
            Text(CameraWords.freeText(ids.count))
        }
    }
}
