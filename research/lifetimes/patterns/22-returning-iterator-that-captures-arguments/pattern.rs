pub fn longer_than<'a>(words: &'a [String], minimum: usize) -> impl Iterator<Item = &'a String> + 'a {
    words.iter().filter(move |word| word.len() > minimum)
}

pub fn long_words(words: &[String]) -> Vec<&String> {
    let minimum = words.len();
    longer_than(words, minimum).collect()
}
