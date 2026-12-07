pub struct Tree {
    pub name: String,
    pub children: Vec<Tree>,
}

pub fn names<'a>(tree: &'a Tree, out: &mut Vec<&'a str>) {
    out.push(&tree.name);
    for child in &tree.children {
        names(child, out);
    }
}

pub fn all_names(tree: &Tree) -> Vec<&str> {
    let mut out = Vec::new();
    names(tree, &mut out);
    out
}
