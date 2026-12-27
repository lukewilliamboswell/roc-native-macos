app [grants, main] { pf: platform "../../../../platform/main.roc" }

import pf.Engine exposing [Elem, File, In, Root, State]
import pf.Grants
import pf.Ui

grants = Grants.use([Grants.files])

## Use `Ui.asset_image` to show a file bundled in `assets/`. The picker
## switches between the PNG used for the app icon and a vector PDF, and `Ui.file_image`
## with a file that the person gives.
main : Engine.Program
main = Engine.program(|| Engine.state("icon.png", view))

view : State(In(Root, Str), Str) -> Elem(In(Root, Str))
view = |shown|
	Ui.vstack(
		{ spacing: 14, align: Center, padding: Axes({ horizontal: 32, vertical: 12 }), width: AtLeast(320) },
		[
			Ui.box(
				{ fill: Adaptive({ light: 0xE8EDF6, dark: 0x263246 }), radius: 18, padding: All(20) },
				Engine.when(
					shown.signal().map(|file| file == "file"),
					given,
					|| Ui.asset_image_s(
						shown.signal(),
						shown.signal().map(
							|file| {
								width: Fixed(if (file == "mark.pdf") 128 else 144),
								height: Fixed(116),
								scaling: Fit,
								description: if (file == "icon.png") Described("The chosen image") else Decorative,
							},
						),
					),
				),
			),
			Ui.text("About", { style: Title1, weight: Semibold }),
			Ui.text("Version 1.0", { style: Callout, color: SecondaryLabel }),
			Ui.segmented(
				shown.signal(),
				{ label: "Image format", choices: Engine.const([{ key: "icon.png", label: "Bitmap" }, { key: "mark.pdf", label: "Vector" }, { key: "file", label: "File" }]), on_change: shown.set_value(|_, file| file) },
			),
			Ui.hstack(
				{ spacing: 6 },
				[
					Ui.asset_image("mark.pdf", { description: Decorative, height: Fixed(14) }),
					Ui.text("Images from assets/, beside src/", { style: Caption1, color: TertiaryLabel }),
				],
			),
		],
	)

## The picture in the file twice, and what came of it. The small one has the width of its picture.
given : () -> Elem(In(Root, Str))
given = || Engine.state(
	{ file: NoFile, said: "Nothing chosen" },
	|st| {
		file = st.signal().map(|now| now.file)
		Ui.vstack(
			{ spacing: 6, align: Center },
			[
				# tag::given-picture[]
				Ui.file_image(file, { description: Engine.const(Described("The given picture")), width: Fixed(144), height: Fixed(116), on_fail: Handled(st.set_value(|now, why| { ..now, said: Str.inspect(why) })) }),
				# end::given-picture[]
				Ui.file_image(file, { description: Engine.const(Decorative), height: Fixed(32) }),
				Ui.file_button("Choose Picture…", { on_files: st.set_value(|_, { files, .. }| { file: files.first().map_ok(|chosen| Show(chosen)) ?? NoFile, said: "Chosen" }), filters: [Image] }),
				Ui.text(st.signal().map(|now| now.said), {}),
			],
		)
	},
)
