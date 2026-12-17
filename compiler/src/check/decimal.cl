// Convert decimal source directly to the target IEEE significand. All
// binary64 rounding boundaries terminate by decimal place 1075. Keep
// one more digit and remember any discarded nonzero suffix.
use core.string.String;

fn fraction(var digits: Array<u8>, units: usize, end: usize): u8 {
    var carry: u8 = 0;
    var i = end;
    while i>units+1 {
        i -= 1;
        let v = digits[i]*2+carry;
        digits[i] = v%10;
        carry = v/10;
    }
    return carry;
}

pub fn bits(text: String, narrow: bool): u128 {
    let width: usize = if narrow {23} else {52};
    let bias: i64 = if narrow {127} else {1023};
    let infinity: u128 = ((2*bias+1) as u128) << width;
    var significant: Array<u8> = [];
    var point: i64 = 0;
    var after = false;
    var sticky = false;
    var i: usize = 0;
    while i<text.len() {
        let c = text.at(i);
        i += 1;
        if c==101 || c==69 { break; }
        if c==95 { continue; }
        if c==46 { after = true; continue; }
        if !after { point += 1; }
        if significant.len()==0 && c==48 { point -= 1; continue; }
        if significant.len()<1400 { significant.push(c-48); }
        else if c!=48 { sticky = true; }
    }
    if significant.len()==0 { return 0; }
    var exp: i64 = 0;
    var negative = false;
    while i<text.len() {
        let c = text.at(i);
        i += 1;
        if c==45 { negative = true; }
        if c>=48 && c<=57 && exp<10000000000 { exp = exp*10+((c-48) as i64); }
    }
    point = if negative {point-exp} else {point+exp};
    if point>309 { return infinity; }
    if point< -323 { return 0; }
    let units: usize = if point>0 {(point-1) as usize} else {0};
    var digits: Array<u8> = [];
    if point<=0 {
        while digits.len()<((1-point) as usize) { digits.push(0); }
    }
    i = 0;
    while i<significant.len() {
        if digits.len()<units+1077 { digits.push(significant[i]); }
        else if significant[i]!=0 { sticky = true; }
        i += 1;
    }
    while digits.len()<=units { digits.push(0); }
    var first: usize = 0;
    exp = bias;
    while first<units || digits[units]>1 {
        var carry: u8 = 0;
        i = first;
        while i<digits.len() {
            let v = digits[i]+carry;
            digits[i] = v/2;
            carry = v%2*10;
            i += 1;
        }
        if carry!=0 {
            if digits.len()<units+1077 { digits.push(5); }
            else { sticky = true; }
        }
        if first<units && digits[first]==0 { first += 1; }
        exp += 1;
        if exp>2*bias { return infinity; }
    }
    let end = digits.len();
    while digits[units]==0 && exp>1 {
        let bit = fraction(digits,units,end);
        digits[units] = bit;
        exp -= 1;
    }
    if digits[units]==0 { exp = 0; }
    var result = (exp as u128) << width;
    i = width;
    while i>0 {
        i -= 1;
        let bit = fraction(digits,units,end);
        result = result | ((bit as u128) << i);
    }
    if fraction(digits,units,end)!=0 {
        i = units+1;
        while i<end && !sticky { sticky = digits[i]!=0; i += 1; }
        if sticky || (result & 1)!=0 { result += 1; }
    }
    return result;
}
