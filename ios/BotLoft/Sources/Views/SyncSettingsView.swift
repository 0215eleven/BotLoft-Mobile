import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsView: View {
    @Bindable var store: BotLoftStore
    @State private var showWipeConfirm = false
    @State private var showHarkDirectLogin = false
    @State private var showGeminiWebDirectLogin = false
    @State private var showDotDirectLogin = false
    @State private var showCueDirectLogin = false
    @State private var showAntigravityRelaySetup = false
    @State private var cueDiagnosticsCopied = false
    @State private var geminiDiagnosticsCopied = false
    @State private var showMuseDirectLogin = false
    @State private var headerBottomY: CGFloat = 0
    private let theme = ThemeStore.shared

    init(store: BotLoftStore) {
        self._store = Bindable(store)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sectionLabel(String(localized: "Appearance"))
                appearanceCard
                if !store.hiddenBots.isEmpty {
                    hiddenBotsCard
                }
                sectionLabel(String(localized: "Settings.DirectAgents.Section", defaultValue: "Direct Agents (On-Device)"))
                    .padding(.top, 2)
                geminiWebDirectCard
                dotDirectCard
                cueDirectCard
                antigravityRelayCard
                museDirectCard
                harkDirectCard
                roomsExperimentCard
                sectionLabel("Backup & Restore")
                EncryptedBackupCard(store: store)
                footerActions
            }
            .padding(.horizontal, 18)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .liquidGlassScrollEdge()
        .overlay { ChatEdgeScrims(headerBottomY: headerBottomY, composerTopY: 0) }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text(String(localized: "Settings"))
                    .font(ArkFont.bold(19))
                    .tracking(-0.4)
                Spacer()
                Text("ON-DEVICE")
                    .font(ArkFont.mono(10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .liquidGlassCapsule(interactive: false)
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { headerBottomY = $0 }
        }
        .background { ArkBackdrop() }
        .confirmationDialog(String(localized: "Clear Local Sync Cache and Keys?"), isPresented: $showWipeConfirm, titleVisibility: .visible) {
            Button(String(localized: "Clear All Data"), role: .destructive) { store.wipeAllLocalData() }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .sheet(isPresented: $showHarkDirectLogin) {
            HarkDirectLoginSheet(store: store) {
                showHarkDirectLogin = false
            }
        }
        .sheet(isPresented: $showGeminiWebDirectLogin) {
            GeminiWebDirectLoginSheet(store: store) {
                showGeminiWebDirectLogin = false
            }
        }
        .sheet(isPresented: $showDotDirectLogin) {
            DotDirectLoginSheet(store: store) {
                showDotDirectLogin = false
            }
        }
        .sheet(isPresented: $showCueDirectLogin) {
            CueDirectLoginSheet(store: store) {
                showCueDirectLogin = false
            }
        }
        .sheet(isPresented: $showAntigravityRelaySetup) {
            AntigravityRelaySetupSheet(store: store) { showAntigravityRelaySetup = false }
        }
        .sheet(isPresented: $showMuseDirectLogin) {
            MuseDirectLoginSheet(store: store) {
                showMuseDirectLogin = false
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(ArkFont.semibold(11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)
    }

    // MARK: - Appearance (light / dark / system + color themes)

    private let paletteColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var appearanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                ForEach(ArkAppearanceMode.allCases) { mode in
                    let active = theme.mode == mode
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.25)) {
                            theme.mode = mode
                        }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 15, weight: .semibold))
                            Text(mode.label)
                                .font(ArkFont.semibold(11.5))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(active ? ArkTheme.accent : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(active ? ArkTheme.accent.opacity(0.14) : ArkTheme.subtleFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(active ? ArkTheme.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            Text(String(localized: "Color Theme"))
                .font(ArkFont.semibold(11.5))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: paletteColumns, spacing: 10) {
                ForEach(ArkPalette.all) { palette in
                    paletteSwatch(palette)
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 22)
    }

    private func paletteSwatch(_ palette: ArkPalette) -> some View {
        let active = theme.paletteId == palette.id
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.3)) {
                theme.paletteId = palette.id
            }
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    PaletteSwatchView(palette: palette)
                        .frame(height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    if active {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Color(uiColor: palette.accentUI), in: Circle())
                            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            active ? Color(uiColor: palette.accentUI) : ArkTheme.hairline,
                            lineWidth: active ? 2 : 0.8
                        )
                )
                Text(palette.name)
                    .font(ArkFont.medium(11.5))
                    .foregroundStyle(active ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(palette.name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var roomsExperimentCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Settings.Rooms.Section", defaultValue: "Rooms"))
            Toggle(isOn: $store.webRoomMembersEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Settings.Rooms.WebMembers.Title", defaultValue: "Web Sessions in Rooms (Experimental)"))
                        .font(ArkFont.medium(13))
                        .foregroundStyle(.primary)
                    Text(String(localized: "Settings.Rooms.WebMembers.Subtitle", defaultValue: "Off by default, so rooms use direct agents only. Turn on to also add web sessions, which are driven through the page and are less reliable."))
                        .font(ArkFont.regular(11))
                        .foregroundStyle(.secondary)
                }
            }
            .tint(ArkTheme.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var hiddenBotsCard: some View {
        let hidden = store.hiddenBots
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                sectionLabel(String(localized: "Settings.HiddenAgents.Section", defaultValue: "Hidden Agents"))
                Spacer()
                if hidden.count > 1 {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            store.unhideAllBots()
                        }
                    } label: {
                        Text(String(localized: "Settings.HiddenAgents.RestoreAll", defaultValue: "Restore All"))
                            .font(ArkFont.semibold(11.5))
                            .foregroundStyle(ArkTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(hidden.enumerated()), id: \.element.id) { idx, bot in
                    if idx > 0 {
                        Divider().padding(.leading, 54)
                    }
                    let title = BotDisplayName.dedupe(store.displayName(for: bot))
                    HStack(spacing: 10) {
                        BotAvatarView(bot: bot, status: store.status(for: bot), size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(ArkFont.semibold(13.5))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(bot.platformId.displayName)
                                .font(ArkFont.regular(11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                store.unhideBot(botId: bot.id)
                            }
                        } label: {
                            Text(String(localized: "Settings.HiddenAgents.Restore", defaultValue: "Restore"))
                                .font(ArkFont.semibold(12))
                                .foregroundStyle(ArkTheme.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(ArkTheme.accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                Divider()
                Text(String(localized: "Settings.HiddenAgents.Hint", defaultValue: "Hidden on this iPhone only. Desktop and server data are untouched."))
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
            }
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var harkDirectCard: some View {
        let signedIn = store.isHarkDirectSignedIn
        let expired = store.harkDirectAuthExpired
        let accountLabel = store.harkDirectCredentials?.handle
            ?? store.harkDirectCredentials?.displayName
            ?? "app.hark.com"

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Hark.Direct.SettingsSection", defaultValue: "Hark Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .hark, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Hark.Direct.CardTitle", defaultValue: "Hark Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "Hark.Direct.SessionExpired", defaultValue: "Your Hark sign-in expired. Please sign in again.")
                                    : String(localized: "Hark.Direct.NotSignedIn", defaultValue: "Sign in to Hark to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                HStack(spacing: 8) {
                    Button {
                        showHarkDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "Hark.Direct.SignIn", defaultValue: "Sign In to Hark"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.harkDirectCredentials != nil {
                        Button {
                            store.signOutHarkDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var geminiWebDirectCard: some View {
        let signedIn = store.isGeminiWebDirectSignedIn
        let expired = store.geminiWebDirectAuthExpired
        let accountLabel: String = {
            let base = store.geminiWebDirectCredentials?.email
                ?? store.geminiWebDirectCredentials?.displayName
                ?? "gemini.google.com"
            if let plan = store.geminiWebDirectCredentials?.planDisplayName, !plan.isEmpty {
                return "\(base) · \(plan)"
            }
            return base
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "GeminiWeb.Direct.SettingsSection", defaultValue: "Gemini Web Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .geminiWeb, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "GeminiWeb.Direct.CardTitle", defaultValue: "Gemini Web Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "GeminiWeb.Direct.SessionExpired", defaultValue: "Your Gemini Web sign-in expired. Please sign in again.")
                                    : String(localized: "GeminiWeb.Direct.NotSignedIn", defaultValue: "Sign in to Gemini Web to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                Button {
                    Task {
                        let diagnostics = await GeminiWebFrameLog.shared.export()
                        UIPasteboard.general.string = diagnostics
                        geminiDiagnosticsCopied = true
                    }
                } label: {
                    Label(geminiDiagnosticsCopied ? "Gemini frame log copied" : "Copy Gemini frame log",
                          systemImage: "doc.on.doc")
                        .font(ArkFont.medium(11))
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    Button {
                        showGeminiWebDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "GeminiWeb.Direct.SignIn", defaultValue: "Sign In to Gemini Web"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.geminiWebDirectCredentials != nil {
                        Button {
                            store.signOutGeminiWebDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var dotDirectCard: some View {
        let signedIn = store.isDotDirectSignedIn
        let expired = store.dotDirectAuthExpired
        let accountLabel: String = {
            let base = store.dotDirectCredentials?.email
                ?? store.dotDirectCredentials?.displayName
                ?? "chatgpt.com/dots"
            if let plan = store.dotDirectCredentials?.planType, !plan.isEmpty {
                return "\(base) · \(plan.uppercased())"
            }
            return base
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Dot.Direct.SettingsSection", defaultValue: "ChatGPT Dot Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .dot, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Dot.Direct.CardTitle", defaultValue: "ChatGPT Dot Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(
                                    (store.dotDirectCredentials?.isOAuthSession == true)
                                        ? "OAuth"
                                        : String(localized: "Hark.Direct.Badge", defaultValue: "Direct")
                                )
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
                                    : String(localized: "Dot.Direct.NotSignedIn", defaultValue: "Sign in to ChatGPT Dot to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                if signedIn {
                    dotQuotaBlock
                }

                HStack(spacing: 8) {
                    Button {
                        showDotDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "Dot.Direct.SignIn", defaultValue: "Sign In to ChatGPT Dot"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.dotDirectCredentials != nil {
                        Button {
                            store.signOutDotDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
            .task(id: signedIn) {
                if signedIn {
                    await store.refreshDotQuota()
                }
            }
        }
    }

    private var cueDirectCard: some View {
        let signedIn = store.isCueDirectSignedIn
        let expired = store.cueDirectAuthExpired
        let accountLabel: String = {
            guard let credentials = store.cueDirectCredentials else { return "cue.im" }
            let name = credentials.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(name.isEmpty ? credentials.userId : name) · cue.im"
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Cue.Direct.SettingsSection", defaultValue: "Cue Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .cue, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Cue.Direct.CardTitle", defaultValue: "Cue Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(signedIn ? accountLabel : (expired
                            ? String(localized: "Cue.Direct.SessionExpired", defaultValue: "Cue sign-in expired. Please sign in again.")
                            : String(localized: "Cue.Direct.NotSignedIn", defaultValue: "Sign in to Cue to chat directly from this iPhone.")))
                            .font(ArkFont.regular(11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                if signedIn {
                    cueCreditsBlock
                }
                if let error = store.cueDirectStatusError, !error.isEmpty {
                    Text(error)
                        .font(ArkFont.regular(11))
                        .foregroundStyle(ArkTheme.amber)
                }

                Button {
                    Task {
                        let diagnostics = await CueEventLog.shared.export()
                        UIPasteboard.general.string = diagnostics
                        cueDiagnosticsCopied = true
                    }
                } label: {
                    Label(cueDiagnosticsCopied
                          ? String(localized: "Cue.Diagnostics.Copied", defaultValue: "Cue event log copied")
                          : String(localized: "Cue.Diagnostics.Copy", defaultValue: "Copy Cue event log"),
                          systemImage: "doc.on.doc")
                        .font(ArkFont.medium(11))
                }
                .buttonStyle(.plain)

                HStack(spacing: 8) {
                    Button {
                        showCueDirectLogin = true
                    } label: {
                        Text(signedIn
                            ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                            : String(localized: "Cue.Direct.SignIn", defaultValue: "Sign In"))
                            .font(ArkFont.semibold(12.5))
                            .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if store.cueDirectCredentials != nil {
                        Button {
                            store.signOutCueDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
            .task(id: signedIn) {
                if signedIn { await store.refreshCueCredits() }
            }
        }
    }

    private var cueCreditsBlock: some View {
        HStack(spacing: 6) {
            Text(String(localized: "Cue.Direct.Credits", defaultValue: "Credits"))
                .font(ArkFont.semibold(11.5))
                .foregroundStyle(.secondary)
            if let credits = store.cueCredits, !credits.isEmpty {
                Text(credits.replacingOccurrences(of: "Cue credits: ", with: ""))
                    .font(ArkFont.mono(10.5))
                    .lineLimit(2)
            } else if !store.cueCreditsLoading {
                Text(String(localized: "Cue.Direct.CreditsUnavailable", defaultValue: "Unavailable"))
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button {
                Task { await store.refreshCueCredits() }
            } label: {
                if store.cueCreditsLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .disabled(store.cueCreditsLoading)
            .accessibilityLabel(String(localized: "Cue.Direct.RefreshCredits", defaultValue: "Refresh Cue credits"))
        }
        .padding(10)
        .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var antigravityRelayCard: some View {
        let signedIn = store.isAntigravityRelaySignedIn
        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Antigravity.Relay.Section", defaultValue: "Antigravity Relay (On-Device)"))
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .antigravity, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Antigravity Relay").font(ArkFont.semibold(14))
                            if signedIn {
                                Text("Direct").font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(store.antigravityRelayCredentials?.baseURL ??
                             String(localized: "Antigravity.Relay.ConfigureHint", defaultValue: "Enter your HTTPS relay URL and token."))
                            .font(ArkFont.regular(11.5)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }
                if signedIn {
                    HStack(spacing: 6) {
                        Text("Usage & quota")
                            .font(ArkFont.semibold(11.5)).foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Task { await store.refreshAntigravityUsage() }
                        } label: {
                            if store.antigravityUsageLoading { ProgressView().controlSize(.mini) }
                            else { Image(systemName: "arrow.clockwise").font(.system(size: 11)) }
                        }
                        .disabled(store.antigravityUsageLoading)
                        .accessibilityLabel("Refresh Antigravity usage")
                    }
                    ForEach(store.antigravityUsage, id: \.self) { item in
                        Text("\(item.category) · \(item.name): \(item.percent) · resets \(item.resetAt)")
                            .font(ArkFont.mono(10.5)).foregroundStyle(.secondary)
                    }
                    if store.antigravityUsage.isEmpty && !store.antigravityUsageLoading {
                        Text("Usage unavailable").font(ArkFont.regular(11)).foregroundStyle(.secondary)
                    }
                }
                if let error = store.antigravityRelayStatusError, !error.isEmpty {
                    Text(error).font(ArkFont.regular(11)).foregroundStyle(ArkTheme.amber)
                }
                HStack(spacing: 8) {
                    Button(signedIn ? "Update Relay" : "Configure Relay") {
                        showAntigravityRelaySetup = true
                    }
                    .font(ArkFont.semibold(12.5))
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(ArkTheme.subtleFill, in: Capsule())
                    if store.antigravityRelayCredentials != nil {
                        Button("Sign Out") { store.signOutAntigravityRelay() }
                            .font(ArkFont.semibold(12.5)).foregroundStyle(ArkTheme.rose)
                            .padding(.horizontal, 14).frame(height: 36)
                            .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                    }
                }
                Button("Add web fallback") { _ = store.ensureStandaloneWebBot(for: .antigravity) }
                    .font(ArkFont.medium(11))
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
        .task(id: signedIn) {
            if signedIn { await store.refreshAntigravityUsage() }
        }
    }

    private var dotQuotaBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(String(localized: "Dot.Quota.SectionTitle", defaultValue: "Usage & Quota"))
                    .font(ArkFont.semibold(11.5))
                    .foregroundStyle(.secondary)
                if let summary = store.dotQuota?.summary, !summary.isEmpty {
                    Text(summary)
                        .font(ArkFont.mono(10.5))
                        .foregroundStyle(store.dotQuota?.isRateLimited == true ? ArkTheme.rose : .primary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    Task { await store.refreshDotQuota(force: true) }
                } label: {
                    if store.dotQuotaLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(store.dotQuotaLoading)
            }

            if let quota = store.dotQuota {
                if let primary = quota.primaryWindow {
                    dotQuotaWindowRow(window: primary)
                }
                if let secondary = quota.secondaryWindow {
                    dotQuotaWindowRow(window: secondary)
                }
                if quota.creditsUnlimited {
                    Text(String(localized: "Dot.Quota.CreditsUnlimited", defaultValue: "Credits: Unlimited"))
                        .font(ArkFont.regular(11))
                        .foregroundStyle(ArkTheme.emerald)
                } else if let balance = quota.creditsBalance,
                          quota.hasCredits || (balance != "0" && balance != "0.00") {
                    Text("\(String(localized: "Dot.Quota.CreditsBalance", defaultValue: "Credits")): \(balance)")
                        .font(ArkFont.regular(11))
                        .foregroundStyle(.secondary)
                }
            } else if let err = store.dotQuotaError, !err.isEmpty {
                Text(err)
                    .font(ArkFont.regular(11))
                    .foregroundStyle(ArkTheme.amber)
                    .lineLimit(2)
            } else if store.dotQuotaLoading {
                Text(String(localized: "Dot.Quota.Loading", defaultValue: "Syncing Dot quota…"))
                    .font(ArkFont.regular(11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(ArkTheme.subtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func dotQuotaWindowRow(window: DotQuotaWindow) -> some View {
        let clamped = min(100, max(0, window.usedPercent))
        let barColor: Color = clamped >= 95 ? ArkTheme.rose : (clamped >= 75 ? ArkTheme.amber : PlatformId.dot.brandColor)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(window.label)
                    .font(ArkFont.medium(11))
                    .foregroundStyle(.primary)
                Spacer(minLength: 4)
                if let reset = window.resetText, !reset.isEmpty {
                    Text("\(String(localized: "Dot.Quota.ResetsIn", defaultValue: "Resets")) \(reset)")
                        .font(ArkFont.regular(10.5))
                        .foregroundStyle(.secondary)
                }
                Text("\(clamped)%")
                    .font(ArkFont.mono(10.5))
                    .foregroundStyle(barColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, geo.size.width * CGFloat(clamped) / 100.0))
                }
            }
            .frame(height: 5)
        }
    }

    private var museDirectCard: some View {
        let signedIn = store.isMuseDirectSignedIn
        let expired = store.museDirectAuthExpired
        let accountLabel: String = {
            if let name = store.museDirectCredentials?.displayName, !name.isEmpty {
                return "\(name) · muse.ai"
            }
            if let vid = store.museDirectCredentials?.viewerId, !vid.isEmpty {
                return "muse.ai · \(vid.prefix(10))"
            }
            return "muse.ai"
        }()

        return VStack(alignment: .leading, spacing: 7) {
            sectionLabel(String(localized: "Muse.Direct.SettingsSection", defaultValue: "Meta Muse Direct (On-Device)"))

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    PlatformIconView(platform: .metaMuse, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(String(localized: "Muse.Direct.CardTitle", defaultValue: "Meta Muse Direct Chat"))
                                .font(ArkFont.semibold(14))
                                .foregroundStyle(.primary)
                            if signedIn {
                                Text(String(localized: "Hark.Direct.Badge", defaultValue: "Direct"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.emerald.opacity(0.14), in: Capsule())
                            } else if expired {
                                Text(String(localized: "Hark.Direct.ExpiredTag", defaultValue: "Expired"))
                                    .font(ArkFont.mono(9.5))
                                    .foregroundStyle(ArkTheme.amber)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(ArkTheme.amber.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(
                            signedIn
                                ? accountLabel
                                : (expired
                                    ? String(localized: "Muse.Direct.SessionExpired", defaultValue: "Your Meta Muse sign-in expired. Please sign in again.")
                                    : String(localized: "Muse.Direct.NotSignedIn", defaultValue: "Sign in to Meta Muse to chat directly from this iPhone."))
                        )
                        .font(ArkFont.regular(11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }

                HStack(spacing: 8) {
                    Button {
                        showMuseDirectLogin = true
                    } label: {
                        Text(
                            signedIn
                                ? String(localized: "Hark.Direct.Reconnect", defaultValue: "Re-sign In")
                                : (expired
                                    ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                                    : String(localized: "Muse.Direct.SignIn", defaultValue: "Sign In to Meta Muse"))
                        )
                        .font(ArkFont.semibold(12.5))
                        .foregroundStyle(signedIn ? .primary : ArkTheme.onInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(
                            signedIn ? AnyShapeStyle(ArkTheme.subtleFill) : AnyShapeStyle(ArkTheme.ink),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    if store.museDirectCredentials != nil {
                        Button {
                            store.signOutMuseDirect()
                        } label: {
                            Text(String(localized: "Hark.Direct.SignOut", defaultValue: "Sign Out"))
                                .font(ArkFont.semibold(12.5))
                                .foregroundStyle(ArkTheme.rose)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(ArkTheme.rose.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .liquidGlassCard(cornerRadius: 20)
        }
    }

    private var footerActions: some View {
        VStack(spacing: 12) {
            Button {
                showWipeConfirm = true
            } label: {
                Text(String(localized: "Clear Local Cache and Keys"))
                    .font(ArkFont.medium(12.5))
                    .foregroundStyle(ArkTheme.rose)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .liquidGlassCard(cornerRadius: 16)
            }
            .buttonStyle(.plain)

            Text("Keychain · On-Device")
                .font(ArkFont.mono(10))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
        .padding(.top, 2)
    }
}


/// Miniature of a color theme: its ambient glows over the canvas, with an accent gradient chip.
private struct PaletteSwatchView: View {
    let palette: ArkPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        ZStack(alignment: .bottomTrailing) {
            ArkTheme.canvas
            RadialGradient(colors: [palette.glow(0, dark: dark), palette.glow(0, dark: dark).opacity(0)], center: .topLeading, startRadius: 0, endRadius: 70)
            RadialGradient(colors: [palette.glow(1, dark: dark), palette.glow(1, dark: dark).opacity(0)], center: .topTrailing, startRadius: 0, endRadius: 60)
            RadialGradient(colors: [palette.glow(2, dark: dark), palette.glow(2, dark: dark).opacity(0)], center: .bottomLeading, startRadius: 0, endRadius: 60)
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [Color(uiColor: palette.accentUI), Color(uiColor: palette.accent2UI)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 30, height: 10)
                .padding(8)
        }
    }
}

private struct EncryptedBackupCard: View {
    @Bindable var store: BotLoftStore
    @State private var exportPassword = ""
    @State private var confirmPassword = ""
    @State private var importPassword = ""
    @State private var includeCredentials = false
    @State private var exportURL: URL?
    @State private var importedData: Data?
    @State private var pendingRestore: EncryptedWorkspaceBackup.Payload?
    @State private var importing = false
    @State private var busy = false
    @State private var errorMessage: String?
    @State private var successMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Encrypted backup", systemImage: "lock.doc")
                .font(ArkFont.semibold(15))
            Text("Export your chats, group chats and attachments. Keep the password safe: it cannot be recovered.")
                .font(ArkFont.regular(12))
                .foregroundStyle(.secondary)
            SecureField("Backup password (10+ characters)", text: $exportPassword)
                .textContentType(.newPassword)
            SecureField("Confirm backup password", text: $confirmPassword)
                .textContentType(.newPassword)
            Toggle("Include direct-login credentials", isOn: $includeCredentials)
                .font(ArkFont.regular(12))
            Text("Off by default. Web-session cookies are never included.")
                .font(ArkFont.regular(11))
                .foregroundStyle(.secondary)
            Button("Create encrypted backup") { exportBackup() }
                .disabled(busy || !store.isWorkspaceLoaded || exportPassword.count < 10 || exportPassword != confirmPassword)
            if let exportURL {
                ShareLink(item: exportURL, preview: SharePreview("BotLoft encrypted backup")) {
                    Label("Share or save to Files", systemImage: "square.and.arrow.up")
                }
            }
            Divider()
            Button("Choose backup from Files") { importing = true }
                .disabled(busy || !store.isWorkspaceLoaded)
            if importedData != nil {
                SecureField("Password for selected backup", text: $importPassword)
                Button("Review restore") { reviewRestore() }
                    .disabled(busy || importPassword.isEmpty)
            }
            if busy { ProgressView() }
            if let successMessage { Text(successMessage).foregroundStyle(.green).font(ArkFont.regular(12)) }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).font(ArkFont.regular(12)) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            do {
                let url = try result.get()
                guard url.startAccessingSecurityScopedResource() else { throw EncryptedWorkspaceBackup.BackupError.invalidFile }
                defer { url.stopAccessingSecurityScopedResource() }
                importedData = try Data(contentsOf: url, options: .mappedIfSafe)
                importPassword = ""
                errorMessage = nil
            } catch { errorMessage = error.localizedDescription }
        }
        .confirmationDialog("Replace all local chats and group chats?", isPresented: Binding(
            get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }
        ), titleVisibility: .visible) {
            Button("Replace local workspace", role: .destructive) { applyRestore() }
            Button("Cancel", role: .cancel) { pendingRestore = nil }
        } message: {
            if let pendingRestore {
                Text("\(pendingRestore.snapshot.messages.count) chats, \(pendingRestore.snapshot.collaborationRooms.count) group chats. \(pendingRestore.credentials == nil ? "Existing logins remain unchanged." : "Included logins will be restored.") This cannot be undone.")
            }
        }
    }

    private func exportBackup() {
        busy = true
        errorMessage = nil
        successMessage = nil
        Task {
            defer { busy = false }
            do {
                let bytes = try await store.createEncryptedBackup(password: exportPassword, includeCredentials: includeCredentials)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("BotLoft-\(UUID().uuidString).botloft")
                try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
                exportURL = url
                exportPassword = ""
                confirmPassword = ""
                successMessage = "Backup ready. Share it or save it to Files."
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func reviewRestore() {
        guard let importedData else { return }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do { pendingRestore = try await store.previewEncryptedBackup(importedData, password: importPassword) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func applyRestore() {
        guard let payload = pendingRestore else { return }
        pendingRestore = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await store.restoreEncryptedBackup(payload)
                importedData = nil
                importPassword = ""
                successMessage = "Workspace restored. Reopen a chat to refresh its server session."
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
