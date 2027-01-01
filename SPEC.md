# CLUST — Foundation Specification

**Document precedence.** This specification is the primary normative source. The [language transition](docs/language-transition.md) is a normative amendment that refines the target language and supersedes conflicting Foundation 1.0 provisions. [Native compiler checkpoints](docs/native-compiler-checkpoints.md) is the single current delivery plan and status record. Other documents in `docs/` refine or record these sources; documents marked *historical* are not normative.

**Status:** foundational architecture specification  
**Version:** Foundation 2.0 transition<br>
**Date:** December 16, 2026<br>
**Compiler implementation language:** Rust  
**Current implementation backend:** LLVM IR compiled and linked with Clang; temporary Rust emission for programs outside LLVM coverage<br>
**Production backend:** LLVM IR optimization and native code generation<br>
**Source file extension:** `.cl`

---

# 1. Purpose of This Document

This document defines the fundamental principles for designing and implementing the **Clust** programming language.

It is the primary source of architectural requirements for developers of the compiler, libraries, and tools, as well as AI agents participating in the project.

The document describes:

- The language's philosophy and purpose.
- Mandatory semantic guarantees.
- Type system principles.
- The memory management model.
- The object model.
- Foreign ABI and platform interoperability rules.
- The compiler architecture.
- The asynchronous execution and multithreading model.
- Safety and performance requirements.
- Project development principles.

This document **is not a complete language grammar** and must not constrain future decisions about secondary syntax details.

Standard library function names, expression style, syntactic sugar, formatting, and source file organization may change without revising this specification, provided the semantics described here are preserved.

If the implementation conflicts with this specification, the specification or an explicitly approved amendment to its provisions takes precedence.

## 1.1. Requirement Levels

The following terms denote requirements:

- **MUST** — a fundamental requirement.
- **MUST NOT** — prohibited behavior.
- **SHOULD** — a preferred architectural decision.
- **MAY** — an option that is not mandatory for every compiler version.

Experimental decisions do not become part of the standard without separate approval.

## 1.2. Detailed Language Documents

The [language documentation](docs/README.md) develops the semantic core required by Stage 1. The [syntax document](docs/syntax.md) records the current source forms, while documents under [docs/semantics](docs/semantics/) define their meaning and identify remaining questions.

The [Stage 1 checklist](docs/stage-1.md) tracks which requirements have been formalized. An open question or an illustrative lowering in those documents is not a completed language guarantee.

---

# 2. Clust Philosophy

## 2.1. Primary Goal

Clust is a high-level, statically typed systems programming language with its own ownership model, standard library and native concurrency semantics.

**Clust source defines observable behavior. The compiler chooses how to compute and represent it.**

Developers should be able to express application logic without specifying allocation, intermediate buffers or physical layout. The compiler MUST prove that its choices preserve the language contract. Source types still govern access, identity, dispatch, lifetime and destruction.

PURO (Pure Utility-Reshaping Optimization) is the default native compilation strategy for deriving physical implementations from consumer demand and observable obligations. COLI supplies ownership and lifetime proofs. Planner availability, search limits and cost estimates MUST NOT change which well-formed programs are accepted or their specified behavior.

## 2.2. Key Principles

### I. Independent Language Semantics

Clust communicates with other languages through a foreign ABI. Rust is a current implementation backend and a performance comparison target.

### II. Simplicity of User Code

Developers must describe types, operations, data, and necessary constraints.

Developers must not be required to needlessly describe the mechanisms of their low-level implementation.

### III. Memory Safety by Default

Safe Clust code must not allow:

- Use-after-free.
- Double-free.
- Invalid memory accesses.
- Unauthorized simultaneous mutation.
- Data races in safe multithreaded code.
- Violations of object lifetime invariants.

### IV. Performance as a Fundamental Requirement

Language convenience must not automatically imply:

- Garbage collection.
- Heap allocation for every object.
- Pervasive reference counting.
- Unnecessary dynamic dispatch when the concrete call target can be proven.
- Automatic object cloning.
- Mandatory additional layers of indirection.

### V. Predictable Compilation

Compiler decisions must be reproducible and inspectable. The bootstrap backend also exposes generated Rust.

### VI. Clust Semantics Take Priority over Backend Compatibility

Clust defines the semantics of its own types and operations. A backend must preserve them; an application is not required to use Rust-compatible types or source code.

Superficial syntactic similarity to Rust is not a goal in itself.

### VII. A Minimal Set of Language Mechanisms

Where possible, new features must build on the existing type system, methods, interfaces, and memory model.

Separate constructs should not be introduced when existing ones can already express the required semantics.

---

# 3. Language and Implementation Architecture

## 3.1. Compilation pipeline

Clust defines its own source semantics and native ABI contracts. The bootstrap compiler generates Rust. The production compiler must compile applications directly to native artifacts and verify their Clust ownership and cleanup contracts independently. The [native compiler direction](docs/language-transition.md#native-compiler-direction) defines the role of COLI and the selected LLVM backend. References below to Rust-specific lowering constraints apply when emitting Rust.

```text
Clust Source
    ↓
Parsing and Name Resolution
    ↓
Type and Effect Analysis
    ↓
COLI and Placement Analysis
    ↓
Verified Semantic IR and MIR
    ↓
LLVM IR and Optimization Passes
    ↓
LLVM Target Code Generation and Linking
    ↓
Executable or FFI Library
```

The compiler owns type checking, lifetime inference, cleanup, placement and task mobility decisions. The backend validates its generated representation and produces native artifacts.

## 3.2. Foreign and standard-library boundaries

Applications MUST use Clust source modules and explicit foreign ABI imports. Direct Rust source modules, Cargo crates, Rust trait imports and Rust macro expansion are retired as application language features.

During bootstrap, compiler-selected bundled standard-library sources MAY use the existing Rust adapter. Application paths, package names, aliases and re-exports MUST NOT grant that privilege.

## 3.3. Build system

The implementation MAY reuse Cargo and Rust tooling internally. The application manifest describes Clust sources and explicit native library link paths. Compiler-owned dependencies are implementation details.

A foreign library may be written in any language that exports a supported ABI.

---

# 4. Fundamental Type System

Clust is a statically typed language.

Every meaningful operation must have defined type semantics before backend code is generated.

## 4.1. Independent Type Representation

Clust's type system is independent of the current implementation backend. The compiler must represent and verify the constraints required by Clust itself before lowering to a backend. Foreign signatures are checked against the selected ABI, not another language's source type system.

This applies to:

- Primitive types.
- Compound types.
- Enumerations.
- Generic types.
- Interfaces and their implementation contracts.
- Associated types.
- Function types.
- Closures.
- Types with dynamic dispatch.
- Types with special lifetime requirements.
- Types with thread-transfer and shared-access constraints.
- Types with audited unsafe and foreign implementations.

Internal Clust representations need not be ABI-compatible with Rust. Only explicitly published FFI representations must conform to their declared ABI.

## 4.2. Core Type Constructs

The user-facing type model includes:

**class** — a concrete named data type supporting nominal subtyping through single inheritance.

**interface** — a behavioral contract.

**enum** — a type with multiple variants, including variants carrying data.

**type** — an alias for an existing type.

**Generic types** — parameterized types.

**Function types** — types of callable values.

**Interface value** — a value whose concrete type satisfies the named interface.

**Weak references** — non-owning references that require checking whether the object is still valid.

Additional types may be represented directly or lowered behind verified interfaces and explicit FFI layouts.

## 4.3. No Separate struct Construct

Clust has no separate user-facing `struct` construct.

Its role is fulfilled by `class`.

This does not mean that class objects must be allocated on the heap.

The compiler may represent a Clust class as a plain native record with no header.

The word `class` itself defines a type category, not an allocation strategy.

---

# 5. Object Model

## 5.1. Class

A class is a concrete type that may contain:

- Fields.
- Methods.
- Associated functions.
- Constants.
- Static data, if the corresponding declaration form is supported.
- Generic parameters.
- A single base class.
- Interface implementations.

A class is not required to have a virtual table.

A class is not required to be a reference type in the sense of mandatory heap allocation.

A class is not required to have a special object header, runtime type metadata, or a reference counter.

The need for such mechanisms is determined by the specific semantics of its use. A polymorphic class value MUST preserve the complete object's runtime class and dispatch behavior, but this information need not be stored in a header on every concrete instance.

## 5.2. Interface

An interface defines a behavioral contract.

Clust interfaces contain only methods.

Interfaces contain no required fields, instance state of their own, or hidden data storage.

Every interface method is public.

Declaring methods public inside an interface does not require `pub`.

An interface method may:

- Have no implementation.
- Have a default implementation.
- Use other methods of the same contract.
- Have generic parameters, if the corresponding context permits them.

Methods without implementations must be implemented by the corresponding class.

Default methods may be overridden by the class implementation.

## 5.3. Interface Implementation

A class may implement multiple interfaces.

An implementation may be placed:

- Directly inside the class definition.
- In a separate implementation or extension block.

The location of an implementation must not change its semantic properties.

Implementing an interface method in a class requires an explicit `pub`.

This rule applies whether the implementation is inside the class or separate.

The compiler must check that signatures and interface requirements match.

## 5.4. No override or virtual

Clust does not use the keywords `override` and `virtual`.

Whether a method implements or replaces another method is determined by semantic analysis.

If a method's name and signature match a method in an implemented interface, it is considered an implementation of that method.

If the interface already provides a default implementation, the matching class method replaces it.

Matching inherited class methods are overridden according to Section 5.8.3. Calls through a base-class type preserve class polymorphism and select the implementation of the actual object without requiring `override`, `virtual`, or `dyn` in user code.

The compiler must diagnose ambiguity.

When multiple interfaces have conflicting requirements, the compiler must not arbitrarily select an implementation.

There must be an unambiguous way to resolve such a conflict.

The specific syntax for conflict resolution is defined by a separate specification.

## 5.5. Methods

Use `fn` for ordinary class and struct methods. The parser also accepts the earlier spelling without `fn`.

The instance receiver is denoted by `self`.

A mutable receiver is denoted by `var self`.

These constructs specify instance access semantics, not a physical reference representation.

The compiler infers the corresponding representation.

The constructor form `new(...)` is an exception to explicit receiver syntax: it has an implicit initialization receiver, as defined in Section 5.6.

## 5.6. Object Construction

`new(...) { ... }` is constructor syntax sugar for a public associated operation that creates and returns a complete instance of its declaring class.

A declared `new` constructor is always public, even when `pub` is omitted. Writing `pub new(...)` is permitted and has the same visibility. This does not make an otherwise inaccessible class public.

The constructor has no explicit receiver or result annotation. Its implicit `self` denotes the instance being initialized, and successful completion yields that instance. Field initialization does not require `var self` in the constructor signature.

Constructor calls use `ClassName.new(...)`. Constructors are not inherited and do not participate in class-polymorphic method overriding.

In a derived constructor, `super.new(...)` statically selects a direct base constructor and initializes the base subobject exactly once before derived fields are initialized. It does not create an unrelated base object or dispatch to a derived override.

Every required field MUST be initialized on every successful completion path. Reading uninitialized fields, exposing incomplete `self`, and treating an uninitialized value as a valid initialized reference are prohibited. The precise initialization-state rules are defined in [construction semantics](docs/semantics/construction.md).

This syntax does not require a special runtime constructor mechanism. It may lower to ordinary native functions and valid staged initialization. Other named factory methods remain ordinary associated operations. Additional creation forms, implicit constructors, constructor overloads, and fallible construction require separate definition.

Placement of the created object is determined by Clust's memory model.

Construction of a derived object must also satisfy the base initialization rules in Section 5.8.6.

## 5.7. Class Extensions

**Status:** deferred. The current grammar has no extension declaration; methods and interface implementations are written inside the class.

Methods and interface implementations may be separated from the class definition.

Conceptual form:

```text
extend ClassName
extend ClassName : InterfaceName
```

The exact grammar may change.

Extensions must preserve Clust visibility, implementation coherence and interface contracts. A class and its implementation blocks may reside in different modules where Clust's declaration and visibility rules allow it. The backend must lower these rules without changing them.

An extension must not change a class's declared base class or add inherited instance storage after the class has been defined.

## 5.8. Inheritance and Composition

Clust MUST support single class inheritance for reuse of state and behavior and for nominal class polymorphism.

If `Dog` and `Cat` inherit from `Animal`, both MUST be usable wherever an `Animal` value is expected, subject to the same access, ownership, lifetime, and thread-safety requirements as any other value. No explicit cast, adapter, or `dyn Animal` annotation is required.

Interfaces provide static generic polymorphism and explicitly dynamic interface polymorphism. Class polymorphism is provided directly by inheritance. Composition remains available independently of both.

Class polymorphism MUST preserve the actual object's identity, complete state, method implementations, and destruction behavior. It MUST NOT imply heap allocation or reference counting for every class instance; the compiler may introduce the representation and indirection needed by a particular polymorphic use.

### 5.8.1. Declaration and Hierarchy

A class MAY declare one direct base class and any number of implemented interfaces.

Conceptual form:

```text
class Derived : Base, InterfaceA, InterfaceB
```

The compiler MUST distinguish class inheritance from interface implementation by resolving the named types. The exact declaration grammar may be refined separately.

The base MUST resolve to a Clust class. A type alias may name that class. An opaque foreign object may be wrapped or composed into a Clust class, but its foreign identity is not an inheritable Clust class.

Multiple class inheritance and inheritance cycles are prohibited. Multilevel single inheritance is permitted. There is no implicit universal root class.

A generic base MUST have a valid generic instantiation, and the derived class MUST satisfy its constraints. Inheritance alone introduces neither abstract classes nor additional visibility modifiers.

### 5.8.2. Inherited State and Member Access

Each derived instance contains exactly one direct base subobject, which recursively contains its own base subobject, if any. These subobjects are parts of the same complete object, not independently allocated or reference-counted owners.

Accessible base instance fields and methods are available on the derived instance. An inherited field always denotes its original storage in the corresponding base subobject.

Inheritance MUST preserve the visibility rules in Section 6. A derived class gains no special permission to access private base members. Access that is already permitted by the module privacy rules remains permitted.

A derived class MUST NOT hide an accessible inherited field with another field of the same name. Private base fields remain distinct base storage and are not exposed as inherited members to code without access.

Associated functions, factories, constants, and static declarations remain associated with their declaring class. They are not inherited as declarations rebound to the derived class. In particular, a base factory returning `Base` does not become a factory returning `Derived`.

### 5.8.3. Method Overriding and Class Dispatch

Non-private instance methods are overridable by default. A derived instance method with the same name and a compatible signature as an inherited method in this contract overrides that method. No `override` or `virtual` keyword is required.

The override MUST preserve the receiver access mode, parameter types, result type, generic constraints, and any other callable contract after base generic arguments are substituted. It MUST NOT reduce visibility or strengthen the caller's requirements. A same-name declaration with an incompatible signature MUST produce a diagnostic rather than silently introduce an overload or hide the inherited method.

Private base methods do not establish an overridable contract. They remain bound to their declaring class. Associated functions and static declarations do not participate in instance dispatch.

The static receiver type determines which members are accessible and which method contract is checked. The actual runtime class determines the most-derived applicable implementation of an overridable instance method. A value used through `Animal` MUST therefore call `Dog.speak` or `Cat.speak` when its actual class is respectively `Dog` or `Cat`.

An inherited method body retains its declaring class's field access and visibility rules while preserving the complete receiver's runtime class. A call to an overridable method on `self` from an inherited base body MUST select the most-derived implementation, subject to the initialization and destruction rules in Section 5.8.6.

The language MUST provide a way for a derived method to explicitly call the direct base implementation on the same object. Conceptual notation is `super.method(...)`; selection of that method body is statically bound and does not recurse into the override. Overridable calls on `self` inside that body still use the complete receiver's runtime class. Final surface syntax may be specified separately.

The compiler MAY devirtualize a call when its target can be proven. This optimization MUST preserve the same implementation selection and observable behavior as class-polymorphic dispatch.

### 5.8.4. Inherited Interfaces and Dynamic Dispatch

A derived class MUST satisfy the interfaces implemented by its base classes, in addition to interfaces it declares directly. Each interface contract MUST be revalidated for the complete derived type.

Compatible inherited methods may supply an implementation. A matching derived `pub` method supplies the derived implementation of that contract. Declaring an inherited interface again does not create a second implementation of the same interface for the same concrete type.

An inherited body that cannot satisfy a contract for the derived type, including a contract involving interface `Self` or an owned result, requires a valid explicit implementation. Otherwise, the compiler MUST reject the derived class. Inheritance MUST NOT introduce implicit result covariance, object slicing, or invalid interface implementations.

Mobility, copyability and explicit cloning eligibility MUST be determined from the complete derived type and Clust's ownership rules, not copied from the base class's implementations.

Converting an object to an interface value, directly or through a polymorphic base-class value, MUST preserve the actual object's interface implementation. Upcasting a `Dog` to `Animal` MUST NOT change its interface dispatch to the implementation of an independently created `Animal` instance.

For a compatible `describe` method declared by both classes and implementing `Describable`, dispatch follows these rules:

| Access path | Selected implementation |
| --- | --- |
| `derived.describe()` with static type `Derived` | The derived declaration. |
| `base_view.describe()` with static type `Base` and actual class `Derived` | The derived override. |
| An inherited base method calling `self.describe()` on a complete `Derived` | The derived override. |
| `super.describe()` inside the derived method | The direct base implementation, with the complete receiver preserved. |
| `Describable` formed directly from the derived value | The derived interface implementation. |
| `Describable` formed from a base-class view of the derived value | The derived interface implementation. |

Class dispatch and interface dispatch MUST agree on applicable derived overrides. Neither requires a virtual table stored inside every ordinary class object; dispatch metadata may reside in a polymorphic reference or owning representation.

### 5.8.5. Base Views, Ownership, and COLI

Inheritance defines a nominal subtype relationship: `Derived` is usable as `Base`, transitively through the ancestor chain. This applies to arguments, assignments, return values, fields, and collection elements declared with the base-class type, including contexts that retain ownership.

COLI MUST infer the appropriate borrowed or owning representation when a derived value is used as its base type. A readable base-class view retains the complete object's identity and dispatch capability. Mutable access additionally requires valid unique access to the complete object because a dispatched method may access derived state.

A base-class parameter is a polymorphic class contract, not an implicit generic parameter that requires a single statically known subtype. One `Animal` binding or collection may hold instances of different subclasses over its lifetime. Interface-based generic polymorphism continues to follow Section 7.

For initialized values `dog: Dog` and `cat: Cat`, where both classes inherit from `Animal` and override its public `speak` method, the following conceptual example is valid:

```text
fn listen(animal: Animal): String {
    return animal.speak()
}

listen(dog) // Calls Dog.speak.
listen(cat) // Calls Cat.speak.
```

A return type of `Animal` MAY return either a `Dog` or a `Cat` on different execution paths. An `Animal` field MAY retain either subclass, and a `Vec<Animal>` MAY contain both at the same time. The representation MUST retain each element's complete concrete object and class dispatch behavior.

Subtype conversion MUST NOT copy only base fields, detach the base subobject, implicitly clone a non-Copy value, or discard derived state. Borrowed representations MUST NOT outlive their complete owner. Owning representations MUST retain ownership of the complete concrete object and run its full destructor chain when ownership ends.

Passing a `Dog` through a mutable `Animal` view permits mutations supported by the `Animal` contract, but MUST NOT permit replacing a storage slot declared as `Dog` with a `Cat`. A slot declared as `Animal` may be assigned either subtype according to its ordinary mutability and ownership rules.

Class subtyping does not imply covariance of generic containers. In particular, `Vec<Dog>` MUST NOT implicitly become `Vec<Animal>` merely because individual `Dog` values are usable as `Animal`; inserting a `Cat` through such a conversion would violate the original container's element type.

Access to disjoint fields is permitted only when COLI can prove non-overlap for the actual operation. An overridable call through a mutable base-class view MUST NOT be treated as accessing only base fields. Address-sensitive values, Send/Sync constraints, and projections MUST preserve their applicable Rust requirements through subtype conversion.

Upcasting preserves dispatch information but does not grant access to members declared only on a derived class. Implicit downcasting is prohibited; a checked downcast facility, if provided separately, MUST verify the actual type.

### 5.8.6. Initialization and Destruction

Construction MUST initialize a valid base subobject before initializing the derived class's own fields, and MUST initialize all required fields before exposing a complete derived instance. In constructor syntax, `super.new(...)` performs base initialization under Section 5.6. A base constructor or factory is not an inherited derived constructor.

Failure during initialization MUST release successfully initialized resources according to the cleanup order defined in this section. Uninitialized state MUST NOT be exposed or destroyed as an initialized value.

When a complete derived object is destroyed, its own destructor, if any, runs first, followed by its declared fields in declaration order, followed by destruction of the direct base subobject under the same rules. Every initialized resource MUST be destroyed exactly once on cleanup paths that run destructors.

Dispatch during initialization and destruction MUST NOT target state that is not yet initialized or has already been destroyed. While a base subobject is being initialized or destroyed, class method calls are limited to that class and its live ancestors; they MUST NOT enter derived overrides. An ordinary borrowed base-class view does not acquire independent responsibility for destruction. An owning base-class value retains responsibility for the complete actual object.

### 5.8.7. Backend Representation and Compatibility

**Note.** This section was written for the bootstrap Rust emitter. Its requirements remain binding for that emitter. For the LLVM backend, read "Rust trait object", "Rust struct" and "drop glue" as the equivalent native dispatch record, plain record and generated cleanup code; the semantic obligations (complete-object identity, no slicing, no layout assumptions, exactly-once cleanup) are backend-independent.

The normal lowering represents inherited state through embedded Rust fields. Class-polymorphic operations additionally require a representation that preserves the complete concrete receiver and its method dispatch. Generated Rust traits, dispatch adapters, borrowed trait objects, and owning erased representations MAY provide this behavior. Generic inheritance lowers to ordinary Rust generic types and constraints.

A bare reference to an embedded base-state field is insufficient to represent a polymorphic base-class value because it loses derived dispatch and complete-object ownership. Generated base method bodies and interface conversions MUST retain or recover the full receiver through a valid Rust contract.

The compiler MUST preserve class substitution in both borrowing and ownership-retaining contexts. A borrowed trait object may avoid allocation; an owning polymorphic value may require an owning container or another valid representation. These costs MUST NOT be hidden by slicing the object or changing its dispatch semantics.

Methods that cannot be dispatched directly through a Rust trait object require valid specialization or generated adaptation. An unsupported method form MUST produce a precise diagnostic rather than silently fall back to base-only dispatch. The detailed lowering strategy is separate from the mandatory class-subtyping semantics.

The generated field arrangement and drop glue MUST preserve the initialization and destruction order above. The compiler MUST NOT depend on a base subobject being at offset zero, on a stable Rust struct layout, or on pointer reinterpretation to establish the ancestor relationship.

Clust MUST resolve inherited members itself rather than delegate language semantics to implicit Rust Deref lookup. Any generated projection must be valid under Rust's ownership and access rules.

Inherited interfaces MUST map to valid implementations for the derived Rust type. The compiler may reuse an applicable Rust implementation or generate a valid implementation, but MUST NOT introduce overlapping implementations or bypass orphan rules, coherence, or visibility restrictions.

Inheritance across Clust crates is permitted when the base is accessible and the required operations can be expressed through the exported contract. Generated code MUST NOT access another crate's private fields to implement inheritance.

Classes without a base retain their existing semantics and representation requirements. Adding or changing a public base, inherited member, or interface implementation MUST be assessed for source compatibility, generic constraints, and ownership effects.

### 5.8.8. Required Validation

Inheritance support MUST include compile-pass, compile-fail, and equivalent-Rust behavioral tests covering:

- Single and multilevel inheritance, generic bases, and cross-crate access.
- Rejection of multiple class bases, cycles, visibility violations, field hiding, and incompatible method replacements.
- `Dog` and `Cat` substitutability for `Animal` in arguments, assignments, returns, fields, and a heterogeneous `Vec<Animal>`.
- Class-polymorphic dispatch, explicit base calls, inherited method bodies, interface overrides, and both forms of interface conversion in the table above.
- Borrowed and owning base-class values, overlapping mutable access, rejection of mutable container covariance, complete-object destruction, and partial initialization cleanup.
- Rust trait coherence, whole-derived-type constraints, preserved Send/Sync and Pin requirements, allocation-free borrowed representations, and devirtualization.

Benchmarks MUST compare equivalent inherited and composed Rust representations when evaluating inheritance overhead. Safety, COLI correctness, and observable behavior take priority over removing forwarding code.

---

# 6. Visibility and Modules

## 6.1. Private by Default

All Clust declarations are private by default, except interface methods and `new` constructors, which are implicitly public.

The sole primary public visibility modifier is `pub`.

This rule applies to:

- Classes.
- Fields.
- Methods.
- Functions.
- Types.
- Constants.
- Static declarations.
- Modules.
- Exported API items.

An interface as a type also follows the ordinary visibility rules.

Methods inside an interface are always public wherever the interface itself is accessible.

A `new` constructor is always public wherever its declaring class is accessible, whether or not its declaration includes `pub`.

Inheritance does not grant access to private base members or introduce a `protected` visibility level. Inherited member access follows the same module and declaration visibility rules as other access.

## 6.2. Foreign Visibility

Foreign interfaces expose only symbols deliberately published by the provider through the declared ABI. The Clust declaration's visibility is governed by Clust's module and class rules; it must not confer access to unrelated implementation details.

## 6.3. Module Declarations and Paths

Clust uses module declarations and `use` bindings. All Clust namespace paths use `.` as their separator. Foreign symbol names belong to their own ABI.

```clust
mod animals;
use crate.animals.{Animal, Cat as Pet};
use core.vec.Vec;

mod helpers {
    pub(crate) fn count(): usize { return 0; }
}
```

`mod name;` declares a child module using `name.cl` or `name/mod.cl`; declaring both file forms is an error. Inline modules use `mod name { ... }`. Child modules of a file module are resolved under the directory named for that module. Only declared source modules belong to the compilation unit.

`use` supports single names, module aliases, nested groups, glob bindings and `as` aliases. `pub use` re-exports declarations. `crate`, `self` and `super` identify the crate root, the current module and the parent module. Explicit names take precedence over glob bindings, and an ambiguous glob reference MUST be rejected. Qualified paths MUST work in type and expression positions and in variant patterns.

A private module-level declaration is accessible from its declaring module and descendants. `pub`, `pub(crate)`, `pub(super)`, `pub(self)` and `pub(in ancestor.path)` define the permitted visibility. A re-export MUST preserve the original declaration's visibility limits. Class-member privacy follows the class rules in this specification.

The compiler bundles the `core` library. Separately distributed Clust packages depend on explicit Clust module and foreign library declarations; automatic Rust API discovery is not part of the application model.

---

# 7. Generic System

## 7.1. Primary Goal

Clust's generic system must be substantially simpler for everyday use than Rust's user-facing generic system.

At the same time, the compiler's internal model must remain expressive enough to verify generic ownership, effects, and interface constraints.

Rust's complexity must not automatically carry over into Clust's user-facing syntax.

## 7.2. Implicit Generic Parameters

An interface used as an ordinary static argument type represents a generic constraint.

For example, a function accepting the `Reader` interface is conceptually equivalent to a function accepting `T`, where `T` implements `Reader`.

For each independent use of an interface, the compiler must infer a corresponding generic parameter.

It must not automatically assume that two arguments of the same interface type have the same concrete type.

If a function requires several values to have the same concrete type, that relationship must be expressed explicitly.

Naming a base class is not an implicit generic constraint. A class-typed parameter accepts instances of that class and its descendants with class-polymorphic dispatch, as defined in Section 5.8.5.

## 7.3. Explicit Generic Parameters

Explicit generic parameters are used to express:

- Relationships between argument types.
- Relationships between input and output types.
- Parameterized classes.
- Parameterized interfaces.
- Multiple constraints on a single type.
- Const generics.
- Generic methods.

A parameter may be constrained by multiple interfaces.

Complex Rust constraints are not required to have a direct syntactic equivalent in Clust.

## 7.4. Generic Fields and Classes

A field declared using an interface type has statically polymorphic semantics when its concrete type can be inferred from type flow.

The compiler must translate this into parameterization of the containing type when necessary.

The public representation of such a type must be unambiguous.

Hidden generic parameters must not lead to an ambiguous public API.

A field declared with a class type, such as `Animal`, instead follows class-subtyping semantics: it can hold an `Animal`, `Dog`, or `Cat` without turning its containing type into a generic type for each concrete subclass.

## 7.5. Generic Results

A return value of an interface type does not by itself mean an arbitrary runtime type.

The compiler must prove that a valid static representation of the result exists.

If a function can return different concrete types selected at runtime, the compiler must choose a tagged or uniform dispatch representation as described in Section 8. There is no `dyn` keyword.

A class return type already provides the class-polymorphic contract defined in Section 5.8.5. A function returning `Animal` may return either `Dog` or `Cat` without an additional `dyn` marker or an enum.

## 7.6. Associated Types and Complex Constraints

Clust's internal type system may support:

- Associated types.
- Generic associated types.
- Higher-ranked trait bounds.
- Lifetime constraints.
- Const generic constraints.
- Trait projections.
- Auto traits.
- Blanket implementations.

This does not mean that all of these constructs must exist in Clust syntax.

The preferred approach is adaptation into simple generic abstractions where it is semantically correct.

If a construct cannot be verified without losing information or guarantees, the compiler must report the unsupported semantics. Foreign libraries expose non-generic ABI entry points.

## 7.7. Monomorphization

Statically polymorphic operations must be specialized by Clust or a backend that preserves its checked contracts. Machine-level optimization may be delegated to the backend.

The Clust compiler must not force dynamic dispatch in place of supported static dispatch.

---

# 8. Dynamic Polymorphism

## 8.1. Inferred interface dispatch

Clust has no `dyn` keyword. Write the interface name in parameters, fields, results and type arguments. The compiler infers constrained generic parameters and propagates concrete types across callers when possible. A result selected at runtime or an element in a heterogeneous collection can require a tagged or indirect representation. Each call must invoke the implementation of its actual receiver.

## 8.2. Representation and eligibility

COLI determines ownership and lifetime obligations for each interface value. Dynamic dispatch can use a borrowed or owned representation. Its legality depends on whether the selected method has a representable calling convention. Diagnose an unsupported signature when dynamic dispatch is necessary. Preserve direct calls when the implementation is known.

---

# 9. COLI — Clust Ownership & Lifetime Inference

## 9.1. Purpose

**COLI is the compiler system for inferring ownership, borrowing, lifetimes, access permissions, and object placement.**

COLI is a fundamental component specific to Clust.

Its goal is to provide the safety of Rust's ownership model without requiring most of its low-level operations to be described manually in source code.

COLI is not a garbage collector.

COLI does not imply mandatory reference counting for every object.

COLI is a system for static analysis and program transformation.

## 9.2. General Principle

Clust source code describes logical values and the permitted ways of interacting with them.

The compiler determines:

- Value creation.
- Ownership transfer.
- Borrowing.
- Read access.
- Unique mutable access.
- Lifetimes.
- The last valid use.
- The destruction scope.
- Whether heap allocation is necessary.
- Whether an object may be moved.
- Whether shared ownership is necessary.
- Whether capturing a value in a closure is safe.
- Whether transferring a value between threads is safe.

The result must be represented by verified MIR and valid backend code.

## 9.3. No Explicit move or borrow

Developers must not be required to use Rust-like markers:

```text
&T
&mut T
move
' lifetime
```

in ordinary safe Clust code.

The compiler determines the corresponding ownership operations itself. Explicit low-level application operations use Clust's unsafe and foreign ABI facilities.

Application source has no view bindings. The CLI and the language server reject `ref` and `ref var` patterns with diagnostic `E0109`. Prefix `*` applies only to a raw pointer under Section 12.2. It cannot access or rebind an internal COLI view. See the [value and class semantics decision](docs/decisions/value-and-class-semantics.md).

## 9.4. Semantics of T

The [application rules](docs/semantics/behavior.md#assignment-and-authority) in this section and Sections 9.5, 9.18 and 15.6 apply by default. Compiler selection, optimization level and physical placement must preserve the same observable results. COLI must prove the lifetime and access requirements of the source program without requiring ownership annotations.

Ordinary access to a value of type `T` provides read access.

Ordinary assignment follows the complete concrete type's `Copy` contract, including through base classes and interfaces. An ordinary local binding preserves identity unless the type is a value type or declares `[Copy]`. COLI infers lifetimes and storage under these rules. See Section 9.18.

A completed write to a live local object is visible through its other local names, including a name returned by a function that forwards that object. The later use of such a name does not make the entire interval read-only. Check the duration of each actual access. Preserve read-only parameters, reject simultaneous conflicting arguments and never keep an alias past owner replacement or destruction.

Storing a non-Copy class object in a field preserves its identity. When the original name and a path through the field remain usable, both observe the same completed updates. This rule also applies across constructors, factories, getters and setters. A conditional store changes the field only on paths that execute the store. A choice between existing objects keeps the identity of the selected object. Evaluate the condition once. Preserve all effects of the selected path in source order, including cleanup of the displaced field. A writable holder alone cannot grant permission to mutate a read-only object. Every execution path must preserve a single cleanup of each owned object.

Rebinding a mutable local to a fresh object leaves existing references to the previous object intact. This holds across nested scopes and loop iterations. A skipped assignment keeps the previous binding. When an outer binding receives an object from an inner scope, only the object's lifetime extends. Names declared inside the scope remain local. A failed construction never publishes a replacement. Replacing an owning field still requires proof that no later access needs the displaced object. When several objects could supply a result, every possible origin must permit the next access.

A direct async call runs in the current task. Suspension preserves the identity of live class objects. A returned reference must have an origin that outlives the completed call. A spawned task must independently satisfy its transfer contract under Section 15.6.

Use ordinary non-Copy aggregates for local aliases and for the scoped child access in Section 15.6. Synchronized shared state has a separate contract. The compiler may store an object inline when that representation preserves its identity and lifetime.

The concept of a logical reference in Clust does not have to correspond to a physical pointer in machine memory.

Two accesses to the same object may refer to the same logical entity even if, after optimization, the object is represented by registers or local values.

## 9.5. Semantics of var

`var` provides mutable access with a uniqueness requirement.

For an argument or method receiver, `var` means that exclusive mutable access is required.

A `var x: T` parameter lets the callee change the caller's value, including for value types; the call site needs no marker. For a class, this permits mutating the object but not replacing the caller's object. A `var self` receiver mutates the object.

The compiler may represent such access through a unique internal reference.

For an ordinary local variable, `var` also denotes permission to change the corresponding value or binding within the language's rules. Assigning another class value to a `var` local that refers to a class object rebinds the local: it then refers to the other object, and the object it referred to before is neither changed nor replaced.

A read-only parameter remains read-only, including a scalar. Neither `var x;` nor `var x = x;` may turn that parameter into a mutable binding. A different local may hold a mutable independent value, for example `var next = x;` for an integer. To update the caller's object, declare a `var` parameter. An initialized local owner may still be promoted in place when COLI proves exclusive access.

`var` must not mean automatic ownership transfer.

An ordinary immutable reference must not be converted into a mutable one merely through assignment or rebinding.

The compiler must prove that unique mutable access is actually permitted.

## 9.6. Aliasing

Multiple read accesses may coexist.

Mutable access must not coexist with conflicting accesses to the same data.

COLI must analyze not only variable names but also possible overlap between memory regions.

It must account for:

- Object fields.
- Base subobjects and polymorphic views of the same complete derived object, including derived state reachable through dispatched methods.
- Array elements.
- Nested values.
- Access through methods.
- Closures.
- Returned references.
- Shared containers.
- Object transfers between functions.

The compiler may split access to independent fields when it can prove the absence of conflicting aliasing.

Because application source has no views (Section 9.3), two simultaneous mutable aliases to elements of a value array arise only as arguments of one call. An update that reads one element and writes another is written directly, for example `numbers[0] += numbers[1];`. A call MAY pass two elements of one fixed-size array when at least one of them is a `var` parameter, for example `swap(v[i], v[j])`, if the two places differ only by array indices and no index changes between the arguments. The compiler MUST then check before the call that the indices differ and panic when they are equal; the panic message names both arguments. The check MAY be omitted when the indices are provably different, such as distinct constants or `i` and `i + 1`. Indices that are provably equal, such as `v[i], v[i]`, MUST be rejected at compile time. The rule does not extend to `Vec<T>` elements or to an argument that contains a nested call.

Ordinary aliases retain exclusive write requirements. The [behavior revision](docs/semantics/behavior.md) defines shared state and assignment.

## 9.7. Ownership Inference

Responsibility for releasing each resource must be defined.

COLI constructs an ownership model based on a value's usage and lifetime.

Conceptually, responsibility may be transferred to a subsequent consumer of the value.

The last valid owner is responsible for ending the resource's lifetime.

This principle does not imply mandatory destruction at the last textual mention of a variable.

The analysis must account for:

- Branches.
- Loops.
- Exceptional termination paths.
- Early returns.
- Passing values to functions.
- Storing values in fields.
- Returning values from functions.
- Closures.
- Asynchronous execution.
- Multiple potential ownership paths.

Responsibility for release must be determined for all valid execution paths.

## 9.8. Transfers between Functions

COLI must have an interprocedural model of ownership effects.

For a function call, it is necessary to determine which parameters are:

- Only read.
- Mutated.
- Consumed.
- Retained beyond the call.
- Returned as values related to the original data.

The compiler may internally use equivalents of Rust move, borrow, mutable borrow, clone, and drop.

However, user code is not required to specify these operations explicitly.

The compiler must not silently clone arbitrary non-Copy objects to repair invalid ownership.

## 9.9. Lifetimes

COLI must construct lifetime relationships between values.

A value's lifetime is determined by the possibility of safely using it, not solely by its lexical scope.

The compiler must support:

- Local scopes.
- Temporary values.
- References between objects.
- Borrowed arguments.
- Returned borrows.
- Values inside containers.
- Closures.
- Asynchronous functions.
- Cross-thread transfers.

If a lifetime cannot be proven safe, the compiler must emit an error or use a correct representation permitted by the program's semantics.

Lifetimes must not be extended arbitrarily through memory leaks.

## 9.10. Object Placement

COLI determines the physical placement of values itself.

The compiler must prefer the simplest and most efficient valid representation.

Possible outcomes include:

- Register representation.
- Stack allocation.
- Inline storage inside another object.
- Heap allocation.
- Representation through an owning container.
- Representation through a borrow.

If an object can be stored safely and efficiently on the stack, the compiler must prefer that placement.

However, stack placement is not a mandatory guarantee for all local variables.

LLVM may further optimize physical storage when doing so preserves observable identity, lifetime and destruction behavior.

## 9.11. Escape Analysis

COLI must analyze values escaping their original scope of use.

Particular attention is required for:

- Returned objects.
- Storage in long-lived structures.
- Closures.
- Asynchronous tasks.
- References inside containers.
- Dynamic polymorphism.
- Address-sensitive values.

Escape analysis must not assume that every escape from a local scope automatically requires heap allocation.

In some cases, the compiler can safely pass the value itself onward without an additional allocation.

## 9.12. No placement syntax

Clust has no `heap` keyword and no source syntax for choosing stack, heap, arena or region storage. Placement is decided by COLI alone.

Heap placement is an internal representation choice. It must not imply reference counting, sharing between threads or a change of ownership.

## 9.13. Owning indirection

Clust has no user-facing `Box` type. COLI may introduce an owning indirection (for example, for recursive types or polymorphic owning values) when necessary and consistent with the specified semantics.

When a foreign interface requires a particular allocation, the trusted adapter that implements the binding uses the allocator and release contract specified by that interface.

## 9.14. Shared Ownership

When shared ownership is semantically necessary, COLI may introduce an internal shared-ownership representation.

Possible options include single-threaded and atomic reference counting.

However:

- They must not be used for all objects by default.
- They must not be inserted solely to bypass an ownership error without a corresponding semantic basis.
- Atomic operations must not appear in single-threaded code unnecessarily.
- The distinction between shared access and unique mutable access must be preserved.

If the required ownership model cannot be proven, a diagnostic error is preferred.

## 9.15. Weak References

Clust must support weak references.

A weak reference does not own an object.

Using a weak reference does not guarantee that the object exists.

The operation that obtains strong access must safely handle the case where the object has already been destroyed.

The weak reference mechanism may require a supported stable representation of object identity.

The compiler must reconcile weak references with the actual ownership system.

## 9.16. Cyclic Graphs

Clust must support data structures representing graphs.

When ownership cycles exist, the memory system must avoid uncontrolled leaks.

Permitted solutions include:

- Non-owning edges.
- Weak references.
- Explicitly defined ownership boundaries.
- Other safe strategies provided by the implementation.

COLI is not required to automatically reclaim arbitrary cycles of strong references without additional information.

## 9.17. Object Destruction

Each resource must be destroyed in accordance with its Clust ownership and foreign release contracts. Destructors and backend cleanup must be invoked correctly.

The following are prohibited:

- Double destruction.
- Access after destruction.
- Destruction before valid use has completed.
- Hidden suppression of resource cleanup.
- Changing observable destructor behavior for optimization.

The specific destruction point may be determined by ownership inference, but it must comply with the program's public semantics.

For an inherited class, COLI MUST retain ownership of the complete derived value while borrowed base-class views remain live. An owning value of a base-class type MUST retain the actual derived value's destruction behavior. Destruction MUST preserve the derived-to-base cleanup order in Section 5.8.6; ending a base borrow MUST NOT independently destroy its subobject.

## 9.18. Copy and Clone

Use `.clone()` to request an independent value without a declaration attribute or generic bound. Evaluate the receiver exactly once. Clone the active enum payload, tuple members, aggregate fields and array elements recursively. Cloning a class creates a fresh identity. Each owner is destroyed exactly once. A handle such as a weak observer retains the identity of its target. A resource with a unique external owner requires an explicit duplication operation before its owner can be cloned.

`[Copy]` requests automatic independent assignment and requires copyable state. A redundant `.clone()` on a type marked `[Copy]` is valid and produces warning `W0001`. The legacy `[Clone]` spelling is accepted for migration and has no effect on assignment. Migrate old automatic copies to `[Copy]` or an explicit `.clone()`. See the [behavior contract](docs/semantics/behavior.md#independent-capabilities). COLI may elide physical copies only when all observations agree.

The application text type is `string`. The application array type is `Array<T>`. Binding an array preserves the sequence identity. `items.clone()` creates an independent sequence. The older `items.copy()` requires `T: Copy`. A writable index is a place for both field updates and mutable calls. In `items[index()].finish()`, evaluate the receiver and index once, check the bounds, then invoke the method on the element in storage. Read-only receivers retain their access restrictions.

## 9.19. Optimizer Restrictions

COLI must not perform an optimization if it violates:

- Lifetimes.
- Uniqueness of mutable access.
- The order of observable effects.
- Foreign ABI and resource contracts.
- Address stability where required.
- Destructor semantics.
- Thread safety.
- Type correctness.

**Safety and semantic equivalence take priority over optimization.**

---

# 10. Functions and Closures

## 10.1. Functions

Free function declarations require the `fn` keyword. Use `fn` for ordinary methods as described in Section 5.5. Result types use `: T` (`: async T` for a suspending function); an omitted result means unit, and ordinary value returns use explicit `return`. The former `-> T` spelling is deprecated.

Clust functions have statically determined argument and result types.

Functions may be:

- Ordinary functions.
- Generic functions.
- Asynchronous functions.
- Class methods.
- Interface methods.
- Associated functions.

Parameter semantics are integrated with COLI.

## 10.2. Closures

Clust supports anonymous functions and closures.

Developers are not required to explicitly specify how an external variable is captured.

Clust source code must not require a special `move` keyword for closures.

COLI automatically determines:

- Capture for reading.
- Capture with mutable access.
- Capture with ownership transfer.
- The lifetime of captured data.
- Whether a closure may escape the current scope.

Closures are written `(x: T) => R { ... }`; a closure that mutates captured state is written `var (x: T) => R { ... }`. The former `fn(...) -> T { ... }` closure form is deprecated.

The compiler chooses the corresponding read-only, mutable or consuming callable representation.

## 10.3. Mutable Closures

The type system must allow closures that require mutable access to be denoted.

This capability may use `var` semantics.

The exact syntax is not a fundamental part of the specification.

## 10.4. Closure Restrictions

The compiler must prevent:

- Capturing invalid references.
- Unsafe lifetime extension.
- Conflicting mutable captures.
- Using a resource whose ownership has already been transferred.
- Violating Send/Sync when moving a closure between threads.

---

# 11. Constants, Static Data, and Type Aliases

## 11.1. Const

`const` represents a constant value that must satisfy the corresponding constant evaluation constraints.

## 11.2. Static

**Status:** deferred. The current grammar has no `static` declaration.

`static` is a separate construct.

It is intended for static storage or corresponding long-lived data.

Clust must not merge `const` and `static` into a single semantic category.

The distinction between a constant value and a static object is fundamental.

Access to mutable static state must comply with Clust's ownership and thread-safety requirements.

## 11.3. Type

**Status:** deferred. The current grammar has no `type` alias declaration.

`type` defines a type alias.

An alias does not automatically create a new nominal type.

It must preserve the semantics of the original type, including generic parameters, ownership requirements, and effects.

---

# 12. Foreign Function Interface

## 12.1. ABI boundary

Clust applications MUST communicate with external libraries through FFI. The platform C ABI is the initial interoperable contract.

Use explicit native import and export declarations. ABI signatures MUST define value layout, pointer access, nullability, ownership transfer, resource release, callback lifetime and thread affinity where applicable. Foreign code cannot implicitly change COLI's owner or loan guarantees.

## 12.2. System operations in unsafe*

A raw pointer is a copyable, non-owning address. `*T` permits reading and `var *T` permits reading and writing. The permission belongs to the pointee. A `let` binding of type `var *T` can write through the pointer but cannot change the binding. Types may occur in declarations and signatures. Safe code may transport a pointer as an opaque value. A safe function MUST uphold its invariants for every input its callers can supply, including null or invalid addresses. It MUST NOT impose hidden pointer-validity requirements on a safe caller.

A synchronous free function with caller obligations uses `unsafe fn` or `pub unsafe fn`. An unsafe callable type such as `unsafe (var *i32) => ()` preserves this requirement. Its safety bit MUST match on assignment, parameter passing and return. A direct or indirect call requires an explicit unsafe block. An unsafe declaration does not authorize operations inside its body. A deferred task MUST NOT inherit a caller's permission.

The following operations require a lexical `unsafe* { ... }` block. The permission does not propagate into called functions, callbacks or nested function bodies. The block grants no access to private compiler intrinsics, and ordinary type, ownership, initialization and cleanup checks still apply.

| Operation | Contract |
| --- | --- |
| `&place`, `&var place` | Take the address of an initialized, addressable place. Mutable address formation requires write permission and exclusive access. Ordinary projections retain their bounds checks. |
| `*p`, `*p = value` | Read an initialized plain value or write a plain value through a writable pointer. Evaluate the destination once before the value. No implicit destruction or ownership transfer occurs. |
| `(*p).field`, `&var (*p).field` | Project a field of a C record in place. Field visibility and pointer permissions apply at every step. A store evaluates its address exactly once. |
| `p + n`, `p - n` | Offset by a `usize` count of pointee elements, retaining permissions. Stay within one allocation or one past its end, without address wrap. Never dereference a one-past pointer. |
| `p == q`, `p != q` | Compare addresses of the same pointer type. Equality establishes neither validity nor ownership. |
| `as` | Reinterpret plain or opaque pointers without upgrading read permission, or convert to/from `usize` or `isize`. Zero represents null. Integer conversion cannot create access rights, extend a lifetime or restore a freed allocation. |
| Foreign calls | Uphold the declared ABI, retention, access, failure and release contracts. A raw pointer passes as one address without an implicit length. |

Plain values include numeric scalars, `bool`, `char`, pointer values, nonempty fixed arrays of plain values and C records. A pointer may itself be a pointee, as in `var *var *u8`. A writable pointer slot preserves its stored pointer type when cast to another writable pointer slot. A read-only slot cannot grant additional write permissions through a cast. An opaque `*()` or `var *()` is a transport address. Dereference and element offsets require a concrete pointee.

The native generic bound `T: Plain` authorizes typed loads, stores, offsets and layout queries on `T`. It grants both copy capabilities. The compiler checks the bound during generic body analysis and again on concrete arguments. An ordinary `Copy` or `Clone` constraint alone does not establish a raw storage layout. Classes, application arrays, strings and values with destructors cannot satisfy `Plain`. A copy of a pointer preserves all lifetime and access obligations.

A `#[repr(C)] struct` is a nonempty, field-only, copyable record. Fields may be fixed-width signed or unsigned integers through 64 bits, `isize`, `usize`, `f32`, `f64`, pointers, nullable C callbacks, nonempty fixed arrays of admissible elements or other C records. Recursion requires indirection. Each field starts at the next offset aligned for its type in declaration order. Record alignment is the maximum field alignment. Round the final size up to that alignment, including padding in the array stride. Padding has no specified value. A record copy does not acquire ownership of pointees.

`size_of<T>()` and `align_of<T>()` yield the target size and alignment in bytes as `usize` for plain data. `offset_of<T>(field)` yields the byte offset of a visible named C record field. These queries require no unsafe permission. Use pointers to pass records to C. By-value aggregate ABI classification, unrestricted owned reads and writes through raw addresses and general thread-local declarations require separate contracts in the [runtime plan](docs/native-compiler-checkpoints.md#system-subset-and-runtime-port). The runtime exposes [scoped thread keys](docs/ffi.md#thread-local-storage) and [blocking synchronization](docs/ffi.md#scoped-monitors-and-wake-queues) through unsafe library calls. A raw address does not pin or retain its owner. The programmer MUST maintain a live, stable allocation, correct alignment, bounds, valid typed representations, permission and race freedom for each access. Conflicting loans, use after relocation or release, and duplicate release are invalid. Violating these obligations is undefined behavior. The compiler MUST preserve observable memory effects and MUST NOT infer disjointness from a raw pointer type. A raw address MUST NOT cross suspension or worker transfer without a verified retention and transfer contract.

Storage for owned values MUST track initialization separately from raw byte contents. The native `core.memory.OwnedSlots<T>` abstraction maintains a contiguous initialized prefix. Initialization consumes one value or returns it intact if the prefix is full. Taking or transferring the last element removes its previous owner. Destruction MUST retire a slot before invoking its destructor. After a first destructor fault the remaining live elements still require cleanup. A second fault during cleanup aborts. These rules do not make a managed `T` eligible for ordinary raw loads, stores or bytewise duplication.

The same scope authorizes scalar ABI calls and [synchronous byte buffer imports](docs/ffi.md#borrowed-byte-buffers). An imported C function may borrow the initialized bytes of an `Array<u8>` for the duration of a call. It MUST NOT retain the address, free or resize the allocation, or write through a read-only parameter. A `var` buffer permits in-place mutation within its length. The caller is responsible for the C implementation satisfying these conditions.

```clust
extern "C" fn abs(value: i32): i32;

fn main(): i32 {
    unsafe* { return abs(-7); }
}
```

### Atomic memory operations

An atomic operation requires a lexical `unsafe* { ... }` block. On the supported 64-bit targets its word type is `i32`, `u32`, `i64`, `u64`, `isize` or `usize`. The pointer determines the width and signedness of all value operands and the result. Loads accept either pointer permission. Updates require `var *T`. An order is a string literal checked at compile time. The allowed orders are listed below.

| Expression | Result | Allowed order |
| --- | --- | --- |
| `atomic_load(p, order)` | Observed word | `"relaxed"`, `"acquire"`, `"seq_cst"` |
| `atomic_store(p, value, order)` | Unit | `"relaxed"`, `"release"`, `"seq_cst"` |
| `atomic_exchange(p, value, order)` | Previous word | All five |
| `atomic_compare_exchange(p, expected, desired, success, failure)` | Observed word | All five for success, restricted failure order below |
| `atomic_fetch_add`, `atomic_fetch_sub`, `atomic_fetch_and`, `atomic_fetch_or`, `atomic_fetch_xor` with `(p, value, order)` | Previous word | All five |
| `atomic_fence(order)` | Unit | `"acquire"`, `"release"`, `"acq_rel"`, `"seq_cst"` |

Compare-exchange is strong. It stores `desired` exactly when the observed word equals `expected`. Failure is a load. Its order may always be `"relaxed"`. It may be `"acquire"` for acquire, acquire-release or sequentially consistent success, and `"seq_cst"` only for sequentially consistent success. Fetch arithmetic wraps modulo the word width even with checked arithmetic enabled.

Operations use LLVM system scope. Relaxed accesses preserve atomicity and per-location modification order. A release synchronizes with an acquire that reads from its release sequence. Acquire-release combines both effects. Sequentially consistent operations additionally participate in a single total order. Fences use the corresponding LLVM fence semantics. The compiler MUST preserve atomic effects even when a result is unused.

A null pointer or a pointer misaligned for the word raises a checked fault before access. The caller MUST supply live, initialized storage and maintain the required access rights. Concurrent conflicting accesses MUST use atomics of the same width on the same word or be ordered by synchronization. Atomic access does not extend an object's lifetime or authorize cross-task pointer retention.

## 12.3. Safety across the ABI

Clust-owned resources MUST use a matching release operation. Foreign retention and callback lifetimes require explicit contracts. No unwind may cross the C ABI. Ordinary failures are translated into defined status or result values, and an unsupported failure path must fail closed.

A value of type `extern "C" (A, B) => R` is one nullable function pointer on the supported 64-bit targets. It carries no Clust environment, fault pointer or implicit buffer length. The native subset accepts raw pointers, 32- and 64-bit integers, `isize` and `usize` as arguments and results. The unit result maps to C `void`. Parameters pass by value. These signatures are synchronous and invariant, including integer signedness and pointer permissions. With a C callback type as context, `null` denotes the missing entry and a matching C import or export denotes its platform symbol. A Clust callable, including a noncapturing lambda or an `unsafe fn`, cannot implicitly acquire this ABI.

Callback equality and invocation require `unsafe*`. A null invocation raises a checked fault before dispatch. Cleanup follows the ordinary Clust fault path. A fault that reaches a C export aborts after cleanup. The caller MUST ensure the code and context remain live throughout the call and that the callback runs on an authorized thread. A C callback cannot suspend, unwind across the boundary or retain an unverified loan.

A foreign runtime may retain a borrowed callback registration only under an explicit lifetime and thread contract. The registration, code, arguments and result storage MUST outlive the final invocation and any cleanup on failure. The runtime MUST provide a completion boundary that discharges the loan. A yield, timer request or successful worker start cannot discharge it. Each callback invocation remains synchronous.

Classes, generic instances, captured closures and task frames have private implementation layouts unless an explicit stable ABI record is declared and verified.

## 12.4. Temporary Rust bootstrap

Only compiler-selected bundled std sources may use the legacy Rust adapter before the standard library migration is complete. Applications MUST use the same explicit FFI boundary for Rust libraries as for other languages.

See [FFI](docs/ffi.md) for implemented signatures and [the historical Rust integration record](docs/rust-interop.md) for the retired implementation.

---

# 13. Standard Library and Ecosystem

## 13.1. Standard library

Clust MUST provide a mature standard library for portable application development. Its APIs use Clust ownership, mutation, errors and async effects. Required areas include collections, strings and Unicode, formatting, time, files, streams, networking, processes, synchronization, task management, testing and audited FFI wrappers.

## 13.2. Bootstrap and migration

Existing Rust integrations MAY be used temporarily only for bundled std implementation. Each dependency must have a documented owner and replacement plan. Once the standard library satisfies its conformance and performance gates, its Rust-backed implementations must be migrated to Clust. Necessary platform calls remain behind explicit FFI contracts.

The [standard library release gate](docs/language-transition.md#standard-library-release-gate) defines application and portability validation.

---

# 14. Async Effects and Native Continuations

## 14.1. Function effect

Async is a function result effect. Named functions and methods declare results with `: T`, `: async T` or `: async` for unit. A lambda type uses `(T) => async R`; `var (T) => async R` requires exclusive invocation access to mutable captured state.

```clust
use core.time.{sleep};

fn compute(value: i32): async i32 {
    sleep(1);
    return value * 2;
}

fn main(): async i32 {
    return compute(21);
}
```

Ordinary calls produce their logical result in source order. Suspension effects propagate transitively through checked call entries. There is no await operator. A synchronous exported contract must not silently acquire a suspension effect.

## 14.2. Native execution

Clust owns its continuation protocol, task lifecycle, scheduling and cancellation semantics. Linux async I/O MUST prefer io_uring and fall back to epoll when required capabilities or permissions are unavailable. Other supported platforms must use their native completion or readiness mechanisms, including kqueue on macOS/BSD and IOCP on Windows.

## 14.3. COLI and async

At each suspension boundary COLI must determine live values, active loans, owner affinity, cleanup obligations and transfer eligibility. A worker may steal a task only when its complete frame and reachable captures can safely move. Foreign buffers remain owned until terminal completion. Cancellation must execute the original explicit cleanup obligations exactly once.

The [native continuation guide](docs/native-continuations.md) describes the implemented subset and [language transition](docs/language-transition.md) defines the remaining delivery gates.

---

# 15. Concurrency and Multithreading

## 15.1. General Principle

Multithreading must be an integral part of Clust.

Developers must not be required to write substantially more complex code for safe interaction between threads.

At the same time, Clust must not hide the fundamental restrictions of concurrent access.

## 15.2. Core Primitives

Clust's public model of safe concurrency is built around three primary abstractions:

**Channel** — transfer of messages and values.

**Actor** — isolated state and sequential message processing.

**Mutex** — synchronized exclusive access to shared state.

Other concurrency abstractions may be implemented in Clust's standard library.

## 15.3. Channel

A channel provides communication between tasks or threads.

COLI must infer correct ownership transfer when values are sent.

Developers must not be required to specify move manually for ordinary message passing.

A channel must support the corresponding safe send, receive, and termination operations.

The specific API is defined separately.

## 15.4. Actor

An Actor encapsulates mutable state and provides access through messages or corresponding operations.

During ordinary message processing, the actor's state must be isolated from conflicting external mutations.

The Actor model must support the native scheduler and structured task lifecycle.

The actor lifecycle, processing order, termination, and failure behavior must be explicitly defined.

## 15.5. Mutex

A Mutex provides safe exclusive access to shared state.

Clust must provide a minimal way to use it.

The compiler must correctly constrain the lock's lifetime.

The guard must not be released unsafely before data access is complete.

Asynchronous code must account for restrictions on holding locks across suspension.

## 15.6. Threads and Tasks

Clust must support actual parallel execution on multiple threads.

The native scheduler must use verified task mobility and ownership transfer when distributing work across threads.

The compiler must check whether values may be transferred between threads.

COLI must establish equivalent transfer and shared-access guarantees independently of backend representation.

A child may use linked class objects from its parent when COLI proves that the owners stay live, access permissions hold, and no conflicting operation can run before the child finishes. The child sees the original identities. Completed mutations are visible after the wait. The proof must cover cancellation and failure as well as normal return. A scoped transfer grants no permission to share mutable state concurrently or migrate the frame to another thread.

A parent may work, suspend and start additional linked children before waiting. Several tasks may read the same object. A write requires exclusive access to every path it can affect. Different fields of one object may be updated concurrently when the compiler proves the paths independent, including through stored references. Different field names alone do not prove independence.

Each linked child must have a matching `join()` or `cancel()` on every normal path from publication to scope exit. A wait releases only that child's access. Check each new access against all remaining children and all possible origins. On failure or cancellation, finish cleanup of all live linked children before releasing their owners.

A spawned task owns a child cancellation scope. Its result MUST NOT become observable through `join()` before all of its descendants have terminated and performed their cleanup. Completing a task requests cancellation of its remaining unjoined descendants. Explicit cancellation consumes the task handle and waits for termination; destroying an unjoined handle requests cancellation without blocking the current phase. The root must drain all remaining owned work before process completion.

Every suspending I/O request associated with a task MUST retain its descriptor, address and buffer until the driver reports terminal completion. Cancellation must target only the affected task subtree and must not cancel unrelated requests. A cancelled readiness request may return immediately when the kernel no longer references its resources; a completion-based driver must await the original terminal completion, even if a separate cancellation acknowledgement has arrived. A successful descriptor acquisition that races with cancellation must either be transferred to a live owner or closed exactly once. Completed external side effects are not rolled back by cancellation.

## 15.7. Shared Memory

Mutable memory may be shared between multiple threads only through provably safe mechanisms.

Ordinary safe Clust code must not be able to create a data race.

COLI must account for thread boundaries when analyzing ownership, aliasing, and lifetimes.

## 15.8. Concurrency Performance

Clust must not automatically turn every shared object into Arc<Mutex<T>>.

The compiler must choose the minimum sufficient mechanism.

If only ownership transfer is required between tasks, adding shared ownership should preferably be avoided.

If only single-threaded execution is required, atomic synchronization should not be added unnecessarily.

---

# 16. Compiler Architecture

## 16.1. Main Subsystems

The following structure is recommended:

```text
Clust Compiler
│
├── Source Management
├── Lexer / Parser
├── AST
├── Module & Name Resolution
├── Type System
├── Foreign ABI Resolver
├── Interface / Trait Solver
├── Semantic HIR
├── COLI Analysis
│   ├── Ownership Analysis
│   ├── Aliasing Analysis
│   ├── Lifetime Analysis
│   ├── Effect Analysis
│   ├── Escape Analysis
│   └── Allocation Planning
├── Lowered MIR
├── Native Code Generation
├── Diagnostics & Source Maps
└── Object Emission & Linking
```

These are architectural responsibilities, not mandatory software module names.

## 16.2. AST

The AST represents the source structure of Clust.

Final decisions about ownership or object placement should not be made at this stage.

## 16.3. HIR

The HIR represents the semantically resolved program.

It must contain:

- Type identities.
- Resolved class hierarchies, subtype conversions, base subobjects, override contracts, and class dispatch requirements.
- Resolved symbols.
- Generic constraints.
- Interface implementations.
- Method resolution results.
- Access semantics.
- Foreign ABI signatures and resource contracts.

## 16.4. Effect Analysis

The compiler must be able to determine or account for the effects of operations on data.

In particular:

- Read.
- Write.
- Consume.
- Escape.
- Capture.
- Return dependency.
- Shared access.
- Synchronization requirements.

These effects may be part of the internal model rather than user-facing syntax.

## 16.5. MIR

The MIR must be expressive enough for control flow, ownership, and lifetime analysis.

It must support:

- Branches.
- Loops.
- Temporary values.
- Function calls.
- Data transfers.
- Destruction points.
- Class upcasts, complete-receiver dispatch, polymorphic ownership, and complete-object cleanup ordering.
- Closures.
- Async state.
- Objects with dynamic representations.

COLI must not be built solely on local syntactic analysis of individual expressions.

## 16.6. Code generation

The production backend lowers verified operations and concrete representations to LLVM IR. The current implementation emits textual LLVM IR and uses an external Clang to optimize, generate native objects and link. Embedding LLVM as a library is a later goal. The bootstrap emitter produces Rust for programs outside LLVM coverage and must satisfy the Rust toolchain's constraints; it is removed at the final checkpoint.

## 16.7. Result validation

Clust must verify ownership, lifetime, representation and cleanup independently of the selected backend. Every selected plan must preserve observable behavior on success, failure and cancellation. When generating Rust, validate the emitted program with rustc as an additional backend check.

## 16.8. Diagnostics

Errors must point to the original Clust code.

Users must not be required to constantly interpret errors referring only to generated Rust files.

The compiler must preserve source mappings.

Diagnostics must explain:

- Which requirement was violated.
- Where the conflict arose.
- Why types or lifetimes are incompatible.
- Which Clust, foreign ABI or backend requirement caused the issue.
- Which safe actions are available to the developer.

---

# 17. Performance

## 17.1. Target Level

Within the safety contract, prioritize application runtime and measure memory cost alongside it. Compare throughput, latency, allocation and retained bytes with equivalent hand-optimized Rust. This is a development goal, not a guarantee for every expression.

The initial release acceptance ceiling is 1.50 times Clust build time with PURO disabled and 1.50 times equivalent Rust build time where available. Apply the [measurement protocol](docs/native-compiler-checkpoints.md#build-time-and-code-size-budget) separately to clean and incremental builds. Reduce overhead toward parity after establishing useful runtime gains.

## 17.2. Zero-Cost Abstractions

Clust must aim to eliminate additional overhead for high-level abstractions when they can be resolved statically.

In particular:

- Class methods are not required to have a vtable.
- Class inheritance uses embedded base state; class-polymorphic calls may become direct calls when the actual target is proven without changing dispatch behavior.
- Known interface receivers support static specialization.
- Local objects are not required to be allocated on the heap.
- Closures are not required to have heap allocation.
- Shared ownership must not be added unnecessarily.
- Large objects must not be copied implicitly.

## 17.3. Permitted Overhead

Some capabilities inherently require additional mechanisms:

- Dynamic dispatch.
- Owning polymorphic class representations when complete derived values escape through a base type.
- Shared ownership.
- Weak references.
- Dynamic data structures.
- Synchronization.
- Asynchronous execution.
- Stable address identity.

The compiler must minimize overhead, but is not required to make these mechanisms free.

## 17.4. Choosing between Static and Dynamic Code

Static specialization may improve call performance while increasing generated code size.

Dynamic dispatch may reduce machine code duplication while introducing indirect calls.

The language must preserve an explicit semantic distinction between ordinary interfaces and `dyn`. Class types provide subtype polymorphism without a `dyn` marker; optimizing those calls into static code MUST preserve the actual object's applicable override.

## 17.5. Performance Monitoring

Clust development must include comparative benchmarks.

Required categories:

- Object creation and destruction.
- Argument passing.
- Container operations.
- Interface calls.
- Closures.
- Async calls and suspension.
- Channels.
- Mutexes.
- Actors.
- Multithreaded computation.
- Foreign ABI calls.
- Object placement.
- Conversions and adapters.

Compare execution and compilation with equivalent hand-optimized Rust. The [application performance experiment](docs/language-transition.md#application-performance-experiment) defines the end-to-end workload, build metrics and controlled planner comparisons.

---

# 18. Safety and Correctness Guarantees

## 18.1. Safe by Default

Ordinary Clust operations must be memory-safe. Calls through the FFI follow Section 12: their unverified external safety preconditions remain the caller's responsibility. A Clust unsafe scope carries no proof of foreign preconditions.

Unsafe Rust must not be introduced silently to speed up a user program without rigorously proven invariants.

## 18.2. Correctness Goes beyond Successful Compilation

Every backend must preserve the observable behavior of the original Clust program.

## 18.3. Errors Instead of Dangerous Heuristics

For ordinary Clust operations, if the compiler cannot prove safety, it must not arbitrarily assume it. Foreign calls are an explicit contract boundary under Section 12; their acceptance is not a proof of safety.

The options are:

- A correct conservative implementation, if permitted by the semantics.
- A diagnostic error.

Arbitrary cloning, memory leaks, or unsafe pointers must not be applied automatically as a universal solution to conflicts.

## 18.4. Validation

The following are required:

- Unit tests.
- Integration tests.
- Compile-pass tests.
- Compile-fail tests.
- Ownership tests.
- Lifetime tests.
- Concurrency tests.
- Foreign ABI import/export tests.
- Differential tests against equivalent Rust programs.
- Regression tests.

Particular attention must be paid to branches, loops, aliasing, resource destruction, and asynchronous execution.

---

# 19. Development Tools

Clust must provide high-quality development support.

Strategic requirements:

- Clear diagnostics.
- Source locations.
- Incremental compilation.
- Build and link Clust applications with declared foreign libraries.
- Inspect inferred ownership, effects and representation choices.
- IDE support.
- Autocompletion.
- Go to definition.
- Find usages.
- Type checking before a full build.

Specific implementation tools and protocols may change.

An important principle: users must primarily work with Clust sources rather than temporary Rust files.

---

# 20. Key Language Invariants

The following invariants take priority over the convenience of a particular implementation.

1. **Clust programs compile to native artifacts through a verified backend.**

2. **Clust targets direct native compilation and may reuse an existing machine-code generator.**

3. **Every Clust type must have a correct backend representation.**

4. **Class does not imply mandatory heap allocation.**

5. **An interface contains only methods.**

6. **Interface dispatch is inferred from type flow.**

7. **A single interface spelling covers both statically specialized and runtime-selected receivers.**

8. **Methods do not require fn.**

9. **An instance method receiver uses self or var self; a new constructor has an implicit initialization receiver.**

10. **The override and virtual keywords are absent; compatible inherited methods override automatically and preserve class-polymorphic dispatch.**

11. **All declarations are private by default, except interface methods and new constructors.**

12. **Public declarations use pub unless their construct is implicitly public.**

13. **Interface implementation methods in classes require pub.**

14. **Class methods may reside inside the class or in a separate implementation.**

15. **Interface implementations satisfy Clust coherence rules and the requirements of the chosen backend.**

16. **COLI infers low-level ownership and borrowing.**

17. **Ordinary Clust code does not require explicit move, &T, &mut T, or lifetime annotations.**

18. **`var` requires exclusive access during mutation. COLI may allow promotion of an initialized local owner. Read-only parameters cannot be promoted.**

19. **The compiler must not implicitly clone arbitrary non-Copy values.**

20. **Weak references do not own objects.**

21. **The compiler selects stack, task stack, arena, region or heap storage when safe and beneficial.**

22. **Heap allocation remains the conservative fallback for escaping or independently released objects.**

23. **Const and static have different semantic purposes.**

24. **Type denotes a type alias.**

25. **Closures do not require explicit move for capture.**

26. **Async is a result effect. Ordinary calls suspend and resume without await.**

27. **The native scheduler selects platform I/O drivers and owns task lifecycle and cancellation.**

28. **The primary concurrency abstractions are Channel, Actor, and Mutex.**

29. **Clust applications use explicit FFI for foreign libraries.**

30. **Bundled std is implemented in Clust after its bootstrap migration.**

31. **Safety and correctness take priority over performance.**

32. **Equivalent Rust performance is the primary comparison target.**

33. **A class may inherit from one direct base class and implement multiple interfaces.**

34. **A derived class is usable wherever its base class is expected; overridable calls select the actual object's most-derived implementation without requiring dyn.**

35. **Borrowed and owning base-class values preserve the complete object's identity, derived state, dispatch, and destruction behavior without slicing.**

36. **Inherited state, interface contracts, and destruction order must be preserved by every backend.**

37. **New is always-public constructor syntax sugar; successful construction yields a fully initialized instance.**

38. **Raw memory operations require explicit `unsafe*` scopes. Safe APIs must encapsulate their validity obligations.**

39. **Application source has no explicit COLI views. Copy governs assignment across all aggregate kinds.**

---

# 21. What Is outside the Fundamental Specification

The following elements may change without changing the language's architectural philosophy:

- Code formatting.
- Library function names.
- Container method names.
- Most syntactic sugar rules.
- Literal declaration syntax.
- Specific names of internal compiler modules.
- CLI command names.
- The user-facing manifest format.
- Adaptation library names.
- The exact location of generated Rust files.
- The internal structure of Rust codegen.
- The choice of parser implementation libraries.
- Diagnostic code names.
- Caching strategy.
- The specific organization of runtime wrappers.

Such changes must not require revising the fundamental rules of ownership, types, safety, and compatibility.

---

# 22. Open Architectural Questions

Some questions must be resolved by separate specifications.

They are deliberately not settled prematurely.

## 22.1. COLI

The following require definitive formalization:

- Transfer of responsibility for destruction.
- Interprocedural effect analysis.
- Behavior in branches and loops.
- Relationships between unique access and logical object identity.
- Rules for graphs with complex ownership.
- The exact heap contract.
- Polymorphic class-value and owning dyn representations, preserving the complete-object contracts in Section 5.8.
- Pin support.
- Resource behavior when async tasks are cancelled.
- Correct interaction with Rust interior mutability.

## 22.2. Type System

The following must be defined:

- The complete semantics of generic parameter inference.
- Ways to express associated types.
- GAT representation.
- Method conflict resolution rules.
- Whether implementation specialization is permitted.
- Representation of types with nonstandard layouts.
- The final syntax of base-qualified calls and metadata for inherited APIs, within the semantics fixed by Section 5.8.
- Implicit constructor generation, constructor overload resolution, and fallible construction, within the guarantees fixed by Section 5.6.

## 22.3. Foreign ABI Interoperability

The following must be chosen:

- A mechanism for publishing explicit layout and symbol metadata.
- Target-specific calling conventions and platform support.
- Ownership transfer and allocator/release contracts.
- Callback lifetimes, thread affinity and cancellation behavior.
- Failure translation without foreign unwinding.

## 22.4. Concurrency

The following require clarification:

- The Actor lifecycle.
- Explicit lexical task groups and aggregation of unjoined child failures.
- Interaction between channels and ownership.
- Error behavior.
- Cancellation of noncooperative computation and additional platform operations.
- The semantics of automatically selecting single-threaded or multithreaded execution.

Solutions to these questions must comply with the fundamental invariants.

---

# 23. Development Strategy

Clust development follows a single plan: the [native compiler checkpoints](docs/native-compiler-checkpoints.md). It records what is implemented, the remaining checkpoints and the evidence required to close each one. Earlier phase lists in the [language transition](docs/language-transition.md) and the [native compiler plan](docs/native-compiler-plan.md) are historical.

Alongside the migration, demonstrate direct native compilation on the [HTTP and database workload](docs/language-transition.md#application-performance-experiment). Establish a rules-based baseline before evaluating learned plan selection.

The [implementation status](docs/implementation-status.md) records tested capabilities. The [stage-one checklist](docs/stage-1.md) and [historical MVP decisions](docs/mvp-decisions.md) remain references for unaffected semantic contracts. Optimizations must preserve observable cleanup and ownership behavior.

---

# 24. Working Rules for AI Agents and Developers

The following instructions are mandatory when designing and implementing Clust.

## 24.1. Specification Takes Priority

Before changing the compiler, identify which fundamental principles are affected.

Language semantics must not be changed merely to simplify the current implementation.

If the existing architecture cannot satisfy a requirement, first identify the technical cause and possible ways to address it.

## 24.2. Keep Ownership Complexity in COLI

If an operation requires explicit borrowing, ownership transfer, or a lifetime annotation at the backend boundary, first investigate whether COLI can infer it statically.

Introducing new user-facing syntax for manual memory management is considered only when automatic inference is insufficient and correct semantics cannot be ensured without an explicit constraint.

## 24.3. Build Verified Runtime and Library Mechanisms

Implement the native scheduler, allocation mechanisms and standard-library abstractions using the existing Clust semantic contracts. During bootstrap, use audited foreign or Rust implementation primitives where necessary. Keep platform dependencies behind explicit boundaries and port std logic to Clust after its conformance gates.

## 24.4. Every Optimization Must Be Verifiable

An optimization must have:

1. A clearly described transformation.
2. Provable preconditions.
3. Preservation of semantics.
4. Positive and negative tests.
5. A comparative benchmark, when necessary.

## 24.5. Distinguish Missing Implementation from Invalid Source

Compare proposed behavior with Clust's own semantic model and the approved language transition.

Distinguish between:

- Semantically prohibited behavior.
- Permitted behavior that is not yet implemented.
- Behavior requiring an explicit FFI adapter.
- Behavior requiring a specification change.

## 24.6. Do Not Invent New Language Rules Unnecessarily

When a new task arises, first try to express it through:

- Class.
- Interface.
- Generics.
- Dyn.
- Methods.
- COLI.
- Existing Clust runtime and library mechanisms.

Adding a new fundamental language construct must be justified.

## 24.7. When Changing the Architecture

Every significant change must be accompanied by:

- A description of the problem.
- Current behavior.
- Proposed behavior.
- The impact on COLI.
- The impact on the foreign ABI and bootstrap dependencies.
- The impact on performance.
- The impact on compatibility.
- A testing plan.
- A decision on whether this document needs to change.

---

# 25. Clust Success Criteria

The project can be considered to be achieving its primary goal if a developer can:

1. Create typed application programs without manual Rust borrow/move/lifetime annotations.

2. Use class subtyping and interface-based generic abstractions, with direct calls whenever the compiler can prove the applicable implementation.

3. Create complex data structures with correct ownership.

4. Work with a mature Clust standard library and explicit foreign ABI imports.

5. Use async result effects, structured tasks and multithreading with minimal syntax.

6. Build a native executable directly from checked Clust representations.

7. Understand the causes of ownership errors from Clust diagnostics.

8. Inspect the compiler's decisions about memory and dispatch.

9. Integrate external libraries through their explicit native ABI.

10. Match a hand-optimized Rust application in throughput, p99 latency and memory use, including after extracting helpers for readability. Meet the clean and incremental build limits in Section 17.1.

---

# 26. Final Architectural Statement

Clust defines its own language semantics, standard library and runtime. Rust is the compiler's implementation language and the baseline for performance comparisons; the production backend is LLVM.

Clust provides:

- A more compact application-level type model.
- Classes with single inheritance and class polymorphism, alongside interfaces.
- Minimal user code.
- Automatic ownership and lifetime inference.
- Automatic data placement planning.
- Explicit foreign ABI integration.
- Native concurrency abstractions.
- Development convenience without mandatory manual memory management.

**Clust's fundamental goal is safe, efficient native applications with automatic ownership, lifetime, placement and concurrency analysis.**

This goal must guide all subsequent architectural decisions in the project.
