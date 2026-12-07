use std::collections::HashMap;

pub fn label<'m>(names: &'m mut HashMap<u32, String>, key: u32) -> &'m mut String {
    if !names.contains_key(&key) {
        names.insert(key, String::new());
    }
    names.get_mut(&key).unwrap()
}

pub fn tag(names: &mut HashMap<u32, String>) {
    label(names, 3).push_str("three");
    names.entry(4).or_default().push_str("four");
}
