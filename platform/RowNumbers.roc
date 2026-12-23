## A set of row numbers, for `RowSet`.
##
## Numbers are cut into blocks of 4,096. A block has all of them, a few, or a bit
## for each, and one without a row isn't kept. So a set costs at most a bit for
## each number in the blocks that it uses, and a change writes one block. Nothing
## here is generic, so that a block is changed in place in every lowering.
RowNumbers :: { blocks : List(Block), count : U64 }.{

	is_eq : _

	none : () -> RowNumbers
	none = || { blocks: [], count: 0 }

	## Rows in any order.
	of : List(U64) -> RowNumbers
	of = |rows| RowNumbers.none().with_rows(rows)

	count : RowNumbers -> U64
	count = |set| set.count

	contains : RowNumbers, U64 -> Bool
	contains = |set, row| match find(set.blocks, row // block_size) {
		Here(index) => match set.blocks.get(index) {
			Ok({ held, .. }) => holds(held, row % block_size)
			Err(_) => Bool.False
		}
		Before(_) => Bool.False
	}

	## The rows in ascending order, as runs of numbers that follow each other.
	runs : RowNumbers -> List({ first : U64, count : U64 })
	runs = |set| {
		var $runs = []
		var $open = { first: 0, count: 0 }
		for { at, held, .. } in set.blocks {
			base = at * block_size
			for { first: offset, count: length } in pieces(held) {
				first = base + offset
				if $open.count > 0 and first == $open.first + $open.count {
					$open = { first: $open.first, count: $open.count + length }
				} else {
					if $open.count > 0 {
						$runs = $runs.append($open)
					}
					$open = { first, count: length }
				}
			}
		}
		if ($open.count > 0) $runs.append($open) else $runs
	}

	## With these rows too, in any order.
	with_rows : RowNumbers, List(U64) -> RowNumbers
	with_rows = |set, rows| pieces_of(rows).fold(set, |before, piece| changed(before, piece, Bool.True))

	## Without these rows, in any order.
	without_rows : RowNumbers, List(U64) -> RowNumbers
	without_rows = |set, rows| pieces_of(rows).fold(set, |before, piece| changed(before, piece, Bool.False))

	## Without the rows of another set.
	minus : RowNumbers, RowNumbers -> RowNumbers
	minus = |set, { blocks: gone, .. }| {
		var $blocks = set.blocks
		var $total = set.count
		for { at, held, .. } in gone {
			match find($blocks, at) {
				Here(index) => {
					{ list, prev } = $blocks.replace(index, { at, count: 0, held: Few([]) }) ?? crash "internal: RowNumbers.minus"
					after = cut(prev, held)
					$total = $total + after.count - prev.count
					$blocks = if (after.count == 0) list.drop_at(index) else list.set(index, after) ?? crash "internal: RowNumbers.minus"
				}
				Before(_) => {}
			}
		}
		{ blocks: $blocks, count: $total }
	}

	## The bytes that the set takes on its way to a worker.
	size : RowNumbers -> U64
	size = |set| packed(set.blocks).len()

	## The set crosses to a worker as one piece of bytes.
	encoder_for : encoding -> (RowNumbers, state -> Try(state, err))
		where [encoding.encode_bytes : encoding, List(U8), state -> Try(state, err)]
	encoder_for = |encoding| {
		Encoding : encoding
		|set, state| Encoding.encode_bytes(encoding, packed(set.blocks), state)
	}

	parser_for : encoding -> (state -> Try({ value : RowNumbers, rest : state }, err))
		where [encoding.parse_bytes : encoding, state -> Try({ value : List(U8), rest : state }, err), encoding.invalid_value : encoding, state -> err]
	parser_for = |encoding| {
		Encoding : encoding
		|state| {
			{ value, rest } = Encoding.parse_bytes(encoding, state)?
			blocks = unpacked(value) ? |_| Encoding.invalid_value(encoding, rest)
			Ok({ value: RowNumbers.({ blocks, count: blocks.fold(0, |sum, block| sum + block.count) }), rest })
		}
	}
}

## The numbers from `at * 4096` on. `Few` has their offsets in ascending order.
Block : { at : U64, count : U64, held : Held }

Held : [All, Few(List(U64)), Bits(List(U8))]

Piece : { first : U64, count : U64 }

block_size : U64
block_size = 4096

most_few : U64
most_few = 16

bit : U64 -> U8
bit = |offset| (1.U8).shl_wrap((offset % 8).to_u8_wrap())

byte_with : List(U8), U64 -> U8
byte_with = |bytes, offset| bytes.get(offset // 8) ?? 0

holds : Held, U64 -> Bool
holds = |held, offset| match held {
	All => Bool.True
	Few(offsets) => offsets.contains(offset)
	Bits(bytes) => byte_with(bytes, offset).bitwise_and(bit(offset)) != 0
}

## Where the block is, or before which one it goes.
find : List(Block), U64 -> [Here(U64), Before(U64)]
find = |blocks, at| {
	var $low = 0.U64
	var $high = blocks.len()
	while $low < $high {
		middle = $low + ($high - $low) // 2
		here = (blocks.get(middle) ?? crash "internal: RowNumbers.find").at
		if here == at {
			return Here(middle)
		} else if here < at {
			$low = middle + 1
		} else {
			$high = middle
		}
	}
	Before($low)
}

## The offsets that a block has, as runs. A whole byte counts at once.
pieces : Held -> List(Piece)
pieces = |held| match held {
	All => [{ first: 0, count: block_size }]
	Few(offsets) => offsets.map(|first| { first, count: 1 })
	Bits(bytes) => {
		var $pieces = []
		var $base = 0.U64
		for byte in bytes {
			if byte == 255 {
				$pieces = $pieces.append({ first: $base, count: 8 })
			} else if byte != 0 {
				for offset in $base..<($base + 8) {
					if byte.bitwise_and(bit(offset)) != 0 {
						$pieces = $pieces.append({ first: offset, count: 1 })
					}
				}
			}
			$base = $base + 8
		}
		$pieces
	}
}

## Rows in any order. Neighbours that go up or down by one make one piece.
pieces_of : List(U64) -> List(Piece)
pieces_of = |rows| {
	var $pieces = []
	var $open = { first: 0, count: 0 }
	for row in rows {
		if $open.count > 0 and row == $open.first + $open.count {
			$open = { first: $open.first, count: $open.count + 1 }
		} else if $open.count > 0 and row < $open.first and row + 1 == $open.first {
			$open = { first: row, count: $open.count + 1 }
		} else {
			if $open.count > 0 {
				$pieces = $pieces.append($open)
			}
			$open = { first: row, count: 1 }
		}
	}
	if ($open.count > 0) $pieces.append($open) else $pieces
}

## Add the rows of a piece, or take them out, a block at a time.
changed : RowNumbers, Piece, Bool -> RowNumbers
changed = |set, { first, count }, wants| {
	var $blocks = set.blocks
	var $total = set.count
	var $row = first
	var $left = count
	while $left > 0 {
		at = $row // block_size
		from = $row % block_size
		length = U64.min($left, block_size - from)
		match find($blocks, at) {
			Here(index) => {
				# Take the block out of the list while it is written, so that it
				# has one owner and changes in place.
				{ list, prev } = $blocks.replace(index, { at, count: 0, held: Few([]) }) ?? crash "internal: RowNumbers.changed"
				before = prev.count
				after = written(prev, from, length, wants)
				$total = $total + after.count - before
				$blocks = if (after.count == 0) list.drop_at(index) else list.set(index, after) ?? crash "internal: RowNumbers.changed"
			}
			Before(index) => {
				if wants {
					after = written({ at, count: 0, held: Few([]) }, from, length, Bool.True)
					$total = $total + after.count
					$blocks = $blocks.insert(index, after) ?? crash "internal: RowNumbers.changed"
				}
			}
		}
		# The last block of all ends at the highest number.
		$left = $left - length
		if $left > 0 {
			$row = $row + length
		}
	}
	{ blocks: $blocks, count: $total }
}

written : Block, U64, U64, Bool -> Block
written = |{ at, count, held }, from, length, wants| {
	apart = |offsets| offsets.keep_if(|offset| offset < from or offset >= from + length)
	if length == block_size {
		return if (wants) { at, count: block_size, held: All } else { at, count: 0, held: Few([]) }
	}
	match held {
		All if wants => { at, count, held }
		Few(offsets) if !wants => {
			kept = apart(offsets)
			{ at, count: kept.len(), held: Few(kept) }
		}
		Few(offsets) if count + length <= most_few => {
			outside = apart(offsets)
			var $all = outside.keep_if(|offset| offset < from)
			for offset in from..<(from + length) {
				$all = $all.append(offset)
			}
			all = $all.concat(outside.keep_if(|offset| offset >= from))
			{ at, count: all.len(), held: Few(all) }
		}
		_ => in_bits({ at, count, bytes: as_bits(held) }, from, length, wants)
	}
}

as_bits : Held -> List(U8)
as_bits = |held| match held {
	All => List.repeat(255.U8, block_size // 8)
	Few(offsets) => offsets.fold(List.repeat(0.U8, block_size // 8), flipped)
	Bits(bytes) => bytes
}

flipped : List(U8), U64 -> List(U8)
flipped = |bytes, offset| {
	byte = byte_with(bytes, offset)
	bytes.set(offset // 8, byte.bitwise_xor(bit(offset))) ?? crash "internal: RowNumbers.flipped"
}

in_bits : { at : U64, count : U64, bytes : List(U8) }, U64, U64, Bool -> Block
in_bits = |{ at, count, bytes }, from, length, wants| {
	var $bytes = bytes
	var $count = count
	var $offset = from
	while $offset < from + length {
		byte = byte_with($bytes, $offset)
		if $offset % 8 == 0 and $offset + 8 <= from + length {
			ones = byte.count_one_bits().to_u64()
			$bytes = $bytes.set($offset // 8, if (wants) 255 else 0) ?? crash "internal: RowNumbers.in_bits"
			$count = if (wants) $count + 8 - ones else $count - ones
			$offset = $offset + 8
		} else {
			if (byte.bitwise_and(bit($offset)) != 0) != wants {
				$bytes = flipped($bytes, $offset)
				$count = if (wants) $count + 1 else $count - 1
			}
			$offset = $offset + 1
		}
	}
	smallest(at, $count, $bytes)
}

cut : Block, Held -> Block
cut = |{ at, count, held }, gone| match (held, gone) {
	(_, All) => { at, count: 0, held: Few([]) }
	(Few(offsets), _) => {
		kept = offsets.drop_if(|offset| holds(gone, offset))
		{ at, count: kept.len(), held: Few(kept) }
	}
	(_, Few(offsets)) => offsets.fold({ at, count, held }, |block, offset| written(block, offset, 1, Bool.False))
	(_, Bits(less)) => {
		bytes = as_bits(held).map2(less, |byte, out| byte.bitwise_and(out.bitwise_xor(255)))
		smallest(at, bytes.fold(0, |sum, byte| sum + byte.count_one_bits().to_u64()), bytes)
	}
}

## One form for each set of rows, so that two that are the same are equal.
smallest : U64, U64, List(U8) -> Block
smallest = |at, count, bytes| if count == block_size {
	{ at, count, held: All }
} else if count <= most_few {
	var $few = List.with_capacity(count)
	for { first, count: length } in pieces(Bits(bytes)) {
		for offset in first..<(first + length) {
			$few = $few.append(offset)
		}
	}
	{ at, count, held: Few($few) }
} else {
	{ at, count, held: Bits(bytes) }
}

## Each block is its number in eight bytes, a byte for what it has, 255 for all
## and 254 for bits or else how many offsets follow, and then those.
packed : List(Block) -> List(U8)
packed = |blocks| {
	var $bytes = List.with_capacity(blocks.len() * (9 + block_size // 8))
	for { at, held, .. } in blocks {
		for index in 0.U64..<8 {
			$bytes = $bytes.append(at.shr_zf_wrap((index * 8).to_u8_wrap()).to_u8_wrap())
		}
		$bytes = match held {
			All => $bytes.append(255)
			Bits(bits) => $bytes.append(254).concat(bits)
			Few(offsets) => offsets.fold($bytes.append(offsets.len().to_u8_wrap()), |all, offset| all.append(offset.to_u8_wrap()).append((offset // 256).to_u8_wrap()))
		}
	}
	$bytes
}

unpacked : List(U8) -> Try(List(Block), [NoRows])
unpacked = |bytes| {
	byte_at = |place| (bytes.get(place) ?? 0).to_u64()
	var $blocks = []
	var $next = 0.U64
	while $next < bytes.len() {
		at = [7.U64, 6, 5, 4, 3, 2, 1, 0].fold(0.U64, |number, index| number * 256 + byte_at($next + index))
		kind = byte_at($next + 8)
		start = $next + 9
		(length, block) = if kind == 255 {
			(0, { at, count: block_size, held: All })
		} else if kind == 254 {
			bits = bytes.sublist({ start, len: block_size // 8 })
			(block_size // 8, { at, count: bits.fold(0, |sum, byte| sum + byte.count_one_bits().to_u64()), held: Bits(bits) })
		} else {
			var $few = List.with_capacity(kind)
			for index in 0.U64..<kind {
				$few = $few.append(byte_at(start + index * 2) + byte_at(start + index * 2 + 1) * 256)
			}
			(kind * 2, { at, count: kind, held: Few($few) })
		}
		$next = start + length
		if $next > bytes.len() {
			return Err(NoRows)
		}
		$blocks = $blocks.append(block)
	}
	Ok($blocks)
}

numbers : U64, U64 -> List(U64)
numbers = |first, count| {
	var $rows = List.with_capacity(count)
	for index in 0.U64..<count {
		$rows = $rows.append(first + index)
	}
	$rows
}

## Runs come back joined and in order, across blocks and in every form.
expect {
	set = RowNumbers.of(numbers(4000, 9000).concat([4, 3, 5]).concat(numbers(20000, 40)))
	set.count() == 9043 and set.runs() == [{ first: 3, count: 3 }, { first: 4000, count: 9000 }, { first: 20000, count: 40 }] and unpacked(packed(set.blocks)) == Ok(set.blocks)
}

## A row leaves a full block, and all rows of another one leave.
expect {
	set = RowNumbers.of(numbers(0, 8192)).without_rows([7]).without_rows(numbers(4096, 4096))
	set.count() == 4095 and !set.contains(7) and set.contains(8) and set.runs() == [{ first: 0, count: 7 }, { first: 8, count: 4088 }]
}

## The same rows are the same set, whatever way they came.
expect RowNumbers.of([9, 1, 5]) == RowNumbers.of([1, 5, 9, 5])
expect RowNumbers.of(numbers(0, 100)).without_rows(numbers(10, 90)) == RowNumbers.of(numbers(0, 10))

## Rows of another set leave in every form.
expect {
	odd = RowNumbers.of(numbers(0, 10000).keep_if(|row| row % 2 == 1))
	all = RowNumbers.of(numbers(0, 10000))
	even = all.minus(odd)
	even.count() == 5000 and even.contains(8192) and !even.contains(4097) and even.minus(all) == RowNumbers.none() and even.minus(RowNumbers.of([2, 9000])).count() == 4998
}

## Every other row costs a bit for each number, and rows far apart cost little.
expect RowNumbers.of(numbers(0, 8192).keep_if(|row| row % 2 == 0)).size() == 2 * (9 + 512)
expect RowNumbers.of([0, (1.U64).shl_wrap(56), U64.highest]).size() == 3 * (9 + 2)
