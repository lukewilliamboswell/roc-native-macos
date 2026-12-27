// Grant boot, registration and dispatch. HTTP redirects use the same pure
// origin rule; the transfer queue only reads the sealed snapshot.
module grants {
  type Phase = Unsealed | Sealing | Sealed | Refused
  type Reply = Done | WrongContext | RunHandler | Hold | Deny | Stop
  type Table = { features: Set[int], variant: bool }

  pure val featureIds = Set(1, 2, 3, 4, 5, 6)
  pure val empty = { features: Set(), variant: false }

  var state: {
    phase: Phase, table: Table, registered: Set[int], first: Table,
    firstRegistered: Set[int], sealingActive: bool, stopped: bool,
    windows: int, declarations: int, workers: int, reply: Reply,
    outcomes: int -> Reply
  }

  action init = state' = {
    phase: Unsealed, table: empty, registered: Set(), first: empty,
    firstRegistered: Set(), sealingActive: false, stopped: false,
    windows: 0, declarations: 0, workers: 0, reply: Done,
    outcomes: Map(3 -> Done, 1 -> Done, 8 -> Done, 999 -> Done)
  }

  action seal(features) = all {
    not(state.stopped) and state.phase == Unsealed,
    state' = { ...state, phase: Sealing, table: { features: features, variant: false },
      sealingActive: true, reply: Done }
  }

  action refuse = all {
    not(state.stopped) and state.phase == Unsealed,
    state' = { ...state, phase: Refused, stopped: true, reply: Stop }
  }

  action registerService(feature) = all {
    not(state.stopped) and state.sealingActive,
    state.table.features.contains(feature) and not(state.registered.contains(feature)),
    state' = { ...state, registered: state.registered.union(Set(feature)), reply: Done }
  }

  action finish = all {
    not(state.stopped) and state.sealingActive and state.registered == state.table.features,
    state' = { ...state, phase: Sealed, first: state.table, firstRegistered: state.registered,
      sealingActive: false, reply: Done }
  }

  action registerAfterSeal(feature) = all {
    featureIds.contains(feature) and not(state.stopped) and state.phase == Sealed,
    state' = { ...state, stopped: true, reply: Stop }
  }

  action registerFromWorker(feature) = all {
    featureIds.contains(feature) and not(state.stopped),
    state' = { ...state, reply: WrongContext }
  }

  action openWindow = all {
    not(state.stopped) and state.phase == Sealed and state.windows < state.declarations,
    state' = { ...state, windows: state.windows + 1, reply: Done }
  }

  action readDeclarations(hasWorkers) = all {
    not(state.stopped) and state.phase == Sealed,
    state' = if (hasWorkers and not(state.table.features.contains(2)))
      { ...state, stopped: true, reply: Stop }
      else { ...state, declarations: state.declarations + 1, reply: Done }
  }

  action startWorker = all {
    not(state.stopped) and state.phase == Sealed and state.declarations > 0,
    state.table.features.contains(2),
    state' = { ...state, workers: state.workers + 1, reply: Done }
  }

  action reload(changed) = all {
    not(state.stopped) and state.windows > 0,
    val candidate = if (not(changed)) state.table
      else if (state.table.features.contains(1)) { ...state.table, variant: true }
      else { ...state.table, features: state.table.features.union(Set(1)) }
    state' = if (candidate == state.table) { ...state, reply: Done }
      else { ...state, stopped: true, reply: Stop }
  }

  pure def dispatchOutcome(features, kind, held) =
    if (kind == 1 and not(features.contains(1))) Deny
    else if ((kind == 8 and not(features.contains(2))) or kind == 999) Stop
    else if (held) Hold
    else RunHandler

  action dispatch(kind, held) = all {
    not(state.stopped) and state.windows > 0,
    val decision = dispatchOutcome(state.table.features, kind, held)
    state' = { ...state, reply: decision, outcomes: state.outcomes.set(kind, decision),
      stopped: decision == Stop }
  }

  action done = all { state.stopped, state' = state }

  action step = any {
    nondet features = featureIds.powerset().oneOf()
    seal(features),
    refuse,
    nondet registerFeature = featureIds.oneOf()
    registerService(registerFeature),
    finish,
    nondet closedFeature = featureIds.oneOf()
    registerAfterSeal(closedFeature),
    nondet workerFeature = featureIds.oneOf()
    registerFromWorker(workerFeature),
    openWindow,
    nondet hasWorkers = Set(false, true).oneOf()
    readDeclarations(hasWorkers),
    startWorker,
    nondet changed = Set(false, true).oneOf()
    reload(changed),
    nondet kind = Set(3, 1, 8, 999).oneOf()
    nondet held = Set(false, true).oneOf()
    dispatch(kind, held),
    done
  }

  val invSealedBeforeFirstWindow = state.phase != Sealed implies
    (state.windows == 0 and state.declarations == 0 and state.workers == 0)
  val invWriteOnce = state.phase == Sealed implies
    (state.table == state.first and state.registered == state.firstRegistered)
  val invRegisterOnlyDuringSeal = and {
    state.sealingActive == (state.phase == Sealing),
    state.registered.subseteq(state.table.features),
    not(state.sealingActive) implies state.registered == state.table.features
  }
  val invReloadCannotWiden = state.windows > 0 implies state.table == state.first
  val invCheckBeforeHandler = and {
    not(state.table.features.contains(1)) implies Set(Done, Deny).contains(state.outcomes.get(1)),
    not(state.table.features.contains(2)) implies Set(Done, Stop).contains(state.outcomes.get(8))
  }
  val invEveryKindHasAuthority = and {
    Set(Done, Stop).contains(state.outcomes.get(999)),
    state.outcomes.get(999) == Stop implies state.stopped
  }
  val invWorkerNeverSeals = state.workers > 0 implies
    (state.phase == Sealed and state.table == state.first and state.table.features.contains(2))
  val allInvariants = and {
    invSealedBeforeFirstWindow, invWriteOnce, invRegisterOnlyDuringSeal, invReloadCannotWiden,
    invCheckBeforeHandler, invEveryKindHasAuthority, invWorkerNeverSeals
  }

  type Origin = { secure: bool, host: str, port: int }
  pure def admits(origins: Set[Origin], origin: Origin): bool = origins.contains(origin)

  run sealThenOpenTest = init
    .then(seal(Set(1, 2))).then(registerService(1)).then(registerService(2)).then(finish)
    .then(readDeclarations(true)).then(openWindow).then(startWorker)
    .expect(state.windows == 1 and state.declarations == 1 and state.workers == 1 and allInvariants)

  run malformedStopsBeforeWindowTest = init.then(refuse)
    .expect(state.phase == Refused and state.stopped and allInvariants)

  run registerAfterSealStopsTest = init.then(seal(Set(2)))
    .then(registerFromWorker(2)).expect(state.reply == WrongContext and state.registered == Set())
    .then(registerService(2)).then(finish).then(registerAfterSeal(2))
    .expect(state.stopped and state.registered == Set(2) and allInvariants)

  run reloadWithChangedGrantsStopsTest = init
    .then(seal(Set(1))).then(registerService(1)).then(finish).then(readDeclarations(false)).then(openWindow)
    .then(reload(false)).expect(state.reply == Done)
    .then(reload(true)).expect(state.stopped and invReloadCannotWiden)

  run deniedBeforeSpecHoldsTest = init
    .then(seal(Set())).then(finish).then(readDeclarations(false)).then(openWindow)
    .then(dispatch(1, true)).expect(state.reply == Deny and not(state.stopped) and allInvariants)
    .then(dispatch(3, true)).expect(state.reply == Hold and allInvariants)
    .then(dispatch(999, true)).expect(state.reply == Stop and allInvariants)

  run declaredWorkersWithoutGrantStopsTest = init.then(seal(Set())).then(finish)
    .then(readDeclarations(true)).expect(state.stopped and state.windows == 0 and allInvariants)

  run admitsMatchesAllThreePartsTest = {
    val origin = { secure: true, host: "example.com", port: 443 }
    and {
      admits(Set(origin), origin),
      not(admits(Set(origin), { ...origin, secure: false })),
      not(admits(Set(origin), { ...origin, host: "example.org" })),
      not(admits(Set(origin), { ...origin, port: 444 })),
      not(admits(Set(), origin))
    }
  }
}
