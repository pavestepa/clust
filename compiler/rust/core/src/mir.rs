//! Explicit control-flow representation. Every fallible operation has a panic edge.
//! Current lowering admits Copy values; ownership operations are added only with checking.
use crate::hir::{self as h, Type, Value};
use clust_frontend::source::Span;
mod borrow_check;
pub(crate) use borrow_check::check as p9_loans;
pub(crate) mod calls;
pub(crate) use borrow_check::provenance;
pub mod cleanup;
pub mod coli;
pub mod copy_in_out;
pub mod dataflow;
pub mod disjoint;
mod drop_borrows;
pub mod drop_plan;
pub mod drop_state;
pub mod effects;
pub mod exclusivity;
pub(crate) mod field_paths;
pub mod initialization;
pub mod interpret;
pub mod loans;
mod lower;
pub(crate) mod objects;
mod reachability;
pub mod returns;
pub mod storage_writes;
pub mod suspension;
pub mod verify;
pub use lower::lower;
pub type BlockId = usize;
pub type LocalId = usize;
#[derive(Clone, Debug)]
pub struct Program {
    pub explicit_copies: Vec<Type>,
    pub classes: h::Classes,
    pub destructors: drop_plan::Destructors,
    pub functions: Vec<Function>,
    pub main: Option<usize>,
}
#[derive(Clone, Debug)]
pub struct Function {
    pub async_effect: bool,
    pub foreign_import: Option<h::ForeignImport>,
    pub c_export: Option<String>,
    pub drop_reads: std::collections::BTreeSet<LocalId>,
    pub storage_writes: std::sync::Arc<Vec<storage_writes::Contract>>,
    pub result_view: Option<returns::Contract>,
    pub classes: std::sync::Arc<h::Classes>,
    pub cleanup: cleanup::Plan,
    pub name: String,
    pub parameters: Vec<LocalId>,
    pub locals: Vec<h::Local>,
    pub result: Type,
    pub blocks: Vec<Block>,
    pub entry: BlockId,
    pub span: Span,
}
#[derive(Clone, Debug)]
pub struct Block {
    pub terminator: Terminator,
    pub span: Span,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub struct Place {
    pub local: LocalId,
    pub projections: Vec<Projection>,
}
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Projection {
    Dereference,
    Field(usize),
    Variant(usize),
    Index(LocalId),
    ConstantIndex(u64),
}
#[derive(Clone, Debug)]
pub enum Operand {
    Address(Place),
    Constant(Value),
    Local(LocalId),
}
#[derive(Clone, Debug)]
pub enum Operation {
    StorageView {
        arguments: Vec<Operand>,
        contract: returns::Contract,
    },
    StoreView(Place),
    LoadView(Place),
    CallStorage {
        function: usize,
        arguments: Vec<Operand>,
        contract: returns::StorageContract,
    },
    CallView {
        function: usize,
        arguments: Vec<Operand>,
        contract: returns::Contract,
    },
    Identity(Place, Place),
    AllocateClass(String),
    CompleteClass(Operand),
    Borrow(Place),
    CapturePlace(Place),
    Copy(Place),
    Move(Place),
    Use(Operand),
    Unary(&'static str, Operand),
    Binary(&'static str, Operand, Operand),
    Cast(Operand, Type),
    Aggregate(Vec<Operand>),
    Enum(usize, Vec<Operand>),
    Tag(Operand),
    TagPlace(Place),
    Call(usize, Vec<Operand>),
    Spawn(usize, Vec<Operand>),
    CallIndirect(Operand, Vec<Operand>, h::CallContract),
}
#[derive(Clone, Debug)]
pub enum Terminator {
    EndStorage {
        locals: Vec<LocalId>,
        next: BlockId,
    },
    Evaluate {
        operation: Operation,
        destination: Place,
        next: BlockId,
        unwind: BlockId,
    },
    CheckPlace {
        place: Place,
        next: BlockId,
        unwind: BlockId,
    },
    Goto(BlockId),
    Branch {
        condition: Operand,
        yes: BlockId,
        no: BlockId,
    },
    Return(Operand),
    ResumePanic,
    Unreachable,
}
impl Place {
    pub fn local(local: LocalId) -> Self {
        Self {
            local,
            projections: Vec::new(),
        }
    }
}
impl Terminator {
    pub fn successors(&self) -> Vec<BlockId> {
        match self {
            Self::Evaluate { next, unwind, .. } | Self::CheckPlace { next, unwind, .. } => {
                vec![*next, *unwind]
            }
            Self::Goto(next) | Self::EndStorage { next, .. } => vec![*next],
            Self::Branch { yes, no, .. } => vec![*yes, *no],
            _ => vec![],
        }
    }
}

impl Function {
    /// Resolve the element from the bundled vector's owned buffer layout.
    pub(crate) fn vector_element(&self, local: LocalId) -> Option<&Type> {
        let receiver = &self.locals.get(local)?.ty;

        if !matches!(receiver, Type::Class { name, .. } if name.starts_with("$core_vec<")) {
            return None;
        }
        let buffer = &self.classes.get(&receiver.class_key())?.fields.first()?.ty;
        let Type::Record { fields, .. } = buffer else {
            return None;
        };
        let Type::Record { fields, .. } = &fields.first()?.ty else {
            return None;
        };
        let Type::Pointer { pointee, .. } = &fields.first()?.ty else {
            return None;
        };
        Some(pointee)
    }

    pub(crate) fn byte_buffer(&self, local: LocalId) -> bool {
        self.locals[local].view.is_some()
            && matches!(
                self.vector_element(local),
                Some(Type::Integer(clust_semantics::IntegerType::U8))
            )
    }
}

/// Print exclusive wall times for the parts of a compiler pass when requested.
pub(crate) struct Timings(Option<std::time::Instant>);

impl Timings {
    pub(crate) fn start() -> Self {
        Self(std::env::var_os("CLUST_COMPILER_TIMINGS").map(|_| std::time::Instant::now()))
    }

    pub(crate) fn mark(&mut self, phase: &str) {
        if let Some(started) = &mut self.0 {
            eprintln!("Clust compiler:   {phase} {:?}", started.elapsed());
            *started = std::time::Instant::now();
        }
    }
}
