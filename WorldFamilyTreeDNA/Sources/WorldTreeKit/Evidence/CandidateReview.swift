import Foundation

/// The user's decisions on research candidates. Nothing a mission finds changes the tree until it is accepted here,
/// and every acceptance is reversible or non-destructive:
/// - parent links from another tree become a confirmed identity link (both records stay as they are);
/// - record leads become a cited source (its reliability comes from the provider, so a WikiTree lead never verifies);
/// - merge proposals run the reversible merge (undo from Evidence Center);
/// - extracted facts are only marked accepted — the user enters them through the person editor.
public struct CandidateReview {
    let store: WorldStore
    public init(store: WorldStore) { self.store = store }

    public enum Outcome: Equatable, Sendable {
        case identityLinked(String)
        case cited(String)
        case merged(logId: String)
        case acknowledged
    }

    @discardableResult
    public func accept(_ candidateId: String) throws -> Outcome {
        guard let c = try store.candidates(state: nil, limit: 100_000).first(where: { $0.id == candidateId }) else { throw StoreError.notFound("candidate") }
        guard c.state == .pending else { throw StoreError.invalid("This candidate was already reviewed.") }
        let outcome: Outcome
        switch c.kind {
        case .parentLink:
            guard let subject = c.subjectId, let other = c.payload["matchedPerson"] else { throw StoreError.invalid("Candidate has no matched person.") }
            if try store.isAncestor(subject, of: other) || store.isAncestor(other, of: subject) {
                throw StoreError.circularAncestry("Linking these records would make a person their own ancestor.")
            }
            let existing = try store.identityLinks().first { Set([$0.personA, $0.personB]) == Set([subject, other]) }
            let link: IdentityLink
            if let existing {
                try store.setIdentityLink(existing.id, state: .confirmed); link = existing
            } else {
                link = try store.proposeIdentityLink(subject, other, score: Int(c.payload["points"] ?? "") ?? 0,
                                                     rationale: "Accepted from Ancestor Recovery: \(c.rationale)", state: .confirmed)
            }
            outcome = .identityLinked(link.id)
        case .recordLead:
            guard let subject = c.subjectId, let rid = c.payload["resultId"] else { throw StoreError.invalid("Candidate has no record.") }
            let cite = try store.citeResearchResult(rid, subjectType: .person, subjectId: subject, note: "Accepted record lead")
            outcome = .cited(cite.id)
        case .merge:
            guard let keep = c.payload["keep"], let remove = c.payload["remove"] else { throw StoreError.invalid("Merge proposal is incomplete.") }
            outcome = .merged(logId: try IdentityMatcher(store: store).merge(keep: keep, remove: remove))
        case .person, .extractedFact:
            outcome = .acknowledged
        }
        try store.setCandidate(c.id, state: .accepted)
        try store.remember(kind: .confirmed, subject: c.title, content: "Accepted: \(c.rationale)", refType: "candidate", refId: c.id)
        return outcome
    }

    public func reject(_ candidateId: String) throws {
        try store.setCandidate(candidateId, state: .rejected)
    }
}
