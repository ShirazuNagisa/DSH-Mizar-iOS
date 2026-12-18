//
//  AgentSwitchLoadingView.swift
//  DSH-Mizar
//
//  A full-root cover shown while the app changes agent. Switching can replace
//  the host, socket and visible session set, so the screen underneath must not
//  remain tappable or reachable by VoiceOver during the transition.
//

import SwiftUI
import UIKit

struct AgentSwitchLoadingView: View {
    let target: AgentTarget
    let error: String?
    let onRetry: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentVisible = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: Theme.Space.xl) {
                        AgentMark(engine: target.engine, size: 64)
                            .frame(width: 96, height: 96)
                            .background(
                                Color(uiColor: .secondarySystemBackground),
                                in: RoundedRectangle(
                                    cornerRadius: Theme.Radius.lg,
                                    style: .continuous,
                                ),
                            )

                        VStack(spacing: Theme.Space.sm) {
                            Text(target.title)
                                .font(.title2.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("agentSwitch.agent")

                            if let error {
                                failure(error)
                            } else {
                                loading
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Theme.Space.xxl)
                    .padding(.vertical, Theme.Space.huge)
                    .frame(minHeight: proxy.size.height)
                    .opacity(contentVisible ? 1 : 0)
                    .scaleEffect(contentVisible ? 1 : (reduceMotion ? 1 : 0.985))
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("agentSwitch.loading")
        .onAppear {
            if reduceMotion {
                contentVisible = true
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    contentVisible = true
                }
            }
        }
    }

    private var loading: some View {
        VStack(spacing: Theme.Space.md) {
            ProgressView()
                .controlSize(.regular)
                .accessibilityLabel(Text("Switching agent…"))
                .accessibilityValue(Text(target.title))
                .accessibilityIdentifier("agentSwitch.progress")

            Text("Switching agent…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
                .accessibilityIdentifier("agentSwitch.status")
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: Theme.Space.lg) {
            Label("Could not switch agent", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHeading(.h2)
                .accessibilityIdentifier("agentSwitch.error")

            if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("agentSwitch.error.message")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.md) {
                    dismissButton
                    retryButton
                }

                VStack(spacing: Theme.Space.sm) {
                    retryButton
                    dismissButton
                }
            }
            .padding(.top, Theme.Space.sm)
        }
    }

    private var retryButton: some View {
        Button(action: onRetry) {
            Label("Try again", systemImage: "arrow.clockwise")
                .foregroundStyle(Theme.onAccent)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("agentSwitch.retry")
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Label("Back", systemImage: "chevron.left")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("agentSwitch.back")
    }
}
