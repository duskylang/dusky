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
| Date | 2026-12-06 00:31 UTC |

## Language toolchains

| Language | Version / mode |
| --- | --- |
| **Dusky** | **0.18.0 (git 3a69bbc) — built with Zig 0.16.0, ReleaseFast** |
| Zig (native) | 0.16.0 — native baseline, build-exe -OReleaseFast |
| Java | openjdk version 25.0.5.1 2026-11-17 — precompiled with javac, JVM startup included |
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
| Zig (native) | 19.7 ms | 346.6 µs | 19.1 ms | 20.7 ms | 1.00× | 0.7 MiB |
| Java | 43.6 ms | 781.7 µs | 41.1 ms | 46.7 ms | 2.21× | 38.0 MiB |
| Node.js | 148.1 ms | 1.9 ms | 145.8 ms | 151.7 ms | 7.50× | 58.3 MiB |
| Lua | 466.2 ms | 8.2 ms | 457.8 ms | 478.2 ms | 23.61× | 2.7 MiB |
| **Dusky** | **521.8 ms** | **2.1 ms** | **519.4 ms** | **523.8 ms** | **26.43×** | **5.2 MiB** |
| Ruby | 696.8 ms | 10.9 ms | 685.6 ms | 708.8 ms | 35.30× | 14.2 MiB |
| Python 3 | 915.2 ms | 21.4 ms | 890.7 ms | 935.1 ms | 46.36× | 9.0 MiB |

![Recursive Fibonacci](assets/fib.png)

![Recursive Fibonacci memory](assets/fib_mem.png)

### Particle System (`particles`)

100,000 particles, 100 update passes of x += vx / y += vy; print x of the 50,000th particle.

Expected output: `50049`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 6.3 ms | 335.4 µs | 5.6 ms | 7.7 ms | 1.00× | 3.8 MiB |
| Java | 33.0 ms | 1.5 ms | 30.9 ms | 35.2 ms | 5.28× | 43.9 MiB |
| Node.js | 154.2 ms | 1.8 ms | 152.0 ms | 157.1 ms | 24.63× | 85.1 MiB |
| Lua | 265.3 ms | 3.4 ms | 258.8 ms | 271.6 ms | 42.39× | 21.6 MiB |
| **Dusky** | **613.8 ms** | **26.5 ms** | **595.7 ms** | **660.6 ms** | **98.09×** | **18.0 MiB** |
| Ruby | 1.475 s | 16.4 ms | 1.453 s | 1.494 s | 235.76× | 30.7 MiB |
| Python 3 | 1.672 s | 51.7 ms | 1.614 s | 1.715 s | 267.15× | 34.8 MiB |

![Particle System](assets/particles.png)

![Particle System memory](assets/particles_mem.png)

### Sieve of Eratosthenes (`primes`)

Count primes up to 100,000 using a contiguous boolean array.

Expected output: `9592`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 733.4 µs | 65.9 µs | 598.1 µs | 1.1 ms | 1.00× | 0.8 MiB |
| Lua | 5.2 ms | 185.4 µs | 4.8 ms | 6.4 ms | 7.06× | 4.7 MiB |
| **Dusky** | **12.5 ms** | **265.5 µs** | **11.7 ms** | **13.7 ms** | **17.01×** | **6.6 MiB** |
| Java | 16.9 ms | 437.8 µs | 16.1 ms | 18.4 ms | 23.05× | 37.9 MiB |
| Python 3 | 22.8 ms | 668.2 µs | 21.8 ms | 26.1 ms | 31.11× | 9.9 MiB |
| Ruby | 44.7 ms | 1.4 ms | 43.8 ms | 55.1 ms | 61.00× | 14.8 MiB |
| Node.js | 76.6 ms | 1.2 ms | 74.5 ms | 79.5 ms | 104.51× | 59.5 MiB |

![Sieve of Eratosthenes](assets/primes.png)

![Sieve of Eratosthenes memory](assets/primes_mem.png)

### QuickSort (`quicksort`)

Sort 10,000 descending ints in place with a hand-written, recursive middle-pivot quicksort; print value at index 5000.

Expected output: `5001`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 671.5 µs | 60.6 µs | 557.7 µs | 931.2 µs | 1.00× | 0.7 MiB |
| Lua | 3.0 ms | 123.9 µs | 2.7 ms | 3.5 ms | 4.47× | 2.9 MiB |
| **Dusky** | **6.5 ms** | **146.2 µs** | **5.9 ms** | **6.9 ms** | **9.62×** | **5.4 MiB** |
| Python 3 | 14.8 ms | 311.0 µs | 14.1 ms | 16.1 ms | 22.03× | 9.5 MiB |
| Java | 16.2 ms | 382.4 µs | 15.5 ms | 17.8 ms | 24.12× | 38.3 MiB |
| Ruby | 41.4 ms | 904.0 µs | 40.0 ms | 45.0 ms | 61.64× | 14.5 MiB |
| Node.js | 75.0 ms | 1.2 ms | 73.0 ms | 77.8 ms | 111.64× | 58.6 MiB |

![QuickSort](assets/quicksort.png)

![QuickSort memory](assets/quicksort_mem.png)

### Mandelbrot (`mandelbrot`)

800x800 grid, up to 1000 iterations per pixel (identical IEEE-754 double math everywhere); print the sum of all iteration counts as a checksum.

Expected output: `141554306`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 308.8 ms | 1.7 ms | 306.6 ms | 311.0 ms | 1.00× | 0.7 MiB |
| Java | 333.9 ms | 781.9 µs | 333.4 ms | 335.7 ms | 1.08× | 38.8 MiB |
| Node.js | 387.1 ms | 1.5 ms | 385.0 ms | 389.1 ms | 1.25× | 60.9 MiB |
| Lua | 4.474 s | 15.3 ms | 4.457 s | 4.487 s | 14.49× | 2.9 MiB |
| Ruby | 9.972 s | 85.6 ms | 9.866 s | 10.056 s | 32.29× | 14.1 MiB |
| **Dusky** | **12.406 s** | **170.8 ms** | **12.263 s** | **12.622 s** | **40.18×** | **5.1 MiB** |
| Python 3 | 41.712 s | 2.384 s | 38.906 s | 45.200 s | 135.09× | 9.4 MiB |

![Mandelbrot](assets/mandelbrot.png)

![Mandelbrot memory](assets/mandelbrot_mem.png)

### Strings (`strings`)

1,000,000 iterations of: build "item {i}: value={i*3} tag={name}" by interpolation, split it on spaces, join the pieces with commas; print the sum of the line, piece-count and joined lengths.

Expected output: `73037032`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 93.5 ms | 19.9 ms | 86.3 ms | 205.5 ms | 1.00× | 0.7 MiB |
| **Dusky** | **296.4 ms** | **2.7 ms** | **291.8 ms** | **300.6 ms** | **3.17×** | **6.1 MiB** |
| Java | 317.3 ms | 5.7 ms | 308.7 ms | 326.4 ms | 3.39× | 286.6 MiB |
| Node.js | 476.2 ms | 8.9 ms | 463.6 ms | 486.7 ms | 5.09× | 91.3 MiB |
| Python 3 | 592.5 ms | 12.5 ms | 575.9 ms | 608.1 ms | 6.34× | 9.1 MiB |
| Ruby | 939.2 ms | 9.3 ms | 926.0 ms | 951.0 ms | 10.05× | 14.4 MiB |
| Lua | 1.167 s | 9.6 ms | 1.156 s | 1.179 s | 12.48× | 2.8 MiB |

![Strings](assets/strings.png)

![Strings memory](assets/strings_mem.png)

### String Concatenation (`concat`)

Grow a string by appending "ab" 200,000 times with plain concatenation (no builder), so every step copies the whole string; print the final length.

Expected output: `400000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Node.js | 100.4 ms | 2.2 ms | 96.6 ms | 103.9 ms | 0.15× | 70.6 MiB |
| Zig (native) | 661.9 ms | 17.6 ms | 650.6 ms | 692.8 ms | 1.00× | 1.3 MiB |
| **Dusky** | **1.179 s** | **25.0 ms** | **1.142 s** | **1.205 s** | **1.78×** | **6.3 MiB** |
| Java | 3.448 s | 89.7 ms | 3.394 s | 3.606 s | 5.21× | 569.4 MiB |
| Python 3 | 3.479 s | 78.4 ms | 3.416 s | 3.596 s | 5.26× | 9.9 MiB |
| Ruby | 4.285 s | 210.4 ms | 4.093 s | 4.622 s | 6.47× | 78.3 MiB |
| Lua | 4.970 s | 74.5 ms | 4.898 s | 5.067 s | 7.51× | 4.9 MiB |

![String Concatenation](assets/concat.png)

![String Concatenation memory](assets/concat_mem.png)

### CSV Parsing (`parse`)

Build 500,000 "i,(i*7)%1000,item{i}" rows, join them with newlines, then split the text back into rows and fields and parse the first two fields as ints; print their sum plus the row count.

Expected output: `125250000000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 54.8 ms | 1.4 ms | 52.9 ms | 58.6 ms | 1.00× | 49.7 MiB |
| Java | 251.5 ms | 2.9 ms | 245.5 ms | 256.6 ms | 4.59× | 260.6 MiB |
| Node.js | 369.4 ms | 9.6 ms | 357.3 ms | 387.7 ms | 6.74× | 207.5 MiB |
| Python 3 | 373.5 ms | 6.3 ms | 363.1 ms | 381.7 ms | 6.81× | 88.4 MiB |
| **Dusky** | **428.9 ms** | **3.5 ms** | **425.5 ms** | **435.4 ms** | **7.83×** | **212.8 MiB** |
| Ruby | 587.7 ms | 6.7 ms | 580.0 ms | 595.7 ms | 10.72× | 124.3 MiB |
| Lua | 617.1 ms | 10.3 ms | 605.9 ms | 626.7 ms | 11.26× | 82.3 MiB |

![CSV Parsing](assets/parse.png)

![CSV Parsing memory](assets/parse_mem.png)

### JSON Encode/Decode (`json_codec`)

Decode a 256-record JSON document (strings, arrays, maps, nullables and nested structs) and re-encode it 1,000 times; print the field checksum plus encoded byte lengths.

Expected output: `56833000`

| Language | Mean | Std dev | Min | Max | Relative | Peak mem |
| --- | --- | --- | --- | --- | --- | --- |
| Zig (native) | 300.4 ms | 4.8 ms | 292.5 ms | 306.7 ms | 1.00× | 1.0 MiB |
| **Dusky** | **306.3 ms** | **3.2 ms** | **301.9 ms** | **310.8 ms** | **1.02×** | **6.3 MiB** |
| Node.js | 431.1 ms | 9.9 ms | 422.2 ms | 444.6 ms | 1.44× | 64.4 MiB |
| Ruby | 432.7 ms | 5.2 ms | 427.4 ms | 439.5 ms | 1.44× | 15.3 MiB |
| Python 3 | 779.3 ms | 10.4 ms | 770.3 ms | 796.8 ms | 2.59× | 11.5 MiB |

![JSON Encode/Decode](assets/json_codec.png)

![JSON Encode/Decode memory](assets/json_codec_mem.png)

## Time summary

Slowdown of each language relative to the **Zig (native)** baseline in each benchmark (log scale).

![Time summary](assets/summary.png)

## Memory summary

Peak resident memory per benchmark (log scale).

![Memory summary](assets/summary_mem.png)
