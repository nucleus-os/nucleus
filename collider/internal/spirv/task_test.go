package spirv

import "testing"

func TestOnlyWhatAStageTakesIsInterpolated(t *testing.T) {
	const source = `struct Quad_0
{
     position_0 : vec4<f32>,
    @interpolate(flat)  edges_0 : vec4<f32>,
};

struct pixelInput_0
{
    @interpolate(flat) @location(0) edges_1 : vec4<f32>,
};
`
	const want = `struct Quad_0
{
     position_0 : vec4<f32>,
    edges_0 : vec4<f32>,
};

struct pixelInput_0
{
    @interpolate(flat) @location(0) edges_1 : vec4<f32>,
};
`
	if got := valid(source); got != want {
		t.Errorf("got\n%s", got)
	}
}
