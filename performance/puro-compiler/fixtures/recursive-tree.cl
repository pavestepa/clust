class Node {
    pub children: Array<Node>;
    new(children: Array<Node>) { self.children = children; }
}
fn main(): i32 {
    var leaves: Array<Node> = [];
    let empty: Array<Node> = [];
    leaves.push(Node.new(empty));
    let root = Node.new(leaves);
    assert(root.children[0].children.len() == 0);
    return 0;
}
