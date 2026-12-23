@testable import HostObserve
@testable import HostTestSupport

@MainActor
enum ObserveSummaryTests {
    static let cases: [Case] = [
        Case("ObserveSummaryTests.complete") {
            try compare("", header + table)
        },
        Case("ObserveSummaryTests.recordedWork") {
            try compare("""
                INSERT INTO syncs VALUES(1,1,1,1,3000001,1,13,7,2,1,1,0,2000000,0,0,'ui-button',3);
                INSERT INTO effects VALUES(1,1,1,8,'requested',1,0,NULL,1,1),
                                           (2,1,1,8,'timed-out',2,5,'timeout',0,1),
                                           (3,1,1,8,'delivered',3,0,NULL,2,1),
                                           (4,1,1,1,'requested',4,0,NULL,2,2),
                                           (5,1,1,1,'cancelled',5,0,'cancelled',0,2);
                INSERT INTO worker_jobs VALUES
                    (1,1,1,'scan',1,2,2500002,'none',0,0,0,0,'timeout',2500000,0,0,0,0,0,0,0,0,0,0,0,NULL,NULL,0,0,0,0,0,'owner',0,0,0,0,0,0,0,0,0);
                """, header + tick +
                "  turn           2   67.05 ms   67.05 ms   67.05 ms\n" +
                "  sync           1    3.00 ms    3.00 ms    3.00 ms\n" +
                "\n  slowest turn  67.05 ms  event, node 41 handler 7\n" +
                "  slowest sync  3.00 ms  window 3, layout, 7 changed, 1 removed\n" +
                "  effects       2 requested, 1 delivered, 1 cancelled, 1 timed out\n" +
                "  workers       1 job, 0 ok, 2.50 ms run, 2.50 ms longest\n" + link)
        },
        Case("ObserveSummaryTests.lossless") {
            try compare("""
                UPDATE metadata SET value='wait' WHERE key='pressure';
                UPDATE recorder_health SET waits=412, wait_ns=1799999000;
                """, header + "  pressure      wait: producers waited 412 times, 1.8 s in all\n" + table)
        },
        Case("ObserveSummaryTests.gaps") {
            try compare("""
                INSERT INTO measurement_status VALUES
                    ('turns','partial',2,'dropped','summary',2,2),
                    ('logs','partial',1030,'dropped','summary',0,1030);
                """, prefix + "  status        complete, lost 1,030 from logs, 2 from turns\n" +
                    "  summary lost  tick or turn counts may be low\n" + table)
        },
        Case("ObserveSummaryTests.empty") {
            try compare("DELETE FROM turns; DELETE FROM ticks; UPDATE recorder_health SET rows_written=0;",
                        "roc-native-macos: observatory capture saved\n  file          /capture.db\n" +
                        "  recorded      29.1 s, standard detail, 0 rows, 1.0 MiB\n  status        complete\n" + link)
        },
        Case("ObserveSummaryTests.recorderFailed") {
            try compare("UPDATE metadata SET value='recorder_failed' WHERE key='final_state';",
                        "roc-native-macos: observatory capture incomplete\n  file          /capture.db\n  status        recorder_failed\n")
        },
        Case("ObserveSummaryTests.peakHeap") {
            try compare("INSERT INTO metadata VALUES ('roc_peak_bytes','37792');",
                        header + "  memory        peak Roc heap 37,792 bytes\n" + table)
            try compare("INSERT INTO metadata VALUES ('roc_peak_bytes','0');", header + table)
        },
        Case("ObserveSummaryTests.sampledMemory") {
            try compare("""
                INSERT INTO metadata VALUES ('roc_peak_bytes','37792');
                INSERT INTO samples VALUES (1,1,0,0,200000,100000,0,0,0,0,0,0,1,100,0,1,0,0),
                                           (2,2,0,0,100000,300000,0,0,0,0,0,0,1,100,0,1,0,0);
                """, header + "  memory        peak resident size 200,000 bytes, peak footprint 300,000 bytes, peak Roc heap 37,792 bytes\n" + table)
        },
        Case("ObserveSummaryTests.outputLimit") {
            try compare("UPDATE metadata SET value='output_limit' WHERE key='final_state'; DELETE FROM turns;",
                        prefix + "  status        output_limit\n" + tick + link)
        },
        Case("ObserveSummaryTests.noLosslessWait") {
            try compare("UPDATE metadata SET value='wait' WHERE key='pressure';", header + table)
        },
    ]

    private static let prefix = "roc-native-macos: observatory capture saved\n  file          /capture.db\n" +
        "  recorded      29.1 s, standard detail, 22 rows, 1.0 MiB\n"
    private static let header = prefix + "  status        complete\n"
    private static let link = "  Run `roc run macos observe CAPTURE` to read it.\n"
    private static let tick = "\n             count        p50        p95        max\n" +
        "  tick          20   10.00 ms   19.00 ms   20.00 ms\n"
    private static let table = tick + "  turn           2   67.05 ms   67.05 ms   67.05 ms\n" +
        "\n  slowest turn  67.05 ms  event, node 41 handler 7\n" + link

    // Twenty different times distinguish nearest rank from interpolation.
    // Insert the two tied events in reverse id order.
    private static func compare(_ change: String, _ expected: String) throws {
        let db = try SqliteLibrary(path: ":memory:", flags: SqliteLibrary.writer)
        try db.execute(ObserveSchema.create)
        try db.execute("""
            INSERT INTO metadata VALUES ('capture_path','/capture.db'),('final_state','complete'),
                ('detail','standard'),('pressure','drop');
            INSERT INTO threads VALUES (1,'ui','ui',0,29100000000,1,0);
            INSERT INTO recorder_health(key,value,id,rows_written,output_bytes,waits,wait_ns)
                VALUES('rows_written',22,1,22,1048576,0,0);
            WITH RECURSIVE times(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM times WHERE n < 20)
            INSERT INTO ticks(id,thread_id,window_id,kind,start_ns,end_ns,turn_ns,apply_ns,sync_ns,
                layout_ns,paint_ns,effects_started,effects_completed,alloc_bytes,alloc_calls,
                free_calls,live_bytes,peak_live_bytes,turns,command_bytes)
                SELECT n,1,1,'deliver',1,n*1000000+1,0,0,0,0,0,0,0,0,0,0,0,0,0,0 FROM times;
            INSERT INTO turns(id,tick_id,thread_id,kind,node,handler,start_ns,end_ns,engine_ns,apply_ns,
                payload_bytes,command_bytes,coalesced,alloc_bytes,alloc_calls,answers,effect_id,cpu_ns,engine_cpu_ns,effects_started,effects_start_ns,readers_tested)
                VALUES(2,2,1,'event',42,8,2,67050002,0,0,0,0,0,0,0,0,0,0,0,0,0,0),
                      (1,1,1,'event',41,7,1,67050001,0,0,0,0,0,0,0,0,0,0,0,0,0,0);
            """)
        if !change.isEmpty { try db.execute(change) }
        let actual = try ObserveSummary(db: db).render()
        try check(actual == expected, "Expected\n\(expected)but got\n\(actual)")
    }
}
