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

	"github.com/bitmeadowhq/bitmeadow/collider/internal/applesdk"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/archive"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/catalog"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/macroot"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/mobileprobe"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/plan"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/product"
)

func mobileCommand() *cobra.Command {
	var device string
	var check, loginSession, client, simulator bool
	cmd := &cobra.Command{
		Use: "mobile", Short: "Stage MobileProbe on Mac and optionally provision, sign and install it",
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if runtime.GOOS != "darwin" || (!check && device == "") {
				return fmt.Errorf("on macOS specify --check or --device MODEL")
			}
			if simulator && (!client || !check || device != "") {
				return fmt.Errorf("--simulator requires --sdk-client --check and no --device")
			}
			return stageMobile(cmd, device, check, loginSession, client, simulator)
		},
	}
	cmd.Flags().BoolVar(&check, "check", false, "Verify unsigned Xcode staging without provisioning or installing")
	cmd.Flags().BoolVar(&client, "sdk-client", false, "Build MobileProbe from an independent Swift app using the test XCFramework")
	cmd.Flags().BoolVar(&simulator, "simulator", false, "Build and launch the SDK client on a disposable iPad Simulator")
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

func stageMobile(cmd *cobra.Command, device string, check, loginSession, client, simulator bool) error {
	ctx := cmd.Context()
	root := os.Getenv("BITMEADOW_WORKSPACE_ROOT")
	run := func(name string, args ...string) error {
		c := exec.CommandContext(ctx, name, args...)
		c.Stdout, c.Stderr = cmd.OutOrStdout(), cmd.ErrOrStderr()
		return c.Run()
	}
	destination, bundle := "generic/platform=iOS", "cloud.bitmeadow.mobileprobe"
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
	repo, err := productRepository("ghcr.io/bitmeadowhq/products")
	if err != nil {
		return err
	}
	verifier, err := product.NewVerifier("")
	if err != nil {
		return err
	}
	task, projectName := "app.MobileProbe.ios-arm64", "Signing.xcodeproj"
	target := macroot.Device
	if client {
		task, projectName = "sdk.test-package.ios", "SDKClient.xcodeproj"
		if simulator {
			destination, target = "generic/platform=iOS Simulator", macroot.Simulator
		}
	}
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
	dir, err := os.MkdirTemp(filepath.Join(root, ".bitmeadow"), "mobile-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	if err := archive.Extract(tree, filepath.Join(dir, "input")); err != nil {
		return err
	}
	input := filepath.Join(dir, "input", "MobileProbe.app")
	if client {
		input = dir
		if err := os.WriteFile(filepath.Join(dir, "Info.plist"), []byte(mobileprobe.Manifest(target)), 0600); err != nil {
			return err
		}
		source, err := os.ReadFile(filepath.Join(root, "integration-tests/ios/SDKClient.swift"))
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(dir, "SDKClient.swift"), source, 0600); err != nil {
			return err
		}
	}
	project := filepath.Join(dir, projectName)
	// Leave local schemes, workspace settings and user data out of signing.
	projectData, err := os.ReadFile(filepath.Join(root, "integration-tests", "ios", projectName, "project.pbxproj"))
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
	output := filepath.Join(dir, "out")
	args := []string{
		"-quiet", "-project", project, "-scheme", "MobileProbe", "-configuration", "Release",
		"-destination", destination, "-derivedDataPath", filepath.Join(dir, "DerivedData"),
		"PRODUCT_BUNDLE_IDENTIFIER=" + bundle,
	}
	if client {
		args = append(args, "ARCHS=arm64")
	} else {
		args = append(args, "PROBE_INPUT="+input)
	}
	if client && check && !simulator {
		path := filepath.Join(dir, "MobileProbe.xcarchive")
		args = append(args, "archive", "-archivePath", path)
		output = filepath.Join(path, "Products", "Applications")
	} else {
		args = append(args, "CONFIGURATION_BUILD_DIR="+output)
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
	app := filepath.Join(output, "MobileProbe.app")
	if client {
		if err := mobileprobe.Verify(filepath.Join(app, "MobileProbe"), target); err != nil {
			return err
		}
		privacy, err := applesdk.VerifyMobileResources(filepath.Join(dir, "input"), app)
		if err != nil {
			return err
		}
		if err := run("plutil", "-lint", privacy); err != nil {
			return err
		}
		fmt.Fprintln(cmd.OutOrStdout(), "Verified public SDK client and resources", target.Name)
		if simulator {
			return mobileprobe.CheckClient(ctx, filepath.Dir(app), dir, cmd.OutOrStdout())
		}
		if check {
			return nil
		}
	}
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
