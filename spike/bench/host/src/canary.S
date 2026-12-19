// Written by a short script in the spike session (not kept): edit by hand.
// uint64_t spike_canary(uint64_t iterations): a leaf loop that keeps a known
// pattern in v0-v31, x3-x17, x21-x28 and the 128 bytes below sp (the red
// zone), and checks all of it every iteration. Returns 0 when nothing ever
// changed, else 1 + the number of the first check that failed. A preemption
// that lands here must put every one of them back.
#if defined(__aarch64__)
.text
.globl _spike_canary
.globl _spike_canary_end
.p2align 2
_spike_canary:
  sub sp, sp, #176
  stp x19, x20, [sp, #0]
  stp x21, x22, [sp, #16]
  stp x23, x24, [sp, #32]
  stp x25, x26, [sp, #48]
  stp x27, x28, [sp, #64]
  stp x29, x30, [sp, #80]
  stp d8, d9, [sp, #96]
  stp d10, d11, [sp, #112]
  stp d12, d13, [sp, #128]
  stp d14, d15, [sp, #144]
  mov x19, x0
  mov x20, #0x0101010101010101
  mov x0, #1
  mul x0, x0, x20
  dup v0.2d, x0
  mov x0, #2
  mul x0, x0, x20
  dup v1.2d, x0
  mov x0, #3
  mul x0, x0, x20
  dup v2.2d, x0
  mov x0, #4
  mul x0, x0, x20
  dup v3.2d, x0
  mov x0, #5
  mul x0, x0, x20
  dup v4.2d, x0
  mov x0, #6
  mul x0, x0, x20
  dup v5.2d, x0
  mov x0, #7
  mul x0, x0, x20
  dup v6.2d, x0
  mov x0, #8
  mul x0, x0, x20
  dup v7.2d, x0
  mov x0, #9
  mul x0, x0, x20
  dup v8.2d, x0
  mov x0, #10
  mul x0, x0, x20
  dup v9.2d, x0
  mov x0, #11
  mul x0, x0, x20
  dup v10.2d, x0
  mov x0, #12
  mul x0, x0, x20
  dup v11.2d, x0
  mov x0, #13
  mul x0, x0, x20
  dup v12.2d, x0
  mov x0, #14
  mul x0, x0, x20
  dup v13.2d, x0
  mov x0, #15
  mul x0, x0, x20
  dup v14.2d, x0
  mov x0, #16
  mul x0, x0, x20
  dup v15.2d, x0
  mov x0, #17
  mul x0, x0, x20
  dup v16.2d, x0
  mov x0, #18
  mul x0, x0, x20
  dup v17.2d, x0
  mov x0, #19
  mul x0, x0, x20
  dup v18.2d, x0
  mov x0, #20
  mul x0, x0, x20
  dup v19.2d, x0
  mov x0, #21
  mul x0, x0, x20
  dup v20.2d, x0
  mov x0, #22
  mul x0, x0, x20
  dup v21.2d, x0
  mov x0, #23
  mul x0, x0, x20
  dup v22.2d, x0
  mov x0, #24
  mul x0, x0, x20
  dup v23.2d, x0
  mov x0, #25
  mul x0, x0, x20
  dup v24.2d, x0
  mov x0, #26
  mul x0, x0, x20
  dup v25.2d, x0
  mov x0, #27
  mul x0, x0, x20
  dup v26.2d, x0
  mov x0, #28
  mul x0, x0, x20
  dup v27.2d, x0
  mov x0, #29
  mul x0, x0, x20
  dup v28.2d, x0
  mov x0, #30
  mul x0, x0, x20
  dup v29.2d, x0
  mov x0, #31
  mul x0, x0, x20
  dup v30.2d, x0
  mov x0, #32
  mul x0, x0, x20
  dup v31.2d, x0
  mov x3, #20483
  mov x4, #20484
  mov x5, #20485
  mov x6, #20486
  mov x7, #20487
  mov x8, #20488
  mov x9, #20489
  mov x10, #20490
  mov x11, #20491
  mov x12, #20492
  mov x13, #20493
  mov x14, #20494
  mov x15, #20495
  mov x16, #20496
  mov x17, #20497
  mov x21, #20501
  mov x22, #20502
  mov x23, #20503
  mov x24, #20504
  mov x25, #20505
  mov x26, #20506
  mov x27, #20507
  mov x28, #20508
  mov x0, #65
  mul x0, x0, x20
  stur x0, [sp, #-8]
  mov x0, #66
  mul x0, x0, x20
  stur x0, [sp, #-16]
  mov x0, #67
  mul x0, x0, x20
  stur x0, [sp, #-24]
  mov x0, #68
  mul x0, x0, x20
  stur x0, [sp, #-32]
  mov x0, #69
  mul x0, x0, x20
  stur x0, [sp, #-40]
  mov x0, #70
  mul x0, x0, x20
  stur x0, [sp, #-48]
  mov x0, #71
  mul x0, x0, x20
  stur x0, [sp, #-56]
  mov x0, #72
  mul x0, x0, x20
  stur x0, [sp, #-64]
  mov x0, #73
  mul x0, x0, x20
  stur x0, [sp, #-72]
  mov x0, #74
  mul x0, x0, x20
  stur x0, [sp, #-80]
  mov x0, #75
  mul x0, x0, x20
  stur x0, [sp, #-88]
  mov x0, #76
  mul x0, x0, x20
  stur x0, [sp, #-96]
  mov x0, #77
  mul x0, x0, x20
  stur x0, [sp, #-104]
  mov x0, #78
  mul x0, x0, x20
  stur x0, [sp, #-112]
  mov x0, #79
  mul x0, x0, x20
  stur x0, [sp, #-120]
  mov x0, #80
  mul x0, x0, x20
  stur x0, [sp, #-128]
  cbz x19, 9f
1:
  mov x1, #1
  mul x1, x1, x20
  mov x0, v0.d[0]
  cmp x0, x1
  mov x2, #1
  b.ne 8f
  mov x1, #1
  mul x1, x1, x20
  mov x0, v0.d[1]
  cmp x0, x1
  mov x2, #2
  b.ne 8f
  mov x1, #2
  mul x1, x1, x20
  mov x0, v1.d[0]
  cmp x0, x1
  mov x2, #3
  b.ne 8f
  mov x1, #2
  mul x1, x1, x20
  mov x0, v1.d[1]
  cmp x0, x1
  mov x2, #4
  b.ne 8f
  mov x1, #3
  mul x1, x1, x20
  mov x0, v2.d[0]
  cmp x0, x1
  mov x2, #5
  b.ne 8f
  mov x1, #3
  mul x1, x1, x20
  mov x0, v2.d[1]
  cmp x0, x1
  mov x2, #6
  b.ne 8f
  mov x1, #4
  mul x1, x1, x20
  mov x0, v3.d[0]
  cmp x0, x1
  mov x2, #7
  b.ne 8f
  mov x1, #4
  mul x1, x1, x20
  mov x0, v3.d[1]
  cmp x0, x1
  mov x2, #8
  b.ne 8f
  mov x1, #5
  mul x1, x1, x20
  mov x0, v4.d[0]
  cmp x0, x1
  mov x2, #9
  b.ne 8f
  mov x1, #5
  mul x1, x1, x20
  mov x0, v4.d[1]
  cmp x0, x1
  mov x2, #10
  b.ne 8f
  mov x1, #6
  mul x1, x1, x20
  mov x0, v5.d[0]
  cmp x0, x1
  mov x2, #11
  b.ne 8f
  mov x1, #6
  mul x1, x1, x20
  mov x0, v5.d[1]
  cmp x0, x1
  mov x2, #12
  b.ne 8f
  mov x1, #7
  mul x1, x1, x20
  mov x0, v6.d[0]
  cmp x0, x1
  mov x2, #13
  b.ne 8f
  mov x1, #7
  mul x1, x1, x20
  mov x0, v6.d[1]
  cmp x0, x1
  mov x2, #14
  b.ne 8f
  mov x1, #8
  mul x1, x1, x20
  mov x0, v7.d[0]
  cmp x0, x1
  mov x2, #15
  b.ne 8f
  mov x1, #8
  mul x1, x1, x20
  mov x0, v7.d[1]
  cmp x0, x1
  mov x2, #16
  b.ne 8f
  mov x1, #9
  mul x1, x1, x20
  mov x0, v8.d[0]
  cmp x0, x1
  mov x2, #17
  b.ne 8f
  mov x1, #9
  mul x1, x1, x20
  mov x0, v8.d[1]
  cmp x0, x1
  mov x2, #18
  b.ne 8f
  mov x1, #10
  mul x1, x1, x20
  mov x0, v9.d[0]
  cmp x0, x1
  mov x2, #19
  b.ne 8f
  mov x1, #10
  mul x1, x1, x20
  mov x0, v9.d[1]
  cmp x0, x1
  mov x2, #20
  b.ne 8f
  mov x1, #11
  mul x1, x1, x20
  mov x0, v10.d[0]
  cmp x0, x1
  mov x2, #21
  b.ne 8f
  mov x1, #11
  mul x1, x1, x20
  mov x0, v10.d[1]
  cmp x0, x1
  mov x2, #22
  b.ne 8f
  mov x1, #12
  mul x1, x1, x20
  mov x0, v11.d[0]
  cmp x0, x1
  mov x2, #23
  b.ne 8f
  mov x1, #12
  mul x1, x1, x20
  mov x0, v11.d[1]
  cmp x0, x1
  mov x2, #24
  b.ne 8f
  mov x1, #13
  mul x1, x1, x20
  mov x0, v12.d[0]
  cmp x0, x1
  mov x2, #25
  b.ne 8f
  mov x1, #13
  mul x1, x1, x20
  mov x0, v12.d[1]
  cmp x0, x1
  mov x2, #26
  b.ne 8f
  mov x1, #14
  mul x1, x1, x20
  mov x0, v13.d[0]
  cmp x0, x1
  mov x2, #27
  b.ne 8f
  mov x1, #14
  mul x1, x1, x20
  mov x0, v13.d[1]
  cmp x0, x1
  mov x2, #28
  b.ne 8f
  mov x1, #15
  mul x1, x1, x20
  mov x0, v14.d[0]
  cmp x0, x1
  mov x2, #29
  b.ne 8f
  mov x1, #15
  mul x1, x1, x20
  mov x0, v14.d[1]
  cmp x0, x1
  mov x2, #30
  b.ne 8f
  mov x1, #16
  mul x1, x1, x20
  mov x0, v15.d[0]
  cmp x0, x1
  mov x2, #31
  b.ne 8f
  mov x1, #16
  mul x1, x1, x20
  mov x0, v15.d[1]
  cmp x0, x1
  mov x2, #32
  b.ne 8f
  mov x1, #17
  mul x1, x1, x20
  mov x0, v16.d[0]
  cmp x0, x1
  mov x2, #33
  b.ne 8f
  mov x1, #17
  mul x1, x1, x20
  mov x0, v16.d[1]
  cmp x0, x1
  mov x2, #34
  b.ne 8f
  mov x1, #18
  mul x1, x1, x20
  mov x0, v17.d[0]
  cmp x0, x1
  mov x2, #35
  b.ne 8f
  mov x1, #18
  mul x1, x1, x20
  mov x0, v17.d[1]
  cmp x0, x1
  mov x2, #36
  b.ne 8f
  mov x1, #19
  mul x1, x1, x20
  mov x0, v18.d[0]
  cmp x0, x1
  mov x2, #37
  b.ne 8f
  mov x1, #19
  mul x1, x1, x20
  mov x0, v18.d[1]
  cmp x0, x1
  mov x2, #38
  b.ne 8f
  mov x1, #20
  mul x1, x1, x20
  mov x0, v19.d[0]
  cmp x0, x1
  mov x2, #39
  b.ne 8f
  mov x1, #20
  mul x1, x1, x20
  mov x0, v19.d[1]
  cmp x0, x1
  mov x2, #40
  b.ne 8f
  mov x1, #21
  mul x1, x1, x20
  mov x0, v20.d[0]
  cmp x0, x1
  mov x2, #41
  b.ne 8f
  mov x1, #21
  mul x1, x1, x20
  mov x0, v20.d[1]
  cmp x0, x1
  mov x2, #42
  b.ne 8f
  mov x1, #22
  mul x1, x1, x20
  mov x0, v21.d[0]
  cmp x0, x1
  mov x2, #43
  b.ne 8f
  mov x1, #22
  mul x1, x1, x20
  mov x0, v21.d[1]
  cmp x0, x1
  mov x2, #44
  b.ne 8f
  mov x1, #23
  mul x1, x1, x20
  mov x0, v22.d[0]
  cmp x0, x1
  mov x2, #45
  b.ne 8f
  mov x1, #23
  mul x1, x1, x20
  mov x0, v22.d[1]
  cmp x0, x1
  mov x2, #46
  b.ne 8f
  mov x1, #24
  mul x1, x1, x20
  mov x0, v23.d[0]
  cmp x0, x1
  mov x2, #47
  b.ne 8f
  mov x1, #24
  mul x1, x1, x20
  mov x0, v23.d[1]
  cmp x0, x1
  mov x2, #48
  b.ne 8f
  mov x1, #25
  mul x1, x1, x20
  mov x0, v24.d[0]
  cmp x0, x1
  mov x2, #49
  b.ne 8f
  mov x1, #25
  mul x1, x1, x20
  mov x0, v24.d[1]
  cmp x0, x1
  mov x2, #50
  b.ne 8f
  mov x1, #26
  mul x1, x1, x20
  mov x0, v25.d[0]
  cmp x0, x1
  mov x2, #51
  b.ne 8f
  mov x1, #26
  mul x1, x1, x20
  mov x0, v25.d[1]
  cmp x0, x1
  mov x2, #52
  b.ne 8f
  mov x1, #27
  mul x1, x1, x20
  mov x0, v26.d[0]
  cmp x0, x1
  mov x2, #53
  b.ne 8f
  mov x1, #27
  mul x1, x1, x20
  mov x0, v26.d[1]
  cmp x0, x1
  mov x2, #54
  b.ne 8f
  mov x1, #28
  mul x1, x1, x20
  mov x0, v27.d[0]
  cmp x0, x1
  mov x2, #55
  b.ne 8f
  mov x1, #28
  mul x1, x1, x20
  mov x0, v27.d[1]
  cmp x0, x1
  mov x2, #56
  b.ne 8f
  mov x1, #29
  mul x1, x1, x20
  mov x0, v28.d[0]
  cmp x0, x1
  mov x2, #57
  b.ne 8f
  mov x1, #29
  mul x1, x1, x20
  mov x0, v28.d[1]
  cmp x0, x1
  mov x2, #58
  b.ne 8f
  mov x1, #30
  mul x1, x1, x20
  mov x0, v29.d[0]
  cmp x0, x1
  mov x2, #59
  b.ne 8f
  mov x1, #30
  mul x1, x1, x20
  mov x0, v29.d[1]
  cmp x0, x1
  mov x2, #60
  b.ne 8f
  mov x1, #31
  mul x1, x1, x20
  mov x0, v30.d[0]
  cmp x0, x1
  mov x2, #61
  b.ne 8f
  mov x1, #31
  mul x1, x1, x20
  mov x0, v30.d[1]
  cmp x0, x1
  mov x2, #62
  b.ne 8f
  mov x1, #32
  mul x1, x1, x20
  mov x0, v31.d[0]
  cmp x0, x1
  mov x2, #63
  b.ne 8f
  mov x1, #32
  mul x1, x1, x20
  mov x0, v31.d[1]
  cmp x0, x1
  mov x2, #64
  b.ne 8f
  mov x0, #20483
  cmp x3, x0
  mov x2, #65
  b.ne 8f
  mov x0, #20484
  cmp x4, x0
  mov x2, #66
  b.ne 8f
  mov x0, #20485
  cmp x5, x0
  mov x2, #67
  b.ne 8f
  mov x0, #20486
  cmp x6, x0
  mov x2, #68
  b.ne 8f
  mov x0, #20487
  cmp x7, x0
  mov x2, #69
  b.ne 8f
  mov x0, #20488
  cmp x8, x0
  mov x2, #70
  b.ne 8f
  mov x0, #20489
  cmp x9, x0
  mov x2, #71
  b.ne 8f
  mov x0, #20490
  cmp x10, x0
  mov x2, #72
  b.ne 8f
  mov x0, #20491
  cmp x11, x0
  mov x2, #73
  b.ne 8f
  mov x0, #20492
  cmp x12, x0
  mov x2, #74
  b.ne 8f
  mov x0, #20493
  cmp x13, x0
  mov x2, #75
  b.ne 8f
  mov x0, #20494
  cmp x14, x0
  mov x2, #76
  b.ne 8f
  mov x0, #20495
  cmp x15, x0
  mov x2, #77
  b.ne 8f
  mov x0, #20496
  cmp x16, x0
  mov x2, #78
  b.ne 8f
  mov x0, #20497
  cmp x17, x0
  mov x2, #79
  b.ne 8f
  mov x0, #20501
  cmp x21, x0
  mov x2, #80
  b.ne 8f
  mov x0, #20502
  cmp x22, x0
  mov x2, #81
  b.ne 8f
  mov x0, #20503
  cmp x23, x0
  mov x2, #82
  b.ne 8f
  mov x0, #20504
  cmp x24, x0
  mov x2, #83
  b.ne 8f
  mov x0, #20505
  cmp x25, x0
  mov x2, #84
  b.ne 8f
  mov x0, #20506
  cmp x26, x0
  mov x2, #85
  b.ne 8f
  mov x0, #20507
  cmp x27, x0
  mov x2, #86
  b.ne 8f
  mov x0, #20508
  cmp x28, x0
  mov x2, #87
  b.ne 8f
  mov x1, #65
  mul x1, x1, x20
  ldur x0, [sp, #-8]
  cmp x0, x1
  mov x2, #88
  b.ne 8f
  mov x1, #66
  mul x1, x1, x20
  ldur x0, [sp, #-16]
  cmp x0, x1
  mov x2, #89
  b.ne 8f
  mov x1, #67
  mul x1, x1, x20
  ldur x0, [sp, #-24]
  cmp x0, x1
  mov x2, #90
  b.ne 8f
  mov x1, #68
  mul x1, x1, x20
  ldur x0, [sp, #-32]
  cmp x0, x1
  mov x2, #91
  b.ne 8f
  mov x1, #69
  mul x1, x1, x20
  ldur x0, [sp, #-40]
  cmp x0, x1
  mov x2, #92
  b.ne 8f
  mov x1, #70
  mul x1, x1, x20
  ldur x0, [sp, #-48]
  cmp x0, x1
  mov x2, #93
  b.ne 8f
  mov x1, #71
  mul x1, x1, x20
  ldur x0, [sp, #-56]
  cmp x0, x1
  mov x2, #94
  b.ne 8f
  mov x1, #72
  mul x1, x1, x20
  ldur x0, [sp, #-64]
  cmp x0, x1
  mov x2, #95
  b.ne 8f
  mov x1, #73
  mul x1, x1, x20
  ldur x0, [sp, #-72]
  cmp x0, x1
  mov x2, #96
  b.ne 8f
  mov x1, #74
  mul x1, x1, x20
  ldur x0, [sp, #-80]
  cmp x0, x1
  mov x2, #97
  b.ne 8f
  mov x1, #75
  mul x1, x1, x20
  ldur x0, [sp, #-88]
  cmp x0, x1
  mov x2, #98
  b.ne 8f
  mov x1, #76
  mul x1, x1, x20
  ldur x0, [sp, #-96]
  cmp x0, x1
  mov x2, #99
  b.ne 8f
  mov x1, #77
  mul x1, x1, x20
  ldur x0, [sp, #-104]
  cmp x0, x1
  mov x2, #100
  b.ne 8f
  mov x1, #78
  mul x1, x1, x20
  ldur x0, [sp, #-112]
  cmp x0, x1
  mov x2, #101
  b.ne 8f
  mov x1, #79
  mul x1, x1, x20
  ldur x0, [sp, #-120]
  cmp x0, x1
  mov x2, #102
  b.ne 8f
  mov x1, #80
  mul x1, x1, x20
  ldur x0, [sp, #-128]
  cmp x0, x1
  mov x2, #103
  b.ne 8f
  subs x19, x19, #1
  b.ne 1b
9:
  mov x0, #0
  b 7f
8:
  mov x0, x2
7:
  ldp x19, x20, [sp, #0]
  ldp x21, x22, [sp, #16]
  ldp x23, x24, [sp, #32]
  ldp x25, x26, [sp, #48]
  ldp x27, x28, [sp, #64]
  ldp x29, x30, [sp, #80]
  ldp d8, d9, [sp, #96]
  ldp d10, d11, [sp, #112]
  ldp d12, d13, [sp, #128]
  ldp d14, d15, [sp, #144]
  add sp, sp, #176
  ret
_spike_canary_end:
  ret
#endif
