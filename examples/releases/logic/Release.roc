## Decode the GitHub fields the app displays. Adapting this app to another
## service starts here and in Repo.to_url. Unknown fields are ignored.
import JsonValue

## The list uses the numeric release ID as its key. A missing title falls
## back to the tag, and a release without notes still has a detail pane.
Release := { id : U64, tag_name : Str, name : Str, published_at : Str, status : ReleaseStatus, body : Str, page : Str, assets : List(Asset) }.{

	## Derive the worker wire codec from these fields.
	encoder_for : _
	parser_for : _

	ReleaseStatus : [Stable, Prerelease]
	Asset : { name : Str, size_bytes : U64, download_url : Str, content_type : Str }
	DecodeError : [NotJson, NotReleases]

	is_eq : Release, Release -> Bool
	is_eq = |a, b| a.id == b.id and a.tag_name == b.tag_name and a.name == b.name and a.published_at == b.published_at and a.status == b.status and a.body == b.body and a.page == b.page and a.assets == b.assets

	## Distinguish bad syntax from an unexpected document. Never return
	## two items with the same key to the native release list. A server can
	## put a byte-order mark before the JSON.
	decode : Str -> Try(List(Release), DecodeError)
	decode = |text| {
		doc = JsonValue.parse(text.drop_prefix("\u(FEFF)")) ? |_| NotJson
		match doc {
			Array(items) => {
				var $seen = Dict.with_capacity(items.len())
				var $releases = List.with_capacity(items.len())
				for item in items {
					release = read_release(item)?
					if $seen.contains(release.id) {
						return Err(NotReleases)
					}
					$seen = $seen.insert(release.id, {})
					$releases = $releases.append(release)
				}
				Ok($releases)
			}
			_ => Err(NotReleases)
		}
	}

	## Encode only the fields that survive decoding.
	encode : List(Release) -> Str
	encode = |releases| JsonValue.encode(
		JsonValue.Array(
			releases.map(
				|release| JsonValue.Object([
					("id", JsonValue.Number(release.id.to_str())),
					("tag_name", JsonValue.Text(release.tag_name)),
					("name", JsonValue.Text(release.name)),
					("published_at", JsonValue.Text(release.published_at)),
					("prerelease", JsonValue.Bool(release.status == Prerelease)),
					("body", JsonValue.Text(release.body)),
					("html_url", JsonValue.Text(release.page)),
					(
						"assets",
						JsonValue.Array(
							release.assets.map(
								|a| JsonValue.Object([
									("name", JsonValue.Text(a.name)),
									("size", JsonValue.Number(a.size_bytes.to_str())),
									("browser_download_url", JsonValue.Text(a.download_url)),
									("content_type", JsonValue.Text(a.content_type)),
								]),
							),
						),
					),
				]),
			),
		),
	)
}

read_release : JsonValue -> Try(Release, [NotReleases])
read_release = |item| {
	id = unsigned(item, "id")?
	tag_name = required(item, "tag_name")?
	title = optional(item, "name")?
	name = if (title.trim().is_empty()) tag_name else title
	published_at = optional(item, "published_at")?
	body = optional(item, "body")?
	page = optional(item, "html_url")?
	status = match JsonValue.field(item, "prerelease") {
		Ok(Bool(Bool.True)) => Prerelease
		Ok(Bool(Bool.False)) | Err(Missing) => Stable
		_ => return Err(NotReleases)
	}
	assets = match JsonValue.field(item, "assets") {
		Ok(Array(items)) => {
			var $files = List.with_capacity(items.len())
			for file in items {
				asset = read_asset(file)?
				$files = $files.append(asset)
			}
			$files
		}
		Err(Missing) => []
		_ => return Err(NotReleases)
	}
	Ok(Release.{ id, tag_name, name, published_at, status, body, page, assets })
}

read_asset : JsonValue -> Try(Release.Asset, [NotReleases])
read_asset = |item| {
	name = required(item, "name")?
	size_bytes = unsigned(item, "size")?
	download_url = required(item, "browser_download_url")?
	content_type = optional(item, "content_type")?
	Ok({ name, size_bytes, download_url, content_type })
}

required : JsonValue, Str -> Try(Str, [NotReleases])
required = |item, key| {
	s = optional(item, key)?
	if (s.trim().is_empty()) Err(NotReleases) else Ok(s)
}

optional : JsonValue, Str -> Try(Str, [NotReleases])
optional = |item, key| match JsonValue.field(item, key) {
	Ok(Text(s)) => Ok(s)
	Err(Missing) | Ok(Null) => Ok("")
	_ => Err(NotReleases)
}

unsigned : JsonValue, Str -> Try(U64, [NotReleases])
unsigned = |item, key| match JsonValue.field(item, key) {
	Ok(Number(s)) if s.count_utf8_bytes() <= 20 and s.to_utf8().all(|b| b >= '0' and b <= '9') => U64.from_str(s).map_err(|_| NotReleases)
	_ => Err(NotReleases)
}

## Syntax errors, a different API document and an empty page are distinct.
expect Release.decode("[{") == Err(NotJson) and Release.decode("{}") == Err(NotReleases) and Release.decode("[]") == Ok([]) and Release.decode("\u(FEFF)[]") == Ok([])

## Full-width unsigned IDs, null fields and a Unicode note survive a round trip.
expect {
	list = Release.decode("[{\"id\":18446744073709551615,\"tag_name\":\"beta\",\"name\":null,\"published_at\":null,\"prerelease\":true,\"body\":\"Notes\\n\\ud83c\\udfb5\",\"assets\":[{\"name\":\"x.zip\",\"size\":4,\"browser_download_url\":\"https://example.org/x.zip\",\"content_type\":\"application/zip\"}],\"html_url\":\"https://example.org/beta\",\"extra\":-3.5e2}]")?
	one = list.first()?
	one.name == "beta" and one.status == Prerelease and one.body == "Notes\n🎵" and one.published_at.is_empty() and one.page == "https://example.org/beta" and one.assets.first()?.size_bytes == 4 and Release.decode(Release.encode(list)) == Ok(list)
}

## Empty titles use their tags, and omitted notes are fine.
expect {
	item = Release.decode("[{\"id\":0,\"name\":\"\",\"tag_name\":\"v1\"}]")?.first()?
	item.name == "v1" and item.status == Stable and item.body == "" and item.page == "" and item.assets == []
}

## Reject duplicate row identities, missing tags and incorrectly typed fields.
expect [
	"[null]",
	"[{\"id\":1}]",
	"[{\"id\":1,\"tag_name\":\" \"}]",
	"[{\"tag_name\":\"v1\"}]",
	"[{\"id\":1,\"tag_name\":\"v1\"},{\"id\":1,\"tag_name\":\"v2\"}]",
	"[{\"id\":1,\"tag_name\":\"v1\",\"prerelease\":1}]",
	"[{\"id\":1,\"tag_name\":\"v1\",\"assets\":[{}]}]",
].all(|s| Release.decode(s) == Err(NotReleases))

## Release IDs and file sizes must be unsigned integers in range.
expect ["-1", "-0", "18446744073709551616", "1.0", "1e3", "null", "\"2\""].all(|s| Release.decode("[{\"id\":${s},\"tag_name\":\"x\"}]") == Err(NotReleases))
