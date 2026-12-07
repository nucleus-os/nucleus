import Testing

@testable import NativeBuilderColliderRecipe

@Test func hostEnvironmentRecordReadsInstalledPackageVersions() {
    let status = """
        Package: clang
        Status: install ok installed
        Version: 1:21.0-63

        Package: meson
        Status: deinstall ok config-files
        Version: 1.9.0-1

        Package: bubblewrap
        Status: install ok installed
        Architecture: amd64
        Version: 0.11.1-1
        """
    #expect(
        RecordLinuxHostEnvironmentAction.installedVersions(status)
            == ["clang": "1:21.0-63", "bubblewrap": "0.11.1-1"])
}

@Test func hostEnvironmentRecordReadsTheRelease() {
    let fields = RecordLinuxHostEnvironmentAction.fields(
        "NAME=\"Ubuntu\"\nID=ubuntu\nVERSION_ID=\"26.04\"\n")
    #expect(fields["ID"] == "ubuntu")
    #expect(fields["VERSION_ID"] == "26.04")
}
