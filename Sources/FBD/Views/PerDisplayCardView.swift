import AppKit
import CoreGraphics
import FBDCore
import SwiftUI

/// Full per-display control page for the Settings → Per-Display tab.
/// Reuses the popover card's building blocks (brightness slider, options
/// menu, filters, DDC panel, disclosure sections) in a roomier layout, plus
/// the connect/disconnect action and the offline state.
@MainActor
struct PerDisplayCardView: View {
    @ObservedObject var display: Display
    @ObservedObject private var settings = SettingsObserver.shared

    /// Confirmation for the soft-disconnect action — shared by the header
    /// button and the options menu; the dialog hangs off the card itself,
    /// which is always present.
    @State private var confirmingDisable = false
    /// Bumped when .fbdDisplayUpdated fires for this display to re-render.
    @State private var refreshTick = 0
    /// Bumped by the refresh handler so the DDC panel re-reads monitor state.
    @State private var ddcRefreshRequest = 0
    /// Bumped by the refresh handler so the XDR section re-syncs the upscale
    /// slider with the display's effective target.
    @State private var xdrSyncRequest = 0

    var body: some View {
        SettingsGroup {
            if display.isOnline {
                BrightnessSliderView(display: display)
                    // Scroll anchor for DisplaySettingsPage: one concrete first row per display
                    // (a Form flattens Section content, so an id on the Section is unreliable).
                    .id(display.id)
                disclosureSection(icon: "slider.horizontal.3", title: "Filters") {
                    FilterControlsView(display: display)
                }
                if display.ddcAvailable {
                    DDCPanelView(display: display, refreshRequest: ddcRefreshRequest)
                } else {
                    // Without this the section simply was not there, which reads as
                    // a bug rather than "this display has no DDC/CI".
                    Text("This display does not support DDC/CI, so its monitor controls (input, speakers, contrast) are unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                DisplaySectionsView(
                    display: display,
                    refreshTick: $refreshTick,
                    xdrSyncRequest: xdrSyncRequest
                )
            } else {
                Text("Display is offline — connect it to control it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .id(display.id)
            }
        } header: {
            header
        }
        .fbdDisableDisplayConfirmation(isPresented: $confirmingDisable, display: display)
        .onReceive(NotificationCenter.default.publisher(for: .fbdDisplayUpdated)) { note in
            if let id = note.userInfo?["displayID"] as? CGDirectDisplayID, id == display.id {
                refreshTick += 1
                xdrSyncRequest += 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .fbdDisplaysChanged)) { _ in
            ddcRefreshRequest += 1
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(display.name)
                .font(.callout.weight(.medium))
                .lineLimit(1)
            Text(display.isOnline ? "online" : "offline")
                .font(.caption2)
                .foregroundStyle(display.isOnline ? .green : .secondary)
            if let mode = display.currentMode, !mode.label.isEmpty {
                Text("\(mode.label)\(mode.refreshLabel.isEmpty ? "" : " · \(mode.refreshLabel)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            // Options menu (ellipsis) — the single entry point for the
            // per-display submenus and quick toggles.
            DisplayOptionsMenuView(
                display: display,
                confirmingDisable: $confirmingDisable,
                refreshTick: $refreshTick
            )

            // Soft-disconnect power button (gated by the connect/disconnect setting).
            if Settings.enableDisconnectOption {
                Button {
                    if display.isOnline {
                        confirmingDisable = true
                    } else {
                        _ = DisconnectController().setEnabled(true, displayID: display.id)
                    }
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(display.isOnline ? .red : .secondary)
                }
                .buttonStyle(.borderless)
                .help(display.isOnline ? "Disable display" : "Re-enable display")
                .accessibilityLabel(display.isOnline ? "Disable display" : "Re-enable display")
                .fbdIconButton()
            }
        }
    }
}
