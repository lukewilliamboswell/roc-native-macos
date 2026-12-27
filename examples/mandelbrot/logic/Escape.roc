## Decide how long one point takes to escape. Bands uses these counts
## to build a row before Palette assigns colours.
Escape := [].{

	## Count steps of z ← z² + c, starting at zero. The main cardioid and
	## the period-two bulb have bounded orbits, so skip their iteration.
	count : { cr : F64, ci : F64, limit : U32 } -> U32
	count = |{ cr, ci, limit }| {
		y_squared = ci * ci
		if cr * cr + y_squared > 4 {
			return limit.min(1)
		}
		x = cr - 0.25
		q = x * x + y_squared
		bulb_x = cr + 1
		if q * (q + x) <= 0.25 * y_squared or bulb_x * bulb_x + y_squared <= 0.0625 {
			return limit
		}
		var $zr = 0.F64
		var $zi = 0.F64
		var $r_squared = 0.F64
		var $i_squared = 0.F64
		var $n = 0.U32
		while $n < limit {
			next_r = $r_squared - $i_squared + cr
			next_i = 2 * $zr * $zi + ci
			$zr = next_r
			$zi = next_i
			$r_squared = next_r * next_r
			$i_squared = next_i * next_i
			$n = $n + 1
			if $r_squared + $i_squared > 4 {
				return $n
			}
		}
		$n
	}
}

## A point outside the escape radius leaves at its first step.
expect Escape.count({ cr: 2, ci: 1, limit: 100 }) == 1

## The centres of the cardioid and the bulb never escape.
expect Escape.count({ cr: 0, ci: 0, limit: 250 }) == 250 and Escape.count({ cr: -1, ci: 0, limit: 600 }) == 600

## A large coordinate still escapes before the cardioid test can overflow.
expect Escape.count({ cr: 1e200, ci: 1e200, limit: 250 }) == 1
