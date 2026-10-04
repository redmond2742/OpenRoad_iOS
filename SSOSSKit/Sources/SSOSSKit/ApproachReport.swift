//
//  ApproachReport.swift
//  SSOSSKit
//
//  Telling somebody, as a fact of its own.
//
//  An approach can be obstructed for a year without anybody outside the app
//  knowing. The thing that changes that is a document leaving the phone — a PDF
//  in an email to a maintenance supervisor — and until now nothing recorded that
//  it had happened. The next person picked the same corridor, exported the same
//  blocked approaches, and sent them again.
//
//  A report is deliberately **not** an observation. An observation says what the
//  sight line looked like; this says who has been told about it. Writing it as a
//  verdict would be worse than useless — the approach is still obstructed, and a
//  "reported" status would make it stop reading that way, which is the one thing
//  that must not happen.
//

import Foundation

/// One approach appearing in one document that left the phone.
public struct ApproachReport: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var approach: ApproachKey
    public var reportedAt: Date

    /// What the approach was called at the moment it was sent.
    ///
    /// Copied in rather than looked up, for the same reason an observation
    /// denormalises its street names: the document said what it said, and a tag
    /// changed afterwards must not rewrite history.
    public var status: TagID?

    /// The file that carried it — "openroad-photos-2026-09-17.pdf".
    ///
    /// The only thread back from "we told them" to *what* we told them, once the
    /// PDF is in somebody's inbox and no longer on the phone.
    public var documentName: String?

    public init(
        id: UUID = UUID(),
        approach: ApproachKey,
        reportedAt: Date = Date(),
        status: TagID? = nil,
        documentName: String? = nil
    ) {
        self.id = id
        self.approach = approach
        self.reportedAt = reportedAt
        self.status = status
        self.documentName = documentName
    }

    /// Written by hand for the same reason `Observation`'s is: a field added
    /// later must not fail the decode of a file written before it existed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        approach = try container.decode(ApproachKey.self, forKey: .approach)
        reportedAt = try container.decode(Date.self, forKey: .reportedAt)
        status = try container.decodeIfPresent(TagID.self, forKey: .status)
        documentName = try container.decodeIfPresent(String.self, forKey: .documentName)
    }
}
