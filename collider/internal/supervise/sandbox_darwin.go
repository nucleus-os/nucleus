package supervise

// A macOS profile confines the command itself, which its supervisor waits
// for, so nothing it used is left to adopt.
func adoptOrphans() error { return nil }

func adopted(int) Usage { return Usage{} }
