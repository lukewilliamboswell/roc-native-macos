// What a connect asks before it reaches the network: `Tcp.connect!`,
// platform/HostName.roc, host/core/GrantTable.swift and
// host/workers/HostedTcp.swift. It checks:
// - each form of a grant admits what it names and nothing more, whatever else
//   the list has;
// - the ways to write a host meet in one form, and `localhost` is only itself;
// - the order is the context, the endpoint, the grant and then the place, and a
//   connect that is refused takes no place and looks up no name.
module tcp_policy {
  type Host = Name | Other | Localhost | Loop4 | Loop6
  type Written = WName | WUpper | WDot | WOther | WLocalhost | WLocalhostDot | WLoop4 | WLoop6 | WBrackets | WNone
  type Parsed = NoHost | AHost(Host)
  type Endpoint = Exact((Host, int)) | AnyHostOn(int) | AnyEndpoint
  type Caller = Task | Page | Preparation
  type Answer = NothingYet | WrongContext | InvalidEndpoint | NotGranted | TooManyConnections | Connects | NoFixture

  pure val ports = Set(389, 636)
  pure val written = Set(WName, WUpper, WDot, WOther, WLocalhost, WLocalhostDot, WLoop4, WLoop6, WBrackets, WNone)
  pure val grants = Set(
    Set(),
    Set(Exact((Name, 636))),
    Set(Exact((Localhost, 389)), Exact((Loop6, 636))),
    Set(AnyHostOn(636)),
    Set(AnyHostOn(389), Exact((Other, 636))),
    Set(AnyEndpoint)
  )
  pure val places = 2

  type State = {
    grant: Set[Endpoint], isSpec: bool, open: int, answer: Answer,
    // What the last connect touched.
    tookPlace: bool, lookedUp: bool
  }
  var state: State

  pure def canonical(text: Written): Parsed = match text {
    WName => AHost(Name)
    | WUpper => AHost(Name)
    | WDot => AHost(Name)
    | WOther => AHost(Other)
    | WLocalhost => AHost(Localhost)
    | WLocalhostDot => AHost(Localhost)
    | WLoop4 => AHost(Loop4)
    | WLoop6 => AHost(Loop6)
    | WBrackets => AHost(Loop6)
    | WNone => NoHost
  }

  pure def admits(grant: Set[Endpoint], host: Host, port: int): bool = grant.exists(endpoint => match endpoint {
    Exact(named) => named._1 == host and named._2 == port
    | AnyHostOn(on) => on == port
    | AnyEndpoint => true
  })

  pure def answerOf(s: State, caller: Caller, text: Written, port: int): Answer =
    if (caller != Task) WrongContext else match canonical(text) {
      NoHost => InvalidEndpoint
      | AHost(host) =>
        if (port == 0) InvalidEndpoint
        else if (not(admits(s.grant, host, port))) NotGranted
        else if (s.isSpec) NoFixture
        else if (s.open >= places) TooManyConnections
        else Connects
    }

  action start(grant, isSpec) =
    state' = { grant: grant, isSpec: isSpec, open: 0, answer: NothingYet, tookPlace: false, lookedUp: false }

  action init = {
    nondet grant = grants.oneOf()
    nondet isSpec = Set(true, false).oneOf()
    start(grant, isSpec)
  }

  action connect(caller, text, port) = {
    val answer = answerOf(state, caller, text, port)
    val connects = answer == Connects
    state' = { ...state, answer: answer, open: if (connects) state.open + 1 else state.open, tookPlace: connects, lookedUp: connects }
  }

  action close = all { state.open > 0, state' = { ...state, open: state.open - 1, answer: NothingYet, tookPlace: false, lookedUp: false } }

  action step = {
    // The page and a preparation answer the same to everything.
    nondet caller = Set(Task, Page, Preparation).oneOf()
    nondet text = written.oneOf()
    nondet port = Set(0, 389, 636).oneOf()
    any { connect(caller, text, port), close }
  }

  val invRefusalTouchesNothing = state.answer != Connects implies not(state.tookPlace or state.lookedUp)
  val invPlacesHold = state.open <= places
  val invOneForm = and {
    canonical(WUpper) == canonical(WName), canonical(WDot) == canonical(WName),
    canonical(WLocalhostDot) == canonical(WLocalhost), canonical(WBrackets) == canonical(WLoop6)
  }
  val invLocalhostIsItself = ports.forall(port => and {
    not(admits(Set(Exact((Loop4, port)), Exact((Loop6, port))), Localhost, port)),
    not(admits(Set(Exact((Localhost, port))), Loop4, port)),
    not(admits(Set(Exact((Localhost, port))), Loop6, port))
  })
  val invFormsAdmitWhatTheyName = Set(Name, Other, Localhost, Loop4, Loop6).forall(host => ports.forall(port => and {
    admits(Set(AnyEndpoint), host, port),
    ports.forall(on => admits(Set(AnyHostOn(on)), host, port) == (on == port)),
    ports.forall(on => admits(Set(Exact((host, on))), host, port) == (on == port)),
    not(admits(Set(), host, port)),
    // The rest of a list takes nothing away.
    grants.forall(grant => admits(grant.union(Set(Exact((host, port)))), host, port))
  }))
  val allInvariants = and {
    invRefusalTouchesNothing, invPlacesHold, invOneForm, invLocalhostIsItself, invFormsAdmitWhatTheyName
  }

  run aGrantIsForItsHostAndPortTest = start(Set(Exact((Name, 636))), false)
    .then(connect(Task, WUpper, 636)).expect(state.answer == Connects)
    .then(connect(Task, WName, 389)).expect(state.answer == NotGranted)
    .then(connect(Task, WOther, 636)).expect(state.answer == NotGranted and allInvariants)
  run theContextComesFirstTest = start(Set(), false).then(connect(Page, WNone, 0)).expect(state.answer == WrongContext)
    .then(connect(Task, WNone, 636)).expect(state.answer == InvalidEndpoint and allInvariants)
  run aFullTableStillRefusesTest = start(Set(AnyHostOn(636)), false).then(connect(Task, WLoop4, 636)).then(connect(Task, WLoop4, 636))
    .then(connect(Task, WLoop4, 636)).expect(state.answer == TooManyConnections)
    .then(connect(Task, WLoop4, 389)).expect(state.answer == NotGranted)
    .then(close).then(connect(Task, WOther, 636)).expect(state.answer == Connects and allInvariants)
}
