# Benchmark

Cross-language micro-benchmarks tracking **Dusky** against a native **Zig** baseline and five mainstream runtimes. Wall time is measured externally with [`hyperfine`](https://github.com/sharkdp/hyperfine) and peak memory with GNU `/usr/bin/time`; the benchmark programs contain **no timing or instrumentation code**.
> This benchmark is not evidence that X is faster than Y, its main purpose is to track Dusky performance specially on versions change, so we can notice performance problems/gains.

Regenerate this file with:

```bash
python3 run_benchmarks.py
```

> **Note:** This benchmark generation script and the algorithms were AI-generated. I haven't deeply reviewed them, so they may contain errors.

## Machine

| Field | Value |
| --- | --- |
| OS | Fedora Linux 44 (Workstation Edition) |
| Kernel | Linux 7.3.4-200.fc44.x86_64 |
| Architecture | x86_64 |
| CPU | AMD Ryzen 5 5600X 6-Core Processor |
| Cores / Threads | 6 cores / 12 threads |
| CPU max | 4.65 GHz |
| Memory | 31.2 GiB total |
| Date | 2026-11-29 06:39 UTC |

## Language toolchains

| Language | Version / mode |
| --- | --- |
| **Dusky** | **0.17.0-devel (git db80015) — built with Zig 0.16.0, ReleaseFast** |
| Zig (native) | 0.16.0 — native baseline, build-exe -OReleaseFast |
| Java | openjdk version 25.0.5 2026-10-20 — precompiled with javac, JVM startup included |
| Node.js | v22.23.1 |
| Python 3 | Python 3.14.10 |
| Ruby | ruby 4.0.10 (2026-11-19 revision a704b7cd95) +PRISM |
| Lua | Lua 5.4.8  Copyright (C) 1994-2025 Lua.org, PUC-Rio |
| hyperfine | hyperfine 1.20.0 |

## Methodology

- Wall time is sampled by hyperfine with `--warmup 2 --min-runs 5 -N` (no intermediate shell).
- Peak memory is the resident-set high-water mark from `/usr/bin/time -f %M`, reported as the **median of 3 runs**. It includes the runtime/interpreter footprint (JVM, V8, CPython, the Dusky VM, …) plus the workload.
- **Zig (native)** is the baseline: compiled with `zig build-exe -OReleaseFast`. The **Relative** column and the summary charts are normalised to it (Zig = 1.00×, i.e. "× slower than native").
- No external libraries are used by any benchmark program.
- Every program is verified to print the expected result before measuring.

## Results

### Recursive Fibonacci (`fib`)

Compute fib(35) with pure recursion (fib(n-1) + fib(n-2)).

Expected output: `9227465`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 19.6 ms | 395.7 µs | 19.2 ms | 21.9 ms | 1.00× | 0.7 MiB |
| Java | 44.2 ms | 867.1 µs | 41.4 ms | 46.9 ms | 2.25× | 38.1 MiB |
| Node.js | 151.1 ms | 2.6 ms | 147.0 ms | 156.2 ms | 7.70× | 58.7 MiB |
| Lua | 469.0 ms | 7.2 ms | 458.8 ms | 477.0 ms | 23.89× | 2.7 MiB |
| **Dusky** | **537.0 ms** | **11.4 ms** | **524.3 ms** | **555.2 ms** | **27.36×** | **14.0 MiB** |
| Ruby | 707.8 ms | 9.9 ms | 695.9 ms | 721.5 ms | 36.06× | 14.2 MiB |
| Python 3 | 925.5 ms | 27.6 ms | 894.1 ms | 955.0 ms | 47.15× | 9.2 MiB |

![Recursive Fibonacci](assets/fib.png)

![Recursive Fibonacci memory](assets/fib_mem.png)

### Particle System (`particles`)

100,000 particles, 100 update passes of x += vx / y += vy; print x of the 50,000th particle.

Expected output: `50049`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 6.3 ms | 332.8 µs | 5.7 ms | 7.7 ms | 1.00× | 3.8 MiB |
| Java | 32.6 ms | 1.4 ms | 30.7 ms | 35.7 ms | 5.20× | 44.1 MiB |
| Node.js | 153.1 ms | 3.1 ms | 147.6 ms | 162.5 ms | 24.40× | 85.7 MiB |
| Lua | 263.9 ms | 5.4 ms | 250.6 ms | 269.1 ms | 42.07× | 21.6 MiB |
| **Dusky** | **600.5 ms** | **24.4 ms** | **561.5 ms** | **628.9 ms** | **95.73×** | **27.6 MiB** |
| Ruby | 1.501 s | 19.5 ms | 1.469 s | 1.516 s | 239.25× | 30.7 MiB |
| Python 3 | 1.579 s | 31.9 ms | 1.540 s | 1.612 s | 251.78× | 34.9 MiB |

![Particle System](assets/particles.png)

![Particle System memory](assets/particles_mem.png)

### Sieve of Eratosthenes (`primes`)

Count primes up to 100,000 using a contiguous boolean array.

Expected output: `9592`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 739.2 µs | 64.2 µs | 609.2 µs | 1.1 ms | 1.00× | 0.8 MiB |
| Lua | 5.3 ms | 222.5 µs | 4.8 ms | 7.4 ms | 7.15× | 4.7 MiB |
| **Dusky** | **12.8 ms** | **351.6 µs** | **12.0 ms** | **14.6 ms** | **17.35×** | **15.6 MiB** |
| Java | 16.7 ms | 561.2 µs | 15.9 ms | 21.2 ms | 22.66× | 37.8 MiB |
| Python 3 | 23.4 ms | 704.8 µs | 22.1 ms | 26.1 ms | 31.60× | 10.0 MiB |
| Ruby | 45.7 ms | 996.2 µs | 44.3 ms | 49.8 ms | 61.89× | 15.1 MiB |
| Node.js | 76.4 ms | 1.4 ms | 74.2 ms | 80.5 ms | 103.37× | 59.9 MiB |

![Sieve of Eratosthenes](assets/primes.png)

![Sieve of Eratosthenes memory](assets/primes_mem.png)

### QuickSort (`quicksort`)

Sort 10,000 descending ints in place with a hand-written, recursive middle-pivot quicksort; print value at index 5000.

Expected output: `5001`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 682.6 µs | 62.6 µs | 562.8 µs | 1.1 ms | 1.00× | 0.7 MiB |
| Lua | 3.0 ms | 96.2 µs | 2.8 ms | 4.5 ms | 4.40× | 3.1 MiB |
| **Dusky** | **6.5 ms** | **255.7 µs** | **5.9 ms** | **9.5 ms** | **9.50×** | **14.2 MiB** |
| Python 3 | 15.2 ms | 663.7 µs | 14.2 ms | 18.2 ms | 22.23× | 9.7 MiB |
| Java | 16.7 ms | 655.2 µs | 15.6 ms | 18.8 ms | 24.47× | 38.2 MiB |
| Ruby | 43.3 ms | 1.8 ms | 40.5 ms | 48.7 ms | 63.41× | 14.4 MiB |
| Node.js | 78.1 ms | 3.3 ms | 74.5 ms | 90.8 ms | 114.38× | 59.1 MiB |

![QuickSort](assets/quicksort.png)

![QuickSort memory](assets/quicksort_mem.png)

### Mandelbrot (`mandelbrot`)

800x800 grid, up to 1000 iterations per pixel (identical IEEE-754 double math everywhere); print the sum of all iteration counts as a checksum.

Expected output: `141554306`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 310.1 ms | 734.1 µs | 309.3 ms | 311.1 ms | 1.00× | 0.7 MiB |
| Java | 335.1 ms | 2.2 ms | 333.2 ms | 339.6 ms | 1.08× | 38.7 MiB |
| Node.js | 387.6 ms | 1.8 ms | 385.9 ms | 390.1 ms | 1.25× | 60.8 MiB |
| Lua | 4.451 s | 53.7 ms | 4.398 s | 4.537 s | 14.35× | 2.8 MiB |
| Ruby | 9.901 s | 94.2 ms | 9.759 s | 10.022 s | 31.93× | 14.4 MiB |
| **Dusky** | **16.113 s** | **129.9 ms** | **16.014 s** | **16.337 s** | **51.96×** | **13.8 MiB** |
| Python 3 | 39.449 s | 654.9 ms | 38.667 s | 40.136 s | 127.22× | 9.4 MiB |

![Mandelbrot](assets/mandelbrot.png)

![Mandelbrot memory](assets/mandelbrot_mem.png)

### Strings (`strings`)

1,000,000 iterations of: build "item {i}: value={i*3} tag={name}" by interpolation, split it on spaces, join the pieces with commas; print the sum of the line, piece-count and joined lengths.

Expected output: `73037032`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 88.9 ms | 2.6 ms | 86.0 ms | 94.7 ms | 1.00× | 0.7 MiB |
| Java | 314.2 ms | 5.1 ms | 307.9 ms | 321.9 ms | 3.53× | 286.3 MiB |
| Node.js | 438.6 ms | 7.6 ms | 425.9 ms | 448.8 ms | 4.93× | 91.1 MiB |
| Python 3 | 576.4 ms | 9.5 ms | 567.4 ms | 590.6 ms | 6.48× | 9.2 MiB |
| Ruby | 922.4 ms | 7.3 ms | 915.5 ms | 931.3 ms | 10.38× | 14.4 MiB |
| Lua | 1.141 s | 17.3 ms | 1.121 s | 1.161 s | 12.84× | 2.7 MiB |
| **Dusky** | **3.642 s** | **21.8 ms** | **3.608 s** | **3.664 s** | **40.96×** | **15.2 MiB** |

![Strings](assets/strings.png)

![Strings memory](assets/strings_mem.png)

### String Concatenation (`concat`)

Grow a string by appending "ab" 200,000 times with plain concatenation (no builder), so every step copies the whole string; print the final length.

Expected output: `400000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Node.js | 90.7 ms | 1.5 ms | 87.7 ms | 94.2 ms | 0.14× | 70.7 MiB |
| Zig (native) | 643.0 ms | 17.1 ms | 628.3 ms | 671.9 ms | 1.00× | 1.4 MiB |
| **Dusky** | **1.940 s** | **30.2 ms** | **1.911 s** | **1.977 s** | **3.02×** | **15.4 MiB** |
| Java | 3.291 s | 36.3 ms | 3.253 s | 3.352 s | 5.12× | 569.1 MiB |
| Python 3 | 3.321 s | 11.1 ms | 3.306 s | 3.333 s | 5.16× | 10.2 MiB |
| Ruby | 3.487 s | 46.2 ms | 3.450 s | 3.540 s | 5.42× | 78.4 MiB |
| Lua | 4.776 s | 17.8 ms | 4.748 s | 4.795 s | 7.43× | 5.5 MiB |

![String Concatenation](assets/concat.png)

![String Concatenation memory](assets/concat_mem.png)

### CSV Parsing (`parse`)

Build 500,000 "i,(i*7)%1000,item{i}" rows, join them with newlines, then split the text back into rows and fields and parse the first two fields as ints; print their sum plus the row count.

Expected output: `125250000000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 52.6 ms | 1.2 ms | 51.0 ms | 56.5 ms | 1.00× | 49.7 MiB |
| Java | 231.0 ms | 2.9 ms | 226.1 ms | 235.4 ms | 4.39× | 259.5 MiB |
| Node.js | 332.9 ms | 3.7 ms | 326.6 ms | 338.7 ms | 6.33× | 209.4 MiB |
| Python 3 | 351.6 ms | 8.8 ms | 338.6 ms | 366.3 ms | 6.69× | 88.5 MiB |
| Lua | 517.0 ms | 3.9 ms | 511.2 ms | 521.4 ms | 9.83× | 82.2 MiB |
| Ruby | 545.1 ms | 4.4 ms | 540.2 ms | 551.9 ms | 10.36× | 124.6 MiB |
| **Dusky** | **2.937 s** | **10.8 ms** | **2.923 s** | **2.953 s** | **55.85×** | **227.8 MiB** |

![CSV Parsing](assets/parse.png)

![CSV Parsing memory](assets/parse_mem.png)

### JSON Encode/Decode (`json_codec`)

Decode a 256-record JSON document (strings, arrays, maps, nullables and nested structs) and re-encode it 1,000 times; print the field checksum plus encoded byte lengths.

Expected output: `56833000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Node.js | 409.3 ms | 8.5 ms | 394.3 ms | 422.2 ms | 0.97× | 64.3 MiB |
| Ruby | 422.2 ms | 4.8 ms | 414.9 ms | 428.7 ms | 1.00× | 15.2 MiB |
| Zig (native) | 424.1 ms | 2.9 ms | 421.0 ms | 428.7 ms | 1.00× | 1.1 MiB |
| Python 3 | 732.3 ms | 8.9 ms | 723.7 ms | 747.0 ms | 1.73× | 11.5 MiB |
| **Dusky** | **3.363 s** | **25.9 ms** | **3.326 s** | **3.392 s** | **7.93×** | **15.9 MiB** |

![JSON Encode/Decode](assets/json_codec.png)

![JSON Encode/Decode memory](assets/json_codec_mem.png)

## Time summary

Slowdown of each language relative to the **Zig (native)** baseline in each benchmark (log scale).

![Time summary](assets/summary.png)

## Memory summary

Peak resident memory per benchmark (log scale).

![Memory summary](assets/summary_mem.png)
