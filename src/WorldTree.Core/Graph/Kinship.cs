namespace WorldTree.Core.Graph;

/// <summary>
/// Pure kinship nomenclature. <c>up</c> = generations from the perspective person up to the common
/// ancestor, <c>down</c> = generations from the common ancestor down to the target. The returned
/// label answers "the target is the perspective person's ___". There is no generation ceiling.
/// </summary>
public static class Kinship
{
    public static string Ordinal(int n)
    {
        string[] words = ["zeroth", "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth"];
        if (n >= 0 && n < words.Length) return words[n];
        var suffix = (n % 100) is 11 or 12 or 13 ? "th" : (n % 10) switch { 1 => "st", 2 => "nd", 3 => "rd", _ => "th" };
        return n + suffix;
    }

    /// <summary>Compact ancestry-style ordinal ("5th").</summary>
    public static string ShortOrdinal(int n)
    {
        var suffix = (n % 100) is 11 or 12 or 13 ? "th" : (n % 10) switch { 1 => "st", 2 => "nd", 3 => "rd", _ => "th" };
        return n + suffix;
    }

    public static string Times(int n) => n switch { 1 => "once", 2 => "twice", 3 => "three times", _ => $"{n} times" };

    private static string G(string sex, string m, string f, string n) => sex == "M" ? m : sex == "F" ? f : n;

    /// <summary>"great-", "great-great-" for 1-2, then "3rd great-" etc. (Ancestry convention).</summary>
    public static string GreatPrefix(int greats) => greats switch
    {
        <= 0 => "",
        1 => "great-",
        2 => "2nd great-",
        _ => ShortOrdinal(greats) + " great-",
    };

    /// <summary>Label for an ancestor <paramref name="generations"/> above (1 = parent).</summary>
    public static string AncestorLabel(int generations, string sex = "U") => generations switch
    {
        <= 0 => "self",
        1 => G(sex, "father", "mother", "parent"),
        2 => G(sex, "grandfather", "grandmother", "grandparent"),
        _ => GreatPrefix(generations - 2) + G(sex, "grandfather", "grandmother", "grandparent"),
    };

    public static string DescendantLabel(int generations, string sex = "U") => generations switch
    {
        <= 0 => "self",
        1 => G(sex, "son", "daughter", "child"),
        2 => G(sex, "grandson", "granddaughter", "grandchild"),
        _ => GreatPrefix(generations - 2) + G(sex, "grandson", "granddaughter", "grandchild"),
    };

    public static string Name(int up, int down, string targetSex = "U", bool half = false)
    {
        if (up == 0 && down == 0) return "self";
        if (up == 0) return DescendantLabel(down, targetSex);
        if (down == 0) return AncestorLabel(up, targetSex);
        var h = half ? "half-" : "";
        if (up == 1 && down == 1) return h + G(targetSex, "brother", "sister", "sibling");
        if (up == 1)
        {   // target descends from the perspective's parent: nephew/niece line
            var greats = down - 2;
            var baseWord = G(targetSex, "nephew", "niece", "nibling");
            return h + (greats == 0 ? baseWord : greats == 1 ? "grand" + baseWord : GreatPrefix(greats - 1) + "grand" + baseWord);
        }
        if (down == 1)
        {   // target is a sibling of the perspective's ancestor: aunt/uncle line
            var greats = up - 2;
            var baseWord = G(targetSex, "uncle", "aunt", "pibling");
            return h + (greats == 0 ? baseWord : greats == 1 ? "great-" + baseWord : GreatPrefix(greats) + baseWord);
        }
        var degree = Math.Min(up, down) - 1;
        var removed = Math.Abs(up - down);
        var label = $"{h}{Ordinal(degree)} cousin";
        if (removed > 0) label += " " + Times(removed) + " removed";
        return label;
    }
}
