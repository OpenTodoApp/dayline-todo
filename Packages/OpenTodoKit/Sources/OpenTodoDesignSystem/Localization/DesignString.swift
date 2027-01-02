/// Every user-visible string of the design system.
///
/// The raw value is the key in `Resources/Localizable.xcstrings` and, for almost every
/// string, also the English text (a format string where the text has placeholders).
/// A key made only of placeholders and punctuation gets a semantic key instead,
/// because Xcode cannot derive a string symbol from it; its English text is
/// ``defaultValue``. Keeping
/// all keys in one enum lets the tests check, on every platform, that the String
/// Catalog has one entry for each key in every supported language.
///
/// Wording follows docs/design.md wherever the brief gives it.
enum DesignString: String, CaseIterable, Sendable {
    // MARK: Completion
    case complete = "Complete"
    case markAsNotDone = "Mark as Not Done"
    case completed = "Completed"
    /// The state of a skipped occurrence record, in its row and for VoiceOver (issue #417).
    case skipped = "Skipped"
    /// Reopens a skipped occurrence record: the occurrence is open again on its date.
    case undoSkip = "Undo Skip"

    // MARK: Action feedback
    case completedTask = "Completed: %@"
    case reopenedTask = "Marked as not done: %@"
    case restoredTask = "Restored: %@"
    case restoredTasks = "Restored %lld tasks"
    case undidAction = "Undid: %@"
    case redidAction = "Redid: %@"
    case watchSaveFailed = "The change couldn't be saved on Apple Watch."

    // MARK: Due dates
    case today = "Today"
    case tomorrow = "Tomorrow"
    case yesterday = "Yesterday"
    /// The argument is a formatted time.
    case todayAtTime = "Today, %@"
    /// The argument is a formatted time.
    case tomorrowAtTime = "Tomorrow, %@"
    /// The argument is a formatted time.
    case yesterdayAtTime = "Yesterday, %@"
    /// A formatted date (or weekday) and a formatted time. English: "%1$@, %2$@".
    case dateAtTime = "due.dateAtTime"
    case overdueSinceYesterday = "Overdue since yesterday"
    /// The argument is a number of days, at least 2.
    case overdueForDays = "Overdue for %lld days"
    /// Under the Overdue heading, which already says "overdue". The argument is a number
    /// of days, at least 2.
    case overdueGroupDaysAgo = "%lld days ago"
    /// Under the Overdue heading. The argument is a short weekday.
    case overdueGroupSince = "Since %@"
    /// A project's progress ring for VoiceOver. The argument is a formatted percentage.
    case projectProgress = "%@ complete"
    /// A parent's subtasks for VoiceOver, shown as "1/3" (audit H-11). The arguments are
    /// the done subtasks and all of them.
    case subtaskProgress = "%lld of %lld done"
    /// The short form of "Overdue since yesterday", for a row too narrow for the full
    /// text (``DuePresentation/shortText``).
    case overdueShortOneDay = "1 day overdue"
    /// The short form of "Overdue for %lld days". The argument is at least 2.
    case overdueShortDays = "%lld days overdue"
    /// A formatted wall time and a place, for a due in another time zone.
    case timeInZone = "%1$@ in %2$@"
    /// VoiceOver prefix for a due date that is not overdue.
    case dueAccessibility = "Due: %@"

    // MARK: Deadlines
    /// A deadline under the heading of its own day, which names the day.
    case deadline = "Deadline"
    case deadlineToday = "Deadline today"
    case deadlineTomorrow = "Deadline tomorrow"
    /// The argument is a number of days, 2 to 6.
    case deadlineInDays = "Deadline in %lld days"
    /// The argument is a formatted date ("Fri 20 Mar").
    case deadlineOnDate = "Deadline %@"
    /// The deadline of a done task was yesterday.
    case deadlineYesterday = "Deadline yesterday"
    case deadlinePassedYesterday = "Deadline passed yesterday"
    /// The argument is a number of days, at least 2.
    case deadlinePassedDaysAgo = "Deadline passed %lld days ago"
    /// Short forms without the word "Deadline", for a row too narrow for the full text
    /// (``DeadlinePresentation/shortText``): `flag.checkered` stands for it there, and
    /// VoiceOver still reads the full text. The argument is a number of days, 2 to 6.
    /// A short form is also what wraps at the largest text sizes, so its words must stay
    /// short: German says "verpasst", as "verstrichen" alone is wider than the row's text
    /// column there and broke in two (issue #225).
    case deadlineShortInDays = "In %lld days"
    case deadlineShortPassedYesterday = "Passed yesterday"
    /// The argument is a number of days, at least 2.
    case deadlineShortPassedDaysAgo = "Passed %lld days ago"

    // MARK: Time sectors (issue #188; upstream web/src/lib/sectorNames.ts wording)
    case sectorThisWeek = "This week"
    case sectorNextWeek = "Next week"
    case sectorThisMonth = "This month"
    case sectorNextMonth = "Next month"
    case sectorThisQuarter = "This quarter"
    case sectorNextQuarter = "Next quarter"
    /// The planned group of sectors whose period has ended.
    case sectorCarriedOver = "Carried over"
    /// The planned group after Next quarter.
    case sectorLater = "Later"
    /// An ISO week of the current year. The argument is the week number.
    case sectorWeek = "Week %lld"
    /// An ISO week of another year: the week number and the ISO week-numbering year (as
    /// text, so it is never grouped as "2,027").
    case sectorWeekOfYear = "Week %1$lld, %2$@"
    /// A quarter: its number and its year (as text).
    case sectorQuarter = "Q%1$lld %2$@"
    /// A carried-over week sector. The argument is the week number.
    case sectorFromWeek = "From week %lld"
    /// A carried-over month or quarter. The argument is its name ("September", "Q3 2026").
    case sectorFromPeriod = "From %@"
    /// VoiceOver: the sector's name ("Next week, Week 12") and its dates ("16–22 Mar").
    case sectorAccessibility = "Time sector: %1$@ (%2$@)"
    /// VoiceOver for a carried-over sector: its own name and its dates.
    case sectorCarriedOverAccessibility = "Time sector: %1$@ (%2$@), carried over"

    // MARK: Task row
    /// VoiceOver text for the notes preview under a task's title. The argument is the
    /// start of the notes as plain text.
    case notesAccessibility = "Notes: %@"

    // MARK: Notes in the task detail (issues #391, #401)
    /// In place of a note that is end-to-end encrypted; the ciphertext is never shown.
    case notesEncrypted = "Encrypted note"
    /// In place of a task title that is end-to-end encrypted, in the task detail.
    case titleEncrypted = "Encrypted title"
    /// VoiceOver action on the formatted notes: opens the raw text for editing.
    case notesEdit = "Edit Notes"
    /// VoiceOver text for a checked box of a checklist in the notes.
    case notesChecked = "Checked"
    /// VoiceOver text for an empty box of a checklist in the notes.
    case notesUnchecked = "Not checked"
    /// VoiceOver text for the project of a task.
    case projectAccessibility = "Project: %@"

    // MARK: Encrypted names of projects, sections and labels (issue #32)
    /// In place of a project name that is end-to-end encrypted; the ciphertext is never
    /// shown (``StructureNamePresentation``).
    case projectNameEncrypted = "Encrypted project"
    /// In place of a section name that is end-to-end encrypted.
    case sectionNameEncrypted = "Encrypted section"
    /// In place of a label name that is end-to-end encrypted.
    case labelNameEncrypted = "Encrypted label"
    /// Where an encrypted name would be edited: why there is no name field.
    case encryptedNameExplanation =
        "This name is end-to-end encrypted, so it can't be shown or changed here. Rename it in the OpenTodo web app."
    /// The title of the explanation a Rename action shows for an encrypted name.
    case encryptedNameRenameTitle = "Can't Rename"
    /// The button that closes that explanation.
    case encryptedNameOK = "OK"
    /// VoiceOver text for the assignee of a task in a shared project (issue #159). The
    /// argument is the member's name.
    case assigneeAccessibility = "Assigned to %@"
    /// VoiceOver text for a task in a shared project that is assigned to the user
    /// (issue #397): the row shows their picture or initial and no name.
    case assignedToYouAccessibility = "Assigned to you"
    /// VoiceOver text for the labels of a task. The argument is the label names,
    /// separated by commas.
    case labelsAccessibility = "Labels: %@"
    /// The chip for labels beyond the first two. The argument is their number.
    /// English: "+%lld".
    case labelOverflow = "labels.overflow"
    /// Priority 1 to 3 as a short text, shown with Differentiate Without Color.
    case priorityShort = "P%lld"
    /// VoiceOver text for priority 1 to 3.
    case priorityAccessibility = "Priority %lld"

    // MARK: Sync status
    case synced = "Synced"
    /// A change not sent yet (``SyncState/notSynced``).
    case waitingToSync = "Waiting to sync"
    /// A change whose sending failed (``SyncState/failed(_:)``).
    case notSynced = "Not synced"
    case savedOnWatch = "Saved on Watch"
    case sentToPhone = "Sent to iPhone"
    case changeRefused = "Change refused"
    case refusedGeneric = "The server refused this change."
    case refusedForbidden = "You don't have permission to make this change."
    case refusedInvalid = "The server didn't accept this value."
    /// `not_a_member` (issue #159): the assignee is not a member of the task's shared
    /// project.
    case refusedNotAMember = "This person isn't a member of the project."
    /// `scope_change` (issue #159): a task cannot move into or out of a shared project.
    case refusedScopeChange = "A task can't move into or out of a shared project."

    // MARK: Errors
    case offlineTitle = "You're offline"
    case offlineMessage = "Your changes stay on this device and sync when you're back online."
    /// Offline during the sign-in, when nothing waits to sync yet.
    case offlineSignInMessage = "Connect to the internet to reach your server."
    case certificateTitle = "Can't connect to your server securely"
    case certificateMessage = "Its certificate couldn't be verified. Check the certificate on the server and the date on this device. A public Wi-Fi sign-in page can also cause this."
    case unreachableTitle = "Your server isn't reachable right now"
    case localDataKept = "Your local data stays on this device."
    case timeoutTitle = "Your server is taking too long to respond"
    case changesKept = "Your changes are kept and will be sent again."
    case accessGateTitle = "This server is protected by Cloudflare Access"
    case accessGateMessage = "Sign in with Cloudflare Access, or use a service token if you have one."
    case signInAgainTitle = "Sign in again"
    case accessExpiredMessage = "Your Cloudflare Access session has expired. Drafts and unsent changes are kept."
    case tokenExpiredMessage = "Your OpenTodo token is no longer valid. Drafts and unsent changes are kept."
    /// "Sign in again" for an encrypted account whose setting 1.0 dropped (issue #81). The token
    /// may still work, so this says nothing about it.
    case encryptionUnconfirmedMessage = "Dayline needs to confirm this account's encryption again. Your data on this device is kept."
    case accessDeniedTitle = "Your account doesn't have access to this server"
    case challengeTitle = "Cloudflare is blocking the app"
    case challengeMessage = "Note for the server owner: add a WAF skip rule for the OpenTodo API paths."
    case unauthorizedTitle = "This token isn't valid"
    case unauthorizedMessage = "Copy the API token from the OpenTodo web app and paste it again."
    /// The server refused a sign-in check that runs before the user enters an API token.
    case requestRefusedTitle = "Your server refused the request"
    case requestRefusedMessage = "Check the server address and try again. You enter your API token in a later step."
    case insufficientScopeTitle = "This token can't sync"
    case insufficientScopeMessage =
        "Create a token with Full access for all workspaces in OpenTodo and paste it here. Unsent changes are kept."
    case rateLimitedTitle = "Too many requests right now"
    case rateLimitedMessage = "Dayline tries again shortly. Your changes are kept."
    case serverErrorTitle = "Your server ran into a problem"
    /// The argument is an HTTP status code.
    case httpStatus = "HTTP status %lld"
    case unsupportedVersionTitle = "This server version isn't supported"
    case unsupportedVersionMessage = "Dayline needs a newer server version."
    /// The argument is a version string as the server reports it.
    case serverVersion = "Server version: %@"
    /// The argument is a version string.
    case minimumVersion = "Minimum version: %@"
    case unreadableResponseTitle = "The server's response couldn't be read"
    case unreadableResponseMessage = "Your changes are kept. The server may need an update."
    /// The argument is a Cloudflare `cf-ray` ID.
    case rayID = "Cloudflare Ray ID: %@"

    // MARK: Storage notices (security review S02, S03, S10)
    case storeUnavailableTitle = "Your sign-in couldn't be loaded"
    case storeUnavailableMessage = "This device's storage isn't available right now. Nothing was deleted. Try again, or quit the app and open it again."
    case credentialsUnavailableTitle = "Your sign-in couldn't be read"
    case credentialsUnavailableMessage = "This device's Keychain can't be read right now, so nothing is synced. You're still signed in and nothing was deleted. Unlock the device and try again."
    case signOutInterruptedTitle = "You're still signed in"
    case signOutInterruptedMessage = "Widgets and sharing may be unavailable. Choose Retry to review what signing out would remove."
    case signOutUnfinishedTitle = "Sign-out isn't finished"
    case signOutUnfinishedMessage = "Some data of the signed-out account couldn't be deleted from this device yet. It's deleted as soon as that's possible."
    case signingProblemTitle = "This version can't save your sign-in"
    case signingProblemMessage = "It was built without access to the Keychain. You stay signed in until you quit the app. Install a current version to stay signed in."
    case signInNotSavedTitle = "Your sign-in couldn't be saved"
    case signInNotSavedMessage = "You stay signed in until you quit the app. After that, you need to sign in again."

    // MARK: Unavailable database (issue #28)
    case databaseOpenFailedTitle = "Your tasks on this device can't be opened"
    case databaseOpenFailedMessage = "Dayline can't read its copy of your tasks right now. You're still signed in and nothing was deleted. Unlock the device, free up some storage and try again."
    case databaseMigrationFailedTitle = "Your tasks couldn't be prepared for this version"
    case databaseMigrationFailedMessage = "The copy on this device is unchanged and nothing was deleted. You're still signed in. Try again, or quit Dayline and open it again."
    case databaseNewerSchemaTitle = "Your tasks were saved by a newer version of Dayline"
    case databaseNewerSchemaMessage = "This version can't read them and leaves them unchanged. Nothing was deleted. Update Dayline on this device, then try again."
    /// Exactly one unsent change was counted in the database.
    case databaseUnsentChange = "1 change on this device hasn't been sent to your server yet. It's kept."
    /// The argument is the number of unsent changes counted in the database, at least 2.
    case databaseUnsentChanges = "%lld changes on this device haven't been sent to your server yet. They're kept."

    // MARK: Error actions
    case retry = "Retry"
    case signIn = "Sign In"
    case useServiceToken = "Use Service Token"
    case signInWithAnotherAccount = "Sign In with Another Account"
    case pasteTokenAgain = "Paste Token Again"

    // MARK: Empty states
    case finishedToday = "All done for today."
    case emptyTodayTitle = "Nothing planned for today"
    case emptyTodayMessage = "Tasks due today show up here."
    case inboxZeroTitle = "Inbox zero"
    case inboxZeroMessage = "Tasks without a project land here."
    case addTask = "Add Task"

    // MARK: Quick add
    case newTaskPlaceholder = "New task"

    // MARK: Onboarding (issue #193)
    case onboardingWelcomeTitle = "Welcome to Dayline"
    case onboardingWelcomeMessage =
        "A native app for the tasks on your own OpenTodo server, on iPhone, iPad, Mac and Apple Watch."
    case onboardingPrivacyTitle = "Your server, your data"
    case onboardingPrivacyDetail = "Dayline talks only to your own OpenTodo server. No account with us, no tracking."
    case onboardingOfflineTitle = "Works offline"
    case onboardingOfflineDetail = "Your tasks stay on this device and sync when your server is reachable."
    case onboardingCaptureTitle = "Capture in one step"
    case onboardingCaptureDetail = "Add a task in a few words. Project, date and details can come later."
    case onboardingContinue = "Continue"
    case onboardingDone = "Done"
    case onboardingConnectTitle = "Your OpenTodo Server"
    case onboardingConnectMessage =
        "Dayline has no service of its own. It connects to an OpenTodo server that you, or someone you trust, runs."
    case onboardingConnectDetail =
        "To sign in, you need the server's address and an API token from the OpenTodo web app."
    case onboardingConnectServer = "Connect a Server"
    case onboardingTryDemo = "Try the Demo Data"
    case onboardingDemoFootnote = "Sample tasks on this device only. Nothing is sent anywhere."
    case onboardingDemoTitle = "The Demo Data Is Ready"
    case onboardingDemoMessage =
        "Dayline shows sample tasks and projects. They stay on this device, and changes to them aren't kept when Dayline quits."
    case onboardingDemoDetail = "Connect your own server any time in Settings."
    case onboardingStartDemo = "Get Started"
    case onboardingClose = "Close"
    case onboardingPrivacyPolicy = "Privacy Policy"

    // MARK: Comments (issue #159)
    case comments = "Comments"
    /// The author of the signed-in account's own comments.
    case commentByYou = "You"
    /// The author of a comment by another account, while this client knows no name for it.
    case commentByMember = "Team member"
    /// A guest's reply through a task page; the argument is the name the guest typed.
    case commentByGuest = "%@ (guest)"
    /// The placeholder of a deleted comment that keeps its place in a thread.
    case commentDeleted = "Comment deleted"
    /// A comment whose body is end-to-end encrypted.
    case commentEncrypted = "Encrypted comment"
    /// Beside the time of a comment its author changed.
    case commentEdited = "edited"
    /// VoiceOver prefix of a reply in a thread.
    case commentReply = "Reply"
    case commentsEmpty = "No comments yet"
    case commentPlaceholder = "Add a comment"
    case commentSend = "Send"
    case commentDelete = "Delete Comment"
    /// VoiceOver's action for a link in a comment (audit H-12). The argument is the link's
    /// text.
    case commentOpenLink = "Open Link: %@"
    case commentTooLong = "This comment is too long to send."
    /// A comment of this device the server has not confirmed yet.
    case commentSending = "Sending…"
    /// A comment of this device that could not be sent yet (offline, signed out).
    case commentNotSent = "Not sent yet"
    /// A comment the server refused for good; it disappears from the thread.
    case commentRefused = "Your comment wasn't accepted by the server."
    /// The task's title is end-to-end encrypted, so a comment would need an encrypted body.
    case commentsEncryptedTask = "Comments can't be written on an encrypted task here."
    /// The signed-in account's ID is not known (an account signed in before Dayline stored it).
    case commentsNeedAccount = "Sign in again to write comments."

    // MARK: Refused changes: Keep Server's Version (issue #299)
    /// The action on the "Change refused" notice; opens what was refused.
    case keepServerVersionEllipsis = "Keep Server's Version…"
    /// The sheet's action; a semantic key, as "Keep Server's Version…" makes the same string symbol.
    case keepServerVersion = "refusedChange.keep"
    case refusedChangeTitle = "Refused Change"
    case refusedChangeExplanation =
        "The server kept its version of this task. What you changed stays on this device until you keep the server's version."
    case refusedChangeYours = "Your Change"
    case refusedChangeKeepFooter =
        "Your values are removed from this device. Sent again, they would be refused the same way."
    case refusedChangeUnavailable = "What you changed can't be shown here."
    case refusedChangeKeepFailed = "Your change couldn't be removed. Try again."
    case cancel = "Cancel"
    /// A refused field: the task itself was new.
    /// A semantic key: "New task" makes the same string symbol.
    case refusedFieldNewTask = "refusedChange.field.newTask"
    case refusedFieldTitle = "Title"
    case refusedFieldNotes = "Notes"
    case refusedFieldWhen = "When"
    case refusedFieldPriority = "Priority"
    case refusedFieldProject = "Project"
    case refusedFieldSection = "Section"
    case refusedFieldLabels = "Labels"
    case refusedFieldLocation = "Where"
    case refusedFieldPartOfDay = "Part of Day"
    case refusedFieldSector = "Time Sector"
    /// Completed or open, deleted or restored.
    case refusedFieldStatus = "Status"
    case refusedFieldPlacement = "Place in the List"
    case refusedFieldReminder = "Reminder"
    case refusedValueNone = "None"
    case refusedValueNoDate = "No Date"
    case refusedValueSomeday = "Someday"
    case refusedValueThisEvening = "This Evening"
    /// The argument is a formatted date.
    case refusedValueStarts = "Starts %@"
    case refusedValueMorning = "Morning"
    case refusedValueAfternoon = "Afternoon"
    case refusedValueNoPriority = "No priority"
    /// A task that is not completed.
    case refusedValueOpen = "Open"
    case refusedValueDeleted = "Deleted"
    case refusedValueRestored = "Restored"
    /// A value without words of its own.
    case refusedValueChanged = "Changed"
    case refusedValueArrive = "When I arrive"
    case refusedValueLeave = "When I leave"
    /// The argument is a formatted distance.
    case refusedValueWithin = "Within %@"
    /// A reminder that was removed.
    case refusedValueRemoved = "Removed"
    /// A reminder that was turned off.
    case refusedValueDismissed = "Dismissed"
    /// A reminder that was turned on again.
    case refusedValueArmed = "Armed"

    // MARK: Purge notice (issue #299)
    case purgedOneTitle = "A task with changes that weren't sent yet was deleted on the server."
    /// The argument is the number of tasks, at least 2.
    // Reading and writing the local copy (LocalDataNoticePresentation).
    case localReadFailedTitle =
        "Couldn't read your tasks"
    case localReadFailedDetail =
        "The copy on this device can't be read right now. The lists may be out of date."
    case unreadableOneTitle =
        "A task can't be shown"
    case unreadableManyTitle =
        "%lld tasks can't be shown"
    case unreadableDetail =
        "The data stored for this on this device is damaged. Everything else is shown."
    case storageFailedDetail =
        "The storage on this device couldn't be read or written. Check the free space, then try again."

    case purgedManyTitle = "%lld tasks with changes that weren't sent yet were deleted on the server."
    case purgedOneDetail =
        "It was removed for good, or its shared project is no longer in your account, so its changes couldn't be kept."
    case purgedManyDetail =
        "They were removed for good, or their shared project is no longer in your account, so their changes couldn't be kept."
    case dismiss = "Dismiss"

    // MARK: Shared projects lost in a server restore (issue #81)
    case restoreAccessTitle = "Shared projects were removed from this device."
    case restoreAccessDetail =
        "After the server was restored from a backup, you no longer have access to one or more shared projects. If you still need them, ask the project's owner or your server's owner."
    /// Projects the user owned and shared, when nothing reliable says that they are still theirs.
    /// They stay on this device; the words promise no way to get them back onto the server.
    case restoreOwnershipTitle = "Shared projects stay protected on this device."
    case restoreOwnershipDetail =
        "After the server was restored from a backup, Dayline can't confirm that one or more projects you shared are still yours. Dayline keeps them on this device without sending or deleting anything, even if you dismiss this message. If you sign out, this copy is lost."
    /// Both at once: ``restoreOwnershipDetail`` follows, then ``restoreOthersRemovedDetail``.
    case restoreOwnershipAndAccessTitle = "Some shared projects stay protected on this device, others were removed."
    case restoreOthersRemovedDetail =
        "You no longer have access to one or more other shared projects, so they were removed from this device. If you still need them, ask the project's owner or your server's owner."

    // MARK: A move between shared projects that may be incomplete (issue #81)
    /// Also said when the move or its undo has an unknown outcome, so it doesn't say who stopped it.
    case stoppedMoveTitle = "A move between shared projects may be incomplete."
    /// Never says that nothing was deleted: a deletion without an answer may have reached the
    /// server. The app's AccountUnlock catalog has other words for a move that fails while it runs.
    case stoppedMoveDetail =
        "The task may be in both projects, or one copy may already be in Trash. Check both projects and Trash before you try the move or undo again."

    // MARK: Note drafts and other devices (issue #27)
    /// The notice under the notes while a draft and a newer saved version both wait.
    case noteDraftConflictNotice = "This note changed while you were editing it."
    case noteDraftConflictNoticeDetail = "Your draft is not saved. Choose which version to keep."
    /// The notice's action; opens both versions.
    case noteDraftCompare = "Compare Versions…"
    /// The title of the sheet with both versions.
    case noteDraftConflictTitle = "Note Changed"
    case noteDraftConflictExplanation =
        "The saved note is no longer the one your draft started from, for example because another device edited it. Both versions are kept until you choose one."
    /// The heading of the text the user typed and has not saved.
    case noteDraftYours = "Your Draft"
    /// The heading of the note as it is stored now.
    case noteDraftStored = "Saved Version"
    /// In place of a version without text.
    case noteDraftEmpty = "No notes"
    case noteDraftKeepDraft = "Keep My Draft"
    case noteDraftKeepDraftFooter = "Your draft replaces the saved version. Undo brings it back."
    case noteDraftKeepStored = "Keep Saved Version"
    case noteDraftKeepStoredFooter = "Your draft is discarded. Copy it first if you still need it."
    case noteDraftCopyDraft = "Copy Draft"
    case noteDraftCopyStored = "Copy Saved Version"
    /// Said in place of a Copy action right after it copied.
    case noteDraftCopied = "Copied"
    /// The notice under a note that became read-only while the user was typing.
    case noteDraftUnsavedTitle = "Your draft was not saved."
    case noteDraftUnsavedDetail = "This note can no longer be edited here. Copy your draft to keep it."
    case noteDraftDiscard = "Discard Draft"

    // MARK: Refused changes to projects, sections and labels (issue #26)
    /// The argument is the project's name as the lists show it again.
    case refusedProjectTitle = "Your change to the project “%@” was refused."
    /// The argument is the section's name as the lists show it again.
    case refusedSectionTitle = "Your change to the section “%@” was refused."
    /// The argument is the label's name as the lists show it again.
    case refusedLabelTitle = "Your change to the label “%@” was refused."
    /// The notice's action; opens what was refused.
    case refusedStructureShow = "Show…"
    case protectedRenameTitle = "Name change not synced"
    case protectedRenameReason = "The name was encrypted on the server. You can copy your change here."
    case refusedStructureExplanation =
        "The lists show the server's version again. What you entered stays on this device until you discard it."
    /// The server refused to create the item.
    case refusedStructureNew = "The server didn't save it. It is on this device only."
    case refusedStructureName = "Name"
    case refusedStructureColor = "Colour"
    case refusedStructureCopy = "Copy Name"
    case refusedStructureCorrectTitle = "Enter It Again"
    case refusedStructureCorrectFooter = "Saving sends it as a new change."
    case refusedStructureSave = "Save"
    case refusedStructureNotAllowed =
        "Your role in this project doesn't allow this change, so it can't be entered again here."
    case refusedStructureDiscard = "Discard My Change"
    /// A refused archive or restore of the project the notice names (issue #418).
    case refusedArchive = "The server didn't archive this project."
    case refusedRestore = "The server didn't restore this project."
    /// The argument is the names of the sub-projects refused in the same archive.
    case refusedArchiveOthers = "Also not archived: %@."

    /// The English text: the key itself, except for semantic keys.
    var defaultValue: String {
        switch self {
        case .dateAtTime: "%1$@, %2$@"
        case .labelOverflow: "+%lld"
        case .keepServerVersion: "Keep Server's Version"
        case .refusedFieldNewTask: "New Task"
        default: rawValue
        }
    }
}
