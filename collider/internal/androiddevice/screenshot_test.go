package androiddevice

import (
	"bytes"
	"compress/zlib"
	"encoding/binary"
	"hash/crc32"
	"image"
	"image/color"
	"image/png"
	"math"
	"testing"
)

// screenshot encodes one pixel, with a profile whose red primary is given.
func screenshot(t *testing.T, pixel color.RGBA, red *[3]float64) []byte {
	t.Helper()
	frame := image.NewRGBA(image.Rect(0, 0, 1, 1))
	frame.SetRGBA(0, 0, pixel)
	var file bytes.Buffer
	if err := png.Encode(&file, frame); err != nil {
		t.Fatal(err)
	}
	if red == nil {
		return file.Bytes()
	}
	profile := make([]byte, 132)
	profile = append(profile, "rXYZ"...)
	profile = binary.BigEndian.AppendUint32(profile, 144)
	profile = binary.BigEndian.AppendUint32(profile, 20)
	profile = append(profile, "XYZ \x00\x00\x00\x00"...)
	for _, v := range red {
		profile = binary.BigEndian.AppendUint32(profile, uint32(int32(math.Round(v*65536))))
	}
	chunk := bytes.NewBufferString("iCCPtest\x00\x00")
	deflate := zlib.NewWriter(chunk)
	deflate.Write(profile)
	deflate.Close()
	// The profile follows the signature and the 25-byte header chunk.
	const header = 8 + 25
	result := bytes.Clone(file.Bytes()[:header])
	result = binary.BigEndian.AppendUint32(result, uint32(chunk.Len()-4))
	result = append(result, chunk.Bytes()...)
	result = binary.BigEndian.AppendUint32(result, crc32.ChecksumIEEE(chunk.Bytes()))
	return append(result, file.Bytes()[header:]...)
}

func TestDecodeScreenshot(t *testing.T) {
	sRGB, displayP3 := &[3]float64{0.4361, 0.2225, 0.0139}, &[3]float64{0.5151, 0.2412, -0.0011}
	for _, c := range []struct {
		name         string
		red          *[3]float64
		stored, want color.RGBA
	}{
		{"no profile", nil, color.RGBA{239, 134, 50, 255}, color.RGBA{239, 134, 50, 255}},
		{"sRGB", sRGB, color.RGBA{239, 134, 50, 255}, color.RGBA{239, 134, 50, 255}},
		// A Pixel 7 Pro stored these values for an app's sRGB (255, 127, 0).
		{"Display P3", displayP3, color.RGBA{239, 134, 50, 255}, color.RGBA{255, 127, 0, 255}},
		{"Display P3 white", displayP3, color.RGBA{255, 255, 255, 255}, color.RGBA{255, 255, 255, 255}},
	} {
		t.Run(c.name, func(t *testing.T) {
			frame, err := DecodeScreenshot(screenshot(t, c.stored, c.red))
			if err != nil {
				t.Fatal(err)
			}
			got := color.RGBAModel.Convert(frame.At(0, 0)).(color.RGBA)
			for _, d := range [][2]uint8{{got.R, c.want.R}, {got.G, c.want.G}, {got.B, c.want.B}, {got.A, c.want.A}} {
				if max(d[0], d[1])-min(d[0], d[1]) > 3 {
					t.Fatalf("got %v, want %v", got, c.want)
				}
			}
		})
	}
	if _, err := DecodeScreenshot(screenshot(t, color.RGBA{A: 255}, &[3]float64{0.7, 0.3, 0})); err == nil {
		t.Fatal("accepted an unknown gamut")
	}
}
