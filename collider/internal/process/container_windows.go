package process

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Every command's container has one name and holds one capability for each
// path its root binds. A path's access list names the capability, never the
// container, so it is written once, serves every later command that declares
// the path and no other.

// containerName is the profile the system keeps of the container, which it
// starts no process without.
const containerName = "bitmeadow"

const (
	// A file's rights for one who reads and runs it, and for one who also
	// writes, replaces and removes what a directory holds.
	readRights  = windows.FILE_GENERIC_READ | windows.FILE_GENERIC_EXECUTE
	writeRights = readRights | windows.FILE_GENERIC_WRITE | windows.DELETE | 0x40 // FILE_DELETE_CHILD

	inherited = windows.OBJECT_INHERIT_ACE | windows.CONTAINER_INHERIT_ACE

	securityCapabilitiesAttribute = 0x00020009 // PROC_THREAD_ATTRIBUTE_SECURITY_CAPABILITIES
)

// locating is the capability every container holds. It lists the directories
// above a bound path, which LLVM's programs do to spell their own path, and
// opens the devices.
const locating = "bitmeadowLocate"

// containerDevices are what every program opens: the mount manager, without which the
// system gives no path for an open file, and the null device, which a program
// hands what it starts.
var containerDevices = []struct {
	name   string
	rights windows.ACCESS_MASK
}{
	{`\\.\MountPointManager`, readRights},
	{`\\.\NUL`, readRights | windows.FILE_GENERIC_WRITE},
}

var (
	createProfile    = windows.NewLazySystemDLL("userenv.dll").NewProc("CreateAppContainerProfile")
	deriveContainer  = windows.NewLazySystemDLL("userenv.dll").NewProc("DeriveAppContainerSidFromAppContainerName")
	deriveCapability = windows.NewLazySystemDLL("kernelbase.dll").NewProc("DeriveCapabilitySidsFromName")
)

// securityCapabilities is SECURITY_CAPABILITIES.
type securityCapabilities struct {
	container    *windows.SID
	capabilities *windows.SIDAndAttributes
	count        uint32
	reserved     uint32
}

// RunContained runs the command arguments name in a container that reads and
// writes what they declare, and returns its exit status. The command has
// Collider's environment, directory and standard streams, and stays in
// Collider's job.
func RunContained(arguments []string) (int, error) {
	if len(arguments) == 2 && arguments[0] == nameFlag {
		return nameFile(arguments[1]), nil
	}
	binds, command, err := contained(arguments)
	if err != nil {
		return 0, err
	}
	if err := declares(binds, command[0]); err != nil {
		return 0, err
	}
	status, err := runContained(binds, command)
	if err != nil || status == 0 {
		return status, err
	}
	// A compiler that cannot name the file it opened can stop without a
	// word, so a failure says when the drive is the reason.
	asked := map[string]bool{}
	for _, bind := range binds {
		drive := strings.ToUpper(filepath.VolumeName(bind.Source))
		if asked[drive] {
			continue
		}
		asked[drive] = true
		if refused, err := refusesNames(drive); err == nil && refused {
			fmt.Fprintf(os.Stderr, "Windows names no file on %s to a container, as on a drive it counts as removable: keep the checkout on another drive\n", drive)
		}
	}
	return status, nil
}

// declares fails unless a bind or the system's own directory holds program.
// The system opens a program for the process that starts it, which here is
// outside the container, so no access list keeps an undeclared one from
// starting.
func declares(binds []Bind, program string) error {
	system, err := windows.GetSystemWindowsDirectory()
	if err != nil {
		return err
	}
	holders := []string{system}
	for _, bind := range binds {
		holders = append(holders, bind.Source)
	}
	clean := filepath.Clean(program)
	for _, holder := range holders {
		// Windows tells no upper case from lower.
		if below, err := filepath.Rel(holder, clean); err == nil && filepath.IsLocal(below) {
			return nil
		}
	}
	return fmt.Errorf("the action runs %s, which it does not declare", program)
}

// nameFlag has a contained Collider ask the system for the name of an open
// file, and unnamed is its status when the system refuses.
const (
	nameFlag = "--name"
	unnamed  = 3
)

// refusesNames reports whether the system keeps the names of the files on
// drive from a container, whatever the container may open.
func refusesNames(drive string) (bool, error) {
	self := ownExecutable()
	root := drive + `\`
	if err := permit(root, locating, readRights, windows.NO_INHERITANCE); err != nil {
		return false, err
	}
	status, err := runContained([]Bind{{Source: self, Target: self}}, []string{self, ContainerArgument, nameFlag, root})
	return status == unnamed, err
}

func nameFile(path string) int {
	file, err := windows.CreateFile(windows.StringToUTF16Ptr(path), windows.FILE_READ_ATTRIBUTES,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
	if err != nil {
		return 1
	}
	defer windows.CloseHandle(file)
	var name [windows.MAX_PATH]uint16
	if _, err := windows.GetFinalPathNameByHandle(file, &name[0], uint32(len(name)), 0); errors.Is(err, windows.ERROR_ACCESS_DENIED) {
		return unnamed
	} else if err != nil {
		return 1
	}
	return 0
}

func runContained(binds []Bind, command []string) (int, error) {
	names, err := admit(binds)
	if err != nil {
		return 0, err
	}
	var capabilities []windows.SIDAndAttributes
	for _, name := range names {
		sid, err := capability(name)
		if err != nil {
			return 0, err
		}
		capabilities = append(capabilities, windows.SIDAndAttributes{Sid: sid, Attributes: windows.SE_GROUP_ENABLED})
	}
	container, err := profile()
	if err != nil {
		return 0, err
	}
	if err := temporary(); err != nil {
		return 0, err
	}
	return start(command, &securityCapabilities{
		container: container, capabilities: &capabilities[0], count: uint32(len(capabilities)),
	})
}

func start(command []string, security *securityCapabilities) (int, error) {
	attributes, err := windows.NewProcThreadAttributeList(1)
	if err != nil {
		return 0, err
	}
	defer attributes.Delete()
	if err := attributes.Update(securityCapabilitiesAttribute, unsafe.Pointer(security), unsafe.Sizeof(*security)); err != nil {
		return 0, fmt.Errorf("describe the container: %w", err)
	}
	startup := windows.StartupInfoEx{ProcThreadAttributeList: attributes.List()}
	startup.Cb = uint32(unsafe.Sizeof(startup))
	startup.Flags = windows.STARTF_USESTDHANDLES
	startup.StdInput, startup.StdOutput, startup.StdErr = windows.Handle(os.Stdin.Fd()), windows.Handle(os.Stdout.Fd()), windows.Handle(os.Stderr.Fd())
	for _, stream := range []windows.Handle{startup.StdInput, startup.StdOutput, startup.StdErr} {
		if err := windows.SetHandleInformation(stream, windows.HANDLE_FLAG_INHERIT, windows.HANDLE_FLAG_INHERIT); err != nil {
			return 0, fmt.Errorf("hand the command a stream: %w", err)
		}
	}
	line, err := windows.UTF16PtrFromString(windows.ComposeCommandLine(command))
	if err != nil {
		return 0, err
	}
	var process windows.ProcessInformation
	// Go turns the system's error reports off for its own process, which a
	// program it starts would inherit. A compiler that crashes prints
	// nothing, and the system's event log then names the module and the
	// instruction it stopped at.
	if err := windows.CreateProcess(nil, line, nil, nil, true,
		windows.EXTENDED_STARTUPINFO_PRESENT|windows.CREATE_DEFAULT_ERROR_MODE,
		nil, nil, &startup.StartupInfo, &process); err != nil {
		return 0, fmt.Errorf("start %s in a container: %w", command[0], err)
	}
	runtime.KeepAlive(security)
	windows.CloseHandle(process.Thread)
	defer windows.CloseHandle(process.Process)
	if _, err := windows.WaitForSingleObject(process.Process, windows.INFINITE); err != nil {
		return 0, err
	}
	var status uint32
	if err := windows.GetExitCodeProcess(process.Process, &status); err != nil {
		return 0, err
	}
	return int(status), nil
}

// temporary makes the directory the system names in TEMP and TMP of a
// contained command, whatever those held: one under the LOCALAPPDATA the
// command is given. A recipe gives each action one of its own, so actions
// share no files there and the path is the same wherever they run.
func temporary() error {
	local := os.Getenv("LOCALAPPDATA")
	if local == "" {
		return errors.New("a contained command names its LOCALAPPDATA, which holds its temporary files")
	}
	return os.MkdirAll(filepath.Join(local, "Packages", containerName, "AC", "Temp"), 0755)
}

// admit lets the capabilities it returns reach binds, and the directories
// above them.
func admit(binds []Bind) ([]string, error) {
	// An access list is read, extended and written, so two commands that
	// declare one path take turns.
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	turn, err := windows.CreateMutex(nil, false, windows.StringToUTF16Ptr(`Local\bitmeadow.container`))
	if turn == 0 {
		return nil, fmt.Errorf("take turns on access lists: %w", err)
	}
	defer windows.CloseHandle(turn)
	if _, err := windows.WaitForSingleObject(turn, windows.INFINITE); err != nil {
		return nil, fmt.Errorf("take turns on access lists: %w", err)
	}
	defer windows.ReleaseMutex(turn)

	for _, device := range containerDevices {
		if err := permitDevice(device.name, device.rights); err != nil {
			return nil, err
		}
	}
	names := []string{locating}
	above := map[string]bool{}
	for _, bind := range binds {
		name, rights := capabilityName(bind), windows.ACCESS_MASK(readRights)
		if bind.Writable {
			rights = writeRights
		}
		inheritance := uint32(inherited)
		if info, err := os.Stat(bind.Source); err != nil {
			return nil, err
		} else if !info.IsDir() {
			inheritance = windows.NO_INHERITANCE
		}
		if err := permit(bind.Source, name, rights, inheritance); err != nil {
			return nil, err
		}
		names = append(names, name)
		for directory := filepath.Dir(bind.Source); !above[directory]; directory = filepath.Dir(directory) {
			above[directory] = true
			if err := permit(directory, locating, readRights, windows.NO_INHERITANCE); err != nil {
				return nil, err
			}
		}
	}
	return names, nil
}

// capabilityName names the capability that reaches one bind. Windows tells no
// upper case from lower.
func capabilityName(bind Bind) string {
	kind := "Read"
	if bind.Writable {
		kind = "Write"
	}
	return fmt.Sprintf("bitmeadow%s%x", kind, sha256.Sum256([]byte(strings.ToLower(bind.Source))))
}

// permit adds name's rights to the access list of path, unless it holds them.
// The system writes what a directory's list gives to inherit into every file
// below it.
func permit(path, name string, rights windows.ACCESS_MASK, inheritance uint32) error {
	sid, err := capability(name)
	if err != nil {
		return err
	}
	held, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return fmt.Errorf("read the access list of %s: %w", path, err)
	}
	list, err := extended(held, sid, rights, inheritance)
	if err != nil || list == nil {
		return err
	}
	if inheritance == windows.NO_INHERITANCE {
		err = replaceList(path, list)
	} else {
		err = windows.SetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION, nil, nil, list, nil)
	}
	if err != nil {
		return fmt.Errorf("let a container reach %s: %w: an administrator runs `collider setup --install`", path, err)
	}
	return nil
}

// replaceList writes the access list of path alone. Written as a file's, a
// directory's list is worked out again for everything below it, which for a
// drive is every file it holds.
func replaceList(path string, list *windows.ACL) error {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	file, err := windows.CreateFile(name, windows.READ_CONTROL|windows.WRITE_DAC, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE,
		nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(file)
	return windows.SetSecurityInfo(file, windows.SE_KERNEL_OBJECT, windows.DACL_SECURITY_INFORMATION, nil, nil, list, nil)
}

// permitDevice lets locating open a device. The system forgets it when it
// starts again.
func permitDevice(path string, rights windows.ACCESS_MASK) error {
	sid, err := capability(locating)
	if err != nil {
		return err
	}
	name := windows.StringToUTF16Ptr(path)
	open := func(access uint32) (windows.Handle, error) {
		device, err := windows.CreateFile(name, access, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, nil, windows.OPEN_EXISTING, 0, 0)
		if err != nil {
			return 0, fmt.Errorf("open %s: %w: an administrator runs `collider setup --install`", path, err)
		}
		return device, nil
	}
	device, err := open(windows.READ_CONTROL)
	if err != nil {
		return err
	}
	held, err := windows.GetSecurityInfo(device, windows.SE_KERNEL_OBJECT, windows.DACL_SECURITY_INFORMATION)
	windows.CloseHandle(device)
	if err != nil {
		return fmt.Errorf("read the access list of %s: %w", path, err)
	}
	list, err := extended(held, sid, rights, windows.NO_INHERITANCE)
	if err != nil || list == nil {
		return err
	}
	if device, err = open(windows.READ_CONTROL | windows.WRITE_DAC); err != nil {
		return err
	}
	defer windows.CloseHandle(device)
	if err := windows.SetSecurityInfo(device, windows.SE_KERNEL_OBJECT, windows.DACL_SECURITY_INFORMATION, nil, nil, list, nil); err != nil {
		return fmt.Errorf("let a container open %s: %w", path, err)
	}
	return nil
}

// extended returns held's access list with rights for sid, or nil when the
// list gives them already, to sid or to every container, as the system's own
// directories and Program Files do.
func extended(held *windows.SECURITY_DESCRIPTOR, sid *windows.SID, rights windows.ACCESS_MASK, inheritance uint32) (*windows.ACL, error) {
	list, _, err := held.DACL()
	if err != nil {
		return nil, err
	}
	every, err := windows.StringToSid("S-1-15-2-1") // ALL APPLICATION PACKAGES
	if err != nil {
		return nil, err
	}
	// A directory's own rights and those it gives to inherit can be two
	// entries.
	var own, below bool
	if list != nil {
		for index := range uint32(list.AceCount) {
			var entry *windows.ACCESS_ALLOWED_ACE
			if err := windows.GetAce(list, index, &entry); err != nil {
				return nil, err
			}
			named := (*windows.SID)(unsafe.Pointer(&entry.SidStart))
			if entry.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE || specific(entry.Mask)&rights != rights || !named.Equals(sid) && !named.Equals(every) {
				continue
			}
			own = own || entry.Header.AceFlags&windows.INHERIT_ONLY_ACE == 0
			below = below || uint32(entry.Header.AceFlags)&inheritance == inheritance
		}
	}
	if own && below {
		return nil, nil
	}
	list, err = windows.ACLFromEntries([]windows.EXPLICIT_ACCESS{{
		AccessPermissions: rights, AccessMode: windows.GRANT_ACCESS, Inheritance: inheritance,
		Trustee: windows.TRUSTEE{TrusteeForm: windows.TRUSTEE_IS_SID, TrusteeValue: windows.TrusteeValueFromSID(sid)},
	}}, list)
	runtime.KeepAlive(held)
	return list, err
}

// specific spells a file's generic rights out.
func specific(mask windows.ACCESS_MASK) windows.ACCESS_MASK {
	for generic, rights := range map[windows.ACCESS_MASK]windows.ACCESS_MASK{
		windows.GENERIC_READ: windows.FILE_GENERIC_READ, windows.GENERIC_WRITE: windows.FILE_GENERIC_WRITE,
		windows.GENERIC_EXECUTE: windows.FILE_GENERIC_EXECUTE, windows.GENERIC_ALL: 0x1f01ff, // FILE_ALL_ACCESS
	} {
		if mask&generic != 0 {
			mask |= rights
		}
	}
	return mask
}

// profile returns the container's identifier, registering its profile where
// the account holds none. Every contained action registers it from its own
// process, and two registrations at once can fail with ERROR_KEY_DELETED, so
// a mutex the session's processes share admits one at a time.
func profile() (*windows.SID, error) {
	// A process that opens the mutex another created holds a handle to it
	// and reads ERROR_ALREADY_EXISTS.
	guard, err := windows.CreateMutex(nil, false, windows.StringToUTF16Ptr(`Local\bitmeadow-container-profile`))
	if guard == 0 {
		return nil, fmt.Errorf("guard the container's registration: %w", err)
	}
	defer windows.CloseHandle(guard)
	switch event, err := windows.WaitForSingleObject(guard, windows.INFINITE); event {
	case windows.WAIT_OBJECT_0, windows.WAIT_ABANDONED:
	default:
		return nil, fmt.Errorf("guard the container's registration: %w", err)
	}
	defer windows.ReleaseMutex(guard)
	name := windows.StringToUTF16Ptr(containerName)
	var sid *windows.SID
	status, _, _ := createProfile.Call(uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(name)), 0, 0, uintptr(unsafe.Pointer(&sid)))
	if uint32(status) == 0x800700b7 { // ERROR_ALREADY_EXISTS
		status, _, _ = deriveContainer.Call(uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(&sid)))
	}
	if status != 0 {
		return nil, fmt.Errorf("register the container: %w", windows.Errno(status&0xffff))
	}
	defer windows.FreeSid(sid)
	return sid.Copy()
}

func capability(name string) (*windows.SID, error) {
	text, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return nil, err
	}
	var groups, sids *[1]*windows.SID
	var groupCount, count uint32
	if ok, _, err := deriveCapability.Call(uintptr(unsafe.Pointer(text)),
		uintptr(unsafe.Pointer(&groups)), uintptr(unsafe.Pointer(&groupCount)),
		uintptr(unsafe.Pointer(&sids)), uintptr(unsafe.Pointer(&count))); ok == 0 {
		return nil, fmt.Errorf("name the capability %s: %w", name, err)
	}
	if groupCount != 1 || count != 1 {
		return nil, errors.New("the system names a capability more than once")
	}
	defer func() {
		for _, held := range []unsafe.Pointer{unsafe.Pointer(groups[0]), unsafe.Pointer(groups), unsafe.Pointer(sids[0]), unsafe.Pointer(sids)} {
			_, _ = windows.LocalFree(windows.Handle(uintptr(held)))
		}
	}()
	return sids[0].Copy()
}
