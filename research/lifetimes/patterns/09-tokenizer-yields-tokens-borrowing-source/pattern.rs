pub struct Token<'a> {
    pub text: &'a str,
    pub offset: usize,
}

pub struct Lexer<'a> {
    source: &'a str,
    position: usize,
    diagnostics: Vec<String>,
}

impl<'a> Lexer<'a> {
    pub fn new(source: &'a str) -> Self {
        Lexer { source, position: 0, diagnostics: Vec::new() }
    }

    pub fn next_token(&mut self) -> Option<Token<'a>> {
        let rest = &self.source[self.position..];
        let start = self.position + (rest.len() - rest.trim_start().len());
        if start >= self.source.len() {
            return None;
        }
        let length = self.source[start..].find(' ').unwrap_or(self.source.len() - start);
        if length > 64 {
            self.diagnostics.push(format!("long token at {start}"));
        }
        self.position = start + length;
        Some(Token { text: &self.source[start..start + length], offset: start })
    }
}

pub fn tokenize(source: &str) -> Vec<Token<'_>> {
    let mut lexer = Lexer::new(source);
    let mut tokens = Vec::new();
    while let Some(token) = lexer.next_token() {
        tokens.push(token);
    }
    tokens
}
