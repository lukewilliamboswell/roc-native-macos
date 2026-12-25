# Provenance of the macOS linker interfaces

The platform links apps against macOS's own libraries through minimal TAPI
text stubs (`.tbd` files) under `targets/macos-sysroot`. This repository
writes those stubs itself, from scratch, as the release
`linker-inputs-sha256-<manifest digest>` that `link-inputs.lock.json` selects.
They exist only so that Roc's linker can resolve the independently compiled
host's references to libraries that macOS supplies at run time.

## What the stubs contain

Each stub names its targets (`arm64-macos` and `x86_64-macos`, for Apple
silicon and Intel Macs, which link against the one sysroot), one library's
install name, and the symbols the reviewed catalog `host/interfaces.json`
assigns to that library: those of both architectures, then any the catalog
says only one architecture exports (`only`). Nothing else: no reexports, no
versions, no implementation. macOS supplies every implementation when an app
runs. The TAPI text format is openly implemented by LLVM's TextAPI reader and
writer.

## Where the catalog's facts come from

`host/interfaces.json` records, for every library, its install name and the
public evidence for it, and for every symbol, the public evidence that the
library declares it. The evidence is limited to:

- Apple's public developer documentation (developer.apple.com), which
  establishes the spelling of a class, function or constant;
- the [SQLite C interface reference](https://www.sqlite.org/c3ref/funclist.html)
  for the system library's functions. The SQLite section of Apple's
  [Mac Technology Overview](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/OSX_Technology_Overview/CoreServicesLayer/CoreServicesLayer.html)
  identifies the library at `/usr/lib/libsqlite3.dylib`.
- identified open-source declarations: apple-oss-distributions (Libsystem,
  Libc, Libm, xnu, libpthread, libdispatch, libplatform, CommonCrypto, objc4,
  dyld), the Swift project
  (swiftlang/swift, swift-foundation, swift-corelibs-foundation,
  swift-corelibs-libdispatch), LLVM and clang; and
- the C and POSIX standards and the manual pages they are documented in.

The window host uses [NSScreen](https://developer.apple.com/documentation/appkit/nsscreen)
to place an explicit startup frame within the nearest display's visible area.
Updating `NSWindow.StyleMask` emits Swift protocol descriptor and witness
references for
[`OptionSet`](https://github.com/swiftlang/swift/blob/swift-6.2-RELEASE/stdlib/public/core/OptionSet.swift),
[`SetAlgebra`](https://github.com/swiftlang/swift/blob/swift-6.2-RELEASE/stdlib/public/core/SetAlgebra.swift)
and `ExpressibleByArrayLiteral` in `libswiftCore`. The catalog records the
symbols that `nm -m` lists on the compiled `WindowHost` object and their
demangled names. Decoding a literal title after its wire prefix also
references the [`Substring.UTF8View`](https://developer.apple.com/documentation/swift/substring/utf8view)
metadata in `libswiftCore`, which `nm -m` lists on the compiled `WindowFrame`
object.

A spec, a recording or the sentry counts repeated layout work by
exchanging two `NSView` methods for ones that count and call through
(`host/window/LayoutCounts.swift`). It uses the Objective-C runtime's
[class_getInstanceMethod](https://developer.apple.com/documentation/objectivec/class_getinstancemethod(_:_:))
and [method_exchangeImplementations](https://developer.apple.com/documentation/objectivec/method_exchangeimplementations(_:_:)),
which `libobjc` provides.

The audio worker sleeps on a
[DispatchSemaphore](https://developer.apple.com/documentation/dispatch/dispatchsemaphore).
`dispatch_semaphore_create` is in `man 3 dispatch_semaphore_create`. Swift
declares `wait`, `wait(timeout:)` and `signal` in
[Dispatch.swift](https://github.com/swiftlang/swift-corelibs-libdispatch/blob/swift-6.2-RELEASE/src/swift/Dispatch.swift).
`nm -u` on a small compiled test of these calls lists the four symbols.

The capture host uses Core Foundation's
[CFRunLoop](https://developer.apple.com/documentation/corefoundation/cfrunloop)
and [CFRunLoopObserver](https://developer.apple.com/documentation/corefoundation/cfrunloopobserver)
to record the main thread's passes. The CoreFoundation entries cite the
six public functions and constants for creating, attaching and removing
that observer. The AppKit metaclass reference comes from subclassing
[NSApplication](https://developer.apple.com/documentation/appkit/nsapplication)
to track the event in dispatch. The
[NSButton](https://developer.apple.com/documentation/appkit/nsbutton)
subclass tracks the release during a click. A deferred list update stores
a `CGPoint`. The Swift compiler emits a reference to the `CGFloat` type
descriptor. `nm -m` and `otool -L` on our linked host test executable
identify `libswiftCoreFoundation` as its provider.

Waiting answers run when the main run loop reaches a message of their own.
`MainActorHop.nextPass` in `host/core/MainActorHop.swift` sends it to a port of
the class [NSMachPort](https://developer.apple.com/documentation/foundation/nsmachport).
`nm -u` on that file, compiled alone, lists the class, and Apple's public
documentation names Foundation as its framework.

Packaged text fonts use public [Core Text](https://developer.apple.com/documentation/coretext)
APIs to register an asset for the process and read its descriptors. Each
Core Text catalog symbol cites Apple's declaration for the function or
attribute. Registration failures use
[CFErrorCopyDescription](https://developer.apple.com/documentation/corefoundation/cferrorcopydescription(_:))
from Core Foundation. The Swift host's compiled imports provide the
symbol inventory. Asset lookup splits path components at POSIX slash bytes.
The compiled host imports the standard library's
[Substring.UTF8View](https://developer.apple.com/documentation/swift/substring/utf8view)
metadata, descriptor and byte subscript for this check.

A Swift symbol's evidence names its open-source declaration or an
Apple-documented Swift overlay API and its module. For overlays the
[Swift ABI mangling rules](https://github.com/swiftlang/swift/blob/swift-6.2-RELEASE/docs/ABI/Mangling.rst)
identify the defining module of a Swift symbol, including the metadata
and helper calls the compiler emits for an inlined public operation. The Swift
demangler identifies the declaration from the mangled name. The compiler
can supply that name as an undefined reference in a probe compiled from
our own source.

Apple's Foundation framework
[compiles the sources of swift-foundation](https://github.com/swiftlang/swift-foundation/blob/swift-6.2.3-RELEASE/README.md)
into itself, so a declaration there, at the tag and file that an entry names, is one of
Foundation. What it declares only for the framework is under `FOUNDATION_FRAMEWORK`.
The rest of Foundation's Swift API was last public in the
[Darwin overlay of swift-5.3.3](https://github.com/swiftlang/swift/tree/swift-5.3.3-RELEASE/stdlib/public/Darwin/Foundation),
which built `swiftFoundation`. swift-corelibs-foundation builds for other systems only,
so it shows no declaration of this one.

Swift names of Foundation are listed under two libraries. One that our linked host test runner
imports is under `Foundation`, the provider that `nm -m` records on it. No runner imports the
others, which only the optimized host refers to, so they stay under `libswiftFoundation`, for
which the evidence is the overlay's
[CMakeLists.txt](https://github.com/swiftlang/swift/blob/swift-5.3.3-RELEASE/stdlib/public/Darwin/Foundation/CMakeLists.txt).

The text editor observes AppKit's
[selection changes](https://developer.apple.com/documentation/appkit/nstextview/didchangeselectionnotification)
through Foundation's notification center. The host converts UTF-16
offsets with `String.Index`, checks Unicode scalar boundaries and
compares editor identities with `!==`. Swift's demangler identifies the
five standard library declarations for these operations. On the linked
host test runner, `nm -m` identifies `libswiftCore` as their provider.

A step in a date picker, such as a month, is made in the picker's own
calendar with
[NSCalendar](https://developer.apple.com/documentation/foundation/nscalendar).
The host sends it only messages that take and give numbers and dates, so the
class is the one new symbol. `nm -m` on an executable compiled from a small
Swift probe identifies CoreFoundation as its provider.

How the user's region writes dates and numbers comes from
[NSDateFormatter](https://developer.apple.com/documentation/foundation/nsdateformatter) and
[NSNumberFormatter](https://developer.apple.com/documentation/foundation/nsnumberformatter),
both in Foundation, and the
[notification](https://developer.apple.com/documentation/foundation/nslocale/currentlocaledidchangenotification)
of a change is in CoreFoundation, as `nm -m` on such a probe shows.

The Dock tile validates attribute words by UTF-8 code unit. The compiled
host references the nominal descriptor, type metadata and subscript
getter of Swift's public `Substring.UTF8View` in
[Substring.swift](https://github.com/swiftlang/swift/blob/main/stdlib/public/core/Substring.swift).
`nm -m` on an executable compiled from a small Swift probe identifies
`libswiftCore` as the provider of those three references.

A worker's prepared state is found by a hash of its input's bytes. The
compiled `PrepKey` calls the public
[Hasher.combine(bytes:)](https://developer.apple.com/documentation/swift/hasher/combine(bytes:)),
declared in swiftlang/swift, `stdlib/public/core/Hasher.swift`. On the
linked host test runner, `nm -m` identifies `libswiftCore` as its provider.

The declaration's source directory and build definition establish its
library. The Swift ABI mangles `_Concurrency` declarations such as
`MainActor` and `Actor` under `Swift`, the same namespace as `Error` and
`_typeName(_:qualified:)`. In swiftlang/swift, `stdlib/public/Concurrency`
supplies `libswift_Concurrency`, `stdlib/public/core` supplies
`libswiftCore`, and `stdlib/public/Synchronization` supplies
`libswiftSynchronization` for types mangled under `Synchronization`. The
concurrency runtime's C entry points name their library explicitly in
`SWIFT_EXPORT_FROM` declarations in `include/swift/Runtime/Concurrency.h`.

Window materials use AppKit's
[NSVisualEffectView](https://developer.apple.com/documentation/appkit/nsvisualeffectview)
behind the page. For a transparent title bar, the host casts the window's
[content layout guide](https://developer.apple.com/documentation/appkit/nswindow/contentlayoutguide)
to AppKit's [NSLayoutGuide](https://developer.apple.com/documentation/appkit/nslayoutguide)
to keep controls below the title bar. These public class declarations
supply the two Objective-C class names in the AppKit catalog.

The view behind a box makes Core Animation's
[CAGradientLayer](https://developer.apple.com/documentation/quartzcore/cagradientlayer)
and [CAShapeLayer](https://developer.apple.com/documentation/quartzcore/cashapelayer),
and draws a shadow with Core Graphics'
[setShadow(offset:blur:color:)](https://developer.apple.com/documentation/coregraphics/cgcontext/setshadow(offset:blur:color:)).

A long label is laid out and drawn by copies of its own AppKit
[NSTextFieldCell](https://developer.apple.com/documentation/appkit/nstextfieldcell).
Copying a cell returns an untyped object, so the host casts it, which needs the
class by name.

To track the app's [effective appearance](https://developer.apple.com/documentation/appkit/nsappearancecustomization/effectiveappearance)
even when a window requests its own colour scheme, `MediaService`
keeps a Foundation [NSKeyValueObservation](https://developer.apple.com/documentation/foundation/nskeyvalueobservation)
on the application's appearance [key path](https://developer.apple.com/documentation/swift/keypath).
Both pinned `Media.o` builds import the observation function, NSObject's
conformance, the observation type descriptor and invalidation thunk,
and `swift_getKeyPath`. On the linked host test runner `nm -um` assigns
the first four to Foundation, the key-path operation to `libswiftCore`
and the two window classes above to AppKit.

For each window the host can install an AppKit
[NSToolbar](https://developer.apple.com/documentation/appkit/nstoolbar).
The delegate creates [NSToolbarItem](https://developer.apple.com/documentation/appkit/nstoolbaritem)
for a command, [NSMenuToolbarItem](https://developer.apple.com/documentation/appkit/nsmenutoolbaritem)
for a pull-down menu and [NSSearchToolbarItem](https://developer.apple.com/documentation/appkit/nssearchtoolbaritem)
for a search field. AppKit's standard identifiers for
[space](https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier/space)
and [flexibleSpace](https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier/flexiblespace)
supply the two kinds of gap. For the panes of a window it has AppKit's items for
[toggleSidebar](https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier/togglesidebar),
[sidebarTrackingSeparator](https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier/sidebartrackingseparator),
[toggleInspector](https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier/toggleinspector) and
[inspectorTrackingSeparator](https://developer.apple.com/documentation/appkit/nstoolbaritem/identifier/inspectortrackingseparator).
The catalog lists the four class references
and six identifier constants under AppKit. On the linked host test runner,
`nm -um` reports AppKit as the provider of the four classes and of the constants for the gaps.

A window's sidebar and inspector are in `WindowPanes`, a subclass of
[NSSplitViewController](https://developer.apple.com/documentation/appkit/nssplitviewcontroller) with an
[NSSplitViewItem](https://developer.apple.com/documentation/appkit/nssplitviewitem) for each pane. An
[NSAnimationContext](https://developer.apple.com/documentation/appkit/nsanimationcontext) group tells it when a pane has
stopped moving. It observes `isCollapsed` and reads
[isPrior](https://developer.apple.com/documentation/foundation/nskeyvalueobservedchange/isprior) from the change, to move the
focus before AppKit hides a pane.

The host hears each change of an editor's text from its
[NSTextStorage](https://developer.apple.com/documentation/appkit/nstextstorage),
and finds the editor through
[NSTextContentStorage](https://developer.apple.com/documentation/appkit/nstextcontentstorage),
[NSTextLayoutManager](https://developer.apple.com/documentation/appkit/nstextlayoutmanager) and
[NSTextContainer](https://developer.apple.com/documentation/appkit/nstextcontainer),
or through [NSLayoutManager](https://developer.apple.com/documentation/appkit/nslayoutmanager)
when AppKit has changed the editor to TextKit 1. The catalog lists these five
classes and the notification under AppKit, which documents them. On the linked
arm64 host test runner, which doesn't link the private framework that shares
these classes with AppKit, `nm -m` reports AppKit as the provider of all six
references.

The host writes what an app copies to an
[NSPasteboard](https://developer.apple.com/documentation/appkit/nspasteboard), text and
pictures as an [NSPasteboardItem](https://developer.apple.com/documentation/appkit/nspasteboarditem)
with the types for [HTML](https://developer.apple.com/documentation/appkit/nspasteboard/pasteboardtype/html)
and [PNG](https://developer.apple.com/documentation/appkit/nspasteboard/pasteboardtype/png).
The catalog lists these under AppKit, which documents them. On the linked host test runner,
`nm -um` reports AppKit as their provider.

The host opens links and files in other apps with an
[NSWorkspace.OpenConfiguration](https://developer.apple.com/documentation/appkit/nsworkspace/openconfiguration).
The catalog lists its class under AppKit, which documents it. The compiled host refers to it as
`_OBJC_CLASS_$_NSWorkspaceOpenConfiguration`.

The host shows a file in Quick Look with a
[QLPreviewPanel](https://developer.apple.com/documentation/quicklookui/qlpreviewpanel), whose
page names Quick Look UI as its framework. On the linked host test runner, `otool -L` names the
framework's install name, and `nm -m` names it as the provider of the class.

The host prints with an
[NSPrintOperation](https://developer.apple.com/documentation/appkit/nsprintoperation) and its
[NSPrintInfo](https://developer.apple.com/documentation/appkit/nsprintinfo). It measures and draws the
text with [Core Text](https://developer.apple.com/documentation/coretext), and
[CFStringTokenizer](https://developer.apple.com/documentation/corefoundation/cfstringtokenizer) finds
where a line can break. A spec draws the same pages into a PDF of
[Core Graphics](https://developer.apple.com/documentation/coregraphics/cgcontext). Each symbol cites its
page in the catalog, and `nm -um` on the linked host test runner reports the library that provides it.

## What is never read

The producer reads no Apple SDK headers, `.tbd` files, framework binaries,
dylibs, object files, symbol tables or generated SDK metadata, and no other
installed macOS software, and none of those supplies a symbol, an install
name or an ownership to the catalog. The linker-input release redistributes
no Apple SDK file and no framework implementation.

## How the host is used

The project-built `libhost.a`, one for each architecture, is only
inventoried: its unresolved references (`nm -u`, less what it defines itself)
are checked against what the catalog exports for its architecture, and a
reference the catalog does not own there fails the build. That check never
adds to the catalog. A new symbol is a reviewed catalog edit that names its
library and its evidence, and a link error is never silenced by widening the
catalog. A symbol only one architecture has, such as x86-64's
`objc_msgSend_stret` or `stat$INODE64`, names that architecture in `only`,
with the evidence that it is that architecture's alone.

## Signpost intervals

[OSSignposter](https://developer.apple.com/documentation/os/ossignposter)
and its interval state belong to the `os` overlay. Swift's
[overlay build definition](https://github.com/swiftlang/swift/blob/swift-5.1-RELEASE/stdlib/public/Darwin/os/CMakeLists.txt)
names `swiftos`. The install name uses the Swift runtime directory
`/usr/lib/swift`. The compiler emits references to interval state creation,
ID access and double-end checks for `beginInterval` and `endInterval`.

The host calls only the Swift API. The compiler lowers it to one C
emitter, `_os_signpost_emit_with_name_impl`. Swift's open-source
[os API notes](https://github.com/swiftlang/swift/blob/swift-5.1-RELEASE/apinotes/os.apinotes#L65-L67)
name this entry point explicitly and direct Swift callers to use the
overlay. It belongs to the tracing component of libSystem. The public
[Libsystem initializer](https://github.com/apple-oss-distributions/Libsystem/blob/c23b51183e46e613375dc7639fb4bf11fbf59ba8/init.c#L87)
identifies `libsystem_trace` and the
[linker argument generator](https://github.com/apple-oss-distributions/Libsystem/blob/c23b51183e46e613375dc7639fb4bf11fbf59ba8/xcodescripts/linker_arguments.sh#L106)
re-exports the components. The object audit rejects any other private
`_os_` C import in `Signposts.o`.

The compiler also passes the image's address. The Mach-O linker defines
`___dso_handle` at the image header
([LLVM lld](https://github.com/llvm/llvm-project/blob/llvmorg-21.1.0/lld/MachO/SyntheticSections.cpp#L2299)).
The archive audit recognizes that exact name and the catalog has no
library export for it.

## The Zig worker runtime

The pinned Zig compiler builds this repository's `host/zig` sources and the
zio revision named in `host/zig/build.zig.zon`. The members of the resulting `libzl.a`
join the Swift objects in `libhost.a`, and the same undefined-symbol audit
checks the combined archive for each architecture. The Zig build uses the
headers shipped with Zig to compile the runtime. The platform ships the
compiled host archive, without those headers.

The catalog cites public Apple open-source declarations and build definitions,
standards or manual pages as evidence that libSystem supplies an import.
The source in zio or Zig's standard library identifies the caller. Zig's
bundled headers and `std.c` declarations supply no evidence of library
ownership. For the 64-bit-inode ABI, the public XNU declarations and
`__DARWIN_INODE64` macro record that Intel macOS uses `fstat$INODE64` and
`fstatat$INODE64` where Apple silicon macOS uses the unsuffixed names.

## Files the app holds

The host keeps an open descriptor for each file the user gives the app. It
raises the process's limit on open files at launch with `getrlimit` and
`setrlimit`, and asks where a file is now with `fcntl` and `F_GETPATH`. All
are in libSystem's libsystem_kernel and documented in section 2 of the
manual (`man 2 getrlimit`, `man 2 fcntl`). The compiled Swift host imports
them.

A file the app stores between launches is cloned with `fclonefileat`
(`man 2 clonefile`) where the volume can. The compiled Swift host imports it
from libSystem's libsystem_kernel. Where the volume cannot clone, the copy
gets the file's extended attributes from `fcopyfile` (`man 3 copyfile`), which
the compiled Swift host imports from libSystem's libcopyfile.

A folder that a person gives the app is listed with `getattrlistbulk`
(`man 2 getattrlistbulk`), which gives the names, kinds, sizes and flags of many
entries in one call. The compiled Swift host imports it from libSystem's
libsystem_kernel, whose calls section 2 of the manual describes.

A program that `dev` or a spec starts reads what `macos.json` says as JSON, with
Foundation's `JSONSerialization`
(https://developer.apple.com/documentation/foundation/jsonserialization). The
linked runner of the host's tests imports its class from Foundation.

## Capture sampler

The observatory registers each recording thread with `pthread_self` and
`pthread_mach_thread_np` in libSystem's libsystem_pthread, as declared in
[libpthread's public header](https://github.com/apple-oss-distributions/libpthread/blob/main/include/pthread/pthread.h).
It reads CPU time through libsystem_kernel's `thread_info`, declared in
[XNU's Mach interface](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/thread_act.defs).
The existing `task_info` import reads resident size with
`MACH_TASK_BASIC_INFO`, physical footprint with `TASK_VM_INFO` and
wakeups with `TASK_POWER_INFO`, all
declared in [XNU](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/task_info.h).
libsystem_kernel's `proc_pidinfo` gives the number of the process's threads
with `PROC_PIDTASKINFO` and of its descriptors with `PROC_PIDLISTFDS`, declared in
[XNU's libproc](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/libproc.h).

## Connections

A job's TCP connections are Network framework's, through its
[C functions](https://developer.apple.com/documentation/network/nw_connection_t).
The framework's Swift API would add many symbols that the compiler names, and
the C functions each have a public page. The catalog cites that page and says
what the host uses the function for. `otool -L` on our own linked host test
runner gives the framework's install name. The runner loads no
Swift library for it.

TLS is Network framework's too, and [Security](https://developer.apple.com/documentation/security)
checks the server's certificates. Each function has a public page, which the catalog
cites, and the install name comes from `otool -L` on the same runner.

Received bytes are a dispatch object. `dispatch_data_apply` and
`dispatch_data_get_size` are declared in libdispatch's public
[data.h](https://github.com/apple-oss-distributions/libdispatch/blob/main/dispatch/data.h).
Bytes to send are copied by Swift's
[DispatchData](https://github.com/swiftlang/swift/blob/swift-5.3-RELEASE/stdlib/public/Darwin/Dispatch/Data.swift),
because Swift does not import the C function that creates one. `nm -u` on the
compiled `TcpConnection.swift` lists these references.

## HTTP requests

The host compares the domain of a failed request with Foundation's
[NSURLErrorDomain](https://developer.apple.com/documentation/foundation/nsurlerrordomain) and names the failure
by its code. The file of a response takes its name from
[URL.path(percentEncoded:)](https://developer.apple.com/documentation/foundation/url/path(percentencoded:))
and
[removingPercentEncoding](https://developer.apple.com/documentation/swift/stringprotocol/removingpercentencoding),
and the host reads
[URLRequest.httpMethod](https://developer.apple.com/documentation/foundation/urlrequest/httpmethod)
because the length in the answer to HEAD is that of no body. The last count of the bytes that were sent is in
[NSURLSessionTaskTransactionMetrics](https://developer.apple.com/documentation/foundation/nsurlsessiontasktransactionmetrics).
`nm -m` on our own linked host test runner lists these five references and the library that provides each.

## Kinds of file

A panel takes its kinds of file as objects of
[UTType](https://developer.apple.com/documentation/uniformtypeidentifiers/uttypereference),
the one class that the host uses of Uniform Type Identifiers. Swift's own `UTType`
would add a Swift library, so the host sets the panel's `allowedContentTypes` by its
name. `otool -L` on our own linked host test runner gives the framework's install
name, and `nm -m` lists the class as the only symbol that comes from it.

## Notifications

The host posts an app's notifications with Apple's
[User Notifications](https://developer.apple.com/documentation/usernotifications).
The catalog has the classes and constants of that framework that the build's audit names, each
with its page. A date and a time go to macOS as
[DateComponents](https://developer.apple.com/documentation/foundation/datecomponents), which
brings the type `Calendar` of an empty field. The moment that the app asked for is kept in the
notification's `userInfo`, whose keys are `AnyHashable`. AppKit's
[launchUserNotificationUserInfoKey](https://developer.apple.com/documentation/appkit/nsapplication/launchusernotificationuserinfokey)
says that macOS started the app for a notification. `otool -L` on our own linked host test runner
gives the framework's install name, and `nm -m` on it the provider of each of these symbols.

macOS takes the buttons as a
[Set](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter/setnotificationcategories(_:))
of objects, for which the optimized host calls the inner parts of Swift's `Set` and the hash of an
`NSObject`. The build's audit of the host names them. The test runner imports only the
`Hashable` conformance of `NSObject`, so `nm -m` gives the provider of that one alone. For the
others the evidence is the module in the mangled name
([Mangling.rst](https://github.com/swiftlang/swift/blob/main/docs/ABI/Mangling.rst)): the
parts of `Set` belong to the standard library
([stdlib/public/core](https://github.com/swiftlang/swift/tree/main/stdlib/public/core)), and the
hash of an `NSObject` to Swift's ObjectiveC overlay. To confirm it, a linked To-Do that
imports them from these libraries starts in a spec with `DYLD_BIND_AT_LAUNCH=1`, which has macOS
look up every import first.

## Programs a job runs

A job starts another program with `posix_spawn`, whose file actions and attributes
are declared in XNU's public
[spawn.h](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/spawn/spawn.h)
and defined in
[posix_spawn.c](https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/spawn/posix_spawn.c).
`waitid` reads how it ended and leaves its number in use, from
[XNU's system calls](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/syscalls.master).
`killpg` ends it with what it started, from
[Libc](https://github.com/apple-oss-distributions/Libc/blob/main/compat-43/FreeBSD/killpg.c).
`nm -u` on the compiled `ChildProcess.swift` lists these references.

## Stopping a job

`host/zig/src/stop.zig` interrupts a stopped job with libsystem_pthread's
`pthread_kill` and ends it with libsystem_platform's `_longjmp`, both in
libSystem. To know Roc's code by its address it reads the app's Mach-O header
with libdyld's `_dyld_get_image_header` and `_dyld_get_image_vmaddr_slide`,
declared in
[dyld's public header](https://github.com/apple-oss-distributions/dyld/blob/main/include/mach-o/dyld.h).
Code that `roc main.roc` generates belongs to no image. libdyld's `dladdr`,
declared in
[dlfcn.h](https://github.com/apple-oss-distributions/dyld/blob/main/include/dlfcn.h),
says so, and `proc_pidinfo` with `PROC_PIDREGIONINFO` for the process's own
`getpid` gives the extent of its memory. The flavor and the layout of its answer
are declared in
[XNU's proc_info.h](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/proc_info.h).

The handler changes the registers of the job that it interrupted. Their layout
is declared in XNU's
[sys/_types/_ucontext.h](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/sys/_types/_ucontext.h),
[mach/arm/_structs.h](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/arm/_structs.h) and
[mach/i386/_structs.h](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/i386/_structs.h).
Zig's standard library keeps its own copy private, so a Zig test compares the
two.

## Roc's run-mode shims

The stubs have one other consumer: the run shims of the Roc compiler,
`libroc_machine_code_shim.a` and `libroc_interpreter_shim.a`, which `roc
main.roc` and `roc run` link the host with in place of the app's object.
Their system imports are listed in the catalog's `run_shim`, and each is
owned by a library with its own evidence under the same rules as the host's:
the public documentation or open-source declaration of the function, and the
open-source Roc or Zig source (roc-lang/roc, ziglang/zig `lib/std`) that
calls it. Three are not documented API. `__ulock_wait` and `__ulock_wake`
are the address wait and wake of apple-oss-distributions/xnu
(`bsd/sys/ulock.h`), which Zig's standard library declares and calls for its
futex. `close$NOCANCEL` is the non-cancellable variant of `close` that Libc's
`sys/cdefs.h` names (`__DARWIN_NOCANCEL`), which Zig's standard library
calls. `_tlv_bootstrap` is the thread-local initializer of
apple-oss-distributions/dyld that every Mach-O thread-local variable names.

The shims are inventoried like the host: the build carves them out of the
`roc` binary, where they are embedded, and checks their `nm -u` against what
the catalog exports for the architecture that `roc` is built for (CI audits
the shims of the Apple silicon and the Intel `roc`). Roc's own source bounds what a macOS shim may import
(`src/machine_code_shim/archive_check.zig`). The shims are Roc's, not Apple
material, and nothing of them is read beyond their symbol tables.

## How the release is made

The producer (`.github/workflows/link-inputs.yml`, running
`scripts/link_inputs.roc`) reads only the catalog, this statement and its own
source. It writes the stubs twice and requires identical archives, links and
runs every example against them with the hosts built from the same commit, on
an Apple silicon and on an Intel Mac, and
writes `build-input-release.json`, which binds the archive's SHA-256 and size
to the source commit and to an input fingerprint over those files and the
tooling compiler. A trusted publisher on the default branch
(`.github/workflows/publish-link-inputs.yml`, roc-automation's
`actions/publish-build-inputs`) verifies the producer run and its
build-provenance attestations, publishes the archive as an immutable release
and commits only `link-inputs.lock.json`. The host's identity, and the Xcode
that built it, are validation evidence and not part of the archive's
identity.
