app [main] { pf: platform "platform.roc" }

## Each job's answer depends on every step before it, so a register, a word on the
## stack or a reference count that a switch loses changes it.
main : { kind : U64, turns : U64 } -> U64
main = |{ kind, turns }| match kind {
	0 => numbers(turns)
	1 => texts(turns)
	2 => trees(turns)
	3 => records(turns)
	4 => builtins(turns)
	5 => deep(turns, "a text that each call holds, of the depth ")
	_ => crashes(turns)
}

## Every byte counts, and its place.
read : U64, Str -> U64
read = |sum, text| text.to_utf8().fold(sum, |all, byte| all.times_wrap(31).plus_wrap(byte.to_u64()))

## Computes only: whole numbers, floating point and `Dec`, all of them alive in one
## loop.
numbers : U64 -> U64
numbers = |turns| {
	var $n = 0
	var $x = 0.3.F64
	var $d = 0.7.Dec
	var $sum = 1469598103934665603.U64
	while $n < turns {
		$x = 3.99 * $x * (1.0 - $x)
		$d = 3.9 * $d * (1.0 - $d)
		bit = if ($x > 0.5) 1 else 0
		other = if ($d > 0.5) 2 else 0
		$sum = $sum.times_wrap(33).plus_wrap(bit + other + $n)
		$n = $n + 1
	}
	$sum
}

## Allocates at each step: short texts that are made, shared and dropped.
texts : U64 -> U64
texts = |turns| {
	var $n = 0
	var $kept = []
	var $sum = 7.U64
	while $n < turns {
		text = "a text that is too long to be kept without an allocation, number ${$n.to_str()}"
		$kept = if ($kept.len() > 20) [text] else $kept.append(text)
		$sum = $kept.fold($sum, read)
		$n = $n + 1
	}
	$sum
}

Tree := [Leaf, Node(Tree, U64, Tree)].{
	grow : U64, U64 -> Tree
	grow = |depth, seed| if (depth == 0) Leaf else Node(Tree.grow(depth - 1, seed * 2), seed, Tree.grow(depth - 1, seed * 2 + 1))

	sum : Tree -> U64
	sum = |tree| match tree {
		Leaf => 1
		Node(left, value, right) => Tree.sum(left).times_wrap(3).plus_wrap(value).plus_wrap(Tree.sum(right).times_wrap(5))
	}
}

## Calls itself, and builds and drops trees whose nodes are counted.
trees : U64 -> U64
trees = |turns| {
	var $n = 0
	var $sum = 0.U64
	while $n < turns {
		tree = Tree.grow(6, $n)
		$sum = $sum.plus_wrap(Tree.sum(tree)).plus_wrap(Tree.sum(Tree.Node(tree, 1, tree)))
		$n = $n + 1
	}
	$sum
}

Row : { name : Str, group : U64, weight : F64 }

## Fills a dictionary, sorts records and calls functions that hold values.
records : U64 -> U64
records = |turns| {
	var $n = 0
	var $sum = 0.U64
	while $n < turns {
		rows : List(Row)
		rows = (0.U64).until(60).map(|i| { name: "row ${(i * 37 % 61).to_str()} of a longer name", group: i * $n % 7, weight: i.to_f64() * 0.5 }).collect()
		groups = rows.fold(Dict.empty(), |all, row| all.insert(row.group, (all.get(row.group) ?? 0) + row.name.count_utf8_bytes()))
		heavier = |least| rows.keep_if(|row| row.weight > least).len()
		sorted = rows.sort_with(|a, b| if (a.group == b.group) (if (a.weight < b.weight) Before else After) else if (a.group < b.group) Before else After)
		$sum = sorted.fold($sum, |all, row| read(all.times_wrap(31).plus_wrap(row.group), row.name))
		$sum = groups.values().fold($sum, |all, bytes| all.times_wrap(17).plus_wrap(bytes)).plus_wrap(heavier(12.5))
		$n = $n + 1
	}
	$sum
}

## Reads numbers from text, divides whole numbers of 128 bits and calls a function in
## a box.
builtins : U64 -> U64
builtins = |turns| {
	var $n = 0
	var $sum = 0.U64
	while $n < turns {
		offset = $n * 7
		boxed = Box.box(|value| value.plus_wrap(offset))
		line = "${$n.to_str()},${($n * 1000003).to_str()},${($n + 17).to_str()}"
		numbers_read = line.split_on(",").map(|part| U64.from_str(part) ?? 0)
		wide = numbers_read.fold(170141183460469231731687303.U128, |all, each| (all * 3 + each.to_u128()) // 7 + all % 1009)
		$sum = Box.unbox(boxed)($sum.times_wrap(31).plus_wrap((wide % 18446744073709551615).to_u64_wrap()))
		$n = $n + 1
	}
	$sum
}

## Each call waits for the one below it and holds a text meanwhile.
deep : U64, Str -> U64
deep = |depth, above|
	if depth == 0 {
		read(1, above)
	} else {
		text = "a text that each call holds, of the depth ${depth.to_str()}"
		below = deep(depth - 1, text)
		read(below, above)
	}

crashes : U64 -> U64
crashes = |turns| {
	sum = texts(turns)
	if (sum == 0) sum else {
		crash "as the test asks"
	}
}
