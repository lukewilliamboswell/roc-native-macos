// TextEditing in host/elements/TextEditing.swift.
// This model uses ASCII buffers. Swift tests cover Unicode range conversion.
module text_field_rules {
  const textLengths: str -> int
  const markedText: str -> str
  const commits: str -> Set[str]
  const maxOffset: int

  type Range = { start: int, end: int }
  type Buffer = { text: str, selection: Range }
  type Event = { name: str, buffer: Buffer }
  type State = {
    valueAttr: str, selectionAttr: Range, editorText: str, editorSel: Range,
    hasMarkedText: bool, editing: bool, told: Buffer, waiting: bool,
    pendingReconcile: bool, eventsSent: int, event: Event, awaitingEngine: bool,
    alive: bool, beforeMark: Buffer, markedBuffer: Buffer,
    eventsAtMark: int, writesAtMark: int, writes: int, deferredWrite: bool,
    nativeEditPending: bool, editId: int, sentEditId: int, duplicateEdit: bool, sentComposing: bool,
  }

  var state: State

  pure def caret(offset: int): Range = { start: offset, end: offset }
  pure def buffer(text: str, selection: Range): Buffer = { text: text, selection: selection }
  pure val empty = buffer("", caret(0))
  pure def smaller(a, b) = if (a < b) a else b
  pure def rangeFor(bound, selection) = {
    start: smaller(bound, smaller(selection.start, selection.end)),
    end: smaller(bound, if (selection.start > selection.end) selection.start else selection.end),
  }
  def endOf(text) = caret(textLengths.get(text))
  def target(s) = buffer(s.valueAttr, rangeFor(textLengths.get(s.valueAttr), s.selectionAttr))
  val visible = buffer(state.editorText, state.editorSel)
  val hostCanApply = state.alive and not(state.awaitingEngine)
    and not(state.nativeEditPending)
  val userCanAct = state.alive and state.editing and not(state.awaitingEngine)
    and not(state.pendingReconcile) and not(state.hasMarkedText)

  action init = state' = {
    valueAttr: "", selectionAttr: caret(0), editorText: "", editorSel: caret(0),
    hasMarkedText: false, editing: false, told: empty, waiting: false,
    pendingReconcile: false, eventsSent: 0, event: { name: "", buffer: empty },
    awaitingEngine: false, alive: true, beforeMark: empty, markedBuffer: empty,
    eventsAtMark: 0, writesAtMark: 0, writes: 0, deferredWrite: false,
    nativeEditPending: false, editId: 0, sentEditId: 0, duplicateEdit: false, sentComposing: false,
  }

  action applyValue(value) = all {
    hostCanApply,
    state' = { ...state, valueAttr: value, pendingReconcile: true },
  }
  action applySelection(selection) = all {
    hostCanApply,
    state' = { ...state, selectionAttr: selection, pendingReconcile: true },
  }
  action engineWrites(value, selection) = all {
    hostCanApply,
    state' = { ...state, valueAttr: value, selectionAttr: selection, pendingReconcile: true },
  }
  action reconcile = all {
    hostCanApply, state.pendingReconcile,
    state' = if (state.hasMarkedText) {
      ...state, waiting: true, pendingReconcile: false, deferredWrite: true,
    } else {
      val settled = target(state)
      val selection = if (state.editing) settled.selection else caret(0)
      { ...state, editorText: settled.text, editorSel: selection,
        told: buffer(settled.text, selection), waiting: false, pendingReconcile: false,
        deferredWrite: false, writes: state.writes + (if (state.editorText == settled.text) 0 else 1) }
    },
  }

  action beginEditing = all {
    state.alive, not(state.editing), not(state.pendingReconcile),
    val selection = target(state).selection
    state' = { ...state, editing: true, editorSel: selection,
      told: buffer(state.editorText, selection) },
  }
  action endEditing = all {
    userCanAct, not(state.waiting), state.editorText == state.told.text,
    state' = { ...state, editing: false, editorSel: caret(0),
      told: buffer(state.editorText, caret(0)) },
  }

  action userChangesText(text) = all {
    userCanAct, state.editorText == state.told.text, text != state.editorText,
    state' = { ...state, editorText: text, editorSel: endOf(text), nativeEditPending: true, editId: state.editId + 1 },
  }
  pure def send(s, name, reported) = {
    ...s, event: { name: name, buffer: reported }, eventsSent: s.eventsSent + 1,
    told: reported, awaitingEngine: true, pendingReconcile: true,
    sentComposing: s.sentComposing or s.hasMarkedText,
    duplicateEdit: s.duplicateEdit or (name == "edit" and s.sentEditId == s.editId),
    sentEditId: if (name == "edit") s.editId else s.sentEditId,
  }
  action controlTextDidChange = all {
    state.alive, state.editing, not(state.awaitingEngine), not(state.pendingReconcile),
    state' = if (state.hasMarkedText or state.editorText == state.told.text) state
      else send({ ...state, nativeEditPending: false }, "edit", visible),
  }
  action selectionDidChange(selection) = all {
    state.alive, state.editing, not(state.awaitingEngine), not(state.pendingReconcile),
    val selectionRange = rangeFor(textLengths.get(state.editorText), selection)
    val moved = { ...state, editorSel: selectionRange }
    state' = if (state.hasMarkedText) state
      else if (state.editorText == state.told.text and selectionRange != state.told.selection)
        send(moved, "select", buffer(state.editorText, selectionRange))
      else moved,
  }
  action engineAccepts = all {
    state.awaitingEngine,
    state' = { ...state, awaitingEngine: false,
      valueAttr: state.told.text, selectionAttr: state.told.selection },
  }
  action engineRewrites(rewrittenValue, rewrittenSelection) = all {
    state.awaitingEngine,
    buffer(rewrittenValue, rangeFor(textLengths.get(rewrittenValue), rewrittenSelection)) != state.told,
    buffer(rewrittenValue, rewrittenSelection) != buffer(state.valueAttr, state.selectionAttr),
    state' = { ...state, awaitingEngine: false,
      valueAttr: rewrittenValue, selectionAttr: rewrittenSelection },
  }
  action engineIgnores = all {
    state.awaitingEngine,
    state' = { ...state, awaitingEngine: false },
  }

  action setMarkedText = all {
    userCanAct, state.editorText == state.told.text, state.editorSel == endOf(state.editorText),
    val text = markedText.get(state.editorText)
    state' = { ...state, hasMarkedText: true, beforeMark: visible, waiting: true,
      markedBuffer: buffer(text, endOf(text)), editorText: text, editorSel: endOf(text),
      eventsAtMark: state.eventsSent, writesAtMark: state.writes },
  }
  action unmarkText(committedText) = all {
    state.alive, state.hasMarkedText, not(state.pendingReconcile),
    commits.get(state.beforeMark.text).contains(committedText),
    val committed = buffer(committedText, endOf(committedText))
    val unmarked = { ...state, hasMarkedText: false, editorText: committedText,
      editorSel: committed.selection, editId: state.editId + 1 }
    state' = send(unmarked, "edit", committed),
  }
  action cancelMarkedText = all {
    state.alive, state.hasMarkedText, not(state.pendingReconcile),
    state' = { ...state, hasMarkedText: false, editorText: state.beforeMark.text,
      editorSel: state.beforeMark.selection, pendingReconcile: state.waiting },
  }
  action removeNode = all {
    state.alive, state.hasMarkedText, state.deferredWrite, not(state.pendingReconcile),
    state' = { ...state, alive: false, hasMarkedText: false, editing: false,
      waiting: false, pendingReconcile: false, deferredWrite: false },
  }
  action removed = all { not(state.alive), state' = state }

  val values = markedText.keys()
  val ranges = Set(caret(0), caret(1), caret(2), caret(maxOffset),
    { start: 0, end: 2 }, { start: maxOffset, end: 1 })
  action step = any {
    nondet value = values.oneOf()
    applyValue(value),
    nondet selection = ranges.oneOf()
    applySelection(selection),
    reconcile,
    nondet text = values.oneOf()
    userChangesText(text),
    controlTextDidChange,
    engineAccepts,
    nondet rewrittenValue = values.oneOf()
    nondet rewrittenSelection = ranges.oneOf()
    engineRewrites(rewrittenValue, rewrittenSelection),
    engineIgnores,
    nondet movedSelection = ranges.oneOf()
    selectionDidChange(movedSelection),
    setMarkedText,
    nondet committedText = values.oneOf()
    unmarkText(committedText),
    cancelMarkedText,
    beginEditing,
    endEditing,
    nondet writtenValue = values.oneOf()
    nondet writtenSelection = ranges.oneOf()
    engineWrites(writtenValue, writtenSelection),
    removeNode,
    removed,
  }

  val invNoWriteWhileMarked = not(state.hasMarkedText)
    or (visible == state.markedBuffer and state.writes == state.writesAtMark)
  val invSettledShowsEngine = not(state.alive) or state.hasMarkedText or state.pendingReconcile
    or state.nativeEditPending
    or (state.editorText == state.valueAttr and (not(state.editing) or visible == target(state)))
  val invNoComposingTextSent = not(state.sentComposing)
    and (not(state.hasMarkedText) or state.eventsSent == state.eventsAtMark)
  val invOneEventPerEdit = not(state.duplicateEdit)
  val invWaitingNeverDropped = not(state.deferredWrite)
    or (state.waiting and (state.hasMarkedText or state.pendingReconcile))
  val allInvariants = and {
    invNoWriteWhileMarked, invSettledShowsEngine, invNoComposingTextSent,
    invOneEventPerEdit, invWaitingNeverDropped,
  }

  action ready = init.then(engineWrites("ab", caret(2))).then(reconcile).then(beginEditing)
  action typed = userChangesText("abc").then(controlTextDidChange)
  action pendingClear = setMarkedText.then(controlTextDidChange).then(selectionDidChange(caret(1)))
    .then(engineWrites("", caret(0))).then(reconcile)
  run acceptedEditWritesNothingTest = ready.then(typed).then(engineAccepts).then(reconcile)
    .then(controlTextDidChange)
    .expect(visible == buffer("abc", caret(3)) and state.eventsSent == 1 and state.writes == 1 and allInvariants)
  run rewriteSetsCaretTest = ready.then(typed).then(engineRewrites("abcd", caret(1))).then(reconcile)
    .expect(visible == buffer("abcd", caret(1)) and state.eventsSent == 1 and state.writes == 2 and allInvariants)
  run ignoredEditSnapsBackTest = ready.then(typed).then(engineIgnores).then(reconcile)
    .expect(visible == buffer("ab", caret(2)) and state.eventsSent == 1 and state.writes == 2 and allInvariants)
  run selectionBeforeValueInBatchTest = ready.then(applySelection(caret(4))).then(applyValue("abcd"))
    .expect(visible == buffer("ab", caret(2))).then(reconcile)
    .expect(visible == buffer("abcd", caret(4)) and state.eventsSent == 0 and allInvariants)
  run caretMoveCorrectedByAppTest = ready.then(selectionDidChange(caret(0))).then(engineIgnores).then(reconcile)
    .expect(visible == buffer("ab", caret(2)) and state.eventsSent == 1 and state.event.name == "select" and allInvariants)
  run writeWaitsForCompositionTest = ready.then(pendingClear)
    .expect(state.hasMarkedText and state.waiting and visible == buffer("ab~", caret(3)) and state.eventsSent == 0 and allInvariants)
  run commitIsHeardBeforeWaitingWriteTest = ready.then(pendingClear).then(unmarkText("abc"))
    .expect(state.awaitingEngine and state.waiting and state.event == { name: "edit", buffer: buffer("abc", caret(3)) })
    .then(engineAccepts).then(reconcile)
    .expect(visible == buffer("abc", caret(3)) and state.eventsSent == 1 and not(state.waiting) and allInvariants)
  run cancelledCompositionAppliesWaitingWriteTest = ready.then(pendingClear).then(cancelMarkedText)
    .expect(state.waiting and not(state.hasMarkedText) and state.eventsSent == 0).then(reconcile)
    .expect(visible == empty and not(state.waiting) and state.eventsSent == 0 and allInvariants)
  run timerWriteWhileEditingTest = ready.then(engineWrites("a", caret(0))).then(reconcile)
    .expect(state.editing and visible == buffer("a", caret(0)) and state.eventsSent == 0 and allInvariants)
  run removedWhileComposingTest = ready.then(pendingClear).then(removeNode)
    .expect(not(state.alive) and not(state.editing) and not(state.waiting) and state.eventsSent == 0 and allInvariants)
}

module text_field {
  import text_field_rules(
    textLengths = Map("" -> 0, "a" -> 1, "ab" -> 2, "abc" -> 3, "abcd" -> 4,
      "~" -> 1, "a~" -> 2, "ab~" -> 3, "abc~" -> 4, "abcd~" -> 5),
    markedText = Map("" -> "~", "a" -> "a~", "ab" -> "ab~", "abc" -> "abc~", "abcd" -> "abcd~"),
    commits = Map("" -> Set("a", "ab", "abc", "abcd"), "a" -> Set("ab", "abc", "abcd"),
      "ab" -> Set("abc", "abcd"), "abc" -> Set("abcd"), "abcd" -> Set()),
    maxOffset = 5,
  ).*
}
