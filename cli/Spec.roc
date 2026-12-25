import BuildProfile

## Behaviour specs: `tests/specs/<name>.scm`, one `(test "name" (setup …)
## (steps …))` form each, the surface roc-signals' specs use with native
## locators. A `(demo "name" …)` form is the same grammar for a recording:
## real effects and real waits, so it is parsed with the rest but never run
## as a test (`Parsed.demo`).
##
## Everything here is pure, so a spec is parsed and checked on any system
## (`roc run macos test --check`). Running one drives AppKit and so needs a
## Mac: `lower` turns the parsed steps into the line protocol
## the host reads from standard input, the host prints one tagged
## observation per expectation, and `judge` compares them here, reporting
## `file:line:col: expected …, saw …`. `update` rewrites each
## `expect-dump`'s tree with what the run showed, and lowers allocation
## bounds in speed builds.
##
## The window is an S-expression too: the host dumps its view tree as one,
## `(window :width 360 :height 237 (vstack :views 1 …))`, and `expect-dump`
## and `expect-tree` hold one, compared node by node (`tree_matches`).
##
## `scripts/src/Spec.roc` is a byte-identical copy of `cli/Spec.roc`, and
## `check` fails when they differ. Change `cli/Spec.roc`, then copy it.
Spec := [].{

	## A source position, from 1.
	Pos : { line : U64, column : U64 }

	## What is wrong, and where.
	Problem : { pos : Pos, message : Str }

	## The counters of native work: what the windows did, and what was done for
	## requests.
	WorkCounter : [RocTurn, CommandBytes, ViewCreate, ViewRemove, AttrApply, Refresh, Arrange, LayoutPass, ConstraintPass, SizeRequest, FittingSize, ViewMeasure, TextLayout, WindowResize, ListReload, ListRowReload, RowMaterialize, MenuItemInsert, DisplayForced, AnalysisWake, InputIgnored, GestureOverdue, FileOpen, FileRead, FileReadBytes, UpdateSent, UpdateGiven, UpdateWait, ProgressMade, ProgressGiven, MainWake, WindowClose, QueueVisit, ReadersTested, PictureDecode, MarkDraw, RequestBytes, ShortcutVisit, RowHeight, DatabaseStep, DatabasePrepare, DatabaseRow, TcpReceive, TcpReceiveBytes, TcpSend, TcpSendBytes, LineCopyBytes, LineSearchBytes, EntryScan, PasteboardRead, PrintWord, PrintPage]
	WorkBound : [AtMost, Exact, AtLeast]
	WorkRule : { counter : WorkCounter, bound : WorkBound, limit : U64 }

	## The environment that keeps a tested program from every printer: the print
	## system looks for its server at a path that does not exist.
	no_printers : (Str, Str)
	no_printers = ("CUPS_SERVER", "/nonexistent/no-printers")

	work_counter_names : List(Str)
	work_counter_names = known_counters.map(|{ name, .. }| name)

	work_counter_from_str : Str -> Try(WorkCounter, [UnknownWorkCounter(Str)])
	work_counter_from_str = |name|
		known_counters.find_first(|known| known.name == name)
			.map_ok(|{ counter, .. }| counter)
			.map_err(|_| UnknownWorkCounter("unknown work counter ${name}; the counters are ${Str.join_with(Spec.work_counter_names, ", ")}"))

	render_work : List(WorkRule) -> Str
	render_work = |rules| "(expect-work ${Str.join_with(rules.map(|rule| "(${describe_work_rule(rule)})"), " ")})"

	judge_work : { rules : List(WorkRule), observed : List({ counter : WorkCounter, count : U64 }), step : Str, pos : Pos } -> List(Problem)
	judge_work = |{ rules, observed, step, pos }| {
		moved = Str.join_with(observed.keep_if(|entry| entry.count > 0).map(|{ counter, count }| "${work_counter_name(counter)} ${count.to_str()}"), ", ")
		detail = if (moved.is_empty()) "none" else moved
		rules.keep_oks(
			|rule| {
				count = observed.find_first(|entry| entry.counter == rule.counter).map_ok(|entry| entry.count) ?? 0
				holds = match rule.bound {
					AtMost => count <= rule.limit
					Exact => count == rule.limit
					AtLeast => count >= rule.limit
				}
				if (holds) Err(Passed) else Ok({ pos, message: "expected ${describe_work_rule(rule)} for ${step}, saw ${count.to_str()} (moved: ${detail})" })
			},
		)
	}

	## One s-expression and where it starts.
	Sx := [Sym(Str, Pos), Text(Str, Pos), Int(I64, Pos), List(List(Sx), { pos : Pos, start : U64, end : U64 })]

	## A locator: what to find, outermost first. `(within A B)` is A's
	## parts then B's: B is looked for inside the one thing A finds.
	Loc : List({ kind : Str, target : LocatorTarget })

	LocatorTarget : [Only, Nth(U64), Named(Str), NamedNth(Str, U64)]

	## A view tree a spec expects, written back as canonical text
	## (`render`), and where it is written.
	Tree : { text : Str, pos : Pos }

	## Expected properties of the AppKit element found by a locator.
	AccessibleCheck : {
		role : [AnyRole, Role(Str)],
		label : [AnyLabel, Label(Str)],
		value : [AnyValue, Value(Str)],
		help : [AnyHelp, Help(Str)],
		enabled : [AnyEnabled, Enabled, Disabled],
		selected : [AnySelected, Selected, Unselected],
	}

	## AppKit reports each value as text or as a number.
	AccessibilityValue : [NoValue, Value(Str), Number(Str)]

	## A single observation or a node in the recorded hierarchy.
	AccessibilityNode := {
		role : [Role(Str), Placeholder],
		name : [Unnamed, Named(Str), AnyName],
		value : AccessibilityValue,
		help : [NoHelp, Help(Str)],
		enabled : [Enabled, Disabled],
		selected : [Selected, Unselected],
		focused : [Focused, Unfocused],
		sort : [Unsorted, Ascending, Descending],
		rows : [NotTable, Rows(U64)],
		children : List(AccessibilityNode),
		truncated : [Complete, MoreRows],
	}.{
		is_eq : _
		to_hash : _
	}

	## Read an AppKit observation, limited to the probe's maximum nesting.
	parse_accessibility : Str -> Try(AccessibilityNode, Problem)
	parse_accessibility = |source|
		accessibility_node(read_form_bounded(source.to_utf8(), 0, max_accessibility_depth)?.expr)

	## Print one accessibility tree as a spec expression.
	render_accessibility : AccessibilityNode -> Str
	render_accessibility = |tree| Str.join_with(accessibility_forms(tree, []), " ")

	## Compare the checked properties, naming the first property that differs.
	judge_accessible : AccessibleCheck, AccessibilityNode -> Try({}, Problem)
	judge_accessible = |check, node| check_accessible(check, node).map_err(|message| { pos: { line: 1, column: 1 }, message })

	## Compare two AppKit trees, naming the path to the first differing node.
	judge_accessibility : AccessibilityNode, AccessibilityNode -> Try({}, Problem)
	judge_accessibility = |want, got| compare_accessibility(want, got, [accessibility_role(want)]).map_err(|message| { pos: { line: 1, column: 1 }, message })

	## Whether the item can be chosen.
	MenuEnabled : [Enabled, Disabled]

	## Whether the item has a checkmark.
	MenuChecked : [NotCheckable, Checked, Unchecked]

	## Normalized modifier state inside a spec chord.
	ModState : [Off, On]

	## A validated chord shared by press and menu-bar expectations.
	SpecChord :: {
		ctrl : ModState,
		opt : ModState,
		shift : ModState,
		cmd : ModState,
		key : Str,
	}.{

		# TODO(nested-parse)
		## Read modifiers in any order, accepting alt as opt.
		from_str : Str -> Try(SpecChord, [EmptyChord, UnknownModifier(Str), MissingKeyName, UnknownKey(Str)])
		from_str = |chord| {
			if chord.is_empty() {
				return Err(EmptyChord)
			}
			literal_plus = chord == "+" or chord.ends_with("++")
			parts = chord.drop_suffix(if (literal_plus) "+" else "").split_on("+")
			key = if (literal_plus) "+" else parts.last() ?? ""
			if key.is_empty() {
				return Err(MissingKeyName)
			}
			var $state = { ctrl: Off, opt: Off, shift: Off, cmd: Off, key: "" }
			for word in parts.sublist({ start: 0, len: parts.len() - 1 }) {
				$state = match word {
					"ctrl" => { ..$state, ctrl: On }
					"opt" | "alt" => { ..$state, opt: On }
					"shift" => { ..$state, shift: On }
					"cmd" => { ..$state, cmd: On }
					_ => return Err(UnknownModifier(word))
				}
			}
			name = match key.to_utf8() {
				[letter] if letter >= 'A' and letter <= 'Z' => Str.from_utf8_lossy([letter + 32])
				_ => key
			}
			if (is_key(name)) Ok(SpecChord.{ ..$state, key: name }) else Err(UnknownKey(name))
		}

		## Spell the modifiers in ctrl, opt, shift, cmd order.
		to_str : SpecChord -> Str
		to_str = |chord|
			Str.join_with(
				[(chord.ctrl, "ctrl"), (chord.opt, "opt"), (chord.shift, "shift"), (chord.cmd, "cmd")]
					.keep_if(|(state, _)| state == On)
					.map(|(_, word)| word)
					.append(chord.key),
				"+",
			)

		is_eq : _
		to_hash : _
	}

	## A canonical key equivalent or an item with no key.
	MenuKey : [NoKey, Key(SpecChord)]

	## One node in a menu bar, in display order.
	MenuNode := [
		Menu({ title : Str, items : List(MenuNode) }),
		Item({ title : Str, key : MenuKey, enabled : MenuEnabled, checked : MenuChecked }),
		Separator,
	].{
		is_eq : _
		to_hash : _
	}

	## Parse a menu bar with up to 16 levels of submenus.
	parse_menu_bar : Sx -> Try(List(MenuNode), Problem)
	parse_menu_bar = |sx|
		match sx {
			List([Sym("menu-bar", _), .. as menus], _) => {
				var $items = List.with_capacity(menus.len())
				for menu in menus {
					match menu {
						List([Sym("menu", _), ..], _) => {
							$items = $items.append(menu_node(menu, 0)?)
						}
						_ => return Err({ pos: pos_of(menu), message: "a menu bar holds (menu \"title\" …) forms" })
					}
				}
				Ok($items)
			}
			_ => Err({ pos: pos_of(sx), message: "expected a (menu-bar …) tree" })
		}

	## Render a bar as a canonical S-expression.
	canonical_menu_bar : List(MenuNode) -> Str
	canonical_menu_bar = |menus| "(menu-bar${menu_forms(menus)})"

	## A screenshot's filename stem, safe as one path component.
	ShotName :: Str.{
		from_str : Str -> Try(ShotName, [EmptyName, ReservedName, BadShotChar(U8), TooLong])
		from_str = |name| {
			bytes = name.to_utf8()
			if bytes.is_empty() {
				return Err(EmptyName)
			}
			if bytes.len() > 64 {
				return Err(TooLong)
			}
			for byte in bytes {
				if !((byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '_') {
					return Err(BadShotChar(byte))
				}
			}
			if shot_key(name) == "failure" {
				return Err(ReservedName)
			}
			Ok(ShotName.(name))
		}

		from_quote : Str -> Try(ShotName, [BadQuotedBytes(Str)])
		from_quote = |name| ShotName.from_str(name).map_err(|_| BadQuotedBytes(name))

		to_str : ShotName -> Str
		to_str = |ShotName.(name)| name

		to_inspect : ShotName -> Str
		to_inspect = |ShotName.(name)| "ShotName(${name})"

		is_eq : _
	}

	## Whether to keep a PNG when the spec fails.
	FailureShot : [NoFailureShot, SaveFailureShot]

	## The steps a spec can take.
	Op : [
		Click(Loc),
		Dismiss(Loc),
		Fill(Loc, Str),
		Edit(Loc, Str, [Accept, Cancel]),
		TokenEdit(Loc, [Add, Remove, Move(I64)], Str),
		InsertText(Loc, [Type, Compose, Commit], Str),
		SelectText(Loc, U64, U64),
		Clear(Loc),
		Submit(Loc),
		Toggle(Loc),
		Select(Loc, [Plain, Command, Shift, While]),
		SelectAll,

		## The next steps, this many, follow one another without a wait.
		AtOnce(U64),
		Activate(Loc),
		Disclose(Loc, [Expand, Collapse]),
		Deselect,
		MoveColumn(Str, I64),
		PressColumn(Str),
		Hover(Loc),
		HoverAt(Loc, List(I64)),
		Choose(Loc, Str),
		Press({ key : SpecChord, heard : [Any, Heard(Bool)] }),
		MenuAction(List(Str)),
		ContextMenu(Loc, List(Str)),
		MenuButton(Loc, List(Str)),
		MenuItem(List(Str)),
		ToolbarMenu(Loc, Str),
		Focus(Loc),
		Files(Loc, Paths),
		Drop(Loc, { once : List([File(Str), Promise(Str)]), times : [Count(U64), EachSize] }),
		DeliverPromise(Paths),
		FailPromise(Paths),
		StopDrop(Loc),

		## What macOS asks the app to open.
		OpenUrl(Str),
		OpenFiles(Paths),

		## The notifications that macOS holds, and what the person does with them.
		NotificationsAre([Allowed, Denied]),
		PostedNotification(Notification),

		## With the `id` of a button when it presses one.
		ClickNotification({ tag : Str, button : [Body, Button(Str)] }),
		AnswerNotifications([Allowed, Denied, Later]),
		ExpectNotification(Notification),
		ExpectNoNotification(Str),
		ScratchFile(Str),
		RenameScratch(Str, Str),
		RewriteScratch(Str, Str),
		FailStore(Str, [DiskFull, DiskUnavailable, NoFailure]),
		ExpectStoredFile(Str, Str),
		ExpectNoStoredFile(Str),
		SaveFileAt(Str),
		CancelSaveFile,
		CancelFiles,
		ChooseFolder({ path : Str, times : [Count(U64), EachSize, Odd] }),
		FailSaveFile([DiskFull, AccessDenied, DiskUnavailable]),
		ExpectSavedText(Str, Str),
		ExpectNoSavedFile(Str),
		PrintToPdf([Letter, A4]),
		CancelPrint,
		FailPrint,
		ExpectPrinted(Str, [AnyPages, Pages(I64)]),
		ExpectPage(I64, List(Str)),
		ClipboardBusy,
		CopyFiles(Paths),
		CopyPictures(Paths, Str),
		CopyOtherText(Paths),
		ExpectClipboard(Str),
		ExpectClipboardTypes(List(Str)),
		FailOpen,
		ExpectOpened(List(Str)),
		ExpectShownInFinder(List(Str)),
		CloseQuickLook,
		ExpectQuickLook([Closed, Showing(Str)]),
		Move(I64, I64),
		Leave,
		Sweep(List(I64)),
		Scroll(Loc, I64),
		ScrollTo(Loc),
		DragDivider(Loc, I64),
		Drag(Loc, List(I64)),
		Wheel(Loc, List(I64), [Points, Lines, Flick]),
		Pinch(Loc, List(I64)),
		DragRow(Loc, [Before(Loc), Last, LastOf(Loc)]),
		DragOut(Loc, [Taken, Canceled]),
		Phase(Str),
		Stats,
		Window,
		Screenshot({ name : ShotName, look : [Active, Inactive] }),
		Wait(I64),
		Reload,
		CloseWindow(Loc),
		ActivateWindow(Loc),
		MergeWindows,
		MoveTabToWindow(Loc),
		Quit,
		ExpectExit,
		ExpectWindow(Loc, [Visible, Hidden]),
		Reopen,
		ExpectDump(Tree),
		ExpectMenuBar({ tree : [Record, Expected(List(MenuNode)), Contains(List(MenuNode))], pos : Pos }),
		ExpectTree(Loc, Tree),
		ExpectAccessible(Loc, AccessibleCheck),
		ExpectAccessibility({ tree : [Record, Expected(AccessibilityNode)], pos : Pos }),
		ExpectVisible(Loc),
		ExpectAbsent(Loc),
		ExpectText(Loc, Str),
		ExpectTokenList(Loc, [Tokens, Completions], List(Str)),
		ExpectTextRange(Loc, U64, U64),
		ExpectChecked(Loc, Str),
		ExpectSelected(Loc, Bool),
		ExpectExpanded(Loc, Bool),
		ExpectSort([Unsorted, Sorted(Str, Str)]),
		ExpectSplit(Loc, [Primary(I64), Collapsed(Str)]),
		ExpectDisabled(Loc, Bool),
		ExpectFocused(Loc),
		ExpectTabOrder(List(Loc)),
		ExpectAligned(List(Loc)),
		ExpectWorkers(List({ field : Str, count : I64 })),
		ExpectHandles(List({ field : Str, count : I64 })),
		ExpectAnnouncement(I64, Str, Politeness),
		ExpectAnnouncements(I64),
		StubHttp(Stub),

		## A name of [http_failures].
		FailHttp(Str),
		HttpProgress({ number : I64, direction : Str, bytes : I64, total : Str }),
		RunEffect(I64),
		TickInterval(I64),
		FireTimer(I64),
		AdvanceTime(I64),
		AdvanceWhile({ ms : I64, computing : I64 }),
		HoldAnswers,
		DatabasePages(Str, I64),
		AwaitWork,
		AwaitAnswer(I64),
		AwaitComputing(I64),
		SetMedia(Str, Bool),
		SetRegion(Str),
		ExpectMediaSubscriptions(Str, I64),
		ExpectPendingEffects(I64),
		ExpectWaitingEffects(I64),
		ExpectInterval(I64, I64),
		ExpectRequest(I64, List({ field : Str, value : Str })),
		ExpectEffectState(I64, Str),
		MarkMetrics,
		ExpectWork(List(WorkRule)),
		ExpectGrowth(Growth),
		ExpectMetricDelta(Str, I64),
		ExpectMetricDeltaAtMost(Str, I64, Pos),
		ExpectAllocationsAtMost(Caps),
		ExpectAllocatedBytesAtMost(Caps),
		ExpectNoNewLiveAllocations,
		Frame(I64),
		FrameClock(Str),
		StepSource(Str, I64),
		Repaint,
		WindowSize(I64, I64),
		MoveWindow(I64, I64),
		SetWindowState(Str),
		ScreenSize(I64, I64),
		Renderer(Str),
		RequireMetal,
		RequireSlices,
		BenchSurfaces(I64),
		ExpectProbe(Loc, I64, I64, List(Field)),
		ExpectSurfaces(List(Field)),
		Render(I64),
		Slide(Loc, I64),
		Increment(Loc),
		Decrement(Loc),
		Pick(Loc, Str),
		Picker(Loc, { date : Bool, set : Bool, value : Str }),
		StallAnalysis(Bool),
		ExpectAudioStatus(List(Field)),
		ExpectTone(I64, Str),
		ExpectEq(List(Field)),
		ExpectSnapshot(List(Field)),
		ExpectHistory(List(Field)),
		ExpectSources(List(Field)),
		RequireAvTiming,
		MarkAvTiming,
		ExpectAvOffset(List(Field)),
		ExpectFramePacing(List(Field)),
	]

	## One `:name value` pair an expectation holds, its value as text.
	Field : { field : Str, value : Str }

	## One step, its one-based number in the source, and where it is written.
	Step : { number : U64, pos : Pos, op : Op, text : Str }

	## Which effect kinds the spec runs on the real system.
	## The priority of a spoken announcement.
	Politeness : [Polite, Assertive]

	LiveEffects : [None, All, HttpOnly, TimeOnly, EntropyOnly, TcpOnly, CmdOnly]

	## What the cost of an action may depend on: nothing, or the size the
	## spec runs at. `observatory/queries/growth.sql` judges it. A count in the
	## list may be up to `times` the size at each size, however it grows.
	Growth : [Constant(List({ counter : WorkCounter, most : U64 })), Linear(List({ counter : WorkCounter, most : U64 }))]

	## Paths to give, all of them that many times over. EachSize is the size
	## of the run, which at_size puts in its place.
	Paths : { once : List(Str), times : [Count(U64), EachSize] }

	## The answer that a spec stages for an HTTP request. Its body is text of the spec or
	## the bytes of a file.
	Stub : { url : Str, status : I64, body : [Body(Str), BodyFile({ path : Str, times : [Count(U64), EachSize] })], headers : List((Str, Str)) }

	## A spec runs once, or once at each of three sizes, small to large,
	## with the size in local storage under `key`.
	Sizes : [Once, Each({ key : Str, small : I64, medium : I64, large : I64 })]

	## The setup gives the worker count, virtual time in Unix milliseconds,
	## local and session storage pairs, environment pairs, databases by name and the
	## pages they can grow to, live effects, and offline audio mode.
	Setup : { pool : U64, hold_answers : Bool, time : I64, zone : Str, region : Str, storage : List((Str, Str)), stored : List((Str, Str)), session : List((Str, Str)), env : List((Str, Str)), databases : List((Str, Str)), database_pages : List((Str, I64)), media : List((Str, Bool)), live : LiveEffects, audio_manual : Bool, screen : [DefaultScreen, Screen(I64, I64)], sizes : Sizes, asked : List({ op : Op, pos : Pos }) }

	## A parsed spec, and whether it is a demo, `(demo …)`, rather than a
	## test, `(test …)`.
	Parsed : { name : Str, demo : Bool, setup : Setup, limits : List(Limit), jobs : List(ExpectedJobs), steps : List(Step) }

	## What a spec accepts in its recording until `fix` lands. `place` is a
	## turn, such as `event 4`, the kind of turn that filled an input wait, such
	## as `event`, or a growth step, such as `growth 2`. `measure` is what it
	## accepts there, and `most` the largest multiple of a time's target, or
	## the steepest growth of a count.
	Limit : { place : Str, measure : Str, most : Dec, most_pos : Pos, fix : Str, pos : Pos }

	## How many worker jobs of the recording end in another way than well.
	ExpectedJobs : { outcome : Str, count : I64 }

	## Turns by their kind in a recording.
	limit_places : List(Str)
	limit_places = ["mount", "event", "handles", "effect-answer", "opportunity", "private"]

	## What findings.sql measures of a turn. An input wait belongs to no one
	## turn, so its limit names a kind and no number.
	limit_measures : List(Str)
	limit_measures = ["engine-and-roc", "whole-turn", "mount-or-window", "main-thread"]

	## The counts that growth.sql judges.
	growth_measures : List(Str)
	growth_measures = known_counters.map(|{ name, .. }| name).concat(["allocations", "allocated-bytes", "payload-bytes", "job-allocations", "job-allocated-bytes"])

	job_outcomes : List(Str)
	job_outcomes = ["lost-crash", "lost-memory", "failed", "timeout", "cancelled"]

	## A notification that is shown, or one that waits for a second of a day.
	Notification : { tag : Str, title : Str, body : Str, state : [Shown, Waiting({ year : I64, month : I64, day : I64, second : I64 })] }

	## The scheme of a URL, in lower case.
	scheme : Str -> Try(Str, [NoScheme])
	scheme = |text| match text.split_on(":") {
		[name, _, ..] if !name.is_empty() => Ok(name.with_ascii_lowercased())
		_ => Err(NoScheme)
	}

	## What macOS asks of the app or holds for it, in the setup, and what it asks in the steps.
	asked : Parsed -> List({ op : Op, pos : Pos })
	asked = |{ setup, steps, .. }| setup.asked.concat(
		steps.keep_oks(
			|{ op, pos, .. }| match op {
				OpenUrl(_) | OpenFiles(_) => Ok({ op, pos })
				_ => Err(NotAsked)
			},
		),
	)

	## Parse a spec file's text.
	parse : Str -> Try(Parsed, Problem)
	parse = |text| {
		root = read_one(text, 0)?
		no_capture_comment(text)?
		bytes = text.to_utf8()
		(items, pos) = match root {
			List(xs, { pos: root_pos, .. }) => (xs, root_pos)
			other => return Err({ pos: pos_of(other), message: "a spec is one (test \"name\" (steps …)) form" })
		}
		(demo, rest) = match items {
			[Sym("test", _), .. as after] => (Bool.False, after)
			[Sym("demo", _), .. as after] => (Bool.True, after)
			_ => return Err({ pos, message: "a spec starts with test: (test \"name\" (steps …)), or a demo with demo: (demo \"name\" (steps …))" })
		}
		kind = if (demo) "demo" else "test"
		match rest {
			[Text(name, _), .. as sections] => {
				var $setup = { pool: 0, hold_answers: Bool.False, time: 0, zone: "", region: "", storage: [], stored: [], session: [], env: [], databases: [], database_pages: [], media: [], live: None, audio_manual: Bool.False, screen: DefaultScreen, sizes: Once, asked: [] }
				var $steps = []
				var $limits = []
				var $jobs = []
				var $saw_setup = Bool.False
				var $saw_steps = Bool.False
				for section in sections {
					match section {
						List([Sym("setup", spos), .. as forms], _) => {
							if $saw_setup or $saw_steps {
								return Err({ pos: spos, message: "setup comes once, before steps" })
							}
							$saw_setup = Bool.True
							for form in forms {
								$setup = setup_form($setup, form)?
							}
						}
						List([Sym("limits", spos), .. as forms], _) => {
							if demo or $saw_steps or !$limits.is_empty() {
								return Err({ pos: spos, message: "limits comes once in a test, before steps" })
							}
							if forms.is_empty() {
								return Err({ pos: spos, message: "limits holds at least one limit, such as ${limit_example}" })
							}
							for form in forms {
								for limit in limit_form(form)? {
									if $limits.any(|known| known.place == limit.place and known.measure == limit.measure) {
										return Err({ pos: limit.pos, message: "${limit.place} already has a limit for ${limit.measure}" })
									}
									$limits = $limits.append(limit)
								}
							}
						}
						List([Sym("expect-jobs", spos), .. as forms], _) => {
							if demo or $saw_steps or !$jobs.is_empty() {
								return Err({ pos: spos, message: "expect-jobs comes once in a test, before steps" })
							}
							$jobs = expected_jobs(forms, spos)?
						}
						List([Sym("steps", spos), .. as forms], _) => {
							if $saw_steps {
								return Err({ pos: spos, message: "steps comes once" })
							}
							if forms.is_empty() {
								return Err({ pos: spos, message: "steps holds at least one step" })
							}
							$saw_steps = Bool.True
							var $shots = Set.empty()
							units = each_step(forms)?
							for form in units {
								step = step_form(form, $steps.len() + 1, bytes)?
								match step.op {
									ExpectExit if step.number != units.len() => return Err({ pos: step.pos, message: "(expect-exit) must be the final step" })
									Screenshot(_) if demo => return Err({ pos: step.pos, message: "a screenshot step belongs in a test spec" })
									Screenshot(shot) => {
										name_to_save = ShotName.to_str(shot.name)
										key = shot_key(name_to_save)
										if $shots.contains(key) {
											return Err({ pos: step.pos, message: "duplicate screenshot name ${Str.inspect(name_to_save)}" })
										}
										$shots = $shots.insert(key)
									}
									_ => {}
								}
								$steps = $steps.append(step)
							}
						}
						other => return Err({ pos: pos_of(other), message: "expected a (setup …), (limits …), (expect-jobs …) or (steps …) section" })
					}
				}
				if !$saw_steps {
					return Err({ pos, message: "the ${kind} has no (steps …) section" })
				}
				# Jobs that the mount starts may answer before any step runs.
				first_wait = $steps.find_first(|step| acts(step.op) or awaits(step.op)).map_ok(|step| step.number) ?? U64.highest
				match $steps.find_first(|step| step.op == HoldAnswers) {
					Ok(step) if step.number < first_wait => return Err({ pos: step.pos, message: "(hold-answers) before the first action or (await-work) comes too late for jobs that start with the app, so write it in the setup" })
					_ => {}
				}
				match $limits.find_first(|limit| limit.place.starts_with("growth ")) {
					Ok(limit) if $setup.sizes == Once => return Err({ pos: limit.pos, message: "a limit on growth holds between three sizes, so the setup needs (sizes \"key\" SMALL MEDIUM LARGE)" })
					_ => {}
				}
				for_each = most_for_each($steps)
				match $limits.find_first(|limit| for_each.any(|{ place, counter, .. }| place == limit.place and work_counter_name(counter) == limit.measure)) {
					Ok(limit) => return Err({ pos: limit.pos, message: "${limit.measure} has a limit of its own in ${limit.place}, so its growth is not judged there and takes no limit" })
					_ => {}
				}
				match $steps.find_first(gives_each_size) {
					Ok(step) if (
						match $setup.sizes {
							Each({ large, .. }) => large > most_times_of(step.op)
							Once => Bool.True
						}
					) => return Err({ pos: step.pos, message: ":times size gives as many as the run's size, so the setup needs (sizes \"key\" SMALL MEDIUM LARGE), with at most ${most_times_of(step.op).to_str()}" })
					_ => {}
				}
				grows = $steps.find_first(
					|step| match step.op {
						ExpectGrowth(_) => Bool.True
						_ => Bool.False
					},
				)
				match grows {
					Ok(step) if $setup.sizes == Once => return Err({ pos: step.pos, message: "(expect-growth …) compares three sizes, so the setup needs (sizes \"key\" SMALL MEDIUM LARGE)" })
					Err(_) if $setup.sizes != Once => return Err({ pos, message: "(sizes …) runs the spec at three sizes to compare them, so it needs an (expect-growth …) step" })
					_ => {}
				}
				Ok({ name, demo, setup: $setup, limits: $limits, jobs: $jobs, steps: $steps })
			}
			[other, ..] => Err({ pos: pos_of(other), message: "the ${kind}'s name is a string" })
			[] => Err({ pos, message: "the ${kind} has no name: (${kind} \"name\" (steps …))" })
		}
	}

	## The spec as it runs at one of its sizes. Its limits hold only at the
	## largest, so the same turn at a smaller size is still judged.
	at_size : Parsed, I64 -> Parsed
	at_size = |parsed, size|
		match parsed.setup.sizes {
			Once => parsed
			Each({ key, large, .. }) => {
				setup = parsed.setup
				limits = if (size == large) parsed.limits else []
				{ ..parsed, limits, steps: parsed.steps.map(|step| { ..step, op: op_at_size(step.op, size) }), setup: { ..setup, storage: setup.storage.append((key, size.to_str())) } }
			}
		}

	## Keep each action and the observations suitable for byte-for-byte
	## replay. Measurements tied to a build or a timing bound are omitted.
	## Kept steps retain their numbers so the same observations can be judged.
	## Reject specs that may skip or produce machine-dependent diagnostics.
	portable : Parsed -> Try(Parsed, [Unportable(Str)])
	portable = |parsed| {
		if parsed.setup.live != None {
			return Err(Unportable("(live-effects) uses the real system"))
		}
		var $steps = List.with_capacity(parsed.steps.len())
		for step in parsed.steps {
			match step.op {
				Renderer("metal") | RequireMetal => return Err(Unportable("the spec requires Metal"))
				RequireSlices => return Err(Unportable("the spec requires jobs that give way after a slice"))
				Renderer("auto") => return Err(Unportable("the spec chooses a renderer based on the Mac"))
				FrameClock("display") => return Err(Unportable("the spec uses the display clock"))
				RequireAvTiming => return Err(Unportable("the spec requires ROC_AV_TIMING=1"))
				Phase(_) | Stats => return Err(Unportable("the spec requires ROC_BENCH=1"))
				Sweep(_) | Window | BenchSurfaces(_) => return Err(Unportable("the spec prints machine-dependent diagnostics"))
				MarkMetrics | ExpectWork(_) | ExpectGrowth(_) | ExpectMetricDelta(_, _) | ExpectMetricDeltaAtMost(_, _, _) | ExpectAllocationsAtMost(_) | ExpectAllocatedBytesAtMost(_) | ExpectNoNewLiveAllocations => {}
				MarkAvTiming | ExpectAvOffset(_) | ExpectFramePacing(_) | Screenshot(_) => {}
				ExpectProbe(_, _, _, fields) if fields.any(|field| field.field == "tolerance" and (I64.from_str(field.value) ?? 0) > 0) => {}
				_ => {
					$steps = $steps.append(step)
				}
			}
		}
		Ok({ ..parsed, steps: $steps })
	}

	## The line protocol the host reads from standard input: a version line, the
	## setup, then one line per step, `k<TAB>verb<TAB>field…` with `k` the
	## step's number from the source, starting at 1. A field escapes `\`,
	## tab and line break.
	lower : Parsed -> Str
	lower = |parsed| Spec.lower_with(parsed, { out: "", failure_shot: NoFailureShot, metrics: Bool.False, recording: NoRecording })

	## Record content frames from a demo using an absolute output directory.
	lower_recording : Parsed, Str, Str, U32 -> Str
	lower_recording = |parsed, out, format, width|
		Spec.lower_with(parsed, { out, failure_shot: NoFailureShot, metrics: Bool.False, recording: Recording({ format, width }) })

	## Write runner setup and append a final metrics step when measuring.
	lower_with : Parsed, LowerOptions -> Str
	lower_with = |parsed, options| Spec.lower_options(parsed, options, NoCapture)

	## The input with what `macos.json` says (`Meta.launch_info`), which the host
	## compares with the app's grants, as it does in a bundle.
	with_info : Str, Str -> Str
	with_info = |input, info| input.replace_first("\n", "\n0\tinfo-plist\t${info}\n")

	## The host accepts this many UTF-8 bytes on spec standard input.
	input_limit : U64
	input_limit = 1_048_576

	## Keep as much source information as the host's input limit allows.
	lower_observed : Parsed, { out : Str, failure_shot : FailureShot, metrics : Bool, file : Str, digest : Str } -> Str
	lower_observed = |parsed, { out, failure_shot, metrics, file, digest }| {
		options = { out, failure_shot, metrics, recording: NoRecording }
		for detail in [FullSource, Positions, Identity] {
			input = Spec.lower_options(parsed, options, Capture({ file, detail, digest }))
			if input.count_utf8_bytes() <= Spec.input_limit {
				return input
			}
		}
		Spec.lower_options(parsed, options, Capture({ file, detail: Measurements, digest }))
	}

	LowerOptions : { out : Str, failure_shot : FailureShot, metrics : Bool, recording : [NoRecording, Recording({ format : Str, width : U32 })] }
	WorkDetail : [FullSource, Positions, Identity, Measurements]

	lower_options : Parsed, LowerOptions, [NoCapture, Capture({ file : Str, detail : WorkDetail, digest : Str })] -> Str
	lower_options = |{ name, setup, limits, jobs, steps, .. }, { out, failure_shot, metrics, recording }, capture| {
		live = match setup.live {
			None => []
			All => ["0\tlive"]
			HttpOnly => ["0\tlive\thttp"]
			TimeOnly => ["0\tlive\ttime"]
			EntropyOnly => ["0\tlive\tentropy"]
			TcpOnly => ["0\tlive\ttcp"]
			CmdOnly => ["0\tlive\tcmd"]
		}
		record = match recording {
			NoRecording => []
			Recording({ format, width }) => ["0\trecord\t${escape(format)}\t${width.to_str()}"]
		}
		head = ["roc-spec 1"]
			.concat(if (out.is_empty()) [] else ["0\tout\t${escape(out)}"])
			.concat(record)
			.concat(if (failure_shot == SaveFailureShot) ["0\tfailure-shot"] else [])
			.append("0\ttime\t${setup.time.to_str()}")
			.concat(if (setup.zone.is_empty()) [] else ["0\ttime-zone\t${escape(setup.zone)}"])
			.concat(if (setup.region.is_empty()) [] else ["0\tregion\t${escape(setup.region)}"])
			.concat(
				match setup.screen {
					DefaultScreen => []
					Screen(w, h) => ["0\tscreen-size\t${w.to_str()}\t${h.to_str()}"]
				},
			)
			.concat(if (setup.pool > 0) ["0\tpool\t${setup.pool.to_str()}"] else [])
			.concat(if (setup.hold_answers) ["0\thold-answers"] else [])
			.concat(setup.storage.map(|(key, value)| "0\tlocal-storage\t${escape(key)}\t${escape(value)}"))
			.concat(setup.stored.map(|(key, path)| "0\tstored-file\t${escape(key)}\t${escape(path)}"))
			.concat(setup.session.map(|(key, value)| "0\tsession-storage\t${escape(key)}\t${escape(value)}"))
			.concat(setup.databases.map(|(database, path)| "0\tdatabase\t${database}\t${escape(path)}"))
			.concat(setup.database_pages.map(|(database, pages)| "0\tdatabase-pages\t${database}\t${pages.to_str()}"))
			.concat(setup.media.map(|(query, matches)| "0\tinitial-media\t${escape(query)}\t${if (matches) "true" else "false"}"))
			.concat(setup.env.map(|(key, value)| "0\tenv\t${escape(key)}\t${escape(value)}"))
			.concat(live)
			.concat(if (setup.audio_manual) ["0\taudio-clock\tmanual"] else [])
			.concat(setup.asked.map(|{ op, .. }| Str.join_with(["0"].concat(lowered(op).map(escape)), "\t")))
		source = match capture {
			Capture({ file, detail, .. }) if detail != Measurements and steps.any(|step| is_work_expectation(step.op)) =>
				["0\tspec-source\t${escape(bounded_source(file, 16_384))}\t${escape(bounded_source(name, 128))}"]
			_ => []
		}
		# The recording keeps what the spec accepts, so it can be judged alone.
		accepted = match capture {
			NoCapture => []
			Capture({ digest, .. }) =>
				(if (digest.is_empty()) [] else ["0\tspec-digest\t${digest}"])
					.concat(limits.map(|limit| "0\tlimit\t${limit.place}\t${limit.measure}\t${limit.most.to_str()}\t${escape(limit.fix)}"))
					.concat(most_for_each(steps).map(|{ place, counter, most }| "0\tmost-for-each\t${place}\t${work_counter_name(counter)}\t${most.to_str()}"))
					.concat(jobs.map(|{ outcome, count }| "0\texpect-jobs\t${outcome}\t${count.to_str()}"))
		}
		var $lines = head.concat(source).concat(accepted)
		var $acting = mount_source
		var $sent_source = Bool.False
		for step in steps {
			fields = match (capture, is_work_expectation(step.op)) {
				(Capture({ detail: FullSource, .. }), Bool.True) => {
					expectation_text = bounded_source(step.text, 16_384)
					if $sent_source {
						["metrics", expectation_text]
					} else {
						$sent_source = Bool.True
						["metrics", $acting.pos.line.to_str(), $acting.pos.column.to_str(), bounded_source($acting.text, 16_384), expectation_text]
					}
				}
				(Capture({ detail: Positions, .. }), Bool.True) if !$sent_source => {
					$sent_source = Bool.True
					["work", $acting.pos.line.to_str(), $acting.pos.column.to_str()]
				}
				(Capture(_), Bool.True) => ["work"]
				_ => lowered(step.op)
			}
			$lines = $lines.append(Str.join_with([step.number.to_str()].concat(fields.map(escape)), "\t"))
			if acts(step.op) {
				$acting = { text: step.text, pos: step.pos }
				$sent_source = Bool.False
			}
		}
		if metrics {
			$lines = $lines.append("${next_step_number(steps).to_str()}\tmetrics")
		}
		Str.join_with($lines, "\n").concat("\n")
	}

	Frame : { file : Str, ms : U64 }
	FrameError : [EmptyFrames, BadFrame(U64), InvalidDuration(U64), DurationOverflow]

	## Accept sequential frame names and positive, decimal millisecond durations.
	parse_frames_txt : Str -> Try(List(Frame), FrameError)
	parse_frames_txt = |text| {
		var $frames = []
		for line in text.drop_suffix("\n").split_on("\n") {
			index = $frames.len() + 1
			match line.split_on("\t") {
				[name, duration] if index <= 1200 and name == frame_name(index) => {
					if !decimal(duration) {
						return Err(InvalidDuration(index))
					}
					ms = U64.from_str(duration) ? |_| InvalidDuration(index)
					if ms == 0 {
						return Err(InvalidDuration(index))
					}
					$frames = $frames.append({ file: name, ms })
				}
				_ => return Err(if (text.is_empty()) EmptyFrames else BadFrame(index))
			}
		}
		_ = Spec.summarize_frames($frames)?
		Ok($frames)
	}

	summarize_frames : List(Frame) -> Try({ count : U64, duration : U64 }, FrameError)
	summarize_frames = |frames| {
		if frames.is_empty() {
			return Err(EmptyFrames)
		}
		var $duration = 0
		var $index = 1
		for frame in frames {
			if frame.ms == 0 {
				return Err(InvalidDuration($index))
			}
			if frame.ms > 18446744073709551615.U64 - $duration {
				return Err(DurationOverflow)
			}
			$duration = $duration + frame.ms
			$index = $index + 1
		}
		Ok({ count: frames.len(), duration: $duration })
	}

	## The backing-pixel dimensions reported after a shot is saved.
	shot_dimensions : List(Str) -> Try({ width : U32, height : U32 }, [BadScreenshot])
	shot_dimensions = |lines|
		match lines {
			[line] =>
				match line.split_on(" ") {
					["screenshot", w, h] => {
						width = U32.from_str(w) ? |_| BadScreenshot
						height = U32.from_str(h) ? |_| BadScreenshot
						if width > 0 and height > 0 {
							Ok({ width, height })
						} else {
							Err(BadScreenshot)
						}
					}
					_ => Err(BadScreenshot)
				}
			_ => Err(BadScreenshot)
		}

	## What the host printed, read back: the observation of each step that
	## made one, the step that failed and why, and whether it finished.
	## `LostDrag` is a `window-size` whose drag macOS lost, which says nothing
	## of the app.
	Run : { observed : List({ step : U64, lines : List(Str) }), failed : Try({ step : U64, cause : [Refused, LostDrag], message : Str, lines : List(Str) }, [None]), skipped : Try({ step : U64, why : Str }, [None]), late : List(Str), done : Bool }

	## Read the host's standard output: `@k obs` or `@k fail MESSAGE`
	## starts a record, `@k lost-drag MESSAGE` is a failure that macOS caused,
	## each `|LINE` adds a line to a record, `@k skip WHY` says the
	## run ended at step `k` without judging the rest (`require-metal` on a
	## Mac without a Metal device), `@late` starts what requests did after the
	## last measurement, and `@done` says every step ran. Anything
	## else is the app's own output, and ignored.
	read_run : Str -> Run
	read_run = |printed| {
		var $observed = []
		var $failed = Err(None)
		var $skipped = Err(None)
		var $late = []
		var $done = Bool.False
		var $current = Err(None)
		for line in printed.split_on("\n") {
			if line == "@done" {
				$done = Bool.True
			} else if line.starts_with("@") {
				$observed = close($observed, $current)
				$current = Err(None)
				words = line.drop_prefix("@").split_on(" ")
				match words {
					["late"] => {
						$current = Err(Late)
					}
					[k, "obs"] =>
						match U64.from_str(k) {
							Ok(step) => {
								$current = Ok({ step, lines: [] })
							}
							Err(_) => {}
						}
					[k, "skip", .. as rest] =>
						match U64.from_str(k) {
							Ok(step) => {
								$skipped = Ok({ step, why: Str.join_with(rest, " ") })
							}
							Err(_) => {}
						}
					[k, verb, .. as rest] if verb == "fail" or verb == "lost-drag" =>
						match U64.from_str(k) {
							Ok(step) => {
								$failed = Ok({ step, cause: if (verb == "fail") Refused else LostDrag, message: Str.join_with(rest, " "), lines: [] })
								$current = Err(Failure)
							}
							Err(_) => {}
						}
					_ => {}
				}
			} else if line.starts_with("|") {
				body = line.drop_prefix("|")
				match $current {
					Ok(open) => {
						$current = Ok({ ..open, lines: open.lines.append(body) })
					}
					Err(Late) => {
						$late = $late.append(body)
					}
					Err(Failure) =>
						match $failed {
							Ok(f) => {
								$failed = Ok({ ..f, lines: f.lines.append(body) })
							}
							Err(_) => {}
						}
					Err(_) => {}
				}
			}
		}
		{ observed: close($observed, $current), failed: $failed, skipped: $skipped, late: $late, done: $done }
	}

	## Whether all that failed a run is a `window-size` whose drag macOS lost.
	## `problems` are what `judge` found in the run.
	lost_drag : Parsed, Run, List(Problem) -> Bool
	lost_drag = |{ steps, .. }, run, problems|
		match run.failed {
			Ok({ step, cause: LostDrag, .. }) => problems.len() == 1 and steps.any(
				|own| match own.op {
					WindowSize(_, _) => own.number == step
					_ => Bool.False
				},
			)
			_ => Bool.False
		}

	## An allocation bound and where it is written.
	Cap : [NoCap, AtMost(I64, Pos)]

	## A dev build allocates more than the one that ships, so each profile
	## is held only to a bound that was measured in it.
	Caps : { speed : Cap, dev : Cap }

	## Which allocation bounds are judged. The rest are only measured.
	Bounds : [Judged, Reported(BuildProfile.Profile)]

	## The shipping profile's bounds have no name of their own in a spec. A dev
	## build is held to the ones marked `:dev`.
	bounds : BuildProfile.Profile -> Bounds
	bounds = |profile| if (profile == Speed) Judged else Reported(profile)

	## Mismatches and measured bounds, each located at its step.
	Judgment : { problems : List(Problem), reported : List(Problem), held : List(Held) }

	## An allocation bound that a run kept: where its number is written, and
	## what the run counted.
	Held : { pos : Pos, name : Str, most : I64, count : I64 }

	## The bounds that every one of these runs of a spec kept, each with the
	## highest count. A run that stopped or was skipped says nothing of a bound.
	highest : List(List(Held)) -> List(Held)
	highest = |runs|
		(runs.first() ?? []).keep_oks(
			|bound| {
				counts = runs.keep_oks(|run| run.find_first(|other| other.pos == bound.pos).map_ok(|other| other.count))
				if (counts.len() == runs.len()) Ok({ ..bound, count: counts.max() ?? bound.count }) else Err(NotKept)
			},
		)

	## The bounds that are out of date: those of more than twice the highest that
	## these runs of a spec counted.
	loose : List(List(Held)) -> List(Held)
	loose = |runs| Spec.highest(runs).keep_if(|{ most, count, .. }| Spec.is_loose(most, count))

	## A bound catches a regression, so it need not follow each count down.
	is_loose : I64, I64 -> Bool
	is_loose = |most, count| most - count > count

	## Write numbers of a spec anew, each where its position says.
	rewrite : Str, List({ pos : Pos, to : Str }) -> Str
	rewrite = |source, numbers| {
		bytes = source.to_utf8()
		edits = numbers.map(
			|{ pos, to }| {
				start = offset_of(bytes, pos)
				{ start, end: number_end(bytes, start), text: to }
			},
		)
		apply_edits(bytes, edits.sort_with(|a, b| if (a.start < b.start) Before else if (a.start > b.start) After else Same))
	}

	## Write the ceilings of a spec's limits anew.
	rewrite_limits : Str, List({ place : Str, measure : Str, to : Str }) -> Str
	rewrite_limits = |source, ceilings| {
		limits = Spec.parse(source).map_ok(|parsed| parsed.limits) ?? []
		Spec.rewrite(source, ceilings.keep_oks(|new| limits.find_first(|limit| limit.place == new.place and limit.measure == new.measure).map_ok(|limit| { pos: limit.most_pos, to: new.to })))
	}

	## Compare the run with the spec and report heap measurements when requested.
	judge : Parsed, Run, Bounds -> Judgment
	judge = |{ steps, .. }, run, bounds_mode| {
		# A run may name steps out of order or more than once. Keep the first
		# observation for each in-range step, as a sequential search would.
		var $by_step = List.repeat(Err(Missing), next_step_number(steps))
		for { step, lines } in run.observed {
			if step > 0 and $by_step.get(step) == Ok(Err(Missing)) {
				$by_step = $by_step.set(step, Ok(lines)) ?? crash "Spec.judge: step ${step.to_str()}"
			}
		}
		var $result = { problems: [], reported: [], held: [] }
		var $mark = Err(NoMark)
		var $acting = mount_source
		# The work bounds that share the last measurement, and what it saw.
		var $bounds = []
		var $last = { lines: [], step: "" }
		var $measuring = Bool.False
		for step in steps {
			match run.failed {
				Ok(f) if f.step == step.number => return { ..$result, problems: $result.problems.append({ pos: step.pos, message: failure_message(f.message, f.lines) }) }
				_ => {}
			}
			match run.skipped {
				# The rest is not judged: this Mac cannot run it.
				Ok(at) if at.step == step.number => return $result
				_ => {}
			}
			seen = $by_step.get(step.number) ?? Err(Missing)
			if acts(step.op) {
				$acting = { text: step.text, pos: step.pos }
			}
			if acts(step.op) or awaits(step.op) {
				$measuring = Bool.False
			}
			if is_work_expectation(step.op) {
				$bounds = if ($measuring) $bounds.append(step) else [step]
				$last = { lines: seen ?? [], step: $acting.text }
				$measuring = Bool.True
			}
			if step.op == MarkMetrics {
				$mark = seen.map_ok(counters_of).map_err(|_| NoMark)
			}
			match bound_of(step.op, bounds_mode) {
				Ok({ name, cap: AtMost(most, pos), .. }) => {
					kept = match seen {
						Ok(lines) => metric_delta(name, lines, $mark, |d| d <= most, "at most ${most.to_str()}")
						Err(Missing) => expectation(step.op, seen, $mark)
					}
					match kept {
						Ok({}) => {
							(count, _) = change(name, counters_of(seen ?? []), $mark)
							$result = { ..$result, held: $result.held.append({ pos, name, most, count }) }
						}
						Err(message) => {
							$result = { ..$result, problems: $result.problems.append({ pos: step.pos, message }) }
						}
					}
				}
				Ok({ name, cap: NoCap, other }) => {
					bound = match other {
						AtMost(most, _) => "bound ${most.to_str()} not judged"
						NoCap => "no bound"
					}
					measured = match seen {
						Ok(lines) => {
							(delta, since) = change(name, counters_of(lines), $mark)
							"${name} changed by ${delta.to_str()} ${since}"
						}
						Err(Missing) => "the host printed no observation for ${name}"
					}
					$result = { ..$result, reported: $result.reported.append({ pos: step.pos, message: "${measured} (${bound})" }) }
				}
				Err(NotABound) =>
					match (step.op, seen) {
						(ExpectWork(rules), Ok(lines)) => {
							problems = if lines.contains("native-work") {
								Spec.judge_work({ rules, observed: step_work(lines), step: one_line($acting.text), pos: step.pos })
							} else {
								[{ pos: step.pos, message: "the host did not report native work for this step" }]
							}
							$result = { ..$result, problems: $result.problems.concat(problems) }
						}
						_ =>
							match expectation(step.op, seen, $mark) {
								Ok({}) => {}
								Err(message) => {
									$result = { ..$result, problems: $result.problems.append({ pos: step.pos, message }) }
								}
							}
					}
			}
		}
		$result = { ..$result, problems: $result.problems.concat(judge_late({ bounds: $bounds, observed: step_work($last.lines), step: one_line($last.step) }, step_work(run.late), $result.problems)) }
		if !run.done and run.failed.is_err() {
			last = steps.last().map_ok(|s| s.pos) ?? { line: 1, column: 1 }
			{ ..$result, problems: $result.problems.append({ pos: last, message: "the app stopped before every step had run" }) }
		} else {
			$result
		}
	}

	## The spec's source with each window, accessibility and menu tree that the
	## run does not match, and each `_`, replaced by the one it showed, when it
	## fits the spec, laid out a node a line from its column. In a menu tree only
	## the entries that differ are replaced. It also replaces each allocation
	## bound (`expect-allocations-at-most`, `expect-allocated-bytes-at-most`,
	## and `expect-metric-delta-at-most` of `allocations`, `reallocations` or
	## `allocated_bytes`) of the build's profile lowered when the run saw less. A
	## bound is never raised: a run that saw more fails. Nothing else changes.
	update : Str, Parsed, Run, Bounds -> Str
	update = |source, { steps, .. }, run, bounds_mode| {
		bytes = source.to_utf8()
		var $edits = []
		var $mark = Err(NoMark)
		for step in steps {
			seen = observation(run, step.number)
			if step.op == MarkMetrics {
				$mark = seen.map_ok(counters_of).map_err(|_| NoMark)
			}
			match (step.op, seen) {
				(ExpectDump(tree), Ok(lines)) if tree.text == "_" or dump_matches(tree.text, lines).is_err() => {
					dump = dump_literal(lines, tree.pos.column - 1).to_utf8()
					# The test or demo, steps section and expect-dump enclose the replacement.
					match read_form(dump, 3) {
						Ok({ expr: List([Sym("window", _), ..], _), start: from, end: to })
						| Ok({ expr: Sym("_", _), start: from, end: to }) => {
							start = offset_of(bytes, tree.pos)
							text = Str.from_utf8_lossy(dump.sublist({ start: from, len: to - from }))
							$edits = $edits.append({ start, end: form_end(bytes, start), text })
						}
						_ => {}
					}
				}
				(ExpectMenuBar({ pos, tree: Expected(_) }), Ok(lines)) => {
					$edits = $edits.concat(menu_edits(bytes, pos, lines))
				}
				(ExpectMenuBar({ pos, tree: Record }), Ok(lines)) => {
					dump = dump_literal(lines, pos.column - 1).to_utf8()
					match read_form(dump, 3) {
						Ok({ expr, start: from, end: to }) if Spec.parse_menu_bar(expr).is_ok() => {
							start = offset_of(bytes, pos)
							text = Str.from_utf8_lossy(dump.sublist({ start: from, len: to - from }))
							$edits = $edits.append({ start, end: form_end(bytes, start), text })
						}
						_ => {}
					}
				}
				(ExpectAccessibility({ pos, tree }), Ok(lines)) if !accessibility_current(tree, lines) => {
					dump = dump_literal(lines, pos.column - 1).to_utf8()
					match read_form_bounded(dump, 3, max_accessibility_depth + 3) {
						Ok({ expr, start: from, end: to }) if accessibility_expected(expr).is_ok() =>
							match expr {
								List(_, _) => {
									start = offset_of(bytes, pos)
									text = Str.from_utf8_lossy(dump.sublist({ start: from, len: to - from }))
									$edits = $edits.append({ start, end: form_end(bytes, start), text })
								}
								_ => {}
							}
						_ => {}
					}
				}
				(op, Ok(lines)) =>
					match bound_of(op, bounds_mode) {
						Ok({ name, cap: AtMost(most, pos), .. }) => {
							(seen_value, _) = change(name, counters_of(lines), $mark)
							if seen_value >= 0 and Spec.is_loose(most, seen_value) {
								start = offset_of(bytes, pos)
								$edits = $edits.append({ start, end: number_end(bytes, start), text: seen_value.to_str() })
							}
						}
						_ => {}
					}
				_ => {}
			}
		}
		apply_edits(bytes, $edits)
	}

	## The lowered steps with one more, a `metrics` observation after the
	## last, for `measure`.
	lower_measured : Parsed -> Str
	lower_measured = |parsed| Spec.lower_with(parsed, { out: "", failure_shot: NoFailureShot, metrics: Bool.True, recording: NoRecording })

	## Measurements for `roc run macos test --metrics`: native counters per
	## work expectation, engine and heap changes since the mark for each metric
	## expectation, and engine and heap totals since mount at the end.
	measure : Parsed, Run -> List({ pos : Pos, text : Str })
	measure = |{ steps, .. }, run| {
		var $out = []
		var $mark = Err(NoMark)
		shown = |lines, mark| {
			now = counters_of(lines)
			names = Spec.heap_metrics.concat(Spec.metric_names.map(|m| m.name))
			parts = names.keep_oks(
				|name| {
					(d, _) = change(name, now, mark)
					if (d != 0 or Spec.heap_metrics.contains(name)) Ok("${name} ${d.to_str()}") else Err(Zero)
				},
			)
			Str.join_with(parts, ", ")
		}
		for step in steps {
			seen = observation(run, step.number)
			match seen {
				Ok(lines) if step.op == MarkMetrics => {
					$mark = Ok(counters_of(lines))
				}
				Ok(lines) if is_work_expectation(step.op) => {
					moved = step_work(lines).map(|{ counter, count }| "${work_counter_name(counter)} ${count.to_str()}")
					text = if !lines.contains("native-work") {
						"native work unavailable"
					} else if moved.is_empty() {
						"native work: none"
					} else {
						"native work: ${Str.join_with(moved, ", ")}"
					}
					$out = $out.append({ pos: step.pos, text })
				}
				Ok(lines) if observes(step.op) and (bound_of(step.op, Judged).is_ok() or is_metric(step.op)) => {
					$out = $out.append({ pos: step.pos, text: shown(lines, $mark) })
				}
				_ => {}
			}
		}
		last = steps.last().map_ok(|s| s.pos) ?? { line: 1, column: 1 }
		match observation(run, next_step_number(steps)) {
			Ok(lines) => $out.append({ pos: last, text: "since the window mounted: ${shown(lines, Err(NoMark))}" })
			Err(_) => $out
		}
	}

	## How a step is written back, for messages: `(button "+")`.
	show_loc : Loc -> Str
	show_loc = |target| {
		if target.is_empty() {
			return "nothing"
		}
		# Balanced within forms can flatten into many more parts than they nest.
		outer_count = target.len() - 1
		outer = target.take_first(outer_count).map(|part| "(within ${show_part(part)} ")
		inner = target.last().map_ok(show_part) ?? "nothing"
		Str.join_with(outer, "").concat(inner).concat(Str.repeat(")", outer_count))
	}

	## The worker-pool fields `expect-workers` may name.
	worker_fields : List(Str)
	worker_fields = ["limit", "live", "running", "waiting", "queued", "started", "answered", "lost", "stopped", "timed-out", "dropped", "prepared", "preempted", "peak-mib-at-most"]

	## The kinds of handle `expect-handles` may name.
	handle_kinds : List(Str)
	handle_kinds = ["file", "folder", "connection", "process", "database", "rows", "listing", "kept", "place"]

	## The step names, for an unknown step's message.
	step_names : List(Str)
	step_names = ["click", "context-menu", "menu-button", "menu-item", "toolbar-menu", "at-once", "dismiss", "fill", "edit", "add-token", "remove-token", "move-token", "type", "select-text", "compose", "commit", "clear", "submit", "toggle", "select", "select-all", "activate", "expand", "collapse", "deselect", "move-column", "press-column", "hover", "choose", "focus", "press", "menu", "files", "cancel-files", "folder", "drop", "deliver-promise", "fail-promise", "stop-drop", "open-url", "open-files", "answer-notifications", "notifications", "click-notification", "expect-notification", "expect-waiting-notification", "expect-no-notification", "scratch-file", "rename-scratch", "rewrite-scratch", "fail-store", "move", "leave", "sweep", "scroll", "scroll-to", "drag", "wheel", "pinch", "drag-divider", "drag-row", "drag-out", "phase", "stats", "window", "screenshot", "wait", "reload", "close-window", "activate-window", "reopen", "expect-window", "merge-windows", "move-tab-to-window", "quit", "expect-exit", "expect-dump", "expect-menu-bar", "expect-tree", "expect-accessible", "expect-accessibility", "expect-visible", "expect-absent", "expect-text", "expect-tokens", "expect-completions", "expect-text-range", "expect-checked", "expect-selected", "expect-expanded", "expect-sort", "expect-split", "expect-disabled", "expect-focused", "expect-tab-order", "expect-aligned", "expect-workers", "expect-stored-file", "save-file-at", "cancel-save-file", "fail-save-file", "expect-saved-text", "expect-no-saved-file", "print-to-pdf", "cancel-print", "fail-print", "expect-printed", "expect-page", "clipboard-busy", "copy-files", "copy-pictures", "copy-other-text", "expect-clipboard", "expect-clipboard-types", "fail-open", "expect-opened", "expect-shown-in-finder", "close-quick-look", "expect-quick-look", "expect-no-stored-file", "expect-handles", "expect-announcement", "expect-announcements", "stub-http", "fail-http", "http-progress", "run-effect", "tick-interval", "fire-timer", "advance-time", "hold-answers", "await-work", "database-pages", "expect-pending-effects", "expect-waiting-effects", "expect-interval", "expect-request", "expect-cancelled", "expect-denied", "mark-metrics", "expect-work", "expect-growth", "expect-metric-delta", "expect-metric-delta-at-most", "expect-allocations-at-most", "expect-allocated-bytes-at-most", "expect-no-new-live-allocations", "frame", "frame-clock", "step-source", "repaint", "window-size", "move-window", "set-window-state", "screen-size", "renderer", "require-metal", "require-slices", "bench-surfaces", "expect-probe", "expect-surfaces", "render", "increment", "decrement", "set-date", "set-time", "expect-date", "expect-time", "slide", "pick", "stall-analysis", "expect-audio-status", "expect-tone", "expect-eq", "expect-snapshot", "expect-history", "expect-sources", "require-av-timing", "mark-av-timing", "expect-av-offset", "expect-frame-pacing"]

	## The fields each report expectation may name: a drawing surface's
	## colour at a point, in percent; the surfaces shown and on the frame
	## clock, and the clock's time in milliseconds; and the playback
	## session's transport, EQ, newest measurement, kept measurements and
	## the `audio.*` sources a surface would read.
	report_fields : List({ step : Str, fields : List(Str) })
	report_fields = [
		{ step: "expect-probe", fields: ["r", "g", "b", "a", "tolerance"] },
		{ step: "expect-surfaces", fields: ["shown", "ticking", "time"] },
		{ step: "expect-audio-status", fields: ["state", "position", "duration", "track", "ended", "analysis"] },
		{ step: "expect-eq", fields: ["bypass", "preamp", "bands", "volume"] },
		{ step: "expect-snapshot", fields: ["present", "at", "rate", "rms", "peak", "finite", "loudest"] },
		{ step: "expect-history", fields: ["count", "bound", "first", "last", "current", "ordered", "waiting", "slots", "skipped"] },
		{ step: "expect-sources", fields: ["waveform", "left", "right", "bands", "level", "bass", "mids", "treble"] },
		{ step: "expect-av-offset", fields: ["mean-within", "p95-within", "max-within", "lead-at-most", "matched-at-least"] },
		{ step: "expect-frame-pacing", fields: ["dropped-at-most", "skipped-at-most", "p99-at-most", "gpu-p99-at-most", "frames-at-least"] },
	]

	## What each bound of the timing expectations reads from the host's
	## report (`av-timing`), and whether the value must be at least the
	## bound rather than at most: `mean-within` bounds the mean offset's
	## size, `p95-within` and `max-within` the offsets' sizes.
	timing_bounds : List({ field : Str, reads : Str, least : Bool, size : Bool })
	timing_bounds = [
		{ field: "mean-within", reads: "mean", least: Bool.False, size: Bool.True },
		{ field: "p95-within", reads: "p95", least: Bool.False, size: Bool.False },
		{ field: "max-within", reads: "max", least: Bool.False, size: Bool.False },
		{ field: "lead-at-most", reads: "lead", least: Bool.False, size: Bool.False },
		{ field: "matched-at-least", reads: "matched", least: Bool.True, size: Bool.False },
		{ field: "dropped-at-most", reads: "dropped", least: Bool.False, size: Bool.False },
		{ field: "skipped-at-most", reads: "skipped", least: Bool.False, size: Bool.False },
		{ field: "p99-at-most", reads: "frame-p99", least: Bool.False, size: Bool.False },
		{ field: "gpu-p99-at-most", reads: "gpu-p99", least: Bool.False, size: Bool.False },
		{ field: "frames-at-least", reads: "frames", least: Bool.True, size: Bool.False },
	]

	## The page heap's metrics, which the host counts while a spec runs:
	## calls of `roc_alloc`, `roc_realloc` and `roc_dealloc`, the net of
	## allocations over deallocations, and the bytes allocations and
	## reallocations asked for.
	heap_metrics : List(Str)
	heap_metrics = ["allocations", "reallocations", "deallocations", "live_allocations", "allocated_bytes"]

	## Why a staged HTTP request has no response, as `Engine.HttpFailure` has them.
	http_failures : List(Str)
	http_failures = ["timeout", "offline", "name-not-found", "unreachable", "connection-lost", "unknown-issuer", "expired", "handshake-failed", "too-many-redirects", "too-large", "disk-full", "too-many-handles", "file-unreadable"]

	## The metrics whose `-at-most` bounds `--update` ratchets down.
	ratcheted : List(Str)
	ratcheted = ["allocations", "reallocations", "allocated_bytes"]

	## The work metrics a spec may name, and the engine's work counters each
	## sums. Counter `k` is the `k`th of the work record the engine returns
	## with every turn (roc-signals design.md, Appendix B: `count:u32
	## (counter:u64)*`, cumulative over the window's engine): 1-18 count
	## commands by opcode, 19-31 engine work, 32-38 the effect counters, 40
	## onwards ports, properties, released registrations, transitions,
	## progress, startup and opportunities. This is roc-signals' own table
	## (`platform/Scm.roc`, `metric_names`), which its engine package does
	## not expose.
	metric_names : List({ name : Str, counters : List(U64) })
	metric_names = [
		{ name: "rows_created", counters: [1] },
		{ name: "rows_removed", counters: [22] },
		{ name: "rows_reused", counters: [23] },
		{ name: "rows_updated", counters: [24] },
		{ name: "rows_moved", counters: [4] },
		{ name: "create_element", counters: [8] },
		{ name: "set_text", counters: [2, 12] },
		{ name: "set_value", counters: [19] },
		{ name: "set_checked", counters: [20] },
		{ name: "bind_event", counters: [11] },
		{ name: "registrations_released", counters: [43] },
		{ name: "patches_emitted", counters: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 41, 42, 48, 58] },
		{ name: "branches_filled", counters: [58] },
		{ name: "derived_calls_into_roc", counters: [21] },
		{ name: "scopes_created", counters: [25] },
		{ name: "scopes_disposed", counters: [26] },
		{ name: "dirty_source_roots", counters: [27] },
		{ name: "each_key_hashes", counters: [28] },
		{ name: "each_key_compares", counters: [29] },
		{ name: "turns", counters: [30] },
		{ name: "service_commands", counters: [40] },
		{ name: "effects_issued", counters: [32] },
		{ name: "effects_delivered", counters: [33] },
		{ name: "effects_stale", counters: [34] },
		{ name: "effects_refused", counters: [35] },
		{ name: "effects_cancelled", counters: [36] },
		{ name: "effects_reparented", counters: [37] },
		{ name: "effects_skipped", counters: [38] },
		{ name: "effects_progress", counters: [47] },
		{ name: "view_transitions", counters: [45] },
		{ name: "startup", counters: [49] },
		{ name: "startup_ack", counters: [50] },
		{ name: "startup_complete", counters: [51] },
		{ name: "opportunity_commands", counters: [52] },
		{ name: "opportunity_requested", counters: [53] },
		{ name: "opportunity_cancelled", counters: [54] },
		{ name: "opportunity_delivered", counters: [55] },
		{ name: "opportunity_stale", counters: [56] },
	]

	## A metric's value in a work record's counters: the sum of its counters.
	metric : List(U64), Str -> Try(U64, [UnknownMetric])
	metric = |counters, name|
		match Spec.metric_names.find_first(|m| m.name == name) {
			Ok(m) => Ok(m.counters.fold(0, |sum, k| sum + (counters.get(k) ?? 0)))
			Err(_) => Err(UnknownMetric)
		}

	## A work record's counters, from its bytes: `count:u32 (counter:u64)*`,
	## little-endian, and what follows them ignored.
	work_counters : List(U8) -> List(U64)
	work_counters = |bytes| {
		count = le(bytes, 0, 4)
		var $out = []
		var $k = 0.U64
		while $k < count and 4 + 8 * ($k + 1) <= bytes.len() {
			$out = $out.append(le(bytes, 4 + 8 * $k, 8))
			$k = $k + 1
		}
		$out
	}

	## The fields `expect-request` may name.
	request_fields : List(Str)
	request_fields = ["method", "url", "body", "file", "size", "timeout"]

	## The locator kinds.
	locator_names : List(Str)
	locator_names = ["button", "menu-button", "status-item", "toolbar-item", "toolbar-search", "link", "checkbox", "disclosure", "group-box", "text", "editable-text", "text-field", "secure-field", "search-field", "combo-box", "token-field", "text-area", "list-row", "outline-row", "tile", "hover-target", "split", "dropdown", "segmented", "switch", "radio-group", "slider", "stepper", "level", "progress", "spinner", "image", "file-button", "drop-zone", "list", "outline", "tiles", "scroll", "surface", "alert", "sheet", "window", "status-bar", "popover", "color-well", "date-picker", "time-picker", "within"]
}

# ------------------------------------------------------------------ reader

R : { bytes : List(U8), at : U64, line : U64, column : U64 }

# Keep stack use bounded while reading, rendering, lowering and comparing
# nested lists from both specs and host observations.
max_list_depth : U64
max_list_depth = 128

read_one : Str, U64 -> Try(Spec.Sx, Spec.Problem)
read_one = |text, enclosing_lists| read_form(text.to_utf8(), enclosing_lists).map_ok(|form| form.expr)

## The one expression and its byte bounds, excluding surrounding whitespace and comments.
read_form : List(U8), U64 -> Try({ expr : Spec.Sx, start : U64, end : U64 }, Spec.Problem)
read_form = |bytes, enclosing_lists| read_form_bounded(bytes, enclosing_lists, max_list_depth)

max_accessibility_depth : U64
max_accessibility_depth = 256

read_form_bounded : List(U8), U64, U64 -> Try({ expr : Spec.Sx, start : U64, end : U64 }, Spec.Problem)
read_form_bounded = |bytes, enclosing_lists, depth_limit| {
	r0 = skip_trivia({ bytes, at: 0, line: 1, column: 1 })
	if r0.at >= r0.bytes.len() {
		return Err({ pos: here(r0), message: "the file holds no (test …) form" })
	}
	(sx, r1) = read_expr(r0, enclosing_lists, depth_limit)?
	r2 = skip_trivia(r1)
	if r2.at < r2.bytes.len() {
		return Err({ pos: here(r2), message: "a spec file holds exactly one (test …) form" })
	}
	Ok({ expr: sx, start: r0.at, end: r1.at })
}

mount_source = { pos: { line: 0.U64, column: 0.U64 }, text: "mount" }

bounded_source : Str, U64 -> Str
bounded_source = |source, limit| {
	# SQLite text fields escape NUL before applying their byte limit.
	text = source.replace_each("\u(0)", "\\0")
	bytes = text.to_utf8()
	if bytes.len() <= limit {
		return text
	}
	suffix = "... [truncated]"
	var $end = limit - suffix.count_utf8_bytes()
	while ((bytes.get($end) ?? 0) >= 0x80 and (bytes.get($end) ?? 0) < 0xC0) {
		$end = $end - 1
	}
	Str.from_utf8_lossy(bytes.take_first($end)).concat(suffix)
}

## A step that lets requests go on, so what they do then can be measured again.
awaits : Spec.Op -> Bool
awaits = |op|
	match op {
		AwaitWork | AwaitAnswer(_) | AwaitComputing(_) => Bool.True
		_ => Bool.False
	}

## An action starts a new work measurement. Observations and control steps
## retain the last action's source location.
acts : Spec.Op -> Bool
acts = |op|
	match op {
		Press(_) | Focus(_) => Bool.True
		HoldAnswers | AwaitWork | AwaitAnswer(_) | AwaitComputing(_) | DatabasePages(_, _) | MarkMetrics | MarkAvTiming | Phase(_) | Stats | Window | RequireMetal | RequireSlices | RequireAvTiming => Bool.False
		_ => !observes(op)
	}

is_work_expectation : Spec.Op -> Bool
is_work_expectation = |op|
	match op {
		ExpectWork(_) | ExpectGrowth(_) => Bool.True
		_ => Bool.False
	}

## `varies` says what a count depends on: the work alone, or also how the threads
## happen to run, or when AppKit draws. Only the last two may take a limit in place of
## their growth, and the last only one that is the same at every size.
known_counters : List({ name : Str, counter : Spec.WorkCounter, varies : [ByWork, ByThreads, ByDrawing] })
known_counters = [
	{ name: "roc-turn", counter: RocTurn, varies: ByWork },
	{ name: "command-bytes", counter: CommandBytes, varies: ByWork },
	{ name: "view-create", counter: ViewCreate, varies: ByWork },
	{ name: "view-remove", counter: ViewRemove, varies: ByWork },
	{ name: "attr-apply", counter: AttrApply, varies: ByWork },
	{ name: "refresh", counter: Refresh, varies: ByWork },
	{ name: "arrange", counter: Arrange, varies: ByWork },
	{ name: "layout-pass", counter: LayoutPass, varies: ByWork },
	{ name: "constraint-pass", counter: ConstraintPass, varies: ByDrawing },
	{ name: "size-request", counter: SizeRequest, varies: ByWork },
	{ name: "fitting-size", counter: FittingSize, varies: ByWork },
	{ name: "view-measure", counter: ViewMeasure, varies: ByWork },
	{ name: "text-layout", counter: TextLayout, varies: ByWork },
	{ name: "window-resize", counter: WindowResize, varies: ByWork },
	{ name: "list-reload", counter: ListReload, varies: ByWork },
	{ name: "list-row-reload", counter: ListRowReload, varies: ByWork },
	{ name: "row-materialize", counter: RowMaterialize, varies: ByWork },
	{ name: "menu-item-insert", counter: MenuItemInsert, varies: ByWork },
	{ name: "display-forced", counter: DisplayForced, varies: ByWork },
	{ name: "analysis-wake", counter: AnalysisWake, varies: ByWork },
	{ name: "input-ignored", counter: InputIgnored, varies: ByWork },
	{ name: "gesture-overdue", counter: GestureOverdue, varies: ByWork },
	{ name: "file-open", counter: FileOpen, varies: ByWork },
	{ name: "file-read", counter: FileRead, varies: ByWork },
	{ name: "file-read-bytes", counter: FileReadBytes, varies: ByWork },
	{ name: "update-sent", counter: UpdateSent, varies: ByWork },
	{ name: "update-given", counter: UpdateGiven, varies: ByWork },
	{ name: "update-wait", counter: UpdateWait, varies: ByWork },
	{ name: "progress-made", counter: ProgressMade, varies: ByWork },
	{ name: "progress-given", counter: ProgressGiven, varies: ByWork },
	{ name: "main-wake", counter: MainWake, varies: ByThreads },
	{ name: "window-close", counter: WindowClose, varies: ByWork },
	{ name: "queue-visit", counter: QueueVisit, varies: ByWork },
	{ name: "readers-tested", counter: ReadersTested, varies: ByWork },
	{ name: "picture-decode", counter: PictureDecode, varies: ByWork },
	{ name: "mark-draw", counter: MarkDraw, varies: ByWork },
	{ name: "request-bytes", counter: RequestBytes, varies: ByWork },
	{ name: "shortcut-visit", counter: ShortcutVisit, varies: ByWork },
	{ name: "row-height", counter: RowHeight, varies: ByWork },
	{ name: "database-step", counter: DatabaseStep, varies: ByWork },
	{ name: "database-prepare", counter: DatabasePrepare, varies: ByWork },
	{ name: "database-row", counter: DatabaseRow, varies: ByWork },
	{ name: "tcp-receive", counter: TcpReceive, varies: ByThreads },
	{ name: "tcp-receive-bytes", counter: TcpReceiveBytes, varies: ByWork },
	{ name: "tcp-send", counter: TcpSend, varies: ByWork },
	{ name: "tcp-send-bytes", counter: TcpSendBytes, varies: ByWork },
	{ name: "line-copy-bytes", counter: LineCopyBytes, varies: ByThreads },
	{ name: "line-search-bytes", counter: LineSearchBytes, varies: ByWork },
	{ name: "entry-scan", counter: EntryScan, varies: ByWork },
	{ name: "pasteboard-read", counter: PasteboardRead, varies: ByWork },
	{ name: "print-word", counter: PrintWord, varies: ByWork },
	{ name: "print-page", counter: PrintPage, varies: ByWork },
]

work_counter_name : Spec.WorkCounter -> Str
work_counter_name = |counter| known_counters.find_first(|known| known.counter == counter).map_ok(|{ name, .. }| name) ?? ""

describe_work_rule : Spec.WorkRule -> Str
describe_work_rule = |{ counter, bound, limit }| {
	operator = match bound {
		AtMost => "<="
		Exact => "="
		AtLeast => ">="
	}
	"${work_counter_name(counter)} ${operator} ${limit.to_str()}"
}

work_rule : Spec.Sx, Spec.Pos -> Try(Spec.WorkRule, Spec.Problem)
work_rule = |clause, pos| {
	(counter_text, bound_text, raw) = match clause {
		List([name, operator, number], _) => (name, operator, number)
		_ => return Err({ pos, message: "a work clause is written (COUNTER BOUND N)" })
	}
	counter = Spec.work_counter_from_str(show(counter_text)) ? |UnknownWorkCounter(message)| { pos: pos_of(counter_text), message }
	bound = match show(bound_text) {
		"<=" => AtMost
		"=" => Exact
		">=" => AtLeast
		other => return Err({ pos: pos_of(bound_text), message: "unknown work bound ${other}; use <=, = or >=" })
	}
	bad_limit = { pos, message: "a work limit is a non-negative 64-bit integer" }
	limit = match raw {
		Int(n, _) if n >= 0 => n.to_u64_wrap()
		Sym(text, _) if decimal(text) => U64.from_str(text) ? |_| bad_limit
		_ => return Err(bad_limit)
	}
	Ok({ counter, bound, limit })
}

## The counts of an `(expect-growth …)` that have a limit of their own: at every size in
## a constant step, and for each of the size in a linear one.
own_limits : List(Spec.Sx), [EverySize, EachOfSize] -> Try(List({ counter : Spec.WorkCounter, most : U64 }), Spec.Problem)
own_limits = |clauses, holds| {
	var $found = []
	for clause in clauses {
		(name, most) = match (holds, clause) {
			(EachOfSize, List([sx, Sym("<=", _), Int(n, _), Sym(":times", _), Sym("size", _)], _)) if n >= 1 => (sx, n.to_u64_wrap())
			(EverySize, List([sx, Sym("<=", _), Int(n, _)], _)) if n >= 1 => (sx, n.to_u64_wrap())
			(EachOfSize, _) => return Err({ pos: pos_of(clause), message: "a count with a limit of its own in a linear step is written (COUNTER <= N :times size), with N from 1" })
			(EverySize, _) => return Err({ pos: pos_of(clause), message: "a count with a limit of its own in a constant step is written (COUNTER <= N), with N from 1" })
		}
		counter = Spec.work_counter_from_str(show(name)) ? |UnknownWorkCounter(message)| { pos: pos_of(name), message }
		may_take = |known| known.varies == ByThreads or (known.varies == ByDrawing and holds == EverySize)
		if !known_counters.any(|known| known.counter == counter and may_take(known)) {
			names = known_counters.keep_if(may_take).map(|known| known.name)
			return Err({ pos: pos_of(name), message: "${show(name)} takes no limit of its own in this step, so its growth judges it; one is for ${Str.join_with(names, ", ")}, which do not depend on the work alone" })
		}
		if $found.any(|known| known.counter == counter) {
			return Err({ pos: pos_of(name), message: "${show(name)} is given twice" })
		}
		$found = $found.append({ counter, most })
	}
	Ok($found)
}

## Those limits, each with the growth step that it belongs to.
most_for_each : List(Spec.Step) -> List({ place : Str, counter : Spec.WorkCounter, most : U64 })
most_for_each = |steps| {
	var $number = 0.U64
	var $found = []
	for step in steps {
		match step.op {
			ExpectGrowth(growth) => {
				$number = $number + 1
				place = "growth ${$number.to_str()}"
				given = match growth {
					Constant(limits) => limits
					Linear(limits) => limits
				}
				$found = $found.concat(given.map(|{ counter, most }| { place, counter, most }))
			}
			_ => {}
		}
	}
	$found
}

one_line : Str -> Str
one_line = |text| text.replace_each("\n", "\\n").replace_each("\r", "\\r").replace_each("\t", "\\t")

## Requests can go on after the last measurement. Hold its bounds to that work
## too, unless they failed already. A recording has growth's counts as they were
## measured, so nothing may follow them.
judge_late : { bounds : List(Spec.Step), observed : List({ counter : Spec.WorkCounter, count : U64 }), step : Str }, List({ counter : Spec.WorkCounter, count : U64 }), List(Spec.Problem) -> List(Spec.Problem)
judge_late = |{ bounds, observed, step }, late, found| {
	if late.is_empty() {
		return []
	}
	count_in = |work, counter| work.find_first(|entry| entry.counter == counter).map_ok(|entry| entry.count) ?? 0
	kept = observed.map(|entry| { ..entry, count: entry.count + count_in(late, entry.counter) })
	added = late.keep_if(|entry| !observed.any(|seen| seen.counter == entry.counter))
	moved = Str.join_with(late.map(|{ counter, count }| "${work_counter_name(counter)} ${count.to_str()}"), ", ")
	bounds.join_map(
		|bound| {
			if found.any(|problem| problem.pos == bound.pos) {
				return []
			}
			match bound.op {
				ExpectWork(rules) =>
					Spec.judge_work({ rules, observed: kept.concat(added), step, pos: bound.pos })
						.map(|problem| { ..problem, message: "${problem.message}, after the measurement: ${moved}" })
				_ => [{ pos: bound.pos, message: "the requests of ${step} went on after their growth was measured (${moved}): put (await-work) before this step" }]
			}
		},
	)
}

step_work : List(Str) -> List({ counter : Spec.WorkCounter, count : U64 })
step_work = |lines|
	lines.keep_oks(
		|line| match line.split_on(" ") {
			["step", name, raw] => {
				counter = Spec.work_counter_from_str(name) ? |_| Other
				count = U64.from_str(raw) ? |_| Other
				Ok({ counter, count })
			}
			_ => Err(Other)
		},
	)

here : R -> Spec.Pos
here = |r| { line: r.line, column: r.column }

peek : R -> Try(U8, [End])
peek = |r| r.bytes.get(r.at).map_err(|_| End)

advance : R -> R
advance = |r|
	match r.bytes.get(r.at) {
		Ok('\n') => { ..r, at: r.at + 1, line: r.line + 1, column: 1 }
		Ok(b) if b >= 0x80 and b < 0xC0 => { ..r, at: r.at + 1 }
		_ => { ..r, at: r.at + 1, column: r.column + 1 }
	}

advance_by : R, U64 -> R
advance_by = |r, n| {
	var $r = r
	var $i = 0.U64
	while $i < n {
		$r = advance($r)
		$i = $i + 1
	}
	$r
}

skip_trivia : R -> R
skip_trivia = |r0| {
	var $r = r0
	var $comment = Bool.False
	while $r.at < $r.bytes.len() {
		b = peek($r) ?? 0
		if $comment {
			if b == '\n' {
				$comment = Bool.False
			}
			$r = advance($r)
		} else if b == ' ' or b == '\t' or b == '\r' or b == '\n' {
			$r = advance($r)
		} else if b == ';' {
			$comment = Bool.True
			$r = advance($r)
		} else {
			return $r
		}
	}
	$r
}

read_expr : R, U64, U64 -> Try((Spec.Sx, R), Spec.Problem)
read_expr = |r0, depth, depth_limit| {
	r = skip_trivia(r0)
	match peek(r) {
		Err(End) => Err({ pos: here(r), message: "unexpected end of file" })
		Ok('(') if depth == depth_limit => Err({ pos: here(r), message: "lists may nest at most ${depth_limit.to_str()} levels" })
		Ok('(') => read_list(r, depth + 1, depth_limit)
		Ok(')') => Err({ pos: here(r), message: "unexpected closing parenthesis" })
		Ok('"') => read_text(r)
		Ok(_) => read_atom(r)
	}
}

read_list : R, U64, U64 -> Try((Spec.Sx, R), Spec.Problem)
read_list = |r0, depth, depth_limit| {
	start = here(r0)
	var $r = skip_trivia(advance(r0))
	var $items = []
	var $limit = depth_limit
	while peek($r) != Ok(')') {
		if $r.at >= $r.bytes.len() {
			return Err({ pos: start, message: "this list is never closed" })
		}
		(item, next) = read_expr($r, depth, $limit)?
		if depth == 3 and $items.is_empty() {
			match item {
				Sym("expect-accessibility", _) => {
					$limit = depth + max_accessibility_depth
				}
				_ => {}
			}
		}
		$items = $items.append(item)
		$r = skip_trivia(next)
	}
	next = advance($r)
	Ok((List($items, { pos: start, start: r0.at, end: next.at }), next))
}

read_text : R -> Try((Spec.Sx, R), Spec.Problem)
read_text = |r0| {
	start = here(r0)
	var $r = advance(r0)
	var $out = []
	while $r.at < $r.bytes.len() {
		b = peek($r) ?? 0
		if b == '"' {
			s = Str.from_utf8($out) ? |_| { pos: start, message: "this string is not UTF-8" }
			return Ok((Text(s, start), advance($r)))
		} else if b == '\n' or b == '\r' {
			return Err({ pos: start, message: "a string cannot hold a line break; write \\n" })
		} else if b == '\\' {
			at = here($r)
			$r = advance($r)
			decoded = match peek($r) {
				Ok('n') => '\n'
				Ok('t') => '\t'
				Ok('r') => '\r'
				Ok('"') => '"'
				Ok('\\') => '\\'
				_ => return Err({ pos: at, message: "unknown escape; a string knows \\n, \\t, \\r, \\\" and \\\\" })
			}
			$out = $out.append(decoded)
			$r = advance($r)
		} else {
			$out = $out.append(b)
			$r = advance($r)
		}
	}
	Err({ pos: start, message: "this string is never closed" })
}

is_delimiter : U8 -> Bool
is_delimiter = |b| b == ' ' or b == '\t' or b == '\r' or b == '\n' or b == '(' or b == ')' or b == '"' or b == ';'

read_atom : R -> Try((Spec.Sx, R), Spec.Problem)
read_atom = |r0| {
	start = here(r0)
	var $r = r0
	while $r.at < $r.bytes.len() and !is_delimiter(peek($r) ?? ' ') {
		$r = advance($r)
	}
	text = Str.from_utf8($r.bytes.sublist({ start: r0.at, len: $r.at - r0.at })) ? |_| { pos: start, message: "this word is not UTF-8" }
	atom = match I64.from_str(text) {
		Ok(n) => Int(n, start)
		Err(_) => Sym(text, start)
	}
	Ok((atom, $r))
}

pos_of : Spec.Sx -> Spec.Pos
pos_of = |sx|
	match sx {
		Sym(_, p) => p
		Text(_, p) => p
		Int(_, p) => p
		List(_, { pos, .. }) => pos
	}

show : Spec.Sx -> Str
show = |sx|
	match sx {
		Sym(s, _) => s
		Text(s, _) => Str.inspect(s)
		Int(n, _) => n.to_str()
		List(_, _) => "a list"
	}

# macOS volumes commonly compare filenames case-insensitively.
shot_key : Str -> Str
shot_key = |name| {
	folded = name.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte)
	Str.from_utf8(folded) ?? name
}

# ------------------------------------------------------------------ grammar

limit_example = "(event 4 :whole-turn 25 :fix \"OWNER/REPO#12\")"

growth_example = "(growth 2 :allocations 1.2 :fix \"OWNER/REPO#12\")"

limit_form : Spec.Sx -> Try(List(Spec.Limit), Spec.Problem)
limit_form = |form| {
	parts = match form {
		List([Sym("growth", pos), Int(number, _), .. as fields], _) if number >= 1 =>
			Ok({ place: "growth ${number.to_str()}", pos, fields, measures: Spec.growth_measures, judges: Growth })
		List([Sym(kind, pos), Int(number, _), .. as fields], _) if Spec.limit_places.contains(kind) and number >= 1 =>
			Ok({ place: "${kind} ${number.to_str()}", pos, fields, measures: Spec.limit_measures, judges: Time })
		other => Err({ pos: pos_of(other), message: "a limit starts with a turn and its number, as in ${limit_example}, or with a growth step and its number, as in ${growth_example}; the turns are ${Str.join_with(Spec.limit_places, ", ")}" })
	}
	{ place, pos, fields, measures, judges } = parts?
	var $fix = ""
	var $most = []
	var $rest = fields
	while !$rest.is_empty() {
		match $rest {
			[Sym(":fix", _), Text(fix, fix_pos), .. as after] => {
				if !$fix.is_empty() or !names_fix(fix) {
					return Err({ pos: fix_pos, message: ":fix names one fix: \"OWNER/REPO#N\", a .md file, or \"FILE.md#section\"" })
				}
				$fix = fix
				$rest = after
			}
			[Sym(key, key_pos), ceiling, .. as after] if key.starts_with(":") and key != ":fix" => {
				measure = key.drop_prefix(":")
				if !measures.contains(measure) {
					return Err({ pos: key_pos, message: "unknown measure ${key}; a limit of ${place} takes ${Str.join_with(measures.map(|name| ":${name}"), ", ")}" })
				}
				most = match ceiling {
					Int(n, _) => Dec.from_str(n.to_str()) ?? 0
					Sym(text, _) if text.to_utf8().all(|b| (b >= '0' and b <= '9') or b == '.') => Dec.from_str(text) ?? 0
					_ => 0
				}
				(least, wanted) = match judges {
					Growth => (0, "the steepest growth must be a number over 0")
					Time => (10, "a ceiling is a multiple of the time target over 10, because that is where a freeze starts")
				}
				if most <= least {
					return Err({ pos: pos_of(ceiling), message: wanted })
				}
				if $most.any(|known| known.measure == measure) {
					return Err({ pos: key_pos, message: "${key} is given twice" })
				}
				$most = $most.append({ measure, most, most_pos: pos_of(ceiling) })
				$rest = after
			}
			[other, ..] => return Err({ pos: pos_of(other), message: "a limit takes a measure with its ceiling and a :fix, as in ${limit_example}" })
			[] => {}
		}
	}
	if $fix.is_empty() or $most.is_empty() {
		return Err({ pos, message: "a limit needs a measure with its ceiling and a :fix, as in ${limit_example}" })
	}
	fix = $fix
	Ok($most.map(|{ measure, most, most_pos }| { place, measure, most, most_pos, fix, pos }))
}

names_fix : Str -> Bool
names_fix = |word| {
	(file, section) = match word.split_first("#") {
		Ok({ before, after }) => (before, after)
		Err(_) => (word, "whole")
	}
	if word.contains(" ") or word.contains("\n") {
		return Bool.False
	}
	if file.ends_with(".md") {
		return file != ".md" and !section.is_empty()
	}
	match file.split_on("/") {
		[owner, repo] => !owner.is_empty() and !repo.is_empty() and (U64.from_str(section) ?? 0) > 0
		_ => Bool.False
	}
}

expected_jobs : List(Spec.Sx), Spec.Pos -> Try(List(Spec.ExpectedJobs), Spec.Problem)
expected_jobs = |fields, pos| {
	var $jobs = []
	var $rest = fields
	while !$rest.is_empty() {
		match $rest {
			[Sym(key, key_pos), Int(count, _), .. as after] if key.starts_with(":") and count >= 1 => {
				outcome = key.drop_prefix(":")
				if !Spec.job_outcomes.contains(outcome) or $jobs.any(|known| known.outcome == outcome) {
					return Err({ pos: key_pos, message: "expect-jobs takes each of ${Str.join_with(Spec.job_outcomes.map(|name| ":${name}"), ", ")} at most once" })
				}
				$jobs = $jobs.append({ outcome, count })
				$rest = after
			}
			[other, ..] => return Err({ pos: pos_of(other), message: "expect-jobs takes :outcome COUNT pairs with a count of at least 1, such as :cancelled 8" })
			[] => {}
		}
	}
	if ($jobs.is_empty()) Err({ pos, message: "expect-jobs names at least one outcome, as in (expect-jobs :cancelled 8)" }) else Ok($jobs)
}

## A comment explains and never decides. Refuse one that once did.
no_capture_comment : Str -> Try({}, Spec.Problem)
no_capture_comment = |source| {
	var $r = { bytes: source.to_utf8(), at: 0, line: 1, column: 1 }
	var $quoted = Bool.False
	while $r.at < $r.bytes.len() {
		b = peek($r) ?? ' '
		if $quoted and b == '\\' {
			$r = advance($r)
		} else if b == '"' {
			$quoted = !$quoted
		} else if !$quoted and b == ';' {
			pos = here($r)
			start = $r.at + 1
			while $r.at < $r.bytes.len() and peek($r) != Ok('\n') {
				$r = advance($r)
			}
			comment = $r.bytes.sublist({ start, len: $r.at - start }).drop_if(|c| c == ';' or c == ' ' or c == '\t')
			if comment.take_first(8) == "capture:".to_utf8() {
				return Err({ pos, message: "a comment decides nothing. Before steps, write (limits ${limit_example}) for a limit, or (expect-jobs :cancelled 8) for worker outcomes" })
			}
		}
		if $r.at < $r.bytes.len() {
			$r = advance($r)
		}
	}
	Ok({})
}

setup_form : Spec.Setup, Spec.Sx -> Try(Spec.Setup, Spec.Problem)
setup_form = |setup, form|
	match form {
		List([Sym("worker-pool", _), Int(n, _)], _) if n >= 1 and n <= 31 => Ok({ ..setup, pool: n.to_u64_wrap() })
		List([Sym("worker-pool", p), ..], _) => Err({ pos: p, message: "(worker-pool N) takes a count from 1 to 31" })
		List([Sym("hold-answers", _)], _) => Ok({ ..setup, hold_answers: Bool.True })
		List([Sym("hold-answers", p), ..], _) => Err({ pos: p, message: "(hold-answers) takes no arguments" })
		List([Sym("initial-time", _), Int(ms, _)], _) => Ok({ ..setup, time: ms })
		List([Sym("initial-time", p), ..], _) => Err({ pos: p, message: "(initial-time MS) takes milliseconds since 1970" })
		List([Sym("initial-time-zone", _), Text(name, _)], _) if !name.is_empty() => Ok({ ..setup, zone: name })
		List([Sym("initial-time-zone", p), ..], _) => Err({ pos: p, message: "(initial-time-zone \"NAME\") takes a zone's name, such as \"Australia/Sydney\"" })
		List([Sym("initial-region", _), Text(name, _)], _) if !name.is_empty() => Ok({ ..setup, region: name })
		List([Sym("initial-region", p), ..], _) => Err({ pos: p, message: "(initial-region \"NAME\") takes a language and a region, such as \"de-DE\"" })
		List([Sym("screen-size", _), Int(w, _), Int(h, _)], _) if w >= 1 and h >= 1 => Ok({ ..setup, screen: Screen(w, h) })
		List([Sym("screen-size", p), ..], _) => Err({ pos: p, message: "(screen-size W H) takes a positive width and height" })
		List([Sym("initial-media", _), Text(query, pos), Sym(value, value_pos)], _) => {
			_ = media_query(query, pos)?
			if setup.media.any(|(name, _)| name == query) {
				return Err({ pos, message: "a media query may appear only once in setup" })
			}
			Ok({ ..setup, media: setup.media.append((query, boolean(value, value_pos)?)) })
		}
		List([Sym("initial-media", pos), ..], _) => Err({ pos, message: "(initial-media \"QUERY\" true|false) sets one query's boot value" })
		List([Sym("local-storage", _), Text(key, _), Text(value, _)], _) => Ok({ ..setup, storage: setup.storage.append((key, value)) })
		List([Sym("local-storage", p), ..], _) => Err({ pos: p, message: "(local-storage \"key\" \"value\") seeds one pair" })
		List([Sym("stored-file", _), Text(key, _), Text(path, _)], _) => Ok({ ..setup, stored: setup.stored.append((key, path)) })
		List([Sym("stored-file", p), ..], _) => Err({ pos: p, message: "(stored-file \"key\" \"path\") stores a copy of one fixture" })
		List([Sym("session-storage", _), Text(key, _), Text(value, _)], _) => Ok({ ..setup, session: setup.session.append((key, value)) })
		List([Sym("session-storage", p), ..], _) => Err({ pos: p, message: "(session-storage \"key\" \"value\") seeds one pair" })
		List([Sym("sizes", pos), .. as args], _) =>
			match args {
				[Text(key, _), Int(small, _), Int(medium, _), Int(large, _)] if setup.sizes == Once and small >= 1 and medium >= small * 2 and large >= medium * 2 => Ok({ ..setup, sizes: Each({ key, small, medium, large }) })
				_ => Err({ pos, message: "(sizes \"key\" SMALL MEDIUM LARGE) comes once, and each size is at least double the one before" })
			}
		List([Sym("env", _), Text(key, pos), Text(value, _)], _) => {
			if key.is_empty() or key.contains("=") or key.to_utf8().contains(0) {
				return Err({ pos, message: "an environment variable name must be nonempty and contain no equals sign or NUL" })
			}
			if setup.env.any(|(name, _)| name == key) {
				return Err({ pos, message: "an environment variable name may appear only once in setup" })
			}
			Ok({ ..setup, env: setup.env.append((key, value)) })
		}
		List([Sym("env", pos), ..], _) => Err({ pos, message: "(env \"KEY\" \"VALUE\") sets one environment variable" })
		List([Sym("database", _), Text(name, pos), Text(path, _)], _) if !path.is_empty() => {
			if setup.databases.any(|(known, _)| known == name) {
				return Err({ pos, message: "a database may have only one file in setup" })
			}
			Ok({ ..setup, databases: setup.databases.append((database_name(name, pos)?, path)) })
		}
		List([Sym("database", pos), ..], _) => Err({ pos, message: "(database \"name\" \"file\") copies a file to the app's database of that name" })
		List([Sym("database-pages", _), Text(name, pos), Int(pages, _)], _) if pages >= 1 => {
			if setup.database_pages.any(|(known, _)| known == name) {
				return Err({ pos, message: "a database may have only one number of pages in setup" })
			}
			Ok({ ..setup, database_pages: setup.database_pages.append((database_name(name, pos)?, pages)) })
		}
		List([Sym("database-pages", pos), ..], _) => Err({ pos, message: "${database_pages_usage} says how far the app's database of that name can grow" })
		List([Sym("live-effects", _)], _) => Ok({ ..setup, live: All })
		List([Sym("live-effects", _), Sym("http", _)], _) => Ok({ ..setup, live: HttpOnly })
		List([Sym("live-effects", _), Sym("time", _)], _) => Ok({ ..setup, live: TimeOnly })
		List([Sym("live-effects", _), Sym("entropy", _)], _) => Ok({ ..setup, live: EntropyOnly })
		List([Sym("live-effects", _), Sym("tcp", _)], _) => Ok({ ..setup, live: TcpOnly })
		List([Sym("live-effects", _), Sym("cmd", _)], _) => Ok({ ..setup, live: CmdOnly })
		List([Sym("live-effects", p), ..], _) => Err({ pos: p, message: "use (live-effects), (live-effects http), (live-effects time), (live-effects entropy), (live-effects tcp) or (live-effects cmd)" })
		List([Sym("audio-clock", _), Sym("manual", _)], _) => Ok({ ..setup, audio_manual: Bool.True })
		List([Sym("audio-clock", p), ..], _) => Err({ pos: p, message: "(audio-clock manual) renders the playback session offline, only when a (render MS) step says so" })
		List([Sym("open-url", pos), .. as args], _) => Ok({ ..setup, asked: setup.asked.append({ op: OpenUrl(opened_url(args, pos)?), pos }) })
		List([Sym("open-files", pos), .. as args], _) => {
			paths = opened_files(args, pos)?
			if paths.times == EachSize {
				return Err({ pos, message: "setup opens the same files at every size, so give :times a count, or open them in a step" })
			}
			Ok({ ..setup, asked: setup.asked.append({ op: OpenFiles(paths), pos }) })
		}
		List([Sym("notifications", pos), Sym("allowed", _)], _) => Ok({ ..setup, asked: setup.asked.append({ op: NotificationsAre(Allowed), pos }) })
		List([Sym("notifications", pos), Sym("denied", _)], _) => Ok({ ..setup, asked: setup.asked.append({ op: NotificationsAre(Denied), pos }) })
		List([Sym("notifications", pos), ..], _) => Err({ pos, message: "(notifications allowed) or (notifications denied) says what the person decided earlier" })
		List([Sym("posted-notification", pos), .. as args], _) => {
			posted = notification(args) ? |_| { pos, message: "(posted-notification \"tag\" \"title\" \"body\") is one that macOS shows, and with (date YEAR MONTH DAY) (time HOUR MINUTE [SECOND]) one that waits" }
			Ok({ ..setup, asked: setup.asked.append({ op: PostedNotification(posted), pos }) })
		}
		List([Sym("click-notification", pos), Text(tag, _)], _) => Ok({ ..setup, asked: setup.asked.append({ op: ClickNotification({ tag, button: Body }), pos }) })
		List([Sym("click-notification", pos), Text(tag, _), Text(id, _)], _) => Ok({ ..setup, asked: setup.asked.append({ op: ClickNotification({ tag, button: Button(id) }), pos }) })
		List([Sym("click-notification", pos), ..], _) => Err({ pos, message: "(click-notification \"tag\") starts the app with a click on a notification, and (click-notification \"tag\" \"button\") with a button of it" })
		List([head, ..], _) => Err({ pos: pos_of(head), message: "unknown setup form ${show(head)}; the setup forms are worker-pool, hold-answers, initial-time, initial-time-zone, initial-region, screen-size, initial-media, local-storage, session-storage, sizes, stored-file, env, database, database-pages, live-effects, audio-clock, open-url, open-files, notifications, posted-notification and click-notification" })
		other => Err({ pos: pos_of(other), message: "a setup form is a list, such as (worker-pool 1)" })
	}

database_pages_usage : Str
database_pages_usage = "(database-pages \"name\" N) with at least 1 page"

## The rule of `Sqlite.DbName`.
database_name : Str, Spec.Pos -> Try(Str, Spec.Problem)
database_name = |name, pos| {
	bytes = name.to_utf8()
	allowed = |b| (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '-' or b == '_'
	if bytes.is_empty() or bytes.len() > 64 or !bytes.all(allowed) {
		Err({ pos, message: "the name of a database is 1 to 64 lowercase letters, digits, - and _" })
	} else {
		Ok(name)
	}
}

media_query : Str, Spec.Pos -> Try(Str, Spec.Problem)
media_query = |query, pos| {
	if query.is_empty() or query.count_utf8_bytes() > 256 {
		Err({ pos, message: "a media query must be 1 to 256 UTF-8 bytes" })
	} else {
		Ok(query)
	}
}

## The forms of the steps, one each. `(at-once STEP …)` becomes a step that
## says how many follow it without a wait, and then those. In the same way the
## step in `(select LOCATOR :while STEP)` follows the one that holds the mouse.
each_step : List(Spec.Sx) -> Try(List(Spec.Sx), Spec.Problem)
each_step = |forms| {
	var $out = List.with_capacity(forms.len())
	for form in forms {
		match form {
			List([Sym("at-once", pos), .. as inputs], range) => {
				if inputs.len() < 2 {
					return Err({ pos, message: "at-once is written (at-once STEP STEP …), with two steps or more" })
				}
				for input in inputs {
					match input {
						List([Sym(name, _), ..], _) if at_once_steps.contains(name) => {}
						_ => return Err({ pos: pos_of(input), message: "at-once holds only input of the user: ${Str.join_with(at_once_steps, ", ")}" })
					}
				}
				$out = $out.append(List([Sym("at-once", pos), Int(inputs.len().to_i64_wrap(), pos)], range)).concat(inputs)
			}
			List([Sym("select", pos), row, Sym(":while", while_pos), .. as rest], range) => {
				match rest {
					[List([Sym(name, name_pos), ..], _)] => {
						if !held_steps.contains(name) {
							return Err({ pos: name_pos, message: "select :while holds only what the app does by itself: ${Str.join_with(held_steps, ", ")}" })
						}
						$out = $out.append(List([Sym("select", pos), row, Sym(":while", while_pos)], range)).concat(rest)
					}
					_ => return Err({ pos, message: "select is written (select LOCATOR :while STEP), with one step" })
				}
			}
			_ => {
				$out = $out.append(form)
			}
		}
	}
	Ok($out)
}

held_steps : List(Str)
held_steps = ["tick-interval", "fire-timer", "advance-time", "await-work"]

at_once_steps : List(Str)
at_once_steps = ["hover", "click", "press", "select", "select-all", "deselect", "activate", "type", "fill", "drag", "wheel", "pinch"]

## The file name of a screenshot, checked where it is written.
shot_name : Str, Spec.Pos -> Try(Spec.ShotName, Spec.Problem)
shot_name = |name, pos| Spec.ShotName.from_str(name).map_err(|_| { pos, message: "a screenshot name takes 1 to 64 ASCII letters, digits, hyphens or underscores, and failure is reserved" })

step_form : Spec.Sx, U64, List(U8) -> Try(Spec.Step, Spec.Problem)
step_form = |form, number, source_bytes| {
	(parts, { pos, start, end }) = match form {
		List(xs, range) => (xs, range)
		other => return Err({ pos: pos_of(other), message: "a step is a list, such as (click (button \"+\"))" })
	}
	(head, args) = match parts {
		[Sym(name, _), .. as rest] => (name, rest)
		[other, ..] => return Err({ pos: pos_of(other), message: "a step starts with its name" })
		[] => return Err({ pos, message: "an empty step" })
	}
	usage = |shape| Err({ pos, message: "${head} is written ${shape}" })
	op = match (head, args) {
		("click", [l]) => Click(loc(l)?)
		("click", _) => return usage("(click LOCATOR)")
		("dismiss", [l]) => {
			target = loc(l)?
			match target.last() {
				Ok(part) if part.kind == "sheet" or part.kind == "popover" => Dismiss(target)
				_ => return usage("(dismiss SHEET) or (dismiss POPOVER)")
			}
		}
		("dismiss", _) => return usage("(dismiss SHEET) or (dismiss POPOVER)")
		("edit", [l, Text(s, _)]) => Edit(loc(l)?, s, Accept)
		("edit", [l, Text(s, _), Sym(":cancel", _)]) => Edit(loc(l)?, s, Cancel)
		("edit", _) => return usage("(edit LOCATOR \"text\" [:cancel])")
		("fill", [l, Text(s, _)]) => Fill(loc(l)?, s)
		("fill", _) => return usage("(fill LOCATOR \"text\")")
		("add-token", [l, Text(s, _)]) if !s.trim().is_empty() => TokenEdit(loc(l)?, Add, s)
		("remove-token", [l, Text(s, _)]) if !s.trim().is_empty() => TokenEdit(loc(l)?, Remove, s)
		("move-token", [l, Text(s, _), Int(index, _)]) if !s.trim().is_empty() and index >= 0 => TokenEdit(loc(l)?, Move(index), s)
		("add-token", _) | ("remove-token", _) => return usage("(${head} LOCATOR \"text\")")
		("move-token", _) => return usage("(move-token LOCATOR \"text\" INDEX), with tokens from 0")
		("type", [l, Text(s, _)]) => InsertText(loc(l)?, Type, s)
		("compose", [l, Text(s, _)]) => InsertText(loc(l)?, Compose, s)
		("commit", [l, Text(s, _)]) => InsertText(loc(l)?, Commit, s)
		("type", _) | ("compose", _) | ("commit", _) => return usage("(${head} LOCATOR \"text\")")
		("select-text", [l, a, b]) => SelectText(loc(l)?, scalar_offset(a)?, scalar_offset(b)?)
		("select-text", _) => return usage("(select-text LOCATOR START END)")
		("clear", [l]) => {
			target = loc(l)?
			if !["search-field", "toolbar-search"].contains(target.last().map_ok(|part| part.kind) ?? "") {
				return usage("(clear (search-field …)) or (clear (toolbar-search))")
			}
			Clear(target)
		}
		("clear", _) => return usage("(clear (search-field …)) or (clear (toolbar-search))")
		("submit", [l]) => Submit(loc(l)?)
		("submit", _) => return usage("(submit LOCATOR)")
		("toggle", [l]) => Toggle(loc(l)?)
		("toggle", _) => return usage("(toggle LOCATOR)")
		("select", [l]) => Select(loc(l)?, Plain)
		("select", [l, Sym(":command", _)]) => Select(loc(l)?, Command)
		("select", [l, Sym(":shift", _)]) => Select(loc(l)?, Shift)
		("select", [l, Sym(":while", _)]) => Select(loc(l)?, While)
		("select", _) => return usage("(select LOCATOR [:command|:shift]) or (select LOCATOR :while STEP)")
		("at-once", [Int(count, _)]) if count > 1 => AtOnce(count.to_u64_wrap())
		("select-all", []) => SelectAll
		("select-all", _) => return usage("(select-all)")
		("expand", [l]) => Disclose(loc(l)?, Expand)
		("expand", _) => return usage("(expand LOCATOR)")
		("collapse", [l]) => Disclose(loc(l)?, Collapse)
		("collapse", _) => return usage("(collapse LOCATOR)")
		("activate", [l]) => Activate(loc(l)?)
		("activate", _) => return usage("(activate LOCATOR)")
		("deselect", []) => Deselect
		("deselect", _) => return usage("(deselect)")
		("move-column", [Text(key, _), Int(index, _)]) if !key.is_empty() and index >= 0 => MoveColumn(key, index)
		("move-column", _) => return usage("(move-column \"key\" INDEX), with columns from 0")
		("press-column", [Text(key, _)]) if !key.is_empty() and !key.contains("\n") => PressColumn(key)
		("press-column", _) => return usage("(press-column \"key\")")
		("hover", [l]) => Hover(loc(l)?)
		("hover", [l, Int(x, _), Int(y, _)]) => HoverAt(loc(l)?, [x, y])
		("hover", _) => return usage("(hover LOCATOR) or (hover (surface \"label\") X Y), in points from its top-left corner")
		("choose", [Text(s, _)]) => Choose([], s)
		("choose", [l, Text(s, _)]) => Choose(loc(l)?, s)
		("choose", _) => return usage("(choose \"choice\") or (choose LOCATOR \"choice\")")
		("focus", _) => parse_focus_step(args, pos)?
		("context-menu", [l, .. as titles]) => ContextMenu(loc(l)?, menu_path(head, titles)?)
		("context-menu", _) => return usage("(context-menu LOCATOR \"item title\") with quoted submenu titles before the item, or no title to leave the menu open")
		("menu-button", [l, .. as titles]) => MenuButton(loc(l)?, menu_path(head, titles)?)
		("menu-button", _) => return usage("(menu-button LOCATOR \"item title\") with quoted submenu titles before the item, or no title to leave the menu open")
		("menu-item", [_, ..]) => MenuItem(menu_path(head, args)?)
		("menu-item", _) => return usage("(menu-item \"item title\") with quoted submenu titles before the item")
		("toolbar-menu", [l, Text(title, _)]) => ToolbarMenu(loc(l)?, title)
		("toolbar-menu", _) => return usage("(toolbar-menu LOCATOR \"item title\")")
		("menu", [Text(menu, _), Text(item, _), .. as tail]) => {
			var $path = [menu, item]
			for part in tail {
				$path = match part {
					Text(title, _) => $path.append(title)
					_ => return usage("(menu \"menu title\" \"item title\") with quoted submenu titles in between")
				}
			}
			MenuAction($path)
		}
		("menu", _) => return usage("(menu \"menu title\" \"item title\") with quoted submenu titles in between")

		("press", [Text(key, p)]) => Press({ key: spec_chord(key, p, "press")?, heard: Any })
		("press", [Text(key, p), Sym(":heard", _), Sym(b, bp)]) => Press({ key: spec_chord(key, p, "press")?, heard: Heard(boolean(b, bp)?) })
		("press", _) => return usage("(press \"cmd+n\"), optionally with :heard true or false")
		("files", [List(_, _) as l, _, ..]) => Files(loc(l)?, file_paths(args.drop_first(1), "(files LOCATOR \"path\" …)")?)
		("files", [Text(_, _), ..]) => Files([], file_paths(args, "(files \"path\" …)")?)
		("files", _) => return usage("(files \"path\" …) or (files LOCATOR \"path\" …)")
		("drop", [Text(_, _), ..]) | ("drop", [List([Sym("promise", _), ..], _), ..]) => Drop([], dropped(args)?)
		("drop", [List(_, _) as l, _, ..]) => Drop(loc(l)?, dropped(args.drop_first(1))?)
		("drop", _) => return usage(drop_usage)
		("deliver-promise", [Text(_, _), ..]) => DeliverPromise(file_paths(args, "(deliver-promise \"path\" …)")?)
		("deliver-promise", _) => return usage("(deliver-promise \"path\" …)")
		("fail-promise", [Text(_, _), ..]) => FailPromise(file_paths(args, "(fail-promise \"path\" …)")?)
		("fail-promise", _) => return usage("(fail-promise \"path\" …)")
		("stop-drop", []) => StopDrop([])
		("stop-drop", [List(_, _) as l]) => StopDrop(loc(l)?)
		("stop-drop", _) => return usage("(stop-drop) or (stop-drop LOCATOR)")
		("open-url", _) => OpenUrl(opened_url(args, pos)?)
		("open-files", _) => OpenFiles(opened_files(args, pos)?)
		("answer-notifications", [Sym("allowed", _)]) => AnswerNotifications(Allowed)
		("answer-notifications", [Sym("denied", _)]) => AnswerNotifications(Denied)
		("answer-notifications", [Sym("later", _)]) => AnswerNotifications(Later)
		("answer-notifications", _) => return usage("(answer-notifications allowed), (answer-notifications denied) or (answer-notifications later)")
		("notifications", [Sym("allowed", _)]) => NotificationsAre(Allowed)
		("notifications", [Sym("denied", _)]) => NotificationsAre(Denied)
		("notifications", _) => return usage("(notifications allowed) or (notifications denied)")
		("click-notification", [Text(tag, _)]) => ClickNotification({ tag, button: Body })
		("click-notification", [Text(tag, _), Text(id, _)]) => ClickNotification({ tag, button: Button(id) })
		("click-notification", _) => return usage("(click-notification \"tag\") or (click-notification \"tag\" \"button\")")
		("expect-notification", [_, _, _]) => ExpectNotification(notification(args) ? |_| { pos, message: "use (expect-notification \"tag\" \"title\" \"body\")" })
		("expect-notification", _) => return usage("(expect-notification \"tag\" \"title\" \"body\")")
		("expect-waiting-notification", [_, _, _, _, _]) => ExpectNotification(notification(args) ? |_| { pos, message: "use ${waiting_usage}" })
		("expect-waiting-notification", _) => return usage(waiting_usage)
		("expect-no-notification", [Text(tag, _)]) => ExpectNoNotification(tag)
		("expect-no-notification", _) => return usage("(expect-no-notification \"tag\")")
		("scratch-file", [Text(path, _)]) => ScratchFile(path)
		("scratch-file", _) => return usage("(scratch-file \"path\")")
		("rename-scratch", [Text(path, _), Text(name, _)]) => RenameScratch(path, name)
		("rename-scratch", _) => return usage("(rename-scratch \"path\" \"new name\")")
		("rewrite-scratch", [Text(path, _), Text(text, _)]) => RewriteScratch(path, text)
		("rewrite-scratch", _) => return usage("(rewrite-scratch \"path\" \"text\")")
		("fail-store", [Text(key, _), Sym("disk-full", _)]) => FailStore(key, DiskFull)
		("fail-store", [Text(key, _), Sym("unavailable", _)]) => FailStore(key, DiskUnavailable)
		("fail-store", [Text(key, _), Sym("none", _)]) => FailStore(key, NoFailure)
		("fail-store", _) => return usage("(fail-store \"key\" disk-full), (fail-store \"key\" unavailable) or (fail-store \"key\" none)")
		("save-file-at", [Text(name, _)]) => SaveFileAt(name)
		("save-file-at", _) => return usage("(save-file-at \"name\")")
		("cancel-files", []) => CancelFiles
		("cancel-files", _) => return usage("(cancel-files)")
		("folder", [Text(path, _)]) => ChooseFolder({ path, times: Count(1) })
		("folder", [Text(path, _), Sym(":times", _), Int(n, _)]) if n >= 1 and n <= most_folder_times => ChooseFolder({ path, times: Count(n.to_u64_wrap()) })
		("folder", [Text(path, _), Sym(":times", _), Sym("size", _)]) => ChooseFolder({ path, times: EachSize })
		("folder", [Text(path, _), Sym(":odd", _)]) => ChooseFolder({ path, times: Odd })
		("folder", _) => return usage("(folder \"path\"), (folder \"path\" :times N) or (folder \"path\" :odd)")
		("cancel-save-file", []) => CancelSaveFile
		("cancel-save-file", _) => return usage("(cancel-save-file)")
		("fail-save-file", [Sym("disk-full", _)]) => FailSaveFile(DiskFull)
		("fail-save-file", [Sym("access-denied", _)]) => FailSaveFile(AccessDenied)
		("fail-save-file", [Sym("unavailable", _)]) => FailSaveFile(DiskUnavailable)
		("fail-save-file", _) => return usage("(fail-save-file disk-full), (fail-save-file access-denied) or (fail-save-file unavailable)")
		("expect-saved-text", [Text(name, _), Text(text, _)]) => ExpectSavedText(name, text)
		("expect-no-saved-file", [Text(name, _)]) => ExpectNoSavedFile(name)
		("expect-no-saved-file", _) => return usage("(expect-no-saved-file \"name\")")
		("expect-saved-text", _) => return usage("(expect-saved-text \"name\" \"text\")")
		("print-to-pdf", []) => PrintToPdf(Letter)
		("print-to-pdf", [Sym(":paper", _), Sym("letter", _)]) => PrintToPdf(Letter)
		("print-to-pdf", [Sym(":paper", _), Sym("a4", _)]) => PrintToPdf(A4)
		("print-to-pdf", _) => return usage("(print-to-pdf) or (print-to-pdf :paper a4)")
		("cancel-print", []) => CancelPrint
		("cancel-print", _) => return usage("(cancel-print)")
		("fail-print", []) => FailPrint
		("fail-print", _) => return usage("(fail-print)")
		("expect-printed", [Text(title, _)]) => ExpectPrinted(title, AnyPages)
		("expect-printed", [Text(title, _), Sym(":pages", _), Int(pages, _)]) if pages >= 1 => ExpectPrinted(title, Pages(pages))
		("expect-printed", _) => return usage("(expect-printed \"title\") or (expect-printed \"title\" :pages 2)")
		("expect-page", [Int(page, _), .. as given]) if page >= 1 and !given.is_empty() => ExpectPage(page, texts(given, "(expect-page 2 \"text\" …), with whole lines or cells of the page")?)
		("expect-page", _) => return usage("(expect-page 2 \"text\" …)")
		("clipboard-busy", []) => ClipboardBusy
		("clipboard-busy", _) => return usage("(clipboard-busy)")
		("copy-files", [Text(_, _), ..]) => CopyFiles(file_paths(args, "(copy-files \"path\" …)")?)
		("copy-files", _) => return usage("(copy-files \"path\" …)")
		("copy-pictures", [.. as given, Sym(":text", _), Text(text, _)]) if text != "" and !given.is_empty() => CopyPictures(file_paths(given, pictures_usage)?, text)
		("copy-pictures", [Text(_, _), ..]) => CopyPictures(file_paths(args, pictures_usage)?, "")
		("copy-pictures", _) => return usage(pictures_usage)
		("copy-other-text", [Text(_, _)]) | ("copy-other-text", [Text(_, _), Sym(":times", _), _]) => CopyOtherText(file_paths(args, other_text_usage)?)
		("copy-other-text", _) => return usage(other_text_usage)
		("expect-clipboard", [Text(text, _)]) => ExpectClipboard(text)
		("expect-clipboard", _) => return usage("(expect-clipboard \"text\")")
		("expect-clipboard-types", given) => {
			types = given.map(
				|one| match one {
					Sym(name, _) => name
					_ => ""
				},
			)
			if (types.all(|name| clipboard_types.contains(name))) ExpectClipboardTypes(types) else return usage("(expect-clipboard-types text html png files), with only what the app copied")
		}
		("fail-open", []) => FailOpen
		("fail-open", _) => return usage("(fail-open)")
		("expect-opened", given) => ExpectOpened(texts(given, "(expect-opened \"https://example.com/\" \"file.txt\" …), with each URL and the name of each file")?)
		("expect-shown-in-finder", given) => ExpectShownInFinder(texts(given, "(expect-shown-in-finder \"file.txt\" …), with the name of each file")?)
		("close-quick-look", []) => CloseQuickLook
		("close-quick-look", _) => return usage("(close-quick-look)")
		("expect-quick-look", []) => ExpectQuickLook(Closed)
		("expect-quick-look", [Text(name, _)]) => ExpectQuickLook(Showing(name))
		("expect-quick-look", _) => return usage("(expect-quick-look \"file.pdf\"), or (expect-quick-look) for no file")
		("expect-stored-file", [Text(key, _), Text(path, _)]) => ExpectStoredFile(key, path)
		("expect-stored-file", _) => return usage("(expect-stored-file \"key\" \"path\")")
		("expect-no-stored-file", [Text(key, _)]) => ExpectNoStoredFile(key)
		("expect-no-stored-file", _) => return usage("(expect-no-stored-file \"key\")")
		("move", [Int(x, _), Int(y, _)]) => Move(x, y)
		("move", _) => return usage("(move X Y), points from the window's top-left corner")
		("leave", []) => Leave
		("leave", _) => return usage("(leave)")
		("sweep", [_, _, _, _, _, _]) => Sweep(ints(args, "(sweep X0 Y0 X1 Y1 MOVES MS)")?)
		("sweep", _) => return usage("(sweep X0 Y0 X1 Y1 MOVES MS)")
		("scroll", [Int(k, _)]) if k >= 0 => Scroll([], k)
		("scroll", [l, Int(k, _)]) if k >= 0 => Scroll(loc(l)?, k)
		("scroll", _) => return usage("(scroll ROW) or (scroll LOCATOR ROW), with rows from 0")
		("scroll-to", [l]) => ScrollTo(loc(l)?)
		("scroll-to", _) => return usage("(scroll-to LOCATOR)")
		("drag", [l, Int(x0, _), Int(y0, _), Int(x1, _), Int(y1, _)]) => Drag(loc(l)?, [x0, y0, x1, y1, 1])
		("drag", [l, Int(x0, _), Int(y0, _), Int(x1, _), Int(y1, _), Int(moves, _)]) if moves >= 1 and moves <= 10000 => Drag(loc(l)?, [x0, y0, x1, y1, moves])
		("drag", _) => return usage("(drag (surface \"label\") X0 Y0 X1 Y1) or (drag (surface \"label\") X0 Y0 X1 Y1 MOVES), in points from its top-left corner")
		("wheel", [l, Int(x, _), Int(y, _), Int(dx, _), Int(dy, _)]) => Wheel(loc(l)?, [x, y, dx, dy], Points)
		("wheel", [l, Int(x, _), Int(y, _), Int(dx, _), Int(dy, _), Sym(":lines", _)]) => Wheel(loc(l)?, [x, y, dx, dy], Lines)
		("wheel", [l, Int(x, _), Int(y, _), Int(dx, _), Int(dy, _), Sym(":flick", _)]) => Wheel(loc(l)?, [x, y, dx, dy], Flick)
		("wheel", _) => return usage("(wheel (surface \"label\") X Y DX DY), with :lines for a wheel with notches or :flick for what follows the fingers")
		("pinch", [l, Int(x, _), Int(y, _), Int(percent, _)]) if percent >= 1 => Pinch(loc(l)?, [x, y, percent])
		("pinch", _) => return usage("(pinch (surface \"label\") X Y PERCENT), where 200 is twice as large")
		("drag-divider", [l, Int(points, _)]) => DragDivider(loc(l)?, points)
		("drag-divider", _) => return usage("(drag-divider LOCATOR POINTS)")
		("drag-row", [l, List([Sym("before", _), row], _)]) => DragRow(loc(l)?, Before(loc(row)?))
		("drag-row", [l, Sym("last", _)]) => DragRow(loc(l)?, Last)
		("drag-row", [l, List([Sym("last", _), list], _)]) => DragRow(loc(l)?, LastOf(loc(list)?))
		("drag-row", _) => return usage("(drag-row ROW (before ROW)), (drag-row ROW last) or (drag-row ROW (last LIST))")
		("drag-out", [l]) => DragOut(loc(l)?, Taken)
		("drag-out", [l, Sym(":cancel", _)]) => DragOut(loc(l)?, Canceled)
		("drag-out", _) => return usage("(drag-out LOCATOR) or (drag-out LOCATOR :cancel)")
		("phase", [Text(s, _)]) => Phase(s)
		("phase", _) => return usage("(phase \"name\")")
		("stats", []) => Stats
		("stats", _) => return usage("(stats)")
		("window", []) => Window
		("screenshot", [Text(name, p)]) => Screenshot({ name: shot_name(name, p)?, look: Active })
		("screenshot", [Text(name, p), Sym(":inactive", _)]) => Screenshot({ name: shot_name(name, p)?, look: Inactive })
		("screenshot", _) => return Err({ pos, message: "use (screenshot \"name\") or (screenshot \"name\" :inactive) to save a PNG of the window" })
		("window", _) => return usage("(window)")
		("wait", [Int(ms, _)]) if ms >= 0 => Wait(ms)
		("wait", _) => return usage("(wait MS)")
		("reload", []) => Reload
		("reload", _) => return usage("(reload)")
		("close-window", []) => CloseWindow([])
		("close-window", [l]) => CloseWindow(window_loc(l)?)
		("close-window", _) => return usage("(close-window (window \"Title\")), or (close-window) when there is one window")
		("activate-window", [l]) => ActivateWindow(window_loc(l)?)
		("activate-window", _) => return usage("(activate-window (window \"Title\"))")
		("merge-windows", []) => MergeWindows
		("merge-windows", _) => return usage("(merge-windows)")
		("move-tab-to-window", [l]) => MoveTabToWindow(window_loc(l)?)
		("move-tab-to-window", _) => return usage("(move-tab-to-window (window \"Title\"))")
		("reopen", []) => Reopen
		("reopen", _) => return usage("(reopen)")
		("expect-window", [Sym("visible", _)]) => ExpectWindow([], Visible)
		("expect-window", [Sym("hidden", _)]) => ExpectWindow([], Hidden)
		("expect-window", [l, Sym("visible", _)]) => ExpectWindow(window_loc(l)?, Visible)
		("expect-window", [l, Sym("hidden", _)]) => ExpectWindow(window_loc(l)?, Hidden)
		("expect-window", _) => return usage("(expect-window (window \"Title\") visible) or hidden, without the window when there is one")
		("quit", []) => Quit
		("quit", _) => return usage("(quit)")
		("expect-exit", []) => ExpectExit
		("expect-exit", _) => return usage("(expect-exit)")
		("expect-dump", [tree]) => ExpectDump(tree_of(tree, "window")?)
		("expect-dump", _) => return usage("(expect-dump (window …)), or (expect-dump _) for `test --update` to fill in")
		("expect-menu-bar", [Sym(":contains", _), tree]) => {
			menus = Spec.parse_menu_bar(tree)?
			if menus.is_empty() {
				return usage("(expect-menu-bar :contains (menu-bar (menu \"title\" …))) needs at least one menu")
			}
			ExpectMenuBar({ tree: Contains(menus), pos: pos_of(tree) })
		}
		("expect-menu-bar", [tree]) => ExpectMenuBar(menu_expected(tree)?)
		("expect-menu-bar", _) => return usage("(expect-menu-bar (menu-bar …)), or (expect-menu-bar _) for `test --update` to fill in")
		("expect-tree", [l, tree]) => {
			located = loc(l)?
			kind = if (located.last().map_ok(|part| part.kind) == Ok("window")) "window" else ""
			ExpectTree(located, tree_of(tree, kind)?)
		}
		("expect-tree", _) => return usage("(expect-tree LOCATOR (kind …))")
		("expect-accessible", [l, first, .. as rest]) => ExpectAccessible(loc(l)?, accessible_check([first].concat(rest))?)
		("expect-accessible", _) => return usage("(expect-accessible LOCATOR :role ROLE …), with at least one property")
		("expect-accessibility", [tree]) => ExpectAccessibility(accessibility_expected(tree)?)
		("expect-accessibility", _) => return usage("(expect-accessibility (window …)), or (expect-accessibility _) for `test --update` to fill in")
		("expect-visible", [l]) => ExpectVisible(loc(l)?)
		("expect-visible", _) => return usage("(expect-visible LOCATOR)")
		("expect-absent", [l]) => ExpectAbsent(loc(l)?)
		("expect-absent", _) => return usage("(expect-absent LOCATOR)")
		("expect-tokens", [l, .. as values]) => ExpectTokenList(loc(l)?, Tokens, texts(values, "(expect-tokens LOCATOR \"token\" …)")?)
		("expect-completions", [l, .. as values]) => ExpectTokenList(loc(l)?, Completions, texts(values, "(expect-completions LOCATOR \"completion\" …)")?)
		("expect-tokens", _) | ("expect-completions", _) => return usage("(${head} LOCATOR \"text\" …)")
		("expect-text-range", [l, a, b]) => ExpectTextRange(loc(l)?, scalar_offset(a)?, scalar_offset(b)?)
		("expect-text-range", _) => return usage("(expect-text-range LOCATOR START END)")
		("expect-text", [l, Text(s, _)]) => {
			target = loc(l)?
			if target.last().map_ok(|part| part.kind) == Ok("secure-field") {
				return Err({ pos, message: "A secure field never exposes its text, so use expect-tree to check :filled." })
			}
			ExpectText(target, s)
		}
		("expect-text", _) => return usage("(expect-text LOCATOR \"text\")")
		("expect-checked", [l, Sym(state, p)]) => {
			if !["true", "false", "mixed"].contains(state) {
				return Err({ pos: p, message: "expected true, false or mixed, saw ${state}" })
			}
			ExpectChecked(loc(l)?, state)
		}
		("expect-checked", _) => return usage("(expect-checked LOCATOR true|false|mixed)")
		("expect-expanded", [l, Sym(b, bp)]) => ExpectExpanded(loc(l)?, boolean(b, bp)?)
		("expect-expanded", _) => return usage("(expect-expanded LOCATOR true|false)")
		("expect-selected", [l, Sym(b, bp)]) => ExpectSelected(loc(l)?, boolean(b, bp)?)
		("expect-selected", _) => return usage("(expect-selected LOCATOR true|false)")
		("expect-sort", [Text("", _)]) => ExpectSort(Unsorted)
		("expect-sort", [Text(key, _), Sym(direction, _)]) if !key.is_empty() and !key.contains("\n") and (direction == "ascending" or direction == "descending") =>
			ExpectSort(Sorted(key, direction))
		("expect-sort", _) => return usage("(expect-sort \"key\" ascending|descending) or (expect-sort \"\")")
		("expect-split", [l, Sym(":primary", _), Int(points, _)]) if points >= 0 => ExpectSplit(loc(l)?, Primary(points))
		("expect-split", [l, Sym(":collapsed", _), Sym(state, _)]) if ["expanded", "first", "second"].contains(state) => ExpectSplit(loc(l)?, Collapsed(state))
		("expect-split", _) => return usage("(expect-split LOCATOR :primary POINTS) with nonnegative whole points or (expect-split LOCATOR :collapsed expanded|first|second)")
		("expect-disabled", [l, Sym(b, bp)]) => ExpectDisabled(loc(l)?, boolean(b, bp)?)
		("expect-disabled", _) => return usage("(expect-disabled LOCATOR true)")
		("expect-focused", [l]) => ExpectFocused(loc(l)?)
		("expect-focused", _) => return usage("(expect-focused LOCATOR)")
		("expect-tab-order", _) => ExpectTabOrder(locators(args, { pos, least: 1, message: "expect-tab-order takes at least one locator" })?)
		("expect-aligned", _) => ExpectAligned(locators(args, { pos, least: 2, message: "expect-aligned takes at least two locators" })?)
		("expect-announcement", [Int(n, _), Text(text, _)]) if n >= 1 => ExpectAnnouncement(n, text, Polite)
		("expect-announcement", [Int(n, _), Text(text, _), Sym(":politeness", _), Sym("polite", _)]) if n >= 1 =>
			ExpectAnnouncement(n, text, Polite)
		("expect-announcement", [Int(n, _), Text(text, _), Sym(":politeness", _), Sym("assertive", _)]) if n >= 1 =>
			ExpectAnnouncement(n, text, Assertive)
		("expect-announcement", _) => return usage("(expect-announcement NUMBER \"text\" :politeness polite-or-assertive), with NUMBER at least 1")
		("expect-announcements", [Int(count, _)]) if count >= 0 => ExpectAnnouncements(count)
		("expect-announcements", _) => return usage("(expect-announcements COUNT), with COUNT at least 0")
		("expect-workers", [_, ..]) => ExpectWorkers(named_counts(args, Spec.worker_fields, "worker count", "expect-workers takes :name COUNT pairs, such as :answered 8")?)
		("expect-workers", _) => return usage("(expect-workers :answered 8 …)")
		("expect-handles", [_, ..]) => ExpectHandles(named_counts(args, Spec.handle_kinds, "kind of handle", "expect-handles takes :kind COUNT pairs, such as :file 0")?)
		("expect-handles", _) => return usage("(expect-handles :file 0)")
		("stub-http", [Text(_, _), .. as rest]) => StubHttp(stub(rest, { url: "", status: 200, body: Body(""), headers: [] })?)
		("stub-http", _) => return usage("(stub-http \"label\" :status 200 :body \"…\") or :file \"path\" for the body, whose bytes come :times N over, optionally with :url \"…\" and :headers ((\"name\" \"value\") …)")
		("fail-http", [Text(_, _), Sym(":kind", _), Sym(kind, _)]) if Spec.http_failures.contains(kind) => FailHttp(kind)
		("fail-http", _) => return usage("(fail-http \"label\" :kind KIND), with one of ${Str.join_with(Spec.http_failures, ", ")}")
		("http-progress", [Int(n, _), Sym(direction, _), Int(bytes, _), Int(total, _)]) if n >= 1 and (direction == "download" or direction == "upload") and bytes >= 0 and total >= 0 => HttpProgress({ number: n, direction, bytes, total: total.to_str() })
		("http-progress", [Int(n, _), Sym(direction, _), Int(bytes, _), Sym("unknown", _)]) if n >= 1 and (direction == "download" or direction == "upload") and bytes >= 0 => HttpProgress({ number: n, direction, bytes, total: "unknown" })
		("http-progress", _) => return usage("(http-progress N download|upload BYTES TOTAL|unknown), counting effects from 1 and bytes from 0")
		("run-effect", [Int(n, _)]) if n >= 1 => RunEffect(n)
		("run-effect", _) => return usage("(run-effect N), N counting the effects the app issued from 1")
		("tick-interval", [Int(ms, _)]) if ms >= 1 => TickInterval(ms)
		("tick-interval", _) => return usage("(tick-interval MS), an interval's period")
		("fire-timer", [Int(ms, _)]) if ms >= 0 => FireTimer(ms)
		("fire-timer", _) => return usage("(fire-timer MS), a timer's delay")
		("advance-time", [Int(ms, _)]) if ms >= 0 => AdvanceTime(ms)
		("advance-time", [Int(ms, _), Sym(":computing", _), Int(computing, _)]) if ms >= 0 and computing >= 1 => AdvanceWhile({ ms, computing })
		("advance-time", _) => return usage("(advance-time MS) or (advance-time MS :computing N), where MS is a non-negative 64-bit integer and N counts the jobs that compute, from 1")
		("hold-answers", []) => HoldAnswers
		("database-pages", [Text(name, at), Int(pages, _)]) if pages >= 1 => DatabasePages(database_name(name, at)?, pages)
		("database-pages", _) => return usage(database_pages_usage)
		("hold-answers", _) => return usage("(hold-answers)")
		("await-work", []) => AwaitWork
		("await-work", [Int(n, _)]) if n >= 1 => AwaitAnswer(n)
		("await-work", [Sym(":computing", _), Int(n, _)]) if n >= 1 => AwaitComputing(n)
		("await-work", _) => return usage("(await-work), (await-work N), N counting the held requests from 1, or (await-work :computing N), N counting the jobs that compute from 1")
		("set-media", [Text(query, qp), Sym(value, bp)]) => SetMedia(media_query(query, qp)?, boolean(value, bp)?)
		("set-media", _) => return usage("(set-media \"QUERY\" true|false)")
		("set-region", [Text(name, _)]) if !name.is_empty() => SetRegion(name)
		("set-region", _) => return usage("(set-region \"NAME\"), with a language and a region, such as \"de-DE\"")
		("expect-media-subscriptions", [Text(query, qp), Int(count, _)]) if count >= 0 => ExpectMediaSubscriptions(media_query(query, qp)?, count)
		("expect-media-subscriptions", _) => return usage("(expect-media-subscriptions \"QUERY\" COUNT), with a non-negative count")
		("expect-pending-effects", [Int(n, _)]) if n >= 0 => ExpectPendingEffects(n)
		("expect-pending-effects", _) => return usage("(expect-pending-effects N)")
		("expect-waiting-effects", [Int(n, _)]) if n >= 0 => ExpectWaitingEffects(n)
		("expect-waiting-effects", _) => return usage("(expect-waiting-effects N)")
		("expect-interval", [Int(ms, _), Int(n, _)]) if ms >= 1 and n >= 0 => ExpectInterval(ms, n)
		("expect-interval", _) => return usage("(expect-interval MS N), N live intervals of that period")
		("expect-request", [Int(n, _), .. as rest]) if n >= 1 => ExpectRequest(n, request_pairs(rest)?)
		("expect-request", _) => return usage("(expect-request N :method \"GET\" :url \"…\"), with any of :method, :url, :body, :file, :size and :timeout")
		("expect-cancelled", [Int(n, _)]) if n >= 1 => ExpectEffectState(n, "cancelled")
		("expect-cancelled", _) => return usage("(expect-cancelled N)")
		("expect-denied", [Int(n, _)]) if n >= 1 => ExpectEffectState(n, "denied")
		("expect-denied", _) => return usage("(expect-denied N)")
		("expect-work", [_, ..]) => {
			var $rules = List.with_capacity(args.len())
			for clause in args {
				$rules = $rules.append(work_rule(clause, pos)?)
			}
			ExpectWork($rules)
		}
		("expect-work", _) => return usage("(expect-work (COUNTER BOUND N) …), with at least one bound")
		("expect-growth", [Sym("constant", _), .. as clauses]) => ExpectGrowth(Constant(own_limits(clauses, EverySize)?))
		("expect-growth", [Sym("linear", _), .. as clauses]) => ExpectGrowth(Linear(own_limits(clauses, EachOfSize)?))
		("expect-growth", _) => return usage("(expect-growth constant) or (expect-growth linear). For a count that depends on chance the first takes (COUNTER <= N), and the second (COUNTER <= N :times size)")
		("mark-metrics", []) => MarkMetrics
		("mark-metrics", _) => return usage("(mark-metrics)")
		("expect-metric-delta", [Sym(name, np), Int(n, _)]) if n >= 0 => ExpectMetricDelta(metric_name(name, np)?, n)
		("expect-metric-delta", _) => return usage("(expect-metric-delta METRIC N)")
		("expect-metric-delta-at-most", [Sym(name, np), Int(n, bp)]) if n >= 0 => ExpectMetricDeltaAtMost(metric_name(name, np)?, n, bp)
		("expect-metric-delta-at-most", _) => return usage("(expect-metric-delta-at-most METRIC N)")
		("expect-allocations-at-most", _) => match caps(args) {
			Ok(limits) => ExpectAllocationsAtMost(limits)
			Err(BadCaps) => return usage("(expect-allocations-at-most N), with :dev N after it or alone for a dev build")
		}
		("expect-allocated-bytes-at-most", _) => match caps(args) {
			Ok(limits) => ExpectAllocatedBytesAtMost(limits)
			Err(BadCaps) => return usage("(expect-allocated-bytes-at-most N), with :dev N after it or alone for a dev build")
		}
		("expect-no-new-live-allocations", []) => ExpectNoNewLiveAllocations
		("expect-no-new-live-allocations", _) => return usage("(expect-no-new-live-allocations)")
		("frame", []) => Frame(-1)
		("frame", [Int(ms, _)]) if ms >= 0 => Frame(ms)
		("frame", _) => return usage("(frame) or (frame MS): the frame clock on by MS (a 60 Hz refresh if none), and one frame for each display-paced surface")
		("frame-clock", [Sym(c, _)]) if c == "manual" or c == "display" => FrameClock(c)
		("frame-clock", _) => return usage("(frame-clock manual) or (frame-clock display)")
		("step-source", [Text(name, _)]) => StepSource(name, 1)
		("step-source", [Text(name, _), Int(n, _)]) if n >= 1 => StepSource(name, n)
		("step-source", _) => return usage("(step-source \"synthetic.wave\") or (step-source \"synthetic.wave\" N)")
		("repaint", []) => Repaint
		("repaint", _) => return usage("(repaint)")
		("window-size", [Int(w, _), Int(h, _)]) if w >= 1 and h >= 1 => WindowSize(w, h)
		("window-size", _) => return usage("(window-size W H), the window's content size in points")
		("move-window", [Int(x, _), Int(y, _)]) if x >= -2147483648 and x <= 2147483647 and y >= -2147483648 and y <= 2147483647 => MoveWindow(x, y)
		("move-window", _) => return usage("(move-window X Y), two signed 32-bit coordinates in points from the primary screen's top left")
		("set-window-state", [Sym(state, _)]) if ["normal", "minimized", "zoomed", "full-screen"].contains(state) => SetWindowState(state)
		("set-window-state", _) => return usage("(set-window-state STATE), where STATE is normal, minimized, zoomed or full-screen")
		("screen-size", [Int(w, _), Int(h, _)]) if w >= 1 and h >= 1 => ScreenSize(w, h)
		("screen-size", _) => return usage("(screen-size W H), the most content the window has room for, in points, as on a screen that size")
		("renderer", [Sym(r, _)]) if r == "metal" or r == "cg" or r == "auto" => Renderer(r)
		("renderer", _) => return usage("(renderer metal), (renderer cg) or (renderer auto)")
		("require-metal", []) => RequireMetal
		("require-metal", _) => return usage("(require-metal), which ends the spec, as not run, on a Mac without a Metal device")
		("require-slices", []) => RequireSlices
		("require-slices", _) => return usage("(require-slices), which ends the spec, as not run, on a Mac where jobs do not give way after a slice")
		("bench-surfaces", [Int(n, _)]) if n >= 1 => BenchSurfaces(n)
		("bench-surfaces", _) => return usage("(bench-surfaces N), N frames a size with each renderer, reported and never judged")
		("expect-probe", [l, Int(x, _), Int(y, _), .. as rest]) if x >= 0 and y >= 0 => {
			want = report_pairs(head, rest)?
			if want.any(|w| !(I64.from_str(w.value).map_ok(|n| n >= 0 and n <= 100) ?? Bool.False)) {
				return usage("(expect-probe (surface \"label\") X Y :r 100 :g 0 :b 0 :a 100 :tolerance 2), each value a whole percentage from 0 to 100")
			}
			ExpectProbe(loc(l)?, x, y, want)
		}
		("expect-probe", _) => return usage("(expect-probe (surface \"label\") X Y :r 100 :g 0 :b 0 :a 100), X and Y in points from its top-left corner")
		("expect-surfaces", [_, ..]) => ExpectSurfaces(report_pairs(head, args)?)
		("expect-surfaces", _) => return usage("(expect-surfaces :shown 1 :ticking 1 :time \"200.0\")")
		("render", [Int(ms, _)]) if ms >= 1 => Render(ms)
		("render", _) => return usage("(render MS), with (audio-clock manual)")
		("increment", [l]) => Increment(loc(l)?)
		("increment", _) => return usage("(increment LOCATOR)")
		("decrement", [l]) => Decrement(loc(l)?)
		("decrement", _) => return usage("(decrement LOCATOR)")
		("slide", [l, Int(v, _)]) => Slide(loc(l)?, v)
		("slide", _) => return usage("(slide LOCATOR VALUE), as a drag ending there would leave a slider or editable level")
		("set-date", _) | ("expect-date", _) | ("set-time", _) | ("expect-time", _) => parse_picker(head, args, pos)?
		("pick", [l, Text(hex, hp)]) => {
			if hex.to_utf8().len() != 6 or !hex.to_utf8().all(|b| (b >= '0' and b <= '9') or (b >= 'a' and b <= 'f') or (b >= 'A' and b <= 'F')) {
				return Err({ pos: hp, message: "a colour must be six hexadecimal digits, such as \"ff9500\"" })
			}
			located = loc(l)?
			if !(located.last().map_ok(|part| part.kind == "color-well") ?? Bool.False) {
				return usage("(pick (color-well \"Label\") \"ff9500\")")
			}
			Pick(located, hex)
		}
		("pick", _) => return usage("(pick (color-well \"Label\") \"ff9500\")")
		("stall-analysis", [Sym(b, bp)]) => StallAnalysis(boolean(b, bp)?)
		("stall-analysis", _) => return usage("(stall-analysis true) or (stall-analysis false)")
		("expect-audio-status", [_, ..]) => ExpectAudioStatus(report_pairs(head, args)?)
		("expect-audio-status", _) => return usage("(expect-audio-status :state \"Playing\" :position 200 …)")
		("expect-tone", [Int(hz, _), Int(db, _)]) if hz >= 1 => ExpectTone(hz, db.to_str())
		("expect-tone", [Int(hz, _), Sym("silent", _)]) if hz >= 1 => ExpectTone(hz, "silent")
		("expect-tone", _) => return usage("(expect-tone HZ DBFS) or (expect-tone HZ silent), the HZ component of the last render's output")
		("expect-eq", [_, ..]) => ExpectEq(report_pairs(head, args)?)
		("expect-eq", _) => return usage("(expect-eq :bypass false :preamp 0 :bands \"0 0 0 0 0 0 0 0 0 0\" :volume 100)")
		("expect-snapshot", [_, ..]) => ExpectSnapshot(report_pairs(head, args)?)
		("expect-snapshot", _) => return usage("(expect-snapshot :at \"267.0\" :rate 44100 :rms -20 …)")
		("expect-history", [_, ..]) => ExpectHistory(report_pairs(head, args)?)
		("expect-history", _) => return usage("(expect-history :count 5 :current true …)")
		("expect-sources", [_, ..]) => ExpectSources(report_pairs(head, args)?)
		("expect-sources", _) => return usage("(expect-sources :level \"0.67\" …)")
		("require-av-timing", []) => RequireAvTiming
		("require-av-timing", _) => return usage("(require-av-timing), which ends the spec, as not run, unless ROC_AV_TIMING=1 asks for real-clock timing")
		("mark-av-timing", []) => MarkAvTiming
		("mark-av-timing", _) => return usage("(mark-av-timing), which starts the timing report again from now")
		("expect-av-offset", [_, ..]) => ExpectAvOffset(report_pairs(head, args)?)
		("expect-av-offset", _) => return usage("(expect-av-offset :mean-within 30 :p95-within 45 :lead-at-most 15), in milliseconds")
		("expect-frame-pacing", [_, ..]) => ExpectFramePacing(report_pairs(head, args)?)
		("expect-frame-pacing", _) => return usage("(expect-frame-pacing :dropped-at-most 3 :p99-at-most 25)")
		_ => return Err({ pos, message: "unknown step ${head}; the steps are ${Str.join_with(Spec.step_names, ", ")}" })
	}

	## Keep the literal only in the operation that drives the edit. Work
	## failures and observed specs both quote this display text.
	text = match op {
		InsertText(target, _, _) if target.last().map_ok(|part| part.kind) == Ok("secure-field") => "(${head} (secure-field) \"[redacted]\")"
		Fill(target, _) if target.last().map_ok(|part| part.kind) == Ok("secure-field") => "(fill (secure-field) \"[redacted]\")"
		_ => Str.from_utf8_lossy(source_bytes.sublist({ start, len: end - start }))
	}
	Ok({ number, pos, op, text })
}

## Scalar offsets on the spec wire are unsigned decimal integers, including zero.
scalar_offset : Spec.Sx -> Try(U64, Spec.Problem)
scalar_offset = |part| {
	problem = { pos: pos_of(part), message: "A text offset must be a nonnegative decimal integer that fits in a U64." }
	match part {
		Int(n, _) if n >= 0 => Ok(n.to_u64_wrap())
		Sym(s, _) if decimal(s) => U64.from_str(s).map_err(|_| problem)
		_ => Err(problem)
	}
}

parse_focus_step : List(Spec.Sx), Spec.Pos -> Try(Spec.Op, Spec.Problem)
parse_focus_step = |args, pos|
	match args {
		[target] => Ok(Focus(loc(target)?))
		_ => Err({ pos, message: "focus is written (focus LOCATOR)" })
	}

## The titles on the way to an item, its own last.
menu_path : Str, List(Spec.Sx) -> Try(List(Str), Spec.Problem)
menu_path = |head, titles| {
	var $path = List.with_capacity(titles.len())
	for part in titles {
		$path = match part {
			Text(title, _) if !title.is_empty() => $path.append(title)
			_ => return Err({ pos: pos_of(part), message: "a ${head} path needs non-empty quoted item and submenu titles" })
		}
	}
	Ok($path)
}

locators : List(Spec.Sx), { pos : Spec.Pos, least : U64, message : Str } -> Try(List(Spec.Loc), Spec.Problem)
locators = |args, { pos, least, message }| {
	if args.len() < least {
		return Err({ pos, message })
	}
	var $targets = List.with_capacity(args.len())
	for target in args {
		$targets = $targets.append(loc(target)?)
	}
	Ok($targets)
}

check_description : Str -> Str
check_description = |word| match word {
	"true" => "checked"
	"false" => "unchecked"
	_ => word
}

boolean : Str, Spec.Pos -> Try(Bool, Spec.Problem)
boolean = |word, pos|
	match word {
		"true" => Ok(Bool.True)
		"false" => Ok(Bool.False)
		_ => Err({ pos, message: "expected true or false, not ${word}" })
	}

texts : List(Spec.Sx), Str -> Try(List(Str), Spec.Problem)
texts = |args, shape| {
	var $out = []
	for arg in args {
		match arg {
			Text(s, _) => {
				$out = $out.append(s)
			}
			other => return Err({ pos: pos_of(other), message: "expected a string here: ${shape}" })
		}
	}
	Ok($out)
}

## A URL has a scheme, which `macos.json` has to declare.
opened_url : List(Spec.Sx), Spec.Pos -> Try(Str, Spec.Problem)
opened_url = |args, pos| match args {
	[Text(text, _)] if Spec.scheme(text) != Err(NoScheme) => Ok(text)
	_ => Err({ pos, message: "(open-url \"SCHEME:…\") takes one URL" })
}

waiting_usage : Str
waiting_usage = "(expect-waiting-notification \"tag\" \"title\" \"body\" (date YEAR MONTH DAY) (time HOUR MINUTE [SECOND]))"

notification : List(Spec.Sx) -> Try(Spec.Notification, [NotANotification])
notification = |args| match args {
	[Text("", _), ..] | [_, Text("", _), ..] => Err(NotANotification)
	[Text(tag, _), Text(title, _), Text(body, _)] => Ok({ tag, title, body, state: Shown })
	[Text(tag, _), Text(title, _), Text(body, _), List([Sym("date", _), Int(year, _), Int(month, _), Int(day, _)], _), List([Sym("time", _), Int(hour, _), Int(minute, _), .. as rest], _)] => {
		second = match rest {
			[] => 0
			[Int(value, _)] => value
			_ => return Err(NotANotification)
		}
		within = |value, low, high| value >= low and value <= high
		if within(month, 1, 12) and within(day, 1, 31) and within(hour, 0, 23) and within(minute, 0, 59) and within(second, 0, 59) {
			Ok({ tag, title, body, state: Waiting({ year, month, day, second: hour * 3600 + minute * 60 + second }) })
		} else {
			Err(NotANotification)
		}
	}
	_ => Err(NotANotification)
}

## A notification as the host takes and reports it, before its texts are escaped.
notification_fields : Spec.Notification -> List(Str)
notification_fields = |{ tag, title, body, state }| [tag, title, body].concat(
	match state {
		Shown => []
		Waiting({ year, month, day, second }) => [year, month, day, second].map(|number| number.to_str())
	},
)

opened_files : List(Spec.Sx), Spec.Pos -> Try(Spec.Paths, Spec.Problem)
opened_files = |args, pos| match args {
	[Text(_, _), ..] => file_paths(args, "(open-files \"path\" …)")
	_ => Err({ pos, message: "(open-files \"path\" …) takes the files that the person opens with the app" })
}

## Paths, all of them given `:times` over when the step ends with it.
file_paths : List(Spec.Sx), Str -> Try(Spec.Paths, Spec.Problem)
file_paths = |args, shape| {
	{ given, times } = how_often(args, shape)?
	Ok({ once: texts(given, shape)?, times })
}

how_often : List(Spec.Sx), Str -> Try({ given : List(Spec.Sx), times : [Count(U64), EachSize] }, Spec.Problem)
how_often = |args, shape| match args {
	[.. as given, Sym(":times", pos), count] => match count {
		Int(n, _) if n >= 1 and n <= most_times => Ok({ given, times: Count(n.to_u64_wrap()) })
		Sym("size", _) => Ok({ given, times: EachSize })
		_ => Err({ pos, message: ":times takes a count from 1 to ${most_times.to_str()}, or size: ${shape}" })
	}
	_ => Ok({ given: args, times: Count(1) })
}

other_text_usage : Str
other_text_usage = "(copy-other-text \"text\") or (copy-other-text \"text\" :times N)"

pictures_usage : Str
pictures_usage = "(copy-pictures \"path\" …) or (copy-pictures \"path\" … :text \"text\")"

drop_usage : Str
drop_usage = "(drop \"path\" (promise \"path\") …) or (drop LOCATOR \"path\" (promise \"path\") …)"

## What is dropped: files, and files that the other app still has to write.
dropped : List(Spec.Sx) -> Try({ once : List([File(Str), Promise(Str)]), times : [Count(U64), EachSize] }, Spec.Problem)
dropped = |args| {
	{ given, times } = how_often(args, drop_usage)?
	var $once = []
	for thing in given {
		match thing {
			Text(path, _) => {
				$once = $once.append(File(path))
			}
			List([Sym("promise", _), Text(path, _)], _) => {
				$once = $once.append(Promise(path))
			}
			other => return Err({ pos: pos_of(other), message: "expected a path or (promise \"path\") here: ${drop_usage}" })
		}
	}
	Ok({ once: $once, times })
}

most_times : I64
most_times = 10_000

## The host fills a folder itself, so its size is in no list of paths.
most_folder_times : I64
most_folder_times = 100_000

most_times_of : Spec.Op -> I64
most_times_of = |op| match op {
	ChooseFolder(_) => most_folder_times
	_ => most_times
}

gives_each_size : Spec.Step -> Bool
gives_each_size = |step| match step.op {
	Files(_, { times: EachSize, .. }) | Drop(_, { times: EachSize, .. }) | OpenFiles({ times: EachSize, .. }) | CopyFiles({ times: EachSize, .. }) | CopyPictures({ times: EachSize, .. }, _) | CopyOtherText({ times: EachSize, .. }) | DeliverPromise({ times: EachSize, .. }) | FailPromise({ times: EachSize, .. }) | ChooseFolder({ times: EachSize, .. }) | StubHttp({ body: BodyFile({ times: EachSize, .. }), .. }) => Bool.True
	_ => Bool.False
}

op_at_size : Spec.Op, I64 -> Spec.Op
op_at_size = |op, size| match op {
	Files(at, { once, times: EachSize }) => Files(at, { once, times: Count(size.to_u64_wrap()) })
	Drop(at, { once, times: EachSize }) => Drop(at, { once, times: Count(size.to_u64_wrap()) })
	OpenFiles({ once, times: EachSize }) => OpenFiles({ once, times: Count(size.to_u64_wrap()) })
	DeliverPromise({ once, times: EachSize }) => DeliverPromise({ once, times: Count(size.to_u64_wrap()) })
	FailPromise({ once, times: EachSize }) => FailPromise({ once, times: Count(size.to_u64_wrap()) })
	CopyFiles({ once, times: EachSize }) => CopyFiles({ once, times: Count(size.to_u64_wrap()) })
	CopyPictures({ once, times: EachSize }, text) => CopyPictures({ once, times: Count(size.to_u64_wrap()) }, text)
	CopyOtherText({ once, times: EachSize }) => CopyOtherText({ once, times: Count(size.to_u64_wrap()) })
	ChooseFolder({ path, times: EachSize }) => ChooseFolder({ path, times: Count(size.to_u64_wrap()) })
	StubHttp({ body: BodyFile({ path, times: EachSize }), url, status, headers }) => StubHttp({ url, status, headers, body: BodyFile({ path, times: Count(size.to_u64_wrap()) }) })
	_ => op
}

## Each thing of a drop, as what it is and its path.
every_dropped : { once : List([File(Str), Promise(Str)]), times : [Count(U64), EachSize] } -> List(Str)
every_dropped = |{ once, times }| every_path({
	once: once.join_map(
		|thing| match thing {
			File(path) => ["file", path]
			Promise(path) => ["promise", path]
		},
	),
	times,
})

every_path : Spec.Paths -> List(Str)
every_path = |{ once, times }| match times {
	Count(n) => List.repeat(once, n).join_map(|again| again)
	EachSize => once
}

ints : List(Spec.Sx), Str -> Try(List(I64), Spec.Problem)
ints = |args, shape| {
	var $out = []
	for arg in args {
		match arg {
			Int(n, _) => {
				$out = $out.append(n)
			}
			other => return Err({ pos: pos_of(other), message: "expected a whole number here: ${shape}" })
		}
	}
	Ok($out)
}

## Whether the counts that a step names are among the `name COUNT` lines. A
## field that ends in `-at-most` bounds the count named before it.
counts_match : List({ field : Str, count : I64 }), List(Str), Str -> Try({}, Str)
counts_match = |counts, lines, what| {
	seen_counts = lines.keep_oks(
		|line|
			match line.split_on(" ") {
				[field, n] => I64.from_str(n).map_ok(|count| { field, count }).map_err(|_| NotACount)
				_ => Err(NotACount)
			},
	)
	counted = |field| field.drop_suffix("-at-most")
	wrong = counts.keep_if(
		|want|
			match seen_counts.find_first(|s| s.field == counted(want.field)) {
				Ok(seen) => if (want.field.ends_with("-at-most")) seen.count > want.count else seen.count != want.count
				Err(_) => Bool.True
			},
	)
	if wrong.is_empty() {
		Ok({})
	} else {
		shown = |list| Str.join_with(list.map(|{ field, count }| ":${field} ${count.to_str()}"), " ")
		saw = seen_counts.keep_if(|s| wrong.any(|w| counted(w.field) == s.field))
		Err("expected ${what} ${shown(wrong)}, saw ${shown(saw)}")
	}
}

named_counts : List(Spec.Sx), List(Str), Str, Str -> Try(List({ field : Str, count : I64 }), Spec.Problem)
named_counts = |args, names, what, shape| {
	var $remaining = args
	var $counts = []
	while Bool.True {
		match $remaining {
			[Sym(key, kp), Int(n, _), .. as rest] if key.starts_with(":") => {
				field = key.drop_prefix(":")
				if !names.contains(field) {
					return Err({ pos: kp, message: "unknown ${what} ${key}; they are ${Str.join_with(names.map(|f| ":${f}"), ", ")}" })
				}
				$counts = $counts.append({ field, count: n })
				$remaining = rest
			}
			[other, ..] => return Err({ pos: pos_of(other), message: shape })
			[] => return Ok($counts)
		}
	}
}

metric_name : Str, Spec.Pos -> Try(Str, Spec.Problem)
metric_name = |name, pos|
	if Spec.metric_names.any(|m| m.name == name) or Spec.heap_metrics.contains(name) {
		Ok(name)
	} else {
		Err({ pos, message: "unknown metric ${name}; the metrics are ${Str.join_with(Spec.heap_metrics.concat(Spec.metric_names.map(|m| m.name)), ", ")}" })
	}

## The little-endian number of `size` bytes at `at`; 0 past the end.
le : List(U8), U64, U64 -> U64
le = |bytes, at, size| bytes.drop_first(at).take_first(size).fold({ n: 0, shift: 0 }, |acc, b| { n: acc.n + b.to_u64().shl_wrap(acc.shift), shift: acc.shift + 8 }).n

## A staged HTTP answer's keywords.
stub : List(Spec.Sx), Spec.Stub -> Try(Spec.Stub, Spec.Problem)
stub = |args, initial| {
	var $remaining = args
	var $acc = initial
	while Bool.True {
		match $remaining {
			[] => return Ok($acc)
			[Sym(":url", _), Text(url, _), .. as rest] => {
				$acc = { ..$acc, url }
				$remaining = rest
			}
			[Sym(":status", _), Int(status, p), .. as rest] => {
				if status < 100 or status > 999 {
					return Err({ pos: p, message: "a status is from 100 to 999" })
				}
				$acc = { ..$acc, status }
				$remaining = rest
			}
			[Sym(":body", _), Text(body, _), .. as rest] => {
				$acc = { ..$acc, body: Body(body) }
				$remaining = rest
			}
			[Sym(":file", _), Text(path, _), Sym(":times", _), Sym("size", _), .. as rest] => {
				$acc = { ..$acc, body: BodyFile({ path, times: EachSize }) }
				$remaining = rest
			}
			[Sym(":file", _), Text(path, _), Sym(":times", _), Int(n, _), .. as rest] if n >= 1 and n <= most_times => {
				$acc = { ..$acc, body: BodyFile({ path, times: Count(n.to_u64_wrap()) }) }
				$remaining = rest
			}
			[Sym(":file", _), Text(path, _), .. as rest] => {
				$acc = { ..$acc, body: BodyFile({ path, times: Count(1) }) }
				$remaining = rest
			}
			[Sym(":headers", _), List(pairs, _), .. as rest] => {
				var $headers = []
				for pair in pairs {
					match pair {
						List([Text(name, _), Text(value, _)], _) => {
							$headers = $headers.append((name, value))
						}
						other => return Err({ pos: pos_of(other), message: "a header is (\"name\" \"value\")" })
					}
				}
				$acc = { ..$acc, headers: $headers }
				$remaining = rest
			}
			[other, ..] => return Err({ pos: pos_of(other), message: "stub-http takes :url, :status, :body or :file, and :headers, each followed by its value. After :file \"path\", :times gives its bytes from 1 to ${most_times.to_str()} times over, or size" })
		}
	}
}

request_pairs : List(Spec.Sx) -> Try(List({ field : Str, value : Str }), Spec.Problem)
request_pairs = |args| {
	var $remaining = args
	var $pairs = []
	while Bool.True {
		match $remaining {
			[] => return Ok($pairs)
			[Sym(key, kp), value, .. as rest] if key.starts_with(":") => {
				field = key.drop_prefix(":")
				if !Spec.request_fields.contains(field) {
					return Err({ pos: kp, message: "unknown request field ${key}; they are ${Str.join_with(Spec.request_fields.map(|f| ":${f}"), ", ")}" })
				}
				text = match value {
					Text(t, _) => t
					Int(n, _) => n.to_str()
					other => return Err({ pos: pos_of(other), message: "a request field's value is a string or a number" })
				}
				$pairs = $pairs.append({ field, value: text })
				$remaining = rest
			}
			[other, ..] => return Err({ pos: pos_of(other), message: "expect-request takes :name value pairs, such as :method \"GET\"" })
		}
	}
}

## A report expectation's `:name value` pairs, each name one its step
## knows (`Spec.report_fields`), each value text: a string as it is, a
## number in decimal, a word (`true`, `silent`) as written.
report_pairs : Str, List(Spec.Sx) -> Try(List(Spec.Field), Spec.Problem)
report_pairs = |step, args| {
	known = Spec.report_fields.find_first(|r| r.step == step).map_ok(|r| r.fields) ?? []
	var $remaining = args
	var $pairs = []
	while Bool.True {
		match $remaining {
			[] => return Ok($pairs)
			[Sym(key, kp), value, .. as rest] if key.starts_with(":") => {
				field = key.drop_prefix(":")
				if !known.contains(field) {
					return Err({ pos: kp, message: "${step} has no field ${key}; its fields are ${Str.join_with(known.map(|f| ":${f}"), ", ")}" })
				}
				text = match value {
					Text(t, _) => t
					Int(n, _) => n.to_str()
					Sym(word, _) if !word.starts_with(":") => word
					other => return Err({ pos: pos_of(other), message: "${key} takes a value: a string, a number or a word such as true" })
				}
				$pairs = $pairs.append({ field, value: text })
				$remaining = rest
			}
			[other, ..] => return Err({ pos: pos_of(other), message: "${step} takes :name value pairs, such as ${Str.join_with(known.take_first(1).map(|f| ":${f}"), "")} …" })
		}
	}
}

loc : Spec.Sx -> Try(Spec.Loc, Spec.Problem)
loc = |sx|
	match sx {
		List([Sym("within", _), outer, inner], _) => Ok(loc(outer)?.concat(loc(inner)?))
		List([Sym("within", p), ..], _) => Err({ pos: p, message: "within is written (within LOCATOR LOCATOR)" })
		List([Sym(kind, p), .. as args], _) if Spec.locator_names.contains(kind) => {
			target = locator_target(kind, args, p)?
			Ok([{ kind, target }])
		}
		List([head, ..], _) => Err({ pos: pos_of(head), message: "unknown locator ${show(head)}; the locators are ${Str.join_with(Spec.locator_names, ", ")}" })
		other => Err({ pos: pos_of(other), message: "expected a locator, such as (button \"Save\"), not ${show(other)}" })
	}

window_loc : Spec.Sx -> Try(Spec.Loc, Spec.Problem)
window_loc = |sx|
	match sx {
		List([Sym("window", _), Text(title, _)], _) => Ok([{ kind: "window", target: Named(title) }])
		_ => Err({ pos: pos_of(sx), message: "expected a window locator, such as (window \"Contacts\")" })
	}

## Validate shape and component ranges while parsing. The host verifies
## Gregorian month lengths for both an action and an expectation.
parse_picker : Str, List(Spec.Sx), Spec.Pos -> Try(Spec.Op, Spec.Problem)
parse_picker = |head, args, pos| {
	date = head.ends_with("-date")
	kind = if (date) "date" else "time"
	usage = {
		pos,
		message: if (date) "Use (${head} (date-picker …) (date YEAR MONTH DAY))." else "Use (${head} (time-picker …) (time HOUR MINUTE [SECOND])).",
	}
	match args {
		[l, List([Sym(which, _), Int(a, _), Int(b, _), .. as rest], _)] if which == kind => {
			located = loc(l)?
			if located.last().map_ok(|part| part.kind) != Ok("${kind}-picker") {
				return Err(usage)
			}
			value = if date {
				match rest {
					[Int(d, _)] if (a >= -2147483648 and a <= 2147483647) and (b >= 1 and b <= 12) and (d >= 1 and d <= 31) => {
						year = if a < 0 {
							"-".concat(picker_year(-a))
						} else if a > 9999 {
							"+".concat(a.to_str())
						} else {
							picker_year(a)
						}
						"${year}-${picker_pair(b)}-${picker_pair(d)}"
					}
					_ => return Err(usage)
				}
			} else {
				second = match rest {
					[] => 0
					[Int(c, _)] if c >= 0 and c < 60 => c
					_ => return Err(usage)
				}
				if a < 0 or a >= 24 or b < 0 or b >= 60 {
					return Err(usage)
				}
				"${picker_pair(a)}:${picker_pair(b)}:${picker_pair(second)}"
			}
			Ok(Picker(located, { date, set: head.starts_with("set-"), value }))
		}
		_ => Err(usage)
	}
}

picker_year : I64 -> Str
picker_year = |year| {
	text = year.to_str()
	if year >= 1000 {
		text
	} else {
		Str.repeat("0", 4 - text.count_utf8_bytes()).concat(text)
	}
}

picker_pair : I64 -> Str
picker_pair = |value| if (value < 10) "0${value.to_str()}" else value.to_str()

locator_target : Str, List(Spec.Sx), Spec.Pos -> Try(Spec.LocatorTarget, Spec.Problem)
locator_target = |kind, args, pos| {
	control = ["link", "disclosure", "group-box", "secure-field", "search-field", "combo-box", "token-field", "dropdown", "segmented", "switch", "radio-group", "slider", "stepper", "level", "progress", "spinner", "image", "file-button", "drop-zone", "list", "outline", "tiles", "scroll", "popover", "color-well", "date-picker", "time-picker"].contains(kind)
	field = kind == "text-field" or kind == "text-area"
	labelled = field or ["dropdown", "segmented", "switch", "radio-group", "slider", "stepper", "level", "progress", "spinner", "list", "outline", "tiles", "image", "secure-field", "search-field", "combo-box", "token-field", "popover", "color-well", "date-picker", "time-picker"].contains(kind)
	named_control = labelled or ["file-button", "link", "disclosure", "group-box"].contains(kind)
	text_nth = ["button", "checkbox", "text", "editable-text", "surface"].contains(kind)
	shape = || locator_shape(kind, control, named_control, labelled, text_nth)
	match args {
		[] if control or field or kind == "sheet" or kind == "status-bar" or kind == "toolbar-search" => Ok(Only)
		[Text(text, p)] if named_control =>
			if (text.is_empty()) Err({ pos: p, message: "${kind} takes non-empty text; omit the text and write (${kind}), or use ${shape()}" }) else Ok(Named(text))
		[Text(text, _)] if text_nth or kind == "toolbar-item" or kind == "menu-button" or kind == "status-item" or kind == "list-row" or kind == "outline-row" or kind == "tile" or kind == "alert" or kind == "sheet" or kind == "window" =>
			Ok(Named(text))
		[Text(_, p)] if control => Err({ pos: p, message: "${kind} is written ${shape()}" })
		[arg] if control or kind == "list-row" or kind == "outline-row" or kind == "tile" or kind == "hover-target" or kind == "split" =>
			locator_index(arg, shape).map_ok(|k| Nth(k))
		[Text(text, _), arg] if text_nth =>
			locator_index(arg, shape).map_ok(|k| NamedNth(text, k))
		[other, ..] => Err({ pos: pos_of(other), message: "${kind} is written ${shape()}" })
		[] => Err({ pos, message: "${kind} is written ${shape()}" })
	}
}

locator_index : Spec.Sx, (() -> Str) -> Try(U64, Spec.Problem)
locator_index = |arg, shape| {
	index = match arg {
		Int(n, _) if n >= 1 => n.to_u64_wrap()
		Sym(s, _) => U64.from_str(s) ?? 0
		_ => 0
	}
	if (index >= 1) Ok(index) else Err({ pos: pos_of(arg), message: "the locator index must be an integer >= 1; use ${shape()}" })
}

locator_shape : Str, Bool, Bool, Bool, Bool -> Str
locator_shape = |kind, control, named_control, labelled, text_nth|
	if named_control {
		what = if (labelled) "label" else "title"
		if (control) "(${kind}), (${kind} K) or (${kind} \"${what}\")" else "(${kind}) or (${kind} \"${what}\")"
	} else if control {
		"(${kind}) or (${kind} K)"
	} else if text_nth {
		"(${kind} \"text\") or (${kind} \"text\" K)"
	} else {
		match kind {
			"list-row" | "outline-row" | "tile" => "(${kind} \"text in the row\") or (${kind} K)"
			"hover-target" | "split" => "(${kind} K)"
			"alert" => "(alert \"message\")"
			"sheet" => "(sheet) or (sheet \"label\")"
			"window" => "(window \"title\")"
			"status-bar" | "toolbar-search" => "(${kind})"
			"toolbar-item" | "menu-button" => "(${kind} \"title\")"
			"status-item" => "(status-item \"name\")"
			_ => crash "No shape for the locator ${kind}."
		}
	}

show_part : { kind : Str, target : Spec.LocatorTarget } -> Str
show_part = |{ kind, target }|
	match target {
		Only => "(${kind})"
		Nth(k) => "(${kind} ${k.to_str()})"
		Named(text) => "(${kind} ${quote(text)})"
		NamedNth(text, k) => "(${kind} ${quote(text)} ${k.to_str()})"
	}

frame_name : U64 -> Str
frame_name = |index| {
	text = index.to_str()
	"frame-${Str.repeat("0", 4 - text.to_utf8().len())}${text}.png"
}

decimal : Str -> Bool
decimal = |text| !text.is_empty() and text.to_utf8().all(|byte| byte >= '0' and byte <= '9')

# ------------------------------------------------------------------ accessibility

accessible_defaults : Spec.AccessibleCheck
accessible_defaults = { role: AnyRole, label: AnyLabel, value: AnyValue, help: AnyHelp, enabled: AnyEnabled, selected: AnySelected }

# Validate number spelling without rounding an integer AppKit can report exactly.
accessibility_value : Spec.Sx -> Try(Spec.AccessibilityValue, Spec.Problem)
accessibility_value = |sx|
	match sx {
		Text(text, _) => Ok(Value(text))
		Int(number, _) => Ok(Number(number.to_str()))
		Sym(raw, _) if F64.from_str(raw).is_ok() => Ok(Number(raw))
		_ => Err({ pos: pos_of(sx), message: "an accessibility value is a number or quoted text" })
	}

value_text : Spec.AccessibilityValue -> Try(Str, [MissingValue])
value_text = |value|
	match value {
		Value(text) | Number(text) => Ok(text)
		NoValue => Err(MissingValue)
	}

accessible_check : List(Spec.Sx) -> Try(Spec.AccessibleCheck, Spec.Problem)
accessible_check = |args| {
	var $rest = args
	var $check = accessible_defaults
	while !$rest.is_empty() {
		match $rest {
			[Sym(key, pos), arg, .. as rest] => {
				$rest = rest
				$check = match (key, arg) {
					(":role", Sym(role, _)) | (":role", Text(role, _)) if $check.role == AnyRole => { ..$check, role: Role(role) }
					(":label", Text(label, _)) if $check.label == AnyLabel => { ..$check, label: Label(label) }
					(":value", _) if $check.value == AnyValue => {
						parsed = accessibility_value(arg)?
						{ ..$check, value: Value(value_text(parsed) ?? "") }
					}
					(":help", Text(help, _)) if $check.help == AnyHelp => { ..$check, help: Help(help) }
					(":enabled", Sym(bit, bp)) if $check.enabled == AnyEnabled =>
						{ ..$check, enabled: if (boolean(bit, bp)?) Enabled else Disabled }
					(":selected", Sym(bit, bp)) if $check.selected == AnySelected =>
						{ ..$check, selected: if (boolean(bit, bp)?) Selected else Unselected }
					_ => return Err({ pos, message: "use :role ROLE, :label \"text\", :value VALUE, :help \"text\", :enabled true or false, and :selected true or false at most once each" })
				}
			}
			[form, ..] => return Err({ pos: pos_of(form), message: "an accessibility property is a :keyword followed by its value" })
			[] => break
		}
	}
	Ok($check)
}

accessibility_node : Spec.Sx -> Try(Spec.AccessibilityNode, Spec.Problem)
accessibility_node = |sx| {
	(role, args) = match sx {
		List([Text(name, _), .. as items], _) if !name.is_empty() => (Role(name), items)
		List([Sym("placeholder", _)], _) => (Placeholder, [])
		List([Sym("placeholder", p), ..], _) => return Err({ pos: p, message: "(placeholder) has no accessibility properties" })
		List([Sym(name, _), .. as items], _)
		if name != "more" and name != "_" and !name.starts_with(":") => (Role(name), items)
		_ => return Err({ pos: pos_of(sx), message: "an accessibility node starts with its role, such as (button \"Save\")" })
	}
	(name, initial) = match args {
		[Text(title, _), .. as tail] => (Named(title), tail)
		[Sym("_", _), .. as tail] if role == Role("window") => (AnyName, tail)
		_ => (Unnamed, args)
	}
	var $rest = initial
	var $node = { role, name, value: NoValue, help: NoHelp, enabled: Enabled, selected: Unselected, focused: Unfocused, sort: Unsorted, rows: NotTable, children: [], truncated: Complete }
	var $keys = []
	while !$rest.is_empty() {
		match $rest {
			[Sym(key, pos), arg, .. as rest] if $node.children.is_empty() => {
				if $keys.contains(key) {
					return Err({ pos, message: "duplicate accessibility property ${key}" })
				}
				$keys = $keys.append(key)
				$rest = rest
				$node = match (key, arg) {
					(":value", _) => { ..$node, value: accessibility_value(arg)? }
					(":help", Text(help, _)) => { ..$node, help: Help(help) }
					(":enabled", Sym("#f", _)) => { ..$node, enabled: Disabled }
					(":enabled", Sym("#t", _)) => $node
					(":selected", Sym("#t", _)) => { ..$node, selected: Selected }
					(":selected", Sym("#f", _)) => $node
					(":focused", Sym("#t", _)) => { ..$node, focused: Focused }
					(":focused", Sym("#f", _)) => $node
					(":sort", Sym("ascending", _)) => { ..$node, sort: Ascending }
					(":sort", Sym("descending", _)) => { ..$node, sort: Descending }
					(":rows", _) if role == Role("table") => {
						bad = { pos: pos_of(arg), message: "a table row count is a non-negative integer" }
						rows = match arg {
							Int(n, _) if n >= 0 => n.to_u64_wrap()
							Sym(raw, _) if decimal(raw) => U64.from_str(raw) ? |_| bad
							_ => return Err(bad)
						}
						{ ..$node, rows: Rows(rows) }
					}
					_ => return Err({ pos, message: "invalid ${key} accessibility property" })
				}
			}
			[List([Sym("more", pos)], _), .. as rest] =>
				if rest.is_empty() and $node.rows != NotTable {
					return Ok({ ..$node, truncated: MoreRows })
				} else {
					return Err({ pos, message: "(more) ends an accessibility table with :rows" })
				}
			[List([Sym("placeholder", pos)], _), ..] if $node.rows == NotTable =>
				return Err({ pos, message: "(placeholder) is a row of an accessibility table with :rows" })
			[List(_, _) as child, .. as rest] => {
				$node = { ..$node, children: $node.children.append(accessibility_node(child)?) }
				$rest = rest
			}
			[form, ..] => return Err({ pos: pos_of(form), message: "expected an accessibility property or child node" })
			[] => break
		}
	}
	Ok($node)
}

menu_expected : Spec.Sx -> Try({ tree : [Record, Expected(List(Spec.MenuNode)), Contains(List(Spec.MenuNode))], pos : Spec.Pos }, Spec.Problem)
menu_expected = |sx|
	match sx {
		Sym("_", pos) => Ok({ tree: Record, pos })
		_ => Ok({ tree: Expected(Spec.parse_menu_bar(sx)?), pos: pos_of(sx) })
	}

## What replaces each part of the menu tree at `pos` that differs from the one
## the run showed. A part that means the same stays as it is written.
menu_edits : List(U8), Spec.Pos, List(Str) -> List({ start : U64, end : U64, text : Str })
menu_edits = |bytes, pos, lines| {
	from = offset_of(bytes, pos)
	shown = Str.join_with(lines, "\n").to_utf8()
	match (read_form(bytes.sublist({ start: from, len: form_end(bytes, from) - from }), 3), read_form(shown, 3)) {
		(Ok(want), Ok(got)) if Spec.parse_menu_bar(got.expr).is_ok() =>
			menu_differences(want.expr, got.expr).map(
				|(old, new)| {
					column = if (old.pos.line == 1) pos.column + old.pos.column - 1 else old.pos.column
					text = Str.from_utf8_lossy(shown.sublist({ start: new.start, len: new.end - new.start }))
					indent = Str.repeat(" ", new.pos.column - 1)
					{ start: from + old.start, end: from + old.end, text: dump_literal(text.split_on("\n").map(|line| line.drop_prefix(indent)), column - 1) }
				},
			)
		_ => []
	}
}

## The smallest pairs of nodes that differ. Menus with the same title and as
## many entries are compared entry by entry.
menu_differences : Spec.Sx, Spec.Sx -> List((SxBounds, SxBounds))
menu_differences = |want, got|
	match (want, got) {
		(List([Sym("menu-bar", _), .. as old], _), List([Sym("menu-bar", _), .. as new], _)) if old.len() == new.len() =>
			menu_entry_differences(old, new)
		(List([Sym("menu", _), Text(before, _), .. as old], _), List([Sym("menu", _), Text(after, _), .. as new], _)) if before == after and old.len() == new.len() =>
			menu_entry_differences(old, new)
		(List(_, old), List(_, new)) => match (menu_node(want, 1), menu_node(got, 1)) {
			(Ok(before), Ok(after)) if before == after => []
			_ => [(old, new)]
		}
		_ => []
	}

menu_entry_differences : List(Spec.Sx), List(Spec.Sx) -> List((SxBounds, SxBounds))
menu_entry_differences = |want, got| List.map2(want, got, menu_differences).join_map(|pairs| pairs)

SxBounds : { pos : Spec.Pos, start : U64, end : U64 }

menu_node : Spec.Sx, U64 -> Try(Spec.MenuNode, Spec.Problem)
menu_node = |sx, depth|
	match sx {
		List([Sym("menu", _), Text(title, _), .. as children], { pos, .. }) => {
			if depth > 16 {
				return Err({ pos, message: "menus may nest at most 16 submenu levels" })
			}
			var $items = List.with_capacity(children.len())
			for child in children {
				$items = $items.append(menu_node(child, depth + 1)?)
			}
			Ok(Menu({ title, items: $items }))
		}
		List([Sym("item", _), Text(title, _), .. as attrs], { pos, .. }) => menu_item(title, attrs, pos)
		List([Sym("separator", _)], _) => Ok(Separator)
		_ => Err({ pos: pos_of(sx), message: "expected (menu \"title\" …), (item \"title\" …) or (separator)" })
	}

## A key is named by the character that it types, or by its name in the DOM. A
## character can be a letter and the marks that combine with it, and no second
## letter in ASCII follows.
is_key : Str -> Bool
is_key = |name| name.to_utf8().drop_first(1).all(|byte| byte >= 0x80) or key_names.contains(name) or name == "space"

key_names : List(Str)
key_names = ["Space", "Enter", "Tab", "Backspace", "Delete", "Escape", "ArrowLeft", "ArrowRight", "ArrowDown", "ArrowUp", "Home", "End", "PageUp", "PageDown"].concat((1.U64).until(13).map(|n| "F${n.to_str()}").collect())

spec_chord : Str, Spec.Pos, Str -> Try(SpecChord, Spec.Problem)
spec_chord = |value, pos, field|
	Spec.SpecChord.from_str(value).map_err(
		|failure| {
			message = match failure {
				EmptyChord | MissingKeyName => "a ${field} chord needs a key name"
				UnknownModifier(word) => "unknown ${field} modifier ${quote(word)}"
				UnknownKey(name) => "unknown key name ${quote(name)}, so use one character or one of ${Str.join_with(key_names, ", ")}"
			}
			{ pos, message }
		},
	)

menu_item : Str, List(Spec.Sx), Spec.Pos -> Try(Spec.MenuNode, Spec.Problem)
menu_item = |title, attrs, pos| {
	var $item = { title, key: NoKey, enabled: Enabled, checked: NotCheckable }
	var $seen = Set.empty()
	var $at = 0
	while $at < attrs.len() {
		(name, attr_pos) = match attrs.get($at) {
			Ok(Sym(word, p)) => (word, p)
			_ => return Err({ pos, message: "a menu item attribute starts with :key, :enabled or :checked" })
		}
		if $seen.contains(name) {
			return Err({ pos: attr_pos, message: "duplicate menu item attribute ${name}" })
		}
		$seen = $seen.insert(name)
		match (name, attrs.get($at + 1)) {
			(":key", Ok(Text(key, p))) => {
				canonical = spec_chord(key, p, "menu key")?
				$item = { ..$item, key: Key(canonical) }
			}
			(":key", _) => return Err({ pos: attr_pos, message: ":key needs a quoted key equivalent" })
			(":enabled", Ok(Sym("#t", _))) => {}
			(":enabled", Ok(Sym("#f", _))) => {
				$item = { ..$item, enabled: Disabled }
			}
			(":checked", Ok(Sym("#t", _))) => {
				$item = { ..$item, checked: Checked }
			}
			(":checked", Ok(Sym("#f", _))) => {
				$item = { ..$item, checked: Unchecked }
			}
			(":enabled", _) | (":checked", _) => return Err({ pos: attr_pos, message: "${name} needs #t or #f" })
			_ => return Err({ pos: attr_pos, message: "unknown menu item attribute ${name}" })
		}
		$at = $at + 2
	}
	Ok(Item($item))
}

menu_forms : List(Spec.MenuNode) -> Str
menu_forms = |nodes| Str.join_with(nodes.map(|node| " ${menu_form(node)}"), "")

menu_form : Spec.MenuNode -> Str
menu_form = |node|
	match node {
		Menu({ title, items }) => "(menu ${quote(title)}${menu_forms(items)})"
		Separator => "(separator)"
		Item({ title, key, enabled, checked }) => {
			key_attr = match key {
				NoKey => ""
				Key(chord) => " :key ${quote(chord.to_str())}"
			}
			enabled_attr = if (enabled == Disabled) " :enabled #f" else ""
			checked_attr = match checked {
				NotCheckable => ""
				Checked => " :checked #t"
				Unchecked => " :checked #f"
			}
			"(item ${quote(title)}${key_attr}${enabled_attr}${checked_attr})"
		}
	}

accessibility_expected : Spec.Sx -> Try({ tree : [Record, Expected(Spec.AccessibilityNode)], pos : Spec.Pos }, Spec.Problem)
accessibility_expected = |sx|
	match sx {
		Sym("_", pos) => Ok({ tree: Record, pos })
		List([Sym("window", _), ..], { pos, .. }) => Ok({ tree: Expected(accessibility_node(sx)?), pos })
		_ => Err({ pos: pos_of(sx), message: "expected (window …), or _ to record the window's accessibility tree" })
	}

## A missing table row is different from a real role named "placeholder".
accessibility_role : Spec.AccessibilityNode -> Str
accessibility_role = |node| match node.role {
	Placeholder => "placeholder"
	Role(role) => if (role != "more" and role != "placeholder" and role.to_utf8().all(|b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or b == '-')) role else quote(role)
}

accessibility_head : Spec.AccessibilityNode -> Str
accessibility_head = |node| {
	atom = accessibility_role(node)
	name = match node.name {
		Named(text) => " ${quote(text)}"
		Unnamed => ""
		AnyName => " _"
	}
	value = match node.value {
		Value(text) => " :value ${quote(text)}"
		Number(text) => " :value ${text}"
		NoValue => ""
	}
	help = match node.help {
		Help(text) => " :help ${quote(text)}"
		NoHelp => ""
	}
	enabled = if (node.enabled == Disabled) " :enabled #f" else ""
	selected = if (node.selected == Selected) " :selected #t" else ""
	focused = if (node.focused == Focused) " :focused #t" else ""
	sort = match node.sort {
		Ascending => " :sort ascending"
		Descending => " :sort descending"
		Unsorted => ""
	}
	rows = match node.rows {
		Rows(n) => " :rows ${n.to_str()}"
		NotTable => ""
	}
	"${atom}${name}${value}${help}${enabled}${selected}${focused}${sort}${rows}"
}

accessibility_forms : Spec.AccessibilityNode, List(Str) -> List(Str)
accessibility_forms = |node, out| {
	var $forms = out.append("(${accessibility_head(node)}")
	for child in node.children {
		$forms = accessibility_forms(child, $forms)
	}
	if node.truncated == MoreRows {
		$forms = $forms.append("(more)")
	}
	$forms.append(")")
}

observed_accessibility : List(Str) -> Try(Spec.AccessibilityNode, Str)
observed_accessibility = |lines|
	Spec.parse_accessibility(Str.join_with(lines, "\n")).map_err(|{ message, .. }| "could not read AppKit’s accessibility tree: ${message}")

check_accessible : Spec.AccessibleCheck, Spec.AccessibilityNode -> Try({}, Str)
check_accessible = |check, node| {
	wrong = |field| Err("expected accessibility ${field}, saw (${accessibility_head(node)})")
	match check.role {
		Role(role) if node.role != Role(role) => return wrong("role ${role}")
		_ => {}
	}
	match check.label {
		Label("") if node.name != Unnamed => return wrong("unnamed ${accessibility_role(node)}")
		Label(label) if !label.is_empty() and node.name == Unnamed =>
			return Err("expected :label ${quote(label)}, found unnamed ${accessibility_role(node)}")
		Label(label) if !label.is_empty() and node.name != Named(label) => return wrong("label ${quote(label)}")
		_ => {}
	}
	match check.value {
		Value(value) if value_text(node.value) != Ok(value) => return wrong("value ${quote(value)}")
		_ => {}
	}
	match check.help {
		Help(help) if node.help != Help(help) => return wrong("help ${quote(help)}")
		_ => {}
	}
	match check.enabled {
		Enabled if node.enabled == Disabled => return wrong("enabled true")
		Disabled if node.enabled == Enabled => return wrong("enabled false")
		_ => {}
	}
	match check.selected {
		Selected if node.selected == Unselected => return wrong("selected true")
		Unselected if node.selected == Selected => return wrong("selected false")
		_ => {}
	}
	Ok({})
}

compare_accessibility : Spec.AccessibilityNode, Spec.AccessibilityNode, List(Str) -> Try({}, Str)
compare_accessibility = |want, got, trail| {
	path = || Str.join_with(trail, "/")
	match want.name {
		Named(label) if got.role == want.role and got.name == Unnamed =>
			return Err("at ${path()}: expected :label ${quote(label)}, found unnamed ${accessibility_role(got)}")
		_ => {}
	}
	if want.role != got.role or (want.name != AnyName and want.name != got.name) or want.value != got.value or want.help != got.help
		or want.enabled != got.enabled or want.selected != got.selected or want.focused != got.focused
		or want.sort != got.sort or want.rows != got.rows or want.truncated != got.truncated {
		return Err("at ${path()}: expected (${accessibility_head(want)}${if (want.truncated == MoreRows) " (more)" else ""}), saw (${accessibility_head(got)}${if (got.truncated == MoreRows) " (more)" else ""})")
	}
	if want.children.len() != got.children.len() {
		return Err("at ${path()}: expected ${want.children.len().to_str()} children, saw ${got.children.len().to_str()}")
	}
	var $index = 1.U64
	for (w, g) in List.map2(want.children, got.children, |a, b| (a, b)) {
		compare_accessibility(w, g, trail.append("${accessibility_role(w)}#${$index.to_str()}"))?
		$index = $index + 1
	}
	Ok({})
}

# ------------------------------------------------------------------ lowering

lowered : Spec.Op -> List(Str)
lowered = |op|
	match op {
		Click(l) => ["click"].concat(loc_fields(l))
		Dismiss(l) => ["dismiss"].concat(loc_fields(l))
		Fill(l, s) => ["fill"].concat(loc_fields(l)).append(s)
		Edit(l, s, ending) => {
			fields = ["edit"].concat(loc_fields(l)).append(s)
			match ending {
				Accept => fields
				Cancel => fields.append("cancel")
			}
		}
		TokenEdit(l, edit, s) => match edit {
			Add => ["add-token"].concat(loc_fields(l)).append(s)
			Remove => ["remove-token"].concat(loc_fields(l)).append(s)
			Move(index) => ["move-token"].concat(loc_fields(l)).concat([s, index.to_str()])
		}
		InsertText(l, mode, s) => {
			verb = match mode {
				Type => "type"
				Compose => "compose"
				Commit => "commit"
			}
			[verb].concat(loc_fields(l)).append(s)
		}
		SelectText(l, a, b) => ["select-text"].concat(loc_fields(l)).concat([a.to_str(), b.to_str()])
		Clear(l) => ["clear"].concat(loc_fields(l))
		Submit(l) => ["submit"].concat(loc_fields(l))
		Toggle(l) => ["toggle"].concat(loc_fields(l))
		Select(l, gesture) => ["select"].concat(loc_fields(l)).concat(
			match gesture {
				Plain => []
				Command => ["command"]
				Shift => ["shift"]
				While => ["while"]
			},
		)
		AtOnce(count) => ["at-once", count.to_str()]
		SelectAll => ["select-all"]
		Activate(l) => ["activate"].concat(loc_fields(l))
		Disclose(l, request) => [if (request == Expand) "expand" else "collapse"].concat(loc_fields(l))
		ExpectExpanded(l, _) => ["expanded"].concat(loc_fields(l))
		Deselect => ["deselect"]
		MoveColumn(key, index) => ["move-column", key, index.to_str()]
		PressColumn(key) => ["press-column", key]
		Hover(l) => ["hover"].concat(loc_fields(l))
		HoverAt(l, values) => ["hover-at"].concat(loc_fields(l)).concat(values.map(|v| v.to_str()))
		Choose([], s) => ["choose", s]
		Choose(l, s) => ["choose-at"].concat(loc_fields(l)).append(s)
		Focus(l) => ["focus"].concat(loc_fields(l))
		MenuAction(path) => ["menu"].concat(path)
		ContextMenu(l, path) => ["context-menu"].concat(loc_fields(l)).concat(path)
		MenuButton(l, path) => ["menu-button"].concat(loc_fields(l)).concat(path)
		MenuItem(path) => ["menu-item"].concat(path)
		ToolbarMenu(l, title) => ["toolbar-menu"].concat(loc_fields(l)).append(title)
		Press({ key, heard }) => ["press", key.to_str(), if (heard == Any) "" else "observe"]
		Files([], paths) => ["files"].concat(every_path(paths))
		Files(l, paths) => ["files-at"].concat(loc_fields(l)).concat(every_path(paths))
		Drop([], things) => ["drop"].concat(every_dropped(things))
		Drop(l, things) => ["drop-at"].concat(loc_fields(l)).concat(every_dropped(things))
		DeliverPromise(paths) => ["deliver-promise"].concat(every_path(paths))
		FailPromise(paths) => ["fail-promise"].concat(every_path(paths))
		StopDrop([]) => ["stop-drop"]
		StopDrop(l) => ["stop-drop"].concat(loc_fields(l))
		OpenUrl(text) => ["open-url", text]
		OpenFiles(paths) => ["open-files"].concat(every_path(paths))
		NotificationsAre(answer) => ["notifications", if (answer == Allowed) "allowed" else "denied"]
		PostedNotification(posted) => ["posted-notification"].concat(notification_fields(posted))
		ClickNotification({ tag, button: Body }) => ["click-notification", tag]
		ClickNotification({ tag, button: Button(id) }) => ["click-notification", tag, id]
		AnswerNotifications(answer) => [
			"answer-notifications",
			match answer {
				Allowed => "allowed"
				Denied => "denied"
				Later => "later"
			},
		]
		ExpectNotification(_) | ExpectNoNotification(_) => ["observe-notifications"]
		ScratchFile(path) => ["scratch-file", path]
		RenameScratch(path, name) => ["rename-scratch", path, name]
		RewriteScratch(path, text) => ["rewrite-scratch", path, text]
		FailStore(key, result) => [
			"fail-store",
			key,
			match result {
				DiskFull => "disk-full"
				DiskUnavailable => "unavailable"
				NoFailure => "none"
			},
		]
		ExpectStoredFile(key, path) => ["observe-stored", key, path]
		ExpectNoStoredFile(key) => ["observe-stored", key]
		SaveFileAt(name) => ["save-file-at", name]
		CancelSaveFile => ["cancel-save-file"]
		CancelFiles => ["cancel-files"]
		ChooseFolder({ path, times }) => match times {
			Count(n) if n > 1 => ["folder", path, n.to_str()]
			Odd => ["folder", path, "odd"]
			_ => ["folder", path]
		}
		FailSaveFile(result) => [
			"fail-save-file",
			match result {
				DiskFull => "disk-full"
				AccessDenied => "access-denied"
				DiskUnavailable => "unavailable"
			},
		]
		ExpectSavedText(name, _) | ExpectNoSavedFile(name) => ["observe-saved", name]
		PrintToPdf(Letter) => ["print-to-pdf", "letter"]
		PrintToPdf(A4) => ["print-to-pdf", "a4"]
		CancelPrint => ["cancel-print"]
		FailPrint => ["fail-print"]
		ExpectPrinted(_, _) => ["observe-printed"]
		ExpectPage(page, _) => ["observe-printed", page.to_str()]
		ClipboardBusy => ["clipboard-busy"]
		CopyFiles(paths) => ["copy-files"].concat(every_path(paths))
		CopyPictures(paths, text) => ["copy-pictures", text].concat(every_path(paths))
		# The host repeats the text, so a long one is not in the script.
		CopyOtherText({ once, times: Count(times) }) => ["copy-other-text", times.to_str()].concat(once)
		CopyOtherText({ once, .. }) => ["copy-other-text", "1"].concat(once)
		ExpectClipboard(_) | ExpectClipboardTypes(_) => ["observe-clipboard"]
		FailOpen => ["fail-open"]
		ExpectOpened(_) => ["observe-opened"]
		ExpectShownInFinder(_) => ["observe-shown"]
		CloseQuickLook => ["close-quick-look"]
		ExpectQuickLook(_) => ["observe-quick-look"]
		Move(x, y) => ["move", x.to_str(), y.to_str()]
		Leave => ["leave"]
		Sweep(values) => ["sweep"].concat(values.map(|v| v.to_str()))
		Scroll([], k) => ["scroll", k.to_str()]
		Scroll(l, k) => ["scroll-at"].concat(loc_fields(l)).append(k.to_str())
		ScrollTo(l) => ["scroll-to"].concat(loc_fields(l))
		Drag(l, values) => ["drag"].concat(loc_fields(l)).concat(values.map(|v| v.to_str()))
		Wheel(l, values, unit) => ["wheel"].concat(loc_fields(l)).concat(values.map(|v| v.to_str())).append(
			match unit {
				Points => "points"
				Lines => "lines"
				Flick => "flick"
			},
		)
		Pinch(l, values) => ["pinch"].concat(loc_fields(l)).concat(values.map(|v| v.to_str()))
		DragDivider(l, points) => ["drag-divider"].concat(loc_fields(l)).append(points.to_str())
		DragRow(l, place) => ["drag-row"].concat(loc_fields(l)).concat(
			match place {
				Before(row) => ["before"].concat(loc_fields(row))
				Last => ["last"]
				LastOf(list) => ["last"].concat(loc_fields(list))
			},
		)
		DragOut(l, Taken) => ["drag-out"].concat(loc_fields(l))
		DragOut(l, Canceled) => ["drag-out"].concat(loc_fields(l)).append("cancel")
		Phase(s) => ["phase", s]
		Stats => ["stats"]
		Window => ["window"]
		Screenshot({ name, look: Active }) => ["screenshot", Spec.ShotName.to_str(name)]
		Screenshot({ name, look: Inactive }) => ["screenshot", Spec.ShotName.to_str(name), "inactive"]
		Wait(ms) => ["wait", ms.to_str()]
		Reload => ["reload"]
		CloseWindow([]) => ["close-window"]
		CloseWindow(l) => ["close-window"].concat(loc_fields(l))
		ActivateWindow(l) => ["activate-window"].concat(loc_fields(l))
		MergeWindows => ["merge-windows"]
		MoveTabToWindow(l) => ["move-tab-to-window"].concat(loc_fields(l))
		Quit => ["quit"]
		Reopen => ["reopen"]
		ExpectWindow([], _) => ["window-shown"]
		ExpectWindow(l, _) => ["window-shown"].concat(loc_fields(l))
		ExpectExit => ["expect-exit"]
		ExpectDump(_) => ["dump"]
		ExpectMenuBar(_) => ["menu-bar"]
		ExpectTree(l, _) => ["tree"].concat(loc_fields(l))
		ExpectAccessible(l, _) => ["accessible"].concat(loc_fields(l))
		ExpectAccessibility(_) => ["accessibility"]
		ExpectVisible(l) => ["find"].concat(loc_fields(l))
		ExpectAbsent(l) => ["find"].concat(loc_fields(l))
		ExpectText(l, _) => ["find"].concat(loc_fields(l))
		ExpectTokenList(l, kind, _) => [token_observation(kind)].concat(loc_fields(l))
		ExpectTextRange(l, _, _) => ["text-range"].concat(loc_fields(l))
		ExpectChecked(l, _) | ExpectSelected(l, _) | ExpectSplit(l, _) => ["find"].concat(loc_fields(l))
		ExpectSort(_) => ["list-sort"]
		ExpectDisabled(l, _) => ["find"].concat(loc_fields(l))
		ExpectFocused(l) => ["focused"].concat(loc_fields(l))
		ExpectTabOrder(ls) => ["tab-order"].concat(ls.join_map(loc_fields))
		ExpectAligned(ls) => ["leading-edges"].concat(ls.join_map(loc_fields))
		ExpectWorkers(_) => ["workers"]
		ExpectHandles(_) => ["handles"]
		ExpectAnnouncement(n, _, _) => ["announcements", n.to_str()]
		ExpectAnnouncements(_) => ["announcements"]
		StubHttp({ url, status, body, headers }) => {
			(kind, value, count) = match body {
				Body(text) => ("text", text, 1)
				BodyFile({ path, times: Count(n) }) => ("file", path, n)
				BodyFile({ path, times: EachSize }) => ("file", path, 1)
			}
			["stub-http", url, status.to_str(), kind, value, count.to_str(), headers.len().to_str()].concat(headers.join_map(|(n, v)| [n, v]))
		}
		FailHttp(kind) => ["fail-http", kind]
		HttpProgress({ number, direction, bytes, total }) => ["http-progress", number.to_str(), direction, bytes.to_str(), total]
		RunEffect(n) => ["run-effect", n.to_str()]
		TickInterval(ms) => ["tick-interval", ms.to_str()]
		FireTimer(ms) => ["fire-timer", ms.to_str()]
		AdvanceTime(ms) => ["advance-time", ms.to_str()]
		AdvanceWhile({ ms, computing }) => ["advance-time", ms.to_str(), computing.to_str()]
		HoldAnswers => ["hold-answers"]
		DatabasePages(name, pages) => ["database-pages", name, pages.to_str()]
		AwaitWork => ["await-work"]
		AwaitAnswer(n) => ["await-work", n.to_str()]
		AwaitComputing(n) => ["await-work", "computing", n.to_str()]
		SetRegion(name) => ["set-region", name]
		SetMedia(query, matches) => ["set-media", query, if (matches) "true" else "false"]
		ExpectMediaSubscriptions(query, _) => ["media-subscriptions", query]
		ExpectPendingEffects(_) | ExpectWaitingEffects(_) => ["effects"]
		ExpectInterval(_, _) => ["effects"]
		ExpectRequest(_, _) => ["effects"]
		ExpectEffectState(_, _) => ["effects"]
		MarkMetrics => ["metrics"]
		ExpectWork(_) | ExpectGrowth(_) => ["work"]
		ExpectMetricDelta(_, _) => ["metrics"]
		ExpectMetricDeltaAtMost(_, _, _) => ["metrics"]
		ExpectAllocationsAtMost(_) => ["metrics"]
		ExpectAllocatedBytesAtMost(_) => ["metrics"]
		ExpectNoNewLiveAllocations => ["metrics"]
		Frame(ms) => ["frame", if (ms < 0) "" else ms.to_str()]
		FrameClock(c) => ["frame-clock", c]
		StepSource(name, n) => ["step-source", name, n.to_str()]
		Repaint => ["repaint"]
		WindowSize(w, h) => ["window-size", w.to_str(), h.to_str()]
		MoveWindow(x, y) => ["move-window", x.to_str(), y.to_str()]
		SetWindowState(state) => ["set-window-state", state]
		ScreenSize(w, h) => ["screen-size", w.to_str(), h.to_str()]
		Renderer(r) => ["renderer", r]
		RequireMetal => ["require-metal"]
		RequireSlices => ["require-slices"]
		BenchSurfaces(n) => ["bench-surfaces", n.to_str()]
		ExpectProbe(l, x, y, _) => ["probe"].concat(loc_fields(l)).concat([x.to_str(), y.to_str()])
		ExpectSurfaces(_) => ["surfaces"]
		Render(ms) => ["render", ms.to_str()]
		Slide(l, v) => ["slide"].concat(loc_fields(l)).append(v.to_str())
		Increment(l) => ["increment"].concat(loc_fields(l))
		Decrement(l) => ["decrement"].concat(loc_fields(l))
		Picker(l, { date, set, value }) => {
			kind = if (date) "date" else "time"
			prefix = if (set) "set" else "observe"
			["${prefix}-${kind}"].concat(loc_fields(l)).append(value)
		}
		Pick(l, hex) => ["pick"].concat(loc_fields(l)).append(hex)
		StallAnalysis(b) => ["stall-analysis", if (b) "true" else "false"]
		ExpectAudioStatus(_) => ["audio-status"]
		ExpectTone(hz, _) => ["tone", hz.to_str()]
		ExpectEq(_) => ["eq"]
		ExpectSnapshot(_) => ["snapshot"]
		ExpectHistory(_) => ["history"]
		ExpectSources(_) => ["sources"]
		RequireAvTiming => ["require-av-timing"]
		MarkAvTiming => ["mark-av-timing"]
		ExpectAvOffset(_) => ["av-timing"]
		ExpectFramePacing(_) => ["av-timing"]
	}

loc_fields : Spec.Loc -> List(Str)
loc_fields = |l| {
	fields = l.join_map(
		|{ kind, target }|
			match target {
				Only if kind == "sheet" => ["sheet-only", ""]
				Only => [kind, ""]
				Named(text) => [kind, text]
				Nth(k) => ["${kind}#", k.to_str()]
				NamedNth(text, k) => [kind, text, "nth#", k.to_str()]
			},
	)
	[(fields.len() // 2).to_str()].concat(fields)
}

escape : Str -> Str
escape = |s| s.replace_each("\\", "\\\\").replace_each("\t", "\\t").replace_each("\n", "\\n")

unescape : Str -> Str
unescape = |s| {
	if !s.contains("\\") {
		return s
	}
	bytes = s.to_utf8()
	var $out = List.with_capacity(bytes.len())
	var $i = 0.U64
	while $i < bytes.len() {
		b = bytes.get($i) ?? 0
		if b == '\\' {
			next = bytes.get($i + 1) ?? '\\'
			$out = $out.append(if (next == 'n') '\n' else if (next == 't') '\t' else next)
			$i = $i + 2
		} else {
			$out = $out.append(b)
			$i = $i + 1
		}
	}
	Str.from_utf8_lossy($out)
}

# ------------------------------------------------------------------ judging

close : List({ step : U64, lines : List(Str) }), Try({ step : U64, lines : List(Str) }, [None, Failure, Late]) -> List({ step : U64, lines : List(Str) })
close = |observed, current|
	match current {
		Ok(open) => observed.append(open)
		Err(_) => observed
	}

## One beyond the last retained step. A portable spec can leave gaps.
next_step_number : List(Spec.Step) -> U64
next_step_number = |steps| (steps.last().map_ok(|step| step.number) ?? 0) + 1

observation : Spec.Run, U64 -> Try(List(Str), [Missing])
observation = |run, k| run.observed.find_first(|o| o.step == k).map_ok(|o| o.lines).map_err(|_| Missing)

## A found thing's properties, from `key value` lines: `count`, `text`,
## `checked`, `disabled`, and a `candidate` line per thing of the kind
## looked for when the count was not one.
Found : { count : U64, text : Str, checked : Str, selected : Str, disabled : Str, primary : Str, collapsed : Str, candidates : List(Str) }

found : List(Str) -> Found
found = |lines|
	lines.fold(
		{ count: 0, text: "", checked: "", selected: "", disabled: "", primary: "", collapsed: "", candidates: [] },
		|acc, line| {
			(key, value) = match line.split_first(" ") {
				Ok({ before, after }) => (before, unescape(after))
				Err(_) => (line, "")
			}
			match key {
				"count" => { ..acc, count: U64.from_str(value) ?? 0 }
				"text" => { ..acc, text: value }
				"checked" => { ..acc, checked: value }
				"selected" => { ..acc, selected: value }
				"disabled" => { ..acc, disabled: value }
				"primary" => { ..acc, primary: value }
				"collapsed" => { ..acc, collapsed: value }
				"candidate" => { ..acc, candidates: acc.candidates.append(value) }
				_ => acc
			}
		},
	)

held_notifications : List(Str) -> Str
held_notifications = |lines| if (lines.is_empty()) "none" else Str.join_with(lines, "; ")

## Whether the host lists each of `want` as often as it is there, in any order.
same_items : List(Str), List(Str), Str -> Try({}, Str)
same_items = |want, lines, purpose| {
	saw = lines.map(|line| unescape(line.drop_prefix("item ")))
	count = |items, one| items.count_if(|item| item == one)
	listed = |items| if (items.is_empty()) "nothing" else Str.join_with(items.map(Str.inspect), ", ")
	if saw.len() == want.len() and want.all(|one| count(saw, one) == count(want, one)) {
		Ok({})
	} else {
		Err("expected ${listed(want)} ${purpose}, saw ${listed(saw)}")
	}
}

## Whether something other than the app changed the pasteboard after the app's last copy.
clipboard_state : Str -> Str
clipboard_state = |line| match line.split_on(" ") {
	["board", name, "-", now] => "the app has copied nothing to the pasteboard ${name}, whose change count is ${now}"
	["board", name, copied, now] =>
		if copied == now {
			"nothing else changed the pasteboard ${name} after the app's last copy, and its change count is still ${now}"
		} else {
			"something else changed the pasteboard ${name} after the app's last copy, and its change count went from ${copied} to ${now}"
		}
	_ => "the host did not say what became of the pasteboard"
}

clipboard_types : List(Str)
clipboard_types = ["text", "html", "png", "files"]

## Whether a step expects something, and so needs the host's observation.
observes : Spec.Op -> Bool
observes = |op|
	match op {
		Screenshot(_) | ExpectExit | ExpectWindow(_, _) | ExpectDump(_) | ExpectMenuBar(_) | ExpectTree(_, _) | ExpectAccessible(_, _) | ExpectAccessibility(_) | ExpectVisible(_) | ExpectAbsent(_) | ExpectText(_, _) | ExpectTokenList(_, _, _) | ExpectTextRange(_, _, _) | ExpectChecked(_, _) | ExpectSelected(_, _) | ExpectExpanded(_, _) | ExpectSort(_) | ExpectSplit(_, _) | ExpectDisabled(_, _) | ExpectFocused(_) | ExpectTabOrder(_) | ExpectAligned(_) | ExpectWorkers(_) | ExpectHandles(_) | ExpectStoredFile(_, _) | ExpectNoStoredFile(_) | ExpectSavedText(_, _) | ExpectNoSavedFile(_) | ExpectPrinted(_, _) | ExpectPage(_, _) | ExpectClipboard(_) | ExpectClipboardTypes(_) | ExpectNotification(_) | ExpectNoNotification(_) | ExpectOpened(_) | ExpectShownInFinder(_) | ExpectQuickLook(_) => Bool.True
		Picker(_, { set, .. }) => !set
		ExpectMediaSubscriptions(_, _) | ExpectPendingEffects(_) | ExpectWaitingEffects(_) | ExpectInterval(_, _) | ExpectRequest(_, _) | ExpectEffectState(_, _) => Bool.True
		ExpectWork(_) | ExpectGrowth(_) | ExpectMetricDelta(_, _) | ExpectMetricDeltaAtMost(_, _, _) | ExpectAllocationsAtMost(_) | ExpectAllocatedBytesAtMost(_) | ExpectNoNewLiveAllocations => Bool.True
		ExpectAnnouncement(_, _, _) | ExpectAnnouncements(_) => Bool.True
		Press({ heard: Heard(_), .. }) => Bool.True
		ExpectProbe(_, _, _, _) | ExpectSurfaces(_) | ExpectAudioStatus(_) | ExpectTone(_, _) | ExpectEq(_) | ExpectSnapshot(_) | ExpectHistory(_) | ExpectSources(_) => Bool.True
		ExpectAvOffset(_) | ExpectFramePacing(_) => Bool.True
		_ => Bool.False
	}

## The first view that begins elsewhere than the one before it is the fault.
aligned : List(Spec.Loc), List(Str) -> Try({}, Str)
aligned = |want, lines| {
	if lines.len() != want.len() {
		return Err("expected ${want.len().to_str()} leading edges, saw ${lines.len().to_str()}")
	}
	views = want.map2(lines, |view, line| (Spec.show_loc(view), line.drop_prefix("edge ")))
	for ((before, edge), (after, saw)) in views.map2(views.drop_first(1), |a, b| (a, b)) {
		if edge != saw {
			return Err("expected ${after} to begin where ${before} does, at ${edge} points, saw it at ${saw}")
		}
	}
	Ok({})
}

tab_order_matches : List(Spec.Loc), List(Str) -> Try({}, Str)
tab_order_matches = |want, lines| {
	var $index = 0.U64
	for line in lines {
		if line != "tab ${($index + 1).to_str()}" or $index >= want.len() {
			expected = match want.get($index) {
				Ok(locator) => Spec.show_loc(locator)
				Err(_) => "end of the loop"
			}
			actual = match line.split_on(" ") {
				["tab", text] =>
					match U64.from_str(text) {
						Ok(number) if number > 0 => want.get(number - 1).map_ok(Spec.show_loc) ?? "an unexpected control"
						_ => "an unexpected control"
					}
				["tab", "other", .. as words] => Str.join_with(words, " ")
				_ => "an unexpected control"
			}
			return Err("expected ${expected} at Tab stop ${($index + 1).to_str()}, saw ${actual}")
		}
		$index = $index + 1
	}
	if $index < want.len() {
		return Err("expected ${want.len().to_str()} Tab stops, saw ${$index.to_str()}")
	}
	Ok({})
}

expectation : Spec.Op, Try(List(Str), [Missing]), Try(Counters, [NoMark]) -> Try({}, Str)
expectation = |op, seen, mark| {
	if !observes(op) {
		return Ok({})
	}
	lines = match seen {
		Ok(l) => l
		Err(Missing) => return Err("expected an observation of this step, saw none: the host printed nothing for it")
	}
	match op {
		Screenshot(_) => Spec.shot_dimensions(lines).map_err(|_| "the host did not report valid screenshot dimensions").map_ok(|_| {})
		ExpectExit => if (lines == ["clean-exit"]) Ok({}) else Err("expected a clean app exit")
		ExpectWindow(_, want) => {
			word = match want {
				Visible => "visible"
				Hidden => "hidden"
			}
			if (lines == ["window ${word}"]) Ok({}) else Err("expected the window to be ${word}, saw ${Str.join_with(lines, ", ")}")
		}
		ExpectDump(tree) => dump_matches(tree.text, lines)
		ExpectTree(l, tree) =>
			if lines.any(|line| line.starts_with("count ")) {
				one(l, found(lines)).map_ok(|_| {})
			} else {
				dump_matches(tree.text, lines)
			}
		ExpectMenuBar({ tree, .. }) => {
			got = parse_observed_menu(lines) ? |{ message, .. }| "expected a menu bar, saw something unreadable (${message})"
			match tree {
				Record => Ok({})
				Expected(want) => compare_menu_items(want, got, ["menu-bar"])
				Contains(want) => contains_menus(want, got)
			}
		}
		ExpectAccessible(l, check) => {
			node = observed_accessibility(lines)?
			check_accessible(check, node).map_err(|message| "for ${Spec.show_loc(l)}: ${message}")
		}
		ExpectAccessibility({ tree, .. }) => {
			node = observed_accessibility(lines)?
			if node.role != Role("window") {
				return Err("expected the window’s accessibility tree")
			}
			match tree {
				Record => Ok({})
				Expected(want) => Spec.judge_accessibility(want, node).map_err(|{ message, .. }| "${message} (record an intended change with `test --update`)")
			}
		}
		ExpectVisible(l) => {
			_ = one(l, found(lines))?
			if lines.contains("clipped true") {
				Err("expected ${Spec.show_loc(l)} to be visible, saw it outside the visible area")
			} else if lines.contains("detached true") {
				Err("expected ${Spec.show_loc(l)} to be visible, but it is on no window")
			} else if lines.contains("behind-tab true") {
				Err("expected ${Spec.show_loc(l)} to be visible, but its window is a tab behind another")
			} else if lines.contains("hidden-window true") {
				Err("expected ${Spec.show_loc(l)} to be visible, but its window is hidden")
			} else {
				Ok({})
			}
		}
		ExpectAbsent(l) => {
			f = found(lines)
			if (f.count == 0) Ok({}) else Err("expected no ${Spec.show_loc(l)}, saw ${count_text(f.count)}")
		}
		ExpectTextRange(l, a, b) => {
			want = "selection ${a.to_str()} ${b.to_str()}"
			if (lines == [want]) Ok({}) else Err("expected ${want} for ${Spec.show_loc(l)}, saw ${Str.join_with(lines, ", ")}")
		}
		ExpectTokenList(l, kind, want) => {
			field = token_observation(kind)
			items = lines.keep_if(|line| line.starts_with("item ")).map(|line| unescape(line.drop_prefix("item ")))
			if lines.first() == Ok(field) and items == want {
				Ok({})
			} else {
				Err("expected ${Spec.show_loc(l)} to show ${field} ${Str.inspect(want)}, saw ${Str.inspect(items)}")
			}
		}
		ExpectText(l, want) => {
			f = one(l, found(lines))?
			if (f.text == want) Ok({}) else Err("expected ${Spec.show_loc(l)} to show ${Str.inspect(want)}, saw ${Str.inspect(f.text)}")
		}
		ExpectChecked(l, want) => {
			f = one(l, found(lines))?
			if f.checked.is_empty() {
				Err("expected ${Spec.show_loc(l)} to be ${check_description(want)}, saw a control without a checked state")
			} else if f.checked == want {
				Ok({})
			} else {
				Err("expected ${Spec.show_loc(l)} to be ${check_description(want)}, saw it ${check_description(f.checked)}")
			}
		}
		ExpectExpanded(l, want) => {
			wanted = if (want) "true" else "false"
			match lines {
				[actual] if actual == wanted => Ok({})
				[actual] if actual == "true" or actual == "false" => Err("expected ${Spec.show_loc(l)} to be expanded ${wanted}, saw ${actual}")
				_ => Err("the host did not report whether ${Spec.show_loc(l)} was expanded")
			}
		}
		ExpectSelected(l, want) => {
			f = one(l, found(lines))?
			wanted = if (want) "true" else "false"
			if f.selected.is_empty() {
				Err("expected ${Spec.show_loc(l)} to be a list row")
			} else if f.selected == wanted {
				Ok({})
			} else {
				Err("expected ${Spec.show_loc(l)} to be selected ${wanted}, saw ${f.selected}")
			}
		}
		ExpectSort(sort) => {
			(want, description) = match sort {
				Unsorted => ("none", "unsorted")
				Sorted(key, direction) => ("${direction} ${key}", "sorted by ${Str.inspect(key)} ${direction}")
			}
			match lines {
				[actual] if unescape(actual) == want => Ok({})
				["none"] => Err("expected the list to be ${description}, saw it unsorted")
				[actual] => Err("expected the list to be ${description}, saw ${Str.inspect(unescape(actual))}")
				_ => Err("the host did not report the list sort state")
			}
		}
		ExpectSplit(l, check) => {
			f = one(l, found(lines))?
			(field, want, saw) = match check {
				Primary(points) => ("primary", points.to_str(), f.primary)
				Collapsed(state) => ("collapsed", state, f.collapsed)
			}
			if saw.is_empty() {
				Err("expected ${Spec.show_loc(l)} to be a split pane")
			} else if saw == want {
				Ok({})
			} else {
				Err("expected ${Spec.show_loc(l)} :${field} ${want}, saw ${saw}")
			}
		}
		ExpectDisabled(l, want) => {
			f = one(l, found(lines))?
			wanted = if (want) "true" else "false"
			if f.disabled.is_empty() {
				Err("expected ${Spec.show_loc(l)} to be ${if (want) "disabled" else "enabled"}, saw something that is not a control")
			} else if f.disabled == wanted {
				Ok({})
			} else {
				Err("expected ${Spec.show_loc(l)} to be ${if (want) "disabled" else "enabled"}, saw it ${if (want) "enabled" else "disabled"}")
			}
		}
		Picker(l, { set: Bool.False, value, .. }) =>
			if lines == [value] {
				Ok({})
			} else {
				Err("expected ${Spec.show_loc(l)} to show ${value}, saw ${Str.join_with(lines, ", ")}")
			}
		ExpectFocused(l) =>
			if lines == ["focused true"] {
				Ok({})
			} else {
				Err("expected focus on ${Spec.show_loc(l)}")
			}
		ExpectTabOrder(want) => tab_order_matches(want, lines)
		ExpectAligned(want) => aligned(want, lines)
		ExpectWorkers(counts) => counts_match(counts, lines, "the worker pool's")
		ExpectHandles(counts) => counts_match(counts, lines, "the app's open handles to be")
		ExpectStoredFile(key, path) => match lines {
			["same"] => Ok({})
			["missing"] => Err("expected a file stored as ${Str.inspect(key)}, and nothing is")
			["different"] => Err("the file stored as ${Str.inspect(key)} differs from ${path}")
			_ => Err("the host could not read the file stored as ${Str.inspect(key)}")
		}
		ExpectNoStoredFile(key) => if (lines == ["missing"]) Ok({}) else Err("expected nothing stored as ${Str.inspect(key)}, and a file is")
		ExpectNoSavedFile(name) => if (lines == ["missing"]) Ok({}) else Err("expected no file saved as ${Str.inspect(name)}, and there is one")
		ExpectSavedText(name, want) => match lines {
			["missing"] => Err("expected a file saved as ${Str.inspect(name)}, and there is none")
			[line] => {
				saw = unescape(line.drop_prefix("text "))
				if (saw == want) Ok({}) else Err("expected ${Str.inspect(name)} to hold ${Str.inspect(want)}, saw ${Str.inspect(saw)}")
			}
			_ => Err("the host could not read the file saved as ${Str.inspect(name)}")
		}
		ExpectPrinted(want, pages) => match lines {
			[title, count] => {
				saw = unescape(title.drop_prefix("title "))
				if saw != want {
					Err("expected ${Str.inspect(want)} to be printed, saw ${Str.inspect(saw)}")
				} else match pages {
					Pages(number) if count != "pages ${number.to_str()}" => Err("expected ${Str.inspect(want)} to have ${number.to_str()} pages, saw ${count}")
					_ => Ok({})
				}
			}
			_ => Err("expected ${Str.inspect(want)} to be printed, and nothing was")
		}
		ExpectPage(page, want) => {
			saw = lines.keep_if(|line| line.starts_with("item ")).map(|line| unescape(line.drop_prefix("item ")))
			match (lines, want.drop_if(|text| saw.contains(text))) {
				([count], _) if count.starts_with("pages ") => Err("expected a page ${page.to_str()}, and the document has ${count}")
				(_, []) => Ok({})
				(_, missing) => Err("expected ${Str.join_with(missing.map(Str.inspect), ", ")} on page ${page.to_str()}, saw ${if (saw.is_empty()) "nothing" else Str.join_with(saw.map(Str.inspect), ", ")}")
			}
		}
		ExpectClipboard(want) => match lines {
			[_, board, line] => {
				saw = unescape(line.drop_prefix("text "))
				if (saw == want) Ok({}) else Err("expected the clipboard to hold ${Str.inspect(want)}, saw ${Str.inspect(saw)}: ${clipboard_state(board)}")
			}
			[_, board] => Err("expected the clipboard to hold ${Str.inspect(want)}, and it has no text: ${clipboard_state(board)}")
			_ => Err("the host could not read the clipboard")
		}
		ExpectClipboardTypes(want) => match lines {
			[line, board, ..] => {
				saw = line.drop_prefix("types ").split_on(" ").drop_if(Str.is_empty)
				listed = |types| if (types.is_empty()) "nothing" else Str.join_with(types, ", ")
				if (Set.from_list(saw) == Set.from_list(want)) Ok({}) else Err("expected ${listed(want)} on the clipboard, saw ${listed(saw)}: ${clipboard_state(board)}")
			}
			_ => Err("the host could not read the clipboard")
		}
		ExpectNotification(want) => {
			state = if (want.state == Shown) "shown" else "waiting"
			line = "${state} ${Str.join_with(notification_fields(want).map(escape), "\t")}"
			if (lines.contains(line)) Ok({}) else Err("expected ${line}, saw ${held_notifications(lines)}")
		}
		ExpectNoNotification(tag) => {
			names = |line| {
				rest = line.drop_prefix("shown ").drop_prefix("waiting ")
				(rest.split_on("\t").first() ?? "") == escape(tag)
			}
			if (lines.any(names)) Err("expected no notification ${Str.inspect(tag)}, saw ${held_notifications(lines)}") else Ok({})
		}
		ExpectOpened(want) => same_items(want, lines, "to be opened")
		ExpectShownInFinder(want) => same_items(want, lines, "to be shown in Finder")
		ExpectQuickLook(Closed) => same_items([], lines, "to be shown in Quick Look")
		ExpectQuickLook(Showing(name)) => same_items([name], lines, "to be shown in Quick Look")
		ExpectMetricDelta(name, want) => metric_delta(name, lines, mark, |d| d == want, "exactly ${want.to_str()}")
		ExpectMetricDeltaAtMost(name, most, _) => metric_delta(name, lines, mark, |d| d <= most, "at most ${most.to_str()}")
		# `judge` holds these to the bound of the build's profile.
		ExpectAllocationsAtMost(_) | ExpectAllocatedBytesAtMost(_) => Ok({})
		ExpectNoNewLiveAllocations => metric_delta("live_allocations", lines, mark, |d| d <= 0, "at most 0 (nothing left behind)")
		ExpectMediaSubscriptions(query, want) => match lines {
			[line] => match line.split_on(" ") {
				["subscriptions", count] => match U64.from_str(count) {
					Ok(got) if got == want.to_u64_wrap() => Ok({})
					Ok(got) => Err("expected ${want.to_str()} media subscriptions for ${Str.inspect(query)}, saw ${got.to_str()}")
					Err(_) => Err("the host did not report a valid media subscription count")
				}
				_ => Err("the host did not report a valid media subscription count")
			}
			_ => Err("the host did not report a valid media subscription count")
		}
		ExpectAnnouncement(number, text, politeness) => {
			word = match politeness {
				Polite => "polite"
				Assertive => "assertive"
			}
			want = "${word} ${quote_host_text(text)}"
			match lines {
				[got] if got == want => Ok({})
				[got] => Err("expected announcement #${number.to_str()} to be ${want}, saw ${got}")
				_ => Err("expected announcement #${number.to_str()} to be ${want}, saw no such announcement")
			}
		}
		ExpectAnnouncements(count) => {
			want = count.to_str()
			match lines {
				[saw] if saw == "count ${want}" => Ok({})
				[saw] => Err("expected ${want} announcements, saw ${saw.drop_prefix("count ")}")
				_ => Err("expected ${want} announcements, saw no announcement count")
			}
		}
		ExpectPendingEffects(want) => {
			e = effects(lines)
			pending = e.issued.keep_if(|x| x.state == "pending" and x.kind != "interval")
			count = pending.len() + e.work + e.files
			if count == want.to_u64_wrap() {
				Ok({})
			} else {
				listed = pending.map(|x| "#${x.k} ${x.kind}").concat(if (e.work > 0) ["${e.work.to_str()} worker jobs"] else []).concat(if (e.files > 0) ["${e.files.to_str()} file operations"] else [])
				Err("expected ${want.to_str()} pending effects, saw ${count.to_str()}${if (listed.is_empty()) "" else ": ${Str.join_with(listed, ", ")}"}")
			}
		}
		ExpectWaitingEffects(want) => {
			waiting = effects(lines).waiting
			if (waiting == want.to_u64_wrap()) Ok({}) else Err("expected ${want.to_str()} posted requests to wait for a slot, saw ${waiting.to_str()}")
		}
		ExpectInterval(ms, want) => {
			live = effects(lines).issued.keep_if(|x| x.kind == "interval" and x.state == "pending" and x.ms == ms.to_str()).len()
			if (live == want.to_u64_wrap()) Ok({}) else Err("expected ${want.to_str()} live intervals of ${ms.to_str()} ms, saw ${live.to_str()}")
		}
		ExpectRequest(n, fields) => {
			e = effects(lines)
			key = n.to_str()
			match e.issued.find_first(|x| x.k == key) {
				Err(_) => Err("expected effect #${key} to be an HTTP request, saw only ${e.issued.len().to_str()} effects issued")
				Ok(x) if x.kind != "http" and x.kind != "upload" => Err("expected effect #${key} to be an HTTP request, saw a ${x.kind}")
				Ok(_) => {
					request = request_fields_after_effect(lines, key)
					first_values = request.fold(Dict.empty(), |acc, { field, value }| if (acc.get(field).is_ok()) acc else acc.insert(field, value))
					wrong = fields.keep_if(|f| first_values.get(f.field) != Ok(f.value))
					if wrong.is_empty() {
						Ok({})
					} else {
						wrong_fields = wrong.fold(Set.empty(), |acc, f| acc.insert(f.field))
						shown = |list| Str.join_with(list.map(|{ field, value }| ":${field} ${Str.inspect(value)}"), " ")
						Err("expected request #${key} to have ${shown(wrong)}, saw ${shown(request.keep_if(|r| wrong_fields.contains(r.field)))}")
					}
				}
			}
		}
		ExpectEffectState(n, state) => {
			e = effects(lines)
			match e.issued.find_first(|x| x.k == n.to_str()) {
				Ok(x) if x.state == state => Ok({})
				Ok(x) => Err("expected effect #${n.to_str()} (a ${x.kind}) to be ${state}, saw it ${x.state}")
				Err(_) => Err("expected effect #${n.to_str()} to be ${state}, saw only ${e.issued.len().to_str()} effects issued")
			}
		}
		ExpectProbe(l, x, y, want) => probe_expect("${Spec.show_loc(l)}'s colour at ${x.to_str()},${y.to_str()}", want, lines)
		ExpectSurfaces(want) => fields_expect("the surfaces'", want, lines)
		ExpectAudioStatus(want) => fields_expect("the playback session's", want, lines)
		ExpectTone(hz, want) => fields_expect("the ${hz.to_str()} Hz component's", [{ field: "level", value: want }], lines)
		ExpectEq(want) => fields_expect("the EQ's", want, lines)
		ExpectSnapshot(want) => fields_expect("the newest measurement's", want, lines)
		ExpectHistory(want) => fields_expect("the kept measurements'", want, lines)
		ExpectSources(want) => fields_expect("the audio sources'", want, lines)
		ExpectAvOffset(want) => bounds_expect("the audio/visual offsets'", want, lines)
		ExpectFramePacing(want) => bounds_expect("the frame pacing's", want, lines)
		Press({ key, heard: Heard(want) }) => {
			got = lines.contains("heard true")
			if (got == want) Ok({}) else Err("expected ${key.to_str()} to be ${if (want) "heard" else "not heard"} by the app, saw it ${if (got) "heard" else "not heard"}")
		}
		_ => Ok({})
	}
}

## Whether a report's `name value` lines hold every field wanted, as text.
fields_expect : Str, List(Spec.Field), List(Str) -> Try({}, Str)
fields_expect = |what, want, lines| {
	seen = lines.keep_oks(
		|line|
			match line.split_on(" ") {
				[field, .. as rest] if !field.is_empty() => Ok({ field, value: unescape(Str.join_with(rest, " ")) })
				_ => Err(NotAField)
			},
	)
	wrong = want.keep_if(|w| seen.find_first(|s| s.field == w.field) != Ok(w))
	if wrong.is_empty() {
		Ok({})
	} else {
		shown = |list| Str.join_with(list.map(|{ field, value }| ":${field} ${Str.inspect(value)}"), " ")
		saw = wrong.map(|w| seen.find_first(|s| s.field == w.field) ?? { field: w.field, value: "nothing" })
		Err("expected ${what} ${shown(wrong)}, saw ${shown(saw)}")
	}
}

## Whether a probe's `name value` lines hold every channel wanted, each
## within the probe's `:tolerance` in percentage points (0, exactly, when
## it names none).
probe_expect : Str, List(Spec.Field), List(Str) -> Try({}, Str)
probe_expect = |what, want, lines| {
	tolerance = want.find_first(|w| w.field == "tolerance").map_ok(|w| I64.from_str(w.value) ?? 0) ?? 0
	seen = |name|
		lines.keep_oks(
			|line|
				match line.split_on(" ") {
					[field, value] if field == name => I64.from_str(value).map_err(|_| NotANumber)
					_ => Err(NotANumber)
				},
		).first()
	wrong = want.keep_if(
		|w|
			if w.field == "tolerance" {
				Bool.False
			} else {
				match (seen(w.field), I64.from_str(w.value)) {
					(Ok(got), Ok(n)) => (got - n).abs() > tolerance
					_ => Bool.True
				}
			},
	)
	if wrong.is_empty() {
		Ok({})
	} else {
		shown = |list| Str.join_with(list.map(|{ field, value }| ":${field} ${value}"), " ")
		saw = wrong.map(|w| { field: w.field, value: seen(w.field).map_ok(|n| n.to_str()) ?? "nothing" })
		within = if (tolerance > 0) " (within ${tolerance.to_str()})" else ""
		Err("expected ${what} ${shown(wrong)}${within}, saw ${shown(saw)}")
	}
}

## Whether a timing report's `name value` lines keep within every bound
## wanted (`Spec.timing_bounds`), each a number in milliseconds or a count.
bounds_expect : Str, List(Spec.Field), List(Str) -> Try({}, Str)
bounds_expect = |what, want, lines| {
	seen = |name|
		lines.keep_oks(
			|line|
				match line.split_on(" ") {
					[field, value] if field == name => F64.from_str(value).map_err(|_| NotANumber)
					_ => Err(NotANumber)
				},
		).first()
	var $wrong = []
	for w in want {
		bound = Spec.timing_bounds.find_first(|b| b.field == w.field) ?? { field: w.field, reads: w.field, least: Bool.False, size: Bool.False }
		limit = F64.from_str(w.value) ?? 0
		held = match seen(bound.reads) {
			Ok(v) => {
				got = if (bound.size and v < 0) -v else v
				if (bound.least) got >= limit else got <= limit
			}
			Err(_) => Bool.False
		}
		if !held {
			saw = lines.find_first(|l| l.starts_with("${bound.reads} ")).map_ok(|l| l.drop_prefix("${bound.reads} ")) ?? "nothing"
			$wrong = $wrong.append(":${w.field} ${w.value}, saw ${bound.reads} ${saw}")
		}
	}
	if $wrong.is_empty() {
		Ok({})
	} else {
		report = lines.find_first(|l| l.starts_with("offsets ")) ?? ""
		Err("expected ${what} ${Str.join_with($wrong, "; ")}${if (report.is_empty()) "" else " (${report})"}")
	}
}

## What a `metrics` observation holds: the work counters (`work HEX`, the
## work record's bytes) and the page heap's counts (`heap NAME N`).
Counters : { work : List(U64), heap : List({ name : Str, value : I64 }) }

counters_of : List(Str) -> Counters
counters_of = |lines| {
	work = match lines.find_first(|line| line.starts_with("work ")) {
		Ok(line) => Spec.work_counters(hex_bytes(line.drop_prefix("work ")))
		Err(_) => []
	}
	heap = lines.keep_oks(
		|line|
			match line.split_on(" ") {
				["heap", name, n] => I64.from_str(n).map_ok(|value| { name, value }).map_err(|_| NotACount)
				_ => Err(NotACount)
			},
	)
	{ work, heap }
}

## A metric's value in an observation's counters.
value_of : Counters, Str -> I64
value_of = |c, name| {
	heap = |n| c.heap.find_first(|h| h.name == n).map_ok(|h| h.value) ?? 0
	if name == "live_allocations" {
		heap("allocations") - heap("deallocations")
	} else if Spec.heap_metrics.contains(name) {
		heap(name)
	} else {
		(Spec.metric(c.work, name) ?? 0).to_i64_wrap()
	}
}

## How a metric changed from the mark (or, with none, from the window's
## mount) to these counters, and which it was measured from.
change : Str, Counters, Try(Counters, [NoMark]) -> (I64, Str)
change = |name, now, mark|
	match mark {
		Ok(before) => (value_of(now, name) - value_of(before, name), "since (mark-metrics)")
		Err(NoMark) => (value_of(now, name), "since the window mounted")
	}

hex_bytes : Str -> List(U8)
hex_bytes = |text| {
	digits = text.to_utf8().map(|c| if (c >= 'a') c - 'a' + 10 else c - '0')
	var $out = []
	var $i = 0.U64
	while $i + 1 < digits.len() {
		$out = $out.append((digits.get($i) ?? 0) * 16 + (digits.get($i + 1) ?? 0))
		$i = $i + 2
	}
	$out
}

metric_delta : Str, List(Str), Try(Counters, [NoMark]), (I64 -> Bool), Str -> Try({}, Str)
metric_delta = |name, lines, mark, holds, wanted| {
	(delta, since) = change(name, counters_of(lines), mark)
	if (holds(delta)) Ok({}) else Err("expected ${name} to change by ${wanted} ${since}, saw ${delta.to_str()}")
}

## Whether a step expects a metric.
is_metric : Spec.Op -> Bool
is_metric = |op|
	match op {
		ExpectMetricDelta(_, _) | ExpectMetricDeltaAtMost(_, _, _) | ExpectAllocationsAtMost(_) | ExpectAllocatedBytesAtMost(_) | ExpectNoNewLiveAllocations => Bool.True
		_ => Bool.False
	}

## The bounds of an allocation step, one for each profile that has one.
caps : List(Spec.Sx) -> Try(Spec.Caps, [BadCaps])
caps = |args| match args {
	[Int(n, pos)] if n >= 0 => Ok({ speed: AtMost(n, pos), dev: NoCap })
	[Sym(":dev", _), Int(n, pos)] if n >= 0 => Ok({ speed: NoCap, dev: AtMost(n, pos) })
	[Int(n, pos), Sym(":dev", _), Int(m, dev_pos)] if n >= 0 and m >= 0 => Ok({ speed: AtMost(n, pos), dev: AtMost(m, dev_pos) })
	_ => Err(BadCaps)
}

## A ratcheted bound's metric, and its bound in this build's profile.
bound_of : Spec.Op, Spec.Bounds -> Try({ name : Str, cap : Spec.Cap, other : Spec.Cap }, [NotABound])
bound_of = |op, bounds_mode| {
	chosen = |name, { speed, dev }| match bounds_mode {
		Judged => Ok({ name, cap: speed, other: dev })
		Reported(Dev) => Ok({ name, cap: dev, other: speed })
		Reported(_) => Ok({ name, cap: NoCap, other: speed })
	}
	match op {
		ExpectMetricDeltaAtMost(name, most, pos) if Spec.ratcheted.contains(name) => chosen(name, { speed: AtMost(most, pos), dev: NoCap })
		ExpectAllocationsAtMost(both) => chosen("allocations", both)
		ExpectAllocatedBytesAtMost(both) => chosen("allocated_bytes", both)
		_ => Err(NotABound)
	}
}

## The byte offset of a position in the source, counted as the reader counts.
offset_of : List(U8), Spec.Pos -> U64
offset_of = |bytes, pos| {
	var $r = { bytes, at: 0, line: 1, column: 1 }
	while $r.at < bytes.len() and ($r.line < pos.line or ($r.line == pos.line and $r.column < pos.column)) {
		$r = advance($r)
	}
	$r.at
}

## The source with each edit made. They are in the order of the source.
apply_edits : List(U8), List({ start : U64, end : U64, text : Str }) -> Str
apply_edits = |bytes, edits| {
	var $out = []
	var $at = 0.U64
	for edit in edits {
		$out = $out.concat(bytes.sublist({ start: $at, len: edit.start - $at })).concat(edit.text.to_utf8())
		$at = edit.end
	}
	Str.from_utf8_lossy($out.concat(bytes.drop_first($at)))
}

## The end of a number, including any sign.
number_end : List(U8), U64 -> U64
number_end = |bytes, at| {
	var $i = at
	while $i < bytes.len() and !is_delimiter(bytes.get($i) ?? ' ') {
		$i = $i + 1
	}
	$i
}

## The effects the app issued in this window, and the worker jobs and
## file operations in flight (`work N`, `files N`).
Effects : { issued : List({ k : Str, kind : Str, state : Str, ms : Str }), work : U64, files : U64, waiting : U64 }

effects : List(Str) -> Effects
effects = |lines|
	lines.fold(
		{ issued: [], work: 0, files: 0, waiting: 0 },
		|acc, line|
			match line.split_on(" ") {
				["effect", k, kind, state, ms] => { ..acc, issued: acc.issued.append({ k, kind, state, ms }) }
				["work", n] => { ..acc, work: U64.from_str(n) ?? 0 }
				["files", n] => { ..acc, files: U64.from_str(n) ?? 0 }
				["waiting", n] => { ..acc, waiting: U64.from_str(n) ?? 0 }
				_ => acc
			},
	)

## Collect request lines for the selected effect after its first declaration.
## A repeated declaration leaves that first effect's request fields in place.
request_fields_after_effect : List(Str), Str -> List(Spec.Field)
request_fields_after_effect = |lines, key| {
	var $issued = Bool.False
	var $fields = []
	for line in lines {
		match line.split_on(" ") {
			["effect", k, _, _, _] if k == key => {
				$issued = Bool.True
			}
			["request", k, field, .. as rest] if $issued and k == key => {
				$fields = $fields.append({ field, value: unescape(Str.join_with(rest, " ")) })
			}
			_ => {}
		}
	}
	$fields
}

## The one thing a locator found, or why there was not exactly one.
one : Spec.Loc, Found -> Try(Found, Str)
one = |l, f|
	if f.count == 1 {
		Ok(f)
	} else {
		Err("expected one ${Spec.show_loc(l)}, saw ${count_text(f.count)}${nearest_text(l, f.candidates)}")
	}

count_text : U64 -> Str
count_text = |n| if (n == 0) "none" else if (n == 1) "one" else "${n.to_str()} of them"

## Up to three candidates nearest the locator's text, for a miss.
nearest_text : Spec.Loc, List(Str) -> Str
nearest_text = |l, candidates| {
	want = match l.last() {
		Ok({ target: Named(text), .. }) | Ok({ target: NamedNth(text, _), .. }) => text
		_ => ""
	}
	near = nearest(want, candidates)
	if near.is_empty() {
		""
	} else {
		"; the nearest are ${Str.join_with(near.map(Str.inspect), ", ")}"
	}
}

nearest : Str, List(Str) -> List(Str)
nearest = |want, candidates| {
	w = want.to_utf8()
	candidates
		.map(|c| { c, d: distance(w, c.to_utf8()) })
		.sort_with(|a, b| if (a.d < b.d) Before else if (a.d > b.d) After else Same)
		.take_first(3)
		.map(|x| x.c)
}

## The edit distance between two byte strings.
distance : List(U8), List(U8) -> U64
distance = |a, b| {
	var $row = List.repeat(0.U64, b.len() + 1).map_with_index(|_, i| i)
	var $i = 0.U64
	for x in a {
		$i = $i + 1
		var $prev = $row
		var $next = [$i]
		var $j = 0.U64
		for y in b {
			$j = $j + 1
			cost = if (x == y) 0 else 1
			best = min2(min2(($prev.get($j) ?? 0) + 1, ($next.get($j - 1) ?? 0) + 1), ($prev.get($j - 1) ?? 0) + cost)
			$next = $next.append(best)
		}
		$row = $next
	}
	$row.last() ?? 0
}

parse_observed_menu : List(Str) -> Try(List(Spec.MenuNode), Spec.Problem)
parse_observed_menu = |lines| Spec.parse_menu_bar(read_one(Str.join_with(lines, "\n"), 0)?)

contains_menus : List(Spec.MenuNode), List(Spec.MenuNode) -> Try({}, Str)
contains_menus = |want, got| {
	var $remaining = got
	for expected in want {
		index = $remaining.find_first_index(|actual| actual == expected)
			? |_| {
				title = menu_title(expected)
				missing = "menu-bar: could not find ${quote(title)} in the expected order"
				match $remaining.find_first(|actual| menu_title(actual) == title) {
					Ok(actual) => match compare_menu_items([expected], [actual], ["menu-bar"]) {
						Err(message) => message
						Ok({}) => missing
					}
					Err(_) => missing
				}
			}
		$remaining = $remaining.drop_first(index + 1)
	}
	Ok({})
}

menu_title : Spec.MenuNode -> Str
menu_title = |node| match node {
	Menu({ title, .. }) => title
	_ => crash "expected a top-level menu"
}

compare_menu_items : List(Spec.MenuNode), List(Spec.MenuNode), List(Str) -> Try({}, Str)
compare_menu_items = |want, got, path| {
	if want.len() != got.len() {
		return Err("at ${Str.join_with(path, "/")}: expected ${want.len().to_str()} entries, saw ${got.len().to_str()}")
	}
	var $i = 0
	for expected in want {
		actual = got.get($i) ?? crash "missing observed menu entry"
		match (expected, actual) {
			(Menu({ title, items }), Menu(other)) if title == other.title =>
				compare_menu_items(items, other.items, path.append(title))?
			_ if expected == actual => {}
			_ => return Err("at ${Str.join_with(path, "/")} entry ${($i + 1).to_str()}: expected ${menu_form(expected)}, saw ${menu_form(actual)}")
		}
		$i = $i + 1
	}
	Ok({})
}

## Whether the tree the host showed (`lines`, one node a line) matches the
## one expected, written as `want`.
dump_matches : Str, List(Str) -> Try({}, Str)
dump_matches = |want, lines|
	match (read_one(want, 0), read_one(Str.join_with(lines, "\n"), 0)) {
		(Ok(w), Ok(g)) => tree_matches(w, g, [head_of(g)]).map_err(|message| "${message} (record an intended change with `test --update`)")
		(_, Err(problem)) => Err("expected a view tree, saw something unreadable (${problem.message}): ${Str.join_with(lines, " ")}")
		(Err(problem), _) => Err("the expected tree is unreadable: ${problem.message}")
	}

## Whether an expected accessibility tree matches the one the run showed,
## so that `--update` leaves it as written.
accessibility_current = |tree, lines|
	match (tree, observed_accessibility(lines)) {
		(Expected(want), Ok(node)) => Spec.judge_accessibility(want, node).is_ok()
		_ => Bool.False
	}

## How far a size may move between systems, in points: the system's fonts
## decide it.
tolerance_pt : I64
tolerance_pt = 4

## The keywords whose numbers are sizes, which match within the tolerance.
sizes : List(Str)
sizes = [":width", ":height", ":content-width", ":content-height"]

## Whether `got` matches `want`, node by node: `_` matches anything, a
## list matches a list of the same kind and as many items, each matching,
## and a size within `tolerance_pt`. A mismatch names the first differing
## node by its path, such as `window/vstack/hstack#3/button#2` (`#k` is a
## node's place among its parent's nodes, from 1).
tree_matches : Spec.Sx, Spec.Sx, List(Str) -> Try({}, Str)
tree_matches = |want, got, trail| {
	at = Str.join_with(trail, "/")
	match (want, got) {
		(Sym("_", _), _) => Ok({})
		(List(ws, _), List(gs, _)) => {
			if head_of(want) != head_of(got) {
				return Err("at ${at}: expected (${head_of(want)} …), saw ${render_short(got)}")
			}
			if ws.len() != gs.len() {
				return Err("at ${at}: expected ${render_short(want)}, saw ${render_short(got)}")
			}
			var $child = 0.U64
			var $prev = ""
			for (w, g) in List.map2(ws, gs, |a, b| (a, b)) {
				name = head_of(g)
				match (w, g) {
					(Int(a, _), Int(b, _)) if sizes.contains($prev) and (a - b).abs() <= tolerance_pt => {}
					(_, List(_, _)) => {
						$child = $child + 1
						tree_matches(w, g, trail.append("${name}#${$child.to_str()}"))?
					}
					_ =>
						if !same_atom(w, g) {
							what = if ($prev.starts_with(":")) " ${$prev}" else ""
							return Err("at ${at}${what}: expected ${render(w)}, saw ${render(g)}")
						}
				}
				$prev = match w {
					Sym(word, _) => word
					_ => ""
				}
			}
			Ok({})
		}
		_ => if (same_atom(want, got)) Ok({}) else Err("at ${at}: expected ${render(want)}, saw ${render(got)}")
	}
}

## A list's kind, its first word; empty for anything else.
head_of : Spec.Sx -> Str
head_of = |sx|
	match sx {
		List([Sym(h, _), ..], _) => h
		_ => ""
	}

same_atom : Spec.Sx, Spec.Sx -> Bool
same_atom = |a, b|
	match (a, b) {
		(Sym("_", _), _) => Bool.True
		(Sym(x, _), Sym(y, _)) => x == y
		(Text(x, _), Text(y, _)) => x == y
		(Int(x, _), Int(y, _)) => x == y
		_ => Bool.False
	}

## An s-expression as canonical text, on one line.
render : Spec.Sx -> Str
render = |sx|
	match sx {
		Sym(word, _) => word
		Text(text, _) => quote(text)
		Int(n, _) => n.to_str()
		List(items, _) => "(${Str.join_with(items.map(render), " ")})"
	}

## A node's head, without what it holds, for a message.
render_short : Spec.Sx -> Str
render_short = |sx|
	match sx {
		List(items, _) => {
			atoms = items.keep_if(
				|i| match i {
					List(_, _) => Bool.False
					_ => Bool.True
				},
			)
			held = items.len() - atoms.len()
			"(${Str.join_with(atoms.map(render), " ")}${if (held > 0) " …${held.to_str()} nodes" else ""})"
		}
		other => render(other)
	}

quote : Str -> Str
quote = |text| quote_host_text(text).replace_each("\r", "\\r")

# Host.quote preserves carriage returns within a quoted observation.
quote_host_text : Str -> Str
quote_host_text = |text| "\"${text.replace_each("\\", "\\\\").replace_each("\"", "\\\"").replace_each("\n", "\\n").replace_each("\t", "\\t")}\""

## A tree a spec expects, of the kind `head` (any kind, when empty), or `_`.
tree_of : Spec.Sx, Str -> Try(Spec.Tree, Spec.Problem)
tree_of = |sx, kind|
	match sx {
		Sym("_", pos) => Ok({ text: "_", pos })
		List([Sym(h, _), ..], { pos, .. }) if kind.is_empty() or h == kind => Ok({ text: render(sx), pos })
		other => Err({ pos: pos_of(other), message: if (kind.is_empty()) "expected a view tree, such as (button \"+\"), or _" else "expected the window's tree, (${kind} :width W :height H …), or _" })
	}

## The end of the form that starts at `at`: past its closing parenthesis,
## its closing quote, or its last character.
form_end : List(U8), U64 -> U64
form_end = |bytes, at| {
	var $i = at
	var $depth = 0.U64
	var $in_text = Bool.False
	var $in_comment = Bool.False
	while $i < bytes.len() {
		b = bytes.get($i) ?? 0
		if $in_comment {
			$in_comment = b != '\n'
		} else if $in_text {
			if b == '\\' {
				$i = $i + 1
			} else if b == '"' {
				$in_text = Bool.False
				if $depth == 0 {
					return $i + 1
				}
			}
		} else if $depth == 0 and $i > at and is_delimiter(b) {
			return $i
		} else if b == ';' {
			$in_comment = Bool.True
		} else if b == '"' {
			$in_text = Bool.True
		} else if b == '(' {
			$depth = $depth + 1
		} else if b == ')' {
			if $depth <= 1 {
				return $i + 1
			}
			$depth = $depth - 1
		}
		$i = $i + 1
	}
	$i
}

## The tree the host showed, a node a line, each line after the first
## indented to `column`.
dump_literal : List(Str), U64 -> Str
dump_literal = |lines, column| {
	pad = Str.join_with(List.repeat(" ", column), "")
	Str.join_with(lines.map_with_index(|line, i| if (i == 0) line else "${pad}${line}"), "\n")
}

failure_message : Str, List(Str) -> Str
failure_message = |message, lines| {
	f = found(lines)
	want = lines.find_first(|line| line.starts_with("want ")).map_ok(|line| unescape(line.drop_prefix("want "))) ?? ""
	near = nearest(want, f.candidates)
	if near.is_empty() {
		message
	} else {
		"${message}; the nearest are ${Str.join_with(near.map(Str.inspect), ", ")}"
	}
}

# ------------------------------------------------------------------ tests

counter_spec =
	\\(test "increment"
	\\  (steps
	\\    (click (button "+"))
	\\    (expect-text (text "1") "1") ; a comment
	\\    (expect-dump (window :width 360 :height 237
	\\                   (vstack :views 1
	\\                     (button "+"))))))
	\\

expect {
	parsed = Spec.parse(counter_spec)
	match parsed {
		Ok({ name, steps: [first, second, third], .. }) =>
			name == "increment"
				and first == { number: 1, pos: { line: 3, column: 5 }, op: Click([{ kind: "button", target: Named("+") }]), text: "(click (button \"+\"))" }
				and second.op == ExpectText([{ kind: "text", target: Named("1") }], "1")
				and (
					match third.op {
						ExpectDump({ text, pos }) => text == "(window :width 360 :height 237 (vstack :views 1 (button \"+\")))" and pos == { line: 5, column: 18 }
						_ => Bool.False
					}
				)
		_ => Bool.False
	}
}

## The app reads a file twice where once is enough. The sentence says which
## action did it, what was allowed and what else that action did.
expect {
	source = "(test \"inspect\" (steps (click (button \"Inspect\")) (await-work) (expect-work (file-read = 1) (main-wake <= 4))))"
	wasteful = Spec.read_run("@3 obs\n|native-work\n|step roc-turn 3\n|step file-read 2\n|step file-read-bytes 42\n|step main-wake 4\n@done\n")
	Spec.parse(source).map_ok(|parsed| Spec.judge(parsed, wasteful, Judged).problems.map(|problem| problem.message))
		== Ok(["expected file-read = 1 for (click (button \"Inspect\")), saw 2 (moved: roc-turn 3, file-read 2, file-read-bytes 42, main-wake 4)"])
}

## The app reads the file again after its bound was checked. The end of the
## spec holds the last measured action to that read too, and to no other bound.
expect {
	judged = |steps, printed| Spec.parse("(test \"late\" (steps ${steps}))").map_ok(|parsed| Spec.judge(parsed, Spec.read_run(printed), Judged).problems.map(|problem| (problem.pos.column, problem.message)))
	once = "(click (button \"A\")) (expect-work (file-read <= 1)) (expect-work (file-read-bytes <= 99))"
	seen = |k| "@${k} obs\n|native-work\n|step file-read 1\n"
	late = "@late\n|step file-read 1\n|step main-wake 1\n@done\n"
	message = "expected file-read <= 1 for (click (button \"A\")), saw 2 (moved: file-read 2, main-wake 1), after the measurement: file-read 1, main-wake 1"
	judged(once, "${seen("2")}${seen("3")}@done\n") == Ok([])
		and judged(once, "${seen("2")}${seen("3")}${late}") == Ok([(42, message)])
		and judged("${once} (click (button \"B\"))", "${seen("2")}${seen("3")}${late}") == Ok([(42, message)])
		and judged("(click (button \"A\")) (expect-work (file-read <= 1)) (await-work) (expect-work (file-read <= 2))", "${seen("2")}${seen("4")}${late}") == Ok([])
		and judged("(click (button \"A\")) (mark-metrics)", late) == Ok([])
}

## Lowering writes one line per step, with the locators' parts as fields.
expect
	Spec.parse(counter_spec).map_ok(Spec.lower)
		== Ok("roc-spec 1\n0\ttime\t0\n1\tclick\t1\tbutton\t+\n2\tfind\t1\ttext\t1\n3\tdump\n")

## Control locators keep all valid targets and the order of nested scopes.
expect {
	kinds = ["dropdown", "segmented", "switch", "radio-group", "slider", "color-well", "date-picker", "time-picker", "progress", "spinner", "image", "file-button", "drop-zone", "list"]
	forms = kinds.join_map(|kind| ["(expect-visible (${kind}))", "(expect-visible (${kind} 2))"])
	source = "(test \"x\" (steps ${Str.join_with(forms, " ")} (expect-visible (within (image \"Cover\") (file-button \"Open\")))))"
	rows = kinds.join_map(|kind| ["find\t1\t${kind}\t", "find\t1\t${kind}#\t2"]).append("find\t2\timage\tCover\tfile-button\tOpen")
	wire = "roc-spec 1\n0\ttime\t0\n".concat(Str.join_with(rows.map_with_index(|row, i| "${(i + 1).to_str()}\t${row}\n"), ""))
	Spec.parse(source).map_ok(Spec.lower) == Ok(wire)
}

## A switch and radio group can be named, and a mixed checkbox uses the find wire step.
expect {
	source = "(test \"x\" (steps (toggle (switch \"Wi-Fi\")) (choose (radio-group \"Method\") \"HEAD\") (expect-checked (checkbox \"All\") mixed)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\ttoggle\t1\tswitch\tWi-Fi\n2\tchoose-at\t1\tradio-group\tMethod\tHEAD\n3\tfind\t1\tcheckbox\tAll\n")
}

## A large selection repeats a few fixtures.
expect {
	wire = |steps| Spec.parse("(test \"x\" (steps ${steps}))").map_ok(Spec.lower)
	wire("(files (file-button) \"a\" \"b\" :times 2) (drop \"a\" :times 3)") == wire("(files (file-button) \"a\" \"b\" \"a\" \"b\") (drop \"a\" \"a\" \"a\")") and
		["0", "10001", "\"2\""].all(|count| wire("(drop \"a\" :times ${count})").is_err())
}

## Whoever takes a drag gets a file or none.
expect {
	source = "(test \"x\" (steps (drag-out (list-row 1)) (drag-out (text \"a\") :cancel) (expect-no-saved-file \"a.txt\")))"
	run = |line| Spec.read_run("@3 obs\n|${line}\n@done\n")
	match Spec.parse(source) {
		Ok(spec) =>
			Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\tdrag-out\t1\tlist-row#\t1\n2\tdrag-out\t1\ttext\ta\tcancel\n3\tobserve-saved\ta.txt\n"
				and Spec.judge(spec, run("missing"), Judged).problems.is_empty()
				and !Spec.judge(spec, run("text a"), Judged).problems.is_empty()
		Err(_) => Bool.False
	}
}

## A text is sent once, with how often it stands there.
expect {
	wire = |steps| Spec.parse("(test \"x\" (steps ${steps}))").map_ok(Spec.lower)
	wire("(copy-other-text \"a\\nb\") (copy-other-text \"a\" :times 9)") == Ok("roc-spec 1\n0\ttime\t0\n1\tcopy-other-text\t1\ta\\nb\n2\tcopy-other-text\t9\ta\n") and
		["(copy-other-text)", "(copy-other-text \"a\" \"b\")", "(copy-other-text \"a\" :times 0)"].all(|step| wire(step).is_err())
}

## Pictures can have a text beside them.
expect {
	wire = |steps| Spec.parse("(test \"x\" (steps ${steps}))").map_ok(Spec.lower)
	wire("(copy-pictures \"a.png\" \"b.tiff\") (copy-pictures \"a.png\" :times 2 :text \"c\")")
		== Ok("roc-spec 1\n0\ttime\t0\n1\tcopy-pictures\t\ta.png\tb.tiff\n2\tcopy-pictures\tc\ta.png\ta.png\n") and
		["(copy-pictures)", "(copy-pictures :text \"c\")", "(copy-pictures \"a.png\" :text \"\")"].all(|step| wire(step).is_err())
}

## A drop can have files that the other app still has to write.
expect {
	wire = |steps| Spec.parse("(test \"x\" (steps ${steps}))").map_ok(Spec.lower)
	wire("(drop \"a\" (promise \"b\")) (deliver-promise \"b\") (fail-promise \"b\") (stop-drop)")
		== Ok("roc-spec 1\n0\ttime\t0\n1\tdrop\tfile\ta\tpromise\tb\n2\tdeliver-promise\tb\n3\tfail-promise\tb\n4\tstop-drop\n") and
		wire("(drop (promise \"b\") :times 2)") == wire("(drop (promise \"b\") (promise \"b\"))") and
			["(drop (drop-zone))", "(drop (promise))", "(deliver-promise)", "(stop-drop \"b\")"].all(|step| wire(step).is_err())
}

## A spec changes a copy of a fixture, named by the fixture's path.
expect {
	source = "(test \"x\" (steps (save-file-at \"a.txt\") (expect-saved-text \"a.txt\" \"one\ttwo\") (cancel-save-file) (fail-save-file access-denied) (cancel-files) (folder \"tests/fixtures/release\")))"
	run = |line| Spec.read_run("@2 obs\n|${line}\n@done\n")
	match Spec.parse(source) {
		Ok(spec) =>
			Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\tsave-file-at\ta.txt\n2\tobserve-saved\ta.txt\n3\tcancel-save-file\n4\tfail-save-file\taccess-denied\n5\tcancel-files\n6\tfolder\ttests/fixtures/release\n"
				and Spec.judge(spec, run("text one\\ttwo"), Judged).problems.is_empty()
				and !Spec.judge(spec, run("missing"), Judged).problems.is_empty()
				and !Spec.judge(spec, run("text one"), Judged).problems.is_empty()
		Err(_) => Bool.False
	}
}

## Notifications in a spec, and what the host reports of them.
expect {
	source = "(test \"x\" (setup (notifications allowed) (posted-notification \"a\" \"A\" \"\" (date 2028 2 29) (time 9 0)) (click-notification \"a\")) (steps (answer-notifications later) (click-notification \"a\" \"done\") (expect-no-notification \"a\")))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n0\tnotifications\tallowed\n0\tposted-notification\ta\tA\t\t2028\t2\t29\t32400\n0\tclick-notification\ta\n1\tanswer-notifications\tlater\n2\tclick-notification\ta\tdone\n3\tobserve-notifications\n")
}

expect {
	run = |step| Spec.parse("(test \"x\" (steps (click-notification \"z\") (${step})))").map_ok(|spec| Spec.judge(spec, Spec.read_run("@2 obs\n|shown a\\tb\tA\t\n|waiting c\tC\td\t2028\t2\t29\t32405\n@done\n"), Judged).problems.is_empty())
	(run("expect-notification \"a\tb\" \"A\" \"\"") == Ok(Bool.True)
		and run("expect-notification \"c\" \"C\" \"d\"") == Ok(Bool.False)
		and run("expect-waiting-notification \"c\" \"C\" \"d\" (date 2028 2 29) (time 9 0 5)") == Ok(Bool.True)
		and run("expect-waiting-notification \"c\" \"C\" \"d\" (date 2028 2 29) (time 9 0)") == Ok(Bool.False)
		and run("expect-no-notification \"a\"") == Ok(Bool.True)
		and run("expect-no-notification \"c\"") == Ok(Bool.False)
		and run("expect-waiting-notification \"c\" \"C\" \"d\" (date 2028 2 29) (time 24 0)").is_err()
		and run("expect-notification \"\" \"C\" \"d\"").is_err())
}

## What the host reports of the clipboard, against what a spec expects.
expect {
	run = |step, line| Spec.parse("(test \"x\" (steps (clipboard-busy) (${step})))").map_ok(|spec| Spec.judge(spec, Spec.read_run("@2 obs\n${line}\n@done\n"), Judged).problems.is_empty())
	(run("expect-clipboard \"a\tb\"", "|types text\n|board b 1 1\n|text a\\tb") == Ok(Bool.True)
		and run("expect-clipboard \"a\"", "|types text\n|board b 1 1\n|text b") == Ok(Bool.False)
		and run("expect-clipboard \"\"", "|types png\n|board b 1 1") == Ok(Bool.False)
		and run("expect-clipboard-types html text", "|types text html\n|board b 1 1\n|text a") == Ok(Bool.True)
		and run("expect-clipboard-types text", "|types text html\n|board b 1 1\n|text a") == Ok(Bool.False)
		and run("expect-clipboard-types", "|types \n|board b - 0") == Ok(Bool.True)
		and run("expect-clipboard-types tiff", "|types \n|board b - 0").is_err())
}

## An empty clipboard says whether something else changed it.
expect clipboard_state("board b 3 4") == "something else changed the pasteboard b after the app's last copy, and its change count went from 3 to 4"
expect clipboard_state("board b 3 3") == "nothing else changed the pasteboard b after the app's last copy, and its change count is still 3"
expect clipboard_state("board b - 0") == "the app has copied nothing to the pasteboard b, whose change count is 0"

## What the host says was printed, against what a spec expects.
expect {
	run = |step, lines| Spec.parse("(test \"x\" (steps (print-to-pdf) (${step})))").map_ok(|spec| Spec.judge(spec, Spec.read_run("@2 obs\n${lines}@done\n"), Judged).problems.is_empty())
	(run("expect-printed \"A\"", "|title A\n|pages 3\n") == Ok(Bool.True)
		and run("expect-printed \"A\" :pages 3", "|title A\n|pages 3\n") == Ok(Bool.True)
		and run("expect-printed \"A\" :pages 2", "|title A\n|pages 3\n") == Ok(Bool.False)
		and run("expect-printed \"B\"", "|title A\n|pages 3\n") == Ok(Bool.False)
		and run("expect-printed \"A\"", "") == Ok(Bool.False)
		and run("expect-page 2 \"b\" \"a\"", "|item a\n|item b\n") == Ok(Bool.True)
		and run("expect-page 2 \"c\"", "|item a\n|item b\n") == Ok(Bool.False)
		and run("expect-page 9 \"a\"", "|pages 3\n") == Ok(Bool.False)
		and run("expect-page 2", "").is_err())
}

## What the host says was opened, against what a spec expects.
expect {
	run = |step, lines| Spec.parse("(test \"x\" (steps (fail-open) (${step})))").map_ok(|spec| Spec.judge(spec, Spec.read_run("@2 obs\n${lines}@done\n"), Judged).problems.is_empty())
	(run("expect-opened", "") == Ok(Bool.True)
		and run("expect-opened", "|item https://a/\n") == Ok(Bool.False)
		and run("expect-opened \"b.txt\" \"https://a/\"", "|item https://a/\n|item b.txt\n") == Ok(Bool.True)
		and run("expect-opened \"https://a/\"", "|item https://a/\n|item https://a/\n") == Ok(Bool.False)
		and run("expect-opened \"a\" \"a\" \"b\"", "|item a\n|item b\n|item b\n") == Ok(Bool.False)
		and run("expect-shown-in-finder \"a.txt\"", "|item a.txt\n") == Ok(Bool.True)
		and run("expect-shown-in-finder \"a.txt\"", "") == Ok(Bool.False)
		and run("expect-quick-look \"a.txt\"", "|item a.txt\n") == Ok(Bool.True)
		and run("expect-quick-look \"a.txt\"", "") == Ok(Bool.False)
		and run("expect-quick-look", "") == Ok(Bool.True)
		and run("expect-quick-look", "|item a.txt\n") == Ok(Bool.False)
		and run("expect-opened files", "").is_err())
}

expect {
	source = "(test \"x\" (setup (stored-file \"a\" \"f.txt\")) (steps (fail-store \"a\" disk-full) (expect-stored-file \"a\" \"f.txt\") (expect-no-stored-file \"b\")))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n0\tstored-file\ta\tf.txt\n1\tfail-store\ta\tdisk-full\n2\tobserve-stored\ta\tf.txt\n3\tobserve-stored\tb\n")
}

expect {
	source = "(test \"x\" (steps (scratch-file \"a/b.txt\") (files \"a/b.txt\") (rename-scratch \"a/b.txt\" \"c.txt\") (rewrite-scratch \"a/b.txt\" \"new\")))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tscratch-file\ta/b.txt\n2\tfiles\ta/b.txt\n3\trename-scratch\ta/b.txt\tc.txt\n4\trewrite-scratch\ta/b.txt\tnew\n")
}

## Only located actions introduce locator fields on the wire.
expect {
	source = "(test \"x\" (steps (choose \"One\") (choose (dropdown 2) \"Two\") (files \"a\") (files (file-button \"Open\") \"a\" \"b\") (drop \"a\") (drop (drop-zone 2) \"a\") (scroll 0) (scroll (list) 2)))"
	Spec.parse(source).map_ok(Spec.lower)
		== Ok("roc-spec 1\n0\ttime\t0\n1\tchoose\tOne\n2\tchoose-at\t1\tdropdown#\t2\tTwo\n3\tfiles\ta\n4\tfiles-at\t1\tfile-button\tOpen\ta\tb\n5\tdrop\tfile\ta\n6\tdrop-at\t1\tdrop-zone#\t2\tfile\ta\n7\tscroll\t0\n8\tscroll-at\t1\tlist\t\t2\n")
}

## Invalid targets point to the argument and say which forms the kind takes.
expect {
	cases = [
		("dropdown", "\"\"", "dropdown takes non-empty text; omit the text and write (dropdown), or use (dropdown), (dropdown K) or (dropdown \"label\")"),
		("slider", "0", "the locator index must be an integer >= 1; use (slider), (slider K) or (slider \"label\")"),
		("list", "-1", "the locator index must be an integer >= 1; use (list), (list K) or (list \"label\")"),
		("text-field", "\"\"", "text-field takes non-empty text; omit the text and write (text-field), or use (text-field) or (text-field \"label\")"),
	]
	cases.all(
		|(kind, arg, message)| {
			prefix = "  (expect-visible (${kind} "
			source = "(test \"x\" (steps\n${prefix}${arg}))))"
			Spec.parse(source) == Err({ pos: { line: 2, column: prefix.count_utf8_bytes() + 1 }, message })
		},
	)
}

expect {
	at_size = |step| Spec.parse("(test \"x\" (setup (sizes \"n\" 16 256 4096)) (steps ${step} (expect-growth constant)))").map_ok(|spec| Spec.lower(Spec.at_size(spec, 256)).contains("\tstub-http\t\t200\tfile\ta\t256\t0\n"))
	at_size("(stub-http \"a\" :file \"a\" :times size)") == Ok(Bool.True) and
		["(stub-http \"a\" :file \"a\" :times 0)", "(stub-http \"a\" :body \"a\" :times 2)"].all(|step| at_size(step).is_err())
}

expect {
	source = "(test \"x\" (steps (stub-http \"a\" :file \"tests/fixtures/a.json\" :status 404) (fail-http \"b\" :kind unknown-issuer)))"
	match Spec.parse(source) {
		Ok(spec) => Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\tstub-http\t\t404\tfile\ttests/fixtures/a.json\t1\t0\n2\tfail-http\tunknown-issuer\n"
		Err(_) => False
	}
}

expect match Spec.parse("(test \"x\" (steps (fail-http \"b\" :kind network)))") {
	Err({ message, .. }) => message.contains("unreachable")
	Ok(_) => False
}

fetch =
	\\(test "fetch"
	\\  (setup (initial-time 1000))
	\\  (steps
	\\    (click (button "Fetch"))
	\\    (expect-request 1 :method "GET" :timeout 2000)
	\\    (stub-http "ok" :status 200 :body "hi" :headers (("content-type" "text/plain")))
	\\    (run-effect 1)
	\\    (expect-pending-effects 0)))
	\\

## Counts are named, and a name that the host never sends is an error.
expect {
	source = |step| "(test \"x\" (steps ${step}))"
	message = |step| Spec.parse(source(step)).map_ok(|_| "").map_err(|problem| problem.message)
	Spec.parse(source("(expect-handles :file 2)")).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\thandles\n")
		and message("(expect-handles :tcp 2)") == Err("unknown kind of handle :tcp; they are :file, :folder, :connection, :process, :database, :rows, :listing, :kept, :place")
		and message("(expect-workers :files 2)").is_err()
		and counts_match([{ field: "file", count: 2 }], ["file 2"], "the app's open handles to be") == Ok({})
		and counts_match([{ field: "file", count: 2 }], ["file 3"], "the app's open handles to be") == Err("expected the app's open handles to be :file 2, saw :file 3")
		and counts_match([{ field: "peak-mib-at-most", count: 8 }], ["peak-mib 8"], "the pool's") == Ok({})
		and counts_match([{ field: "peak-mib-at-most", count: 8 }], ["peak-mib 9"], "the pool's") == Err("expected the pool's :peak-mib-at-most 8, saw :peak-mib 9")
}

## A spec can give the app a database and say how far it can grow.
expect {
	source = |setup, step| "(test \"x\" (setup ${setup}) (steps ${step}))"
	message = |setup, step| Spec.parse(source(setup, step)).map_ok(|_| "").map_err(|problem| problem.message)
	Spec.parse(source("(database \"book\" \"a b.db\") (database-pages \"book\" 8)", "(database-pages \"book\" 100)")).map_ok(Spec.lower)
		== Ok("roc-spec 1\n0\ttime\t0\n0\tdatabase\tbook\ta b.db\n0\tdatabase-pages\tbook\t8\n1\tdatabase-pages\tbook\t100\n")
		and message("(database \"../book\" \"a.db\")", "(wait 1)") == Err("the name of a database is 1 to 64 lowercase letters, digits, - and _")
		and message("(database \"book\" \"a.db\") (database \"book\" \"b.db\")", "(wait 1)") == Err("a database may have only one file in setup")
		and message("(database \"book\")", "(wait 1)").is_err()
		and message("(worker-pool 1)", "(database-pages \"book\" 0)") == Err("database-pages is written (database-pages \"name\" N) with at least 1 page")
}

## Live selections and ordered session seeds become setup records.
expect {
	source = |setup| "(test \"x\" (setup ${setup}) (steps (advance-time 9223372036854775807)))"
	prefix = "roc-spec 1\n0\ttime\t0\n"
	suffix = "1\tadvance-time\t9223372036854775807\n"
	forms = [
		("(live-effects)", "0\tlive\n"),
		("(live-effects http)", "0\tlive\thttp\n"),
		("(live-effects time)", "0\tlive\ttime\n"),
		("(live-effects entropy)", "0\tlive\tentropy\n"),
		("(live-effects tcp)", "0\tlive\ttcp\n"),
		("(live-effects cmd)", "0\tlive\tcmd\n"),
		("(session-storage \"key\" \"old\") (session-storage \"key\" \"new\")", "0\tsession-storage\tkey\told\n0\tsession-storage\tkey\tnew\n"),
	]
	forms.all(|(form, wire)| Spec.parse(source(form)).map_ok(Spec.lower) == Ok("${prefix}${wire}${suffix}"))
}

expect {
	["(live-effects foo)", "(live-effects http time)", "(live-effects \"http\")"].all(
		|form|
			Spec.parse("(test \"x\" (setup ${form}) (steps (wait 1)))").map_err(|p| p.message)
				== Err("use (live-effects), (live-effects http), (live-effects time), (live-effects entropy), (live-effects tcp) or (live-effects cmd)"),
	)
}

expect {
	["(session-storage key \"value\")", "(session-storage \"key\" 42)"].all(
		|form|
			Spec.parse("(test \"x\" (setup ${form}) (steps (wait 1)))").map_err(|p| p.message)
				== Err("(session-storage \"key\" \"value\") seeds one pair"),
	)
}

expect {
	["-1", "9223372036854775808"].all(|ms| Spec.parse("(test \"x\" (steps (advance-time ${ms})))").is_err())
}

## Effect steps lower to the host's verbs; their expectations to one
## observation of every effect.
expect
	Spec.parse(fetch).map_ok(Spec.lower)
		== Ok("roc-spec 1\n0\ttime\t1000\n1\tclick\t1\tbutton\tFetch\n2\teffects\n3\tstub-http\t\t200\ttext\thi\t1\t1\tcontent-type\ttext/plain\n4\trun-effect\t1\n5\teffects\n")

expect {
	text = "(test \"x\" (steps (expect-denied 1)))"
	run = Spec.read_run("@1 obs\n|effect 1 http denied 0\n@done\n")
	Spec.parse(text).map_ok(|p| Spec.judge(p, run, Judged).problems) == Ok([])
}

expect {
	text = "(test \"x\" (steps (expect-denied 1)))"
	run = Spec.read_run("@1 obs\n|effect 1 http cancelled 0\n@done\n")
	Spec.parse(text).map_ok(|p| Spec.judge(p, run, Judged).problems.map(|x| x.message))
		== Ok(["expected effect #1 (a http) to be denied, saw it cancelled"])
}

expect Spec.parse("(test \"x\" (steps (expect-denied 0)))").is_err()

## Progress uses the issued request number and does not consume a staged answer.
expect
	Spec.parse("(test \"x\" (steps (http-progress 2 upload 0 unknown) (http-progress 2 download 10 20)))").map_ok(Spec.lower)
		== Ok("roc-spec 1\n0\ttime\t0\n1\thttp-progress\t2\tupload\t0\tunknown\n2\thttp-progress\t2\tdownload\t10\t20\n")

expect ["0 upload 10 20", "1 up 10 20", "1 download -1 unknown", "1 upload 1 -1", "1 download 0 missing"].all(|args| Spec.parse("(test \"x\" (steps (http-progress ${args})))").is_err())

expect Spec.parse("(test \"x\" (steps (expect-metric-delta service_commands 1)))").is_ok()
expect Spec.parse("(test \"x\" (steps (expect-metric-delta set_metadata 1)))").is_err()

## Metrics are measured from the mark before them.
expect {
	text =
		\\(test "work"
		\\  (steps
		\\    (mark-metrics)
		\\    (click (button "+"))
		\\    (expect-metric-delta set_text 1)
		\\    (expect-metric-delta-at-most derived_calls_into_roc 2)))
	# Two counters: counter 0, and counter 1 (rows_created); set_text sums 2 and 12.
	zero = "0000000000000000"
	nine = Str.join_with(List.repeat(zero, 9), "")
	before = "work 0d000000${zero}${zero}0500000000000000${nine}0100000000000000"
	after = "work 0d000000${zero}${zero}0700000000000000${nine}0100000000000000"
	run = Spec.read_run("@1 obs\n|${before}\n@3 obs\n|${after}\n@4 obs\n|${after}\n@done\n")
	Spec.parse(text).map_ok(|p| Spec.judge(p, run, Judged).problems.map(|x| x.message)) == Ok(["expected set_text to change by exactly 1 since (mark-metrics), saw 2"])
}

expect Spec.parse("(test \"x\" (steps (expect-metric-delta rows_painted 1)))").is_err()

alloc =
	\\(test "alloc"
	\\  (steps
	\\    (mark-metrics)
	\\    (click (button "+"))
	\\    (expect-allocations-at-most 40)
	\\    (expect-metric-delta-at-most allocated_bytes 9000)
	\\    (expect-no-new-live-allocations)))
	\\

alloc_run : Str -> Spec.Run
alloc_run = |after| Spec.read_run("@1 obs\n|heap allocations 100\n|heap deallocations 90\n|heap allocated_bytes 1000\n${after}@done\n")

## Heap metrics change from the mark; a bound shows what the run saw.
expect {
	after = "@3 obs\n|heap allocations 130\n|heap deallocations 125\n|heap allocated_bytes 3000\n@4 obs\n|heap allocations 130\n|heap deallocations 125\n|heap allocated_bytes 3000\n@5 obs\n|heap allocations 130\n|heap deallocations 115\n"
	Spec.parse(alloc).map_ok(|p| Spec.judge(p, alloc_run(after), Judged).problems.map(|x| x.message))
		== Ok(["expected live_allocations to change by at most 0 (nothing left behind) since (mark-metrics), saw 5"])
}

## --update lowers a bound of more than twice the count, and never raises one.
expect {
	after = |allocations| "@3 obs\n|heap allocations ${allocations}\n|heap deallocations 130\n@4 obs\n|heap allocated_bytes 99999\n@5 obs\n|heap allocations 130\n|heap deallocations 130\n"
	updated = |allocations| Spec.parse(alloc).map_ok(|p| Spec.update(alloc, p, alloc_run(after(allocations)), Judged))
	updated("120") == Ok(alloc) and updated("119") == Ok(alloc.replace_each("at-most 40)", "at-most 19)"))
}

## A bound is loose above twice the highest count of a spec's runs. A smaller size that counts less, and a run that stopped
## before the bound, make nothing loose.
expect {
	source = "(test \"loose\" (steps (expect-allocations-at-most :dev 111) (expect-allocated-bytes-at-most :dev 1100)))"
	ran = |allocations, bytes| Spec.parse(source).map_ok(|p| Spec.judge(p, Spec.read_run("@1 obs\n|heap allocations ${allocations}\n@2 obs\n|heap allocated_bytes ${bytes}\n@done\n"), Reported(Dev)).held) ?? []
	loose = |runs| Spec.loose(runs).map(|{ name, most, count, .. }| (name, most, count))
	loose([ran("110", "1100")]) == []
		and loose([ran("56", "550")]) == []
		and loose([ran("55", "549")]) == [("allocations", 111, 55), ("allocated_bytes", 1100, 549)]
		and loose([ran("2", "3"), ran("50", "1100"), ran("9", "9")]) == [("allocations", 111, 50)]
		and loose([ran("2", "3"), ran("112", "3")]) == [("allocated_bytes", 1100, 3)]
		and loose([ran("2", "3"), []]) == []
		and Spec.rewrite(source, Spec.loose([ran("7", "8"), ran("9", "6")]).map(|{ pos, count, .. }| { pos, to: count.to_str() })) == source.replace_each("111", "9").replace_each("1100", "8")
}

## A lowered limit keeps everything else as it was written.
expect {
	source = "(test \"x\" (setup (sizes \"n\" 1 4 16)) (limits (growth 1 :allocations 1.7 :allocated-bytes 2 :fix \"a.md\") ; 1.7\n (growth 2 :allocations 1.7 :fix \"a.md\")) (steps (wait 1) (expect-growth constant) (wait 1) (expect-growth constant)))"
	Spec.rewrite_limits(source, [{ place: "growth 2", measure: "allocations", to: "1.2" }, { place: "growth 1", measure: "allocated-bytes", to: "1.5" }, { place: "growth 3", measure: "allocations", to: "1" }])
		== source.replace_each("bytes 2", "bytes 1.5").replace_each("2 :allocations 1.7", "2 :allocations 1.2")
}

## Every ratcheted heap bound is judged under speed and reported under dev or size.
expect {
	source = "(test \"bounds\" (steps (expect-allocations-at-most 1) (expect-allocated-bytes-at-most 1) (expect-metric-delta-at-most reallocations 1)))"
	run = Spec.read_run("@1 obs\n|heap allocations 2\n@2 obs\n|heap allocated_bytes 3\n@3 obs\n|heap reallocations 4\n@done\n")
	match Spec.parse(source) {
		Ok(parsed) => {
			judged = Spec.judge(parsed, run, Spec.bounds(Speed))
			dev = Spec.judge(parsed, run, Spec.bounds(Dev))
			size = Spec.judge(parsed, run, Spec.bounds(Size))
			judged.reported == [] and judged.problems.len() == 3 and dev.problems == [] and dev == size
				and dev.reported.map(|report| report.message) == [
					"allocations changed by 2 since the window mounted (bound 1 not judged)",
					"allocated_bytes changed by 3 since the window mounted (bound 1 not judged)",
					"reallocations changed by 4 since the window mounted (bound 1 not judged)",
				]
		}
		Err(_) => Bool.False
	}
}

## A dev build is held to the bounds marked `:dev`, and only reports the others.
expect {
	source = "(test \"both\" (steps (expect-allocations-at-most 3 :dev 17) (expect-allocations-at-most :dev 7) (expect-allocated-bytes-at-most 5)))"
	run = Spec.read_run("@1 obs\n|heap allocations 8\n@2 obs\n|heap allocations 8\n@3 obs\n|heap allocated_bytes 6\n@done\n")
	judged = |mode| Spec.parse(source).map_ok(
		|p| {
			seen_by = Spec.judge(p, run, mode)
			(seen_by.problems.map(|x| x.message), seen_by.reported.map(|x| x.message))
		},
	)
	updated = Spec.parse(source).map_ok(|p| Spec.update(source, p, run, Reported(Dev)))
	judged(Reported(Dev)) == Ok((["expected allocations to change by at most 7 since the window mounted, saw 8"], ["allocated_bytes changed by 6 since the window mounted (bound 5 not judged)"]))
		and judged(Judged).map_ok(|(problems, reported)| (problems.len(), reported.len())) == Ok((2, 1))
		and updated == Ok(source.replace_each(":dev 17", ":dev 8"))
}
expect ["", "\"a\"", ":dev", "3 :dev", "3 4", ":dev -1", "3 :speed 4"].all(|given| Spec.parse("(test \"x\" (steps (expect-allocations-at-most ${given})))").is_err())

## Sizes and growth steps mean nothing without each other.
expect Spec.parse("(test \"x\" (steps (click (button \"+\")) (expect-growth constant)))").is_err() and Spec.parse("(test \"x\" (setup (sizes \"n\" 1 4 16)) (steps (click (button \"+\"))))").is_err()

## Both modes judge dumps, text, work metrics and live allocations.
expect {
	source = "(test \"behavior\" (steps (expect-dump (window (text \"old\"))) (expect-text (text \"first\") \"first\") (expect-metric-delta-at-most turns 0) (expect-no-new-live-allocations)))"
	work = "1f000000${Str.repeat("0000000000000000", 30)}0100000000000000"
	run = Spec.read_run("@1 obs\n|(window (text \"new\"))\n@2 obs\n|count 0\n@3 obs\n|work ${work}\n@4 obs\n|heap allocations 1\n@done\n")
	match Spec.parse(source) {
		Ok(parsed) => {
			judged = Spec.judge(parsed, run, Judged)
			reported = Spec.judge(parsed, run, Reported(Dev))
			reported == judged and judged.problems.len() == 4 and judged.reported == []
		}
		Err(_) => Bool.False
	}
}

## A dev update replaces a stale dump and keeps the allocation bound as written.
expect {
	source = "(test \"update\" (steps (expect-dump _) (expect-allocations-at-most 90)))"
	run = Spec.read_run("@1 obs\n|(window (text \"new\"))\n@2 obs\n|heap allocations 5\n@done\n")
	Spec.parse(source).map_ok(|parsed| Spec.update(source, parsed, run, Reported(Dev)))
		== Ok("(test \"update\" (steps (expect-dump (window (text \"new\"))) (expect-allocations-at-most 90)))")
}

## A request that differs, and effects still pending, are reported.
expect {
	run = Spec.read_run("@2 obs\n|effect 1 http pending 0\n|request 1 method POST\n|request 1 timeout 2000\n@5 obs\n|effect 1 timer pending 300\n|effect 2 interval pending 47\n|work 1\n@done\n")
	Spec.parse(fetch).map_ok(|p| Spec.judge(p, run, Judged).problems.map(|x| x.message))
		== Ok(["expected request #1 to have :method \"GET\", saw :method \"POST\"", "expected 0 pending effects, saw 2: #1 timer, 1 worker jobs"])
}

## A run that saw what the spec expects has no problems.
expect {
	run = Spec.read_run("hello\n@2 obs\n|count 1\n|text 1\n@3 obs\n|(window :width 361 :height 237\n|  (vstack :views 1\n|    (button \"+\")))\n@done\n")
	Spec.parse(counter_spec).map_ok(|p| Spec.judge(p, run, Judged).problems) == Ok([])
}

## A miss says where, what was expected and what the run saw.
expect {
	run = Spec.read_run("@2 obs\n|count 0\n|candidate 2\n|candidate Counter\n@3 obs\n|(window :width 360 :height 237 (vstack :views 1 (button \"+\")))\n@done\n")
	Spec.parse(counter_spec).map_ok(|p| Spec.judge(p, run, Judged).problems) == Ok([{ pos: { line: 4, column: 5 }, message: "expected one (text \"1\"), saw none; the nearest are \"2\", \"Counter\"" }])
}

## A step the host could not take ends the judging there.
expect {
	run = Spec.read_run("@1 fail no button \"+\"\n|want +\n|candidate −\n")
	Spec.parse(counter_spec).map_ok(|p| Spec.judge(p, run, Judged).problems) == Ok([{ pos: { line: 3, column: 5 }, message: "no button \"+\"; the nearest are \"−\"" }])
}

## A lost drag is told from every other failure, also from one that came before it.
expect {
	source = "(test \"panes\" (steps (expect-text (text \"A\") \"A\") (window-size 600 300) (window-size 700 300)))"
	lost = |text| |printed| Spec.parse(text).map_ok(
		|parsed| {
			run = Spec.read_run(printed)
			Spec.lost_drag(parsed, run, Spec.judge(parsed, run, Judged).problems)
		},
	) ?? crash "the panes spec did not parse"
	seen = |text| "@1 obs\n|count 1\n|text ${text}\n"
	lost(source)("${seen("A")}@3 lost-drag the window stopped\n")
		and !lost(source)("${seen("A")}@3 fail the window stopped\n")
		and !lost(source)("${seen("B")}@3 lost-drag the window stopped\n")
		and !lost(source)("${seen("A")}@1 lost-drag the window stopped\n")
		and !lost(source)("${seen("A")}@done\n")
}

## Updating rewrites the dump's tree, a node a line from its column, and
## only it.
expect {
	run = Spec.read_run("@3 obs\n|(window :width 400 :height 237\n|  (vstack :views 2\n|    (button \"+\")\n|    (button \"-\")))\n@done\n")
	updated = Spec.parse(counter_spec).map_ok(|p| Spec.update(counter_spec, p, run, Judged))
	want =
		\\(test "increment"
		\\  (steps
		\\    (click (button "+"))
		\\    (expect-text (text "1") "1") ; a comment
		\\    (expect-dump (window :width 400 :height 237
		\\                   (vstack :views 2
		\\                     (button "+")
		\\                     (button "-"))))))
		\\
	updated == Ok(want)
}

## A placeholder `_` is filled in, and the form around it kept.
expect {
	source = "(test \"x\"\n  (steps\n    (expect-dump _)))\n"
	run = Spec.read_run("@1 obs\n|(window :width 1 :height 2\n|  (spacer))\n@done\n")
	Spec.parse(source).map_ok(|p| Spec.update(source, p, run, Judged)) == Ok("(test \"x\"\n  (steps\n    (expect-dump (window :width 1 :height 2\n                   (spacer)))))\n")
}

## Updating leaves a tree that still matches as it was written, with what it
## leaves out and its sizes within the tolerance.
expect {
	source = "(test \"x\" (steps (expect-dump (window :width _ :height 2 _))))"
	run = Spec.read_run("@1 obs\n|(window :width 1 :height 4\n|  (spacer))\n@done\n")
	Spec.parse(source).map_ok(|p| Spec.update(source, p, run, Judged)) == Ok(source)
}

## A differing node is named by its path; `_` and sizes within the
## tolerance match.
expect {
	got = "(window :width 362 :height 237 (vstack :views 2 (text \"a\" :color red) (hstack :views 2 (button \"x\") (button \"y\" :enabled #f))))"
	check = |want| dump_matches(want, [got])
	(
		check("(window :width 360 :height 237 (vstack :views 2 (text _ :color red) _))"),
		check("(window :width 360 :height 237 (vstack :views 2 (text \"a\" :color red) (hstack :views 2 (button \"x\") (button \"z\" :enabled #f))))"),
		check("(window :width 300 :height 237 _)"),
	)
		== (
			Ok({}),
			Err("at window/vstack#1/hstack#2/button#2: expected \"z\", saw \"y\" (record an intended change with `test --update`)"),
			Err("at window :width: expected 300, saw 362 (record an intended change with `test --update`)"),
		)
}

## Mistakes are reported where they are.
expect {
	problems = ["(test \"x\" (steps (clik (button \"+\"))))", "(test \"x\" (steps (click (buton \"+\"))))", "(test \"x\" (steps (click (button \"+\")))", "(test \"x\")"].map(|text| Spec.parse(text).map_ok(|_| {}).map_err(|p| p.pos))
	problems == [Err({ line: 1, column: 18 }), Err({ line: 1, column: 26 }), Err({ line: 1, column: 1 }), Err({ line: 1, column: 1 })]
}

expect Spec.show_loc([{ kind: "list-row", target: Named("Ada") }, { kind: "button", target: Named("x") }]) == "(within (list-row \"Ada\") (button \"x\"))"

expect nearest("Sav", ["Cancel", "Save", "Saved", "Open"]) == ["Save", "Saved", "Open"]

expect unescape(escape("a\tb\\n\nc")) == "a\tb\\n\nc"

min2 : U64, U64 -> U64
min2 = |a, b| if (a < b) a else b

## The drawing and audio steps lower to the host's verbs, a surface found by
## its label and a slider by its place.
expect {
	text =
		\\(test "draw"
		\\  (setup (audio-clock manual))
		\\  (steps
		\\    (window-size 600 300)
		\\    (frame 100)
		\\    (frame)
		\\    (step-source "synthetic.wave" 2)
		\\    (expect-probe (surface "Visualizer") 30 30 :r 100 :a 50)
		\\    (render 300)
		\\    (slide (slider 6) -12)
		\\    (expect-tone 250 silent)
		\\    (click (button "Remove" 2))))
	Spec.parse(text).map_ok(Spec.lower)
		== Ok("roc-spec 1\n0\ttime\t0\n0\taudio-clock\tmanual\n1\twindow-size\t600\t300\n2\tframe\t100\n3\tframe\t\n4\tstep-source\tsynthetic.wave\t2\n5\tprobe\t1\tsurface\tVisualizer\t30\t30\n6\trender\t300\n7\tslide\t1\tslider#\t6\t-12\n8\ttone\t250\n9\tclick\t2\tbutton\tRemove\tnth#\t2\n")
}

## A report expectation holds each field it names, and says which differ.
expect {
	text =
		\\(test "status"
		\\  (steps
		\\    (expect-audio-status :state "Playing" :position 200 :analysis false)
		\\    (expect-probe (surface "Visualizer") 45 30 :r 100 :a 50)))
	run = Spec.read_run("@1 obs\n|state Playing\n|position 250\n|duration 500\n|analysis false\n@2 obs\n|r 100\n|g 0\n|b 0\n|a 50\n@done\n")
	Spec.parse(text).map_ok(|p| Spec.judge(p, run, Judged).problems.map(|x| x.message)) == Ok(["expected the playback session's :position \"200\", saw :position \"250\""])
}

## A report names only its step's fields; a locator's K-th counts from 1.
expect Spec.parse("(test \"x\" (steps (expect-eq :loudness 3)))").is_err() and Spec.parse("(test \"x\" (steps (click (button \"Remove\" 0))))").is_err()

expect Spec.show_loc([{ kind: "button", target: NamedNth("Remove", 2) }]) == "(button \"Remove\" 2)"
expect Spec.parse("(test \"p\" (steps (expect-probe (surface \"\" 2) 1 2 :a 0)))").map_ok(Spec.lower).map_ok(|text| text.contains("surface\t\tnth#\t2")) == Ok(Bool.True)

## Links can be found by title or position. A bare locator matches every link.
expect Spec.parse("(test \"links\" (steps (expect-absent (link)) (click (link \"Licence\")) (expect-disabled (link 2) true)))").map_ok(Spec.lower)
	== Ok("roc-spec 1\n0\ttime\t0\n1\tfind\t1\tlink\t\n2\tclick\t1\tlink\tLicence\n3\tfind\t1\tlink#\t2\n")

## A run that skipped at a step (`require-metal` without a device) judges
## nothing from there on, and still finished.
expect {
	text = "(test \"t\" (steps (require-metal) (expect-visible (text \"x\"))))"
	run = Spec.read_run("@1 skip no Metal device\n@done\n")
	run.skipped == Ok({ step: 1, why: "no Metal device" }) and Spec.parse(text).map_ok(|p| (Spec.judge(p, run, Judged).problems.len(), Spec.lower(p))) == Ok((0, "roc-spec 1\n0\ttime\t0\n1\trequire-metal\n2\tfind\t1\ttext\tx\n"))
}

## The timing expectations hold bounds, not values: the mean's size, the
## rest at most (or at least) what they name.
expect {
	text = "(test \"t\" (steps (require-av-timing) (expect-av-offset :mean-within 30 :p95-within 45 :lead-at-most 15) (expect-frame-pacing :dropped-at-most 2 :frames-at-least 100)))"
	run = Spec.read_run("@2 obs\n|mean -12.5\n|p95 40.0\n|lead 20.0\n|offsets -20.0 5.0\n@3 obs\n|dropped 1\n|frames 99\n@done\n")
	Spec.parse(text).map_ok(|p| (Spec.lower(p), Spec.judge(p, run, Judged).problems.map(|x| x.message)))
		== Ok(("roc-spec 1\n0\ttime\t0\n1\trequire-av-timing\n2\tav-timing\n3\tav-timing\n", ["expected the audio/visual offsets' :lead-at-most 15, saw lead 20.0 (offsets -20.0 5.0)", "expected the frame pacing's :frames-at-least 100, saw frames 99"]))
}

## A demo is the same grammar under `demo`, marked so runners skip it.
expect {
	demo = Spec.parse("(demo \"d\" (setup (live-effects)) (steps (window) (wait 900)))")
	test = Spec.parse("(test \"t\" (steps (window)))")
	(demo.map_ok(|p| (p.demo, p.setup.live)), test.map_ok(|p| p.demo), Spec.parse("(demo 1 (steps (window)))").map_err(|p| p.message))
		== (Ok((Bool.True, All)), Ok(Bool.False), Err("the demo's name is a string"))
}

## A probe matches each channel exactly unless it names a tolerance, in
## percentage points; its values are whole percentages.
expect {
	text = "(test \"p\" (steps (expect-probe (surface \"V\") 1 2 :r 30 :a 100 :tolerance 2) (expect-probe (surface \"V\") 1 2 :r 30 :b 0)))"
	run = Spec.read_run("@1 obs\n|r 32\n|g 19\n|b 40\n|a 100\n@2 obs\n|r 32\n|g 19\n|b 40\n|a 100\n@done\n")
	(
		Spec.parse(text).map_ok(|p| Spec.judge(p, run, Judged).problems.map(|x| x.message)),
		Spec.parse("(test \"p\" (steps (expect-probe (surface \"V\") 1 2 :r 101)))").is_err(),
	)
		== (Ok(["expected (surface \"V\")'s colour at 1,2 :r 30 :b 0, saw :r 32 :b 40"]), Bool.True)
}

## Portable steps retain actions and equality checks, removing build and timing observations.
expect Spec.parse("(test \"portable\" (steps (click (button \"+\")) (mark-metrics) (expect-allocations-at-most 22) (expect-visible (button \"+\")) (expect-frame-pacing :frames-at-least 20)))")
	.map_ok(|parsed| Spec.portable(parsed).map_ok(Spec.lower)) == Ok(Ok("roc-spec 1\n0\ttime\t0\n1\tclick\t1\tbutton\t+\n4\tfind\t1\tbutton\t+\n"))

## A Metal choice, a Metal gate, and an audio timing gate can depend on the Mac.
expect ["(renderer metal)", "(require-metal)", "(require-slices)", "(require-av-timing)"].map(
	|step| Spec.parse("(test \"portable\" (steps ${step}))").map_ok(Spec.portable),
) == [
	Ok(Err(Unportable("the spec requires Metal"))),
	Ok(Err(Unportable("the spec requires Metal"))),
	Ok(Err(Unportable("the spec requires jobs that give way after a slice"))),
	Ok(Err(Unportable("the spec requires ROC_AV_TIMING=1"))),
]

## Switching from the display back to a manual clock retains process uptime in surface observations.
expect Spec.parse("(test \"display\" (steps (frame-clock display) (frame-clock manual) (expect-surfaces :shown 0)))")
	.map_ok(Spec.portable) == Ok(Err(Unportable("the spec uses the display clock")))

## Keeping the manual clock preserves deterministic frame actions and observations.
expect Spec.parse("(test \"manual\" (steps (frame-clock manual) (frame 16) (expect-surfaces :shown 0)))")
	.map_ok(|parsed| Spec.portable(parsed).map_ok(Spec.lower)) == Ok(Ok("roc-spec 1\n0\ttime\t0\n1\tframe-clock\tmanual\n2\tframe\t16\n3\tsurfaces\n"))

## Benchmarks depend on launch flags or timing, and renderer auto depends on the Mac.
expect ["(phase \"mount\")", "(stats)", "(sweep 0 0 10 10 3 5)", "(renderer auto)"].map(
	|step| Spec.parse("(test \"portable\" (steps ${step}))").map_ok(Spec.portable),
) == [
	Ok(Err(Unportable("the spec requires ROC_BENCH=1"))),
	Ok(Err(Unportable("the spec requires ROC_BENCH=1"))),
	Ok(Err(Unportable("the spec prints machine-dependent diagnostics"))),
	Ok(Err(Unportable("the spec chooses a renderer based on the Mac"))),
]

## Removing a metrics observation preserves the number of each later observation.
expect {
	parsed = Spec.parse("(test \"sparse\" (steps (mark-metrics) (expect-visible (text \"Ready\"))))")
	run = Spec.read_run("@1 obs\n|heap allocations 3\n@2 obs\n|count 1\n|text Ready\n@done\n")
	match parsed.map_ok(Spec.portable) {
		Ok(Ok(portable)) =>
			parsed.map_ok(|spec| Spec.judge(spec, run, Judged).problems) == Ok([])
				and Spec.judge(portable, run, Judged).problems.is_empty()
				and Spec.lower_measured(portable) == "roc-spec 1\n0\ttime\t0\n2\tfind\t1\ttext\tReady\n3\tmetrics\n"
		_ => Bool.False
	}
}

expect {
	name = "Music-A_0"
	first = Spec.ShotName.from_str(name)
	first == Spec.ShotName.from_quote(name)
		and first.map_ok(Spec.ShotName.to_inspect) == Ok("ShotName(Music-A_0)")
		and Spec.ShotName.from_str(Str.repeat("z", 64)).is_ok()
		and Spec.ShotName.from_str("").is_err()
		and Spec.ShotName.from_str("failure") == Err(ReservedName)
		and Spec.ShotName.from_str("FAILURE") == Err(ReservedName)
		and Spec.ShotName.from_str("../x") == Err(BadShotChar('.'))
		and Spec.ShotName.from_str("a/b") == Err(BadShotChar('/'))
		and Spec.ShotName.from_str(Str.repeat("z", 65)) == Err(TooLong)
		and ["", "failure", "../x", "a/b", Str.repeat("z", 65)].all(|bad| Spec.ShotName.from_quote(bad) == Err(BadQuotedBytes(bad)))
}

expect {
	source = "(test \"x\" (steps (screenshot \"Here\") (screenshot \"there\" :inactive)))"
	Spec.parse(source).map_ok(|parsed| Spec.lower_with(parsed, { out: "a\tb\nc\\d", failure_shot: SaveFailureShot, metrics: Bool.True, recording: NoRecording }))
		== Ok("roc-spec 1\n0\tout\ta\\tb\\nc\\\\d\n0\tfailure-shot\n0\ttime\t0\n1\tscreenshot\tHere\n2\tscreenshot\tthere\tinactive\n3\tmetrics\n")
		and Spec.parse(source.replace_each("there", "Here")).is_err()
		and Spec.parse(source.replace_each("there", "here")).is_err()
}

expect Spec.parse("(demo \"x\" (steps (window)\n(screenshot \"here\")))")
	== Err({ pos: { line: 2, column: 1 }, message: "a screenshot step belongs in a test spec" })

## Environment setup preserves exact names, empty values and wire escapes.
expect {
	parsed = Spec.parse("(test \"x\" (setup (env \"APP_FLAG\" \"\") (env \"app_flag\" \"a\\tb\\nc\")) (steps (wait 1)))")?
	parsed.setup.env == [("APP_FLAG", ""), ("app_flag", "a\tb\nc")]
		and Spec.lower(parsed).contains("0\tenv\tAPP_FLAG\t\n0\tenv\tapp_flag\ta\\tb\\nc\n")
}

## An environment entry needs two strings and a valid, unique name.
expect {
	errors = [
		("(env \"\" \"value\")", "an environment variable name must be nonempty and contain no equals sign or NUL"),
		("(env \"A=B\" \"value\")", "an environment variable name must be nonempty and contain no equals sign or NUL"),
		("(env \"A\u(0000)B\" \"value\")", "an environment variable name must be nonempty and contain no equals sign or NUL"),
		("(env \"APP_FLAG\" \"\") (env \"APP_FLAG\" \"value\")", "an environment variable name may appear only once in setup"),
		("(env APP_FLAG \"value\")", "(env \"KEY\" \"VALUE\") sets one environment variable"),
		("(env \"APP_FLAG\")", "(env \"KEY\" \"VALUE\") sets one environment variable"),
		("(env \"APP_FLAG\" \"value\" \"extra\")", "(env \"KEY\" \"VALUE\") sets one environment variable"),
	]
	errors.all(|(form, message)| Spec.parse("(test \"x\" (setup ${form}) (steps (wait 1)))").map_err(|p| p.message) == Err(message))
}

expect {
	Spec.parse("(demo \"x\" (setup (live-effects http)) (steps (wait 100)))")
		.map_ok(|parsed| Spec.lower_recording(parsed, "/tmp/output\tname", "png", 800))
		== Ok("roc-spec 1\n0\tout\t/tmp/output\\tname\n0\trecord\tpng\t800\n0\ttime\t0\n0\tlive\thttp\n1\twait\t100\n")
}

expect Spec.parse("(test \"x\" (steps (expect-work (view-create <= 2) (roc-turn = 0) (command-bytes >= 18446744073709551615))))")
	.map_ok(|parsed| parsed.steps.first().map_ok(|step| step.op))
	== Ok(
		Ok(
			ExpectWork([
				{ counter: ViewCreate, bound: AtMost, limit: 2 },
				{ counter: RocTurn, bound: Exact, limit: 0 },
				{ counter: CommandBytes, bound: AtLeast, limit: 18_446_744_073_709_551_615 },
			]),
		),
	)

expect {
	rule = |text| Spec.parse("(test \"x\" (steps\n  (expect-work ${text})))").map_err(|problem| problem.pos)
	["", "(view-create = -1)", "(view-create = 1.2)", "(view-create = 18446744073709551616)"].all(|form| rule(form) == Err({ line: 2, column: 3 }))
		and rule("(unknown = 0)") == Err({ line: 2, column: 17 })
		and rule("(view-create < 0)") == Err({ line: 2, column: 29 })
}

expect {
	source = "(test \"work\" (steps (expect-work (view-create >= 1))\n  (click\n\t(button \"+\"))\n (hold-answers) (await-work) (expect-work (view-create = 0))))"
	Spec.parse(source).map_ok(
		|parsed| (
			Spec.lower(parsed),
			Spec.lower_observed(parsed, { digest: "", out: "", failure_shot: NoFailureShot, metrics: Bool.False, file: "a\tb\\c.scm" }),
		),
	) == Ok((
		"roc-spec 1\n0\ttime\t0\n1\twork\n2\tclick\t1\tbutton\t+\n3\thold-answers\n4\tawait-work\n5\twork\n",
		"roc-spec 1\n0\ttime\t0\n0\tspec-source\ta\\tb\\\\c.scm\twork\n1\tmetrics\t0\t0\tmount\t(expect-work (view-create >= 1))\n2\tclick\t1\tbutton\t+\n3\thold-answers\n4\tawait-work\n5\tmetrics\t2\t3\t(click\\n\\t(button \"+\"))\t(expect-work (view-create = 0))\n",
	))
}

## A hold in the setup starts before the app does, and a step can start one later.
expect {
	setup = |form, steps| Spec.parse("(test \"x\" (setup ${form}) (steps ${steps}))")
	held = setup("(hold-answers) (worker-pool 2)", "(click (button \"+\")) (await-work)").map_ok(Spec.lower)
	late = setup("(worker-pool 2)", "\n(expect-visible (text \"a\")) (hold-answers) (click (button \"+\"))").map_err(|problem| problem.pos)
	held == Ok("roc-spec 1\n0\ttime\t0\n0\tpool\t2\n0\thold-answers\n1\tclick\t1\tbutton\t+\n2\tawait-work\n")
		and late == Err({ line: 2, column: 29 })
		and setup("(worker-pool 2)", "(click (button \"+\")) (hold-answers)").is_ok()
		and setup("(worker-pool 2)", "(await-work) (hold-answers)").is_ok()
		and setup("(hold-answers 1)", "(await-work)").is_err()
		and setup("(hold-answers)", "(await-work 2)").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n0\thold-answers\n1\tawait-work\t2\n")
		and setup("(worker-pool 1)", "(await-work :computing 2) (advance-time 10 :computing 1)").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n0\tpool\t1\n1\tawait-work\tcomputing\t2\n2\tadvance-time\t10\t1\n")
		and ["(await-work :computing 0)", "(advance-time 10 :computing 0)", "(advance-time 10 1)", "(await-work 0)", "(await-work -1)", "(await-work 1 2)"].all(|step| setup("(hold-answers)", step).is_err())
}

expect {
	source = "(test \"work\" (steps (click (button \"+\")) (await-work) (expect-work (view-create = 0) (attr-apply <= 40)) (expect-work (view-remove = 0))))"
	run = Spec.read_run("@3 obs\n|native-work\n|step view-create 12\n|step attr-apply 40\n|step layout-pass 1\n@4 obs\n|native-work\n|step view-create 12\n|step attr-apply 40\n|step layout-pass 1\n@done\n")
	Spec.parse(source).map_ok(|parsed| Spec.judge(parsed, run, Judged).problems.map(|problem| problem.message))
		== Ok(["expected view-create = 0 for (click (button \"+\")), saw 12 (moved: view-create 12, attr-apply 40, layout-pass 1)"])
}

expect {
	match Spec.parse("(test \"x\" (steps (expect-work (unknown <= 1))))") {
		Err({ message, .. }) => message.starts_with("unknown work counter unknown") and Spec.work_counter_names.all(|name| message.contains(name))
		Ok(_) => Bool.False
	}
}

expect {
	comment = Str.repeat("a", 16 * 1024)
	assertion = "(expect-work (view-create = 0))\n"
	source = "(test \"repeat\" (steps (click ; ${comment}\n(button \"+\"))\n${Str.repeat(assertion, 65)}))"
	match Spec.parse(source) {
		Err(_) => Bool.False
		Ok(parsed) => {
			input = Spec.lower_observed(parsed, { digest: "", file: "repeat.scm", out: "", metrics: Bool.False, failure_shot: NoFailureShot })
			lines = input.split_on("\n")
			input.count_utf8_bytes() < 20 * 1024
				and Spec.lower(parsed).count_utf8_bytes() < 2048
				and lines.keep_if(|line| line.contains("\tmetrics\t")).len() == 65
				and lines.keep_if(|line| line.contains("... [truncated]")).len() == 1
				and lines.contains("66\tmetrics\t(expect-work (view-create = 0))")
		}
	}
}

expect {
	source = "(test \"work\" (steps (expect-work (view-create = 0))))"
	legacy = Spec.read_run("@1 obs\n|heap allocations 0\n@done\n")
	present = Spec.read_run("@1 obs\n|native-work\n@done\n")
	match Spec.parse(source) {
		Err(_) => Bool.False
		Ok(parsed) =>
			Spec.judge(parsed, legacy, Judged).problems.map(|problem| problem.message) == ["the host did not report native work for this step"]
				and Spec.judge(parsed, present, Judged).problems.is_empty()
	}
}

expect {
	# The first three bytes of a four-byte scalar would fit before the suffix.
	text = bounded_source(Str.repeat("😀", 10), 22)
	text == "😀... [truncated]"
}

expect {
	comment = Str.repeat("a", 16 * 1024)
	pair = "(click ; ${comment}\n(button \"+\"))\n(expect-work (view-create = 0))\n"
	source = "(test \"input boundary\" (steps ${Str.repeat(pair, 65)}))"
	match Spec.parse(source) {
		Err(_) => Bool.False
		Ok(parsed) => {
			input = Spec.lower_observed(parsed, { digest: "", file: "repeat.scm", out: "", metrics: Bool.False, failure_shot: NoFailureShot })
			input.count_utf8_bytes() <= Spec.input_limit
				and input.split_on("\n").contains("130\twork\t193\t1")
		}
	}
}

expect {
	# Two spaces per assertion put the full source over the limit while
	# leaving the plain steps identical to the short version.
	cases = [("(expect-work (view-create >= 0))", Bool.False), ("(expect-work (view-create  >= 0) )", Bool.True)]
	cases.all(
		|(assertion, compact)| {
			spec = "(test \"many\" (steps ${Str.repeat(assertion.concat("\n"), 22_000)}))"
			match Spec.parse(spec) {
				Err(_) => Bool.False
				Ok(parsed) => {
					plain = Spec.lower(parsed)
					observed = Spec.lower_observed(parsed, { digest: "", file: "many.scm", out: "", metrics: Bool.False, failure_shot: NoFailureShot })
					plain.count_utf8_bytes() == 230_914
						and observed.count_utf8_bytes() <= Spec.input_limit
						and (
							if compact {
								observed.contains("1\twork\t0\t0\n")
									and observed.ends_with("22000\twork\n")
							} else {
								observed.contains("1\tmetrics\t0\t0\tmount\t(expect-work (view-create >= 0))\n")
									and observed.ends_with("22000\tmetrics\t(expect-work (view-create >= 0))\n")
							}
						)
				}
			}
		},
	)
}

expect {
	# Leave zero bytes for setup fields in the recording protocol.
	spec = |value| "(test \"near limit\" (steps (fill (text-field) \"${value}\" ) (expect-work (view-create >= 0))))"
	match Spec.parse(spec("")) {
		Err(_) => Bool.False
		Ok(empty) => {
			padding = Spec.input_limit - Spec.lower(empty).count_utf8_bytes()
			match Spec.parse(spec(Str.repeat("x", padding))) {
				Err(_) => Bool.False
				Ok(parsed) => {
					plain = Spec.lower(parsed)
					observed = Spec.lower_observed(parsed, { digest: "", file: "limit.scm", out: "", metrics: Bool.False, failure_shot: NoFailureShot })
					plain.count_utf8_bytes() == Spec.input_limit
						and observed == plain.replace_each("2\tmetrics\n", "2\twork\n")
				}
			}
		}
	}
}

## An element check reads a unique locator and matches just the requested fields.
expect {
	source = "(test \"accessibility\" (steps (expect-accessible (button \"Remove\") :role button :label \"Remove\" :value 1 :help \"Delete\" :enabled false :selected true)))"
	run = Spec.read_run("@1 obs\n|(button \"Remove\" :value 1 :help \"Delete\" :enabled #f :selected #t)\n@done\n")
	wrong = Spec.read_run("@1 obs\n|(button \"Remove\" :value 1 :help \"Archive\" :enabled #f :selected #t)\n@done\n")
	match Spec.parse(source) {
		Ok(spec) => Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\taccessible\t1\tbutton\tRemove\n"
			and Spec.judge(spec, run, Judged).problems.is_empty()
			and Spec.judge(spec, wrong, Judged).problems.map(|p| p.message) == ["for (button \"Remove\"): expected accessibility help \"Delete\", saw (button \"Remove\" :value 1 :help \"Archive\" :enabled #f :selected #t)"]
			and Spec.update(source, spec, wrong, Judged) == source
		Err(_) => Bool.False
	}
}

## A real role and an unrealized table row stay distinct through recording.
expect {
	row = "(window (table :rows 1 (placeholder)))"
	real = "(window (table :rows 1 (\"placeholder\")))"
	match (Spec.parse_accessibility(row), Spec.parse_accessibility(real)) {
		(Ok(marker), Ok(child)) =>
			Spec.parse_accessibility(Spec.render_accessibility(marker)) == Ok(marker)
				and Spec.parse_accessibility(Spec.render_accessibility(child)) == Ok(child)
				and Spec.render_accessibility(marker) != Spec.render_accessibility(child)
				and Spec.judge_accessibility(marker, child).is_err()
		_ => Bool.False
	}
}

## The native sort direction survives recording and participates in comparison.
expect {
	up = "(button \"Company\" :sort ascending)"
	down = "(button \"Company\" :sort descending)"
	match (Spec.parse_accessibility(up), Spec.parse_accessibility(down)) {
		(Ok(first), Ok(second)) => {
			Spec.parse_accessibility(Spec.render_accessibility(first)) == Ok(first)
				and Spec.parse_accessibility(Spec.render_accessibility(second)) == Ok(second)
				and Spec.judge_accessibility(first, second).is_err()
				and Spec.parse_accessibility("(button :sort backwards)").is_err()
				and Spec.parse_accessibility("(button :sort ascending :sort descending)").is_err()
		}
		_ => Bool.False
	}
}

## A window recording compares every property and reports the first differing node.
expect {
	tree = "(window \"Todos\" (table :rows 6 (row (checkbox \"Buy milk\" :value 0 :selected #t)) (placeholder) (more)))"
	moved = tree.replace_each("Buy milk", "Walk the dog")
	match (Spec.parse_accessibility(tree), Spec.parse_accessibility(moved)) {
		(Ok(expected), Ok(actual)) => {
			Spec.parse_accessibility(Spec.render_accessibility(expected)) == Ok(expected)
				and Spec.judge_accessibility(expected, expected) == Ok({})
				and match Spec.judge_accessibility(expected, actual) {
					Err({ message, .. }) => message.contains("window/table#1/row#1/checkbox#1")
					Ok(_) => Bool.False
				}
		}
		_ => Bool.False
	}
}

## Updating records the observed window, including literal CR in a quoted name.
expect {
	source = "(test \"accessibility\" (steps\n (expect-accessibility _)\n (expect-accessible (button \"Save\") :role button)))"
	tree = "(window \"line\\rline\"\n  (button \"Save\" :focused #t))"
	run = Spec.read_run("@1 obs\n|${tree.replace_each("\n", "\n|")}\n@2 obs\n|(button \"Save\")\n@done\n")
	match Spec.parse(source) {
		Ok(spec) => {
			updated = Spec.update(source, spec, run, Judged)
			updated.contains("(window \"line\\rline\"")
				and updated.ends_with("(expect-accessible (button \"Save\") :role button)))")
				and Spec.parse(updated).map_ok(|recorded| Spec.judge(recorded, run, Judged).problems) == Ok([])
		}
		Err(_) => Bool.False
	}
}

## Ill-formed properties and trees point at their bad syntax.
expect {
	forms = [
		"(expect-accessible (button \"Save\"))",
		"(expect-accessible (button \"Save\") :name \"Save\")",
		"(expect-accessible (button \"Save\") :role button :role link)",
		"(expect-accessible (button \"Save\") :label save)",
		"(expect-accessible (button \"Save\") :enabled maybe)",
		"(expect-accessible (button \"Save\") :value (1))",
		"(expect-accessibility (button \"Save\"))",
		"(expect-accessibility (window (button :enabled false)))",
		"(expect-accessibility (window (button :help \"a\" :help \"b\")))",
		"(expect-accessibility (window (table :rows -1)))",
		"(expect-accessibility (window (more)))",
		"(expect-accessibility (window (table :rows 2 (more) (placeholder))))",
	]
	forms.all(
		|form| match Spec.parse("(test \"bad\" (steps\n ${form}))") {
			Err({ pos, message }) => pos.line == 2 and pos.column >= 2 and pos.column <= form.count_utf8_bytes() + 1 and !message.is_empty()
			Ok(_) => Bool.False
		},
	)
}

## An AppKit snapshot at 256 levels fits in a spec without relaxing other limits.
expect {
	tree = |levels| "(window ${Str.repeat("(group ", levels - 1)}${Str.repeat(")", levels)}"
	spec = |form| "(test \"deep\" (steps (expect-accessibility ${form})))"
	Spec.parse(spec(tree(256))).is_ok() and Spec.parse(spec(tree(257))).is_err()
}

## A quoted AppKit role keeps its punctuation and exposes the selected state.
expect {
	source = "(test \"row selection\" (steps (expect-accessible (list-row 1) :role \":custom\" :selected true)))"
	selected = "(\":custom\" \"Selected row\" :selected #t)"
	unselected = "(\":custom\" \"Selected row\")"
	run = |form| Spec.read_run("@1 obs\n|${form}\n@done\n")
	match Spec.parse(source) {
		Ok(spec) =>
			Spec.parse_accessibility(selected).map_ok(Spec.render_accessibility).map_ok(Spec.parse_accessibility) == Ok(Spec.parse_accessibility(selected))
				and Spec.judge(spec, run(selected), Judged).problems.is_empty()
				and Spec.judge(spec, run(unselected), Judged).problems.map(|problem| problem.message)
					== ["for (list-row 1): expected accessibility selected true, saw ${unselected}"]
		Err(_) => Bool.False
	}
}

## Chords normalize aliases, repeated modifiers and ASCII letter keys.
expect {
	keys = ["opt+cmd+H", "cmd+alt+h", "cmd+opt+cmd+h"]
	keys.all(|key| Spec.SpecChord.from_str(key).map_ok(SpecChord.to_str) == Ok("opt+cmd+h"))
		and Spec.SpecChord.from_str("shift+ctrl+Enter").map_ok(SpecChord.to_str) == Ok("ctrl+shift+Enter")
		and Spec.SpecChord.from_str("+").map_ok(SpecChord.to_str) == Ok("+")
		and Spec.SpecChord.from_str("cmd++").map_ok(SpecChord.to_str) == Ok("cmd++")
}

## Chords reject an empty string, missing key and unknown modifier.
expect {
	Spec.SpecChord.from_str("") == Err(EmptyChord)
		and Spec.SpecChord.from_str("cmd+") == Err(MissingKeyName)
		and Spec.SpecChord.from_str("meta+h") == Err(UnknownModifier("meta"))
		and Spec.SpecChord.from_str("cmd++h") == Err(UnknownModifier(""))
		and Spec.SpecChord.from_str("shift+Down") == Err(UnknownKey("Down"))
		and Spec.SpecChord.from_str("éa") == Err(UnknownKey("éa"))
		and ["é", "e\u(301)", "F12", "PageDown", " ", "Space"].all(|key| Spec.SpecChord.from_str(key).is_ok())
}

## Press reports chord syntax errors at the source token.
expect {
	[("\"\"", "a press chord needs a key name"), ("\"cmd+\"", "a press chord needs a key name"), ("\"meta+h\"", "unknown press modifier \"meta\"")]
		.all(
			|(key, message)| match Spec.parse("(test \"key\" (steps (press ${key})))") {
				Err(problem) => problem.message == message and problem.pos.column == 27
				Ok(_) => Bool.False
			},
		)
}

## Titles, separators, key equivalents and both check states round-trip in canonical order.
expect {
	source = "(menu-bar (menu \"Tools\" (item \"A\\nB\\\\\\\"\" :checked #t :key \"opt+cmd+H\" :enabled #f) (separator) (menu \"More\" (item \"Ready\" :enabled #t :checked #f))))"
	canonical = "(menu-bar (menu \"Tools\" (item \"A\\nB\\\\\\\"\" :key \"opt+cmd+h\" :enabled #f :checked #t) (separator) (menu \"More\" (item \"Ready\" :checked #f))))"
	parse_menu_source = |text| Spec.parse_menu_bar(read_one(text, 0)?)
	parse_menu_source(source).map_ok(Spec.canonical_menu_bar) == Ok(canonical)
		and parse_menu_source(source) == parse_menu_source(canonical)
}

## An update writes only the menu entries that changed. The rest keeps its
## layout, its comments and the order of its modifiers.
expect {
	source = |copy, last| "(test \"menus\" (steps\n  (expect-menu-bar (menu-bar\n    (menu \"App\" (item \"Hide\" :key \"cmd+opt+h\")) ; ours\n    (menu \"Edit\" ${copy}${last})))))"
	shown = |copy, last| "@1 obs\n|(menu-bar\n|  (menu \"App\"\n|    (item \"Hide\" :key \"opt+cmd+h\"))\n|  (menu \"Edit\"\n|    ${copy}\n|    ${last}))\n@done\n"
	copy = "(item \"Copy\" :key \"shift+cmd+c\")"
	same = "(item \"Copy\" :key \"cmd+shift+c\")"
	written = source(same, " (separator)")
	updated = |printed| Spec.parse(written).map_ok(|parsed| Spec.update(written, parsed, Spec.read_run(printed), Judged))
	updated(shown(copy, "(separator)")) == Ok(written)
		and updated(shown(copy, "(menu \"More\"\n|      (item \"A\"))")) == Ok(source(same, " (menu \"More\"\n${Str.repeat(" ", 52)}(item \"A\"))"))
		and updated("@1 obs\n|(menu-bar\n|  (menu \"App\"))\n@done\n") == Ok("(test \"menus\" (steps\n  (expect-menu-bar (menu-bar\n                     (menu \"App\")))))")
}

## Invalid titles, attributes, key equivalents and submenu depths have located diagnostics.
expect {
	nested = |levels| "(menu-bar (menu \"Root\"${Str.repeat(" (menu \"Sub\"", levels)} (item \"Leaf\")${Str.repeat(")", levels + 2)}"
	cases = [
		("(menu-bar (menu File))", "expected (menu"),
		("(menu-bar (menu \"File\" (item Quit)))", "expected (menu"),
		("(menu-bar (menu \"File\" (item \"Quit\" :key cmd+q)))", ":key needs a quoted key equivalent"),
		("(menu-bar (menu \"File\" (item \"Quit\" :key \"meta+q\")))", "unknown menu key modifier \"meta\""),
		("(menu-bar (menu \"File\" (item \"Quit\" :unexpected #f)))", "unknown menu item attribute :unexpected"),
		("(menu-bar (menu \"File\" (item \"Quit\" :checked #f :checked #t)))", "duplicate menu item attribute :checked"),
		("(menu-bar (item \"Quit\"))", "a menu bar holds"),
		(nested(17), "menus may nest at most 16 submenu levels"),
	]
	cases.all(
		|(tree, message)| match Spec.parse("(test \"menu\" (steps (expect-menu-bar ${tree})))") {
			Err(problem) => problem.pos.line == 1 and problem.pos.column > 36 and problem.message.starts_with(message)
			_ => Bool.False
		},
	)
		and Spec.parse("(test \"menu\" (steps (expect-menu-bar ${nested(16)})))").is_ok()
}

## A drag may overshoot an edge. The next observation is the actual primary size.
expect {
	source = "(test \"split\" (steps (drag-divider (split 1) -20) (expect-split (split 1) :primary 80) (expect-split (split 1) :collapsed expanded)))"
	run = |width| Spec.read_run("@2 obs\n|count 1\n|primary ${width}\n|collapsed expanded\n@3 obs\n|count 1\n|primary 80\n|collapsed expanded\n@done\n")
	match Spec.parse(source) {
		Ok(spec) =>
			Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\tdrag-divider\t1\tsplit#\t1\t-20\n2\tfind\t1\tsplit#\t1\n3\tfind\t1\tsplit#\t1\n"
				and Spec.judge(spec, run("80"), Judged).problems.is_empty()
				and Spec.judge(spec, run("90"), Judged).problems.map(|p| p.message) == ["expected (split 1) :primary 80, saw 90"]
		Err(_) => Bool.False
	}
}

## Collapse checks share the ordinary scoped locator and remain unchanged on update.
expect {
	source = "(test \"state\" (steps (expect-split (within (group-box \"Info\") (split 2)) :collapsed second)))"
	run = Spec.read_run("@1 obs\n|count 1\n|collapsed first\n@done\n")
	match Spec.parse(source) {
		Ok(spec) => Spec.judge(spec, run, Judged).problems.map(|p| p.message) == ["expected (within (group-box \"Info\") (split 2)) :collapsed second, saw first"]
			and Spec.update(source, spec, run, Judged) == source
		Err(_) => Bool.False
	}
}

## What a hand does on a surface, alone and in `at-once`.
expect {
	source = "(test \"hand\" (steps (drag (surface \"a\") 1 2 -3 4) (at-once (drag (surface \"a\") 1 2 3 4 9) (wheel (surface \"a\") 1 2 0 -3 :lines)) (wheel (surface \"a\") 1 2 3 4) (wheel (surface \"a\") 1 2 3 4 :flick) (pinch (surface \"a\") 1 2 200)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tdrag\t1\tsurface\ta\t1\t2\t-3\t4\t1\n2\tat-once\t2\n3\tdrag\t1\tsurface\ta\t1\t2\t3\t4\t9\n4\twheel\t1\tsurface\ta\t1\t2\t0\t-3\tlines\n5\twheel\t1\tsurface\ta\t1\t2\t3\t4\tpoints\n6\twheel\t1\tsurface\ta\t1\t2\t3\t4\tflick\n7\tpinch\t1\tsurface\ta\t1\t2\t200\n")
		and ["(drag (surface \"a\") 1 2 3)", "(drag (surface \"a\") 1 2 3 4 0)", "(wheel (surface \"a\") 1 2 3 4 :pages)", "(pinch (surface \"a\") 1 2 0)"].all(|step| Spec.parse("(test \"bad\" (steps ${step}))").is_err())
}

## A split has a one-based index and exactly one size or collapse expectation per step.
expect [
	"(drag-divider (split) 10)",
	"(drag-divider (split 0) 10)",
	"(drag-divider (split 1) 2.5)",
	"(expect-split (split 1) :collapsed left)",
	"(expect-split (split 1) :primary -1)",
	"(expect-split (split 1) :primary 10 :collapsed expanded)",
].all(|step| Spec.parse("(test \"bad\" (steps ${step}))").is_err())

## Focus forms lower their locators, including compound locators, in order.
expect {
	source = "(test \"focus\" (steps (focus (text-area)) (expect-focused (list 1)) (expect-tab-order (text-area) (within (list-row 2) (button \"Open\")))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tfocus\t1\ttext-area\t\n2\tfocused\t1\tlist#\t1\n3\ttab-order\t1\ttext-area\t\t2\tlist-row#\t2\tbutton\tOpen\n")
}

## Empty Tab orders fail at the start of the form, and bad locators at their own position.
expect {
	empty = Spec.parse("(test \"focus\" (steps\n  (expect-tab-order)))")
	bad = Spec.parse("(test \"focus\" (steps\n  (expect-tab-order (slider 0))))")
	match (empty, bad) {
		(Err({ pos: empty_pos, .. }), Err({ pos: bad_pos, .. })) => empty_pos == { line: 2, column: 3 } and bad_pos.line == 2 and bad_pos.column > empty_pos.column
		_ => Bool.False
	}
}

## Leading edges need two views, and one that begins elsewhere is named.
expect {
	source = "(test \"edges\" (steps (expect-aligned (text \"Mail\") (text \"Files\"))))"
	run = |rows| Spec.read_run("@1 obs\n${rows}@done\n")
	alone = Spec.parse("(test \"edges\" (steps (expect-aligned (text \"Mail\"))))")
	alone.is_err() and Spec.parse(source).map_ok(
		|parsed| {
			good = Spec.judge(parsed, run("|edge 44.5\n|edge 44.5\n"), Judged)
			off = Spec.judge(parsed, run("|edge 44.5\n|edge 48.0\n"), Judged)
			missing = Spec.judge(parsed, run("|edge 44.5\n"), Judged)
			good.problems.is_empty() and off.problems.len() == 1 and missing.problems.len() == 1
		},
	) == Ok(Bool.True)
}

## Tab judgments reject missing, extra and reordered controls.
expect {
	source = "(test \"focus\" (steps (expect-tab-order (button \"First\") (button \"Second\"))))"
	run = |rows| Spec.read_run("@1 obs\n${rows}@done\n")
	Spec.parse(source).map_ok(
		|parsed| {
			good = Spec.judge(parsed, run("|tab 1\n|tab 2\n"), Judged)
			missing = Spec.judge(parsed, run("|tab 1\n"), Judged)
			extra = Spec.judge(parsed, run("|tab 1\n|tab 2\n|tab other button\n"), Judged)
			swapped = Spec.judge(parsed, run("|tab 2\n|tab 1\n"), Judged)
			good.problems.is_empty() and missing.problems.len() == 1 and extra.problems.len() == 1 and swapped.problems.len() == 1
		},
	) == Ok(Bool.True)
}

## Labels, occurrence indices and nested field locators survive lowering.
expect {
	source = "(test \"fields\" (steps (fill (secure-field \"PIN\") \"demo\") (submit (secure-field 2)) (clear (within (group-box \"List\") (search-field \"Filter\"))) (choose (combo-box \"City\") \"Paris\") (fill (combo-box) \"Oslo\") (submit (search-field))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tfill\t1\tsecure-field\tPIN\tdemo\n2\tsubmit\t1\tsecure-field#\t2\n3\tclear\t2\tgroup-box\tList\tsearch-field\tFilter\n4\tchoose-at\t1\tcombo-box\tCity\tParis\n5\tfill\t1\tcombo-box\t\tOslo\n6\tsubmit\t1\tsearch-field\t\n")
}

## A search field is the only element whose native clear action is available.
expect ["(clear)", "(clear (text-field))", "(clear (secure-field))", "(clear (within (search-field) (combo-box)))", "(clear (search-field 0))", "(clear (search-field \"\"))"].all(|step|
	Spec.parse("(test \"bad\" (steps ${step}))").is_err())

## Reject a direct or nested text assertion before the host ever sees it.
expect ["(secure-field)", "(secure-field 1)", "(within (group-box \"Login\") (secure-field \"PIN\"))"].all(
	|target|
		match Spec.parse("(test \"filled\" (steps (expect-text ${target} \"sample\")))") {
			Err(problem) => problem.message.contains("never exposes its text") and problem.message.contains(":filled") and !problem.message.contains("sample")
			Ok(_) => Bool.False
		},
)

## The driver receives the edit once. Work diagnostics and capture annotations
## retain its position without quoting the text of the secure fill.
expect {
	source = "(test \"private\" (steps\n (fill (within (group-box \"Login\") (secure-field 1)) \"fixture-only\") (expect-work (roc-turn = 1))))"
	match Spec.parse(source) {
		Err(_) => Bool.False
		Ok(parsed) => {
			wire = Spec.lower_observed(parsed, { digest: "", out: "", failure_shot: NoFailureShot, metrics: Bool.False, file: "fields.scm" })
			parsed.steps.first().map_ok(|step| step.text) == Ok("(fill (secure-field) \"[redacted]\")")
				and wire.contains("secure-field#\t1\tfixture-only\n")
				and wire.split_on("fixture-only").len() == 2
				and wire.contains("metrics\t2\t2\t(fill (secure-field) \"[redacted]\")")
		}
	}
}

## Only the first space separates the field name. Keep all later spaces
## and decode escapes once, even when a value ends in a literal backslash.
expect {
	got = found(["count 2", "text  leading  and trailing ", "checked true", "disabled false", "primary true", "collapsed false", "candidate First\\nline", "candidate Second\\tline\\\\"])
	got == { count: 2, text: " leading  and trailing ", checked: "true", selected: "", disabled: "false", primary: "true", collapsed: "false", candidates: ["First\nline", "Second\tline\\"] }
		and found(["text stale", "text", "candidate"]).text.is_empty()
		and unescape("no escapes · no change") == "no escapes · no change"
}

## A button can be identified by the question that owns it.
expect {
	source = "(test \"confirm\" (steps (click (within (alert \"Delete the file?\") (button \"Delete\")))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tclick\t2\talert\tDelete the file?\tbutton\tDelete\n")
}

## A spec without a zone runs in UTC.
expect {
	parse = |form| Spec.parse("(test \"zone\" (setup ${form}) (steps (reload)))")
	parse("(initial-time-zone \"Australia/Sydney\")").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n0\ttime-zone\tAustralia/Sydney\n1\treload\n")
		and parse("(initial-time-zone \"\")").is_err()
}

expect {
	parse = |text| Spec.parse("(test \"region\" ${text})")
	parse("(setup (initial-region \"de-DE\")) (steps (set-region \"en-US\"))").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n0\tregion\tde-DE\n1\tset-region\ten-US\n")
		and ["(setup (initial-region \"\")) (steps (reload))", "(setup (initial-region)) (steps (reload))", "(steps (set-region \"\"))", "(steps (set-region 1))"].all(|text| parse(text).is_err())
}

## Media queries lower with an initial value, a change and live subscription counts.
expect {
	source = "(test \"media\" (setup (initial-media \"(prefers-reduced-motion: reduce)\" true)) (steps (set-media \"(prefers-reduced-motion: reduce)\" false) (expect-media-subscriptions \"(prefers-reduced-motion: reduce)\" 1)))"
	wire = "roc-spec 1\n0\ttime\t0\n0\tinitial-media\t(prefers-reduced-motion: reduce)\ttrue\n1\tset-media\t(prefers-reduced-motion: reduce)\tfalse\n2\tmedia-subscriptions\t(prefers-reduced-motion: reduce)\n"
	Spec.parse(source).map_ok(Spec.lower) == Ok(wire)
}

expect {
	[
		"(test \"media\" (setup (initial-media \"query\" maybe)) (steps (reload)))",
		"(test \"media\" (setup (initial-media \"query\" true) (initial-media \"query\" false)) (steps (reload)))",
		"(test \"media\" (steps (set-media \"\" true)))",
		"(test \"media\" (steps (set-media \"query\" 1)))",
		"(test \"media\" (steps (expect-media-subscriptions \"query\" -1)))",
		"(test \"media\" (steps (expect-media-subscriptions \"${Str.repeat("é", 129)}\" 1)))",
	].all(
		|source| match Spec.parse(source) {
			Err({ pos, message }) => pos.line == 1 and pos.column > 1 and !message.is_empty()
			Ok(_) => Bool.False
		},
	)
}

## Sheet dismissal targets an exact label or the only presented sheet.
expect {
	source = "(test \"cancel\" (steps (dismiss (sheet \"New Contact\")) (dismiss (sheet))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tdismiss\t1\tsheet\tNew Contact\n2\tdismiss\t1\tsheet-only\t\n")
}

expect
	Spec.parse("(test \"scroll to\" (steps (scroll-to (within (scroll 2) (button \"End\")))))")
		.map_ok(Spec.lower)
		.map_ok(|input| input.contains("1\tscroll-to\t2\tscroll#\t2\tbutton\tEnd\n"))
		== Ok(Bool.True)

expect Spec.parse("(test \"scroll to\" (steps (scroll-to)))").is_err()

## Dismissal targets an open popover by label or index, including within a scope.
expect {
	source = "(test \"details\" (steps (dismiss (within (list-row 1) (popover \"Details\"))) (expect-absent (popover 1))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tdismiss\t2\tlist-row#\t1\tpopover\tDetails\n2\tfind\t1\tpopover#\t1\n")
}

## A pick locates one well by its label, index or scope and preserves the colour word.
expect {
	source = "(test \"colour\" (steps (pick (color-well \"Ink\") \"Ff9500\") (pick (color-well 2) \"003399\") (pick (within (group-box \"Edit\") (color-well)) \"000000\")))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tpick\t1\tcolor-well\tInk\tFf9500\n2\tpick\t1\tcolor-well#\t2\t003399\n3\tpick\t2\tgroup-box\tEdit\tcolor-well\t\t000000\n")
}

## An invalid colour fails at the colour word, even though the well is a valid locator.
expect ["#ff9500", "12345", "1234567", "1x3456", "+12345", "０123"].all(
	|word| match Spec.parse("(test \"colour\" (steps\n  (pick (color-well) ${quote(word)})))") {
		Err(problem) => problem.pos == { line: 2, column: 22 } and problem.message.contains("six hexadecimal digits")
		Ok(_) => Bool.False
	},
)

## A pick acts only on a colour well.
expect Spec.parse("(test \"colour\" (steps (pick (slider) \"ff9500\")))").is_err()

## The initial screen is set before mount, followed by in-app screen changes.
expect Spec.parse("(test \"screen\" (setup (screen-size 340 160)) (steps (screen-size 500 420)))").map_ok(Spec.lower)
	== Ok("roc-spec 1\n0\ttime\t0\n0\tscreen-size\t340\t160\n1\tscreen-size\t500\t420\n")

## Both dimensions must be positive in setup as well as in steps.
expect Spec.parse("(test \"screen\" (setup (screen-size 0 160)) (steps (screen-size 500 420)))").is_err()

## An app title can differ between a bare executable and a bundle. The
## accessibility name wildcard still checks the rest of the hierarchy.
expect {
	wanted = Spec.parse_accessibility("(window _ (button \"Add\"))")
	bare = Spec.parse_accessibility("(window \"todos\" (button \"Add\"))")
	bundled = Spec.parse_accessibility("(window \"To-Do\" (button \"Add\"))")
	other = Spec.parse_accessibility("(window \"To-Do\" (button \"Remove\"))")
	match (wanted, bare, bundled, other) {
		(Ok(w), Ok(a), Ok(b), Ok(c)) =>
			Spec.judge_accessibility(w, a) == Ok({})
				and Spec.judge_accessibility(w, b) == Ok({})
				and Spec.judge_accessibility(w, c).is_err()
		_ => Bool.False
	}
}

## Selection observations compare the native row state and use a scoped locator.
expect {
	source = "(test \"selection\" (steps (activate (list-row 2)) (deselect) (expect-selected (list-row 2) false)))"
	run = |word| Spec.read_run("@3 obs\n|count 1\n|selected ${word}\n@done\n")
	match Spec.parse(source) {
		Ok(spec) =>
			Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\tactivate\t1\tlist-row#\t2\n2\tdeselect\n3\tfind\t1\tlist-row#\t2\n"
				and Spec.judge(spec, run("false"), Judged).problems.is_empty()
				and Spec.judge(spec, run("true"), Judged).problems.map(|problem| problem.message) == ["expected (list-row 2) to be selected false, saw true"]
		Err(_) => Bool.False
	}
}

expect {
	source = "(test \"columns\" (steps (move-column \"email\" 0)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tmove-column\temail\t0\n")
		and Spec.parse(source.replace_each("0)", "-1)")).is_err()
}

## The virtual window accepts the same four presentations as the host.
expect ["normal", "minimized", "zoomed", "full-screen"].all(|state|
	Spec.parse("(test \"windows\" (steps (set-window-state ${state})))").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tset-window-state\t${state}\n"))

## Reject unknown, quoted and multiple states before running the app.
expect ["", "maximized", "FullScreen", "\"zoomed\"", "normal minimized"].all(|state|
	Spec.parse("(test \"invalid\" (steps (set-window-state ${state})))").is_err())

## Edits retain their content. Selection assertions ask for the observed range.
expect {
	source = "(test \"caret\" (steps (type (text-area) \"🙂\") (select-text (text-field \"Phone\") 3 0) (compose (search-field) \"に\") (commit (search-field) \"日\") (expect-text-range (text-area) 1 1)))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\ttype\t1\ttext-area\t\t🙂\n2\tselect-text\t1\ttext-field\tPhone\t3\t0\n3\tcompose\t1\tsearch-field\t\tに\n4\tcommit\t1\tsearch-field\t\t日\n5\ttext-range\t1\ttext-area\t\n")
}

## Reject negative, malformed and overflowing ranges before sending a step.
expect ["select-text", "expect-text-range"].all(|key|
	["1", "1 -1", "x 1", "1 2 3", "0 18446744073709551616"].all(|args| Spec.parse("(test \"invalid\" (steps (${key} (text-field) ${args})))").is_err()))

## Displayed spec source never includes new secure-field text.
expect ["type", "compose", "commit"].all(
	|verb| {
		source = "(test \"edits\" (steps (${verb} (secure-field) \"fixture-only\")))"
		match Spec.parse(source) {
			Ok(parsed) => parsed.steps.first().map_ok(|step| step.text) == Ok("(${verb} (secure-field) \"[redacted]\")")
			Err(_) => Bool.False
		}
	},
)

## Window locators keep titles intact and can scope a control or a complete dump.
expect {
	source = "(test \"two windows\" (steps (click (within (window \"Grace Hopper\") (button \"Delete\"))) (activate-window (window \"Grace Hopper\")) (expect-tree (window \"Grace Hopper\") (window :title \"Grace Hopper\" _)) (close-window (window \"Grace Hopper\")) (expect-exit)))"
	parsed = Spec.parse(source)?
	run = Spec.read_run("@3 obs\n|(window :title \"Grace Hopper\" (vstack))\n@5 obs\n|clean-exit\n@done\n")
	ambiguous = Spec.read_run("@3 obs\n|count 2\n@5 obs\n|clean-exit\n@done\n")
	Spec.lower(parsed) == "roc-spec 1\n0\ttime\t0\n1\tclick\t2\twindow\tGrace Hopper\tbutton\tDelete\n2\tactivate-window\t1\twindow\tGrace Hopper\n3\ttree\t1\twindow\tGrace Hopper\n4\tclose-window\t1\twindow\tGrace Hopper\n5\texpect-exit\n"
		and Spec.judge(parsed, run, Judged).problems.is_empty()
		and Spec.judge(parsed, ambiguous, Judged).problems.len() == 1
}

## A window is judged by what the host saw, and its words are fixed.
expect {
	source = |word| Spec.parse("(test \"hide\" (steps (reopen) (expect-window ${word}) (expect-window (window \"Main\") hidden)))")
	run = Spec.read_run("@2 obs\n|window hidden\n@3 obs\n|window hidden\n@done\n")
	judged = |word| source(word).map_ok(|spec| Spec.judge(spec, run, Judged).problems.map(|problem| problem.message))
	source("hidden").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\treopen\n2\twindow-shown\n3\twindow-shown\t1\twindow\tMain\n")
		and judged("hidden") == Ok([])
		and judged("visible") == Ok(["expected the window to be visible, saw window hidden"])
		and source("gone").is_err()
}

## Nobody can see what is in a tab behind.
expect {
	run = Spec.read_run("@1 obs\n|count 1\n|behind-tab true\n@done\n")
	Spec.parse("(test \"tabs\" (steps (expect-visible (text \"Count: 1\"))))").map_ok(|spec| Spec.judge(spec, run, Judged).problems.map(|problem| problem.message)) == Ok(["expected (text \"Count: 1\") to be visible, but its window is a tab behind another"])
}

## The two menu commands for tabs reach the host as they are written.
expect Spec.parse("(test \"tabs\" (steps (merge-windows) (move-tab-to-window (window \"Ada\"))))").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tmerge-windows\n2\tmove-tab-to-window\t1\twindow\tAda\n")

## Activating and closing by locator requires the title of one window.
expect [
	"(activate-window)",
	"(activate-window (button \"Other\"))",
	"(merge-windows (window \"Other\"))",
	"(move-tab-to-window)",
	"(close-window (window))",
	"(expect-visible (window 1))",
	"(expect-tree (window \"First\") (vstack))",
].all(|step| Spec.parse("(test \"window locator\" (steps ${step}))").is_err())

## Announcement expectations lower to an indexed lookup or a count and judge the exact result.
expect {
	source = "(test \"announcements\" (steps (expect-announcement 1 \"Détail\\nprêt\" :politeness assertive) (expect-announcements 1)))"
	match Spec.parse(source) {
		Ok(spec) => {
			run = Spec.read_run("@1 obs\n|assertive \"Détail\\nprêt\"\n@2 obs\n|count 1\n@done\n")
			spec.steps.map(|step| step.op) == [ExpectAnnouncement(1, "Détail\nprêt", Assertive), ExpectAnnouncements(1)]
				and Spec.lower(spec).contains("1\tannouncements\t1\n2\tannouncements\n")
				and Spec.judge(spec, run, Judged).problems.is_empty()
		}
		Err(_) => Bool.False
	}
}

## Announcement numbers start at one, counts start at zero, and the priority vocabulary is closed.
expect [
	"(expect-announcement 0 \"Hi\")",
	"(expect-announcement 1 \"Hi\" :politeness quiet)",
	"(expect-announcement 1 \"Hi\" :politeness \"polite\")",
	"(expect-announcements -1)",
].all(|step| Spec.parse("(test \"invalid\" (steps ${step}))").is_err())

## Named, indexed and sole numeric controls lower with their numeric actions.
expect match Spec.parse("(test \"numbers\" (steps (increment (stepper \"Hours\")) (decrement (level 2)) (slide (level) -4)))") {
	Ok(spec) => Spec.lower(spec) == "roc-spec 1\n0\ttime\t0\n1\tincrement\t1\tstepper\tHours\n2\tdecrement\t1\tlevel#\t2\n3\tslide\t1\tlevel\t\t-4\n"
	Err(_) => Bool.False
}

## Picker forms lower to locale-independent dates and whole-second times.
expect {
	source = "(test \"pickers\" (steps (set-date (date-picker \"Due\") (date 2028 2 29)) (expect-date (date-picker 2) (date -5 3 1)) (set-time (time-picker) (time 9 15)) (expect-time (time-picker) (time 23 59 58))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tset-date\t1\tdate-picker\tDue\t2028-02-29\n2\tobserve-date\t1\tdate-picker#\t2\t-0005-03-01\n3\tset-time\t1\ttime-picker\t\t09:15:00\n4\tobserve-time\t1\ttime-picker\t\t23:59:58\n")
}

expect [
	"(set-date (date-picker) (date 2028 13 1))",
	"(expect-date (date-picker) (date 2028 2 32))",
	"(set-time (time-picker) (time 24 0))",
	"(set-time (time-picker) (time 3 -1))",
	"(expect-time (time-picker) (time 9 15 60))",
	"(set-time (date-picker) (time 9 15))",
].all(|step| Spec.parse("(test \"bad picker\" (steps ${step}))").is_err())

## Menu actions lower a path of quoted titles. Incomplete paths and bare names fail.
expect {
	script = "(test \"menu\" (steps (menu \"File\" \"Open Recent\" \"Note\")))"
	Spec.parse(script).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tmenu\tFile\tOpen Recent\tNote\n")
		and Spec.parse("(test \"menu\" (steps (menu \"File\")))").is_err()
		and Spec.parse("(test \"menu\" (steps (menu \"File\" \"Open Recent\" Note)))").is_err()
}

## Native close and quit lower directly, and only a final expectation can accept clean exit.
expect {
	source = "(test \"close\" (steps (close-window) (quit) (expect-exit)))"
	parsed = Spec.parse(source)?
	Spec.lower(parsed) == "roc-spec 1\n0\ttime\t0\n1\tclose-window\n2\tquit\n3\texpect-exit\n"
		and Spec.parse("(test \"close\" (steps (expect-exit) (quit)))").is_err()
		and Spec.parse("(test \"close\" (steps (close-window extra)))").is_err()
}

## Early exit and even ordinary completion cannot satisfy an exit expectation.
expect {
	terminal = Spec.parse("(test \"quit\" (steps (quit) (expect-exit)))")?
	ordinary = Spec.parse("(test \"quit\" (steps (quit)))")?
	clean = Spec.read_run("@2 obs\n|clean-exit\n@done\n")
	Spec.judge(terminal, clean, Judged).problems.is_empty()
		and !Spec.judge(terminal, Spec.read_run("@done\n"), Judged).problems.is_empty()
		and !Spec.judge(ordinary, Spec.read_run(""), Judged).problems.is_empty()
}

token_observation : [Tokens, Completions] -> Str
token_observation = |kind| match kind {
	Tokens => "tokens"
	Completions => "completions"
}

## Token steps keep their field locators and order, and empty observations are valid.
expect {
	source = "(test \"tags\" (steps (add-token (token-field) \"a b\") (move-token (token-field 1) \"a b\" 0) (remove-token (token-field \"Tags\") \"a b\") (expect-tokens (token-field)) (expect-completions (token-field) \"ab\" \"abc\")))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tadd-token\t1\ttoken-field\t\ta b\n2\tmove-token\t1\ttoken-field#\t1\ta b\t0\n3\tremove-token\t1\ttoken-field\tTags\ta b\n4\ttokens\t1\ttoken-field\t\n5\tcompletions\t1\ttoken-field\t\n")
}

## A negative index and unquoted token expectations fail before the driver runs.
expect Spec.parse("(test \"tags\" (steps (move-token (token-field) \"a\" -1)))").is_err()
	and Spec.parse("(test \"tags\" (steps (expect-tokens (token-field) a)))").is_err()

## A native observation preserves token order and handles escaped text.
expect {
	source = "(test \"tags\" (steps (expect-tokens (token-field) \"A\\tB\" \"C\") (expect-completions (token-field))))"
	run = |items| Spec.read_run("@1 obs\n|tokens\n${items}@2 obs\n|completions\n@done\n")
	match Spec.parse(source) {
		Ok(spec) => Spec.judge(spec, run("|item A\\tB\n|item C\n"), Judged).problems.is_empty()
			and Spec.judge(spec, run("|item C\n|item A\\tB\n"), Judged).problems.len() == 1
		Err(_) => Bool.False
	}
}

## Window moves use signed screen coordinates and preserve both extremes.
expect Spec.parse("(test \"move\" (steps (move-window -15 0) (move-window 2147483647 -2147483648)))").map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tmove-window\t-15\t0\n2\tmove-window\t2147483647\t-2147483648\n")

## Both coordinates must be integers within the startup position's range.
expect ["", "5", "a 1", "1.5 4", "0 0 1", "-2147483649 0", "0 2147483648"].all(|args| Spec.parse("(test \"move\" (steps (move-window ${args})))").is_err())

## A command and a pull-down both use the toolbar item's title.
expect {
	source = "(test \"tools\" (steps (click (toolbar-item \"New Note\")) (toolbar-menu (toolbar-item \"Sort\") \"By City\") (expect-visible (toolbar-item \"Sort\"))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tclick\t1\ttoolbar-item\tNew Note\n2\ttoolbar-menu\t1\ttoolbar-item\tSort\tBy City\n3\tfind\t1\ttoolbar-item\tSort\n")
}

## A toolbar has one search field, so its locator takes no title or index.
expect {
	source = "(test \"find\" (steps (fill (toolbar-search) \"ada\") (clear (toolbar-search))))"
	Spec.parse(source).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tfill\t1\ttoolbar-search\t\tada\n2\tclear\t1\ttoolbar-search\t\n")
		and Spec.parse("(test \"find\" (steps (clear (toolbar-search \"Search\"))))").is_err()
}

## A toolbar locator and a menu choice both require quoted titles.
expect Spec.parse("(test \"tools\" (steps (click (toolbar-item))))").is_err()
	and Spec.parse("(test \"tools\" (steps (click (toolbar-item 1))))").is_err()
	and Spec.parse("(test \"tools\" (steps (toolbar-menu (toolbar-item \"Sort\") city)))").is_err()
	and Spec.parse("(test \"tools\" (steps (toolbar-menu (toolbar-item \"Sort\"))))").is_err()

## Element menu actions carry the scoped locator and each title in order.
expect {
	source = "(test \"element menus\" (steps (context-menu (list-row 1) \"Rename\") (context-menu (within (list \"Contacts\") (list-row \"Ada\")) \"More\" \"Move\\tHere\") (menu-button (menu-button \"Sort\") \"Order\" \"By Year\") (menu-button (menu-button \"Sort\")) (menu-item \"Order\" \"By Year\")))"
	Spec.parse(source).map_ok(|parsed| Spec.portable(parsed).map_ok(Spec.lower)) == Ok(Ok("roc-spec 1\n0\ttime\t0\n1\tcontext-menu\t1\tlist-row#\t1\tRename\n2\tcontext-menu\t2\tlist\tContacts\tlist-row\tAda\tMore\tMove\\tHere\n3\tmenu-button\t1\tmenu-button\tSort\tOrder\tBy Year\n4\tmenu-button\t1\tmenu-button\tSort\n5\tmenu-item\tOrder\tBy Year\n"))
}

## Both element menu actions require a locator, and every title is quoted.
expect [
	"(context-menu)",
	"(menu-item)",
	"(menu-item Order)",
	"(context-menu (list-row 1) \"More\" Rename)",
	"(context-menu (list-row 1) \"\")",
	"(context-menu (list-row) \"Rename\")",
	"(menu-button \"Sort\" \"By Year\")",
	"(menu-button (menu-button \"Sort\") \"More\" (item \"By Year\"))",
	"(menu-button (menu-button \"Sort\") \"\" \"By Year\")",
	"(menu-button (menu-button 1) \"By Year\")",
].all(|bad| Spec.parse("(test \"element menus\" (steps ${bad}))").is_err())

## Limits and expected jobs reach the host only for a recording.
expect {
	source = "(test \"x\" (setup (worker-pool 2) (sizes \"n\" 1 4 16)) (limits (event 04 :whole-turn 25 :main-thread 30 :fix \"plans/a/01-b.md\") (growth 2 :allocations 1.2 :fix \"o/r#12\")) (expect-jobs :timeout 1 :cancelled 8) (steps (wait 1) (expect-growth constant)))"
	lines = "0\tlimit\tevent 4\twhole-turn\t25.0\tplans/a/01-b.md\n0\tlimit\tevent 4\tmain-thread\t30.0\tplans/a/01-b.md\n0\tlimit\tgrowth 2\tallocations\t1.2\to/r#12\n0\texpect-jobs\ttimeout\t1\n0\texpect-jobs\tcancelled\t8\n"
	match Spec.parse(source) {
		Ok(parsed) => {
			sent = |size| Spec.lower_observed(Spec.at_size(parsed, size), { digest: "", out: "", failure_shot: NoFailureShot, metrics: Bool.False, file: "x.scm" })
			sent(16).contains(lines) and !sent(4).contains("limit") and !Spec.lower(parsed).contains("limit")
		}
		Err(_) => Bool.False
	}
}
expect ["o/r#1", "a.md", "BUGS.md#a-heading"].all(names_fix) and !["", "why", "#1", "o/r", "o/r#", "o/r#x", "/r#1", "o/#1", ".md", "a.md#", "a/b/c#1", "because a.md"].any(names_fix)
expect [
	"(limits)",
	"(limits (event 7 :whole-turn 40))",
	"(limits (event 7 :fix \"a.md\"))",
	"(limits (event 7 :whole-turn 40 :fix \"because\"))",
	"(limits (event 7 :whole-turn 40 :fix a.md))",
	"(limits (event 7 :whole-turn 10 :fix \"a.md\"))",
	"(limits (event 7 :whole-turn -40 :fix \"a.md\"))",
	"(limits (event 7 :whole-turn 1.2.3 :fix \"a.md\"))",
	"(limits (event 7 :input-wait 40 :fix \"a.md\"))",
	"(limits (event :whole-turn 40 :fix \"a.md\"))",
	"(limits (event :input-wait 40 :fix \"a.md\"))",
	"(limits (event 7 :whole-turn 40 :whole-turn 50 :fix \"a.md\"))",
	"(limits (event 7 :whole-turn 40 :fix \"a.md\" :fix \"b.md\"))",
	"(limits (event 7 :whole-turn 40 :fix \"a.md\") (event 07 :whole-turn 50 :fix \"a.md\"))",
	"(limits (event 7 :whole-turn 40 :fix \"a.md\")) (limits (event 8 :whole-turn 40 :fix \"a.md\"))",
	"(limits (event 0 :whole-turn 40 :fix \"a.md\"))",
	"(limits (evnt 7 :whole-turn 40 :fix \"a.md\"))",
	"(limits (growth 2 :allocations 1.2 :fix \"a.md\"))",
	"(expect-jobs)",
	"(expect-jobs :timeout 0)",
	"(expect-jobs :ok 1)",
	"(expect-jobs :timeout 1 :timeout 2)",
	"(expect-jobs timeout 1)",
].keep_if(|section| Spec.parse("(test \"x\" ${section} (steps (wait 1)))").is_ok()) == []
expect {
	growth = |fields| Spec.parse("(test \"x\" (setup (sizes \"n\" 1 4 16)) (limits (growth 2 ${fields} :fix \"a.md\")) (steps (wait 1) (expect-growth constant)))").is_ok()
	growth(":allocations 1.2") and growth(":view-create 0.5") and ![":allocations 0", ":alocations 1.2", ": 1.2", ":whole-turn 20"].any(growth)
}
expect Spec.parse("(test \"x\" (steps (wait 1)) (expect-jobs :timeout 1))").is_err() and Spec.parse("(demo \"x\" (expect-jobs :timeout 1) (steps (wait 1)))").is_err()

## A comment that once set a limit is an error at its own place.
expect {
	old = |text| Spec.parse(text).map_err(|{ pos, .. }| (pos.line, pos.column))
	[";", ";;", "; ;;\t", ";;;   "].all(|mark| old("; why\n(test \"x\" ${mark} capture : timeout 1\n (steps (wait 1)))") == Err((2, 11)))
		and old("(test \"x; capture: y\" (steps (wait 1))) ; captured: well").is_ok()
}

## Each size reaches the app through local storage, and growth steps are
## recorded like the other work expectations.
expect {
	source = "(test \"rows\" (setup (sizes \"n\" 10 40 160)) (steps (click (button \"+\")) (expect-growth constant)))"
	Spec.parse(source).map_ok(
		|parsed| Spec.lower_observed(Spec.at_size(parsed, 40), { digest: "", out: "", failure_shot: NoFailureShot, metrics: Bool.False, file: "rows@40.scm" }),
	) == Ok("roc-spec 1\n0\ttime\t0\n0\tlocal-storage\tn\t40\n0\tspec-source\trows@40.scm\trows\n1\tclick\t1\tbutton\t+\n2\tmetrics\t1\t51\t(click (button \"+\"))\t(expect-growth constant)\n")
}

## A count that depends on chance has a limit at every size, or for each of the size,
## which the recording keeps with the growth step's number.
expect {
	spec = |steps| Spec.parse("(test \"x\" (setup (sizes \"n\" 2 4 8)) (steps (wait 1) ${steps}))")
	sent = spec("(expect-growth constant (constraint-pass <= 300)) (expect-growth linear (main-wake <= 2 :times size))").map_ok(
		|parsed| Spec.lower_observed(Spec.at_size(parsed, 8), { digest: "", out: "", failure_shot: NoFailureShot, metrics: Bool.False, file: "x@8.scm" }),
	) ?? ""
	both = |number| Spec.parse("(test \"x\" (setup (sizes \"n\" 2 4 8)) (limits (growth ${number} :main-wake 1.3 :fix \"a.md\")) (steps (wait 1) (expect-growth linear (main-wake <= 2 :times size)) (expect-growth linear)))")
	bad = ["(main-wake <= 2)", "(main-wake = 2 :times size)", "(main-wake <= 0 :times size)", "(main-wake <= 2 :times 4)", "(unknown <= 2 :times size)", "(attr-apply <= 2 :times size)", "(constraint-pass <= 2 :times size)", "main-wake", "(main-wake <= 2 :times size) (main-wake <= 3 :times size)"]
	sent.contains("0\tmost-for-each\tgrowth 1\tconstraint-pass\t300\n")
		and sent.contains("0\tmost-for-each\tgrowth 2\tmain-wake\t2\n")
		and bad.all(|clause| spec("(expect-growth linear ${clause})").is_err())
		and ["(main-wake <= 2 :times size)", "(main-wake <= 0)", "(main-wake = 2)", "(attr-apply <= 2)"].all(|clause| spec("(expect-growth constant ${clause})").is_err())
		and both("1").is_err()
		and both("2").is_ok()
}

## `:times size` gives a file for each of the run's size.
expect {
	sized = |given, step| Spec.parse("(test \"x\" (setup ${given}) (steps ${step} (expect-growth linear)))")
	steps = |step| sized("(sizes \"n\" 2 4 8)", step).map_ok(|parsed| Spec.lower(Spec.at_size(parsed, 4)))
	steps("(files \"a\" \"b\" :times size)") == steps("(files \"a\" \"b\" :times 4)")
		and steps("(drop \"a\" :times size)") == steps("(drop \"a\" :times 4)")
		and steps("(folder \"a\" :times size)") == steps("(folder \"a\" :times 4)")
		and steps("(folder \"a\" :odd)").map_ok(|sent| sent.contains("\tfolder\ta\todd\n")) == Ok(Bool.True)
		and sized("(sizes \"n\" 100 1000 20000)", "(drop \"a\" :times size)").is_err()
		and sized("(sizes \"n\" 100 1000 20000)", "(folder \"a\" :times size)").is_ok()
		and Spec.parse("(test \"x\" (steps (drop \"a\" :times size)))").is_err()
}

expect ["\"n\" 10 40", "\"n\" 10 19 40", "\"n\" 0 10 40", "10 20 40"].all(
	|given| Spec.parse("(test \"x\" (setup (sizes ${given})) (steps (reload)))").is_err(),
)

## Steps that follow at once keep their own numbers.
expect {
	source = |steps| "(test \"keys\" (steps ${steps} (expect-exit)))"
	Spec.parse(source("(at-once (press \"ArrowDown\") (select-all))")).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tat-once\t2\n2\tpress\tArrowDown\t\n3\tselect-all\n4\texpect-exit\n")
		and ["(at-once (select-all))", "(at-once)", "(at-once (select-all) (wait 1))", "(at-once 2)"].all(|steps| Spec.parse(source(steps)).is_err())
}

## So does the step during which the mouse is held.
expect {
	source = |steps| "(test \"mouse\" (steps ${steps} (expect-exit)))"
	Spec.parse(source("(select (list-row \"Fir\") :while (tick-interval 1000))")).map_ok(Spec.lower) == Ok("roc-spec 1\n0\ttime\t0\n1\tselect\t1\tlist-row\tFir\twhile\n2\ttick-interval\t1000\n3\texpect-exit\n")
		and ["(select (list-row 1) :while)", "(select (list-row 1) :while (press \"Enter\"))", "(select (list-row 1) :while (await-work) (await-work))", "(select (list-row 1) :while 1)"].all(|steps| Spec.parse(source(steps)).is_err())
}

## What macOS opens goes to the host in order, before the first turn or in a step.
expect Spec.parse("(test \"opened\" (setup (open-url \"Notes:1\") (open-files \"a b.txt\" \"c.txt\")) (steps (open-files \"d.txt\" :times 2) (open-url \"notes://task/2\")))")
	.map_ok(|parsed| (Spec.lower(parsed), Spec.asked(parsed).len())) == Ok(
	("roc-spec 1\n0\ttime\t0\n0\topen-url\tNotes:1\n0\topen-files\ta b.txt\tc.txt\n1\topen-files\td.txt\td.txt\n2\topen-url\tnotes://task/2\n", 4),
)

expect Spec.scheme("Notes:1:2") == Ok("notes") and Spec.scheme(":1") == Err(NoScheme) and Spec.scheme("notes") == Err(NoScheme)

expect ["(open-url)", "(open-url \"notes\")", "(open-url 1)", "(open-files)", "(open-files :times 2)"].all(
	|form| Spec.parse("(test \"opened\" (steps ${form}))").is_err() and Spec.parse("(test \"opened\" (setup ${form}) (steps (reload)))").is_err(),
)

expect Spec.with_info("roc-spec 1\n0\ttime\t0\n", "{}") == "roc-spec 1\n0\tinfo-plist\t{}\n0\ttime\t0\n"
