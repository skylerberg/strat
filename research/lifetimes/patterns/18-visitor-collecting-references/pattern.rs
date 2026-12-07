pub enum Item {
    Function { name: String, body: Vec<Item> },
    Constant { name: String },
}

pub trait Visit<'ast> {
    fn visit_function(&mut self, name: &'ast str, body: &'ast [Item]) {
        for item in body {
            self.visit_item(item);
        }
        let _ = name;
    }

    fn visit_item(&mut self, item: &'ast Item) {
        match item {
            Item::Function { name, body } => self.visit_function(name, body),
            Item::Constant { .. } => {}
        }
    }
}

pub struct FunctionNames<'ast> {
    pub names: Vec<&'ast str>,
}

impl<'ast> Visit<'ast> for FunctionNames<'ast> {
    fn visit_function(&mut self, name: &'ast str, body: &'ast [Item]) {
        self.names.push(name);
        for item in body {
            self.visit_item(item);
        }
    }
}

pub fn function_names(items: &[Item]) -> Vec<&str> {
    let mut visitor = FunctionNames { names: Vec::new() };
    for item in items {
        visitor.visit_item(item);
    }
    visitor.names
}
