use std::cell::RefCell;

pub struct Node<'a> {
    pub name: String,
    pub edges: RefCell<Vec<&'a Node<'a>>>,
}

pub fn reachable<'a>(start: &'a Node<'a>) -> Vec<&'a str> {
    let mut seen: Vec<&'a str> = Vec::new();
    let mut stack = vec![start];
    while let Some(node) = stack.pop() {
        if seen.contains(&node.name.as_str()) {
            continue;
        }
        seen.push(&node.name);
        stack.extend(node.edges.borrow().iter().copied());
    }
    seen
}

pub fn cycle_size() -> usize {
    let first = Node { name: String::from("first"), edges: RefCell::new(Vec::new()) };
    let second = Node { name: String::from("second"), edges: RefCell::new(Vec::new()) };
    first.edges.borrow_mut().push(&second);
    second.edges.borrow_mut().push(&first);
    reachable(&first).len()
}
