-- One mount and a successful job on
-- another thread. Each negative case changes one of these valid facts.
INSERT INTO metadata VALUES ('final_state','complete'),('clean_shutdown','1'),('nodes_removed','9'),('nodes_kept','0'),('pressure','wait'),('process_cpu_ns','40000000');
INSERT INTO threads VALUES (1,'ui','ui',0,60000000,1,0),(2,'job','worker',0,NULL,2,0);
INSERT INTO ticks (id,thread_id,window_id,kind,start_ns,end_ns,turn_ns,apply_ns,sync_ns,layout_ns,paint_ns,
                   effects_started,effects_completed,alloc_bytes,alloc_calls,free_calls,live_bytes,peak_live_bytes,turns,command_bytes)
VALUES (1,1,1,'deliver',0,40,5,5,30,20,10,0,0,0,0,0,0,0,1,0);
INSERT INTO turns (id,tick_id,thread_id,kind,node,handler,start_ns,end_ns,engine_ns,apply_ns,payload_bytes,
                   command_bytes,coalesced,alloc_bytes,alloc_calls,answers,effect_id,cpu_ns,engine_cpu_ns,effects_started,effects_start_ns,readers_tested)
VALUES (1,1,1,'mount',0,0,0,10,5,5,0,0,0,0,0,0,0,10,5,0,0,0);
INSERT INTO syncs (id,thread_id,tick_id,start_ns,end_ns,turns,command_bytes,changed,structure,removed,full_sync,is_mount,
                   layout_ns,arrange_ns,paint_ns,changed_paths)
VALUES (1,1,1,10,40,1,0,1,1,0,1,1,20,0,10,1);
INSERT INTO logs VALUES (1,1,1,0,'notice','',0,'','');
INSERT INTO recorder_health (key,value,id,waits,wait_ns,writer_failed,output_limited,omitted_events,writer_active_ns)
VALUES ('health','',1,0,0,0,0,0,5);
WITH names(family) AS (VALUES ('ticks'),('turns'),('syncs'),('findings'),('logs'),('sync_work'),('alloc_totals'),('effects'),('request_work'),('spec_rules'),('main_thread'),('input_waits'))
INSERT INTO measurement_status SELECT family,'complete',0,'','',0,0 FROM names;
INSERT INTO worker_jobs (id,thread_id,effect_id,task,queued_ns,started_ns,ended_ns,wait,
    declared_bytes,reserved_bytes,peak_bytes,retained_bytes,outcome,run_ns,cpu_ns,host_ns,paused_cpu_ns,
    paused_memory_ns,slices,restarts,clock_deliveries,tail_deliveries,host_stops,max_host_call_ns,
    max_host_gap_ns,arena_peak_usable,arena_peak_committed,host_peak_bytes,stack_peak_bytes,released_bytes,released_by,
    alloc_calls,alloc_bytes,prepare_alloc_calls,prepare_alloc_bytes,waits,stop_tries,gave_way,refusals,ready_ns)
VALUES (1,2,1,1,0,1,2,'none',0,0,0,0,'ok',1,1,0,0,0,1,0,0,0,0,0,0,0,0,0,0,0,'owner',0,0,0,0,0,0,0,0,0);
