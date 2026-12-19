import cli.Env
import cli.Path
import Bundle
import Command

## The GitHub Actions workflow `init` writes, `.github/workflows/release.yml`:
## on a pushed tag `v1.2.0` it runs the app's tests on a Mac (its `expect`s,
## its specs and, when it has `tests/star/correctness.roc`, its correctness suite's
## examples), then checks and packages the app on Linux, signs and notarizes
## when the repository has the secrets, and attaches the zip to the tag's release.
##
## Every job installs the pinned tool and runs its commands (`test --profile speed`,
## `star --check`, `test --check --skip-expects`, `ci package`, `ci release`; `Ci` decides what each
## does), so the workflow holds no script. It works with no secrets at all, packaging the
## app sealed ad hoc, so `init` writes it for every app. Every action is
## pinned by its full commit SHA, the jobs that see secrets have a read-only
## token, the one job that writes holds no secret, and secrets and inputs
## reach the tool only through the environment.
Workflow := [].{

	## Where `init` writes it.
	path : Str
	path = ".github/workflows/release.yml"

	## Install the compiler this release was tested with. A development
	## bundle has no tested version and leaves the action input empty.
	nightly : Str -> Str
	nightly = |roc_version| if (roc_version == "development") "" else roc_version

	## A content-addressed bundle cannot contain its own hash. Roc 0.1.0
	## records that hash in install.manifest beside the executable's bin/.
	## Read it locally so init also works offline or under a different alias.
	text! : () => Try(Str, [ToolInstallManifestMissing])
	text! = || {
		url = release_url!(Bundle.version)?
		Ok(Workflow.for_release(Bundle.version, Bundle.roc_version, url))
	}

	installed_hash : Str -> Try(Str, [ToolInstallManifestMissing])
	installed_hash = |manifest|
		match manifest.split_on("\n") {
			["roc-install-manifest 2", "kind executable", _, hash_line, _, ""] =>
				match hash_line.drop_prefix("hash ").split_on(":") {
					[length, hash] if hash_line.starts_with("hash ") and length == hash.count_utf8_bytes().to_str() and hash.count_utf8_bytes() >= 32 and hash.count_utf8_bytes() <= 44 and List.all(hash.to_utf8(), |byte| "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".to_utf8().contains(byte)) => Ok(hash)
					_ => Err(ToolInstallManifestMissing)
				}
			_ => Err(ToolInstallManifestMissing)
		}

	for_release : Str, Str, Str -> Str
	for_release = |version, roc_version, tool_url| {
		tag = Workflow.nightly(roc_version)
		checkout = setup(if (tag.is_empty()) "''" else tag, tool_url)
		\\# Written by `${Command.tool_name} init` (roc-native-macos ${version}).
		\\#
		\\# Packages the app for people to download. Push a tag such as v1.2.0 (or
		\\# v1.2.0-beta.1, a pre-release) and this runs the app's tests on a
		\\# Mac, builds the app on Linux, signs and notarizes it when the secrets
		\\# below exist, and attaches <name>-1.2.0.zip to the tag's GitHub release.
		\\# "Run workflow" packages the version you give as a workflow artifact, and
		\\# publishes nothing. Each job installs the tool and runs a `${Command.tool_name}` command;
		\\# `${Command.tool_name} ci --help` describes what ci package and ci release do.
		\\#
		\\# With no secrets the app is sealed ad hoc, and opens on another Mac after
		\\# one approval in System Settings. With a Developer ID and an App Store
		\\# Connect API key it opens with no warning. Add them as secrets of the
		\\# repository or of its release environment (Settings > Secrets and
		\\# variables > Actions, or Settings > Environments > release):
		\\#
		\\#   MACOS_SIGN_P12_BASE64    your Developer ID Application certificate, a .p12
		\\#                            file, base64-encoded: base64 -i developer-id.p12
		\\#   MACOS_SIGN_P12_PASSWORD  the password it was exported with
		\\#   MACOS_NOTARY_ISSUER      the API key's issuer ID
		\\#   MACOS_NOTARY_KEY_ID      the API key's ID
		\\#   MACOS_NOTARY_KEY         the API key's .p8 file, its contents
		\\#
		\\# With only the first two the app is signed but not notarized. APP_DIR is
		\\# the app's directory in the repository, the one holding macos.json.
		\\name: Release
		\\
		\\on:
		\\  push:
		\\    tags: ['v*']
		\\  workflow_dispatch:
		\\    inputs:
		\\      version:
		\\        description: The version to package, such as 1.2.0
		\\        required: true
		\\        type: string
		\\
		\\permissions: {}
		\\
		\\concurrency:
		\\  group: release-\${{ github.ref }}
		\\  cancel-in-progress: false
		\\
		\\env:
		\\  APP_DIR: .
		\\
		\\jobs:
		\\  # The specs run the app, which needs a Mac; roc-star runs on
		\\  # an Apple silicon Mac, as macos-15 is.
		\\  test:
		\\    name: Run the tests
		\\    runs-on: macos-15
		\\    timeout-minutes: 30
		\\    permissions:
		\\      contents: read
		\\    steps:
		\\${checkout}
		\\      - name: Test
		\\        working-directory: \${{ env.APP_DIR }}
		\\        run: ${Command.tool_name} test --profile speed
		\\      # The correctness suite's declared examples, when the app has tests/star/correctness.roc.
		\\      - name: Check declared examples
		\\        if: hashFiles(format('{0}/tests/star/correctness.roc', env.APP_DIR)) != ''
		\\        working-directory: \${{ env.APP_DIR }}
		\\        run: ${Command.tool_name} star --check
		\\
		\\  # Building needs no Mac: Linux builds the app, and rcodesign, which ci
		\\  # package installs when there is a certificate, signs and notarizes it.
		\\  package:
		\\    name: Package the app
		\\    needs: test
		\\    runs-on: ubuntu-24.04
		\\    timeout-minutes: 45
		\\    # The secrets can be the release environment's, which settings can
		\\    # limit to tags and to reviewers' approval.
		\\    environment: release
		\\    permissions:
		\\      contents: read
		\\    steps:
		\\${checkout}
		\\      - name: Check sources, app inputs and specs
		\\        working-directory: \${{ env.APP_DIR }}
		\\        run: ${Command.tool_name} test --check --skip-expects
		\\      - name: Package
		\\        working-directory: \${{ env.APP_DIR }}
		\\        env:
		\\          RELEASE_VERSION: \${{ inputs.version }}
		\\          MACOS_SIGN_P12_BASE64: \${{ secrets.MACOS_SIGN_P12_BASE64 }}
		\\          MACOS_SIGN_P12_PASSWORD: \${{ secrets.MACOS_SIGN_P12_PASSWORD }}
		\\          MACOS_NOTARY_ISSUER: \${{ secrets.MACOS_NOTARY_ISSUER }}
		\\          MACOS_NOTARY_KEY_ID: \${{ secrets.MACOS_NOTARY_KEY_ID }}
		\\          MACOS_NOTARY_KEY: \${{ secrets.MACOS_NOTARY_KEY }}
		\\        run: ${Command.tool_name} ci package
		\\      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
		\\        with:
		\\          name: app
		\\          path: \${{ env.APP_DIR }}/dist/*.zip
		\\          if-no-files-found: error
		\\
		\\  # Only this job may write to the repository, and it holds no secret.
		\\  release:
		\\    name: Attach the zip to the release
		\\    needs: package
		\\    if: github.event_name == 'push'
		\\    runs-on: ubuntu-24.04
		\\    timeout-minutes: 15
		\\    permissions:
		\\      contents: write # to create the release and upload the zip to it
		\\    steps:
		\\${checkout}
		\\      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
		\\        with:
		\\          name: app
		\\          path: \${{ env.APP_DIR }}/dist
		\\      - name: Attach
		\\        working-directory: \${{ env.APP_DIR }}
		\\        env:
		\\          GH_TOKEN: \${{ github.token }}
		\\        run: ${Command.tool_name} ci release
		\\
	}
}

release_url! : Str => Try(Str, [ToolInstallManifestMissing])
release_url! = |version| {
	if version == "development" {
		return Ok("REPLACE_WITH_MACOS_TOOL_BUNDLE_URL")
	}
	exe = Env.exe_path!() ? |_| ToolInstallManifestMissing
	bin = Path.parent(exe) ? |_| ToolInstallManifestMissing
	entry = Path.parent(bin) ? |_| ToolInstallManifestMissing
	manifest = Path.read_utf8!(entry.join("install.manifest")) ? |_| ToolInstallManifestMissing
	hash = Workflow.installed_hash(manifest)?
	base_url = Str.join_with(Bundle.platform_url.split_on("/").drop_last(1), "/")
	Ok("${base_url}/${Bundle.tool_prefix}${hash}.tar.zst")
}

## Every job's first steps check out the app and install Roc and the tool.
setup : Str, Str -> Str
setup = |nightly_tag, tool_url|
	\\      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
	\\        with:
	\\          persist-credentials: false
	\\      - uses: lukewilliamboswell/roc-automation/actions/setup-roc-nightly@c554614bc0fe370558c10845ba94e9ef355fe11e
	\\        with:
	\\          nightly-tag: ${nightly_tag}
	\\          cache: 'false'
	\\      - name: Install the app tool
	\\        run: roc install macos '${tool_url}'

## Both released compilers and nightlies pass through to setup-roc-nightly.
expect [Workflow.nightly("nightly-2026-11-14-a87808d"), Workflow.nightly("development"), Workflow.nightly("0.1.0")] == ["nightly-2026-11-14-a87808d", "", "0.1.0"]

## The workflow names the release, pins its Roc, passes the secrets in the
## environment, pins every action by its SHA, and runs nothing but the tool.
expect {
	text = Workflow.for_release("0.2.0", "nightly-2026-11-14-a87808d", "https://example.com/0.2.0/macos-0_2_0-Abc.tar.zst")
	lines = text.split_on("\n")
	runs = lines.keep_if(|line| line.trim().starts_with("run:"))
	text.starts_with("# Written by `${Command.tool_name} init` (roc-native-macos 0.2.0).\n")
		and lines.keep_if(|line| line == "          nightly-tag: nightly-2026-11-14-a87808d").len() == 3
		and text.contains("          MACOS_SIGN_P12_BASE64: ${"$"}{{ secrets.MACOS_SIGN_P12_BASE64 }}\n")
		and lines.keep_if(|line| line.contains("secrets.")).all(|line| line.trim().starts_with("MACOS_"))
		and lines.keep_if(|line| line.trim().starts_with("- uses:")).all(|line| line.split_on("@").last().map_ok(|pin| (pin.split_on(" ").first() ?? "").count_utf8_bytes()) == Ok(40))
		and runs.keep_if(|line| line.trim() == "run: roc install macos 'https://example.com/0.2.0/macos-0_2_0-Abc.tar.zst'").len() == 3
		and runs.drop_if(|line| line.trim().starts_with("run: roc install ")).map(|line| line.trim()) == ["run: ${Command.tool_name} test --profile speed", "run: ${Command.tool_name} star --check", "run: ${Command.tool_name} test --check --skip-expects", "run: ${Command.tool_name} ci package", "run: ${Command.tool_name} ci release"]
		and !text.contains("run: |")
}

## Every job in a released scaffold installs the same numbered release.
expect Workflow.for_release("0.0.4", "0.1.0", "https://example.com/tool.tar.zst").split_on("\n").keep_if(|line| line == "          nightly-tag: 0.1.0").len() == 3

## A development scaffold leaves selection to the action.
expect Workflow.for_release("development", "development", "REPLACE_WITH_MACOS_TOOL_BUNDLE_URL").contains("          nightly-tag: ''\n")

expect {
	hash = "FqYCq43UErpAJ4PRCQdgJvYRwSpQC5Tn5WHMPDzChPgV"
	manifest = "roc-install-manifest 2\nkind executable\nurl 9:localhost\nhash 44:${hash}\ncompiler_version 5:0.1.0\n"
	Workflow.installed_hash(manifest) == Ok(hash)
		and Workflow.installed_hash(manifest.replace_each("hash 44:", "hash 43:")) == Err(ToolInstallManifestMissing)
}
