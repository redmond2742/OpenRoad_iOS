//
//  Assignment.swift
//  SSOSSKit
//
//  A list of approaches somebody has been asked to check.
//
//  Generated from the priority ranking and then editable, so the ranking drives
//  the workflow without taking the decision away from whoever is dispatching.
//

import Foundation

public struct Assignment: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var createdAt: Date
    public var dueDate: Date?
    public var approaches: [ApproachKey]
    /// Approaches within this assignment that have been reviewed.
    public var completedApproaches: Set<ApproachKey>
    public var notes: String?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        dueDate: Date? = nil,
        approaches: [ApproachKey] = [],
        completedApproaches: Set<ApproachKey> = [],
        notes: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.dueDate = dueDate
        self.approaches = approaches
        self.completedApproaches = completedApproaches
        self.notes = notes
    }

    public var isComplete: Bool {
        !approaches.isEmpty && completedApproaches.count >= approaches.count
    }

    public var progress: Double {
        guard !approaches.isEmpty else { return 0 }
        return Double(completedApproaches.count) / Double(approaches.count)
    }

    public var remaining: [ApproachKey] {
        approaches.filter { !completedApproaches.contains($0) }
    }

    public var isOverdue: Bool {
        guard let dueDate, !isComplete else { return false }
        return dueDate < Date()
    }

    public mutating func markComplete(_ key: ApproachKey) {
        // Match on identity rather than equality, so a re-imported feed that
        // moved an approach to another leg still closes it out.
        if let existing = approaches.first(where: { $0.matches(key) }) {
            completedApproaches.insert(existing)
        }
    }

    public func contains(_ key: ApproachKey) -> Bool {
        approaches.contains { $0.matches(key) }
    }
}

public enum AssignmentGenerator {

    /// The highest-priority approaches, ready to become an assignment.
    ///
    /// Optionally skips approaches already covered by an open assignment, so two
    /// crews are not sent to the same corner.
    public static func propose(
        from summaries: [ApproachSummary],
        count: Int,
        excluding excluded: Set<String> = []
    ) -> [ApproachSummary] {
        summaries
            .filter { !excluded.contains(ApproachInventory.indexKey($0.key)) }
            .sorted(by: .priority)
            .prefix(max(0, count))
            .map { $0 }
    }

    /// A default title: the date, plus what is driving the list.
    public static func suggestedTitle(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return "Inspection \(formatter.string(from: date))"
    }
}
