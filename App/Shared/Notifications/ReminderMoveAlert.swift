import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension View {
    /// Asks before a reminder's **Move to Tomorrow** changes the task (issue #44), in the window
    /// in use (``SwiftUI/View/tracksRequestWindow()``), and stores the move with that window's
    /// Undo.
    /// - Parameter isBlocked: A sheet of the window is open: the question waits until it is
    ///   closed, since an alert can't show over it from here.
    func reviewsReminderMoves(in lists: TaskLists, isBlocked: Bool = false) -> some View {
        modifier(ReviewsReminderMoves(responses: AppReminders.shared.responses, lists: lists, isBlocked: isBlocked))
    }
}

private struct ReviewsReminderMoves: ViewModifier {
    let responses: ReminderResponseHandler
    let lists: TaskLists
    let isBlocked: Bool

    @State private var review: ReminderMoveReview?
    @State private var showsUnchanged = false
    @Environment(\.takesRequests) private var takesRequests
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.presentationTracker) private var presentations
    #endif

    private var canAsk: Bool {
        #if os(iOS)
        let isCovered = presentations?.isCovered ?? false
        #else
        let isCovered = false
        #endif
        return takesRequests && !isBlocked && !isCovered && review == nil && !showsUnchanged
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: responses.router.pendingMove, initial: true) { take() }
            .onChange(of: canAsk) { take() }
            // Answered in another window, or the account closed.
            .onChange(of: responses.router.openMoves) { _, open in
                if let review, !open.contains(review) { self.review = nil }
            }
            .alert(
                title(of: review), isPresented: Binding(get: { review != nil }, set: { if !$0 { review = nil } }),
                presenting: review
            ) { review in
                Button {
                    confirm(review)
                } label: {
                    Text("Move to Tomorrow", tableName: "Reminders")
                }
                .keyboardShortcut(.defaultAction)
                Button(role: .cancel) {
                    responses.router.cancelMove(review)
                } label: {
                    Text("Cancel", tableName: "Reminders")
                }
            } message: { review in
                let due = review.dueText(calendar: calendar, locale: locale)
                Text("New due date: \(due)", tableName: "Reminders")
            }
            .alert(Text("The task was not moved", tableName: "Reminders"), isPresented: $showsUnchanged) {
            } message: {
                Text("It has changed since you were asked. Check its due date and try again.", tableName: "Reminders")
            }
            #if os(iOS)
            .coversWindow(while: review != nil || showsUnchanged)
            #endif
    }

    private func title(of review: ReminderMoveReview?) -> Text {
        guard let title = review?.title else {
            return Text("Move this task to tomorrow?", tableName: "Reminders")
        }
        return Text("Move “\(title)” to tomorrow?", tableName: "Reminders")
    }

    private func take() {
        guard canAsk, let next = responses.router.takeMove(for: lists.owner) else { return }
        review = next
    }

    private func confirm(_ review: ReminderMoveReview) {
        Task {
            let outcome = await responses.confirmMove(review, in: lists.owner) { command in
                await lists.undo.perform(command, action: .scheduled(.tomorrow))
            }
            if outcome == .changed { showsUnchanged = true }
        }
    }
}
