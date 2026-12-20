## Choose the colours shared by the worker and the drawing code.
## Index zero marks points that reach the iteration limit.
Palette := [].{

	## Deep navy for the set and a ramp from blue through teal to gold.
	## These colours stay legible against the dark plot in either appearance.
	colors : List(U32)
	colors = [
		0x091321,
		0x18304D,
		0x204465,
		0x235A76,
		0x217181,
		0x1D8587,
		0x219A90,
		0x40AD97,
		0x73BDA0,
		0xA1C99C,
		0xC8D293,
		0xEDDC8B,
		0xF8CC78,
		0xF4AE66,
		0xE88F5B,
		0xC96D59,
		0xA75358,
		0x763F53,
	]

	size : U8
	size = Palette.colors.len().to_u8_wrap()

	## Give the shallowest orbits separate colours. Broader bands for
	## slower escapes keep neighbouring detail coherent, so the renderer
	## can draw long stretches with one fill. The set always stays navy.
	index : U32, U32, U8 -> U8
	index = |count, limit, palette_size| {
		if count >= limit or palette_size < 2 {
			return 0
		}
		color = if count < 6 {
			count + 1
		} else if count < 10 {
			7
		} else if count < 13 {
			9
		} else if count < 31 {
			4
		} else if count < 64 {
			7
		} else if count < 256 {
			11
		} else if count < 1024 {
			15
		} else {
			17
		}
		(1 + (color - 1) % (palette_size.to_u32() - 1)).to_u8_wrap()
	}

}

## Inside is always navy. Escape colours stay inside the supplied ramp.
expect Palette.index(250, 250, Palette.size) == 0 and Palette.index(1, 250, Palette.size) > 0 and Palette.index(1199, 1200, Palette.size) < Palette.size and Palette.index(1, 250, 1) == 0

## Nearby slow escapes share a band, with another colour at its edge.
expect Palette.index(31, 600, Palette.size) == 7 and Palette.index(63, 600, Palette.size) == 7 and Palette.index(64, 600, Palette.size) == 11
