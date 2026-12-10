namespace WorldTree.Core.Domain;

public sealed record Person
{
    public string Id { get; init; } = Guid.NewGuid().ToString();
    public string? GivenName { get; init; }
    public string? Surname { get; init; }
    public string DisplayName { get; init; } = "";
    public string Sex { get; init; } = "U";               // M | F | X | U
    public string? BirthDate { get; init; }
    public string? BirthPlace { get; init; }
    public string? DeathDate { get; init; }
    public string? DeathPlace { get; init; }
    public int? BirthYear { get; init; }
    public int? DeathYear { get; init; }
    public bool IsLiving { get; init; }
    public bool IsMinor { get; init; }
    public string Category { get; init; } = PersonCategory.Private;
    public string Layer { get; init; } = EvidenceLayer.Documented;
    public string Visibility { get; init; } = Visibilities.Private;
    public string? Occupation { get; init; }
    public string? Summary { get; init; }
    public string? Notes { get; init; }
    public bool IsTestFixture { get; init; }
    public string? MergedInto { get; init; }
    public List<string> AlternateNames { get; init; } = [];
    public Dictionary<string, string> ExternalIds { get; init; } = [];
}

public sealed record Relationship
{
    public string Id { get; init; } = Guid.NewGuid().ToString();
    public string FromId { get; init; } = "";
    public string ToId { get; init; } = "";
    public string Type { get; init; } = "";
    public string Category { get; init; } = "";
    public string Status { get; init; } = RelStatus.Unverified;
    public string Layer { get; init; } = EvidenceLayer.Documented;
    public double Confidence { get; init; } = 0.5;
    public string? Detail { get; init; }
    public string? StartDate { get; init; }
    public string? EndDate { get; init; }
    public string? SourceId { get; init; }
    public string CreatedBy { get; init; } = "user";
}

public sealed record Source
{
    public string Id { get; init; } = Guid.NewGuid().ToString();
    public string Title { get; init; } = "";
    public string? Url { get; init; }
    public string Kind { get; init; } = SourceKinds.Secondary;
    public string? Citation { get; init; }
    /// <summary>Key of the underlying original record. Two sources sharing an origin key are NOT independent confirmation.</summary>
    public string? OriginKey { get; init; }
    public string? AccessPolicy { get; init; }
}

public sealed record Evidence(string Id, string? SourceId, string? PersonId, string? RelationshipId, string Claim, string? Quote, string? TimestampRef, string ExtractedBy, string Status);

public sealed record GraphEntity(string Id, string Kind, string Name, int? Year, string? ExternalKey);

public static class PersonCategory
{
    public const string Private = "private", PublicFigure = "public_figure", Historical = "historical", Participant = "participant", Fictional = "fictional";
}

public static class EvidenceLayer
{
    public const string Documented = "documented", Disputed = "disputed", Traditional = "traditional", Legendary = "legendary", Mythological = "mythological", Fictional = "fictional";
    public static readonly string[] All = [Documented, Disputed, Traditional, Legendary, Mythological, Fictional];
}

public static class Visibilities
{
    public const string Private = "private", Family = "family", Participants = "participants", Public = "public";
}

public static class RelStatus
{
    /// <summary>AI finding awaiting human review.</summary>
    public const string Proposed = "proposed";
    /// <summary>Accepted/imported but not independently corroborated.</summary>
    public const string Unverified = "unverified";
    public const string Verified = "verified";
    public const string Disputed = "disputed";
    public const string Rejected = "rejected";
}

public static class SourceKinds
{
    public const string OriginalRecord = "original_record", Secondary = "secondary", Tertiary = "tertiary", UserTree = "user_tree", Media = "media", Database = "database";
}

/// <summary>Catalog of supported edge types. Directed edges read "from is TYPE of to" (e.g. from=parent, to=child).</summary>
public static class RelTypes
{
    public const string BiologicalParent = "biological_parent";
    public const string AdoptiveParent = "adoptive_parent";
    public const string StepParent = "step_parent";
    public const string FosterParent = "foster_parent";
    public const string Godparent = "godparent";
    public const string Spouse = "spouse";
    public const string FormerSpouse = "former_spouse";
    public const string Sibling = "sibling";                 // only when parents are unknown; computed otherwise
    public const string ConfirmedFriend = "confirmed_friend";
    public const string MutualFollow = "mutual_follow";
    public const string DocumentedAcquaintance = "documented_acquaintance";
    public const string PersonalAssociation = "authorized_personal_association";
    public const string CoStar = "co_star";
    public const string Directed = "director_of";
    public const string Produced = "producer_of";
    public const string Coworker = "coworker";
    public const string MusicalCollaborator = "musical_collaborator";
    public const string Representative = "professional_representative";
    public const string Successor = "successor";              // from succeeded to
    public const string HistoricalAssociate = "historical_associate";
    public const string PoliticalAlliance = "political_alliance";
    public const string DocumentedRelative = "documented_relative"; // stated kinship of unknown exact path (e.g. "my cousin")

    public static readonly Dictionary<string, (string Category, bool Directed, string Label)> Catalog = new()
    {
        [BiologicalParent] = ("biological", true, "biological parent"),
        [AdoptiveParent] = ("legal", true, "adoptive parent"),
        [StepParent] = ("legal", true, "stepparent"),
        [FosterParent] = ("legal", true, "foster parent"),
        [Godparent] = ("legal", true, "godparent"),
        [Spouse] = ("legal", false, "spouse"),
        [FormerSpouse] = ("legal", false, "former spouse"),
        [Sibling] = ("biological", false, "sibling"),
        [ConfirmedFriend] = ("social", false, "confirmed friend"),
        [MutualFollow] = ("social", false, "mutual follow"),
        [DocumentedAcquaintance] = ("social", false, "documented acquaintance"),
        [PersonalAssociation] = ("social", false, "authorized personal association"),
        [CoStar] = ("professional", false, "co-star"),
        [Directed] = ("professional", true, "director"),
        [Produced] = ("professional", true, "producer"),
        [Coworker] = ("professional", false, "coworker"),
        [MusicalCollaborator] = ("professional", false, "musical collaborator"),
        [Representative] = ("professional", true, "professional representative"),
        [Successor] = ("historical", true, "successor"),
        [HistoricalAssociate] = ("historical", false, "historical associate"),
        [PoliticalAlliance] = ("historical", false, "political alliance"),
        [DocumentedRelative] = ("biological", false, "documented relative (unspecified path)"),
    };

    public static string CategoryOf(string type) => Catalog.TryGetValue(type, out var c) ? c.Category : "social";
    public static bool IsParentType(string t) => t is BiologicalParent or AdoptiveParent or StepParent or FosterParent;
}
