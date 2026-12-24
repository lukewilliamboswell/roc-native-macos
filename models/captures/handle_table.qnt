// Replays the recorded transitions of one capture through the rules of handle_table.
// scripts/src/Validate.roc puts the recording in place of each `recorded_`
// value of the parsed form. The first row restores a snapshot.
module handle_table_capture {
  // The kinds of `HandleKind`, with the limits that it gives a job's table and
  // the page's: files, connections, programs, databases, the rows of a statement and kept
  // inputs.
  import handle_table_rules(
    CAPACITY = recorded_CAPACITY,
    LIMITS = if (recorded_CAPACITY > 256) Map(1 -> recorded_CAPACITY, 24 -> 0, 83 -> 0, 84 -> 16, 87 -> 0, 88 -> recorded_CAPACITY, 89 -> 4096, 90 -> 0, 91 -> 256)
             else Map(1 -> recorded_CAPACITY, 24 -> 256, 83 -> 16, 84 -> 4, 87 -> 16, 88 -> 0, 89 -> 256, 90 -> 16, 91 -> 0),
    APP_LIMITS = Map(24 -> 256, 83 -> 256, 84 -> 16, 87 -> 1000000, 90 -> 1000000, 91 -> 1000000),
    MOVES = Set(24, 83, 84, 87, 90, 91),
    STAYS = Set(24, 83, 87, 90, 91)
  ) as rules from "../handle_table"

  type Row = { name: str, args: List[int] }

  pure val recorded_CAPACITY: int = 1
  pure val recorded_rows: List[Row] = List()

  action replay(row: Row): bool =
    if (row.name == "restore") rules::restore(row.args)
    else if (row.name == "checkpoint") rules::checkpoint
    else if (row.name == "matches") all { rules::matches(row.args), rules::checkpoint }
    else if (row.name == "mint") rules::capture_mint(row.args)
    else if (row.name == "route") rules::capture_route(row.args)
    else if (row.name == "held") rules::capture_held(row.args)
    else if (row.name == "update") rules::capture_update(row.args)
    else if (row.name == "drainReleased") rules::capture_drainReleased(row.args)
    else if (row.name == "releaseUnsent") rules::capture_releaseUnsent(row.args)
    else if (row.name == "mintRefused") rules::capture_mintRefused(row.args)
    else if (row.name == "pin") rules::capture_pin(row.args)
    else if (row.name == "unpin") rules::capture_unpin(row.args)
    else if (row.name == "closeDropped") rules::capture_closeDropped(row.args)
    else if (row.name == "send") rules::capture_send(row.args)
    else if (row.name == "sendRefused") rules::capture_sendRefused(row.args)
    else if (row.name == "receive") rules::capture_receive(row.args)
    else if (row.name == "receiveRefused") rules::capture_receiveRefused(row.args)
    else if (row.name == "discard") rules::capture_discard(row.args)
    else all { false, rules::checkpoint }

  run captureTest = rules::restore(recorded_rows[0].args)
    .then((recorded_rows.length() - 1).reps(i => replay(recorded_rows[i + 1])))
}
