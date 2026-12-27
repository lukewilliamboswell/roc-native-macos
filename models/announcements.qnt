module announcements_rules {
  pure val ids = Set(1, 2)
  pure val texts = Set("Ready", "Done", " ")
  pure val sequences = Set(0, 1, 2)
  pure val kinds = Set("statusText", "announce")
  pure val levels = Set("quiet", "polite", "assertive")

  type Elem = {
    mounted: bool, kind: str, generation: int, mounting: bool,
    seq: int, lastSeq: int, text: str, previousText: str, politeness: str,
    spoken: Set[int],
  }
  type Message = { element: int, generation: int, kind: str, seq: int, text: str, politeness: str }
  type State = {
    elements: int -> Elem, generation: int, queue: List[int], posted: List[Message],
    delivered: List[Message], atFlush: int -> Elem,
  }

  var state: State

  pure val absent: Elem = {
    mounted: false, kind: "statusText", generation: 0, mounting: false,
    seq: 0, lastSeq: 0, text: "", previousText: "", politeness: "polite", spoken: Set(),
  }
  pure val empty = ids.mapBy(_ => absent)
  pure def replaceElem(s, element, e) = { ...s, elements: s.elements.set(element, e) }
  pure def queued(s, element) =
    if (s.queue.indices().exists(i => s.queue[i] == element)) s else { ...s, queue: s.queue.append(element) }
  pure def keep(items, pred) = items.foldl(List(), (out, entry) => if (pred(entry)) out.append(entry) else out)
  pure def nonblank(text) = text != "" and text != " "

  action init = state' = {
    elements: empty, generation: 0, queue: [], posted: [], delivered: [], atFlush: empty,
  }

  action mount(element, kind) = all {
    not(state.elements.get(element).mounted),
    state' = queued(replaceElem({ ...state, generation: state.generation + 1 }, element,
      { ...absent, mounted: true, mounting: true, generation: state.generation + 1, kind: kind }), element),
  }

  action setText(element, text) = {
    val e = state.elements.get(element)
    val updated = replaceElem(state, element, { ...e, text: text })
    all { e.mounted, state' = if (e.kind == "statusText" and e.text != text) queued(updated, element) else updated }
  }

  action setSeq(element, seq) = {
    val e = state.elements.get(element)
    val updated = replaceElem(state, element, { ...e, seq: seq })
    all { e.mounted, e.kind == "announce", state' = if (e.seq != seq) queued(updated, element) else updated }
  }

  action setPoliteness(element, level) = {
    val e = state.elements.get(element)
    all {
      e.mounted,
      level != "quiet" or e.kind == "statusText",
      state' = replaceElem(state, element, { ...e, politeness: level }),
    }
  }

  action forget(element) = all {
    state.elements.get(element).mounted,
    state' = replaceElem({ ...state, queue: keep(state.queue, id => id != element) }, element, absent),
  }

  pure def changed(e) =
    if (e.kind == "statusText") not(e.mounting) and e.text != e.previousText
    else (e.mounting or e.seq != e.lastSeq) and not(e.spoken.contains(e.seq))

  action endBatch = {
    val ready = keep(state.queue, id => {
      val e = state.elements.get(id)
      e.mounted and changed(e) and e.politeness != "quiet" and nonblank(e.text)
    })
    val messages = ready.foldl(List(), (out, id) => {
      val e = state.elements.get(id)
      out.append({ element: id, generation: e.generation, kind: e.kind, seq: e.seq, text: e.text, politeness: e.politeness })
    })
    val settled = state.queue.foldl(state.elements, (elements, id) => {
      val e = elements.get(id)
      val spoken = if (e.kind == "announce" and ready.indices().exists(i => ready[i] == id)) e.spoken.union(Set(e.seq)) else e.spoken
      elements.set(id, { ...e, mounting: false, lastSeq: e.seq, previousText: e.text, spoken: spoken })
    })
    state' = { ...state, elements: settled, queue: [], posted: state.posted.concat(messages),
      delivered: messages, atFlush: state.elements }
  }

  action reload = state' = { ...state, elements: empty, queue: [] }

  action step = any {
    nondet element = ids.oneOf()
    nondet kind = kinds.oneOf()
    mount(element, kind),
    nondet element = ids.oneOf()
    nondet text = texts.oneOf()
    setText(element, text),
    nondet element = ids.oneOf()
    nondet seq = sequences.oneOf()
    setSeq(element, seq),
    nondet element = ids.oneOf()
    nondet level = levels.oneOf()
    setPoliteness(element, level),
    nondet element = ids.oneOf()
    forget(element),
    endBatch, reload,
  }

  val invOncePerTurn = ids.forall(id => keep(state.delivered, message => message.element == id).length() <= 1)
  val invFinalValues = state.delivered.indices().forall(i => {
    val message = state.delivered[i]
    val e = state.atFlush.get(message.element)
    message.text == e.text and message.politeness == e.politeness
  })
  val invSilentMount = state.delivered.indices().forall(i => {
    val message = state.delivered[i]
    message.kind != "statusText" or not(state.atFlush.get(message.element).mounting)
  })
  val invNoEmpty = state.posted.indices().forall(i => nonblank(state.posted[i].text))
  val invSeqOnce = state.posted.indices().forall(i => {
    val message = state.posted[i]
    message.kind != "announce" or
      keep(state.posted, other => other.generation == message.generation and other.seq == message.seq).length() == 1
  })
  val invNothingAfterForget = state.delivered.indices().forall(i => state.atFlush.get(state.delivered[i].element).mounted)
  val allInvariants = and { invOncePerTurn, invFinalValues, invSilentMount, invNoEmpty, invSeqOnce, invNothingAfterForget }

  action eventReady = mount(1, "announce").then(endBatch)
  run seqBeforeTextTest = init.then(eventReady).then(setSeq(1, 1)).then(setText(1, "Done"))
    .then(endBatch).expect(allInvariants and state.posted.length() == 1 and state.posted[0].text == "Done")
  run textBeforeSeqTest = init.then(eventReady).then(setText(1, "Done")).then(setSeq(1, 1))
    .then(endBatch).expect(allInvariants and state.posted.length() == 1 and state.posted[0].text == "Done")
  run changedTwiceTest = init.then(mount(1, "statusText")).then(endBatch)
    .then(setText(1, "Ready")).then(setPoliteness(1, "assertive")).then(setText(1, "Done")).then(endBatch)
    .expect(allInvariants and state.posted.length() == 1 and state.posted[0].text == "Done" and state.posted[0].politeness == "assertive")
  run mountWithMessageTest = init.then(mount(1, "statusText")).then(setText(1, "Ready"))
    .then(mount(2, "announce")).then(setText(2, "Done")).then(endBatch)
    .expect(allInvariants and state.posted.length() == 1 and state.posted[0].element == 2)
  run forgetInSameBatchTest = init.then(mount(1, "announce")).then(setText(1, "Ready"))
    .then(forget(1)).then(endBatch).expect(allInvariants and state.posted.length() == 0)
  run quietTest = init.then(mount(1, "statusText")).then(endBatch).then(setText(1, "Ready"))
    .then(setPoliteness(1, "quiet")).then(endBatch).then(setPoliteness(1, "polite")).then(endBatch)
    .expect(allInvariants and state.posted.length() == 0)
}

module announcements {
  import announcements_rules.*
}
