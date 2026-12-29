// Memory order literals disappear at type checking. MIR keeps the success
// order in the low three bits and the failure order in the next three.
use core.string.String;
use crate.types.SyntaxNode;

pub const RELAXED: usize = 1;
pub const ACQUIRE: usize = 2;
pub const RELEASE: usize = 3;
pub const ACQ_REL: usize = 4;
pub const SEQ_CST: usize = 5;

pub fn order(node: SyntaxNode): usize {
    if node.kind!=21 { return 0; }
    let text = node.names[0];
    if text.equals(String.new("relaxed")) { return RELAXED; }
    if text.equals(String.new("acquire")) { return ACQUIRE; }
    if text.equals(String.new("release")) { return RELEASE; }
    if text.equals(String.new("acq_rel")) { return ACQ_REL; }
    if text.equals(String.new("seq_cst")) { return SEQ_CST; }
    return 0;
}

// Number of runtime operands. Four denotes an unrelated call.
pub fn operands(name: String): usize {
    if name.len()<11 || name.at(0)!=97 { return 4; }
    if name.equals(String.new("atomic_fence")) { return 0; }
    if name.equals(String.new("atomic_load")) { return 1; }
    if name.equals(String.new("atomic_compare_exchange")) { return 3; }
    if name.equals(String.new("atomic_store")) || name.equals(String.new("atomic_exchange")) ||
       name.equals(String.new("atomic_fetch_add")) || name.equals(String.new("atomic_fetch_sub")) ||
       name.equals(String.new("atomic_fetch_and")) || name.equals(String.new("atomic_fetch_or")) ||
       name.equals(String.new("atomic_fetch_xor")) { return 2; }
    return 4;
}

pub fn valid(name: String, orders: usize): bool {
    let count = operands(name);
    let success = orders%8;
    let failure = orders/8;
    if count>3 || success<RELAXED || success>SEQ_CST { return false; }
    if count==3 {
        if failure==RELAXED { return true; }
        if failure==ACQUIRE { return success==ACQUIRE || success==ACQ_REL || success==SEQ_CST; }
        return failure==SEQ_CST && success==SEQ_CST;
    }
    if failure!=0 { return false; }
    if count==0 { return success!=RELAXED; }
    if count==1 { return success!=RELEASE && success!=ACQ_REL; }
    if name.equals(String.new("atomic_store")) { return success!=ACQUIRE && success!=ACQ_REL; }
    return true;
}

pub fn word(key: String): bool {
    let tag = crate.hir.integer(key);
    if tag>=12 { return false; }
    let bits = crate.integer.width(tag);
    return bits==32 || bits==64;
}
