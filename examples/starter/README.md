# Music

Music plays local songs, draws a visualizer and follows timed lyrics.
Drop songs onto the visualizer. Command-L toggles lyrics. Left and
Right skip five seconds.

Run `roc macos.roc test` on a Mac to check the app's behaviour. Run
`roc macos.roc star --check` to check the pure logic with declared examples
and `roc macos.roc star --growth` to check how its cost grows.

Follow [Check the logic with roc-star](https://lukewilliamboswell.github.io/roc-native-macos/test.html#fuzz-the-logic)
to replay a failing lyrics input and read the parser's growth report.
