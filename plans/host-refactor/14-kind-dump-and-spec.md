---
title: Move each element kind's dump and spec steps beside its view
area: host-refactor
kind: refactor
size: M
depends_on: ["Give each element kind one file for its view, attributes and events"]
needs_roc_signals_release: no
touches: [host/elements/, host/driver/Dump.swift, host/driver/Spec.swift, host/tests/ElementKindTests.swift, docs/architecture.adoc, docs/contributing.adoc, docs/specs.adoc]
---

A control's file also says how a spec finds it, drives it and prints it, so a new control cannot ship without being testable. Today those are three more switches in two more files. `Host.form` prints an element in 16 cases on its view's class (`host/Dump.swift:47-110`). `locate` matches the eight locator kinds against view classes and names (`host/Spec.swift:413-469`), `shown` reads a control's visible value in another class switch (`host/Spec.swift:483-493`), and the list of elements that can be disabled is a literal array of seven names (`host/Spec.swift:351`). With `makeView`, `applyAttr`, `refresh` and the action method, one control is in up to nine places.

## Host work

`ElementKind` gains the driver's side, each with a default that answers nothing, so a container kind implements none of it:

```swift
protocol ElementKind {   // added requirements
    /// The element's line in a dump, or nil to print only its children.
    func dump(_ n: Node) -> String?
    /// What a spec sees as the control's text: a title, a value, a selection.
    func shown(_ n: Node) -> String?
    /// The locator kinds this element answers, for example ["button"].
    var locators: [String] { get }
    /// Whether the control can be disabled, and whether it is.
    func enabled(_ n: Node) -> Bool?
    /// Perform a step's verb on this element; nil when the verb is not its.
    func perform(_ verb: String, _ n: Node, _ fields: [String]) -> Performed?
}
```

`Host.form`, `locate`, `shown` and `Host.controls` become loops that ask the node's kind, and none of them names a view class. The verbs that act on one control (`click`, `fill`, `submit`, `toggle`, `select`, `choose`, `scroll`, `files` and `drop`; `host/Spec.swift:174-348`) find their element and call its kind's `perform`. A kind performs a verb by calling its own action method, as the driver does now, so a spec still goes through the code a user's click goes through. A verb aimed at an element whose kind does not take it fails with the sentence it has today.

The verbs about the run stay in `host/driver/Spec.swift`: `hover`, `move`, `leave`, `sweep`, `press`, `phase`, `stats`, `window`, `wait`, `reload`, `dump`, `tree`, `find` and `workers`. So does the chain that offers a step to the drawing, audio and effect handlers (`host/Spec.swift:342-344`), which is already the right shape.

The driver's methods on a kind are compiled into every app, as `host/Spec.swift` is now. They cost nothing until `ROC_SPEC` is set.

Everything runs on the main thread. Nothing changes on the wire, in the spec grammar or in a dump.

## Modelling

Quint: no state machine and no model. A step reads the tree and calls one action; the order of steps is the spec's.

roc-star: no Roc changes. `cli/Spec.roc`, which parses a spec into the fields these methods read, is untouched.

## Tests

No spec or dump changes: every dump in every spec is compared byte for byte, which is the check that `dump` moved without changing. A unit case in `host/tests/ElementKindTests.swift` walks the list of kinds and asserts that every kind with a control view answers at least one locator and a `shown` value, so a new control with no locator fails the gate.

## Documentation

- `docs/architecture.adoc`, "Host structure", "Standing rules" (explanation): rule 8 loses its mark in full.
- `docs/contributing.adoc`, "Add a control" (how-to): the step that a control implements `dump`, `shown` and its locator, with the rule that a dump line shows what the user sees and never an internal state.
- `docs/specs.adoc`, "The spec protocol" (reference): unchanged in content; its pointer to where a step is implemented names the kind's file.
- No line in the release notes.

## Examples

No home among the nine apps and no fixture: no app's code changes and no dump changes.

## References

- "Locate every kind of control in a spec, and aim `choose` and `files` at one" (tooling) adds locators; after this issue each is a line in its kind.
- The accessibility area's assertions read a control's role and label; `shown` and `locators` are where a kind states them.
- `roc-native-windows/host/src/spec/` (`plan.rs`, `effects.rs`, `io.rs`) and `roc-native-windows/host/src/view/spec.rs`: the driver's steps live beside the code they drive.
