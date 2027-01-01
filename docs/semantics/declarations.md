# Declarations and array literals

Target language amendment, 14 December 2026. See the [transition](../language-transition.md) and [implementation checkpoints](../native-compiler-checkpoints.md). The [parser reference](../syntax.md) still describes the earlier syntax.

## Names and aggregates

A type alias introduces a synonym. Expand aliases before checking compatibility, overload conflicts, interface implementation coherence and inheritance. An alias grants no new constructor, identity, layout or implementation rights. Reject cyclic alias expansion. Anonymous field lists cannot appear as alias definitions.

```clust
type UserId = u64;
type Users = Array<User>;
type MaybeValue<T> = Option<T>;

interface Named {
    fn get_name(self): string;
}

class Animal {
    new() {}
}

class Cat: Animal {
    name: string

    new(name: string) {
        super.new();
        self.name = name;
    }

    pub fn get_name(self): string {
        return self.name;
    }
}

struct Label: Named {
    name: string
    new(name: string) { self.name = name; }
    pub fn get_name(self): string { return self.name; }
}
```

Both class and struct declare nominal aggregates. Only class supports concrete inheritance. Only struct supports the wrapper declaration below. A struct cannot have a concrete base or serve as one, even through an alias. Both may implement interfaces directly or via extend. Both support the same fields, visibility, constructors, cleanup, methods, generics, weak observations, access, ownership and representation choices. Neither keyword requests a particular allocation or copying policy.

Use fn for ordinary methods in class, struct and interface bodies, including associated methods and default implementations. Keep new(...) and drop() special. Preserve extend syntax including its existing method spelling, enum declarations and variant construction. Preserve statement terminators and the existing explicit base initialization rule.

## Struct wrappers

```clust
struct Maybe(Option);
struct UserId(u64);
```

Only struct accepts a single parenthesized payload type followed by a semicolon. The declaration has no body. Add methods and interface implementations through extend. A wrapper introduces a distinct nominal type with one logical payload. It introduces no inheritance, implicit conversion, automatic method forwarding or additional storage requirement.

Open decisions include whether a bare generic payload such as Option lifts its parameters onto Maybe, how callers construct a wrapper and where its payload can be accessed. The explicit generic spelling is `struct Maybe<T>(Option<T>);`. The previous body-based constructor and self.0 example is withdrawn.

## Representation and observable identity

Apply the [Copy assignment contract](behavior.md) first. Preserve the same logical aliasing and transfer rules for class and struct. If a legal mutation through one alias is later read through another, both must observe the same state. Assignment cannot silently switch between aliasing and independent copies based on optimization. Identity requires no dedicated storage when no operation can distinguish instances. Even when observable, a logical identity may use a token independent of the payload address. Preserve weak invalidation, dynamic dispatch, cleanup order and foreign retention.

For a sequence of users observed only through age comparisons, COLI may use a column of ages, predicate bits or a running count if the producer and every consumer permit it. Preserve validation of unused fields and observable construction effects. Requiring a later name lookup invalidates a count-only plan unless reconstruction is proven.

## Arrays

```clust
let ids: Array<UserId> = [1, 2, 3];
let empty: Array<UserId> = [];
let first = ids[0];
```

Every array literal produces Array<T>. Infer T from context or the common element type. An empty literal requires a known element type. Evaluate elements once from left to right. Preserve indexing, blocks and patterns. Reject brace array literals and fixed array types such as `{i32; 2}` in application code. A known length remains an optimization fact. COLI may use fixed inline storage without changing [aliasing and explicit copying](behavior.md#independent-capabilities).

## Acceptance checks

- Accept Label implementing Named. Reject both a struct deriving from Animal and a class deriving from Label.
- Accept matching interface signatures and defaults with fn. Reject missing fn in those bodies and fn new.
- Accept `struct UserId(u64);`. Reject `class UserId(u64);`, multiple payloads and wrapper bodies.
- Accept assignments across transparent aliases. Reject implicit conversion from Option<T> to Maybe<T>.
- Compare optimized and reference executions with mutation through aliases, weak expiry and effectful destruction for both aggregate kinds.
- Round-trip empty, nested and nonempty array literals through the formatter. Keep enum and extend fixtures unchanged.
