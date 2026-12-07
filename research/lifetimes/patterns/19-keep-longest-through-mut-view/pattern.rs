pub fn keep_longest<'a>(longest: &mut &'a str, candidate: &'a str) {
    if candidate.len() > longest.len() {
        *longest = candidate;
    }
}

pub fn longest_line(text: &str) -> &str {
    let mut longest = "";
    for line in text.lines() {
        keep_longest(&mut longest, line);
    }
    longest
}
