import Engine

## The user's display settings at launch and as they change. Declare
## `media: SystemFacts.queries` in the program, initialize a store cell
## with [at_boot] and update it with [changes] and [apply].
SystemFacts := {
	scheme : [Light, Dark],
	contrast : [Standard, Increased],
	motion : [Full, Reduced],
	transparency : [Full, Reduced],
	colors : [Normal, Inverted],
}.{
	is_eq : _
	to_hash : _

	## The five queries to include in the program's `media` list.
	queries : List(Str)
	queries = settings.map(|(name, _)| name)

	## The defaults in a spec without any `initial-media` steps.
	usual : SystemFacts
	usual = { scheme: Light, contrast: Standard, motion: Full, transparency: Full, colors: Normal }

	## Read every setting in the launch sample. A missing declaration
	## names the first query to add to the program.
	at_boot : Engine.Boot -> Try(SystemFacts, [Undeclared(Str)])
	at_boot = |boot|
		SystemFacts.from_matches(|name| Engine.boot_media(boot, name).map_ok(match_of))

	## Decode the same settings from a lookup supplied by the caller.
	## Each query is read once, stopping at the first missing one.
	from_matches : (Str -> Try([Matches, DoesNotMatch], [Undeclared])) -> Try(SystemFacts, [Undeclared(Str)])
	from_matches = |lookup| {
		var $facts = SystemFacts.usual
		for (name, decode) in settings {
			found = lookup(name) ? |Undeclared| Undeclared(name)
			$facts = SystemFacts.apply($facts, decode(found))
		}
		Ok($facts)
	}

	## A single setting changed. Its tag identifies the field to update.
	Change := [
		Scheme([Light, Dark]),
		Contrast([Standard, Increased]),
		Motion([Full, Reduced]),
		Transparency([Full, Reduced]),
		Colors([Normal, Inverted]),
	].{
		is_eq : _
		to_hash : _
	}

	## Subscribe to the five settings in one effect site. Each subscription
	## reports differences from boot, then later changes to its setting.
	changes : () -> List(Engine.Ask(Change, [Refused]))
	changes = ||
		settings.map(|(name, decode)| Engine.media_changes(name).map_ok(|flag| decode(match_of(flag))))

	## Replace only the field named by this change.
	apply : SystemFacts, Change -> SystemFacts
	apply = |facts, change| match change {
		Scheme(scheme) => { ..facts, scheme }
		Contrast(contrast) => { ..facts, contrast }
		Motion(motion) => { ..facts, motion }
		Transparency(transparency) => { ..facts, transparency }
		Colors(colors) => { ..facts, colors }
	}
}

## Each query and its interpretation are shared by boot and subscriptions.
settings : List((Str, ([Matches, DoesNotMatch] -> SystemFacts.Change)))
settings = [
	("(prefers-color-scheme: dark)", |m| Scheme(if (m == Matches) Dark else Light)),
	("(prefers-contrast: more)", |m| Contrast(if (m == Matches) Increased else Standard)),
	("(prefers-reduced-motion: reduce)", |m| Motion(if (m == Matches) Reduced else Full)),
	("(prefers-reduced-transparency: reduce)", |m| Transparency(if (m == Matches) Reduced else Full)),
	("(inverted-colors: inverted)", |m| Colors(if (m == Matches) Inverted else Normal)),
]

match_of : Bool -> [Matches, DoesNotMatch]
match_of = |flag| if (flag) Matches else DoesNotMatch

## The normal defaults match none of the five opt-in queries.
expect SystemFacts.from_matches(|_| Ok(DoesNotMatch)) == Ok(SystemFacts.usual)

## A missing setting names that exact query even at the end of the list.
expect SystemFacts.queries.all(
	|missing|
		SystemFacts.from_matches(|name| if (name == missing) Err(Undeclared) else Ok(Matches)) == Err(Undeclared(missing)),
)

## An empty declaration fails at the first setting.
expect SystemFacts.at_boot({}) == Err(Undeclared("(prefers-color-scheme: dark)"))

## Each setting has a unique query and a distinct field.
expect {
	queries = SystemFacts.queries
	queries.len() == 5 and queries.fold(Set.empty(), |seen, name| seen.insert(name)).len() == 5
}

## Boot and live updates produce structurally equal settings. Restoring a
## field leaves every other setting in place.
expect {
	dark = SystemFacts.usual.apply(Scheme(Dark))
	all = dark.apply(Contrast(Increased)).apply(Motion(Reduced)).apply(Transparency(Reduced)).apply(Colors(Inverted))
	boot = SystemFacts.at_boot({ media: SystemFacts.queries.map(|name| (name, True)) })
	all == { scheme: Dark, contrast: Increased, motion: Reduced, transparency: Reduced, colors: Inverted }
		and boot == Ok(all)
		and SystemFacts.from_matches(|_| Ok(Matches)) == Ok(all)
		and all.apply(Colors(Normal)).apply(Motion(Full)).apply(Contrast(Standard)).apply(Transparency(Full)) == dark
		and dark.apply(Scheme(Light)) == SystemFacts.usual
}
