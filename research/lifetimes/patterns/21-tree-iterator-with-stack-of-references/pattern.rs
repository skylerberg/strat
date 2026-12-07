pub struct Tree {
    pub name: String,
    pub children: Vec<Tree>,
}

pub struct Walk<'a> {
    stack: Vec<&'a Tree>,
}

impl<'a> Iterator for Walk<'a> {
    type Item = &'a Tree;

    fn next(&mut self) -> Option<&'a Tree> {
        let tree = self.stack.pop()?;
        self.stack.extend(tree.children.iter().rev());
        Some(tree)
    }
}

pub fn walk(tree: &Tree) -> Walk<'_> {
    Walk { stack: vec![tree] }
}

pub fn names(tree: &Tree) -> Vec<&str> {
    let mut names = Vec::new();
    for node in walk(tree) {
        names.push(node.name.as_str());
    }
    names
}
