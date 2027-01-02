// Command bitmeadow builds applications with the SDK selected by SwiftPM.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"slices"
	"strings"
	"syscall"
	"time"

	"golang.org/x/mod/semver"

	"github.com/bitmeadowhq/bitmeadow/collider/internal/androiddevice"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowbuild"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowdoctor"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowinstall"
	"github.com/bitmeadowhq/bitmeadow/collider/internal/bitmeadowrun"
)

func main() {
	if err := execute(os.Args[1:]); err != nil {
		if err == flag.ErrHelp {
			return
		}
		if err == reported {
			os.Exit(1)
		}
		if slices.Contains(os.Args[1:], "--json") {
			json.NewEncoder(os.Stdout).Encode(map[string]string{"error": err.Error()})
		} else {
			fmt.Fprintln(os.Stderr, "bitmeadow:", err)
		}
		os.Exit(1)
	}
}

const usage = `Usage:
  bitmeadow --version [--json]
  bitmeadow sdk use SELECTOR [--trust-sdk ID] [--json]
  bitmeadow sdk status|reset [--json]
  bitmeadow doctor|build|run --sdk main|SHA|pr:N|run:ID/ATTEMPT|file:PATH [--trust-sdk ID]
  bitmeadow install --manifest FILE --sha256 DIGEST [--json]
  bitmeadow update [--check] [--json]
  bitmeadow doctor [--platform linux|macos|windows] [--json]
  bitmeadow build [--platform linux|macos|windows] [--product NAME] [-c debug|release] [--json]
  bitmeadow run [--platform linux|macos|windows] [--product NAME] [-c debug|release] [--check [--capture FILE]] [--json]
  bitmeadow doctor --platform windows --proton [--yes] [--json]
  bitmeadow build|run --platform windows --proton [--json]
  bitmeadow update --manifest FILE --sha256 DIGEST [--rollback] [--json]
  bitmeadow doctor --platform android [--device SERIAL] [--yes] [--json]
  bitmeadow doctor --platform web [--archive FILE] [--yes] [--json]
  bitmeadow devices [--json]
  bitmeadow sdk install --platform android --archive FILE [--json]
  bitmeadow build --platform android [--json]
  bitmeadow build --platform web --output DIR [--archive FILE] [--json]
  bitmeadow run --platform web [--archive FILE] [--check [--capture FILE]] [--json]
  bitmeadow run --platform android [--device SERIAL] [--check] [--capture FILE] [--json]`

func adb() string {
	if home := os.Getenv("ANDROID_HOME"); filepath.IsAbs(home) {
		path := filepath.Join(home, "platform-tools", "adb")
		if _, err := os.Stat(path); err == nil {
			return path
		}
	}
	return "adb"
}

type deviceInfo struct {
	androiddevice.Transport
	ABI      string `json:"abis,omitempty"`
	API      string `json:"api,omitempty"`
	Problem  string `json:"problem,omitempty"`
	Eligible bool   `json:"eligible"`
}

func compatible(abis, api string) bool {
	return slices.Contains(strings.Split(abis, ","), "arm64-v8a") && api == "37"
}

func describe(ctx context.Context, d androiddevice.Device) deviceInfo {
	info := deviceInfo{Transport: androiddevice.Transport{Serial: d.Serial, State: "device"}}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	var err error
	info.ABI, err = d.Run(ctx, "shell", "getprop", "ro.product.cpu.abilist")
	if err == nil {
		info.API, err = d.Run(ctx, "shell", "getprop", "ro.build.version.sdk")
	}
	if err != nil {
		info.Problem = err.Error()
	}
	info.Eligible = err == nil && compatible(info.ABI, info.API)
	return info
}

func inspect(ctx context.Context, serial string) ([]deviceInfo, error) {
	list, err := androiddevice.List(ctx, adb(), os.Environ())
	if err != nil {
		return nil, err
	}
	out := []deviceInfo{}
	for _, t := range list {
		info := deviceInfo{Transport: t}
		if t.State == "device" && (serial == "" || serial == t.Serial) {
			info = describe(ctx, androiddevice.Device{ADB: adb(), Serial: t.Serial, Env: os.Environ()})
		}
		out = append(out, info)
	}
	return out, nil
}

func selectDevice(list []deviceInfo, serial string) (string, error) {
	var eligible []string
	var problems []string
	for _, d := range list {
		if serial != "" && d.Serial != serial {
			continue
		}
		if d.Eligible {
			eligible = append(eligible, d.Serial)
			continue
		}
		reason := d.State
		if d.Problem != "" {
			reason = d.Problem
		} else if d.State == "device" {
			reason = fmt.Sprintf("need Android 17 and arm64-v8a (API %s, ABIs %s)", d.API, d.ABI)
		}
		problems = append(problems, d.Serial+" "+reason)
	}
	if len(eligible) == 1 {
		return eligible[0], nil
	}
	if len(eligible) > 1 {
		return "", fmt.Errorf("multiple eligible devices %v, specify --device SERIAL", eligible)
	}
	if len(problems) > 0 {
		return "", fmt.Errorf("no eligible Android device: %s", strings.Join(problems, ", "))
	}
	if serial != "" {
		return "", fmt.Errorf("device %q not found, check bitmeadow devices", serial)
	}
	return "", fmt.Errorf("connect and authorize an Android 17 arm64 device")
}

func devices(ctx context.Context, machine bool) error {
	out, err := inspect(ctx, "")
	if err != nil {
		return err
	}
	if machine {
		return json.NewEncoder(os.Stdout).Encode(out)
	}
	fmt.Println("SERIAL\tSTATE\tAPI\tELIGIBLE\tABIS")
	for _, d := range out {
		fmt.Printf("%s\t%s\t%s\t%t\t%s %s\n", d.Serial, d.State, d.API, d.Eligible, d.ABI, d.Problem)
	}
	return nil
}

func installSDK(ctx context.Context, args []string) error {
	flags := flag.NewFlagSet("sdk install", flag.ContinueOnError)
	platform := flags.String("platform", "", "target platform (android)")
	asset := flags.String("archive", "", "local Android SDK release ZIP")
	machine := flags.Bool("json", false, "print the installed selection as JSON")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if flags.NArg() != 0 || *platform != "android" || *asset == "" {
		return fmt.Errorf("%s", usage)
	}
	project, err := os.Getwd()
	if err != nil {
		return err
	}
	sdk, err := bitmeadowbuild.InstallArchive(ctx, project, os.Getenv("BITMEADOW_ANDROID_SDKS"), *asset)
	if err != nil {
		return err
	}
	if *machine {
		return json.NewEncoder(os.Stdout).Encode(map[string]string{"sdk": sdk.Version, "revision": sdk.Revision, "path": filepath.Dir(sdk.Native)})
	}
	fmt.Printf("Installed Android SDK %s at %s\n", sdk.Version, filepath.Dir(sdk.Native))
	return nil
}

var reported = fmt.Errorf("diagnostics reported")

// Candidate builds set this independently of the application's SwiftPM SDK.
var version = "dev"

func sourceRevision() string {
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, setting := range info.Settings {
			if setting.Key == "vcs.revision" {
				return setting.Value
			}
		}
	}
	return "unknown"
}

func manageCLI(ctx context.Context, command string, args []string) error {
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	path := flags.String("manifest", "", "local CLI manifest")
	pin := flags.String("sha256", "", "trusted SHA-256 of the manifest")
	machine := flags.Bool("json", false, "print JSON")
	var rollback, check bool
	current := ""
	if command == "update" {
		current = version
		flags.BoolVar(&check, "check", false, "verify the latest public CLI version without installing")
		flags.BoolVar(&rollback, "rollback", false, "install an earlier pinned version")
	}
	if err := flags.Parse(args); err != nil {
		return err
	}
	public := command == "update" && *path == "" && *pin == "" && !rollback
	if flags.NArg() != 0 || !public && (*path == "" || *pin == "" || check) {
		return fmt.Errorf("%s", usage)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	dir := filepath.Join(home, ".bitmeadow", "bin")
	if public {
		latest, err := bitmeadowinstall.Update(ctx, dir, current, sourceRevision(), check)
		if err != nil {
			return err
		}
		newer := semver.Compare(latest, current) > 0
		if *machine {
			return json.NewEncoder(os.Stdout).Encode(map[string]any{"current": current, "latest": latest, "updated": newer && !check})
		}
		if newer && !check {
			fmt.Printf("Updated bitmeadow from %s to %s\n", current, latest)
		} else {
			fmt.Printf("Installed %s, latest stable %s\n", current, latest)
		}
		return nil
	}
	installed, err := bitmeadowinstall.Install(ctx, dir, *path, *pin, current, sourceRevision(), rollback)
	if err != nil {
		return err
	}
	if *machine {
		return json.NewEncoder(os.Stdout).Encode(map[string]string{"version": installed, "bin": dir})
	}
	fmt.Printf("Installed bitmeadow %s in %s\n", installed, dir)
	if command == "install" {
		if runtime.GOOS == "windows" {
			fmt.Println(`PowerShell: $env:Path = "$HOME\.bitmeadow\bin;$env:Path"`)
		} else {
			fmt.Println(`export PATH="$HOME/.bitmeadow/bin:$PATH"`)
		}
	}
	return nil
}

func androidRoot() (string, error) {
	root, err := bitmeadowdoctor.Root()
	if err != nil {
		return "", err
	}
	if os.Getenv("BITMEADOW_ANDROID_SDKS") == "" {
		err = os.Setenv("BITMEADOW_ANDROID_SDKS", filepath.Join(root, "sdks"))
	}
	return root, err
}

func execute(args []string) error {
	if len(args) > 0 && args[0] == "--version" {
		revision := sourceRevision()
		target := runtime.GOOS + "/" + runtime.GOARCH
		if slices.Equal(args[1:], []string{"--json"}) {
			return json.NewEncoder(os.Stdout).Encode(map[string]string{
				"version": version, "revision": revision, "target": target,
			})
		}
		if len(args) != 1 {
			return fmt.Errorf("%s", usage)
		}
		fmt.Printf("bitmeadow %s (%s, %s)\n", version, revision, target)
		return nil
	}
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
		fmt.Println(usage)
		return nil
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if len(args) > 0 && (args[0] == "install" || args[0] == "update") {
		return manageCLI(ctx, args[0], args[1:])
	}
	if len(args) >= 2 && args[0] == "sdk" && args[1] != "install" {
		return sdkCommand(ctx, args[1:])
	}
	if len(args) >= 2 && args[0] == "sdk" && args[1] == "install" {
		if _, err := androidRoot(); err != nil {
			return err
		}
		return installSDK(ctx, args[2:])
	}
	if len(args) == 0 || !slices.Contains([]string{"build", "run", "devices", "doctor"}, args[0]) {
		return fmt.Errorf("%s", usage)
	}
	command := args[0]
	flags := flag.NewFlagSet(command, flag.ContinueOnError)
	var platform, serial, capture, product string
	proton := flags.Bool("proton", false, "build for Windows from Linux x86_64")
	configuration := "debug"
	if command == "build" || command == "run" {
		flags.StringVar(&product, "product", "", "SwiftPM desktop executable product")
		// SwiftPM's own spelling, long and short.
		for _, name := range []string{"configuration", "c"} {
			flags.StringVar(&configuration, name, configuration, "desktop build configuration (debug or release)")
		}
	}
	var output, webArchive, selector, trust string
	if command != "devices" {
		flags.StringVar(&selector, "sdk", "", "SDK candidate selector")
		flags.StringVar(&trust, "trust-sdk", "", "authorize one exact PR attempt or local digest")
	}
	if command == "build" {
		flags.StringVar(&output, "output", "", "new directory for the Web site")
	}
	if command != "devices" {
		flags.StringVar(&webArchive, "archive", "", "local Web SDK archive matching Package.resolved")
	}
	var check, yes bool
	if command == "doctor" {
		flags.BoolVar(&yes, "yes", false, "install verified dependencies in the Bitmeadow cache")
	}
	if command != "devices" {
		flags.StringVar(&platform, "platform", bitmeadowbuild.NativePlatform(), "target platform (linux, macos, windows, android or web)")
	}
	if command == "run" || command == "doctor" {
		flags.StringVar(&serial, "device", "", "exact ADB serial")
	}
	if command == "run" {
		flags.StringVar(&capture, "capture", "", "write a focused PNG after presentation")
		flags.BoolVar(&check, "check", false, "verify the first presented frame (always checked on Android)")
	}
	machine := flags.Bool("json", false, "print the result as JSON")
	if err := flags.Parse(args[1:]); err != nil {
		return err
	}
	if *proton && (platform != "windows" || bitmeadowbuild.NativePlatform() != "linux") {
		return fmt.Errorf("--proton requires --platform windows on Linux")
	}
	if command != "devices" {
		var closeSDK func()
		var err error
		ctx, closeSDK, err = override(ctx, platform, selector, trust, webArchive, *proton)
		if err != nil {
			return err
		}
		defer closeSDK()
	}
	if platform == "linux" || platform == "macos" || platform == "windows" {
		if flags.NArg() != 0 || output != "" || webArchive != "" || serial != "" || yes && !*proton || capture != "" && !check {
			return fmt.Errorf("%s", usage)
		}
		if !*proton && platform != bitmeadowbuild.NativePlatform() {
			return fmt.Errorf("building for %s requires a %s host", platform, platform)
		}
		project, err := os.Getwd()
		if err != nil {
			return err
		}
		if command == "doctor" {
			if *proton {
				return printDoctor(bitmeadowdoctor.Proton(ctx, project, yes), *machine)
			}
			return printDoctor(bitmeadowdoctor.Desktop(ctx, project), *machine)
		}
		var app bitmeadowbuild.Desktop
		if *proton {
			// The Proton build compiles one way.
			if configuration != "debug" {
				return fmt.Errorf("--configuration selects a build on the platform's own host, not with --proton")
			}
			app, err = bitmeadowbuild.BuildProton(ctx, project, product)
		} else {
			app, err = bitmeadowbuild.BuildDesktop(ctx, project, product, configuration)
		}
		if err != nil {
			return err
		}
		if command == "build" {
			if *machine {
				return json.NewEncoder(os.Stdout).Encode(app)
			}
			fmt.Println(app.Executable)
			return nil
		}
		result, err := bitmeadowrun.Desktop(ctx, project, app, check, capture, *machine)
		if err != nil {
			return err
		}
		if *machine {
			return json.NewEncoder(os.Stdout).Encode(result)
		}
		if check {
			fmt.Printf("%s presented its first frame\n", app.Product)
		}
		return nil
	}
	if product != "" {
		return fmt.Errorf("--product selects a desktop executable")
	}
	if configuration != "debug" {
		return fmt.Errorf("--configuration selects a desktop build")
	}
	if platform == "web" && flags.NArg() == 0 {
		if serial != "" || capture != "" && !check {
			return fmt.Errorf("Web has no device selector and requires --check for --capture")
		}
		project, err := os.Getwd()
		if err != nil {
			return err
		}
		if command == "doctor" {
			return printDoctor(bitmeadowdoctor.Web(ctx, project, webArchive, yes), *machine)
		}
		if command == "run" {
			return runWeb(ctx, project, webArchive, capture, check, *machine)
		}
		result, err := bitmeadowbuild.BuildWeb(ctx, project, output, webArchive)
		if err != nil {
			return err
		}
		if *machine {
			return json.NewEncoder(os.Stdout).Encode(result)
		}
		fmt.Println(result.Site)
		return nil
	}
	if output != "" || webArchive != "" || flags.NArg() != 0 || command != "devices" && platform != "android" {
		return fmt.Errorf("%s", usage)
	}
	if command == "run" && !check {
		var explicitlyDisabled bool
		flags.Visit(func(f *flag.Flag) {
			if f.Name == "check" {
				explicitlyDisabled = true
			}
		})
		if explicitlyDisabled {
			return fmt.Errorf("run requires presentation verification")
		}
	}
	root, err := androidRoot()
	if err != nil {
		return err
	}
	if command == "devices" {
		// Discovery outside a project needs only adb. Use a provisioned
		// Android SDK if no system adb is available.
		if _, err := exec.LookPath(adb()); err == nil {
			return devices(ctx, *machine)
		}
	}
	project, err := os.Getwd()
	if err != nil {
		return err
	}
	report := bitmeadowdoctor.Inspect(ctx, project, root, os.Getenv("BITMEADOW_ANDROID_SDKS"), yes)
	for name, value := range report.Environment {
		if err := os.Setenv(name, value); err != nil {
			return err
		}
	}
	if command == "devices" {
		return devices(ctx, *machine)
	}
	if command == "doctor" {
		if serial != "" {
			check := bitmeadowdoctor.Check{Name: "device", Path: serial}
			list, err := inspect(ctx, serial)
			if err == nil {
				_, err = selectDevice(list, serial)
			}
			if err != nil {
				check.Problem = err.Error()
				report.Ready = false
			}
			report.Checks = append(report.Checks, check)
		}
		return printDoctor(report, *machine)
	}
	var d androiddevice.Device
	if command == "run" {
		list, err := inspect(ctx, serial)
		if err != nil {
			return err
		}
		selected, err := selectDevice(list, serial)
		if err != nil {
			return err
		}
		d = androiddevice.Device{ADB: adb(), Serial: selected, Env: os.Environ()}
	}
	result, err := bitmeadowbuild.Build(ctx, project)
	if err != nil {
		return err
	}
	if command == "run" {
		launch, err := bitmeadowrun.Start(ctx, d, result, capture)
		if err != nil {
			return err
		}
		if *machine {
			return json.NewEncoder(os.Stdout).Encode(launch)
		}
		fmt.Printf("%s presented on %s (PID %s)  SHA-256 %s\n", result.ApplicationID, d.Serial, launch.PID, result.SHA256)
		return nil
	}
	if *machine {
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	fmt.Printf("%s\n%s  SDK %s  SHA-256 %s\n", result.APK, result.ApplicationID, result.SDK, result.SHA256)
	return nil
}
