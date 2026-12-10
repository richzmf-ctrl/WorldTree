using WorldTree.Core.Domain;
using WorldTree.Core.Graph;

namespace WorldTree.Tests;

public class FameLinesTests
{
    /// <summary>Builds a straight ancestral line of <paramref name="generations"/> above the root and returns it (index 0 = root).</summary>
    private static List<Person> Line(TestEnv env, int generations, string prefix)
    {
        var line = new List<Person> { env.P(prefix + " Root", "M", 1990, living: true) };
        for (var i = 1; i <= generations; i++)
        {
            var p = env.P($"{prefix} Ancestor {i}", i % 2 == 0 ? "F" : "M", 1990 - 30 * i, 2050 - 30 * i);
            env.Parent(p, line[^1]);
            line.Add(p);
        }
        return line;
    }

    [Fact]
    public void Finds_famous_relatives_through_ancestors_with_correct_cousin_labels()
    {
        using var env = new TestEnv();
        var line = Line(env, 4, "Fx");
        // Collateral branch from the great-great-grandparent (gen 4): child → grandchild (famous)
        var aunt = env.P("Branch Child", "F", 1880, 1950);
        env.Parent(line[4], aunt);
        var star = env.P("Famous Fixture Star", "F", 1910, 1990, PersonCategory.PublicFigure);
        env.Parent(aunt, star);
        // A famous sibling of the father (gen 1 collateral) → uncle
        var uncle = env.P("Famous Fixture Uncle", "M", 1958, 2020, PersonCategory.Historical);
        env.Parent(line[2], uncle);

        var r = new FameLinesEngine(GraphSnapshot.Load(env.App.Db)).Discover(line[0].Id);
        Assert.Equal(4, r.AncestorsExplored);
        Assert.Equal(4, r.DeepestGeneration);
        var starRel = r.Lines.SelectMany(l => l.FamousRelatives).Single(f => f.Name == "Famous Fixture Star");
        Assert.Equal("first cousin twice removed", starRel.Relationship);   // up 4, down 2
        var uncleRel = r.Lines.SelectMany(l => l.FamousRelatives).Single(f => f.Name == "Famous Fixture Uncle");
        Assert.Equal("uncle", uncleRel.Relationship);                         // up 2, down 1
        var card = r.Lines.Single(l => l.FamousRelatives.Any(f => f.Name == "Famous Fixture Star"));
        Assert.Equal("2nd great-grandmother", card.AncestorLabel);
        Assert.Equal(5, card.LineFromRoot.Count);                              // root + 4 ancestors
        Assert.Equal(3, starRel.LineFromAncestor.Count);                       // ancestor → child → star
        Assert.Single(r.Frontier);                                             // the top ancestor has no parents yet
    }

    [Fact]
    public void Never_stops_at_fifth_great_grandparents_unlimited_generations()
    {
        using var env = new TestEnv();
        var line = Line(env, 40, "Deep");          // 40 generations up — far beyond a 5th great-grandparent (7)
        var collateral = env.P("Deep Collateral", "M", 700, 760);
        env.Parent(line[40], collateral);
        var cur = collateral;
        for (var i = 0; i < 37; i++) { var c = env.P($"Deep Desc {i}", "U", 760 + i * 30, 820 + i * 30); env.Parent(cur, c); cur = c; }
        var famous = env.P("Very Distant Famous Person", "F", 1900, 1980, PersonCategory.Historical);
        env.Parent(cur, famous);                    // famous is 39 generations below the 40th ancestor
        var r = new FameLinesEngine(GraphSnapshot.Load(env.App.Db)).Discover(line[0].Id);
        Assert.Equal(40, r.DeepestGeneration);
        var f = r.Lines.SelectMany(l => l.FamousRelatives).Single();
        Assert.Equal("38th cousin once removed", f.Relationship);              // min(40,39)-1 = 38, removed 1
        Assert.Equal("38th great-grandmother", r.Lines.Single(l => l.FamousRelatives.Count > 0).AncestorLabel);
    }

    [Fact]
    public void Famous_ancestors_half_relations_couples_and_nearest_ancestor_rule()
    {
        using var env = new TestEnv();
        var root = env.P("Hr Root", "F", 1990, living: true);
        var dad = env.P("Hr Dad", "M", 1960, 2030); var mom = env.P("Hr Mom", "F", 1962, 2030);
        env.Parent(dad, root); env.Parent(mom, root);
        var gpa = env.P("Hr Grandpa", "M", 1930, 2000, PersonCategory.Historical); // famous ancestor himself
        var gma = env.P("Hr Grandma", "F", 1932, 2001);
        env.Parent(gpa, dad); env.Parent(gma, dad);
        // Full aunt (both grandparents) who is famous
        var aunt = env.P("Hr Famous Aunt", "F", 1963, 2040, PersonCategory.PublicFigure);
        env.Parent(gpa, aunt); env.Parent(gma, aunt);
        // Half-uncle: grandpa + another woman
        var other = env.P("Hr Other Wife", "F", 1935, 2005);
        var halfUncle = env.P("Hr Famous Half Uncle", "M", 1965, 2041, PersonCategory.PublicFigure);
        env.Parent(gpa, halfUncle); env.Parent(other, halfUncle);
        // Aunt's famous son must be claimed by the nearest ancestor (grandparents), not anything higher.
        var cousin = env.P("Hr Famous Cousin", "M", 1990, 2060, PersonCategory.PublicFigure);
        env.Parent(aunt, cousin);
        var gg = env.P("Hr Great Grandpa", "M", 1900, 1970); env.Parent(gg, gpa);

        var r = new FameLinesEngine(GraphSnapshot.Load(env.App.Db)).Discover(root.Id);
        var all = r.Lines.SelectMany(l => l.FamousRelatives).ToDictionary(f => f.Name);
        Assert.Equal("aunt", all["Hr Famous Aunt"].Relationship);
        Assert.True(all["Hr Famous Aunt"].ThroughAncestorCouple);
        Assert.Equal("half-uncle", all["Hr Famous Half Uncle"].Relationship);
        Assert.Equal("first cousin", all["Hr Famous Cousin"].Relationship);
        Assert.Contains(r.Lines, l => l.IsFamousAncestor && l.AncestorName == "Hr Grandpa" && l.AncestorLabel == "grandfather");
        Assert.Equal(1, all.Values.Count(f => f.Name == "Hr Famous Cousin")); // not double-counted via the great-grandparent
    }

    [Fact]
    public void Mythological_lines_only_appear_when_traditions_are_included()
    {
        using var env = new TestEnv();
        var root = env.P("My Root", "M", 1990, living: true);
        var anc = env.P("My Ancestor", "M", 1900, 1970);
        env.Parent(anc, root);
        var hero = env.P("Legendary Hero", "M", category: PersonCategory.Fictional, layer: EvidenceLayer.Legendary);
        env.Parent(anc, hero, layer: EvidenceLayer.Legendary);
        App(env, GraphFilter.Documented(), 0);
        App(env, GraphFilter.AllLayers(), 0); // category fictional is not "famous" in the documented sense
        static void App(TestEnv env, GraphFilter f, int expected)
        {
            var r = new FameLinesEngine(GraphSnapshot.Load(env.App.Db, f)).Discover(env.App.Store.Search("My Root").Single().Id);
            Assert.Equal(expected, r.FamousRelativeCount);
        }
    }
}
