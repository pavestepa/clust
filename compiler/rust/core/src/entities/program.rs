use super::*;
#[derive(Clone, Debug)]
pub struct Program {
    pub warnings: Vec<clust_frontend::source::Diagnostic>,
    pub explicit_copies: Vec<Type>,
    pub classes: Classes,
    pub functions: Vec<Function>,
    pub main: Option<FunctionId>,
}
#[derive(Clone, Debug)]
pub struct Function {
    pub async_effect: bool,
    pub foreign_import: Option<ForeignImport>,
    pub c_export: Option<String>,
    pub storage_writes: crate::mir::storage_writes::Contract,
    pub result_view: Option<crate::mir::returns::Contract>,
    pub name: String,
    pub parameters: Vec<LocalId>,
    pub locals: Vec<Local>,
    pub result: Type,
    pub body: Block,
    pub span: Span,
}

#[derive(Clone, Debug)]
pub struct ForeignImport {
    pub abi: ForeignAbi,
    pub path: String,
    pub unsafe_: bool,
    pub safety: Option<String>,
}
#[derive(Clone, Debug)]
pub enum ForeignAbi {
    Rust,
    C { library: Option<String> },
}
impl ForeignImport {
    pub fn valid_c_symbol(symbol: &str) -> bool {
        let mut chars = symbol.chars();
        chars
            .next()
            .is_some_and(|ch| ch.is_ascii_alphabetic() || ch == '_')
            && chars.all(|ch| ch.is_ascii_alphanumeric() || ch == '_')
    }

    pub fn valid_path(&self) -> bool {
        (!matches!(self.abi, ForeignAbi::C { .. }) || !self.path.contains('.'))
            && !self.path.is_empty()
            && self.path.split('.').all(|part| {
                let mut chars = part.chars();
                chars
                    .next()
                    .is_some_and(|ch| ch.is_ascii_alphabetic() || ch == '_')
                    && chars.all(|ch| ch.is_ascii_alphanumeric() || ch == '_')
            })
    }
    pub fn scalar(ty: &Type) -> bool {
        matches!(
            ty,
            Type::Unit
                | Type::Bool
                | Type::Char
                | Type::Integer(_)
                | Type::F32
                | Type::F64
                | Type::Str
        )
    }

    pub fn valid_type(&self, ty: &Type, result: bool) -> bool {
        match self.abi {
            ForeignAbi::Rust => Self::scalar(ty),
            ForeignAbi::C { .. } => Self::c_value(ty, result),
        }
    }

    pub fn c_value(ty: &Type, unit: bool) -> bool {
        match ty {
            Type::Unit => unit,
            Type::Bool | Type::F32 | Type::F64 => true,
            Type::Integer(integer) => !matches!(integer, IntegerType::I128 | IntegerType::U128),
            Type::Pointer { pointee, .. } => Self::c_value(pointee, false),
            _ => false,
        }
    }
}
#[derive(Clone, Debug)]
pub struct Local {
    pub view: Option<crate::mir::loans::Access>,
    pub name: String,
    pub ty: Type,
    pub mutable: bool,
    pub span: Span,
}
