use core.string.String;
// Layout projection of HIR types for the 64-bit target. Handle layouts
// do not descend into recursive definitions. Enum children are tuples.
use crate.layout.{Layout,compound};
use crate.integer.width;

pub enum Shape {
    Integer(u8), Unit, Bool, Char, F32, F64, Str, Pointer, Function,
    Class, Task, StoredView, Tuple, FixedArray(u64), Record, Enum,
}

pub class TypeLayout {
    pub shape: Shape;
    pub fields: Array<TypeLayout>;
    new(shape: Shape, fields: Array<TypeLayout>) {
        self.shape = shape;
        self.fields = fields;
    }

    fn aggregate(self, tagged: bool, message: str, var errors: Array<String>): Layout {
        var fields: Array<Layout> = [];
        var i: usize = 0;
        while i < self.fields.len() {
            let child = self.fields[i].resolve(errors);
            if errors.len() > 0 { return Layout.new(0,1); }
            fields.push(child);
            i += 1;
        }
        let result = compound(fields,tagged);
        if result.layout.error == 4 { errors.push(String.new("invalid enum layout: TooManyVariants")); }
        else if result.layout.error != 0 { errors.push(String.new(message)); }
        return Layout.new(result.layout.size,result.layout.align);
    }

    fn array(self, count: u64, var errors: Array<String>): Layout {
        let element = self.fields[0].resolve(errors);
        if errors.len()>0 { return Layout.new(0,1); }
        let result = element.array(count);
        if result.error != 0 { errors.push(String.new("invalid array layout: ObjectTooLarge")); }
        return Layout.new(result.size,result.align);
    }

    pub fn resolve(self, var errors: Array<String>): Layout {
        let result: Layout = match self.shape {
            Shape.StoredView => {
                errors.push(String.new("borrowed descriptor layout requires backend context"));
                Layout.new(0,1)
            },
            Shape.Tuple => self.aggregate(false,"invalid tuple layout: ObjectTooLarge",errors),
            Shape.FixedArray(count) => self.array(count,errors),
            Shape.Record => self.aggregate(false,"invalid struct layout: ObjectTooLarge",errors),
            Shape.Enum => self.aggregate(true,"invalid enum layout: ObjectTooLarge",errors),
            _ => scalar(self.shape),
        };
        return result;
    }
}


pub fn scalar(shape: Shape): Layout {
    let result: Layout = match shape {
            Shape.Integer(ty) => {
                let bytes = (width(ty)/8) as u64;
                Layout.new(bytes,bytes)
            },
            Shape.Unit => Layout.new(0,1),
            Shape.Bool => Layout.new(1,1),
            Shape.Char => Layout.new(4,4),
            Shape.F32 => Layout.new(4,4),
            Shape.F64 => Layout.new(8,8),
            Shape.Str => Layout.new(16,8),
            Shape.Pointer => Layout.new(8,8),
            Shape.Function => Layout.new(8,8),
            Shape.Class => Layout.new(8,8),
            Shape.Task => Layout.new(8,8),
            _ => { assert(false); Layout.new(0,1) },
    };
    return result;
}
