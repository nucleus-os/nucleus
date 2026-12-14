package check

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"math"
	"strings"
)

// Chromium validates the executable. Inspect just the sections that describe
// its host requirements, before allowing the command to run.
type contract struct {
	Imports      []string
	Exports      []string
	InitialPages uint32
	MaximumPages *uint32
	Features     []string
}

type reader struct {
	*bytes.Buffer
	err error
}

func (r *reader) octet() byte {
	if r.err != nil {
		return 0
	}
	var v byte
	v, r.err = r.ReadByte()
	return v
}

func (r *reader) u32() uint32 {
	if r.err != nil {
		return 0
	}
	before := r.Len()
	v, err := binary.ReadUvarint(r)
	if err != nil || v > math.MaxUint32 || before-r.Len() > 5 {
		r.err = fmt.Errorf("invalid Wasm u32")
		return 0
	}
	return uint32(v)
}

func (r *reader) block() []byte {
	n := r.u32()
	if uint64(n) > uint64(r.Len()) {
		r.err = io.ErrUnexpectedEOF
		return nil
	}
	return r.Next(int(n))
}

func inspect(data []byte, application bool) (contract, error) {
	var c contract
	file := reader{Buffer: bytes.NewBuffer(data)}
	if string(file.Next(8)) != "\x00asm\x01\x00\x00\x00" {
		return c, fmt.Errorf("expected a WebAssembly 1 binary")
	}
	memory := false
	for file.Len() > 0 {
		id := file.octet()
		s := reader{Buffer: bytes.NewBuffer(file.block())}
		if file.err != nil {
			return c, file.err
		}
		switch id {
		case 0:
			if string(s.block()) != "target_features" && s.err == nil {
				continue
			}
			for n := s.u32(); n > 0 && s.err == nil; n-- {
				c.Features = append(c.Features, string(s.octet())+string(s.block()))
			}
		case 2:
			for n := s.u32(); n > 0 && s.err == nil; n-- {
				module, name := string(s.block()), string(s.block())
				if s.octet() != 0 {
					return c, fmt.Errorf("expected a function import for %q.%q", module, name)
				}
				s.u32() // function type
				if application && (module == "javascript_kit" && strings.HasPrefix(name, "swjs_") ||
					module == "bjs" && (strings.HasPrefix(name, "swift_js_") || name == "bjs_core_register_type_handles")) {
					c.Imports = append(c.Imports, module+"."+name)
					continue
				}
				if module != "wasi_snapshot_preview1" {
					return c, fmt.Errorf("unexpected Wasm import %q.%q", module, name)
				}
				switch name {
				case "clock_res_get", "clock_time_get", "poll_oneoff":
					if !application {
						return c, fmt.Errorf("unexpected application runtime import %q", name)
					}
					fallthrough
				case "args_get", "args_sizes_get", "environ_get", "environ_sizes_get",
					"fd_close", "fd_fdstat_get", "fd_prestat_get", "fd_prestat_dir_name",
					"fd_read", "fd_seek", "fd_write", "path_open", "proc_exit", "random_get":
					c.Imports = append(c.Imports, module+"."+name)
				default:
					return c, fmt.Errorf("unexpected WASI function %q", name)
				}
			}
		case 5:
			if memory || s.u32() != 1 {
				return c, fmt.Errorf("expected one defined Wasm memory")
			}
			memory = true
			flags := s.u32()
			if flags > 1 {
				return c, fmt.Errorf("expected unshared wasm32 memory, got flags %#x", flags)
			}
			c.InitialPages = s.u32()
			if flags == 1 {
				maximum := s.u32()
				c.MaximumPages = &maximum
			}
		case 7:
			for n := s.u32(); n > 0 && s.err == nil; n-- {
				c.Exports = append(c.Exports, string(s.block()))
				s.octet() // external kind
				s.u32()   // index
			}
		default:
			continue
		}
		if s.err != nil || s.Len() != 0 {
			return c, fmt.Errorf("malformed Wasm section %d", id)
		}
	}
	if !memory {
		return c, fmt.Errorf("missing Wasm memory")
	}
	return c, nil
}
