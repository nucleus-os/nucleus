package main

import (
	"bytes"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"

	"github.com/spf13/cobra"

	"github.com/nucleus-os/nucleus/collider/internal/archive"
	"github.com/nucleus-os/nucleus/collider/internal/catalog"
	"github.com/nucleus-os/nucleus/collider/internal/plan"
	"github.com/nucleus-os/nucleus/collider/internal/product"
)

func mobileCommand() *cobra.Command {
	var device string
	var check, loginSession bool
	cmd := &cobra.Command{
		Use: "mobile", Short: "Stage MobileProbe on Mac and optionally provision, sign and install it",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if runtime.GOOS != "darwin" || (!check && device == "") {
				return fmt.Errorf("on macOS specify --check or --device MODEL")
			}
			return stageMobile(cmd, device, check, loginSession)
		},
	}
	cmd.Flags().BoolVar(&check, "check", false, "Verify unsigned Xcode staging without provisioning or installing")
	cmd.Flags().BoolVar(&loginSession, "login-session", false, "Run only the MobileProbe Xcode step in this Mac user's logged-in desktop session")
	cmd.Flags().StringVar(&device, "device", "", "Register and install on one paired physical device matching this exact model or UDID")
	return cmd
}

func mobileDestination(data []byte, requested string) (string, error) {
	var list struct {
		Result struct {
			Devices []struct {
				HardwareProperties struct{ Reality, MarketingName, UDID string }
			}
		}
	}
	if err := json.Unmarshal(data, &list); err != nil {
		return "", err
	}
	var matches []string
	for _, entry := range list.Result.Devices {
		h := entry.HardwareProperties
		if h.Reality == "physical" && h.UDID != "" && (h.MarketingName == requested || h.UDID == requested) {
			matches = append(matches, h.UDID)
		}
	}
	if len(matches) != 1 {
		return "", fmt.Errorf("matched %d physical devices, specify a unique model or UDID", len(matches))
	}
	return matches[0], nil
}

// Xcode chooses the signing identity. Only the team identifier from the
// public certificate enters the build settings of the disposable project.
func developmentTeam(data []byte) (string, error) {
	team := ""
	for {
		block, rest := pem.Decode(data)
		if block == nil {
			break
		}
		data = rest
		cert, err := x509.ParseCertificate(block.Bytes)
		if err != nil {
			return "", err
		}
		units := cert.Subject.OrganizationalUnit
		if !strings.HasPrefix(cert.Subject.CommonName, "Apple Development:") || len(units) != 1 {
			continue
		}
		if team != "" && team != units[0] {
			return "", fmt.Errorf("multiple development teams in keychain")
		}
		team = units[0]
	}
	if !regexp.MustCompile("^[A-Z0-9]{10}$").MatchString(team) {
		return "", fmt.Errorf("expected an Apple Development team in the local keychain")
	}
	return team, nil
}

func stageMobile(cmd *cobra.Command, device string, check, loginSession bool) error {
	ctx := cmd.Context()
	root := os.Getenv("NUCLEUS_WORKSPACE_ROOT")
	run := func(name string, args ...string) error {
		c := exec.CommandContext(ctx, name, args...)
		c.Stdout, c.Stderr = cmd.OutOrStdout(), cmd.ErrOrStderr()
		return c.Run()
	}
	destination, bundle := "generic/platform=iOS", "org.nucleus.mobileprobe"
	signing := []string{"CODE_SIGNING_ALLOWED=NO"}
	if device != "" {
		data, err := exec.CommandContext(ctx, "xcrun", "devicectl", "list", "devices", "--quiet", "--json-output", "-").Output()
		if err != nil {
			return fmt.Errorf("list paired devices: %w", err)
		}
		device, err = mobileDestination(data, device)
		if err != nil {
			return err
		}
		destination = "platform=iOS,id=" + device
	}
	if !check {
		certArgs := []string{"find-certificate", "-a", "-c", "Apple Development", "-p"}
		if loginSession {
			// SSH's default search list may include only the system keychain.
			// Only the public certificate is needed to select the team.
			home, err := os.UserHomeDir()
			if err != nil {
				return err
			}
			certArgs = append(certArgs, filepath.Join(home, "Library", "Keychains", "login.keychain-db"))
		}
		data, err := exec.CommandContext(ctx, "/usr/bin/security", certArgs...).Output()
		if err != nil {
			return fmt.Errorf("read Apple Development certificate in a local Terminal: %w", err)
		}
		team, err := developmentTeam(data)
		if err != nil {
			return err
		}
		bundle += "." + strings.ToLower(team)
		signing = []string{"-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "DEVELOPMENT_TEAM=" + team}
	}
	repo, err := productRepository("ghcr.io/nucleus-os/products")
	if err != nil {
		return err
	}
	verifier, err := product.NewVerifier("")
	if err != nil {
		return err
	}
	const task = "app.MobileProbe.ios-arm64"
	options := plan.Options{Workspace: root, Repository: repo, Verifier: verifier, Log: cmd.ErrOrStderr()}
	selected := []string{task}
	session, err := plan.Run(ctx, options, catalog.Local(configuration(false), selected), selected)
	if session != nil {
		defer session.Close()
	}
	if err != nil {
		return err
	}
	tree, err := session.Fetch(ctx, task, "tree")
	if err != nil {
		return err
	}
	dir, err := os.MkdirTemp(filepath.Join(root, ".nucleus"), "mobile-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	if err := archive.Extract(tree, filepath.Join(dir, "input")); err != nil {
		return err
	}
	input := filepath.Join(dir, "input", "MobileProbe.app")
	project := filepath.Join(dir, "Signing.xcodeproj")
	// Leave local schemes, workspace settings and user data out of signing.
	projectData, err := os.ReadFile(filepath.Join(root, "integration-tests", "ios", "Signing.xcodeproj", "project.pbxproj"))
	if err != nil {
		return err
	}
	if err := os.Mkdir(project, 0700); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(project, "project.pbxproj"), projectData, 0600); err != nil {
		return err
	}
	plist := filepath.Join(input, "Info.plist")
	// Xcode derives UIDeviceFamily from TARGETED_DEVICE_FAMILY.
	if err := run("plutil", "-remove", "UIDeviceFamily", plist); err != nil {
		return err
	}
	if err := run("plutil", "-replace", "CFBundleIdentifier", "-string", bundle, plist); err != nil {
		return err
	}
	args := []string{
		"-quiet", "-project", project, "-scheme", "MobileProbe", "-configuration", "Release",
		"-destination", destination, "-derivedDataPath", filepath.Join(dir, "DerivedData"),
		"CONFIGURATION_BUILD_DIR=" + filepath.Join(dir, "out"),
		"PRODUCT_BUNDLE_IDENTIFIER=" + bundle, "PROBE_INPUT=" + input,
	}
	args = append(args, signing...)
	if loginSession {
		err = mobileLoginBuild(ctx, dir, args, cmd.ErrOrStderr())
	} else {
		err = run("xcodebuild", args...)
	}
	if err != nil {
		return err
	}
	app := filepath.Join(dir, "out", "MobileProbe.app")
	if check {
		before, err := os.ReadFile(filepath.Join(input, "MobileProbe"))
		if err != nil {
			return err
		}
		after, err := os.ReadFile(filepath.Join(app, "MobileProbe"))
		if err != nil {
			return err
		}
		if !bytes.Equal(before, after) {
			return fmt.Errorf("Xcode changed the unsigned executable")
		}
		fmt.Fprintln(cmd.OutOrStdout(), "Verified unchanged MobileProbe executable")
		return nil
	}
	if err := run("codesign", "--verify", "--strict", app); err != nil {
		return err
	}
	return run("xcrun", "devicectl", "device", "install", "app", "--device", device, app)
}
