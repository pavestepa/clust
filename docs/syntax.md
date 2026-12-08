# Clust Syntax

Normative sources, in order of precedence: [SPEC.md](../SPEC.md), the [language transition](language-transition.md); current plan and status: [native compiler checkpoints](native-compiler-checkpoints.md). This document refines them for its topic.

## Target grammar

Use `fn f(arg: T): R` and `fn f(arg: T): async R`. A mutating lambda has type `var (T) => async R`. Read the [signature and effect rules](language-transition.md#function-and-callable-contracts) and compare the [paired sources](../examples/README.md). The grammar below describes the current parser.

This document describes the implemented synchronous source profile. [Implementation status](implementation-status.md) lists unsupported combinations; [MVP decisions](mvp-decisions.md) records the approved scope.

## Scoped access

Clust infers access to an owner from its use. Applications cannot declare raw pointers, take raw addresses or dereference them. The [mutable cell example](../examples/unsafe/main.cl) updates an owner through a method.

## Lexical Forms

Source files use `.cl`, ASCII identifiers and UTF-8 string/character literals. Comments use `//` or nested `/* ... */`. Strings use double quotes; characters use single quotes. Numeric types are `i8` through `i128`, `u8` through `u128`, `isize`, `usize`, `f32` and `f64`. Other primitive types are `bool`, `char`, `str` and unit `()`.

Integer literals use contextual types, otherwise i32. Different numeric types require explicit `as Type` conversion. Integer overflow is checked by default in debug and release. Arithmetic, bounds and assertion failures unwind initialized resources. A borrowed `str` is currently a static string value; owned text uses the library `String` class.

Executable statements end with semicolons. Control-flow blocks need no trailing semicolon. Fields may end with a comma, semicolon or newline. Identifiers beginning with `$` are reserved for compiler-generated nodes and cannot be written in source.

## Classes, Constructors and Methods

```clust
class Animal {
    pub age: u32
    new() { self.age = 0; }
    pub read(self): u32 { return self.age; }
    pub advance(var self) { self.age += 1; }
}

class Cat: Animal {
    pub color: u8,
    new(color: u8) {
        super.new();
        self.color = color;
    }
    pub read(self): u32 { return super.read() + 1; }
    drop() { println(self.age); }
}

fn main(): i32 {
    var cat = Cat.new(7);
    cat.advance();
    return cat.read() as i32;
}
```

Free functions require `fn`; methods omit it. Results use `: T`; omitted results mean unit. The former `-> T` spelling is retired: the CLI and the language server reject it with `E0109`, and only internal compiler tests still parse it. Declare the suspension effect with `: async T` or `: async` for unit. Ordinary calls propagate the effect without an await operator. Value returns are explicit. A read-only receiver is `self`, a mutable receiver is `var self`. Associated methods omit the receiver and are called through the class name. A mutable ordinary parameter is `var value: T`; call sites have no mutation marker.

Every class except a [cell class](#cell-classes-accepted-not-implemented) requires exactly one explicit `new`. It is always public, including when `pub` is omitted. Constructors have implicit initialization receivers/results and cannot declare a receiver, result annotation or early return. `super.new` initializes the direct base exactly once before accessing the derived receiver. Constructor overloads, synthesized constructors and field defaults are excluded. `drop()` is a special implicit-receiver hook, not a manually callable method.

Classes use single inheritance. Public instance methods override compatible base methods implicitly. Private fields/methods use lexical class access. Constructors and destructors are not virtual. Ordinary class subtyping needs no `dyn` keyword: Cat can be passed, stored or returned where Animal is expected.

### Cell classes (accepted, not implemented)

A cell class wraps exactly one value. Using a cell yields that value with all of its methods and operators.

```clust
class Counter(i32) {
    pub reset(var self) { self = 0; }
}

pub class Ref<T>(T);

fn main(): i32 {
    var counter = Counter.new(1);   // implicit public constructor
    counter += 1;                   // writes the inner i32
    let total: i32 = counter + 10;  // reads the inner i32: 12
    counter.reset();
    return total + counter.abs();   // methods of i32 apply too
}
```

A cell cannot declare `new` or additional fields. It is a class, so passing or assigning it shares it. Its placement is still chosen by the compiler. Assigning an `A` to a cell place writes the inner value; assigning another cell to a `var` binding rebinds the binding. Inside the cell's methods, `self` reads the inner value and `self = x` writes it. A cell is not implicitly created from an `A`.

Within one task, a cell of a value type may be written through any alias while other aliases stay live, so two objects can hold the same cell and both update it:

```clust
class Counter(i32);

class Player {
    score: Counter
    new(score: Counter) { self.score = score; }
    pub win(var self) { self.score += 1; }
}

fn main(): i32 {
    let team = Counter.new(0);
    var first = Player.new(team);
    var second = Player.new(team);
    first.win();
    second.win();
    return team;   // 2
}
```

Ordinary classes keep exclusive mutable access. Writes from several tasks need a synchronization boundary that is not yet designed. See [cell classes](decisions/value-and-class-semantics.md#cell-classes) for the full rules and open questions.

## Bindings, Expressions and Control Flow

```clust
let answer: i32 = 42;
var total = 0;
while total < 3 { total += 1; }
if answer > total { println(answer); } else { println(total); }
```

`let` provides read access; `var` additionally requires write permission and exclusivity. Local mutable bindings can be reassigned. Tuple values use `(a, b)`, fixed arrays use `{a, b}` and array types use `{T; N}`. Indexing uses `value[index]`. Value types (numbers, `bool`, `char`, and tuples, fixed arrays and plain-data enums of value types) are copied on assignment and argument passing; class values are reference-like and never copied implicitly. A `var x: T` parameter updates the caller's value without a call-site marker. Clust has no views and no dereference: the `ref name` and `ref var name` patterns, the prefix `*view` form and view rebinding are scheduled for removal, although the current compiler still accepts them. Update array elements directly, as in `numbers[0] += numbers[1];`, and hold shared mutable state in a class (the planned cell class `Ref<T>` covers the common case). See the [value and class semantics decision](decisions/value-and-class-semantics.md).

Supported control flow includes if/else, while, loop, break, continue, return and exhaustive match. Conditions are bool. `&&` and `||` short-circuit. `for item in collection { ... }` evaluates its source once and iterates read-only through `len()` and `at(index)`. Vec and String provide this protocol; String iteration yields UTF-8 bytes. The element binding has iteration scope. `continue` advances to the next element; `break` leaves the loop. Mutable iteration and ranges are not implemented.

Operator precedence, from low to high: assignment; `||`; `&&`; comparisons/equality; bitwise operations; shifts; addition/subtraction; multiplication/division/remainder; casts; unary operators; calls, field access and indexing. Parentheses explicitly group expressions. Consult the parser's precedence table for distinctions among individual comparison and bitwise operators.

## Generics, Interfaces and Dynamic Values

```clust
interface Read<T: Copy> {
    read(self): T;
}

class Box<T: Copy>: Read<T> {
    value: T
    new(value: T) { self.value = value; }
    pub read(self): T { return self.value; }
}

fn identity<T>(value: T): T { return value; }
```

Generic parameters can have interface bounds, defaults and const parameters such as `const N: usize`. Type arguments use `<...>`. The compiler monomorphizes functions and nominal types. An interface can contain default method bodies; explicit implementations win and ambiguous defaults require an explicit method.

Use the interface name in parameters, results and collection element types. A plain parameter introduces an inferred constrained type parameter. A transparent forwarding function can retain that concrete type through its result. A runtime-selected result or heterogeneous collection uses checked dispatch for nongeneric instance methods.

Uniform generic inheritance forwards every class parameter, in order, to the base: `class Cat<U: Copy>: Animal<U>`. Renaming parameters does not change their meaning. Specialized or reordered inheritance arguments are outside the current lowering.

## Enums and Matching

```clust
use core.option.{Option};

fn read(value: Option<i32>): i32 {
    return match value {
        Option.Some(number) => number,
        Option.None => 0,
    };
}
```

Enums use `enum Name<T> { None, Some(T) }`, including named payload forms. Patterns support bindings, wildcards, literals, aggregates and variants; guards use `if`. Ownership and view rules apply to matched payloads. There is no implicit null or `?` propagation; use Option/Result and explicit match.

## Closures and Weak References

A lambda uses `(value: i32) => i32 { return value + offset; }`. A lambda that may mutate captured state uses `var (value: i32) => i32 { ... }` and a mutable binding for invocation. Noncapturing function types use `(i32) => i32`. Capturing objects can implement a compatible single-method `call` interface. The old `fn(...) -> T { ... }` closure form is retired: the CLI and the language server reject it with `E0109`. See [capture semantics](semantics/closures-and-weak.md) for lifetime and higher-order restrictions.

Async result types can also be fixed arrays, for example `fn bytes(): async {u8; 2} { return {1, 2}; }` and `() => async {u8; 2}` for a callable type. An omitted result immediately before the body, as in `fn main(): async { ... }`, denotes unit.

Use `weak Node` in a type annotation. An initialized local class owner can supply the handle implicitly in a typed binding, function argument or return. For example, `let observer: weak Node = node;` requires no import. The handle supports `is_alive()` and `with<R>(callback)`. Access returns Option and cannot yield an escaping class borrow. The weak field modifier is unimplemented.

## Modules and Rust Calls

Modules follow Rust's declaration and name-resolution model. Clust source uses `.` as the path separator.

```clust
mod animals;
use crate.animals.{Animal, Cat};
use core.vec.Vec;

mod helpers {
    pub(super) fn initial_age(): u32 { return 0; }
}
```

`mod animals;` declares a child module and loads `animals.cl` or `animals/mod.cl`. Defining both files is an error. A child of `animals.cl` is loaded from `animals/child.cl` or `animals/child/mod.cl`. Inline declarations use `mod name { ... }` and may contain further declarations. A file is part of the compilation unit only when a `mod` declaration reaches it. The compilation entry file is the crate root.

`use` introduces a name into the current module's scope. Paths may begin with `crate`, `self` or one or more `super` segments. An unqualified path begins in the current module. Examples include `use crate.animals.Cat as Pet;`, `use crate.animals.{self as pets, Animal};` and `use crate.animals.*;`. Groups can be nested. Explicit names take precedence over glob imports; using an ambiguous glob name is an error. Qualified paths also work in expressions, type annotations and patterns.

Module-level declarations default to private visibility within their declaring module and its descendants. `pub` exposes a declaration, subject to the visibility of its enclosing modules. `pub(crate)`, `pub(super)`, `pub(self)` and `pub(in crate.parent)` restrict module-level visibility to the indicated ancestor and its descendants. `pub use` re-exports an accessible declaration without widening its declared visibility. Class fields and methods retain the class access rules described above.

Bundled library modules are available through `core`, for example `use core.option.Option;`. Foreign calls use the C ABI. Direct Rust imports and Cargo dependencies are retired for applications.

```clust
#[link("c")]
extern "C" fn abs(value: i32): i32;

fn main(): i32 {
    unsafe* { return abs(-7); }
}
```

A foreign call requires `unsafe* { ... }`. The scope marks that the caller upholds the foreign contract; it does not enable pointer types, address formation or dereference, which application source never has. The initial C ABI supports scalar arguments and results. The caller must uphold the foreign ownership and lifetime contract. Manifest `[ffi]` library search paths and ABI details are described in the [CLI guide](cli.md).
