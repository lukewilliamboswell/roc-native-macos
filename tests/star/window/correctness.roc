app [target] {
	pf: "../../../build/star/platform/test.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import pf.Engine
import pf.Ui
import pf.UiWords
import star.Fuzz
import star.Star

target = Star.suite([
	Fuzz.target_with({
		name: "alert-buttons",
		generator: Fuzz.list(Fuzz.u8, 6),
		test: |bytes| if (buttons_ok(bytes)) Fuzz.keep else crash "Alert buttons did not enforce the button and cancel limits",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || [] }),
			Fuzz.example({ name: "all-roles", revision: "1", make: || [0, 1, 2] }),
			Fuzz.example({ name: "two-cancels", revision: "1", make: || [1, 1] }),
			Fuzz.example({ name: "four", revision: "1", make: || [0, 0, 0, 0] }),
		],
	}),
	Fuzz.target_with({
		name: "alert-words",
		generator: Fuzz.str,
		test: |word| if (words_ok(word)) Fuzz.keep else crash "An alert style or button role changed in transit",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "cancel", revision: "1", make: || "cancel" }),
			Fuzz.example({ name: "warning", revision: "1", make: || "warning" }),
			Fuzz.example({ name: "unknown", revision: "1", make: || "Warning" }),
		],
	}),
	Fuzz.target_with({
		name: "dock-progress",
		generator: { kind: Fuzz.u8, completed: Fuzz.u64, total: Fuzz.u64 }.Fuzz,
		test: |input| if (dock_progress_ok(input)) Fuzz.keep else crash "Dock progress did not round-trip with the required range",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "idle", revision: "1", make: || { kind: 0, completed: 0, total: 0 } }),
			Fuzz.example({ name: "indeterminate", revision: "1", make: || { kind: 1, completed: 0, total: 0 } }),
			Fuzz.example({ name: "zero-total", revision: "1", make: || { kind: 2, completed: 50, total: 0 } }),
			Fuzz.example({ name: "past-total", revision: "1", make: || { kind: 2, completed: 18446744073709551615, total: 1 } }),
			Fuzz.example({ name: "full-width", revision: "1", make: || { kind: 2, completed: 18446744073709551614, total: 18446744073709551615 } }),
		],
	}),
	Fuzz.target_with({
		name: "dock-badge",
		generator: Fuzz.str,
		test: |text| if (dock_badge_ok(text)) Fuzz.keep else crash "The Dock badge changed its label or collided with an absent badge",
		show: Str.inspect,
		examples: [
			Fuzz.example({ name: "empty", revision: "1", make: || "" }),
			Fuzz.example({ name: "none", revision: "1", make: || "none" }),
			Fuzz.example({ name: "prefix", revision: "1", make: || "text:none" }),
			Fuzz.example({ name: "newlines", revision: "1", make: || "\na\r\n" }),
			Fuzz.example({ name: "nul", revision: "1", make: || "a\u(0000)b" }),
			Fuzz.example({ name: "long", revision: "1", make: || Str.repeat("🍵", 1024) }),
		],
	}),
])

buttons_ok : List(U8) -> Bool
buttons_ok = |bytes| {
	buttons : List(Ui.AlertButton(Engine.Root))
	buttons = bytes.map(
		|byte| {
			role = match byte % 3 {
				0 => Normal
				1 => Cancel
				_ => Destructive
			}
			Ui.AlertButton.{ title: byte.to_str(), role, on_press: Engine.handle(|_| []) }
		},
	)
	cancels = bytes.keep_if(|byte| byte % 3 == 1).len()
	n = bytes.len()
	match Ui.validate_alert_buttons(buttons) {
		Ok(valid) => n >= 1 and n <= 3 and cancels <= 1 and valid.len() == n
		Err(EmptyButtons) => n == 0
		Err(TooManyButtons(actual)) => actual == n and n > 3
		Err(MultipleCancelButtons) => n <= 3 and cancels > 1
	}
}

words_ok : Str -> Bool
words_ok = |word| {
	style = match word {
		"informational" => Ok(Informational)
		"warning" => Ok(Warning)
		"critical" => Ok(Critical)
		_ => Err(UnknownAlertStyle(word))
	}
	role = match word {
		"normal" => Ok(Normal)
		"cancel" => Ok(Cancel)
		"destructive" => Ok(Destructive)
		_ => Err(UnknownAlertRole(word))
	}
	UiWords.alert_style(word) == style and UiWords.alert_role(word) == role
		and [Informational, Warning, Critical].all(|s| UiWords.alert_style(UiWords.alert_style_word(s)) == Ok(s))
		and [Normal, Cancel, Destructive].all(|r| UiWords.alert_role(UiWords.alert_role_word(r)) == Ok(r))
}

## Every valid value is distinct from the busy and idle states after encoding.
dock_progress_ok : { kind : U8, completed : U64, total : U64 } -> Bool
dock_progress_ok = |{ kind, completed, total }| {
	input = match kind % 3 {
		0 => Idle
		1 => Indeterminate
		_ => Determinate({ completed, total })
	}
	expected = match input {
		Idle => Idle
		Indeterminate => Indeterminate
		Determinate(_) => {
			if total == 0 {
				Determinate({ completed: 0, total: 1 })
			} else {
				Determinate({ completed: if (completed > total) total else completed, total })
			}
		}
	}
	UiWords.parse_dock_progress_word(UiWords.dock_progress_word(input)) == Ok(expected)
}

## Check whether the cleaned badge is empty using its bytes.
dock_badge_ok : Str -> Bool
dock_badge_ok = |text| {
	bytes = text.to_utf8().drop_if(|byte| byte == 0)
	UiWords.dock_badge_word(NoBadge) == Absent and match UiWords.dock_badge_word(Badge(text)) {
		Absent => bytes.is_empty()
		Word(word) => !bytes.is_empty() and word.to_utf8() == "text:".to_utf8().concat(bytes)
	}
}
