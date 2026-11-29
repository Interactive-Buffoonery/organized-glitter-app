import SwiftUI

struct AccountFeedbackView: View {
  @Environment(\.connectionAvailable) private var connectionAvailable
  @Environment(\.theme) private var theme
  let appModel: AppModel
  let library: LibrarySession

  @State private var kind = AccountFeedback.Kind.general
  @State private var message = ""
  @State private var replyEmail = ""
  @State private var isSending = false
  @State private var didSend = false
  @State private var errorMessage: String?

  var body: some View {
    Form {
      Group {
        if didSend {
          Section {
            Label("Feedback sent. Thank you!", systemImage: "checkmark.circle")
          }
        } else {
          Section {
            Picker("Type", selection: $kind) {
              ForEach(AccountFeedback.Kind.allCases) { kind in
                Text(kind.title).tag(kind)
              }
            }
            TextField("Feedback", text: $message, axis: .vertical)
              .lineLimit(4...10)
            TextField("Reply email (optional)", text: $replyEmail)
              .keyboardType(.emailAddress)
              .textContentType(.emailAddress)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
          } footer: {
            Text("Your account email and ID are included with your feedback.")
          }
          .disabled(isSending)

          Section {
            Button {
              Task { await send() }
            } label: {
              AuthSubmitLabel(title: "Send feedback", isSubmitting: isSending)
            }
            .buttonStyle(AuthPrimaryButtonStyle())
            .disabled(isSending || !connectionAvailable || appModel.isSigningOut)
            if !connectionAvailable { NeedsConnectionHint() }
            if let errorMessage { AccessibleErrorLabel(message: errorMessage) }
          }
        }
      }
      .listRowBackground(theme.card)
    }
    .themedScrollBackground()
    .navigationTitle("Send Feedback")
    .navigationBarBackButtonHidden(isSending)
  }

  private func send() async {
    guard !isSending, connectionAvailable else { return }
    isSending = true
    errorMessage = nil
    defer { isSending = false }
    do {
      let feedback = try AccountFeedback(message: message, replyEmail: replyEmail, type: kind)
      try await appModel.performAccountWrite(library: library) {
        try await library.submitFeedback(feedback)
      }
      didSend = true
      message = ""
      replyEmail = ""
      AccessibilityNotification.Announcement("Feedback sent").post()
    } catch {
      switch error as? APIError {
      case .validation(let message): errorMessage = message
      case .offline: errorMessage = "Check your connection. We couldn’t confirm whether your feedback was sent."
      case .forbidden: errorMessage = "Verify your email before sending feedback."
      case .tryLater: errorMessage = "Feedback is temporarily unavailable. Try again later."
      case .unauthenticated: errorMessage = APIError.sessionExpiredMessage
      case .cancelled: errorMessage = "Finish the current account action and try again."
      default: errorMessage = "We couldn’t confirm whether your feedback was sent."
      }
    }
  }
}
