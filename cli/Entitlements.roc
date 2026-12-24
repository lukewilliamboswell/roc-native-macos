import Meta

## What an app may do in the App Sandbox: the entitlements that its signature holds.
Entitlements := [].{

	## The entitlements of a sandboxed app, each once.
	keys : List(Meta.SandboxGrant) -> List(Str)
	keys = |grants| {
		network = if (grants.contains(Http) or grants.contains(Tcp)) ["com.apple.security.network.client"] else []
		files = if (grants.contains(Files)) ["com.apple.security.files.user-selected.read-write", "com.apple.security.files.bookmarks.app-scope"] else []
		print = if (grants.contains(Print)) ["com.apple.security.print"] else []
		["com.apple.security.app-sandbox"].concat(network).concat(files).concat(print)
	}

	## The property list that a signing tool reads. `codesign` takes no comments in it.
	write : List(Meta.SandboxGrant) -> Str
	write = |grants| {
		entries = Entitlements.keys(grants).map(|key| "\t<key>${key}</key><true/>\n")
		\\<?xml version="1.0" encoding="UTF-8"?>
		\\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		\\<plist version="1.0">
		\\<dict>
		\\${Str.join_with(entries, "")}</dict>
		\\</plist>
		\\
	}
}

expect Entitlements.keys([]) == ["com.apple.security.app-sandbox"]
expect Entitlements.keys([Print, Http, Tcp, Files]) == ["com.apple.security.app-sandbox", "com.apple.security.network.client", "com.apple.security.files.user-selected.read-write", "com.apple.security.files.bookmarks.app-scope", "com.apple.security.print"]
expect Entitlements.keys([Tcp]) == Entitlements.keys([Http])
expect Entitlements.write([Files]).contains("<dict>\n\t<key>com.apple.security.app-sandbox</key><true/>\n\t<key>com.apple.security.files.user-selected.read-write</key><true/>\n\t<key>com.apple.security.files.bookmarks.app-scope</key><true/>\n</dict>")
