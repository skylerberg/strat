pub struct Tree {
    pub name: String,
    pub value: i64,
    pub children: Vec<Tree>,
}

pub fn find_mut<'a>(tree: &'a mut Tree, name: &str) -> Option<&'a mut Tree> {
    if tree.name == name {
        return Some(tree);
    }
    for child in &mut tree.children {
        if let Some(found) = find_mut(child, name) {
            return Some(found);
        }
    }
    None
}

pub fn reset(tree: &mut Tree, name: &str) -> bool {
    match find_mut(tree, name) {
        Some(node) => {
            node.value = 0;
            true
        }
        None => false,
    }
}
