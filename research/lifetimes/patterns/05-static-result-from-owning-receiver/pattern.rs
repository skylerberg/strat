pub struct Token {
    pub text: String,
    pub is_keyword: bool,
}

impl Token {
    pub fn category(&self) -> &'static str {
        if self.is_keyword { "keyword" } else { "identifier" }
    }
}

pub fn rename(token: &mut Token) -> &'static str {
    let category = token.category();
    token.text.push('_');
    category
}
