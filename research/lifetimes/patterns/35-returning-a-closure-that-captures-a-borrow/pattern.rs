pub fn matcher<'a>(word: &'a str) -> impl Fn(&str) -> bool + 'a {
    move |text| text.contains(word)
}

pub fn count_matches(lines: &[String], word: &str) -> usize {
    let matches = matcher(word);
    lines.iter().filter(|line| matches(line)).count()
}
