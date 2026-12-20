// MediaQueries in host/core/MediaQueries.swift. Each action is on the main actor.
module media_queries_rules {
  const QUERY_COUNT: int
  const ID_COUNT: int

  pure val queries = 0.to(QUERY_COUNT - 1)
  pure val ids = 0.to(ID_COUNT - 1)
  pure val unknown = QUERY_COUNT

  type Sub = { query: int, lastSent: bool }
  type Update = { id: int, matches: bool }
  type State = {
    settings: int -> bool, booted: int -> bool, subs: int -> Sub, inFlight: bool,
    first: Set[int], sent: List[Update], previous: int -> bool, firstSent: Set[int],
    sample: List[bool], refused: bool
  }
  var state: State

  action init = state' = {
    settings: Map(), booted: Map(), subs: Map(), inFlight: false, first: Set(),
    sent: List(), previous: Map(), firstSent: Set(), sample: List(), refused: false,
  }

  pure def clearOutput(s: State): State = {
    ...s, sent: List(), previous: Map(), firstSent: Set(), sample: List(), refused: false,
  }

  pure def reset(s: State, settings: int -> bool): State = {
    ...clearOutput(s), settings: settings, booted: settings, subs: Map(), inFlight: false, first: Set(),
  }

  action boot = all {
    state.booted.keys().size() == 0,
    state' = reset(state, queries.mapBy(_ => false)),
  }

  action subscribe(id, query) = {
    val s = clearOutput(state)
    all {
      not(id.in(s.subs.keys())),
      state' = if (query.in(s.booted.keys()))
        { ...s, subs: s.subs.put(id, { query: query, lastSent: s.booted.get(query) }),
          first: s.first.union(Set(id)),
          inFlight: s.inFlight or s.booted.get(query) != s.settings.get(query) }
        else { ...s, refused: true },
    }
  }

  action cancelEffect(id) = {
    val s = clearOutput(state)
    state' = { ...s, subs: s.subs.keys().exclude(Set(id)).mapBy(k => s.subs.get(k)),
               first: s.first.exclude(Set(id)) }
  }

  action settingChanged(query) = {
    val s = clearOutput(state)
    all {
      query.in(s.settings.keys()),
      state' = { ...s, settings: s.settings.set(query, not(s.settings.get(query))), inFlight: true },
    }
  }

  action deliverChange = {
    val s = clearOutput(state)
    val changed = s.subs.keys().filter(id => {
      val sub = s.subs.get(id)
      sub.lastSent != s.settings.get(sub.query)
    })
    val ordered = ids.fold(List(), (acc, id) =>
      if (id.in(changed)) acc.append({ id: id, matches: s.settings.get(s.subs.get(id).query) }) else acc)
    state' = if (s.inFlight) {
      ...s, inFlight: false, sent: ordered,
      firstSent: s.first.intersect(changed), first: s.first.exclude(changed),
      previous: changed.mapBy(id => s.subs.get(id).lastSent),
      subs: s.subs.keys().mapBy(id => {
        val sub = s.subs.get(id)
        { ...sub, lastSent: s.settings.get(sub.query) }
      }),
    } else s
  }

  action environment(id) = {
    val s = clearOutput(state)
    all {
      id.in(ids), not(s.booted.keys().size() == 0),
      state' = { ...s, sample: queries.fold(List(), (out, q) => out.append(s.settings.get(q))) },
    }
  }

  action reload = all {
    not(state.booted.keys().size() == 0),
    state' = reset(state, state.settings),
  }

  action cancelAll = state' = { ...clearOutput(state), subs: Map(), first: Set(), inFlight: false }

  action step = any {
    boot,
    nondet id = ids.oneOf()
    nondet query = queries.union(Set(unknown)).oneOf()
    subscribe(id, query),
    nondet id = ids.oneOf()
    cancelEffect(id),
    nondet query = queries.oneOf()
    settingChanged(query),
    deliverChange,
    nondet id = ids.oneOf()
    environment(id),
    reload,
    cancelAll,
  }

  val invNoAnswerAfterCancel = state.sent.indices().forall(i => state.sent[i].id.in(state.subs.keys()))
  val invNoRepeat = state.sent.indices().forall(i => {
    val update = state.sent[i]
    update.matches != state.previous.get(update.id)
  })
  val invFirstChangeDiffersFromBoot = state.sent.indices().forall(i => {
    val update = state.sent[i]
    update.id.in(state.firstSent) implies update.matches != state.booted.get(state.subs.get(update.id).query)
  })
  val invCurrentAtRest = not(state.inFlight) implies state.subs.keys().forall(id => {
    val sub = state.subs.get(id)
    sub.lastSent == state.settings.get(sub.query)
  })
  val invUndeclaredRefused = state.subs.keys().forall(id => state.subs.get(id).query.in(state.booted.keys()))
    and (state.refused implies state.sent.length() == 0)
  val allInvariants = and {
    invNoAnswerAfterCancel, invNoRepeat, invFirstChangeDiffersFromBoot, invCurrentAtRest, invUndeclaredRefused,
  }

  run toggleTwiceBeforeDeliveryTest = init.then(boot).then(subscribe(0, 0))
    .then(settingChanged(0)).then(settingChanged(0)).then(deliverChange)
    .expect(state.sent == List() and allInvariants)

  run changeRacesCancelTest = init.then(boot).then(subscribe(0, 0))
    .then(settingChanged(0)).then(cancelEffect(0)).then(deliverChange)
    .expect(state.sent == List() and allInvariants)

  run changeDuringReloadTest = init.then(boot).then(subscribe(0, 0)).then(settingChanged(0))
    .then(reload).then(subscribe(0, 0)).then(deliverChange)
    .expect(state.sent == List() and state.booted.get(0) and allInvariants)

  run changeBetweenBootAndSubscribeTest = init.then(boot).then(settingChanged(0)).then(deliverChange)
    .then(subscribe(0, 0)).then(deliverChange)
    .expect(state.sent == List({ id: 0, matches: true }) and allInvariants)

  run twoSubsOneQueryTest = init.then(boot).then(subscribe(1, 0)).then(subscribe(0, 0))
    .then(settingChanged(0)).then(deliverChange)
    .expect(state.sent == List({ id: 0, matches: true }, { id: 1, matches: true }) and allInvariants)

  run environmentAfterChangeTest = init.then(boot).then(settingChanged(1)).then(environment(0))
    .expect(state.sample == List(false, true, false) and allInvariants)
}

module media_queries {
  import media_queries_rules(QUERY_COUNT = 3, ID_COUNT = 4).*
}
