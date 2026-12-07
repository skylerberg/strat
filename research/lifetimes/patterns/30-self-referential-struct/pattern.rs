pub struct Words<'b> {
    pub words: Vec<&'b str>,
}

pub fn load<'b>(buffer: &'b mut String, contents: &str) -> Words<'b> {
    buffer.clear();
    buffer.push_str(contents);
    Words { words: buffer.split_whitespace().collect() }
}

pub fn count(contents: &str) -> usize {
    let mut buffer = String::new();
    let words = load(&mut buffer, contents);
    words.words.len()
}

pub struct Document {
    text: String,
    spans: Vec<(usize, usize)>,
}

impl Document {
    pub fn word(&self, index: usize) -> &str {
        let (start, end) = self.spans[index];
        &self.text[start..end]
    }
}
