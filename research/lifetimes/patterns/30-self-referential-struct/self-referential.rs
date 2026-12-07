pub struct Document<'a> {
    text: String,
    words: Vec<&'a str>,
}

pub fn load(text: String) -> Document<'static> {
    let mut document = Document { text, words: Vec::new() };
    document.words = document.text.split_whitespace().collect();
    document
}
