//
//  SendingSettingsView.swift
//  DSH-Mizar
//
//  What happens to a message sent while the agent is still working.
//
//  The two behaviours are one switch because they are one decision: hand it to
//  the running turn as guidance now, or keep it on the phone until the turn
//  ends. A toggle rather than a picker -- there are two answers, and the footer
//  says what each one does in plain words, which a picker would only hide one
//  level down. The composer and the held-prompt bar read the same value
//  (``MizarSettings/guidedSendByDefault``), which is what makes this a setting
//  and not a picture of one.
//

import MizarKit
import SwiftUI

struct SendingSettingsView: View {
    @Environment(AppModel.self) private var model
    /// Closes the settings sheet this page was pushed in.
    var onDone: (() -> Void)?

    /// The one switch every haptic in the app answers to.
    @AppStorage(Haptics.storageKey) private var hapticsEnabled = true

    var body: some View {
        SettingsPage(title: "Sending Preferences", onDone: onDone) {
            List {
                Section {
                    SettingsDemoCatalog.guidedSend(guided: model.settings.values.guidedSendByDefault)
                    Toggle(isOn: Binding(
                        get: { model.settings.values.guidedSendByDefault },
                        set: { model.settings.values.guidedSendByDefault = $0 },
                    )) {
                        SettingsRowLabel("Default to guided send", systemImage: "paperplane")
                    }
                    .accessibilityIdentifier("settings.send.guidedSend")
                } header: {
                    SettingsSectionHeader("Sending")
                } footer: {
                    SettingsFootnote(
                        apple: "Messages sent mid-turn guide the current task.",
                        classic: String(
                            localized: "On, a message sent while a turn is running is handed to the model immediately as guidance, without interrupting it. Off, it waits in a bar above the field and is sent when the turn ends; the bar can also send it as guidance now, put it back in the field, or throw it away.",
                        ),
                    )
                }

                voiceInputSection

                // The rewriter's second half: where the rewrite runs. It is a
                // switch about the operator's text leaving the phone, so it
                // sits on its own shelf with its own footer rather than beside
                // the send behaviour.
                Section {
                    Toggle(isOn: Binding(
                        get: { model.settings.values.enhanceWithDesktopModel },
                        set: { model.settings.values.enhanceWithDesktopModel = $0 },
                    )) {
                        SettingsRowLabel("Use the desktop session model", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("settings.send.enhanceDesktop")
                } header: {
                    SettingsSectionHeader("Prompt Enhancement")
                } footer: {
                    SettingsFootnote(
                        apple: "Rewrites drafts with the paired computer's model.",
                        classic: String(
                            localized: "Off, the rewrite runs on this iPhone's on-device model and the draft never leaves the phone. On, the draft is sent to the paired computer, which rewrites it with the session's model; the computer must be connected. On the on-device path a phone whose model is unavailable cannot rewrite at all.",
                        ),
                    )
                }

                gesturesSection
            }
            .appleSettingsListStyle(enabled: true)
        }
    }

    // MARK: - Voice Input

    private var voiceInputSection: some View {
        Section {
            SettingsDemoCatalog.holdToDictate(enabled: model.settings.values.holdToDictateEnabled)
            Toggle(isOn: binding(\.holdToDictateEnabled)) {
                SettingsRowLabel("Hold to dictate", systemImage: "mic")
            }
            .accessibilityIdentifier("settings.input.holdToDictate")

            Toggle(isOn: binding(\.dictationAutoSend)) {
                SettingsRowLabel("Auto-send after dictation", systemImage: "arrow.up.circle")
            }
            .disabled(!model.settings.values.holdToDictateEnabled)
            .accessibilityIdentifier("settings.input.dictationAutoSend")
        } header: {
            SettingsSectionHeader("Voice Input")
        } footer: {
            SettingsFootnote(
                apple: "Press and hold the input field to dictate.",
                classic: String(
                    localized: "Press and hold the resting input field to dictate, then release to transcribe. Slide up to cancel. Auto-send sends the finished transcript without a tap on send.",
                ),
            )
        }
    }

    // MARK: - Gestures & Feedback

    private var gesturesSection: some View {
        Section {
            SettingsDemoCatalog.drawerSwipe(enabled: model.settings.values.swipeToOpenDrawers)
            Toggle(isOn: binding(\.swipeToOpenDrawers)) {
                SettingsRowLabel("Swipe to open sidebars", systemImage: "hand.draw")
            }
            .accessibilityIdentifier("settings.gestures.swipeDrawers")

            Toggle(isOn: binding(\.scrollDismissesKeyboard)) {
                SettingsRowLabel("Swipe down to hide keyboard", systemImage: "keyboard.chevron.compact.down")
            }
            .accessibilityIdentifier("settings.input.scrollDismissesKeyboard")

            Toggle(isOn: binding(\.autoFocusComposerOnOpen)) {
                SettingsRowLabel("Focus input on open", systemImage: "text.cursor")
            }
            .accessibilityIdentifier("settings.input.autoFocusComposer")

            Toggle(isOn: $hapticsEnabled) {
                SettingsRowLabel("Haptics", systemImage: "hand.tap")
            }
            .mizarFeedback(.selection, trigger: hapticsEnabled)
            .accessibilityIdentifier("settings.haptics")
        } header: {
            SettingsSectionHeader("Gestures & Feedback")
        } footer: {
            SettingsFootnote(
                apple: "Control drawer swipes, keyboard behavior, and haptic feedback.",
                classic: String(
                    localized: "Control whether a horizontal swipe opens a drawer, whether dragging the conversation hides the keyboard, and whether opening a session focuses the input field.",
                ),
            )
        }
    }

    private func binding<T: Equatable>(
        _ keyPath: WritableKeyPath<MizarSettings, T>,
    ) -> Binding<T> {
        Binding(
            get: { model.settings.values[keyPath: keyPath] },
            set: { newValue in
                guard model.settings.values[keyPath: keyPath] != newValue else { return }
                model.settings.values[keyPath: keyPath] = newValue
            },
        )
    }
}
