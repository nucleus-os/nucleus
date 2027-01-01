package bitmeadowrun

import (
	"bufio"
	"errors"
	"fmt"
	"image"
	"image/png"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// desktopFrame reads the host's atomic completion record in a fresh directory.
// A completed GPU copy alone says nothing about presentation.
func desktopFrame(directory, capture string) (bool, error) {
	result, err := os.ReadFile(filepath.Join(directory, "result"))
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if reason, failed := strings.CutPrefix(string(result), "error "); failed {
		return false, fmt.Errorf("desktop presentation: %s", reason)
	}
	if string(result) != "presented" {
		return false, errors.New("invalid desktop presentation report")
	}
	if capture == "" {
		return true, nil
	}
	pixels, err := os.Open(filepath.Join(directory, "bgra"))
	if err != nil {
		return false, err
	}
	defer pixels.Close()
	frame, err := readFrame(pixels)
	if err != nil {
		return false, err
	}
	if err := writeCapture(capture, func(w io.Writer) error { return png.Encode(w, frame) }); err != nil {
		return false, err
	}
	return true, nil
}

// The SDK writes tightly packed premultiplied BGRA. Swap red and blue
// in place for Go's premultiplied RGBA and let the PNG encoder unpremultiply.
func readFrame(source io.Reader) (*image.RGBA, error) {
	r := bufio.NewReader(source)
	header, err := r.ReadSlice('\n')
	if err != nil {
		return nil, fmt.Errorf("invalid frame header: %w", err)
	}
	w, h, found := strings.Cut(string(header[:len(header)-1]), " ")
	width, ew := strconv.ParseUint(w, 10, 32)
	height, eh := strconv.ParseUint(h, 10, 32)
	if !found || ew != nil || eh != nil || width == 0 || height == 0 || width*height > 33554432 {
		return nil, errors.New("invalid frame dimensions")
	}
	frame := image.NewRGBA(image.Rect(0, 0, int(width), int(height)))
	if _, err := io.ReadFull(r, frame.Pix); err != nil {
		return nil, fmt.Errorf("incomplete frame: %w", err)
	}
	if _, err := r.ReadByte(); err != io.EOF {
		return nil, errors.New("unexpected data after frame")
	}
	for i := 0; i < len(frame.Pix); i += 4 {
		frame.Pix[i], frame.Pix[i+2] = frame.Pix[i+2], frame.Pix[i]
	}
	return frame, nil
}

func writeCapture(path string, write func(io.Writer) error) error {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	if err := errors.Join(write(f), f.Close()); err != nil {
		os.Remove(path)
		return err
	}
	return nil
}
