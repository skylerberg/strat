pub struct Excerpt<'a> {
    pub part: &'a str,
    pub line: usize,
}

pub fn first_sentence(text: &str) -> Excerpt<'_> {
    let part = text.split('.').next().unwrap_or("");
    Excerpt { part, line: 1 }
}
