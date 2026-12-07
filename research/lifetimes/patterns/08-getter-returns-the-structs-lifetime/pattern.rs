pub struct Parser<'a> {
    input: &'a str,
    position: usize,
    errors: Vec<String>,
}

impl<'a> Parser<'a> {
    pub fn rest(&self) -> &'a str {
        &self.input[self.position..]
    }
}

pub fn after_header(input: &str) -> &str {
    let parser = Parser { input, position: input.find('\n').map_or(0, |n| n + 1), errors: Vec::new() };
    parser.rest()
}
