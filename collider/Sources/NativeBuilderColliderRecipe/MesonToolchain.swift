import ColliderCore

/// Where a meson build directory records the configuration it was set up
/// from, inside the directory itself, so the two are discarded together.
package enum MesonToolchain {
    package static let documentName = "nucleus-configuration.ini"
}

/// A meson build directory, the configuration that produced it, and the shell
/// that keeps the two matched.
///
/// A build directory is a function of the configuration it was set up from.
/// Rather than reason about which parts of a configuration `--reconfigure`
/// re-reads, a directory whose recorded configuration differs from the current
/// one is discarded and set up again, and a directory whose configuration is
/// unchanged is left alone for meson's own incremental machinery.
package struct MesonBuildDirectory: Sendable {
    package let path: String
    package let sourcePath: String
    package let target: NativeLinuxTarget
    package let options: [String]

    package init(
        path: String,
        source sourcePath: String,
        target: NativeLinuxTarget,
        options: [String]
    ) {
        self.path = path
        self.sourcePath = sourcePath
        self.target = target
        self.options = options
    }

    package var documentPath: String {
        path + "/" + MesonToolchain.documentName
    }

    package var configureArguments: [String] {
        // Every Linux build is native on the linux-x86_64 role, with the host's
        // toolchain.
        ["meson", "setup", path, sourcePath] + options
    }

    /// The document recording what this directory was configured from: the
    /// configure command, which is the whole of what meson was told.
    package var documentContent: String {
        "# nucleus-configuration: " + configureArguments.joined(separator: " ")
    }

    /// Shell that materializes the configuration document, discards a build
    /// directory set up from a different one, and configures the directory
    /// when it is not configured yet.
    ///
    /// The configure command is not the whole configuration. Meson resolves
    /// dependencies to absolute library paths when it sets a directory up and
    /// never re-resolves them, and those libraries come from the build host's
    /// installed packages. The document therefore also records a fingerprint of
    /// those packages, so a changed host discards the directory instead of
    /// leaving Ninja naming a library the new environment does not have.
    ///
    /// The document is written beside meson's own state inside the build
    /// directory, so the two are discarded together and can never disagree.
    ///
    /// `path` must therefore be a directory the build owns rather than a
    /// persistent workspace's mount point: discarding a configuration removes
    /// the directory, and a workspace root carries an ext4 `lost+found` that
    /// belongs to root and that the builder identity cannot remove.
    package var setupScript: String {
        let pending = "/tmp/nucleus-meson-configuration.ini"
        return """
            set -eu
            mkdir -p \(shellQuoted(path))
            cat > \(shellQuoted(pending)) <<'NUCLEUS_MESON_CONFIGURATION'
            \(documentContent)
            NUCLEUS_MESON_CONFIGURATION
            printf '# nucleus-environment: %s\\n' "$( {
                dpkg-query -W -f='${Package} ${Version} ${Architecture}\\n'
            } | LC_ALL=C sort | sha256sum | cut -d' ' -f1)" >> \(shellQuoted(pending))
            if ! cmp -s \(shellQuoted(pending)) \(shellQuoted(documentPath)); then
                rm -rf \(shellQuoted(path))
                mkdir -p \(shellQuoted(path))
                cp \(shellQuoted(pending)) \(shellQuoted(documentPath))
            fi
            if [ ! -f \(shellQuoted(path + "/meson-private/coredata.dat")) ]; then
                \(configureArguments.map(shellQuoted).joined(separator: " ")) \\
                    || { status=$?; cat \(shellQuoted(path + "/meson-logs/meson-log.txt")); exit $status; }
            fi
            """
    }

    private func shellQuoted(_ argument: String) -> String {
        "'"
            + argument.split(separator: "'", omittingEmptySubsequences: false)
            .joined(separator: "'\\''") + "'"
    }
}
