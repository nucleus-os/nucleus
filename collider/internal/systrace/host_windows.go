package systrace

import "errors"

// writable is Linux's question: Windows has none of the tracing services.
func writable(string) error { return errors.ErrUnsupported }
