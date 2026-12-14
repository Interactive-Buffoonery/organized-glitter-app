import SwiftUI

struct AccountEmailConfirmationView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.theme) private var theme
  let model: AppModel
  let destination: AccountEmailDestination

  @State private var password = ""
  @State private var isSubmitting = false
  @State private var successMessage: String?
  @State private var errorMessage: String?

  private var isChange: Bool { destination.link.kind == .change }
  private var title: String { isChange ? "Confirm email change" : "Verify email" }

  var body: some View {
    NavigationStack {
      Form {
        Group {
          if let successMessage {
            Label(successMessage, systemImage: "checkmark.seal")
          } else if destination.link.token == nil {
            AccessibleErrorLabel(message: "This link is invalid. Request a new email and open the link inside it.")
            verificationRequest
          } else if model.client.map({ destination.link.isForBackend($0.baseURL) }) != true {
            AccessibleErrorLabel(message: "This link can only be used with the Organized Glitter service.")
          } else {
            confirmationForm
          }
        }
        .listRowBackground(theme.card)
      }
      .themedScrollBackground()
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .disabled(isSubmitting)
        }
      }
    }
    .interactiveDismissDisabled(isSubmitting)
  }

  private var confirmationForm: some View {
    Section {
      if isChange {
        SecureField("Current password", text: $password)
          .textContentType(.password)
          .disabled(isSubmitting)
      } else {
        Text("Confirm that you want to verify the email address for this link.")
      }

      Button {
        Task { await confirm() }
      } label: {
        AuthSubmitLabel(title: title, isSubmitting: isSubmitting)
      }
      .buttonStyle(AuthPrimaryButtonStyle())
      .disabled(isSubmitting || (isChange && password.isEmpty))

      if let errorMessage {
        AccessibleErrorLabel(message: errorMessage)
        verificationRequest
      }
    }
  }

  @ViewBuilder
  private var verificationRequest: some View {
    if !isChange, let client = model.client {
      NavigationLink("Request a new verification email") {
        VerificationRequestView(client: client, initialEmail: "")
      }
    }
  }

  private func confirm() async {
    guard !isSubmitting, !isChange || !password.isEmpty else { return }
    isSubmitting = true
    errorMessage = nil
    let enteredPassword = isChange ? password : nil
    password = ""
    defer { isSubmitting = false }
    do {
      let signInRequired = try await model.confirmAccountEmail(destination, password: enteredPassword)
      let message: String
      if isChange {
        message = signInRequired
          ? "Email changed. Sign in with your new email. Your unsent library changes are still on this device."
          : "Email changed. Use your new email the next time you sign in."
      } else {
        message = "Email verified. You can now sign in with that account."
      }
      successMessage = message
      AccessibilityNotification.Announcement(message).post()
    } catch {
      switch error as? APIError {
      case .offline: errorMessage = APIError.offlineMessage
      case .validation, .notFound:
        errorMessage = isChange
          ? "The link or password was rejected. Check your password or request a new link."
          : "This verification link is invalid or has expired. Request a new email."
      case .tryLater: errorMessage = "Too many attempts or the service is busy. Try again later."
      case .cancelled: errorMessage = "Finish the current account action and try again."
      default: errorMessage = "We couldn’t confirm the request. Try again."
      }
    }
  }
}

struct PasteAccountEmailLink: View {
  let kind: AccountEmailLink.Kind
  let open: (URL) -> Void
  @State private var showInvalidLink = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(kind == .verification
        ? "To verify here, copy the verification link from your email and paste it below."
        : "To confirm here, copy the email-change link from your email and paste it below.")
      PasteButton(payloadType: String.self) { values in
        guard let text = values.first, let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let link = AccountEmailLink.parse(url), link.kind == kind, link.token != nil
        else {
          showInvalidLink = true
          return
        }
        showInvalidLink = false
        open(url)
      }
      if showInvalidLink {
        AccessibleErrorLabel(message: "Copy the full confirmation link from your Organized Glitter email.")
      }
    }
  }
}
