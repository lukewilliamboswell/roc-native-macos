# Mandelbrot

Explore the Mandelbrot set. A coarse picture comes at once and sharpens while you
look. Zoom into a place, pan with the arrow keys, or
raise the detail to trace finer structures. Press + or − to zoom and Command-0
to return Home. The app remembers your last view.

![Mandelbrot showing Seahorse Valley](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/mandelbrot.png)

[Install the tool](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html),
then run these commands from the extracted examples archive.

```sh
cd examples/mandelbrot
roc run macos run
roc run macos test
roc run macos star
```

[Show a result while it is worked out](https://lukewilliamboswell.github.io/roc-native-macos/background.html#show-a-result-while-it-is-worked-out)

One stream draws the coarse picture, and then one stream for each of the five layers
sharpens it. With a stream for each of the 20 bands, the first bands would be sharp
while the last ones are still blank, because only a few streams run at once.

Enter full screen to hide the control strip. The keyboard shortcuts still work.
See [Change the layout in full screen](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#full-screen-layout).

The plot reaches behind the title bar. The controls sit below the picture.
See [Run a picture under the title bar](https://lukewilliamboswell.github.io/roc-native-macos/windows.html#picture-under-title-bar).
