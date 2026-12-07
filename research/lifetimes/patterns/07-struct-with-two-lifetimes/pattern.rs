pub struct Pair<'k, 'v> {
    pub key: &'k str,
    pub value: &'v str,
}

impl<'k, 'v> Pair<'k, 'v> {
    pub fn key(&self) -> &'k str {
        self.key
    }
}

pub fn key_of<'k>(line: &'k str) -> &'k str {
    let value = line.to_uppercase();
    let pair = Pair { key: line, value: &value };
    pair.key()
}
