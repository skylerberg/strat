use std::collections::HashMap;

pub fn label<'m>(names: &'m mut HashMap<u32, String>, key: u32) -> &'m mut String {
    match names.get_mut(&key) {
        Some(name) => name,
        None => {
            names.insert(key, String::new());
            names.get_mut(&key).unwrap()
        }
    }
}
