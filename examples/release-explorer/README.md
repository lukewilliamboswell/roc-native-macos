# Release Explorer

Browse a GitHub project's releases, read its notes and see the files
published with each version. Type `roc-lang/roc` or another `owner/name`
and press Return. Pick a release on the left to see its details.

![Release Explorer showing Roc compiler builds](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/release-explorer.png)

Loading again cancels the previous request. The repository dropdown
remembers up to twenty projects on this Mac. A GitHub token is optional.
Enter it in the masked field or supply `RELEASE_EXPLORER_GITHUB_TOKEN` at launch.
The app never saves the token in its history.

The app opens with the list that loaded last. It keeps that one page in its
own folder on this Mac, including one that needed a token.

## What the app may do

The HTTP grant allows requests to `https://api.github.com` only.
The worker grant lets the app decode a response off the main thread.
[*View on GitHub*](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#open-a-link-or-a-file-in-another-app) can open only `https` pages.
A packaged Release Explorer runs in the App Sandbox, so macOS holds the whole process
to network connections and its own folder. `sandbox` in `macos.json` asks for that.
Tests use recorded data and make no network requests.

Follow [Get started](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#get-started)
to install Roc and the tool. From `examples/release-explorer` in the extracted
examples archive, run these commands.

```sh
roc run macos run
roc run macos test
roc run macos star
```

[Fetch from a web API](https://lukewilliamboswell.github.io/roc-native-macos/connections.html#fetch-web-api)
walks through the request, cancellation and worker code.

[Show a count or progress on the Dock icon](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#show-a-count-or-progress-on-the-dock-icon)
explains the bar shown while Release Explorer downloads a page.
