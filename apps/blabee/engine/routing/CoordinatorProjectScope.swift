/// Which folders an enabled project covers.
///
/// The service, the Pet snapshot and Doctor all answer "is this folder inside
/// that project" here, so the three cannot drift apart. Paths are normalized
/// absolute paths; nothing here touches the file system.
public enum CoordinatorProjectScope {
    /// Stored beside other enabled projects, this one entry means "all folders".
    public static let allFoldersPath = "/"

    /// Both arguments are normalized absolute paths. The project "/" contains
    /// every absolute path; any other project contains itself and the folders
    /// below it, never a sibling that only shares a name prefix.
    public static func contains(project: String, path: String) -> Bool {
        if project == allFoldersPath { return path.hasPrefix("/") }
        return path == project || path.hasPrefix(project + "/")
    }

    /// `["/"]` when the list holds "/", otherwise the list unchanged. One
    /// project for all folders keeps a conversation that moves between folders
    /// on a single project.
    public static func effective(_ projects: [String]) -> [String] {
        isAllFolders(projects) ? [allFoldersPath] : projects
    }

    public static func isAllFolders(_ projects: [String]) -> Bool {
        projects.contains(allFoldersPath)
    }
}
