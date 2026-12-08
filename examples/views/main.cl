fn main(): i32 {
    var numbers = {1, 2};
    // Array elements are values: update one element directly.
    // Two simultaneous mutable aliases to elements are not expressible.
    numbers[0] += numbers[1];

    numbers[1] = 5;
    return numbers[0] + numbers[1];
}
