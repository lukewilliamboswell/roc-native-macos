## How many bytes of the files have been read for their digests, and how many there are.
## One bar shows it for everything that is being checked, so it moves with many small
## files and inside a disk image of 10 GB.
Bytes := [].{

	## A folder has no size before all of it was looked through.
	Size : [Known(U64), Unknown]

	Read : { done : U64, total : Size }

	## `ended` is the size of what earlier jobs have read. Each place has what its job
	## said last.
	So : { ended : U64, places : List(Read) }

	nothing : So
	nothing = { ended: 0, places: List.repeat(unread, 4) }

	## Keep the report of a job.
	heard : So, U64, Read -> So
	heard = |{ ended, places }, place, read| { ended, places: places.set(place, read) ?? places }

	## The job in this place has ended, and nobody will read what it left.
	leave : So, U64, Size -> So
	leave = |{ ended, places }, place, whole| {
		read = places.get(place) ?? unread
		left = match (whole, read.total) {
			(Known(bytes), _) | (Unknown, Known(bytes)) => bytes
			_ => read.done
		}
		heard({ ended: ended + left, places }, place, unread)
	}

	## All of it, with the size of what each job got, where that is known, and of what waits.
	all : So, { jobs : List(Size), waiting : Size } -> Read
	all = |{ ended, places }, { jobs, waiting }| {
		reads = List.map2(places, jobs, |read, whole| { done: read.done, total: if (whole == Unknown) read.total else whole })
		{
			done: reads.fold(ended, |sum, read| sum + read.done),
			total: reads.fold(plus(Known(ended), waiting), |sum, read| plus(sum, read.total)),
		}
	}

	plus : Size, Size -> Size
	plus = |a, b| match (a, b) {
		(Known(x), Known(y)) => Known(x + y)
		_ => Unknown
	}

	## Whether a bar has something to say. The last report of a short check comes with its
	## answer, and there is nothing left to wait for.
	is_under_way : Read -> Bool
	is_under_way = |{ done, total }| done > 0 and total != Known(done)

	## A file can have grown since its size was read.
	bar : Read -> [Idle, Indeterminate, Determinate({ completed : U64, total : U64 })]
	bar = |{ done, total }| match total {
		Known(bytes) => Determinate({ completed: done.min(bytes), total: bytes })
		Unknown => Indeterminate
	}

	## `size` writes a size as the rows do.
	text : Read, (U64 -> Str) -> Str
	text = |{ done, total }, size| match total {
		Known(bytes) => "${size(done.min(bytes))} of ${size(bytes)}"
		Unknown => "${size(done)} read"
	}
}

unread : Bytes.Read
unread = { done: 0, total: Unknown }

## A disk image alone: the bar moves inside it.
expect {
	image = Known(10_000_000_000)
	read = Bytes.all(Bytes.heard(Bytes.nothing, 0, { done: 2_500_000_000, total: image }), { jobs: [image, Known(0), Known(0), Known(0)], waiting: Known(0) })
	Bytes.is_under_way(read) and !Bytes.is_under_way({ done: 5, total: Known(5) }) and Bytes.text(read, U64.to_str) == "2500000000 of 10000000000" and Bytes.bar(read) == Determinate({ completed: 2_500_000_000, total: 10_000_000_000 })
}

## A job that ends keeps its part of the bar, and a folder has a total once its job knows it.
expect {
	begun = Bytes.leave(Bytes.heard(Bytes.nothing, 1, { done: 40, total: Known(100) }), 1, Unknown)
	folder = |total| Bytes.all(Bytes.heard(begun, 2, { done: 30, total }), { jobs: [Known(0), Known(0), Unknown, Known(0)], waiting: Known(70) })
	folder(Unknown) == { done: 130, total: Unknown } and folder(Known(50)) == { done: 130, total: Known(220) }
}
