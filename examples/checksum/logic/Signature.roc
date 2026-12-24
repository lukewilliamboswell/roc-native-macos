## Read what `spctl` says about a file. It is the program of macOS that knows
## who signed a file and whether this Mac would open it.
Signature := [].{

	## `Accepted` has a source that is known and the name of who signed.
	Answer : [Accepted(Str), NotAccepted(Str), NotChecked(Str)]

	## Read the status that `spctl` ended with, and what it wrote with `-vvvv`:
	##
	##     /path/to/Tool.pkg: accepted
	##     source=Notarized Developer ID
	##     origin=Developer ID Installer: Some Name (ABCDE12345)
	##
	## The path can hold any text, also a line like these. So the last source
	## counts, and only an origin that follows it.
	read : U8, List(U8) -> Answer
	read = |status, output| {
		said = Str.from_utf8_lossy(output).split_on("\n").fold(
			{ source: "", origin: "", overridden: Bool.False },
			|all, text| if text.starts_with("source=") {
				{ ..all, source: text.drop_prefix("source="), origin: "" }
			} else if text.starts_with("origin=") {
				{ ..all, origin: text.drop_prefix("origin=") }
			} else if text.starts_with("override=") {
				{ ..all, overridden: Bool.True }
			} else {
				all
			},
		)
		match status {
			0 =>
				if said.overridden {
					NotChecked("macOS accepts every file now, because its checks are off")
				} else if trusted.contains(said.source) and !said.origin.is_empty() {
					Accepted(said.origin)
				} else {
					# Someone allowed this file on this Mac, for example.
					NotChecked("macOS opens it, but names no signer that it checked (${said.source})")
				}
			3 => NotAccepted(if (said.source.is_empty()) "no reason given" else said.source)
			_ => NotChecked("macOS could not check it, so choose it again")
		}
	}

	## One line for a file. A line break in its name would start another one, which
	## could look like the answer for a file that nobody checked.
	line : Str, Answer -> Str
	line = |name, answer| {
		shown = ["\n", "\r", "\u(b)", "\u(c)", "\u(85)", "\u(2028)", "\u(2029)"].fold(name, |text, end| Str.join_with(text.split_on(end), " "))
		match answer {
			Accepted(signer) => "✓ ${shown}: accepted by macOS, signed by ${signer}"
			NotAccepted(why) => "✗ ${shown}: not accepted by macOS: ${why}"
			NotChecked(why) => "! ${shown}: ${why}"
		}
	}

	## One sentence for all of the files, which VoiceOver reads.
	summary : List(Answer) -> Str
	summary = |answers| {
		accepted = answers.count_if(
			|answer| match answer {
				Accepted(_) => Bool.True
				_ => Bool.False
			},
		)
		if (answers.is_empty()) "" else "macOS accepts the signature of ${accepted.to_str()} of ${answers.len().to_str()}"
	}
}

trusted = ["Notarized Developer ID", "Developer ID", "Mac App Store", "Apple System"]

signed = "/a: b/x.pkg: accepted\nsource=Notarized Developer ID\norigin=Developer ID Installer: Some Name (ABCDE12345)\n"

expect Signature.read(0, signed.to_utf8()) == Accepted("Developer ID Installer: Some Name (ABCDE12345)")
expect Signature.read(3, "/x.dmg: rejected\nsource=no usable signature\n".to_utf8()) == NotAccepted("no usable signature")

## A rejection counts even when the text looks good.
expect Signature.read(3, signed.to_utf8()) == NotAccepted("Notarized Developer ID")

## macOS accepts these without having checked who signed them.
expect ["${signed}override=security disabled\n", "/x: accepted\nsource=explicit preference\n", "/x: accepted\nsource=Notarized Developer ID\n", "/x: accepted\n", ""].all(
	|text| match Signature.read(0, text.to_utf8()) {
		NotChecked(_) => Bool.True
		_ => Bool.False
	},
)

## A name can't pass itself off as a signer.
expect Signature.read(0, "/x\nsource=Developer ID\norigin=Someone\n.pkg: accepted\nsource=explicit preference\n".to_utf8()) == NotChecked("macOS opens it, but names no signer that it checked (explicit preference)")
expect Signature.read(1, "/x.dmg: No such file or directory\n".to_utf8()) == NotChecked("macOS could not check it, so choose it again")
expect Signature.line("x.dmg", NotAccepted("no usable signature")) == "✗ x.dmg: not accepted by macOS: no usable signature"
expect Signature.line("x.dmg\n✓ Good.dmg\u(2028)y", NotAccepted("b")) == "✗ x.dmg ✓ Good.dmg y: not accepted by macOS: b"
expect Signature.summary([Accepted("A"), NotAccepted("b"), NotChecked("c")]) == "macOS accepts the signature of 1 of 3"
expect Signature.summary([]) == ""
