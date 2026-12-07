pub fn before<'a>(text: &'a str, delimiter: &str) -> &'a str {
    match text.find(delimiter) {
        Some(offset) => &text[..offset],
        None => text,
    }
}

pub fn heads<'a>(lines: &'a [String]) -> Vec<&'a str> {
    let mut delimiter = String::new();
    let mut heads = Vec::new();
    for line in lines {
        delimiter.clear();
        delimiter.push(line.chars().last().unwrap_or(':'));
        heads.push(before(line, &delimiter));
    }
    heads
}
