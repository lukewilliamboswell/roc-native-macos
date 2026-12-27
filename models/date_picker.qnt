module date_picker_rules {
  const firstDay: int
  const lastDay: int
  const none: int

  type PickerState = {
    valueAttr: int, minAttr: int, maxAttr: int,
    pickerDate: int, pickerMin: int, pickerMax: int,
    pendingAttrs: bool, dispatched: int,
  }
  var state: PickerState

  pure def clamp(n, lower, upper) = if (n < lower) lower else if (n > upper) upper else n
  pure def displayDay(n) = clamp(n, firstDay, lastDay)
  pure def lowerBound(n) = if (n == none) firstDay else displayDay(n)
  pure def upperBound(n, lower) = if (n == none) lastDay else clamp(n, lower, lastDay)
  pure def applyAttrs(s) = {
    val pickerMin = lowerBound(s.minAttr)
    val pickerMax = upperBound(s.maxAttr, pickerMin)
    { ...s, pickerMin: pickerMin, pickerMax: pickerMax,
      pickerDate: clamp(s.valueAttr, pickerMin, pickerMax), pendingAttrs: true, dispatched: none }
  }

  action init = state' = {
    valueAttr: 0, minAttr: none, maxAttr: none,
    pickerDate: 0, pickerMin: firstDay, pickerMax: lastDay,
    pendingAttrs: false, dispatched: none,
  }
  action applyValue(value) = all {
    state.dispatched == none, value != none,
    state' = applyAttrs({ ...state, valueAttr: value }),
  }
  action applyMin(value) = all {
    state.dispatched == none,
    state' = applyAttrs({ ...state, minAttr: value }),
  }
  action applyMax(value) = all {
    state.dispatched == none,
    state' = applyAttrs({ ...state, maxAttr: value }),
  }
  action dateChanged(picked) = all {
    state.dispatched == none, picked != none,
    state' = { ...state, pendingAttrs: false, dispatched: clamp(picked, state.pickerMin, state.pickerMax) },
  }
  action engineAccepts = all {
    state.dispatched != none,
    state' = applyAttrs({ ...state, valueAttr: state.dispatched }),
  }
  action engineIgnores = all {
    state.dispatched != none,
    state' = { ...state, pendingAttrs: false, dispatched: none },
  }

  action step = {
    nondet picked = Set(none, firstDay - 1, firstDay, -1, 0, 1, 21243, lastDay, lastDay + 1).oneOf()
    any { applyValue(picked), applyMin(picked), applyMax(picked), dateChanged(picked), engineAccepts, engineIgnores }
  }

  val invShowsClampedValue = state.pickerDate == clamp(state.valueAttr, state.pickerMin, state.pickerMax)
  val invMinNeverExceedsMax = firstDay <= state.pickerMin and state.pickerMin <= state.pickerMax and state.pickerMax <= lastDay
  val invDispatchedWithinLimits = state.dispatched == none
    or (state.pickerMin <= state.dispatched and state.dispatched <= state.pickerMax)
  val invApplyNeverDispatches = not(state.pendingAttrs) or state.dispatched == none
  val allInvariants = and { invShowsClampedValue, invMinNeverExceedsMax, invDispatchedWithinLimits, invApplyNeverDispatches }

  run raiseMinAboveValueTest = init.then(applyValue(1)).then(applyMin(21243))
    .expect(state.pickerDate == 21243 and state.dispatched == none and allInvariants)
  run maxBeforeValueTest = init.then(applyMax(-1)).then(applyValue(1))
    .expect(state.pickerDate == -1 and allInvariants)
  run minExceedsMaxClampsTest = init.then(applyMax(-1)).then(applyMin(1))
    .expect(state.pickerMin == 1 and state.pickerMax == 1 and allInvariants)
  run ignoredPickTest = init.then(dateChanged(21243))
    .expect(state.pickerDate == 0 and state.dispatched == 21243)
    .then(engineIgnores).expect(state.pickerDate == 0 and state.dispatched == none and allInvariants)
}

module date_picker {
  import date_picker_rules(firstDay = -141349, lastDay = 2932896, none = -9999999).*
}
