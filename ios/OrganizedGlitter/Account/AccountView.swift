import SwiftUI

struct AccountView: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(ThemeStore.self) private var themeStore
  @Environment(\.theme) private var theme
  @Environment(\.connectionAvailable) private var connectionAvailable

  let appModel: AppModel
  let library: LibrarySession
  let client: PocketBaseClient
  @Bindable var preferences: AccountPreferencesModel
  @Binding var craftingStreakMode: CraftingStreakMode
  @State private var passwordAuthenticationEnabled: Bool?

  var body: some View {
    // A List here trips a UIKit focus assertion on iPad once the content
    // passes a certain height (Apple r.154431813); return to List when Apple fixes it.
    ScrollView {
      VStack(spacing: 24) {
        if !connectionAvailable {
          AccountSection {
            NeedsConnectionHint()
          }
        }

        AccountSection(title: "Profile") {
          NavigationLink {
            AccountAvatarView(appModel: appModel, library: library, preferences: preferences)
          } label: {
            AccountNavigationRow { Text("Profile photo") }
          }

          NavigationLink {
            ProfileNameView(preferences: preferences)
          } label: {
            AccountNavigationRow {
              LabeledContent(
                "Profile name",
                value: preferences.user.username ?? preferences.user.name ?? "Not set")
            }
          }
          .accessibilityLabel("Edit profile name")

          NavigationLink {
            ChangeEmailView(
              appModel: appModel, library: library, client: client,
              currentEmail: preferences.user.email ?? "")
          } label: {
            AccountNavigationRow {
              VStack(alignment: .leading, spacing: 8) {
                Text("Email")
                Text(preferences.user.email ?? "Hidden")
                  .fixedSize(horizontal: false, vertical: true)
                Label(
                  preferences.user.verified == true ? "Verified" : "Not verified",
                  systemImage: preferences.user.verified == true
                    ? "checkmark.seal" : "exclamationmark.triangle")
                  .font(.karla(.caption))
              }
            }
          }
          .accessibilityLabel("Change email")
          .accessibilityValue(
            "\(preferences.user.email ?? "Hidden"), \(preferences.user.verified == true ? "Verified" : "Not verified")")
          .accessibilityIdentifier("account.changeEmail")
          .disabled(preferences.isBusy || appModel.isChangingPassword)
        }

        AccountSection(title: "Appearance") {
          AccountAppearancePicker(
            title: "Theme",
            value: selectedFlavor.label,
            selection: Binding(
              get: { ThemeFlavor(rawValue: preferences.user.themePreference ?? "") ?? themeStore.flavor },
              set: { flavor in saveTheme(flavor) }
            )
          ) {
            ForEach(ThemeFlavor.allCases) { flavor in
              Text(flavor.label).tag(flavor)
            }
          }
          .disabled(preferences.isBusy)
          .accessibilityLabel("Account theme")

          AccountAppearancePicker(
            title: "Background",
            value: selectedPalette.label,
            selection: Binding(
              get: { ThemePalette(rawValue: preferences.user.themePalette ?? "") ?? themeStore.palette },
              set: { palette in savePalette(palette) }
            )
          ) {
            ForEach(ThemePalette.allCases) { palette in
              Text(palette.label).tag(palette)
            }
          }
          .disabled(preferences.isBusy)
          .accessibilityLabel("Account background")

          if dynamicTypeSize.isAccessibilitySize {
            Menu {
              timezonePicker
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                Text("Time zone")
                  .foregroundStyle(theme.foreground)
                Text(selectedTimezone.replacingOccurrences(of: "_", with: " "))
                  .fixedSize(horizontal: false, vertical: true)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("Account time zone")
            .accessibilityValue(selectedTimezone)
            .disabled(preferences.isBusy)
          } else {
            LabeledContent("Time zone") {
              timezonePicker.labelsHidden()
            }
          }
        }

        AccountSection(
          title: "Crafts",
          footer: "At least one craft must be enabled. Turning off a craft hides that craft's Library and Create choices, but does not delete any data."
        ) {
          Toggle(
            "Diamond painting",
            isOn: verticalBinding(\.diamondPainting)
          )
          .disabled(preferences.isBusy || (preferences.verticals.diamondPainting && !preferences.verticals.coloringBooks))
          .accessibilityLabel("Enable diamond painting")

          Toggle(
            "Coloring",
            isOn: verticalBinding(\.coloringBooks)
          )
          .disabled(preferences.isBusy || (preferences.verticals.coloringBooks && !preferences.verticals.diamondPainting))
          .accessibilityLabel("Enable coloring")
        }

        AccountSection {
          NavigationLink {
            ManageListsView(
              library: library, userID: preferences.user.id,
              verticals: preferences.verticals)
          } label: {
            AccountNavigationRow {
              Label("Manage lists", systemImage: "list.bullet")
            }
          }

          NavigationLink {
            AccountDataView(library: library, timezone: preferences.user.timezone)
          } label: {
            AccountNavigationRow {
              Label("Data", systemImage: "tray.and.arrow.up")
            }
          }
          .accessibilityIdentifier("account.data")
        }

        AccountSection(title: "Crafting streak", footer: "Lets you track your consecutive crafting days!") {
          Picker("Crafting streak", selection: Binding(
            get: { craftingStreakMode },
            set: { mode in
              guard mode != craftingStreakMode else { return }
              craftingStreakMode = mode
              library.captureAnalytics(
                .accountUpdated,
                properties: ["setting": AnalyticsAccountSetting.craftingStreak.rawValue])
            }
          )) {
            ForEach(CraftingStreakMode.allCases) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu)
          .accessibilityIdentifier("account.craftingStreak")
        }

        AccountSection(title: "Privacy") {
          Toggle(
            "Share usage analytics",
            isOn: Binding(
              get: { preferences.user.analyticsOptOut.map { !$0 } ?? false },
              set: { enabled in
                Task { _ = await preferences.updateAnalyticsEnabled(enabled) }
              }
            )
          )
          .disabled(
            preferences.isBusy
              || preferences.user.analyticsOptOut == nil || !connectionAvailable)
          .accessibilityIdentifier("account.usageAnalytics")

          Text(
            preferences.user.analyticsOptOut == false
              ? "Thank you for sharing usage analytics! They help me make Organized Glitter better. Analytics are tied to your account and include general information, like which screens you visit and which features you use, but never your project details, search text, name, or email."
              : "Sharing usage analytics helps me make Organized Glitter better. Analytics are tied to your account and include general information, like which screens you visit and which features you use, but never your project details, search text, name, or email."
          )
            .font(.karla(.footnote))
            .foregroundStyle(theme.mutedForeground)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("account.analyticsSummary")

          if preferences.isAnalyticsLocallyPaused {
            Text("Analytics is paused on this device for this session. Connect to resume collection or turn sharing off for your account.")
              .accessibilityIdentifier("account.analyticsPaused")
            if preferences.user.analyticsOptOut == false {
              Button("Resume analytics on this device") {
                Task { _ = await preferences.updateAnalyticsEnabled(true) }
              }
              .disabled(preferences.isBusy || !connectionAvailable)
              .accessibilityIdentifier("account.resumeAnalytics")
            }
          } else {
            Button("Pause analytics on this device") {
              preferences.pauseAnalyticsLocally()
            }
            .accessibilityIdentifier("account.pauseAnalytics")
          }

          DisclosureGroup("How analytics works") {
            Text("Your account choice applies wherever you sign in. Saving needs a connection. Other open apps and browsers pick up changes after refreshing your account.")
            Text("Turning sharing off stops new collection here immediately. You can also pause this device for the current session, even offline.")
            Text("Previously collected events may still be delivered, including after sharing is turned back on. Turning sharing off does not delete past activity.")
              .accessibilityIdentifier("account.analyticsHistory")
          }
          .font(.karla(.footnote))
          .foregroundStyle(theme.mutedForeground)
        }

        AccountSection {
          CameraPhotoSetting()
        }

        AccountSection(title: "Help and legal") {
          Link("Support", destination: AccountLinks.support)
            .accessibilityLabel("Email Organized Glitter support")
          NavigationLink {
            AccountFeedbackView(appModel: appModel, library: library)
          } label: {
            AccountNavigationRow { Text("Send feedback") }
          }
          Link("Privacy", destination: AccountLinks.privacy)
            .accessibilityLabel("Open privacy policy")
          Link("Terms", destination: AccountLinks.terms)
            .accessibilityLabel("Open terms of service")
          NavigationLink {
            AppInformationView()
          } label: {
            AccountNavigationRow { Text("App information") }
          }
        }

        AccountSection(title: "Security") {
          if passwordAuthenticationEnabled != false {
            NavigationLink {
              ChangePasswordView(
                appModel: appModel, library: library, client: client,
                currentEmail: preferences.user.email ?? "")
            } label: {
              AccountNavigationRow { Text("Change password") }
            }
            .accessibilityIdentifier("account.changePassword")
            .disabled(preferences.isBusy || appModel.isChangingPassword)
          }
          NavigationLink {
            PasswordResetView(client: client, initialEmail: preferences.user.email ?? "")
          } label: {
            AccountNavigationRow { Text("Reset password") }
          }
          NavigationLink {
            AccountDeletionView(appModel: appModel, pendingCount: library.pendingCount)
          } label: {
            Text("Delete Account").foregroundStyle(theme.destructive)
          }
          .accessibilityIdentifier("account.delete")
          .disabled(!connectionAvailable || appModel.isSigningOut)
        }

        if let error = preferences.errorMessage {
          AccountSection {
            Label(error, systemImage: "exclamationmark.circle")
              .foregroundStyle(theme.destructive)
              .accessibilityLabel("Account error: \(error)")
          }
        }

        AccountSection {
          Button("Sign Out", role: .destructive) {
            appModel.signOut()
          }
          .accessibilityLabel("Sign out of Organized Glitter")
          .disabled(appModel.isSigningOut || appModel.isChangingPassword)
          if let message = appModel.sessionError { Text(message) }
        }
      }
      .buttonStyle(AccountRowStyle())
      .padding(.vertical, 20)
    }
    .accessibilityIdentifier("account.list")
    .themedScrollBackground()
    .navigationTitle("Account")
    .confirmationDialog(
      library.mediumAttempts.isEmpty
        ? "There are changes saved only on this device."
        : "There are medium saves that need review.",
      isPresented: Binding(
        get: { appModel.requiresDiscardConfirmation },
        set: { appModel.requiresDiscardConfirmation = $0 }
      ), titleVisibility: .visible
    ) {
      Button("Discard Local Changes and Sign Out", role: .destructive) {
        appModel.signOut(discardPending: true)
      }
      Button("Keep Working", role: .cancel) {}
    } message: {
      Text(library.mediumAttempts.isEmpty
        ? "Stay signed in and synchronize to keep these changes in your account."
        : "Recover medium saves before signing out to confirm what reached your account. Signing out removes these recovery requests and other unsent changes from this device.")
    }
    .refreshable { await preferences.load() }
    .task {
      passwordAuthenticationEnabled = try? await client.passwordAuthenticationEnabled()
    }
    .overlay {
      if preferences.isLoading && preferences.user == .preview {
        ProgressView("Loading account")
      }
    }
  }

  private var selectedFlavor: ThemeFlavor {
    ThemeFlavor(rawValue: preferences.user.themePreference ?? "") ?? themeStore.flavor
  }

  private var selectedPalette: ThemePalette {
    ThemePalette(rawValue: preferences.user.themePalette ?? "") ?? themeStore.palette
  }

  private var selectedTimezone: String {
    preferences.user.timezone ?? TimeZone.current.identifier
  }

  private var timezonePicker: some View {
    Picker(
      "Time zone",
      selection: Binding(
        get: { selectedTimezone },
        set: { identifier in saveTimezone(identifier) }
      )
    ) {
      ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { identifier in
        Text(identifier.replacingOccurrences(of: "_", with: " ")).tag(identifier)
      }
    }
    .disabled(preferences.isBusy)
    .accessibilityLabel("Account time zone")
  }

  private func saveTheme(_ flavor: ThemeFlavor) {
    Task {
      if await preferences.updateTheme(flavor) {
        themeStore.flavor = flavor
      }
    }
  }

  private func savePalette(_ palette: ThemePalette) {
    Task {
      if await preferences.updatePalette(palette) {
        themeStore.palette = palette
      }
    }
  }

  private func saveTimezone(_ identifier: String) {
    Task { _ = await preferences.updateTimezone(identifier) }
  }

  private func verticalBinding(_ keyPath: WritableKeyPath<VerticalPreferences, Bool>) -> Binding<Bool> {
    Binding(
      get: { preferences.verticals[keyPath: keyPath] },
      set: { enabled in
        var next = preferences.verticals
        next[keyPath: keyPath] = enabled
        Task { _ = await preferences.updateVerticals(next) }
      }
    )
  }
}

enum AccountPreferenceInteraction {
  static func changed(from current: Bool, to selection: Bool) -> Bool {
    current != selection
  }
}

private struct AccountAppearancePicker<Selection: Hashable, Options: View>: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.theme) private var theme

  let title: String
  let value: String
  @Binding var selection: Selection
  @ViewBuilder let options: Options

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      Menu {
        picker
      } label: {
        VStack(alignment: .leading, spacing: 8) {
          Text(title)
            .foregroundStyle(theme.foreground)
          Text(value)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityValue(value)
    } else {
      picker.pickerStyle(.segmented)
    }
  }

  private var picker: some View {
    Picker(title, selection: $selection) { options }
  }
}

private struct AccountSection<Content: View>: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.theme) private var theme

  var title: String?
  var footer: String?
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
      if let title {
        Text(title)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, inset)
      }
      VStack(spacing: 0) {
        Group(subviews: content) { rows in
          ForEach(rows) { row in
            if row.id != rows.first?.id { Divider() }
            row
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .padding(.vertical, 6)
          }
        }
      }
      .padding(.horizontal, inset)
      .background(theme.card, in: .rect(cornerRadius: 26))
      if let footer {
        Text(footer)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, inset)
      }
    }
    .padding(.horizontal, inset)
  }

  /// The inset grouped List's margins.
  private var inset: CGFloat { horizontalSizeClass == .regular ? 20 : 16 }
}

private struct AccountNavigationRow<Label: View>: View {
  @ViewBuilder let label: Label

  var body: some View {
    HStack(spacing: Theme.Spacing.sm) {
      label
      Spacer(minLength: 0)
      Image(systemName: "chevron.right")
        .imageScale(.small)
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
  }
}

/// Plain full-width rows, matching how the inset grouped List drew links and buttons.
private struct AccountRowStyle: ButtonStyle {
  @Environment(\.theme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(theme.foreground)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
      .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
  }
}
