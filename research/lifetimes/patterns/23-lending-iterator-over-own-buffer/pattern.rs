pub trait LendingIterator {
    type Item<'a>
    where
        Self: 'a;

    fn next(&mut self) -> Option<Self::Item<'_>>;
}

pub struct Upper<'s> {
    source: std::str::Lines<'s>,
    buffer: String,
}

impl<'s> LendingIterator for Upper<'s> {
    type Item<'a> = &'a str where Self: 'a;

    fn next(&mut self) -> Option<&str> {
        let line = self.source.next()?;
        self.buffer.clear();
        self.buffer.push_str(&line.to_uppercase());
        Some(&self.buffer)
    }
}

pub fn longest_length(text: &str) -> usize {
    let mut lines = Upper { source: text.lines(), buffer: String::new() };
    let mut longest = 0;
    while let Some(line) = lines.next() {
        longest = longest.max(line.len());
    }
    longest
}
