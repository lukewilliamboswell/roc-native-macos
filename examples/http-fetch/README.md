# HTTP Fetch

Fetch a URL to read the response, with an option to cancel.

![HTTP Fetch running](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/http-fetch.png)

After installing the tool, run this from the extracted examples archive.

```sh
cd examples/http-fetch
roc run macos run
```

Set `HTTP_FETCH_URL` at launch to start with a different URL, for example
`HTTP_FETCH_URL=http://127.0.0.1:8737/env roc run macos dev`. The app's
declared HTTP origins determine which servers it can contact.

[Effects](https://lukewilliamboswell.github.io/roc-native-macos/services.html#effects) ·
[Declared environment variables](https://lukewilliamboswell.github.io/roc-native-macos/develop.html#declared-environment)
