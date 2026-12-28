// SSA temporaries and branch labels are local to a single function.
use core.string.String;
use crate.diagnostic.append_number;
use crate.ir_text.id;

pub class Value {
    pub ty: String;
    pub text: String;
    new(ty: String, text: String) {
        self.ty = ty;
        self.text = text;
    }

    pub fn typed(self): String {
        var out = String.new("");
        out.append_string(self.ty);
        out.append(" ");
        out.append_string(self.text);
        return out;
    }
}

pub class Body {
    pub out: String;
    pub guards: Array<crate.puro_conditional.Guard>;
    pub identities: Array<usize>;
    pub moves: Array<crate.ir_fields.Write>;
    pub writes: Array<crate.ir_fields.Write>;
    pub constructed: Array<usize>;
    pub paths: Array<crate.hir.Node>;
    pub moved: Array<usize>;
    pub index: usize;
    pub frame: usize;
    pub serial: usize;
    pub ranges: Array<usize>;
    pub compact: Array<usize>;
    pub reads: Array<usize>;
    pub tags: Array<usize>;
    pub sums: Array<crate.ir_loops.Sum>;
    pub drops: Array<usize>;
    pub resources: bool;
    pub glue_start: usize;
    new() {
        let guards: Array<crate.puro_conditional.Guard> = [];
        self.guards = guards;
        self.out = String.new("");
        let writes: Array<crate.ir_fields.Write> = [];
        let constructed: Array<usize> = [];
        self.writes = writes;
        let moves: Array<crate.ir_fields.Write> = [];
        self.moves = moves;
        let identities: Array<usize> = [];
        self.identities = identities;
        self.constructed = constructed;
        let paths: Array<crate.hir.Node> = [];
        let moved: Array<usize> = [];
        self.paths = paths;
        self.moved = moved;
        self.index = 0;
        self.frame = 0;
        self.serial = 0;
        let drops: Array<usize> = [];
        self.drops = drops;
        let reads: Array<usize> = [];
        self.reads = reads;
        let ranges: Array<usize> = [];
        self.ranges = ranges;
        let compact: Array<usize> = [];
        self.compact = compact;
        let tags: Array<usize> = [];
        self.tags = tags;
        let sums: Array<crate.ir_loops.Sum> = [];
        self.sums = sums;
        self.resources = false;
        self.glue_start = 0;
    }

    pub fn tmp(var self, expression: String): String {
        self.serial += 1;
        let result = id("%t",self.serial);
        self.out.append("  ");
        self.out.append_string(result);
        self.out.append(" = ");
        self.out.append_string(expression);
        self.out.append("\n");
        return result;
    }

    pub fn load(var self, ty: String, pointer: String): String {
        var out = String.new("load ");
        out.append_string(ty);
        out.append(", ptr ");
        out.append_string(pointer);
        return self.tmp(out);
    }

    pub fn store(var self, ty: String, value: String, pointer: String) {
        self.out.append("  store ");
        self.out.append_string(ty);
        self.out.append(" ");
        self.out.append_string(value);
        self.out.append(", ptr ");
        self.out.append_string(pointer);
        self.out.append("\n");
    }

    pub fn jump(var self, target: usize) {
        self.out.append("  br label %b");
        append_number(self.out,target);
        self.out.append("\n");
    }

    pub fn branch(var self, test: String, yes: String, no: String) {
        self.out.append("  br i1 ");
        self.out.append_string(test);
        self.out.append(", label %");
        self.out.append_string(yes);
        self.out.append(", label %");
        self.out.append_string(no);
        self.out.append("\n");
    }

    pub fn guard(var self, test: String, on_failure: bool, label: str, unwind: usize) {
        let resume = id(label,self.serial);
        let fault = id("b",unwind);
        if on_failure { self.branch(test,fault,resume); }
        else { self.branch(test,resume,fault); }
        self.out.append_string(resume);
        self.out.append(":\n");
    }

    pub fn binary(var self, opcode: str, ty: String, a: String, b: String): String {
        var instruction = String.new(opcode);
        instruction.append(" ");
        instruction.append_string(ty);
        instruction.append(" ");
        instruction.append_string(a);
        instruction.append(", ");
        instruction.append_string(b);
        return self.tmp(instruction);
    }

    pub fn extract(var self, ty: String, source: String, index: usize): String {
        var instruction = String.new("extractvalue ");
        instruction.append_string(ty);
        instruction.append(" ");
        instruction.append_string(source);
        instruction.append(", ");
        append_number(instruction,index);
        return self.tmp(instruction);
    }
}
