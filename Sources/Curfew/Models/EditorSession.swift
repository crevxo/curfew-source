import Foundation
import SwiftUI

/// Lets the sidebar know the editor has unsaved edits, and gives it a way to act on
/// them.
///
/// The draft being edited belongs to the editor, but the decision to navigate away
/// is made in the sidebar. Rather than hoist the whole draft up a level, the editor
/// publishes just the two facts the sidebar needs: whether anything is unsaved, and
/// how to save or discard it.
@MainActor
final class EditorSession: ObservableObject {
    @Published var hasChanges = false
    @Published var canSave = false
    @Published var appName = ""

    var save: () -> Void = {}
    var discard: () -> Void = {}

    func clear() {
        hasChanges = false
        canSave = false
        appName = ""
        save = {}
        discard = {}
    }
}
