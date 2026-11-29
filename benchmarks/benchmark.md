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
| Kernel | Linux 7.3.6-200.fc44.x86_64 |
| Architecture | x86_64 |
| CPU | AMD Ryzen 5 5600X 6-Core Processor |
| Cores / Threads | 6 cores / 12 threads |
| CPU max | 4.65 GHz |
| Memory | 31.2 GiB total |
| Date | 2026-11-29 19:40 UTC |

## Language toolchains

| Language | Version / mode |
| --- | --- |
| **Dusky** | **0.17.0 (git 967724c) — built with Zig 0.16.0, ReleaseFast** |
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
| Zig (native) | 19.8 ms | 359.1 µs | 19.2 ms | 20.9 ms | 1.00× | 0.5 MiB |
| Java | 43.8 ms | 850.8 µs | 41.1 ms | 47.4 ms | 2.22× | 38.1 MiB |
| Node.js | 149.3 ms | 1.9 ms | 145.7 ms | 152.8 ms | 7.55× | 58.4 MiB |
| Lua | 471.1 ms | 8.7 ms | 462.4 ms | 482.5 ms | 23.81× | 2.8 MiB |
| **Dusky** | **552.2 ms** | **12.5 ms** | **533.8 ms** | **568.1 ms** | **27.91×** | **4.7 MiB** |
| Ruby | 707.8 ms | 12.8 ms | 695.9 ms | 725.1 ms | 35.77× | 14.4 MiB |
| Python 3 | 921.4 ms | 25.7 ms | 897.2 ms | 962.8 ms | 46.57× | 9.1 MiB |

![Recursive Fibonacci](assets/fib.png)

![Recursive Fibonacci memory](assets/fib_mem.png)

### Particle System (`particles`)

100,000 particles, 100 update passes of x += vx / y += vy; print x of the 50,000th particle.

Expected output: `50049`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 6.3 ms | 328.8 µs | 5.7 ms | 7.5 ms | 1.00× | 3.8 MiB |
| Java | 33.2 ms | 1.7 ms | 31.3 ms | 38.5 ms | 5.24× | 44.0 MiB |
| Node.js | 154.8 ms | 8.1 ms | 149.2 ms | 185.4 ms | 24.40× | 85.6 MiB |
| Lua | 265.3 ms | 6.5 ms | 254.9 ms | 276.2 ms | 41.83× | 21.6 MiB |
| **Dusky** | **612.4 ms** | **13.5 ms** | **592.4 ms** | **622.3 ms** | **96.55×** | **18.0 MiB** |
| Ruby | 1.471 s | 13.1 ms | 1.456 s | 1.489 s | 231.88× | 30.8 MiB |
| Python 3 | 1.631 s | 43.5 ms | 1.563 s | 1.673 s | 257.21× | 34.9 MiB |

![Particle System](assets/particles.png)

![Particle System memory](assets/particles_mem.png)

### Sieve of Eratosthenes (`primes`)

Count primes up to 100,000 using a contiguous boolean array.

Expected output: `9592`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 750.2 µs | 66.5 µs | 606.6 µs | 1.1 ms | 1.00× | 0.8 MiB |
| Lua | 5.3 ms | 178.7 µs | 4.8 ms | 5.9 ms | 7.02× | 4.8 MiB |
| **Dusky** | **12.9 ms** | **334.2 µs** | **12.0 ms** | **14.8 ms** | **17.19×** | **6.3 MiB** |
| Java | 17.1 ms | 886.1 µs | 16.0 ms | 24.2 ms | 22.80× | 38.2 MiB |
| Python 3 | 23.3 ms | 665.4 µs | 22.2 ms | 27.1 ms | 31.06× | 9.9 MiB |
| Ruby | 47.8 ms | 3.0 ms | 44.2 ms | 59.0 ms | 63.67× | 15.1 MiB |
| Node.js | 78.6 ms | 2.9 ms | 74.5 ms | 85.8 ms | 104.77× | 59.8 MiB |

![Sieve of Eratosthenes](assets/primes.png)

![Sieve of Eratosthenes memory](assets/primes_mem.png)

### QuickSort (`quicksort`)

Sort 10,000 descending ints in place with a hand-written, recursive middle-pivot quicksort; print value at index 5000.

Expected output: `5001`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 695.5 µs | 75.9 µs | 565.2 µs | 3.1 ms | 1.00× | 0.8 MiB |
| Lua | 3.0 ms | 115.9 µs | 2.7 ms | 3.5 ms | 4.35× | 3.0 MiB |
| **Dusky** | **6.5 ms** | **150.6 µs** | **6.1 ms** | **7.7 ms** | **9.34×** | **5.1 MiB** |
| Python 3 | 14.8 ms | 460.9 µs | 14.0 ms | 16.0 ms | 21.27× | 9.6 MiB |
| Java | 16.3 ms | 604.3 µs | 15.2 ms | 19.3 ms | 23.49× | 38.1 MiB |
| Ruby | 40.9 ms | 648.4 µs | 40.2 ms | 43.4 ms | 58.84× | 14.5 MiB |
| Node.js | 75.0 ms | 1.4 ms | 72.1 ms | 78.1 ms | 107.79× | 58.8 MiB |

![QuickSort](assets/quicksort.png)

![QuickSort memory](assets/quicksort_mem.png)

### Mandelbrot (`mandelbrot`)

800x800 grid, up to 1000 iterations per pixel (identical IEEE-754 double math everywhere); print the sum of all iteration counts as a checksum.

Expected output: `141554306`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 309.9 ms | 2.0 ms | 307.1 ms | 313.0 ms | 1.00× | 0.7 MiB |
| Java | 332.1 ms | 750.2 µs | 330.5 ms | 332.8 ms | 1.07× | 38.7 MiB |
| Node.js | 384.5 ms | 2.1 ms | 381.9 ms | 387.5 ms | 1.24× | 60.8 MiB |
| Lua | 4.481 s | 134.1 ms | 4.342 s | 4.705 s | 14.46× | 2.9 MiB |
| Ruby | 9.980 s | 325.3 ms | 9.662 s | 10.505 s | 32.21× | 14.5 MiB |
| **Dusky** | **16.458 s** | **141.3 ms** | **16.303 s** | **16.607 s** | **53.12×** | **4.8 MiB** |
| Python 3 | 39.548 s | 1.564 s | 38.030 s | 41.936 s | 127.63× | 9.2 MiB |

![Mandelbrot](assets/mandelbrot.png)

![Mandelbrot memory](assets/mandelbrot_mem.png)

### Strings (`strings`)

1,000,000 iterations of: build "item {i}: value={i*3} tag={name}" by interpolation, split it on spaces, join the pieces with commas; print the sum of the line, piece-count and joined lengths.

Expected output: `73037032`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 87.3 ms | 3.3 ms | 84.7 ms | 101.9 ms | 1.00× | 0.7 MiB |
| **Dusky** | **285.3 ms** | **2.7 ms** | **280.9 ms** | **288.9 ms** | **3.27×** | **6.0 MiB** |
| Java | 313.2 ms | 6.5 ms | 307.2 ms | 325.1 ms | 3.59× | 286.2 MiB |
| Node.js | 432.2 ms | 3.8 ms | 426.9 ms | 436.6 ms | 4.95× | 91.2 MiB |
| Python 3 | 576.6 ms | 27.8 ms | 552.2 ms | 622.1 ms | 6.61× | 9.1 MiB |
| Ruby | 914.0 ms | 7.4 ms | 901.9 ms | 919.8 ms | 10.47× | 14.4 MiB |
| Lua | 1.122 s | 13.8 ms | 1.112 s | 1.145 s | 12.86× | 2.7 MiB |

![Strings](assets/strings.png)

![Strings memory](assets/strings_mem.png)

### String Concatenation (`concat`)

Grow a string by appending "ab" 200,000 times with plain concatenation (no builder), so every step copies the whole string; print the final length.

Expected output: `400000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Node.js | 88.5 ms | 1.2 ms | 86.6 ms | 90.8 ms | 0.14× | 70.8 MiB |
| Zig (native) | 644.9 ms | 7.4 ms | 639.1 ms | 655.4 ms | 1.00× | 1.4 MiB |
| **Dusky** | **1.108 s** | **3.7 ms** | **1.103 s** | **1.112 s** | **1.72×** | **6.3 MiB** |
| Java | 3.297 s | 7.7 ms | 3.284 s | 3.303 s | 5.11× | 717.1 MiB |
| Python 3 | 3.326 s | 20.2 ms | 3.307 s | 3.359 s | 5.16× | 10.3 MiB |
| Ruby | 3.327 s | 16.4 ms | 3.304 s | 3.346 s | 5.16× | 78.5 MiB |
| Lua | 4.802 s | 55.9 ms | 4.757 s | 4.892 s | 7.45× | 5.1 MiB |

![String Concatenation](assets/concat.png)

![String Concatenation memory](assets/concat_mem.png)

### CSV Parsing (`parse`)

Build 500,000 "i,(i*7)%1000,item{i}" rows, join them with newlines, then split the text back into rows and fields and parse the first two fields as ints; print their sum plus the row count.

Expected output: `125250000000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 52.6 ms | 1.3 ms | 51.2 ms | 58.7 ms | 1.00× | 49.5 MiB |
| Java | 231.4 ms | 2.7 ms | 227.6 ms | 237.0 ms | 4.40× | 259.6 MiB |
| Node.js | 340.7 ms | 23.2 ms | 330.4 ms | 402.0 ms | 6.48× | 206.0 MiB |
| Python 3 | 352.8 ms | 5.9 ms | 343.4 ms | 359.6 ms | 6.71× | 88.2 MiB |
| **Dusky** | **421.2 ms** | **5.9 ms** | **415.1 ms** | **433.2 ms** | **8.01×** | **212.7 MiB** |
| Ruby | 554.9 ms | 1.0 ms | 553.2 ms | 556.0 ms | 10.55× | 124.6 MiB |
| Lua | 585.2 ms | 51.9 ms | 531.6 ms | 665.8 ms | 11.13× | 82.4 MiB |

![CSV Parsing](assets/parse.png)

![CSV Parsing memory](assets/parse_mem.png)

### JSON Encode/Decode (`json_codec`)

Decode a 256-record JSON document (strings, arrays, maps, nullables and nested structs) and re-encode it 1,000 times; print the field checksum plus encoded byte lengths.

Expected output: `56833000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| **Dusky** | **287.0 ms** | **2.0 ms** | **284.8 ms** | **290.0 ms** | **0.98×** | **6.2 MiB** |
| Zig (native) | 292.2 ms | 5.9 ms | 285.2 ms | 304.4 ms | 1.00× | 0.9 MiB |
| Node.js | 403.0 ms | 7.2 ms | 394.5 ms | 410.2 ms | 1.38× | 64.2 MiB |
| Ruby | 413.3 ms | 5.0 ms | 405.6 ms | 422.0 ms | 1.41× | 15.4 MiB |
| Python 3 | 722.2 ms | 19.8 ms | 708.6 ms | 757.1 ms | 2.47× | 11.3 MiB |

![JSON Encode/Decode](assets/json_codec.png)

![JSON Encode/Decode memory](assets/json_codec_mem.png)

## Time summary

Slowdown of each language relative to the **Zig (native)** baseline in each benchmark (log scale).

![Time summary](assets/summary.png)

## Memory summary

Peak resident memory per benchmark (log scale).

![Memory summary](assets/summary_mem.png)
