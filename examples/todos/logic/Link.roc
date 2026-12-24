## A link to a task, such as `roc-todos://task/42`. Any website can send one, so this
## takes a whole number after that beginning, and nothing else.
Link := [].{

	## The number of the task that a link names.
	task : Str -> Try(U64, [NotATask])
	task = |url| {
		digits = url.to_utf8().drop_first(beginning.count_utf8_bytes())
		if !url.starts_with(beginning) or !digits.all(|byte| byte >= '0' and byte <= '9') {
			return Err(NotATask)
		}
		U64.from_str(url.drop_prefix(beginning)).map_err(|_| NotATask)
	}
}

beginning : Str
beginning = "roc-todos://task/"

expect Link.task("roc-todos://task/42") == Ok(42)

expect ["", "roc-todos://task/", "roc-todos://task/-1", "roc-todos://task/+1", "roc-todos://task/1/delete", "roc-todos://task/1?x", "roc-todos://tasks/1", "https://task/1", "roc-todos://task/99999999999999999999"]
	.all(|url| Link.task(url) == Err(NotATask))
