pub fn collect_words<'a>(text: &'a str, out: &mut Vec<&'a str>) {
    for word in text.split_whitespace() {
        out.push(word);
    }
}

pub fn all_words<'a>(texts: &'a [String]) -> Vec<&'a str> {
    let mut words = Vec::new();
    for text in texts {
        collect_words(text, &mut words);
    }
    words
}
