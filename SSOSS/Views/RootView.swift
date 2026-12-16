//
//  RootView.swift
//  SSOSS
//

import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject var app: AppState
    @State private var selection: Tab = .record

    /// The tab bar draws no background of its own over the camera, so the grey
    /// SwiftUI gives unselected items disappeared into the road. `label` is
    /// black on a bright picture and white on a dark one, which is the right
    /// answer on the other three screens too.
    init() {
        UITabBar.appearance().unselectedItemTintColor = .label
    }

    /// Four working tabs and Settings: drive it, look at what came back, see
    /// it on a map, check it against the signal timing. Recordings live under
    /// Process, and Assignments under Map, because they are ways into those
    /// questions rather than separate ones.
    enum Tab: Hashable {
        case record, process, map, timing, settings
    }

    var body: some View {
        TabView(selection: $selection) {
            RecordView()
                .tabItem { Label("Record", systemImage: "record.circle") }
                // Gone for the duration of the drive. Every one of these leads
                // away from the recording, and the one moment they are worth
                // nothing is the one moment a mis-tap costs the most.
                .toolbar(app.isDriving ? .hidden : .visible, for: .tabBar)
                .tag(Tab.record)

            ResultsView()
                .tabItem { Label("Process", systemImage: "photo.on.rectangle.angled") }
                // The memoised count. This is evaluated on every render of the
                // root view, and the underlying scan reads a directory and
                // decodes a JSON file per recording.
                //
                // Hidden while recording: the work waiting at home is not the
                // driver's problem mid-drive, and a red number in the corner of
                // a windscreen reads as something wrong with the recording. It
                // comes back the moment the drive stops — a zero badge draws
                // nothing at all.
                .badge(app.isDriving ? 0 : app.pendingCounts.total)
                .tag(Tab.process)

            ApproachesView()
                .tabItem { Label("Map", systemImage: "map") }
                .tag(Tab.map)

            CorridorListView()
                // Not hidden while recording, unlike Record's own bar: a
                // diagram drawn against the timing is precisely the thing
                // worth glancing at mid-drive.
                .tabItem { Label("Timing", systemImage: "chart.xyaxis.line") }
                .tag(Tab.timing)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .tint(.ssossAccent)
        // Measured once here, for every screen in every tab. They all fill the
        // window, so this is the size each of them has — on a phone, on an
        // iPad, and in an iPad window narrowed into Split View.
        .measuresScreenLayout()
        .task {
            app.refreshPendingCounts()
            app.refreshCoverage()
        }
        // A bundle's zip tapped in Mail, Messages, AirDrop or Files and opened
        // in OpenRoad. Unpacked and then opened on the Process tab, unless a
        // drive is being recorded, when it waits under Process › Bundles.
        .onOpenURL { url in
            guard url.isFileURL else { return }
            let open = !app.isDriving
            if open { selection = .process }
            Task { await app.sharedBundles.importBundle(from: url, open: open) }
        }
        .overlay(alignment: .bottom) {
            if app.sharedBundles.isImporting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Opening bundle…").font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 70)
                .transition(.opacity)
            }
        }
        .alert(
            "Could not open the bundle",
            isPresented: Binding(
                get: { app.sharedBundles.importError != nil },
                set: { if !$0 { app.sharedBundles.importError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.sharedBundles.importError ?? "")
        }
    }
}

// MARK: - Shared style

extension Color {
    /// A signal-green accent, which is what the app is about.
    static let ssossAccent = Color(red: 0.16, green: 0.71, blue: 0.44)
    static let ssossWarning = Color(red: 0.98, green: 0.72, blue: 0.16)
    /// For switches that only change what is on screen. Green is reserved for
    /// the app's own subject — a clear approach, a good fix — and a map that is
    /// merely showing is not a verdict about anything.
    static let ssossBlue = Color(red: 0.20, green: 0.55, blue: 1.0)
}

/// The rounded card the app groups information into.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

/// An empty-state panel: a symbol, a title, an explanation, and a way forward.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(.ssossAccent)
                    .padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    RootView().environmentObject(AppState())
}
