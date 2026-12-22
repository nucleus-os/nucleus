package maven

import "strings"

// Init returns the Gradle initialization script that resolves the
// project's plugins and dependencies from the Maven tree alone. The project
// itself names the repositories the tree was acquired from. Gradle verifies
// a component's module file where one is published and its POM otherwise,
// so the tree holds one of the two and the repository reads them in that
// order.
func Init(root string) string {
	return `settingsEvaluated { settings ->
    [settings.pluginManagement.repositories, settings.dependencyResolutionManagement.repositories].each { declared ->
        declared.clear()
        declared.maven {
            url = uri('` + strings.ReplaceAll(strings.ReplaceAll(root, "\\", "\\\\"), "'", "\\'") + `')
            metadataSources {
                gradleMetadata()
                mavenPom()
            }
        }
    }
}
`
}
