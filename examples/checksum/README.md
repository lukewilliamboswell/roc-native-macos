# Checksum

Check a download against the SHA-256 value published with it. Choose a file,
drop it on the window, or copy it in Finder and press Command-V. Then paste the expected digest. For several files,
drop the publisher’s `SHA256SUMS`, `.sha256` or `.sha256sum` list as well.
To check a whole release, choose its folder or drop it on the window. The list in it is found by itself, and what the list names
and the folder lacks is shown as missing. Only problems leaves out the files that match. A folder takes the place of what was checked before. The menu beside each file of a folder shows it in Quick Look or in Finder.
While large files are read, one bar shows how much of them is done. Each result names the file and says whether it matches. A mismatch marks
the first differing digit in both values. A button beside each digest copies it.

Check Signature asks macOS who signed a disk image or an installer package, and whether
this Mac would open it. A file gets a check mark only when macOS accepts it and names the
signer. See whether that is the name you expect. Many honest downloads aren't signed.

The app may read only the files and folders that you drop, paste, choose or open with it from Finder
(`Grants.files`), and start only the program of macOS that checks signatures (`Grants.cmd`). `Grants.clipboard` lets it copy a digest.
[Declare what an app may do](https://lukewilliamboswell.github.io/roc-native-macos/grants.html#select-grants)
explains the list.

![Checksum comparing four files with a publisher’s list](https://raw.githubusercontent.com/lukewilliamboswell/roc-native-macos/main/docs/images/checksum.png)

Command-O or File > Open… chooses files, and Shift-Command-O a folder. Command-L
selects the Expected field. Return saves a CSV report of the current results.

Follow [Get started](https://lukewilliamboswell.github.io/roc-native-macos/get-started.html#get-started)
to install Roc and the tool. In `examples/checksum` in the extracted
examples archive, run these commands.

```sh
roc run macos run
roc run macos test
roc run macos star
```

[Work with files](https://lukewilliamboswell.github.io/roc-native-macos/files.html#work-with-files)
explains how native file handles keep a large download out of the page’s memory.
[Check every file in a folder](https://lukewilliamboswell.github.io/roc-native-macos/files.html#check-a-folder)
walks through the jobs and the database behind the results.
[Open files and links from Finder](https://lukewilliamboswell.github.io/roc-native-macos/desktop.html#open-files-and-links-from-finder)
shows how Checksum gets the files that you open with it.
