using WorldTree.Core.Domain;
using WorldTree.Core.Genealogy;
using WorldTree.Core.Graph;

namespace WorldTree.Tests;

public class GedcomTests
{
    [Fact]
    public void Imports_real_gedcom_551_with_relationships_notes_sources_adoption_and_divorce()
    {
        using var env = new TestEnv();
        var r = env.App.ImportGedcom(TestEnv.Fixture("fixture-family-5.5.1.ged"), fixture: true);
        Assert.Equal("5.5.1", r.Version);
        Assert.Equal(20, r.Individuals);
        Assert.Equal(9, r.Families);
        Assert.Equal(1, r.Sources);
        var x = r.XrefToPerson;
        var adam = env.App.Store.GetPerson(x["@I1@"])!;
        Assert.Equal("Adam Fixture", adam.DisplayName);
        Assert.Equal(1850, adam.BirthYear);
        Assert.Equal("Springfield, Ohio, USA", adam.BirthPlace);
        Assert.Equal("Farmer", adam.Occupation);
        Assert.Contains("continued with CONC\nand continued on a new line with CONT.", adam.Notes);
        Assert.True(adam.IsTestFixture);
        Assert.Equal("7F3A9C10-0001-4000-8000-000000000001", adam.ExternalIds["gedcom:uid"]);

        var g = GraphSnapshot.Load(env.App.Db);
        var bio = new HashSet<string> { RelTypes.BiologicalParent };
        Assert.Equal(new[] { x["@I1@"], x["@I2@"] }.OrderBy(s => s), g.Parents(x["@I3@"], bio).Select(p => p.Parent).OrderBy(s => s));
        // adoption preserved as adoptive, not biological
        Assert.Empty(g.Parents(x["@I19@"], bio));
        Assert.Equal(2, g.Parents(x["@I19@"], new HashSet<string> { RelTypes.AdoptiveParent }).Count());
        // divorce → former spouse
        Assert.Single(g.Undirected(x["@I6@"], RelTypes.FormerSpouse));
        // Imported relationships are NOT treated as verified
        Assert.All(env.App.Store.RelationshipsOf(x["@I3@"]), rel => Assert.Equal(RelStatus.Unverified, rel.Status));
        // original record preserved
        Assert.Equal(30L, env.App.Db.Scalar<long>("SELECT COUNT(*) FROM import_records WHERE batch_id=$b", new { b = r.BatchId }));
    }

    [Fact]
    public void Imports_gedcom7_and_exid()
    {
        using var env = new TestEnv();
        var r = env.App.ImportGedcom(TestEnv.Fixture("fixture-v7.ged"), true);
        Assert.Equal("7.0", r.Version);
        Assert.Equal(2, r.Individuals);
        var uma = env.App.Store.GetPerson(r.XrefToPerson["@I1@"])!;
        Assert.Equal("12345", uma.ExternalIds["gedcom:exid:https://example.org/fixture-ids"]);
        var rel = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db)).Calculate(r.XrefToPerson["@I1@"], r.XrefToPerson["@I2@"]);
        Assert.Contains("son", rel.Summary);
    }

    [Fact]
    public void Export_then_reimport_round_trips_people_and_relationships()
    {
        using var env = new TestEnv();
        env.ImportFamily();
        var ged = new GedcomExporter(env.App.Store).Export();
        Assert.StartsWith("0 HEAD", ged);
        Assert.Contains("2 PEDI adopted", ged);
        using var env2 = new TestEnv();
        var r = new GedcomImporter(env2.App.Store).Import(new MemoryStream(System.Text.Encoding.UTF8.GetBytes(ged)), "roundtrip.ged", true);
        Assert.Equal(20, r.Individuals);
        var c1 = env.App.Db.Scalar<long>("SELECT COUNT(*) FROM relationships");
        var c2 = env2.App.Db.Scalar<long>("SELECT COUNT(*) FROM relationships");
        Assert.Equal(c1, c2);
        var frank = env2.App.Store.Search("Frank Fixture").Single();
        var hilda = env2.App.Store.Search("Hilda Miller").Single();
        Assert.Equal("first cousin", new RelationshipCalculator(GraphSnapshot.Load(env2.App.Db)).Calculate(frank.Id, hilda.Id).Findings[0].Label);
    }

    [Fact]
    public void Malformed_gedcom_is_rejected_with_line_number()
    {
        var ex = Assert.Throws<FormatException>(() => GedcomParser.Parse("0 HEAD\nthis is not gedcom\n"));
        Assert.Contains("line 2", ex.Message);
    }

    [Fact]
    public void Database_survives_restart()
    {
        using var env = new TestEnv();
        var x = env.ImportFamily();
        env.App.RootPersonId = x["@I15@"];
        var before = env.App.Store.Stats();
        var app2 = env.Restart();
        Assert.Equal(before["individuals"], app2.Store.Stats()["individuals"]);
        Assert.Equal(before["family_connections"], app2.Store.Stats()["family_connections"]);
        Assert.Equal(x["@I15@"], app2.RootPersonId);
        Assert.Equal("Ned Fixture", app2.Store.GetPerson(x["@I15@"])!.DisplayName);
        Assert.Equal(5, WorldTree.Core.Data.Migrations.CurrentVersion(app2.Db));
    }
}

public class RelationshipTests
{
    [Theory]
    [InlineData(0, 1, "M", false, "son")]
    [InlineData(1, 0, "F", false, "mother")]
    [InlineData(3, 0, "M", false, "great-grandfather")]
    [InlineData(7, 0, "U", false, "5th great-grandparent")]
    [InlineData(0, 4, "F", false, "2nd great-granddaughter")]
    [InlineData(1, 1, "F", false, "sister")]
    [InlineData(1, 1, "M", true, "half-brother")]
    [InlineData(2, 1, "M", false, "uncle")]
    [InlineData(3, 1, "F", false, "great-aunt")]
    [InlineData(1, 2, "F", false, "niece")]
    [InlineData(1, 3, "M", false, "grandnephew")]
    [InlineData(2, 2, "U", false, "first cousin")]
    [InlineData(2, 3, "U", false, "first cousin once removed")]
    [InlineData(3, 2, "U", false, "first cousin once removed")]
    [InlineData(3, 3, "U", false, "second cousin")]
    [InlineData(4, 3, "U", false, "second cousin once removed")]
    [InlineData(2, 4, "U", false, "first cousin twice removed")]
    [InlineData(5, 7, "U", false, "fourth cousin twice removed")]
    [InlineData(13, 13, "U", false, "twelfth cousin")]
    [InlineData(30, 25, "U", false, "24th cousin 5 times removed")]
    public void Kinship_labels(int up, int down, string sex, bool half, string expected) =>
        Assert.Equal(expected, Kinship.Name(up, down, sex, half));

    private static (TestEnv env, Dictionary<string, string> x, RelationshipCalculator calc) Setup()
    {
        var env = new TestEnv();
        var x = env.ImportFamily();
        return (env, x, new RelationshipCalculator(GraphSnapshot.Load(env.App.Db)));
    }

    [Fact]
    public void First_cousins_and_removals_and_second_and_third_cousins()
    {
        var (env, x, calc) = Setup();
        using var _ = env;
        var frankHilda = calc.Calculate(x["@I7@"], x["@I8@"]);
        Assert.Equal("first cousin", frankHilda.Findings[0].Label);
        Assert.Equal(2, frankHilda.Findings[0].CommonAncestorIds.Count); // Adam & Beth as a couple
        Assert.Equal(2, frankHilda.Findings[0].GenerationsUp);
        Assert.Equal("first cousin once removed", calc.Calculate(x["@I11@"], x["@I8@"]).Findings[0].Label); // Jack → Hilda
        Assert.Equal("first cousin once removed", calc.Calculate(x["@I8@"], x["@I11@"]).Findings[0].Label); // symmetric
        Assert.Equal("second cousin", calc.Calculate(x["@I11@"], x["@I12@"]).Findings[0].Label);           // Jack ↔ Lena
        Assert.Equal("second cousin once removed", calc.Calculate(x["@I15@"], x["@I12@"]).Findings[0].Label); // Ned → Lena
        Assert.Equal("third cousin", calc.Calculate(x["@I15@"], x["@I16@"]).Findings[0].Label);            // Ned ↔ Paula
        Assert.Equal("aunt", calc.Calculate(x["@I7@"], x["@I4@"]).Findings[0].Label);                    // Frank → Dora
        Assert.Equal("niece", calc.Calculate(x["@I3@"], x["@I8@"]).Findings[0].Label);                   // Carl → Hilda
        Assert.Equal("great-grandson", calc.Calculate(x["@I1@"], x["@I11@"]).Findings[0].Label);          // Adam → Jack
        Assert.Equal("great-grandfather", calc.Calculate(x["@I11@"], x["@I1@"]).Findings[0].Label);
        // chain is complete and evidence-carrying
        var chain = calc.Calculate(x["@I15@"], x["@I16@"]).Findings[0].Chain;
        Assert.Equal("Ned Fixture", chain.First().Name);
        Assert.Equal("Paula Kranz", chain.Last().Name);
        Assert.Equal(9, chain.Count); // Ned, Jack, Frank, Carl, Adam|Beth, Dora, Hilda, Lena, Paula
        Assert.True(calc.Calculate(x["@I15@"], x["@I16@"]).Findings[0].Provisional); // imported links are unverified
    }

    [Fact]
    public void Half_sibling_adoptive_marriage_inlaw_and_step()
    {
        var (env, x, calc) = Setup();
        using var _ = env;
        Assert.Equal("half-brother", calc.Calculate(x["@I3@"], x["@I17@"]).Findings[0].Label);   // Carl → Quinn
        var sam = calc.Calculate(x["@I11@"], x["@I19@"]);                                           // Jack → Sam (adopted)
        Assert.DoesNotContain(sam.Findings, f => f.Kind == "blood");
        Assert.Contains(sam.Findings, f => f.Label == "adoptive brother");
        Assert.Contains(calc.Calculate(x["@I7@"], x["@I19@"]).Findings, f => f.Label == "adopted son");
        Assert.Equal("wife", calc.Calculate(x["@I3@"], x["@I5@"]).Findings[0].Label);
        Assert.Equal("former spouse", calc.Calculate(x["@I6@"], x["@I20@"]).Findings[0].Label);
        Assert.Contains(calc.Calculate(x["@I5@"], x["@I1@"]).Findings, f => f.Label == "father-in-law");  // Eva → Adam
        Assert.Contains(calc.Calculate(x["@I1@"], x["@I5@"]).Findings, f => f.Label == "daughter-in-law");
        Assert.Contains(calc.Calculate(x["@I3@"], x["@I18@"]).Findings, f => f.Kind == "step");           // Carl → Rosa (father's other wife)
    }

    [Fact]
    public void Unrelated_people_report_no_connection_and_nobody_is_invented()
    {
        var (env, x, _) = Setup();
        using var __ = env;
        var stranger = env.P("Unconnected Stranger", born: 1900, died: 1980);
        var count = env.App.Db.Scalar<long>("SELECT COUNT(*) FROM persons");
        var r = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db)).Calculate(x["@I1@"], stranger.Id);
        Assert.False(r.Found);
        Assert.Equal("No supported connection currently found.", r.Summary);
        Assert.Equal(count, env.App.Db.Scalar<long>("SELECT COUNT(*) FROM persons"));
    }

    [Fact]
    public void Multiple_common_ancestors_produce_alternative_paths()
    {
        using var env = new TestEnv();
        // Double first cousins: two brothers marry two sisters.
        var gp1 = env.P("Gp One", "M", 1800, 1870); var gm1 = env.P("Gm One", "F", 1802, 1875);
        var gp2 = env.P("Gp Two", "M", 1801, 1880); var gm2 = env.P("Gm Two", "F", 1803, 1881);
        var b1 = env.P("Brother A", "M", 1830, 1900); var b2 = env.P("Brother B", "M", 1832, 1901);
        var s1 = env.P("Sister A", "F", 1831, 1902); var s2 = env.P("Sister B", "F", 1833, 1903);
        foreach (var c in new[] { b1, b2 }) { env.Parent(gp1, c); env.Parent(gm1, c); }
        foreach (var c in new[] { s1, s2 }) { env.Parent(gp2, c); env.Parent(gm2, c); }
        var k1 = env.P("Kid One", "U", 1860, 1930); var k2 = env.P("Kid Two", "U", 1861, 1931);
        env.Parent(b1, k1); env.Parent(s1, k1); env.Parent(b2, k2); env.Parent(s2, k2);
        var r = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db)).Calculate(k1.Id, k2.Id);
        Assert.Equal(2, r.Findings.Count(f => f.Kind == "blood"));
        Assert.All(r.Findings.Where(f => f.Kind == "blood"), f => Assert.Equal("first cousin", f.Label));
        Assert.False(r.Findings[0].Provisional);
    }

    [Fact]
    public void Disputed_and_mythological_links_are_excluded_from_documented_blood_relationships()
    {
        using var env = new TestEnv();
        var god = env.P("Sky God", "M", category: PersonCategory.Fictional, layer: EvidenceLayer.Mythological);
        var hero = env.P("Hero King", "M", 1000, 1050, PersonCategory.Historical);
        var heir = env.P("Heir", "M", 1030, 1090, PersonCategory.Historical);
        env.Parent(god, hero, layer: EvidenceLayer.Mythological);
        env.Parent(hero, heir, status: RelStatus.Disputed);
        var doc = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db));
        Assert.False(doc.Calculate(heir.Id, hero.Id).Found);
        Assert.False(doc.Calculate(hero.Id, god.Id).Found);
        var myth = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db, GraphFilter.AllLayers()));
        Assert.Equal("father", myth.Calculate(hero.Id, god.Id).Findings[0].Label);
    }

    [Fact]
    public void Switching_perspective_recalculates_without_modifying_the_master_database()
    {
        var (env, x, calc) = Setup();
        using var _ = env;
        string Hash() => string.Join("|", env.App.Db.Query("SELECT id||status||from_id||to_id FROM relationships ORDER BY id", null, r => r.GetString(0)))
                         + env.App.Db.Scalar<long>("SELECT COUNT(*) FROM persons");
        var before = Hash();
        var target = x["@I8@"]; // Hilda
        Assert.Equal("first cousin", calc.Calculate(x["@I7@"], target).Findings[0].Label);            // from Frank
        Assert.Equal("niece", calc.Calculate(x["@I3@"], target).Findings[0].Label);                   // from Carl
        Assert.Equal("granddaughter", calc.Calculate(x["@I1@"], target).Findings[0].Label);           // from Adam
        Assert.Equal("first cousin twice removed", calc.Calculate(x["@I15@"], target).Findings[0].Label); // from Ned
        Assert.Equal(before, Hash());
    }
}

public class PathFinderTests
{
    [Fact]
    public void Biological_and_social_paths_remain_separate()
    {
        using var env = new TestEnv();
        var a = env.P("Alpha Person", "M", 1950, 2020); var b = env.P("Beta Person", "F", 1951, 2021); var c = env.P("Gamma Person", "F", 1975, 2022);
        env.Link(a, b, RelTypes.ConfirmedFriend);
        env.Parent(b, c);
        var all = new PathFinder(GraphSnapshot.Load(env.App.Db, PathModes.Filter(PathModes.All, false, false))).Find(a.Id, c.Id, PathModes.All);
        Assert.True(all.Found);
        Assert.Equal(2, all.Paths[0].Steps);
        Assert.Contains("not a blood relationship", all.Paths[0].Classification);
        var bio = new PathFinder(GraphSnapshot.Load(env.App.Db, PathModes.Filter(PathModes.Biological, false, false))).Find(a.Id, c.Id, PathModes.Biological);
        Assert.False(bio.Found);
        Assert.Equal("No supported connection currently found.", bio.Message);
        // and the calculator never reports the friend as kin
        var rel = new RelationshipCalculator(GraphSnapshot.Load(env.App.Db)).Calculate(a.Id, c.Id);
        Assert.False(rel.Found);
    }

    [Fact]
    public void Shared_production_is_a_professional_link_not_friendship_and_alternatives_are_found()
    {
        using var env = new TestEnv();
        var x = env.P("Actor X", "M", 1960, category: PersonCategory.PublicFigure, living: true);
        var y = env.P("Actor Y", "F", 1962, category: PersonCategory.PublicFigure, living: true);
        var z = env.P("Director Z", "M", 1950, category: PersonCategory.PublicFigure, living: true);
        var film = env.App.Store.UpsertEntity("production", "Fixture Film", 1999, "fixture:film1");
        env.App.Store.AddParticipation(x.Id, film.Id, "cast", RelStatus.Verified, null);
        env.App.Store.AddParticipation(y.Id, film.Id, "cast", RelStatus.Verified, null);
        env.Link(x, z, RelTypes.Coworker); env.Link(z, y, RelTypes.Coworker);
        var r = new PathFinder(GraphSnapshot.Load(env.App.Db, PathModes.Filter(PathModes.Professional, false, false))).Find(x.Id, y.Id, PathModes.Professional, 3);
        Assert.True(r.Found);
        Assert.Equal(1, r.Paths[0].Steps);
        Assert.Equal("shared", r.Paths[0].Links[0].Category);
        Assert.Contains("not a family or personal relationship", r.Paths[0].Classification);
        Assert.Contains(r.Paths, p => p.Steps == 2 && p.Names.Contains("Director Z"));
        Assert.False(new PathFinder(GraphSnapshot.Load(env.App.Db, PathModes.Filter(PathModes.Social, false, false))).Find(x.Id, y.Id, PathModes.Social).Found);
    }
}
