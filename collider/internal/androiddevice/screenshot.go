package androiddevice

import (
	"bytes"
	"compress/zlib"
	"encoding/binary"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"io"
	"math"
)

// DecodeScreenshot decodes a Screenshot to sRGB. A phone with a wide-gamut
// display writes its pixels in Display P3 and names that in the PNG's color
// profile, which image/png ignores.
func DecodeScreenshot(data []byte) (image.Image, error) {
	frame, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	profile, err := colorProfile(data)
	if err != nil {
		return nil, fmt.Errorf("screenshot color profile: %w", err)
	}
	if profile == nil {
		return frame, nil
	}
	red, err := redPrimary(profile)
	if err != nil {
		return nil, fmt.Errorf("screenshot color profile: %w", err)
	}
	switch {
	case closeTo(red, [3]float64{0.4361, 0.2225, 0.0139}):
		return frame, nil
	case closeTo(red, [3]float64{0.5151, 0.2412, -0.0011}):
		return displayP3{frame}, nil
	}
	return nil, fmt.Errorf("screenshot has an unsupported color profile with red primary %v", red)
}

// colorProfile returns the PNG's inflated ICC profile, or nil without one.
// The PNG has already decoded, so its chunk lengths are in bounds up to the
// first image data.
func colorProfile(data []byte) ([]byte, error) {
	for rest := data[8:]; len(rest) >= 12; {
		size := int(binary.BigEndian.Uint32(rest))
		kind := string(rest[4:8])
		if kind == "IDAT" || size > len(rest)-12 {
			return nil, nil
		}
		if kind == "iCCP" {
			// A name, its terminator and the compression method come first.
			_, body, found := bytes.Cut(rest[8:8+size], []byte{0})
			if !found || len(body) == 0 {
				return nil, fmt.Errorf("malformed chunk")
			}
			inflated, err := zlib.NewReader(bytes.NewReader(body[1:]))
			if err != nil {
				return nil, err
			}
			defer inflated.Close()
			return io.ReadAll(io.LimitReader(inflated, 1<<20))
		}
		rest = rest[12+size:]
	}
	return nil, nil
}

// redPrimary reads the profile's rXYZ tag, which tells the gamuts apart.
func redPrimary(profile []byte) (xyz [3]float64, err error) {
	const header, entry = 132, 12
	if len(profile) < header {
		return xyz, fmt.Errorf("truncated header")
	}
	for tags := profile[header:]; len(tags) >= entry; tags = tags[entry:] {
		if string(tags[:4]) != "rXYZ" {
			continue
		}
		offset := uint64(binary.BigEndian.Uint32(tags[4:]))
		if offset+20 > uint64(len(profile)) {
			break
		}
		for i := range xyz {
			fixed := int32(binary.BigEndian.Uint32(profile[offset+8+uint64(4*i):]))
			xyz[i] = float64(fixed) / 65536
		}
		return xyz, nil
	}
	return xyz, fmt.Errorf("no red primary")
}

func closeTo(a, b [3]float64) bool {
	for i := range a {
		if math.Abs(a[i]-b[i]) > 0.002 {
			return false
		}
	}
	return true
}

// displayP3 presents a Display P3 image as sRGB. Both use sRGB's transfer
// function, and colors outside sRGB clamp to its edge.
type displayP3 struct{ image.Image }

func (p displayP3) ColorModel() color.Model { return color.RGBAModel }

func (p displayP3) At(x, y int) color.Color {
	c := color.RGBAModel.Convert(p.Image.At(x, y)).(color.RGBA)
	r, g, b := linear(c.R), linear(c.G), linear(c.B)
	return color.RGBA{
		encoded(1.2249401*r - 0.2249404*g),
		encoded(-0.0420569*r + 1.0420571*g),
		encoded(-0.0196376*r - 0.0786361*g + 1.0982735*b),
		c.A,
	}
}

func linear(v uint8) float64 {
	c := float64(v) / 255
	if c <= 0.04045 {
		return c / 12.92
	}
	return math.Pow((c+0.055)/1.055, 2.4)
}

func encoded(c float64) uint8 {
	c = min(max(c, 0), 1)
	if c <= 0.0031308 {
		c *= 12.92
	} else {
		c = 1.055*math.Pow(c, 1/2.4) - 0.055
	}
	return uint8(math.Round(c * 255))
}
