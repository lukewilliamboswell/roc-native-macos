module token_field_rules {
  const maxEvents: int
  // A token and how many of the same are in front of it.
  type Name = (str, int)
  // What the person did, told by the tokens and not by places. A kept key acts
  // only at its turn, on what the field shows then.
  type Edit = { removed: Set[Name], added: List[str], after: List[Name], before: List[Name], isKey: bool, at: int }
  type State = {
    engineTokens: List[str], committedTokens: List[str], requested: List[str],
    hasUntokenizedText: bool, hasMarkedText: bool, waiting: bool, inDelegate: bool,
    alive: bool, eventsSent: int, phase: str,
    beforeDelegate: List[str], priorEvents: int, keepDraft: bool,
    held: bool, queue: List[Edit], entered: Set[str], undisturbed: bool,
  }
  var state: State

  action init = state' = {
    engineTokens: List("a", "b"), committedTokens: List("a", "b"), requested: List(),
    hasUntokenizedText: false, hasMarkedText: false, waiting: false, inDelegate: false,
    alive: true, eventsSent: 0, phase: "idle",
    beforeDelegate: List(), priorEvents: 0, keepDraft: false,
    held: false, queue: List(), entered: Set(), undisturbed: true,
  }

  val idle = state.alive and state.phase == "idle"
  val canWrite = not(state.hasUntokenizedText or state.hasMarkedText)
  val runs = not(state.held)
  pure def tokensOf(tokens) = tokens.foldl(Set(), (found, token) => found.union(Set(token)))
  pure def splice(base, additions, i) =
    base.slice(0, i).concat(additions).concat(base.slice(i, base.length()))

  pure def names(tokens: List[str]): List[Name] =
    tokens.foldl(List(), (found, token) => found.append((token, found.select(name => name._1 == token).length())))
  pure def edit(shown: List[str], from: int, until: int, added: List[str]): Edit = {
    val all_ = names(shown)
    { removed: all_.slice(from, until).foldl(Set(), (found, name) => found.union(Set(name))), added: added,
      after: if (from > 0) List(all_[from - 1]) else List(),
      before: if (until < all_.length()) List(all_[until]) else List(), isKey: false, at: 0 }
  }
  pure def make(change: Edit, tokens: List[str]): List[str] = {
    val found = names(tokens).foldl({ kept: List(), place: -1, next: -1 }, (sum, name) => {
      val kept = if (change.removed.contains(name)) sum.kept else sum.kept.append(name._1)
      { kept: kept, place: if (change.after == List(name)) kept.length() else sum.place,
        next: if (change.before == List(name)) sum.kept.length() else sum.next }
    })
    splice(found.kept, change.added, if (change.before == List()) found.kept.length() else if (change.after == List()) 0
      else if (found.place >= 0) found.place else if (found.next >= 0) found.next else found.kept.length())
  }
  // What the field shows of the app's tokens and the edits that wait.
  pure def shows(tokens: List[str], queue: List[Edit]): List[str] =
    queue.foldl(tokens, (shown, change) => if (change.isKey) shown else make(change, shown))

  action applyTokens(tokens) = all {
    idle,
    state' = { ...state, engineTokens: tokens,
      committedTokens: if (canWrite) shows(tokens, state.queue) else state.committedTokens,
      waiting: not(canWrite) and shows(tokens, state.queue) != state.committedTokens, undisturbed: false },
  }
  action engineWrites = {
    nondet tokens = Set(List(), List("a"), List("a", "b"), List("b", "a")).oneOf()
    applyTokens(tokens)
  }
  action shouldAdd(tokens, at) = all {
    idle, runs, not(state.hasMarkedText), state.eventsSent < maxEvents,
    state' = { ...state, phase: "adding", inDelegate: true,
      beforeDelegate: state.committedTokens, priorEvents: state.eventsSent, keepDraft: false,
      requested: splice(state.committedTokens, tokens, at), eventsSent: state.eventsSent + 1 },
  }
  action controlTextDidChange(tokens) = all {
    idle, runs, not(state.hasMarkedText), tokens != state.committedTokens, tokens != state.engineTokens,
    state.eventsSent < maxEvents,
    state' = { ...state, phase: "editing", requested: tokens,
      priorEvents: state.eventsSent, keepDraft: state.hasUntokenizedText,
      committedTokens: tokens, eventsSent: state.eventsSent + 1 },
  }
  action answer(tokens, nativeInsertion) = all {
    state.phase == "adding" or state.phase == "editing",
    val adding = state.phase == "adding"
    val committed = if (adding and nativeInsertion) tokens else state.committedTokens
    state' = { ...state, engineTokens: tokens, committedTokens: committed, inDelegate: false, undisturbed: false,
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

  // A click on a row that has not loaded holds back the later input.
  action hold = all {
    idle, runs, not(state.waiting or state.hasUntokenizedText or state.hasMarkedText),
    state' = { ...state, held: true, entered: Set(), undisturbed: true },
  }
  val canWait = idle and state.held and state.queue.length() < 3
    and state.eventsSent + state.queue.length() < maxEvents
  action addWaiting(tokens, at) = all {
    canWait, not(state.waiting),
    state' = { ...state, committedTokens: splice(state.committedTokens, tokens, at), hasUntokenizedText: false,
      queue: state.queue.append(edit(state.committedTokens, at, at, tokens)), entered: state.entered.union(tokensOf(tokens)) },
  }
  action removeWaiting(at) = all {
    canWait, not(state.waiting or state.hasUntokenizedText), at < state.committedTokens.length(),
    state.committedTokens.select(token => token == state.committedTokens[at]).length() == 1,
    state' = { ...state, committedTokens: splice(state.committedTokens.slice(0, at), state.committedTokens.slice(at + 1, state.committedTokens.length()), at),
      queue: state.queue.append(edit(state.committedTokens, at, at + 1, List())),
      entered: state.entered.exclude(Set(state.committedTokens[at])) },
  }
  // A key that would add a token is kept as a key.
  action keepKey(tokens, at) = all {
    canWait, not(state.waiting or state.hasUntokenizedText),
    state' = { ...state, queue: state.queue.append({ ...edit(List(), 0, 0, tokens), isKey: true, at: at }),
      entered: state.entered.union(tokensOf(tokens)) },
  }
  action release = all {
    idle, state.held,
    state' = { ...state, held: false, phase: if (state.queue.length() == 0) "idle" else "draining" },
  }
  def min(a, b) = if (a < b) a else b
  // A key works on the tokens that the field shows, edits behind it included.
  val current = {
    val first = state.queue.head()
    val at = min(first.at, state.committedTokens.length())
    if (first.isKey) edit(state.committedTokens, at, at, first.added) else first
  }
  val isLost = current.added == List()
    and names(state.engineTokens).select(name => current.removed.contains(name)) == List()
  // Each edit has its own turn, which settles the field. One that has nothing
  // left to take out has none.
  action turn(tokens) = all {
    val rest = state.queue.tail()
    state' = { ...state, engineTokens: tokens, requested: if (isLost) state.requested else make(current, state.engineTokens), queue: rest,
      eventsSent: state.eventsSent + (if (isLost) 0 else 1), committedTokens: shows(tokens, rest),
      waiting: false, phase: if (rest.length() == 0) "idle" else "draining" },
  }
  val hasTurn = state.phase == "draining" and state.queue.length() > 0
  action turnAccepts = all { hasTurn, turn(make(current, state.engineTokens)) }
  action turnAnswers(tokens) = all {
    hasTurn, not(isLost), tokens != make(current, state.engineTokens),
    turnDisturbed(tokens),
  }
  action turnDisturbed(tokens) = {
    val rest = state.queue.tail()
    state' = { ...state, engineTokens: tokens, requested: make(current, state.engineTokens), queue: rest,
      eventsSent: state.eventsSent + 1, committedTokens: shows(tokens, rest), undisturbed: false,
      waiting: false, phase: if (rest.length() == 0) "idle" else "draining" }
  }
  action turnRefuses = turnAnswers(state.engineTokens)
  action turnRewrites(tokens) = turnAnswers(tokens)

  action completionsForSubstring(typed) = all {
    idle, not(state.hasUntokenizedText or state.hasMarkedText), typed != "",
    state' = { ...state, hasUntokenizedText: true },
  }
  action mark = all {
    idle, runs, not(state.hasUntokenizedText or state.hasMarkedText),
    state' = { ...state, hasMarkedText: true },
  }
  action controlTextDidEndEditing = all {
    idle, runs, state.hasUntokenizedText or state.hasMarkedText,
    state' = { ...state, hasUntokenizedText: false, hasMarkedText: false,
      committedTokens: state.engineTokens, waiting: false },
  }
  action removeNode = all {
    state.alive, state.phase != "draining",
    state' = { ...state, alive: false, inDelegate: false, waiting: false, phase: "removed",
      held: false, queue: List() },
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
    hold, release, turnAccepts, turnRefuses, turnRewrites(List("a", "b")),
    {
      nondet pending = Set(List("c"), List("x"), List("d", "e")).oneOf()
      nondet at = 0.to(state.committedTokens.length()).oneOf()
      addWaiting(pending, at)
    },
    {
      nondet at = Set(0, 1, 2).oneOf()
      removeWaiting(at)
    },
    {
      nondet pending = Set(List("k"), List("x")).oneOf()
      nondet at = 0.to(state.committedTokens.length()).oneOf()
      keepKey(pending, at)
    },
    completionsForSubstring("draft"), mark, controlTextDidEndEditing, removeNode, removed,
  }

  val invSettledShowsEngine = not(idle and not(state.waiting) and state.queue.length() == 0) or state.engineTokens == state.committedTokens
  val invNothingEntersUnasked = not(state.inDelegate) or state.requested.length() > state.committedTokens.length()
  val pendingEdit = Set("adding", "editing", "correcting").contains(state.phase)
  val invOneChangePerUserChange = state.eventsSent >= 0 and state.eventsSent <= maxEvents
    and (not(pendingEdit) or state.eventsSent == state.priorEvents + 1)
  val invNoWriteInsideDelegate = not(state.inDelegate) or state.committedTokens == state.beforeDelegate
  // The field shows each edit from the moment it is made, on top of what the app has.
  val invWaitingEditsShown = state.waiting or not(idle or state.phase == "draining") or not(canWrite)
    or state.committedTokens == shows(state.engineTokens, state.queue)
  // An app that takes what it hears ends with every token that was entered.
  val invNoTokenLost = not(state.undisturbed and idle and runs and state.queue.length() == 0)
    or state.entered.subseteq(tokensOf(state.engineTokens))
  val invTypedTextKept = (not(state.alive and state.waiting and idle) or not(canWrite))
    and (not(state.keepDraft and pendingEdit) or state.hasUntokenizedText)
  val allInvariants = and {
    invSettledShowsEngine, invNothingEntersUnasked, invOneChangePerUserChange,
    invNoWriteInsideDelegate, invTypedTextKept, invWaitingEditsShown, invNoTokenLost,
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
  run tokensWaitTogetherTest = init.then(hold).then(addWaiting(List("c"), 2)).then(addWaiting(List("d", "e"), 0))
    .expect(allInvariants and state.committedTokens == List("d", "e", "a", "b", "c"))
    .then(release).then(turnAccepts).then(turnAccepts)
    .expect(allInvariants and state.engineTokens == List("d", "e", "a", "b", "c") and state.eventsSent == 2)
  run waitingTokenRefusedTest = init.then(hold).then(addWaiting(List("c"), 2)).then(release).then(turnRefuses)
    .expect(allInvariants and state.committedTokens == List("a", "b"))
  run keyBeforeAWaitingPasteTest = init.then(hold).then(keepKey(List("x"), 2)).then(addWaiting(List("p"), 2))
    .expect(allInvariants and state.committedTokens == List("a", "b", "p"))
    .then(release).then(turnAccepts).expect(allInvariants and state.engineTokens == List("a", "b", "x"))
    .then(turnAccepts).expect(allInvariants and state.engineTokens == List("a", "b", "x", "p"))
  run appWritesWhileTokensWaitTest = init.then(hold).then(addWaiting(List("c"), 1)).then(applyTokens(List("b", "a")))
    .expect(allInvariants and state.committedTokens == List("b", "a", "c"))
    .then(release).then(turnAccepts).expect(allInvariants and state.engineTokens == List("b", "a", "c"))
  run tokenGoneBeforeItsRemovalTest = init.then(hold).then(removeWaiting(1)).then(applyTokens(List("a")))
    .then(release).then(turnAccepts).expect(allInvariants and state.eventsSent == 0 and state.engineTokens == List("a"))
  run removedWhileWaitingTest = init.then(hold).then(addWaiting(List("c"), 2)).then(removeNode)
    .then(removed).expect(allInvariants and state.eventsSent == 0)
  run removedInsideDelegateTest = init.then(shouldAdd(List("c"), 2)).then(removeNode)
    .then(removed).expect(allInvariants and state.eventsSent == 1 and state.committedTokens == List("a", "b"))
}

module token_field {
  import token_field_rules(maxEvents = 24).*
}
