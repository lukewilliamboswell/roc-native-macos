Machine and run: `machine=Mac14,2 chip=Apple_M2 macos=26.3.1(25D771280a) cores=8 performance_cores=4 memory_gib=16 repeat=5 open_files_soft=1048576 threads_per_task=4096 date=2026-12-19T05:42Z`.

Each cell is the median over the repeats, with the p95 in brackets when the repeats differ (with five repeats the p95 is the largest). `status=failed` is a run that ended without a result line.

**1 Waiting at scale** (`BENCH=crawl`)

| key | coro-ws n=1000 | coro-pinned n=1000 | thread n=1000 | coro-ws n=10000 | coro-pinned n=10000 | thread n=10000 | coro-ws n=100000 | coro-ws socket n=1000 | thread socket n=1000 | coro-ws socket n=7000 | coro-ws socket nofile=256 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| submitted | 1,000 | 1,000 | 1,000 | 10,000 | 10,000 | 4,094 | 100,000 | 1,000 | 1,000 | 7,000 | 1,000 |
| waiting | 1,000 | 1,000 | 1,000 | 10,000 | 10,000 | 4,094 | 100,000 | 1,000 | 1,000 | 7,000 | 122 |
| limit | none | none | none | none | none | threads | none | none | none | none | open_files |
| ramp_ms | 5.97 (6.08) | 5.69 (5.77) | 9.23 (9.83) | 48.3 (50.0) | 40.2 (44.6) | 35.8 (36.2) | 480 (496) | 52.4 (53.7) | 51.1 (53.2) | 179 (191) | 57.8 (91.9) |
| kib_per_waiter | 21.6 (21.6) | 21.0 (21.6) | 32.6 | 21.3 (21.3) | 20.7 (21.3) | 32.6 (32.6) | 21.2 | 21.9 (22.1) | 32.5 (33.1) | 21.4 (22.0) | 54.6 (59.3) |
| footprint_mib | 24.6 (24.8) | 24.5 (24.5) | 33.6 (33.6) | 211 (211) | 211 (211) | 132 (135) | 2,076 (2,076) | 25.3 (25.5) | 34.0 (34.0) | 154 (154) | 10.3 (10.5) |
| virtual_gib | 8.02 (8.15) | 8.02 (8.02) | 62.5 | 78.7 (78.7) | 78.7 (78.7) | 256 | 783 (783) | 8.18 (8.19) | 62.5 | 55.3 (55.4) | 2.64 (2.66) |
| stack_used_bytes | 816 | 816 | 0 | 816 | 816 | 0 | 816 | 5,088 | 0 | 5,088 | 5,088 |
| herd_p50_ms | 1.59 (2.23) | 1.65 (1.94) | 22.1 (22.4) | 8.38 (10.1) | 3.24 (4.06) | 48.3 (55.1) | 45.6 (63.3) | 5.5 (5.67) | 10.0 (10.2) | 41.6 (50.8) | 2.02 (3.01) |
| herd_p95_ms | 1.85 (2.6) | 1.96 (2.16) | 35.9 (44.6) | 11.2 (14.4) | 4.03 (5.41) | 141 (174) | 69.5 (82.8) | 9.63 (10.0) | 20.2 (28.2) | 68.9 (130) | 2.72 (3.26) |
| herd_all_ms | 1.9 (2.65) | 2.01 (2.24) | 41.2 (47.2) | 11.4 (14.8) | 4.2 (5.55) | 161 (188) | 70.7 (83.9) | 10.0 (10.6) | 25.5 (30.8) | 70.8 (131) | 2.88 (3.37) |
| moved_thread | 272 (514) | 0 | 0 | 7,158 (7,620) | 0 | 0 | 85,187 (85,715) | 769 (784) | 0 | 2,994 (3,807) | 89 (627) |
| cancel_all_ms | 0.607 (0.83) | 0.657 (0.945) | 41.9 (42.4) | 5.85 (6.84) | 2.05 (2.1) | 212 (224) | 29.4 (38.1) | 3.95 (4.14) | 34.4 (36.3) | 30.0 (34.0) | 1.24 (2.17) |
| stopped | 1,000 | 1,000 | 1,000 | 10,000 | 10,000 | 4,094 | 100,000 | 1,000 | 1,000 | 7,000 | 122 |
| nofile | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 | 256 |
| connect_failures | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1,674 (1,692) |
| connect_error | none | none | none | none | none | none | none | none | none | none | ProcessFdQuotaExceeded |
| fds_left | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| herd_tick_worst_us | 3,988 (4,004) | 3,980 (4,025) | 15,815 (30,322) | 4,769 (6,714) | 3,987 (4,001) | 100,659 (189,765) | 4,002 (7,016) | 3,993 (4,002) | 8,350 (9,999) | 3,998 (4,380) | 3,996 (6,013) |
| live_resources | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |

**2 Wake latency under load (3: the heartbeat's tick_ keys)** (`BENCH=wake`)

| key | coro-ws executors=7 | coro-ws executors=8 | coro-ws executors=14 | coro-pinned executors=14 | thread |
|---|---:|---:|---:|---:|---:|
| idle_p50_us | 12.1 (15) | 14.3 (16.3) | 15 (16.2) | 2.62 (3.12) | 9.5 (11.2) |
| idle_p95_us | 27 (27.3) | 26.2 (26.9) | 26.6 (28.5) | 5.12 (10.5) | 17.8 (20.1) |
| loaded_p50_us | 0 | 4.04 (4.54) | 5.12 (5.42) | 5.62 (6.38) | 4.12 (4.42) |
| loaded_p95_us | 0 | 91.3 (137) | 14.4 (70.4) | 4,484 (4,974) | 11.8 (24.4) |
| loaded_worst_us | 0 | 1,714 (3,774) | 555 (5,038) | 6,078 (11,669) | 2,912 (6,390) |
| probes | 7 | 8 | 14 | 14 | 7 |
| starved_probes | 7 | 0 | 0 | 7 | 0 |
| starved_wakes | 196 | 0 | 0 | 98 | 0 |
| spinners_stopped_ms | 0.75 (0.763) | 0.748 (0.761) | 0.724 (0.749) | 0.736 (0.764) | 0.719 (0.792) |
| signal_unwinds | 7 | 7 | 7 | 7 | 7 |
| loaded_tick_p95_us | 6,247 (9,080) | 3,958 (9,032) | 930 (4,628) | 7,033 (7,712) | 3,423 (3,965) |
| loaded_tick_worst_us | 10,986 (15,903) | 3,958 (9,032) | 930 (4,628) | 10,860 (11,555) | 3,423 (3,965) |
| herd_size | 10,000 | 10,000 | 10,000 | 10,000 | 1,000 |
| herd_probe_us | 10,067 (10,794) | 10,899 (15,852) | 14,697 (15,121) | 20,576 (22,566) | 10,408 (16,540) |
| herd_all_ms | 10.1 (10.8) | 10.9 (15.9) | 14.7 (15.1) | 20.6 (22.6) | 35.6 (52.4) |
| tick_idle_p95_us | 4,018 (6,801) | 4,014 (4,020) | 4,016 (4,019) | 4,004 (4,019) | 4,004 (4,006) |

**4 Park and resume** (`BENCH=park`)

| key | coro-ws | coro-pinned | thread |
|---|---:|---:|---:|
| yield_round_trip_ns | 95.0 (102) | 98.5 (99.9) | 488 (510) |
| yield_moved_thread | 0 (1) | 0 | 0 |
| swap_ns | 68.9 (70.5) | 2,151 (2,265) | 1,880 (1,970) |
| swaps_per_s | 14,520,791 (14,930,782) | 464,991 (482,813) | 531,775 (584,322) |
| swap_moved_thread | 1 | 0 | 0 |

**5 The allocation path** (`BENCH=alloc`)

| key | coro-ws by-thread | coro-ws by-coroutine | thread |
|---|---:|---:|---:|
| find_by_thread_ns | 1.35 (2.24) | 1.22 (2.86) | 1.02 (2.18) |
| find_coroutine_ns | 1.99 (3.45) | 1.32 (2.09) | 0 |
| find_task_local_ns | 1.69 (2.89) | 1.43 (1.96) | 0 |
| alloc_free_pair_ns | 24.6 (25.0) | 24.6 (25.5) | 27.8 (28.2) |
| realloc_ns | 6,094 (7,815) | 6,038 (7,453) | 5,197 (6,023) |
| roc_box_pair_ns | 24.2 (24.5) | 24.6 (24.7) | 23.8 (24.3) |
| roc_list_ms | 9.34 (16.6) | 9.59 (9.87) | 9.33 (9.57) |
| roc_list_items_per_s | 21,422,260 (21,536,929) | 20,865,573 (21,208,532) | 21,432,972 (21,623,569) |

**6 Typed-heap churn** (`BENCH=handles`)

| key | coro-ws | coro-pinned | thread |
|---|---:|---:|---:|
| mint_drop_per_s | 5,633,936 (5,909,041) | 5,685,132 (5,753,907) | 5,659,209 (5,682,791) |
| timer_close_avg_ns | 193 (210) | 189 (199) | 195 (198) |
| timer_close_worst_ns | 4,005,666 (12,808,625) | 3,070,208 (8,603,541) | 4,176,875 (7,980,334) |
| held_ok | 2,000 | 2,000 | 2,000 |
| dropped_on_other_thread | 101 (115) | 0 | 0 |
| socket_ok | 2,000 | 2,000 | 2,000 |
| socket_close_avg_us | 32.4 (54.3) | 29.0 (58.2) | 9.94 (18.7) |
| socket_close_worst_us | 2,903 (3,678) | 565 (1,121) | 145 (1,335) |
| generation_refused | 2,000 | 2,000 | 2,000 |
| generation_ok | 1 | 1 | 1 |
| early_drop_refused | 2,000 | 2,000 | 2,000 |
| box_to_host_ok | 2,000 | 2,000 | 2,000 |
| box_to_host_refused | 0 | 0 | 0 |
| cap | 8 | 8 | 8 |
| past_cap_faulted | 100 | 100 | 100 |
| at_cap_done | 100 | 100 | 100 |
| minted | 1,413,600 | 1,413,600 | 1,413,600 |
| released | 1,413,600 | 1,413,600 | 1,413,600 |
| fds_left | 0 | 0 | 0 |
| live_resources | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 |

**7 Stop** (`BENCH=stop`)

| key | coro-ws | coro-pinned | thread |
|---|---:|---:|---:|
| n | 10,000 | 10,000 | 1,000 |
| handles_held | 40,000 | 40,000 | 4,000 |
| live_after_parked_stop | 0 | 0 | 0 |
| parked_p50_us | 62,498 (64,472) | 64,862 (69,386) | 17,667 (18,834) |
| parked_p95_us | 121,155 (125,892) | 122,147 (127,275) | 36,964 (37,931) |
| parked_all_ms | 132 (136) | 131 (134) | 39.3 (40.5) |
| allocating_p50_us | 0.959 (1.38) | 1.12 (1.21) | 0.875 (1.46) |
| allocating_worst_us | 8.46 (26.8) | 5.62 (11.1) | 18.5 (23.7) |
| spinning_p50_us | 73.0 (99.3) | 63.6 (92.1) | 87.5 (115) |
| spinning_worst_us | 88.8 (207) | 95.0 (121) | 121 (190) |
| signal_unwinds | 7 | 7 | 7 |
| jobs_after_signal_ok | 1 | 1 | 1 |
| outside_released_while_parked | 1,000 | 1,000 | 1,000 |
| outside_all_ms | 10.7 (11.9) | 11.1 (11.9) | 39.7 (42.4) |
| footprint_delta_mib | 251 (266) | 255 (272) | 37.6 (38.2) |
| fds_left | 0 | 0 | 0 |
| live_resources | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 |

**8 Job start and end** (`BENCH=startend`)

| key | coro-ws | thread |
|---|---:|---:|
| n | 20,000 | 2,000 |
| cold_jobs_per_s | 468,990 (627,167) | 17,577 (19,611) |
| warm_jobs_per_s | 872,986 (1,025,911) | 19,000 (19,216) |
| job_body_p50_us | 0.125 (0.166) | 0.125 |

**10 Streaming and backpressure** (`BENCH=stream`)

| key | coro-ws | thread |
|---|---:|---:|
| updates_per_s | 63,999 (63,999) | 63,999 (63,999) |
| queue_bound | 64 | 64 |
| queue_deepest | 64 | 64 |
| sender_parks | 49,353 (49,749) | 24,565 (26,288) |
| footprint_growth_kib | 624 (688) | 272 (288) |

**11 Crossing (stub)** (`BENCH=crossing`)

| key | stub |
|---|---:|
| status | stub |

**12 Mixed** (`BENCH=mixed`)

| key | coro-ws executors=7 | coro-ws executors=14 | thread |
|---|---:|---:|---:|
| seconds | 20 | 20 | 20 |
| waiters | 5,000 | 5,000 | 2,000 |
| waiter_wakes | 1,568,110 (1,602,322) | 1,765,900 (1,776,484) | 750,536 (753,910) |
| waiter_worst_late_ms | 91.1 (113) | 120 (136) | 27.7 (44.7) |
| cpu_jobs_done | 5,593 (5,632) | 5,804 (5,837) | 5,422 (12,580) |
| short_jobs | 20,000 (20,000) | 20,000 (20,000) | 19,984 (20,000) |
| short_unfinished | 1 (9) | 1 | 0 (1) |
| short_p50_us | 2,665 (2,706) | 11.3 (21.2) | 20.0 (21.8) |
| short_p95_us | 10,011 (10,528) | 2,018 (2,192) | 1,184 (1,868) |
| short_worst_ms | 56.5 (74.8) | 12.4 (17.9) | 10.6 (17.9) |
| footprint_growth_mib | 0.469 (1.19) | 0.563 (0.766) | 0.203 (0.219) |
| mixed_tick_p95_us | 6,007 (6,322) | 5,177 (5,323) | 5,818 (5,899) |
| mixed_tick_worst_us | 11,613 (18,266) | 10,369 (13,432) | 10,861 (13,006) |
| live_resources | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 |

**9 Stack** (`BENCH=stack`)

| key | coro-ws depth=1000 | thread depth=1000 | coro-ws depth=100000 | thread depth=100000 | coro-ws depth=400000 | thread depth=400000 | coro-ws depth=600000 (past 8 MiB) | thread depth=5000000 (past 64 MiB) | coro-ws 10000 x 64 MiB reserved |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| n | 20 | 20 | 20 | 20 | 20 | 20 |  |  | 10,000 |
| parked | 1 | 1 | 1 | 1 | 1 | 1 |  |  | 1 |
| reserve_kib | 8,192 | 65,536 | 8,192 | 65,536 | 8,192 | 65,536 |  |  | 65,536 |
| stack_used_bytes | 16,464 | 0 | 1,600,464 | 0 | 6,400,464 | 0 |  |  | 624 |
| bytes_per_frame | 16.5 | 0 | 16.0 | 0 | 16.0 | 0 |  |  | 62.4 |
| stack_committed_kib | 255 | 0 | 2,047 | 0 | 6,911 | 0 |  |  | 255 |
| kib_per_job | 56.0 (56.8) | 48.0 | 1,597 (1,597) | 1,597 (1,597) | 6,285 (6,288) | 6,285 (6,285) |  |  | 32.7 (32.7) |
| virtual_gib | 0.502 (0.627) | 1.25 | 0.502 (0.502) | 1.25 | 0.502 (0.509) | 1.25 |  |  | 628 (628) |
| status |  |  |  |  |  |  | failed | failed |  |
| exit |  |  |  |  |  |  | 134 | 138 |  |
| said |  |  |  |  |  |  | Coroutine_stack_overflow! |  |  |
