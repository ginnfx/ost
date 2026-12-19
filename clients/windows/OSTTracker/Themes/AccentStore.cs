namespace OstTracker.Themes;

/// <summary>Chosen chrome accent, kept in a plain file. The app is unpackaged,
/// where <c>Windows.Storage.ApplicationData.Current</c> throws.</summary>
public static class AccentStore
{
    private const string FileName = "windows-accent.txt";

    /// <summary>The saved "#RRGGBB", or null when unset or unreadable.</summary>
    public static string? Load(string directory)
    {
        try
        {
            string hex = File.ReadAllText(Path.Combine(directory, FileName)).Trim();
            return hex.Length == 7 && hex[0] == '#' && hex.Skip(1).All(Uri.IsHexDigit) ? hex : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }

    public static void Save(string directory, string hex) =>
        File.WriteAllText(Path.Combine(directory, FileName), hex);
}
