// The type index follows IntegerType::ALL. All raw values are normalized to
// the declared width. Faults are values so host overflow settings cannot
// silently select the target program's arithmetic policy.
pub const ADD: u8 = 0;
pub const SUB: u8 = 1;
pub const MUL: u8 = 2;
pub const DIV: u8 = 3;
pub const REM: u8 = 4;
pub const AND: u8 = 5;
pub const OR: u8 = 6;
pub const XOR: u8 = 7;
pub const SHL: u8 = 8;
pub const SHR: u8 = 9;
pub const TYPE_MISMATCH: u8 = 1;
pub const LITERAL_RANGE: u8 = 2;
pub const OVERFLOW: u8 = 3;
pub const DIV_ZERO: u8 = 4;
pub const INVALID_SHIFT: u8 = 5;
pub const UNSIGNED_NEGATION: u8 = 6;

pub fn width(ty: u8): u32 {
    assert(ty < 12);
    let index = ty % 6;
    if index == 5 { return 64; }
    let base: u32 = 8;
    return base << index;
}

fn sign(ty: u8): u128 {
    let one: u128 = 1;
    return one << (width(ty)-1);
}

fn mask(ty: u8): u128 {
    let high = sign(ty);
    return high | (high-1);
}

fn inverse(value: u128, limit: u128): u128 {
    if value == 0 { return 0; }
    return (limit-value)+1;
}

fn sum(a: u128, b: u128, limit: u128): u128 {
    if b > limit-a { return b-(limit-a)-1; }
    return a+b;
}

fn product(a: u128, b: u128, limit: u128): u128 {
    if b == 0 || a <= limit/b { return a*b; }
    // Only the low 128 bits survive. Each individual product fits u128.
    let one: u128 = 1;
    let low = (one << 64)-1;
    let bottom = (a & low)*(b & low);
    let left = ((a >> 64)*(b & low)) & low;
    let right = ((b >> 64)*(a & low)) & low;
    return ((((bottom >> 64)+left+right) << 64) | (bottom & low)) & limit;
}

[Copy] pub struct Integer {
    pub ty: u8;
    pub raw: u128;
    pub error: u8;
    new(ty: u8, raw: u128, error: u8) {
        self.ty = ty;
        // The constant evaluator uses tag 12 for a boolean predicate.
        self.raw = if ty==12 {raw & 1} else {raw & mask(ty)};
        self.error = error;
    }

    pub negative(self): bool { return self.ty < 6 && self.raw >= sign(self.ty); }

    fn magnitude(self): u128 {
        if self.negative() { return inverse(self.raw,mask(self.ty)); }
        return self.raw;
    }

    pub negate(self, checked: bool): Integer {
        if self.ty >= 6 { return Integer.new(self.ty,0,UNSIGNED_NEGATION); }
        if checked && self.raw == sign(self.ty) { return Integer.new(self.ty,0,OVERFLOW); }
        return Integer.new(self.ty,inverse(self.raw,mask(self.ty)),0);
    }

    pub complement(self): Integer { return Integer.new(self.ty,mask(self.ty)^self.raw,0); }

    pub convert(self, destination: u8): Integer {
        if self.negative() && width(destination) > width(self.ty) {
            return Integer.new(destination,self.raw | (mask(destination)^mask(self.ty)),0);
        }
        return Integer.new(destination,self.raw,0);
    }

    pub compare(self, rhs: Integer): Integer {
        if self.ty != rhs.ty { return Integer.new(self.ty,0,TYPE_MISMATCH); }
        let bias: u128 = if self.ty < 6 { sign(self.ty) } else { 0 };
        if (self.raw^bias) < (rhs.raw^bias) { return Integer.new(self.ty,0,0); }
        if self.raw == rhs.raw { return Integer.new(self.ty,1,0); }
        return Integer.new(self.ty,2,0);
    }

    fn shift(self, op: u8, rhs: Integer, checked: bool): Integer {
        let bits = width(self.ty);
        if checked && (rhs.negative() || rhs.raw >= bits as u128) { return Integer.new(self.ty,0,INVALID_SHIFT); }
        let count = (rhs.raw as u32) & (bits-1);
        if op == SHL { return Integer.new(self.ty,self.raw << count,0); }
        let fill: u128 = if self.negative() { mask(self.ty) ^ (mask(self.ty) >> count) } else { 0 };
        return Integer.new(self.ty,(self.raw >> count) | fill,0);
    }

    fn divide(self, op: u8, rhs: Integer): Integer {
        let limit = mask(self.ty);
        if rhs.raw == 0 { return Integer.new(self.ty,0,DIV_ZERO); }
        if self.ty < 6 && self.raw == sign(self.ty) && rhs.raw == limit { return Integer.new(self.ty,0,OVERFLOW); }
        let a = self.magnitude();
        let b = rhs.magnitude();
        let raw = if op == DIV { a/b } else { a%b };
        let negative = if op == DIV { self.negative() != rhs.negative() } else { self.negative() };
        if negative { return Integer.new(self.ty,inverse(raw,limit),0); }
        return Integer.new(self.ty,raw,0);
    }

    pub binary(self, op: u8, rhs: Integer, checked: bool): Integer {
        if op == SHL || op == SHR { return self.shift(op,rhs,checked); }
        if self.ty != rhs.ty { return Integer.new(self.ty,0,TYPE_MISMATCH); }
        if op == DIV || op == REM { return self.divide(op,rhs); }
        if op == AND { return Integer.new(self.ty,self.raw & rhs.raw,0); }
        if op == OR { return Integer.new(self.ty,self.raw | rhs.raw,0); }
        if op == XOR { return Integer.new(self.ty,self.raw ^ rhs.raw,0); }
        let limit = mask(self.ty);
        if op == MUL {
            var max = limit;
            if self.ty < 6 {
                max = sign(self.ty);
                if self.negative() == rhs.negative() { max -= 1; }
            }
            if checked && rhs.raw != 0 && self.magnitude() > max / rhs.magnitude() {
                return Integer.new(self.ty,0,OVERFLOW);
            }
            return Integer.new(self.ty,product(self.raw,rhs.raw,limit),0);
        }
        assert(op == ADD || op == SUB);
        let b = if op == SUB { inverse(rhs.raw,limit) } else { rhs.raw };
        let raw = sum(self.raw,b,limit);
        if checked {
            if self.ty < 6 {
                let same = self.negative() == rhs.negative();
                if (same == (op == ADD)) && self.negative() != (raw >= sign(self.ty)) { return Integer.new(self.ty,0,OVERFLOW); }
            } else if (op == ADD && raw < self.raw) || (op == SUB && self.raw < rhs.raw) {
                return Integer.new(self.ty,0,OVERFLOW);
            }
        }
        return Integer.new(self.ty,raw,0);
    }
}

pub fn literal(ty: u8, magnitude: u128, negative: bool): Integer {
    var limit = mask(ty);
    if ty < 6 {
        limit = sign(ty);
        if !negative { limit -= 1; }
    }
    if magnitude > limit || (negative && ty >= 6) { return Integer.new(ty,0,LITERAL_RANGE); }
    if negative { return Integer.new(ty,inverse(magnitude,mask(ty)),0); }
    return Integer.new(ty,magnitude,0);
}

// Decode the exact binary64 input. Saturate infinities and out-of-range values,
// truncate fractional bits toward zero and map NaN to zero.
pub fn from_float_bits(ty: u8, bits: u64): Integer {
    let exponent = (bits >> 52) & 2047;
    let negative = (bits >> 63) != 0;
    let one: u64 = 1;
    let fraction = bits & ((one << 52)-1);
    if exponent < 1023 || (exponent == 2047 && fraction != 0) || (negative && ty >= 6) { return Integer.new(ty,0,0); }
    let power = (exponent-1023) as u32;
    if power >= width(ty) || (ty < 6 && power >= width(ty)-1) {
        if ty >= 6 { return Integer.new(ty,mask(ty),0); }
        if negative { return Integer.new(ty,sign(ty),0); }
        return Integer.new(ty,sign(ty)-1,0);
    }
    let mantissa = ((one << 52) | fraction) as u128;
    let magnitude = if power >= 52 { mantissa << (power-52) } else { mantissa >> (52-power) };
    return literal(ty,magnitude,negative);
}
