# Numbers and algorithms

In this chapter you meet the libraries of computation: [std/math] for one number, [std/num] for arrays, matrices and
statistics, [std/lapack] for the large matrices, [std/algo] for the classic algorithms, and three structures beside lists
and dictionaries: sets, queues and heaps. Each function is in the reference, with its examples; this chapter shows what
each library is for, and what it costs.

## One number: std/math

[std/math] holds the operators as functions, [math.Add], [math.Sub], [math.Mul], [math.Div] and [math.Mod], and
[math.Inc] and [math.Dec]; the rounding, [math.Round], [math.Floor] and [math.Ceil]; [math.Abs] and [math.Sign]; the
roots, powers and logarithms, [math.Sqrt], [math.Exp] and [math.Log]; the trigonometry in radians, [math.Sin],
[math.Cos], [math.Tan], [math.Asin], [math.Acos], [math.Atan], and [math.Atan2] for the angle of a point; the constants
[math.Pi], [math.Nan] and [math.Inf], `1.0 / 0.0`; and the tests [math.IsZero], [math.IsPos], [math.IsNeg],
[math.IsEven] and [math.IsOdd]. Each function of one number also works on an array, element by element. The sections
after the bits add the other logarithms and roots, the hyperbolic functions, the angles in degrees, a sensor's log
cleaned with them, the edges of floats and the physical constants of [std/constants].

```cesia
use std/math
math.Ceil(2.1) -->
math.Sign(-3) -->
math.Atan2(1.0, 1.0) * 4 -->
math.Log(math.Exp(2.0)) -->
math.Sqrt([4, 9]) -->
math.IsEven(10) -->
```

[math.Div] rounds down, toward minus infinity, and [math.Mod] has the sign of the divisor, so `math.Mod(-7, 3)` is `2`
and `math.Div(-7, 3) * 3 + math.Mod(-7, 3)` is `-7` again. This is the *floored division*, not the *truncated* one,
which rounds toward zero and would leave `-1`.

```cesia
math.Div(-7, 3) -->
math.Mod(-7, 3) -->
```

### Bits

[math.BitAnd], [math.BitOr], [math.BitXor] and [math.BitNot] work on the bits of integers, and [math.BitShift] moves them
left for a positive count, right for a negative one. A right shift keeps the sign; a left shift works
on the 63 bits of an integer, and the bits shifted past them are lost:

```cesia
math.BitAnd(12, 10) -->
math.BitOr(12, 10) -->
math.BitXor(12, 10) -->
math.BitShift(1, 4) -->
math.BitShift(16, -2) -->
math.BitShift(-8, -1) -->
```

### Logarithms, roots and the hyperbolic functions

Beside [math.Log] and [math.Exp], [math.Log10] and [math.Log2] are the logarithms in base 10 and 2; [math.Log1p] is
`log(1 + x)` and [math.Expm1] is `exp(x) - 1`, which keep their digits for a small `x`, where `1 + x` has already lost
them. [math.Cbrt] is the cube root of any number, negative too, and [math.Hypot] is `sqrt(x^2 + y^2)`, the length of the
long side of a right triangle, without the overflow of the squares. [math.Sinh], [math.Cosh] and [math.Tanh] are the
hyperbolic functions, and [math.Asinh], [math.Acosh] and [math.Atanh] their inverses. Each works on a number and on an
array, element by element.

```cesia
math.Log10(1000) -->
math.Log2(1024) -->
math.Log1p(1e-12) -->
math.Log(1 + 1e-12) -->
math.Expm1(1e-12) -->
math.Cbrt([27, -8, 1000]) -->
math.Hypot(3, 4) -->
math.Hypot(1e200, 1e200) -->
math.Tanh(0.5) -->
math.Atanh(0.6) -->
```

`math.Log(1 + 1e-12)` is wrong from its fifth digit: `1 + 1e-12` is rounded to the float nearest to it before the
logarithm sees it. [math.Cbrt] is correctly rounded, the float nearest to the real root, so that `math.Cbrt(27)` is
`3.0`.

### Angles in degrees

[math.Radians] turns degrees into radians, and [math.Degrees] radians into degrees. [math.SinDegrees],
[math.CosDegrees] and [math.TanDegrees] take degrees themselves, and reduce the angle exactly first, so that the sine of
180 degrees is `0.0` and the sine of 30 degrees is `0.5`, where the sine of the radians, rounded, is off by a little:

```cesia
math.SinDegrees([30, 90, 180]) -->
math.Sin(math.Radians([30, 90, 180])) -->
math.CosDegrees(90) -->
math.TanDegrees(45) -->
math.Degrees(math.Atan(1.0)) -->
```

The arc functions in degrees are [math.Degrees] of the arc functions: the arc sine of `x` in degrees is
`math.Degrees(math.Asin(x))`.

### A sensor log, cleaned

A weather station writes a line every ten minutes: the temperature in °C, the humidity in %, where the wind comes from
in degrees and its speed in m/s, and the rain in mm. Eight lines of it, as a sensor gives them: one temperature is
missing, the line lost, and one is NaN, `0.0 / 0.0`, a division by a zero count in the station's own firmware; two
humidities are out of 0..100, and the wind turns around north.

```cesia
use std/list
use std/num
use std/value
temp = [12.4, 12.9, missing, 13.8, 0.0 / 0.0, 14.6, 15.1, 15.3]
humidity = [81.0, 79.5, 78.2, 104.3, 76.0, -2.0, 74.1, 73.0]
direction = [350.0, 10.0, 20.0, 355.0, 5.0, 15.0, 0.0, 345.0]
speed = [3.1, 2.8, 4.0, 3.5, 2.2, 3.9, 4.4, 3.0]
rain = [0.0, 0.0, 0.2, 1.5, 12.0, 0.4, 0.0, 30.0]
```

**1. Find the holes.** [math.IsNan] finds the NaN, and `value.IsMissing` the missing value: they are not the same thing,
a number that went wrong and no number at all, but both are holes. [math.IsFinite] keeps the numbers that are neither,
and an infinity of a broken sensor would go with them:

```cesia
holes = [value.IsMissing(x) or math.IsNan(x) for x in temp]
holes -->
list.Sum(holes) -->
good = [x for x in temp if math.IsFinite(x)]
list.Mean(good) -->
```

**2. Fill them.** [num.ReplaceNan] puts a value in place of each NaN and each missing value: here the mean of the good
temperatures, and no rain for a reading the gauge lost, `num.ReplaceNan(0.0, rain)`.

```cesia
filled = num.ReplaceNan(list.Mean(good), temp)
filled -->
```

**3. Clip what can't be.** A humidity is from 0 to 100 %: [math.Clamp] keeps each reading in that range, and a bound
it passes is the bound itself.

```cesia
math.Clamp(0, 100, humidity) -->
```

**4. Average the wind.** The mean of the directions is 137.5 degrees, south-east, for a wind that blows from the north
all along: 350 and 10 are 20 degrees apart, not 340. The mean wind is the mean of its vectors, east and north, with
[math.SinDegrees] and [math.CosDegrees]; a wind from a direction blows toward the other side, hence the minus signs.
[math.Atan2] gives the direction of the mean vector back, and [math.Hypot] its speed:

```cesia
list.Mean(direction) -->
east = -speed * math.SinDegrees(direction)
north = -speed * math.CosDegrees(direction)
math.Degrees(math.Atan2(-list.Mean(east), -list.Mean(north))) -->
math.Hypot(list.Mean(east), list.Mean(north)) -->
```

The mean wind comes from 3.1 degrees, a little east of north, at 3.3 m/s: a little less than the mean of the speeds,
as the wind didn't blow from one direction all along.

**5. Put the rain on a log scale.** Rain is 0 most of the time and 30 mm in a storm: on a plot, the storm hides the
rest. A logarithm spreads them, but `math.Log10(0)` is `-math.Inf`; [math.Log1p], `log(1 + x)`, is 0 at 0, close to `x`
for a small rain, and grows as the logarithm for a large one:

```cesia
math.Log10(rain) -->
math.Log1p(rain) -->
```

```cesia allow=read,write
use std/plot
times = list.Range(0, 70, step = 10)
rainPlot = plot.Of([plot.Line(times, math.Log1p(rain), label = "log1p(rain)"), plot.Points(times, math.Log1p(rain))],
  title = "Rain on a log scale: math.Log1p keeps the dry readings at 0", x = "minutes", y = "log(1 + mm)", size = [640, 340])
plot.Save(rainPlot, "numbers-rain.svg") -->
```

**6. A switch.** The heating of the station's box turns on below 14 °C: [math.Step] is 0 below 0 and 1 above,
Heaviside's step, and `zero` its value at 0 itself, 0.5 when not given.

```cesia
math.Step(14 - filled, zero = 0) -->
```

### The edges of floats

A float has 53 bits: [math.Epsilon] is the gap from a number to the next float above it, so `math.Epsilon(1.0)` is the
machine epsilon, and [math.NextAfter] is that next float. [math.MaxFloat] is the largest float, [math.MinFloat] the
smallest normal one, [math.MaxInt] and [math.MinInt] the bounds of Cesia's integers of 63 bits, and [math.E] the base of
the natural logarithm. [math.IsInf] finds the infinities that an overflow leaves, and [math.LogSumExp] is
`log(sum(exp(xs)))` without that overflow, the softmax's denominator of machine learning:

```cesia
math.Epsilon(1.0) -->
math.Epsilon(1e9) -->
math.NextAfter(1.0, 2.0) -->
math.MaxFloat -->
math.MinFloat -->
math.E -->
math.IsInf(math.Exp([700.0, 710.0])) -->
math.LogSumExp([1000.0, 1001.0, 1002.0]) -->
```

### Physical constants: std/constants

[std/constants] holds the 355 constants of CODATA 2022, the values that NIST publishes, by their names in its table:
[constants.Value] gives the value, [constants.Unit] the unit, [constants.Uncertainty] the standard uncertainty, 0 for
the exact ones, and [constants.Find] the names that hold a word. The energy of a photon of green light, 532 nm, is
`h c / lambda`:

```cesia
use std/constants
constants.Find("Planck") -->
planck = constants.Value("Planck constant")
light = constants.Value("speed of light in vacuum")
planck * light / 532e-9 -->
planck * light / 532e-9 / constants.Value("elementary charge") -->
constants.Unit("Newtonian constant of gravitation") -->
constants.Uncertainty("Newtonian constant of gravitation") -->
```

### What they promise

Each function was run on 100,000 inputs, its edges among them, and compared on 20,000 of them with the exact value,
computed with 300 bits: the count of results that are not the float nearest to the exact value, and the largest error,
in units of the last place (ulps).

| Function | Results not the nearest float, largest error |
|---|---|
| [math.Cbrt], [math.Sinh], [math.Cosh], [math.Tanh], [math.Asinh], [math.Acosh], [math.Atanh] | 0 |
| [math.Log2] | 34, 1 ulp |
| [math.Log1p] | 41, 1 ulp |
| [math.Expm1] | 541, 1 ulp |
| [math.Log10] | 2,868, 2 ulps |
| [math.Hypot] | 16, 1 ulp |
| [math.SinDegrees] | 3,128, 1 ulp |
| [math.CosDegrees] | 2,851, 1 ulp |
| [math.TanDegrees] | 6,816, 2 ulps |

Cesia calls the C library, glibc 2.44 here, for all but [math.Cbrt], its own. The C library's cube root is up to 3 ulps
away; Cesia's takes the float nearest to the real root from a polynomial, its cube made exact, and decides the rare
cases near the middle of two floats by the exact sign of a sum (Shewchuk's expansions), so that it is never wrong, and
as fast. The functions in degrees reduce the angle exactly: they are exact at the multiples of 90 and 180, where the
sine of 180 degrees from its rounded radians would be 1.2e-16 in place of 0, an error of an infinity of ulps; elsewhere
they err by 1 ulp at most, where the radians are rounded once. [math.Log10] is the weak one of the C library, 2 ulps
near 1.


### The same bits on every system

A float that Cesia computes has the same bits on Linux, macOS, Windows and in WebAssembly, on x86-64 and on arm64, when
it comes from these alone:

| Exact on every system | Why |
|---|---|
| `+`, `-`, `*`, `/` and [math.Sqrt] | IEEE 754 rounds each one correctly, on every processor |
| [math.Cbrt], [math.Radians], [math.Degrees], [math.Round], [math.Floor], [math.Ceil], [math.Abs], [math.Clamp], [math.Step], [math.Epsilon], [math.NextAfter] | Cesia's own, made of those operations |
| [math.SinDegrees], [math.CosDegrees] and [math.TanDegrees] at the multiples of 30 and 45 | Cesia's own exact reduction |
| [math.Pi] and [math.E] | written in full |
| the text of a float, as `io.Print` writes it | Cesia's own, the shortest digits that read back (Ryu) |

The others are those of the system's C library, and in WebAssembly those of the JavaScript engine, its `Math.exp` and
the others: [math.Exp], [math.Log], [math.Log10], [math.Log2], [math.Log1p], [math.Expm1],
[math.Sin], [math.Cos], [math.Tan], [math.Asin], [math.Acos], [math.Atan], [math.Atan2], [math.Sinh], [math.Cosh],
[math.Tanh], [math.Asinh], [math.Acosh], [math.Atanh], [math.Hypot], [math.LogSumExp], `x ^ y` of a float, the degrees
away from their exact points, and what computes with them: [std/special], the laws of [std/stats], [std/quad] and
[std/optimize] on such a function, and the draws of [num.Normal]. IEEE 754-2019, in its clause 9.2, recommends these
functions correctly rounded, the float nearest to the exact value, but no C library promises it for all of them: glibc's
manual, in its section 19.7, says that it doesn't aim for it, only for "a few ulp", and that its tests flag an error
above 9 ulps (the analysis it points to, "Accuracy of Mathematical Functions in Single, Double, Double Extended, and
Quadruple Precision" by Gladman, Innocente, Mather and Zimmermann, measures each). So the last bits differ from one
system to another: [math.Sinh] of 710 is 1.1169973830808555e308, the nearest float, with glibc 2.44, and
1.1169973830808557e308 with glibc 2.35, Ubuntu 22.04's; `math.Degrees(math.Asin(0.5))` is 30.000000000000004 with glibc
and 29.999999999999996 on macOS. They agree where the exact value is a float (`math.Log10(1000)`, `math.Hypot(3, 4)`),
at the special points of C's Annex F (`math.Sinh(-0.0)` is -0.0, `math.Tanh(math.Inf)` is 1), where the result
overflows, and where a tiny x comes back as it is.

The examples of the reference and Cesia's tests compare the others with [math.Near]: within 1e-15 of the value for a
call of the C library, 4.5 ulps or more; within 1e-13 for [std/special], [std/stats], [std/quad] and [std/optimize],
whose methods make many calls; a count of calls, or of pieces of an integral, within what one ulp more or less moves it.
They hold with glibc 2.44 as it is, and with each of its results moved one ulp up, then one ulp down.

The processor itself would add a difference. On arm64, OCaml 5.5 compiles a float product written inside an add or a sub
into one fused instruction, fmadd, fmsub or fnmsub, which rounds once where x86-64 and WebAssembly round twice
(asmcomp/arm64/selection.ml, lines 184 to 196 of its sources): `x * x - 2.0`, in the interpreter's instructions that do
two operations at once, gave other last bits on a Mac. Cesia's own code binds each product by a `let` before its add,
which keeps them apart: without flambda, the `let` of a name is Strict (lambda/matching.ml, line 4246), which Simplif
keeps (lambda/simplif.ml, line 578); Closure keeps it for what is no constant (middle_end/closure/closure.ml, lines 1020
to 1033), Cmm too (asmcomp/cmmgen.ml, lines 1273 and 1289); and the selection of instructions computes it into a
register first (asmcomp/selectgen.ml, lines 615 to 618), so that the add sees a variable. tests/fusion_test.ml reads
each OCaml file of src/ and fails on a product written inside an add or a sub; it fails too with an OCaml that has
flambda on arm64, whose Un_anf puts a `let` used once back in its use (middle_end/flambda/un_anf.ml, lines 696 to 707).
The C of Cesia, MIR's included, and the SQLite of the releases are built with `-ffp-contract=off`, for the same reason:
GCC fuses by default on arm64, and Clang within an expression. On x86-64, both give the same instructions as before, or
fewer, in another order at most.

## Arrays and statistics: std/num

[std/num] is numerical computing on arrays: an array is a list or a matrix of floats, and the operators of the language
already work on it element by element. It adds the rest.

| To | Use |
|---|---|
| make arrays | [num.Linspace] evenly spaced floats, [num.Eye] the identity matrix, [num.Diag] a diagonal matrix |
| draw random arrays | [num.Uniform] from 0 to 1, [num.Normal] from the normal distribution of mean 0 and deviation 1, both from [std/random]'s generator |
| describe | [num.Median], [num.Percentile], [num.Variance], [num.Std], [num.Covariance], [num.Correlation], [num.Histogram] |
| run along | [num.Cumsum] the running sum, [num.Diff] the differences, [num.Trapezoid] the area under points |
| fit | [num.Polyfit] a polynomial through points, [num.Polyval] its value, [num.Interpolate] between points, [num.LeastSquares] the best `x` of `a * x = b` |
| linear algebra | [num.Dot], [num.Norm], [num.Det], [num.Solve], [num.Inverse], [num.Qr], [num.Eigen] |
| signals | [num.Fft] and [num.Ifft], the Fourier transform and its inverse |

```cesia
use std/num
num.Linspace(0.0, 1.0, 5) -->
num.Percentile(90, 1..10) -->
num.Correlation([1.0, 2.0, 3.0], [2.0, 4.0, 6.5]) -->
num.Cumsum([1, 2, 3]) -->
num.Trapezoid([0.0, 1.0, 2.0], [0.0, 1.0, 4.0]) -->
num.Solve([2.0, 1.0; 1.0, 3.0], [3.0; 5.0]) -->
num.Det([1.0, 2.0; 3.0, 4.0]) -->
```

[num.Trapezoid] joins the points by straight lines and adds the areas of the trapezoids under them:

```cesia allow=read,write
use std/plot
tx = [0.0, 1.0, 2.0]
ty = [0.0, 1.0, 4.0]
area = plot.Of([plot.Area(tx, 0.0 * tx, ty, label = "area $(num.Trapezoid(tx, ty))"), plot.Line(tx, ty), plot.Points(tx, ty)],
  title = "num.Trapezoid: the area under lines through the points", x = "x", y = "y", size = [640, 340])
plot.Save(area, "numbers-trapezoid.svg") -->
```

### How it computes

- [num.Solve], [num.Det] and [num.Inverse] use *Gaussian elimination with partial pivoting*: at each column, the row of
  the largest value goes first, which keeps the rounding errors small. A matrix whose pivot falls below $10^{-14}$ is
  *singular*, it has no inverse, and gives an `Err` of kind `"math"`.
- [num.Eigen] takes a symmetric matrix and turns it diagonal by *Jacobi rotations*, each of which zeroes one value off
  the diagonal; the diagonal left holds the *eigenvalues*, the numbers $\lambda$ for which $a v = \lambda v$ has a solution $v$,
  its *eigenvector*.
- [num.LeastSquares] solves the *normal equations*, $a^T a x = a^T b$. This is fast, but it squares the *condition number*
  of $a$, how much an error in the data grows in the answer, so a nearly singular $a$ loses digits: [num.Qr] gives the
  factors for a steadier method.
- [num.Fft] is the radix-2 *fast Fourier transform* of Cooley and Tukey, $O(n \log n)$, when the length is a power of two,
  and the plain sum, $O(n^2)$, otherwise.

### Large matrices: BLAS and LAPACK

*BLAS* is the standard interface of the basic operations of linear algebra, as the matrix product, and *LAPACK* the one
of solving, factoring and eigenvalues, written on BLAS; OpenBLAS and Apple's Accelerate are fast versions of both, tuned
for each processor. A release of Cesia brings OpenBLAS on Linux and Windows, and uses Accelerate on macOS. [num.Backend]
and [lapack.Name] tell the one in use, or `missing`. [matrix.Matmul], [num.Solve], [num.Det], [num.Qr] and [num.Eigen]
call it for a large matrix, from order 32, or from $32 \times 32 \times 32$ multiplications for a product, and use Cesia's own code
below that, which gives the same bits on every machine, or without a library; [std/lapack] calls
it directly, and gives `missing` where it can't: [lapack.Solve], [lapack.Det], [lapack.Qr] and [lapack.Eigen].
`CESIA_BLAS=none` runs Cesia's code alone, to compare.

## Algorithms: std/algo

[std/algo] holds the classic algorithms, written in Cesia, functions first and the collection last.

| To | Use |
|---|---|
| search a sorted array | [algo.BinarySearch] the position of a value, [algo.LowerBound] the first position not below it, in $O(\log n)$ |
| cut and combine | [algo.Chunk] pieces of `n`, [algo.Windows] sliding runs of `n`, [algo.Partition] by a test, [algo.Combinations], [algo.Permutations] |
| integers | [algo.Gcd] and [algo.Lcm], [algo.IsPrime] by trial division, [algo.Primes] by the sieve of Eratosthenes |
| texts | [algo.Levenshtein], the *edit distance*: the fewest insertions, deletions and replacements of a character from one text to another |
| graphs | [algo.Bfs] breadth first and [algo.Dfs] depth first, [algo.Dijkstra] the shortest distances, [algo.TopologicalSort] an order where each node comes after those it needs |

```cesia
use std/algo
algo.BinarySearch(7, [1, 3, 7, 9]) -->
algo.Chunk(2, [1, 2, 3, 4, 5]) -->
algo.Windows(2, [1, 2, 3]) -->
algo.Gcd(84, 36) -->
algo.Primes(20) -->
algo.Levenshtein("kitten", "sitting") -->
```

A *graph* here is a function that gives the neighbors of a node, so no structure must be built first:

```cesia
roads = {a: [{Node: "b", Weight: 4}, {Node: "c", Weight: 1}], c: [{Node: "b", Weight: 2}], b: []}
algo.Dijkstra(n -> roads[n], "a") -->
algo.Bfs(n -> [e.Node for e in roads[n]], "a") -->
needs = {app: ["lib", "log"], lib: ["log"], log: []}
algo.TopologicalSort(n -> needs[n], ["app", "lib", "log"]) -->
```

[algo.Dijkstra] keeps the nodes to visit in a [std/heap], by their distance so far, so it takes $O(E \log E)$ for $E$
edges; its weights must not be negative. [algo.TopologicalSort] walks the graph depth first and gives an `Err` of kind `"cycle"`
when a node needs itself through others.

## Sets, queues and heaps

Three persistent structures, like lists and dictionaries: a change gives a new value, and the old one stays.

- A *set*, [std/set], holds numbers and texts, each once, in order: [set.Of], [set.Empty], [set.Add], [set.Remove],
  [set.Has], [set.Items], [set.Union], [set.Intersection], [set.Difference] and [set.IsSubset]. It is a dictionary whose
  keys are its elements, so a test or a change costs as a dictionary's does, $O(\log_{32} n)$; [set.Items] sorts them, in
  $O(n \log n)$.
- A *queue*, [std/queue], is open at both ends, a *deque*: [queue.Push] at the back and [queue.PushFront] at the front,
  [queue.Pop] and [queue.PopBack] take away, [queue.First] and [queue.Last] read the ends, [queue.Items] gives them all,
  [queue.Of] and [queue.Empty] make one, [queue.IsEmpty] asks; [queue.Queue] is its struct. It is a dictionary from positions to elements, so each
  operation is $O(\log_{32} n)$, as for a dictionary.
- A *heap*, [std/heap], gives back the smallest key first, a *priority queue*: [heap.Insert] adds a value under a key,
  [heap.Peek] reads the smallest, [heap.Pop] takes it away, [heap.Merge] joins two heaps, [heap.Items] gives them all in
  order, [heap.Empty] and [heap.IsEmpty]. It is a *leftist heap*, from Okasaki's book: its shorter branch is always on
  the right, so an insert, a pop or a merge is $O(\log n)$.

```cesia
use std/set
use std/queue
use std/heap
set.Items(set.Union(set.Of([3, 1]), set.Of([2, 3]))) -->
set.IsSubset(set.Of([1]), set.Of([1, 2])) -->
q = queue.Of([1, 2]) then queue.Push(3) then queue.PushFront(0)
queue.Items(q) -->
queue.First(queue.Pop(q)) -->
h = heap.Empty() then heap.Insert(5, "low") then heap.Insert(1, "urgent")
heap.Peek(h) -->
heap.Items(heap.Pop(h)) -->
```

## Further reading

- E. Anderson and others, *LAPACK Users' Guide*, 1999; Cooley and Tukey, *An Algorithm for the Machine Calculation of
  Complex Fourier Series*, 1965; Charles R. Harris and others, *Array programming with NumPy*, 2020.
- E. W. Dijkstra, *A note on two problems in connexion with graphs*, 1959; V. I. Levenshtein, *Binary codes capable of
  correcting deletions, insertions, and reversals*, 1966.
- Chris Okasaki, *Purely Functional Data Structures*, 1998: the leftist heap and persistent structures.
- Jonathan Richard Shewchuk, *Adaptive Precision Floating-Point Arithmetic and Fast Robust Geometric Predicates*, 1997:
  the exact sign of [math.Cbrt]'s rare cases; Pierre Blanchard, Desmond J. Higham and Nicholas J. Higham, *Accurately
  computing the log-sum-exp and softmax functions*, 2021: [math.LogSumExp]; Charles F. F. Karney, *Algorithms for
  geodesics*, 2013: the reduction of [math.SinDegrees]; CODATA 2022, the constants of [std/constants].

Each with its link in [References](references.md#data-and-numbers).

## Next

You can compute with numbers and structures. The next chapter, [Graphs](graphs.md), draws what you compute.
