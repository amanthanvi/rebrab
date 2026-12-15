//
//  ArrivalPromptView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI

/// MB-SEC-042's prompt: one row per app waiting for an answer, each with Show, Hide and (when it's on) Always Hidden. A row
/// answered says what came of it, and VoiceOver hears it: placed, left where it is and why, refused and why, or nothing
/// changed and why.
struct ArrivalPromptView: View {
    let triage: ArrivalTriage
    /// The questions waiting when the prompt opened: an answered row stays, with its outcome, until the prompt closes.
    let questions: [ArrivalInbox.Question]
    let answers: [ArrivalInbox.Answer]
    /// The app's name, and its icon's name when that says more.
    let names: (ArrivalInbox.Question) -> (app: String, icon: String?)
    let close: () -> Void

    /// Taller than this, the rows scroll (the inbox holds at most ArrivalInbox.capacity).
    private static let maxRowsHeight: CGFloat = 320

    @State private var outcomes: [String: ArrivalTriage.AnswerOutcome] = [:]
    @State private var answering: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New in the menu bar")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Where should these apps’ icons go?")
                .font(.callout)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(questions, id: \.app) { question in
                        row(question)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maxRowsHeight)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 360)
    }

    private func row(_ question: ArrivalInbox.Question) -> some View {
        let (appName, iconName) = names(question)
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(appName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let iconName {
                    Text(iconName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let outcome = outcomes[question.app] {
                Text(Self.text(for: outcome))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ForEach(answers, id: \.self) { answer in
                        Button(Self.title(for: answer)) {
                            reply(answer, to: question, appName: appName)
                        }
                        .disabled(answering.contains(question.app))
                        .accessibilityLabel(Text("\(Self.title(for: answer)): \(appName)"))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(appName))
    }

    /// One answer per row: a second press, or a press on another of its buttons while the first is answered, does nothing.
    private func reply(_ answer: ArrivalInbox.Answer, to question: ArrivalInbox.Question, appName: String) {
        guard outcomes[question.app] == nil, !answering.contains(question.app) else { return }
        answering.insert(question.app)
        Task { @MainActor in
            let outcome = await triage.answer(question.app, with: answer)
            outcomes[question.app] = outcome
            answering.remove(question.app)
            RebrabHUD.announce("\(appName): \(Self.text(for: outcome))")
        }
    }

    static func title(for answer: ArrivalInbox.Answer) -> String {
        switch answer {
        case .show: String(localized: "Show", comment: "A new app's icons go to Visible")
        case .hide: String(localized: "Hide", comment: "A new app's icons go to Hidden")
        case .alwaysHide: String(localized: "Always Hidden", comment: "A new app's icons go to Always Hidden")
        }
    }

    static func text(for outcome: ArrivalTriage.AnswerOutcome) -> String {
        switch outcome {
        case .placed:
            String(localized: "Done.")
        case let .assigned(why):
            String(localized: "Done. \(why)")
        case let .refused(reason):
            String(localized: "Its section is set, but Rebrab left it where macOS put it: \(reason).")
        case let .notAssigned(reason):
            String(localized: "Nothing changed: \(reason). It still waits.", comment: "A new app's answer that changed nothing")
        case .gone:
            String(localized: "Its icon is gone, so there was nothing to place.")
        case .noLongerAsked:
            String(localized: "Rebrab stopped asking about it, so it stays where it is.", comment: "An answer to a question that lapsed")
        }
    }
}
