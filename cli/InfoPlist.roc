import Icon
import Meta

## Write the metadata and launch policy of a macOS app bundle.
InfoPlist := [].{
	DevelopmentVariables : [AllowDevVariables, IgnoreDevVariables]

	Options : { meta : Meta.Resolved, executable : Str, icon : Bool, dev_vars : DevelopmentVariables }

	## The app's `Info.plist`, for the program `executable`. With an icon,
	## `CFBundleIconFile` names it; a copyright and a category are written
	## only when given. `LSMinimumSystemVersion` is by default the `minos`
	## Roc's linker writes.
	write : Options -> Str
	write = |{ meta, executable, icon, dev_vars }| {
		optional = [
			("NSHumanReadableCopyright", meta.copyright),
			("LSApplicationCategoryType", meta.category),
			("CFBundleIconFile", if (icon) Icon.bundled.drop_suffix(".icns") else ""),
		]
		extra = optional.keep_if(|(_, value)| !value.is_empty()).map(|(key, value)| "\t<key>${key}</key><string>${InfoPlist.escape(value)}</string>\n")
		development = match dev_vars {
			AllowDevVariables => "\t<key>RocDevelopmentVariables</key><true/>\n"
			IgnoreDevVariables => ""
		}
		schemes = url_types(meta.id, meta.url_schemes)
		documents = document_types(meta.document_types)
		\\<?xml version="1.0" encoding="UTF-8"?>
		\\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		\\<plist version="1.0">
		\\<dict>
		\\	<key>CFBundleIdentifier</key><string>${meta.id}</string>
		\\	<key>CFBundleName</key><string>${InfoPlist.escape(meta.name)}</string>
		\\	<key>CFBundleDisplayName</key><string>${InfoPlist.escape(meta.name)}</string>
		\\	<key>CFBundleExecutable</key><string>${executable}</string>
		\\	<key>CFBundlePackageType</key><string>APPL</string>
		\\	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
		\\	<key>CFBundleShortVersionString</key><string>${meta.version}</string>
		\\	<key>CFBundleVersion</key><string>${meta.build}</string>
		\\	<key>NSPrincipalClass</key><string>NSApplication</string>
		\\	<key>NSHighResolutionCapable</key><true/>
		\\	<key>LSMinimumSystemVersion</key><string>${meta.minimum_macos}</string>
		\\${development}${Str.join_with(extra, "")}${schemes}${documents}</dict>
		\\</plist>
		\\
	}

	## Text as XML character data.
	escape : Str -> Str
	escape = |text| text.replace_each("&", "&amp;").replace_each("<", "&lt;").replace_each(">", "&gt;")
}

url_types : Str, List(Meta.Scheme) -> Str
url_types = |id, schemes| {
	if schemes.is_empty() {
		return ""
	}
	items = schemes.map(|scheme| "\t\t\t\t<string>${InfoPlist.escape(Meta.Scheme.to_str(scheme))}</string>\n")
	\\	<key>CFBundleURLTypes</key>
	\\	<array>
	\\		<dict>
	\\			<key>CFBundleURLName</key><string>${InfoPlist.escape(id)}</string>
	\\			<key>CFBundleTypeRole</key><string>Viewer</string>
	\\			<key>CFBundleURLSchemes</key>
	\\			<array>
	\\${Str.join_with(items, "")}			</array>
	\\		</dict>
	\\	</array>
	\\
}

document_types : List(Meta.DocumentType) -> Str
document_types = |types|
	if types.is_empty() {
		""
	} else {
		"\t<key>CFBundleDocumentTypes</key>\n\t<array>\n${Str.join_with(types.join_map(document_entries), "")}\t</array>\n"
	}

## macOS reads the endings only in an entry that names no type, so they get one of
## their own.
document_entries : Meta.DocumentType -> List(Str)
document_entries = |doc| [
	("LSItemContentTypes", doc.types.map(Meta.Uti.to_str)),
	("CFBundleTypeExtensions", doc.extensions.map(Meta.Extension.to_str)),
].drop_if(|(_, kinds)| kinds.is_empty()).map(|(key, kinds)| document_type(doc, key, kinds))

document_type : Meta.DocumentType, Str, List(Str) -> Str
document_type = |doc, key, kinds| {
	role = match doc.role {
		Viewer => "Viewer"
		Editor => "Editor"
	}
	rank = match doc.rank {
		Owner => "Owner"
		Default => "Default"
		Alternate => "Alternate"
	}
	items = kinds.map(|kind| "\t\t\t\t<string>${InfoPlist.escape(kind)}</string>\n")
	\\		<dict>
	\\			<key>CFBundleTypeName</key><string>${InfoPlist.escape(doc.name)}</string>
	\\			<key>CFBundleTypeRole</key><string>${role}</string>
	\\			<key>${key}</key>
	\\			<array>
	\\${Str.join_with(items, "")}			</array>
	\\			<key>LSHandlerRank</key><string>${rank}</string>
	\\		</dict>
	\\
}
