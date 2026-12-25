package supervise

import (
	"errors"
	"fmt"
	"os/exec"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// group is a command and what it starts: a job, which no process leaves and
// which ends with Collider, however Collider ends.
type group struct {
	cmd *exec.Cmd
	job windows.Handle
}

func newGroup(cmd *exec.Cmd) *group {
	// The command waits to run until it is in the job, so nothing it starts
	// is outside. Console interrupts reach Collider alone, which decides.
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: windows.CREATE_SUSPENDED | windows.CREATE_NEW_PROCESS_GROUP}
	return &group{cmd: cmd}
}

var resumeProcess = windows.NewLazySystemDLL("ntdll.dll").NewProc("NtResumeProcess")

func (g *group) start() error {
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return fmt.Errorf("create a job: %w", err)
	}
	limits := windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{}
	limits.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	if _, err := windows.SetInformationJobObject(job, windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&limits)), uint32(unsafe.Sizeof(limits))); err != nil {
		return errors.Join(fmt.Errorf("limit the job: %w", err), windows.CloseHandle(job))
	}
	if err := g.cmd.Start(); err != nil {
		return errors.Join(err, windows.CloseHandle(job))
	}
	if err := admit(job, g.cmd.Process.Pid); err != nil {
		return errors.Join(err, g.cmd.Process.Kill(), g.cmd.Wait(), windows.CloseHandle(job))
	}
	g.job = job
	return nil
}

// admit puts the suspended process in the job and lets it run.
func admit(job windows.Handle, pid int) error {
	process, err := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE|windows.PROCESS_SUSPEND_RESUME, false, uint32(pid))
	if err != nil {
		return fmt.Errorf("open the command: %w", err)
	}
	defer windows.CloseHandle(process)
	if err := windows.AssignProcessToJobObject(job, process); err != nil {
		return fmt.Errorf("put the command in its job: %w", err)
	}
	if status, _, _ := resumeProcess.Call(uintptr(process)); status != 0 {
		return fmt.Errorf("resume the command: %w", windows.NTStatus(status))
	}
	return nil
}

// terminate asks the command to end, as Ctrl+Break does. One without a
// console hears nothing and has the grace period alone.
func (g *group) terminate() error {
	_ = windows.GenerateConsoleCtrlEvent(windows.CTRL_BREAK_EVENT, uint32(g.cmd.Process.Pid))
	return nil
}

// kill ends every process of the job.
func (g *group) kill() error { return windows.TerminateJobObject(g.job, 1) }

// accounting is JOBOBJECT_BASIC_ACCOUNTING_INFORMATION. Its times count
// hundreds of nanoseconds.
type accounting struct {
	totalUserTime, totalKernelTime, periodUserTime, periodKernelTime int64
	pageFaults, processes, activeProcesses, terminatedProcesses      uint32
}

// used is the processor time of every process that was in the job, ended or
// not, and the most memory any one of them committed. The command itself is
// only the launcher of a contained one.
func (g *group) used() Usage {
	var usage Usage
	var times accounting
	if err := windows.QueryInformationJobObject(g.job, windows.JobObjectBasicAccountingInformation,
		uintptr(unsafe.Pointer(&times)), uint32(unsafe.Sizeof(times)), nil); err == nil {
		usage.User, usage.System = time.Duration(times.totalUserTime)*100, time.Duration(times.totalKernelTime)*100
	}
	var limits windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	if err := windows.QueryInformationJobObject(g.job, windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&limits)), uint32(unsafe.Sizeof(limits)), nil); err == nil {
		usage.MaxResidentKB = int64(limits.PeakProcessMemoryUsed) / 1024
	}
	return usage
}

func (g *group) close() { windows.CloseHandle(g.job) }
