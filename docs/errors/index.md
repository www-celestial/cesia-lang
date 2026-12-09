# Error codes

Each error of Cesia and each check of cesia check has a code: E for an error, which stops the program or the load, W for a
warning of cesia check. The code follows the message:

```text
main.ce:3:9: Name "totl" doesn't exist. [E0201]
  3 | io.Print(totl)
    |          ^^^^
  Did you mean total?
```

Each page says what the message means, shows code that gives it and the fix, and why. In a terminal, cesia explain E0201
prints the page; cesia explain alone lists the codes. A code keeps its meaning from one version to the next.

The checks of cesia check (W) each have a level: error, warning or off. [check] of cesia.toml sets it, by code or by name:

```toml
[check]
W0103 = "warning"
unused-variable = "error"
```

A comment (* allow W0102 *) on a line, or on the line above, keeps that line from a check. cesia check --fix makes the fixes
that are safe, as an import to add or a use never read to take out; an editor offers all of them as quick fixes. cesia check
--json gives each mark with its code and its fixes.

## Reading the code

- [E0101](E0101.md): a file that isn't UTF-8
- [E0102](E0102.md): a character the language doesn't use
- [E0103](E0103.md): a text that isn't closed
- [E0104](E0104.md): two quotes in a row
- [E0105](E0105.md): a comment that isn't closed
- [E0106](E0106.md): a comment of another language
- [E0107](E0107.md): --> outside an example
- [E0108](E0108.md): a number too big for 63 bits
- [E0109](E0109.md): code that doesn't read
- [E0110](E0110.md): code nested too deeply
- [E0111](E0111.md): an if with nothing before its else
- [E0112](E0112.md): a range or a method written with a colon
- [E0113](E0113.md): an assignment to what isn't a variable
- [E0114](E0114.md): break outside a loop
- [E0115](E0115.md): return outside a function
- [E0116](E0116.md): a name with a _
- [E0117](E0117.md): a ? or a ! after a space
- [E0118](E0118.md): two ; in an array
- [E0119](E0119.md): a definition inside another
- [E0120](E0120.md): a struct that doesn't read
- [E0121](E0121.md): a type on a parameter of a lambda
- [E0122](E0122.md): an interface that doesn't read
- [E0123](E0123.md): a ! on a value
- [E0124](E0124.md): a use with quotes or a relative path
- [E0125](E0125.md): it assigned
- [E0126](E0126.md): a _ or a do block in the wrong place
- [E0127](E0127.md): an annotation that doesn't exist
- [E0128](E0128.md): an annotation in the wrong place
- [E0129](E0129.md): a use with braces after code

## Names, packages and uses

- [E0201](E0201.md): a name that doesn't exist
- [E0202](E0202.md): a name of std/ without its package
- [E0203](E0203.md): a name that hides a package
- [E0204](E0204.md): a name a module doesn't have
- [E0205](E0205.md): a private field or method
- [E0206](E0206.md): a pattern of a struct that doesn't exist
- [E0207](E0207.md): a method outside its package
- [E0208](E0208.md): a name defined twice
- [E0209](E0209.md): a method that clashes in its struct
- [E0210](E0210.md): a function of the file assigned
- [E0211](E0211.md): a variable read before it has a value
- [E0212](E0212.md): uses that go round in a cycle
- [E0213](E0213.md): a folder with no .ce file
- [E0214](E0214.md): two uses of the same name
- [E0215](E0215.md): a module that can't be read
- [E0216](E0216.md): a module that doesn't exist
- [E0217](E0217.md): a package of std/ without std/
- [E0218](E0218.md): a use that names no package
- [E0219](E0219.md): a package that doesn't load
- [E0220](E0220.md): a new module while the program runs
- [E0221](E0221.md): a source folder that isn't there
- [E0222](E0222.md): a project for a newer Cesia
- [E0223](E0223.md): a dependency changed or missing
- [E0224](E0224.md): an imported name written with its package
- [E0225](E0225.md): a name that hides an import
- [E0226](E0226.md): an imported name in small letters
- [E0227](E0227.md): a damaged entry of the cache

## Values and operations

- [E0301](E0301.md): an operation on values that don't go together
- [E0302](E0302.md): an integer past 63 bits
- [E0303](E0303.md): a division by zero
- [E0304](E0304.md): the opposite of what isn't a number
- [E0305](E0305.md): values that can't be compared
- [E0306](E0306.md): a condition that isn't true or false
- [E0307](E0307.md): a range that can't be made
- [E0308](E0308.md): an index that isn't a whole number
- [E0309](E0309.md): an index outside
- [E0310](E0310.md): the wrong number of indexes
- [E0311](E0311.md): an index on what has none
- [E0312](E0312.md): a mask of another size
- [E0313](E0313.md): a loop over what isn't a list
- [E0314](E0314.md): in on what can't hold
- [E0315](E0315.md): rows of different lengths
- [E0316](E0316.md): an array of the wrong shape
- [E0317](E0317.md): a dictionary key that is no number or text
- [E0318](E0318.md): a key that isn't in a dictionary
- [E0319](E0319.md): two keys between brackets
- [E0320](E0320.md): an empty array where a value is needed
- [E0321](E0321.md): the current folder is gone
- [E0322](E0322.md): an assertion that failed
- [E0323](E0323.md): a method len that gives no integer
- [E0324](E0324.md): values that can't be sorted together
- [E0325](E0325.md): an error of the system
- [E0326](E0326.md): a value of std/sparse or std/ode taken apart

## Calls and arguments

- [E0401](E0401.md): a call of what isn't a function
- [E0402](E0402.md): the wrong number of arguments
- [E0403](E0403.md): an argument missing
- [E0404](E0404.md): an argument name that doesn't exist
- [E0405](E0405.md): an argument given twice
- [E0406](E0406.md): an argument of the wrong kind
- [E0407](E0407.md): an argument outside what a function takes
- [E0408](E0408.md): an argument a package of std/ refuses

## Structs, interfaces and types

- [E0501](E0501.md): a field or method that doesn't exist
- [E0502](E0502.md): a field of what isn't a struct
- [E0503](E0503.md): a method not called
- [E0504](E0504.md): a static method and an instance method mixed
- [E0505](E0505.md): a From defined by hand
- [E0506](E0506.md): a struct that From can't build
- [E0507](E0507.md): a type that doesn't exist
- [E0508](E0508.md): an interface called
- [E0509](E0509.md): a method that two interfaces give
- [E0510](E0510.md): a value of the wrong type

## Results and matches

- [E0601](E0601.md): a match with no arm for a value
- [E0602](E0602.md): a pattern that doesn't fit its value
- [E0603](E0603.md): a ? at the top of a file
- [E0604](E0604.md): a ? or a ! on what isn't a result
- [E0605](E0605.md): a ! on an Err

## Permissions and limits

- [E0701](E0701.md): a permission the program doesn't have
- [E0702](E0702.md): net beyond what was allowed
- [E0703](E0703.md): a limit reached

## Fibers, files, processes and sockets

- [E0801](E0801.md): fibers that wait forever
- [E0802](E0802.md): a timeout
- [E0803](E0803.md): a fiber cancelled
- [E0804](E0804.md): a closed channel
- [E0805](E0805.md): a file, a folder or a process that fails
- [E0806](E0806.md): a process that has ended
- [E0807](E0807.md): a socket or a server that stopped
- [E0808](E0808.md): a value the workers can't share

## Data: JSON, CSV, columns, SQL, logs

- [E0901](E0901.md): a value JSON can't hold
- [E0902](E0902.md): a regular expression that doesn't read
- [E0903](E0903.md): a CSV field never closed
- [E0904](E0904.md): columns that don't fit together
- [E0905](E0905.md): an SQL statement or its parameters
- [E0906](E0906.md): a database or a connection closed
- [E0907](E0907.md): no connection free in time
- [E0908](E0908.md): an SQLite integer past 63 bits
- [E0909](E0909.md): SQLite asked what it refuses
- [E0910](E0910.md): a plugin of std/sql that doesn't load
- [E0911](E0911.md): a log line or a metric that doesn't read

## C and native packages

- [E1001](E1001.md): a C library that doesn't load
- [E1002](E1002.md): a C function the library doesn't have
- [E1003](E1003.md): a C signature that can't be
- [E1004](E1004.md): libffi missing
- [E1005](E1005.md): a C structure that doesn't fit
- [E1006](E1006.md): a C callback that can't be
- [E1007](E1007.md): a value C can't take
- [E1008](E1008.md): a block of C memory misused
- [E1009](E1009.md): C before c.Open
- [E1010](E1010.md): too many slow C calls waiting
- [E1011](E1011.md): [native] of cesia.toml that doesn't read
- [E1012](E1012.md): a native package with no engine
- [E1013](E1013.md): an engine that doesn't load
- [E1014](E1014.md): a bug of a native package

## Tools

- [E1101](E1101.md): a debugger script that doesn't fit
- [E1102](E1102.md): a tool with no Main
- [E1103](E1103.md): a plugin of Cesia that doesn't load
- [E1104](E1104.md): std/test outside cesia test
- [E1105](E1105.md): a test that ran too long
- [E1106](E1106.md): what cesia build doesn't compile yet

## cesia.toml

- [E1201](E1201.md): a cesia.toml that doesn't read
- [E1202](E1202.md): a key twice in cesia.toml
- [E1203](E1203.md): a table or a field cesia.toml doesn't have
- [E1204](E1204.md): a field of cesia.toml of the wrong kind
- [E1205](E1205.md): a cesia.toml with no name or no task
- [E1206](E1206.md): a task that can't run
- [E1207](E1207.md): the levels of [check]

## Checks of the code

- [W0101](W0101.md): an import never read
- [W0102](W0102.md): a variable never read
- [W0103](W0103.md): a parameter never read
- [W0104](W0104.md): a private name never used
- [W0105](W0105.md): a value overwritten before it is read
- [W0106](W0106.md): code that never runs
- [W0107](W0107.md): a variable that hides one outside
- [W0108](W0108.md): a condition always true or always false
- [W0109](W0109.md): the same value on both sides
- [W0110](W0110.md): a variable assigned to itself
- [W0111](W0111.md): a key twice in a literal
- [W0112](W0112.md): an arm of a match that never runs
- [W0113](W0113.md): a comparison with true or false
- [W0114](W0114.md): an empty body
- [W0115](W0115.md): a loop that never loops
- [W0116](W0116.md): a value computed and dropped
- [W0117](W0117.md): a division by zero
- [W0118](W0118.md): an if whose branches are the same
- [W0119](W0119.md): a condition twice in an else if chain
- [W0120](W0120.md): a parameter overwritten before it is read
- [W0121](W0121.md): a swap that loses a value
- [W0122](W0122.md): a loop whose condition never changes
- [W0123](W0123.md): a parameter written twice
- [W0124](W0124.md): a loop variable never read

## Checks of results

- [W0201](W0201.md): a result used as a plain value
- [W0202](W0202.md): a result dropped
- [W0203](W0203.md): a ! missing from a type
- [W0204](W0204.md): a match with no arm for some values
- [W0205](W0205.md): a typed function that can end with missing

## Checks of cesia.toml

- [W0301](W0301.md): a permission given too widely
