// Recursive target layouts come from the frozen compiler's public HIR API.
use super::{take, word, IntegerType};
use clust_core::hir::{RecordField, Type, Variant, VariantShape};
use clust_frontend::source::SourceId;

fn fields(data: &mut &[u8]) -> Vec<Type> {
    (0..word(data)).map(|_| ty(data)).collect()
}

fn ty(data: &mut &[u8]) -> Type {
    let [tag] = take(data);
    match tag {
        0..=11 => Type::Integer(IntegerType::ALL[tag as usize]),
        12 => Type::Unit,
        13 => Type::Bool,
        14 => Type::Char,
        15 => Type::F32,
        16 => Type::F64,
        17 => Type::Str,
        18 => Type::Pointer {
            mutable: false,
            pointee: Box::new(Type::Unit),
        },
        19 => Type::Function {
            unsafe_: false,
            async_effect: false,
            mutable_receiver: false,
            parameters: vec![],
            result: Box::new(Type::Unit),
            contract: None,
        },
        20 => Type::Class {
            name: "C".into(),
            copy: false,
            storage: None,
        },
        21 => Type::Task(Box::new(Type::Unit)),
        22 => Type::StoredView(Box::new(Type::Bool)),
        23 => Type::Tuple(fields(data)),
        24 => {
            let count = u64::from_le_bytes(take(data));
            Type::Array(Box::new(ty(data)), count)
        }
        25 => Type::Record {
            name: "R".into(),
            copy: false,
            fields: fields(data)
                .into_iter()
                .enumerate()
                .map(|(i, ty)| RecordField {
                    name: format!("f{i}"),
                    ty,
                    private: false,
                    source: SourceId(0),
                })
                .collect(),
        },
        26 => Type::Enum {
            name: "E".into(),
            copy: false,
            variants: (0..word(data))
                .map(|i| Variant {
                    name: format!("V{i}"),
                    fields: fields(data),
                    shape: VariantShape::Tuple,
                })
                .collect(),
        },
        _ => unreachable!(),
    }
}

pub(super) fn check(data: &mut &[u8], out: &mut Vec<u8>) {
    match clust_core::layout::layout(&ty(data)) {
        Ok(layout) => {
            out.push(0);
            out.extend(layout.size().to_le_bytes());
            out.extend(layout.align().to_le_bytes());
        }
        Err(message) => {
            out.push(1);
            out.extend((message.len() as u16).to_le_bytes());
            out.extend(message.as_bytes());
        }
    }
}
