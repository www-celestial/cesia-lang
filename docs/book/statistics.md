# Statistics

In this chapter you work with the laws of probability, with [std/stats]: the normal, Student's t, the chi-squared,
Fisher's F, the uniform, the exponential, the gamma, the beta, the binomial and the Poisson laws, each a value with
its density, its cumulative distribution, its quantiles and its random draws; a line fitted through points by least
squares; the usual tests, of means, ranks, laws, counts and correlation; and the mean of random draws with its
interval, a Monte Carlo estimate. Under them are the special functions of [std/special]: the gamma and beta functions,
the error function, and the incomplete gamma and beta ratios. Each comes from a published method, named here with what
it promises, and the tests check how close it comes to values computed to 70 digits.

## Laws of probability

A law is a value. `stats.Normal(100, 15)` is the normal law of mean 100 and standard deviation 15, and its methods
answer the questions of a course or a paper: the chance of a value below 130, of one above, the value below which 95 %
of them fall, the density at three points.

```cesia
use std/stats
d = stats.Normal(100, 15)
d.Cdf(130) -->
d.Cdf(130, upper = true) -->
d.Quantile(0.95) -->
d.Pdf([85, 100, 115]) -->
```

```cesia allow=read,write
use std/plot
use std/num
lawX = num.Linspace(40.0, 160.0, 241)
below = num.Linspace(40.0, 130.0, 181)
law = plot.Of([plot.Area(below, 0.0 * below, d.Pdf(below), label = "X ≤ 130"), plot.Line(lawX, d.Pdf(lawX)),
  plot.Rule(x = d.Quantile(0.95), label = "Quantile(0.95)", dash = "dashed")],
  title = "Normal(100, 15): density, P(X ≤ 130) shaded, 95 % quantile", x = "x", y = "density", size = [640, 360])
plot.Save(law, "statistics-normal.svg") -->
```

Every law has the same four methods:

| Method | What it gives |
|---|---|
| `d.Pdf(x)` | the density at `x`, or for a law of counts the probability of `x` |
| `d.Cdf(x)` | $P(X \le x)$ |
| `d.Cdf(x, upper = true)` | $P(X > x)$, computed directly |
| `d.Quantile(p)` | the `x` where $P(X \le x) = p$ |
| `d.Quantile(p, upper = true)` | the `x` where $P(X > x) = p$ |
| `d.Sample()`, `d.Sample(n)` | one draw, or an array of `n` |

`x` and `p` are a number or an array of any shape, and the answer has that shape. The laws, and their fields:

| Law | Its fields |
|---|---|
| `stats.Normal(Mean, Sd)` | `Sd > 0` |
| `stats.StudentT(Df)` | `Df > 0`, infinite for the normal law |
| `stats.ChiSquared(Df)` | `Df > 0` |
| `stats.FisherF(Df1, Df2)` | both `> 0` |
| `stats.Uniform(Low, High)` | `Low < High` |
| `stats.Exponential(Rate)` | `Rate > 0` |
| `stats.Gamma(Shape, Rate)` | both `> 0` |
| `stats.Beta(A, B)` | both `> 0` |
| `stats.Binomial(N, P)` | `N` a whole number of 0 or more, `P` in `[0, 1]` |
| `stats.Poisson(Lambda)` | `Lambda >= 0` |

The exponential and gamma laws take the rate, the number of events per unit of time, not the scale, the mean time
between them: `stats.Exponential(2)` has a mean of 0.5.

A law is a struct, so `d.Mean` reads a field and a law passes to a function as any value. It is made without a check;
its first method call checks its fields, and a field outside its domain is a bug of the caller, a panic that names the
law, the field and the value:

```cesia fails
stats.Normal(0, -1).Cdf(0)
```

### Both tails

A tail is the probability beyond a point. `upper = true` computes the upper tail directly. `1 - d.Cdf(x)` would do it
in principle, but when the Cdf is near 1 the subtraction keeps none of the digits of the answer:

```cesia
1.0 - stats.Normal(0, 1).Cdf(9) -->
stats.Normal(0, 1).Cdf(9, upper = true) -->
```

A p-value of $10^{-40}$, the probability of a result at least as far when only chance is at work, keeps its digits
that way, and so does a quantile at `upper = true` for a small `p`.

### Quantiles

A quantile is the inverse of the Cdf: `d.Quantile(0.975)` is the `x` below which 97.5 % of the law falls. The two
critical values of a course, the Student quantile of a 95 % interval with 9 degrees of freedom and the chi-squared
quantile of a test at 5 % with 4:

```cesia
stats.StudentT(9).Quantile(0.975) -->
stats.ChiSquared(4).Quantile(0.05, upper = true) -->
```

For a law of counts, the binomial and the Poisson, the quantile is the smallest whole `k` with $P(X \le k) \ge p$, or
$P(X > k) \le p$ with `upper`: `p` first moves by $64 \epsilon$ toward the answer, so that the rounding of
a Cdf that equals `p` exactly doesn't push the answer one too far.

```cesia
b = stats.Binomial(20, 0.3)
b.Cdf(5) -->
b.Quantile(0.5) -->
stats.Poisson(4).Pdf([0, 1, 2]) -->
```

Outside the support, where the law has no mass, `Pdf` is 0 and `Cdf` 0 or 1; the `Pdf` of a law of counts is 0 at a
number that isn't whole. A `p` outside `[0, 1]` gives NaN, as `math.Log(-1.0)` does, and a NaN given is a NaN
returned.

### What each method promises

- **Cdf.** The normal law's comes from Cody's approximations of `erf` and `erfc`, as `special.Erf`, with
  $e^{-z^2/2}$ taken from $z$ itself: dividing $z$ by $\sqrt 2$ first, as `erfc(-z / sqrt 2) / 2` does, would cost
  $z^2 \epsilon$ in the far tails. The others are the incomplete ratios of std/special: $P(T > |t|) = I_x(\nu/2, 1/2)/2$,
  $x = \nu / (\nu + t^2)$, for Student's t; $P(\nu / 2, x / 2)$ for the chi-squared; $I_u(d_1/2, d_2/2)$,
  $u = d_1 x / (d_1 x + d_2)$, for the F; $1 - I_p(k + 1, n - k)$ for the binomial; $Q(k + 1, \lambda)$ for the Poisson.
  Of $x$ and $1 - x$, the one given to the ratio is the one that keeps its digits, computed directly from the arguments,
  never as 1 minus the other.
- **Quantile.** The normal law's is Wichura's PPND16, as `special.ErfInv`. The gamma and the chi-squared, the beta and
  the F, and Student's t through the beta law of its tail, $t^2 = \nu (1 - x) / x$, are solved: a Newton step on the
  tail, in logarithms while the tail is far from its target and with Halley's correction near it, inside a bracket
  that every step narrows, with a bisection when a step leaves it, at most 100 steps; the variable solved for is the
  one on the small side, $x$ or $1 - x$, so that the answer keeps its digits in both tails. The start is the
  Wilson–Hilferty approximation for the gamma, a normal guess for the beta, and the first term of each tail's series
  where it is small. For $\nu = 1$ and $\nu = 2$, Student's quantile has its closed forms. Where the answer underflows
  the first term of the series is the answer.
- **Pdf.** The densities whose parameters are large, a binomial of $10^6$ trials, a gamma of shape 1,000, are computed
  through $\lambda = x / a$ and Stirling's series, $\sqrt{a / 2\pi}\, e^{a(\log\lambda - \lambda + 1)} / \Gamma^{\text{*}}(a)$,
  so that two large logarithms never cancel: the factors of the incomplete ratios of std/special.

### Random draws

`d.Sample()` draws one number of a law, `d.Sample(n)` an array of `n`, from the one generator of [std/random], so that
`cesia run --seed N` gives the same numbers again, and each test of `cesia test` its own. In a file of
[cells](cells.md), the generator starts again before each cell, from the seed of the session and the cell's title, as
`cesia test` does for each test: a cell run again draws the same numbers, whatever ran before it, and editing one cell
changes no other's.

```cesia
use std/value
xs = stats.Normal(0, 1).Sample(1000)
value.Size(xs) -->
stats.Poisson(4).Sample(5) then value.Len() -->
```

| Law | How a draw is made |
|---|---|
| Normal | Box and Muller (1958), the cosine of two uniforms: `stats.Normal(0, 1).Sample(n)` is `num.Normal(n)` |
| Uniform | `Low + (High - Low) u`, `u` from `random.Float`, of 53 bits |
| Exponential | inversion, $-\log(1 - u) / \text{Rate}$, so that $1 - u$ is in $(0, 1]$ |
| Gamma | the squeeze of Marsaglia and Tsang (2000) from a normal and a uniform; for a shape below 1, $G(a + 1) U^{1/a}$, from the same paper |
| ChiSquared | twice a gamma draw of shape `Df / 2` |
| Beta | $G_a / (G_a + G_b)$, two gamma draws |
| StudentT | $Z / \sqrt{X / \nu}$, a normal draw then a chi-squared one |
| FisherF | $(X_1 / d_1) / (X_2 / d_2)$, two chi-squared draws |
| Binomial, Poisson | inversion: the smallest `k` whose cumulative probability passes `u`, in a table of the law from 40 standard deviations below the mean to 40 above, which holds all of it but less than $10^{-300}$; one draw, or a law whose table would pass 65,536 counts, by `Quantile(u)`, the same inversion without the table |

Each method is exact in law, given exact uniforms. The algorithms are frozen with the seeds: a seed gives the same
numbers on every version, so a better method later would come under a new name, never as a change. The first ten
draws of each law for the seed 42 are pinned by Cesia's tests, and 2,000 draws of each pass a
Kolmogorov–Smirnov or a chi-squared test against the law's own Cdf.

## The linear model

[stats.Lm] fits a line, or a plane, through points by least squares. The column to explain comes first, then the
columns that explain it, then the frame:

```cesia
use std/frame
use std/result
cars = frame.Of({"mpg": [21.0, 22.8, 21.4, 18.7, 18.1, 14.3, 24.4, 22.8, 19.2, 17.8],
                 "wt": [2.62, 2.32, 3.215, 3.44, 3.46, 3.57, 3.19, 3.15, 3.44, 3.44],
                 "hp": [110, 93, 110, 175, 105, 245, 62, 95, 123, 123]})
fit = stats.Lm("mpg", ["wt", "hp"], cars)!
fit.Coefficients -->
fit.Sigma -->
fit.RSquared -->
fit.F.PValue -->
```

Each car at its fitted `mpg` and its own: the nearer the dashed line, the better the fit.

```cesia allow=read,write
seen = plot.Of([plot.Points(fit.Fitted, frame.Column("mpg", cars)),
  plot.Line([14, 25], [14, 25], dash = "dashed", label = "observed = fitted")],
  title = "Ten cars: mpg observed against mpg fitted on wt and hp", x = "fitted mpg", y = "observed mpg", size = [640, 360])
plot.Save(seen, "statistics-fit.svg") -->
```

`fit.Coefficients` is a frame: a row for each term, its estimate, its standard error, its t value and the p-value of
that t. The other fields and methods of the `Model`:

| Cesia | What it gives |
|---|---|
| `stats.Lm("y", ["x"], df, intercept = false)` | a model without the column of ones, through 0 |
| `fit.Sigma`, `fit.Df` | the standard deviation of the residuals, and its degrees of freedom |
| `fit.RSquared`, `fit.AdjustedRSquared` | the share of the variance of `y` that the model explains, and the same adjusted for the number of terms |
| `fit.F`, a `stats.Test` | the F-test of the model as a whole |
| `fit.Confint(level = 0.95)` | the intervals of the estimates, a frame of `term`, `low` and `high` |
| `fit.Predict(new)` | the fitted values for the rows of a frame of the same columns |
| `fit.Band(new, kind = "prediction")` | `{Low, High}` for those rows: where a new observation falls, or with `"confidence"`, the default, where the line itself lies |
| `fit.Fitted`, `fit.Residuals`, `fit.Rows`, `fit.Rank` | the fitted values and the residuals of each row, the number of rows, the number of estimates |

A number column is used as it is. A text column becomes one indicator column for each of its levels but the first in
sorted order, named `name[level]`: each estimate is then the difference from the first level.

```cesia
cars = frame.SetColumn("cyl", ["6", "4", "6", "8", "6", "8", "4", "4", "6", "6"], cars)
frame.Column("term", stats.Lm("mpg", ["wt", "cyl"], cars)!.Coefficients) -->
```

A product or a power is a column you make first, `frame.SetColumn("wt2", frame.Column("wt", cars) ^ 2, cars)`: one way
to make a column, not two. A column with a missing value is an `Err` that names the column and the row;
`frame.DropMissing(frame.Select([...], df))` drops such rows. `Predict` and `Band` give NaN for a row with a missing
value, and panic for a level of a text column that the fit didn't see.

### How it is computed

Lm factors $[X | y]$, the columns of the model and then $y$, by Householder's reflections (Golub and Van Loan, 2013,
chapter 5). Its upper triangle $R$ gives the estimates by back substitution, its last column holds $Q^T y$ and the norm
of the residuals, so $Q$ is never formed; the standard errors are $\sigma \sqrt{((R^T R)^{-1})_{jj}}$ from the inverse
of $R$, with $\sigma^2 = \text{RSS} / (n - \text{rank})$. The normal equations $X^T X b = X^T y$, which
`num.LeastSquares` solves, square the condition of $X$, the factor by which an error of the data grows in the answer,
and lose twice as many digits; the QR loses them once.

A column whose norm, past the columns before it, is below `tol` times its own norm is a combination of them: it is
dropped, its estimate is `missing`, and the model goes on without it. `tol` is `1e-7` by default.

### What it promises

The Statistical Reference Datasets of NIST, the American institute of standards, have certified values to 15 digits
for regressions of lower, average and higher difficulty. Measured as the number of digits that agree with them
(McCullough, 1998), the least over the estimates, their standard errors, $\sigma$ and $R^2$:

| Dataset | Difficulty | Digits |
|---|---|---:|
| Norris | lower | 13.3 |
| Pontius | lower | 12.4 |
| NoInt1, NoInt2 | average | 14.7, 15.0 |
| Longley | higher | 12.9 |
| Wampler1, 2, 3 | higher | 9.7, 12.7, 9.3 |
| Wampler4, 5 | higher | 7.8, 5.8 |
| Filip, a polynomial of degree 10, `tol = 1e-10` | higher | 7.2 |

With the default `tol`, Filip's tenth power is dropped; Cesia's tests check that too. The digits lost on
Wampler and Filip come from their data: a polynomial of degree 5 or 10 in $x$ makes columns that are nearly
dependent, and a stable method loses the logarithm of their condition number in digits, whatever computes it.

## Tests

A test says whether a difference in data could come from chance alone. Each test of std/stats gives an `Ok` of a
`stats.Test`, or an `Err` for data it can't test: a missing value, too few values, values all
equal where the statistic needs them to vary.

```cesia
x = [0.7, -1.6, -0.2, -1.2, -0.1, 3.4, 3.7, 0.8, 0.0, 2.0]
y = [1.9, 0.8, 1.1, 0.1, -0.1, 4.4, 5.5, 1.6, 4.6, 3.4]
t = stats.TTest2(x, y)!
t.PValue -->
t.Interval -->
t -->
```

`Method` names the test, `Statistic` is its number, `Df` its degrees of freedom, `PValue` the probability of a
statistic at least as far from the null hypothesis when only chance is at work, `Estimate` the number that `Interval`
brackets at `Level`, and `Alternative` the side of the test: `"two-sided"`, `"less"` or `"greater"`. In a cell, a
struct shows as a table of its fields, one a row.

| Cesia | What it tests |
|---|---|
| `stats.TTest(x, mu = 0.0)` | that the mean of `x` is `mu` |
| `stats.TTest(x - y)`, the paired test | that the mean of the differences is 0 |
| `stats.TTest2(x, y)`, Welch's | that the means of `x` and `y` are equal, their variances free to differ |
| `stats.TTest2(x, y, equal = true)`, Student's | the same, with one variance for both |
| `stats.WilcoxonTest(x - y)`, signed rank | that the differences are symmetric about 0, by their ranks |
| `stats.WilcoxonTest2(x, y)`, rank sum | that `x` and `y` come from one law, by their ranks |
| `stats.KsTest(x, stats.Normal(0, 1))`, any law of std/stats | that `x` comes from that law |
| `stats.ChiSquaredTest(counts, p = probs)` | that the counts come from the probabilities `probs` |
| `stats.ChiSquaredTest(table)`, a matrix | that the rows and the columns of the table are independent |
| `stats.CorTest(x, y)`, Pearson's | that the correlation of `x` and `y` is 0 |

Each takes `alternative = "two-sided"`, and those with an interval `level = 0.95`. The paired tests are the one-sample
tests of the differences, one way to write them.

The variance of a sample, which the tests use, divides by $n - 1$. [num.Variance] and [num.Std] divide by $n$ by
default, and `sample = true` divides by $n - 1$: `num.Std(x, sample = true)` is the standard deviation the tests use,
and `num.Covariance(x, y, sample = true)` the covariance of a sample.

### What each test computes

- **t-tests**: Student (1908); Welch (1947) with the degrees of freedom of Satterthwaite (1946); the mean and the
  variance in two passes, the mean and then the squares of the distances from it, corrected by the sum of the
  distances that rounding leaves (Chan, Golub and LeVeque, 1983).
- **Wilcoxon**: the signed rank test (Wilcoxon, 1945) drops the zeros and gives ties their mean rank; the rank sum test
  (Mann and Whitney, 1947) gives $W$, their $U$. Exact when there are fewer than 50 values, each sample for the rank
  sum: the law of the statistic given the ranks, ties and all, by counting the subsets of the ranks; with
  no tie, the counts of the rank sum are those of the $q$-binomial coefficient, by its Pascal rule. Beyond 50, the
  normal approximation, with its corrections for ties and, with `correct`, for continuity.
- **Kolmogorov–Smirnov**: $D = \max |F_n - F|$, $F_n$ the empirical law of the sample; exact up to 16,000 values
  without ties by the method of Marsaglia, Tsang and Wang (2003), whose paper gives 13 to 15 digits there. Past
  $n D^2 = 7.24$, where their paper leaves the matrix for a formula of the tail, $p < 10^{-6}$ and $1 - P(D < d)$ would
  lose its digits: there $p$ is twice the one-sided tail, as $D^+$ and $D^-$ both past $d$ are about $e^{-6 n D^2}$ as
  likely, less than $10^{-18}$ of it. The limiting series of Kolmogorov beyond 16,000 values, or with ties; one-sided
  by the exact sum of Birnbaum and Tingey (1951).
- **Chi-squared**: Pearson (1900), the expected counts from the margins of a table, and Yates's correction (1934) for
  a $2 \times 2$ table, unless `correct = false`.
- **Correlation**: $t = r \sqrt{(n - 2) / (1 - r^2)}$ on $n - 2$ degrees of freedom; its interval by Fisher's
  $z = \text{atanh}\, r$ (1915), for 4 values or more.

The tests of Cesia check the exact laws of the rank statistics against all their cases, counted one by one.

## Special functions

`std/special` holds the eleven functions under the laws, for those who need them alone: a physicist's `erf`, a
`LogGamma`. Each takes numbers; its last argument may also be an array, of any shape, and
then the answer is an array of the same shape, element by element:

```cesia
use std/special
special.Gamma(5) -->
special.LogGamma(100) -->
special.Erf([0.0, 0.5, 1.0, 2.0]) -->
special.GammaInc(3, 2.5) -->
special.BetaInc(2, 3, 0.4) -->
```

| Function | What it is |
|---|---|
| `special.Gamma(x)` | $\Gamma(x)$, $(n - 1)!$ at a whole $n$ |
| `special.LogGamma(x)` | the $\log$ of the absolute value of $\Gamma(x)$, finite where $\Gamma$ overflows |
| `special.Beta(a, b)` | $B(a, b) = \Gamma(a) \Gamma(b) / \Gamma(a + b)$ |
| `special.LogBeta(a, b)` | $\log B(a, b)$ |
| `special.Erf(x)` | $2 P(0 < Z < x \sqrt 2)$ for a standard normal $Z$ |
| `special.Erfc(x)` | $1 - \text{erf}(x)$, computed directly |
| `special.Erfcx(x)` | $e^{x^2} \text{erfc}(x)$ |
| `special.ErfInv(y)` | the $x$ where $\text{erf}(x) = y$ |
| `special.ErfcInv(y)` | the $x$ where $\text{erfc}(x) = y$ |
| `special.GammaInc(a, x)` | $P(a, x)$, the regularized lower incomplete gamma |
| `special.GammaInc(a, x, upper = true)` | $Q(a, x) = 1 - P(a, x)$, computed directly |
| `special.BetaInc(a, b, x)` | $I_x(a, b)$, the regularized incomplete beta |
| `special.BetaInc(a, b, x, upper = true)` | $1 - I_x(a, b)$, computed directly |

The argument that may be an array comes last: `x` in `GammaInc(a, x)` and `BetaInc(a, b, x)`.

The incomplete ratios are probabilities: $P(a, x)$ is the chance that a gamma variable of shape $a$ falls below $x$,
and $I_x(a, b)$ the chance that a beta variable falls below $x$. Every law of the next sections rests on them: the
chi-squared, the gamma and the Poisson on $P$, the Student, the F, the beta and the binomial on $I$.

### Both tails

A tail of a law is the probability beyond a point, below it or above it. `upper = true` computes the upper one
directly. `1 - P` would do it in principle, but when $P$ is near 1 the subtraction keeps none of the digits of the
small answer:

```cesia
1.0 - special.GammaInc(100, 200) -->
special.GammaInc(100, 200, upper = true) -->
```

The first keeps one digit: $P$ is a float near 1, and its last bits are all that is left of $Q$. The second is
$Q(100, 200)$ to 15 digits.

### Outside the domain

A domain is where a function is defined. Outside it the answer is NaN, as `math.Log(-1.0)` gives: `GammaInc(a, x)`
with a negative `a` or `x`, `BetaInc(a, b, x)` with `x` outside `[0, 1]`, `ErfInv(y)` with `|y| > 1`. A NaN given is
a NaN returned. $\Gamma$ is infinite at 0, with the sign of the zero, and NaN at the negative whole numbers, where it
has poles; `LogGamma` is infinite there. An argument that isn't a number, or an array with a text or a `missing` in
it, is a bug of the caller: a panic that names it.

```cesia
special.Gamma(-0.5) -->
special.Gamma(0.0) -->
special.ErfInv(1.5) -->
```

```cesia fails
special.Gamma([1.0, missing])
```

### What each one promises

Each function follows a published method; its precision is what Cesia's tests measure, in units of $\epsilon = 2^{-52}$,
the gap between 1.0 and the next float: an error of 1 $\epsilon$ is a relative error of $2.2 \times 10^{-16}$, about 16
digits right, 45 $\epsilon$ about 14 digits.

- **`LogGamma` and `Gamma`.** On $[1.5, 2.5]$, $\log \Gamma(2 + z)$ is its Taylor series at 2,
  $(1 - \gamma) z + \sum_{k \ge 2} (-1)^k (\zeta(k) - 1) z^k / k$ (Abramowitz and Stegun, 6.1.33), 27 terms, whose
  coefficients were computed to 60 digits in decimal arithmetic; below 1.5 and up to 10, the recurrence
  $\Gamma(x + 1) = x \Gamma(x)$ brings $x$ there; from 10, Stirling's series, with eight of its terms; below 0, the
  reflection $\Gamma(x) \Gamma(1 - x) = \pi / \sin \pi x$, with $\sin \pi x$ from $x$ less the nearest whole number,
  a difference that is exact. Near 1 and 2, where $\log \Gamma$ is 0, the series keeps the relative precision too.
- **`Erf`, `Erfc`, `Erfcx`.** The rational approximations of Cody (1969), with the coefficients of his SPECFUN (1993),
  on $|x| \le 0.46875$, up to 4 and beyond. For a large $x$, $e^{-x^2}$ multiplies the error of $x^2$ by $x^2$: $x$ is
  split into a number of 1/16ths, whose square is exact, and the rest, so that $\text{erfc}$ keeps its digits down to
  $10^{-308}$, at $x = 26.5$.
- **`ErfInv`, `ErfcInv`.** The normal quantile PPND16 of Wichura (1988), rational approximations in three regions,
  "accurate to about 1 part in $10^{16}$" (the paper), as $\text{erfc}(x) = 2 P(Z > x \sqrt 2)$ for $Z$ of the
  normal law. `ErfcInv` keeps its digits for a small `y`, down to the smallest float.
- **`GammaInc`.** The regions of DiDonato and Morris (1986): near $x = a$ for $a \ge 20$, from $0.6 a$ to $1.4 a$,
  Temme's uniform asymptotic expansion (Temme 1979; DLMF 8.12), whose 142 coefficients come from the recurrence of
  DLMF 8.12.12, computed exactly in rationals; below, the power series of $P$; above, the even part of Legendre's
  continued fraction for $Q$ (DLMF 8.9.2), evaluated forward by the modified method of Lentz (Thompson and Barnett,
  1986); for $a < 1$ and $x \le 1.5$, a series of $Q$ itself, whose three terms are each of the size of $a$, so that $Q$
  keeps its digits as $a$ goes to 0. The factor $x^a e^{-x} / \Gamma(a)$ is computed with `pow` and `exp` where neither
  overflows, and else through $\lambda = x / a$: $\sqrt{a / 2\pi} \, e^{a (\log \lambda - \lambda + 1)} / \Gamma^{\text{*}}(a)$,
  with $\log(1 + t) - t$ computed without cancellation for a small $t$.
- **`BetaInc`.** The smaller tail is computed: the one below the mean $a / (a + b)$, by the symmetry
  $I_x(a, b) = 1 - I_{1 - x}(b, a)$ (DLMF 8.17.4); for a small $x$ by the power series, else by the even part of the
  continued fraction of DLMF 8.17.22. Near the mean, the first terms of that fraction are differences of large numbers
  that cancel: they are written with $\lambda = a (1 - x) - b x$, which keeps the digits there. The factor
  $x^a (1 - x)^b / B(a, b)$ is computed for $a, b \ge 10$ through Stirling's series, as DiDonato and Morris (1992) do,
  so that nothing large cancels.

The tests compare each function with values computed to 70 digits, from the exact float of each argument, in decimal
arithmetic, and with the published test data of Boost.Math, computed by its authors to 100 digits.
On the values of 70 digits, a few thousand points spread over each domain:

| Function | Points | Largest error | Mean error |
|---|---:|---:|---:|
| `LogGamma`, $x$ from $10^{-13}$ to $10^{13}$, away from 1 and 2 | 992 | 3.3 $\epsilon$ | 0.33 $\epsilon$ |
| `LogGamma`, within 0.25 of 1 or 2 | 208 | 2.4 $\epsilon$ | 0.36 $\epsilon$ |
| `Gamma`, $0 < x < 171$ | 962 | 2.4 $\epsilon$ | 0.31 $\epsilon$ |
| `Gamma`, $-170 < x < 0$ | 600 | 3.3 $\epsilon$ | 0.72 $\epsilon$ |
| `Erf`, $-6 < x < 6$ | 1,200 | 2.0 $\epsilon$ | 0.34 $\epsilon$ |
| `ErfInv` and the normal quantile, $p$ down to $10^{-300}$ | 300 | 2.0 $\epsilon$ | 0.58 $\epsilon$ |

On Boost's data:

| Boost's data | Largest / mean error |
|---|---|
| `igamma_small_data`, $Q$ | 3.3 / 0.50 $\epsilon$ |
| `igamma_med_data`, $P$ | 5.4 / 0.52 $\epsilon$ |
| `igamma_med_data`, $Q$ | 9.7 / 0.54 $\epsilon$ |
| `igamma_big_data`, $P$ | 199.6 / 2.30 $\epsilon$ |
| `igamma_big_data`, $Q$ | 214.2 / 1.83 $\epsilon$ |
| `igamma_int_data`, $Q$ | 4.8 / 0.64 $\epsilon$ |
| `ibeta_small_data`, $I$ | 22.9 / 1.80 $\epsilon$ |
| `ibeta_data`, $I$ | 384.7 / 10.6 $\epsilon$ |
| `ibeta_data`, $1 - I$ | 389.2 / 12.4 $\epsilon$ |
| `ibeta_large_data`, $I$ | 578.8 / 11.0 $\epsilon$ |
| `ibeta_int_data`, $I$ | 74.0 / 3.74 $\epsilon$ |
| `erf_data`, `erfc` | 2.5 / 0.30 $\epsilon$ |
| `erf_large_data`, `erfc` | 1.2 / 0.38 $\epsilon$ |

On the largest gammas, `igamma_big_data`, with $a$ up to $10^5$, the factor $e^{a(\log\lambda - \lambda + 1)}$ has an
exponent of a few hundred, held in one float: the exponential multiplies its rounding by that much.

The largest errors of the incomplete ratios sit in their far tails, where the function itself changes by a large factor
for a small change of its arguments: a relative change of $\epsilon$ in $x$ changes $P(a, x)$ by about
$c \, \epsilon$, with $c = |x \, P'| / P$, $P'$ the slope of $P$ in $x$, which reaches thousands there; the 70-digit tests
of Cesia accept $16 (1 + c) \, \epsilon$ there, and $4 \epsilon$ for `LogGamma`, `Gamma`, `LogBeta`, `Erf` and `Erfc`.
DiDonato and Morris call this the *inherent error*: their codes promise 14 digits "when precision is not restricted by
inherent error". Where an argument is below about $10^{-3}$, `BetaInc` loses up to about 2,500 $\epsilon$ in the tail
near $x = 1$.

## Monte Carlo

[stats.MonteCarlo] estimates a mean by drawing at random: an integral as the mean of a function at uniform points, a
probability as the mean of a test, the expected value of a simulation as the mean of its runs. It gives the mean of the
draws, its *standard error*, which says how far that mean may be from the true one, and an *interval* that holds the
true mean with the probability `level`, 0.95 by default. It can also draw until the interval is narrow enough.

`f()` gives one draw, a number, or a *batch* of draws, an array; `true` and `false` count as 1 and 0, so that the mean
of a test is its probability. Give `n`, the number of draws, or `tol`, the half-width the interval must reach:

```cesia
use std/math
use std/num
use std/random
mc = stats.MonteCarlo(() -> math.Exp(-num.Uniform(100000) ^ 2), tol = 1e-3)!
mc.Interval[2] - mc.Mean <= 1e-3 -->
math.Abs(mc.Mean - special.Erf(1) * math.Sqrt(math.Pi) / 2) < 5 * mc.StdError -->
p = stats.MonteCarlo(() -> random.Float() < 0.25, n = 10000)!
p.N -->
```

The first estimates the integral of $e^{-x^2}$ from 0 to 1, $\sqrt{\pi}\, \text{erf}(1) / 2 = 0.746824132812427$, as
the mean of $e^{-u^2}$ for $u$ uniform on $[0, 1)$, by batches of 100,000 draws, until the half-width of the interval
is $10^{-3}$ or less; one run gave `Mean = 0.747162`, `StdError = 0.000449` and the interval `[0.746283, 0.748042]`,
from `N = 200000` draws. The second is the probability that a uniform draw is below 0.25, from 10,000 single draws.
What it gives is a `stats.Estimate`:

| Field | What it holds |
|---|---|
| `Mean` | the mean of the draws |
| `StdError` | $s / \sqrt{N}$, $s$ the standard deviation of the draws, over $N - 1$ |
| `Interval` | `[Mean - t StdError, Mean + t StdError]`, $t$ the quantile of Student's law of $N - 1$ degrees of freedom at $(1 + \text{Level}) / 2$ |
| `N` | the number of draws |
| `Level` | the level asked for |

A batch made by array operations costs far less than as many calls of a function that gives one draw.
With `n`, the last batch is cut, so that exactly `n` draws are used. With `tol`, the test is
made after each batch, or each 1,000 single draws, from 1,000 draws on; `most`, $10^9$ by default, bounds the draws.

### In a cell

In a file of [cells](cells.md), the estimate shows as a table of its fields, and a histogram of one batch shows how the
draws spread. Each cell draws from a seed of its own, made of the session's and the cell's title, so a cell run again
gives the same interval, whatever ran before it, as [Random draws](#random-draws) says:

```cesia norun
use std/math
use std/num
use std/plot
use std/stats

(* %% Monte Carlo *)
mc = stats.MonteCarlo(() -> math.Exp(-num.Uniform(100000) ^ 2), tol = 1e-4)
mc

(* %% One batch *)
plot.Of([plot.Histogram(math.Exp(-num.Uniform(100000) ^ 2))], x = "e^(-u^2)", y = "draws")
```

At `tol = 1e-4` the first cell makes 15.6 million draws, nearly all its time spent in `f`.
The same histogram, made here and drawn to SVG:

```cesia allow=read,write
use std/plot
g = plot.Of([plot.Histogram(math.Exp(-num.Uniform(100000) ^ 2))], x = "e^(-u^2)", y = "draws", title = "100,000 draws of e^(-u^2)")
plot.Save(g, "batch.svg") -->
```

### How it is computed

The draws are never kept. They are reduced 1,000 at a time, those of a batch or 1,000 single draws gathered in an
array: for each block of $k$ draws $x_i$, the *corrected two-pass algorithm* of Chan, Golub and LeVeque (1983) takes
their mean $m$, then the distances $d_i = x_i - m$, whose sum $c$ is the part of the mean that rounding left out of
$m$:

$$
\text{mean} = m + \frac{c}{k}, \quad q = \sum_i d_i^2 - \frac{c^2}{k}
$$

$q$ being the sum of the squares of the distances from the mean. Both hold for any $m$; an $m$ near the mean keeps
their digits. The blocks are merged by their formula, for two sets of $n_a$ and $n_b$ draws of means $m_a$ and $m_b$:

$$
q_{ab} = q_a + q_b + \frac{n_a n_b}{n_a + n_b} (m_b - m_a)^2
$$

of which Welford's update (1962) is the case $n_b = 1$, one draw at a time. These identities were checked here in exact
rational arithmetic, on a thousand random sets. The running sum of the draws and the running $q$ each keep the rounding
errors of their additions beside them, by Neumaier's compensated sum (1974): the `Mean` is within
a few units in the last place of the exact mean of the draws, whether they came one by one or in batches of any size.
On uniform, exponential and shifted draws, given one at a time and in batches of 7, 1,000, 4,096 and all at once, it
was 0 or 1 unit from the exact mean, and up to 4 on draws of 0 and 1, where `list.Mean` of the same draws was 20 to 57
units off. The `StdError` of the same draws agrees to $10^{-15}$ whatever the batches, or to about $\kappa \epsilon$ when
the mean is $\kappa$ times the standard deviation: the distance between two means that the merge squares is known to
$\epsilon$ times the mean.

Then

$$
\text{StdError} = \frac{s}{\sqrt{N}}, \quad s^2 = \frac{q}{N - 1}, \quad \text{Interval} = \text{Mean} \pm t_{N-1} \, \text{StdError}
$$

with $t_{N-1}$ the quantile of Student's law (1908) of $N - 1$ degrees of freedom at $(1 + \text{level}) / 2$, as
`stats.TTest` computes it: on the same values, the two give the same interval to $10^{-15}$.

With `tol`, the draws go on by the rule of Chow and Robbins (1965): stop at the first $N \ge 1000$ where
$t_{N-1} \, s / \sqrt{N} \le \text{tol}$. Their rule, for a half-width $d$, stops at the first $n \ge n_0$ with
$n \ge a_n^2 (s_n^2 + 1/n) / d^2$, where $a_n$ is any sequence that tends to $a$, the normal quantile of the level.
Cesia's takes $n_0 = 1000$ and $a_n = t_{n-1}$, and leaves out their $1/n$: a term in the units of the draws squared,
which for draws of size $10^{-6}$ asked to a `tol` of $10^{-9}$ would ask for $a / \text{tol}$, $2 \times 10^9$ draws,
whatever their spread. The 1,000 keep the rule from stopping on a small, unlucky sample. The test is made after each
batch, not each draw: for batches of a bounded size, that is their rule on the sequence of the ends of the batches,
whose ratio of one to the next tends to 1, as their lemma asks. Student's quantile costs a solve of the beta law, about
60 µs; the normal quantile, which is below it, is tested first, so that the solve runs only near the end.

### What it promises

- **With `n`.** For normal draws, the interval holds the true mean with probability `level` exactly (Student, 1908).
  For draws of any law with a finite variance, the probability tends to `level` as `n` grows, by the central limit
  theorem. At a given `n` it can be less, the more so as the law is skewed: for a draw of 1 with probability 0.01 and
  0 otherwise, it is 94.62 % at $n = 10{,}000$ and 94.99 % at 5,000, computed exactly by summing the binomial law.
- **With `tol`.** The half-width of the interval is at most `tol`: it is the test. Chow and Robbins proved, for draws
  of a law whose variance $\sigma^2$ is finite and above 0, that as `tol` tends to 0 the probability that the interval
  holds the true mean tends to `level`, and $N$ tends to $(a \sigma / \text{tol})^2$, the number of draws one would
  choose knowing $\sigma$, its mean too; Mukhopadhyay and Datta (1996) state the theorem so. For a law whose values
  have a probability of their own, as a test's true and false, the first 1,000 draws can all be equal, with some
  probability $p_0$, $0.99^{1000} = 4.3 \times 10^{-5}$ for an event of probability 0.01: the rule then stops at 1,000
  draws with a `StdError` of 0, and the limit is `level` less at most $p_0$. At a given `tol`, nothing is promised:
  the coverage tends to `level` as `tol` shrinks, not before.
- **Never.** For draws without a finite variance, as Cauchy's, the mean of the draws doesn't settle and the interval
  means nothing; the draws can't tell it for sure.
- **Draws all equal** give a `StdError` of 0 and an interval of one point: an event too rare to show up in the draws
  looks so.

Measured: 1,000 runs for each law, each counting the intervals that hold the true mean. The counts of a binomial law of
1,000 tries at 0.95 lie from 926 to 971 with probability 99.9 %: each count is there, those of `tol` a little lower,
as a rule that stops when the sample happens to look narrow can be.

| Draws, true mean | `n = 10000` | `tol`, and the mean `N` of the runs |
|---|---:|---:|
| uniform on $[0, 1)$, 0.5 | 950 | 944, `tol = 0.005`, 13,028 |
| exponential of rate 1, 1 | 942 | 945, `tol = 0.02`, 10,061 |
| 1 with probability 0.01, else 0; 0.01 | 950 | 943, `tol = 0.002`, 9,915 |

Cesia's tests run them again with the seed 42, and check single draws against batches of every size, the interval
against `stats.TTest`, and the integral of $e^{-x^2}$ against its value.

### When it fails

An `Err` of kind `"stats"`, whose `Partial` is the `Estimate` of the draws before the bad one, or `missing` under 2:
when `f` gives NaN or an infinity, the message naming the call or the element of a batch; when it gives a value that is
no number, `true` or `false`, an empty array, an array after numbers or a number after arrays; when the squares of the
draws pass the largest float, about $1.8 \times 10^{308}$; and with `tol`, when `most` draws pass before the interval
is narrow enough, `Partial` then holding the interval reached.

```cesia
r = stats.MonteCarlo(() -> [1.0, 0.0 / 0.0], n = 10)
r.Error.Message -->
```

A panic in `f` goes through, as any bug. A wrong argument is a panic that names it: `f` that is no function, neither or
both of `n` and `tol`, `n` that is no whole number from 2 to `most`, `tol` that is no finite number above 0, `level`
outside $(0, 1)$, `most` below 2, or below 1,000 with `tol`.

## Security

The functions and methods read only their arguments: no file, network or permission is touched. Every loop is
bounded: the series and continued fractions stop at a fixed number of terms (2,000 to 20,000) even if they haven't
converged, a quantile after 100 steps of its solver, a discrete quantile once its bracket is closed, a gamma draw by
its rejection, which accepts more than 95 % of its tries; no argument can make a call run forever. A NaN goes through
each formula to a NaN, an infinity to the right limit. A text, a `missing` or another value where a number is expected
is a panic that names it, before any computation; a field of a law outside its domain is a panic that names the law,
the field and the value; a missing value in the data of a test or a model is an `Err` that names its place. The size
of a `Sample` is checked before anything is made, and its array, as every array, counts against the program's limit of
memory: past it the program stops with its message. No parameter makes a table or a matrix grow without bound: a law
of counts draws through its quantile once its table would pass 65,536 counts, and the exact Kolmogorov–Smirnov matrix
stays at most 681 × 681 (it is used up to $n D^2 = 7.24$, with $n \le 16{,}000$).

`stats.MonteCarlo` reads only what `f` gives. Its draws are bounded: `n` is checked against `most` before the first call,
and with `tol` the draws stop at `most`, $10^9$ by default, with an `Err` that holds the estimate reached, so no
`tol` can make it run forever; `cells.Stop` stops it within a block of draws, as every loop of Cesia code. It keeps no
draw: single draws go through an array of 1,000 floats, and a batch is read where `f` made it, with no copy, so its
memory is `f`'s own. Each single draw is tested as it comes, so `f` is not called again past a value that is no number;
a NaN or an infinity is found by the sums of its block and named, as are an empty array, which would never end the
draws, and a sum of squares past the largest float. A panic in `f` goes through unchanged.

## Further reading

- Student. "The probable error of a mean". *Biometrika* 6(1):1–25, 1908. <https://doi.org/10.2307/2331554>.
- B. L. Welch. "The generalization of 'Student's' problem when several different population variances are involved".
  *Biometrika* 34(1–2):28–35, 1947. <https://doi.org/10.1093/biomet/34.1-2.28>.
- F. E. Satterthwaite. "An approximate distribution of estimates of variance components". *Biometrics Bulletin*
  2(6):110–114, 1946. <https://doi.org/10.2307/3002019>.
- Frank Wilcoxon. "Individual comparisons by ranking methods". *Biometrics Bulletin* 1(6):80–83, 1945.
  <https://doi.org/10.2307/3001968>.
- H. B. Mann, D. R. Whitney. "On a test of whether one of two random variables is stochastically larger than the
  other". *The Annals of Mathematical Statistics* 18(1):50–60, 1947. <https://doi.org/10.1214/aoms/1177730491>.
- George Marsaglia, Wai Wan Tsang, Jingbo Wang. "Evaluating Kolmogorov's distribution". *Journal of Statistical
  Software* 8(18), 2003. <https://doi.org/10.18637/jss.v008.i18>.
- Z. W. Birnbaum, Fred H. Tingey. "One-sided confidence contours for probability distribution functions". *The Annals
  of Mathematical Statistics* 22(4):592–596, 1951. <https://doi.org/10.1214/aoms/1177729550>.
- Karl Pearson. "On the criterion that a given system of deviations from the probable in the case of a correlated
  system of variables is such that it can be reasonably supposed to have arisen from random sampling". *Philosophical
  Magazine* 50(302):157–175, 1900. <https://doi.org/10.1080/14786440009463897>.
- F. Yates. "Contingency tables involving small numbers and the chi-squared test". *Supplement to the Journal of the
  Royal Statistical Society* 1(2):217–235, 1934. <https://doi.org/10.2307/2983604>.
- R. A. Fisher. "Frequency distribution of the values of the correlation coefficient in samples from an indefinitely
  large population". *Biometrika* 10(4):507–521, 1915. <https://doi.org/10.2307/2331838>.
- Tony F. Chan, Gene H. Golub, Randall J. LeVeque. "Algorithms for computing the sample variance: analysis and
  recommendations". *The American Statistician* 37(3):242–247, 1983. <https://doi.org/10.1080/00031305.1983.10483115>.
- B. P. Welford. "Note on a method for calculating corrected sums of squares and products". *Technometrics*
  4(3):419–420, 1962. <https://doi.org/10.1080/00401706.1962.10490022>.
- A. Neumaier. "Rundungsfehleranalyse einiger Verfahren zur Summation endlicher Summen". *Zeitschrift für Angewandte
  Mathematik und Mechanik* 54(1):39–51, 1974. <https://doi.org/10.1002/zamm.19740540106>. The compensated sum of
  `stats.MonteCarlo`.
- Y. S. Chow, Herbert Robbins. "On the asymptotic theory of fixed-width sequential confidence intervals for the mean".
  *The Annals of Mathematical Statistics* 36(2):457–462, 1965. <https://doi.org/10.1214/aoms/1177700156>.
- Nitis Mukhopadhyay, Sujay Datta. "On sequential fixed-width confidence intervals for the mean and second-order
  expansions of the associated coverage probabilities". *Annals of the Institute of Statistical Mathematics*
  48(3):497–507, 1996. <https://doi.org/10.1007/BF00050850>. Chow and Robbins's rule and theorem, restated in its
  introduction.
- Gene H. Golub, Charles F. Van Loan. *Matrix Computations*, fourth edition. Johns Hopkins University Press, 2013.
  Chapter 5, Householder's QR and least squares.
- B. D. McCullough. "Assessing the reliability of statistical software: Part I". *The American Statistician*
  52(4):358–366, 1998. <https://doi.org/10.1080/00031305.1998.10480597>. The LRE, the digits that agree.
- NIST, Statistical Reference Datasets, linear regression: <https://www.itl.nist.gov/div898/strd/lls/lls.shtml>.
- J. W. Longley. "An appraisal of least squares programs for the electronic computer from the point of view of the
  user". *Journal of the American Statistical Association* 62(319):819–841, 1967.
  <https://doi.org/10.1080/01621459.1967.10500896>.
- E. B. Wilson, M. M. Hilferty. "The distribution of chi-square". *Proceedings of the National Academy of Sciences*
  17(12):684–688, 1931. <https://doi.org/10.1073/pnas.17.12.684>. The start of the gamma quantile.
- George Marsaglia, Wai Wan Tsang. "A simple method for generating gamma variables". *ACM Transactions on Mathematical
  Software* 26(3):363–372, 2000. <https://doi.org/10.1145/358407.358414>.
- G. E. P. Box, Mervin E. Muller. "A note on the generation of random normal deviates". *The Annals of Mathematical
  Statistics* 29(2):610–611, 1958. <https://doi.org/10.1214/aoms/1177706645>.
- Milton Abramowitz, Irene A. Stegun, editors. *Handbook of Mathematical Functions*. National Bureau of Standards, 1964.
  Formula 6.1.33, the series of $\log \Gamma$.
- W. J. Cody. "Rational Chebyshev approximations for the error function". *Mathematics of Computation* 23(107):631–637,
  1969. <https://doi.org/10.1090/S0025-5718-1969-0247736-4>.
- Michael J. Wichura. "Algorithm AS 241: The percentage points of the normal distribution". *Applied Statistics*
  37(3):477–484, 1988. <https://doi.org/10.2307/2347330>.
- Armido R. DiDonato, Alfred H. Morris. "Computation of the incomplete gamma function ratios and their inverse". *ACM
  Transactions on Mathematical Software* 12(4):377–393, 1986. <https://doi.org/10.1145/22721.23109>.
- Armido R. DiDonato, Alfred H. Morris. "Algorithm 708: Significant digit computation of the incomplete beta function
  ratios". *ACM Transactions on Mathematical Software* 18(3):360–373, 1992. <https://doi.org/10.1145/131766.131776>.
- N. M. Temme. "The asymptotic expansion of the incomplete gamma functions". *SIAM Journal on Mathematical Analysis*
  10(4):757–766, 1979. <https://doi.org/10.1137/0510071>.
- NIST Digital Library of Mathematical Functions, chapter 8, *Incomplete Gamma and Related Functions*: §8.9 (continued
  fractions), §8.12 (uniform expansions), §8.17 (the incomplete beta function). <https://dlmf.nist.gov/8>.
- I. J. Thompson, A. R. Barnett. "Coulomb and Bessel functions of complex arguments and order". *Journal of
  Computational Physics* 64(2):490–509, 1986. <https://doi.org/10.1016/0021-9991(86)90046-X>. The modified method of
  Lentz for continued fractions.
- David Goldberg. "What every computer scientist should know about floating-point arithmetic". *ACM Computing Surveys*
  23(1):5–48, 1991. <https://doi.org/10.1145/103162.103163>. Theorem 4, $\log(1 + x)$ without cancellation.
- Boost.Math, its test data for the special functions: <https://github.com/boostorg/math/tree/develop/test>.

## Next

The next chapter, [JSON and CSV](json.md), reads data from other programs and writes it for them.
