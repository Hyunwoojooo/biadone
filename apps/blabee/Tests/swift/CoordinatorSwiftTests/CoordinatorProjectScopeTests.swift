import Testing
import CoordinatorSwift

// The service, the Pet snapshot and Doctor all decide "is this folder inside
// that project" with this one function. The table is the shared definition.
@Test("Project scope contains a path only at or below the project, and / contains every absolute path",
      arguments: [
          ("/", "/a", true),
          ("/", "/", true),
          ("/", "/Users/x/a", true),
          ("/", "/private/tmp/b", true),
          ("/a", "/a", true),
          ("/a", "/a/b", true),
          ("/a", "/a/b/c", true),
          ("/a", "/ab", false),
          ("/a", "/b", false),
          ("/a", "/", false),
          ("/a/b", "/a", false),
          ("/a/b", "/a/bc", false),
          ("/Users/x", "/Users/x/a", true),
          ("/Users/x", "/Users/xy", false),
          ("/Users/x", "/private/tmp/b", false),
      ])
func coordinatorProjectScopeContains(project: String, path: String, expected: Bool) {
    #expect(CoordinatorProjectScope.contains(project: project, path: path) == expected)
}

@Test("Project scope collapses a list holding / to all folders and leaves other lists unchanged")
func coordinatorProjectScopeEffectiveList() {
    #expect(CoordinatorProjectScope.allFoldersPath == "/")

    #expect(CoordinatorProjectScope.effective(["/", "/Users/x"]) == ["/"])
    #expect(CoordinatorProjectScope.effective(["/Users/x", "/"]) == ["/"])
    #expect(CoordinatorProjectScope.effective(["/"]) == ["/"])
    #expect(CoordinatorProjectScope.effective(["/a", "/b"]) == ["/a", "/b"])
    #expect(CoordinatorProjectScope.effective(["/b", "/a", "/a/c"]) == ["/b", "/a", "/a/c"])
    #expect(CoordinatorProjectScope.effective([]) == [])

    #expect(CoordinatorProjectScope.isAllFolders(["/", "/Users/x"]))
    #expect(CoordinatorProjectScope.isAllFolders(["/Users/x", "/"]))
    #expect(CoordinatorProjectScope.isAllFolders(["/"]))
    #expect(!CoordinatorProjectScope.isAllFolders(["/a", "/b"]))
    #expect(!CoordinatorProjectScope.isAllFolders([]))
}
