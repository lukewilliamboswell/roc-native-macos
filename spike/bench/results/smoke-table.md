Machine and run: `machine=Mac14,2 chip=Apple_M2 macos=26.3.1(25D771280a) cores=8 performance_cores=4 memory_gib=16 repeat=1 open_files_soft=1048576 threads_per_task=4096 date=2026-12-19T08:22Z`.

Each cell is the median over the repeats, with the p95 in brackets when the repeats differ (with five repeats the p95 is the largest). `status=failed` is a run that ended without a result line.

**1 Waiting at scale** (`BENCH=crawl`)

| key | coro | coro-socket | thread | thread-socket |
|---|---:|---:|---:|---:|
| submitted | 200 | 200 | 200 | 200 |
| waiting | 200 | 200 | 200 | 200 |
| limit | none | none | none | none |
| ramp_ms | 1.43 | 31.8 | 1.9 | 33.9 |
| kib_per_waiter | 22.5 | 24.6 | 32.7 | 33.1 |
| footprint_mib | 8.1 | 8.47 | 8.05 | 8.19 |
| virtual_gib | 2 | 2.01 | 12.5 | 12.5 |
| stack_used_bytes | 800 | 5,056 | 0 | 0 |
| herd_p50_ms | 0.476 | 4.29 | 7.32 | 4.18 |
| herd_p95_ms | 0.958 | 4.53 | 9.54 | 6.3 |
| herd_all_ms | 1.01 | 4.54 | 9.8 | 6.4 |
| moved_thread | 17 | 78 | 0 | 0 |
| cancel_all_ms | 0.29 | 2.61 | 8.99 | 11.0 |
| stopped | 200 | 200 | 200 | 200 |
| nofile | 1,048,576 | 1,048,576 | 1,048,576 | 1,048,576 |
| connect_failures | 0 | 0 | 0 | 0 |
| connect_error | none | none | none | none |
| fds_left | 0 | 0 | 0 | 0 |
| herd_tick_worst_us | 3,987 | 3,981 | 4,066 | 4,375 |
| live_resources | 0 | 0 | 0 | 0 |
| leaked_allocs | 0 | 0 | 0 | 0 |

**2 Wake latency under load (3: the heartbeat's tick_ keys)** (`BENCH=wake`)

| key | coro | thread |
|---|---:|---:|
| idle_p50_us | 16.5 | 11.8 |
| idle_p95_us | 26.2 | 32.1 |
| loaded_p50_us | 0 | 6.54 |
| loaded_p95_us | 0 | 19.2 |
| loaded_worst_us | 0 | 19.2 |
| probes | 7 | 7 |
| starved_probes | 7 | 0 |
| starved_wakes | 14 | 0 |
| spinners_stopped_ms | 0.717 | 0.736 |
| signal_unwinds | 7 | 7 |
| loaded_tick_p95_us | 4,026 | 0 |
| loaded_tick_worst_us | 8,944 | 0 |
| herd_size | 200 | 200 |
| herd_probe_us | 203 | 2,202 |
| herd_all_ms | 0.213 | 2.2 |
| tick_idle_p95_us | 3,843 | 3,959 |
| slice_ms | 0 | 0 |

**4 Park and resume** (`BENCH=park`)

| key | coro | thread |
|---|---:|---:|
| yield_round_trip_ns | 252 | 558 |
| yield_moved_thread | 0 | 0 |
| swap_ns | 207 | 3,353 |
| swaps_per_s | 4,829,705 | 298,259 |
| swap_moved_thread | 1 | 0 |
| slice_ms | 0 | 0 |

**5 The allocation path** (`BENCH=alloc`)

| key | coro | thread |
|---|---:|---:|
| find_by_thread_ns | 2.35 | 1.68 |
| find_coroutine_ns | 2.28 | 0 |
| find_task_local_ns | 3.51 | 0 |
| alloc_free_pair_ns | 66.1 | 69.1 |
| realloc_ns | 11,065 | 11,138 |
| roc_box_pair_ns | 34.0 | 33.5 |
| roc_list_ms | 1.18 | 1.32 |
| roc_list_items_per_s | 16,902,599 | 15,093,873 |
| slice_ms | 0 | 0 |

**6 Typed-heap churn** (`BENCH=handles`)

| key | coro | thread |
|---|---:|---:|
| mint_drop_per_s | 4,647,451 | 4,118,546 |
| timer_close_avg_ns | 131 | 156 |
| timer_close_worst_ns | 186,208 | 11,125 |
| held_ok | 200 | 200 |
| dropped_on_other_thread | 9 | 0 |
| socket_ok | 200 | 200 |
| socket_close_avg_us | 28.9 | 14.2 |
| socket_close_worst_us | 177 | 114 |
| generation_refused | 200 | 200 |
| generation_ok | 1 | 1 |
| early_drop_refused | 200 | 200 |
| box_to_host_ok | 200 | 200 |
| box_to_host_refused | 0 | 0 |
| cap | 8 | 8 |
| past_cap_faulted | 100 | 100 |
| at_cap_done | 100 | 100 |
| minted | 142,800 | 142,800 |
| released | 142,800 | 142,800 |
| fds_left | 0 | 0 |
| live_resources | 0 | 0 |
| leaked_allocs | 0 | 0 |

**7 Stop** (`BENCH=stop`)

| key | coro | thread |
|---|---:|---:|
| n | 200 | 200 |
| handles_held | 800 | 800 |
| live_after_parked_stop | 0 | 0 |
| parked_p50_us | 885 | 4,088 |
| parked_p95_us | 1,932 | 7,381 |
| parked_all_ms | 2.03 | 8.06 |
| allocating_p50_us | 0.5 | 0.833 |
| allocating_worst_us | 0.667 | 0.958 |
| spinning_p50_us | 65.5 | 100 |
| spinning_worst_us | 76.9 | 151 |
| signal_unwinds | 7 | 7 |
| jobs_after_signal_ok | 1 | 1 |
| outside_released_while_parked | 200 | 200 |
| outside_all_ms | 2.61 | 8.2 |
| footprint_delta_mib | 14.3 | 8.83 |
| fds_left | 0 | 0 |
| live_resources | 0 | 0 |
| leaked_allocs | 0 | 0 |

**8 Job start and end** (`BENCH=startend`)

| key | coro | thread |
|---|---:|---:|
| n | 1,000 | 1,000 |
| cold_jobs_per_s | 142,807 | 15,517 |
| warm_jobs_per_s | 235,933 | 26,282 |
| job_body_p50_us | 0.208 | 0.042 |

**9 Stack** (`BENCH=stack`)

| key | coro | thread |
|---|---:|---:|
| n | 10 | 10 |
| parked | 1 | 1 |
| reserve_kib | 8,192 | 65,536 |
| stack_used_bytes | 16,400 | 0 |
| bytes_per_frame | 16.4 | 0 |
| stack_committed_kib | 255 | 0 |
| kib_per_job | 52.8 | 48.0 |
| virtual_gib | 0.635 | 0.625 |

**10 Streaming and backpressure** (`BENCH=stream`)

| key | coro | thread |
|---|---:|---:|
| updates_per_s | 63,989 | 63,989 |
| queue_bound | 64 | 64 |
| queue_deepest | 64 | 64 |
| sender_parks | 4,753 | 4,241 |
| footprint_growth_kib | 608 | 192 |

**12 Mixed** (`BENCH=mixed`)

| key | coro | thread |
|---|---:|---:|
| seconds | 2 | 2 |
| waiters | 500 | 500 |
| waiter_wakes | 19,500 | 21,000 |
| waiter_worst_late_ms | 18.2 | 9.71 |
| cpu_jobs_done | 952 | 1,095 |
| short_jobs | 2,000 | 1,996 |
| short_unfinished | 3 | 1 |
| short_p50_us | 1,334 | 18.0 |
| short_p95_us | 4,497 | 716 |
| short_worst_ms | 20.7 | 3.95 |
| footprint_growth_mib | 0.188 | 0.125 |
| mixed_tick_p95_us | 3,816 | 3,887 |
| mixed_tick_worst_us | 5,072 | 5,659 |
| live_resources | 0 | 0 |
| leaked_allocs | 0 | 0 |
| slice_ms | 0 | 0 |

**11 Crossing (stub)** (`BENCH=crossing`)

| key | stub |
|---|---:|
| status | stub |
