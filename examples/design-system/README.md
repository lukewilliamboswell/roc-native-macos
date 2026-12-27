# AppKit Gallery

Choose the control for a Mac app, and try it before you build it. The gallery shows the system's
own controls in eight categories. Turn the samples off to see how they look when they can't be
used, switch between light and dark, and compare the four sizes of a control. View > Theme gives
the whole window another look: *System* is AppKit’s own, *Studio* is dense and dark for creative
tools, *Paper* is a calm page to read and write on, *Playful* has soft cards in four colours and
a banner of moving light behind the title, in *Sorbet* every group has a pastel of its own, and
*Retro* is a desktop of the nineties with square, raised panels. Each has a light and a dark form.
The inspector says when to use each control.

Keep a palette of your own colours beside the system's. Pick a colour, name it, put
the colours in order, and see how well they can be read on each other. A second
window tries the materials, the title bars and the size limits of a window.

Command-1 to Command-8 go to the categories. Command-F searches the controls by
name or builder, and Return goes to the first one found. In the palette, Command-Z
takes back what you did and Delete removes the selected colour. Command-C copies the
selected colour as `#E8D5B0`, or the name of the selected token.

![AppKit Gallery in the dark, with the system’s colours and the four sizes of a control](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/design-system.png)

The app may only write to the clipboard (`Grants.clipboard`). The palette, the
theme, the appearance and the saved look of the second window stay on this Mac between launches.

Each category is one module in `src/`, and `src/Theme.roc` holds the themes. Start
with `src/Buttons.roc`, and take the module whose controls you need.

After installing the tool, run these commands in the project directory containing
`src/main.roc`. In the examples archive, that is `examples/design-system`.

~~~sh
roc run macos run
roc run macos test
roc run macos star --check
~~~

[The Ui builders](https://lukewilliamboswell.github.io/roc-native-macos/ui.html)
lists every control with its properties. Controls for files and drawings are in
Checksum and Mandelbrot.
