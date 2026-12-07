pub fn first_word<'a>(text: &'a str, diagnostics: &mut Vec<String>) -> &'a str {
    if text.is_empty() {
        diagnostics.push(String::from("empty line"));
    }
    text.split(' ').next().unwrap_or("")
}

pub fn first_words<'a>(lines: &'a [String], diagnostics: &mut Vec<String>) -> Vec<&'a str> {
    let mut words = Vec::new();
    for line in lines {
        words.push(first_word(line, diagnostics));
    }
    words
}
