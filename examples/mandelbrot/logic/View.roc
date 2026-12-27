## A rectangle of the complex plane. The span is its width in plane units
## and the pixel step is the same along both axes.
View := { cx : F64, cy : F64, span : F64, width : U32, height : U32, limit : U32 }.{
	is_eq : View, View -> Bool
	is_eq = |a, b| a.cx.to_bits() == b.cx.to_bits() and a.cy.to_bits() == b.cy.to_bits() and a.span.to_bits() == b.span.to_bits() and a.width == b.width and a.height == b.height and a.limit == b.limit

	## The numeric fields of a view, ready to send with a band request.
	Data : { cx : F64, cy : F64, span : F64, width : U32, height : U32, limit : U32 }

	data : View -> Data
	data = |{ cx, cy, span, width, height, limit }| { cx, cy, span, width, height, limit }

	home : View
	home = { cx: -0.65, cy: 0, span: 3.4, width: 320, height: 200, limit: 250 }

	max_span : F64
	max_span = 13.6

	## Above this floor neighbouring samples stay distinguishable.
	is_too_deep : View -> Bool
	is_too_deep = |v| v.width == 0 or !View.finite(v.cx) or !View.finite(v.cy) or !View.finite(v.span) or v.span / v.width.to_f64() <= 1.0e-13

	finite : F64 -> Bool
	finite = |n| n >= -1.7976931348623157e308 and n <= 1.7976931348623157e308

	## Plane coordinates at fractions of the plot measured from its centre.
	## Image y increases downwards, so positive ny means a smaller cy.
	point : View, { nx : F64, ny : F64 } -> { cr : F64, ci : F64 }
	point = |v, { nx, ny }| {
		vertical_span = v.span * v.height.to_f64() / v.width.to_f64()
		{ cr: v.cx + nx * v.span, ci: v.cy - ny * vertical_span }
	}

	## Scale around a fixed point, typically the centre or the pointer.
	zoom_at : View, { factor : F64, nx : F64, ny : F64 } -> Try(View, [TooDeep, InvalidInput])
	zoom_at = |v, { factor, nx, ny }| {
		if !View.finite(factor) or factor <= 0 or !View.finite(nx) or !View.finite(ny) or !View.finite(v.cx) or !View.finite(v.cy) or !View.finite(v.span) or v.span <= 0 or v.width == 0 or v.height == 0 {
			return Err(InvalidInput)
		}
		span = v.span / factor
		if !View.finite(span) or span > View.max_span {
			return Err(InvalidInput)
		}
		shift = View.point({ ..v, span: v.span - span }, { nx, ny })
		next = { ..v, span, cx: shift.cr, cy: shift.ci }
		if (!View.centred(next)) Err(InvalidInput) else if (View.is_too_deep(next)) Err(TooDeep) else Ok(next)
	}

	## Move by fractions of the visible rectangle. Keep the centre inside
	## the region we can explore and persist.
	pan_by : View, { dx_frac : F64, dy_frac : F64 } -> View
	pan_by = |v, { dx_frac, dy_frac }| {
		if !View.finite(dx_frac) or !View.finite(dy_frac) or v.width == 0 {
			return v
		}
		{ cr, ci } = View.point(v, { nx: dx_frac, ny: dy_frac })
		{ ..v, cx: cr.max(-4).min(4), cy: ci.max(-4).min(4) }
	}

	centred = |v| v.cx >= -4 and v.cx <= 4 and v.cy >= -4 and v.cy <= 4

	details : List(U32)
	details = [100, 250, 600, 1200]

	## Store a version and the full double-precision coordinates.
	encode : View -> Str
	encode = |v| "1;${v.cx.to_str()};${v.cy.to_str()};${v.span.to_str()};${v.width.to_str()};${v.height.to_str()};${v.limit.to_str()}"

	## Reject corrupt, unrepresentable or out-of-bounds stored views.
	decode : Str -> Try(View, [BadView])
	decode = |text| {
		match text.split_on(";") {
			["1", x, y, s, w, h, l] => {
				v = {
					cx: F64.from_str(x) ? |_| BadView,
					cy: F64.from_str(y) ? |_| BadView,
					span: F64.from_str(s) ? |_| BadView,
					width: U32.from_str(w) ? |_| BadView,
					height: U32.from_str(h) ? |_| BadView,
					limit: U32.from_str(l) ? |_| BadView,
				}
				if (View.centred(v) and v.span <= View.max_span and !View.is_too_deep(v) and v.width <= 4096 and v.height > 0 and v.height <= 4096 and View.details.contains(v.limit)) Ok(v) else Err(BadView)
			}
			_ => Err(BadView)
		}
	}
}

## Zoom around an off-centre point, and undo the zoom with its reciprocal.
expect {
	view = View.home
	at = { nx: 0.375, ny: -0.25 }
	zoomed = View.zoom_at(view, { nx: at.nx, ny: at.ny, factor: 2 }) ?? view
	before = View.point(view, at)
	after = View.point(zoomed, at)
	zoomed.span == 1.7 and (before.cr - after.cr).abs() < 1e-12 and (before.ci - after.ci).abs() < 1e-12 and match View.zoom_at(zoomed, { nx: at.nx, ny: at.ny, factor: 0.5 }) {
		Ok(restored) => (restored.cx - view.cx).abs() < 1e-12 and (restored.cy - view.cy).abs() < 1e-12 and (restored.span - view.span).abs() < 1e-12
		Err(_) => Bool.False
	}
}

## One pixel at the floor refuses any further zoom.
expect View.zoom_at({ ..View.home, span: 5.0e-11 }, { factor: 2, nx: 0, ny: 0 }) == Err(TooDeep)

## Boundary and non-finite text must take the corrupt-storage fallback.
expect {
	View.decode(View.encode(View.home)) == Ok(View.home) and View.decode("1;nan;0;3.4;320;200;250") == Err(BadView) and View.decode("1;0;0;0;320;200;250") == Err(BadView)
}
