module token_field_rules {
  const maxEvents: int
  type State = {
    engineTokens: List[str], committedTokens: List[str], requested: List[str],
    hasUntokenizedText: bool, hasMarkedText: bool, waiting: bool, inDelegate: bool,
    alive: bool, eventsSent: int, phase: str,
    beforeDelegate: List[str], priorEvents: int, keepDraft: bool,
  }
  var state: State

  action init = state' = {
    engineTokens: List("a", "b"), committedTokens: List("a", "b"), requested: List(),
    hasUntokenizedText: false, hasMarkedText: false, waiting: false, inDelegate: false,
    alive: true, eventsSent: 0, phase: "idle",
    beforeDelegate: List(), priorEvents: 0, keepDraft: false,
  }

  val idle = state.alive and state.phase == "idle"
  val canWrite = not(state.hasUntokenizedText or state.hasMarkedText)
  pure def splice(base, additions, i) =
    base.slice(0, i).concat(additions).concat(base.slice(i, base.length()))

  action applyTokens(tokens) = all {
    idle,
    state' = { ...state, engineTokens: tokens,
      committedTokens: if (canWrite) tokens else state.committedTokens,
      waiting: not(canWrite) and tokens != state.committedTokens },
  }
  action engineWrites = {
    nondet tokens = Set(List(), List("a"), List("a", "b"), List("b", "a")).oneOf()
    applyTokens(tokens)
  }
  action shouldAdd(tokens, at) = all {
    idle, not(state.hasMarkedText), state.eventsSent < maxEvents,
    state' = { ...state, phase: "adding", inDelegate: true,
      beforeDelegate: state.committedTokens, priorEvents: state.eventsSent, keepDraft: false,
      requested: splice(state.committedTokens, tokens, at), eventsSent: state.eventsSent + 1 },
  }
  action controlTextDidChange(tokens) = all {
    idle, not(state.hasMarkedText), tokens != state.committedTokens, tokens != state.engineTokens,
    state.eventsSent < maxEvents,
    state' = { ...state, phase: "editing", requested: tokens,
      priorEvents: state.eventsSent, keepDraft: state.hasUntokenizedText,
      committedTokens: tokens, eventsSent: state.eventsSent + 1 },
  }
  action answer(tokens, nativeInsertion) = all {
    state.phase == "adding" or state.phase == "editing",
    val adding = state.phase == "adding"
    val committed = if (adding and nativeInsertion) tokens else state.committedTokens
    state' = { ...state, engineTokens: tokens, committedTokens: committed, inDelegate: false,
      hasUntokenizedText: state.hasUntokenizedText and not(adding),
      phase: if (committed == tokens) "idle" else "correcting", waiting: committed != tokens },
  }
  action engineAccepts = answer(state.requested, true)
  action engineRefuses = answer(state.engineTokens, false)
  action engineRewrites(tokens, nativeInsertion) = answer(tokens, nativeInsertion)
  action reconcile = all {
    state.alive, state.phase == "correcting", not(state.inDelegate or state.hasMarkedText),
    state' = { ...state, committedTokens: state.engineTokens, waiting: false, phase: "idle" },
  }
  action completionsForSubstring(typed) = all {
    idle, not(state.hasUntokenizedText or state.hasMarkedText), typed != "",
    state' = { ...state, hasUntokenizedText: true },
  }
  action mark = all {
    idle, not(state.hasUntokenizedText or state.hasMarkedText),
    state' = { ...state, hasMarkedText: true },
  }
  action controlTextDidEndEditing = all {
    idle, state.hasUntokenizedText or state.hasMarkedText,
    state' = { ...state, hasUntokenizedText: false, hasMarkedText: false,
      committedTokens: state.engineTokens, waiting: false },
  }
  action removeNode = all {
    state.alive,
    state' = { ...state, alive: false, inDelegate: false, waiting: false, phase: "removed" },
  }
  action removed = all { not(state.alive), state' = state }

  action step = any {
    engineWrites,
    {
      nondet pending = Set(List("c"), List("x"), List("a"), List("c", "d", "e")).oneOf()
      nondet at = 0.to(state.committedTokens.length()).oneOf()
      shouldAdd(pending, at)
    },
    {
      nondet edit = Set(List(), List("a"), List("b"), List("b", "a"), List("a", "b")).oneOf()
      controlTextDidChange(edit)
    },
    engineAccepts, engineRefuses, engineRewrites(List("a", "b"), false), reconcile,
    completionsForSubstring("draft"), mark, controlTextDidEndEditing, removeNode, removed,
  }

  val invSettledShowsEngine = not(idle and not(state.waiting)) or state.engineTokens == state.committedTokens
  val invNothingEntersUnasked = not(state.inDelegate) or state.requested.length() > state.committedTokens.length()
  val pendingEdit = Set("adding", "editing", "correcting").contains(state.phase)
  val invOneChangePerUserChange = state.eventsSent >= 0 and state.eventsSent <= maxEvents
    and (not(pendingEdit) or state.eventsSent == state.priorEvents + 1)
  val invNoWriteInsideDelegate = not(state.inDelegate) or state.committedTokens == state.beforeDelegate
  val invTypedTextKept = (not(state.alive and state.waiting and idle) or not(canWrite))
    and (not(state.keepDraft and pendingEdit) or state.hasUntokenizedText)
  val allInvariants = and {
    invSettledShowsEngine, invNothingEntersUnasked, invOneChangePerUserChange,
    invNoWriteInsideDelegate, invTypedTextKept,
  }

  run addAcceptedTest = init.then(shouldAdd(List("c"), 2)).then(engineAccepts)
    .expect(allInvariants and state.committedTokens == List("a", "b", "c"))
  run addRefusedTest = init.then(shouldAdd(List("c"), 2)).then(engineRefuses)
    .expect(allInvariants and state.committedTokens == List("a", "b"))
  run addRewrittenTest = init.then(shouldAdd(List("c"), 2)).then(engineRewrites(List("C"), false))
    .then(reconcile).expect(allInvariants and state.committedTokens == List("C"))
  run duplicateDroppedTest = init.then(shouldAdd(List("a"), 2)).then(engineRefuses)
    .expect(allInvariants and state.eventsSent == 1)
  run pasteThreeTest = init.then(shouldAdd(List("c", "d", "e"), 1))
    .then(engineRewrites(List("a", "c", "e", "b"), true))
    .expect(allInvariants and state.committedTokens == List("a", "c", "e", "b"))
  run removeAcceptedTest = init.then(controlTextDidChange(List("a"))).then(engineAccepts)
    .expect(allInvariants and state.committedTokens == List("a"))
  run removeRefusedIsWrittenBackTest = init.then(completionsForSubstring("draft"))
    .then(controlTextDidChange(List("a"))).then(engineRefuses).then(reconcile)
    .expect(allInvariants and state.committedTokens == List("a", "b") and state.hasUntokenizedText)
  run moveTest = init.then(controlTextDidChange(List("b", "a"))).then(engineAccepts)
    .expect(allInvariants and state.committedTokens == List("b", "a"))
  run appSortsOnAddTest = init.then(shouldAdd(List("c"), 0)).then(engineRewrites(List("a", "b", "c"), false))
    .then(reconcile).expect(allInvariants and state.committedTokens == List("a", "b", "c"))
  run engineWriteWaitsForTypingTest = init.then(completionsForSubstring("draft")).then(applyTokens(List("b")))
    .expect(allInvariants and state.waiting and state.hasUntokenizedText and state.committedTokens == List("a", "b"))
    .then(controlTextDidEndEditing).expect(allInvariants and state.committedTokens == List("b"))
  run removedWhileTypingTest = init.then(completionsForSubstring("draft")).then(removeNode)
    .then(removed).expect(allInvariants and state.eventsSent == 0)
  run removedInsideDelegateTest = init.then(shouldAdd(List("c"), 2)).then(removeNode)
    .then(removed).expect(allInvariants and state.eventsSent == 1 and state.committedTokens == List("a", "b"))
}

module token_field {
  import token_field_rules(maxEvents = 24).*
}
