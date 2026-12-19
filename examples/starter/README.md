# Music

Music plays local songs, draws a visualizer and follows timed lyrics.
Drop songs onto the visualizer. Command-L toggles lyrics. Left and
Right skip five seconds.

![Music running](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/starter.png)

Run `roc run macos run` on a Mac to start Music and `roc run macos test`
to check its behaviour. Run
`roc run macos star --check` to check the pure logic with declared examples
and `roc run macos star --growth` to check how its cost grows.

Follow [Check the logic with roc-star](https://lukewilliamboswell.github.io/roc-native-macos/test.html#fuzz-the-logic)
to replay a failing lyrics input and read the parser's growth report.
