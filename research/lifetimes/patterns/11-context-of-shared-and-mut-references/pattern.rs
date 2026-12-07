use std::collections::HashMap;

pub struct Checker<'a> {
    symbols: &'a HashMap<String, u32>,
    diagnostics: &'a mut Vec<String>,
}

impl<'a> Checker<'a> {
    pub fn check_name(&mut self, name: &str) -> Option<u32> {
        let found = self.symbols.get(name).copied();
        if found.is_none() {
            self.diagnostics.push(format!("unknown name {name}"));
        }
        found
    }
}

pub fn check_all(names: &[String], symbols: &HashMap<String, u32>, diagnostics: &mut Vec<String>) -> Vec<u32> {
    let mut checker = Checker { symbols, diagnostics };
    let mut values = Vec::new();
    for name in names {
        if let Some(value) = checker.check_name(name) {
            values.push(value);
        }
    }
    values
}
